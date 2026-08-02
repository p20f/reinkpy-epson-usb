#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later

set -euo pipefail
IFS=$'\n\t'
umask 077

APP_NAME="reinkpy-epson-usb"
MARKER_NAME=".managed-by-reinkpy-epson-usb"
MARKER_VALUE="reinkpy-epson-usb managed directory v1"
DESKTOP_MARKER="X-ReInkPyEpsonUSB-Managed=true"
purge=0

usage() {
    cat <<'EOF'
Usage: ./uninstall.sh [--purge]

Removes the user installation. Configuration and managed logs are preserved by
default. --purge removes those managed directories too. Exact udev rules are
removed separately with:

    sudo ./scripts/uninstall-udev.sh --all
EOF
}

die() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

for argument in "$@"; do
    case "$argument" in
        --purge) purge=1 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

((EUID != 0)) || die "run this script as a regular user, without sudo"
[[ "$(uname -s)" == "Linux" ]] || die "this script supports Linux only"

DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
BIN_HOME="${XDG_BIN_HOME:-$HOME/.local/bin}"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
APP_DIR="$DATA_HOME/$APP_NAME"
APP_MARKER="$APP_DIR/$MARKER_NAME"
LAUNCHER="$BIN_HOME/$APP_NAME"
DESKTOP_FILE="$DATA_HOME/applications/$APP_NAME.desktop"
EXPECTED_TARGET="$APP_DIR/current/venv/bin/$APP_NAME"
CONFIG_DIR="$CONFIG_HOME/$APP_NAME"
STATE_DIR="$STATE_HOME/$APP_NAME"

safe_app_path() {
    case "$1" in
        /*/reinkpy-epson-usb) return 0 ;;
        *) return 1 ;;
    esac
}

safe_app_path "$APP_DIR" || die "unsafe application path: $APP_DIR"
case "$BIN_HOME" in
    /*) ;;
    *) die "XDG_BIN_HOME must be an absolute path" ;;
esac
if ((purge == 1)); then
    safe_app_path "$CONFIG_DIR" || die "unsafe purge path: $CONFIG_DIR"
    safe_app_path "$STATE_DIR" || die "unsafe purge path: $STATE_DIR"
fi

command -v flock >/dev/null 2>&1 || die "flock was not found (it is provided by util-linux)"
RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$UID}"
case "$RUNTIME_DIR" in
    /*) ;;
    *) die "XDG_RUNTIME_DIR must be an absolute path" ;;
esac
[[ -d "$RUNTIME_DIR" && ! -L "$RUNTIME_DIR" && -O "$RUNTIME_DIR" ]] \
    || die "unsafe or unavailable user runtime directory: $RUNTIME_DIR"
runtime_mode="$(stat -c '%a' -- "$RUNTIME_DIR")" \
    || die "cannot read permissions for $RUNTIME_DIR"
if [[ ! "$runtime_mode" =~ ^[0-7]{3,4}$ ]] \
    || (( (8#$runtime_mode & 8#077) != 0 )); then
    die "the runtime directory must be private (chmod 700): $RUNTIME_DIR"
fi
LOCK_FILE="$RUNTIME_DIR/$APP_NAME.lock"
if [[ -e "$LOCK_FILE" || -L "$LOCK_FILE" ]]; then
    [[ -f "$LOCK_FILE" && ! -L "$LOCK_FILE" && -O "$LOCK_FILE" ]] \
        || die "unsafe lock file: $LOCK_FILE"
fi
exec 9>>"$LOCK_FILE"
chmod 0600 -- "$LOCK_FILE"
flock -n 9 || die "another $APP_NAME installation or removal is already running"

if [[ -e "$APP_DIR" || -L "$APP_DIR" ]]; then
    if [[ ! -d "$APP_DIR" || -L "$APP_DIR" ]] \
        || [[ ! -f "$APP_MARKER" || -L "$APP_MARKER" ]] \
        || [[ "$(<"$APP_MARKER")" != "$MARKER_VALUE" ]]; then
        die "$APP_DIR is not a directory managed by this project"
    fi
fi

if [[ -L "$LAUNCHER" ]]; then
    [[ "$(readlink -- "$LAUNCHER")" == "$EXPECTED_TARGET" ]] \
        || die "$LAUNCHER does not belong to this project"
elif [[ -e "$LAUNCHER" ]]; then
    die "$LAUNCHER does not belong to this project"
fi

if [[ -e "$DESKTOP_FILE" || -L "$DESKTOP_FILE" ]]; then
    if [[ ! -f "$DESKTOP_FILE" || -L "$DESKTOP_FILE" ]] \
        || ! grep -qx "$DESKTOP_MARKER" "$DESKTOP_FILE"; then
        die "$DESKTOP_FILE does not belong to this project"
    fi
fi

if ((purge == 1)); then
    for target in "$CONFIG_DIR" "$STATE_DIR"; do
        [[ -e "$target" || -L "$target" ]] || continue
        if [[ ! -d "$target" || -L "$target" ]] \
            || [[ ! -f "$target/$MARKER_NAME" || -L "$target/$MARKER_NAME" ]] \
            || [[ "$(<"$target/$MARKER_NAME")" != "$MARKER_VALUE" ]]; then
            die "$target does not belong to this project"
        fi
    done
fi

[[ ! -L "$LAUNCHER" ]] || rm -f -- "$LAUNCHER"
[[ ! -f "$DESKTOP_FILE" ]] || rm -f -- "$DESKTOP_FILE"
[[ ! -d "$APP_DIR" ]] || rm -rf -- "$APP_DIR"

if ((purge == 1)); then
    for target in "$CONFIG_DIR" "$STATE_DIR"; do
        [[ ! -d "$target" ]] || rm -rf -- "$target"
    done
fi

printf 'User installation removed.\n'
if compgen -G '/etc/udev/rules.d/70-reinkpy-epson-usb-04b8-????.rules' >/dev/null; then
    printf 'Managed udev rules remain. Remove them separately with sudo.\n'
fi
