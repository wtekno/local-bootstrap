# raspi-ubuntu-dev

One script that sets up a fresh Ubuntu or Debian box (x86_64 or arm64, Raspberry Pi OS included). Each tool comes from its project's official installer:

| Step | Installer |
|---|---|
| Base tools: git, curl, build-essential, jq, tmux, htop, ripgrep, and more | `apt` |
| Docker Engine and the compose plugin | [get.docker.com](https://get.docker.com) |
| uv and Python 3.12 | [astral.sh/uv](https://docs.astral.sh/uv/) |
| Claude Code | [claude.ai/install.sh](https://docs.claude.com/en/docs/claude-code/setup) |

## Run

As your normal user (not root):

```bash
curl -fsSL https://raw.githubusercontent.com/wtekno/local-bootstrap/main/raspi-ubuntu-dev/bootstrap.sh | bash
```

You can safely run it again: any step that's already done gets skipped. When it finishes, open a new shell. If you were just added to the `docker` group, log out and back in.

## Options

Set these environment variables to skip steps or pick a Python version:

```bash
curl -fsSL https://raw.githubusercontent.com/wtekno/local-bootstrap/main/raspi-ubuntu-dev/bootstrap.sh | SKIP_DOCKER=1 PYTHON_VERSION=3.13 bash
```

| Variable | Effect |
|---|---|
| `SKIP_APT=1` | skip base apt packages |
| `SKIP_DOCKER=1` | skip Docker |
| `SKIP_UV=1` | skip uv and Python |
| `SKIP_CLAUDE=1` | skip Claude Code |
| `PYTHON_VERSION` | Python version for uv to install (default `3.12`) |
