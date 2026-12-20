# Hardware shared by the Skylake mini PCs (maple, birch): Intel CPU with integrated graphics
# and an Intel e1000e NIC.
#
# Per-host files still carry what differs per box: hardware-configuration.nix and the disk ID
# in disko.nix. QuickSync / VA-API is separate (modules/graphics/intel.nix and skylake.nix),
# so a host that never transcodes can leave it out.
{ lib, pkgs, ... }:
{
  # Firmware is essential for the i915 driver
  hardware.firmware = [ pkgs.linux-firmware ];

  # Intel NIC (retrieve via lspci -k). Needed in initrd for the remote LUKS unlock.
  boot.initrd.availableKernelModules = [ "e1000e" ];

  # TODO: should be exact with these
  modules.networking.wiredInterfaces = lib.mkDefault [
    "en*"
    "eth*"
  ];
}
