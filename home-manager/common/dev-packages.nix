# Development and workstation tools, for every host except the cloud VPSs (see
# ./headless.nix for the packages every host gets).
{
  pkgs,
  pkgs-latest,
  ...
}:
{
  home.packages = with pkgs; [
    # Nix
    pkgs-latest.nil
    nix-prefetch-git
    pkgs-latest.nix-search-cli
    pkgs-latest.nixfmt
    pkgs-latest.cachix
    # nixpkgs-fmt
    # vulnix (was causing buidl issues)

    # Git
    pkgs-latest.gh

    # Other
    pkgs-latest.rclone
    pkgs-latest.devenv
    pkgs-latest.speedtest-cli
    pkgs-latest.awscli2
    postgresql
    glow
    yt-dlp
    gdown
    p7zip
    tldr
  ];
}
