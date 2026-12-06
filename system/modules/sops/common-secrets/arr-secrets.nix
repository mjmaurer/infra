# Shared *arr API keys (`radarrApiKey`, `sonarrApiKey`). willow runs Radarr/Sonarr; other hosts'
# apps (e.g. Bobby on maple) call them. Enabled by whatever uses a key. Recipients: `&arr` in
# .sops.yaml.
{
  config,
  lib,
  ...
}:
let
  cfg = config.modules.arr-secrets;
in
{
  options.modules.arr-secrets = {
    enable = lib.mkEnableOption "the shared Radarr/Sonarr API keys (sops secrets `radarrApiKey`, `sonarrApiKey`)";
  };

  config = lib.mkIf cfg.enable {
    sops.secrets = {
      radarrApiKey = {
        sopsFile = ../vault/arr.yaml;
      };
      sonarrApiKey = {
        sopsFile = ../vault/arr.yaml;
      };
    };
  };
}
