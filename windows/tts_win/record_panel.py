"""Recording setup, accessible controls and graceful shutdown."""

import os
import subprocess
from pathlib import Path

from PySide6.QtCore import QTimer, Qt, QUrl, QStandardPaths
from PySide6.QtGui import QDesktopServices
from PySide6.QtWidgets import QCheckBox, QComboBox, QWidget

from .config import UserError, error_text
from .recording import Options, Recorder, targets, region
from .ui import Jobs, column, row, label, button, question, shortcut


class RecordPanel(QWidget):
    def __init__(self, ctx, list_targets=targets):
        super().__init__()
        self.ctx = ctx
        self.jobs = Jobs(self, 1)
        self.list_targets = list_targets
        self.recorder = None
        self.on_exit = None
        self.result = None
        self.phase = "idle"
        self.choosing_region = False
        self.setWindowTitle("TTS · 录屏")
        self.setWindowIcon(ctx.icon)
        self.setProperty("windowSurface", True)
        self.setWindowFlag(Qt.WindowType.WindowStaysOnTopHint)
        self.setFixedWidth(490)
        layout = column(self)
        self.title = label("录制屏幕", "title")
        self.clock = label("00:00", "value")
        layout.addLayout(row(self.title, None, self.clock))
        self.select = QComboBox()
        self.select.setMinimumContentsLength(20)
        self.select.setSizeAdjustPolicy(QComboBox.AdjustToMinimumContentsLengthWithIcon)
        self.select.setAccessibleName("录制目标")
        layout.addWidget(self.select)
        self.system = QCheckBox("系统声音")
        self.mic = QCheckBox("麦克风")
        self.cursor = QCheckBox("显示光标")
        layout.addLayout(row(self.system, self.mic, self.cursor, None))
        self.status = label("", "muted", True)
        layout.addWidget(self.status)
        self.start = button("开始录制", self.choose, "primary")
        self.pause = button("暂停", self.toggle)
        self.cancel = button("取消", self.discard, "danger")
        self.save = button("停止并保存", self.stop, "primary")
        self.open_file = button("打开视频", self.launch, "primary")
        self.reveal = button("在资源管理器中显示", self.explore)
        self.again = button("新录屏", self.setup)
        layout.addLayout(
            row(self.cancel, self.again, None, self.pause, self.save, self.start, self.reveal, self.open_file)
        )
        self.countdown = QTimer(self, interval=1000)
        self.countdown.timeout.connect(self.tick)
        self.watch = QTimer(self, interval=500)
        self.watch.timeout.connect(self.elapsed)
        shortcut(self, "Esc", self.close)

    def blocks_capture(self):
        return (
            self.choosing_region
            or self.busy()
            or self.phase == "countdown"
            or (self.phase == "idle" and self.isVisible())
        )

    def display(self):
        if self.choosing_region:
            return
        if self.phase == "idle":
            self.setup()
        self.showNormal()
        self.raise_()
        self.activateWindow()

    def setup(self):
        self.result = None
        self.recorder = None
        self.select.clear()
        try:
            for target in self.list_targets():
                self.select.addItem(target.title, target)
        except Exception as error:
            self.status.setText(error_text(error))
        self.select.addItem("自定义区域 · 拖动框选", None)
        self.system.setChecked(True)
        self.cursor.setChecked(True)
        self.mic.setChecked(False)
        self.clock.setText("00:00")
        self.state("idle", "3 秒后开始。视频保存在下载文件夹，H.264 MP4 · 30 fps。")

    def state(self, phase, note=""):
        self.phase = phase
        self.title.setText(
            {
                "idle": "录制屏幕",
                "countdown": "即将开始",
                "active": "正在录屏",
                "paused": "已暂停",
                "saving": "正在保存",
                "saved": "录屏已保存",
                "failed": "录屏未完成",
            }[phase]
        )
        for widget in (self.select, self.system, self.mic, self.cursor, self.start):
            widget.setVisible(phase == "idle")
        self.pause.setText("继续" if phase == "paused" else "暂停")
        self.pause.setVisible(phase in ("paused", "active"))
        self.save.setVisible(phase in ("paused", "active"))
        self.cancel.setVisible(phase in ("idle", "paused", "active", "countdown"))
        self.open_file.setVisible(phase == "saved")
        self.reveal.setVisible(phase == "saved")
        self.again.setVisible(phase in ("saved", "failed"))
        self.status.setText(note)
        self.adjustSize()
        self.ctx.record_changed(self.title.text() if self.busy() else "")

    def choose(self):
        self.options = Options(self.system.isChecked(), self.mic.isChecked(), self.cursor.isChecked())
        target = self.select.currentData()
        if target is None:
            self.choosing_region = True
            self.hide()

            def choose_rect(image, screen, box):
                try:
                    self.prepare(region(screen.name(), box))
                except UserError as exc:
                    self.failed(str(exc))

            def launch_picker():
                self.choosing_region = False
                if self.ctx.quitting:
                    return
                try:
                    self.ctx.capture.start("record", choose_rect, self.display)
                except UserError as exc:
                    self.failed(str(exc))

            QTimer.singleShot(150, launch_picker)
        else:
            self.prepare(target)

    def prepare(self, target):
        self.target = target
        self.remaining = 3
        self.clock.setText("3")
        self.state("countdown", target.title)
        self.countdown.start()
        self.show()

    def tick(self):
        self.remaining -= 1
        self.clock.setText(str(self.remaining))
        if self.remaining > 0:
            return
        self.countdown.stop()
        self.hide()
        directory = QStandardPaths.writableLocation(QStandardPaths.DownloadLocation)
        if not directory:
            self.failed("未找到下载文件夹。")
            return
        self.recorder = Recorder(Path(directory), self.target, self.options)
        self.state("active", "点击托盘图标或再次按录屏快捷键可控制录制。")
        self.watch.start()
        recorder = self.recorder
        self.jobs.start(self, "movie", lambda t: recorder.run(), self.finished, self.failed)

    def elapsed(self):
        seconds = int(self.recorder.timeline.elapsed())
        stamp = f"{seconds // 60:02d}:{seconds % 60:02d}"
        self.clock.setText(stamp)
        self.ctx.record_changed(self.title.text() + " " + stamp)

    def toggle(self):
        if self.recorder and self.phase in ("active", "paused"):
            self.recorder.timeline.toggle()
            self.state("paused" if self.recorder.timeline.paused is not None else "active", self.target.title)

    def busy(self):
        return self.phase in ("active", "paused", "saving")

    def stop(self, discard=False):
        if self.recorder and self.phase in ("active", "paused"):
            self.watch.stop()
            self.state("saving", "正在释放录制设备，请稍候。")
            self.recorder.stop(discard)

    def discard(self):
        if self.phase in ("active", "paused"):
            if question(self, "放弃本次录屏？", "本次录制内容将被删除，无法撤销。"):
                self.stop(True)
        else:
            self.countdown.stop()
            self.hide()
            self.phase = "idle"

    def finished(self, path):
        self.result = path
        self.watch.stop()
        if path:
            self.state("saved", str(path))
            self.show()
        else:
            self.hide()
            self.state("idle")
        if self.on_exit:
            self.on_exit()

    def failed(self, message):
        self.watch.stop()
        self.countdown.stop()
        self.on_exit = None
        self.state("failed", message)
        self.show()

    def launch(self):
        QDesktopServices.openUrl(QUrl.fromLocalFile(str(self.result)))

    def explore(self):
        subprocess.Popen([str(Path(os.environ["SystemRoot"]) / "explorer.exe"), "/select,", str(self.result)])

    def request_quit(self, done):
        if not self.busy():
            self.countdown.stop()
            done()
        elif self.phase == "saving" or question(self, "仍在录屏", "停止并保存当前录屏后退出 TTS？"):
            self.on_exit = done
            self.stop()

    def closeEvent(self, event):
        if self.phase == "countdown":
            self.discard()
        if not self.busy():
            self.phase = "idle"
        self.hide()
        event.ignore()
