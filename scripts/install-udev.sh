#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later

set -euo pipefail
IFS=$'\n\t'
umask 077

PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
PYTHON_BIN="${PYTHON:-python3}"
SYSFS_ROOT="/sys/bus/usb/devices"
RULE_DIR="/etc/udev/rules.d"
replace=0
dry_run=0
declare -A requested_products=()

usage() {
    cat <<'EOF'
Usage: sudo ./scripts/install-udev.sh [OPTIONS]

Options:
  --product-id HEX   Authorize one exact Epson USB product ID; repeatable.
  --replace          Replace an existing conflicting rule for the same ID.
  --dry-run          Print generated rules without requiring root.
  -h, --help         Show this help.

With no --product-id, the script detects connected Epson devices that expose a
USB printer-class interface. It never creates a vendor-wide rule.
EOF
}

die() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

normalize_product_id() {
    local value="${1,,}"
    [[ "$value" =~ ^[0-9a-f]{4}$ ]] || die "invalid product ID: $1"
    printf '%s' "$value"
}

while (($# > 0)); do
    case "$1" in
        --product-id)
            (($# >= 2)) || die "--product-id requires four hexadecimal digits"
            product_id="$(normalize_product_id "$2")"
            requested_products["$product_id"]=1
            shift 2
            ;;
        --replace) replace=1; shift ;;
        --dry-run) dry_run=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

if ((${#requested_products[@]} == 0)); then
    shopt -s nullglob
    for device in "$SYSFS_ROOT"/*; do
        [[ -r "$device/idVendor" && -r "$device/idProduct" ]] || continue
        [[ "${device##*/}" != *:* ]] || continue
        vendor="$(<"$device/idVendor")"
        [[ "${vendor,,}" == "04b8" ]] || continue
        printer_interface=0
        for interface in "$device":*; do
            [[ -r "$interface/bInterfaceClass" ]] || continue
            interface_class="$(<"$interface/bInterfaceClass")"
            if [[ "${interface_class,,}" == "07" ]]; then
                printer_interface=1
                break
            fi
        done
        ((printer_interface == 1)) || continue
        product_id="$(normalize_product_id "$(<"$device/idProduct")")"
        requested_products["$product_id"]=1
    done
fi

((${#requested_products[@]} > 0)) \
    || die "no Epson printer-class device found; connect it or use --product-id HEX"
command -v "$PYTHON_BIN" >/dev/null 2>&1 || die "$PYTHON_BIN was not found"
"$PYTHON_BIN" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 11) else 1)' \
    || die "Python 3.11 or later is required"

work_dir="$(mktemp -d)"
declare -a pending_files=()
cleanup() {
    if ((${#pending_files[@]} > 0)); then
        rm -f -- "${pending_files[@]}"
    fi
    rm -rf -- "$work_dir"
}
trap cleanup EXIT

mapfile -t product_ids < <(
    printf '%s\n' "${!requested_products[@]}" | LC_ALL=C sort
)
declare -a expected_files=()
declare -a target_files=()
for product_id in "${product_ids[@]}"; do
    expected="$work_dir/$product_id.rules"
    PYTHONPATH="$PROJECT_DIR/src" \
        "$PYTHON_BIN" -m reinkpy_epson_usb.udev "$product_id" >"$expected"
    filename="$(
        PYTHONPATH="$PROJECT_DIR/src" \
            "$PYTHON_BIN" -m reinkpy_epson_usb.udev "$product_id" --filename
    )"
    expected_files+=("$expected")
    target_files+=("$RULE_DIR/$filename")
done

if ((dry_run == 1)); then
    for index in "${!product_ids[@]}"; do
        printf '# File: %s\n' "${target_files[$index]}"
        cat -- "${expected_files[$index]}"
    done
    exit 0
fi

((EUID == 0)) || die "run this script with sudo"
command -v udevadm >/dev/null 2>&1 || die "udevadm was not found"
[[ -d "$RULE_DIR" && ! -L "$RULE_DIR" ]] \
    || die "$RULE_DIR is not a safe rules directory"

for index in "${!product_ids[@]}"; do
    target="${target_files[$index]}"
    expected="${expected_files[$index]}"
    if [[ -e "$target" || -L "$target" ]]; then
        [[ -f "$target" && ! -L "$target" ]] \
            || die "$target is not a safe regular file and will not be replaced"
        if cmp -s -- "$expected" "$target"; then
            continue
        fi
        ((replace == 1)) \
            || die "$target exists with different or unsafe content; inspect it or use --replace"
    fi
done

for index in "${!product_ids[@]}"; do
    filename="${target_files[$index]##*/}"
    pending="$(mktemp -p "$RULE_DIR" ".$filename.XXXXXX")"
    pending_files+=("$pending")
    install -o root -g root -m 0644 -- "${expected_files[$index]}" "$pending"
    mv -Tf -- "$pending" "${target_files[$index]}"
    printf 'Installed exact rule for Epson USB ID 04b8:%s\n' "${product_ids[$index]}"
done
udevadm control --reload-rules

printf 'Rules reloaded. Disconnect and reconnect the authorized printer.\n'
