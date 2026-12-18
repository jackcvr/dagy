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

# Optional transparent SOCKS5 bridge: expose host Unix socket on loopback TCP for sing-box sidecar
if [ -n "${AGY_SOCKS_UNIX:-}" ] && [ -n "${AGY_SOCKS_LOCAL_PORT:-}" ]; then
    if [ ! -S "${AGY_SOCKS_UNIX}" ]; then
        echo "dagy: SOCKS5 Unix socket '${AGY_SOCKS_UNIX}' not found." >&2
        exit 1
    fi
    socat "TCP-LISTEN:${AGY_SOCKS_LOCAL_PORT},bind=127.0.0.1,reuseaddr,fork" \
        "UNIX-CONNECT:${AGY_SOCKS_UNIX}" </dev/null >/dev/null 2>&1 &
    RELAY_PID=$!
    PORT_HEX="$(printf '%04X' "${AGY_SOCKS_LOCAL_PORT}")"
    RELAY_READY=0
    for _ in $(seq 1 50); do
        if grep -qi "0100007F:${PORT_HEX} 00000000:0000 0A" /proc/net/tcp 2>/dev/null; then
            RELAY_READY=1
            break
        fi
        if ! kill -0 "${RELAY_PID}" 2>/dev/null; then
            echo "dagy: local SOCKS5 relay exited unexpectedly." >&2
            exit 1
        fi
        sleep 0.05
    done
    if [ "${RELAY_READY}" != "1" ]; then
        echo "dagy: timed out waiting for local SOCKS5 relay." >&2
        exit 1
    fi
fi

if [ -n "${AGY_ENTRYPOINT_CMD:-}" ]; then
    exec "${AGY_ENTRYPOINT_CMD}" "$@"
fi

exec agy "$@"
