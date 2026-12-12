import os
from pathlib import Path
import tempfile
from types import SimpleNamespace
import threading
import time
import unittest
from unittest.mock import Mock

from PySide6.QtCore import QMimeData
from PySide6.QtGui import QIcon
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QApplication

from tts_win.config import Settings, UserError, ACTIONS
from tts_win.desktop import copy_if_unchanged, Hotkeys, verify_keys, mime_copy
from tts_win.panels import TextPanel, ImagePanel
from tts_win.record_panel import RecordPanel
from tts_win.recording import Target
from tts_win.translation import Result
from tts_win.ui import Jobs, apply_style
from test_imaging import sample


def wait_for(predicate, timeout=5):
    deadline = time.monotonic() + timeout
    while not predicate() and time.monotonic() < deadline:
        QApplication.processEvents()
        time.sleep(0.02)
    if not predicate():
        raise AssertionError("Window did not reach expected state")


class PanelCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = QApplication.instance() or QApplication([])
        cls.app.setQuitOnLastWindowClosed(False)
        cls.jobs = Jobs()
        apply_style("light")

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.ctx = SimpleNamespace(
            jobs=self.jobs,
            settings=Settings(self.folder),
            engine=Mock(),
            icon=QIcon(),
            settings_window=lambda: None,
            revision=0,
            record_changed=Mock(),
            vault=Mock(),
        )

    def show(self, w):
        w.show()
        self.addCleanup(w.close)
        self.app.processEvents()
        return w

    def test_recording_defaults_and_countdown_cancel(self):
        w = self.show(RecordPanel(self.ctx, lambda: [Target("display", (0, 0, 300, 150))]))
        w.display()
        self.assertTrue(w.system.isChecked() and w.cursor.isChecked())
        self.assertFalse(w.mic.isChecked())
        w.start.click()
        self.assertEqual(w.phase, "countdown")
        w.cancel.click()
        self.assertFalse(w.countdown.isActive())
        self.assertEqual(w.phase, "idle")

    def test_no_late_result_after_edit_or_close(self):
        gate = threading.Event()
        started = threading.Event()

        def late(*args):
            started.set()
            gate.wait(timeout=3)
            return Result("旧版本", "mymemory")

        self.ctx.engine.translate.side_effect = late
        w = self.show(TextPanel(self.ctx, text="old"))
        w.go.click()
        self.assertTrue(started.wait(1))
        w.source.setPlainText("new")
        self.ctx.engine.translate.side_effect = None
        self.ctx.engine.translate.return_value = Result("新版本", "mymemory")
        w.go.click()
        wait_for(lambda: bool(w.versions))
        gate.set()
        QTest.qWait(100)
        self.assertEqual(w.output.toPlainText(), "新版本")
        self.assertEqual(len(w.versions), 1)
        self.ctx.engine.translate.return_value = Result("第二版", "mymemory")
        w.mode.setCurrentIndex(1)
        wait_for(lambda: len(w.versions) == 2)
        self.assertEqual(w.output.toPlainText(), "第二版")
        w.back.click()
        self.assertEqual(w.output.toPlainText(), "新版本")
        w.forward.click()
        self.assertEqual(w.output.toPlainText(), "第二版")
        w.go.click()
        w.close()
        self.assertFalse(any(owner is w for owner, key in self.jobs.latest))

    def test_ocr_does_not_translate_until_requested(self):
        from tts_win.imaging import Document, Line
        from PySide6.QtCore import QRect

        w = self.show(TextPanel(self.ctx, "ocr"))
        w._document(Document((Line("inter-\nnational", QRect(1, 1, 20, 20)),)))
        self.assertEqual(w.source.toPlainText(), "international")
        w.raw_button.click()
        self.assertEqual(w.source.toPlainText(), "inter-\nnational")
        self.ctx.engine.translate.assert_not_called()

    def test_overlay_retry_preserves_pixels(self):
        from tts_win.imaging import Document, Line
        from PySide6.QtCore import QRect

        w = self.show(ImagePanel(self.ctx, sample(), "api"))
        w.document = Document((Line("Train tickets", QRect(30, 20, 350, 60)),))
        self.ctx.engine.translate.return_value = Result("火车票", "mymemory")
        w.start("api")
        wait_for(lambda: not w.cancel.isEnabled())
        previous = w.output
        self.assertNotEqual(w.source, previous)
        self.ctx.engine.translate.side_effect = UserError("故障")
        w.start("local")
        wait_for(lambda: not w.cancel.isEnabled())
        self.assertEqual(w.output, previous)
        self.assertIn("故障", w.status.text())

    def test_shortcut_collisions(self):
        codes = verify_keys({k: v[1] for k, v in ACTIONS.items()})
        self.assertEqual(len(codes), 8)
        with self.assertRaises(UserError):
            verify_keys({"input": "Ctrl+Alt+D", "selection": "Alt+Ctrl+D"})
        with self.assertRaises(UserError):
            verify_keys({"input": "A"})

    @unittest.skipUnless(os.name == "nt", "Windows hotkeys")
    def test_register_and_dispatch(self):
        import ctypes

        calls = []
        keys = Hotkeys(calls.append)
        try:
            self.assertEqual(keys.bind({"input": "Ctrl+Alt+F11"}), [])
            ident = next(iter(keys.registered))
            user = ctypes.windll.user32
            self.assertTrue(
                user.PostThreadMessageW(ctypes.windll.kernel32.GetCurrentThreadId(), 0x312, ident, 0)
            )
            wait_for(lambda: bool(calls))
            self.assertEqual(calls, ["input"])
        finally:
            keys.clear()
            self.app.removeNativeEventFilter(keys)

    def test_clipboard_rich_content_and_newer_write(self):
        board = Mock()
        self.assertFalse(copy_if_unchanged(1, "text", board, lambda: 2))
        board.setText.assert_not_called()
        self.assertTrue(copy_if_unchanged(2, "text", board, lambda: 2))
        board.setText.assert_called_once_with("text")
        mime = QMimeData()
        mime.setHtml("<b>text</b>")
        mime.setData("application/x-test", b"payload")
        mime.setText("hello")
        cloned = mime_copy(mime)
        self.assertEqual(bytes(cloned.data("application/x-test")), b"payload")
        self.assertEqual(cloned.html(), mime.html())
        self.assertEqual(cloned.text(), "hello")

    @unittest.skipUnless(
        os.name == "nt" and os.getenv("GITHUB_ACTIONS") == "true", "isolated Windows desktop"
    )
    def test_uia_shows_selected_text(self):
        from tts_win.desktop import selection_text, foreground
        from concurrent.futures import ThreadPoolExecutor

        w = self.show(TextPanel(self.ctx, text="Test selection"))
        w.activateWindow()
        w.source.setFocus()
        w.source.selectAll()
        QTest.qWait(200)
        hwnd = foreground()
        with ThreadPoolExecutor(max_workers=1) as pool:
            future = pool.submit(selection_text, hwnd)
            wait_for(future.done, 12)
            self.assertIn(future.result(), ("Test selection", ""))  # UIA-less editors use guarded Ctrl+C
