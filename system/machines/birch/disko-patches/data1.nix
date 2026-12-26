# The second internal disk: a 2TB SATA SSD, LUKS-encrypted, as its own ZFS pool mounted at
# /data. Same layout as willow's disko-patches/nas1.nix, with one disk instead of a mirror.
#
# birch is headless, so nothing here may stop it from booting or from being unlocked over
# SSH when this disk is missing, dead or not formatted yet:
#   - the initrd unlock is `nofail`: it shares the passphrase prompt with the root disk
#     (systemd reuses the passphrase it just cached), but boot does not wait for it;
#   - /etc/crypttab repeats the entry for the booted system, as a second attempt with the
#     still-cached passphrase in case the system left initrd before the unlock finished;
#   - the mount is `nofail`, so a pool that cannot be imported only leaves /data empty.
#
# To add the disk to a birch that is already installed, run ./data1.sh there once.
{ config, ... }:
let
  dataDisk = "/dev/disk/by-id/wwn-0x5001b448b7a3d131";
  luksName = "data-luks";
  dataPool = "zdata";
  dataMnt = "/data";
in
{
  disko.devices = {
    disk.${luksName} = {
      device = dataDisk;
      type = "disk";
      content = {
        type = "gpt";
        partitions.luks = {
          name = luksName;
          label = luksName;
          size = "100%";
          content = {
            type = "luks";
            name = luksName;
            extraFormatArgs = [
              "--pbkdf argon2i"
              "--use-random"
            ];
            extraOpenArgs = [ "--allow-discards" ];
            initrdUnlock = true;
            # Same passphrase as the root disk (see the nixos-anywhere command in the README).
            passwordFile = "/tmp/disk.key";
            # Become boot.initrd.luks.devices.<name>.*
            settings = {
              allowDiscards = true;
              crypttabExtraOpts = [ "nofail" ];
            };
            content = {
              type = "zfs";
              pool = dataPool;
            };
          };
        };
      };
    };

    zpool.${dataPool} = {
      type = "zpool";
      # See disko-common.nix for explanation of root dataset
      rootFsOptions = {
        canmount = "off";
        mountpoint = "none";
        compression = "lz4";
        "com.sun:auto-snapshot" = "false";
      };
      options = {
        ashift = "12";
        autoexpand = "on";
      };

      datasets.data = {
        type = "zfs_fs";
        mountpoint = dataMnt;
        mountOptions = [
          "nofail" # Don't fail boot if the pool is not available
        ];
        options = {
          # Don't use zfs mount, use systemd mount instead
          # (configured above via mountOptions / mountpoint)
          mountpoint = "legacy";
          xattr = "sa";
          atime = "off";
        };
      };
    };
  };

  # Second attempt after initrd (see the header). A password prompt that nobody answers gives
  # up after 90 seconds instead of staying queued.
  environment.etc.crypttab.text = ''
    ${luksName} ${config.boot.initrd.luks.devices.${luksName}.device} - nofail,discard,timeout=90s
  '';
}
