# Setting up a fresh Raspberry Pi with Ubuntu

Each part below is also scripted: `pi-setup.sh` does the storage drive and case (steps 4, 5, 9), `bootstrap.sh` step 6, and `harden.sh` steps 3 and 7. See [README.md](README.md). Turning on SSH (step 1) and copying your key (step 2) are still by hand.

The full order for a new Pi 5 running Ubuntu Desktop (written against 26.10, in an Argon ONE V5 case with dual NVMe and the OLED module): SSH access, a storage drive, the bootstrap, then hardening. Commands marked **Mac** run on your laptop; everything else runs on the Pi.

1. [Turn on SSH](#1-turn-on-ssh)
2. [Log in with a key](#2-log-in-with-a-key)
3. [Turn off password login](#3-turn-off-password-login)
4. [Fixed IP and hostname](#4-fixed-ip-and-hostname)
5. [Storage drive](#5-storage-drive)
6. [Run the bootstrap](#6-run-the-bootstrap)
7. [Firewall and updates](#7-firewall-and-updates)
8. [Reaching the Pi from elsewhere](#8-reaching-the-pi-from-elsewhere)
9. [Case: fan, power button and OLED screen](#9-case-fan-power-button-and-oled-screen)
10. [Check after a reboot](#10-check-after-a-reboot)

## 1. Turn on SSH

Ubuntu Desktop doesn't include an SSH server. At the Pi's keyboard:

```bash
sudo apt update
sudo apt install -y openssh-server
sudo systemctl enable --now ssh
whoami        # your username
hostname -I   # the Pi's IP address
```

### "Could not get lock"

On first boot, Ubuntu installs a backlog of security updates, and apt waits for them. This is normal. Check what holds the lock:

```bash
ps aux | grep -E 'apt|dpkg|unattended|packagekit' | grep -v grep
sudo tail -f /var/log/unattended-upgrades/unattended-upgrades-dpkg.log   # still moving = still working
```

Either wait (10 to 30 minutes), or stop the updates cleanly. Stopping finishes the current package first, and Ubuntu resumes the updates later on its own:

```bash
sudo systemctl stop unattended-upgrades packagekit
sudo dpkg --configure -a
sudo apt install -y openssh-server
```

Don't delete the lock files, and don't kill apt or dpkg while the log is still moving.

## 2. Log in with a key

**Mac:** make a key if you don't have one. Give it a passphrase; Keychain remembers it.

```bash
ssh-keygen -t ed25519 -a 100 -f ~/.ssh/pi -C "mac-to-pi"
```

**Mac:** add a shortcut to `~/.ssh/config`, using the username and IP from step 1:

```
Host pi
  HostName 192.168.1.50
  User <user>
  IdentityFile ~/.ssh/pi
  IdentitiesOnly yes
  AddKeysToAgent yes
  UseKeychain yes
```

**Mac:** copy the key over and test it. If you reinstalled the Pi, first clear its old host key with `ssh-keygen -R <ip>`.

```bash
ssh-copy-id -i ~/.ssh/pi.pub pi                       # answer "yes", then your Ubuntu password
ssh -o PasswordAuthentication=no pi 'echo key works'
```

If `ssh-copy-id` won't take the password, paste this at the Pi's keyboard instead, with your public key (`cat ~/.ssh/pi.pub` on the Mac):

```bash
mkdir -p ~/.ssh && chmod 700 ~/.ssh
echo 'ssh-ed25519 AAAA... mac-to-pi' >> ~/.ssh/authorized_keys
chmod 600 ~/.ssh/authorized_keys
```

## 3. Turn off password login

Only after `key works` printed. Keep an `ssh pi` session open while you do this, so you can undo it.

```bash
sudo tee /etc/ssh/sshd_config.d/00-hardening.conf >/dev/null <<'CONF'
PasswordAuthentication no
KbdInteractiveAuthentication no
AuthenticationMethods publickey
PermitRootLogin no
MaxAuthTries 3
LoginGraceTime 20
X11Forwarding no
CONF
sudo sshd -t && sudo systemctl restart ssh
sudo sshd -T | grep -Ei 'passwordauth|kbdinteractive|permitroot|authenticationmethods'
```

- The file is named `00-` because sshd keeps the first value it reads, and Ubuntu can leave a `50-cloud-init.conf` that sets `PasswordAuthentication yes`.
- `sshd -t` checks the config before the restart, so a typo can't lock you out.
- To limit logins to one account, add `AllowUsers <user>`.

**Mac:** from a new terminal, check that passwords are refused and the key still works:

```bash
ssh -o PubkeyAuthentication=no pi   # expect: Permission denied (publickey)
ssh pi                              # logs in
```

Keep your sudo password; don't set `NOPASSWD`. Someone with your key still can't become root without it.

## 4. Fixed IP and hostname

- In your router's admin page, reserve the Pi's IP (often called DHCP reservation or static lease), so `ssh pi` keeps working after reboots.
- Optionally, name the Pi. The name shows on your network and on Tailscale:

```bash
sudo hostnamectl set-hostname far-edge-pi
```

## 5. Storage drive

Example layout with two NVMe drives. Ubuntu is on the small one, and the big one is for data:

```
nvme1n1     238.5G   ← system: has / and /boot/firmware
nvme0n1     953.9G   ← empty: storage
```

Find yours. The system drive is the one with `/` mounted:

```bash
lsblk -o NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS,MODEL
```

NVMe names can swap between boots, so check right before formatting that the storage drive has no partitions:

```bash
lsblk /dev/nvme0n1
```

Format it. **This erases `nvme0n1`.**

```bash
sudo wipefs -a /dev/nvme0n1
sudo parted -s /dev/nvme0n1 mklabel gpt mkpart data ext4 0% 100%
sudo mkfs.ext4 -L data /dev/nvme0n1p1
```

Mount it at `/srv/data` on every boot. The fstab line uses the drive's UUID, so a name swap can't mount the wrong drive, and `nofail` lets the Pi boot even if the drive is missing:

```bash
sudo mkdir -p /srv/data
UUID=$(sudo blkid -s UUID -o value /dev/nvme0n1p1)
echo "UUID=$UUID /srv/data ext4 defaults,noatime,nofail 0 2" | sudo tee -a /etc/fstab
sudo systemctl daemon-reload
sudo mount -a && df -h /srv/data
sudo chown $USER:$USER /srv/data
ln -s /srv/data ~/data
```

### Point Docker at it

Do this before step 6, so images and volumes never land on the system drive:

```bash
sudo mkdir -p /etc/docker /srv/data/docker
echo '{ "data-root": "/srv/data/docker" }' | sudo tee /etc/docker/daemon.json
```

If Docker is already installed and has data, copy the data over, then restart:

```bash
sudo systemctl stop docker docker.socket
sudo rsync -aHAX /var/lib/docker/ /srv/data/docker/
sudo systemctl start docker
docker info | grep "Docker Root Dir"   # → /srv/data/docker
```

### Point apps at it

In compose files, bind-mount folders on the drive, so data is easy to find and back up:

```yaml
volumes:
  - /srv/data/<app>:/data
```

Models, offline maps and caches belong there too. For example, put `export HF_HOME=/srv/data/cache/huggingface` in `~/.bashrc`.

## 6. Run the bootstrap

Installs Docker with compose, gh, Tailscale, uv and Python, and Claude Code. See [README.md](README.md) for options.

```bash
curl -fsSL https://raw.githubusercontent.com/wtekno/local-bootstrap/main/raspi-ubuntu-dev/bootstrap.sh | bash
```

- Partway through, it prints a Tailscale login link. Open it and sign in.
- Add `TS_SSH=0` after the `|` if you only want regular SSH, not Tailscale SSH.
- When it finishes, log out and back in (for the `docker` group), then run `gh auth login` and `claude`.

To run far-edge on this Pi, run the separate GitOps command afterwards (see [README.md](README.md#far-edge-gitops-separate-command)):

```bash
curl -fsSL https://raw.githubusercontent.com/wtekno/local-bootstrap/main/raspi-ubuntu-dev/far-edge-gitops.sh | bash
```

## 7. Firewall and updates

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow OpenSSH              # or only your home network: sudo ufw allow from 192.168.1.0/24 to any port 22
sudo ufw allow in on tailscale0    # anything from your own tailnet devices
sudo ufw enable
```

**Docker skips ufw.** A published port like `"8080:80"` is open to the network whatever ufw says. To keep an app private, publish it only on the Pi itself, as `"127.0.0.1:8080:80"`, and reach it through `tailscale serve` (step 8).

Ubuntu installs security updates automatically. To confirm:

```bash
systemctl status unattended-upgrades
cat /etc/apt/apt.conf.d/20auto-upgrades   # both lines should end in "1"
```

To let it reboot by itself when an update needs one, add this to `/etc/apt/apt.conf.d/50unattended-upgrades`:

```
Unattended-Upgrade::Automatic-Reboot "true";
Unattended-Upgrade::Automatic-Reboot-Time "04:00";
```

fail2ban isn't needed. It blocks password guessing, and passwords are off.

## 8. Reaching the Pi from elsewhere

Plain SSH only works on your home network. The Mac has no SSH server unless you turn on *System Settings → General → Sharing → Remote Login*, so leave that off and only Mac → Pi is possible.

### Tailscale

The bootstrap installs it. To install it by hand:

```bash
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up --ssh       # leave out --ssh to use regular SSH keys only
tailscale status
tailscale ip -4
```

To join without a login link, create an auth key in the admin console (*Settings → Keys*) and run `sudo tailscale up --auth-key=tskey-auth-... --ssh`.

Every device you use to reach the Pi must be on the same tailnet: on the Mac, install the Mac App Store app or run `brew install --cask tailscale`; phones have iOS and Android apps. Joining doesn't open anything on those devices. To be strict, use access rules in the admin console so only your devices can reach the Pi, and only on the ports you choose.

### Web apps over Tailscale

| How | Command | Who can reach it |
|---|---|---|
| Plain port | open `http://<pi-hostname>:8080` | your tailnet devices; the app must listen on `0.0.0.0` |
| `tailscale serve` | `sudo tailscale serve --bg 8080` → `https://<pi-hostname>.<tailnet>.ts.net` | your tailnet devices, with a real HTTPS certificate |
| `tailscale funnel` | `sudo tailscale funnel --bg 8080` | anyone on the internet; the app needs its own login |

`tailscale serve status` lists what's served, and `tailscale serve reset` stops it.

### A terminal in the browser, with nothing installed on the computer you're using

| Option | Notes |
|---|---|
| [Raspberry Pi Connect](https://www.raspberrypi.com/software/connect/) | Raspberry Pi OS only: `sudo apt install rpi-connect-lite && rpi-connect on && rpi-connect signin`, then *Remote shell* at connect.raspberrypi.com |
| Cloudflare Tunnel + Access | the Pi runs `cloudflared`; you need a domain on Cloudflare; login with Google, GitHub or an email code |
| Tailscale admin console | each machine has an SSH button; only the Pi needs Tailscale |

Anyone who can log in to that account gets a shell, so turn on two-factor authentication.

## 9. Case: fan, power button and OLED screen

For the Argon ONE V5. Argon's installer sets up the fan curve, the power button and the OLED, and adds `argon-config`. It runs on Ubuntu, but it only updates the Pi's bootloader (EEPROM) on Raspberry Pi OS.

Check that I2C is on (the OLED uses it) and that the packages the installer needs exist on your Ubuntu release. The installer stops if one is missing:

```bash
grep -E '^dtparam=i2c_arm' /boot/firmware/config.txt     # expect dtparam=i2c_arm=on
apt-cache policy python3-luma.oled python3-libgpiod python3-smbus i2c-tools | grep -E '^[a-z]|Candidate'
```

If the `dtparam` line is missing, add it and reboot:

```bash
echo 'dtparam=i2c_arm=on' | sudo tee -a /boot/firmware/config.txt
```

Download the installer, look it over, then run it:

```bash
curl -fsSL https://download.argon40.com/argon1v5.sh -o argon1v5.sh
less argon1v5.sh
bash argon1v5.sh
sudo reboot
```

After the reboot:

```bash
argon-config                              # fan speeds, OLED screens, power button
sudo i2cdetect -y 1                       # the OLED should show up as an address in the grid
systemctl status argononed                # the service that drives the fan and screen
```

### Screen stays blank

If `journalctl -u argononed` says `Unable to initialize OLED`, the service couldn't find the screen. Check whether the Pi sees it:

```bash
sudo i2cdetect -y 1        # the screen is 3c
sudo python3 -c "import smbus2; from luma.core.interface.serial import i2c; from luma.oled.device import ssd1306; ssd1306(i2c(bus=smbus2.SMBus(1), address=0x3c)); print('OLED OK')"
```

- **An empty grid** (luma reports `DeviceNotFoundError ... 0x3C`) means a connection problem. Power off, unplug, and check the module's cable sits on the first 8 GPIO pins the right way round, with its pin-1 side on pin 1 (3.3V, at the corner of the header). A cable on the wrong side of the pins gives exactly this result.
- **No `/dev/i2c-1`** means I2C is off. Add `dtparam=i2c_arm=on` to `/boot/firmware/config.txt`, run `echo i2c-dev | sudo tee /etc/modules-load.d/i2c-dev.conf`, then reboot.
- **`3c` shows up, but the service still says `Unable to initialize OLED`, the test fails with `Remote I/O error`, and `journalctl -k -b | grep "SDA stuck"` finds a line:** this is the Pi 5 fix below.
- **`3c` shows up and the test prints `OLED OK`:** run `sudo systemctl restart argononed`, then turn the screens on in `argon-config`.

### Pi 5 fix: the screen jams the bus

Argon's screen code sends the picture in 4 KB writes. On the Pi 5 those large writes jam the bus: the kernel logs `SDA stuck at low`, the screen drops off the bus, and only a power cut clears it. Writing in 32-byte chunks works. Patch Argon's code to do that, then start the service:

```bash
sudo sed -i 's/i2c(port=oledport, address=ADDR_OLED)/i2c(bus=__import__("smbus2").SMBus(oledport), address=ADDR_OLED)/' /etc/argon/argoneonoled.py
sudo systemctl enable --now argononed
```

If the bus is already jammed, the patch alone won't bring the screen back: run `sudo poweroff`, unplug the power for 10 seconds, and boot again. The Argon logo (`ONE V5`) appears, then the screens cycle every 30 seconds.

Re-running Argon's installer overwrites this file, so apply the patch again after any reinstall.

To test the screen yourself without sudo, add your user to the `i2c` group (`sudo usermod -aG i2c $USER`, then log in again). Note that a test script blanks the screen when it exits, so the screen only stays on while the service drives it.

What the installer changes:
- It adds `dtparam=nvme` and `dtparam=pciex1_gen=3` to `/boot/firmware/config.txt`. Gen 3 is faster but not officially supported. If a drive drops out, change it to `dtparam=pciex1_gen=2`.
- It adds `dtoverlay=dwc2,dr_mode=host` (USB controller setting the OLED variant needs).
- It installs files in `/etc/argon` and the `argononed` service.

To update the bootloader on Ubuntu yourself:

```bash
sudo apt install -y rpi-eeprom
sudo rpi-eeprom-update        # shows current vs latest
sudo rpi-eeprom-update -a && sudo reboot
```

To remove it: `argonone-uninstall`, then `sudo reboot`.

## 10. Check after a reboot

```bash
sudo reboot
```

Then, from the Mac, `ssh pi` and:

```bash
df -h /srv/data                          # storage drive mounted
docker info | grep "Docker Root Dir"     # → /srv/data/docker
docker ps                                # works without sudo
tailscale status                         # Pi is on the tailnet
sudo ufw status                          # active
systemctl is-active argononed            # case fan and screen
```
