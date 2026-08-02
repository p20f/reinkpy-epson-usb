# reinkpy-epson-usb

`reinkpy-epson-usb` is a portable workflow for using
[ReInkPy](https://codeberg.org/atufi/reinkpy) with Epson printers connected by
USB. It runs directly on Linux and on Windows through WSL2 and `usbipd-win`.
The desktop application is named **ReInkPy for Epson USB**, the command is
`reinkpy-epson-usb`, and the Python package is `reinkpy_epson_usb`.

The launcher discovers the USB product and printer interface automatically.
It constrains ReInkPy to Epson's USB vendor ID (`04b8`) and only offers models
present in the database bundled with the pinned ReInkPy revision. No username,
printer serial number, USB bus number, or dynamic device number is built into
the project.

> [!CAUTION]
> Resetting a counter does not clean or replace a printer's physical waste-ink
> pads or maintenance box. Service the physical waste-ink system first. A
> wrong model, interface, EEPROM layout, or interrupted write can damage the
> printer.

## Support status

- Linux scope: regular desktop sessions with udev, systemd-logind, Python 3.11
  or later, and libusb.
- Windows scope: Windows 11 with WSL2, Ubuntu 24.04 or Debian 12 or later, and
  current `usbipd-win`. The printer is attached to WSL only for the maintenance
  session and is returned to Windows when the helper exits.
- Model scope: Epson USB printers whose exact model is present in the pinned
  ReInkPy model database. Run `reinkpy-epson-usb models` to inspect that list.
- Hardware-verified profile: Epson ET-4800, USB ID `04b8:1185`, interface `1`.
- Other listed models: database-supported by the pinned upstream code, but not
  hardware-tested by this project. A database entry is not a compatibility or
  safety guarantee for every firmware or regional variant.
- The ET-4800 profile was hardware-tested on native Linux. The Windows/WSL
  transport still requires a real-hardware confirmation before it can be
  described as hardware-verified.
- Native Windows USB access, macOS, Docker or Windows containers, and
  headless-only sessions are outside this launcher's supported setup.

The Linux launcher does not alter USBGuard, user groups, CUPS, or kernel
modules. The application must not run as root. On Linux, administrative access
is used only by the separate udev scripts. On Windows, the helper requests
elevation only when `usbipd-win` must bind the exact Epson device. Inside WSL,
it grants the regular WSL user a temporary ACL on that one live USB node and
restores the previous ACL when the application exits.

## Windows quick start

The Windows workflow does not replace the Epson driver with WinUSB or use
Zadig. It temporarily lends one selected Epson USB device to WSL2. While it is
attached, Windows cannot print to or scan from that device; after detachment,
the normal Windows driver can use it again.

The one-time usbipd sharing registration is persistent and the standard
usbipd-win firewall rule covers local subnets. For occasional maintenance,
remove the exact sharing entry afterward with the documented `Unbind` action.

Install WSL2 with Ubuntu, complete Ubuntu's first-run user setup, and update
WSL:

```powershell
wsl --install -d Ubuntu-24.04
wsl --update
```

Open Ubuntu once and create its Linux username and password before continuing.

Install the official `usbipd-win` package:

```powershell
winget install usbipd
```

Download or clone this repository, then double-click:

```text
windows\Run-ReInkPy.cmd
```

The helper identifies only devices whose live Windows instance ID contains
Epson vendor ID `04b8`. If more than one Epson is connected, it requires an
explicit selection. On the first run it installs the documented Ubuntu
packages when missing, installs the application for the WSL user, attaches
that exact device, opens the terminal UI, and detaches the device in a
`finally` cleanup path. Later runs reuse the isolated installation.

See [windows/README.md](windows/README.md) for prerequisites, command-line
options, cleanup, and troubleshooting.

## Linux system requirements

Install the normal packages for your distribution. The application installer
does not install system packages.

Arch Linux:

```bash
sudo pacman -S --needed python python-pip git libusb util-linux
```

Debian or Ubuntu:

```bash
sudo apt install python3 python3-venv python3-pip git libusb-1.0-0 udev util-linux
```

Fedora:

```bash
sudo dnf install python3 python3-pip git libusb1 systemd-udev util-linux
```

## Install directly on Linux

Download or clone this repository, enter its directory, and run the user-space
installer without `sudo`:

```bash
./install.sh
```

The installer:

- creates an isolated Python environment under
  `~/.local/share/reinkpy-epson-usb` by default;
- installs the pinned ReInkPy revision and the tested runtime versions from
  `constraints.txt`;
- checks the UI, PyUSB, and libusb backend;
- creates `~/.local/bin/reinkpy-epson-usb` and the **ReInkPy for Epson USB**
  desktop entry;
- never grants USB access or starts the UI as root.

XDG base-directory variables are honored where applicable. Ensure
`~/.local/bin` is on your `PATH` when using the command directly.

## Authorize connected printer products on Linux

This repository deliberately does not ship a vendor-wide udev rule. A rule
matching every `04b8` device would grant raw USB access to Epson devices that
were never selected for ReInkPy.

Connect and power on the printer, then run:

```bash
sudo ./scripts/install-udev.sh
```

With no product arguments, the script detects connected Epson USB devices that
expose a printer-class interface and generates one exact udev rule for each
detected product ID. Review the detected IDs printed by the script.

If detection is not possible, or you want to authorize a known set explicitly,
pass each four-digit hexadecimal product ID separately:

```bash
sudo ./scripts/install-udev.sh --product-id 1185
sudo ./scripts/install-udev.sh --product-id 1185 --product-id 1234
```

The vendor remains Epson `04b8`. Each generated rule matches one exact
`04b8:PRODUCT` pair, uses `MODE="0660"` and `TAG+="uaccess"`, and grants access
only to the active local session. It does not contain a serial number or
dynamic USB path. See [udev/README.md](udev/README.md) for the rule model and
its security boundary.

Disconnect and reconnect the printer after installing a rule.

## Check the setup and start the UI

The diagnostics are read-only:

```bash
reinkpy-epson-usb doctor
```

To list the model names available in the pinned ReInkPy database:

```bash
reinkpy-epson-usb models
```

To start the UI, run the command with no subcommand:

```bash
reinkpy-epson-usb
```

You can also open **ReInkPy for Epson USB** from the desktop application menu.
The terminal UI uses `Tab`, `Shift+Tab`, the arrow keys, `Space`, `Enter`, and
`Esc`.

The ReInkPy UI asks for confirmation before write operations. Installation,
`models`, `doctor`, and ordinary startup never reset a counter automatically.

## Automatic selection and overrides

The default vendor is Epson `04b8`. Product ID and interface are automatic:

- a verified bundled profile is preferred when one matches;
- otherwise the launcher considers Epson USB printer-class interfaces that
  pass a read-only ReInkPy D4 identification probe;
- every matching printer or interface is shown as a separate UI candidate, so
  the user must select the intended target rather than relying on an arbitrary
  first match.

Use explicit overrides for diagnostics or to narrow an understood ambiguity:

```bash
reinkpy-epson-usb --product-id 1185 doctor
reinkpy-epson-usb --product-id 1185 --interface 1 doctor
reinkpy-epson-usb --product-id 1185 --interface 1
```

`--product-id` and `--interface` affect application discovery only. They do not
install a udev rule and do not establish that a model is safe to write. The
detected model must still exist in the pinned ReInkPy database.

To keep configuration between runs, copy `config.example.toml` to:

```text
~/.config/reinkpy-epson-usb/config.toml
```

Command-line options take precedence over the configuration file. By default,
logs are written to a private temporary directory and removed when the launcher
closes normally. A configured log directory preserves them and should remain
private because logs may include printer-identifying information.

## Update

### One-time migration from the former ET-4800-only release

If this computer has the former `reinkpy-et4800` installation, remove its
active launcher and exact udev rule before installing the generic application:

```bash
./scripts/remove-legacy-user-installation.sh
sudo ./scripts/uninstall-udev.sh --legacy
```

The first command preserves the former configuration and logs by default; add
`--purge` only if they are no longer needed. Both commands verify the former
project's exact markers or rule content and refuse unrecognized paths. The new
installer also detects these active legacy components and stops with cleanup
instructions instead of leaving two launchers or USB rules active.

### Updating this generic release

After updating the repository checkout, run:

```bash
./install.sh
```

The new user-space installation is checked before it becomes active. Re-run
the udev installer only when authorizing a new product ID or when its documented
rule format changes.

On Windows, update the repository checkout and then run:

```powershell
.\windows\Run-ReInkPy.cmd -Action Update
```

This refreshes the isolated WSL installation, tests the selected Epson USB
connection, and returns the printer to Windows.

## Uninstall

On a direct Linux installation, remove the user-space application without
`sudo`:

```bash
./uninstall.sh
```

Configuration and preserved logs remain by default. To remove the managed
user data as well:

```bash
./uninstall.sh --purge
```

System-wide udev rules are managed separately. Remove one exact Epson product
authorization with:

```bash
sudo ./scripts/uninstall-udev.sh --product-id 1185
```

Remove every rule created and recognized by this project's udev installer
with:

```bash
sudo ./scripts/uninstall-udev.sh --all
```

`--all` does not mean all udev rules or all Epson rules on the computer. The
script only selects its product-scoped filenames and the recognized former
ET-4800-only rule. It refuses to silently remove an administrator-modified or
unrelated file. A deliberately selected project filename with different
contents is removed only when the administrator also passes `--force` after
inspecting it.

On Windows, `usbipd-win` sharing is persistent even though attachment to WSL
is temporary. To detach the selected printer and remove only its verified
sharing entry, run:

```powershell
.\windows\Run-ReInkPy.cmd -Action Unbind
```

See [windows/README.md](windows/README.md) for Windows cleanup details.

## Troubleshooting and safety

Start with:

```bash
reinkpy-epson-usb doctor
```

Then consult:

- [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)
- [docs/SAFETY.md](docs/SAFETY.md)
- [windows/README.md](windows/README.md) for Windows and WSL2

## Upstream dependency and license

ReInkPy is not copied into this repository. It is installed from the GitHub
mirror at full commit `48f172762556fcab5cb9feec08465904cf5d51c9`, the
upstream revision used by this project. The canonical source is hosted on
Codeberg. Attribution and pinning details are recorded in [NOTICE](NOTICE).

`constraints.txt` pins the runtime dependency versions tested with that
revision. Build tools and hosted CI images can still change, so this project
does not claim bit-for-bit reproducible builds over time.

This launcher is distributed under GNU AGPL-3.0-or-later, matching ReInkPy.
See [LICENSE](LICENSE). Epson is a trademark of Seiko Epson Corporation. This
project is not affiliated with, endorsed by, or supported by Epson.

## Publishing on GitHub

The release and repository checklist is in
[docs/PUBLISHING.md](docs/PUBLISHING.md).
