"""Tests for render.py. Run: python3 -m unittest -v (from this directory)."""

from __future__ import annotations

import grp
import json
import os
import pwd
import stat
import tempfile
import unittest
from pathlib import Path

import render
from render import AppConfig, AppSecretsError, Secrets, Template

USER = pwd.getpwuid(os.getuid()).pw_name
GROUP = grp.getgrgid(os.getgid()).gr_name


def bws_json(secrets: dict[str, str]) -> str:
    return json.dumps([{"key": k, "value": v, "note": ""} for k, v in secrets.items()])


class Recorder:
    """A restarter that records its calls."""

    def __init__(self) -> None:
        self.calls: list[list[str]] = []

    def __call__(self, units: list[str]) -> None:
        self.calls.append(units)


class Fetcher:
    """Returns `secrets`, or raises for the first `failures` calls (forever if None)."""

    def __init__(self, secrets: Secrets | None = None, failures: int | None = 0) -> None:
        self.secrets = secrets or {}
        self.failures = failures
        self.calls = 0

    def __call__(self) -> Secrets:
        self.calls += 1
        if self.failures is None or self.calls <= self.failures:
            raise AppSecretsError("unreachable")
        return dict(self.secrets)


class RenderTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.config = AppConfig(
            app="demo",
            fetch_command=["false"],
            output_dir=self.root / "run" / "demo",
            cache_dir=self.root / "state" / "demo",
            templates=[
                Template("env", "A={{DEMO__A}}\nB={{DEMO__B}}\n", USER, GROUP, 0o400),
                Template("password", "{{DEMO__A}}", USER, GROUP, 0o440),
            ],
            units=["first.service", "second.service"],
            systemctl="systemctl",
            fetch_attempts=5,
            retry_delay_seconds=0,
            attempts_before_cache=2,
        )
        self.secrets = {"DEMO__A": "alpha", "DEMO__B": "beta", "OTHER__C": "unused"}

    def run_render(self, fetcher: Fetcher, refresh: bool = False) -> tuple[bool, Recorder]:
        restarter = Recorder()
        changed = render.run(self.config, refresh, fetcher, restarter, sleep=lambda _: None)
        return changed, restarter

    def read(self, name: str) -> str:
        return (self.config.output_dir / name).read_text()

    def test_renders_templates_with_modes(self) -> None:
        changed, restarter = self.run_render(Fetcher(self.secrets))
        self.assertTrue(changed)
        self.assertEqual(self.read("env"), "A=alpha\nB=beta\n")
        self.assertEqual(self.read("password"), "alpha")
        mode = stat.S_IMODE((self.config.output_dir / "env").stat().st_mode)
        self.assertEqual(mode, 0o400)
        self.assertEqual(restarter.calls, [["first.service", "second.service"]])

    def test_output_dirs_are_traversable_despite_umask(self) -> None:
        # The unit runs with UMask=0077; other users (e.g. postgres) must still reach their files.
        old = os.umask(0o077)
        try:
            self.run_render(Fetcher(self.secrets))
        finally:
            os.umask(old)
        for directory in (self.config.output_dir, self.config.output_dir.parent):
            self.assertEqual(stat.S_IMODE(directory.stat().st_mode), 0o755)

    def test_unchanged_values_do_not_restart(self) -> None:
        self.run_render(Fetcher(self.secrets))
        changed, restarter = self.run_render(Fetcher(self.secrets), refresh=True)
        self.assertFalse(changed)
        self.assertEqual(restarter.calls, [])

    def test_changed_value_rewrites_and_restarts(self) -> None:
        self.run_render(Fetcher(self.secrets))
        changed, restarter = self.run_render(
            Fetcher({**self.secrets, "DEMO__B": "gamma"}), refresh=True
        )
        self.assertTrue(changed)
        self.assertEqual(self.read("env"), "A=alpha\nB=gamma\n")
        self.assertEqual(len(restarter.calls), 1)

    def test_unrelated_key_change_is_ignored(self) -> None:
        self.run_render(Fetcher(self.secrets))
        changed, _ = self.run_render(Fetcher({**self.secrets, "OTHER__C": "new"}), refresh=True)
        self.assertFalse(changed)

    def test_missing_key_fails_without_writing(self) -> None:
        with self.assertRaisesRegex(AppSecretsError, "DEMO__B"):
            self.run_render(Fetcher({"DEMO__A": "alpha"}))
        self.assertFalse((self.config.output_dir / "env").exists())

    def test_multiline_value_is_rejected(self) -> None:
        with self.assertRaisesRegex(AppSecretsError, "single line"):
            self.run_render(Fetcher({**self.secrets, "DEMO__B": "be\nta"}))

    def test_startup_falls_back_to_cache(self) -> None:
        self.run_render(Fetcher(self.secrets))
        (self.config.output_dir / "env").unlink()  # e.g. /run was cleared by a reboot
        fetcher = Fetcher(failures=None)
        self.run_render(fetcher)
        self.assertEqual(fetcher.calls, self.config.attempts_before_cache)
        self.assertEqual(self.read("env"), "A=alpha\nB=beta\n")

    def test_cache_holds_only_the_apps_keys(self) -> None:
        self.run_render(Fetcher(self.secrets))
        cache = json.loads((self.config.cache_dir / render.CACHE_FILE).read_text())
        self.assertEqual(cache, {"DEMO__A": "alpha", "DEMO__B": "beta"})
        mode = stat.S_IMODE((self.config.cache_dir / render.CACHE_FILE).stat().st_mode)
        self.assertEqual(mode, 0o600)

    def test_startup_retries_until_fetch_succeeds_without_cache(self) -> None:
        fetcher = Fetcher(self.secrets, failures=3)
        self.run_render(fetcher)
        self.assertEqual(fetcher.calls, 4)
        self.assertEqual(self.read("password"), "alpha")

    def test_startup_gives_up_without_cache(self) -> None:
        fetcher = Fetcher(failures=None)
        with self.assertRaisesRegex(AppSecretsError, "after 5 attempt"):
            self.run_render(fetcher)
        self.assertEqual(fetcher.calls, 5)

    def test_refresh_never_uses_cache(self) -> None:
        self.run_render(Fetcher(self.secrets))
        fetcher = Fetcher(failures=None)
        with self.assertRaises(AppSecretsError):
            self.run_render(fetcher, refresh=True)
        self.assertEqual(fetcher.calls, 1)
        self.assertEqual(self.read("env"), "A=alpha\nB=beta\n")

    def test_cache_missing_a_new_key_is_not_used(self) -> None:
        self.run_render(Fetcher(self.secrets))
        self.config = AppConfig(
            **{
                **self.config.__dict__,
                "templates": [Template("env", "{{DEMO__NEW}}", USER, GROUP, 0o400)],
            }
        )
        with self.assertRaises(AppSecretsError):
            self.run_render(Fetcher(failures=None))


class ParseTest(unittest.TestCase):
    def test_parses_bws_output(self) -> None:
        self.assertEqual(render.parse_bws_output(bws_json({"K": "v"})), {"K": "v"})

    def test_duplicate_keys_are_rejected(self) -> None:
        raw = json.dumps([{"key": "K", "value": "1"}, {"key": "K", "value": "2"}])
        with self.assertRaisesRegex(AppSecretsError, "more than once"):
            render.parse_bws_output(raw)

    def test_bad_output_is_rejected_without_echoing_it(self) -> None:
        with self.assertRaises(AppSecretsError) as ctx:
            render.parse_bws_output("not json SECRETVALUE")
        self.assertNotIn("SECRETVALUE", str(ctx.exception))

    def test_required_keys(self) -> None:
        templates = [Template("t", "{{A}} {{B_1}} {{A}} {not}", "u", "g", 0o400)]
        self.assertEqual(render.required_keys(templates), {"A", "B_1"})

    def test_config_from_json(self) -> None:
        config = AppConfig.from_json(
            {
                "app": "demo",
                "fetchCommand": ["bws", "secret", "list", "p"],
                "outputDir": "/run/app-secrets/demo",
                "cacheDir": "/var/lib/app-secrets/demo",
                "templates": {"env": {"content": "x", "owner": "root", "group": "root", "mode": "0400"}},
                "units": ["a.service"],
                "systemctl": "/bin/systemctl",
            }
        )
        self.assertEqual(config.templates[0].mode, 0o400)
        self.assertEqual(config.fetch_attempts, 30)


if __name__ == "__main__":
    unittest.main()
