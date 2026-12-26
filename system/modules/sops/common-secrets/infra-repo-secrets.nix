# Shared read-only GitHub token for pulling this repo (`infraRepoReadToken`), used by the
# git credential helper in home-manager/modules/git/git.nix. Setup: README, "Private Repo Access".
{
  config,
  username,
  lib,
  mylib,
  ...
}:
let
  cfg = config.modules.infra-repo-secrets;
  hostSopsFile = ../vault/nixos-host.yaml;
  # Off until the key exists in the vault file (key names are plain text).
  keyInVault = lib.hasInfix "\ninfraRepoReadToken:" ("\n" + builtins.readFile hostSopsFile);
in
{
  options.modules.infra-repo-secrets = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = keyInVault && mylib.sysTagsIn [ "linux" ];
      description = "Whether to install the shared read-only token for the infra repo.";
    };
  };

  config = lib.mkIf cfg.enable {
    sops.secrets.infraRepoReadToken = {
      sopsFile = hostSopsFile;
      owner = config.users.users.${username}.name;
      mode = "0400";
    };
  };
}
