# SPDX-License-Identifier: AGPL-3.0-or-later

from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path
from tempfile import TemporaryDirectory
import os
import unittest

from reinkpy_epson_usb.config import Settings
from reinkpy_epson_usb.doctor import (
    InterfaceInfo,
    UsbDeviceInfo,
    _rule_status,
    discover_usb_devices,
    run_doctor,
)
from reinkpy_epson_usb.udev import render_rule, rule_filename


class DoctorDiscoveryTests(unittest.TestCase):
    def _write(self, path: Path, value: str) -> None:
        path.write_text(value, encoding="ascii")

    @unittest.skipIf(os.name == "nt", "Linux sysfs interface names contain a colon")
    def test_discovers_all_matching_epson_products(self) -> None:
        with TemporaryDirectory() as directory:
            root = Path(directory) / "sys"
            dev = Path(directory) / "dev"
            root.mkdir()

            printer = root / "1-2"
            printer.mkdir()
            self._write(printer / "idVendor", "04b8\n")
            self._write(printer / "idProduct", "9999\n")
            self._write(printer / "busnum", "1\n")
            self._write(printer / "devnum", "6\n")
            self._write(printer / "product", "Example Epson Series\n")

            interface = root / "1-2:1.2"
            interface.mkdir()
            self._write(interface / "bInterfaceNumber", "02\n")
            self._write(interface / "bInterfaceClass", "07\n")
            self._write(interface / "bInterfaceProtocol", "04\n")
            self._write(interface / "bAlternateSetting", "00\n")

            other = root / "2-1"
            other.mkdir()
            self._write(other / "idVendor", "1234\n")
            self._write(other / "idProduct", "5678\n")

            devices = discover_usb_devices(
                Settings(),
                sysfs_root=root,
                dev_root=dev,
                access_check=lambda path, mode: path == dev / "001" / "006" and mode != 0,
            )

        self.assertEqual(len(devices), 1)
        self.assertEqual(devices[0].product_id, 0x9999)
        self.assertEqual(devices[0].product_name, "Example Epson Series")
        self.assertTrue(devices[0].readable_and_writable)
        self.assertEqual(devices[0].interfaces[0].number, 2)
        self.assertEqual(devices[0].interfaces[0].protocol, 4)

    def test_missing_sysfs_is_empty(self) -> None:
        devices = discover_usb_devices(
            Settings(),
            sysfs_root=Path("definitely-missing-sysfs"),
        )
        self.assertEqual(devices, [])

    def test_udev_rule_status_requires_exact_generated_content(self) -> None:
        with TemporaryDirectory() as directory:
            rules_dir = Path(directory)
            status, target = _rule_status(0x1185, rules_dir)
            self.assertEqual(status, "missing")

            target.write_text("unrelated rule\n", encoding="utf-8")
            self.assertEqual(_rule_status(0x1185, rules_dir)[0], "different")

            target.write_text(render_rule(0x1185), encoding="utf-8")
            self.assertEqual(target.name, rule_filename(0x1185))
            self.assertEqual(_rule_status(0x1185, rules_dir)[0], "exact")

    def test_doctor_rejects_interface_the_backend_cannot_use(self) -> None:
        device = UsbDeviceInfo(
            product_id=0x9999,
            product_name="Example Epson Series",
            bus_number=1,
            device_number=1,
            node=Path("unused-device-node"),
            readable_and_writable=True,
            interfaces=(
                InterfaceInfo(
                    number=2,
                    class_code=0x07,
                    protocol=4,
                    alternate_setting=0,
                ),
            ),
        )
        output = StringIO()
        with redirect_stdout(output):
            result = run_doctor(
                Settings(),
                platform_name="linux",
                effective_uid=1000,
                backend_check=lambda: (True, "available"),
                interface_probe=lambda settings: (frozenset(), "bulk endpoints missing"),
                device_discovery=lambda settings: [device],
            )

        self.assertEqual(result, 1)
        self.assertIn("bulk endpoints missing", output.getvalue())

    def test_doctor_does_not_mix_candidates_from_different_devices(self) -> None:
        device = UsbDeviceInfo(
            product_id=0x9999,
            product_name="Example Epson Series",
            bus_number=1,
            device_number=1,
            node=Path("unused-device-node"),
            readable_and_writable=True,
            interfaces=(
                InterfaceInfo(
                    number=2,
                    class_code=0x07,
                    protocol=4,
                    alternate_setting=0,
                ),
            ),
        )
        other_device_key = frozenset({(1, 2, 0x9999, 2)})
        output = StringIO()
        with redirect_stdout(output):
            result = run_doctor(
                Settings(),
                platform_name="linux",
                effective_uid=1000,
                backend_check=lambda: (True, "available"),
                interface_probe=lambda settings: (
                    other_device_key,
                    "one candidate on another device",
                ),
                device_discovery=lambda settings: [device],
            )

        self.assertEqual(result, 1)
        self.assertIn("do not expose usable bulk", output.getvalue())

    def test_doctor_fails_for_an_unsafe_expected_rule_file(self) -> None:
        device = UsbDeviceInfo(
            product_id=0x9999,
            product_name="Example Epson Series",
            bus_number=1,
            device_number=1,
            node=Path("unused-device-node"),
            readable_and_writable=True,
            interfaces=(
                InterfaceInfo(
                    number=2,
                    class_code=0x07,
                    protocol=4,
                    alternate_setting=0,
                ),
            ),
        )
        key = frozenset({(1, 1, 0x9999, 2)})
        output = StringIO()
        with redirect_stdout(output):
            result = run_doctor(
                Settings(),
                platform_name="linux",
                effective_uid=1000,
                backend_check=lambda: (True, "available"),
                interface_probe=lambda settings: (key, "identified"),
                device_discovery=lambda settings: [device],
                rule_check=lambda product_id: (
                    "different",
                    Path("unsafe-generated-rule.rules"),
                ),
            )

        self.assertEqual(result, 1)
        self.assertIn("different or unsafe", output.getvalue())

    def test_doctor_rejects_root_before_permission_checks(self) -> None:
        output = StringIO()
        with redirect_stdout(output):
            result = run_doctor(
                Settings(),
                platform_name="linux",
                effective_uid=0,
                backend_check=lambda: self.fail("backend check must not run as root"),
                interface_probe=lambda settings: self.fail("USB probe must not run as root"),
                device_discovery=lambda settings: self.fail("discovery must not run as root"),
            )

        self.assertEqual(result, 1)
        self.assertIn("without sudo", output.getvalue())


if __name__ == "__main__":
    unittest.main()
