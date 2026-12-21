# One-time host setup for `ws`, the orchestrator engine.
#
# It sets up what must be root-owned or system-wide and then stays out of the way: `ws` itself
# is installed with `uv tool install` and updated with `ws self update`, and is never managed
# here. Nothing here writes ~/.codex/config.toml or the Claude settings; those stay with Home
# Manager. Herdr (~/.local/bin/herdr), the agent logins and ~/.config/ws/config.toml are not
# managed here either.
#
# Two files next to this one are copies from ws and must be replaced when ws changes them:
#   grants_helper.py   ws: src/ws/box/grants_helper.py (runs as root, so it lives in the store)
#   codex-hooks.json   ws: the output of ws.adapters.agent.codex.system_hooks_json()
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.modules.ws;

  home = config.users.users.${cfg.user}.home;
  bin = "/run/current-system/sw/bin";

  # The grants store: root-owned, written only through the helper. The path is the one built
  # into grants_helper.py (DEFAULT_DIR) and into ws.
  grantsDir = "/var/lib/ws-grants";

  # The grants helper as root runs it: one file in the Nix store whose first line is an
  # absolute python with -I. The kernel then runs `<python> -I <this file> <args>`, with no
  # shell in between, and under sudo the helper refuses to run without -I.
  grantsHelper =
    pkgs.runCommand "ws-grants-helper"
      {
        helper = ./grants_helper.py;
        python = "${cfg.python}/bin/python3";
      }
      ''
        mkdir -p $out/bin
        {
          echo "#!$python -I"
          cat "$helper"
        } > $out/bin/ws-grants-helper
        chmod 0555 $out/bin/ws-grants-helper
        grep -q '^DEFAULT_DIR = "${grantsDir}"$' "$helper"
        # It must at least start, as python -I, and know its commands.
        $out/bin/ws-grants-helper list > /dev/null
      '';

  # Everything `ws`, Herdr and the agents are looked up in. Home Manager packages land in
  # ~/.nix-profile or /etc/profiles/per-user depending on home-manager.useUserPackages.
  path = lib.concatStringsSep ":" [
    "${home}/.local/bin"
    "${home}/.nix-profile/bin"
    "/etc/profiles/per-user/${cfg.user}/bin"
    bin
    "/run/wrappers/bin"
  ];

  # A unit's command behind `env -i`: the process gets this list and nothing else. A systemd
  # user manager can carry variables imported from a login or desktop session, and every
  # Herdr pane inherits the Herdr server's environment, so
  # "clean" has to be enforced here and not assumed. %t is the user's runtime directory.
  cleanEnv =
    extra:
    lib.concatStringsSep " " (
      [ "${pkgs.coreutils}/bin/env -i" ]
      ++ lib.mapAttrsToList (name: value: "${name}=${value}") (
        {
          HOME = home;
          USER = cfg.user;
          LOGNAME = cfg.user;
          PATH = path;
          SHELL = "${bin}/bash";
          LANG = "C.UTF-8";
          XDG_RUNTIME_DIR = "%t";
          SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
          NIX_SSL_CERT_FILE = "/etc/ssl/certs/ca-certificates.crt";
        }
        // extra
      )
    );

  onlyUser = {
    ConditionUser = cfg.user;
  };

  backupScript = pkgs.writeShellScript "ws-backup" ''
    set -eu
    dir=${lib.escapeShellArg cfg.backup.dir}
    ${cfg.daemon.command} backup "$dir"
    ${cfg.daemon.command} backup --verify "$dir"
    ${
      if cfg.backup.target == null then
        ''
          echo "ws-backup: no modules.ws.backup.target is set; the copy stays on this machine" >&2
        ''
      else
        ''
          ${pkgs.rsync}/bin/rsync -a --delete-after \
            -e ${
              lib.escapeShellArg (
                lib.concatStringsSep " " (
                  [
                    "${pkgs.openssh}/bin/ssh"
                    "-p ${toString cfg.backup.sshPort}"
                    "-o BatchMode=yes"
                  ]
                  ++ lib.optionals (cfg.backup.sshKeyFile != null) [
                    "-i ${cfg.backup.sshKeyFile}"
                    "-o IdentitiesOnly=yes"
                  ]
                )
              )
            } \
            "$dir"/ ${lib.escapeShellArg cfg.backup.target}/
        ''
    }
  '';
in
{
  options.modules.ws = {
    enable = lib.mkEnableOption "the one-time host setup for the ws orchestrator engine";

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
        Python 3.11 or later. It runs the grants helper as root, and it is put on the system
        path so `uv tool install` can use it (a Python downloaded by uv does not run on NixOS).
      '';
    };

    agentPackages = lib.mkOption {
      type = lib.types.listOf lib.types.package;
      default = [ pkgs.nodejs ];
      defaultText = lib.literalExpression "[ pkgs.nodejs ]";
      example = lib.literalExpression "[ llm-agents.claude-code pkgs-latest.codex pkgs.nodejs ]";
      description = ''
        Programs a session needs, installed system-wide so that they are in
        /run/current-system/sw/bin. A box looks programs up in ~/.local/bin, ~/.nix-profile/bin,
        /etc/profiles/per-user/<user>/bin and /run/current-system/sw/bin, and sees /nix/store
        but not /nix/var. A Home Manager profile whose ~/.nix-profile link goes through
        /nix/var/nix/profiles is therefore empty inside a box. Listing `claude` and `codex`
        here makes them findable whatever Home Manager does.
      '';
    };

    uvSystemPython = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Set UV_PYTHON_DOWNLOADS=never for login shells, so `uv tool install` builds the `ws`
        environment on the Python from this module. A Python that uv downloads does not run
        on NixOS, and the box launcher and the in-box init run on that same interpreter.
      '';
    };

    daemon = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "A systemd user service that runs `ws daemon`, with linger for the user.";
      };
      command = lib.mkOption {
        type = lib.types.str;
        default = "${home}/.local/bin/ws";
        defaultText = lib.literalExpression ''"''${home}/.local/bin/ws"'';
        description = "The `ws` that `uv tool install` put in place. Not managed by Nix.";
      };
    };

    herdr = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Run the Herdr server as its own systemd user service with an explicit environment,
          so that it is never started from a login shell. Panes inherit the server's
          environment, and so do sessions that are not boxed.
        '';
      };
      command = lib.mkOption {
        type = lib.types.str;
        default = "${home}/.local/bin/herdr";
        defaultText = lib.literalExpression ''"''${home}/.local/bin/herdr"'';
        description = "The herdr binary. Herdr is not installed by this module.";
      };
    };

    extraEnvironment = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        TZ = "America/New_York";
      };
      description = ''
        More variables for the daemon and the Herdr server. Never put a secret here: Herdr
        hands its environment to every pane. Values may not contain spaces.
      '';
    };

    codexHooks.enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Install /etc/codex/hooks.json, the system hook file Codex trusts without a per-hash
        approval. Its hooks do nothing in a Codex session that `ws` did not start.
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
          "100.64.0.0/10"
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

    backup = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          A nightly user timer that runs `ws backup <dir>`, checks the copy with
          `ws backup --verify <dir>`, and then copies the directory to `target`.
        '';
      };
      dir = lib.mkOption {
        type = lib.types.str;
        default = "/var/lib/ws-backup";
        description = ''
          Where `ws backup` writes on this machine. The module creates it, owned by the user
          and closed to everyone else. Keep it outside the home directory: a box can read the
          home directory, and this directory holds a copy of the database and every document.
        '';
      };
      target = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "willow:backups/ws-maple";
        description = ''
          An rsync-over-ssh destination on one other fleet machine. Not chosen yet. While it
          is null the backup stays on this machine, which does not help if this machine is
          lost; the module warns about it.
        '';
      };
      sshPort = lib.mkOption {
        type = lib.types.port;
        default = 22;
        description = "The ssh port of the target machine.";
      };
      sshKeyFile = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        example = "/run/secrets/wsBackupSshKey";
        description = ''
          A private key the timer can use without a person present (a hardware key cannot be
          used by a timer). It must be readable by the user and allowed on the target.
        '';
      };
      onCalendar = lib.mkOption {
        type = lib.types.str;
        default = "*-*-* 03:30:00";
        description = "systemd OnCalendar expression for the backup.";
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
            assertion = lib.versionAtLeast pkgs.git.version "2.45.1";
            message = "ws needs git 2.45.1 or later; this nixpkgs has ${pkgs.git.version}.";
          }
          {
            assertion = lib.all (v: !(lib.hasInfix " " v)) (lib.attrValues cfg.extraEnvironment);
            message = "modules.ws.extraEnvironment values may not contain spaces.";
          }
        ];

        environment.systemPackages = [
          pkgs.bubblewrap
          pkgs.uv
          cfg.python
          grantsHelper
        ]
        ++ cfg.agentPackages
        ++ lib.optional (!config.programs.git.enable) pkgs.git;

        # The grants store. Only root writes it, through the helper; the daemon reads it.
        systemd.tmpfiles.rules = [ "d ${grantsDir} 0755 root root - -" ];

        # Password every time, no cached credential, no caller-chosen environment.
        # The user is also in wheel, so the rule adds no right; the Defaults line is the point.
        security.sudo.extraConfig = ''
          Defaults!${bin}/ws-grants-helper timestamp_timeout=0, !setenv, secure_path="${bin}"
          ${cfg.user} ALL=(root) PASSWD: ${bin}/ws-grants-helper add, ${bin}/ws-grants-helper revoke g-*
        '';

        environment.sessionVariables = lib.optionalAttrs cfg.uvSystemPython {
          UV_PYTHON_DOWNLOADS = "never";
        };
      }

      (lib.mkIf cfg.codexHooks.enable {
        environment.etc."codex/hooks.json" = {
          source = ./codex-hooks.json;
          # A real root-owned file and not a link into the Nix store: that is the form Codex
          # was seen to accept.
          mode = "0444";
        };
      })

      (lib.mkIf cfg.herdr.enable {
        systemd.user.services.herdr = {
          description = "Herdr server (clean environment, for ws sessions)";
          wantedBy = [ "default.target" ];
          unitConfig = onlyUser // {
            ConditionPathExists = cfg.herdr.command;
          };
          serviceConfig = {
            ExecStart = "${cleanEnv cfg.extraEnvironment} ${cfg.herdr.command} server";
            ExecStop = "${cleanEnv { }} ${cfg.herdr.command} server stop";
            Restart = "on-failure";
            RestartSec = 5;
          };
        };
      })

      (lib.mkIf cfg.daemon.enable {
        # The user's services start at boot, with nobody logged in.
        users.users.${cfg.user}.linger = true;

        systemd.user.services.ws-daemon = {
          description = "ws orchestrator engine";
          wantedBy = [ "default.target" ];
          after = lib.optional cfg.herdr.enable "herdr.service";
          wants = lib.optional cfg.herdr.enable "herdr.service";
          unitConfig = onlyUser // {
            # Not installed yet: the unit is skipped, not failed. Start it after `uv tool install`.
            ConditionPathExists = cfg.daemon.command;
          };
          serviceConfig = {
            ExecStart = "${cleanEnv cfg.extraEnvironment} ${cfg.daemon.command} daemon";
            Restart = "on-failure";
            RestartSec = 5;
          };
        };
      })

      (lib.mkIf cfg.backup.enable {
        warnings = lib.optional (cfg.backup.target == null) ''
          modules.ws.backup.target is not set: the nightly ws backup stays on this machine.
        '';

        systemd.tmpfiles.rules = [
          "d ${cfg.backup.dir} 0700 ${cfg.user} ${config.users.users.${cfg.user}.group} - -"
        ];

        systemd.user.services.ws-backup = {
          description = "Back up the ws database and documents";
          unitConfig = onlyUser // {
            ConditionPathExists = cfg.daemon.command;
          };
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${cleanEnv { }} ${backupScript}";
          };
        };
        systemd.user.timers.ws-backup = {
          description = "Nightly ws backup";
          wantedBy = [ "timers.target" ];
          unitConfig = onlyUser;
          timerConfig = {
            OnCalendar = cfg.backup.onCalendar;
            Persistent = true;
          };
        };
      })

      (lib.mkIf cfg.ntfy.enable {
        services.ntfy-sh = {
          enable = true;
          settings = {
            base-url = cfg.ntfy.baseUrl;
            listen-http = ":${toString cfg.ntfy.port}";
          };
        };
        # The port is deliberately not opened in the firewall. On a host whose firewall trusts
        # the Tailscale interface that already means "tailnet and this machine only"; the
        # address filter below holds even where the firewall is off.
        systemd.services.ntfy-sh.serviceConfig = lib.mkIf (cfg.ntfy.allowFrom != [ ]) {
          IPAddressDeny = "any";
          IPAddressAllow = cfg.ntfy.allowFrom;
        };
      })
    ]
  );
}
