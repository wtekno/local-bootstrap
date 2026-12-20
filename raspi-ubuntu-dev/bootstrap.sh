#!/usr/bin/env bash
# Bootstrap a fresh Ubuntu / Debian box (x86_64 or arm64, including Raspberry Pi OS)
# with base tools, Docker, uv + Python, and Claude Code, using each project's
# official installer. Safe to re-run: steps that are already done are skipped.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/wtekno/local-bootstrap/main/raspi-ubuntu-dev/bootstrap.sh | bash
#
# Skip steps with environment variables, e.g.:
#   curl -fsSL .../bootstrap.sh | SKIP_DOCKER=1 bash
#
#   SKIP_APT=1       skip base apt packages
#   SKIP_DOCKER=1    skip Docker Engine + compose plugin
#   SKIP_UV=1        skip uv and Python
#   SKIP_CLAUDE=1    skip Claude Code
#   PYTHON_VERSION   Python version uv installs (default: 3.12)

set -euo pipefail

PYTHON_VERSION="${PYTHON_VERSION:-3.12}"

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
skip() { printf '    \033[2m%s\033[0m\n' "$*"; }
die()  { printf '\033[1;31mError: %s\033[0m\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

# ---------------------------------------------------------------- preflight
[ "$(id -u)" -ne 0 ] || die "run as your normal user, not root (sudo is used where needed)"
have sudo || die "sudo is required"
[ -r /etc/os-release ] || die "cannot read /etc/os-release"
. /etc/os-release
case "${ID:-} ${ID_LIKE:-}" in
  *ubuntu*|*debian*) ;;
  *) die "unsupported OS: ${PRETTY_NAME:-unknown} (Ubuntu/Debian only)" ;;
esac
ARCH="$(uname -m)"
case "$ARCH" in x86_64|aarch64) ;; *) die "unsupported architecture: $ARCH" ;; esac

log "Bootstrapping ${PRETTY_NAME} (${ARCH}) for user ${USER}"
sudo -v   # ask for the sudo password once, up front

export PATH="$HOME/.local/bin:$PATH"

# ---------------------------------------------------------------- base packages
if [ -z "${SKIP_APT:-}" ]; then
  log "Base packages (apt)"
  sudo apt-get update -y
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y \
    ca-certificates curl wget git gnupg build-essential \
    unzip zip jq tmux htop tree ripgrep openssh-client
else
  skip "SKIP_APT set"
fi

# ---------------------------------------------------------------- docker
if [ -z "${SKIP_DOCKER:-}" ]; then
  log "Docker Engine (get.docker.com)"
  if have docker; then
    skip "docker already installed: $(docker --version)"
  else
    curl -fsSL https://get.docker.com | sudo sh
  fi
  sudo systemctl enable --now docker >/dev/null 2>&1 || true
  if id -nG "$USER" | tr ' ' '\n' | grep -qx docker; then
    skip "$USER already in docker group"
  else
    sudo usermod -aG docker "$USER"
    DOCKER_GROUP_ADDED=1
  fi
else
  skip "SKIP_DOCKER set"
fi

# ---------------------------------------------------------------- uv + python
if [ -z "${SKIP_UV:-}" ]; then
  log "uv (astral.sh) and Python ${PYTHON_VERSION}"
  if have uv; then
    skip "uv already installed: $(uv --version)"
  else
    curl -LsSf https://astral.sh/uv/install.sh | sh
  fi
  uv python install "$PYTHON_VERSION"
else
  skip "SKIP_UV set"
fi

# ---------------------------------------------------------------- claude code
if [ -z "${SKIP_CLAUDE:-}" ]; then
  log "Claude Code (claude.ai/install.sh)"
  if have claude; then
    skip "claude already installed: $(claude --version 2>/dev/null || echo present)"
  else
    curl -fsSL https://claude.ai/install.sh | bash
  fi
else
  skip "SKIP_CLAUDE set"
fi

# ---------------------------------------------------------------- PATH
if ! grep -qs 'HOME/.local/bin' "$HOME/.bashrc"; then
  log "Adding ~/.local/bin to PATH in ~/.bashrc"
  printf '\nexport PATH="$HOME/.local/bin:$PATH"\n' >> "$HOME/.bashrc"
fi

# ---------------------------------------------------------------- summary
log "Done"
have docker && echo "  docker:  $(docker --version)"
have uv     && echo "  uv:      $(uv --version)"
have uv     && echo "  python:  $(uv python find "$PYTHON_VERSION" 2>/dev/null || echo "not found")"
have claude && echo "  claude:  $(claude --version 2>/dev/null || echo present)"
echo
echo "Next:"
echo "  - open a new shell (or: source ~/.bashrc) so PATH changes apply"
[ -n "${DOCKER_GROUP_ADDED:-}" ] && echo "  - log out and back in so docker works without sudo"
have claude && echo "  - run 'claude' to sign in"
exit 0
