# Shared read-only token for pulling this repo once it is private (`infraRepoReadToken`): a
# fine-grained GitHub token with read access to the contents of mjmaurer/infra and nothing
# else. It lives in vault/nixos-host.yaml, which every NixOS host can already decrypt.
#
# Used only by git, through the credential helper in home-manager/modules/git/git.nix, and
# only for fetch / pull / clone of this repo. Nothing at boot, login or rebuild reads it: a
# missing, expired or revoked token makes `git pull` fail and nothing else.
#
# Enabled on its own once the key exists in the vault file, so this module can be deployed
# before the token is created. Setup and rotation: README, "Private Repo Access".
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
  # sops keeps key names in plain text, so this needs no decryption.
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
