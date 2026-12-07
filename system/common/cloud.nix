{
  config,
  kanataPkg,
  pkgs,
  lib,
  ...
}:
{
  imports = [
    ../modules/nix.nix
    ../modules/basic.nix
    ../modules/users.nix
    ../modules/networking.nix
    ../modules/ssh.nix

    ../modules/sops
  ];

  # Small disks: keep less history than the 90 days in modules/nix.nix, and collect garbage
  # mid-build when free space drops below 1 GiB (until 5 GiB are free).
  nix.gc.options = "--delete-older-than 14d";
  nix.settings = {
    min-free = 1024 * 1024 * 1024;
    max-free = 5 * 1024 * 1024 * 1024;
  };
}
