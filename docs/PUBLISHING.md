# Publishing `reinkpy-epson-usb` on GitHub

Use `reinkpy-epson-usb` as the repository and distribution name. The desktop
name is **ReInkPy for Epson USB**, the command is `reinkpy-epson-usb`, and the
Python import package is `reinkpy_epson_usb`.

## Pre-publication checklist

Before publishing:

1. Run the complete test suite and the same checks used by GitHub Actions.
2. Confirm the ReInkPy dependency uses a full commit hash, not a branch or tag.
3. Confirm `NOTICE` still names the canonical upstream source, mirror, pinned
   commit, copyright holders, and AGPL license.
4. Confirm the ET-4800 remains described as the only hardware-verified bundled
   profile unless another model has completed a documented hardware test.
5. Confirm `reinkpy-epson-usb models` is described as the pinned upstream
   database, not as a list of hardware-tested printers.
6. Confirm no static vendor-wide udev rule is present. The `udev` directory
   should document generated, exact `04b8:PRODUCT` rules.
7. Confirm the install and uninstall scripts retain executable file modes.
8. Run the legacy migration tests and confirm a former ET-4800-only
   installation cannot remain active beside the generic launcher.
9. Review the working tree for logs, printer serial numbers, EEPROM output,
   virtual environments, personal configuration, credentials, and local paths.
10. Run `tests/windows/Run-Tests.ps1` under both Windows PowerShell 5.1 and
    PowerShell 7, and parse every committed `.ps1` and `.psm1` file.
11. Confirm the Windows helper still selects one exact live Epson `04b8`
    device from `usbipd state` JSON, never uses force binding or broad detach,
    and returns devices attached by the current run to Windows during cleanup.
12. Keep the Windows/WSL transport marked as unverified on real hardware until
    a documented printer test has completed through that transport.

Do not commit generated files from `/etc/udev/rules.d`, even though normal
product-scoped rules do not include a serial number. The scripts must generate
those files only after an administrator selects or detects a product ID on the
target computer.

## Create or connect the Git repository

Create an empty GitHub repository named `reinkpy-epson-usb`, without an
automatically generated README or license.

If this directory is already a local Git repository, inspect it first:

```bash
git status
git log --oneline -1
```

Then add the URL supplied by GitHub and publish the main branch:

```bash
git remote add origin REPOSITORY_URL
git push -u origin main
```

If you received an archive without a `.git` directory, initialize it:

```bash
git init -b main
git add .
git update-index --chmod=+x install.sh uninstall.sh scripts/install-udev.sh \
  scripts/uninstall-udev.sh scripts/run-wsl.sh
git commit -m "Initial portable Epson USB launcher"
git remote add origin REPOSITORY_URL
git push -u origin main
```

## Release notes

Every release should state:

- the `reinkpy-epson-usb` version;
- the pinned ReInkPy commit;
- the tested Python, Linux distribution, Windows, WSL, and usbipd-win versions;
- which printer profiles were hardware-tested;
- any changes to discovery, interface selection, write safeguards, or udev rule
  generation;
- known limitations for untested models, firmware variants, USBGuard, remote
  sessions, and non-systemd systems.

Never describe every model in the pinned ReInkPy database as hardware-verified.
For a newly tested model, record at minimum its exact model name, USB product
ID, selected interface, firmware information when safely available, test date,
and the read/write operations actually exercised.

## Supply-chain updates

Treat an upstream commit change as a functional change, not a routine metadata
edit. Review the ReInkPy diff, regenerate dependency constraints when needed,
run unit and installation tests, and repeat hardware smoke tests before moving
a profile into the verified set.

Preserve GNU AGPL-3.0-or-later licensing and upstream attribution in source
archives, wheels, GitHub releases, and any redistributed installer bundle.
