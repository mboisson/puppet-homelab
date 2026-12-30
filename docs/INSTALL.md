# Fresh Installation Guide (Ubuntu 26.04 LTS Server)

End-to-end instructions to take a brand-new bare-metal mini PC in your basement from an empty NVMe drive to a fully provisioned, hardened `puppet-homelab` server running **Ubuntu 26.04 LTS ("Resolute Raccoon")** *(also compatible with Ubuntu 24.04 LTS)*.

All non-secret settings ([`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml)), encrypted secrets ([`data/secrets.eyaml`](../examples/site-config/data/secrets.eyaml.example)), the `hiera-eyaml` public key (`keys/public_key.pkcs7.pem`), the GPG-encrypted `hiera-eyaml` private key (`keys/private_key.pkcs7.pem.gpg`), and your GPG signing key (`keys/allowed-signers.asc`) are already committed in this repository.

---

## What You Need

* **Mini PC** plugged into wired Ethernet on your LAN (`192.168.1.0/24`)
* **Monitor + USB keyboard** (only needed for ~2 minutes during the initial USB boot; after Ubuntu reboots, everything is done over SSH from your Mac)
* **One 4 GB+ USB flash drive** for the full Ubuntu Server LTS installer — **OR** any tiny USB-A stick (128 MB+, flashed via `scripts/flash-netboot-usb.sh` on your existing `192.168.1.10` Linux box) — **OR zero USB sticks at all** using UEFI PXE over Ethernet (`scripts/pxe-autoinstall-server.sh`)
* **Your Mac** on the same LAN with this repository checked out and your personal GPG key available

---

## Phase 1: Choose Your Boot Method (Full USB, Tiny USB via `netboot.xyz`, or Zero-USB PXE)

### Option 1A: Standard 4 GB+ USB Flash Drive (on macOS)

1. **Download the right ISO** from **[releases.ubuntu.com/26.04/](https://releases.ubuntu.com/26.04/)** *(or [ubuntu.com/download/server](https://ubuntu.com/download/server) → **Option 2: Manual server installation**)*:
   * **Pick:** **Server install image** → **64-bit PC (`AMD64`)** — file named **`ubuntu-26.04.1-live-server-amd64.iso`** *(or the newest `ubuntu-26.04.x-live-server-amd64.iso` point release listed on that page)*.
   * **Do NOT pick:** Desktop image (bloated GUI), `arm64` (that's for Raspberry Pi / ARM), or non-LTS interim releases (e.g. `26.10`).
   * *(Optional)* Verify integrity against `SHA256SUMS` from the same page:
     ```bash
     shasum -a 256 ~/Downloads/ubuntu-26.04*-live-server-amd64.iso
     ```
2. **Flash the ISO onto a USB stick** on your Mac using either method:
   * **GUI (easiest):** Open **balenaEtcher** or **Raspberry Pi Imager** (*Choose OS → Use custom* → select `ubuntu-26.04.1-live-server-amd64.iso` → select your USB drive → *Flash*).
   * **macOS Terminal (`dd`):**
     ```bash
     # 1. Plug in the USB stick and identify its disk number (e.g., /dev/disk4):
     diskutil list external

     # 2. Unmount (do NOT eject) — DOUBLE-CHECK the disk number before running!
     diskutil unmountDisk /dev/diskN

     # 3. Write the ISO to the raw disk device (rdiskN is much faster than diskN):
     sudo dd if=~/Downloads/ubuntu-26.04.1-live-server-amd64.iso of=/dev/rdiskN bs=4m status=progress

     # 4. Eject cleanly when finished:
     diskutil eject /dev/diskN
     ```

### Option 1B: Reuse Any Small USB-A Stick (128 MB–2 GB) via `netboot.xyz` (No USB-C Adapter Needed)

If you only have a small USB-A flash drive and a USB-C-only Mac, plug the USB-A stick into your **existing Linux box (`192.168.1.10`)** and flash **`netboot.xyz.img`** (~2 MB, SHA-256 verified) using [`scripts/flash-netboot-usb.sh`](../scripts/flash-netboot-usb.sh):

1. **From your Mac**, copy the helper script to `192.168.1.10` and SSH in:
   ```bash
   scp ~/git/puppet-homelab/scripts/flash-netboot-usb.sh admin@192.168.1.10:/tmp/
   ssh admin@192.168.1.10
   ```
2. **On `192.168.1.10`**, list USB disks and flash the stick (the script refuses non-removable/OS disks and verifies the SHA-256):
   ```bash
   chmod +x /tmp/flash-netboot-usb.sh
   /tmp/flash-netboot-usb.sh --list
   sudo /tmp/flash-netboot-usb.sh --device /dev/sdX
   ```
   *(The same script also works directly on macOS with `--device /dev/diskN`.)*
3. **On the new mini PC:** temporarily **disable Secure Boot** in UEFI/BIOS (since `netboot.xyz` iPXE is unsigned; you can re-enable it after install), boot the USB stick, and select **Linux Network Installs (64-bit) → Ubuntu → Ubuntu 26.04 LTS Server**:
   * **Recommended with `netboot.xyz`:** Just press **`Enter`** to run the normal ~5-minute interactive Ubuntu installer (**Phase 3 → Path B**), then let `./scripts/provision-host.sh <mini-pc-ip>` automate everything after reboot.
   * *(If you specifically want zero-prompt hands-free autoinstall without a 4 GB USB stick, **Option 1C** below is cleaner because it pre-wires the autoinstall URL into GRUB automatically.)*

### Option 1C: Zero USB Stick — Hands-Free UEFI PXE Autoinstall over Ethernet

If you have **no usable USB stick at all**, [`scripts/pxe-autoinstall-server.sh`](../scripts/pxe-autoinstall-server.sh) runs an ephemeral **Proxy-DHCP + TFTP + HTTP** server on your existing `192.168.1.10` Linux box (it does **not** touch your ASUS router's DHCP or `192.168.1.10`'s permanent config, uses Canonical's Secure-Boot-signed `shimx64.efi` + `grubnetx64.efi`, and cleans up cleanly on `Ctrl+C`):

1. **From your Mac**, copy the PXE script and `autoinstall/` seed to `192.168.1.10`:
   ```bash
   cd ~/git/puppet-homelab
   # Optional: cp autoinstall/user-data.example autoinstall/user-data && edit if customizing
   ssh admin@192.168.1.10 'mkdir -p /tmp/homelab-pxe-kit'
   scp -r scripts/pxe-autoinstall-server.sh autoinstall admin@192.168.1.10:/tmp/homelab-pxe-kit/
   ```
2. **On `192.168.1.10`**, start the ephemeral UEFI PXE autoinstall server (auto-downloads the ISO once into `/var/tmp/homelab-pxe`):
   ```bash
   cd /tmp/homelab-pxe-kit
   chmod +x pxe-autoinstall-server.sh
   sudo ./pxe-autoinstall-server.sh \
     --install-deps \
     --autoinstall-dir /tmp/homelab-pxe-kit/autoinstall \
     --iso-url https://releases.ubuntu.com/26.04/ubuntu-26.04.1-live-server-amd64.iso
   ```
   *(Replace the `--iso-url` filename with the latest `ubuntu-26.04.x-live-server-amd64.iso` point release, or pass `--iso /path/to/local.iso` if already downloaded, or `--use-netboot-xyz` to boot `netboot.xyz.efi` with no ISO download if Secure Boot is off.)*
3. **On the new mini PC** (plugged into wired Ethernet, **no USB stick**):
   * Power on and enter UEFI/BIOS (`Del` / `F7` / `F11` / `F12`).
   * Ensure **Network Stack / IPv4 PXE Support** is enabled (and set **Restore on AC Power Loss → Power On**).
   * Select **`UEFI: PXE IPv4`** from the boot menu (on dual-NIC mini PCs, pick the plugged-in port). GRUB loads and starts the hands-free **Ubuntu Server Autoinstall** after 10 seconds (~5 minutes total).
   * *(Proxy-DHCP quirk on Ubuntu 22.04 `grubnetx64.efi`: if signed GRUB drops to a `grub>` prompt because it defaulted to your router's IP instead of `192.168.1.10`, type `set root=(tftp,192.168.1.10)` then `configfile /grub/grub.cfg`—or pass `--custom-grub` with Secure Boot disabled to embed the TFTP IP directly in the EFI binary.)*
4. Once the mini PC finishes installing and reboots into Ubuntu, press **`Ctrl+C`** on `192.168.1.10` to stop the PXE server, then skip Phases 2–3 and jump straight to **[Phase 4: Provision the New Box from Your Mac](#phase-4-provision-the-new-box-from-your-mac)**!

---

## Phase 2: Boot the Mini PC from the USB Stick

1. Connect **wired Ethernet**, **monitor**, **keyboard**, and the **Ubuntu Server USB stick** to the mini PC.
2. Power on and tap the UEFI boot-menu key repeatedly as soon as the logo appears (typically **`F7`** on Beelink/GMKtec, or **`F11`** / **`F12`** / **`Del`** on other mini PCs).
3. *(Recommended while in BIOS/UEFI)* Set **Restore on AC Power Loss → Power On** (often under *Advanced → Power Management* or *Boot*) so the mini PC automatically boots back up when utility power returns after a deep battery outage.
4. Select the **UEFI** entry for your Ubuntu USB stick. You will land on the black GRUB menu showing **`Try or Install Ubuntu Server`**.

---

## Phase 3: Install Ubuntu Server

Choose either **Path A (Hands-Free Autoinstall)** or **Path B (Standard Interactive Installer)**.

### Path A: Hands-Free Autoinstall (Recommended, ~5 Minutes)

> **What is `#cloud-config` on bare metal?** Despite the name, **no cloud or VM is involved**. Ubuntu Server's official USB installer (**Subiquity**) uses `#cloud-config` YAML as its native local unattended-installer answer file (Ubuntu's modern replacement for Debian Preseed / Kickstart).

[`autoinstall/user-data.example`](../autoinstall/user-data.example) automatically installs `ubuntu-server-minimal` on plain ext4 (no LVM overhead), sets timezone `America/Toronto`, creates `admin` with passwordless `sudo` and key-only SSH (using your Ed25519 key), generates `/etc/puppetlabs/puppet/deploy_key`, and pre-installs **OpenVox 8 (`openvox-agent`)** + **`hiera-eyaml`**.

#### Option A1: Serve the Answer File Over Your LAN from Your Mac (No Second USB Needed)

1. **On your Mac**, create a local working copy (`autoinstall/user-data` is gitignored):
   ```bash
   cd ~/git/puppet-homelab
   cp autoinstall/user-data.example autoinstall/user-data
   # Optional: edit autoinstall/user-data if you want a static IP (192.168.1.10)
   # instead of the default DHCP (DHCP is safer while staging alongside an old 192.168.1.10 box).
   ```
2. **Find your Mac's LAN IP** and serve `autoinstall/` temporarily over HTTP:
   ```bash
   ipconfig getifaddr en0 || ipconfig getifaddr en1
   python3 -m http.server 8000 --directory ~/git/puppet-homelab/autoinstall
   ```
3. **On the mini PC at the GRUB menu** (`Try or Install Ubuntu Server`):
   * Press **`e`** to edit the boot entry.
   * Use the arrow keys to move to the line starting with **`linux`** and position your cursor **right before `---`** (keeping installer-only flags out of the installed `/etc/default/grub`).
   * Add a space and type the following **with the single quotes** (otherwise GRUB treats `;` as a command separator!), replacing `<mac-ip>` with your Mac's LAN IP from step 2:
     ```text
     autoinstall 'ds=nocloud-net;s=http://<mac-ip>:8000/'
     ```
   * Press **`Ctrl+X`** (or **`F10`**) to boot.
4. **Watch your Mac's terminal:** within ~30–60 seconds you will see HTTP `200` requests for `/meta-data` and `/user-data` — that confirms the mini PC fetched your config.
5. **Walk away for ~5 minutes.** The installer runs completely unattended and reboots when done. Unplug the Ubuntu USB stick when prompted (or on reboot) and press **`Ctrl+C`** on your Mac to stop `http.server`.

#### Option A2: Offline Second USB Stick (`CIDATA`)

If you prefer not to run `http.server` on your Mac:

1. **On your Mac**, format a small spare USB stick as FAT32 with the exact volume label **`CIDATA`**:
   ```bash
   diskutil list external
   diskutil eraseDisk FAT32 CIDATA MBRFormat /dev/diskM
   cp ~/git/puppet-homelab/autoinstall/user-data.example /Volumes/CIDATA/user-data
   cp ~/git/puppet-homelab/autoinstall/meta-data /Volumes/CIDATA/meta-data
   diskutil eject /dev/diskM
   ```
2. Plug **both** the Ubuntu installer USB and the `CIDATA` USB into the mini PC, boot the Ubuntu USB, press **`e`** at GRUB, append **`autoinstall`** to the `linux` line, and press **`Ctrl+X`**.

Once the mini PC reboots, skip Path B and continue directly to **[Phase 4: Provision the New Box from Your Mac](#phase-4-provision-the-new-box-from-your-mac)**.

---

### Path B: Manual Interactive Ubuntu Installer

If you prefer clicking through Ubuntu Server's standard installer manually:

1. At the GRUB menu, press **`Enter`** on `Try or Install Ubuntu Server`.
2. Pick:
   * **Install type:** *Ubuntu Server (minimized)*
   * **Network:** DHCP on wired Ethernet (or static `192.168.1.10/23` if ready for cutover)
   * **Storage:** Use entire disk (uncheck *Set up this disk as an LVM group* for a simpler single ext4 root)
   * **Profile:** Username `admin`, server name `homelab`, temporary password
   * **SSH:** Check **Install OpenSSH server**
   * **Featured Server Snaps:** Leave all unchecked
3. Reboot when finished, remove the USB stick, and copy your Mac's SSH key over:
   ```bash
   ssh-copy-id admin@<mini-pc-ip>
   ```
4. Proceed to **Phase 4** (where `scripts/provision-host.sh` automatically configures passwordless `sudo`, generates the GitHub deploy key, streams the `eyaml` key, and runs `scripts/bootstrap.sh`).

---

## Phase 4: Provision the New Box from Your Mac

From this point forward, you can disconnect the monitor and keyboard and run everything from your Mac over encrypted SSH.

1. Find the mini PC's IP in your router's DHCP leases (`http://192.168.1.1`) — or use `192.168.1.10` if you configured it statically.
2. **Run the automated provisioner from your Mac:**
   ```bash
   cd ~/git/puppet-homelab
   ./scripts/provision-host.sh <mini-pc-ip>
   ```
   Useful flags: `--noop` (dry run before applying), `--skip-smoke-test`, `--skip-external`, `--force-eyaml-key`, `--user <name>`.

   **What `scripts/provision-host.sh` automates over a single multiplexed SSH connection:**
   * Decrypts `keys/private_key.pkcs7.pem.gpg` with your Mac's GPG key and streams it straight into `/etc/puppetlabs/puppet/eyaml/private_key.pkcs7.pem` (`0400 root:root`) without ever writing plaintext to your Mac's disk or sending it over plaintext HTTP, alongside `public_key.pkcs7.pem` (`0644`).
   * Ensures `/etc/puppetlabs/puppet/deploy_key` exists on the mini PC; if not yet authorized on GitHub, offers to register it automatically as a read-only deploy key via `gh` CLI (if authenticated) or prints the public key and waits while you paste it into **GitHub → `youruser/puppet-homelab` → Settings → Deploy keys**.
   * Clones (or updates) `/opt/puppet-homelab` and runs `scripts/bootstrap.sh` automatically if OpenVox 8 / `hiera-eyaml` aren't already installed (Path B).
   * Runs `sudo /opt/puppet-homelab/scripts/apply.sh` and finishes with `sudo /usr/local/sbin/homelab-smoke-test`.

   > **Admin User & SSH Safety:** `homelab::base` manages `admin` (in `sudo` and `docker`, with passwordless sudo) and `/home/admin/.ssh/authorized_keys` from `homelab::admin_users.admin.ssh_authorized_keys` in [`data/homelab.yaml` / `data/services/*.yaml`](../data/homelab.yaml) **before** `homelab::hardening` disables SSH passwords and root login. Double-check that the public key in `data/homelab.yaml` / `data/services/*.yaml` matches your Mac before applying.

After this first apply, [`homelab::autodeploy`](AUTODEPLOY.md) polls GitHub every 5 minutes, validates YAML/PKCS7/ERB/Puppet syntax in a temporary worktree, and automatically applies new GPG-signed commits.

<details>
<summary>Manual step-by-step provisioning (if you prefer not to use <code>scripts/provision-host.sh</code>)</summary>

1. SSH into the new host:
   ```bash
   ssh admin@<mini-pc-ip>
   ```
2. **If you used Path B (manual install)**, install `git` and generate the read-only GitHub deploy key *(Path A already generated this key)*:
   ```bash
   sudo apt-get update && sudo apt-get install -y git openssh-client
   sudo install -d -m 0755 /etc/puppetlabs/puppet
   sudo ssh-keygen -t ed25519 -N '' -f /etc/puppetlabs/puppet/deploy_key -C "puppet-homelab-ro@$(hostname)"
   sudo chmod 600 /etc/puppetlabs/puppet/deploy_key
   ```
3. Print `sudo cat /etc/puppetlabs/puppet/deploy_key.pub` and add it to **GitHub → `youruser/puppet-homelab` → Settings → Deploy keys** (leave **Allow write access** unchecked), then clone:
   ```bash
   sudo GIT_SSH_COMMAND="ssh -i /etc/puppetlabs/puppet/deploy_key -o IdentitiesOnly=yes" \
     git clone git@github.com:youruser/puppet-homelab.git /opt/puppet-homelab
   cd /opt/puppet-homelab
   ```
4. Bootstrap OpenVox 8 & `hiera-eyaml` (Path A only needs the public key; Path B runs `sudo ./scripts/bootstrap.sh`):
   ```bash
   sudo install -m 0644 /opt/puppet-homelab/keys/public_key.pkcs7.pem /etc/puppetlabs/puppet/eyaml/public_key.pkcs7.pem
   ```
5. **From your Mac**, stream the GPG-decrypted `hiera-eyaml` private key over SSH:
   ```bash
   cd ~/git/puppet-homelab
   gpg --decrypt keys/private_key.pkcs7.pem.gpg | \
     ssh admin@<mini-pc-ip> \
     'sudo install -d -m 0700 /etc/puppetlabs/puppet/eyaml && sudo tee /etc/puppetlabs/puppet/eyaml/private_key.pkcs7.pem >/dev/null && sudo chmod 0400 /etc/puppetlabs/puppet/eyaml/private_key.pkcs7.pem'
   ```
6. Apply and smoke-test on the mini PC:
   ```bash
   cd /opt/puppet-homelab
   sudo ./scripts/apply.sh --noop
   sudo ./scripts/apply.sh
   sudo /usr/local/sbin/homelab-smoke-test
   ```

</details>

---

## Phase 5: Optional Spot-Checks & Complete Cutover

1. **Optional manual spot-checks** *(if you already ran `./scripts/provision-host.sh`, `homelab-smoke-test` has already run)*:
   ```bash
   # Home Assistant containers
   sudo docker ps

   # Systemd services & timers
   systemctl status victoriametrics grafana-server prometheus-alertmanager adguardhome unbound prometheus-node-exporter prometheus-blackbox-exporter healthkit-ingester@primary hubitat2prom@primary hubitat2prom@secondary homelab-docker-firewall caddy cloudflared
   systemctl status puppet-homelab-sync.timer hubitat2prom-sync.timer homelab-update-check.timer homelab-dns-report.timer homelab-heartbeat.timer homelab-speedtest.timer homelab-lan-watch.timer homelab-backup.timer homelab-backup-check.timer homelab-backup-verify.timer

   # Scrapers & VictoriaMetrics targets
   curl -s http://127.0.0.1:5000/info | jq .
   curl -s http://127.0.0.1:5001/info | jq .
   curl -s http://127.0.0.1:8428/targets

   # Update/alert pipeline test
   sudo /usr/local/sbin/homelab-update-check --dry-run
   sudo /usr/local/sbin/homelab-update-check --test
   ```
2. **Next steps:**
   * **Verify DNSSEC / `SSHFP` / ad-blocking & switch router DNS:** Follow [`docs/DNS.md`](DNS.md#4-testing-before-switching-your-routers-dns).
   * **Run first Cloudflare R2 backup (and optional local target):** Follow [`docs/BACKUPS.md`](BACKUPS.md).
