# modules.appSecrets: app secrets that agents may manage, fetched at runtime from Bitwarden
# Secrets Manager instead of sops, so changing a value needs no rebuild.
#
# Like sops.templates, but values come from the Bitwarden project `apps`, written as {{KEY}}
# (keys are named APP__VAR, e.g. BOBBY__SECRET_KEY). Per app this creates:
#   app-secrets-<app>.service          renders /run/app-secrets/<app>/<template> before the app's
#                                      units start (and on rebuild)
#   app-secrets-<app>-refresh.timer    re-fetches every refreshInterval; when a rendered file
#                                      changes, restarts the app's units (if running), in order
# If Bitwarden is unreachable at boot, the last fetched values (root-only, in
# /var/lib/app-secrets/<app>) are used. See render.py for details.
#
# Hosts read the project with the read-only `hosts` machine account, whose access token is the
# sops secret `bwsHostsToken` (vault/app-secrets.yaml; add the host to `&app-secrets` in
# .sops.yaml). Truly sensitive secrets stay in sops.
#
# Example:
#   modules.appSecrets.apps.myapp = {
#     templates.env.content = ''
#       API_KEY={{MYAPP__API_KEY}}
#     '';
#     units = [ "podman-myapp.service" ];
#   };
#   virtualisation.oci-containers.containers.myapp.environmentFiles =
#     [ config.modules.appSecrets.apps.myapp.templates.env.path ];
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.modules.appSecrets;
  runDir = "/run/app-secrets";
  renderer = pkgs.callPackage ./package.nix { };

  appConfigFile =
    name: app:
    pkgs.writeText "app-secrets-${name}.json" (
      builtins.toJSON {
        app = name;
        fetchCommand = [
          (lib.getExe pkgs.bws)
          "secret"
          "list"
          cfg.projectId
          "--output"
          "json"
        ];
        outputDir = "${runDir}/${name}";
        cacheDir = "/var/lib/app-secrets/${name}";
        templates = lib.mapAttrs (_: t: {
          inherit (t)
            content
            owner
            group
            mode
            ;
        }) app.templates;
        units = app.units;
        systemctl = "${config.systemd.package}/bin/systemctl";
      }
    );

  mkService = name: app: refresh: {
    description =
      if refresh then
        "Refresh ${name}'s secrets from Bitwarden"
      else
        "Render ${name}'s secrets from Bitwarden";
    wants = [ "network-online.target" ];
    after = [ "network-online.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = lib.concatStringsSep " " (
        [
          renderer.python.interpreter
          "-I"
          "-B"
          "${renderer}/render.py"
          "--config"
          "${appConfigFile name app}"
        ]
        ++ lib.optional refresh "--refresh"
      );
      LoadCredential = "bws-token:${config.sops.secrets.bwsHostsToken.path}";
      StateDirectory = "app-secrets/${name}";
      StateDirectoryMode = "0700";
      UMask = "0077";
      PrivateTmp = true;
      ProtectHome = true;
      NoNewPrivileges = true;
    };
  };

  templateType =
    appName:
    lib.types.submodule (
      { name, ... }:
      {
        options = {
          content = lib.mkOption {
            type = lib.types.str;
            description = "File content; {{KEY}} is replaced by the Bitwarden secret KEY.";
          };
          owner = lib.mkOption {
            type = lib.types.str;
            default = "root";
          };
          group = lib.mkOption {
            type = lib.types.str;
            default = "root";
          };
          mode = lib.mkOption {
            type = lib.types.str;
            default = "0400";
          };
          path = lib.mkOption {
            type = lib.types.str;
            readOnly = true;
            default = "${runDir}/${appName}/${name}";
            description = "Where the rendered file is written.";
          };
        };
      }
    );

  appType = lib.types.submodule (
    { name, ... }:
    {
      options = {
        templates = lib.mkOption {
          type = lib.types.attrsOf (templateType name);
          description = "Files to render, by file name.";
        };
        units = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ ];
          example = [ "podman-myapp.service" ];
          description = ''
            Units that use the rendered files: they start after (and pull in) the render service,
            and are restarted, in this order, when a file changes.
          '';
        };
        service = lib.mkOption {
          type = lib.types.str;
          readOnly = true;
          default = "app-secrets-${name}.service";
          description = "The unit that renders this app's files.";
        };
      };
    }
  );
in
{
  options.modules.appSecrets = {
    projectId = lib.mkOption {
      type = lib.types.str;
      # The Bitwarden Secrets Manager project `apps`. Not a secret.
      default = "6facb6c6-47bf-4529-afe7-b5180130a736";
      description = "ID of the Bitwarden Secrets Manager project to read (`apps`).";
    };
    refreshInterval = lib.mkOption {
      type = lib.types.str;
      default = "5min";
      description = "How often to re-fetch (systemd time span).";
    };
    apps = lib.mkOption {
      type = lib.types.attrsOf appType;
      default = { };
      description = "Apps whose secrets come from Bitwarden, by name.";
    };
  };

  config = lib.mkIf (cfg.apps != { }) {
    assertions = [
      {
        assertion = cfg.projectId != "";
        message = "modules.appSecrets.projectId must be set to the Bitwarden `apps` project ID.";
      }
    ]
    ++ lib.concatLists (
      lib.mapAttrsToList (
        app: a:
        map (file: {
          assertion =
            builtins.match "[A-Za-z0-9._-]+" file != null && builtins.match "[A-Za-z0-9_-]+" app != null;
          message = "modules.appSecrets: app and template names must be plain file names (${app}/${file}).";
        }) (lib.attrNames a.templates)
      ) cfg.apps
    );

    sops.secrets.bwsHostsToken = {
      sopsFile = ../sops/vault/app-secrets.yaml;
    };

    systemd.services = lib.mkMerge (
      lib.mapAttrsToList (name: app: {
        "app-secrets-${name}" = lib.mkMerge [
          (mkService name app false)
          {
            wantedBy = [ "multi-user.target" ] ++ app.units;
            before = app.units;
            serviceConfig = {
              RemainAfterExit = true;
              # Without a cache, startup retries for a few minutes (see render.py).
              TimeoutStartSec = "10min";
            };
          }
        ];
        "app-secrets-${name}-refresh" = lib.mkMerge [
          (mkService name app true)
          {
            # Only refresh while the app's secrets are in place.
            requisite = [ "app-secrets-${name}.service" ];
            after = [ "app-secrets-${name}.service" ];
          }
        ];
      }) cfg.apps
    );

    systemd.timers = lib.mapAttrs' (
      name: _:
      lib.nameValuePair "app-secrets-${name}-refresh" {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = cfg.refreshInterval;
          OnUnitActiveSec = cfg.refreshInterval;
          RandomizedDelaySec = "30s";
        };
      }
    ) cfg.apps;
  };
}
