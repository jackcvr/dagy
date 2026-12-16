# dagy

Run the [Antigravity CLI (`agy`)](https://antigravity.google/cli) inside a hardened, unprivileged Docker container with an isolated Docker-in-Docker (DinD) sidecar for running `docker` and `docker compose` tests.

`dagy` uses the container as the sandbox boundary—mounting only your current working directory into `/app`—so `agy` can run autonomously with `--dangerously-skip-permissions` without exposing the rest of your host system or your host Docker daemon.

## Features

- **Hardened `agy` container**: Runs as an unprivileged user (no `sudo`) with `--cap-drop=ALL`, `--security-opt=no-new-privileges:true`, `--rm`, memory limits, and PID limits.
- **Isolated Docker-in-Docker (`docker:dind`) sidecar**: Gives `agy` full `docker`, `docker buildx`, and `docker compose` support without mounting the host `/var/run/docker.sock`.
  - Authenticated over per-session mutual TLS (`DOCKER_TLS_VERIFY=1`).
  - Shares the sidecar's network namespace (`--network=container:...`) so ports published by `docker compose` are reachable on `localhost` inside `agy`.
  - Mounts `${PWD}:/app` into the sidecar so Compose bind mounts (`./...:/...`) resolve cleanly.
  - Caches pulled images/layers in a named volume (`agy-dind-cache`) and falls back automatically to ephemeral storage when multiple sessions run concurrently.
  - Tears down the sidecar and any nested Compose containers automatically on exit.
- **Host UID/GID matching**: Builds the container user with your host `UID`/`GID` so files edited in `/app` keep your ownership.
- **Persistent auth & config**: Stores Antigravity CLI state and headless `gnome-keyring` OAuth tokens in a named Docker volume (`agy-config` by default).
- **Flexible modes**: Standard DinD read-write (`dagy`), no-DinD (`dagy-nodind`), read-only review (`dagy-ro`), ephemeral (`dagy-tmp`), auth-only (`dagy-auth`), and shell debugging (`dagy-shell`).
- **Pipe & TTY aware**: Automatically attaches `-it` for interactive terminals and `-i` when reading from piped stdin.

## Prerequisites

- Docker
- Bash (for sourcing `agy-bashrc.sh`)

## Quick Start

1. **Clone the repository:**

   ```bash
   git clone git@github.com:jackcvr/dagy.git
   cd dagy
   ```

2. **Source the helper script in your `~/.bashrc` (from inside the cloned directory):**

   ```bash
   echo "source \"$(pwd)/agy-bashrc.sh\"" >> ~/.bashrc
   source ~/.bashrc
   ```

3. **Build the Docker image** (automatically matches your host `UID` and `GID`):

   ```bash
   dagy-build
   ```

4. **Authenticate:**

   - **OAuth (stored in the persistent Docker volume):**

     ```bash
     dagy-login
     ```

   - **Or via API key:**

     ```bash
     export GEMINI_API_KEY="your-api-key"
     ```

5. **Run in any project directory:**

   ```bash
   cd /path/to/your/project
   dagy
   ```

   *(The first run pulls `docker:dind` automatically if it isn't already present locally.)*

## Commands & Aliases

### Functions

| Command | Description |
| --- | --- |
| `dagy [args...]` | Run `agy` on `$PWD:/app` with the persistent config volume, `--dangerously-skip-permissions`, and an isolated DinD sidecar (when `AGY_DOCKER_DIND=1`). |
| `dagy-ro [args...]` | Mount `$PWD:/app:ro` read-only with **no DinD sidecar** for safe code review and Q&A. |
| `dagy-tmp [args...]` | Ephemeral run on `$PWD:/app` with no persistent config/auth or DinD cache volumes. |
| `dagy-auth [args...]` | Run `agy` with only the config volume mounted (no host directory, no DinD) for auth management. |
| `dagy-shell [args...]` | Start a `/bin/bash` shell inside the hardened container with `$PWD:/app`, config volume, and DinD sidecar (when `AGY_DOCKER_DIND=1`). |
| `dagy-build [args...]` | Build (or rebuild) the Docker image using your current `UID` and `GID`. |

### Aliases

| Alias | Equivalent | Description |
| --- | --- | --- |
| `dagy-nodind` | `AGY_DOCKER_DIND=0 dagy` | Run `dagy` without starting a DinD sidecar (faster startup, zero privileged containers). |
| `dagy-login` | `dagy-auth login --no-browser` | Sign in using headless OAuth flow. |
| `dagy-logout` | `dagy-auth logout` | Log out of the saved session. |
| `dagy-status` | `dagy-auth login --status` | Check current authentication status. |
| `dagy-c` | `dagy --continue` | Continue the most recent conversation. |
| `dagy-r` | `dagy --resume` | Resume a previous conversation. |
| `dagy-p` | `dagy --print` | Run in non-interactive print mode. |
| `dagy-update` | `dagy-build --no-cache` | Rebuild the image without cache to pull the latest `agy` CLI. |

## Configuration

You can override defaults via environment variables before or after sourcing `agy-bashrc.sh`:

| Variable | Default | Description |
| --- | --- | --- |
| `AGY_DOCKER_IMAGE` | `agy` | Docker image name/tag to build and run. |
| `AGY_DOCKER_VOLUME` | `agy-config` | Named Docker volume mounted to `/home/agy/.gemini` for config, history, and keyring storage. |
| `AGY_DOCKER_MEMORY` | `4g` | Memory limit for the `agy` container (`--memory`). |
| `AGY_DOCKER_PIDS` | `256` | Process limit for the `agy` container (`--pids-limit`). |
| `AGY_DOCKER_DIND` | `1` | Set to `1` to start an isolated DinD sidecar for `dagy`, `dagy-tmp`, and `dagy-shell`; set to `0` to disable DinD. |
| `AGY_DIND_IMAGE` | `docker:dind` | Docker-in-Docker sidecar image (e.g. `docker:dind` or `docker:dind-rootless`). |
| `AGY_DIND_VOLUME` | `agy-dind-cache` | Named Docker volume for caching pulled images/layers in DinD (set to `""` to always use ephemeral storage). |
| `AGY_DIND_MEMORY` | `4g` | Memory limit for the DinD sidecar (`--memory`). |
| `AGY_DIND_PIDS` | `512` | Process limit for the DinD sidecar (`--pids-limit`). |
| `GEMINI_API_KEY` | *(unset)* | Forwarded into the `agy` container if set. |
| `AGY_KEYRING_PASSWORD` | *(empty)* | Optional password used to unlock `gnome-keyring-daemon` inside the container. |

## Security Notes

- The `agy` container itself stays unprivileged (`--cap-drop=ALL`, `no-new-privileges:true`, no host Docker socket).
- The `docker:dind` sidecar requires `--privileged` so `dockerd` can run nested containers. Unlike mounting `/var/run/docker.sock`, it keeps your host Docker daemon and host filesystem outside `$PWD` separate from normal Docker operations, though `--privileged` does weaken kernel-level isolation against a malicious container breakout.
- When you don't need Docker/Compose in a session, use `dagy-nodind` (or `AGY_DOCKER_DIND=0`) or `dagy-ro` to avoid launching any `--privileged` sidecar.
- If you prefer rootless inner containers (at the cost of occasional UID-mapping quirks on Compose bind mounts), set `AGY_DIND_IMAGE=docker:dind-rootless`.

## How It Works

- **[`Dockerfile`](Dockerfile)**: Based on `debian:bookworm-slim`. Installs `docker-ce-cli`, `docker-buildx-plugin`, `docker-compose-plugin` (client only, no daemon), `pre-commit` (in a root-owned venv at `/opt/pre-commit`), `agy` into `/usr/local/bin/agy` (root-owned, read-only at runtime), and common CLI utilities (`git`, `ripgrep`, `jq`, `curl`, `less`, `python3`, `tini`, `dbus`, `gnome-keyring`). Creates an unprivileged `agy` user with configurable `UID`/`GID` build args and sets `git config --system safe.directory /app`.
- **[`entrypoint.sh`](entrypoint.sh)**: Runs under `tini`, prepares runtime/state directories (including `PRE_COMMIT_HOME` inside the persistent config volume), starts a private D-Bus session and unlocks `gnome-keyring-daemon` for headless OAuth token storage inside `$XDG_DATA_HOME/keyrings`, and then `exec`s `agy`.
- **[`agy-bashrc.sh`](agy-bashrc.sh)**: Manages the per-session DinD sidecar lifecycle (mTLS certs, readiness polling, graceful teardown on exit/interrupt), shell functions, aliases, and hardened `docker run` defaults.
- **[`.dockerignore`](.dockerignore)**: Limits the Docker build context to `entrypoint.sh`.

## Updating & Maintenance

- **Update `agy` and the DinD image:**

  ```bash
  dagy-update
  docker pull "${AGY_DIND_IMAGE:-docker:dind}"
  ```

- **Clear cached DinD Docker images/layers:**

  ```bash
  docker volume rm "${AGY_DIND_VOLUME:-agy-dind-cache}"
  ```

- **Reset stored credentials and CLI state:**

  ```bash
  docker volume rm "${AGY_DOCKER_VOLUME:-agy-config}"
  ```

## License

This project is licensed under the MIT License — see [LICENSE](LICENSE) for details.
