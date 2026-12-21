"""The grants helper: the only writer of the root-owned grants store.

Run through sudo, which asks for the user's password; that prompt is the approval
(design plan: Grants, Michael's authority). ``ws grant`` calls it; nothing else should.

    sudo ws-grants-helper add      # one grant request as JSON on stdin; prints the stored grant
    sudo ws-grants-helper revoke GRANT_ID
    ws-grants-helper list          # reading needs no privilege

This file is installed root-owned (on NixOS: in the Nix store) and is standalone: standard
library only and no ``ws`` imports, so nothing the user's account can write runs as root. It
must be installed behind a wrapper that runs it as ``<absolute python> -I <this file>``; under
sudo it refuses to run any other way. The sudo rule names the wrapper's path with no wildcard
arguments other than the grant id, and sets ``secure_path``.

It trusts nothing in the request. It validates every field, sets the id and the times itself,
and writes one file per grant. A grant is never deleted; revoking stamps ``revoked_at``.

Request fields: ``kind`` ("read", "http" or "tcp"), ``workstream``, ``task``, ``ttl_seconds``,
``reason``, and by kind: ``path`` | ``host`` | ``target_host``, ``target_port``, ``listen_port``.
"""

from __future__ import annotations

import json
import os
import re
import secrets
import sys
import time
from typing import Any

DEFAULT_DIR = "/var/lib/ws-grants"
MAX_TTL = 7 * 24 * 3600
MIN_TTL = 60
KINDS = ("read", "http", "tcp")
RESERVED_PORT = 3128  # the box's proxy listens there (ws.box.sandbox.DEFAULT_PROXY_PORT)

ID_RE = re.compile(r"^g-[0-9]{8}-[0-9a-f]{8}$")
_WORKSTREAM_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,40}$")
_TASK_RE = re.compile(r"^[A-Za-z][A-Za-z0-9_-]{0,31}$")
_LABEL = r"[a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?"
_HOST_RE = re.compile(rf"^(\*\.)?{_LABEL}(\.{_LABEL})*(:[0-9]{{1,5}})?$")
_TARGET_RE = re.compile(rf"^({_LABEL}(\.{_LABEL})*|[0-9a-f:.]+)$")


class GrantError(ValueError):
    pass


def _port(value: Any, name: str, low: int = 1) -> int:
    if isinstance(value, bool) or not isinstance(value, int) or not low <= value < 65536:
        raise GrantError(f"{name} must be a port number from {low} to 65535")
    return value


def _text(req: dict[str, Any], name: str, limit: int = 300) -> str:
    value = req.get(name)
    if not isinstance(value, str) or not value or len(value) > limit:
        raise GrantError(f"{name} is required (text, at most {limit} characters)")
    if any(ord(c) < 32 for c in value):
        raise GrantError(f"{name} must not contain control characters")
    return value


def validate_request(req: Any) -> dict[str, Any]:
    """Check a grant request and return only the known fields."""
    if not isinstance(req, dict):
        raise GrantError("the request must be a JSON object")
    kind = req.get("kind")
    if kind not in KINDS:
        raise GrantError('kind must be "read", "http" or "tcp"')
    workstream = _text(req, "workstream", 41)
    if not _WORKSTREAM_RE.fullmatch(workstream):
        raise GrantError("bad workstream name")
    task = _text(req, "task", 32)
    if not _TASK_RE.fullmatch(task):
        raise GrantError("bad task key")
    ttl = req.get("ttl_seconds")
    if isinstance(ttl, bool) or not isinstance(ttl, int) or not MIN_TTL <= ttl <= MAX_TTL:
        raise GrantError(f"ttl_seconds must be a whole number from {MIN_TTL} to {MAX_TTL}")
    out: dict[str, Any] = {
        "kind": kind,
        "workstream": workstream,
        "task": task,
        "ttl_seconds": ttl,
        "reason": _text(req, "reason"),
    }
    if kind == "read":
        path = _text(req, "path", 1024)
        if not path.startswith("/") or os.path.normpath(path) != path:
            raise GrantError("path must be absolute and normalized (no .., no trailing slash)")
        out["path"] = path
    elif kind == "http":
        host = _text(req, "host", 260).lower()
        if not _HOST_RE.fullmatch(host):
            raise GrantError("host must look like example.com, *.example.com or host:port")
        if ":" in host:
            _port(int(host.rsplit(":", 1)[1]), "the host's port")
        out["host"] = host
    else:
        target = _text(req, "target_host", 255).lower()
        if not _TARGET_RE.fullmatch(target):
            raise GrantError("target_host must be a host name or an IP address")
        out["target_host"] = target
        out["target_port"] = _port(req.get("target_port"), "target_port")
        # The box cannot bind a port below 1024 on its loopback.
        out["listen_port"] = _port(req.get("listen_port", out["target_port"]), "listen_port", 1024)
        if out["listen_port"] == RESERVED_PORT:
            raise GrantError(f"listen_port {RESERVED_PORT} is taken by the box's own proxy")
    return out


def validate_stored(data: Any) -> dict[str, Any]:
    """Check one stored grant file's content. Used by the helper and by the reader."""
    if not isinstance(data, dict) or data.get("v") != 1:
        raise GrantError("unknown grant version")
    if not isinstance(data.get("id"), str) or not ID_RE.fullmatch(data["id"]):
        raise GrantError("bad grant id")
    fields = validate_request({**data, "ttl_seconds": MIN_TTL})
    for name in ("created_at", "expires_at"):
        if isinstance(data.get(name), bool) or not isinstance(data.get(name), (int, float)):
            raise GrantError(f"bad {name}")
    revoked = data.get("revoked_at")
    if revoked is not None and (isinstance(revoked, bool) or not isinstance(revoked, (int, float))):
        raise GrantError("bad revoked_at")
    del fields["ttl_seconds"]
    return {
        "v": 1,
        "id": data["id"],
        **fields,
        "created_at": float(data["created_at"]),
        "expires_at": float(data["expires_at"]),
        "revoked_at": None if revoked is None else float(revoked),
    }


def _write(directory: str, grant: dict[str, Any], *, create: bool) -> None:
    path = os.path.join(directory, grant["id"] + ".json")
    tmp = path + ".tmp"
    flags = os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW
    if create and os.path.lexists(path):
        raise GrantError("grant id collision, try again")
    fd = os.open(tmp, flags, 0o644)
    with os.fdopen(fd, "w") as f:
        json.dump(grant, f, indent=1, sort_keys=True)
        f.write("\n")
        f.flush()
        os.fsync(f.fileno())
    os.chmod(tmp, 0o644)
    os.replace(tmp, path)


def _prepare_dir(directory: str) -> None:
    os.makedirs(directory, mode=0o755, exist_ok=True)
    st = os.lstat(directory)
    if not os.path.isdir(directory) or os.path.islink(directory):
        raise GrantError(f"{directory} is not a directory")
    if st.st_uid != os.geteuid():
        raise GrantError(f"{directory} is not owned by the user running the helper")
    os.chmod(directory, 0o755)


def add(directory: str, request: Any, now: float | None = None) -> dict[str, Any]:
    fields = validate_request(request)
    now = time.time() if now is None else now
    ttl = fields.pop("ttl_seconds")
    grant = {
        "v": 1,
        "id": f"g-{time.strftime('%Y%m%d', time.gmtime(now))}-{secrets.token_hex(4)}",
        **fields,
        "created_at": now,
        "expires_at": now + ttl,
        "revoked_at": None,
    }
    _prepare_dir(directory)
    _write(directory, grant, create=True)
    return grant


def revoke(directory: str, grant_id: str, now: float | None = None) -> dict[str, Any]:
    if not ID_RE.fullmatch(grant_id):
        raise GrantError("bad grant id")
    path = os.path.join(directory, grant_id + ".json")
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    except OSError:
        raise GrantError(f"no such grant: {grant_id}") from None
    with os.fdopen(fd) as f:
        grant = validate_stored(json.load(f))
    if grant["revoked_at"] is None:
        grant["revoked_at"] = time.time() if now is None else now
        _write(directory, grant, create=False)
    return grant


def list_grants(directory: str) -> list[dict[str, Any]]:
    out = []
    try:
        names = sorted(os.listdir(directory))
    except OSError:
        return []
    for name in names:
        if not name.endswith(".json"):
            continue
        try:
            with open(os.path.join(directory, name)) as f:
                out.append(validate_stored(json.load(f)))
        except (OSError, ValueError):
            continue
    return out


def _directory(argv: list[str]) -> tuple[str, list[str]]:
    """``--dir`` is for tests. Under sudo or as root via sudo the store path is fixed."""
    if len(argv) >= 2 and argv[0] == "--dir":
        if os.environ.get("SUDO_UID") is not None:
            raise GrantError("--dir is not allowed under sudo")
        return argv[1], argv[2:]
    return DEFAULT_DIR, argv


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    if os.environ.get("SUDO_UID") is not None and not sys.flags.isolated:
        # A tripwire for a wrong install: without -I, Python as root would load code from
        # the caller's environment and user site directory.
        print(
            "ws grants: refused: the helper must be installed to run as python -I", file=sys.stderr
        )
        return 3
    try:
        directory, args = _directory(args)
        if args == ["add"]:
            raw = sys.stdin.read(64 * 1024)
            try:
                request = json.loads(raw)
            except json.JSONDecodeError:
                raise GrantError("the request is not valid JSON") from None
            result: Any = add(directory, request)
        elif len(args) == 2 and args[0] == "revoke":
            result = revoke(directory, args[1])
        elif args == ["list"]:
            result = list_grants(directory)
        else:
            print("usage: ws-grants-helper add | revoke GRANT_ID | list", file=sys.stderr)
            return 2
    except GrantError as e:
        print(f"ws grants: refused: {e}", file=sys.stderr)
        return 3
    except OSError as e:
        print(f"ws grants: failed: {e}", file=sys.stderr)
        return 1
    json.dump(result, sys.stdout, indent=1, sort_keys=True)
    sys.stdout.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
