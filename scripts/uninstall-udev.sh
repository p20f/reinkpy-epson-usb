#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later

set -euo pipefail
IFS=$'\n\t'
umask 077

PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
PYTHON_BIN="${PYTHON:-python3}"
RULE_DIR="/etc/udev/rules.d"
RULE_PREFIX="70-reinkpy-epson-usb-04b8"
LEGACY_APP_NAME="reinkpy-et4800"
LEGACY_RULE="$RULE_DIR/70-$LEGACY_APP_NAME.rules"
remove_all=0
remove_legacy=0
force=0
dry_run=0
declare -A requested_products=()

usage() {
    cat <<'EOF'
Usage: sudo ./scripts/uninstall-udev.sh [OPTIONS]

Options:
  --product-id HEX   Remove one exact managed Epson product rule; repeatable.
  --legacy           Remove the recognized former ET-4800-only rule.
  --all              Remove every current and recognized legacy rule.
  --force            Remove a selected rule even if its content was modified.
  --dry-run          List selected files without removing them or requiring root.
  -h, --help         Show this help.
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
        --legacy) remove_legacy=1; shift ;;
        --all) remove_all=1; remove_legacy=1; shift ;;
        --force) force=1; shift ;;
        --dry-run) dry_run=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

((remove_all == 1 || remove_legacy == 1 || ${#requested_products[@]} > 0)) \
    || die "select --product-id HEX, --legacy, or --all"
command -v "$PYTHON_BIN" >/dev/null 2>&1 || die "$PYTHON_BIN was not found"
"$PYTHON_BIN" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 11) else 1)' \
    || die "Python 3.11 or later is required"

if ((remove_all == 1)); then
    shopt -s nullglob
    for target in "$RULE_DIR"/"$RULE_PREFIX"-????.rules; do
        basename="${target##*/}"
        if [[ "$basename" =~ ^70-reinkpy-epson-usb-04b8-([0-9a-f]{4})\.rules$ ]]; then
            requested_products["${BASH_REMATCH[1]}"]=1
        fi
    done
fi

declare -a selected_targets=()
declare -a selected_products=()
if ((${#requested_products[@]} > 0)); then
    mapfile -t product_ids < <(
        printf '%s\n' "${!requested_products[@]}" | LC_ALL=C sort
    )
    for product_id in "${product_ids[@]}"; do
        filename="$(
            PYTHONPATH="$PROJECT_DIR/src" \
                "$PYTHON_BIN" -m reinkpy_epson_usb.udev "$product_id" --filename
        )"
        target="$RULE_DIR/$filename"
        if [[ -e "$target" || -L "$target" ]]; then
            selected_targets+=("$target")
            selected_products+=("$product_id")
        else
            printf 'No installed rule for Epson USB ID 04b8:%s\n' "$product_id"
        fi
    done
fi

legacy_selected=0
if ((remove_legacy == 1)); then
    if [[ -e "$LEGACY_RULE" || -L "$LEGACY_RULE" ]]; then
        legacy_selected=1
    else
        printf 'No recognized legacy udev rule is installed.\n'
    fi
fi

if ((${#selected_targets[@]} == 0 && legacy_selected == 0)); then
    printf 'No selected managed udev rules are installed.\n'
    exit 0
fi

work_dir="$(mktemp -d)"
cleanup() {
    rm -rf -- "$work_dir"
}
trap cleanup EXIT

for index in "${!selected_targets[@]}"; do
    target="${selected_targets[$index]}"
    product_id="${selected_products[$index]}"
    expected="$work_dir/$product_id.rules"
    PYTHONPATH="$PROJECT_DIR/src" \
        "$PYTHON_BIN" -m reinkpy_epson_usb.udev "$product_id" >"$expected"
    if [[ ! -f "$target" || -L "$target" ]] \
        || ! cmp -s -- "$expected" "$target"; then
        ((force == 1)) \
            || die "$target is modified or unsafe; inspect it or use --force"
    fi
done

if ((legacy_selected == 1)); then
    legacy_expected="$work_dir/legacy.rules"
    {
        printf '# Epson ET-4800 Series (04b8:1185); managed by %s\n' "$LEGACY_APP_NAME"
        printf '%s\n' 'ACTION!="remove", SUBSYSTEM=="usb", ENV{DEVTYPE}=="usb_device", ATTR{idVendor}=="04b8", ATTR{idProduct}=="1185", MODE="0660", TAG+="uaccess"'
    } >"$legacy_expected"
    if [[ ! -f "$LEGACY_RULE" || -L "$LEGACY_RULE" ]] \
        || ! cmp -s -- "$legacy_expected" "$LEGACY_RULE"; then
        ((force == 1)) \
            || die "$LEGACY_RULE is modified or unsafe; inspect it or use --force"
    fi
fi

if ((dry_run == 1)); then
    for target in "${selected_targets[@]}"; do
        printf 'Would remove %s\n' "$target"
    done
    if ((legacy_selected == 1)); then
        printf 'Would remove %s\n' "$LEGACY_RULE"
    fi
    exit 0
fi

((EUID == 0)) || die "run this script with sudo"
command -v udevadm >/dev/null 2>&1 || die "udevadm was not found"

for index in "${!selected_targets[@]}"; do
    rm -f -- "${selected_targets[$index]}"
    printf 'Removed exact rule for Epson USB ID 04b8:%s\n' "${selected_products[$index]}"
done
if ((legacy_selected == 1)); then
    rm -f -- "$LEGACY_RULE"
    printf 'Removed the recognized former ET-4800-only udev rule.\n'
fi
udevadm control --reload-rules
printf 'Rules reloaded. Disconnect and reconnect the affected printer.\n'
