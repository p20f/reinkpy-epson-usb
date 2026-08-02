# Troubleshooting

Start with the read-only diagnostic command:

```bash
reinkpy-epson-usb doctor
```

On Windows, use the wrapper so USB attachment and cleanup are handled for you:

```powershell
.\windows\Run-ReInkPy.cmd -Action Doctor
```

For WSL setup, attachment, and persistent-sharing cleanup, see the
[Windows guide](../windows/README.md).

## No Epson printer is detected

- Power on the printer and connect it directly by USB.
- Avoid an unconfigured virtual machine, container, hub, or dock while testing.
- Confirm that the device exposes Epson vendor ID `04b8` and at least one USB
  printer-class interface.
- Disconnect and reconnect the cable after installing a udev rule.
- If automatic selection remains ambiguous, rerun `doctor` with the product ID
  shown by the diagnostic output.

The launcher can use dynamic bus and device numbers while scanning the current
session, but it never saves or requires those numbers. They can change after
every reconnect.

## The udev installer detects no product IDs

With a printer connected, run:

```bash
sudo ./scripts/install-udev.sh
```

Automatic rule generation considers connected Epson devices that expose a
printer-class USB interface. If the printer is not fully enumerated or its
descriptor layout is unusual, supply a product ID you have independently
verified:

```bash
sudo ./scripts/install-udev.sh --product-id 1185
```

The value must be exactly four hexadecimal digits. Supplying a product ID
authorizes that `04b8:PRODUCT` pair; it does not prove the printer model is in
the ReInkPy database or hardware-tested.

## Permission denied

The generated `uaccess` rule applies to the user in the active local desktop
session. It may not grant access in an SSH session, container, background
service, or system without systemd-logind.

Check for a generated file named like:

```text
/etc/udev/rules.d/70-reinkpy-epson-usb-04b8-PRODUCT.rules
```

Then disconnect and reconnect the printer. Do not run
`sudo reinkpy-epson-usb`, do not broaden the mode to `0666`, and do not add a
vendor-wide rule.

If USBGuard is installed, its policy is independent of udev and can still
block the printer. This project reports that condition but never changes
USBGuard policy. Ask the computer administrator to authorize the device under
the existing policy.

## Product or interface selection is ambiguous

Run:

```bash
reinkpy-epson-usb doctor
```

Then narrow the application scan with one or both overrides:

```bash
reinkpy-epson-usb --product-id 1185 doctor
reinkpy-epson-usb --product-id 1185 --interface 1 doctor
```

The ET-4800 profile is verified as `04b8:1185`, interface `1`. Do not copy
those values to another printer merely because its marketing name is similar.
For unverified hardware, an override only selects a candidate; it does not
certify EEPROM compatibility.

## More than one printer is connected

Review every device shown by `doctor` and the UI. `--product-id` separates
different product types, but two units with the same product ID still share
that filter. Disconnect the unit that must not be modified if the UI cannot
make the target unambiguous.

The udev rule is product-scoped, so every identical `04b8:PRODUCT` device is
accessible to the active local session while connected.

## Device or resource busy

Close print dialogs, scanner tools, and other applications using the device.
ReInkPy may temporarily detach the kernel driver from the selected interface
and reattach it when the operation closes.

The launcher does not stop CUPS automatically. Do not copy service commands
from another distribution without checking which units exist on the current
computer. If an administrator deliberately suspends a print service, restore
it immediately after testing.

## A model is absent from `models`

`reinkpy-epson-usb models` reads the model database from the pinned ReInkPy
revision. If the exact model is absent, this launcher does not support write or
reset operations for it. Do not choose a nearby model or guess an EEPROM
layout.

Check whether a newer upstream ReInkPy revision adds the model, but do not
change the pinned commit casually. An upstream update requires code review,
tests, and hardware validation before publication.

## A model is listed but does not work

A database entry is not a hardware-test result. Regional variants, firmware,
USB interfaces, and endpoint layouts can differ. Preserve a debug log, remove
serial numbers or other identifying data, and report the exact model, product
ID, interface candidates, firmware information when safely available, and the
read-only operation that failed.

Do not proceed to reset or write after a failed identification or read-only
probe.

## The UI opens but keys do not work

Run the command in an interactive terminal. The UI uses `Tab`, `Shift+Tab`,
the arrow keys, `Space`, `Enter`, and `Esc`; a mouse is not required. Redirected
input cannot control the terminal UI reliably.

## `reinkpy-epson-usb: command not found`

The launcher is installed in `~/.local/bin` by default. Start a new login
session or add that directory to your shell's `PATH`. You can also use the full
path printed by `install.sh` or open **ReInkPy for Epson USB** from the desktop
application menu.

## A former ET-4800-only installation is detected

The generic installer refuses to coexist with the former `reinkpy-et4800`
launcher or udev rule. From the current repository, run:

```bash
./scripts/remove-legacy-user-installation.sh
sudo ./scripts/uninstall-udev.sh --legacy
```

The user-space cleanup preserves former configuration and logs unless
`--purge` is supplied. If either script reports unrecognized or modified
content, inspect it instead of forcing removal blindly.

## Preserve a debug log

Set a private log directory in `~/.config/reinkpy-epson-usb/config.toml` using
the example configuration, then run:

```bash
reinkpy-epson-usb --debug
```

Without a configured persistent directory, logs are temporary. Inspect and
redact a log before sharing it.

## Remove a generated udev rule

Remove one exact product rule:

```bash
sudo ./scripts/uninstall-udev.sh --product-id 1185
```

Or remove all rules recognized as managed by this project:

```bash
sudo ./scripts/uninstall-udev.sh --all
```

Reconnect affected printers afterward. The script does not modify USBGuard,
CUPS, group membership, manually created ACLs, or unrelated udev rules.
