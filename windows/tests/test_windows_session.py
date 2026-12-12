"""Only run on a disposable GitHub-hosted Windows desktop. No real user's clipboard or screen."""

from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from PySide6.QtCore import QMimeData, QPoint, Qt
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QApplication, QPlainTextEdit

from tts_win.app import prepare
from tts_win.capture import Capture
from tts_win.desktop import Selection, clipboard_sequence, copy_if_unchanged, foreground
from tts_win.recording import Recorder, Target, Options
from tts_win.ui import Jobs
from test_desktop import wait_for


@unittest.skipUnless(
    os.name == "nt"
    and os.getenv("GITHUB_ACTIONS") == "true"
    and os.getenv("RUNNER_ENVIRONMENT") == "github-hosted",
    "Requires an isolated, disposable Windows desktop",
)
class WindowsSession(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = prepare()

    def setUp(self):
        self.board = self.app.clipboard()
        self.w = QPlainTextEdit()
        self.w.resize(480, 250)
        self.w.move(40, 40)
        self.w.setPlainText("Private fixture only")
        self.w.show()
        self.w.activateWindow()
        self.w.setFocus()
        self.w.selectAll()
        self.addCleanup(self.w.close)
        QTest.qWait(150)

    def test_real_selection_and_clipboard_restore(self):
        self.assertEqual(foreground(), int(self.w.winId()))
        jobs = Jobs(size=2)
        self.addCleanup(jobs.shutdown)
        selection = Selection(SimpleNamespace(jobs=jobs))
        original = QMimeData()
        original.setText("Original clipboard")
        original.setHtml("<b>Original clipboard</b>")
        self.board.setMimeData(original)
        QTest.qWait(50)
        got, errors = [], []
        # Explicitly force the fallback on a real Win32 Qt editor. Its copy
        # must originate in this editor, and the original rich data must survive.
        with patch("tts_win.desktop.selection_text", return_value=""):
            selection.start(foreground(), got.append, errors.append)
            wait_for(lambda: got or errors)
        self.assertFalse(errors, errors)
        self.assertEqual(got, ["Private fixture only"])
        self.assertEqual(self.board.text(), "Original clipboard")
        self.assertIn("Original clipboard", self.board.mimeData().html())
        before = clipboard_sequence()
        self.board.setText("New user content")
        self.assertFalse(copy_if_unchanged(before, "background OCR"))
        self.assertEqual(self.board.text(), "New user content")

    def test_real_frozen_capture_drag_and_copy(self):
        capture = Capture()
        result = []
        self.addCleanup(capture.cancel)
        capture.start("capture", lambda *value: result.append(value), lambda: None)
        QTest.qWait(100)
        w = capture.pickers[0]
        QTest.mousePress(w, Qt.LeftButton, pos=QPoint(60, 90))
        QTest.mouseMove(w, QPoint(384, 214), delay=20)
        QTest.mouseRelease(w, Qt.LeftButton, pos=QPoint(384, 214))
        QTest.keyClick(w, Qt.Key_Return)
        wait_for(lambda: result)
        image, _, rect = result[0]
        self.assertEqual(image.size(), rect.size())
        self.assertGreater(image.width(), 300)
        self.assertFalse(capture.pickers)
        self.assertTrue(copy_if_unchanged(clipboard_sequence(), image))
        self.assertEqual(QApplication.clipboard().image().size(), image.size())

    def test_single_window_capture_with_no_desktop_fallback(self):
        from tts_win.recording import WindowFrames
        import numpy as np

        self.w.setStyleSheet("background:#21BF55;color:#101010;")
        self.w.viewport().update()
        QTest.qWait(200)
        target = Target("TTS window capture probe", hwnd=int(self.w.winId()), pid=os.getpid())
        with ThreadPoolExecutor(1) as pool:
            pending = pool.submit(WindowFrames, target, False)
            wait_for(pending.done, 15)
            source = pending.result()
            try:
                frame = source.get()
                self.assertGreaterEqual(frame.shape[1], 450)
                self.assertEqual(frame.shape[2], 4)
                sampled = frame[frame.shape[0] // 2, frame.shape[1] // 2, :3].astype(int)
                self.assertLess(int(np.max(np.abs(sampled - [85, 191, 33]))), 16)
            finally:
                stop = pool.submit(source.close)
                wait_for(stop.done, 10)
                stop.result()

    def test_actual_gdi_region_to_playable_h264_file(self):
        import av

        with tempfile.TemporaryDirectory() as d, ThreadPoolExecutor(1) as pool:
            session = Recorder(
                Path(d), Target("test window area", (40, 40, 440, 240)), Options(False, False, True)
            )
            future = pool.submit(session.run)
            try:
                wait_for(lambda: session.timeline.elapsed() > 0.2 or future.done(), 10)
                if future.done():
                    self.fail(f"Recording ended early: {future.result()}")
                session.timeline.toggle()
                paused = session.timeline.elapsed()
                QTest.qWait(250)
                self.assertEqual(session.timeline.elapsed(), paused)
                session.timeline.toggle()
                self.w.setPlainText("Second part")
                wait_for(lambda: session.timeline.elapsed() > paused + 0.24)
            finally:
                session.stop()
            path = future.result(timeout=15)
            self.assertTrue(path.is_file())
            with av.open(str(path)) as movie:
                track = movie.streams.video[0]
                self.assertEqual((track.width, track.height, track.codec_context.name), (400, 200, "h264"))
                frames = list(movie.decode(video=0))
                self.assertGreater(len(frames), 6)
                self.assertAlmostEqual(len(frames) / 30, session.timeline.elapsed(), delta=0.15)
