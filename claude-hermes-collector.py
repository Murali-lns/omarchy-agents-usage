#!/usr/bin/env python3
# omarchy:summary=Print the Claude (Hermes) subscription limits record as JSON
# omarchy:args=[--force] [--limits-only]
# omarchy:hidden=true
"""Collect the limits of a Claude subscription that only Hermes is signed in to.

Omarchy's stock ``claude`` collector already shows the account Claude Code is
signed in to. Hermes can hold more Claude logins in its credential pool
(``hermes auth add anthropic --type oauth``); this collector shows the first
of those, so a second subscription's 5-hour and weekly limits are visible too.

Credential boundary:

  * Reads ``~/.hermes/auth.json`` (or ``$HERMES_HOME/auth.json``) read-only and
    takes the pooled ``anthropic`` OAuth entries that Hermes itself stores.
    The ``claude_code`` entry is skipped: that is Claude Code's own login,
    which the stock collector already reports.
  * A Hermes login can still be the same account as Claude Code (signed in
    twice). To avoid showing that account twice, each login's account id is
    asked from ``https://api.anthropic.com/api/oauth/profile`` (at most hourly,
    or as soon as Claude Code changes account) and compared in memory with
    ``oauthAccount.accountUuid`` from Claude Code's ``~/.claude.json``. Only a
    yes/no per pool label is kept, plus a short one-way fingerprint of Claude
    Code's account id, so a change of account is noticed.
  * Sends the access token only as an ``Authorization`` header to the fixed
    ``https://api.anthropic.com/api/oauth/usage`` endpoint, the same one Claude
    Code's ``/usage`` and the stock collector ask.
  * Never refreshes the login. Anthropic refresh tokens are single use, so a
    refresh here would sign Hermes out of that account. An expired access
    token means the record shows the last measured limits, marked as old,
    until Hermes next uses (and so refreshes) the account.
  * Never writes the token, its refresh token or the account id into the
    record, a cache or a log. The record carries only the pool label.
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import sys
import tempfile
import time
import urllib.error
import urllib.request
from typing import Any

AGENT_ID = "claude-hermes"
AGENT_NAME = "Claude (Hermes)"
API_URL = "https://api.anthropic.com/api/oauth/usage"
PROFILE_URL = "https://api.anthropic.com/api/oauth/profile"
POOL_PROVIDER = "anthropic"
CLAUDE_CODE_SOURCE = "claude_code"

NO_LOGIN_STATUS = "No extra Hermes Claude login"
NO_LOGIN_HELP = (
    "Add a second Claude subscription to Hermes with "
    "`hermes auth add anthropic --type oauth` to see its limits here."
)
EXPIRED_HELP = (
    "Hermes's copy of this login has expired, so the limits below are from the "
    "last check. They update after Hermes next uses this account; the panel "
    "never renews the login itself."
)
REFUSED_HELP = (
    "Anthropic refused this Hermes login. Run `hermes auth list anthropic`; "
    "if it shows an error, sign in again with `hermes auth add anthropic --type oauth`."
)
RATE_LIMITED_HELP = "Anthropic is rate limiting usage checks right now; showing the last check."
UNREACHABLE_HELP = "Couldn't reach Anthropic's usage endpoint; showing the last check and retrying shortly."
BAD_ANSWER_HELP = "Anthropic's usage endpoint gave an answer without limits; showing the last check."
SAME_ACCOUNT_STATUS = "Same account as Claude Code"
SAME_ACCOUNT_HELP = (
    "Every Claude login in Hermes is the account Claude Code uses, so its limits "
    "are already on the Claude tab. Add the other subscription with "
    "`hermes auth add anthropic --type oauth` to see it here."
)

_REQUEST_TIMEOUT_S = 10.0
# The usage JSON is a few kilobytes. Bytes past the cap are never buffered.
_MAX_USAGE_BODY_BYTES = 64 * 1024
# auth.json holds every Hermes provider's login; 1 MiB is far above any real one.
MAX_AUTH_FILE_BYTES = 1024 * 1024
MAX_RECORD_BYTES = 256 * 1024
# A just-measured answer is reused instead of asking again: Anthropic rate
# limits this endpoint readily and the panel asks on every open.
_REUSE_SECONDS = 60
# Treat a token this close to expiry as expired, so a request never races it.
_EXPIRY_MARGIN_MS = 60_000
_LABEL_MAX_CHARS = 48
# ~/.claude.json also holds Claude Code's per-project history, so it grows.
MAX_CLAUDE_CONFIG_BYTES = 8 * 1024 * 1024
# Which account a login belongs to rarely changes; ask again at most hourly.
_ACCOUNT_RECHECK_SECONDS = 3600


def usage_dir_path() -> Path:
    xdg_state = os.environ.get("XDG_STATE_HOME")
    base = Path(xdg_state).expanduser() if xdg_state else Path.home() / ".local" / "state"
    return base / "omarchy" / "agents" / "usage"


def hermes_auth_path() -> Path:
    hermes_home = os.environ.get("HERMES_HOME")
    home = Path(hermes_home).expanduser() if hermes_home else Path.home() / ".hermes"
    return home / "auth.json"


def claude_code_config_path() -> Path:
    config_dir = os.environ.get("CLAUDE_CONFIG_DIR")
    return (Path(config_dir).expanduser() if config_dir else Path.home()) / ".claude.json"


def read_text_capped(path: Path, limit: int) -> str:
    """Read at most ``limit`` bytes. Larger files raise ValueError."""
    with open(path, "rb") as handle:
        data = handle.read(limit + 1)
    if len(data) > limit:
        raise ValueError(f"{path.name} is larger than {limit} bytes")
    return data.decode("utf-8")


# ------------------------------------------------------------------ login


def _as_int(value: Any) -> int | None:
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, float) and value == value:
        return int(value)
    return None


def _clean_label(raw: Any) -> str:
    text = "".join(ch for ch in str(raw or "") if ch.isprintable()).strip()
    return text[:_LABEL_MAX_CHARS]


def hermes_logins(auth: Any) -> list[dict[str, Any]]:
    """Hermes-only Claude OAuth logins, in Hermes's own priority order."""
    if not isinstance(auth, dict):
        return []
    pool = auth.get("credential_pool")
    entries = pool.get(POOL_PROVIDER) if isinstance(pool, dict) else None
    if not isinstance(entries, list):
        return []
    logins = []
    for entry in entries:
        if not isinstance(entry, dict) or entry.get("auth_type") != "oauth":
            continue
        if str(entry.get("source") or "") == CLAUDE_CODE_SOURCE:
            continue
        token = entry.get("access_token")
        if not isinstance(token, str) or token.strip() == "":
            continue
        logins.append({
            "token": token.strip(),
            "label": _clean_label(entry.get("label")) or "Hermes login",
            "expiresAtMs": _as_int(entry.get("expires_at_ms")),
            "priority": _as_int(entry.get("priority")) or 0,
        })
    logins.sort(key=lambda login: login["priority"])
    return logins


def load_logins() -> list[dict[str, Any]]:
    try:
        auth = json.loads(read_text_capped(hermes_auth_path(), MAX_AUTH_FILE_BYTES))
    except (OSError, ValueError):
        return []
    return hermes_logins(auth)


def claude_code_account_id() -> str:
    """Claude Code's signed-in account id, or "" when unknown."""
    try:
        config = json.loads(read_text_capped(claude_code_config_path(), MAX_CLAUDE_CONFIG_BYTES))
    except (OSError, ValueError):
        return ""
    account = config.get("oauthAccount") if isinstance(config, dict) else None
    uuid = account.get("accountUuid") if isinstance(account, dict) else None
    return uuid.strip() if isinstance(uuid, str) else ""


def token_expired(login: dict[str, Any], now_ms: int) -> bool:
    expires = login.get("expiresAtMs")
    # Hermes always stores an expiry; a login without one is left alone rather
    # than guessed at, because the endpoint answers 401 if it is stale.
    return expires is not None and expires - _EXPIRY_MARGIN_MS <= now_ms


# ------------------------------------------------------------------ fetch


def _read_bounded_body(response: Any, limit: int = _MAX_USAGE_BODY_BYTES) -> bytes | None:
    """Return the body, or None if it exceeds limit (nothing past it is read)."""
    headers = getattr(response, "headers", None)
    declared = headers.get("Content-Length") if headers is not None else None
    try:
        if declared is not None and int(str(declared).strip()) > limit:
            return None
    except ValueError:
        pass
    body = response.read(limit + 1)
    if len(body) > limit:
        return None
    return body


class _RedirectRefused(urllib.request.HTTPRedirectHandler):
    """Refuse a 30x: the token must never follow a redirect to another host."""

    def http_error_302(self, req, fp, code, msg, headers):
        raise urllib.error.HTTPError(req.full_url, code, "redirect refused", headers, fp)

    http_error_301 = http_error_303 = http_error_307 = http_error_308 = http_error_302


_USAGE_OPENER = urllib.request.build_opener(_RedirectRefused)


def _open_usage(request):
    return _USAGE_OPENER.open(request, timeout=_REQUEST_TIMEOUT_S)


def fetch_usage(token: str) -> tuple[Any | None, str]:
    """One usage round-trip. Returns (payload, failure reason)."""
    request = urllib.request.Request(
        API_URL,
        headers={
            "Authorization": "Bearer " + token,
            "anthropic-beta": "oauth-2025-04-20",
            "Accept": "application/json",
            "User-Agent": "omarchy-agents-usage/1.0",
        },
        method="GET",
    )
    try:
        with _open_usage(request) as response:
            body = _read_bounded_body(response)
    except urllib.error.HTTPError as exc:
        code = exc.code
        if exc.fp is not None:
            exc.close()
        if code in (401, 403):
            return None, "refused"
        if code == 429:
            return None, "rate-limited"
        if 300 <= code < 400:
            return None, "redirect-refused"
        return None, f"http-{code}"
    except Exception as exc:  # noqa: BLE001 - the record reports the failure
        return None, f"unreachable:{type(exc).__name__}"
    if body is None:
        return None, "response-too-large"
    try:
        return json.loads(body), ""
    except ValueError:
        return None, "bad-json"


def fetch_account_id(token: str) -> str:
    """The account id behind a login, or "" if Anthropic did not say."""
    request = urllib.request.Request(
        PROFILE_URL,
        headers={
            "Authorization": "Bearer " + token,
            "anthropic-beta": "oauth-2025-04-20",
            "Accept": "application/json",
            "User-Agent": "omarchy-agents-usage/1.0",
        },
        method="GET",
    )
    try:
        with _open_usage(request) as response:
            body = _read_bounded_body(response)
        payload = json.loads(body) if body is not None else None
    except Exception:  # noqa: BLE001 - unknown means the login stays visible
        return ""
    account = payload.get("account") if isinstance(payload, dict) else None
    uuid = account.get("uuid") if isinstance(account, dict) else None
    return uuid.strip() if isinstance(uuid, str) else ""


def _utilization_fraction(value: Any) -> float | None:
    if isinstance(value, bool) or not isinstance(value, (int, float)) or value != value:
        return None
    # The endpoint answers percentages (Claude Code renders `${utilization}% used`).
    return round(max(0.0, min(100.0, float(value))) / 100.0, 4)


def _reset_iso(value: Any) -> str:
    if not isinstance(value, str) or value.strip() == "":
        return ""
    try:
        parsed = datetime.fromisoformat(value.strip().replace("Z", "+00:00"))
    except ValueError:
        return ""
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed.astimezone(timezone.utc).isoformat()


def parse_limits(payload: Any) -> list[dict[str, Any]]:
    """The account's 5-hour session and all-models week, as the stock collector names them."""
    if not isinstance(payload, dict):
        return []
    limits = []
    for key, label in (("five_hour", "Session (5-hour)"), ("seven_day", "Weekly (7-day)")):
        window = payload.get(key)
        if not isinstance(window, dict):
            continue
        percent = _utilization_fraction(window.get("utilization"))
        if percent is None:
            continue
        entry: dict[str, Any] = {"label": label, "percent": percent}
        reset = _reset_iso(window.get("resets_at"))
        if reset:
            entry["resetsAt"] = reset
        limits.append(entry)
    return limits


# ------------------------------------------------------------------ record


def load_previous(usage_dir: Path) -> dict[str, Any]:
    try:
        record = json.loads(read_text_capped(usage_dir / f"{AGENT_ID}.json", MAX_RECORD_BYTES))
    except (OSError, ValueError):
        return {}
    return record if isinstance(record, dict) else {}


def _previous_limits(previous: dict[str, Any], label: str) -> tuple[list[dict[str, Any]], int]:
    """Last measured limits for this same login, and when they were measured."""
    if previous.get("accountLabel") != label:
        return [], 0
    limits = previous.get("limits")
    measured = _as_int(previous.get("limitsFetchedAtMs")) or 0
    if not isinstance(limits, list):
        return [], 0
    clean = [limit for limit in limits if isinstance(limit, dict) and isinstance(limit.get("label"), str)]
    return clean, measured


def account_fingerprint(account_id: str) -> str:
    """One-way mark of an account id: tells two accounts apart without storing either."""
    return hashlib.sha256(f"{AGENT_ID}:{account_id}".encode()).hexdigest()[:16]


def same_account_verdicts(logins: list[dict[str, Any]], previous: dict[str, Any], claude_code_id: str,
                          now_ms: int, fetch_account=fetch_account_id) -> tuple[dict[str, bool], int]:
    """Per pool label: is this login Claude Code's own account? Plus when that was checked.

    A login whose account could not be checked keeps its earlier verdict, or
    counts as a different account, so a failed check never hides a login.
    Verdicts about an account Claude Code has since left are not reused.
    """
    if not claude_code_id or not logins:
        return {}, 0
    same_subject = previous.get("claudeCodeFingerprint") == account_fingerprint(claude_code_id)
    raw = previous.get("sameAsClaudeCode") if same_subject else None
    earlier = {k: v for k, v in raw.items() if isinstance(k, str) and isinstance(v, bool)} if isinstance(raw, dict) else {}
    checked = _as_int(previous.get("accountsCheckedAtMs")) or 0
    labels = [login["label"] for login in logins]
    if all(label in earlier for label in labels) and now_ms - checked < _ACCOUNT_RECHECK_SECONDS * 1000:
        return {label: earlier[label] for label in labels}, checked
    verdicts: dict[str, bool] = {}
    complete = True
    for login in logins:
        account = "" if token_expired(login, now_ms) else fetch_account(login["token"])
        if account:
            verdicts[login["label"]] = account == claude_code_id
            continue
        complete = False
        if login["label"] in earlier:
            verdicts[login["label"]] = earlier[login["label"]]
    return verdicts, (now_ms if complete else checked)


def _age_text(measured_ms: int, now_ms: int) -> str:
    if measured_ms <= 0:
        return "Limits not checked yet"
    stamp = datetime.fromtimestamp(measured_ms / 1000.0).strftime("%d %b %H:%M")
    return f"Limits from {stamp}"


def build_record(logins: list[dict[str, Any]], previous: dict[str, Any], force: bool,
                 now_ms: int, fetch=fetch_usage, claude_code_id: str = "",
                 fetch_account=fetch_account_id) -> dict[str, Any]:
    record: dict[str, Any] = {
        "schemaVersion": 1,
        "id": AGENT_ID,
        "name": AGENT_NAME,
        "updatedAt": datetime.fromtimestamp(now_ms / 1000.0, tz=timezone.utc).isoformat(),
        "ready": False,
        "hasLocalStats": False,
        "limits": [],
        "tierLabel": "",
        "usageStatusText": NO_LOGIN_STATUS,
        "authHelpText": NO_LOGIN_HELP,
        "accountLabel": "",
        "limitsFetchedAtMs": 0,
    }
    if not logins:
        return record

    verdicts, checked = same_account_verdicts(logins, previous, claude_code_id, now_ms, fetch_account)
    if verdicts:
        record["sameAsClaudeCode"] = verdicts
        record["accountsCheckedAtMs"] = checked
        record["claudeCodeFingerprint"] = account_fingerprint(claude_code_id)
    logins = [login for login in logins if not verdicts.get(login["label"])]
    if not logins:
        record["usageStatusText"] = SAME_ACCOUNT_STATUS
        record["authHelpText"] = SAME_ACCOUNT_HELP
        return record

    login = logins[0]
    label = login["label"]
    extra = len(logins) - 1
    record["accountLabel"] = label
    record["tierLabel"] = f"Hermes login \u00b7 {label}" + (f" (+{extra} more not shown)" if extra > 0 else "")
    record["usageStatusText"] = ""
    record["authHelpText"] = ""

    cached, measured = _previous_limits(previous, label)
    fresh_enough = cached and now_ms - measured < _REUSE_SECONDS * 1000
    reason = ""
    limits: list[dict[str, Any]] = []
    if fresh_enough and not force:
        limits = cached
    elif token_expired(login, now_ms):
        reason = "expired"
    else:
        payload, reason = fetch(login["token"])
        if payload is not None:
            limits = parse_limits(payload)
            reason = "" if limits else "no-limits"
            if limits:
                measured = now_ms

    if limits:
        record["limits"] = limits
        record["limitsFetchedAtMs"] = measured
        record["ready"] = True
        return record

    # No live answer: keep showing the last measurement, labelled with its age.
    record["limits"] = cached
    record["limitsFetchedAtMs"] = measured if cached else 0
    record["ready"] = bool(cached)
    record["usageStatusText"] = _age_text(measured if cached else 0, now_ms)
    if reason == "expired":
        record["authHelpText"] = EXPIRED_HELP
    elif reason == "refused":
        record["authHelpText"] = REFUSED_HELP
    elif reason == "rate-limited":
        record["authHelpText"] = RATE_LIMITED_HELP
    elif reason.startswith("unreachable"):
        record["authHelpText"] = UNREACHABLE_HELP
        record["retryAdvised"] = True
    else:
        record["authHelpText"] = BAD_ANSWER_HELP
    return record


def atomic_write_record(usage_dir: Path, record: dict[str, Any]) -> Path:
    usage_dir.mkdir(parents=True, exist_ok=True)
    target_path = usage_dir / f"{AGENT_ID}.json"
    content = json.dumps(record, separators=(",", ":"), sort_keys=True) + "\n"
    with tempfile.NamedTemporaryFile(
        mode="w",
        encoding="utf-8",
        dir=usage_dir,
        prefix=f".{AGENT_ID}.",
        suffix=".tmp",
        delete=False,
    ) as tmp_file:
        tmp_name = tmp_file.name
        tmp_file.write(content)
        tmp_file.flush()
        os.fsync(tmp_file.fileno())
    os.chmod(tmp_name, 0o600)
    os.replace(tmp_name, target_path)
    return target_path


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Collect Claude (Hermes) subscription limits into an Omarchy agents record")
    parser.add_argument("--force", action="store_true", help="Ask Anthropic even if the last answer is recent")
    parser.add_argument("--limits-only", action="store_true", help="Accepted for parity; this collector only reads limits")
    args = parser.parse_args(argv)

    usage_dir = usage_dir_path()
    record = build_record(load_logins(), load_previous(usage_dir), args.force, int(time.time() * 1000),
                          claude_code_id=claude_code_account_id())
    try:
        atomic_write_record(usage_dir, record)
    except Exception as exc:  # noqa: BLE001 - report and continue to stdout
        print(f"claude-hermes-collector: failed to write record to {usage_dir}: {exc}", file=sys.stderr)

    print(json.dumps(record, separators=(",", ":"), sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
