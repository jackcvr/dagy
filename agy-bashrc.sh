# Source this file from ~/.bashrc:
#   source /home/jack/projects/agy-docker/agy-bashrc.sh
#
# Optional: override defaults before or after sourcing:
#   AGY_DOCKER_IMAGE=agy
#   AGY_DOCKER_VOLUME=agy-config
#   AGY_DOCKER_MEMORY=4g
#   AGY_DOCKER_PIDS=256
#   AGY_DOCKER_DIND=1
#   AGY_DIND_IMAGE=docker:dind
#   AGY_DIND_VOLUME=agy-dind-cache
#   AGY_DIND_MEMORY=4g
#   AGY_DIND_PIDS=512
#   AGY_SOCKS_PORT=2222
#   AGY_SOCKS_HOST=127.0.0.1
#   AGY_SINGBOX_IMAGE=ghcr.io/sagernet/sing-box:latest

: "${AGY_DOCKER_IMAGE:=agy}"
: "${AGY_DOCKER_VOLUME:=agy-config}"
: "${AGY_DOCKER_MEMORY:=4g}"
: "${AGY_DOCKER_PIDS:=256}"
: "${AGY_DOCKER_DIND:=1}"
: "${AGY_DIND_IMAGE:=docker:dind}"
: "${AGY_DIND_VOLUME:=agy-dind-cache}"
: "${AGY_DIND_MEMORY:=4g}"
: "${AGY_DIND_PIDS:=512}"
: "${AGY_SOCKS_PORT:=}"
: "${AGY_SOCKS_HOST:=127.0.0.1}"
: "${AGY_SINGBOX_IMAGE:=ghcr.io/sagernet/sing-box:latest}"

AGY_DOCKER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"

_agy_docker_common_args() {
    _AGY_DOCKER_ARGS=(
        --rm
        --cap-drop=ALL
        --security-opt=no-new-privileges:true
        --pids-limit="${AGY_DOCKER_PIDS}"
        --memory="${AGY_DOCKER_MEMORY}"
        -w /app
    )

    if [ -t 0 ] && [ -t 1 ]; then
        _AGY_DOCKER_ARGS+=(-it)
    elif [ ! -t 0 ]; then
        _AGY_DOCKER_ARGS+=(-i)
    fi

    if [ -n "${TERM:-}" ]; then
        _AGY_DOCKER_ARGS+=(-e TERM)
    fi

    if [ -n "${GEMINI_API_KEY:-}" ]; then
        _AGY_DOCKER_ARGS+=(-e GEMINI_API_KEY)
    fi

    if [ -n "${AGY_KEYRING_PASSWORD:-}" ]; then
        _AGY_DOCKER_ARGS+=(-e AGY_KEYRING_PASSWORD)
    fi
}

_agy_check_tcp() {
    local host="$1"
    local port="$2"
    socat -T1 /dev/null "TCP:${host}:${port},connect-timeout=2" </dev/null >/dev/null 2>&1
}

# Run an agy container with optional transparent SOCKS5 networking sidecar (when AGY_SOCKS_PORT
# is set) and/or an isolated per-session Docker-in-Docker sidecar (when use_dind=1).
#
# When AGY_SOCKS_PORT is set, a sing-box sidecar runs with --network=none and routes all TCP and
# DNS (via Fake-IP) through a per-session Unix socket bridged to host ${AGY_SOCKS_HOST}:${AGY_SOCKS_PORT}.
# No extra Docker network or proxy environment variables are needed, and direct internet egress is impossible.
_agy_run() {
    local use_dind="$1"
    local use_cache="$2"
    shift 2

    if [ "${use_dind}" != "1" ] && [ -z "${AGY_SOCKS_PORT:-}" ]; then
        local _AGY_DOCKER_ARGS=()
        _agy_docker_common_args
        docker run "${_AGY_DOCKER_ARGS[@]}" "$@"
        return $?
    fi

    (
        local session_id="$$-$(date +%s)-${RANDOM}"
        local net_name=""
        local dind_name=""
        local certs_vol=""
        local socks_dir=""
        local socks_sock=""
        local relay_pid=""
        local local_socks_port=19841
        local shared_net_container=""
        local extra_agy_args=()

        _dagy_cleanup() {
            trap - EXIT INT TERM
            if [ -n "${dind_name}" ]; then
                docker stop -t 10 "${dind_name}" >/dev/null 2>&1 || true
                docker rm -f "${dind_name}" >/dev/null 2>&1 || true
            fi
            if [ -n "${certs_vol}" ]; then
                docker volume rm -f "${certs_vol}" >/dev/null 2>&1 || true
            fi
            if [ -n "${net_name}" ]; then
                docker stop -t 3 "${net_name}" >/dev/null 2>&1 || true
                docker rm -f "${net_name}" >/dev/null 2>&1 || true
            fi
            if [ -n "${relay_pid}" ]; then
                kill "${relay_pid}" >/dev/null 2>&1 || true
                wait "${relay_pid}" >/dev/null 2>&1 || true
            fi
            if [ -n "${socks_dir}" ] && [ -d "${socks_dir}" ]; then
                rm -rf "${socks_dir}" >/dev/null 2>&1 || true
            fi
        }
        trap _dagy_cleanup EXIT
        trap '_dagy_cleanup; exit 130' INT
        trap '_dagy_cleanup; exit 143' TERM

        if [ -n "${AGY_SOCKS_PORT:-}" ]; then
            if ! command -v socat >/dev/null 2>&1; then
                echo "dagy: AGY_SOCKS_PORT requires 'socat' on the host." >&2
                exit 1
            fi

            if ! [[ "${AGY_SOCKS_PORT}" =~ ^[0-9]+$ ]] || [ "${AGY_SOCKS_PORT}" -lt 1 ] || [ "${AGY_SOCKS_PORT}" -gt 65535 ]; then
                echo "dagy: invalid AGY_SOCKS_PORT '${AGY_SOCKS_PORT}' (expected 1-65535)." >&2
                exit 1
            fi

            if ! _agy_check_tcp "${AGY_SOCKS_HOST}" "${AGY_SOCKS_PORT}"; then
                echo "dagy: SOCKS5 proxy at ${AGY_SOCKS_HOST}:${AGY_SOCKS_PORT} is not reachable." >&2
                exit 1
            fi

            if ! socks_dir="$(mktemp -d "${TMPDIR:-/tmp}/dagy-socks-XXXXXX")"; then
                echo "dagy: failed to create temporary directory for SOCKS5 socket." >&2
                exit 1
            fi
            chmod 700 "${socks_dir}"
            socks_sock="${socks_dir}/socks.sock"

            socat "UNIX-LISTEN:${socks_sock},fork,reuseaddr,mode=600" \
                "TCP:${AGY_SOCKS_HOST}:${AGY_SOCKS_PORT}" </dev/null >/dev/null 2>&1 &
            relay_pid=$!

            local i
            local sock_ready=0
            for ((i = 0; i < 60; i++)); do
                if [ -S "${socks_sock}" ]; then
                    sock_ready=1
                    break
                fi
                if ! kill -0 "${relay_pid}" 2>/dev/null; then
                    echo "dagy: host SOCKS5 relay exited unexpectedly." >&2
                    exit 1
                fi
                sleep 0.05
            done
            if [ "${sock_ready}" != "1" ]; then
                echo "dagy: timed out waiting for host SOCKS5 Unix socket." >&2
                exit 1
            fi

            local sb_config="${socks_dir}/sing-box.json"
            cat <<EOF > "${sb_config}"
{
  "log": {
    "level": "warn"
  },
  "dns": {
    "servers": [
      {
        "tag": "remote-dns",
        "type": "tcp",
        "server": "1.1.1.1",
        "detour": "socks-out"
      },
      {
        "tag": "fakeip",
        "type": "fakeip",
        "inet4_range": "198.18.0.0/15"
      }
    ],
    "rules": [
      {
        "query_type": ["A", "AAAA"],
        "server": "fakeip"
      }
    ],
    "final": "remote-dns",
    "strategy": "ipv4_only"
  },
  "inbounds": [
    {
      "type": "tun",
      "tag": "tun-in",
      "interface_name": "tun0",
      "address": ["172.19.0.1/30"],
      "mtu": 1500,
      "auto_route": false,
      "stack": "gvisor"
    }
  ],
  "outbounds": [
    {
      "type": "socks",
      "tag": "socks-out",
      "server": "127.0.0.1",
      "server_port": ${local_socks_port},
      "version": "5"
    }
  ],
  "route": {
    "rules": [
      {
        "action": "sniff"
      },
      {
        "protocol": "dns",
        "action": "hijack-dns"
      }
    ],
    "final": "socks-out"
  }
}
EOF
            chmod 644 "${sb_config}"

            net_name="dagy-net-${session_id}"
            if ! docker run -d \
                --name "${net_name}" \
                --network=none \
                --cap-drop=ALL \
                --cap-add=NET_ADMIN \
                --device=/dev/net/tun:/dev/net/tun \
                --dns=172.19.0.2 \
                --memory=256m \
                --pids-limit=128 \
                -v "${sb_config}:/etc/sing-box/config.json:ro" \
                --entrypoint /bin/sh \
                "${AGY_SINGBOX_IMAGE}" -c '
                    sing-box run -c /etc/sing-box/config.json &
                    SB_PID=$!
                    trap "kill -TERM $SB_PID 2>/dev/null" TERM INT
                    i=0
                    while [ "$i" -lt 50 ]; do
                        if ip link show tun0 >/dev/null 2>&1; then
                            ip route replace default dev tun0
                            break
                        fi
                        kill -0 "$SB_PID" 2>/dev/null || wait "$SB_PID"
                        sleep 0.1
                        i=$((i + 1))
                    done
                    wait "$SB_PID"
                ' >/dev/null; then
                echo "dagy: failed to start transparent proxy sidecar (${AGY_SINGBOX_IMAGE})." >&2
                exit 1
            fi

            local net_ready=0
            for ((i = 0; i < 60; i++)); do
                if [ "$(docker inspect -f '{{.State.Running}}' "${net_name}" 2>/dev/null)" != "true" ]; then
                    echo "dagy: transparent proxy sidecar exited unexpectedly:" >&2
                    docker logs "${net_name}" >&2 || true
                    exit 1
                fi
                if docker exec "${net_name}" ip route show default 2>/dev/null | grep -q "dev tun0"; then
                    net_ready=1
                    break
                fi
                sleep 0.1
            done
            if [ "${net_ready}" != "1" ]; then
                echo "dagy: timed out waiting for transparent proxy sidecar:" >&2
                docker logs "${net_name}" >&2 || true
                exit 1
            fi

            shared_net_container="${net_name}"
            extra_agy_args+=(
                -v "${socks_sock}:/tmp/dagy-socks.sock"
                -e AGY_SOCKS_UNIX=/tmp/dagy-socks.sock
                -e "AGY_SOCKS_LOCAL_PORT=${local_socks_port}"
            )
        fi

        if [ "${use_dind}" = "1" ]; then
            dind_name="dagy-dind-${session_id}"
            certs_vol="dagy-certs-${session_id}"
            local dind_data_dir="/var/lib/docker"
            local dind_args=(
                -d
                --privileged
                --name "${dind_name}"
                --memory="${AGY_DIND_MEMORY}"
                --pids-limit="${AGY_DIND_PIDS}"
                -e DOCKER_TLS_CERTDIR=/certs
                -v "${PWD}:/app"
                -v "${certs_vol}:/certs/client"
            )

            if [ -n "${shared_net_container}" ]; then
                dind_args+=(--network="container:${shared_net_container}")
            fi

            if [[ "${AGY_DIND_IMAGE}" == *rootless* ]]; then
                dind_data_dir="/home/rootless/.local/share/docker"
            fi

            if [ "${use_cache}" = "1" ] && [ -n "${AGY_DIND_VOLUME:-}" ]; then
                if [ -z "$(docker ps -q --filter "volume=${AGY_DIND_VOLUME}" 2>/dev/null)" ]; then
                    dind_args+=(-v "${AGY_DIND_VOLUME}:${dind_data_dir}")
                else
                    echo "dagy: DinD cache volume '${AGY_DIND_VOLUME}' is in use by another session; using ephemeral Docker storage." >&2
                fi
            fi

            if ! docker volume create "${certs_vol}" >/dev/null; then
                echo "dagy: failed to create temporary TLS certificate volume." >&2
                exit 1
            fi

            if ! docker run "${dind_args[@]}" "${AGY_DIND_IMAGE}" >/dev/null; then
                echo "dagy: failed to start DinD sidecar (${AGY_DIND_IMAGE})." >&2
                exit 1
            fi

            # Wait for the DinD daemon and mTLS client certificates to become ready
            local ready=0
            local j
            for ((j = 0; j < 60; j++)); do
                if [ "$(docker inspect -f '{{.State.Running}}' "${dind_name}" 2>/dev/null)" != "true" ]; then
                    echo "dagy: DinD sidecar exited unexpectedly:" >&2
                    docker logs "${dind_name}" >&2 || true
                    exit 1
                fi
                if docker exec \
                    -e DOCKER_HOST=tcp://127.0.0.1:2376 \
                    -e DOCKER_TLS_VERIFY=1 \
                    -e DOCKER_CERT_PATH=/certs/client \
                    "${dind_name}" docker info >/dev/null 2>&1; then
                    ready=1
                    break
                fi
                sleep 0.5
            done

            if [ "${ready}" != "1" ]; then
                echo "dagy: timed out waiting for DinD sidecar to become ready:" >&2
                docker logs "${dind_name}" >&2 || true
                exit 1
            fi

            if [ -z "${shared_net_container}" ]; then
                shared_net_container="${dind_name}"
            fi

            extra_agy_args+=(
                -v "${certs_vol}:/certs/client:ro"
                -e DOCKER_HOST=tcp://127.0.0.1:2376
                -e DOCKER_TLS_VERIFY=1
                -e DOCKER_CERT_PATH=/certs/client
            )
        fi

        local _AGY_DOCKER_ARGS=()
        _agy_docker_common_args
        docker run "${_AGY_DOCKER_ARGS[@]}" \
            --network="container:${shared_net_container}" \
            "${extra_agy_args[@]}" \
            "$@"
    )
}

# Run agy in Docker on the current directory with persistent config/auth volume.
# The hardened container is the sandbox, so inner agy permission prompts are skipped.
dagy() {
    _agy_run "${AGY_DOCKER_DIND}" 1 \
        -v "${PWD}:/app" \
        -v "${AGY_DOCKER_VOLUME}:/home/agy/.gemini" \
        "${AGY_DOCKER_IMAGE}" --dangerously-skip-permissions "$@"
}

# Run agy with the current directory mounted read-only (safe review/Q&A, no DinD)
dagy-ro() {
    _agy_run 0 0 \
        -v "${PWD}:/app:ro" \
        -v "${AGY_DOCKER_VOLUME}:/home/agy/.gemini" \
        "${AGY_DOCKER_IMAGE}" --dangerously-skip-permissions "$@"
}

# Run agy completely ephemerally (no persistent config/auth or DinD cache volumes)
dagy-tmp() {
    _agy_run "${AGY_DOCKER_DIND}" 0 \
        -v "${PWD}:/app" \
        "${AGY_DOCKER_IMAGE}" --dangerously-skip-permissions "$@"
}

# Authenticate or manage login without mounting the current host directory
dagy-auth() {
    _agy_run 0 0 \
        -v "${AGY_DOCKER_VOLUME}:/home/agy/.gemini" \
        "${AGY_DOCKER_IMAGE}" "$@"
}

# Drop into a bash shell inside the hardened agy container
dagy-shell() {
    _agy_run "${AGY_DOCKER_DIND}" 1 \
        -e AGY_ENTRYPOINT_CMD=/bin/bash \
        -v "${PWD}:/app" \
        -v "${AGY_DOCKER_VOLUME}:/home/agy/.gemini" \
        "${AGY_DOCKER_IMAGE}" "$@"
}

# Build (or rebuild) the agy Docker image matching host UID/GID
dagy-build() {
    docker build \
        --build-arg "UID=$(id -u)" \
        --build-arg "GID=$(id -g)" \
        -t "${AGY_DOCKER_IMAGE}" \
        "$@" \
        "${AGY_DOCKER_DIR}"
}

# Convenience aliases
alias dagy-login='dagy-auth login --no-browser'
alias dagy-logout='dagy-auth logout'
alias dagy-status='dagy-auth login --status'
alias dagy-c='dagy --continue'
alias dagy-r='dagy --resume'
alias dagy-p='dagy --print'
alias dagy-nodind='AGY_DOCKER_DIND=0 dagy'
alias dagy-update='dagy-build --no-cache'
