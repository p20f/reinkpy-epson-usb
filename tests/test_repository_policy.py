# SPDX-License-Identifier: AGPL-3.0-or-later

from pathlib import Path
import re
import unittest

from reinkpy_epson_usb.udev import render_rule


ROOT = Path(__file__).resolve().parents[1]


class RepositoryPolicyTests(unittest.TestCase):
    def _read_files(self, paths) -> str:
        text_extensions = {
            ".md",
            ".py",
            ".rules",
            ".sh",
            ".ps1",
            ".psm1",
            ".cmd",
            ".toml",
            ".txt",
            ".yml",
            "",
        }
        return "\n".join(
            path.read_text(encoding="utf-8")
            for path in paths
            if path.is_file()
            and path.suffix in text_extensions
            and ".git" not in path.parts
            and "__pycache__" not in path.parts
            and not any(part.endswith(".egg-info") for part in path.parts)
            and path.name != "LICENSE"
        )

    def test_no_machine_specific_fragments(self) -> None:
        contents = self._read_files(ROOT.rglob("*")).casefold()
        forbidden_patterns = (
            r"/dev/bus/usb/\d{3}/\d{3}",
            r"/home/[a-z_][a-z0-9._-]*/",
            r"[a-z]:[\\/]users[\\/][^\\/\s]+[\\/]",
            r"\bserial(?:_number)?\s*(?:=|\s)\s*[\"'][a-z0-9]{8,}[\"']",
        )
        for pattern in forbidden_patterns:
            with self.subTest(pattern=pattern):
                self.assertIsNone(re.search(pattern, contents))

    def test_executable_code_has_no_unsafe_shortcuts(self) -> None:
        executable_paths = [
            *ROOT.glob("*.sh"),
            *(ROOT / "scripts").rglob("*"),
            *(ROOT / "src").rglob("*"),
            *(ROOT / "windows").rglob("*"),
        ]
        contents = self._read_files(executable_paths).casefold()
        forbidden_literals = (
            'mode="0666"',
            "sudo pip",
            "usbguard allow",
            "systemctl stop cups",
            "attr{serial}",
        )
        for fragment in forbidden_literals:
            with self.subTest(fragment=fragment):
                self.assertNotIn(fragment, contents)

        wsl_helper = ROOT / "scripts" / "run-wsl.sh"
        for path in executable_paths:
            if (
                not path.is_file()
                or path == wsl_helper
                or "__pycache__" in path.parts
                or any(part.endswith(".egg-info") for part in path.parts)
                or path.suffix not in {"", ".sh", ".py", ".ps1", ".psm1", ".cmd"}
            ):
                continue
            with self.subTest(path=path.relative_to(ROOT)):
                self.assertNotIn(
                    "setfacl",
                    path.read_text(encoding="utf-8").casefold(),
                )

        wsl_contents = wsl_helper.read_text(encoding="utf-8")
        self.assertIn('[[ -c "$node" && ! -L "$node" ]]', wsl_contents)
        self.assertIn('setfacl -m "u:$UID:rw" -- "$selected_node"', wsl_contents)
        self.assertIn('setfacl --restore="$acl_backup"', wsl_contents)

    def test_old_identity_is_limited_to_strict_legacy_cleanup(self) -> None:
        legacy_distribution = "reinkpy" + "-et4800"
        legacy_import = "reinkpy" + "_et4800"
        allowed_distribution_files = {
            Path(".github/workflows/ci.yml"),
            Path("README.md"),
            Path("docs/PUBLISHING.md"),
            Path("docs/TROUBLESHOOTING.md"),
            Path("install.sh"),
            Path("scripts/remove-legacy-user-installation.sh"),
            Path("scripts/uninstall-udev.sh"),
            Path("udev/README.md"),
        }
        found_distribution_files = set()
        for path in ROOT.rglob("*"):
            if not path.is_file() or ".git" in path.parts:
                continue
            if "__pycache__" in path.parts or any(
                part.endswith(".egg-info") for part in path.parts
            ):
                continue
            if path.suffix not in {
                ".md",
                ".py",
                ".sh",
                ".ps1",
                ".psm1",
                ".cmd",
                ".toml",
                ".yml",
                "",
            }:
                continue
            contents = path.read_text(encoding="utf-8").casefold()
            relative = path.relative_to(ROOT)
            if legacy_distribution in contents:
                found_distribution_files.add(relative)
            self.assertNotIn(legacy_import, contents, str(relative))
        self.assertTrue(found_distribution_files)
        self.assertLessEqual(found_distribution_files, allowed_distribution_files)

    def test_no_static_udev_rule_is_committed(self) -> None:
        self.assertEqual(list(ROOT.rglob("*.rules")), [])

    def test_only_the_generic_import_package_is_discoverable(self) -> None:
        package_directories = sorted(
            path.name
            for path in (ROOT / "src").iterdir()
            if path.is_dir() and not path.name.endswith(".egg-info")
        )
        self.assertEqual(package_directories, ["reinkpy_epson_usb"])

    def test_upstream_and_runtime_dependencies_are_pinned(self) -> None:
        pyproject = (ROOT / "pyproject.toml").read_text(encoding="utf-8")
        self.assertIn("48f172762556fcab5cb9feec08465904cf5d51c9", pyproject)
        self.assertNotIn("reinkpy.git@main", pyproject)

        constraints = (ROOT / "constraints.txt").read_text(encoding="utf-8")
        pins = [
            line.strip()
            for line in constraints.splitlines()
            if line.strip() and not line.lstrip().startswith("#")
        ]
        self.assertTrue(pins)
        self.assertTrue(all("==" in pin for pin in pins))

    def test_install_and_uninstall_share_an_exclusive_session_lock(self) -> None:
        for name in ("install.sh", "uninstall.sh"):
            script = (ROOT / name).read_text(encoding="utf-8")
            with self.subTest(script=name):
                self.assertIn('APP_NAME="reinkpy-epson-usb"', script)
                self.assertIn('exec 9>>"$LOCK_FILE"', script)
                self.assertIn("flock -n 9", script)
                self.assertIn("umask 077", script)

    def test_generated_udev_rule_is_narrow(self) -> None:
        rule = render_rule(0x1185)
        self.assertIn('ATTR{idVendor}=="04b8"', rule)
        self.assertIn('ATTR{idProduct}=="1185"', rule)
        self.assertIn('MODE="0660"', rule)
        self.assertIn('TAG+="uaccess"', rule)


if __name__ == "__main__":
    unittest.main()
