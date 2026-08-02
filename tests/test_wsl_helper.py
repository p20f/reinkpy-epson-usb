# SPDX-License-Identifier: AGPL-3.0-or-later

from pathlib import Path
import os
import shutil
import subprocess
import unittest


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts" / "run-wsl.sh"


def find_bash() -> str | None:
    discovered = shutil.which("bash")
    if discovered:
        return discovered
    if os.name == "nt":
        program_files = os.environ.get("ProgramFiles")
        if program_files:
            git_bash = Path(program_files) / "Git" / "bin" / "bash.exe"
            if git_bash.is_file():
                return str(git_bash)
    return None


BASH = find_bash()


def bash_environment() -> dict[str, str]:
    environment = os.environ.copy()
    if os.name == "nt" and BASH:
        git_usr_bin = Path(BASH).resolve().parents[1] / "usr" / "bin"
        if git_usr_bin.is_dir():
            environment["PATH"] = (
                f"{git_usr_bin}{os.pathsep}{environment.get('PATH', '')}"
            )
    return environment


class WslHelperTests(unittest.TestCase):
    def run_script(self, *arguments: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [BASH or "bash", str(SCRIPT), *arguments],
            cwd=ROOT,
            check=False,
            capture_output=True,
            env=bash_environment(),
            text=True,
        )

    @unittest.skipUnless(BASH, "Bash is required")
    def test_shell_syntax(self) -> None:
        result = subprocess.run(
            [BASH or "bash", "-n", str(SCRIPT)],
            cwd=ROOT,
            check=False,
            capture_output=True,
            env=bash_environment(),
            text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)

    @unittest.skipUnless(BASH, "Bash is required")
    def test_help_is_available_outside_wsl(self) -> None:
        result = self.run_script("--help")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Usage: ./scripts/run-wsl.sh", result.stdout)
        self.assertIn("--doctor", result.stdout)
        self.assertIn("--test", result.stdout)
        self.assertIn("--ensure-installed", result.stdout)
        self.assertIn("--serial", result.stdout)
        self.assertIn("--serial-sha256", result.stdout)
        self.assertIn("temporary access", result.stdout)
        self.assertIn("not the Windows usbipd BUSID", result.stdout)

    @unittest.skipUnless(BASH, "Bash is required")
    def test_invalid_product_is_rejected_before_platform_detection(self) -> None:
        result = self.run_script("--product-id", "185")
        self.assertEqual(result.returncode, 2)
        self.assertIn("exactly four hexadecimal digits", result.stderr)

    @unittest.skipUnless(BASH, "Bash is required")
    def test_unsafe_serial_is_rejected_before_platform_detection(self) -> None:
        result = self.run_script("--serial", "unsafe serial")
        self.assertEqual(result.returncode, 2)
        self.assertIn("1-128 letters", result.stderr)

    @unittest.skipUnless(BASH, "Bash is required")
    def test_invalid_serial_digest_is_rejected_before_platform_detection(self) -> None:
        result = self.run_script("--serial-sha256", "abcd")
        self.assertEqual(result.returncode, 2)
        self.assertIn("exactly 64 hexadecimal digits", result.stderr)

    def test_helper_uses_only_temporary_exact_node_access(self) -> None:
        contents = SCRIPT.read_text(encoding="utf-8")
        self.assertIn('EPSON_VENDOR_ID="04b8"', contents)
        self.assertIn("setfacl --restore", contents)
        self.assertIn('[[ -c "$node" && ! -L "$node" ]]', contents)
        self.assertNotIn("/etc/udev/rules.d", contents)
        self.assertNotIn('MODE="0666"', contents)
        self.assertNotIn("chmod o+", contents)
        self.assertNotIn('sudo -- "$launcher"', contents)
        self.assertIn('flock -n 7', contents)
        self.assertIn('$APP_NAME-usb-$selected_bus_id.lock', contents)
        self.assertGreaterEqual(contents.count("verify_selected_device"), 5)
        self.assertIn('"${vendor,,}" == "$EPSON_VENDOR_ID"', contents)
        self.assertIn(
            '"$node_fingerprint" == "$selected_node_fingerprint"',
            contents,
        )
        self.assertIn("the selected USB node was replaced", contents)
        self.assertIn("the USB node changed while its ACL was being restored", contents)

    def test_setup_installs_only_the_documented_ubuntu_dependencies(self) -> None:
        contents = SCRIPT.read_text(encoding="utf-8")
        self.assertIn(
            "sudo apt-get update && sudo apt-get install --yes "
            "python3 python3-venv git libusb-1.0-0 acl util-linux",
            contents,
        )
        self.assertIn("sudo -- apt-get update", contents)
        self.assertIn("sudo -- apt-get install --yes", contents)
        self.assertNotIn("apt-get upgrade", contents)
        self.assertNotIn("apt-get dist-upgrade", contents)
        self.assertIn(
            'XDG_RUNTIME_DIR="$runtime_directory" "$PROJECT_DIR/install.sh"',
            contents,
        )


if __name__ == "__main__":
    unittest.main()
