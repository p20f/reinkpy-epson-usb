#Requires -Version 5.1
# SPDX-License-Identifier: AGPL-3.0-or-later

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$repositoryRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$windowsDirectory = Join-Path $repositoryRoot 'windows'
$modulePath = Join-Path $repositoryRoot 'windows\ReInkPy.Wsl.psm1'
$launcherPath = Join-Path $repositoryRoot 'windows\Run-ReInkPy.ps1'
$binderPath = Join-Path $repositoryRoot 'windows\Bind-EpsonUsb.ps1'
$unbinderPath = Join-Path $repositoryRoot 'windows\Unbind-EpsonUsb.ps1'
Import-Module $modulePath -Force

$script:failureCount = 0
$script:testCount = 0

function Assert-ReInkPyEqual {
    param(
        [Parameter(Mandatory = $true)]
        [AllowNull()]
        [object]$Expected,

        [Parameter(Mandatory = $true)]
        [AllowNull()]
        [object]$Actual,

        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    $script:testCount += 1
    if (-not [object]::Equals($Expected, $Actual)) {
        Write-Error "FAILED: $Message (expected '$Expected', got '$Actual')" -ErrorAction Continue
        $script:failureCount += 1
    }
}

function Assert-ReInkPyTrue {
    param(
        [Parameter(Mandatory = $true)]
        [bool]$Condition,

        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    $script:testCount += 1
    if (-not $Condition) {
        Write-Error "FAILED: $Message" -ErrorAction Continue
        $script:failureCount += 1
    }
}

function Assert-ReInkPyThrows {
    param(
        [Parameter(Mandatory = $true)]
        [scriptblock]$ScriptBlock,

        [Parameter(Mandatory = $true)]
        [string]$MessagePattern,

        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    $script:testCount += 1
    try {
        & $ScriptBlock
        Write-Error "FAILED: $Message (no exception was raised)" -ErrorAction Continue
        $script:failureCount += 1
    }
    catch {
        if ($_.Exception.Message -notmatch $MessagePattern) {
            Write-Error "FAILED: $Message (unexpected message '$($_.Exception.Message)')" -ErrorAction Continue
            $script:failureCount += 1
        }
    }
}

$powerShellFiles = @(Get-ChildItem -LiteralPath $windowsDirectory -File | Where-Object {
    $_.Extension -in @('.ps1', '.psm1')
})
foreach ($powerShellFile in $powerShellFiles) {
    $parseTokens = $null
    $parseErrors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile(
        $powerShellFile.FullName,
        [ref]$parseTokens,
        [ref]$parseErrors
    )
    Assert-ReInkPyEqual -Expected 0 -Actual @($parseErrors).Count -Message "PowerShell syntax is valid in $($powerShellFile.FullName)"
}

$singleDeviceJson = @'
{
  "Devices": [
    {
      "BusId": "3-2",
      "ClientIPAddress": null,
      "Description": "ET-4800 Series",
      "InstanceId": "USB\\VID_04B8&PID_1185\\SERIAL_123",
      "IsForced": false,
      "PersistedGuid": null
    },
    {
      "BusId": "1-1",
      "ClientIPAddress": null,
      "Description": "Unrelated USB device",
      "InstanceId": "USB\\VID_1234&PID_5678\\OTHER",
      "PersistedGuid": null
    }
  ]
}
'@

$singleDevices = @(ConvertFrom-ReInkPyUsbipdStateJson -Json $singleDeviceJson)
Assert-ReInkPyEqual -Expected 1 -Actual $singleDevices.Count -Message 'Only Epson vendor 04b8 devices are returned'
Assert-ReInkPyEqual -Expected '3-2' -Actual $singleDevices[0].BusId -Message 'The exact Windows bus ID is preserved'
Assert-ReInkPyEqual -Expected '1185' -Actual $singleDevices[0].ProductId -Message 'The Epson product ID is normalized'
Assert-ReInkPyEqual -Expected 'SERIAL_123' -Actual $singleDevices[0].Serial -Message 'A safe USB serial suffix is extracted'
Assert-ReInkPyTrue -Condition (-not $singleDevices[0].IsShared) -Message 'An unbound device is not reported as shared'
Assert-ReInkPyTrue -Condition (-not $singleDevices[0].IsAttached) -Message 'A device without a client is not reported as attached'
Assert-ReInkPyTrue -Condition (-not $singleDevices[0].IsForced) -Message 'A normal share is not reported as force-bound'

$selected = Select-ReInkPyEpsonUsbDevice -StateJson $singleDeviceJson
Assert-ReInkPyEqual -Expected '3-2' -Actual $selected.BusId -Message 'One Epson device is selected automatically'

$attachedLocationJson = @'
{
  "Devices": [
    {
      "BusId": "8-4",
      "ClientIPAddress": "172.20.0.2",
      "InstanceId": "USB\\VID_04b8&PID_abcd&REV_0100\\6&12AB34CD&0&4",
      "IsForced": true,
      "PersistedGuid": "15b69e2d-3770-4ca6-9463-f86baac984df"
    }
  ]
}
'@

$attached = @(ConvertFrom-ReInkPyUsbipdStateJson -Json $attachedLocationJson)[0]
Assert-ReInkPyEqual -Expected 'abcd' -Actual $attached.ProductId -Message 'USB identity matching is case-insensitive'
Assert-ReInkPyEqual -Expected $null -Actual $attached.Serial -Message 'A Windows location suffix is not treated as a printer serial'
Assert-ReInkPyTrue -Condition $attached.IsShared -Message 'A persisted device is reported as shared'
Assert-ReInkPyTrue -Condition $attached.IsAttached -Message 'A device with a client address is reported as attached'
Assert-ReInkPyTrue -Condition $attached.IsForced -Message 'A pre-existing forced binding is preserved from usbipd state'

$multipleJson = @'
{
  "Devices": [
    {
      "BusId": "2-1",
      "ClientIPAddress": null,
      "InstanceId": "USB\\VID_04B8&PID_1111\\FIRST",
      "PersistedGuid": null
    },
    {
      "BusId": "2-2",
      "ClientIPAddress": null,
      "InstanceId": "USB\\VID_04B8&PID_2222\\SECOND",
      "PersistedGuid": null
    }
  ]
}
'@

Assert-ReInkPyThrows -ScriptBlock {
    $null = Select-ReInkPyEpsonUsbDevice -StateJson $multipleJson
} -MessagePattern 'Multiple Epson USB devices' -Message 'Ambiguous Epson devices are never selected automatically'

$explicit = Select-ReInkPyEpsonUsbDevice -StateJson $multipleJson -BusId '2-2'
Assert-ReInkPyEqual -Expected '2222' -Actual $explicit.ProductId -Message 'An explicit Epson bus ID selects only that product'

Assert-ReInkPyThrows -ScriptBlock {
    $null = Select-ReInkPyEpsonUsbDevice -StateJson $singleDeviceJson -BusId '1-1'
} -MessagePattern 'not a connected Epson USB device' -Message 'An explicit non-Epson bus ID is rejected'

Assert-ReInkPyThrows -ScriptBlock {
    $null = ConvertFrom-ReInkPyUsbipdStateJson -Json 'not json'
} -MessagePattern 'invalid state JSON' -Message 'Localized or malformed usbipd output is rejected'

$sameDevice = [pscustomobject]@{
    BusId = '3-2'
    ProductId = '1185'
    InstanceId = 'usb\vid_04b8&pid_1185\serial_123'
}
$differentDevice = [pscustomobject]@{
    BusId = '3-2'
    ProductId = '1185'
    InstanceId = 'USB\VID_04B8&PID_1185\DIFFERENT'
}
Assert-ReInkPyTrue -Condition (Test-ReInkPySameUsbDevice -Expected $selected -Actual $sameDevice) -Message 'Identity comparison tolerates Windows casing changes'
Assert-ReInkPyTrue -Condition (-not (Test-ReInkPySameUsbDevice -Expected $selected -Actual $differentDevice)) -Message 'A reused bus ID does not match a different device'

$hash = Get-ReInkPyInstanceIdHash -InstanceId $selected.InstanceId
Assert-ReInkPyTrue -Condition ($hash -match '^[0-9a-f]{64}$') -Message 'Elevated validation uses a SHA-256 identity token'
Assert-ReInkPyTrue -Condition ($hash -ne (Get-ReInkPyInstanceIdHash -InstanceId $differentDevice.InstanceId)) -Message 'Different USB identities have different validation tokens'

$deviceMutex = Enter-ReInkPyDeviceMutex -Device $selected
Assert-ReInkPyTrue -Condition ($deviceMutex -is [System.Threading.Mutex]) -Message 'An exact-device Windows mutex can be acquired'
Exit-ReInkPyDeviceMutex -Mutex $deviceMutex
$reacquiredMutex = Enter-ReInkPyDeviceMutex -Device $selected
Assert-ReInkPyTrue -Condition ($reacquiredMutex -is [System.Threading.Mutex]) -Message 'The exact-device Windows mutex is released for the next run'
Exit-ReInkPyDeviceMutex -Mutex $reacquiredMutex

$mockDirectory = Join-Path ([System.IO.Path]::GetTempPath()) ("reinkpy-usbipd-test-" + [guid]::NewGuid().ToString('N'))
$mockCommand = Join-Path $mockDirectory 'mock-usbipd.cmd'
$mockState = Join-Path $mockDirectory 'state.json'
New-Item -ItemType Directory -Path $mockDirectory | Out-Null
try {
    Set-Content -LiteralPath $mockState -Value $singleDeviceJson -Encoding Ascii
    Set-Content -LiteralPath $mockCommand -Encoding Ascii -Value @'
@echo off
if /i not "%~1"=="state" exit /b 64
type "%REINKPY_TEST_USBIPD_STATE%"
exit /b %REINKPY_TEST_USBIPD_EXIT%
'@
    $env:REINKPY_TEST_USBIPD_STATE = $mockState
    $env:REINKPY_TEST_USBIPD_EXIT = '0'
    $mockedJson = Get-ReInkPyUsbipdStateJson -UsbipdPath $mockCommand
    $mockedDevice = Select-ReInkPyEpsonUsbDevice -StateJson $mockedJson
    Assert-ReInkPyEqual -Expected '3-2' -Actual $mockedDevice.BusId -Message 'Machine-readable state is accepted from a mocked native usbipd command'

    $env:REINKPY_TEST_USBIPD_EXIT = '9'
    Assert-ReInkPyThrows -ScriptBlock {
        $null = Get-ReInkPyUsbipdStateJson -UsbipdPath $mockCommand
    } -MessagePattern 'exit code 9' -Message 'Native usbipd state failures propagate instead of becoming a moved-device warning'
}
finally {
    Remove-Item Env:REINKPY_TEST_USBIPD_STATE -ErrorAction SilentlyContinue
    Remove-Item Env:REINKPY_TEST_USBIPD_EXIT -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $mockDirectory -PathType Container) {
        [System.IO.Directory]::Delete($mockDirectory, $true)
    }
}

$launcherSource = Get-Content -LiteralPath $launcherPath -Raw
$windowsSources = $launcherSource + (Get-Content -LiteralPath $binderPath -Raw) + (Get-Content -LiteralPath $unbinderPath -Raw) + (Get-Content -LiteralPath $modulePath -Raw)
foreach ($forbidden in @('--force', '--hardware-id', 'detach --all', 'unbind --all')) {
    Assert-ReInkPyTrue -Condition (-not $windowsSources.Contains($forbidden)) -Message "Windows helpers never invoke forbidden usbipd option $forbidden"
}
Assert-ReInkPyTrue -Condition ($windowsSources.Contains(' state')) -Message 'Windows helpers use usbipd state JSON'
Assert-ReInkPyTrue -Condition (-not $windowsSources.Contains("ArgumentList @('list'")) -Message 'Windows helpers never parse localized usbipd list output'
Assert-ReInkPyTrue -Condition ($launcherSource.Contains("+ '--ensure-installed'")) -Message 'Normal Windows runs install ReInkPy only when it is missing'
Assert-ReInkPyTrue -Condition ($launcherSource.Contains("if (" + '$Action' + " -eq 'Update')")) -Message 'Reinstallation is limited to the explicit Update action'
Assert-ReInkPyTrue -Condition ($launcherSource.Contains("@('--install', '--test')")) -Message 'The Update action performs a non-interactive post-install test'
Assert-ReInkPyTrue -Condition ($launcherSource.Contains("'--serial-sha256'")) -Message 'Only a SHA-256 serial digest crosses the Windows process boundary'
Assert-ReInkPyTrue -Condition (-not $launcherSource.Contains('$baseRunnerCommand += ''--serial''')) -Message 'The raw USB serial is never placed in the WSL command line'

$attachCallIndex = $launcherSource.IndexOf('Invoke-ReInkPyNativeCommand -FilePath $usbipdPath -ArgumentList $attachArguments')
$ownershipIndex = $launcherSource.IndexOf('$attachmentOwnedByThisRun = $true')
Assert-ReInkPyTrue -Condition ($attachCallIndex -ge 0 -and $ownershipIndex -gt $attachCallIndex) -Message 'Cleanup ownership begins only after usbipd attach succeeds'
Assert-ReInkPyTrue -Condition ($launcherSource.Contains('Refusing to take ownership of an existing session')) -Message 'Normal actions refuse a device attached before this run'
Assert-ReInkPyTrue -Condition ($launcherSource.Contains('if ($attachmentOwnedByThisRun -and (-not $KeepAttached -or $null -ne $primaryError))')) -Message 'Automatic detach is limited to an attachment owned by this run'
Assert-ReInkPyTrue -Condition ($launcherSource.Contains('Enter-ReInkPyDeviceMutex -Device $selectedDevice')) -Message 'Every selected Epson device receives a per-device operation lock'
Assert-ReInkPyTrue -Condition ($launcherSource.Contains('Exit-ReInkPyDeviceMutex -Mutex $deviceMutex')) -Message 'Every operation path releases the per-device lock'
Assert-ReInkPyTrue -Condition ($launcherSource.Contains('if ($afterBind.IsAttached)')) -Message 'A client attachment race after binding is refused'
Assert-ReInkPyTrue -Condition ($launcherSource.Contains('$afterDetach.IsAttached')) -Message 'Successful detach is verified against fresh machine-readable state'
Assert-ReInkPyTrue -Condition ($launcherSource.Contains('-not $KeepAttached -or $null -ne $primaryError')) -Message 'A failed action is detached even when KeepAttached was requested'

if ($script:failureCount -ne 0) {
    throw "$($script:failureCount) of $($script:testCount) Windows helper tests failed."
}

Write-Host "$($script:testCount) Windows helper tests passed."
