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
    ./hardening.nix
  ];

  config = {
    # PLACEHOLDER: ./secrets.yaml does not exist yet, and birch does not build until it does
    # (see README.md). It holds a one-time, pre-approved auth key tagged `tag:exit-node`.
    sops.secrets.oneTimeTailscaleAuthKey = {
      sopsFile = ./secrets.yaml;
    };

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
