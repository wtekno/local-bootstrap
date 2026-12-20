# raspi-ubuntu-dev

One script that sets up an Ubuntu or Debian dev box (x86_64 or arm64, Raspberry Pi OS included). Each tool comes from its project's official installer:

| Step | What | Installer |
|---|---|---|
| `apt` | git, curl, build-essential, jq, tmux, htop, ripgrep, and more | `apt` |
| `docker` | Docker Engine, compose and buildx | [get.docker.com](https://get.docker.com) |
| `gh` | GitHub CLI | [cli.github.com apt repo](https://github.com/cli/cli/blob/trunk/docs/install_linux.md) |
| `uv` | uv and Python 3.12 | [astral.sh/uv](https://docs.astral.sh/uv/) |
| `claude` | Claude Code | [claude.ai/install.sh](https://docs.claude.com/en/docs/claude-code/setup) |
| `path` | adds `~/.local/bin` to `PATH` in `~/.bashrc` | |

## Run

As your normal user (not root):

```bash
curl -fsSL https://raw.githubusercontent.com/wtekno/local-bootstrap/main/raspi-ubuntu-dev/bootstrap.sh | bash
```

**Incremental:** every step checks what's already on the machine and installs only what's missing. Re-running it skips anything already in place. If Docker is installed but compose isn't (as happens with Ubuntu's `docker.io` package), it adds compose.

When it finishes, open a new shell. If you were just added to the `docker` group, log out and back in. Then run `gh auth login` and `claude` to sign in.

## Options

```bash
# run only some steps
curl -fsSL .../bootstrap.sh | ONLY=docker,gh bash

# update everything that's already installed
curl -fsSL .../bootstrap.sh | UPGRADE=1 bash
```

| Variable | Effect |
|---|---|
| `ONLY=a,b` | run only these steps: `apt`, `docker`, `gh`, `uv`, `claude`, `path` |
| `SKIP_APT=1` / `SKIP_DOCKER=1` / `SKIP_GH=1` / `SKIP_UV=1` / `SKIP_CLAUDE=1` | skip a step |
| `UPGRADE=1` | also update tools that are already installed (apt packages, Docker, gh, `uv self update`, `claude update`) |
| `PYTHON_VERSION` | Python version for uv to install (default `3.12`) |

## Pinning a version

`main` changes over time. To run an exact, reviewed version, use a commit SHA in the URL instead of `main`:

```bash
curl -fsSL https://raw.githubusercontent.com/wtekno/local-bootstrap/<commit-sha>/raspi-ubuntu-dev/bootstrap.sh | bash
```
