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

: "${AGY_DOCKER_IMAGE:=agy}"
: "${AGY_DOCKER_VOLUME:=agy-config}"
: "${AGY_DOCKER_MEMORY:=4g}"
: "${AGY_DOCKER_PIDS:=256}"
: "${AGY_DOCKER_DIND:=1}"
: "${AGY_DIND_IMAGE:=docker:dind}"
: "${AGY_DIND_VOLUME:=agy-dind-cache}"
: "${AGY_DIND_MEMORY:=4g}"
: "${AGY_DIND_PIDS:=512}"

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

# Run an agy container paired with an isolated per-session Docker-in-Docker sidecar.
# The sidecar shares its network namespace with agy so ports published by `docker compose`
# are reachable on localhost inside agy, and mounts ${PWD}:/app so Compose bind mounts work.
_agy_run_with_dind() {
    local use_cache="$1"
    shift

    (
        local session_id="$$-$(date +%s)-${RANDOM}"
        local dind_name="dagy-dind-${session_id}"
        local certs_vol="dagy-certs-${session_id}"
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

        _dagy_dind_cleanup() {
            trap - EXIT INT TERM
            docker stop -t 10 "${dind_name}" >/dev/null 2>&1 || true
            docker rm -f "${dind_name}" >/dev/null 2>&1 || true
            docker volume rm -f "${certs_vol}" >/dev/null 2>&1 || true
        }
        trap _dagy_dind_cleanup EXIT
        trap '_dagy_dind_cleanup; exit 130' INT
        trap '_dagy_dind_cleanup; exit 143' TERM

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
        local i
        for ((i = 0; i < 60; i++)); do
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

        local _AGY_DOCKER_ARGS=()
        _agy_docker_common_args
        docker run "${_AGY_DOCKER_ARGS[@]}" \
            --network="container:${dind_name}" \
            -v "${certs_vol}:/certs/client:ro" \
            -e DOCKER_HOST=tcp://127.0.0.1:2376 \
            -e DOCKER_TLS_VERIFY=1 \
            -e DOCKER_CERT_PATH=/certs/client \
            "$@"
    )
}

# Run agy in Docker on the current directory with persistent config/auth volume.
# The hardened container is the sandbox, so inner agy permission prompts are skipped.
dagy() {
    if [ "${AGY_DOCKER_DIND}" = "1" ]; then
        _agy_run_with_dind 1 \
            -v "${PWD}:/app" \
            -v "${AGY_DOCKER_VOLUME}:/home/agy/.gemini" \
            "${AGY_DOCKER_IMAGE}" --dangerously-skip-permissions "$@"
    else
        local _AGY_DOCKER_ARGS=()
        _agy_docker_common_args
        docker run "${_AGY_DOCKER_ARGS[@]}" \
            -v "${PWD}:/app" \
            -v "${AGY_DOCKER_VOLUME}:/home/agy/.gemini" \
            "${AGY_DOCKER_IMAGE}" --dangerously-skip-permissions "$@"
    fi
}

# Run agy with the current directory mounted read-only (safe review/Q&A, no DinD)
dagy-ro() {
    local _AGY_DOCKER_ARGS=()
    _agy_docker_common_args
    docker run "${_AGY_DOCKER_ARGS[@]}" \
        -v "${PWD}:/app:ro" \
        -v "${AGY_DOCKER_VOLUME}:/home/agy/.gemini" \
        "${AGY_DOCKER_IMAGE}" --dangerously-skip-permissions "$@"
}

# Run agy completely ephemerally (no persistent config/auth or DinD cache volumes)
dagy-tmp() {
    if [ "${AGY_DOCKER_DIND}" = "1" ]; then
        _agy_run_with_dind 0 \
            -v "${PWD}:/app" \
            "${AGY_DOCKER_IMAGE}" --dangerously-skip-permissions "$@"
    else
        local _AGY_DOCKER_ARGS=()
        _agy_docker_common_args
        docker run "${_AGY_DOCKER_ARGS[@]}" \
            -v "${PWD}:/app" \
            "${AGY_DOCKER_IMAGE}" --dangerously-skip-permissions "$@"
    fi
}

# Authenticate or manage login without mounting the current host directory
dagy-auth() {
    local _AGY_DOCKER_ARGS=()
    _agy_docker_common_args
    docker run "${_AGY_DOCKER_ARGS[@]}" \
        -v "${AGY_DOCKER_VOLUME}:/home/agy/.gemini" \
        "${AGY_DOCKER_IMAGE}" "$@"
}

# Drop into a bash shell inside the hardened agy container
dagy-shell() {
    if [ "${AGY_DOCKER_DIND}" = "1" ]; then
        _agy_run_with_dind 1 \
            --entrypoint /bin/bash \
            -v "${PWD}:/app" \
            -v "${AGY_DOCKER_VOLUME}:/home/agy/.gemini" \
            "${AGY_DOCKER_IMAGE}" "$@"
    else
        local _AGY_DOCKER_ARGS=()
        _agy_docker_common_args
        docker run "${_AGY_DOCKER_ARGS[@]}" \
            --entrypoint /bin/bash \
            -v "${PWD}:/app" \
            -v "${AGY_DOCKER_VOLUME}:/home/agy/.gemini" \
            "${AGY_DOCKER_IMAGE}" "$@"
    fi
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
