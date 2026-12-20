# The smallest profile for a physical NixOS box: users, networking (with Tailscale), SSH,
# sops and the encrypted-root boot flow. Unlike headless.nix it brings no storage, backup,
# database or audio modules; unlike cloud.nix it includes boot.nix (LUKS unlock over SSH in
# initrd), which the VPSs don't use.
{
  username,
  ...
}:
{
  imports = [
    ../modules/nix.nix
    ../modules/basic.nix
    ../modules/users.nix
    ../modules/networking.nix
    ../modules/boot.nix
    ../modules/ssh.nix

    ../modules/sops
  ];

  # No AI tooling (overrides the mkDefault true in home-manager/common/headless.nix).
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
