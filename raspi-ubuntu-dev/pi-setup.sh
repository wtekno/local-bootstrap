#!/usr/bin/env bash
# Raspberry Pi setup for Ubuntu: hostname, a storage drive for data and
# Docker, and the Argon ONE V5 case (fan, power button, OLED screen).
# Pi-only. Tools come from bootstrap.sh; SSH/updates/firewall from harden.sh.
# See SETUP.md for the same steps by hand.
#
# Incremental: every step checks what is already done and only does what is
# missing, so it is safe to re-run at any time.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/wtekno/local-bootstrap/main/raspi-ubuntu-dev/pi-setup.sh | bash
#
# Options (environment variables):
#   ONLY=storage,argon  run only these steps (hostname, storage, dockerdata, argon)
#   SKIP_<STEP>=1       skip a step, e.g. SKIP_ARGON=1
#   PI_HOSTNAME=name    set the hostname (hostname step; skipped if unset)
#   DATA_DISK=/dev/nvme0n1    empty disk to format and mount (never guessed)
#   DATA_DIR=/srv/data  where the storage drive is mounted (default /srv/data)
#   ARGON=1             set up the Argon ONE V5 case (skipped unless set)
#   UPGRADE=1           re-run the Argon installer and update the Pi bootloader
#
# Example (the far-edge Pi):
#   curl -fsSL .../pi-setup.sh | PI_HOSTNAME=far-edge-pi DATA_DISK=/dev/nvme0n1 ARGON=1 bash

set -euo pipefail

DATA_DIR="${DATA_DIR:-/srv/data}"
ALL_STEPS="hostname storage dockerdata argon"
BOOT_CONFIG=/boot/firmware/config.txt
ARGON_URL=https://download.argon40.com/argon1v5.sh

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
need_reboot() { REBOOT_REASONS+=("$1"); }
REBOOT_REASONS=()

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
  grep -q 'Raspberry Pi' /proc/device-tree/model 2>/dev/null || die "this script is for a Raspberry Pi (use bootstrap.sh on other machines)"
  if [ -n "${ONLY:-}" ]; then
    local s
    for s in ${ONLY//,/ }; do
      [[ " $ALL_STEPS " == *" $s "* ]] || die "unknown step in ONLY: $s (valid: $ALL_STEPS)"
    done
  fi
  log "Pi setup: $(tr -d '\0' </proc/device-tree/model), ${PRETTY_NAME}, user ${USER}"
  sudo -v
}

# ---------------------------------------------------------------- hostname
step_hostname() {
  log "Hostname"
  if [ -z "${PI_HOSTNAME:-}" ]; then
    ok "keeping $(hostname) (set PI_HOSTNAME to change it)"
  elif [ "$(hostname)" = "$PI_HOSTNAME" ]; then
    ok "already $PI_HOSTNAME"
  else
    sudo hostnamectl set-hostname "$PI_HOSTNAME"
    ok "set to $PI_HOSTNAME"
  fi
}

# ---------------------------------------------------------------- storage
root_disk() { lsblk -no PKNAME "$(findmnt -no SOURCE /)" 2>/dev/null | head -1; }
first_part() { local p; p=$(lsblk -ln -o NAME,TYPE "$1" | awk '$2=="part"{print $1; exit}'); [ -z "$p" ] || echo "/dev/$p"; }

step_storage() {
  log "Storage drive at $DATA_DIR"
  if mountpoint -q "$DATA_DIR"; then
    ok "mounted: $(df -h --output=source,size,avail "$DATA_DIR" | tail -1 | tr -s ' ')"
    return 0
  fi
  if grep -qE "[[:space:]]${DATA_DIR}[[:space:]]" /etc/fstab; then
    sudo mkdir -p "$DATA_DIR" && sudo mount "$DATA_DIR"
    ok "mounted from /etc/fstab"
    return 0
  fi
  if [ -z "${DATA_DISK:-}" ]; then
    warn "no storage drive set up. To use one, run again with DATA_DISK=/dev/<disk>. Disks here:"
    lsblk -dn -o NAME,SIZE,MODEL -I 8,179,259 | sed 's/^/        /'
    warn "the system disk is $(root_disk); never pick that one"
    return 0
  fi

  local disk="$DATA_DISK" part
  [ -b "$disk" ] || die "DATA_DISK=$disk is not a disk"
  [ "$(basename "$disk")" != "$(root_disk)" ] || die "DATA_DISK=$disk is the system disk; refusing"
  part=$(first_part "$disk")

  if [ -n "$part" ] && [ "$(sudo blkid -s LABEL -o value "$part")" = data ] && [ "$(sudo blkid -s TYPE -o value "$part")" = ext4 ]; then
    ok "$part is already formatted as 'data'"
  else
    if [ "$(lsblk -n -o NAME "$disk" | wc -l)" -gt 1 ] || [ -n "$(sudo wipefs -n "$disk" 2>/dev/null | tail -n +2)" ]; then
      lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS "$disk" | sed 's/^/        /'
      die "$disk is not empty; refusing to format it. Wipe it yourself (sudo wipefs -a $disk) if you're sure."
    fi
    if [ -z "${FORMAT_CONFIRM:-}" ]; then
      has_tty || die "formatting $disk needs confirmation: run in a terminal, or set FORMAT_CONFIRM=1"
      local answer
      printf '    Format %s (%s, %s)? This erases it. Type the disk name (%s) to confirm: ' \
        "$disk" "$(lsblk -dn -o SIZE "$disk")" "$(lsblk -dn -o MODEL "$disk" | xargs)" "$(basename "$disk")"
      read -r answer </dev/tty
      [ "$answer" = "$(basename "$disk")" ] || die "not confirmed; nothing changed"
    fi
    ensure_pkgs parted
    sudo parted -s -a optimal "$disk" mklabel gpt mkpart data ext4 1MiB 100%
    sudo partprobe "$disk" 2>/dev/null || true
    sudo udevadm settle 2>/dev/null || true
    part=$(first_part "$disk")
    [ -n "$part" ] || die "partition on $disk didn't appear"
    sudo mkfs.ext4 -q -L data "$part"
    ok "formatted $part as ext4 'data'"
  fi

  local uuid; uuid=$(sudo blkid -s UUID -o value "$part")
  sudo mkdir -p "$DATA_DIR"
  grep -q "UUID=$uuid" /etc/fstab || echo "UUID=$uuid $DATA_DIR ext4 defaults,noatime,nofail 0 2" | sudo tee -a /etc/fstab >/dev/null
  sudo systemctl daemon-reload 2>/dev/null || true
  sudo mount "$DATA_DIR"
  sudo chown "$USER:$USER" "$DATA_DIR"
  [ -e "$HOME/data" ] || ln -s "$DATA_DIR" "$HOME/data"
  ok "mounted at $DATA_DIR (by UUID, ~/data links to it)"
}

# ---------------------------------------------------------------- docker data
step_dockerdata() {
  log "Docker data on the storage drive"
  if ! mountpoint -q "$DATA_DIR"; then
    ok "skipped: $DATA_DIR isn't mounted, so Docker stays on the system disk"
    return 0
  fi
  local target="$DATA_DIR/docker" daemon=/etc/docker/daemon.json current=""
  [ -f "$daemon" ] && current=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("data-root",""))' "$daemon" 2>/dev/null || true)
  if [ "$current" = "$target" ]; then
    ok "already at $target"
    return 0
  fi

  sudo mkdir -p /etc/docker "$target"
  if have docker && [ -d /var/lib/docker ] && [ -z "$(sudo ls -A "$target")" ] && [ -n "$(sudo ls -A /var/lib/docker 2>/dev/null)" ]; then
    sudo systemctl stop docker docker.socket
    ensure_pkgs rsync
    sudo rsync -aHAX /var/lib/docker/ "$target/"
    ok "copied existing Docker data to $target (the old copy in /var/lib/docker can be deleted later)"
  fi
  sudo python3 - "$daemon" "$target" <<'PY'
import json, os, sys
path, target = sys.argv[1], sys.argv[2]
cfg = json.load(open(path)) if os.path.exists(path) and os.path.getsize(path) else {}
cfg["data-root"] = target
json.dump(cfg, open(path, "w"), indent=2)
PY
  if have docker; then
    sudo systemctl start docker
    ok "Docker now uses $(docker info --format '{{.DockerRootDir}}' 2>/dev/null || sudo docker info --format '{{.DockerRootDir}}')"
  else
    ok "set data-root to $target (Docker isn't installed yet; bootstrap.sh will use it)"
  fi
}

# ---------------------------------------------------------------- argon case
step_argon() {
  log "Argon ONE V5 case (fan, power button, OLED)"
  if [ -z "${ARGON:-}" ]; then
    ok "skipped (set ARGON=1 if this Pi is in an Argon ONE V5)"
    return 0
  fi
  [ -f "$BOOT_CONFIG" ] || die "$BOOT_CONFIG not found"

  # I2C for the OLED
  if grep -qE '^dtparam=i2c_arm=on' "$BOOT_CONFIG"; then ok "I2C on"; else echo 'dtparam=i2c_arm=on' | sudo tee -a "$BOOT_CONFIG" >/dev/null; ok "I2C turned on"; need_reboot "I2C turned on"; fi
  [ -f /etc/modules-load.d/i2c-dev.conf ] || echo i2c-dev | sudo tee /etc/modules-load.d/i2c-dev.conf >/dev/null
  sudo modprobe i2c-dev 2>/dev/null || true
  if getent group i2c >/dev/null && ! grep -qw i2c <<<"$(id -nG "$USER")"; then
    sudo usermod -aG i2c "$USER"
    ok "added $USER to the i2c group (log in again to use it)"
  fi

  # Argon's installer
  if [ -f /etc/argon/argononed.py ] && [ -z "${UPGRADE:-}" ]; then
    ok "Argon software installed (UPGRADE=1 to reinstall)"
  else
    local tmp; tmp=$(mktemp -d)
    curl -fsSL "$ARGON_URL" -o "$tmp/argon1v5.sh"
    (cd "$tmp" && bash argon1v5.sh </dev/null)
    rm -rf "$tmp"
    ok "ran Argon's installer"
    need_reboot "Argon installer changed $BOOT_CONFIG"
  fi

  # Pi 5 fix: Argon's OLED code writes 4 KB blocks, which jam the Pi 5's I2C bus
  # ("SDA stuck at low"). Passing our own SMBus makes luma write 32-byte blocks.
  local f patched=0
  for f in /etc/argon/argoneonoled.py /etc/argon/argononeoled.py; do
    [ -f "$f" ] || continue
    if grep -q 'i2c(port=oledport, address=ADDR_OLED)' "$f"; then
      sudo sed -i 's/i2c(port=oledport, address=ADDR_OLED)/i2c(bus=__import__("smbus2").SMBus(oledport), address=ADDR_OLED)/' "$f"
      patched=1
    fi
  done
  if [ "$patched" = 1 ]; then ok "applied the Pi 5 OLED fix (32-byte writes)"; else ok "Pi 5 OLED fix already applied"; fi
  pkg_installed python3-smbus2 || ensure_pkgs python3-smbus2

  sudo systemctl enable argononed >/dev/null 2>&1 || true
  sudo systemctl restart argononed
  sleep 3
  if grep -q 'SDA stuck at low' <<<"$(journalctl -k -b --no-pager 2>/dev/null)"; then
    warn "the I2C bus jammed earlier this boot: run 'sudo poweroff', unplug the power for 10 seconds, and boot again"
  elif grep -q 'Unable to initialize OLED' <<<"$(journalctl -u argononed -b --no-pager -n 20 2>/dev/null)"; then
    warn "OLED not found: check its cable sits on the first 8 GPIO pins the right way round (see SETUP.md)"
  else
    ok "argononed running; the screen shows the Argon logo, then cycles every 30 seconds"
  fi
  ok "settings: argon-config    remove: argonone-uninstall"

  # Bootloader: Argon's installer only updates it on Raspberry Pi OS
  ensure_pkgs rpi-eeprom
  if [ -n "${UPGRADE:-}" ]; then
    sudo rpi-eeprom-update -a && need_reboot "bootloader update"
  else
    sudo rpi-eeprom-update 2>/dev/null | grep -E 'BOOTLOADER|CURRENT|LATEST' | sed 's/^/        /' || true
    ok "bootloader checked (UPGRADE=1 to update it)"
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

  log "Done"
  if [ "${#REBOOT_REASONS[@]}" -gt 0 ]; then
    echo "  Reboot needed: ${REBOOT_REASONS[*]}"
    echo "  Run: sudo reboot"
  fi
  echo "  Next: bootstrap.sh (tools), then harden.sh (SSH keys only, updates, firewall)."
  return 0
}

# Called on the last line so a truncated `curl | bash` download runs nothing.
main "$@"
