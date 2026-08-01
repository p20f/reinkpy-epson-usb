"""Small USB profiles verified by this wrapper on real hardware."""

# SPDX-License-Identifier: AGPL-3.0-or-later

from __future__ import annotations

from dataclasses import dataclass


@dataclass(frozen=True)
class UsbProfile:
    product_id: int
    model: str
    interface: int


_PROFILES = {
    0x1185: UsbProfile(
        product_id=0x1185,
        model="Epson ET-4800 Series",
        interface=1,
    ),
}


def profile_for_product(product_id: int | None) -> UsbProfile | None:
    """Return a hardware-tested USB profile when one is available."""

    if product_id is None:
        return None
    return _PROFILES.get(product_id)


def verified_profiles() -> tuple[UsbProfile, ...]:
    """Return all bundled hardware-tested profiles."""

    return tuple(_PROFILES.values())
