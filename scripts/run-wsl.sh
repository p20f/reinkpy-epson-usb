#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later

set -euo pipefail
IFS=$'\n\t'
umask 077

APP_NAME="reinkpy-epson-usb"
EPSON_VENDOR_ID="04b8"
SYSFS_ROOT="/sys/bus/usb/devices"
PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"

mode="ui"
install_first=0
ensure_installed=0
requested_product=""
requested_device=""
requested_bus_id=""
requested_serial=""
requested_serial_sha256=""
acl_backup=""
acl_changed=0
selected_node=""
selected_node_fingerprint=""
runtime_directory=""

usage() {
    cat <<'EOF'
Usage: ./scripts/run-wsl.sh [OPTIONS]

Run ReInkPy inside WSL 2 for one USB/IP-attached Epson printer. The helper
grants the current WSL user temporary access to only the selected USB device
node and restores its previous access control list when the command finishes.

Options:
  --install             Install or update ReInkPy for the current WSL user.
  --ensure-installed    Install ReInkPy only when it is not already installed.
  --doctor              Run read-only printer diagnostics instead of the UI.
  --test                Test WSL, device discovery, and temporary USB access.
  --product-id HEX      Select one four-digit Epson USB product ID.
  --serial VALUE        Match a serial supplied directly by the caller.
  --serial-sha256 HEX   Match a serial privately by its 64-digit SHA-256 digest.
  --device BUS:DEVICE   Select one Linux USB address, for example 001:004.
  --bus-id ID           Select one Linux sysfs USB ID, for example 1-1 or 1-1.2.
  -h, --help            Show this help.

The printer must first be attached to WSL with usbipd on Windows. Windows and
WSL use different USB bus identifiers, so --device and --bus-id refer to the
Linux values displayed by this helper, not the Windows usbipd BUSID.

Examples:
  ./scripts/run-wsl.sh --install --doctor
  ./scripts/run-wsl.sh --product-id 1185
  ./scripts/run-wsl.sh --device 001:004 --test
EOF
}

die() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

usage_error() {
    printf 'Error: %s\n\n' "$*" >&2
    usage >&2
    exit 2
}

normalize_product_id() {
    local value="${1,,}"
    [[ "$value" =~ ^[0-9a-f]{4}$ ]] \
        || usage_error "the product ID must contain exactly four hexadecimal digits"
    printf '%s' "$value"
}

normalize_device_address() {
    local value="$1"
    local bus_number device_number
    [[ "$value" =~ ^([0-9]{1,3}):([0-9]{1,3})$ ]] \
        || usage_error "the device must use the BUS:DEVICE format"
    bus_number=$((10#${BASH_REMATCH[1]}))
    device_number=$((10#${BASH_REMATCH[2]}))
    ((bus_number >= 1 && bus_number <= 999)) \
        || usage_error "the USB bus number must be between 1 and 999"
    ((device_number >= 1 && device_number <= 999)) \
        || usage_error "the USB device number must be between 1 and 999"
    printf '%03d:%03d' "$bus_number" "$device_number"
}

validate_bus_id() {
    [[ "$1" =~ ^[0-9]+-[0-9]+([.][0-9]+)*$ ]] \
        || usage_error "the Linux sysfs bus ID is invalid"
    printf '%s' "$1"
}

validate_serial() {
    [[ "$1" =~ ^[A-Za-z0-9._-]{1,128}$ ]] \
        || usage_error "the serial must use 1-128 letters, digits, dots, underscores, or hyphens"
    printf '%s' "$1"
}

validate_serial_sha256() {
    local value="${1,,}"
    [[ "$value" =~ ^[0-9a-f]{64}$ ]] \
        || usage_error "the serial SHA-256 value must contain exactly 64 hexadecimal digits"
    printf '%s' "$value"
}

while (($# > 0)); do
    case "$1" in
        --install)
            ((ensure_installed == 0)) || usage_error "choose --install or --ensure-installed, not both"
            install_first=1
            shift
            ;;
        --ensure-installed)
            ((install_first == 0)) || usage_error "choose --install or --ensure-installed, not both"
            ensure_installed=1
            shift
            ;;
        --doctor)
            [[ "$mode" == "ui" ]] || usage_error "choose only one run mode"
            mode="doctor"
            shift
            ;;
        --test)
            [[ "$mode" == "ui" ]] || usage_error "choose only one run mode"
            mode="test"
            shift
            ;;
        --product-id)
            (($# >= 2)) || usage_error "--product-id requires a value"
            requested_product="$(normalize_product_id "$2")"
            shift 2
            ;;
        --device)
            (($# >= 2)) || usage_error "--device requires a value"
            requested_device="$(normalize_device_address "$2")"
            shift 2
            ;;
        --serial)
            (($# >= 2)) || usage_error "--serial requires a value"
            [[ -z "$requested_serial_sha256" ]] \
                || usage_error "choose --serial or --serial-sha256, not both"
            requested_serial="$(validate_serial "$2")"
            shift 2
            ;;
        --serial-sha256)
            (($# >= 2)) || usage_error "--serial-sha256 requires a value"
            [[ -z "$requested_serial" ]] \
                || usage_error "choose --serial or --serial-sha256, not both"
            requested_serial_sha256="$(validate_serial_sha256 "$2")"
            shift 2
            ;;
        --bus-id)
            (($# >= 2)) || usage_error "--bus-id requires a value"
            requested_bus_id="$(validate_bus_id "$2")"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            usage_error "unknown option: $1"
            ;;
    esac
done

[[ "$(uname -s)" == "Linux" ]] || die "this helper must run inside WSL 2"
kernel_release="$(uname -r)"
kernel_release="${kernel_release,,}"
[[ "$kernel_release" == *microsoft* && "$kernel_release" == *wsl2* ]] \
    || die "WSL 2 was not detected; open a WSL 2 distribution and try again"
((EUID != 0)) || die "run this helper as your regular WSL user, without sudo"

print_dependency_command() {
    cat >&2 <<'EOF'
Install the required packages on Ubuntu or Debian with:
  sudo apt-get update && sudo apt-get install --yes python3 python3-venv git libusb-1.0-0 acl util-linux
Use Ubuntu 24.04 or later, Debian 12 or later, or another distribution whose
python3 command provides Python 3.11 or later.
EOF
}

check_dependencies() {
    local missing=0 libusb_listing=""
    for command_name in python3 git getfacl setfacl flock sudo; do
        if ! command -v "$command_name" >/dev/null 2>&1; then
            printf 'Missing command: %s\n' "$command_name" >&2
            missing=1
        fi
    done
    if command -v python3 >/dev/null 2>&1; then
        if ! python3 -c \
            'import sys; raise SystemExit(0 if sys.version_info >= (3, 11) else 1)'; then
            printf 'Python 3.11 or later is required.\n' >&2
            missing=1
        elif ! python3 -m venv --help >/dev/null 2>&1 \
            || ! python3 -c 'import ensurepip, venv' >/dev/null 2>&1; then
            printf 'The Python venv module is missing.\n' >&2
            missing=1
        fi
    fi
    if command -v ldconfig >/dev/null 2>&1; then
        libusb_listing="$(ldconfig -p 2>/dev/null || true)"
    fi
    if [[ "$libusb_listing" != *libusb-1.0.so.0* ]]; then
        printf 'The libusb 1.0 runtime was not found.\n' >&2
        missing=1
    fi
    if ((missing != 0)); then
        return 1
    fi
}

if ! check_dependencies; then
    if ((install_first == 1 || ensure_installed == 1)) \
        && command -v apt-get >/dev/null 2>&1 \
        && command -v sudo >/dev/null 2>&1; then
        printf '\nInstalling the required Ubuntu or Debian packages...\n'
        printf 'WSL may ask for your Linux user password.\n\n'
        sudo -- apt-get update
        sudo -- apt-get install --yes \
            python3 python3-venv git libusb-1.0-0 acl util-linux
        if ! check_dependencies; then
            print_dependency_command
            die "the required packages are still unavailable"
        fi
    else
        print_dependency_command
        exit 1
    fi
fi

prepare_runtime_directory() {
    local candidate candidate_mode temp_root
    candidate="${XDG_RUNTIME_DIR:-}"
    if [[ -n "$candidate" && "$candidate" == /* && -d "$candidate" \
        && ! -L "$candidate" && -O "$candidate" ]]; then
        candidate_mode="$(stat -c '%a' -- "$candidate")" || candidate_mode=""
        if [[ "$candidate_mode" =~ ^[0-7]{3,4}$ ]] \
            && (( (8#$candidate_mode & 8#077) == 0 )); then
            runtime_directory="$candidate"
            return
        fi
    fi

    temp_root="${TMPDIR:-/tmp}"
    [[ "$temp_root" == /* && -d "$temp_root" && ! -L "$temp_root" ]] \
        || die "TMPDIR must name a safe absolute directory"
    candidate="$temp_root/$APP_NAME-runtime-$UID"
    if [[ -e "$candidate" || -L "$candidate" ]]; then
        [[ -d "$candidate" && ! -L "$candidate" && -O "$candidate" ]] \
            || die "unsafe WSL runtime directory: $candidate"
    else
        mkdir -m 0700 -- "$candidate"
    fi
    chmod 0700 -- "$candidate"
    runtime_directory="$candidate"
}

bin_home="${XDG_BIN_HOME:-$HOME/.local/bin}"
[[ "$bin_home" == /* ]] || die "XDG_BIN_HOME must be an absolute path"
launcher="$bin_home/$APP_NAME"

if ((ensure_installed == 1)) && [[ ! -x "$launcher" ]]; then
    install_first=1
fi

if ((install_first == 1)); then
    prepare_runtime_directory
    printf 'Installing the application for your WSL user...\n'
    printf 'Persistent udev rules are not needed for this WSL workflow.\n\n'
    XDG_RUNTIME_DIR="$runtime_directory" "$PROJECT_DIR/install.sh"
fi

declare -a candidate_dirs=()
declare -a candidate_products=()
declare -a candidate_addresses=()
declare -a candidate_bus_ids=()
declare -a candidate_nodes=()
declare -a candidate_names=()

sanitize_name() {
    local value="$1"
    value="$(printf '%s' "$value" | LC_ALL=C tr -cd 'A-Za-z0-9 ._()+,:@/-')"
    [[ -n "$value" ]] || value="Epson USB printer"
    printf '%s' "$value"
}

has_printer_interface() {
    local device="$1" interface interface_class
    shopt -s nullglob
    for interface in "$device":*; do
        [[ -r "$interface/bInterfaceClass" ]] || continue
        interface_class="$(<"$interface/bInterfaceClass")"
        if [[ "${interface_class,,}" == "07" ]]; then
            return 0
        fi
    done
    return 1
}

discover_devices() {
    local device vendor product serial serial_sha256 bus_number device_number address bus_id node name
    shopt -s nullglob
    for device in "$SYSFS_ROOT"/*; do
        [[ -r "$device/idVendor" && -r "$device/idProduct" \
            && -r "$device/busnum" && -r "$device/devnum" ]] || continue
        bus_id="${device##*/}"
        [[ "$bus_id" != *:* ]] || continue
        [[ "$bus_id" =~ ^[0-9]+-[0-9]+([.][0-9]+)*$ ]] || continue
        vendor="$(<"$device/idVendor")"
        [[ "${vendor,,}" == "$EPSON_VENDOR_ID" ]] || continue
        product="$(<"$device/idProduct")"
        product="${product,,}"
        [[ "$product" =~ ^[0-9a-f]{4}$ ]] || continue
        [[ -z "$requested_product" || "$product" == "$requested_product" ]] || continue
        if [[ -n "$requested_serial" || -n "$requested_serial_sha256" ]]; then
            [[ -r "$device/serial" ]] || continue
            serial="$(<"$device/serial")"
        fi
        if [[ -n "$requested_serial" ]]; then
            [[ "$serial" == "$requested_serial" ]] || continue
        fi
        if [[ -n "$requested_serial_sha256" ]]; then
            serial_sha256="$(
                printf '%s' "$serial" \
                    | python3 -c 'import hashlib, sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())'
            )"
            [[ "$serial_sha256" == "$requested_serial_sha256" ]] || continue
        fi
        [[ -z "$requested_bus_id" || "$bus_id" == "$requested_bus_id" ]] || continue
        has_printer_interface "$device" || continue

        bus_number="$(<"$device/busnum")"
        device_number="$(<"$device/devnum")"
        [[ "$bus_number" =~ ^[0-9]+$ && "$device_number" =~ ^[0-9]+$ ]] || continue
        ((10#$bus_number >= 1 && 10#$bus_number <= 999)) || continue
        ((10#$device_number >= 1 && 10#$device_number <= 999)) || continue
        printf -v address '%03d:%03d' "$((10#$bus_number))" "$((10#$device_number))"
        [[ -z "$requested_device" || "$address" == "$requested_device" ]] || continue
        printf -v node '/dev/bus/usb/%03d/%03d' \
            "$((10#$bus_number))" "$((10#$device_number))"
        [[ -c "$node" && ! -L "$node" ]] || continue

        name="Epson USB printer"
        if [[ -r "$device/product" ]]; then
            name="$(<"$device/product")"
        fi
        name="$(sanitize_name "$name")"

        candidate_dirs+=("$device")
        candidate_products+=("$product")
        candidate_addresses+=("$address")
        candidate_bus_ids+=("$bus_id")
        candidate_nodes+=("$node")
        candidate_names+=("$name")
    done
}

print_candidates() {
    local index
    if ((${#candidate_dirs[@]} == 0)); then
        printf 'No matching Epson USB printer is attached to this WSL distribution.\n' >&2
        return
    fi
    printf 'Matching Epson USB printers:\n' >&2
    for index in "${!candidate_dirs[@]}"; do
        printf '  %s  sysfs %s  04b8:%s  %s\n' \
            "${candidate_addresses[$index]}" \
            "${candidate_bus_ids[$index]}" \
            "${candidate_products[$index]}" \
            "${candidate_names[$index]}" >&2
    done
}

discover_devices
if ((${#candidate_dirs[@]} == 0)); then
    print_candidates
    die "attach the Epson printer with usbipd on Windows, then try again"
fi
if ((${#candidate_dirs[@]} > 1)); then
    print_candidates
    die "more than one printer matches; select one with --serial, --device, or --bus-id"
fi

selected_product="${candidate_products[0]}"
selected_address="${candidate_addresses[0]}"
selected_bus_id="${candidate_bus_ids[0]}"
selected_node="${candidate_nodes[0]}"
selected_name="${candidate_names[0]}"
selected_device_dir="${candidate_dirs[0]}"
selected_node_fingerprint="$(stat -Lc '%t:%T:%i' -- "$selected_node")" \
    || die "cannot inspect the selected USB device node"

prepare_runtime_directory
device_lock="$runtime_directory/$APP_NAME-usb-$selected_bus_id.lock"
if [[ -e "$device_lock" || -L "$device_lock" ]]; then
    [[ -f "$device_lock" && ! -L "$device_lock" && -O "$device_lock" ]] \
        || die "unsafe WSL device lock: $device_lock"
fi
exec 7>>"$device_lock"
chmod 0600 -- "$device_lock"
flock -n 7 \
    || die "another ReInkPy session is already using this attached Epson printer"

verify_selected_device() {
    local vendor product bus_number device_number address node_fingerprint serial serial_sha256
    [[ -r "$selected_device_dir/idVendor" \
        && -r "$selected_device_dir/idProduct" \
        && -r "$selected_device_dir/busnum" \
        && -r "$selected_device_dir/devnum" ]] \
        || die "the selected Epson USB device disappeared"
    vendor="$(<"$selected_device_dir/idVendor")"
    product="$(<"$selected_device_dir/idProduct")"
    [[ "${vendor,,}" == "$EPSON_VENDOR_ID" \
        && "${product,,}" == "$selected_product" ]] \
        || die "the USB identity at the selected address changed"
    has_printer_interface "$selected_device_dir" \
        || die "the selected USB device no longer exposes a printer interface"

    bus_number="$(<"$selected_device_dir/busnum")"
    device_number="$(<"$selected_device_dir/devnum")"
    [[ "$bus_number" =~ ^[0-9]+$ && "$device_number" =~ ^[0-9]+$ ]] \
        || die "the selected USB address became invalid"
    ((10#$bus_number >= 1 && 10#$bus_number <= 999 \
        && 10#$device_number >= 1 && 10#$device_number <= 999)) \
        || die "the selected USB address moved outside the supported range"
    printf -v address '%03d:%03d' "$((10#$bus_number))" "$((10#$device_number))"
    [[ "$address" == "$selected_address" ]] \
        || die "the selected Epson USB address changed"

    if [[ -n "$requested_serial" || -n "$requested_serial_sha256" ]]; then
        [[ -r "$selected_device_dir/serial" ]] \
            || die "the selected Epson USB serial disappeared"
        serial="$(<"$selected_device_dir/serial")"
        [[ -z "$requested_serial" || "$serial" == "$requested_serial" ]] \
            || die "the selected Epson USB serial changed"
        if [[ -n "$requested_serial_sha256" ]]; then
            serial_sha256="$(
                printf '%s' "$serial" \
                    | python3 -c 'import hashlib, sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())'
            )"
            [[ "$serial_sha256" == "$requested_serial_sha256" ]] \
                || die "the selected Epson USB serial changed"
        fi
    fi

    [[ -c "$selected_node" && ! -L "$selected_node" ]] \
        || die "the selected USB device node disappeared or became unsafe"
    node_fingerprint="$(stat -Lc '%t:%T:%i' -- "$selected_node")" \
        || die "cannot recheck the selected USB device node"
    [[ "$node_fingerprint" == "$selected_node_fingerprint" ]] \
        || die "the USB device node was replaced before access could be granted"
}

verify_selected_device

cleanup() {
    local status cleanup_status=0 current_fingerprint=""
    status="$1"
    trap - EXIT INT HUP TERM
    if ((acl_changed == 1)); then
        if [[ -c "$selected_node" && ! -L "$selected_node" ]]; then
            current_fingerprint="$(stat -Lc '%t:%T:%i' -- "$selected_node" 2>/dev/null || true)"
        fi
        if [[ -n "$current_fingerprint" \
            && "$current_fingerprint" == "$selected_node_fingerprint" ]]; then
            if ! sudo -- setfacl --restore="$acl_backup"; then
                printf 'Error: the temporary USB access could not be restored.\n' >&2
                printf 'Detach the printer from WSL to remove the temporary device node.\n' >&2
                cleanup_status=1
            else
                current_fingerprint=""
                if [[ -c "$selected_node" && ! -L "$selected_node" ]]; then
                    current_fingerprint="$(stat -Lc '%t:%T:%i' -- "$selected_node" 2>/dev/null || true)"
                fi
                if [[ -n "$current_fingerprint" \
                    && "$current_fingerprint" != "$selected_node_fingerprint" ]]; then
                    printf 'Error: the USB node changed while its ACL was being restored.\n' >&2
                    printf 'Detach the printer from WSL to remove any temporary device access.\n' >&2
                    cleanup_status=1
                elif [[ -z "$current_fingerprint" \
                    && ( -e "$selected_node" || -L "$selected_node" ) ]]; then
                    printf 'Error: the USB node became unsafe while its ACL was being restored.\n' >&2
                    printf 'Detach the printer from WSL to remove any temporary device access.\n' >&2
                    cleanup_status=1
                fi
            fi
        elif [[ ! -e "$selected_node" && ! -L "$selected_node" ]]; then
            printf 'The selected USB node disappeared; its temporary ACL disappeared with it.\n' >&2
        else
            printf 'Error: the selected USB node was replaced before its ACL could be restored.\n' >&2
            printf 'Detach the printer from WSL to remove any temporary device access.\n' >&2
            cleanup_status=1
        fi
    fi
    if [[ -n "$acl_backup" ]]; then
        rm -f -- "$acl_backup"
    fi
    if ((status == 0 && cleanup_status != 0)); then
        status=$cleanup_status
    fi
    exit "$status"
}
trap 'cleanup $?' EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

if [[ ! -r "$selected_node" || ! -w "$selected_node" ]]; then
    command -v getfacl >/dev/null 2>&1 \
        || die "getfacl was not found; install the acl package in WSL"
    command -v setfacl >/dev/null 2>&1 \
        || die "setfacl was not found; install the acl package in WSL"
    command -v sudo >/dev/null 2>&1 || die "sudo was not found"
    acl_backup="$(mktemp "${TMPDIR:-/tmp}/$APP_NAME-acl.XXXXXX")"
    verify_selected_device
    getfacl --absolute-names -- "$selected_node" >"$acl_backup"
    verify_selected_device
    printf 'Granting temporary USB access to WSL user %s...\n' "$(id -un)"
    acl_changed=1
    sudo -- setfacl -m "u:$UID:rw" -- "$selected_node"
    verify_selected_device
    [[ -r "$selected_node" && -w "$selected_node" ]] \
        || die "temporary access was granted but the USB node is still inaccessible"
fi

verify_selected_device
printf 'Selected %s (04b8:%s, Linux %s, sysfs %s).\n' \
    "$selected_name" "$selected_product" "$selected_address" "$selected_bus_id"

if [[ "$mode" == "test" ]]; then
    printf 'WSL 2 discovery and temporary USB access are ready.\n'
    exit 0
fi

[[ -x "$launcher" ]] \
    || die "the application is not installed; run this helper again with --install"

if [[ "$mode" == "doctor" ]]; then
    printf 'Running read-only printer diagnostics...\n'
    "$launcher" doctor --product-id "$selected_product"
else
    [[ -t 0 && -t 1 ]] || die "the UI requires an interactive terminal; use --doctor or --test"
    "$launcher" --product-id "$selected_product"
fi
