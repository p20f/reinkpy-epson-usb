# SPDX-License-Identifier: AGPL-3.0-or-later

Set-StrictMode -Version 2.0

function Get-ReInkPyObjectProperty {
    param(
        [Parameter(Mandatory = $true)]
        [object]$InputObject,

        [Parameter(Mandatory = $true)]
        [string]$Name
    )

    $property = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $property) {
        return $null
    }
    return $property.Value
}

function ConvertFrom-ReInkPyUsbipdStateJson {
    <#
    .SYNOPSIS
    Extracts connected Epson USB devices from usbipd's machine-readable state.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Json
    )

    if ([string]::IsNullOrWhiteSpace($Json)) {
        throw "usbipd returned an empty state document."
    }

    try {
        $state = $Json | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "usbipd returned invalid state JSON. Update usbipd-win and try again."
    }

    $rawDevices = Get-ReInkPyObjectProperty -InputObject $state -Name "Devices"
    if ($null -eq $rawDevices) {
        throw "usbipd state JSON does not contain a Devices collection. Update usbipd-win and try again."
    }

    $devices = @()
    foreach ($rawDevice in @($rawDevices)) {
        if ($null -eq $rawDevice) {
            continue
        }

        $busId = [string](Get-ReInkPyObjectProperty -InputObject $rawDevice -Name "BusId")
        $instanceId = [string](Get-ReInkPyObjectProperty -InputObject $rawDevice -Name "InstanceId")
        if ($busId -notmatch '^[0-9]+-[0-9]+$') {
            continue
        }

        $identityMatch = [regex]::Match(
            $instanceId,
            '^USB\\VID_04B8&PID_(?<ProductId>[0-9A-F]{4})(?:&[^\\]*)?\\(?<Suffix>[^\\]+)$',
            [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor
                [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
        )
        if (-not $identityMatch.Success) {
            continue
        }

        $serial = $null
        $instanceSuffix = $identityMatch.Groups['Suffix'].Value
        if ($instanceSuffix -match '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$') {
            # Ampersand-delimited Windows location identifiers are intentionally excluded.
            $serial = $instanceSuffix
        }

        $persistedGuid = [string](Get-ReInkPyObjectProperty -InputObject $rawDevice -Name "PersistedGuid")
        $clientAddress = [string](Get-ReInkPyObjectProperty -InputObject $rawDevice -Name "ClientIPAddress")
        $forcedValue = Get-ReInkPyObjectProperty -InputObject $rawDevice -Name "IsForced"
        $isAttached = -not [string]::IsNullOrWhiteSpace($clientAddress)
        $isShared = $isAttached -or -not [string]::IsNullOrWhiteSpace($persistedGuid)
        $isForced = $forcedValue -eq $true -or [System.StringComparer]::OrdinalIgnoreCase.Equals([string]$forcedValue, 'true')

        $devices += [pscustomobject]@{
            BusId       = $busId
            ProductId   = $identityMatch.Groups['ProductId'].Value.ToLowerInvariant()
            Serial      = $serial
            InstanceId  = $instanceId
            IsShared    = $isShared
            IsAttached  = $isAttached
            IsForced    = $isForced
        }
    }

    return $devices
}

function Select-ReInkPyEpsonUsbDevice {
    <#
    .SYNOPSIS
    Selects one exact Epson device and refuses ambiguous or non-Epson choices.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$StateJson,

        [Parameter()]
        [ValidatePattern('^[0-9]+-[0-9]+$')]
        [string]$BusId
    )

    $devices = @(ConvertFrom-ReInkPyUsbipdStateJson -Json $StateJson)
    if (-not [string]::IsNullOrWhiteSpace($BusId)) {
        $matches = @($devices | Where-Object { $_.BusId -eq $BusId })
        if ($matches.Count -ne 1) {
            throw "Bus ID '$BusId' is not a connected Epson USB device with vendor ID 04b8."
        }
        return $matches[0]
    }

    if ($devices.Count -eq 0) {
        throw "No connected Epson USB device with vendor ID 04b8 was found."
    }
    if ($devices.Count -gt 1) {
        $choices = @($devices | ForEach-Object { "$($_.BusId) (product $($_.ProductId))" })
        throw "Multiple Epson USB devices were found: $($choices -join ', '). Re-run with -BusId and one of these exact bus IDs."
    }
    return $devices[0]
}

function Get-ReInkPyInstanceIdHash {
    <#
    .SYNOPSIS
    Creates a non-reversible identity token for safe cross-process validation.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$InstanceId
    )

    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($InstanceId)
        $digest = $sha256.ComputeHash($bytes)
        return ([System.BitConverter]::ToString($digest)).Replace('-', '').ToLowerInvariant()
    }
    finally {
        $sha256.Dispose()
    }
}

function Get-ReInkPyUsbipdStateJson {
    <#
    .SYNOPSIS
    Reads usbipd's machine-readable state and verifies that it is valid JSON.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string]$UsbipdPath
    )

    $stateLines = @(& $UsbipdPath state)
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        throw "usbipd state failed with exit code $exitCode."
    }

    $stateJson = $stateLines -join [Environment]::NewLine
    # Parse once here so callers never act on malformed or localized text output.
    $null = ConvertFrom-ReInkPyUsbipdStateJson -Json $stateJson
    return $stateJson
}

function Enter-ReInkPyDeviceMutex {
    <#
    .SYNOPSIS
    Acquires a nonblocking, per-exact-device Windows operation lock.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [object]$Device
    )

    $identityHash = Get-ReInkPyInstanceIdHash -InstanceId $Device.InstanceId
    $mutexName = "Global\reinkpy-epson-usb-$identityHash"
    $createdNew = $false
    $mutex = [System.Threading.Mutex]::new($false, $mutexName, [ref]$createdNew)
    $acquired = $false
    try {
        try {
            $acquired = $mutex.WaitOne(0, $false)
        }
        catch [System.Threading.AbandonedMutexException] {
            $acquired = $true
        }
        if (-not $acquired) {
            throw "Another ReInkPy Windows operation is already using the Epson USB device at bus ID $($Device.BusId)."
        }
        return $mutex
    }
    catch {
        if (-not $acquired) {
            $mutex.Dispose()
        }
        throw
    }
}

function Exit-ReInkPyDeviceMutex {
    <#
    .SYNOPSIS
    Releases a per-exact-device Windows operation lock.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [System.Threading.Mutex]$Mutex
    )

    try {
        $Mutex.ReleaseMutex()
    }
    catch {
        Write-Warning "The exact-device operation lock could not be released cleanly: $($_.Exception.Message)"
    }
    finally {
        $Mutex.Dispose()
    }
}

function Test-ReInkPySameUsbDevice {
    <#
    .SYNOPSIS
    Checks that a bus ID still refers to the exact device selected earlier.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [object]$Expected,

        [Parameter(Mandatory = $true)]
        [object]$Actual
    )

    return (
        [System.StringComparer]::Ordinal.Equals([string]$Expected.BusId, [string]$Actual.BusId) -and
        [System.StringComparer]::OrdinalIgnoreCase.Equals([string]$Expected.ProductId, [string]$Actual.ProductId) -and
        [System.StringComparer]::OrdinalIgnoreCase.Equals([string]$Expected.InstanceId, [string]$Actual.InstanceId)
    )
}

Export-ModuleMember -Function @(
    'ConvertFrom-ReInkPyUsbipdStateJson',
    'Enter-ReInkPyDeviceMutex',
    'Exit-ReInkPyDeviceMutex',
    'Get-ReInkPyInstanceIdHash',
    'Get-ReInkPyUsbipdStateJson',
    'Select-ReInkPyEpsonUsbDevice',
    'Test-ReInkPySameUsbDevice'
)
