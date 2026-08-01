"""Read-only Linux and USB diagnostics."""

# SPDX-License-Identifier: AGPL-3.0-or-later

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
import os
import shutil
import sys

from .backend import interface_matches_policy
from .config import Settings
from .udev import render_rule, rule_filename


SYSFS_USB_ROOT = Path("/sys/bus/usb/devices")
USB_DEV_ROOT = Path("/dev/bus/usb")
UDEV_RULES_DIR = Path("/etc/udev/rules.d")


@dataclass(frozen=True)
class InterfaceInfo:
    number: int | None
    class_code: int | None
    protocol: int | None
    alternate_setting: int | None


@dataclass(frozen=True)
class UsbDeviceInfo:
    product_id: int
    product_name: str
    bus_number: int
    device_number: int
    node: Path
    readable_and_writable: bool
    interfaces: tuple[InterfaceInfo, ...]


def _read_text(path: Path) -> str | None:
    try:
        return path.read_text(encoding="ascii").strip()
    except (OSError, UnicodeError):
        return None


def _read_int(path: Path, base: int = 10) -> int | None:
    value = _read_text(path)
    if value is None:
        return None
    try:
        return int(value, base)
    except ValueError:
        return None


def _safe_label(value: str | None, fallback: str) -> str:
    if not value:
        return fallback
    cleaned = " ".join(value.replace("\x00", " ").split())
    cleaned = "".join(character for character in cleaned if character.isprintable())
    return cleaned[:120] or fallback


def discover_usb_devices(
    settings: Settings,
    *,
    sysfs_root: Path = SYSFS_USB_ROOT,
    dev_root: Path = USB_DEV_ROOT,
    access_check: Callable[[Path, int], bool] = os.access,
) -> list[UsbDeviceInfo]:
    """Discover matching devices without storing dynamic bus addresses."""

    if not sysfs_root.is_dir():
        return []

    entries = sorted(sysfs_root.iterdir(), key=lambda item: item.name)
    devices: list[UsbDeviceInfo] = []
    for path in entries:
        if ":" in path.name or not path.is_dir():
            continue
        vendor_id = _read_int(path / "idVendor", 16)
        product_id = _read_int(path / "idProduct", 16)
        if vendor_id != settings.vendor_id or product_id is None:
            continue
        if settings.product_id is not None and product_id != settings.product_id:
            continue

        bus_number = _read_int(path / "busnum")
        device_number = _read_int(path / "devnum")
        if bus_number is None or device_number is None:
            continue

        interfaces: list[InterfaceInfo] = []
        prefix = f"{path.name}:"
        for interface_path in entries:
            if not interface_path.name.startswith(prefix) or not interface_path.is_dir():
                continue
            interfaces.append(
                InterfaceInfo(
                    number=_read_int(interface_path / "bInterfaceNumber", 16),
                    class_code=_read_int(interface_path / "bInterfaceClass", 16),
                    protocol=_read_int(interface_path / "bInterfaceProtocol", 16),
                    alternate_setting=_read_int(
                        interface_path / "bAlternateSetting", 16
                    ),
                )
            )

        node = dev_root / f"{bus_number:03d}" / f"{device_number:03d}"
        product_name = _safe_label(
            _read_text(path / "product"),
            "Epson USB printer",
        )
        devices.append(
            UsbDeviceInfo(
                product_id=product_id,
                product_name=product_name,
                bus_number=bus_number,
                device_number=device_number,
                node=node,
                readable_and_writable=access_check(node, os.R_OK | os.W_OK),
                interfaces=tuple(interfaces),
            )
        )
    return devices


def _libusb_available() -> tuple[bool, str]:
    try:
        from reinkpy.usb import AVAILABLE
    except Exception as exc:  # pragma: no cover - depends on the host installation
        return False, str(exc)
    return bool(AVAILABLE), "available" if AVAILABLE else "no backend found"


def _selected_interface_candidates(
    settings: Settings,
) -> tuple[frozenset[tuple[int, int, int, int]], str]:
    try:
        from .backend import usable_interface_keys

        candidates = usable_interface_keys(settings)
    except Exception as exc:  # pragma: no cover - depends on host USB state
        return frozenset(), str(exc)
    if not candidates:
        return (
            frozenset(),
            "no interface passed the read-only D4 identification probe",
        )
    return (
        candidates,
        f"{len(candidates)} interface candidate(s) passed read-only D4 identification",
    )


def _rule_status(product_id: int, rules_dir: Path = UDEV_RULES_DIR) -> tuple[str, Path]:
    """Classify the exact generated udev rule without following symlinks."""

    rule_path = rules_dir / rule_filename(product_id)
    if not rule_path.exists() and not rule_path.is_symlink():
        return "missing", rule_path
    if rule_path.is_symlink() or not rule_path.is_file():
        return "different", rule_path
    try:
        contents = rule_path.read_text(encoding="utf-8")
    except (OSError, UnicodeError):
        return "different", rule_path
    status = "exact" if contents == render_rule(product_id) else "different"
    return status, rule_path


def run_doctor(
    settings: Settings,
    *,
    platform_name: str | None = None,
    effective_uid: int | None = None,
    backend_check: Callable[[], tuple[bool, str]] = _libusb_available,
    interface_probe: Callable[
        [Settings],
        tuple[frozenset[tuple[int, int, int, int]], str],
    ] = _selected_interface_candidates,
    device_discovery: Callable[[Settings], list[UsbDeviceInfo]] = discover_usb_devices,
    rule_check: Callable[[int], tuple[str, Path]] = _rule_status,
) -> int:
    """Print diagnostics and return zero only when a selected printer is usable."""

    print("ReInkPy for Epson USB — read-only diagnostics")
    print(f"USB filter: {settings.usb_id}; interface: {settings.interface_label}")

    platform_name = sys.platform if platform_name is None else platform_name
    if not platform_name.startswith("linux"):
        print("[ERROR] This wrapper supports Linux only.")
        return 1
    print("[OK] Linux system")

    if effective_uid is None and hasattr(os, "geteuid"):
        effective_uid = os.geteuid()
    if effective_uid == 0:
        print("[ERROR] Run doctor as a regular user, without sudo.")
        return 1

    backend_ok, backend_message = backend_check()
    print(f"[{'OK' if backend_ok else 'ERROR'}] libusb backend: {backend_message}")

    interface_candidates, interface_message = interface_probe(settings)
    interface_ok = bool(interface_candidates)
    print(
        f"[{'OK' if interface_ok else 'ERROR'}] USB and D4 identification: "
        f"{interface_message}"
    )

    if shutil.which("usbguard"):
        print("[WARNING] USBGuard is installed and its policy may block the printer.")
    if not os.environ.get("XDG_SESSION_ID"):
        print("[WARNING] No desktop session detected; uaccess may not apply over SSH.")

    devices = device_discovery(settings)
    if not devices:
        print("[ERROR] No matching powered-on Epson USB device was found.")
        return 1

    usable = False
    authorization_safe = True
    for index, device in enumerate(devices, start=1):
        usb_id = f"{settings.vendor_id:04x}:{device.product_id:04x}"
        access = "read/write" if device.readable_and_writable else "permission denied"
        print(f"[INFO] Device {index}: {device.product_name} ({usb_id}); access: {access}")

        rule_status, rule_path = rule_check(device.product_id)
        if rule_status == "exact":
            print(f"[OK] Exact udev rule present: {rule_path}")
        elif rule_status == "different":
            authorization_safe = False
            print(
                f"[WARNING] A different or unsafe file occupies the expected "
                f"udev rule path: {rule_path}"
            )
        else:
            print(f"[WARNING] Exact udev rule is not installed for {usb_id}.")

        policy_matches = [
            interface
            for interface in device.interfaces
            if interface.number is not None
            and interface.class_code == 0x07
            and interface_matches_policy(
                settings,
                product_id=device.product_id,
                number=interface.number,
                class_code=interface.class_code,
                alternate_setting=(
                    -1
                    if interface.alternate_setting is None
                    else interface.alternate_setting
                ),
                protocol=interface.protocol,
            )
        ]
        selected = [
            interface
            for interface in policy_matches
            if (
                device.bus_number,
                device.device_number,
                device.product_id,
                interface.number,
            )
            in interface_candidates
        ]
        if selected:
            numbers = ", ".join(f"{item.number:02d}" for item in selected)
            print(f"[OK] Usable printer interface candidate(s): {numbers}")
        elif policy_matches:
            print(
                "[ERROR] Matching printer interface(s) do not expose usable "
                "bulk IN/OUT endpoints."
            )
        else:
            print("[ERROR] No printer interface matches the current selection policy.")
        usable = usable or (device.readable_and_writable and bool(selected))

    if backend_ok and interface_ok and usable and authorization_safe:
        print("[OK] Checks passed; you can start reinkpy-epson-usb")
        return 0

    print("[ERROR] Fix the reported problems before starting the UI.")
    return 1
