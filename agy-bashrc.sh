# Source this file from ~/.bashrc:
#   source /home/jack/projects/agy-docker/agy-bashrc.sh
#
# Optional: override defaults before or after sourcing:
#   AGY_DOCKER_IMAGE=agy
#   AGY_DOCKER_VOLUME=agy-config
#   AGY_DOCKER_MEMORY=4g
#   AGY_DOCKER_PIDS=256

: "${AGY_DOCKER_IMAGE:=agy}"
: "${AGY_DOCKER_VOLUME:=agy-config}"
: "${AGY_DOCKER_MEMORY:=4g}"
: "${AGY_DOCKER_PIDS:=256}"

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

# Run agy in Docker on the current directory with persistent config/auth volume
dagy() {
    local _AGY_DOCKER_ARGS=()
    _agy_docker_common_args
    docker run "${_AGY_DOCKER_ARGS[@]}" \
        -v "${PWD}:/app" \
        -v "${AGY_DOCKER_VOLUME}:/home/agy/.gemini" \
        "${AGY_DOCKER_IMAGE}" "$@"
}

# Run agy with the current directory mounted read-only (safe review/Q&A)
dagy-ro() {
    local _AGY_DOCKER_ARGS=()
    _agy_docker_common_args
    docker run "${_AGY_DOCKER_ARGS[@]}" \
        -v "${PWD}:/app:ro" \
        -v "${AGY_DOCKER_VOLUME}:/home/agy/.gemini" \
        "${AGY_DOCKER_IMAGE}" "$@"
}

# Run agy completely ephemerally (no persistent config/auth volume)
dagy-tmp() {
    local _AGY_DOCKER_ARGS=()
    _agy_docker_common_args
    docker run "${_AGY_DOCKER_ARGS[@]}" \
        -v "${PWD}:/app" \
        "${AGY_DOCKER_IMAGE}" "$@"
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
    local _AGY_DOCKER_ARGS=()
    _agy_docker_common_args
    docker run "${_AGY_DOCKER_ARGS[@]}" \
        --entrypoint /bin/bash \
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
alias dagy-yolo='dagy --dangerously-skip-permissions'
alias dagy-update='dagy-build --no-cache'
