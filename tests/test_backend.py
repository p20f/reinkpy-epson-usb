# SPDX-License-Identifier: AGPL-3.0-or-later

from types import SimpleNamespace
import unittest

from reinkpy_epson_usb.backend import (
    _close_probe_context,
    _unsafe_reset_names,
    make_interface_finder,
    probe_usb_devices,
)
from reinkpy_epson_usb.config import Settings


class FakeDevice:
    def __init__(self, product_id: int) -> None:
        self.idProduct = product_id


class FakeInterface:
    def __init__(
        self,
        number: int,
        alternate: int = 0,
        protocol: int = 2,
        class_code: int = 0x07,
    ) -> None:
        self.bInterfaceNumber = number
        self.bAlternateSetting = alternate
        self.bInterfaceProtocol = protocol
        self.bInterfaceClass = class_code


class FakeUsbIO:
    def __init__(self, endpoint_in, endpoint_out, interface, configuration, device) -> None:
        self.values = endpoint_in, endpoint_out, interface, configuration, device


class BackendTests(unittest.TestCase):
    def test_partial_probe_context_is_closed_and_reset(self) -> None:
        closed = []
        d4 = SimpleNamespace(
            _exit_stack=SimpleNamespace(close=lambda: closed.append(True)),
            _nctx=1,
        )
        device = SimpleNamespace(d4=d4)

        _close_probe_context(device)

        self.assertEqual(closed, [True])
        self.assertEqual(d4._nctx, 0)

    def test_verified_profile_selects_only_its_interface(self) -> None:
        calls = []
        preferred = FakeInterface(1, protocol=2)
        other = FakeInterface(3, protocol=4)
        device = FakeDevice(0x1185)

        def iter_interfaces(**filters):
            calls.append(filters)
            yield device, "config-a", other
            yield device, "config-b", preferred

        finder = make_interface_finder(
            Settings(), iter_interfaces, lambda interface: ("in", "out")
        )
        results = list(finder(FakeUsbIO))

        self.assertEqual(
            calls,
            [{"idVendor": 0x04B8, "idProduct": None, "bInterfaceNumber": None}],
        )
        self.assertEqual(len(results), 1)
        self.assertIs(results[0].values[2], preferred)

    def test_unknown_product_keeps_candidates_and_ranks_protocol_four_first(self) -> None:
        protocol_two = FakeInterface(2, protocol=2)
        protocol_four = FakeInterface(4, protocol=4)
        device = FakeDevice(0x9999)

        def iter_interfaces(**filters):
            del filters
            yield device, "config-a", protocol_two
            yield device, "config-b", protocol_four

        finder = make_interface_finder(
            Settings(), iter_interfaces, lambda interface: ("in", "out")
        )
        results = list(finder(FakeUsbIO))
        self.assertEqual(
            [result.values[2].bInterfaceNumber for result in results],
            [4, 2],
        )

    def test_explicit_product_and_interface_are_passed_exactly(self) -> None:
        calls = []

        def iter_interfaces(**filters):
            calls.append(filters)
            yield FakeDevice(0x1234), "config", FakeInterface(7)

        finder = make_interface_finder(
            Settings(product_id=0x1234, interface=7),
            iter_interfaces,
            lambda interface: ("in", "out"),
        )
        self.assertEqual(len(list(finder(FakeUsbIO))), 1)
        self.assertEqual(
            calls,
            [{"idVendor": 0x04B8, "idProduct": 0x1234, "bInterfaceNumber": 7}],
        )

    def test_finder_requires_bulk_endpoints_and_alternate_zero(self) -> None:
        device = FakeDevice(0x9999)

        def iter_interfaces(**filters):
            del filters
            yield device, "config", FakeInterface(1, alternate=1)
            yield device, "config", FakeInterface(2)
            yield device, "config", FakeInterface(3, class_code=0xFF)

        finder = make_interface_finder(
            Settings(),
            iter_interfaces,
            lambda interface: None if interface.bInterfaceNumber == 2 else ("in", "out"),
        )
        self.assertEqual(list(finder(FakeUsbIO)), [])

    def test_read_only_probe_skips_failures_and_always_cleans_up(self) -> None:
        cleaned = []

        class ProbedDevice:
            def __init__(self, value):
                self.value = value

            @property
            def brand(self):
                if self.value == "broken":
                    raise RuntimeError("read failed")
                return "EPSON" if self.value in {"EPSON", "nod4"} else self.value

            @property
            def epson(self):
                model = None if self.value == "nod4" else "Example"
                return SimpleNamespace(detected_model=model)

        results = probe_usb_devices(
            ["EPSON", "Other", "nod4", "broken"],
            ProbedDevice,
            cleanup=lambda device: cleaned.append(device.value),
        )
        self.assertEqual([device.value for device in results], ["EPSON"])
        self.assertEqual(cleaned, ["EPSON", "Other", "nod4", "broken"])

    def test_scalar_minimum_and_uncertain_entries_are_hidden(self) -> None:
        class Spec:
            mem = (
                {"desc": "Waste counter", "addr": [1, 2], "min": 20000},
                {"desc": "Unknown (?) counter", "addr": [3], "reset": [0]},
            )

            def get_mem(self, pattern):
                del pattern
                return {"desc": "All waste counters", "addr": [1, 2], "reset": [0, 0]}

        class Driver:
            spec = Spec()

            @staticmethod
            def _make_reset(**entry):
                return SimpleNamespace(__name__="reset_" + entry["desc"].replace(" ", "_"))

        names = _unsafe_reset_names(Driver())
        self.assertIn("reset_Waste_counter", names)
        self.assertIn("reset_Unknown_(?)_counter", names)
        self.assertIn("reset_All_waste_counters", names)


if __name__ == "__main__":
    unittest.main()
