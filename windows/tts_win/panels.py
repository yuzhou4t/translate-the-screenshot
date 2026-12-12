"""Input, selection, OCR and image result windows."""

from pathlib import Path

from PySide6.QtCore import Qt, QTimer, QEvent
from PySide6.QtGui import QImage, QPixmap
from PySide6.QtWidgets import (
    QApplication,
    QPlainTextEdit,
    QLineEdit,
    QCheckBox,
    QLabel,
    QFileDialog,
    QScrollArea,
    QSplitter,
)

from . import network
from .config import SERVICES, DIRECTIONS, MODES, UserError
from .imaging import (
    recognize,
    for_volcano,
    group_lines,
    overlay_text,
    render_overlay,
    image_bytes,
    debug_images,
)
from .signed import submit_image
from .storage import atomic_bytes
from .ui import Window, column, label, row, button, shortcut, combo, question


class TextPanel(Window):
    def __init__(self, ctx, kind="input", text=""):
        title = {
            "input": "输入翻译",
            "selection": "划词翻译",
            "translate": "截图翻译",
            "ocr": "文字识别",
            "file": "图片文件 OCR",
        }[kind]
        super().__init__(ctx, title, 670 if kind == "input" else 610, 520)
        self.kind = kind
        self.auto_paused = False
        self.versions = []
        self.index = -1
        self.raw = ""
        self.formatted = ""
        self.layout_root = content = column(self, 18, 10)
        pin = button("置顶", lambda: self.pin(pin.isChecked()))
        pin.setCheckable(True)
        content.addLayout(row(label(title, "title"), None, button("设置", ctx.settings_window, "link"), pin))
        self.source = QPlainTextEdit()
        self.source.setAccessibleName("原文")
        self.source.setPlainText(text)
        self.source.setPlaceholderText("输入或粘贴要翻译的文字…")
        content.addWidget(self.source, 3)
        if kind in ("file", "ocr", "translate"):
            self.raw_button = button("查看原始 OCR", self.toggle_raw)
            self.raw_button.setCheckable(True)
            self.cleanup = button("AI 修复", lambda: self.run(True), tip="仅修复原文，不翻译")
            content.addLayout(row(self.raw_button, self.cleanup, None, button("复制原文", self.copy_source)))
        settings = ctx.settings
        self.direction = combo({k: k for k in DIRECTIONS}, settings["direction"])
        self.target = QLineEdit(settings["target"])
        self.target.setPlaceholderText("目标语言")
        self.target.setMaximumWidth(87)
        self.target.setVisible(not DIRECTIONS[self.direction.currentData()][1])
        self.mode = combo(MODES, settings["mode"])
        self.go = button("翻译", self.run, "primary", "翻译 (Ctrl+Enter)")
        content.addLayout(row(self.direction, self.target, self.mode, None, self.go))
        self.output = QPlainTextEdit()
        self.output.setAccessibleName("译文")
        self.output.setPlaceholderText("译文将显示在这里")
        self.output.setReadOnly(True)
        content.addWidget(self.output, 3)
        self.back = button("上一版", lambda: self.version(-1))
        self.forward = button("下一版", lambda: self.version(1))
        self.copy = button("复制译文", self.copy_result)
        self.status = label("Ctrl+Enter 翻译   ·   Esc 关闭", "muted", True)
        self.status.setMinimumHeight(19)
        content.addLayout(
            row(
                self.back,
                self.forward,
                None,
                *([button("复制原文", self.copy_source)] if kind in ("input", "selection") else []),
                self.copy,
            )
        )
        content.addWidget(self.status)
        self.version(0)
        shortcut(self, "Ctrl+Return", self.run)
        shortcut(self, "Ctrl+Enter", self.run)
        self.source.textChanged.connect(self.invalidate)
        self.direction.currentIndexChanged.connect(self.new_direction)
        self.target.textChanged.connect(self.invalidate)
        self.mode.currentIndexChanged.connect(self.mode_change)
        self.source.installEventFilter(self)
        self.output.installEventFilter(self)
        self.source.setFocus()

    def eventFilter(self, watched, event):
        # Windows text controls can claim Ctrl+Enter before window QShortcuts.
        # Process the editor event directly and reserve Enter for plain newlines.
        if event.type() in (QEvent.ShortcutOverride, QEvent.KeyPress):
            if (
                event.key() in (Qt.Key_Return, Qt.Key_Enter)
                and event.modifiers() & ~Qt.KeypadModifier == Qt.ControlModifier
            ):
                event.accept()
                if event.type() == QEvent.KeyPress and not event.isAutoRepeat():
                    self.run()
                return True
        return super().eventFilter(watched, event)

    def invalidate(self):
        self.ctx.jobs.cancel(self, "text")
        self.ctx.jobs.cancel(self, "ocr")
        self.go.setText("翻译")
        self.versions.clear()
        self.index = -1
        self.version(0)
        self.notify("Ctrl+Enter 翻译   ·   Esc 关闭")

    def mode_change(self):
        should_repeat = self.index >= 0 or self.go.text() == "停止"
        self.stop()
        if should_repeat and self.source.toPlainText().strip():
            self.run()

    def new_direction(self):
        self.target.setVisible(not DIRECTIONS[self.direction.currentData()][1])
        self.invalidate()

    def load_image(self, image):
        self.notify("正在本机识别文字…")
        language, source = self.ctx.settings["ocr"], self.ctx.settings.languages()[0]
        self.ctx.jobs.start(
            self, "ocr", lambda token: recognize(image, language, source), self._document, self.notify
        )

    def _document(self, document):
        self.raw = document.raw
        self.formatted = document.clean
        self.source.setPlainText(self.formatted)
        self.notify("已在本机识别。AI 修复或翻译会发送上方文字给所选服务。")
        if self.auto_paused:
            self.notify("本机识别已完成。翻译设置已变更，请核对后手动翻译。")
        elif self.kind == "translate":
            self.run()

    def toggle_raw(self):
        raw = self.raw_button.isChecked()
        if raw:
            self.formatted = self.source.toPlainText()
        self.raw_button.setText("查看整理文本" if raw else "查看原始 OCR")
        self.source.setPlainText(self.raw if raw else self.formatted)

    def stop(self):
        self.ctx.jobs.cancel(self, "text")
        self.go.setText("翻译")
        self.notify("已停止")

    def run(self, cleanup=False):
        if self.go.text() == "停止" and not cleanup:
            self.stop()
            return
        text = self.source.toPlainText()
        source, target = DIRECTIONS[self.direction.currentData()]
        target = target or self.target.text().strip()
        mode = "cleanup" if cleanup else self.mode.currentData()
        self.go.setText("停止")
        self.notify("正在修复原文…" if cleanup else "正在翻译…")
        engine = self.ctx.engine

        def success(result):
            self.go.setText("翻译")
            if cleanup:
                self.raw_button.setChecked(False)
                self.raw_button.setText("查看原始 OCR")
                self.formatted = result.text
                self.source.setPlainText(result.text)
                self.notify(SERVICES[result.provider].name + " · 已修复原文")
            else:
                self.versions = (self.versions + [(result, mode)])[-10:]
                self.index = len(self.versions) - 1
                self.version(0)

        def failure(message):
            self.go.setText("翻译")
            self.notify(message)

        self.ctx.jobs.start(
            self, "text", lambda t: engine.translate(text, source, target, mode, t), success, failure
        )

    def version(self, delta):
        if self.versions:
            self.index = min(len(self.versions) - 1, max(0, self.index + delta))
            result, mode = self.versions[self.index]
            self.output.setPlainText(result.text)
            self.notify(
                f"{SERVICES[result.provider].name}   ·   {MODES[mode]}   ·   {self.index + 1}/{len(self.versions)}"
            )
        else:
            self.output.clear()
        self.back.setEnabled(self.index > 0)
        self.forward.setEnabled(self.index + 1 < len(self.versions))
        self.copy.setEnabled(bool(self.versions))

    def copy_source(self):
        if text := self.source.toPlainText():
            QApplication.clipboard().setText(text)
            self.notify("已复制原文")

    def copy_result(self):
        if text := self.output.toPlainText():
            QApplication.clipboard().setText(text)
            self.notify("已复制译文")


class ImagePanel(Window):
    def __init__(self, context, image, mode):
        super().__init__(context, "图片翻译", 924, 640)
        self.source = image
        self.output = image
        self.mode = mode
        self.document, self.lines, self.translations = None, [], {}
        self.raw = ""
        self.cache = {}
        self.zoom = 0
        self.cloud_result = False
        self.content = layout = column(self)
        self.title = label("图片翻译", "title")
        self.cancel = button("停止", self.stop)
        self.local = button("本地坐标翻译", lambda: self.start("local"))
        self.api = button("API 高质量重译", lambda: self.start("api"), "primary")
        self.retry = button("重试火山", lambda: self.start("volc"))
        self.retry.setVisible(mode == "volc")
        layout.addLayout(row(self.title, None, self.cancel, self.local, self.api, self.retry))
        self.viewer = QScrollArea()
        self.viewer.setAlignment(Qt.AlignmentFlag.AlignCenter)
        self.picture = QLabel()
        self.viewer.setWidget(self.picture)
        self.split = QSplitter(Qt.Orientation.Horizontal)
        self.split.addWidget(self.viewer)
        self.notes = QPlainTextEdit()
        self.notes.setPlaceholderText("原文与分区译文")
        self.notes.setReadOnly(True)
        self.split.addWidget(self.notes)
        self.split.setSizes([630, 235])
        layout.addWidget(self.split, 1)
        self.original = QCheckBox("查看原图")
        self.original.toggled.connect(self.draw)
        self.zoom_label = label("适合窗口", "muted")
        layout.addLayout(
            row(
                self.original,
                None,
                button("−", lambda: self.scale(0.8)),
                self.zoom_label,
                button("+", lambda: self.scale(1.25)),
                button("适合窗口", lambda: self.scale(0)),
            )
        )
        self.status = label("已载入原图", "muted", True)
        layout.addWidget(self.status)
        layout.addLayout(
            row(
                button("翻译设置", context.settings_window),
                button("调试资料", self.save_debug),
                None,
                button("复制 OCR", self.copy_text),
                button("复制图片", self.copy_image),
                button("保存 PNG", self.save_image, "primary"),
            )
        )
        self.draw()
        self.cancel.setEnabled(False)

    def resizeEvent(self, event):
        super().resizeEvent(event)
        if hasattr(self, "picture") and not self.zoom:
            QTimer.singleShot(0, self.draw)

    def draw(self):
        image = self.source if self.original.isChecked() else self.output
        area = self.viewer.viewport().size()
        self.factor = self.zoom or min(area.width() / image.width(), area.height() / image.height(), 1)
        width = max(1, int(image.width() * self.factor))
        self.picture.setPixmap(
            QPixmap.fromImage(image).scaledToWidth(width, Qt.TransformationMode.SmoothTransformation)
        )
        self.picture.adjustSize()
        self.zoom_label.setText(f"{self.factor:.0%}")

    def scale(self, change):
        max_zoom = min(4.0, (32_000_000 / (self.source.width() * self.source.height())) ** 0.5)
        self.zoom = min(max_zoom, max(0.05, self.factor * change)) if change else 0
        self.draw()

    def stop(self):
        self.ctx.jobs.cancel(self, "image")
        self.cancel.setEnabled(False)
        self.notify("已停止。已提交的火山图片请求仍会计数。")

    def start(self, mode):
        settings = self.ctx.settings
        if mode == "volc" and not settings["upload"]:
            if not question(
                self,
                "允许上传完整截图？",
                "火山图片翻译会将整张截图发送至火山官方服务。每个自然月最多提交 100 次，失败也计数。可在设置中撤销。",
            ):
                self.notify("未上传。可选择本地坐标翻译。")
                return
            settings.update(upload=True)
        self.mode = mode
        self.title.setText({"local": "本地坐标翻译", "api": "API 坐标翻译", "volc": "火山图片翻译"}[mode])
        self.cancel.setEnabled(True)
        src, dst = settings.languages()
        ocr = settings["ocr"]
        base, engine, vault = self.source, self.ctx.engine, self.ctx.vault
        if mode == "volc":
            self.notify("正在核对用量并请求火山图片翻译…")

            def run(t):
                t.check()
                data, text = submit_image(settings, vault, for_volcano(base), dst, network.send, t.check)
                result = QImage.fromData(data)
                if result.isNull():
                    raise UserError("无法显示云端返回图片，已保留原图。")
                return result, text

            def done(value):
                self.output, self.raw = value
                self.cloud_result = True
                self.notes.setPlainText(self.raw)
                self.updated("火山图片翻译完成")

            self.ctx.jobs.start(self, "image", run, done, self.failed)
            return

        def translate(document):
            self.document = document
            self.raw = document.raw
            self.lines = lines = group_lines(document.lines)
            self.notes.setPlainText(document.clean)
            self.notify(f"正在翻译 {len(lines)} 个区域…")
            previous = self.translations.copy()
            key = (settings["primary"], settings["backup"], self.ctx.revision)
            cache = self.cache.setdefault(key, {})

            def worker(t):
                values, errors = overlay_text(lines, engine, src, dst, mode == "local", t, previous, cache)
                t.check()
                if errors and values == previous:
                    raise UserError(errors[0])
                return values, errors, render_overlay(base, lines, values)

            def finish(result):
                self.translations, errors, self.output = result
                self.cloud_result = False
                self.notes.setPlainText(
                    "\n\n".join(
                        f"{line.text}\n{self.translations.get(i, '—')}" for i, line in enumerate(lines)
                    )
                )
                self.updated(
                    f"{len(errors)} 个区域未更新，保留先前结果或原文。" if errors else "坐标翻译已完成"
                )

            self.ctx.jobs.start(self, "image", worker, finish, self.failed)

        if self.document is not None:
            translate(self.document)
        else:
            self.notify("正在本机识别文字和位置…")
            self.ctx.jobs.start(self, "image", lambda t: recognize(base, ocr, src), translate, self.failed)

    def updated(self, message):
        self.cancel.setEnabled(False)
        self.original.setChecked(False)
        self.draw()
        self.notify(message)
        if self.ctx.settings["debug"]:
            self.write_debug()

    def failed(self, message):
        self.cancel.setEnabled(False)
        self.notify(message)

    def copy_image(self):
        QApplication.clipboard().setImage(self.source if self.original.isChecked() else self.output)
        self.notify("图片已复制")

    def copy_text(self):
        if self.raw:
            QApplication.clipboard().setText(self.raw)
            self.notify("已复制 OCR 文字")
        else:
            self.notify("没有可复制的 OCR 文字。")

    def save_image(self):
        path, _ = QFileDialog.getSaveFileName(self, "保存图片", "TTS.png", "PNG (*.png)")
        if path:
            data = self.source if self.original.isChecked() else self.output
            self.ctx.jobs.start(
                self,
                "save",
                lambda t: atomic_bytes(Path(path), image_bytes(data)),
                lambda _: self.notify("已保存 PNG"),
                self.notify,
            )

    def write_debug(self):
        folder = self.ctx.settings.folder / "Debug"
        base, out = self.source, self.output
        self.ctx.jobs.start(
            self,
            "debug",
            lambda t: debug_images(folder, base, out),
            lambda _: self.notify("调试图片已写入 " + str(folder)),
            self.notify,
        )

    def save_debug(self):
        if question(self, "保存调试图片？", "将在本机保存原图和结果图，下次启动时清理超过 3 天的调试图片。"):
            self.write_debug()
