#!/usr/bin/env bash
# Bootstrap a fresh Ubuntu / Debian box (x86_64 or arm64, including Raspberry Pi OS)
# with base tools, Docker + compose, GitHub CLI, Tailscale, uv + Python, and Claude Code,
# using each project's official installer, plus a tmux setup for Claude sessions that
# keep running after you disconnect.
#
# Incremental: every step checks what is already there and only does what is
# missing, so it is safe to re-run at any time.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/wtekno/local-bootstrap/main/raspi-ubuntu-dev/bootstrap.sh | bash
#
# Options (environment variables):
#   ONLY=docker,uv   run only these steps (apt, docker, gh, tailscale, uv, claude, tmux, path)
#   SKIP_APT=1 SKIP_DOCKER=1 SKIP_GH=1 SKIP_TAILSCALE=1 SKIP_UV=1 SKIP_CLAUDE=1 SKIP_TMUX=1   skip steps
#   UPGRADE=1        also update tools that are already installed
#   PYTHON_VERSION   Python version uv installs (default: 3.12)
#   TS_AUTHKEY       Tailscale auth key to join without a browser login
#   TS_SSH=0         don't turn on Tailscale SSH (on by default: ssh over the tailnet)
#   TS_HOSTNAME      name on the tailnet (default: this machine's hostname)
#
# Example:
#   curl -fsSL .../bootstrap.sh | ONLY=docker UPGRADE=1 bash

set -euo pipefail

PYTHON_VERSION="${PYTHON_VERSION:-3.12}"
TS_SSH="${TS_SSH:-1}"
ALL_STEPS="apt docker gh tailscale uv claude tmux path"
APT_PACKAGES=(
  ca-certificates curl wget git gnupg build-essential
  unzip zip jq tmux htop tree ripgrep openssh-client
)

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
ok()   { printf '    \033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '    \033[33m!\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31mError: %s\033[0m\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
pkg_installed() { dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q '^install ok installed$'; }
has_tty() { (exec </dev/tty) 2>/dev/null; }
apt_install() { sudo apt-get update -y && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"; }

# A step runs if it is listed in ONLY (or ONLY is unset) and SKIP_<STEP> is unset.
want() {
  local step="$1" skip_var
  skip_var="SKIP_$(printf '%s' "$step" | tr '[:lower:]' '[:upper:]')"
  [ -z "${!skip_var:-}" ] || return 1
  [ -z "${ONLY:-}" ] && return 0
  [[ ",${ONLY// /}," == *",$step,"* ]]
}

# ---------------------------------------------------------------- preflight
preflight() {
  [ "$(id -u)" -ne 0 ] || die "run as your normal user, not root (sudo is used where needed)"
  have sudo || die "sudo is required"
  [ -r /etc/os-release ] || die "cannot read /etc/os-release"
  # shellcheck disable=SC1091
  . /etc/os-release
  case "${ID:-} ${ID_LIKE:-}" in
    *ubuntu*|*debian*) ;;
    *) die "unsupported OS: ${PRETTY_NAME:-unknown} (Ubuntu/Debian only)" ;;
  esac
  case "$(uname -m)" in x86_64|aarch64) ;; *) die "unsupported architecture: $(uname -m)" ;; esac
  if [ -n "${ONLY:-}" ]; then
    local s
    for s in ${ONLY//,/ }; do
      [[ " $ALL_STEPS " == *" $s "* ]] || die "unknown step in ONLY: $s (valid: $ALL_STEPS)"
    done
  fi

  log "Bootstrapping ${PRETTY_NAME} ($(uname -m)) for ${USER}"
  sudo -v   # ask for the sudo password once, up front
  export PATH="$HOME/.local/bin:$PATH"
}

# ---------------------------------------------------------------- apt
step_apt() {
  log "Base packages (apt)"
  local missing=() p
  for p in "${APT_PACKAGES[@]}"; do pkg_installed "$p" || missing+=("$p"); done

  if [ "${#missing[@]}" -gt 0 ]; then
    apt_install "${missing[@]}"
    ok "installed: ${missing[*]}"
  else
    ok "all ${#APT_PACKAGES[@]} packages already installed"
  fi

  if [ -n "${UPGRADE:-}" ]; then
    apt_install --only-upgrade "${APT_PACKAGES[@]}"
    ok "upgraded base packages"
  fi
}

# ---------------------------------------------------------------- docker
step_docker() {
  log "Docker Engine + compose"

  # 1. engine (get.docker.com also installs the compose and buildx plugins)
  if have docker; then
    ok "docker present: $(docker --version)"
  else
    curl -fsSL https://get.docker.com | sudo sh
    ok "installed $(docker --version)"
  fi

  # 2. compose plugin: missing when docker came from Ubuntu's docker.io package
  if docker compose version >/dev/null 2>&1; then
    ok "compose present: $(docker compose version --short 2>/dev/null)"
  else
    local plugin=docker-compose-plugin                    # docker-ce (get.docker.com)
    pkg_installed docker.io && plugin=docker-compose-v2   # Ubuntu's docker.io
    apt_install "$plugin"
    docker compose version >/dev/null 2>&1 || die "docker compose still unavailable after installing $plugin"
    ok "installed compose: $(docker compose version --short)"
  fi

  # 3. service running
  if systemctl is-active --quiet docker; then
    ok "docker service running"
  else
    sudo systemctl enable --now docker
    ok "docker service started"
  fi

  # 4. docker group
  if id -nG "$USER" | tr ' ' '\n' | grep -qx docker; then
    ok "$USER in docker group"
  else
    sudo usermod -aG docker "$USER"
    DOCKER_GROUP_ADDED=1
    ok "added $USER to docker group (log out and back in)"
  fi

  if [ -n "${UPGRADE:-}" ]; then
    local pkgs=() p
    for p in docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin docker.io docker-compose-v2; do
      pkg_installed "$p" && pkgs+=("$p")
    done
    if [ "${#pkgs[@]}" -gt 0 ]; then
      apt_install --only-upgrade "${pkgs[@]}"
      ok "upgraded: ${pkgs[*]}"
    fi
  fi
}

# ---------------------------------------------------------------- github cli
step_gh() {
  log "GitHub CLI (cli.github.com apt repo)"
  local keyring=/etc/apt/keyrings/githubcli-archive-keyring.gpg
  local list=/etc/apt/sources.list.d/github-cli.list

  if have gh; then
    ok "gh present: $(gh --version | head -1)"
  else
    if [ ! -s "$keyring" ]; then
      sudo mkdir -p -m 755 /etc/apt/keyrings
      curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg | sudo tee "$keyring" >/dev/null
      sudo chmod go+r "$keyring"
    fi
    if [ ! -s "$list" ]; then
      echo "deb [arch=$(dpkg --print-architecture) signed-by=$keyring] https://cli.github.com/packages stable main" \
        | sudo tee "$list" >/dev/null
    fi
    apt_install gh
    ok "installed $(gh --version | head -1)"
  fi

  if [ -n "${UPGRADE:-}" ] && pkg_installed gh; then
    apt_install --only-upgrade gh
    ok "upgraded gh"
  fi
}

# ---------------------------------------------------------------- tailscale
step_tailscale() {
  log "Tailscale (tailscale.com/install.sh)"

  if have tailscale; then
    ok "tailscale present: $(tailscale version | head -1)"
    if [ -n "${UPGRADE:-}" ]; then
      apt_install --only-upgrade tailscale
      ok "upgraded tailscale"
    fi
  else
    curl -fsSL https://tailscale.com/install.sh | sh
    ok "installed tailscale $(tailscale version | head -1)"
  fi

  if ! systemctl is-active --quiet tailscaled; then
    sudo systemctl enable --now tailscaled || warn "could not start tailscaled"
  fi

  # already connected?
  if sudo tailscale status --json 2>/dev/null | grep -q '"BackendState": *"Running"'; then
    ok "connected as $(tailscale ip -4 2>/dev/null | head -1) ($(hostname))"
    if [ "$TS_SSH" = 1 ]; then sudo tailscale set --ssh && ok "Tailscale SSH on"; fi
    return 0
  fi

  local args=(--hostname="${TS_HOSTNAME:-$(hostname)}")
  [ "$TS_SSH" = 1 ] && args+=(--ssh)
  if [ -n "${TS_AUTHKEY:-}" ]; then
    sudo tailscale up --auth-key="$TS_AUTHKEY" "${args[@]}"
    ok "joined tailnet as $(tailscale ip -4 | head -1)"
  elif has_tty; then
    echo "    Open the login link below to add this box to your tailnet:"
    sudo tailscale up "${args[@]}"
    ok "joined tailnet as $(tailscale ip -4 | head -1)"
  else
    warn "not logged in: run 'sudo tailscale up$([ "$TS_SSH" = 1 ] && echo " --ssh")' to join your tailnet"
  fi
}

# ---------------------------------------------------------------- uv + python
step_uv() {
  log "uv + Python ${PYTHON_VERSION}"

  if have uv; then
    ok "uv present: $(uv --version)"
    if [ -n "${UPGRADE:-}" ]; then
      uv self update || warn "uv self update failed (uv may not be the standalone install)"
    fi
  else
    curl -LsSf https://astral.sh/uv/install.sh | sh
    ok "installed $(uv --version)"
  fi

  if uv python find "$PYTHON_VERSION" >/dev/null 2>&1 && [ -z "${UPGRADE:-}" ]; then
    ok "python $PYTHON_VERSION present: $(uv python find "$PYTHON_VERSION")"
  else
    uv python install "$PYTHON_VERSION"
    ok "python $PYTHON_VERSION ready"
  fi
}

# ---------------------------------------------------------------- claude code
step_claude() {
  log "Claude Code"
  if have claude; then
    ok "claude present: $(claude --version 2>/dev/null || echo unknown version)"
    if [ -n "${UPGRADE:-}" ]; then
      claude update || warn "claude update failed"
    fi
  else
    curl -fsSL https://claude.ai/install.sh | bash
    ok "installed claude"
  fi
}

# ---------------------------------------------------------------- tmux
# ~/.tmux.conf (only if you don't have one) and a `cs` command in ~/.bashrc:
#   cs          attach to the "claude" session, or start it running claude
#   cs <name>   same, for a session called <name>
# Detach with Ctrl-b d; Claude keeps running. `tmux ls` lists sessions.
step_tmux() {
  log "tmux for Claude sessions"
  pkg_installed tmux || apt_install tmux

  if [ -e "$HOME/.tmux.conf" ]; then
    ok "~/.tmux.conf already exists (left as is)"
  else
    cat > "$HOME/.tmux.conf" <<'CONF'
# written by local-bootstrap
set -g mouse on                      # scroll with the mouse or trackpad
set -g history-limit 50000           # long scrollback for Claude output
set -g default-terminal "tmux-256color"
set -sg escape-time 10               # Esc reaches Claude Code without a delay
set -g focus-events on
CONF
    ok "wrote ~/.tmux.conf"
  fi

  if grep -qs '# cs: claude in tmux (local-bootstrap)' "$HOME/.bashrc"; then
    ok "cs command already in ~/.bashrc"
  else
    cat >> "$HOME/.bashrc" <<'RC'

# cs: claude in tmux (local-bootstrap)
# Attach to a tmux session, or create it running claude. Detach with Ctrl-b d.
cs() { tmux new -A -s "${1:-claude}" "claude; exec bash"; }
RC
    ok "added cs command to ~/.bashrc"
  fi
}

# ---------------------------------------------------------------- PATH
step_path() {
  log "PATH"
  if grep -qs 'HOME/.local/bin' "$HOME/.bashrc"; then
    ok "~/.local/bin already on PATH in ~/.bashrc"
  else
    printf '\nexport PATH="$HOME/.local/bin:$PATH"\n' >> "$HOME/.bashrc"
    ok "added ~/.local/bin to PATH in ~/.bashrc"
  fi
}

# ---------------------------------------------------------------- main
main() {
  preflight
  local s ran=0
  for s in $ALL_STEPS; do
    if want "$s"; then "step_$s"; ran=1; fi
  done
  [ "$ran" -eq 1 ] || warn "no steps selected"

  log "Summary"
  have docker && echo "  docker:  $(docker --version)"
  docker compose version >/dev/null 2>&1 && echo "  compose: $(docker compose version --short)"
  have gh     && echo "  gh:      $(gh --version | head -1)"
  have tailscale && echo "  tailscale: $(tailscale ip -4 2>/dev/null | head -1 || echo "not connected")"
  have uv     && echo "  uv:      $(uv --version)"
  have uv     && echo "  python:  $(uv python find "$PYTHON_VERSION" 2>/dev/null || echo "not installed")"
  have claude && echo "  claude:  $(claude --version 2>/dev/null || echo present)"
  echo
  echo "Next:"
  echo "  - open a new shell (or: source ~/.bashrc) so PATH changes apply"
  [ -n "${DOCKER_GROUP_ADDED:-}" ] && echo "  - log out and back in so docker works without sudo"
  have gh     && ! gh auth status >/dev/null 2>&1 && echo "  - run 'gh auth login' to sign in to GitHub"
  have claude && echo "  - run 'claude' to sign in (first time only)"
  grep -qs '# cs: claude in tmux' "$HOME/.bashrc" && echo "  - run 'cs' for a Claude session that survives disconnects (detach: Ctrl-b d)"
  return 0
}

# Called on the last line so a truncated `curl | bash` download runs nothing.
main "$@"
