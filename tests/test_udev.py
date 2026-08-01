# SPDX-License-Identifier: AGPL-3.0-or-later

import unittest

from reinkpy_epson_usb.config import ConfigError
from reinkpy_epson_usb.udev import normalize_product_id, render_rule, rule_filename


class UdevRuleTests(unittest.TestCase):
    def test_rule_is_exact_and_not_vendor_wide(self) -> None:
        rule = render_rule(0x1234)
        self.assertIn('ATTR{idVendor}=="04b8"', rule)
        self.assertIn('ATTR{idProduct}=="1234"', rule)
        self.assertIn('MODE="0660"', rule)
        self.assertIn('TAG+="uaccess"', rule)
        self.assertNotIn("OWNER=", rule)
        self.assertNotIn("GROUP=", rule)
        self.assertNotIn("serial", rule.casefold())

    def test_filename_is_deterministic(self) -> None:
        self.assertEqual(
            rule_filename(0x1234),
            "70-reinkpy-epson-usb-04b8-1234.rules",
        )

    def test_invalid_product_id_is_rejected(self) -> None:
        for value in ("", "12345", "zzzz", -1, 0x10000, True):
            with self.subTest(value=value), self.assertRaises(ConfigError):
                normalize_product_id(value)


if __name__ == "__main__":
    unittest.main()
