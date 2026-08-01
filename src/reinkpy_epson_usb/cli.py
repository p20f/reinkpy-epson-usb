"""Command-line entry point."""

# SPDX-License-Identifier: AGPL-3.0-or-later

from __future__ import annotations

from collections.abc import Iterator, Sequence
from contextlib import contextmanager
from pathlib import Path
import argparse
import os
import stat
import sys
import tempfile

from . import UPSTREAM_COMMIT, __version__
from .config import (
    ConfigError,
    Settings,
    load_settings,
    override_settings,
    parse_interface,
    parse_usb_id,
)


class UnsafeLogDirectoryError(RuntimeError):
    """Raised before ReInkPy can write logs into a shared directory."""


def _product_argument(value: str) -> int:
    try:
        return parse_usb_id(value, "product ID")
    except ConfigError as exc:
        raise argparse.ArgumentTypeError(str(exc)) from exc


def _interface_argument(value: str) -> int:
    try:
        return parse_interface(value)
    except ConfigError as exc:
        raise argparse.ArgumentTypeError(str(exc)) from exc


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="reinkpy-epson-usb",
        description=(
            "Run ReInkPy with safe USB discovery for Epson printers."
        ),
    )
    parser.add_argument(
        "command",
        nargs="?",
        choices=("ui", "doctor", "models"),
        default="ui",
        help="ui (default), read-only doctor, or the pinned model catalogue",
    )
    parser.add_argument("--config", type=Path, help="alternate TOML configuration file")
    parser.add_argument(
        "--product-id",
        type=_product_argument,
        help="limit discovery to one four-digit Epson USB product ID",
    )
    parser.add_argument(
        "--interface",
        type=_interface_argument,
        help="force one USB interface number instead of automatic selection",
    )
    parser.add_argument(
        "--allow-model-mismatch",
        action="store_true",
        help=(
            "allow a manual model when autodetection is missing or different; "
            "unsafe unless independently verified"
        ),
    )
    parser.add_argument(
        "--logs-dir",
        type=Path,
        help="keep logs in this private directory; logs are temporary by default",
    )
    parser.add_argument(
        "--search",
        help="case-insensitive model-name filter used only by the models command",
    )
    parser.add_argument("--debug", action="store_true", help="enable detailed logging")
    parser.add_argument(
        "--version",
        action="version",
        version=f"%(prog)s {__version__} (ReInkPy {UPSTREAM_COMMIT})",
    )
    return parser


@contextmanager
def _working_directory(logs_dir: Path | None) -> Iterator[None]:
    previous = Path.cwd()
    if logs_dir is not None:
        target = logs_dir.expanduser().resolve()
        try:
            target.mkdir(mode=0o700, parents=True, exist_ok=True)
            if os.name == "posix" and stat.S_IMODE(target.stat().st_mode) & 0o077:
                raise UnsafeLogDirectoryError(
                    f"log directory {target} is accessible to other users; use chmod 700"
                )
            os.chdir(target)
        except UnsafeLogDirectoryError:
            raise
        except OSError as exc:
            raise UnsafeLogDirectoryError(
                f"cannot prepare log directory {target}: {exc}"
            ) from exc
        try:
            yield
        finally:
            os.chdir(previous)
        return

    with tempfile.TemporaryDirectory(prefix="reinkpy-epson-usb-") as directory:
        os.chdir(directory)
        try:
            yield
        finally:
            os.chdir(previous)


def _run_models(search: str | None) -> int:
    from reinkpy.epson import EpsonD4

    models = sorted(EpsonD4.list_models(), key=str.casefold)
    if search:
        needle = search.casefold()
        models = [model for model in models if needle in model.casefold()]
    for model in models:
        print(model)
    return 0 if models else 1


def _run_ui(settings: Settings, *, debug: bool) -> int:
    if hasattr(os, "geteuid") and os.geteuid() == 0:
        print("Error: do not run ReInkPy with sudo or as root.", file=sys.stderr)
        return 2
    if not sys.stdin.isatty() or not sys.stdout.isatty():
        print("Error: the UI requires an interactive terminal.", file=sys.stderr)
        return 2

    if debug:
        os.environ["LOGLEVEL"] = "DEBUG"
    if not os.environ.get("TERM") or os.environ.get("TERM") == "dumb":
        os.environ["TERM"] = "xterm-256color"

    with _working_directory(settings.logs_dir):
        from .backend import patch_reinkpy

        patch_reinkpy(settings)
        from reinkpy import ui

        ui.main()
    return 0


def main(argv: Sequence[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    if args.command == "models":
        if any(
            (
                args.config is not None,
                args.product_id is not None,
                args.interface is not None,
                args.allow_model_mismatch,
                args.logs_dir is not None,
                args.debug,
            )
        ):
            parser.error("models accepts only --search and --version options")
        return _run_models(args.search)
    if args.search is not None:
        parser.error("--search can be used only with the models command")

    try:
        settings = load_settings(args.config)
        settings = override_settings(
            settings,
            product_id=args.product_id,
            interface=args.interface,
            allow_model_mismatch=args.allow_model_mismatch,
            logs_dir=args.logs_dir,
            logs_dir_was_set=args.logs_dir is not None,
        )
    except ConfigError as exc:
        parser.error(str(exc))

    if args.command == "doctor":
        from .doctor import run_doctor

        return run_doctor(settings)

    if not sys.platform.startswith("linux"):
        print("Error: this USB wrapper supports Linux only.", file=sys.stderr)
        return 2
    try:
        return _run_ui(settings, debug=args.debug)
    except UnsafeLogDirectoryError as exc:
        print(f"Error: cannot use the log directory: {exc}", file=sys.stderr)
        return 2
    except KeyboardInterrupt:
        return 130
