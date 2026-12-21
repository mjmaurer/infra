# What a host has to provide for `ws`, the orchestrator engine: packages, one sudo rule,
# linger, two directories and a notification server.
#
# Nothing of ws itself is here. `ws` is installed with `uv tool install`, and `ws setup`
# installs its root-owned grants helper, /etc/codex/hooks.json and its user services. Herdr
# (~/.local/bin/herdr), the agent logins and ~/.config/ws/config.toml are not managed here
# either.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.modules.ws;

  # Where `ws setup` puts the grants helper (root-owned). Root runs it through sudo.
  grantsHelper = "/usr/local/libexec/ws-grants-helper";
  # The grants store: only root writes it, through the helper.
  grantsDir = "/var/lib/ws-grants";
in
{
  options.modules.ws = {
    enable = lib.mkEnableOption "the host setup for the ws orchestrator engine";

    user = lib.mkOption {
      type = lib.types.str;
      example = "mjmaurer";
      description = "The user `ws` runs as (the daemon, Herdr and every session).";
    };

    python = lib.mkOption {
      type = lib.types.package;
      default = pkgs.python3;
      defaultText = lib.literalExpression "pkgs.python3";
      description = ''
        Python 3.11 or later, on the system path. `uv tool install` builds `ws` on it (a
        Python downloaded by uv does not run on NixOS), and the grants helper runs on it as
        root, as /run/current-system/sw/bin/python3.
      '';
    };

    agentPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ pkgs.nodejs ];
      defaultText = lib.literalExpression "[ pkgs.nodejs ]";
      example = lib.literalExpression "[ llm-agents.claude-code pkgs-latest.codex pkgs.nodejs ]";
      description = ''
        Programs a session needs, installed system-wide. A ws sandbox sees /nix/store and
        /run/current-system but not /nix/var, so a Home Manager profile that is reached
        through /nix/var/nix/profiles is empty inside it.
      '';
    };

    backupDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/ws-backup";
      description = ''
        Where the nightly `ws backup` writes: owned by the user and closed to everyone else.
        Outside the home directory, because a ws sandbox can read the home directory.
      '';
    };

    ntfy = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Self-host an ntfy server for phone notifications, reachable over Tailscale only.";
      };
      port = lib.mkOption {
        type = lib.types.port;
        default = 8080;
        description = "The port ntfy listens on. It is not opened in the firewall.";
      };
      baseUrl = lib.mkOption {
        type = lib.types.str;
        default = "http://${config.networking.hostName}:${toString cfg.ntfy.port}";
        defaultText = lib.literalExpression ''"http://''${config.networking.hostName}:''${toString port}"'';
        description = "The address the phone and `ws` use (the MagicDNS name of this machine).";
      };
      allowFrom = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "localhost"
          config.modules.networking.tailscaleIPRange
          "fd7a:115c:a1e0::/48"
        ];
        description = ''
          Addresses the ntfy service may talk to, enforced by systemd (IPAddressAllow) whatever
          the firewall says. The default is this machine and the Tailscale ranges. An empty
          list turns the restriction off, which ntfy needs if it must reach the internet
          (for example `upstream-base-url` for instant delivery on iOS).
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        assertions = [
          {
            assertion = lib.versionAtLeast cfg.python.version "3.11";
            message = "modules.ws.python must be Python 3.11 or later.";
          }
          {
            # Older git can be made to fetch lazily during upload-pack.
            assertion = lib.versionAtLeast config.programs.git.package.version "2.45.1";
            message = "ws needs git 2.45.1 or later.";
          }
        ];

        environment.systemPackages = [
          pkgs.bubblewrap
          pkgs.uv
          cfg.python
        ]
        ++ cfg.agentPackages;

        # `uv tool install` must build on the system Python.
        environment.sessionVariables.UV_PYTHON_DOWNLOADS = "never";

        systemd.tmpfiles.rules = [
          "d ${grantsDir} 0755 root root - -"
          "d ${cfg.backupDir} 0700 ${cfg.user} ${config.users.users.${cfg.user}.group} - -"
        ];

        # A password for every grant: no cached credential, no caller-chosen environment. The
        # user is also in wheel, so the rule adds no right; the Defaults line is the point.
        security.sudo.extraConfig = ''
          Defaults!${grantsHelper} timestamp_timeout=0, !setenv, secure_path="${builtins.dirOf grantsHelper}"
          ${cfg.user} ALL=(root) PASSWD: ${grantsHelper} add, ${grantsHelper} revoke g-*
        '';

        # The user's services (the ws daemon, Herdr) start at boot, with nobody logged in.
        users.users.${cfg.user}.linger = true;
      }

      (lib.mkIf cfg.ntfy.enable {
        services.ntfy-sh = {
          enable = true;
          settings = {
            base-url = cfg.ntfy.baseUrl;
            listen-http = ":${toString cfg.ntfy.port}";
          };
        };
        # The port is deliberately not opened in the firewall. The firewall trusts the
        # Tailscale interface, which already means "tailnet and this machine only"; the
        # address filter below holds even where the firewall is off.
        systemd.services.ntfy-sh.serviceConfig = lib.mkIf (cfg.ntfy.allowFrom != [ ]) {
          IPAddressDeny = "any";
          IPAddressAllow = cfg.ntfy.allowFrom;
        };
      })
    ]
  );
}
