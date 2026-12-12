"""Offline, disposable-profile smoke test of the actual portable installation."""

import os
from pathlib import Path
import sys
import tempfile
import time

from PySide6.QtCore import QEvent, Qt
from PySide6.QtGui import QFont, QImage, QPainter
from PySide6.QtTest import QTest
from PySide6.QtWidgets import QApplication

from .app import Context, prepare
from .config import ACTIONS, ASSETS, ROOT
from .imaging import read_image
from .settings_panel import PAGES
from .translation import detect
from .ui import apply_style


def check(ok, label):
    if not ok:
        raise RuntimeError(label)


def wait_until(condition, label, seconds=35):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        QApplication.processEvents()
        if condition():
            return
        time.sleep(0.02)
    raise RuntimeError(label)


def sample():
    image = QImage(740, 120, QImage.Format.Format_RGB32)
    image.fill(Qt.white)
    painter = QPainter(image)
    font = QFont("Arial")
    font.setPixelSize(40)
    painter.setFont(font)
    painter.drawText(18, 70, "Train tickets are available now.")
    painter.end()
    return image


def verify():
    import av
    import ctranslate2
    import sentencepiece

    check(ctranslate2.get_supported_compute_types("cpu"), "CPU translation backend unavailable")
    check(sentencepiece.SentencePieceProcessor, "SentencePiece unavailable")
    check("libx264" in av.codecs_available and "aac" in av.codecs_available, "Video codecs missing")
    check((ASSETS / "cc-switch-usage.sql").is_file(), "Statistics query missing")
    check(detect("Train tickets are available now.") == "en", "Language detection failed")
    if sys.platform == "win32":
        import comtypes.client
        import win32api
        import win32gui
        import win32ui
        import pyaudiowpatch
        import windows_capture
        from winrt.windows.media.ocr import OcrEngine

        check(
            all(
                (
                    comtypes.client,
                    win32api,
                    win32gui,
                    win32ui,
                    pyaudiowpatch,
                    windows_capture.WindowsCapture,
                    OcrEngine,
                )
            ),
            "Windows dependencies missing",
        )
        if (ROOT / "TTS.exe").exists():
            check((ROOT / "runtime/dashboard/TTS-Dashboard.exe").is_file(), "Account connector missing")
            check(Path(sys.prefix).resolve() == (ROOT / "runtime").resolve(), "Using external Python")
    app = prepare()
    errors = []
    previous = sys.excepthook

    def capture_error(kind, value, trace):
        errors.append(kind.__name__)
        previous(kind, value, trace)

    sys.excepthook = capture_error
    output = os.getenv("TTS_VERIFY_OUTPUT")

    def screenshot(w, name):
        QTest.qWait(70)
        pix = w.grab()
        check(not pix.isNull() and pix.width() > 300, "Window did not render: " + name)
        if output:
            out = Path(output)
            out.mkdir(parents=True, exist_ok=True)
            check(pix.save(str(out / (name + ".png"))), "Could not write verification screenshot")

    with tempfile.TemporaryDirectory(prefix="TTS-check-") as tmp:
        folder = Path(tmp) / "临时 profile"
        folder.mkdir()
        ctx = Context(folder, crypto=None if os.name == "nt" else object(), tray=False)
        try:
            ctx.start(register=False)
            apply_style("light")
            home = ctx.dashboard()
            check(set(home.tools) == set(ACTIONS), "Missing tray tools")
            screenshot(home, "home")
            QTest.mouseClick(home.tools["input"], Qt.LeftButton)
            w = ctx.windows.get("input")
            check(w and w.isVisible(), "Input panel did not open")
            screenshot(w, "input")
            w.close()
            picture = folder / "样例 image.png"
            check(sample().save(str(picture)), "Missing PNG encoder")
            check(read_image(picture).width() == 740, "Cannot read Unicode image path")
            ocr = ctx.ocr_file(picture)
            wait_until(lambda: ocr.raw or (ocr, "ocr") not in ctx.jobs.latest, "OCR timed out")
            check("train" in ocr.raw.lower() and "available" in ocr.raw.lower(), "OCR incorrect")
            if os.name == "nt" and os.environ.get("GITHUB_ACTIONS") == "true":
                check(
                    ocr.source.toPlainText() == "Train tickets are available now.",
                    "Unexpected sample OCR: " + ocr.raw,
                )
            screenshot(ocr, "ocr")
            ocr.close()
            settings = ctx.settings_window()
            for i, page in enumerate(PAGES):
                settings.page(page)
                if i == 1:
                    settings.service.setCurrentIndex(settings.service.findData("deepseek"))
                screenshot(settings, "settings-" + str(i))
            if os.name == "nt":
                ctx.vault.save("deepseek", "temporary-check")
                check(ctx.vault.read("deepseek") == "temporary-check", "DPAPI round trip failed")
                ctx.vault.delete("deepseek", confirmed=True)
            settings.close()
            hist = ctx.history_window()
            wait_until(lambda: hist.reload.isEnabled(), "Usage report timed out")
            screenshot(hist, "history")
            hist.close()
            apply_style("dark")
            screenshot(ctx.dashboard(), "home-dark")
        finally:
            ctx.shutdown()
            app.sendPostedEvents(None, QEvent.DeferredDelete)
            sys.excepthook = previous
    check(not errors, f"Unhandled Qt errors: {errors}")
    return 0
