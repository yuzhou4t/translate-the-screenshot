"""Windows hotkeys, accessibility selection and guarded clipboard fallback."""

import ctypes
from ctypes import wintypes
import os
import time

from PySide6.QtCore import QAbstractNativeEventFilter, QMimeData, QObject, QTimer, Qt
from PySide6.QtGui import QKeySequence
from PySide6.QtWidgets import QApplication

from .config import ACTIONS, UserError

WM_HOTKEY = 0x0312
NOREPEAT = 0x4000


def shortcut_code(text):
    sequence = QKeySequence.fromString(text, QKeySequence.SequenceFormat.PortableText)
    if sequence.count() != 1:
        raise UserError("快捷键需要一个组合键。")
    combo = sequence[0]
    modifiers = combo.keyboardModifiers()
    mask = sum(
        flag
        for key, flag in (
            (Qt.AltModifier, 1),
            (Qt.ControlModifier, 2),
            (Qt.ShiftModifier, 4),
            (Qt.MetaModifier, 8),
        )
        if modifiers & key
    )
    code = combo.key().value
    if Qt.Key_F1.value <= code <= Qt.Key_F24.value:
        code = code - Qt.Key_F1.value + 0x70
    elif not (48 <= code <= 57 or 65 <= code <= 90) or not mask & (1 | 2 | 8):
        raise UserError("请使用 Ctrl / Alt 与字母或数字的组合，也可使用功能键。")
    return mask | NOREPEAT, code


def verify_keys(values):
    result = {}
    for name, text in values.items():
        if not text:
            continue
        code = shortcut_code(text)
        if code in result:
            raise UserError(f"“{ACTIONS[result[code]][0]}”与“{ACTIONS[name][0]}”的快捷键重复。")
        result[code] = name
    return result


class Hotkeys(QAbstractNativeEventFilter):
    def __init__(self, action):
        super().__init__()
        self.action = action
        self.registered = {}
        self.user = ctypes.windll.user32 if os.name == "nt" else None
        QApplication.instance().installNativeEventFilter(self)

    def bind(self, keys):
        desired = verify_keys(keys)
        if not self.user:
            return []
        self.clear()
        failures = []
        for index, ((mask, code), name) in enumerate(desired.items(), 15100):
            if self.user.RegisterHotKey(None, index, mask, code):
                self.registered[index] = name
            else:
                failures.append(keys[name])
        return failures

    def clear(self):
        for ident in self.registered:
            self.user.UnregisterHotKey(None, ident)
        self.registered.clear()

    def nativeEventFilter(self, event_type, message):
        if os.name == "nt" and bytes(event_type).startswith(b"windows"):
            msg = wintypes.MSG.from_address(int(message))
            if msg.message == WM_HOTKEY and msg.wParam in self.registered:
                name = self.registered[msg.wParam]
                QTimer.singleShot(0, lambda: self.action(name))
                return True, 0
        return False, 0


def clipboard_sequence():
    return ctypes.windll.user32.GetClipboardSequenceNumber() if os.name == "nt" else 0


def copy_if_unchanged(sequence, value, clipboard=None, current=clipboard_sequence):
    board = clipboard or QApplication.clipboard()
    if current() != sequence:
        return False
    if isinstance(value, str):
        board.setText(value)
    else:
        board.setImage(value)
    return True


def foreground():
    import win32gui

    return win32gui.GetForegroundWindow()


def selection_text(window):
    """Read the focused text range. Never inspect password fields or another window."""
    import comtypes
    from comtypes import client
    import win32process

    comtypes.CoInitialize()
    try:
        client.gen_dir = None
        mod = client.GetModule(
            str(os.path.join(os.environ["SystemRoot"], "System32", "UIAutomationCore.dll"))
        )
        api = client.CreateObject(mod.CUIAutomation, interface=mod.IUIAutomation)
        control = api.GetFocusedElement()
        if (
            not control
            or foreground() != window
            or control.CurrentIsPassword
            or control.CurrentProcessId != win32process.GetWindowThreadProcessId(window)[1]
        ):
            raise UserError("焦点已变化或为受保护输入框，未读取选中内容。")
        pattern = control.GetCurrentPattern(mod.UIA_TextPatternId)
        if not pattern:
            return ""
        ranges = pattern.QueryInterface(mod.IUIAutomationTextPattern).GetSelection()
        return "\n".join(ranges.GetElement(i).GetText(-1) for i in range(ranges.Length)).strip()
    except UserError:
        raise
    except (OSError, comtypes.COMError, ValueError, AttributeError, ImportError):
        return ""
    finally:
        comtypes.CoUninitialize()


def mime_copy(mime):
    clone = QMimeData()
    if mime:
        size = 0
        for fmt in mime.formats():
            data = mime.data(fmt)
            size += data.size()
            if size > 64 * 1024**2:
                raise UserError("剪贴板内容过大，已跳过模拟复制。请使用输入翻译。")
            clone.setData(fmt, data)
        if mime.hasImage():
            clone.setImageData(mime.imageData())
    return clone


def same_process(owner, window):
    import win32process

    try:
        return bool(
            owner
            and window
            and win32process.GetWindowThreadProcessId(owner)[1]
            == win32process.GetWindowThreadProcessId(window)[1]
        )
    except Exception:
        return False


class Selection(QObject):
    def __init__(self, context):
        super().__init__()
        self.ctx = context
        self.busy = False
        self.timer = QTimer(self, interval=25)
        self.timer.timeout.connect(self._poll)
        self.previous = None

    def start(self, window, done, fail):
        if self.busy:
            fail("正在读取选中文字，请稍候。")
            return
        self.window, self.done, self.fail = window, done, fail
        self.busy = True
        self.deadline = time.monotonic() + 2.5
        self.ctx.jobs.start(self, "selection", lambda t: selection_text(window), self._received, self._abort)
        self.timer.start()

    def _received(self, value):
        if foreground() != self.window:
            self._abort("焦点已变化，已取消划词翻译。")
        elif value:
            self._finish(value)
        else:
            try:
                self.sequence = clipboard_sequence()
                self.previous = mime_copy(QApplication.clipboard().mimeData())
                self.sent = False
                self.changed = None
                self.deadline = time.monotonic() + 1
            except UserError as exc:
                self._abort(str(exc))

    def _finish(self, value):
        self.timer.stop()
        self.busy = False
        self.previous = None
        if value:
            self.done(value)
        else:
            self.fail("未读取到选中的文字。")

    def _abort(self, reason):
        self.timer.stop()
        self.ctx.jobs.cancel(self)
        self.busy = False
        self.previous = None
        self.fail(reason)

    def _poll(self):
        if time.monotonic() > self.deadline or foreground() != self.window:
            self._abort("未取得选中文字或焦点已变化。请重新选择。")
            return
        if self.previous is None:
            return
        user = ctypes.windll.user32
        current = clipboard_sequence()
        if not self.sent:
            if current != self.sequence:
                self._abort("剪贴板已变化，已保留新内容。")
                return
            if any(user.GetAsyncKeyState(code) & 0x8000 for code in (16, 17, 18, 91, 92)):
                return
            self.sent = True
            for key, flags in ((17, 0), (67, 0), (67, 2), (17, 2)):
                user.keybd_event(key, 0, flags, 0)
            return
        if current == self.sequence:
            return
        if self.changed is None:
            self.changed = current
            return
        user.GetClipboardOwner.restype = wintypes.HWND
        if current != self.changed or not same_process(user.GetClipboardOwner(), self.window):
            self._abort("检测到其他复制操作，已保留新内容。")
            return
        clipboard = QApplication.clipboard()
        text = clipboard.text().strip()
        if clipboard_sequence() != current or foreground() != self.window:
            self._abort("剪贴板或焦点已变化，已取消划词翻译。")
            return
        clipboard.setMimeData(self.previous)
        self._finish(text)
