# SPDX-License-Identifier: AGPL-3.0-or-later

from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from reinkpy_epson_usb.config import (
    ConfigError,
    Settings,
    default_config_path,
    load_settings,
    parse_boolean,
    parse_interface,
    parse_usb_id,
)


class ConfigTests(unittest.TestCase):
    def test_defaults_discover_any_epson_product_and_interface(self) -> None:
        self.assertEqual(Settings().usb_id, "04b8:*")
        self.assertEqual(Settings().interface_label, "auto")

    def test_usb_ids_are_hexadecimal(self) -> None:
        self.assertEqual(parse_usb_id("1185"), 0x1185)
        self.assertEqual(parse_usb_id("0x1234"), 0x1234)
        self.assertEqual(parse_usb_id(0x9999), 0x9999)

    def test_invalid_values_are_rejected(self) -> None:
        for value in ("", "1", "0x1", "12345", "zzzz", -1, 0x10000, True):
            with self.subTest(value=value), self.assertRaises(ConfigError):
                parse_usb_id(value)
        for value in (-1, 256, "not-a-number", True, 1.0, 1.9):
            with self.subTest(value=value), self.assertRaises(ConfigError):
                parse_interface(value)
        for value in (1, "maybe", None):
            with self.subTest(value=value), self.assertRaises(ConfigError):
                parse_boolean(value, "example")

    def test_toml_and_environment_precedence(self) -> None:
        with TemporaryDirectory() as directory:
            config = Path(directory) / "config.toml"
            config.write_text(
                '[usb]\nproduct_id="1185"\ninterface=3\n'
                '[safety]\nallow_model_mismatch=false\n',
                encoding="utf-8",
            )
            settings = load_settings(
                config,
                env={
                    "REINKPY_EPSON_USB_INTERFACE": "1",
                    "REINKPY_EPSON_USB_ALLOW_MODEL_MISMATCH": "yes",
                },
            )
        self.assertEqual(
            settings,
            Settings(
                product_id=0x1185,
                interface=1,
                allow_model_mismatch=True,
            ),
        )

    def test_explicit_missing_file_is_an_error(self) -> None:
        with self.assertRaises(ConfigError):
            load_settings(Path("does-not-exist.toml"), env={})

    def test_empty_xdg_config_home_is_unset_and_relative_is_rejected(self) -> None:
        with TemporaryDirectory() as directory:
            home = Path(directory)
            self.assertEqual(
                default_config_path({"HOME": str(home), "XDG_CONFIG_HOME": ""}),
                home / ".config" / "reinkpy-epson-usb" / "config.toml",
            )
            with self.assertRaises(ConfigError):
                default_config_path({"HOME": str(home), "XDG_CONFIG_HOME": "relative"})

    def test_logging_path_uses_supplied_home_and_must_be_absolute(self) -> None:
        with TemporaryDirectory() as directory:
            home = Path(directory)
            config = home / "config.toml"
            config.write_text('[logging]\ndirectory="~/logs"\n', encoding="utf-8")
            self.assertEqual(
                load_settings(config, env={"HOME": str(home)}).logs_dir,
                home / "logs",
            )
            config.write_text('[logging]\ndirectory="relative"\n', encoding="utf-8")
            with self.assertRaises(ConfigError):
                load_settings(config, env={"HOME": str(home)})

    def test_unknown_keys_are_rejected(self) -> None:
        with TemporaryDirectory() as directory:
            config = Path(directory) / "config.toml"
            config.write_text('[usb]\nvendor_id="04b8"\n', encoding="utf-8")
            with self.assertRaises(ConfigError):
                load_settings(config, env={})

    def test_toml_product_id_must_be_quoted_hexadecimal(self) -> None:
        with TemporaryDirectory() as directory:
            config = Path(directory) / "config.toml"
            config.write_text("[usb]\nproduct_id=1185\n", encoding="utf-8")
            with self.assertRaises(ConfigError):
                load_settings(config, env={})


if __name__ == "__main__":
    unittest.main()
