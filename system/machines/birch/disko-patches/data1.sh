#!/usr/bin/env bash
# Imperative equivalent of data1.nix, for a birch that was installed before the data disk
# was added to the config. Run once on birch as root. It ERASES the disk below.
#
# Use the same passphrase as the root disk when asked: the boot-time unlock expects one
# passphrase for both.
set -euo pipefail

DISK=/dev/disk/by-id/wwn-0x5001b448b7a3d131
PART=/dev/disk/by-partlabel/data-luks
NAME=data-luks
POOL=zdata

if zpool list "$POOL" >/dev/null 2>&1 || [ -e "/dev/mapper/$NAME" ]; then
  echo "$POOL or /dev/mapper/$NAME already exists; nothing to do." >&2
  exit 1
fi

lsblk -o NAME,SIZE,MODEL,FSTYPE "$DISK"
read -r -p "Erase everything on $DISK? Type 'erase' to continue: " answer
[ "$answer" = "erase" ] || exit 1

# Leftovers from the previous install (an LVM volume group spanned this disk).
vgchange -an vgubuntu 2>/dev/null || true
wipefs --all --force "$DISK"
sgdisk --zap-all "$DISK"
sgdisk --new=1:0:0 --typecode=1:8300 --change-name=1:"$NAME" "$DISK"
partprobe "$DISK"
udevadm settle
wipefs --all --force "$PART"

cryptsetup luksFormat --type luks2 --pbkdf argon2i --use-random "$PART"
cryptsetup open --allow-discards "$PART" "$NAME"

zpool create \
  -o ashift=12 -o autoexpand=on \
  -O canmount=off -O mountpoint=none -O compression=lz4 -O com.sun:auto-snapshot=false \
  "$POOL" "/dev/mapper/$NAME"
zfs create -o mountpoint=legacy -o xattr=sa -o atime=off "$POOL/data"

echo "Done. Rebuild (nrb) or reboot to mount it at /data."
