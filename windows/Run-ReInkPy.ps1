#Requires -Version 5.1
# SPDX-License-Identifier: AGPL-3.0-or-later

<#
.SYNOPSIS
Runs ReInkPy for an Epson USB printer through WSL 2.

.DESCRIPTION
Selects only a connected Epson USB device (vendor ID 04b8), shares it with
usbipd-win when necessary, attaches it to WSL 2, and runs the repository's WSL
helper. The printer is detached in a cleanup step so Windows can use it again.

The first share operation opens one administrator approval prompt. Later runs
normally use a non-elevated PowerShell window. This workflow never uses Zadig,
force binding, broad detach or unbind operations, or a replacement USB driver.

.PARAMETER Action
Ui starts the application after ensuring it is installed. Doctor runs read-only
diagnostics. Test runs the WSL integration checks. Detach releases an already
attached Epson device. Update refreshes the isolated WSL installation and tests
USB access. Unbind also removes the persistent usbipd sharing entry.

.PARAMETER BusId
The exact usbipd bus ID to use. It is required when multiple Epson USB devices
are connected.

.PARAMETER Distribution
The WSL 2 distribution in which to install and run the application. When it is
omitted, the default WSL distribution is used.

.PARAMETER KeepAttached
Leaves the selected printer attached to WSL after the command. Windows cannot
use the printer until it is detached later.

.EXAMPLE
.\Run-ReInkPy.ps1

Installs the application if it is missing, opens its UI, and detaches the printer when
the UI closes.

.EXAMPLE
.\Run-ReInkPy.ps1 -Action Doctor -Distribution Ubuntu-24.04

Runs the read-only diagnostics in the Ubuntu 24.04 WSL 2 distribution.

.EXAMPLE
.\Run-ReInkPy.ps1 -BusId 3-2 -WhatIf

Shows the exact Epson device and operations without changing USB ownership.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter()]
    [ValidateSet('Ui', 'Doctor', 'Test', 'Update', 'Detach', 'Unbind')]
    [string]$Action = 'Ui',

    [Parameter()]
    [ValidatePattern('^[0-9]+-[0-9]+$')]
    [string]$BusId,

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [ValidateLength(1, 128)]
    [ValidatePattern('^[^\x00-\x1f]+$')]
    [string]$Distribution,

    [Parameter()]
    [switch]$KeepAttached
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

if ($Action -in @('Detach', 'Unbind') -and $KeepAttached) {
    throw "-KeepAttached cannot be combined with -Action $Action."
}

$modulePath = Join-Path $PSScriptRoot 'ReInkPy.Wsl.psm1'
$bindScriptPath = Join-Path $PSScriptRoot 'Bind-EpsonUsb.ps1'
$unbindScriptPath = Join-Path $PSScriptRoot 'Unbind-EpsonUsb.ps1'
$repositoryRoot = Split-Path -Parent $PSScriptRoot
$runnerWindowsPath = Join-Path $repositoryRoot 'scripts\run-wsl.sh'
Import-Module $modulePath -Force

function Get-ReInkPyRequiredApplication {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Name,

        [Parameter(Mandatory = $true)]
        [string]$InstallHint
    )

    $command = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue
    if ($null -eq $command) {
        throw "$Name was not found. $InstallHint"
    }
    return $command.Source
}

function Invoke-ReInkPyNativeCommand {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,

        [Parameter(Mandatory = $true)]
        [string[]]$ArgumentList,

        [Parameter(Mandatory = $true)]
        [string]$Description
    )

    & $FilePath @ArgumentList
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        throw "$Description failed with exit code $exitCode."
    }
}

function Invoke-ReInkPyNativeCapture {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,

        [Parameter(Mandatory = $true)]
        [string[]]$ArgumentList,

        [Parameter(Mandatory = $true)]
        [string]$Description
    )

    $output = @(& $FilePath @ArgumentList)
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        throw "$Description failed with exit code $exitCode."
    }
    return $output
}

function Get-ReInkPyWslArguments {
    param(
        [Parameter()]
        [string]$Distro,

        [Parameter(Mandatory = $true)]
        [string[]]$LinuxCommand
    )

    $arguments = @()
    if (-not [string]::IsNullOrWhiteSpace($Distro)) {
        $arguments += '--distribution'
        $arguments += $Distro
    }
    $arguments += '--'
    $arguments += $LinuxCommand
    return $arguments
}

function Resolve-ReInkPyWslDistribution {
    param(
        [Parameter(Mandatory = $true)]
        [string]$WslPath,

        [Parameter()]
        [string]$RequestedDistribution
    )

    if ([string]::IsNullOrWhiteSpace($RequestedDistribution)) {
        return $null
    }

    $rawNames = @(Invoke-ReInkPyNativeCapture -FilePath $WslPath -ArgumentList @('--list', '--quiet') -Description 'Listing WSL distributions')
    $names = @()
    foreach ($rawName in $rawNames) {
        $name = ([string]$rawName).Replace([string][char]0, '').Trim()
        if (-not [string]::IsNullOrWhiteSpace($name)) {
            $names += $name
        }
    }

    $matches = @($names | Where-Object {
        [System.StringComparer]::OrdinalIgnoreCase.Equals($_, $RequestedDistribution)
    })
    if ($matches.Count -ne 1) {
        $available = if ($names.Count -gt 0) { $names -join ', ' } else { 'none' }
        throw "WSL distribution '$RequestedDistribution' was not found. Available distributions: $available."
    }
    return $matches[0]
}

function Test-ReInkPyAdministrator {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-ReInkPyElevatedHelper {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ScriptPath,

        [Parameter(Mandatory = $true)]
        [string]$SelectedBusId,

        [Parameter(Mandatory = $true)]
        [string]$ExpectedHash,

        [Parameter(Mandatory = $true)]
        [string]$ApprovalMessage,

        [Parameter(Mandatory = $true)]
        [string]$FailureMessage
    )

    if (Test-ReInkPyAdministrator) {
        & $ScriptPath -BusId $SelectedBusId -ExpectedInstanceIdHash $ExpectedHash
        return
    }

    if ($PSVersionTable.PSEdition -eq 'Core') {
        $powerShellPath = (Get-Process -Id $PID).Path
    }
    else {
        $powerShellPath = Join-Path $PSHOME 'powershell.exe'
    }

    $quotedScriptPath = $ScriptPath.Replace("'", "''")
    $statement = '$ErrorActionPreference = ''Stop''; try { & ''{0}'' -BusId ''{1}'' -ExpectedInstanceIdHash ''{2}''; exit 0 } catch { Write-Error $_; exit 1 }' -f $quotedScriptPath, $SelectedBusId, $ExpectedHash
    $encodedCommand = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($statement))

    Write-Host $ApprovalMessage
    $process = Start-Process -FilePath $powerShellPath -ArgumentList @('-NoProfile', '-EncodedCommand', $encodedCommand) -Verb RunAs -WindowStyle Hidden -Wait -PassThru
    if ($process.ExitCode -ne 0) {
        throw $FailureMessage
    }
}

function Get-ReInkPyCurrentSelectedDevice {
    param(
        [Parameter(Mandatory = $true)]
        [string]$UsbipdPath,

        [Parameter(Mandatory = $true)]
        [object]$ExpectedDevice
    )

    $json = Get-ReInkPyUsbipdStateJson -UsbipdPath $UsbipdPath
    $devices = @(ConvertFrom-ReInkPyUsbipdStateJson -Json $json)
    $matches = @($devices | Where-Object { $_.BusId -eq $ExpectedDevice.BusId })
    if ($matches.Count -ne 1) {
        return $null
    }
    $current = $matches[0]
    if (-not (Test-ReInkPySameUsbDevice -Expected $ExpectedDevice -Actual $current)) {
        return $null
    }
    return $current
}

function Invoke-ReInkPySafeDetach {
    param(
        [Parameter(Mandatory = $true)]
        [string]$UsbipdPath,

        [Parameter(Mandatory = $true)]
        [object]$ExpectedDevice
    )

    $current = Get-ReInkPyCurrentSelectedDevice -UsbipdPath $UsbipdPath -ExpectedDevice $ExpectedDevice
    if ($null -eq $current) {
        Write-Warning "The selected Epson device is no longer at bus ID $($ExpectedDevice.BusId). Detach was skipped rather than touching a different USB device."
        return
    }
    if (-not $current.IsAttached) {
        Write-Host "The selected Epson USB device is already available to Windows."
        return
    }

    if ($PSCmdlet.ShouldProcess("Epson USB device at bus ID $($ExpectedDevice.BusId)", "Detach from WSL and return to Windows")) {
        Invoke-ReInkPyNativeCommand -FilePath $UsbipdPath -ArgumentList @('detach', '--busid', $ExpectedDevice.BusId) -Description 'Detaching the selected Epson USB device from WSL'
        $afterDetach = Get-ReInkPyCurrentSelectedDevice -UsbipdPath $UsbipdPath -ExpectedDevice $ExpectedDevice
        if ($null -ne $afterDetach -and $afterDetach.IsAttached) {
            throw "usbipd still reports the exact selected Epson USB device as attached."
        }
        if ($current.IsForced) {
            Write-Warning "The Epson USB device was detached but remains force-bound by a pre-existing usbipd configuration. Run with -Action Unbind before using it in Windows."
        }
        else {
            Write-Host "The Epson USB device was returned to Windows."
        }
    }
}

$usbipdPath = Get-ReInkPyRequiredApplication -Name 'usbipd.exe' -InstallHint 'Install usbipd-win with: winget install usbipd'

$versionOutput = @(Invoke-ReInkPyNativeCapture -FilePath $usbipdPath -ArgumentList @('--version') -Description 'Reading the usbipd-win version') -join ' '
$versionMatch = [regex]::Match($versionOutput, '(?<![0-9])(?<Major>[0-9]+)\.[0-9]+')
if (-not $versionMatch.Success -or [int]$versionMatch.Groups['Major'].Value -lt 4) {
    throw "usbipd-win 4.0 or later is required. Update it with: winget upgrade usbipd"
}

$initialStateJson = Get-ReInkPyUsbipdStateJson -UsbipdPath $usbipdPath
$selectedDevice = Select-ReInkPyEpsonUsbDevice -StateJson $initialStateJson -BusId $BusId
Write-Host "Selected Epson USB device: bus ID $($selectedDevice.BusId), product ID $($selectedDevice.ProductId)."

$deviceMutex = Enter-ReInkPyDeviceMutex -Device $selectedDevice
try {
    $lockedDevice = Get-ReInkPyCurrentSelectedDevice -UsbipdPath $usbipdPath -ExpectedDevice $selectedDevice
    if ($null -eq $lockedDevice) {
        throw "The selected Epson USB device changed while its operation lock was being acquired."
    }
    $selectedDevice = $lockedDevice
}
catch {
    Exit-ReInkPyDeviceMutex -Mutex $deviceMutex
    throw
}

if ($Action -eq 'Detach') {
    try {
        Invoke-ReInkPySafeDetach -UsbipdPath $usbipdPath -ExpectedDevice $selectedDevice
    }
    finally {
        Exit-ReInkPyDeviceMutex -Mutex $deviceMutex
    }
    return
}
if ($Action -eq 'Unbind') {
    try {
        Invoke-ReInkPySafeDetach -UsbipdPath $usbipdPath -ExpectedDevice $selectedDevice
        $deviceToUnbind = Get-ReInkPyCurrentSelectedDevice -UsbipdPath $usbipdPath -ExpectedDevice $selectedDevice
        if ($null -eq $deviceToUnbind) {
            throw "The selected Epson USB device changed before persistent sharing could be removed."
        }
        if ($deviceToUnbind.IsAttached -and -not $WhatIfPreference) {
            throw "The selected Epson USB device could not be detached, so persistent sharing was not removed."
        }
        if (-not $deviceToUnbind.IsShared) {
            Write-Host "The selected Epson USB device is not persistently shared."
            return
        }
        if ($PSCmdlet.ShouldProcess("Epson USB device at bus ID $($deviceToUnbind.BusId)", "Remove persistent usbipd sharing")) {
            $instanceHash = Get-ReInkPyInstanceIdHash -InstanceId $deviceToUnbind.InstanceId
            Invoke-ReInkPyElevatedHelper -ScriptPath $unbindScriptPath -SelectedBusId $deviceToUnbind.BusId -ExpectedHash $instanceHash -ApprovalMessage "Administrator approval is required to remove this Epson USB sharing entry." -FailureMessage "The elevated usbipd unbind step did not complete. No other USB device was selected."

            $afterUnbind = Get-ReInkPyCurrentSelectedDevice -UsbipdPath $usbipdPath -ExpectedDevice $deviceToUnbind
            if ($null -eq $afterUnbind -or $afterUnbind.IsShared) {
                throw "The exact selected Epson USB device is still reported as persistently shared."
            }
            Write-Host "Persistent usbipd sharing was removed for the selected Epson USB device."
        }
    }
    finally {
        Exit-ReInkPyDeviceMutex -Mutex $deviceMutex
    }
    return
}

$primaryError = $null
$detachError = $null
$attachmentOwnedByThisRun = $false
$skippedRequiredStep = $false
$wslPath = $null
$selectedDistribution = $null
$distributionLabel = 'the default WSL distribution'

try {
    if ($selectedDevice.IsAttached) {
        throw "The selected Epson USB device is already attached to a client. Refusing to take ownership of an existing session; use -Action Detach first."
    }
    if ($selectedDevice.IsForced) {
        throw "The selected Epson USB device has a pre-existing forced usbipd binding. Refusing normal operation because detach may not restore its Windows driver; use -Action Unbind first."
    }

    $wslPath = Get-ReInkPyRequiredApplication -Name 'wsl.exe' -InstallHint 'Install WSL 2, then install a Linux distribution.'
    $selectedDistribution = Resolve-ReInkPyWslDistribution -WslPath $wslPath -RequestedDistribution $Distribution
    $distributionLabel = if ([string]::IsNullOrWhiteSpace($selectedDistribution)) { 'the default WSL distribution' } else { "WSL distribution '$selectedDistribution'" }

    if (-not (Test-Path -LiteralPath $runnerWindowsPath -PathType Leaf)) {
        throw "The WSL runner was not found at '$runnerWindowsPath'. Restore the complete repository and try again."
    }

    $kernelArguments = Get-ReInkPyWslArguments -Distro $selectedDistribution -LinuxCommand @('uname', '-r')
    $kernelRelease = @(Invoke-ReInkPyNativeCapture -FilePath $wslPath -ArgumentList $kernelArguments -Description "Starting $distributionLabel") -join ' '
    if ($kernelRelease -notmatch '(?i)microsoft.*wsl2') {
        throw "$distributionLabel is not running as WSL 2. Convert it with: wsl --set-version <DistributionName> 2"
    }

    $runnerPathArguments = Get-ReInkPyWslArguments -Distro $selectedDistribution -LinuxCommand @('wslpath', '-a', '-u', $runnerWindowsPath)
    $runnerLinuxPath = @(Invoke-ReInkPyNativeCapture -FilePath $wslPath -ArgumentList $runnerPathArguments -Description 'Converting the WSL runner path') -join ''
    $runnerLinuxPath = $runnerLinuxPath.Trim()
    if ([string]::IsNullOrWhiteSpace($runnerLinuxPath) -or $runnerLinuxPath[0] -ne '/') {
        throw "WSL did not return a safe absolute Linux path for the project runner."
    }

    if (-not $selectedDevice.IsShared) {
        if ($PSCmdlet.ShouldProcess("Epson USB device at bus ID $($selectedDevice.BusId)", "Share with usbipd-win (one-time administrator approval)")) {
            $instanceHash = Get-ReInkPyInstanceIdHash -InstanceId $selectedDevice.InstanceId
            Invoke-ReInkPyElevatedHelper -ScriptPath $bindScriptPath -SelectedBusId $selectedDevice.BusId -ExpectedHash $instanceHash -ApprovalMessage "Administrator approval is required once to share this Epson USB device." -FailureMessage "The elevated usbipd bind step did not complete. No other USB device was selected."

            $afterBind = Get-ReInkPyCurrentSelectedDevice -UsbipdPath $usbipdPath -ExpectedDevice $selectedDevice
            if ($null -eq $afterBind -or -not $afterBind.IsShared) {
                throw "The exact selected Epson USB device was not reported as shared after binding."
            }
            if ($afterBind.IsAttached) {
                throw "The selected Epson USB device became attached by another client during binding. Refusing to take ownership of that session."
            }
            if ($afterBind.IsForced) {
                throw "usbipd reports an unexpected forced binding. Refusing to continue because detach may not restore the Windows driver."
            }
            $selectedDevice = $afterBind
        }
        else {
            $skippedRequiredStep = $true
        }
    }

    if (-not $skippedRequiredStep -and -not $selectedDevice.IsAttached) {
        if ($PSCmdlet.ShouldProcess("Epson USB device at bus ID $($selectedDevice.BusId)", "Attach to WSL 2")) {
            $attachArguments = @('attach', '--wsl')
            if (-not [string]::IsNullOrWhiteSpace($selectedDistribution)) {
                $attachArguments += $selectedDistribution
            }
            $attachArguments += @('--busid', $selectedDevice.BusId)
            Invoke-ReInkPyNativeCommand -FilePath $usbipdPath -ArgumentList $attachArguments -Description 'Attaching the selected Epson USB device to WSL'
            $attachmentOwnedByThisRun = $true

            $afterAttach = Get-ReInkPyCurrentSelectedDevice -UsbipdPath $usbipdPath -ExpectedDevice $selectedDevice
            if ($null -eq $afterAttach -or -not $afterAttach.IsAttached) {
                throw "The exact selected Epson USB device was not reported as attached to WSL."
            }
            $selectedDevice = $afterAttach
        }
        else {
            $skippedRequiredStep = $true
        }
    }
    $baseRunnerCommand = @('bash', $runnerLinuxPath, '--product-id', $selectedDevice.ProductId)
    if (-not [string]::IsNullOrWhiteSpace([string]$selectedDevice.Serial)) {
        # Only a digest crosses the Windows process boundary; the serial is never printed or saved.
        $serialHash = Get-ReInkPyInstanceIdHash -InstanceId ([string]$selectedDevice.Serial)
        $baseRunnerCommand += '--serial-sha256'
        $baseRunnerCommand += $serialHash
    }

    if ($Action -eq 'Update') {
        $actionCommand = $baseRunnerCommand + @('--install', '--test')
        $operationDescription = 'Update ReInkPy and test WSL USB access'
    }
    else {
        $actionCommand = $baseRunnerCommand + '--ensure-installed'
        switch ($Action) {
            'Doctor' { $actionCommand += '--doctor' }
            'Test' { $actionCommand += '--test' }
            'Ui' { }
        }
        $operationDescription = "Ensure ReInkPy is installed and run action $Action"
    }

    if ($skippedRequiredStep) {
        $null = $PSCmdlet.ShouldProcess($distributionLabel, $operationDescription)
        return
    }

    if ($PSCmdlet.ShouldProcess($distributionLabel, $operationDescription)) {
        $actionArguments = Get-ReInkPyWslArguments -Distro $selectedDistribution -LinuxCommand $actionCommand
        Invoke-ReInkPyNativeCommand -FilePath $wslPath -ArgumentList $actionArguments -Description "Running ReInkPy action $Action in WSL"
    }
}
catch {
    $primaryError = $_
}
finally {
    if ($attachmentOwnedByThisRun -and (-not $KeepAttached -or $null -ne $primaryError)) {
        try {
            Invoke-ReInkPySafeDetach -UsbipdPath $usbipdPath -ExpectedDevice $selectedDevice
        }
        catch {
            $detachError = $_
        }
    }
    elseif ($attachmentOwnedByThisRun -and $KeepAttached) {
        Write-Warning "The Epson USB device remains attached to WSL and is unavailable to Windows. Run with -Action Detach when finished."
    }
    Exit-ReInkPyDeviceMutex -Mutex $deviceMutex
}

if ($null -ne $primaryError) {
    if ($null -ne $detachError) {
        Write-Warning "The operation failed and cleanup also failed: $($detachError.Exception.Message)"
    }
    throw $primaryError
}
if ($null -ne $detachError) {
    throw $detachError
}
