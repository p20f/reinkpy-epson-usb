"""Smoke-test the pinned ReInkPy API without touching USB hardware."""

# SPDX-License-Identifier: AGPL-3.0-or-later

from reinkpy import Device, UsbDevice, ui
from reinkpy.epson import EpsonD4, Spec
from reinkpy.usb import UsbIO, get_bulk_io, iter_interfaces

from reinkpy_epson_usb.backend import (
    make_interface_finder,
    patch_epson_safety,
    patch_reinkpy,
)
from reinkpy_epson_usb.config import Settings


assert callable(Device.find)
assert callable(ui.main)
assert callable(get_bulk_io)
assert callable(iter_interfaces)
models = set(EpsonD4.list_models())
assert len(models) == 1588
assert "ET-4800" in models

finder = make_interface_finder(Settings(), lambda **filters: iter(()), get_bulk_io)
assert list(finder(UsbIO)) == []
assert UsbDevice is not None

patched = patch_reinkpy(Settings())
assert patched.Device.find.__func__.__module__ == "reinkpy_epson_usb.backend"
assert patched.usb.UsbIO.ifind.__func__.__module__ == "reinkpy_epson_usb.backend"

driver = object.__new__(EpsonD4)
driver.spec = Spec(wkey=None, mem=())
operation_names = dir(driver)
assert "do_status" in operation_names
assert "do_rw" not in operation_names
assert not any(name.startswith("do_reset_") for name in operation_names)

min_only_driver = object.__new__(EpsonD4)
min_only_driver.spec = Spec(
    wkey=b"12345678",
    mem=(
        {
            "desc": "Waste counter",
            "addr": [0x0C, 0x0D],
            "min": 20000,
        },
    ),
)
assert not any(name.startswith("do_reset_") for name in dir(min_only_driver))

matching_driver = object.__new__(EpsonD4)
matching_driver.__dict__["info"] = {"MDL": "ET-4800 Series"}
matching_driver.spec = Spec()
matching_driver.configure("ET-4800")
assert matching_driver.spec.model == "ET-4800"

mismatched_driver = object.__new__(EpsonD4)
mismatched_driver.__dict__["info"] = {"MDL": "ET-2810 Series"}
mismatched_driver.spec = Spec()
mismatched_driver.configure("ET-4800")
assert mismatched_driver.spec.model is None

unidentified_driver = object.__new__(EpsonD4)
unidentified_driver.__dict__["info"] = {}
unidentified_driver.spec = Spec()
unidentified_driver.configure("ET-4800")
assert unidentified_driver.spec.model is None

patch_epson_safety(allow_model_mismatch=True)
override_driver = object.__new__(EpsonD4)
override_driver.__dict__["info"] = {"MDL": "ET-2810 Series"}
override_driver.spec = Spec()
override_driver.configure("ET-4800")
assert override_driver.spec.model == "ET-4800"

print("Pinned ReInkPy API, catalogue, and safety patches: OK")
