# Safety before any reset or write

This software can communicate with a printer's EEPROM. Treat every operation
whose UI label includes `reset` or `write` as potentially destructive.

## Before writing

1. Inspect, clean, or replace the physical waste-ink pads or maintenance box.
   A counter reset does not service the physical ink system.
2. Confirm that the device displayed by the UI is the printer you intend to
   modify, especially when multiple Epson printers are connected.
3. Confirm the exact detected model. Do not choose a similar model to bypass a
   failed or unknown detection result.
4. Run `reinkpy-epson-usb doctor` on Linux, or the Windows helper's Doctor
   action, and resolve every relevant error.
5. Use available status and read-only operations before any write.
6. Preserve a private debug log when investigating new hardware or firmware.
7. Keep the printer powered and the USB cable connected for the entire write.
8. Read the final UI confirmation and cancel if the model or operation is not
   exactly what you intended.

## What “supported” means

`reinkpy-epson-usb models` lists model definitions in the database shipped by
the pinned ReInkPy revision. It does not report which printers this project has
physically tested.

The only hardware-verified bundled profile is currently:

- Epson ET-4800
- USB ID `04b8:1185`
- printer interface `1`

All other database-listed models are unverified by this project. Their USB
descriptors, interface layout, firmware behavior, and EEPROM operations may
differ. Automatic product and interface discovery reduces configuration
mistakes but cannot prove that a write is safe.

The launcher uses the pinned ReInkPy model database without duplicating or
altering its EEPROM keys and addresses. Do not guess EEPROM addresses or force
a different model definition.

By default, the launcher removes all write operations when automatic model
detection is missing or differs from a manually selected model. The advanced
`--allow-model-mismatch` option disables that protection. Use it only after an
independent hardware investigation confirms that the reported name and the
selected database entry use the same EEPROM layout; it is not a routine way to
make an unsupported printer work.

## USB authorization boundary

Never run the launcher or ReInkPy UI with `sudo`. The generated udev rules use
`TAG+="uaccess"` to grant the active local session access to an exact Epson USB
product ID.

Each product-scoped rule authorizes every connected device presenting the same
`04b8:PRODUCT` ID. It does not authenticate a serial number and it cannot
protect against a device spoofing that ID. This is narrower than authorizing
all Epson USB devices, but it is still raw USB access and should be granted only
for products the administrator has deliberately selected.

Do not replace the generated rules with `MODE="0666"`, a vendor-wide `04b8`
rule, a hard-coded owner, or an unrelated shared group.

### Windows through WSL2

The Windows helper uses the machine-readable `usbipd state` output and accepts
only a live device whose instance ID contains Epson vendor ID `04b8`. It binds
and attaches by the selected Windows bus ID, never by a vendor-wide hardware
ID. It does not use `usbipd bind --force`, replace the Epson driver, invoke
Zadig, or attach every USB device.

While attached to WSL, the selected printer is unavailable to Windows. The
helper detaches that same bus ID in a `finally` block. A power cycle or physical
disconnect may remove the USB/IP device before cleanup; this is safe, and the
printer should enumerate normally in Windows when it is reconnected.

The initial `usbipd bind` registers persistent sharing for that exact device,
which avoids another administrator prompt on later runs. It does not keep the
printer attached. The Windows `Unbind` action verifies the live identity,
detaches it if necessary, and removes only that sharing entry.

The standard usbipd-win installation permits its service through Windows
Firewall on local subnets. A persistently shared device may therefore be
offered to USB/IP clients allowed by that firewall. This project does not
modify firewall policy. Use the exact-device `Unbind` action after occasional
maintenance, or have an administrator narrow the usbipd firewall rule.

Inside WSL, the helper grants the regular WSL user access only to the selected
live `/dev/bus/usb` node. It records and restores the node's previous ACL. The
node and its temporary ACL disappear automatically if the printer disconnects.
The ReInkPy UI still runs as the regular user, never through `sudo`.

The Windows launcher holds a machine-wide exact-device mutex, and the WSL
helper holds a second exact-device lock for the lifetime of the UI. Concurrent
maintenance sessions for the same printer are refused.

## Multiple printers and interfaces

Disconnect printers that are not involved in the operation when practical.
An explicit `--product-id` narrows discovery to a product type; it does not
distinguish two physical printers with the same product ID.

On Windows, the outer helper makes the user choose one exact `usbipd` bus ID
and passes a live product ID. When Windows exposes a safe serial token, only
its SHA-256 digest crosses into the WSL process; the raw serial is neither
printed nor stored by the helper. Disconnect unused Epson printers whenever
the identity shown by Windows or the ReInkPy UI remains ambiguous.

The UI presents every matching printer or interface as a separate candidate.
Use `--product-id` or `--interface` only after reviewing `doctor` output, and
confirm the intended target in the UI. Forcing an interface is a diagnostic
override, not evidence that the selected interface or model is safe to write.

## Logs and reports

Logs can contain printer model, serial, USB topology, or protocol data. Store
preserved logs in a private directory, inspect them before sharing, and redact
printer serial numbers and other identifying information from bug reports.

If a write fails or is interrupted, stop. Do not repeatedly retry, power-cycle
mid-operation, or experiment with a nearby model definition. Preserve the log
and report the exact operation and detected model to the upstream project.
