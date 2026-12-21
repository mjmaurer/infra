# Project Specific Instructions 

Follow these rules when modifying code.

## CONVENTIONS

- Use type annotations wherever possible
- Prioritize *clarity, simplicity, maintainability and robustness*.
- Strive to make code easy to test.
- Modules used on both macOS and Linux: branch per platform (e.g. `isDarwin`) instead of replacing one platform's config with a shared one. Only where both are definitely relevant.
- Don't depend on private GitHub repos (flake inputs, fetches): keep what a host needs in this repo.

## DEPENDENCIES

This section documents select project dependencies. Each dependency below lists where you can find relevant documentation / information. When authoring a change that involves a given dependency, you should use the links below to look up additional context if needed.

## Kanata

This is a keystroke remapping tool.

Documentation: https://raw.githubusercontent.com/jtroo/kanata/refs/heads/main/docs/config.adoc

## Disko

This is a Nix module that let's you define your filesystem partitioning / configuration with Nix. This project only runs disko on initial installation, however, any future changes are reflected in Disko. If editing a disko.nix file, you should also generate a patch script that makes the same edits imperatively.

Documentation Index: https://github.com/nix-community/disko/blob/master/docs/INDEX.md
Example Implementations: https://github.com/nix-community/disko/tree/master/example

## APP SECRETS (Bitwarden)

Secrets owned by a single app (e.g. Bobby's session key, Discord credentials and database password) live in Bitwarden Secrets Manager, project `apps`, and reach hosts through `modules.appSecrets` (`system/modules/app-secrets/`). Agents may create, change and rotate them when asked. Hosts re-fetch every ~5 minutes and restart the app's units when a value changes: no rebuild needed.

Everything else stays in sops: host and infrastructure credentials, anything shared between apps (`ghcrToken`, `radarrApiKey`, ...), and keys that can run up a bill. Agents cannot read sops secrets.

- Access: `BWS_ACCESS_TOKEN` (the `agents` machine account, read/write on `apps`) is set in the cloud environment. Install the CLI with `cargo install bws --version 2.0.0 --locked` (the nixpkgs build fetches from GitHub). The project ID is `modules.appSecrets.projectId` in `system/modules/app-secrets/default.nix`.
- Keys are named `APP__VAR`, e.g. `BOBBY__SECRET_KEY`, `BOBBY_TEST__SECRET_KEY`. The keys an app needs are the `{{KEY}}` placeholders in its `modules.appSecrets.apps.<app>.templates` (e.g. `system/machines/maple/bobby.nix`).
- Never print secret values, in commands or output:
  - List keys only: `bws secret list "$PROJECT" --output json | jq -r '.[] | "\(.id) \(.key)"'`
  - Create or change with `--output none`, generating values inline: `bws secret create BOBBY__SECRET_KEY "$(openssl rand -hex 32)" "$PROJECT" --output none`, `bws secret edit <secret-id> --value "$(openssl rand -hex 32)" --output none`
  - Don't use `bws secret get`, `bws run` or other output formats; don't echo or log values.
- Values must be a single line. Passwords that go into a URL (e.g. `*__POSTGRES_PASSWORD` in `DATABASE_URL`) must be URL-safe: use `openssl rand -hex 32`.
- Ordering: create a secret in Bitwarden before deploying a template that uses it, and remove a placeholder from the template (and deploy) before deleting its secret. A missing key makes the host keep the old files and fail the refresh.
- Values the user must supply (e.g. third-party credentials) are entered by them in the Bitwarden web app, never pasted in chat.

## COMMANDS

This section documents a list of commands that you should be prepared to run if necessary. The section is broken down by the programming language, and then the purpose of the command (linting, testing, running)

### Nix

#### Linting

- `nix-instantiate --parse <file_path> > /dev/null`: It should be run following any edits to check validity of a file
- `nix flake check -L`: This command is used to check the validity of a nix flake. It should be run on request to check the validity of a project with a `flake.nix` file.
- `nixfmt <file>`: This command formats a file. It should be run following any edits

### Python

#### Testing

- `python3 -B -m unittest test_render` (from `system/modules/app-secrets/`): tests the app-secrets renderer. They also run when Nix builds it.
