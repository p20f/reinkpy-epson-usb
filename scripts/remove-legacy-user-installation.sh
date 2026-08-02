#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later

set -euo pipefail
IFS=$'\n\t'
umask 077

CURRENT_APP_NAME="reinkpy-epson-usb"
LEGACY_APP_NAME="reinkpy-et4800"
LEGACY_MARKER_NAME=".managed-by-reinkpy-et4800"
LEGACY_MARKER_VALUE="reinkpy-et4800 managed directory v1"
LEGACY_DESKTOP_MARKER="X-ReInkPyET4800-Managed=true"
purge=0
dry_run=0

usage() {
    cat <<'EOF'
Usage: ./scripts/remove-legacy-user-installation.sh [--purge] [--dry-run]

Removes the strictly recognized user-space installation created by the former
ET-4800-only release. Configuration and logs are preserved unless --purge is
supplied. --dry-run validates and lists targets without removing them. Remove
the separate udev rule with:

    sudo ./scripts/uninstall-udev.sh --legacy
EOF
}

die() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

for argument in "$@"; do
    case "$argument" in
        --purge) purge=1 ;;
        --dry-run) dry_run=1 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done

[[ "$(uname -s)" == "Linux" ]] || die "this script supports Linux only"
((EUID != 0)) || die "run this script as a regular user, without sudo"

DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
BIN_HOME="${XDG_BIN_HOME:-$HOME/.local/bin}"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
APP_DIR="$DATA_HOME/$LEGACY_APP_NAME"
APP_MARKER="$APP_DIR/$LEGACY_MARKER_NAME"
LAUNCHER="$BIN_HOME/$LEGACY_APP_NAME"
DESKTOP_FILE="$DATA_HOME/applications/$LEGACY_APP_NAME.desktop"
EXPECTED_TARGET="$APP_DIR/current/venv/bin/$LEGACY_APP_NAME"
CONFIG_DIR="$CONFIG_HOME/$LEGACY_APP_NAME"
STATE_DIR="$STATE_HOME/$LEGACY_APP_NAME"

safe_legacy_path() {
    case "$1" in
        /*/reinkpy-et4800) return 0 ;;
        *) return 1 ;;
    esac
}

safe_legacy_path "$APP_DIR" || die "unsafe legacy application path: $APP_DIR"
case "$BIN_HOME" in
    /*) ;;
    *) die "XDG_BIN_HOME must be an absolute path" ;;
esac
if ((purge == 1)); then
    safe_legacy_path "$CONFIG_DIR" || die "unsafe legacy purge path: $CONFIG_DIR"
    safe_legacy_path "$STATE_DIR" || die "unsafe legacy purge path: $STATE_DIR"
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

CURRENT_LOCK_FILE="$RUNTIME_DIR/$CURRENT_APP_NAME.lock"
LEGACY_LOCK_FILE="$RUNTIME_DIR/$LEGACY_APP_NAME.lock"
for lock_file in "$CURRENT_LOCK_FILE" "$LEGACY_LOCK_FILE"; do
    if [[ -e "$lock_file" || -L "$lock_file" ]]; then
        [[ -f "$lock_file" && ! -L "$lock_file" && -O "$lock_file" ]] \
            || die "unsafe lock file: $lock_file"
    fi
done
exec 8>>"$CURRENT_LOCK_FILE"
chmod 0600 -- "$CURRENT_LOCK_FILE"
flock -n 8 || die "another $CURRENT_APP_NAME operation is already running"
exec 9>>"$LEGACY_LOCK_FILE"
chmod 0600 -- "$LEGACY_LOCK_FILE"
flock -n 9 || die "the legacy installation is currently in use by another operation"

if [[ -e "$APP_DIR" || -L "$APP_DIR" ]]; then
    if [[ ! -d "$APP_DIR" || -L "$APP_DIR" ]] \
        || [[ ! -f "$APP_MARKER" || -L "$APP_MARKER" ]] \
        || [[ "$(<"$APP_MARKER")" != "$LEGACY_MARKER_VALUE" ]]; then
        die "$APP_DIR is not a strictly recognized legacy directory"
    fi
fi

if [[ -L "$LAUNCHER" ]]; then
    [[ "$(readlink -- "$LAUNCHER")" == "$EXPECTED_TARGET" ]] \
        || die "$LAUNCHER does not belong to the recognized legacy installation"
elif [[ -e "$LAUNCHER" ]]; then
    die "$LAUNCHER is not a recognized legacy launcher"
fi

if [[ -e "$DESKTOP_FILE" || -L "$DESKTOP_FILE" ]]; then
    if [[ ! -f "$DESKTOP_FILE" || -L "$DESKTOP_FILE" ]] \
        || ! grep -qx "$LEGACY_DESKTOP_MARKER" "$DESKTOP_FILE"; then
        die "$DESKTOP_FILE is not a recognized legacy desktop entry"
    fi
fi

if ((purge == 1)); then
    for target in "$CONFIG_DIR" "$STATE_DIR"; do
        [[ -e "$target" || -L "$target" ]] || continue
        if [[ ! -d "$target" || -L "$target" ]] \
            || [[ ! -f "$target/$LEGACY_MARKER_NAME" || -L "$target/$LEGACY_MARKER_NAME" ]] \
            || [[ "$(<"$target/$LEGACY_MARKER_NAME")" != "$LEGACY_MARKER_VALUE" ]]; then
            die "$target is not a strictly recognized legacy directory"
        fi
    done
fi

if ((dry_run == 1)); then
    found=0
    for target in "$LAUNCHER" "$DESKTOP_FILE" "$APP_DIR"; do
        if [[ -e "$target" || -L "$target" ]]; then
            printf 'Would remove %s\n' "$target"
            found=1
        fi
    done
    if ((purge == 1)); then
        for target in "$CONFIG_DIR" "$STATE_DIR"; do
            if [[ -e "$target" || -L "$target" ]]; then
                printf 'Would remove %s\n' "$target"
                found=1
            fi
        done
    fi
    ((found == 1)) || printf 'No recognized legacy user installation was found.\n'
    exit 0
fi

removed=0
if [[ -L "$LAUNCHER" ]]; then
    rm -f -- "$LAUNCHER"
    removed=1
fi
if [[ -f "$DESKTOP_FILE" && ! -L "$DESKTOP_FILE" ]]; then
    rm -f -- "$DESKTOP_FILE"
    removed=1
fi
if [[ -d "$APP_DIR" && ! -L "$APP_DIR" ]]; then
    rm -rf -- "$APP_DIR"
    removed=1
fi

if ((purge == 1)); then
    for target in "$CONFIG_DIR" "$STATE_DIR"; do
        if [[ -d "$target" && ! -L "$target" ]]; then
            rm -rf -- "$target"
            removed=1
        fi
    done
fi

if ((removed == 1)); then
    printf 'Recognized legacy user installation removed.\n'
else
    printf 'No recognized legacy user installation was found.\n'
fi
if ((purge == 0)); then
    printf 'Legacy configuration and logs, if present, were preserved.\n'
fi
if [[ -e /etc/udev/rules.d/70-reinkpy-et4800.rules \
    || -L /etc/udev/rules.d/70-reinkpy-et4800.rules ]]; then
    printf 'The legacy udev rule remains; remove it separately with sudo.\n'
fi
