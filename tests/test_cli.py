# SPDX-License-Identifier: AGPL-3.0-or-later

from pathlib import Path
from tempfile import TemporaryDirectory
import os
import unittest

from reinkpy_epson_usb.cli import (
    UnsafeLogDirectoryError,
    _working_directory,
    build_parser,
)


class CliTests(unittest.TestCase):
    def test_default_command_is_ui(self) -> None:
        self.assertEqual(build_parser().parse_args([]).command, "ui")

    def test_usb_overrides_can_precede_command(self) -> None:
        args = build_parser().parse_args(
            ["--product-id", "1234", "--interface", "7", "doctor"]
        )
        self.assertEqual(args.command, "doctor")
        self.assertEqual(args.product_id, 0x1234)
        self.assertEqual(args.interface, 7)

    def test_models_command_accepts_search(self) -> None:
        args = build_parser().parse_args(["models", "--search", "workforce"])
        self.assertEqual(args.command, "models")
        self.assertEqual(args.search, "workforce")

    def test_models_command_rejects_usb_options(self) -> None:
        from reinkpy_epson_usb.cli import main

        with self.assertRaises(SystemExit):
            main(["models", "--interface", "1"])

    def test_temporary_working_directory_is_removed(self) -> None:
        previous = Path.cwd()
        with _working_directory(None):
            temporary = Path.cwd()
            self.assertNotEqual(temporary, previous)
            (temporary / "logs").mkdir()
        self.assertEqual(Path.cwd(), previous)
        self.assertFalse(temporary.exists())

    def test_persistent_log_directory_is_kept(self) -> None:
        with TemporaryDirectory() as directory:
            target = Path(directory) / "saved logs"
            with _working_directory(target):
                self.assertEqual(Path.cwd(), target.resolve())
            self.assertTrue(target.is_dir())

    @unittest.skipUnless(os.name == "posix", "POSIX permission bits required")
    def test_shared_log_directory_is_rejected(self) -> None:
        with TemporaryDirectory() as directory:
            target = Path(directory) / "shared-logs"
            target.mkdir(mode=0o755)
            target.chmod(0o755)
            with self.assertRaises(UnsafeLogDirectoryError):
                with _working_directory(target):
                    pass


if __name__ == "__main__":
    unittest.main()
