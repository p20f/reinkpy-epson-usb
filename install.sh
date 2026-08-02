#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later

set -euo pipefail
IFS=$'\n\t'
umask 077

APP_NAME="reinkpy-epson-usb"
MARKER_NAME=".managed-by-reinkpy-epson-usb"
MARKER_VALUE="reinkpy-epson-usb managed directory v1"
DESKTOP_MARKER="X-ReInkPyEpsonUSB-Managed=true"
PROJECT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
PYTHON_BIN="${PYTHON:-python3}"

usage() {
    cat <<'EOF'
Usage: ./install.sh

Installs the application for the current user. It never installs system
packages and never invokes sudo. Install exact USB permissions separately with:

    sudo ./scripts/install-udev.sh

When running through the Windows WSL helper, USB access is temporary and no
persistent udev rule is required.
EOF
}

die() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

if (($# > 0)); then
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        *)
            usage >&2
            exit 2
            ;;
    esac
fi

[[ "$(uname -s)" == "Linux" ]] || die "this installer supports Linux only"
((EUID != 0)) || die "run this script as a regular user, without sudo"
is_wsl=0
if [[ -r /proc/sys/kernel/osrelease ]] \
    && grep -qiE '(microsoft|wsl)' /proc/sys/kernel/osrelease; then
    is_wsl=1
fi
command -v "$PYTHON_BIN" >/dev/null 2>&1 || die "Python 3.11 or later was not found"
command -v git >/dev/null 2>&1 || die "git is required for the pinned ReInkPy dependency"

"$PYTHON_BIN" -c 'import sys; raise SystemExit(0 if sys.version_info >= (3, 11) else 1)' \
    || die "Python 3.11 or later is required"
"$PYTHON_BIN" -m venv --help >/dev/null 2>&1 \
    || die "the Python venv module is unavailable"

DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
BIN_HOME="${XDG_BIN_HOME:-$HOME/.local/bin}"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
APP_DIR="$DATA_HOME/$APP_NAME"
APP_MARKER="$APP_DIR/$MARKER_NAME"
RELEASES_DIR="$APP_DIR/releases"
CURRENT_LINK="$APP_DIR/current"
LAUNCHER="$BIN_HOME/$APP_NAME"
APPLICATIONS_DIR="$DATA_HOME/applications"
DESKTOP_FILE="$APPLICATIONS_DIR/$APP_NAME.desktop"
CONFIG_DIR="$CONFIG_HOME/$APP_NAME"
STATE_DIR="$STATE_HOME/$APP_NAME"
LEGACY_APP_NAME="reinkpy-et4800"
LEGACY_APP_DIR="$DATA_HOME/$LEGACY_APP_NAME"
LEGACY_LAUNCHER="$BIN_HOME/$LEGACY_APP_NAME"
LEGACY_DESKTOP_FILE="$APPLICATIONS_DIR/$LEGACY_APP_NAME.desktop"
LEGACY_UDEV_RULE="/etc/udev/rules.d/70-$LEGACY_APP_NAME.rules"

case "$APP_DIR" in
    /*/reinkpy-epson-usb) ;;
    *) die "XDG_DATA_HOME must resolve to a safe absolute application path" ;;
esac
case "$BIN_HOME" in
    /*) ;;
    *) die "XDG_BIN_HOME must be an absolute path" ;;
esac
case "$CONFIG_DIR:$STATE_DIR" in
    /*/reinkpy-epson-usb:/*/reinkpy-epson-usb) ;;
    *) die "XDG_CONFIG_HOME and XDG_STATE_HOME must be safe absolute paths" ;;
esac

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

LEGACY_LOCK_FILE="$RUNTIME_DIR/$LEGACY_APP_NAME.lock"
if [[ -e "$LEGACY_LOCK_FILE" || -L "$LEGACY_LOCK_FILE" ]]; then
    [[ -f "$LEGACY_LOCK_FILE" && ! -L "$LEGACY_LOCK_FILE" && -O "$LEGACY_LOCK_FILE" ]] \
        || die "unsafe legacy lock file: $LEGACY_LOCK_FILE"
fi
exec 8>>"$LEGACY_LOCK_FILE"
chmod 0600 -- "$LEGACY_LOCK_FILE"
flock -n 8 || die "the legacy installation is currently in use by another operation"

if [[ -e "$LEGACY_APP_DIR" || -L "$LEGACY_APP_DIR" \
    || -e "$LEGACY_LAUNCHER" || -L "$LEGACY_LAUNCHER" \
    || -e "$LEGACY_DESKTOP_FILE" || -L "$LEGACY_DESKTOP_FILE" ]]; then
    die "a legacy ET-4800-only installation is still active; run ./scripts/remove-legacy-user-installation.sh first"
fi
if [[ -e "$LEGACY_UDEV_RULE" || -L "$LEGACY_UDEV_RULE" ]]; then
    die "the legacy ET-4800 udev rule is still installed; run sudo ./scripts/uninstall-udev.sh --legacy first"
fi

if [[ -L "$APP_DIR" ]]; then
    die "$APP_DIR is a symbolic link and will not be used"
elif [[ -e "$APP_DIR" ]]; then
    [[ -d "$APP_DIR" && ! -L "$APP_DIR" ]] \
        || die "$APP_DIR is not a regular managed directory"
    if [[ ! -f "$APP_MARKER" || -L "$APP_MARKER" ]] \
        || [[ "$(<"$APP_MARKER")" != "$MARKER_VALUE" ]]; then
        die "$APP_DIR exists but is not owned by this project"
    fi
    chmod 0700 -- "$APP_DIR"
    chmod 0600 -- "$APP_MARKER"
fi
if [[ -e "$RELEASES_DIR" || -L "$RELEASES_DIR" ]]; then
    [[ -d "$RELEASES_DIR" && ! -L "$RELEASES_DIR" ]] \
        || die "$RELEASES_DIR is not a regular managed directory"
fi

if [[ -e "$LAUNCHER" && ! -L "$LAUNCHER" ]]; then
    die "$LAUNCHER exists and is not a symbolic link; it will not be overwritten"
fi
if [[ -L "$LAUNCHER" ]]; then
    existing_target="$(readlink -- "$LAUNCHER")"
    expected_target="$CURRENT_LINK/venv/bin/$APP_NAME"
    [[ "$existing_target" == "$expected_target" ]] \
        || die "$LAUNCHER belongs to another installation"
fi
if [[ -e "$DESKTOP_FILE" || -L "$DESKTOP_FILE" ]]; then
    if [[ ! -f "$DESKTOP_FILE" || -L "$DESKTOP_FILE" ]] \
        || ! grep -qx "$DESKTOP_MARKER" "$DESKTOP_FILE"; then
        die "$DESKTOP_FILE exists but is not managed by this project"
    fi
fi
if [[ -e "$CURRENT_LINK" && ! -L "$CURRENT_LINK" ]]; then
    die "$CURRENT_LINK exists but is not a symbolic link"
fi

case "$LAUNCHER" in
    *'"'*|*'`'*|*'$'*|*$'\\'*|*'%'*)
        die "the install path contains characters unsupported by desktop entries"
        ;;
esac
if [[ "$LAUNCHER" == *$'\n'* || "$LAUNCHER" == *$'\r'* || "$LAUNCHER" == *$'\t'* ]]; then
    die "the install path contains unsupported control characters"
fi

PROJECT_VERSION="$(
    "$PYTHON_BIN" -c \
        'import pathlib, sys, tomllib; print(tomllib.loads(pathlib.Path(sys.argv[1]).read_text())["project"]["version"])' \
        "$PROJECT_DIR/pyproject.toml"
)"
RELEASE_ID="$PROJECT_VERSION-$(date -u +%Y%m%dT%H%M%SZ)-$$"
RELEASE_DIR="$RELEASES_DIR/$RELEASE_ID"
[[ ! -e "$RELEASE_DIR" && ! -L "$RELEASE_DIR" ]] \
    || die "temporary release already exists: $RELEASE_DIR"
VENV_DIR="$RELEASE_DIR/venv"
CURRENT_TMP="$APP_DIR/.current.$$"
DESKTOP_TMP="$APPLICATIONS_DIR/.$APP_NAME.desktop.$$"
install_complete=0
current_switched=0
old_current_target=""
app_dir_created=0
config_dir_created=0
state_dir_created=0
if [[ -L "$CURRENT_LINK" ]]; then
    old_current_target="$(readlink -- "$CURRENT_LINK")"
fi

cleanup() {
    status=$?
    set +e
    rollback_ok=1
    rm -f -- "$CURRENT_TMP" "$DESKTOP_TMP"
    if ((install_complete == 0 && current_switched == 1)); then
        if [[ -n "$old_current_target" ]]; then
            rollback_link="$APP_DIR/.rollback.$$"
            rm -f -- "$rollback_link"
            ln -s -- "$old_current_target" "$rollback_link" || rollback_ok=0
            if ((rollback_ok == 1)); then
                mv -Tf -- "$rollback_link" "$CURRENT_LINK" || rollback_ok=0
            fi
        elif [[ -L "$CURRENT_LINK" ]] \
            && [[ "$(readlink -- "$CURRENT_LINK")" == "$RELEASE_DIR" ]]; then
            rm -f -- "$CURRENT_LINK" || rollback_ok=0
        fi
    fi
    if ((install_complete == 0 && rollback_ok == 1)) && [[ -d "$RELEASE_DIR" ]]; then
        if [[ -f "$RELEASE_DIR/$MARKER_NAME" && ! -L "$RELEASE_DIR/$MARKER_NAME" ]] \
            && [[ "$(<"$RELEASE_DIR/$MARKER_NAME")" == "$MARKER_VALUE" ]]; then
            rm -rf -- "$RELEASE_DIR"
        fi
    fi
    if ((install_complete == 0 && app_dir_created == 1)); then
        if [[ -L "$LAUNCHER" ]] \
            && [[ "$(readlink -- "$LAUNCHER")" == "$CURRENT_LINK/venv/bin/$APP_NAME" ]]; then
            rm -f -- "$LAUNCHER"
        fi
        rm -f -- "$APP_MARKER"
        rmdir -- "$RELEASES_DIR" "$APP_DIR" 2>/dev/null
    fi
    if ((install_complete == 0 && config_dir_created == 1)); then
        rm -f -- "$CONFIG_DIR/$MARKER_NAME"
        rmdir -- "$CONFIG_DIR" 2>/dev/null
    fi
    if ((install_complete == 0 && state_dir_created == 1)); then
        rm -f -- "$STATE_DIR/$MARKER_NAME"
        rmdir -- "$STATE_DIR" 2>/dev/null
    fi
    exit "$status"
}
trap cleanup EXIT

if [[ ! -e "$APP_DIR" ]]; then
    mkdir -p -- "$APP_DIR"
    chmod 0700 -- "$APP_DIR"
    printf '%s\n' "$MARKER_VALUE" >"$APP_MARKER"
    app_dir_created=1
fi
for managed_dir in "$CONFIG_DIR" "$STATE_DIR"; do
    if [[ ! -e "$managed_dir" ]]; then
        mkdir -p -- "$managed_dir"
        chmod 0700 -- "$managed_dir"
        printf '%s\n' "$MARKER_VALUE" >"$managed_dir/$MARKER_NAME"
        if [[ "$managed_dir" == "$CONFIG_DIR" ]]; then
            config_dir_created=1
        else
            state_dir_created=1
        fi
    elif [[ -d "$managed_dir" && ! -L "$managed_dir" ]] \
        && [[ -f "$managed_dir/$MARKER_NAME" && ! -L "$managed_dir/$MARKER_NAME" ]] \
        && [[ "$(<"$managed_dir/$MARKER_NAME")" == "$MARKER_VALUE" ]]; then
        chmod 0700 -- "$managed_dir"
        chmod 0600 -- "$managed_dir/$MARKER_NAME"
    else
        printf 'Warning: %s already exists and remains outside automatic management.\n' "$managed_dir" >&2
        printf '         Ensure it is not readable by other users before storing logs there.\n' >&2
    fi
done

mkdir -p -- "$RELEASES_DIR" "$BIN_HOME" "$APPLICATIONS_DIR"
mkdir -- "$RELEASE_DIR"
chmod 0700 -- "$RELEASES_DIR" "$RELEASE_DIR"
printf '%s\n' "$MARKER_VALUE" >"$RELEASE_DIR/$MARKER_NAME"
printf 'Creating an isolated Python environment...\n'
"$PYTHON_BIN" -m venv "$VENV_DIR"

if ! "$VENV_DIR/bin/python" -m pip --version >/dev/null 2>&1; then
    "$VENV_DIR/bin/python" -m ensurepip --upgrade
fi

printf 'Installing the wrapper and pinned ReInkPy revision...\n'
"$VENV_DIR/bin/python" -m pip install \
    --disable-pip-version-check \
    --constraint "$PROJECT_DIR/constraints.txt" \
    "$PROJECT_DIR"

printf 'Checking the UI, PyUSB, and libusb backend...\n'
"$VENV_DIR/bin/python" -c '
import reinkpy
from reinkpy import ui
from reinkpy.usb import AVAILABLE
import reinkpy_epson_usb
if not AVAILABLE:
    raise SystemExit("no libusb backend found; install libusb and try again")
'

{
    printf '%s\n' '[Desktop Entry]'
    printf '%s\n' 'Type=Application'
    printf '%s\n' 'Name=ReInkPy for Epson USB'
    printf '%s\n' 'Comment=Inspect and manage supported Epson printers over USB'
    printf 'Exec="%s"\n' "$LAUNCHER"
    printf '%s\n' 'Terminal=true'
    printf '%s\n' 'Icon=printer'
    printf '%s\n' 'Categories=Utility;System;'
    printf '%s\n' "$DESKTOP_MARKER"
} >"$DESKTOP_TMP"
chmod 0644 "$DESKTOP_TMP"

ln -s -- "$RELEASE_DIR" "$CURRENT_TMP"
mv -Tf -- "$CURRENT_TMP" "$CURRENT_LINK"
current_switched=1
ln -sfn -- "$CURRENT_LINK/venv/bin/$APP_NAME" "$LAUNCHER"
mv -f -- "$DESKTOP_TMP" "$DESKTOP_FILE"

install_complete=1

# The active release has already passed its smoke test, so old managed releases can be pruned.
for old_release in "$RELEASES_DIR"/*; do
    [[ -d "$old_release" ]] || continue
    [[ "$old_release" == "$RELEASE_DIR" ]] && continue
    if [[ ! -L "$old_release" ]] \
        && [[ -f "$old_release/$MARKER_NAME" && ! -L "$old_release/$MARKER_NAME" ]] \
        && [[ "$(<"$old_release/$MARKER_NAME")" == "$MARKER_VALUE" ]]; then
        rm -rf -- "$old_release"
    else
        printf 'Warning: preserving unrecognized release directory %s\n' "$old_release" >&2
    fi
done

trap - EXIT
printf '\nUser installation completed.\n'
printf 'Launcher: %s\n' "$LAUNCHER"
case ":${PATH:-}:" in
    *":$BIN_HOME:"*) ;;
    *)
        printf 'Warning: %s is not in the shell PATH.\n' "$BIN_HOME" >&2
        printf 'Use the Launcher path above or add that directory to PATH.\n' >&2
        ;;
esac
if ((is_wsl == 1)); then
    printf '\nWSL installation detected. Use the Windows helper to attach the printer\n'
    printf 'and grant temporary access; do not install a persistent udev rule.\n'
    printf 'Read-only diagnostics inside an attached session:\n'
    printf '  %q doctor\n' "$LAUNCHER"
else
    printf '\nConnect and power on the printer, then install an exact USB rule:\n'
    printf '  sudo %q/scripts/install-udev.sh\n' "$PROJECT_DIR"
    printf '\nReconnect the USB cable, then run the read-only diagnostics:\n'
    printf '  %q doctor\n' "$LAUNCHER"
fi
