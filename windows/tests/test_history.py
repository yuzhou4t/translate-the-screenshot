import datetime as dt
from copy import deepcopy
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from types import SimpleNamespace

from PySide6.QtCore import Qt
from PySide6.QtGui import QIcon
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QApplication

from usage_history import snapshot
from tts_win.config import Settings, UserError
from tts_win.history import Archive, Report, today
from tts_win.history_panel import HistoryPanel
from tts_win.storage import exclusive
from tts_win.ui import Jobs
from test_desktop import wait_for


def fixture(device="sample", days=5, tools=("codex", "claude", "grok", "agy"), now=None):
    now = now or today()
    rows = []
    for idx in range(days):
        for i, tool in enumerate(tools):
            n = (idx * 31 + i * 17) % 100 + 1
            rows.append(
                dict(
                    day=(now - dt.timedelta(days=idx)).isoformat(),
                    tool=tool,
                    model=f"Model {i + 1}",
                    requests=3,
                    inputTokens=50 * n,
                    outputTokens=100 * n,
                    cacheReadTokens=110 * n,
                    cacheWriteTokens=40 * n,
                    totalTokens=300 * n,
                    missingTokenRows=0,
                    costUSD=0.0024 * n,
                    estimatedSpeedOutputTokens=50 * n,
                    estimatedSpeedDurationMs=1000 * n,
                    estimatedSpeedSamples=1,
                )
            )
    return snapshot("cc-switch:" + device, "Windows", "device", rows)


class HistoryTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.archive = Archive(self.folder)

    def test_duplicate_old_and_bad_snapshots(self):
        first = fixture()
        self.archive.store(first)
        self.archive.store(first)
        self.assertEqual(len(self.archive.load()[0]), 1)
        second = deepcopy(first)
        second["capturedAt"] = "2001-01-01T00:00:00Z"
        with self.assertRaises(UserError):
            self.archive.store(second)
        second = deepcopy(first)
        second["records"][0]["costUSD"] = float("nan")
        with self.assertRaises(UserError):
            self.archive.store(second)
        self.assertEqual(self.archive.load()[0][0], first)

    def test_existing_windows_device_roundtrip_is_not_double_counted(self):
        import uuid

        old = self.folder / "device-id.txt"
        device = str(uuid.uuid4())
        old.write_text(device)
        self.archive.adopt_device(old)
        self.archive.store(fixture(device))
        export = self.folder / "windows-usage.json"
        self.archive.export_local(export)
        self.archive.import_file(export)
        self.assertEqual(len(self.archive.load()[0]), 1)
        old.write_text(str(uuid.uuid4()))
        with self.assertRaisesRegex(UserError, "重复"):
            self.archive.adopt_device(old)
        with self.assertRaisesRegex(UserError, "目录"):
            self.archive.export_local(self.archive.folder / "other.json")
        self.assertEqual((self.archive.folder / "device-id.txt").read_text(), device)

    def test_unchanged_sources_are_reused(self):
        self.archive.store(fixture("a"))
        self.archive.store(fixture("b"))
        self.archive.load()
        self.archive.store(fixture("b", days=6))
        from tts_win.history import read_snapshot

        with patch("tts_win.history.read_snapshot", wraps=read_snapshot) as read:
            self.archive.load()
            read.assert_called_once()

    def test_parallel_import_rejected_without_overwrite(self):
        with exclusive(self.archive.folder / "writer.lock"):
            with self.assertRaises(UserError):
                self.archive.store(fixture())
        self.assertFalse(self.archive.load()[0])
        self.archive.store(fixture())

    def test_filters_shanghai_missing_and_speed(self):
        now = dt.date(2026, 10, 1)
        sample = fixture(days=4, tools=["codex"], now=now + dt.timedelta(days=1))
        for row in sample["records"]:
            row["costUSD"] = None
        report = Report.build([sample], period="month", now=now)
        self.assertEqual(report.total.requests, 3)
        self.assertEqual(report.total.price, "未计价")
        self.assertEqual(report.total.speed, "≈50.0")
        self.assertEqual(report.total.rate, "55.0%")
        report = Report.build([sample], group="month", day=now.isoformat(), now=now)
        self.assertEqual(report.total.requests, 9)
        self.assertEqual(report.rows["2026-10"].requests, 3)
        self.assertNotIn("2026-10-02", report.days)

    def test_calendar_first_click_and_cancel(self):
        app = QApplication.instance() or QApplication([])
        self.archive.store(fixture(days=365))
        ctx = SimpleNamespace(icon=QIcon(), settings=Settings(self.folder), jobs=Jobs(size=1))
        w = HistoryPanel(ctx)
        self.addCleanup(w.close)
        w.resize(785, 610)
        w.show()
        w.load()
        wait_for(lambda: w.table.rowCount() == 4)
        app.processEvents()
        cell = w.calendar.cell(len(w.calendar.dates) - 1).center()
        self.assertEqual(w.calendar.hit(cell), today().isoformat())
        QTest.mouseClick(w.calendar, Qt.LeftButton, pos=cell)
        wait_for(lambda: w.table.item(0, 1).text() == "3")
        self.assertEqual(w.calendar.day, today().isoformat())
        self.assertEqual(w.values[1].text(), "4,380")
        QTest.mouseClick(w.calendar, Qt.LeftButton, pos=cell)
        wait_for(lambda: w.table.item(0, 1).text() == "1095")
        self.assertFalse(w.calendar.day)
        w.group.setCurrentIndex(w.group.findData("source"))
        wait_for(lambda: w.table.rowCount() == 1)
        self.assertEqual(w.table.item(0, 0).text(), "Windows")
