"""Integration and regression tests using temporary, per-test user profiles."""

from dataclasses import replace
from pathlib import Path
import sys
import tempfile
import threading
import unittest
from unittest.mock import Mock, patch

from PySide6.QtCore import QEvent, Qt
from PySide6.QtGui import QKeySequence
from PySide6.QtTest import QTest

from tts_win.app import Context, Instance, prepare
from tts_win.config import ACTIONS, SERVICES, Profile, Settings, UserError
from tts_win.quota import Metric
from tts_win.settings_panel import PAGES
from tts_win.translation import Result

from test_desktop import wait_for
from test_imaging import sample
from test_translation import MemoryCrypto


class FullClient(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = prepare()

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.errors = []
        previous = sys.excepthook
        self.addCleanup(setattr, sys, "excepthook", previous)
        sys.excepthook = lambda kind, exc, trace: self.errors.append(kind.__name__ + ": " + str(exc))
        self.ctx = Context(self.folder, crypto=MemoryCrypto, tray=False)
        self.ctx.start(register=False)
        self.home = self.ctx.windows["dashboard"]
        self.app.processEvents()

    def tearDown(self):
        self.ctx.shutdown()
        self.app.sendPostedEvents(None, QEvent.DeferredDelete)
        self.assertFalse(self.errors, self.errors)

    def test_only_one_instance(self):
        calls = []
        existing = Instance(self.folder, lambda: calls.append(1))
        another = Instance(self.folder, lambda: None)
        try:
            self.assertTrue(existing.acquire())
            self.assertFalse(another.acquire())
            wait_for(lambda: bool(calls))
        finally:
            existing.close()
            another.close()

    def test_home_to_input_and_back(self):
        self.assertEqual(set(self.home.tools), set(ACTIONS))
        self.ctx.engine.translate = Mock(return_value=Result("一张票", "mymemory"))
        QTest.mouseClick(self.home.tools["input"], Qt.LeftButton)
        w = self.ctx.windows["input"]
        self.assertTrue(w.isVisible())
        wait_for(lambda: w.isActiveWindow() and w.source.hasFocus())
        w.source.setPlainText("One ticket")
        QTest.keyClick(w.source, Qt.Key_Return, Qt.ControlModifier)
        wait_for(lambda: bool(w.versions))
        self.assertEqual(w.output.toPlainText(), "一张票")
        QTest.keyClick(w.source, Qt.Key_Enter, Qt.ControlModifier | Qt.KeypadModifier)
        wait_for(lambda: len(w.versions) == 2)
        self.assertEqual(self.ctx.engine.translate.call_count, 2)
        self.assertEqual(w.source.toPlainText(), "One ticket")
        QTest.keyClick(w.source, Qt.Key_Return)
        self.assertIn("\n", w.source.toPlainText())
        self.assertEqual(self.ctx.engine.translate.call_count, 2)
        self.assertIs(self.ctx.action("input"), w)
        w.close()
        self.app.sendPostedEvents(None, QEvent.DeferredDelete)
        self.assertNotIn("input", self.ctx.windows)
        self.assertFalse(self.home.isVisible())
        self.assertTrue(self.ctx.dashboard().isVisible())

    def test_all_pages_and_service_drafts(self):
        w = self.ctx.settings_window()
        for page in PAGES:
            w.page(page)
            self.app.processEvents()
            self.assertTrue(w.stack.currentWidget().isVisible())
            self.assertGreater(w.stack.currentWidget().width(), 300)
        w.page("翻译服务")
        for name in SERVICES:
            w.service.setCurrentIndex(w.service.findData(name))
            self.assertEqual(w.current_profile(), Profile.default(name))
            if name == "openai":
                w.secret.setText("draft")
        w.service.setCurrentIndex(w.service.findData("openai"))
        self.assertEqual(w.secret.text(), "draft")
        w.save_service(True)
        self.assertEqual(w.secret.text(), "")
        self.assertEqual(self.ctx.settings["primary"], "openai")
        w.save_service()
        self.assertEqual(self.ctx.vault.read("openai"), "draft")
        w.address.setText("https://example.com/v1")
        w.save_service()
        self.assertIn("重新填写", w.status.text())
        self.assertEqual(self.ctx.settings.profile("openai"), Profile.default("openai"))
        w.secret.setText("replacement")
        w.save_service()
        self.assertEqual(self.ctx.vault.read("openai"), "replacement")
        self.assertEqual(Settings(self.folder).profile("openai").endpoint, "https://example.com/v1")
        with patch("tts_win.settings_panel.question", return_value=False):
            w.delete_secret()
        self.assertTrue(self.ctx.vault.has("openai"))
        with patch("tts_win.settings_panel.question", return_value=True):
            w.delete_secret()
        self.assertFalse(self.ctx.vault.has("openai"))

    def test_provider_change_during_screen_ocr_never_sends_text_to_new_service(self):
        from PySide6.QtCore import QRect
        from tts_win.imaging import Document, Line

        self.ctx.settings.update(primary="local")
        panel = self.ctx.settings_window()
        release = threading.Event()
        started = threading.Event()
        self.ctx.engine.translate = Mock(return_value=Result("unexpected", "mymemory"))

        def recognize(*args):
            started.set()
            release.wait(3)
            return Document((Line("Private text", QRect(1, 1, 20, 20)),))

        with patch("tts_win.panels.recognize", side_effect=recognize):
            w = self.ctx.received("translate", sample(), 0)
            self.assertTrue(started.wait(1))
            panel.primary.setCurrentIndex(panel.primary.findData("mymemory"))
            panel.save_general()
            release.set()
            wait_for(lambda: bool(w.raw) and (w, "text") not in self.ctx.jobs.latest)
        self.assertEqual(w.source.toPlainText(), "Private text")
        self.ctx.engine.translate.assert_not_called()
        self.assertIn("已变更", w.status.text())

    def test_changing_endpoint_interrupts_work_before_backup_and_preserves_result(self):
        panel = self.ctx.settings_window("翻译服务")
        self.ctx.settings.update(primary="mymemory", backup="openai")
        w = self.ctx.action("input")
        w.source.setPlainText("A sample")
        self.ctx.engine.send = Mock(
            return_value={"responseStatus": 200, "responseData": {"translatedText": "旧版"}}
        )
        w.run()
        wait_for(lambda: bool(w.versions))
        release = threading.Event()
        started = threading.Event()

        def failing_request(address, **kwargs):
            started.set()
            release.wait(3)
            raise UserError("simulated outage")

        self.ctx.engine.send = Mock(side_effect=failing_request)
        w.run()
        self.assertTrue(started.wait(1))
        panel.service.setCurrentIndex(panel.service.findData("openai"))
        panel.address.setText("https://example.org/v1")
        panel.secret.setText("mock")
        panel.save_service()
        release.set()
        wait_for(lambda: w.go.text() == "翻译")
        QTest.qWait(80)
        self.assertEqual(self.ctx.engine.send.call_count, 1)
        self.assertEqual(w.output.toPlainText(), "旧版")
        self.assertIn("已变更", w.status.text())

    def test_overlay_stays_local_on_route_change_and_stops_network_work(self):
        from PySide6.QtCore import QRect
        from tts_win.imaging import Document, Line

        panel = self.ctx.settings_window()
        release = threading.Event()
        self.addCleanup(release.set)
        calls = []

        def recognize(*args):
            release.wait(3)
            return Document((Line("Private text", QRect(5, 5, 230, 60)),))

        def translate(*args, **kwargs):
            calls.append(kwargs["local_only"])
            return Result("本机翻译", "local")

        self.ctx.engine.translate = translate
        with patch("tts_win.panels.recognize", side_effect=recognize):
            api = self.ctx.received("api", sample(), 0)
            local = self.ctx.received("local", sample(), 0)
            panel.save(theme="dark")
            self.assertTrue(api.cancel.isEnabled() and local.cancel.isEnabled())
            panel.save(primary="local")
            self.assertFalse(api.cancel.isEnabled())
            self.assertTrue(local.cancel.isEnabled())
            release.set()
            wait_for(lambda: not local.cancel.isEnabled())
            self.assertIn("已变更", api.status.text())
            self.assertEqual(calls, [True])

    def test_tool_discovery_requires_save_and_does_not_fetch(self):
        w = self.ctx.settings_window("订阅监控")
        with (
            patch("tts_win.settings_panel.cli.detected", return_value={"codex", "cursor"}),
            patch("tts_win.quota.fetch") as fetch,
        ):
            w.detect_monitors()
            wait_for(lambda: w.monitor_order.item(0).checkState() == Qt.Checked)
            self.assertEqual(w.monitor_order.item(3).checkState(), Qt.Checked)
            self.assertFalse(self.ctx.settings["monitors"])
            fetch.assert_not_called()

    def test_verify_and_reopen_only_after_a_successful_switch(self):
        from tts_win.accounts import Identity

        target = Identity("test", "sample@example.com")
        self.ctx.accounts.list = Mock(return_value={target.key: target})
        self.ctx.accounts.current = Mock(return_value=target)
        self.ctx.accounts.switch = Mock(side_effect=[UserError("declined"), target])
        w = self.ctx.settings_window("Codex 账号")
        with (
            patch("tts_win.settings_panel.question", return_value=True),
            patch("tts_win.settings_panel.cli.open_codex") as launch,
        ):
            w.account_job("current")
            wait_for(lambda: not self.ctx.quota.switching)
            self.assertIn(target.email, w.current_account.text())
            w.reopen.setChecked(True)
            self.ctx.accounts.register = Mock(return_value=target)
            w.account_list.setCurrentRow(0)
            w.account_job("renew")
            wait_for(lambda: not self.ctx.quota.switching)
            self.ctx.accounts.register.assert_called_once_with(target.key)
            launch.assert_not_called()
            self.ctx.accounts.switch.assert_not_called()
            w.account_list.setCurrentRow(0)
            w.account_job("switch")
            wait_for(lambda: not self.ctx.quota.switching)
            launch.assert_not_called()
            w.account_list.setCurrentRow(0)
            w.account_job("switch")
            wait_for(lambda: not self.ctx.quota.switching)
            launch.assert_called_once()

    def test_profile_write_error_rolls_back_secret(self):
        s, v = self.ctx.settings, self.ctx.vault
        v.save("openai", "original")
        profile = replace(s.profile("openai"), endpoint="https://example.net")
        with patch("tts_win.config.atomic_json", side_effect=OSError("mock")):
            with self.assertRaises(OSError):
                s.commit_profile(v, "openai", profile, "replacement", True)
        self.assertEqual(v.read("openai"), "original")
        self.assertNotEqual(s.profile("openai"), profile)
        with self.assertRaises(UserError):
            s.commit_profile(v, "openai", profile, "", True)

    def test_shortcut_editor_can_reuse_registered_keys(self):
        w = self.ctx.settings_window("快捷键")
        with (
            patch.object(self.ctx.keys, "registered", {15100: "input"}),
            patch.object(self.ctx.keys, "clear") as clear,
            patch.object(self.ctx.keys, "bind", return_value=[]) as bind,
        ):
            w.key_edits["selection"].setFocus()
            wait_for(lambda: bool(clear.call_count))
            w.nav.setFocus()
            wait_for(lambda: bool(bind.call_count))
            bind.assert_called_with(self.ctx.settings["keys"])

    def test_shortcut_rejection_keeps_old_registration(self):
        w = self.ctx.settings_window("快捷键")
        old = self.ctx.settings["keys"]
        self.ctx.keys.bind = Mock(side_effect=[["Ctrl+Alt+B"], []])
        w.key_edits["input"].setKeySequence(QKeySequence("Ctrl+Alt+B"))
        w.save_keys()
        self.assertIn("占用", w.status.text())
        self.assertEqual(self.ctx.settings["keys"], old)
        self.ctx.keys.bind.assert_called_with(old)

    def test_quick_customization_does_not_remove_tray_access(self):
        w = self.ctx.settings_window("快捷入口")
        w.quick.item(0).setCheckState(Qt.Unchecked)
        from PySide6.QtWidgets import QPushButton

        save = next(b for b in w.findChildren(QPushButton) if b.text() == "保存快捷入口")
        save.click()
        self.app.processEvents()
        self.assertNotIn("capture", self.home.tools)
        self.assertTrue(any(i.text().startswith("截图到剪贴板") for i in self.ctx.menu.actions()))
        self.assertNotIn("capture", Settings(self.folder)["quick"])

    def test_settings_persist_and_subscription_controls(self):
        w = self.ctx.settings_window()
        w.target.setText("fr")
        w.direction.setCurrentIndex(w.direction.count() - 1)
        w.theme.setCurrentIndex(w.theme.findData("dark"))
        w.save_general()
        self.assertTrue(self.app.property("dark"))
        self.assertEqual(Settings(self.folder).languages(), ("auto", "fr"))
        w.page("订阅监控")
        w.monitor_key.setText("metric-key")
        w.save_monitor_key()
        self.assertNotIn("metric-key", self.ctx.settings.path.read_text(encoding="utf8"))
        self.assertEqual(self.ctx.vault.read("quota-deepseek"), "metric-key")
        self.assertFalse(self.ctx.vault.has("deepseek"))
        with patch("tts_win.quota.fetch", return_value=[Metric("余额", "10.00")]) as fetch:
            w.monitor_order.item(4).setCheckState(Qt.Checked)
            w.save_monitors()
            wait_for(lambda: "deepseek" in self.ctx.quota.results)
            fetch.assert_called_once()
            self.assertEqual(self.ctx.settings["monitors"], ["deepseek"])
            w.monitor_order.item(4).setCheckState(Qt.Unchecked)
            w.save_monitors()
            self.assertFalse(self.ctx.quota.results)

    def test_monthly_sync_is_opt_in_and_sources_fail_independently(self):
        self.ctx.message = Mock()
        with (
            patch("tts_win.app.Archive.local", side_effect=UserError("missing")) as local,
            patch("tts_win.app.Archive.cursor", return_value=None) as online,
        ):
            self.ctx.archive_due()
            local.assert_not_called()
            online.assert_not_called()
            self.ctx.settings.update(monthly=True, monthlyCursor=True)
            self.ctx.archive_due()
            wait_for(lambda: not any(k in ("monthly", "monthlyCursor") for _, k in self.ctx.jobs.latest))
            self.ctx.archive_due()
            local.assert_called_once()
            online.assert_called_once()
            self.assertTrue(online.call_args.kwargs["due"])
            self.ctx.message.assert_called_once_with("missing")

    def test_recording_and_other_desktop_capture_are_mutually_exclusive(self):
        recorder = self.ctx.recorder
        self.ctx.message = Mock()
        self.ctx.capture.start = Mock()
        with patch("tts_win.app.QTimer.singleShot", side_effect=lambda delay, run: run()):
            for phase in ("countdown", "active", "paused", "saving"):
                recorder.phase = phase
                self.ctx.action("capture")
                self.ctx.action("ocr")
            self.ctx.capture.start.assert_not_called()
            self.assertIn("录屏", self.ctx.message.call_args.args[0])
            recorder.phase = "idle"
            self.ctx.action("capture")
            self.ctx.capture.start.assert_called_once()

    def test_delayed_capture_cannot_overlap_a_recording_target(self):
        self.ctx.capture.start = Mock()
        self.ctx.message = Mock()
        with patch("tts_win.app.QTimer.singleShot") as later:
            self.ctx.action("capture")
            pick = later.call_args.args[1]
            self.ctx.action("record")
            pick()
            self.ctx.capture.start.assert_not_called()
            self.ctx.recorder.close()

    def test_new_copy_during_silent_ocr_wins(self):
        with patch("tts_win.app.copy_if_unchanged", return_value=False) as guard:
            self.ctx.received("silent", sample(), 34)
            wait_for(lambda: len(self.ctx.windows) > 1, 25)
            guard.assert_called_once()
            w = next(v for v in self.ctx.windows.values() if v is not self.home)
            self.assertIn("train", w.source.toPlainText().lower())
            self.assertIn("保留", w.status.text())

    def test_screenshot_picker_to_ocr_and_translation(self):
        self.ctx.engine.translate = Mock(return_value=Result("有火车票。", "mymemory"))
        image = sample()

        def pick(name, done, cancel):
            self.assertEqual(name, "translate")
            done(image, None, image.rect())

        self.ctx.capture.start = pick
        self.home.tools["translate"].click()
        wait_for(lambda: any(getattr(w, "versions", []) for w in self.ctx.windows.values()), 25)
        w = next(v for v in self.ctx.windows.values() if v is not self.home)
        self.assertIn("train", w.source.toPlainText().lower())
        self.assertIn("火车票", w.output.toPlainText())
        self.ctx.engine.translate.assert_called_once()

    def test_real_image_file_does_not_contact_translator(self):
        self.ctx.engine.translate = Mock()
        path = self.folder / "车票 image.png"
        self.assertTrue(sample().save(str(path)))
        w = self.ctx.ocr_file(path)
        wait_for(lambda: bool(w.raw), 25)
        self.assertIn("train", w.source.toPlainText().lower())
        self.ctx.engine.translate.assert_not_called()
        hist = self.ctx.history_window()
        wait_for(lambda: hist.reload.isEnabled())
        self.assertEqual(hist.table.horizontalHeaderItem(0).text(), "工具")
        self.assertEqual(hist.table.rowCount(), 0)
