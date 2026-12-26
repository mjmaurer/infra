# Bobby (Discord bot + bobby.place portal), as two instances using birch's Postgres:
#
#   bobby       real bot    https://bobby.place       ghcr.io/mjmaurer/bobby:prod  port 8000
#   bobby-test  test bot    https://test.bobby.place  ghcr.io/mjmaurer/bobby:dev   port 8002
#
# bobby-bot's CI publishes :dev on every push to dev; its "Promote to prod" workflow retags a
# tested image as :prod. modules.containerUpdater restarts an instance within minutes of its
# tag moving, so the test bot follows every push and the real bot follows promotions.
#
# The GPU voice service runs on ash (system/machines/ash/bobby-rvc.nix); bluejay's Caddy reaches
# these instances over Tailscale. Each instance has its own database on birch's Postgres
# (modules.postgresql.databases), which also handles passwords, access and backups.
#
# Secrets:
#   - Per instance, in Bitwarden (modules.appSecrets; change them there, no rebuild needed).
#     Prefix BOBBY for the real bot, BOBBY_TEST for the test bot:
#       <prefix>__SECRET_KEY              long random string (session signing)
#       <prefix>__POSTGRES_PASSWORD       random, URL-safe (it goes into DATABASE_URL)
#       <prefix>__DISCORD_CLIENT_ID       Discord application (OAuth2) client ID
#       <prefix>__DISCORD_CLIENT_SECRET   Discord application (OAuth2) client secret
#       <prefix>__DISCORD_BOT_TOKEN       Discord bot token
#       <prefix>__DISCORD_GUILD_ID        server whose members may log in
#       <prefix>__RVC_FALLBACK_URL        backup voice service on Modal (bobby-bot's
#                                         rvc-service/modal_app.py), used while ash doesn't
#                                         answer; empty = no backup
#       <prefix>__RVC_FALLBACK_KEY        Modal proxy auth token for it: token ID
#       <prefix>__RVC_FALLBACK_SECRET     Modal proxy auth token for it: token secret
#   - Shared, in sops: `radarrApiKey` (modules.arr-secrets) and `ghcrToken`
#     (modules.ghcr-secrets; bobby-bot's images are private).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  domain = "bobby.place";
  stateDir = "/var/lib/bobby";
  registry = "ghcr.io/mjmaurer";
  pgPort = config.modules.postgresql.port;

  instances = {
    bobby = {
      imageTag = "prod";
      publicUrl = "https://${domain}";
      port = 8000;
      database = "bobby";
      secretPrefix = "BOBBY";
      commandPrefix = "";
      sessionCookie = "bobby_session";
    };
    bobby-test = {
      imageTag = "dev";
      publicUrl = "https://test.${domain}";
      port = 8002;
      database = "bobby_test";
      secretPrefix = "BOBBY_TEST";
      commandPrefix = "test-";
      sessionCookie = "bobby_test_session";
    };
  };

  appSecrets = config.modules.appSecrets.apps;

  mkInstance = name: inst: {
    image = "${registry}/bobby:${inst.imageTag}";
    pull = "always";
    login = {
      registry = "ghcr.io";
      username = "mjmaurer";
      passwordFile = config.sops.secrets.ghcrToken.path;
    };
    autoRemoveOnStop = true;
    # Host networking: reaches Postgres on 127.0.0.1 and listens on inst.port, which bluejay
    # reaches over Tailscale (opened on tailscale0 below; nothing is open on the LAN).
    extraOptions = [
      "--replace"
      "--network=host"
    ];
    volumes = [
      "${stateDir}/${name}/uploads:/app/uploads"
      # Use the host's resolver (systemd-resolved's stub, reachable through host networking).
      # Podman otherwise swaps in resolved's upstream servers, which don't know Tailscale names,
      # and RVC_URL / RADARR_URL below fail with "Name or service not known".
      "/etc/resolv.conf:/etc/resolv.conf:ro"
    ];
    environmentFiles = [
      appSecrets.${name}.templates.env.path
      config.sops.templates."bobby-shared.env".path
    ];
    environment = {
      ENV_NAME = "production";
      HOST = domain;
      PUBLIC_URL = inst.publicUrl;
      BOBBY_PORT = toString inst.port;
      BOT_COMMAND_PREFIX = inst.commandPrefix;
      SESSION_COOKIE_NAME = inst.sessionCookie;
      RVC_URL = "http://ash:8001";
      RADARR_URL = "http://willow:7878";
    };
  };

  mkAppSecrets =
    name: inst:
    let
      key = var: "{{${inst.secretPrefix}__${var}}}";
    in
    {
      templates = {
        env.content = ''
          SECRET_KEY=${key "SECRET_KEY"}
          DATABASE_URL=postgresql+asyncpg://${inst.database}:${key "POSTGRES_PASSWORD"}@127.0.0.1:${toString pgPort}/${inst.database}
          DISCORD_CLIENT_ID=${key "DISCORD_CLIENT_ID"}
          DISCORD_CLIENT_SECRET=${key "DISCORD_CLIENT_SECRET"}
          DISCORD_BOT_TOKEN=${key "DISCORD_BOT_TOKEN"}
          DISCORD_GUILD_ID=${key "DISCORD_GUILD_ID"}
          RVC_FALLBACK_URL=${key "RVC_FALLBACK_URL"}
          RVC_FALLBACK_KEY=${key "RVC_FALLBACK_KEY"}
          RVC_FALLBACK_SECRET=${key "RVC_FALLBACK_SECRET"}
        '';
        # Read by postgresql-databases.service, which runs as postgres.
        pgPassword = {
          content = key "POSTGRES_PASSWORD";
          owner = "postgres";
          group = "postgres";
        };
      };
      # On a change, Postgres gets the new password first, then the bot restarts.
      units = [
        "postgresql-databases.service"
        "podman-${name}.service"
      ];
    };

in
{
  imports = [
    ../../modules/container-updater.nix
    ../../modules/app-secrets
  ];

  # The only way in is over Tailscale (see hardening.nix, which enforces this list).
  networking.firewall.interfaces.${config.services.tailscale.interfaceName}.allowedTCPPorts =
    lib.mapAttrsToList (_: inst: inst.port)
      instances;

  modules.ghcr-secrets.enable = true;
  modules.arr-secrets.enable = true;

  modules.appSecrets.apps = lib.mapAttrs mkAppSecrets instances;

  modules.postgresql.databases = lib.mapAttrs' (
    name: inst:
    lib.nameValuePair inst.database {
      passwordFile = appSecrets.${name}.templates.pgPassword.path;
    }
  ) instances;

  # Start the bots only once their database users have passwords. Wants (not Requires) so that
  # restarting postgresql-databases for one instance's new password doesn't restart the other.
  systemd.services = lib.mapAttrs' (
    name: _:
    lib.nameValuePair "podman-${name}" {
      after = [
        "postgresql-databases.service"
        "tailscaled.service"
      ];
      wants = [ "postgresql-databases.service" ];
      # The container gets the host's resolv.conf as it is at start (see volumes above), so wait
      # until Tailscale has added its search domain, which is what makes `willow` resolve. After
      # a minute, start anyway: only the Radarr and voice commands need it.
      preStart = lib.mkBefore ''
        for _ in $(seq 30); do
          ${pkgs.getent}/bin/getent hosts willow > /dev/null && break
          sleep 2
        done
      '';
    }
  ) instances;

  systemd.tmpfiles.rules = [
    "d ${stateDir} 0755 root root - -"
  ]
  ++ lib.mapAttrsToList (name: _: "d ${stateDir}/${name}/uploads 0755 1000 1000 - -") instances;

  virtualisation.oci-containers.containers = lib.mapAttrs mkInstance instances;

  modules.containerUpdater.containers = lib.attrNames instances;

  sops.templates."bobby-shared.env".content = ''
    RADARR_API_KEY=${config.sops.placeholder.radarrApiKey}
  '';
}
