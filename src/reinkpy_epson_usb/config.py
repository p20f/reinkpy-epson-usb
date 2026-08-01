"""Configuration loading and validation."""

# SPDX-License-Identifier: AGPL-3.0-or-later

from __future__ import annotations

from dataclasses import dataclass, replace
from pathlib import Path
from typing import Mapping
import os
import tomllib


DEFAULT_VENDOR_ID = 0x04B8


class ConfigError(ValueError):
    """Raised when configuration is missing or invalid."""


@dataclass(frozen=True)
class Settings:
    vendor_id: int = DEFAULT_VENDOR_ID
    product_id: int | None = None
    interface: int | None = None
    allow_model_mismatch: bool = False
    logs_dir: Path | None = None

    @property
    def usb_id(self) -> str:
        product = "*" if self.product_id is None else f"{self.product_id:04x}"
        return f"{self.vendor_id:04x}:{product}"

    @property
    def interface_label(self) -> str:
        return "auto" if self.interface is None else f"{self.interface:02d}"


def parse_usb_id(value: object, field: str = "USB ID") -> int:
    """Parse a four-digit hexadecimal USB identifier."""

    if isinstance(value, bool):
        raise ConfigError(f"{field} must be a hexadecimal value")
    if isinstance(value, int):
        parsed = value
    elif isinstance(value, str):
        text = value.strip().lower()
        if text.startswith("0x"):
            text = text[2:]
        if len(text) != 4 or any(
            character not in "0123456789abcdef" for character in text
        ):
            raise ConfigError(
                f"{field} must contain exactly four hexadecimal digits "
                "(for example 1185)"
            )
        parsed = int(text, 16)
    else:
        raise ConfigError(f"{field} must be a string or integer")

    if not 0 <= parsed <= 0xFFFF:
        raise ConfigError(f"{field} must be between 0000 and ffff")
    return parsed


def parse_interface(value: object) -> int:
    """Parse a USB interface number."""

    if isinstance(value, bool):
        raise ConfigError("USB interface must be an integer")
    if isinstance(value, int):
        parsed = value
    elif isinstance(value, str) and value.strip().isdecimal():
        parsed = int(value)
    else:
        raise ConfigError("USB interface must be an integer")
    if not 0 <= parsed <= 255:
        raise ConfigError("USB interface must be between 0 and 255")
    return parsed


def parse_boolean(value: object, field: str) -> bool:
    """Parse a strict TOML or environment boolean."""

    if isinstance(value, bool):
        return value
    if isinstance(value, str):
        normalized = value.strip().casefold()
        if normalized in {"1", "true", "yes", "on"}:
            return True
        if normalized in {"0", "false", "no", "off"}:
            return False
    raise ConfigError(f"{field} must be a boolean")


def _home_path(env: Mapping[str, str]) -> Path:
    raw_home = env.get("HOME") or str(Path.home())
    home = Path(raw_home)
    if not home.is_absolute():
        raise ConfigError("HOME must be an absolute path")
    return home


def default_config_path(env: Mapping[str, str] | None = None) -> Path:
    env = os.environ if env is None else env
    home = _home_path(env)
    raw_base = env.get("XDG_CONFIG_HOME")
    base = home / ".config" if not raw_base else Path(raw_base)
    if not base.is_absolute():
        raise ConfigError("XDG_CONFIG_HOME must be an absolute path")
    return base / "reinkpy-epson-usb" / "config.toml"


def _configured_path(value: object, home: Path) -> Path | None:
    if value is None or value == "":
        return None
    if not isinstance(value, str):
        raise ConfigError("logging.directory must be a path string")
    if value == "~":
        path = home
    elif value.startswith(("~/", "~\\")):
        path = home / value[2:]
    elif value.startswith("~"):
        raise ConfigError("logging.directory supports only the current user's ~")
    else:
        path = Path(value)
    if not path.is_absolute():
        raise ConfigError("logging.directory must be an absolute path")
    return path


def load_settings(
    config_path: Path | None = None,
    env: Mapping[str, str] | None = None,
) -> Settings:
    """Load defaults, an optional TOML file, then environment overrides."""

    env = os.environ if env is None else env
    home = _home_path(env)
    explicit_path = config_path is not None
    path = default_config_path(env) if config_path is None else config_path.expanduser()
    settings = Settings()

    if path.exists():
        try:
            with path.open("rb") as handle:
                data = tomllib.load(handle)
        except (OSError, tomllib.TOMLDecodeError) as exc:
            raise ConfigError(f"cannot read configuration {path}: {exc}") from exc

        unknown_top = set(data) - {"usb", "logging", "safety"}
        if unknown_top:
            raise ConfigError(
                f"unknown configuration section(s): {', '.join(sorted(unknown_top))}"
            )

        usb = data.get("usb", {})
        logging = data.get("logging", {})
        safety = data.get("safety", {})
        if not all(isinstance(section, dict) for section in (usb, logging, safety)):
            raise ConfigError("usb, logging, and safety sections must be TOML tables")

        unknown_usb = set(usb) - {"product_id", "interface"}
        unknown_logging = set(logging) - {"directory"}
        unknown_safety = set(safety) - {"allow_model_mismatch"}
        unknown = sorted(unknown_usb | unknown_logging | unknown_safety)
        if unknown:
            raise ConfigError(f"unknown configuration key(s): {', '.join(unknown)}")

        product_value = usb.get("product_id")
        interface_value = usb.get("interface")
        if product_value is not None and not isinstance(product_value, str):
            raise ConfigError(
                'usb.product_id must be a quoted four-digit value such as "1185"'
            )
        settings = Settings(
            product_id=(
                None
                if product_value is None
                else parse_usb_id(product_value, "usb.product_id")
            ),
            interface=(
                None if interface_value is None else parse_interface(interface_value)
            ),
            allow_model_mismatch=parse_boolean(
                safety.get("allow_model_mismatch", False),
                "safety.allow_model_mismatch",
            ),
            logs_dir=_configured_path(logging.get("directory"), home),
        )
    elif explicit_path:
        raise ConfigError(f"configuration file does not exist: {path}")

    env_overrides: dict[str, object] = {}
    if "REINKPY_EPSON_USB_PRODUCT_ID" in env:
        env_overrides["product_id"] = parse_usb_id(
            env["REINKPY_EPSON_USB_PRODUCT_ID"],
            "REINKPY_EPSON_USB_PRODUCT_ID",
        )
    if "REINKPY_EPSON_USB_INTERFACE" in env:
        env_overrides["interface"] = parse_interface(
            env["REINKPY_EPSON_USB_INTERFACE"]
        )
    if "REINKPY_EPSON_USB_ALLOW_MODEL_MISMATCH" in env:
        env_overrides["allow_model_mismatch"] = parse_boolean(
            env["REINKPY_EPSON_USB_ALLOW_MODEL_MISMATCH"],
            "REINKPY_EPSON_USB_ALLOW_MODEL_MISMATCH",
        )
    if "REINKPY_EPSON_USB_LOGS_DIR" in env:
        env_overrides["logs_dir"] = _configured_path(
            env["REINKPY_EPSON_USB_LOGS_DIR"], home
        )

    return replace(settings, **env_overrides)


def override_settings(
    settings: Settings,
    *,
    product_id: int | None = None,
    interface: int | None = None,
    allow_model_mismatch: bool = False,
    logs_dir: Path | None = None,
    logs_dir_was_set: bool = False,
) -> Settings:
    """Apply explicit command-line values to loaded settings."""

    changes: dict[str, object] = {}
    if product_id is not None:
        changes["product_id"] = product_id
    if interface is not None:
        changes["interface"] = interface
    if allow_model_mismatch:
        changes["allow_model_mismatch"] = True
    if logs_dir_was_set:
        changes["logs_dir"] = logs_dir
    return replace(settings, **changes)
