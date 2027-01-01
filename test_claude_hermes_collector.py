#!/usr/bin/env python3
"""Claude (Hermes) collector: a second Claude subscription's limits.

Expected behaviour (agreed before implementation):
  - shows the first Hermes-only Claude login, never Claude Code's own login
  - live limits arrive as 0..1 fractions under the stock collector's labels
  - an expired token is never sent and never refreshed; the last measured
    limits stay visible with their age
  - a refused login, a rate limit or an outage keeps the last limits and says why
  - the token never appears in the record
  - a redirect is refused before the token can follow it
"""

import http.server
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import threading
import unittest

ROOT = Path(__file__).resolve().parent
MODULE_PATH = ROOT / "claude-hermes-collector.py"
SECRET = "sk-ant-oat01-test-secret-token"
NOW_MS = 1_800_000_000_000


def load():
    spec = importlib.util.spec_from_file_location("claude_hermes_collector", MODULE_PATH)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def pool(*entries):
    return {"credential_pool": {"anthropic": list(entries)}}


def entry(label, source, priority, token=SECRET, expires=NOW_MS + 3_600_000):
    return {"label": label, "source": source, "auth_type": "oauth", "priority": priority,
            "access_token": token, "refresh_token": "refresh-" + label, "expires_at_ms": expires}


LIVE_PAYLOAD = {
    "five_hour": {"utilization": 42.0, "resets_at": "2026-12-01T13:00:00.265754+00:00"},
    "seven_day": {"utilization": 7, "resets_at": "2026-12-05T14:00:00+00:00"},
    "seven_day_opus": None,
}


class FakeFetch:
    def __init__(self, answer=(LIVE_PAYLOAD, "")):
        self.answer = answer
        self.tokens = []

    def __call__(self, token):
        self.tokens.append(token)
        return self.answer


class TestLoginSelection(unittest.TestCase):
    def setUp(self):
        self.c = load()

    def test_claude_code_login_is_skipped_and_priority_order_kept(self):
        logins = self.c.hermes_logins(pool(
            entry("claude_code", "claude_code", 0, token="cc-token"),
            entry("second", "manual:hermes_pkce", 2, token="second-token"),
            entry("claude-b", "manual:hermes_pkce", 1, token="b-token"),
        ))
        self.assertEqual([login["label"] for login in logins], ["claude-b", "second"])
        self.assertNotIn("cc-token", [login["token"] for login in logins])

    def test_entries_without_a_stored_token_or_not_oauth_are_ignored(self):
        api_key = entry("key", "env:ANTHROPIC_API_KEY", 0)
        api_key["auth_type"] = "api_key"
        logins = self.c.hermes_logins(pool(
            {"label": "ANTHROPIC_TOKEN", "source": "env:ANTHROPIC_TOKEN", "auth_type": "oauth", "priority": 0},
            api_key,
        ))
        self.assertEqual(logins, [])

    def test_oversized_auth_file_is_not_read(self):
        with tempfile.TemporaryDirectory() as home:
            path = Path(home) / "auth.json"
            with open(path, "w", encoding="utf-8") as handle:
                handle.write(json.dumps(pool(entry("claude-b", "manual:hermes_pkce", 0))))
                handle.write(" " * (self.c.MAX_AUTH_FILE_BYTES + 1))
            old = os.environ.get("HERMES_HOME")
            os.environ["HERMES_HOME"] = home
            try:
                self.assertEqual(self.c.load_logins(), [])
            finally:
                if old is None:
                    os.environ.pop("HERMES_HOME", None)
                else:
                    os.environ["HERMES_HOME"] = old


class TestRecord(unittest.TestCase):
    def setUp(self):
        self.c = load()
        self.login = self.c.hermes_logins(pool(entry("claude-b", "manual:hermes_pkce", 0)))

    def test_live_limits_are_fractions_with_stock_labels(self):
        fetch = FakeFetch()
        record = self.c.build_record(self.login, {}, False, NOW_MS, fetch)
        self.assertEqual(fetch.tokens, [SECRET])
        self.assertTrue(record["ready"])
        self.assertEqual([(l["label"], l["percent"]) for l in record["limits"]],
                         [("Session (5-hour)", 0.42), ("Weekly (7-day)", 0.07)])
        self.assertEqual(record["limits"][0]["resetsAt"], "2026-12-01T13:00:00.265754+00:00")
        self.assertEqual(record["usageStatusText"], "")
        self.assertIn("claude-b", record["tierLabel"])
        self.assertEqual(record["limitsFetchedAtMs"], NOW_MS)

    def test_token_never_reaches_the_record(self):
        for answer in ((LIVE_PAYLOAD, ""), (None, "refused"), (None, "unreachable:URLError")):
            record = self.c.build_record(self.login, {}, True, NOW_MS, FakeFetch(answer))
            text = json.dumps(record)
            self.assertNotIn(SECRET, text)
            self.assertNotIn("refresh-claude-b", text)

    def test_expired_token_is_not_sent_and_last_limits_stay_with_their_age(self):
        expired = self.c.hermes_logins(pool(entry("claude-b", "manual:hermes_pkce", 0, expires=NOW_MS - 1)))
        previous = self.c.build_record(self.login, {}, False, NOW_MS - 7_200_000, FakeFetch())
        fetch = FakeFetch()
        record = self.c.build_record(expired, previous, True, NOW_MS, fetch)
        self.assertEqual(fetch.tokens, [])
        self.assertEqual(record["limits"], previous["limits"])
        self.assertTrue(record["usageStatusText"].startswith("Limits from "))
        self.assertEqual(record["authHelpText"], self.c.EXPIRED_HELP)
        self.assertNotIn("retryAdvised", record)

    def test_refused_login_keeps_old_limits_and_explains(self):
        previous = self.c.build_record(self.login, {}, False, NOW_MS - 600_000, FakeFetch())
        record = self.c.build_record(self.login, previous, True, NOW_MS, FakeFetch((None, "refused")))
        self.assertEqual(record["limits"], previous["limits"])
        self.assertEqual(record["authHelpText"], self.c.REFUSED_HELP)

    def test_outage_advises_a_sooner_retry_but_a_rate_limit_does_not(self):
        outage = self.c.build_record(self.login, {}, True, NOW_MS, FakeFetch((None, "unreachable:URLError")))
        self.assertTrue(outage["retryAdvised"])
        self.assertEqual(outage["limits"], [])
        limited = self.c.build_record(self.login, {}, True, NOW_MS, FakeFetch((None, "rate-limited")))
        self.assertNotIn("retryAdvised", limited)
        self.assertEqual(limited["authHelpText"], self.c.RATE_LIMITED_HELP)

    def test_recent_answer_is_reused_unless_forced(self):
        previous = self.c.build_record(self.login, {}, False, NOW_MS - 10_000, FakeFetch())
        fetch = FakeFetch()
        reused = self.c.build_record(self.login, previous, False, NOW_MS, fetch)
        self.assertEqual(fetch.tokens, [])
        self.assertEqual(reused["limits"], previous["limits"])
        self.c.build_record(self.login, previous, True, NOW_MS, fetch)
        self.assertEqual(fetch.tokens, [SECRET])

    def test_limits_of_a_different_login_are_not_carried_over(self):
        other = self.c.hermes_logins(pool(entry("claude-c", "manual:hermes_pkce", 0)))
        previous = self.c.build_record(other, {}, False, NOW_MS - 10_000, FakeFetch())
        record = self.c.build_record(self.login, previous, False, NOW_MS, FakeFetch((None, "refused")))
        self.assertEqual(record["limits"], [])
        self.assertEqual(record["usageStatusText"], "Limits not checked yet")

    def test_no_hermes_login_needs_no_request(self):
        fetch = FakeFetch()
        record = self.c.build_record([], {}, True, NOW_MS, fetch)
        self.assertEqual(fetch.tokens, [])
        self.assertFalse(record["ready"])
        self.assertEqual(record["usageStatusText"], self.c.NO_LOGIN_STATUS)


class FakeAccounts:
    def __init__(self, by_token):
        self.by_token = by_token
        self.asked = []

    def __call__(self, token):
        self.asked.append(token)
        return self.by_token.get(token, "")


class TestSameAccountAsClaudeCode(unittest.TestCase):
    """A Hermes login of Claude Code's own account must not appear a second time."""

    def setUp(self):
        self.c = load()
        self.logins = self.c.hermes_logins(pool(
            entry("claude-a", "manual:hermes_pkce", 0, token="tok-a"),
            entry("claude-b", "manual:hermes_pkce", 1, token="tok-b"),
        ))

    def test_login_of_claude_codes_account_is_skipped_for_the_other_one(self):
        fetch = FakeFetch()
        record = self.c.build_record(self.logins, {}, False, NOW_MS, fetch, "uuid-a",
                                     FakeAccounts({"tok-a": "uuid-a", "tok-b": "uuid-b"}))
        self.assertEqual(record["accountLabel"], "claude-b")
        self.assertEqual(fetch.tokens, ["tok-b"])
        self.assertNotIn("more not shown", record["tierLabel"])
        self.assertEqual(record["sameAsClaudeCode"], {"claude-a": True, "claude-b": False})
        self.assertNotIn("uuid-", json.dumps(record))

    def test_only_claude_codes_account_says_so_and_sends_no_usage_request(self):
        fetch = FakeFetch()
        record = self.c.build_record(self.logins[:1], {}, False, NOW_MS, fetch, "uuid-a",
                                     FakeAccounts({"tok-a": "uuid-a"}))
        self.assertEqual(fetch.tokens, [])
        self.assertFalse(record["ready"])
        self.assertEqual(record["usageStatusText"], self.c.SAME_ACCOUNT_STATUS)

    def test_failed_account_check_never_hides_a_login(self):
        record = self.c.build_record(self.logins, {}, False, NOW_MS, FakeFetch(), "uuid-a", FakeAccounts({}))
        self.assertEqual(record["accountLabel"], "claude-a")
        self.assertEqual(record.get("accountsCheckedAtMs", 0), 0)

    def test_unknown_claude_code_account_asks_nothing_extra(self):
        accounts = FakeAccounts({"tok-a": "uuid-a"})
        record = self.c.build_record(self.logins, {}, False, NOW_MS, FakeFetch(), "", accounts)
        self.assertEqual(accounts.asked, [])
        self.assertEqual(record["accountLabel"], "claude-a")

    def test_verdicts_are_reused_within_the_hour_then_rechecked(self):
        accounts = FakeAccounts({"tok-a": "uuid-a", "tok-b": "uuid-b"})
        first = self.c.build_record(self.logins, {}, False, NOW_MS - 600_000, FakeFetch(), "uuid-a", accounts)
        accounts.asked.clear()
        again = self.c.build_record(self.logins, first, False, NOW_MS, FakeFetch(), "uuid-a", accounts)
        self.assertEqual(accounts.asked, [])
        self.assertEqual(again["accountLabel"], "claude-b")
        self.c.build_record(self.logins, first, False, NOW_MS + 3_000_000, FakeFetch(), "uuid-a", accounts)
        self.assertEqual(accounts.asked, ["tok-a", "tok-b"])

    def test_claude_code_switching_account_is_noticed_at_once(self):
        accounts = FakeAccounts({"tok-a": "uuid-a", "tok-b": "uuid-b"})
        first = self.c.build_record(self.logins, {}, False, NOW_MS - 120_000, FakeFetch(), "uuid-a", accounts)
        self.assertEqual(first["accountLabel"], "claude-b")
        switched = self.c.build_record(self.logins, first, False, NOW_MS, FakeFetch(), "uuid-b", accounts)
        self.assertEqual(switched["accountLabel"], "claude-a")
        self.assertEqual(switched["sameAsClaudeCode"], {"claude-a": False, "claude-b": True})
        self.assertNotIn("uuid-", json.dumps(switched))

    def test_old_verdicts_are_dropped_when_the_check_fails_after_a_switch(self):
        accounts = FakeAccounts({"tok-a": "uuid-a", "tok-b": "uuid-b"})
        first = self.c.build_record(self.logins, {}, False, NOW_MS - 120_000, FakeFetch(), "uuid-a", accounts)
        switched = self.c.build_record(self.logins, first, False, NOW_MS, FakeFetch(), "uuid-b", FakeAccounts({}))
        self.assertEqual(switched["accountLabel"], "claude-a")
        self.assertNotIn("sameAsClaudeCode", switched)


class _Redirector(http.server.BaseHTTPRequestHandler):
    seen_tokens = []

    def do_GET(self):  # noqa: N802 - http.server API
        if self.path.startswith("/elsewhere"):
            _Redirector.seen_tokens.append(self.headers.get("Authorization"))
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b"{}")
            return
        self.send_response(302)
        self.send_header("Location", f"http://127.0.0.1:{self.server.server_port}/elsewhere")
        self.end_headers()

    def log_message(self, *args):
        pass


class TestFetch(unittest.TestCase):
    def test_redirect_is_refused_before_the_token_follows_it(self):
        c = load()
        server = http.server.HTTPServer(("127.0.0.1", 0), _Redirector)
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            c.API_URL = f"http://127.0.0.1:{server.server_port}/usage"
            payload, reason = c.fetch_usage(SECRET)
        finally:
            server.shutdown()
            server.server_close()
        self.assertIsNone(payload)
        self.assertEqual(reason, "redirect-refused")
        self.assertEqual(_Redirector.seen_tokens, [])


class TestOptIn(unittest.TestCase):
    """Source checks: the collector reads another app's login, so it must not run until enabled."""

    def test_record_is_private_to_the_owner(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = load().atomic_write_record(Path(tmp), {"accountLabel": "work"})
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)

    def test_claude_hermes_is_off_until_explicitly_enabled(self):
        manifest = json.loads((ROOT / "manifest.json").read_text(encoding="utf-8"))
        self.assertIs(manifest["barWidget"]["defaults"]["providers"]["claude-hermes"]["enabled"], False)
        main = (ROOT / "Main.qml").read_text(encoding="utf-8")
        self.assertIn('readonly property var optInProviderIds: ["claude-hermes"]', main)
        self.assertIn("if (root.optInProviderIds.indexOf(String(id)) !== -1) return !!entry && entry.enabled === true", main)
        self.assertIn('if (!providerEnabled("claude-hermes")) return false', main)
        panel = (ROOT / "Panel.qml").read_text(encoding="utf-8")
        self.assertIn("(usage.optInProviderIds || []).indexOf(String(id)) !== -1) return !!entry && entry.enabled === true", panel)


if __name__ == "__main__":
    unittest.main()
