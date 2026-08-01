"""Render narrowly scoped udev rules for individual Epson product IDs."""

# SPDX-License-Identifier: AGPL-3.0-or-later

from __future__ import annotations

from collections.abc import Sequence
import argparse

from .config import DEFAULT_VENDOR_ID, ConfigError, parse_usb_id


RULE_PREFIX = "70-reinkpy-epson-usb"
MANAGED_HEADER = "# Managed by reinkpy-epson-usb; schema=1"


def normalize_product_id(value: object) -> int:
    """Validate a product ID used in a root-owned filename and rule."""

    return parse_usb_id(value, "product ID")


def rule_filename(product_id: int) -> str:
    """Return the deterministic filename for an exact Epson USB product."""

    product_id = normalize_product_id(product_id)
    return f"{RULE_PREFIX}-{DEFAULT_VENDOR_ID:04x}-{product_id:04x}.rules"


def render_rule(product_id: int) -> str:
    """Render one exact, active-session-only Epson USB permission rule."""

    product_id = normalize_product_id(product_id)
    usb_id = f"{DEFAULT_VENDOR_ID:04x}:{product_id:04x}"
    return (
        f"{MANAGED_HEADER}; USB ID {usb_id}\n"
        'ACTION!="remove", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", '
        f'ATTR{{idVendor}}=="{DEFAULT_VENDOR_ID:04x}", '
        f'ATTR{{idProduct}}=="{product_id:04x}", '
        'MODE="0660", TAG+="uaccess"\n'
    )


def _product_argument(value: str) -> int:
    try:
        return normalize_product_id(value)
    except ConfigError as exc:
        raise argparse.ArgumentTypeError(str(exc)) from exc


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("product_id", type=_product_argument)
    parser.add_argument("--filename", action="store_true")
    args = parser.parse_args(argv)
    print(rule_filename(args.product_id) if args.filename else render_rule(args.product_id), end="")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
