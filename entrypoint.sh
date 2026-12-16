#!/usr/bin/env bash
set -euo pipefail

# Ensure runtime and persistent state directories exist (including on fresh volumes)
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp/runtime-$(id -u)}"
mkdir -p -m 0700 "${XDG_RUNTIME_DIR}"
mkdir -p \
    "${HOME}/.gemini/antigravity-cli" \
    "${PRE_COMMIT_HOME:-${HOME}/.gemini/cache/pre-commit}" \
    "${XDG_DATA_HOME:-${HOME}/.local/share}/keyrings"

# Start a private D-Bus session and unlock gnome-keyring for headless OAuth token storage
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && command -v dbus-daemon >/dev/null 2>&1; then
    if DBUS_ADDR="$(dbus-daemon --session --fork --print-address 2>/dev/null)"; then
        export DBUS_SESSION_BUS_ADDRESS="${DBUS_ADDR}"
    fi
fi

if [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ] && command -v gnome-keyring-daemon >/dev/null 2>&1; then
    KEYRING_PASS="${AGY_KEYRING_PASSWORD:-}"
    while IFS= read -r line; do
        case "$line" in
            *=*) export "$line" ;;
        esac
    done < <(printf '%s\n' "${KEYRING_PASS}" | gnome-keyring-daemon --start --unlock --components=secrets 2>/dev/null || true)
fi

exec agy "$@"
