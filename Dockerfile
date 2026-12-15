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
        ripgrep \
        tini \
        unzip \
        xz-utils \
    && dbus-uuidgen --ensure \
    && rm -rf /var/lib/apt/lists/*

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
    LANG="C.UTF-8" \
    LC_ALL="C.UTF-8" \
    TERM="xterm-256color" \
    COLORTERM="truecolor"

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/agy-entrypoint"]
