{
  config,
  kanataPkg,
  pkgs,
  lib,
  username,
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
    # Little RAM: build one derivation at a time, on at most two cores.
    max-jobs = 1;
    cores = 2;
  };

  # journald otherwise grows to 10% of the disk (up to 4G).
  services.journald.extraConfig = "SystemMaxUse=300M";

  # Weekly prune (enabled in modules/virtualisation.nix) removes every image no container
  # uses, not just untagged ones: each image update otherwise leaves the old one behind.
  virtualisation.podman.autoPrune.flags = [ "--all" ];

  # No AI tooling on the VPSs (overrides the mkDefault true in home-manager/common/headless.nix).
  # The separate `ai` system user from system/modules/users.nix is intentionally kept.
  home-manager.users.${username}.modules = {
    ai.enable = false;
    claude.enable = false;
    pi.enable = false;
    aichat.enable = false;
    llm.enable = false;
    codex-cli.enable = false;
  };
}
