# local-bootstrap

Scripts for setting up new machines.

| Folder | Script | For |
|---|---|---|
| [`raspi-ubuntu-dev/`](raspi-ubuntu-dev/) | `bootstrap.sh` | Ubuntu, Debian or Raspberry Pi OS dev box: Docker, gh, Tailscale, uv and Python, Claude Code |
| | `pi-setup.sh` | Raspberry Pi only: hostname, storage drive, Argon ONE V5 case (fan, power button, OLED) |
| | `harden.sh` | Any box, after `bootstrap.sh`: SSH keys only, automatic updates, firewall |
| | `far-edge-gitops.sh` | Separate command: doco-cd watches `wtekno/local-gitops/far-edge` and deploys each commit |
| | [`SETUP.md`](raspi-ubuntu-dev/SETUP.md) | Step-by-step for a fresh Pi: SSH keys, password login off, storage drive, firewall, Tailscale, Argon ONE V5 screen |
