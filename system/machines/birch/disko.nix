{
  ...
}:
{
  imports = [
    ../../modules/disko-common.nix
  ];

  config = {
    # PLACEHOLDER: replace before installing. On birch (booted from the live ISO) run
    #   ls -l /dev/disk/by-id/
    # and use the `wwn-0x...` (or `nvme-eui....`) entry of the whole disk, not a `-partN` one.
    # Disko wipes whatever this points at, so the fake ID is deliberate: the install fails
    # instead of formatting the wrong disk.
    modules.disko-common.mainDiskId = "/dev/disk/by-id/REPLACE-ME-birch-main-disk";
  };
}
