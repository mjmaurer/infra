{
  config,
  lib,
  pkgs,
  pkgs-latest,
  derivationName,
  username,
  ...
}:
{

  imports = [ ];

  config = {
    modules.users.uid = 501;

    # Modal CLI: deploys Bobby's backup voice service (bobby-bot's rvc-service/modal_app.py).
    environment.systemPackages = [
      (pkgs-latest.python3Packages.toPythonApplication pkgs-latest.python3Packages.modal)
    ];

    # Extra home modules to load.
    home-manager.users.${username} = {
      modules.vscode.enableAiExtensions = false;
      imports = [
      ];
    };
  };
}
