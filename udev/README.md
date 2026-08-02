# Generated udev rules

`reinkpy-epson-usb` does not ship a static udev rule. In particular, it does
not install a vendor-wide rule for Epson USB vendor ID `04b8`.

These persistent rules are for direct Linux installations only. The supported
Windows workflow uses a temporary ACL inside WSL2 and must not install a udev
rule; see [the Windows guide](../windows/README.md).

A vendor-wide rule would grant the active user raw USB access to every Epson
device using that vendor ID, including devices and product families that were
not selected for ReInkPy. Instead, the administrative scripts generate one
rule for each deliberately detected or supplied product ID.

## Install product-scoped rules

Connect and power on the printer, then run from the repository root:

```bash
sudo ./scripts/install-udev.sh
```

Without arguments, the script detects connected Epson USB devices that expose
a printer-class interface. It generates one exact rule for each distinct
product ID it finds.

To authorize independently verified product IDs instead, repeat
`--product-id` as needed:

```bash
sudo ./scripts/install-udev.sh --product-id 1185
sudo ./scripts/install-udev.sh --product-id 1185 --product-id 1234
```

Each value must contain exactly four hexadecimal digits. The vendor is always
Epson `04b8`. Product strings and serial numbers read from USB are treated as
untrusted display information and are never interpolated into rule syntax or
filenames.

The script validates every selected target before changing any rule and moves
each completed file atomically into the rules directory. It refuses symlinks,
non-regular targets, and conflicting content unless the administrator
explicitly supplies `--replace`.

Generated files use deterministic names of this form:

```text
/etc/udev/rules.d/70-reinkpy-epson-usb-04b8-PRODUCT.rules
```

A generated rule is equivalent to:

```udev
# Managed by reinkpy-epson-usb; exact Epson USB product authorization
ACTION!="remove", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="04b8", ATTR{idProduct}=="PRODUCT", MODE="0660", TAG+="uaccess"
```

`PRODUCT` is replaced with the validated lowercase hexadecimal product ID.
The `70-` prefix places the `uaccess` tag before systemd's usual
`73-seat-late.rules` processing. `MODE="0660"` avoids world-writable raw USB
access, while `TAG+="uaccess"` lets systemd-logind manage an ACL for the active
local session.

Disconnect and reconnect affected printers after installing or removing a
rule.

## Security boundary

A product-scoped rule:

- does not contain a username, serial number, USB bus number, device number, or
  physical port;
- does not grant access to every Epson product;
- does grant access to every connected device presenting the authorized
  `04b8:PRODUCT` ID;
- cannot authenticate hardware or prevent a device from spoofing that ID;
- depends on udev and systemd-logind with an active local seat.

The rule only grants transport access. It does not establish that the model is
present in the pinned ReInkPy database, that the firmware is compatible, or
that a reset is safe. The launcher performs separate model and interface
selection.

Do not replace generated rules with `MODE="0666"`, `OWNER=`, a shared group,
or a vendor-wide `ATTR{idVendor}=="04b8"` rule. USBGuard, when installed, has an
independent policy that this project does not modify.

## Remove product-scoped rules

Remove one product authorization:

```bash
sudo ./scripts/uninstall-udev.sh --product-id 1185
```

Remove all rules that the script recognizes as managed by this project:

```bash
sudo ./scripts/uninstall-udev.sh --all
```

Remove only the recognized rule from the former ET-4800-only release:

```bash
sudo ./scripts/uninstall-udev.sh --legacy
```

`--all` is intentionally limited to this project's marked files. It does not
remove all Epson rules or all udev rules. It includes the exact rule format
created by the former `reinkpy-et4800` release so upgrades do not leave raw USB
authorization behind. The removal script refuses to treat an unrelated or
administrator-modified file as safely managed unless the administrator
deliberately includes it in the selected scope and supplies `--force` after
inspection.
