# raspi-ubuntu-dev

One script that sets up an Ubuntu or Debian dev box (x86_64 or arm64, Raspberry Pi OS included). Each tool comes from its project's official installer:

| Step | What | Installer |
|---|---|---|
| `apt` | git, curl, build-essential, jq, tmux, htop, ripgrep, and more | `apt` |
| `docker` | Docker Engine, compose and buildx | [get.docker.com](https://get.docker.com) |
| `gh` | GitHub CLI | [cli.github.com apt repo](https://github.com/cli/cli/blob/trunk/docs/install_linux.md) |
| `tailscale` | Tailscale, joins your tailnet with Tailscale SSH on | [tailscale.com/install.sh](https://tailscale.com/download/linux) |
| `uv` | uv and Python 3.12 | [astral.sh/uv](https://docs.astral.sh/uv/) |
| `claude` | Claude Code | [claude.ai/install.sh](https://docs.claude.com/en/docs/claude-code/setup) |
| `tmux` | `~/.tmux.conf` (mouse scroll, long history) and a `cs` command for Claude sessions that keep running after you disconnect | |
| `path` | adds `~/.local/bin` to `PATH` in `~/.bashrc` | |

Setting up a fresh Pi from scratch? Follow [SETUP.md](SETUP.md). The scripts, in order:

| Script | Runs on | Does |
|---|---|---|
| [`pi-setup.sh`](pi-setup.sh) | Raspberry Pi only | hostname, storage drive (Docker data moves onto it), Argon ONE V5 case with the Pi 5 OLED fix |
| `bootstrap.sh` (this page) | any Ubuntu/Debian box | Docker, gh, Tailscale, uv and Python, Claude Code |
| [`harden.sh`](harden.sh) | any Ubuntu/Debian box, after bootstrap | SSH keys only (password login off), automatic security updates, firewall |
| `far-edge-gitops.sh` | a box that runs far-edge | doco-cd GitOps (below) |

```bash
# the far-edge Pi, in order
curl -fsSL https://raw.githubusercontent.com/wtekno/local-bootstrap/main/raspi-ubuntu-dev/pi-setup.sh | PI_HOSTNAME=far-edge-pi DATA_DISK=/dev/nvme0n1 ARGON=1 bash
curl -fsSL https://raw.githubusercontent.com/wtekno/local-bootstrap/main/raspi-ubuntu-dev/bootstrap.sh | bash
curl -fsSL https://raw.githubusercontent.com/wtekno/local-bootstrap/main/raspi-ubuntu-dev/harden.sh | bash
```

All three are safe to run again: each step checks what's already done. `pi-setup.sh` only formats `DATA_DISK` if it is empty and you type its name to confirm. `harden.sh` turns password login off only once a key is in `~/.ssh/authorized_keys`, so it can't lock you out. Options are listed at the top of each script.

## Claude sessions that survive SSH disconnects

`bootstrap.sh` adds a `cs` command. Run it over SSH to start Claude inside tmux:

```bash
cs            # attach to the "claude" session, or start it running claude
cs far-edge   # a second session with its own name
```

Press `Ctrl-b` then `d` to detach. Claude keeps working after you close SSH. Later, SSH back in and run `cs` (or `cs far-edge`) to pick up where you left off. `tmux ls` lists the sessions and `Ctrl-b s` switches between them. To connect and reattach in one step from your laptop: `ssh -t you@host 'bash -ic cs'`. If a session is lost (a reboot, say), `claude --continue` reopens the last conversation in that folder.

## Run

As your normal user (not root):

```bash
curl -fsSL https://raw.githubusercontent.com/wtekno/local-bootstrap/main/raspi-ubuntu-dev/bootstrap.sh | bash
```

**Incremental:** every step checks what's already on the machine and installs only what's missing. Re-running it skips anything already in place. If Docker is installed but compose isn't (as happens with Ubuntu's `docker.io` package), it adds compose.

**Tailscale:** if the box isn't on your tailnet yet, the script prints a login link and waits for you to open it. To skip the link, pass `TS_AUTHKEY`. Once the box has joined, `ssh <user>@<hostname>` works from any of your tailnet devices through Tailscale SSH, with no keys to copy. Keep regular SSH keys set up as a backup for your home network.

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
| `ONLY=a,b` | run only these steps: `apt`, `docker`, `gh`, `tailscale`, `uv`, `claude`, `path` |
| `SKIP_APT=1` / `SKIP_DOCKER=1` / `SKIP_GH=1` / `SKIP_TAILSCALE=1` / `SKIP_UV=1` / `SKIP_CLAUDE=1` | skip a step |
| `UPGRADE=1` | also update tools that are already installed (apt packages, Docker, gh, `uv self update`, `claude update`) |
| `PYTHON_VERSION` | Python version for uv to install (default `3.12`) |
| `TS_AUTHKEY` | Tailscale auth key, to join the tailnet without opening a login link |
| `TS_SSH=0` | don't turn on Tailscale SSH (it's on by default) |
| `TS_HOSTNAME` | name on the tailnet (default: the machine's hostname) |

## Pinning a version

`main` changes over time. To run an exact, reviewed version, use a commit SHA in the URL instead of `main`:

```bash
curl -fsSL https://raw.githubusercontent.com/wtekno/local-bootstrap/<commit-sha>/raspi-ubuntu-dev/bootstrap.sh | bash
```

## far-edge GitOps (separate command)

`far-edge-gitops.sh` is not part of the bootstrap. Run it after `bootstrap.sh` on a box that should run far-edge. It starts [doco-cd](https://github.com/kimdre/doco-cd), which watches the `far-edge/` folder of `wtekno/local-gitops` and runs `docker compose up` whenever you commit to it. It checks the repo every 60 seconds, so no webhook or open port is needed.

```bash
curl -fsSL https://raw.githubusercontent.com/wtekno/local-bootstrap/main/raspi-ubuntu-dev/far-edge-gitops.sh | bash
```

On first setup it asks for:
- **A GitHub token for the repo** (required, because the repo is private). Create a [fine-grained token](https://github.com/settings/personal-access-tokens): under *Only select repositories*, choose `local-gitops`, then set *Permissions → Contents: Read-only*.
- **A ghcr.io token** (optional). You only need this if the compose file pulls private images from ghcr.io. Create a [classic token with `read:packages`](https://github.com/settings/tokens/new?scopes=read:packages). Press Enter to skip.

The tokens are saved in `~/doco-cd` and only that user can read them. Running the script again keeps them and updates the settings. Logs: `cd ~/doco-cd && docker compose logs -f`.

Compose files in the repo can use `build:` (the image is built on the box) or prebuilt images. Prebuilt images are better on a Pi because building there is slow.

| Variable | Effect |
|---|---|
| `GITOPS_REPO` | repo to watch (default `wtekno/local-gitops`) |
| `GITOPS_PATH` | folder to deploy (default `far-edge`) |
| `GITOPS_BRANCH` | branch (default `main`) |
| `GITOPS_INTERVAL` | seconds between checks (default `60`) |
| `GITOPS_TOKEN` / `GHCR_TOKEN` | pass the tokens instead of being asked |
| `DOCO_CD_VERSION` | doco-cd version (default `0.143.0`) |
