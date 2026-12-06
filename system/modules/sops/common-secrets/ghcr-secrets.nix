# Shared GitHub Container Registry pull token (`ghcrToken`): a classic GitHub token with
# read:packages, for private ghcr.io/mjmaurer images. Enabled by whatever pulls such an image
# (e.g. virtualisation.oci-containers `login.passwordFile`). Recipients: `&ghcr` in .sops.yaml.
{
  config,
  lib,
  ...
}:
let
  cfg = config.modules.ghcr-secrets;
in
{
  options.modules.ghcr-secrets = {
    enable = lib.mkEnableOption "the shared ghcr.io pull token (sops secret `ghcrToken`)";
  };

  config = lib.mkIf cfg.enable {
    sops.secrets.ghcrToken = {
      sopsFile = ../vault/ghcr.yaml;
    };
  };
}
