#!/usr/bin/env bash
# Hardening for any Ubuntu or Debian machine (Pi, mini PC, VM): SSH keys only,
# automatic security updates, and a firewall. Run it after bootstrap.sh.
# Hardware-agnostic; Pi-only setup (storage drive, Argon case) is pi-setup.sh.
# See SETUP.md for the same steps by hand.
#
# Incremental: every step checks what is already done and only does what is
# missing, so it is safe to re-run at any time.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/wtekno/local-bootstrap/main/raspi-ubuntu-dev/harden.sh | bash
#
# Options (environment variables):
#   ONLY=ssh,firewall   run only these steps (ssh, updates, firewall)
#   SKIP_<STEP>=1       skip a step, e.g. SKIP_FIREWALL=1
#   SSH_PUBKEY="ssh-ed25519 AAAA..."   add this key to ~/.ssh/authorized_keys
#   SSH_HARDEN=0        keep password login on (default: off once a key is in place)
#   SSH_FROM=192.168.1.0/24   allow SSH only from this network (default: anywhere)
#   AUTO_REBOOT=04:00   let automatic updates reboot at this time when needed

set -euo pipefail

SSH_HARDEN="${SSH_HARDEN:-1}"
ALL_STEPS="ssh updates firewall"

log()  { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
ok()   { printf '    \033[32m✓\033[0m %s\n' "$*"; }
warn() { printf '    \033[33m!\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31mError: %s\033[0m\n' "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
pkg_installed() { [ "$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null)" = 'install ok installed' ]; }
has_tty() { (exec </dev/tty) 2>/dev/null; }
# Waits for the apt lock instead of failing (first boot runs automatic updates).
apt_install() {
  sudo apt-get -o DPkg::Lock::Timeout=-1 update -y
  sudo DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=-1 install -y "$@"
}
ensure_pkgs() {
  local missing=() p
  for p in "$@"; do pkg_installed "$p" || missing+=("$p"); done
  [ "${#missing[@]}" -eq 0 ] || apt_install "${missing[@]}"
}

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
  # shellcheck disable=SC1091
  . /etc/os-release
  case "${ID:-} ${ID_LIKE:-}" in
    *ubuntu*|*debian*) ;;
    *) die "unsupported OS: ${PRETTY_NAME:-unknown} (Ubuntu/Debian only)" ;;
  esac
  if [ -n "${ONLY:-}" ]; then
    local s
    for s in ${ONLY//,/ }; do
      [[ " $ALL_STEPS " == *" $s "* ]] || die "unknown step in ONLY: $s (valid: $ALL_STEPS)"
    done
  fi
  log "Hardening $(hostname): ${PRETTY_NAME}, user ${USER}"
  sudo -v
}

# ---------------------------------------------------------------- ssh
step_ssh() {
  log "SSH server and keys"
  if pkg_installed openssh-server; then ok "openssh-server installed"; else ensure_pkgs openssh-server; ok "installed openssh-server"; fi
  sudo systemctl enable --now ssh >/dev/null 2>&1 || sudo systemctl enable --now ssh.socket >/dev/null 2>&1 || true
  ok "ssh enabled"

  local keys="$HOME/.ssh/authorized_keys"
  if [ -n "${SSH_PUBKEY:-}" ]; then
    mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
    touch "$keys" && chmod 600 "$keys"
    if grep -qxF "$SSH_PUBKEY" "$keys"; then ok "key already authorized"; else echo "$SSH_PUBKEY" >> "$keys"; ok "added key to $keys"; fi
  fi

  if [ "$SSH_HARDEN" != 1 ]; then
    warn "SSH_HARDEN=0: password login left as it is"
    return 0
  fi
  if ! grep -qE '^(ssh-|ecdsa-|sk-)' "$keys" 2>/dev/null; then
    warn "no key in $keys yet, so password login stays on (otherwise you'd be locked out)"
    warn "from your Mac: ssh-copy-id -i ~/.ssh/<key>.pub $(hostname), then run this again"
    return 0
  fi

  local conf=/etc/ssh/sshd_config.d/00-hardening.conf want_conf
  want_conf=$'PasswordAuthentication no\nKbdInteractiveAuthentication no\nAuthenticationMethods publickey\nPermitRootLogin no\nMaxAuthTries 3\nLoginGraceTime 20\nX11Forwarding no'
  if [ "$(sudo cat "$conf" 2>/dev/null)" = "$want_conf" ]; then
    ok "password login already off ($conf)"
  else
    printf '%s\n' "$want_conf" | sudo tee "$conf" >/dev/null
    sudo mkdir -p /run/sshd   # sshd -t needs it; absent until first login with socket activation
    if sudo sshd -t; then
      sudo systemctl restart ssh 2>/dev/null || true
      ok "password login off, root login off ($conf)"
      warn "test from a NEW terminal before closing this one: ssh $(hostname)"
    else
      sudo rm -f "$conf"
      die "sshd config check failed; removed $conf and left SSH unchanged"
    fi
  fi
}

# ---------------------------------------------------------------- updates
step_updates() {
  log "Automatic security updates"
  ensure_pkgs unattended-upgrades
  local auto=/etc/apt/apt.conf.d/20auto-upgrades
  local want_auto=$'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";'
  if [ "$(cat "$auto" 2>/dev/null)" = "$want_auto" ]; then ok "on"; else printf '%s\n' "$want_auto" | sudo tee "$auto" >/dev/null; ok "turned on"; fi

  local rb=/etc/apt/apt.conf.d/52unattended-reboot
  if [ -n "${AUTO_REBOOT:-}" ]; then
    printf 'Unattended-Upgrade::Automatic-Reboot "true";\nUnattended-Upgrade::Automatic-Reboot-Time "%s";\n' "$AUTO_REBOOT" | sudo tee "$rb" >/dev/null
    ok "reboots at $AUTO_REBOOT when an update needs it"
  elif [ -f "$rb" ]; then
    ok "automatic reboot set in $rb"
  else
    ok "no automatic reboot (set AUTO_REBOOT=04:00 to allow one)"
  fi
}

# ---------------------------------------------------------------- firewall
step_firewall() {
  log "Firewall (ufw)"
  ensure_pkgs ufw
  sudo ufw default deny incoming >/dev/null
  sudo ufw default allow outgoing >/dev/null
  if [ -n "${SSH_FROM:-}" ]; then
    sudo ufw allow from "$SSH_FROM" to any port 22 proto tcp >/dev/null
    ok "SSH allowed from $SSH_FROM"
  else
    sudo ufw allow OpenSSH >/dev/null
    ok "SSH allowed"
  fi
  sudo ufw allow in on tailscale0 >/dev/null
  ok "everything from your tailnet allowed"
  if grep -q 'Status: active' <<<"$(sudo ufw status)"; then ok "ufw active"; else sudo ufw --force enable >/dev/null; ok "ufw turned on"; fi
  warn "Docker-published ports skip ufw: publish private apps as 127.0.0.1:PORT:PORT and use tailscale serve"
}

# ---------------------------------------------------------------- main
main() {
  preflight
  local s ran=0
  for s in $ALL_STEPS; do
    if want "$s"; then "step_$s"; ran=1; fi
  done
  [ "$ran" -eq 1 ] || warn "no steps selected"
  log "Done"
  return 0
}

# Called on the last line so a truncated `curl | bash` download runs nothing.
main "$@"
