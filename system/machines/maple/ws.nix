# One-time host setup for `ws`, the orchestrator engine: see ../../modules/ws for what it
# installs and what stays outside Nix.
{
  config,
  pkgs,
  pkgs-latest,
  llm-agents,
  username,
  ...
}:
{
  imports = [ ../../modules/ws ];

  modules.ws = {
    enable = true;
    user = username;
    # The same packages Home Manager installs for the user, also system-wide: a ws sandbox
    # looks programs up in /run/current-system/sw/bin.
    agentPackages = [
      llm-agents.claude-code
      pkgs-latest.codex
      pkgs.nodejs
    ];
    # Not chosen yet. Until it is set the backup stays on maple and a rebuild warns.
    # backup.target = "willow:backups/ws-maple";
    # backup.sshKeyFile = config.sops.secrets.wsBackupSshKey.path;
  };

  # Codex is off by default (home-manager/common/headless.nix); ws uses it as reviewer.
  home-manager.users.${username}.modules.codex-cli.enable = true;

  # The engine's GitHub token. Uncomment after adding the key with
  # `sops system/machines/maple/secrets.yaml` (a declared secret that is missing from the
  # file fails the build).
  # sops.secrets.wsGithubToken = {
  #   sopsFile = ./secrets.yaml;
  #   owner = username;
  #   mode = "0400";
  # };
}
