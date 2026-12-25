#!/bin/sh
# Prepare the Ubuntu 24.04 ARM64 guest for the Termux-Ubuntu app / UTM.
# Run on Linux or macOS with: curl, qemu-img, xorriso (or mkisofs).
set -eu
cd "$(dirname "$0")"

IMG=noble-server-cloudimg-arm64.img
URL=https://cloud-images.ubuntu.com/noble/current/$IMG

[ -f "$IMG" ] || curl -L -o "$IMG" "$URL"
sha256sum "$IMG" || shasum -a 256 "$IMG"

# Working disk: 16 GB sparse qcow2 (persistent guest filesystem).
[ -f ubuntu-24.04-arm64.qcow2 ] || {
  cp "$IMG" ubuntu-24.04-arm64.qcow2
  qemu-img resize ubuntu-24.04-arm64.qcow2 16G
}

# cloud-init seed ISO (volume label must be "cidata").
xorriso -as mkisofs -output seed.iso -volid cidata -joliet -rock \
  seed/user-data seed/meta-data

echo "VM files ready:"
ls -lh ubuntu-24.04-arm64.qcow2 seed.iso
cat <<'EOF'

UTM VM settings (create a new VM, or bundle as Ubuntu.utm):
  Architecture: ARM64 (aarch64)   System: QEMU virt
  CPU: 2 cores                    RAM: 1536-2048 MB (free signing)
  Boot: UEFI                      Display: none / serial console
  Drive 1: ubuntu-24.04-arm64.qcow2 (virtio)
  Drive 2: seed.iso (CD-ROM, remove after first boot)
  Network: Shared (slirp), port forward host 2222 -> guest 22
  Serial: built-in terminal

First boot needs internet once (cloud-init installs the tool set).
Login: root / ubuntu  or  ahmed / ubuntu  -- change passwords immediately.
After first boot the guest works offline; apt uses its cache for
already-downloaded packages and needs network for new ones.
EOF
