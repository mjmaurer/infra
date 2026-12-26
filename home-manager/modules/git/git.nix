{
  lib,
  config,
  pkgs,
  pkgs-latest,
  mylib,
  osConfig ? null,
  ...
}:
let
  cfg = config.modules.git;
  email = "mjmaurer777@gmail.com";

  infraUrl = "https://github.com/mjmaurer/infra";
  # Fetches of the infra repo are rewritten to this URL (see `url.*.insteadOf` below), so the
  # read-only token is only ever offered for fetch / pull / clone. Pushes keep the plain URL
  # and authenticate however they did before.
  infraFetchUrl = "https://x-access-token@github.com/mjmaurer/infra";

  # Hosts that have the shared read-only token (sops secret `infraRepoReadToken`, see
  # system/modules/sops/common-secrets/infra-repo-secrets.nix).
  hasInfraToken = mylib.sops.hasSopsSecret "infraRepoReadToken" osConfig;

  # Git credential helper. The token is read from the sops-managed file at run time and
  # handed to git on stdout: it never enters the Nix store, a command line or a log.
  # A missing or unreadable file makes git give up on this fetch (`quit`) instead of prompting.
  infraCredentialHelper = pkgs.writeShellScript "git-credential-infra-read" ''
    [ "''${1:-}" = get ] || exit 0
    token_file=${
      lib.escapeShellArg (
        if hasInfraToken then mylib.sops.sopsSecretPath "infraRepoReadToken" osConfig else ""
      )
    }
    if [ ! -r "$token_file" ] || [ ! -s "$token_file" ]; then
      echo "infra: read token not available at $token_file (see README, 'Private Repo Access')" >&2
      echo "quit=true"
      exit 0
    fi
    IFS= read -r token < "$token_file" || true
    printf 'username=x-access-token\npassword=%s\n' "$token"
  '';
  # The empty first entry drops the helpers configured for all of github.com (the credential
  # manager), so they are never asked about this read-only URL.
  infraCredential = {
    helper = [
      ""
      "${infraCredentialHelper}"
    ];
  };
in
{
  options.modules.git = {
    enable = lib.mkEnableOption "git";

    signingKey = lib.mkOption {
      type = lib.types.str;
      default = "791D2FBA6E8C2722";
      description = "The ID of the gpg signing key to use.";
    };

    credentialStore = lib.mkOption {
      type = lib.types.str;
      default = if pkgs.stdenv.isLinux then "cache" else "";
      description = "The gcm credential store to use. Leaving unset automatically uses OS-appropriate store (but doesn't support linux).";
    };
  };

  config = lib.mkIf cfg.enable {
    # Another option is https://github.com/hickford/git-credential-oauth
    # Just using latest because build was breaking on Darwin with 25.11 stable
    # https://github.com/NixOS/nixpkgs/issues/479348
    home.packages = [
      pkgs-latest.git-credential-manager

      (pkgs.writeShellScriptBin "sharedClone" ''
        # Run git clone with all arguments
        out="$(${pkgs.git}/bin/git clone --config core.sharedRepository=0770  "$@" 2>&1)"
        status=$?

        # Re-emit output so it behaves like normal git clone
        printf '%s\n' "$out"

        [ "$status" -eq 0 ] || exit "$status"

        # Extract destination directory from:  Cloning into 'DIR'...
        dest="$(printf '%s\n' "$out" | sed -n "s/^Cloning into '\\(.*\\)'\\.\\{3\\}$/\\1/p" | tail -n 1)"

        # Fallback: if output parsing fails (rare), do best-effort from first non-option
        if [ -z "$dest" ]; then
          url=""
          for a in "$@"; do
            case "$a" in
              -*) ;;
              *) url="$a"; break ;;
            esac
          done
          base="$(basename "$url")"
          dest="''${base%.git}"
        fi

        if [ -d "''$dest" ]; then
          echo "Applying group permissions to ''$dest..."
          chmod -R u=rwX,g=rwX,o= "''$dest"
          find "''$dest" -type d -exec chmod g+s {} +
        else
          echo "Directory ''$dest does not exist after clone."
        fi 
      '')
    ];

    modules.commonShell.shellAliases = {
      sclone = "sharedClone";
    };

    programs.git = {
      enable = true;
      package = pkgs.gitFull;
      signing = {
        key = cfg.signingKey;
        signByDefault = cfg.signingKey != "";
      };
      settings = {
        user = {
          name = "Michael Maurer";
          email = email;
        };
        alias = {
          diffall = "git add --intent-to-add . && git --no-pager diff && git reset";
          dap = "git add --intent-to-add . && git diff && git reset";
          da = "diffall";
          pr = "pull --rebase";
          gc = "commit -v";
          gcs = "commit -v --gpg-sign";
          ga = "add --all";
          s = "status";
          dt = "difftool -y";
        };
        init.defaultBranch = "main";
        core.editor = "nvim";
        core.excludesfile = "~/.config/git/ignore";
        credential = {
          helper = "manager";
          guiPrompt = !pkgs.stdenv.isLinux;
          cacheOptions = "--timeout 86400";
          credentialStore = lib.mkIf (cfg.credentialStore != "") cfg.credentialStore;
          "https://github.com".username = "mjmaurer";
        }
        # A credential section with a path only matches that exact path.
        // lib.optionalAttrs hasInfraToken {
          "${infraFetchUrl}.git" = infraCredential;
        };
        # merge.tool = "vscode";
        # mergetool.vscode.cmd = "code --wait --merge $REMOTE $LOCAL $BASE $MERGED";
        diff.tool = "vscode";
        difftool.vscode.cmd = "$VSCODE --wait --diff $LOCAL $REMOTE";
        push.autoSetupRemote = true;
        # insteadOf is a plain prefix match, so only the `.git` spelling is rewritten: without
        # the suffix it would also catch any other repo whose name starts with "infra".
        url = lib.mkIf hasInfraToken {
          "${infraFetchUrl}.git".insteadOf = "${infraUrl}.git";
          # A matching pushInsteadOf stops insteadOf from applying to pushes.
          "${infraUrl}.git".pushInsteadOf = "${infraUrl}.git";
        };
      };
    };

    programs.ssh = {
      # Prefer explicit identity definitions and IdentitiesOnly to avoid fingerprinting:
      # https://github.com/drduh/YubiKey-Guide?tab=readme-ov-file#copy-public-key
      settings = {
        "git-auth" = {
          header = "Host github.com";
          IdentitiesOnly = true;
          IdentityFile = "~/.ssh/id_rsa_yubikey.pub";
          # Might just need this on mac:
          # IgnoreUnknown = "AddKeysToAgent,UseKeychain";
          # AddKeysToAgent = "yes";
          # UseKeychain = "yes";
        };
      };
    };

    home.file.".config/git/ignore" = {
      text = ''
        .DS_Store
        .direnv/
        .aider*
        .aider.conf.yml
        .aiderignore
        .devdata/
        CLAUDE.md
        .ai/.claude/CLAUDE.md
        .claude
        .codex
        .opencode
        .pi
      '';
    };

    # Never fatal: a failed clone (no network yet, or no access to the private repo) must not
    # stop the rest of the activation. Prompts are off because nobody is there to answer them.
    home.activation.cloneInfra = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
      if [ ! -d "$HOME/infra/.git" ]; then
        echo "Cloning infra..."
        if ! GIT_TERMINAL_PROMPT=0 GCM_INTERACTIVE=never \
          ${pkgs.git}/bin/git clone ${infraUrl}.git "$HOME/infra"; then
          echo "WARNING: could not clone infra to ~/infra. Rebuild again once this machine has" >&2
          echo "network and access to the repo, or clone it by hand (see README, 'Private Repo Access')." >&2
        fi
      fi
    '';
  };
}
