# syntax=docker/dockerfile:1

FROM debian:bookworm-slim

ARG DEBIAN_FRONTEND=noninteractive
ARG USERNAME=agy
ARG UID=1000
ARG GID=1000

# Core runtime dependencies, headless keyring support for OAuth, and basic CLI tools
RUN apt-get update && apt-get install -y --no-install-recommends \
        bash \
        ca-certificates \
        curl \
        dbus \
        git \
        gnome-keyring \
        jq \
        less \
        libsecret-1-0 \
        procps \
        python3 \
        python3-venv \
        ripgrep \
        socat \
        tini \
        unzip \
        xz-utils \
    && dbus-uuidgen --ensure \
    && rm -rf /var/lib/apt/lists/*

# Install Docker CLI, Buildx, and Compose plugins (client only; daemon runs in DinD sidecar)
RUN set -eux; \
    install -m 0755 -d /etc/apt/keyrings; \
    curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc; \
    chmod a+r /etc/apt/keyrings/docker.asc; \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian bookworm stable" \
        > /etc/apt/sources.list.d/docker.list; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        docker-ce-cli \
        docker-buildx-plugin \
        docker-compose-plugin; \
    rm -rf /var/lib/apt/lists/*; \
    docker --version; \
    docker compose version

# Install pre-commit into a root-owned virtualenv (read-only at runtime)
RUN set -eux; \
    python3 -m venv /opt/pre-commit; \
    /opt/pre-commit/bin/pip install --no-cache-dir --upgrade pre-commit; \
    ln -s /opt/pre-commit/bin/pre-commit /usr/local/bin/pre-commit; \
    chown -R root:root /opt/pre-commit; \
    pre-commit --version

# Install Antigravity CLI (agy) into /usr/local/bin owned by root (read-only at runtime)
RUN set -eux; \
    export HOME=/tmp/agy-install; \
    mkdir -p "$HOME/.local/bin"; \
    curl -fsSL https://antigravity.google/cli/install.sh | bash; \
    AGY_BIN="$(find "$HOME" /usr/local/bin -maxdepth 4 -type f -name agy -perm -u+x | head -n 1)"; \
    test -n "$AGY_BIN"; \
    if [ "$AGY_BIN" != "/usr/local/bin/agy" ]; then \
        install -o root -g root -m 0755 "$AGY_BIN" /usr/local/bin/agy; \
    else \
        chown root:root /usr/local/bin/agy && chmod 0755 /usr/local/bin/agy; \
    fi; \
    rm -rf "$HOME"; \
    /usr/local/bin/agy --version

# Create an unprivileged user (no sudo) matching typical host UID/GID
RUN set -eux; \
    groupadd --gid "${GID}" "${USERNAME}"; \
    useradd --uid "${UID}" --gid "${GID}" --create-home --shell /bin/bash "${USERNAME}"; \
    mkdir -p \
        /app \
        "/home/${USERNAME}/.gemini/antigravity-cli" \
        "/home/${USERNAME}/.gemini/cache/pre-commit" \
        "/home/${USERNAME}/.gemini/xdg-data/keyrings"; \
    chown -R "${UID}:${GID}" /app "/home/${USERNAME}"

# Allow git operations in bind-mounted /app regardless of host ownership
RUN git config --system safe.directory /app

COPY entrypoint.sh /usr/local/bin/agy-entrypoint
RUN chown root:root /usr/local/bin/agy-entrypoint && chmod 0755 /usr/local/bin/agy-entrypoint

USER ${USERNAME}
WORKDIR /app

ENV HOME="/home/${USERNAME}" \
    XDG_DATA_HOME="/home/${USERNAME}/.gemini/xdg-data" \
    PRE_COMMIT_HOME="/home/${USERNAME}/.gemini/cache/pre-commit" \
    LANG="C.UTF-8" \
    LC_ALL="C.UTF-8" \
    TERM="xterm-256color" \
    COLORTERM="truecolor"

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/agy-entrypoint"]
