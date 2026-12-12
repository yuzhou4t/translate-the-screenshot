from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

from PySide6.QtCore import QPoint, QRect, Qt
from PySide6.QtGui import QColor, QFont, QImage, QPainter
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QApplication

from tts_win.capture import Picker
from tts_win.config import UserError
from tts_win.imaging import (
    Line,
    automatic_english,
    Mark,
    annotated,
    image_bytes,
    clean_text,
    read_image,
    recognize,
    render_overlay,
    group_lines,
    overlay_text,
    debug_images,
    prune_debug,
    scaled_rect,
    for_volcano,
)
from tts_win.translation import Cancellation, Result, Cancelled
from tts_win.ui import apply_style


def app():
    return QApplication.instance() or QApplication([])


def sample():
    image = QImage(800, 120, QImage.Format.Format_RGB32)
    image.fill(Qt.white)
    p = QPainter(image)
    font = QFont("Arial")
    font.setPixelSize(42)
    p.setFont(font)
    p.drawText(15, 68, "Train tickets are available now.")
    p.end()
    return image


class ImageTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.qt = app()
        apply_style("light")

    def test_real_rapidocr(self):
        result = recognize(sample(), "rapid")
        self.assertIn("train", result.clean.casefold())
        self.assertIn("available", result.clean.casefold())
        self.assertTrue(result.lines[0].box.contains(QPoint(120, 51)))

    def test_english_cross_check_preserves_bilingual_text_and_numbers(self):
        box = QRect(0, 0, 200, 40)
        for original, alternative, expected in (
            (
                "Train tickets are a available now.",
                "Train tickets are available now.",
                "Train tickets are available now.",
            ),
            ("Check gate 9 today", "Check gate 4 today", "Check gate 9 today"),
            ("中文与 English text", "English text", "中文与 English text"),
            ("Check gate 9 today", "gate 9", "Check gate 9 today"),
        ):
            with patch("tts_win.imaging.native_lines", return_value=[Line(alternative, box)]):
                result = automatic_english(None, [Line(original, box)])
                self.assertEqual(result[0].text, expected)
        with patch("tts_win.imaging.native_lines", side_effect=UserError("missing pack")):
            self.assertEqual(automatic_english(None, [Line("not a problem", box)])[0].text, "not a problem")

    @unittest.skipUnless(os.name == "nt", "Windows OCR")
    def test_winrt_binding(self):
        image = sample()
        with ThreadPoolExecutor(max_workers=1) as pool:
            try:
                result = pool.submit(recognize, image, "en").result()
            except UserError as e:
                if "语言包" in str(e):
                    self.skipTest("Windows worker has no English language feature")
                raise
            self.assertIn("train", result.raw.lower())
            from tts_win.verify import sample as packaged_sample

            automatic = pool.submit(recognize, packaged_sample()).result()
            self.assertEqual(automatic.clean, "Train tickets are available now.")

    def test_real_image_roundtrip_and_overlay(self):
        source = sample()
        lines = [Line("Train tickets are available now.", QRect(4, 16, 620, 68))]
        out = render_overlay(source, lines, {0: "明天的火车票已经开售。"})
        self.assertNotEqual(image_bytes(source), image_bytes(out))
        self.assertEqual(source.pixelColor(799, 119), out.pixelColor(799, 119))
        self.assertEqual(QImage.fromData(image_bytes(out)), out)
        self.assertEqual(render_overlay(source, lines, {}), source)

    def test_mosaic_arrow_rect_and_text_render(self):
        base = sample()
        self.assertIs(annotated(base, []), base)
        for tool in ("mosaic", "rect", "arrow", "text"):
            mark = Mark(tool, QPoint(15, 18), QPoint(170, 90), "note")
            self.assertNotEqual(image_bytes(annotated(base, [mark])), image_bytes(base), tool)
        with self.assertRaises(UserError):
            annotated(base, [Mark("mosaic", QPoint(1100, 90), QPoint(1200, 100))])

    def test_debug_retention_does_not_remove_manual_files(self):
        with tempfile.TemporaryDirectory() as name:
            folder = Path(name)
            manual = folder / "tts-overlay-user.png"
            manual.write_bytes(image_bytes(sample()))
            debug_images(folder, sample(), sample())
            self.assertEqual(len(list(folder.iterdir())), 3)
            prune_debug(folder, now=manual.stat().st_mtime + 4 * 86400)
            self.assertEqual(list(folder.iterdir()), [manual])
            self.assertFalse(read_image(manual).isNull())

    def test_upload_encoding_bounds(self):
        image = QImage(5100, 800, QImage.Format.Format_RGB32)
        image.fill(Qt.white)
        payload = for_volcano(image)
        self.assertLessEqual(len(payload), 4_000_000)
        self.assertEqual(QImage.fromData(payload).width(), 4096)

    def test_structure_and_hyphens(self):
        self.assertEqual(
            clean_text("inter-\nnational\n\n\n* Hello\n* Word"), "international\n\n* Hello\n* Word"
        )
        self.assertEqual(
            clean_text("中 文 。\nhttps://example.org/test?q=1\n42 kg"),
            "中文。\nhttps://example.org/test?q=1\n42 kg",
        )
        code = "```py\n  if a:\n    print('hi')\n```"
        self.assertEqual(clean_text(code), code)

    def test_capture_events_two_x_scale_and_keyboard(self):
        screen = self.qt.primaryScreen()
        image = QImage(screen.size() * 2, QImage.Format.Format_RGB32)
        image.fill(QColor("#eaf0ff"))
        callback = Mock()
        picker = Picker(screen, image, "capture", callback, Mock())
        self.addCleanup(picker.close)
        picker.show()
        QTest.mousePress(picker, Qt.LeftButton, pos=QPoint(30, 30))
        QTest.mouseMove(picker, QPoint(329, 209))
        QTest.mouseRelease(picker, Qt.LeftButton, pos=QPoint(329, 209))
        self.assertEqual(picker.box, QRect(30, 30, 300, 180))
        self.assertTrue(picker.tools.isVisible())
        self.assertLess(picker.tools.geometry().right(), picker.width())
        QTest.keyClick(picker, Qt.Key_Right)
        self.assertEqual(picker.box.x(), 31)
        picker.set_tool("rect")
        QTest.mousePress(picker, Qt.LeftButton, pos=QPoint(48, 52))
        QTest.mouseRelease(picker, Qt.LeftButton, pos=QPoint(160, 115))
        self.assertEqual(len(picker.marks), 1)
        QTest.keyClick(picker, Qt.Key_Z, Qt.ControlModifier)
        self.assertEqual(len(picker.marks), 0)
        QTest.keyClick(picker, Qt.Key_Return)
        output, _, rect = callback.call_args.args
        self.assertEqual(rect, QRect(62, 60, 600, 360))
        self.assertEqual(output.size(), rect.size())
        self.assertEqual(scaled_rect(QRect(3, 3, 5, 5), 1.25), QRect(3, 3, 7, 7))

    def test_group_and_layout_cache(self):
        first = Line("This is a long", QRect(10, 10, 210, 20))
        second = Line("text sample.", QRect(10, 33, 200, 20))
        same = Line(first.text, QRect(260, 10, 210, 20))
        self.assertEqual(len(group_lines([first, second, same])), 2)
        engine = Mock()
        engine.translate.return_value = Result("测试", "mymemory")
        cache = {}
        token = Cancellation()
        for _ in range(2):
            result, errors = overlay_text([first, same], engine, "en", "zh-CN", False, token, cache=cache)
            self.assertEqual(result, {0: "测试", 1: "测试"})
            self.assertFalse(errors)
        engine.translate.assert_called_once()
        self.assertEqual(engine.translate.call_args.args[0], first.text)
        engine.translate.side_effect = UserError("unavailable")
        result, errors = overlay_text([second], engine, "en", "zh-CN", False, token, {0: "上次的译文"}, cache)
        self.assertEqual(result[0], "上次的译文")
        self.assertTrue(errors)
        token.cancel()
        with self.assertRaises(Cancelled):
            overlay_text([second], engine, "en", "zh-CN", False, token)
