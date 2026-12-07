# Bobby's voice service (Applio RVC + audio-separator) on ash's GPU.
# Image: ghcr.io/mjmaurer/bobby-rvc, built by https://github.com/mjmaurer/bobby-bot.
# The bots run on maple (system/machines/maple/bobby.nix) and call http://ash:8001 over
# Tailscale. Follows :prod; modules.containerUpdater restarts it when that tag moves.
#
# Pulls with the shared `ghcrToken` (modules.ghcr-secrets, vault/ghcr.yaml): bobby-bot's images
# are private.
#
# Voices: copy trained RVC voices to /var/lib/bobby-rvc/voices/<name>/{*.pth,*.index}.
#
# Backup: while ash is down the bots use the same service on Modal (bobby-bot's
# rvc-service/modal_app.py). bobby-voices-sync copies the voices to its `bobby-voices` volume
# once a day; unchanged files are not uploaded again. It needs a Modal API token in sops
# (./secrets.yaml: `modalTokenId`, `modalTokenSecret`).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  port = 8001;
  stateDir = "/var/lib/bobby-rvc";
in
{
  imports = [ ../../modules/container-updater.nix ];

  systemd.tmpfiles.rules = [
    "d ${stateDir} 0755 root root - -"
    "d ${stateDir}/voices 0755 root root - -"
  ];

  # Docker needs CDI enabled for --device=nvidia.com/gpu=all (see modules/graphics/nvidia.nix).
  virtualisation.docker.daemon.settings.features.cdi = true;

  virtualisation.oci-containers.containers.bobby-rvc = {
    image = "ghcr.io/mjmaurer/bobby-rvc:prod";
    pull = "always";
    login = {
      registry = "ghcr.io";
      username = "mjmaurer";
      passwordFile = config.sops.secrets.ghcrToken.path;
    };
    autoRemoveOnStop = true;
    # Reachable from maple over Tailscale (tailscale0 is a trusted interface).
    ports = [ "${toString port}:${toString port}" ];
    volumes = [ "${stateDir}/voices:/voices:ro" ];
    extraOptions = [
      "--replace"
      "--device=nvidia.com/gpu=all"
    ];
  };

  modules.containerUpdater.containers = [ "bobby-rvc" ];

  sops.secrets = lib.genAttrs [
    "modalTokenId"
    "modalTokenSecret"
  ] (_: { sopsFile = ./secrets.yaml; });

  sops.templates."bobby-voices-sync.env".content = ''
    MODAL_TOKEN_ID=${config.sops.placeholder.modalTokenId}
    MODAL_TOKEN_SECRET=${config.sops.placeholder.modalTokenSecret}
  '';

  systemd.services.bobby-voices-sync = {
    description = "Copy Bobby's voices to the backup voice service on Modal";
    after = [
      "docker.service"
      "network-online.target"
    ];
    requires = [ "docker.service" ];
    wants = [ "network-online.target" ];
    serviceConfig.Type = "oneshot";
    # The Modal CLI runs in a throwaway container. The slash after /voices puts the files at the
    # volume's root instead of in a voices/ folder.
    script = ''
      ${pkgs.docker}/bin/docker run --rm \
        --env-file ${config.sops.templates."bobby-voices-sync.env".path} \
        -v ${stateDir}/voices:/voices:ro \
        python:3.13-slim \
        sh -c 'pip install -q --root-user-action=ignore "modal>=1.7,<2" \
          && modal volume put --force bobby-voices /voices/ /'
    '';
  };

  systemd.timers.bobby-voices-sync = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "daily";
      Persistent = true;
      RandomizedDelaySec = "1h";
    };
  };

  modules.ghcr-secrets.enable = true;
}
