#Requires -Version 5.1
#Requires -RunAsAdministrator
# SPDX-License-Identifier: AGPL-3.0-or-later

<#
.SYNOPSIS
Stops sharing one exact Epson USB device with usbipd-win.

.DESCRIPTION
This elevated cleanup helper independently verifies the Epson vendor, exact bus
ID, and hashed live instance identity before it runs an exact-device unbind.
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
    throw "The USB device at bus ID '$BusId' changed before sharing could be removed. No device was modified."
}
if ($device.IsAttached) {
    throw "The selected Epson USB device is still attached. Detach it before removing persistent sharing."
}
if (-not $device.IsShared) {
    Write-Host "The selected Epson USB device is not persistently shared."
    return
}

if ($PSCmdlet.ShouldProcess("Epson USB device at bus ID $BusId", "Remove persistent usbipd sharing")) {
    & $usbipdCommand.Source unbind --busid $BusId
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        throw "usbipd unbind failed with exit code $exitCode."
    }

    $updatedJson = Get-ReInkPyUsbipdStateJson -UsbipdPath $usbipdCommand.Source
    $updatedDevice = Select-ReInkPyEpsonUsbDevice -StateJson $updatedJson -BusId $BusId
    if (-not (Test-ReInkPySameUsbDevice -Expected $device -Actual $updatedDevice)) {
        throw "The USB device at bus ID '$BusId' changed while sharing was being removed."
    }
    if ($updatedDevice.IsShared) {
        throw "usbipd still reports the selected Epson USB device as persistently shared."
    }
}
