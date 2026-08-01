"""Allow ``python -m reinkpy_epson_usb``."""

# SPDX-License-Identifier: AGPL-3.0-or-later

from .cli import main


if __name__ == "__main__":
    raise SystemExit(main())
