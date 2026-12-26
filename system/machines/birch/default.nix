# birch: the tailnet's exit node, and nothing else.
#
# Same hardware as maple, but no containers, no app services and no desktop. It is kept
# separate from the app hosts on purpose: other devices send their internet traffic through
# this box, so it should not also run internet-facing or third-party code. See README.md in
# this directory for the install steps and the Tailscale admin-console changes.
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
  ];

  config = {
    # A one-time, pre-approved Tailscale auth key, used on first boot only.
    sops.secrets.oneTimeTailscaleAuthKey = {
      sopsFile = ./secrets.yaml;
    };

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
