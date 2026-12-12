"""Windows desktop composition and resident tray lifecycle."""

import hashlib
import os
from pathlib import Path
import sys

from PySide6.QtCore import QLockFile, QObject, QTimer, QUrl
from PySide6.QtGui import QColor, QCursor, QDesktopServices, QIcon, QPainter, QPixmap
from PySide6.QtNetwork import QLocalServer, QLocalSocket
from PySide6.QtWidgets import QApplication, QFileDialog, QMenu, QMessageBox, QSystemTrayIcon
from shiboken6 import isValid

from .accounts import Accounts
from .capture import Capture
from .config import ACTIONS, ASSETS, Settings, UserError, Vault, data_dir, error_text
from .dashboard_panel import Dashboard
from .desktop import Hotkeys, Selection, clipboard_sequence, copy_if_unchanged, foreground
from .history import Archive, today
from .history_panel import HistoryPanel
from .imaging import prune_debug, read_image, recognize
from .panels import ImagePanel, TextPanel
from .quota import QuotaStore
from .record_panel import RecordPanel
from .settings_panel import SettingsPanel
from .translation import Translator
from .ui import Jobs, apply_style, question


def app_icon():
    pixmap = QPixmap(str(ASSETS / "AppIconSource.png"))
    if pixmap.isNull():
        raise UserError("缺少 TTS 图标，请完整解压 Windows 发布包。")
    from PySide6.QtCore import Qt

    return QIcon(pixmap.scaled(256, 256, Qt.KeepAspectRatio, Qt.SmoothTransformation))


def prepare():
    app = QApplication.instance() or QApplication([sys.argv[0]])
    app.setApplicationName("TTS")
    app.setOrganizationName("Translate the Screenshot")
    app.setQuitOnLastWindowClosed(False)
    return app


class Instance(QObject):
    """A second launch surfaces the resident window instead of starting a second recorder."""

    def __init__(self, folder, show):
        super().__init__()
        self.lock = QLockFile(str(folder / "running.lock"))
        self.lock.setStaleLockTime(0)
        self.server = QLocalServer(self)
        self.server.setSocketOptions(QLocalServer.SocketOption.UserAccessOption)
        self.show = show
        self.name = "TTS-" + hashlib.sha256(os.fsencode(folder)).hexdigest()[:32]
        self.server.newConnection.connect(self.connected)

    def acquire(self):
        if self.lock.tryLock(0):
            if not self.server.listen(self.name):
                self.lock.unlock()
                raise UserError("无法初始化本地通信，请检查当前账号的权限。")
            return True
        client = QLocalSocket()
        client.connectToServer(self.name)
        if not client.waitForConnected(1000):
            raise UserError("TTS 正在运行或启动中，请从系统托盘打开。")
        client.disconnectFromServer()
        return False

    def connected(self):
        while self.server.hasPendingConnections():
            self.server.nextPendingConnection().deleteLater()
        self.show()

    def close(self):
        self.server.close()
        if self.lock.isLocked():
            self.lock.unlock()


class Context(QObject):
    def __init__(self, folder, crypto=None, tray=True):
        super().__init__()
        self.settings = Settings(folder)
        self.vault = Vault(folder, crypto)
        self.accounts = Accounts(folder, self.vault.crypto)
        self.engine = Translator(self.settings, self.vault)
        self.icon = app_icon()
        self.revision = 0
        self.windows = {}
        self.jobs = Jobs(self)
        self.capture = Capture()
        self.selection = Selection(self)
        self.quota = QuotaStore(self)
        self.keys = Hotkeys(self.action)
        self.key_warning = ""
        self.record_status = ""
        self.recorder = RecordPanel(self)
        self.previous = None
        self.archive_attempts = {}
        self.archive_timer = QTimer(self, interval=3600000)
        self.archive_timer.timeout.connect(self.archive_due)
        self.with_tray = tray
        self.tray = QSystemTrayIcon(self.icon, self)
        self.tray.setToolTip("TTS · 截图与翻译")
        self.tray.activated.connect(self.activated)
        self.menu = QMenu()
        self.tray.setContextMenu(self.menu)
        self.render_menu()
        self.quitting = False

    def start(self, register=True):
        QApplication.setWindowIcon(self.icon)
        apply_style(self.settings["theme"])
        if self.with_tray:
            self.tray.show()
        if register:
            try:
                self.key_status(self.keys.bind(self.settings["keys"]))
            except UserError as exc:
                self.key_warning = str(exc)
        self.quota.configure()
        self.dashboard()
        self.jobs.start(
            self, "prune", lambda t: prune_debug(self.settings.folder / "Debug"), lambda _: None, self.message
        )
        self.archive_timer.start()
        self.archive_due()
        self.quota.refresh_all()

    def key_status(self, conflicts):
        self.key_warning = "快捷键被占用 · " + "、".join(conflicts) if conflicts else ""

    def render_menu(self):
        self.menu.clear()
        self.menu.addAction("打开 TTS", self.dashboard)
        self.menu.addSeparator()
        for key in self.settings["quickOrder"]:
            title, _ = ACTIONS[key]
            sequence = self.settings["keys"][key]
            item = self.menu.addAction(title + ("\t" + sequence if sequence else ""))
            item.triggered.connect(lambda checked=False, name=key: self.action(name))
        self.menu.addSeparator()
        self.menu.addAction("累计用量…", self.history_window)
        self.menu.addAction("设置…", lambda: self.settings_window())
        self.menu.addSeparator()
        self.menu.addAction("退出 TTS", self.quit)

    def activated(self, reason):
        if reason in (QSystemTrayIcon.Trigger, QSystemTrayIcon.DoubleClick):
            if self.recorder.busy():
                self.recorder.display()
            else:
                self.dashboard()

    def window(self, key, build):
        w = self.windows.get(key)
        if w is None or not isValid(w):
            w = build()
            self.windows[key] = w

            def release():
                if self.windows.get(key) is w:
                    self.windows.pop(key, None)

            w.destroyed.connect(release)
        return w

    def dashboard(self):
        self.remember_foreground()
        self.quota.refresh_stale()
        w = self.window("dashboard", lambda: Dashboard(self))
        w.rebuild()
        w.show_at()
        return w

    def settings_window(self, page=None):
        w = self.window("settings", lambda: SettingsPanel(self))
        if isinstance(page, str):
            w.page(page)
        w.show_at()
        return w

    def changing_provider(self, name=None, *, change_default=False, revoke_upload=False):
        """Never route pending text or screenshots to a newly configured destination."""
        change_text = change_default or name in (self.settings["primary"], self.settings["backup"])
        change_image = revoke_upload or name == "volcengine"
        for window, label in tuple(self.jobs.latest):
            if isinstance(window, TextPanel) and change_text:
                if label == "ocr" and window.kind == "translate":
                    # Local recognition can finish. Require a fresh click before upload.
                    window.auto_paused = True
                elif label == "text":
                    window.stop()
                    window.notify("翻译设置已变更，已停止。请核对后重新翻译。")
            elif isinstance(window, ImagePanel) and label == "image":
                if (window.mode == "api" and change_text) or (window.mode == "volc" and change_image):
                    window.stop()
                    window.notify("翻译设置或授权已变更，已停止。已提交的请求无法撤回。")

    def settings_changed(self):
        self.revision += 1
        apply_style(self.settings["theme"])
        self.render_menu()
        self.quota.configure()
        if "dashboard" in self.windows:
            self.windows["dashboard"].rebuild()

    def history_window(self):
        w = self.window("history", lambda: HistoryPanel(self))
        w.show_at()
        w.load()
        return w

    def archive_due(self):
        archive = Archive(self.settings.folder)

        def done(result):
            if result and "history" in self.windows:
                self.windows["history"].load()

        # Independent schedules: a missing CC Switch database must not block Cursor.
        for option, collect in (
            ("monthly", lambda t: archive.local(due=True)),
            ("monthlyCursor", lambda t: archive.cursor(due=True, check=t.check)),
        ):
            if not self.settings[option]:
                self.jobs.cancel(self, option)
                self.archive_attempts.pop(option, None)
                continue
            if self.archive_attempts.get(option) == today() or (self, option) in self.jobs.latest:
                continue
            self.archive_attempts[option] = today()
            self.jobs.start(self, option, collect, done, self.message)

    def open_folder(self):
        QDesktopServices.openUrl(QUrl.fromLocalFile(str(self.settings.folder)))

    def record_changed(self, text):
        self.record_status = text
        icon = self.icon
        if text:
            image = self.icon.pixmap(64, 64)
            paint = QPainter(image)
            paint.setRenderHint(QPainter.Antialiasing)
            paint.setPen(QColor("white"))
            paint.setBrush(QColor("#EA323B"))
            paint.drawEllipse(31, 31, 32, 32)
            paint.end()
            icon = QIcon(image)
        self.tray.setIcon(icon)
        self.tray.setToolTip("TTS · " + (text or "截图与翻译"))
        if "dashboard" in self.windows:
            w = self.windows["dashboard"]
            if "record" in w.tools:
                key = self.settings["keys"]["record"]
                w.tools["record"].caption.setText(text or ACTIONS["record"][0])
                w.tools["record"].key_label.setText("" if text else key)

    def message(self, text):
        if self.quitting:
            return
        if self.with_tray and QSystemTrayIcon.isSystemTrayAvailable() and QSystemTrayIcon.supportsMessages():
            self.tray.showMessage("TTS", text, QSystemTrayIcon.Information, 4000)
        else:
            self.dashboard().notify(text)

    def remember_foreground(self):
        if os.name != "nt":
            return
        import win32process

        try:
            hwnd = foreground()
            pid = win32process.GetWindowThreadProcessId(hwnd)[1]
            if hwnd and pid != os.getpid():
                self.previous = (hwnd, pid)
        except Exception:
            pass

    def select(self):
        import win32gui
        import win32process

        try:
            self.remember_foreground()
            if not self.previous:
                raise UserError("请在其他窗口选中文字后使用划词翻译。")
            hwnd, pid = self.previous
            if not win32gui.IsWindow(hwnd) or win32process.GetWindowThreadProcessId(hwnd)[1] != pid:
                raise UserError("原窗口已关闭，请重新选择。")
            if hwnd != foreground():
                win32gui.SetForegroundWindow(hwnd)
            if hwnd != foreground():
                raise UserError("请在原窗口中使用划词翻译快捷键。")
            self.selection.start(hwnd, self.selected, self.message)
        except Exception as exc:
            self.message(error_text(exc))

    def selected(self, text):
        w = self.window(object(), lambda: TextPanel(self, "selection", text))
        w.show_at(QCursor.pos(), passive=True)
        w.run()

    def action(self, name):
        if self.quitting:
            return
        if self.capture.pickers:
            self.message("请先完成或取消当前框选。")
            return
        if name == "input":
            w = self.window("input", lambda: TextPanel(self))
            w.show_at()
            w.source.setFocus()
            return w
        if name == "record":
            self.recorder.display()
            return
        if name == "file":
            file, _ = QFileDialog.getOpenFileName(
                None, "选择图片", "", "图片 (*.png *.jpg *.jpeg *.bmp *.webp *.tif *.tiff);;所有文件 (*)"
            )
            if file:
                self.ocr_file(Path(file))
            return
        if "dashboard" in self.windows:
            self.windows["dashboard"].hide()
        if name == "selection":
            self.remember_foreground()
            QTimer.singleShot(140, self.select)
            return
        if self.recorder.blocks_capture():
            self.message("请先结束录屏或取消录屏选区，再进行截图。")
            return
        sequence = clipboard_sequence()

        def pick():
            if self.quitting or self.recorder.blocks_capture():
                return
            try:
                self.capture.start(
                    name, lambda image, screen, box: self.received(name, image, sequence), lambda: None
                )
            except Exception as exc:
                self.message(error_text(exc))

        QTimer.singleShot(145, pick)

    def ocr_file(self, path):
        w = self.window(object(), lambda: TextPanel(self, "file"))
        w.show_at()
        w.notify("正在打开图片…")
        self.jobs.start(w, "ocr", lambda t: read_image(path), w.load_image, w.notify)
        return w

    def received(self, mode, image, sequence):
        if mode == "capture":
            if not copy_if_unchanged(sequence, image):
                if question(None, "剪贴板内容已变化", "仍要用本次截图替换新内容吗？"):
                    QApplication.clipboard().setImage(image)
            return
        if mode == "silent":
            language, source = self.settings["ocr"], self.settings.languages()[0]

            def copied(text):
                if not copy_if_unchanged(sequence, text):
                    w = self.window(object(), lambda: TextPanel(self, "ocr", text))
                    w.raw, w.formatted = text, text
                    w.show_at(QCursor.pos(), passive=True)
                    w.notify("剪贴板已更新，已保留新内容。需要时可手动复制原文。")

            self.jobs.start(
                self, "silent", lambda t: recognize(image, language, source).clean, copied, self.message
            )
            return
        if mode in ("local", "api", "volc"):
            w = self.window(object(), lambda: ImagePanel(self, image, mode))
            w.show_at()
            w.start(mode)
        else:
            w = self.window(object(), lambda: TextPanel(self, mode))
            w.show_at(QCursor.pos(), passive=True)
            w.load_image(image)
        return w

    def quit(self):
        if self.quitting:
            return
        if self.quota.switching or ("settings" in self.windows and self.windows["settings"].installing):
            self.message("账号操作或语言包安装正在进行，请完成后退出。")
            return
        self.recorder.request_quit(QApplication.quit)

    def shutdown(self):
        if self.quitting:
            return
        self.quitting = True
        self.quota.timer.stop()
        self.archive_timer.stop()
        self.keys.clear()
        QApplication.instance().removeNativeEventFilter(self.keys)
        self.capture.cancel()
        self.tray.hide()
        for w in list(self.windows.values()):
            if isValid(w):
                w.close()
        self.recorder.hide()
        self.recorder.jobs.shutdown()
        self.jobs.shutdown()


def run():
    app = prepare()
    folder = data_dir()
    folder.mkdir(parents=True, exist_ok=True)
    instance = Instance(folder, lambda: ctx.dashboard())
    if not instance.acquire():
        return 0
    try:
        ctx = Context(folder)
        app.aboutToQuit.connect(ctx.shutdown)

        def unexpected(kind, error, traceback):
            if kind is KeyboardInterrupt:
                ctx.quit()
            else:
                ctx.message(error_text(error))

        sys.excepthook = unexpected
        ctx.start()
        if not QSystemTrayIcon.isSystemTrayAvailable():
            QMessageBox.information(None, "TTS", "当前系统未提供托盘。关闭面板后可再次运行 TTS 打开窗口。")
        return app.exec()
    finally:
        instance.close()
