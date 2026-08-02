# Windows with WSL 2

This is the simplest Windows workflow for occasional maintenance. The Epson
printer is temporarily attached to WSL 2, ReInkPy runs in Linux, and the helper
returns the printer to Windows when ReInkPy closes or an error occurs.

The workflow does not use Zadig, replace the Epson driver, force-bind a device,
or detach unrelated USB hardware.

## One-time Windows setup

1. Install WSL 2 with Ubuntu 24.04 from an Administrator PowerShell window:

   ```powershell
   wsl --install -d Ubuntu-24.04
   ```

   Restart Windows if requested, open Ubuntu, and create your Linux username and
   password.

2. Install usbipd-win:

   ```powershell
   winget install usbipd
   ```

3. Close and reopen PowerShell so `usbipd.exe` is available.

No custom USB driver is required.

The standard usbipd-win installation creates a Windows Firewall rule for local
subnets. Once a device is shared with `usbipd bind`, that sharing registration
survives reboots and can be offered to USB/IP clients allowed by the firewall.
This project does not change the firewall. For occasional maintenance, use the
`Unbind` cleanup action below when finished; alternatively, an administrator
can narrow the official usbipd firewall rule for the local network policy.

Python 3.11 or later is required. Ubuntu 24.04 is the recommended simple
choice; Debian 12 or later also qualifies. Ubuntu 22.04 provides Python 3.10
through its normal repositories and is therefore not supported by this
workflow. The helper refuses an older interpreter instead of replacing a
distribution's system Python.

## Run ReInkPy

Connect and power on one Epson USB printer. Close Epson utilities and allow the
Windows print queue to finish, then double-click:

```text
windows\Run-ReInkPy.cmd
```

On the first run:

- Windows may show one administrator approval prompt to share that exact Epson
  USB device with usbipd-win. Sharing is persistent, so later runs normally do
  not need administrator privileges.
- Ubuntu may ask for your Linux password. On Ubuntu or Debian, the WSL helper
  installs only these required packages when they are missing: `python3`,
  `python3-venv`, `git`, `libusb-1.0-0`, `acl`, and `util-linux`.
- ReInkPy is installed only for your WSL user in an isolated Python environment.

The printer is unavailable to Windows while the ReInkPy window is open. It is
detached automatically when the program exits, including after most errors.
Detaching returns the printer to Windows, but the one-time usbipd sharing entry
remains registered so the next run does not need administrator approval.
The launcher keeps its window open at the end so errors and cleanup status can
be read before pressing Enter.

For a one-off maintenance session, run `-Action Unbind` after closing ReInkPy.
The next session will ask for administrator approval again because the printer
is no longer shared.

## Useful options

Run read-only diagnostics:

```powershell
.\windows\Run-ReInkPy.cmd -Action Doctor
```

Test WSL discovery and temporary USB permissions without opening the UI:

```powershell
.\windows\Run-ReInkPy.cmd -Action Test
```

After updating the GitHub checkout, refresh the isolated WSL installation and
run the same non-interactive USB test:

```powershell
.\windows\Run-ReInkPy.cmd -Action Update
```

Normal UI and diagnostic runs use the existing installation and install it only
when it is missing; they do not reinstall it every time.

Use a specific WSL 2 distribution:

```powershell
.\windows\Run-ReInkPy.cmd -Distribution Ubuntu-24.04
```

If more than one Epson printer is connected, the helper refuses to guess and
lists the safe choices. Re-run it with one exact Windows bus ID:

```powershell
.\windows\Run-ReInkPy.cmd -BusId 3-2
```

Preview every ownership-changing operation without performing it:

```powershell
.\windows\Run-ReInkPy.ps1 -WhatIf
```

Leaving a printer attached is optional and explicit:

```powershell
.\windows\Run-ReInkPy.cmd -KeepAttached
```

`KeepAttached` is honored only after a successful action. An error always
triggers exact-device detach so a temporary WSL ACL cannot remain active.

Return that exact Epson printer to Windows later:

```powershell
.\windows\Run-ReInkPy.cmd -Action Detach
```

Use `-BusId` with the detach action when multiple Epson devices are connected.

To detach the exact printer and also remove its persistent usbipd sharing entry:

```powershell
.\windows\Run-ReInkPy.cmd -Action Unbind
```

This cleanup action asks for administrator approval and independently verifies
the live Epson device identity before running an exact-bus unbind. It never uses
a broad unbind operation.

## Remove the WSL user installation

First run the `Unbind` action above. Then open the same WSL distribution used
by the launcher, change to this repository directory under `/mnt/c`, and run:

```bash
./uninstall.sh
```

This preserves configuration and saved logs. Use `./uninstall.sh --purge` only
when those managed files are no longer needed. Afterward, the repository
checkout can be removed from Windows normally.

## Troubleshooting

- If WSL is not version 2, list distributions with `wsl --list --verbose`, then
  convert one with `wsl --set-version <DistributionName> 2`.
- Update the WSL kernel with `wsl --update` if usbipd reports that USB/IP is not
  supported.
- Non-Ubuntu/Debian distributions must provide equivalent dependencies through
  their own package manager; the helper prints the exact missing commands.
- If a previous session was interrupted, run with `-Action Detach`. The helper
  verifies the Epson vendor, product, bus ID, and live device identity before it
  detaches anything.
- Normal actions refuse printers that were already attached by another process,
  and a per-device lock prevents two launcher windows from using the same
  printer concurrently.
- A pre-existing forced usbipd binding is rejected because detach alone may not
  restore the Windows printer driver. Use `-Action Unbind` to remove that exact
  sharing entry before continuing.

The USB serial, when Windows exposes a safe one, is hashed in memory. Only its
SHA-256 digest is passed to WSL for the live selection check; the raw serial is
not printed, stored, or placed in another process's command line.
