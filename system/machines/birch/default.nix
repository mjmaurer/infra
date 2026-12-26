# birch: the home app server (Bobby, Postgres, Open WebUI), headless and hardened.
#
# Same hardware as maple. Only SSH and the app ports are reachable, and only over Tailscale
# (hardening.nix). It can also act as the tailnet's exit node, which is switched on by hand
# for as long as it is needed. See README.md in this directory.
{
  lib,
  ...
}:
{
  imports = [
    ../../modules/hardware/skylake-mini.nix

    ./hardware-configuration.nix
    ./disko.nix
    ./disko-patches/data1.nix
    ./hardening.nix

    ../../modules/virtualisation.nix
    ../../modules/postgresql.nix
    ./openwebui.nix
    ./bobby.nix
  ];

  config = {
    # A one-time, pre-approved Tailscale auth key, used on first boot only.
    sops.secrets.oneTimeTailscaleAuthKey = {
      sopsFile = ./secrets.yaml;
    };

    # Nightly pg_dump of every database (see modules/postgresql.nix).
    modules.postgresql.backup.enable = true;

    # The root disk is NVMe (maple's is SATA), so initrd needs the driver to find it. Stated
    # here so it does not depend on what hardware-configuration.nix was generated with.
    boot.initrd.availableKernelModules = [ "nvme" ];

    modules.networking = {
      # Wired only (interfaces come from hardware/skylake-mini.nix): no wpa_supplicant.
      wirelessInterfaces = null;
    };

    # IP forwarding on. What birch advertises to the tailnet is set by hand with
    # `tailscale set` (see README.md) and is deliberately not in this repo.
    services.tailscale.useRoutingFeatures = lib.mkForce "server";

    networking = {
      # Unique host ID for ZFS.
      # Can generate with:
      #   echo $(hostname) | sha256sum | awk '{print substr($1,1,8)}'
      hostId = "1ad3f732";
    };
  };
}
