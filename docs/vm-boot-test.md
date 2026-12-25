# Ubuntu 24.04 ARM64 QEMU TCG boot test

Date: 2026-12-25 (UTC times below). Host: x86_64 Linux, QEMU 8.2.2,
TCG only (no KVM), 1.5 shared host CPUs — slower than an iPhone 14 Pro
A16 in single-thread terms, so timings are a pessimistic bound, but
iOS UTM SE also runs a threaded interpreter without JIT.

## Assets

- `vm/noble-server-cloudimg-arm64.img` — 577 MiB qcow2, virtual 3.5 GiB,
  sha256 `988fa609ca9078ab9374d7574adb0c86ff108340a1afd24e1131018dcf9fb6c5`
  (original preserved untouched).
- Working copy `vm/ubuntu-working.qcow2` resized to 16 GiB.
- Seed ISO `vm/seed.iso` (volume label `cidata`) from `vm/seed/user-data`
  + `meta-data` via xorriso.
- EFI: AAVMF_CODE.fd (read-only pflash) + writable copy `vm/efi-vars.fd`.

## Exact boot command

```sh
qemu-system-aarch64 -machine virt -accel tcg,thread=multi -cpu cortex-a72 \
  -m 2048 -smp 2 \
  -drive if=pflash,format=raw,readonly=on,file=/usr/share/AAVMF/AAVMF_CODE.fd \
  -drive if=pflash,format=raw,file=efi-vars.fd \
  -drive if=virtio,format=qcow2,file=ubuntu-working.qcow2 \
  -drive if=virtio,format=raw,readonly=on,file=seed.iso \
  -netdev user,id=net0,hostfwd=tcp::2222-:22 \
  -device virtio-net-pci,netdev=net0 \
  -serial file:serial.log -display none \
  -monitor unix:monitor.sock,server,nowait -pidfile qemu.pid -daemonize
```

Started 16:18 UTC. Kernel on serial within ~20 s wall:
`Linux version 6.8.0-155-generic ... aarch64`. SSH reachable ~16:25 UTC
(guest cloud-init still running; guest clock reached 580 s uptime at
cloud-init finish 16:28 UTC).

## Verified in guest (via SSH, user ahmed / sudo root)

- `uname -a`: `Linux ubuntu-iphone 6.8.0-155-generic #155-Ubuntu SMP
  PREEMPT_DYNAMIC Wed Dec  2 12:46:24 UTC 2026 aarch64 aarch64 aarch64 GNU/Linux`
- `/etc/os-release`: `Ubuntu 24.04.5 LTS`, `VERSION_ID="24.04"`
- `id`: `uid=1000(ahmed) gid=1000(ahmed) groups=1000(ahmed),27(sudo)`;
  `sudo -i` → `uid=0(root)`. Direct root SSH denied (see failures).
- Rootfs grew to 15 G (`/dev/vda1 15G 1.8G 13G 12%`), RAM 1955 MB, 2 CPUs.
- Preinstalled tools: Python 3.12.3, git 2.43.0, perl v5.38.2.
- Persistence file `/root/persistence-test.txt` created as root
  (reboot verification pending install completion).

## Failures found (seed bugs to fix)

1. cloud-init `runcmd` YAML broke: the unquoted `echo '... root password:
   ubuntu ...'` line parsed as a mapping → whole runcmd module failed.
   Consequences: `PermitRootLogin yes` sed never ran (root SSH denied),
   motd not written. Fix: quote runcmd entries / drop the colon.
2. cloud-init package install failed in this sandbox: guest direct
   internet is blocked by the host egress proxy (DNS resolves to a
   fake-IP range, TCP/80 connection failed). This is a host-sandbox
   limitation, not an iOS/UTM limitation. Workaround used for the test:
   SSH reverse tunnel to the host proxy
   (`ssh -R 3128:<proxy>:3128`), then `apt-get update` + install with
   `http_proxy=http://127.0.0.1:3128` inside the guest — works.
3. Deprecated `chpasswd.list` form (warning only; passwords worked).

## APT / tool install — completed

`apt-get update` succeeded via proxy tunnel (52 index files).
Install set: 20 upgraded, 589 newly installed, 225 MB archives
(build-essential, gcc, g++, cmake, python3-pip/venv, nodejs, npm,
ruby-full, nmap, curl, wget, vim, nano, htop, tmux, jq, ripgrep,
fd-find, net-tools, iputils-ping, dnsutils, sqlite3, lua5.4, zip/unzip).
Script ran 16:29:48–17:32:51 UTC, `INSTALL-EXIT=0` (~63 min total on
this 1.5-CPU host; download ~16:38–16:45, dpkg unpack+configure the
rest at roughly 17–20 packages/min). This is the strongest argument
for pre-baking the tool set into the shipped disk image instead of
installing on first boot on the phone.

Verified versions after install:

- Python 3.12.3
- gcc (Ubuntu 13.3.0-6ubuntu2~24.04.2) 13.3.0 — compiled and ran a
  test C program, exit code 42 as expected (real ARM64 ELF execution)
- git version 2.43.0
- node v18.19.1
- ruby 3.2.3 [aarch64-linux-gnu]
- perl v5.38.2
- Nmap version 7.94SVN
- Disk after install: `/dev/vda1 15G 3.2G 12G 22%`

## Reboot persistence — verified

`sudo reboot` at 17:33:14 UTC; SSH back at 17:40:48 UTC (second boot
~7.5 min wall on this host; serial login prompt reached earlier,
cloud-init per-boot modules + extra services slow it — worth trimming
services and disabling cloud-init after first boot in the shipped
image). After reboot: `/root/persistence-test.txt` intact, gcc and
node still present. Clean `sudo poweroff` at ~17:41 UTC, QEMU exited,
`qemu-img check` reports no errors. Final working disk 2.8 GiB
allocated of 16 GiB virtual. Original cloud image untouched
(sha256 re-verified).

## Conclusions for the iPhone build

1. The Ubuntu 24.04 ARM64 cloud image + seed boots under pure TCG
   (cortex-a72, 2 vCPU, 2 GiB) with virtio disk/net and AAVMF EFI —
   the same shape UTM uses. Real kernel, systemd, root, APT all work.
2. Pre-bake tools into the image; first-boot apt install under
   interpreter-mode emulation is far too slow (63 min here).
3. Fix seed YAML (quote runcmd, modern chpasswd), enable root SSH or
   rely on sudo, disable cloud-init + apt-daily/update-notifier after
   provisioning, trim boot services for faster start.
4. Ship the provisioned qcow2 (2.8 GiB, compresses further) as the
   persistent disk; keep seed ISO only for first-boot identity.
