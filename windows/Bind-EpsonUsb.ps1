#Requires -Version 5.1
#Requires -RunAsAdministrator
# SPDX-License-Identifier: AGPL-3.0-or-later

<#
.SYNOPSIS
Shares one exact Epson USB device with usbipd-win.

.DESCRIPTION
This small elevated helper is called by Run-ReInkPy.ps1 only when the selected
printer has not been shared before. It never uses force binding, changes the
printer driver with Zadig, or operates on any device other than the exact bus
and instance identity supplied by the non-elevated launcher.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[0-9]+-[0-9]+$')]
    [string]$BusId,

    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[0-9a-fA-F]{64}$')]
    [string]$ExpectedInstanceIdHash
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$modulePath = Join-Path $PSScriptRoot 'ReInkPy.Wsl.psm1'
Import-Module $modulePath -Force

$usbipdCommand = Get-Command usbipd.exe -CommandType Application -ErrorAction SilentlyContinue
if ($null -eq $usbipdCommand) {
    throw "usbipd.exe was not found. Install usbipd-win and open a new PowerShell window."
}

$stateJson = Get-ReInkPyUsbipdStateJson -UsbipdPath $usbipdCommand.Source
$device = Select-ReInkPyEpsonUsbDevice -StateJson $stateJson -BusId $BusId
$actualHash = Get-ReInkPyInstanceIdHash -InstanceId $device.InstanceId
if (-not [System.StringComparer]::OrdinalIgnoreCase.Equals($ExpectedInstanceIdHash, $actualHash)) {
    throw "The USB device at bus ID '$BusId' changed before it could be shared. No device was modified."
}

if ($device.IsShared) {
    Write-Host "The selected Epson USB device is already shared."
    return
}

if ($PSCmdlet.ShouldProcess("Epson USB device at bus ID $BusId", "Share with usbipd-win")) {
    & $usbipdCommand.Source bind --busid $BusId
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        throw "usbipd bind failed with exit code $exitCode."
    }

    $updatedJson = Get-ReInkPyUsbipdStateJson -UsbipdPath $usbipdCommand.Source
    $updatedDevice = Select-ReInkPyEpsonUsbDevice -StateJson $updatedJson -BusId $BusId
    if (-not (Test-ReInkPySameUsbDevice -Expected $device -Actual $updatedDevice)) {
        throw "The USB device at bus ID '$BusId' changed while it was being shared."
    }
    if (-not $updatedDevice.IsShared) {
        throw "usbipd did not report the selected Epson USB device as shared."
    }
}
