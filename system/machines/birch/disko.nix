{
  ...
}:
{
  imports = [
    ../../modules/disko-common.nix
  ];

  config = {
    # The internal NVMe drive. `ls -l /dev/disk/by-id/` lists it; use the whole-disk entry,
    # not a `-partN` one.
    modules.disko-common.mainDiskId = "/dev/disk/by-id/nvme-eui.002538b871b34b69";
  };
}
