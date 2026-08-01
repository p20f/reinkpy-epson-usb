"""Adapter around ReInkPy's currently unstable USB discovery API."""

# SPDX-License-Identifier: AGPL-3.0-or-later

from __future__ import annotations

from collections.abc import Callable, Iterable, Iterator
from typing import Any
import logging
import re

from .config import Settings
from .profiles import profile_for_product


_log = logging.getLogger(__name__)


def interface_matches_policy(
    settings: Settings,
    *,
    product_id: int | None,
    number: int,
    class_code: int | None,
    alternate_setting: int,
    protocol: int | None,
) -> bool:
    """Apply explicit filters or a bundled hardware-tested preference."""

    del protocol
    if class_code != 0x07 or alternate_setting != 0:
        return False
    if settings.interface is not None:
        return number == settings.interface
    profile = profile_for_product(product_id)
    return profile is None or number == profile.interface


def _interface_priority(interface: Any) -> tuple[int, int]:
    protocol = int(getattr(interface, "bInterfaceProtocol", -1))
    number = int(interface.bInterfaceNumber)
    return (0 if protocol == 0x04 else 1, number)


def iter_selected_interfaces(
    settings: Settings,
    iter_interfaces: Callable[..., Iterator[tuple[Any, Any, Any]]],
    get_bulk_io: Callable[[Any], tuple[Any, Any] | None],
) -> Iterator[tuple[Any, Any, Any, tuple[Any, Any]]]:
    """Yield usable Epson printer interfaces in deterministic probe order."""

    candidates = iter_interfaces(
        idVendor=settings.vendor_id,
        idProduct=settings.product_id,
        bInterfaceNumber=settings.interface,
    )
    selected: list[tuple[Any, Any, Any, tuple[Any, Any]]] = []
    for device, configuration, interface in candidates:
        endpoints = get_bulk_io(interface)
        if not endpoints:
            continue
        if interface_matches_policy(
            settings,
            product_id=int(getattr(device, "idProduct", 0)),
            number=int(interface.bInterfaceNumber),
            class_code=int(getattr(interface, "bInterfaceClass", -1)),
            alternate_setting=int(interface.bAlternateSetting),
            protocol=int(getattr(interface, "bInterfaceProtocol", -1)),
        ):
            selected.append((device, configuration, interface, endpoints))

    selected.sort(key=lambda item: _interface_priority(item[2]))
    yield from selected


def make_interface_finder(
    settings: Settings,
    iter_interfaces: Callable[..., Iterator[tuple[Any, Any, Any]]],
    get_bulk_io: Callable[[Any], tuple[Any, Any] | None],
) -> Callable[..., Iterator[Any]]:
    """Build a ``UsbIO.ifind`` replacement constrained to Epson USB."""

    def find_selected(cls: type[Any]) -> Iterator[Any]:
        for device, configuration, interface, endpoints in iter_selected_interfaces(
            settings, iter_interfaces, get_bulk_io
        ):
            yield cls(*endpoints, interface, configuration, device)

    return find_selected


def usable_interface_keys(settings: Settings) -> frozenset[tuple[int, int, int, int]]:
    """Return keys for interfaces that pass the UI's read-only D4 probe."""

    from reinkpy import UsbDevice
    from reinkpy.usb import UsbIO, get_bulk_io, iter_interfaces

    usb_interfaces = [
        UsbIO(*endpoints, interface, configuration, device)
        for device, configuration, interface, endpoints in iter_selected_interfaces(
            settings, iter_interfaces, get_bulk_io
        )
    ]
    devices = probe_usb_devices(usb_interfaces, UsbDevice)
    keys: set[tuple[int, int, int, int]] = set()
    for device in devices:
        usb_io = device.io
        values = (
            getattr(usb_io.dev, "bus", None),
            getattr(usb_io.dev, "address", None),
            getattr(usb_io.dev, "idProduct", None),
            getattr(usb_io.ifc, "bInterfaceNumber", None),
        )
        if all(isinstance(value, int) for value in values):
            keys.add(tuple(values))
    return frozenset(keys)


def _close_probe_context(device: Any) -> None:
    """Close a partially entered upstream D4 context after every probe."""

    d4 = getattr(device, "__dict__", {}).get("d4")
    stack = getattr(d4, "_exit_stack", None)
    if stack is None:
        return
    try:
        stack.close()
    except Exception:
        _log.exception("Failed to close a partially entered USB probe")
    finally:
        d4._nctx = 0


def probe_usb_devices(
    usb_interfaces: Iterable[Any],
    device_factory: Callable[[Any], Any],
    cleanup: Callable[[Any], None] = _close_probe_context,
) -> list[Any]:
    """Keep only interfaces that answer as Epson printers without writing."""

    devices: list[Any] = []
    for usb_interface in usb_interfaces:
        device = device_factory(usb_interface)
        accepted = False
        try:
            brand = device.brand or ""
            if "epson" not in brand.casefold():
                _log.warning("Ignoring a printer interface reporting brand %r", brand)
            else:
                reported_model = device.epson.detected_model
                accepted = bool(reported_model)
                if not accepted:
                    _log.warning(
                        "Ignoring an Epson printer interface that did not answer "
                        "the read-only D4 identification probe"
                    )
        except Exception:
            _log.exception("Ignoring a printer interface that failed the read-only probe")
        finally:
            cleanup(device)
        if accepted:
            devices.append(device)
    return devices


def _unsafe_reset_names(driver: Any) -> set[str]:
    unsafe_entries = []
    for entry in driver.spec.mem:
        scalar_minimum = (
            "min" in entry
            and "reset" not in entry
            and not isinstance(entry["min"], (list, tuple))
        )
        uncertain = "(?)" in entry.get("desc", "")
        if scalar_minimum or uncertain:
            unsafe_entries.append(entry)

    names = {driver._make_reset(**entry).__name__ for entry in unsafe_entries}
    for pattern in ("waste counter", "platen pad counter"):
        if any(re.search(pattern, entry.get("desc", ""), re.I) for entry in unsafe_entries):
            merged = driver.spec.get_mem(pattern)
            if merged:
                names.add(driver._make_reset(**merged).__name__)
    return names


def patch_epson_safety(*, allow_model_mismatch: bool) -> None:
    """Hide known-broken writes and prevent stale or mismatched model specs."""

    from reinkpy.epson import Epson, Spec

    original_dir = getattr(Epson, "_reinkpy_epson_usb_original_dir", Epson.__dir__)
    original_configure = getattr(
        Epson,
        "_reinkpy_epson_usb_original_configure",
        Epson.configure,
    )
    Epson._reinkpy_epson_usb_original_dir = original_dir
    Epson._reinkpy_epson_usb_original_configure = original_configure

    def safe_dir(self: Any) -> Iterator[str]:
        unsafe = _unsafe_reset_names(self)
        for name in original_dir(self):
            if name == "do_rw":
                continue
            if name.startswith("do_reset_") and (
                not self.spec.wkey or name in unsafe
            ):
                continue
            yield name

    def safe_configure(self: Any, name: str | bool = True) -> Any:
        self.spec = Spec()
        result = original_configure(self, name)
        detected = result.detected_model
        selected = result.spec.model
        if not allow_model_mismatch and selected and selected != detected:
            _log.error(
                "Refusing model %r because automatic detection returned %r. "
                "Use --allow-model-mismatch only after verifying the exact model.",
                selected,
                detected,
            )
            result.spec = Spec()
        return result

    Epson.__dir__ = safe_dir
    Epson.configure = safe_configure


def patch_reinkpy(settings: Settings) -> Any:
    """Restrict ReInkPy discovery to validated Epson PyUSB interfaces."""

    import reinkpy
    from reinkpy.usb import UsbIO, get_bulk_io, iter_interfaces

    patch_epson_safety(allow_model_mismatch=settings.allow_model_mismatch)
    UsbIO.ifind = classmethod(
        make_interface_finder(settings, iter_interfaces, get_bulk_io)
    )

    def find_usb_only(cls: type[Any], timeout: float = 5) -> list[Any]:
        del cls, timeout
        devices = probe_usb_devices(UsbIO.ifind(), reinkpy.UsbDevice)
        _log.info(
            "Found %d Epson USB device(s) matching %s, interface %s",
            len(devices),
            settings.usb_id,
            settings.interface_label,
        )
        return devices

    reinkpy.Device.find = classmethod(find_usb_only)
    return reinkpy
