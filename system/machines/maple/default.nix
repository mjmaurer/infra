{
  config,
  lib,
  pkgs,
  pkgs-latest,
  derivationName,
  username,
  ...
}:
{

  imports = [
    ../../modules/hardware/skylake-mini.nix
    ../../modules/graphics/intel.nix
    ../../modules/graphics/skylake.nix

    ./hardware-configuration.nix
    ./disko.nix

    ../../modules/virtualisation.nix
    ./openwebui.nix
    ./bobby.nix
  ];

  config = {

    sops.secrets.oneTimeTailscaleAuthKey = {
      sopsFile = ./secrets.yaml;
    };

    # Nightly pg_dump of every database (see modules/postgresql.nix).
    modules.postgresql.backup.enable = true;

    # Wired interfaces, firmware and the NIC's initrd module come from hardware/skylake-mini.nix.
    modules.networking = {
      wirelessInterfaces = [
        "wl*"
      ];
      tailscaleSubnetRouter = {
        enabled = true;
        subnet = "172.48.0.0/24";
      };
      # The exit node is birch (system/machines/birch). `tailscaleExitNode` stays at its default
      # (false), so rebuilding maple withdraws the exit-node advertisement it used to carry.
    };

    networking = {
      # Unique host ID for ZFS.
      # Can generate with:
      #   echo $(hostname) | sha256sum | awk '{print substr($1,1,8)}'
      hostId = "02eb912a";
    };

    # Misc settings from: https://blog.ktz.me/how-to-enable-intel-quicksync-on-nixos-with-a-supermicro-x13sae-f-and-an-intel-i5-13600k-2/
    # boot.kernel.sysctl."net.ipv4.ip_forward" = 1;
    # boot.kernelParams = [
    #   "i915.fastboot=1"
    #   "i915.enable_guc=3"
    # ];
    # boot.supportedFilesystems = [ "zfs" ];
    # boot.zfs.extraPools = [
    #   "nvme-appdata"
    #   "ssd4tb"
    #   "bigrust18"
    # ];
    # services.zfs.autoScrub.enable = true;
  };
}
