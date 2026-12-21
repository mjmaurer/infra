# One-time host setup for `ws`, the orchestrator engine (github.com/mjmaurer/workstreams,
# private). The module itself comes from that repository (see `ws` in flake.nix); what it
# installs and why is in its nix/README.md. Summary: bubblewrap, uv and a system Python, the
# root-owned grants helper with its sudo rule (password every time), /etc/codex/hooks.json,
# user services for Herdr, the ws daemon and a nightly backup (with linger), and an ntfy server
# for phone notifications on port 8080 (tailnet only).
#
# Deliberately not in Nix: `ws` itself (`uv tool install`, `ws self update`), Herdr
# (~/.local/bin/herdr), the agent logins, and ~/.config/ws/config.toml.
{
  config,
  pkgs,
  pkgs-latest,
  llm-agents,
  username,
  ...
}:
{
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
    # pg_hba.conf is owned by modules/postgresql.nix, which now uses peer auth itself.
    postgres.peerAuth = false;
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
