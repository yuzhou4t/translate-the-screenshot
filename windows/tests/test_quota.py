from pathlib import Path
import tempfile
from types import SimpleNamespace
import threading
import unittest
from unittest.mock import patch

from PySide6.QtTest import QTest
from PySide6.QtWidgets import QApplication

from tts_win.accounts import Accounts, Identity
from tts_win.config import Settings, UserError, Vault
from tts_win.quota import parsed, QuotaStore, fetch, Metric
from tts_win.translation import Cancellation
from tts_win.ui import Jobs
from test_desktop import wait_for
from test_translation import MemoryCrypto


class QuotaTests(unittest.TestCase):
    def test_cursor_percent_pools_priority(self):
        data = {
            "planUsage": {
                "limit": 7000,
                "includedSpend": 7000,
                "autoPercentUsed": 0,
                "apiPercentUsed": 105,
                "totalPercentUsed": 100,
            },
            "spendLimitUsage": {"individualUsed": 40, "individualLimit": 100},
            "billingCycleEnd": "1794450806000",
        }
        items = parsed("cursor", data)
        self.assertEqual([v.percent for v in items], [100, 0, 60])
        self.assertEqual(items[-1].text, "$ 0.60")
        self.assertTrue(items[0].reset)
        official = {
            "individualUsage": {
                "plan": {"autoPercentUsed": 22, "apiPercentUsed": 15},
                "onDemand": {"enabled": False, "limit": 123},
            }
        }
        self.assertEqual([v.percent for v in parsed("cursor", official)], [78, 85])

    def test_malformed_limits_do_not_imply_full_availability(self):
        for name, data in [
            ("cursor", {"planUsage": {"autoPercentUsed": True}}),
            ("grokBot", {"usagePercent": 75, "usesPooledEnterpriseAllowance": True}),
            ("codex", {"rateLimits": {"primary": {"other": 0}}}),
            ("agy", {}),
            ("minimax", {"base_resp": {"status_code": 1004}}),
            ("grok", {}),
        ]:
            with self.subTest(name=name):
                with self.assertRaises(UserError):
                    parsed(name, data)

    def test_cli_quota_variants(self):
        data = {
            "rateLimits": {
                "primary": {"usedPercent": 45, "windowDurationMins": 300},
                "credits": {"balance": "1.25"},
            },
            "rateLimitsByLimitId": {
                "codex": {"primary": {"usedPercent": 44}},
                "spark": {"secondary": {"used_percent": 75, "window_duration_mins": 10080}},
            },
        }
        metrics = parsed("codex", data)
        self.assertEqual([m.percent for m in metrics], [55, 25, None])
        self.assertIn("spark", metrics[1].name)
        agy = {
            "status": "SUCCESS",
            "command": {
                "name": "usage",
                "data": {
                    "groups": [
                        {
                            "name": "Large",
                            "buckets": [
                                {"remainingFraction": 0.8},
                                {"remainingFraction": 1, "disabled": True},
                            ],
                        }
                    ]
                },
            },
        }
        self.assertEqual([m.percent for m in parsed("agy", agy)], [80])
        grok = {
            "config": {
                "creditUsagePercent": 40,
                "currentPeriod": {"type": "WEEK"},
                "productUsage": [{"product": "PRODUCT_BUILD", "usagePercent": 35}],
            }
        }
        self.assertEqual([m.text for m in parsed("grok", grok)], ["60.0% 剩余", "已用 35.0%"])
        self.assertEqual(parsed("grokBot", {"hasNonZeroIncludedLimit": True})[0].percent, 100)

    def test_money_and_minimax(self):
        result = parsed("deepseek", {"balance_infos": [{"currency": "CNY", "total_balance": "0.00"}]})
        self.assertEqual(result[0].text, "0.00 CNY")
        self.assertIsNone(result[0].percent)
        result = parsed(
            "minimax",
            {
                "data": {
                    "model_remains": [
                        {
                            "current_interval_total_count": 40,
                            "current_interval_usage_count": 8,
                            "current_weekly_remaining_percent": 12,
                        }
                    ]
                }
            },
        )
        self.assertEqual([x.percent for x in result], [80, 12])

    def test_refresh_ownership_and_stale_data(self):
        with tempfile.TemporaryDirectory() as d:
            app = QApplication.instance() or QApplication([])
            ctx = SimpleNamespace(jobs=Jobs(size=2), settings=Settings(Path(d)), vault=None)
            ctx.settings.update(monitors=["cursor", "codex"])
            store = QuotaStore(ctx)
            gate = threading.Event()
            first_started = threading.Event()

            def old(*args):
                first_started.set()
                gate.wait(3)
                return [Metric("old", "90%")]

            with patch("tts_win.quota.fetch", side_effect=old):
                store.refresh("cursor")
                self.assertTrue(first_started.wait(2))
            with patch("tts_win.quota.fetch", return_value=[Metric("fresh", "10%")]) as current:
                store.refresh("cursor", interactive=True)
                wait_for(lambda: "cursor" in store.results)
                current.assert_called_once()
            gate.set()
            QTest.qWait(50)
            self.assertEqual(store.results["cursor"][1][0].name, "fresh")
            with patch("tts_win.quota.fetch", side_effect=UserError("offline")):
                store.refresh("cursor")
                wait_for(lambda: "cursor" in store.errors)
            self.assertEqual(store.results["cursor"][1][0].name, "fresh")
            store.invalidate("cursor")
            self.assertNotIn("cursor", store.results)
            self.assertNotIn("codex", store.pending)
            app.processEvents()

    def test_snapshot_last_success_and_stale_refresh(self):
        import datetime as dt

        with tempfile.TemporaryDirectory() as d:
            app = QApplication.instance() or QApplication([])
            folder = Path(d)
            ctx = SimpleNamespace(
                jobs=Jobs(size=2), settings=Settings(folder), vault=Vault(folder, MemoryCrypto)
            )
            ctx.settings.update(monitors=["cursor"])
            store = QuotaStore(ctx)
            with patch("tts_win.quota.fetch", return_value=[Metric("Cursor 模型", "10% 剩余", 10)]):
                store.refresh("cursor")
                wait_for(lambda: "cursor" in store.results)
            when, values = store.results["cursor"]
            resumed = QuotaStore(ctx)
            self.assertEqual(resumed.results["cursor"][1], values)
            self.assertEqual(resumed.summary(), (0, 1, 0))
            with patch.object(resumed, "refresh") as refresh:
                resumed.refresh_stale(when + dt.timedelta(seconds=50))
                refresh.assert_not_called()
                resumed.refresh_stale(when + dt.timedelta(seconds=65))
                refresh.assert_called_once_with("cursor")
            resumed.invalidate("cursor")
            self.assertFalse(QuotaStore(ctx).results)
            ctx.jobs.shutdown()
            app.processEvents()

    def test_no_sensitive_or_raw_snapshot(self):
        with tempfile.TemporaryDirectory() as d:
            app = QApplication.instance() or QApplication([])
            folder = Path(d)
            ctx = SimpleNamespace(
                jobs=Jobs(size=2), settings=Settings(folder), vault=Vault(folder, MemoryCrypto)
            )
            ctx.settings.update(monitors=["codex"])
            store = QuotaStore(ctx)
            with patch("tts_win.quota.fetch", return_value=[Metric("private@example.com", "10% 剩余", 10)]):
                store.refresh("codex")
                wait_for(lambda: "codex" in store.results)
            self.assertFalse(QuotaStore(ctx).results)
            ctx.jobs.shutdown()
            app.processEvents()

    def test_deepseek_separate_monitoring_key(self):
        with tempfile.TemporaryDirectory() as d:
            vault = Vault(Path(d), MemoryCrypto)
            vault.save("deepseek", "test")
            settings = Settings(Path(d))
            with self.assertRaises(UserError):
                fetch("deepseek", settings, vault, Cancellation())
            settings.update(reuseDeepSeek=True)
            with patch(
                "tts_win.network.send",
                return_value={"balance_infos": [{"currency": "CNY", "total_balance": 2}]},
            ) as call:
                fetch("deepseek", settings, vault, Cancellation())
                self.assertEqual(call.call_args.args[0], "https://api.deepseek.com/user/balance")
                self.assertEqual(call.call_args.kwargs["headers"]["Authorization"], "Bearer test")


class AccountTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name)
        self.home = self.base / "cli"
        self.home.mkdir()
        self.current = self.home / "auth.json"
        self.a = Identity("A", "a@example.invalid")
        self.b = Identity("B", "b@example.invalid")
        self.one, self.two = b'{"mock":"A"}', b'{"mock":"B"}'
        self.current.write_bytes(self.one)
        self.manager = Accounts(
            self.base,
            MemoryCrypto,
            self.home,
            lambda p: self.a if (p / "auth.json").read_bytes() == self.one else self.b,
        )
        self.manager.remember()
        self.manager._save(self.b, self.two)

    def test_switch_and_restore(self):
        self.assertEqual(self.manager.switch(self.b.key), self.b)
        self.assertEqual(self.current.read_bytes(), self.two)
        self.assertEqual(self.manager.switch(self.a.key), self.a)
        self.assertEqual(self.current.read_bytes(), self.one)
        self.assertNotIn("mock", self.manager.registry.read_text())

    def test_expired_known_login_can_switch_to_online_target(self):
        def verify(home):
            if (home / "auth.json").read_bytes() == self.one:
                raise UserError("expired")
            return self.b

        self.manager.verify = verify
        self.assertEqual(self.manager.switch(self.b.key), self.b)
        self.assertEqual(self.current.read_bytes(), self.two)

    def test_unknown_unverifiable_current_login_is_never_overwritten(self):
        unknown = b'{"mock":"C"}'
        self.current.write_bytes(unknown)

        def verify(home):
            if home == self.home:
                raise UserError("expired")
            return self.b

        self.manager.verify = verify
        with self.assertRaises(UserError):
            self.manager.switch(self.b.key)
        self.assertEqual(self.current.read_bytes(), unknown)

    def test_renewing_an_expired_active_profile_does_not_strand_it(self):
        renewal = b'{"mock":"renewed A"}'

        def login(*args, **kwargs):
            (kwargs["cwd"] / "auth.json").write_bytes(renewal)
            return SimpleNamespace(returncode=0)

        def verify(home):
            data = (home / "auth.json").read_bytes()
            if data == self.one:
                raise UserError("expired")
            return self.a if data == renewal else self.b

        self.manager.verify = verify
        with (
            patch("tts_win.accounts.cli.executable", return_value="codex.exe"),
            patch("tts_win.accounts.subprocess.run", side_effect=login),
        ):
            self.assertEqual(self.manager.register(self.a.key), self.a)
        self.assertEqual(self.current.read_bytes(), self.one)
        self.assertEqual(self.manager.switch(self.a.key), self.a)
        self.assertEqual(self.current.read_bytes(), renewal)
        self.assertFalse(list(self.manager.folder.glob("*.previous.dpapi")))

    def test_reregister_wrong_browser_identity_leaves_stored_target_unchanged(self):
        def login(*args, **kwargs):
            (kwargs["cwd"] / "auth.json").write_bytes(self.one)
            return SimpleNamespace(returncode=0)

        with (
            patch("tts_win.accounts.cli.executable", return_value="codex.exe"),
            patch("tts_win.accounts.subprocess.run", side_effect=login),
        ):
            with self.assertRaisesRegex(UserError, "不一致"):
                self.manager.register(self.b.key)
        self.assertEqual(self.manager.switch(self.b.key), self.b)
        self.assertEqual(self.current.read_bytes(), self.two)

    def test_wrong_identity_rejected(self):
        self.manager.verify = lambda p: self.a
        with self.assertRaisesRegex(UserError, "不一致"):
            self.manager.switch(self.b.key)
        self.assertEqual(self.current.read_bytes(), self.one)

    def test_failed_final_validation_rolls_back(self):
        self.manager.verify = lambda p: self.a if p == self.home else self.b
        with self.assertRaisesRegex(UserError, "恢复"):
            self.manager.switch(self.b.key)
        self.assertEqual(self.current.read_bytes(), self.one)

    def test_concurrent_login_preserved(self):
        def validate(path):
            if path == self.home:
                return self.a
            self.current.write_bytes(b'{"mock":"C"}')
            return self.b

        self.manager.verify = validate
        with self.assertRaisesRegex(UserError, "发生变化"):
            self.manager.switch(self.b.key)
        self.assertEqual(self.current.read_bytes(), b'{"mock":"C"}')

    def test_forgetting_a_profile_does_not_sign_out(self):
        self.manager.remove(self.a.key)
        self.assertEqual(self.current.read_bytes(), self.one)
        self.assertNotIn(self.a.key, self.manager.list())
