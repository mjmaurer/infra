"""Render an app's secret files from Bitwarden Secrets Manager.

Used by modules.appSecrets (default.nix next to this file), which writes one JSON config per app
and runs this as `app-secrets-<app>.service` (at boot / on rebuild) and
`app-secrets-<app>-refresh.service` (on a timer).

For each app:
  1. Fetch every secret of the project (`bws secret list <project> --output json`).
  2. Keep only the keys the app's templates reference as {{KEY}}; a missing key is an error.
  3. Render each template and atomically write any file whose content, owner or mode changed.
  4. If anything changed, `systemctl try-restart --no-block` the app's units (a no-op for units
     not running yet, e.g. at boot, where they are ordered after this service).

Startup (not refresh) falls back to the values cached from the last successful fetch when
Bitwarden is unreachable, so a host still boots during an outage. Refresh never uses the cache:
on any failure it leaves the current files alone and exits non-zero.

Secret values are never printed.
"""

from __future__ import annotations

import argparse
import grp
import json
import os
import pwd
import re
import subprocess
import sys
import tempfile
import time
from collections.abc import Callable, Iterable, Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import Any

PLACEHOLDER = re.compile(r"\{\{([A-Za-z0-9_]+)\}\}")
CACHE_FILE = "values.json"
TOKEN_CREDENTIAL = "bws-token"

Secrets = dict[str, str]
Fetcher = Callable[[], Secrets]
Restarter = Callable[[list[str]], None]


class AppSecretsError(Exception):
    """A problem that should fail the unit, with a message safe to log (no secret values)."""


@dataclass(frozen=True)
class Template:
    name: str
    content: str
    owner: str
    group: str
    mode: int


@dataclass(frozen=True)
class AppConfig:
    app: str
    fetch_command: list[str]
    output_dir: Path
    cache_dir: Path
    templates: list[Template]
    units: list[str]
    systemctl: str
    fetch_attempts: int
    retry_delay_seconds: float
    attempts_before_cache: int

    @staticmethod
    def from_json(data: dict[str, Any]) -> AppConfig:
        """Parse the config modules.appSecrets writes (see default.nix for the fields)."""
        return AppConfig(
            app=str(data["app"]),
            fetch_command=[str(arg) for arg in data["fetchCommand"]],
            output_dir=Path(data["outputDir"]),
            cache_dir=Path(data["cacheDir"]),
            templates=[
                Template(
                    name=name,
                    content=str(t["content"]),
                    owner=str(t["owner"]),
                    group=str(t["group"]),
                    mode=int(str(t["mode"]), 8),
                )
                for name, t in sorted(data["templates"].items())
            ],
            units=[str(u) for u in data["units"]],
            systemctl=str(data["systemctl"]),
            fetch_attempts=int(data.get("fetchAttempts", 30)),
            retry_delay_seconds=float(data.get("retryDelaySeconds", 10)),
            attempts_before_cache=int(data.get("attemptsBeforeCache", 3)),
        )

    @staticmethod
    def load(path: Path) -> AppConfig:
        return AppConfig.from_json(json.loads(path.read_text()))


def log(message: str) -> None:
    print(message, file=sys.stderr, flush=True)


def required_keys(templates: Iterable[Template]) -> set[str]:
    return {key for t in templates for key in PLACEHOLDER.findall(t.content)}


def parse_bws_output(raw: str) -> Secrets:
    """Map key -> value from `bws secret list --output json`. Duplicate keys are ambiguous."""
    try:
        items = json.loads(raw)
    except json.JSONDecodeError as e:
        raise AppSecretsError(f"bws output is not JSON: {e.msg}") from None
    if not isinstance(items, list):
        raise AppSecretsError("bws output is not a JSON list")
    secrets: Secrets = {}
    duplicates: set[str] = set()
    for item in items:
        key, value = item.get("key"), item.get("value")
        if not isinstance(key, str) or not isinstance(value, str):
            raise AppSecretsError("bws output has an item without a string key and value")
        if key in secrets:
            duplicates.add(key)
        secrets[key] = value
    if duplicates:
        raise AppSecretsError(f"keys defined more than once in the project: {sorted(duplicates)}")
    return secrets


def select(secrets: Mapping[str, str], keys: set[str]) -> Secrets:
    """The values for `keys`; every key must exist and be a single line."""
    missing = sorted(keys - secrets.keys())
    if missing:
        raise AppSecretsError(f"missing from Bitwarden: {missing}")
    multiline = sorted(k for k in keys if "\n" in secrets[k] or "\r" in secrets[k])
    if multiline:
        raise AppSecretsError(f"values must be a single line: {multiline}")
    return {k: secrets[k] for k in keys}


def render(template: Template, values: Mapping[str, str]) -> str:
    return PLACEHOLDER.sub(lambda m: values[m.group(1)], template.content)


def write_atomic(path: Path, content: bytes, uid: int, gid: int, mode: int) -> None:
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.")
    try:
        os.fchmod(fd, mode)
        os.fchown(fd, uid, gid)
        with os.fdopen(fd, "wb") as f:
            f.write(content)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, path)
    except BaseException:
        Path(tmp).unlink(missing_ok=True)
        raise


def write_if_changed(path: Path, content: str, owner: str, group: str, mode: int) -> bool:
    """Write `content` unless the file already has it with this owner and mode."""
    uid, gid = pwd.getpwnam(owner).pw_uid, grp.getgrnam(group).gr_gid
    data = content.encode()
    try:
        st = path.stat()
        if (st.st_uid, st.st_gid, st.st_mode & 0o7777) == (uid, gid, mode) and (
            path.read_bytes() == data
        ):
            return False
    except FileNotFoundError:
        pass
    write_atomic(path, data, uid, gid, mode)
    return True


def load_cache(cache_dir: Path) -> Secrets | None:
    try:
        data = json.loads((cache_dir / CACHE_FILE).read_text())
    except (FileNotFoundError, json.JSONDecodeError):
        return None
    return {str(k): str(v) for k, v in data.items()}


def save_cache(cache_dir: Path, values: Mapping[str, str]) -> None:
    cache_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    data = json.dumps(dict(sorted(values.items())), indent=2).encode()
    write_atomic(cache_dir / CACHE_FILE, data, os.getuid(), os.getgid(), 0o600)


def fetch_with_bws(config: AppConfig, token: str) -> Secrets:
    env = {
        "PATH": os.environ.get("PATH", ""),
        # bws keeps its state (cached login) under $HOME/.config/bws.
        "HOME": str(config.cache_dir),
        "BWS_ACCESS_TOKEN": token,
    }
    try:
        result = subprocess.run(
            config.fetch_command, env=env, capture_output=True, text=True, timeout=120
        )
    except subprocess.TimeoutExpired:
        raise AppSecretsError("bws timed out") from None
    if result.returncode != 0:
        raise AppSecretsError(f"bws exited {result.returncode}: {result.stderr.strip()[:500]}")
    return parse_bws_output(result.stdout)


def systemctl_try_restart(systemctl: str) -> Restarter:
    def restart(units: list[str]) -> None:
        # --no-block: at boot these units wait on us (After=), so waiting on them would deadlock.
        result = subprocess.run([systemctl, "try-restart", "--no-block", *units])
        if result.returncode != 0:
            raise AppSecretsError(f"systemctl try-restart exited {result.returncode}")

    return restart


def obtain_values(
    config: AppConfig,
    keys: set[str],
    fetcher: Fetcher,
    refresh: bool,
    sleep: Callable[[float], None],
) -> Secrets:
    """Fresh values (cached for later), or at startup, cached ones if Bitwarden stays unreachable."""
    attempts = 1 if refresh else max(1, config.fetch_attempts)
    cached = None if refresh else load_cache(config.cache_dir)
    for attempt in range(1, attempts + 1):
        try:
            secrets = fetcher()
        except AppSecretsError as e:
            log(f"{config.app}: fetch attempt {attempt}/{attempts} failed: {e}")
            if cached is not None and attempt >= config.attempts_before_cache:
                if keys <= cached.keys():
                    log(f"{config.app}: WARNING: Bitwarden unreachable, using cached values")
                    return select(cached, keys)
                log(f"{config.app}: cache lacks keys {sorted(keys - cached.keys())}, retrying")
                cached = None
            if attempt < attempts:
                sleep(config.retry_delay_seconds)
            continue
        values = select(secrets, keys)
        save_cache(config.cache_dir, values)
        return values
    raise AppSecretsError(f"could not fetch secrets after {attempts} attempt(s)")


def run(
    config: AppConfig,
    refresh: bool,
    fetcher: Fetcher,
    restarter: Restarter,
    sleep: Callable[[float], None] = time.sleep,
) -> bool:
    """Render the app's files; restart its units if any changed. Returns whether any changed."""
    keys = required_keys(config.templates)
    values = obtain_values(config, keys, fetcher, refresh, sleep)

    # chmod explicitly: mkdir's mode is masked by the unit's UMask=0077, which would leave the
    # directories 0700 root and hide files owned by other users (e.g. postgres) from them.
    for directory in (config.output_dir.parent, config.output_dir):
        directory.mkdir(parents=True, exist_ok=True)
        directory.chmod(0o755)
    changed = [
        t.name
        for t in config.templates
        if write_if_changed(config.output_dir / t.name, render(t, values), t.owner, t.group, t.mode)
    ]
    if changed:
        log(f"{config.app}: updated {changed}")
        if config.units:
            log(f"{config.app}: restarting (if running) {config.units}")
            restarter(config.units)
    else:
        log(f"{config.app}: no changes")
    return bool(changed)


def read_token() -> str:
    credentials = os.environ.get("CREDENTIALS_DIRECTORY")
    if not credentials:
        raise AppSecretsError("no CREDENTIALS_DIRECTORY (run me from the systemd unit)")
    token = (Path(credentials) / TOKEN_CREDENTIAL).read_text().strip()
    if not token:
        raise AppSecretsError("the Bitwarden access token is empty")
    return token


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--config", type=Path, required=True, help="the app's JSON config")
    parser.add_argument(
        "--refresh", action="store_true", help="periodic refresh: no retries, never use the cache"
    )
    args = parser.parse_args(argv)
    config = AppConfig.load(args.config)
    try:
        token = read_token()
        run(
            config,
            refresh=args.refresh,
            fetcher=lambda: fetch_with_bws(config, token),
            restarter=systemctl_try_restart(config.systemctl),
        )
    except AppSecretsError as e:
        log(f"{config.app}: ERROR: {e}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
