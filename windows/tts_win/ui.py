"""Shared Qt primitives and per-owner cancellation of background operations."""

import queue
import threading
from itertools import count
from pathlib import Path

from PySide6.QtCore import QObject, Signal, Qt
from PySide6.QtGui import QGuiApplication, QKeySequence, QShortcut
from PySide6.QtWidgets import (
    QApplication,
    QComboBox,
    QHBoxLayout,
    QLabel,
    QMessageBox,
    QPushButton,
    QVBoxLayout,
    QWidget,
    QScrollArea,
)
from shiboken6 import isValid

from .config import error_text
from .translation import Cancellation, Cancelled


class Jobs(QObject):
    """All callbacks run on the event thread, never on a pool thread."""

    ready = Signal(int, object, object)

    def __init__(self, parent=None, size=5):
        super().__init__(parent)
        self.ids = count()
        self.work = queue.Queue()
        self.size = size
        self.jobs = {}
        self.latest = {}
        self.ready.connect(self._complete, Qt.ConnectionType.QueuedConnection)
        for _ in range(size):
            threading.Thread(target=self._worker, daemon=True).start()

    def _worker(self):
        while True:
            item = self.work.get()
            if item is None:
                return
            job, token, run = item
            del item
            result = error = None
            try:
                token.check()
                result = run(token)
            except Exception as exc:
                error = exc
            try:
                self.ready.emit(job, result, error)
            except RuntimeError:
                return
            finally:
                del run, result, error, token

    def shutdown(self):
        for who, key in tuple(self.latest):
            self.cancel(who, key)
        for _ in range(self.size):
            self.work.put(None)

    def start(self, owner, key, run, done, fail):
        self.cancel(owner, key)
        job = next(self.ids)
        token = Cancellation()
        self.jobs[job] = (owner, key, token, done, fail)
        self.latest[owner, key] = job
        self.work.put((job, token, run))
        return token

    def cancel(self, owner, key=None):
        for who, label in tuple(self.latest):
            if who is owner and (key is None or key == label):
                job = self.latest.pop((who, label))
                self.jobs.pop(job)[2].cancel()

    def _complete(self, job, result, error):
        record = self.jobs.pop(job, None)
        if record is None:
            return
        owner, key, token, done, fail = record
        self.latest.pop((owner, key), None)
        if token.event.is_set() or isinstance(error, Cancelled) or not isValid(owner):
            return
        if error is not None:
            fail(error_text(error))
        else:
            done(result)


def apply_style(theme="system"):
    app = QApplication.instance()
    dark = theme == "dark" or (
        theme == "system" and QGuiApplication.styleHints().colorScheme() == Qt.ColorScheme.Dark
    )
    app.setProperty("dark", dark)
    bg, card, text, muted, border, hover, primary, accent = (
        ("#151c29", "#202b3d", "#eef3fc", "#afc1db", "#364961", "#283e5c", "#2875dc", "#86b8ff")
        if dark
        else ("#f1f6fd", "#ffffff", "#152640", "#556a85", "#d3e1f1", "#e3efff", "#1968d5", "#175ab8")
    )
    arrow = Path(__file__).with_name("chevron.svg").as_posix()
    up = Path(__file__).with_name("chevron-up.svg").as_posix()
    app.setStyle("Fusion")
    app.setStyleSheet(f"""
    QWidget {{ font-size: 14px; color: {text}; }}
    QWidget[windowSurface="true"], QDialog, QMessageBox {{ background: {bg}; }}
    QFrame#card, QWidget#card {{ background: {card}; border-radius: 12px; border: 1px solid {border}; }}
    QLabel {{ background: transparent; border: none; }}
    QLabel#title {{ font-size: 21px; font-weight: 650; }}
    QLabel#value {{ font-size: 23px; font-weight: 650; }}
    QLabel#heading {{ font-size: 15px; font-weight: 600; }}
    QLabel#muted, QLabel#hint {{ font-size: 12px; color: {muted}; }}
    QLabel#accent {{ font-size: 13px; color: {accent}; font-weight: 600; }}
    QPushButton, QToolButton, QComboBox, QSpinBox, QLineEdit, QKeySequenceEdit, QPlainTextEdit, QTextEdit,
    QTableWidget, QListWidget {{ border: 1px solid {border}; border-radius: 7px; padding: 6px 10px; background: {card};
      selection-background-color: {primary}; selection-color: white; }}
    QPushButton {{ min-height: 20px; font-weight: 500; }}
    QPushButton:hover, QToolButton:hover, QPushButton:checked, QListWidget::item:selected,
    QMenu::item:selected, QTabBar::tab:selected {{ background: {hover}; color: {accent}; }}
    QPushButton#primary {{ background: {primary}; color: white; border-color: {primary}; font-weight: 600; }}
    QPushButton#primary:hover {{ background: #1c58b5; }}
    QPushButton#link {{ background: transparent; border-color: transparent; color: {accent}; }}
    QPushButton#danger:enabled {{ color: #e04c50; }}
    QPushButton:disabled, QComboBox:disabled, QLineEdit:disabled {{ color: {muted}; background: {bg}; }}
    QComboBox, QLineEdit, QSpinBox {{ min-height: 21px; }}
    QComboBox::drop-down {{ border: none; width: 24px; }}
    QComboBox::down-arrow {{ image: url("{arrow}"); width: 14px; height: 14px; }}
    QSpinBox {{ padding-right: 24px; }}
    QSpinBox::up-button, QSpinBox::down-button {{ width: 20px; border: none; subcontrol-origin: border; }}
    QSpinBox::up-arrow {{ image: url("{up}"); width: 12px; height: 12px; }}
    QSpinBox::down-arrow {{ image: url("{arrow}"); width: 12px; height: 12px; }}
    QPushButton#quickAction {{ min-height: 30px; }}
    QScrollBar:vertical {{ background: transparent; width: 10px; margin: 2px 0; }}
    QScrollBar::handle:vertical {{ background: {border}; border-radius: 4px; min-height: 28px; }}
    QScrollBar::sub-line:vertical, QScrollBar::add-line:vertical {{ height: 0; }}
    QScrollBar::add-page:vertical, QScrollBar::sub-page:vertical {{ background: transparent; }}
    QPlainTextEdit, QTextEdit {{ padding: 11px; font-size: 16px; }}
    QPlainTextEdit:focus, QLineEdit:focus, QComboBox:focus, QPushButton:focus {{ border: 1px solid #5097ee; }}
    QScrollArea, QScrollArea > QWidget > QWidget {{ border: 0; background: transparent; }}
    QMenu, QComboBox QAbstractItemView, QToolTip {{ background: {card}; color: {text}; border: 1px solid {border}; padding: 5px; }}
    QMenu::item {{ padding: 7px 18px; border-radius: 4px; }}
    QListWidget::item {{ padding: 10px 6px; border-radius: 6px; }}
    QTabWidget::pane {{ border: 1px solid {border}; border-radius: 8px; background: {card}; }}
    QTabBar::tab {{ padding: 9px 14px; background: {card}; }}
    QHeaderView::section {{ border: 0; padding: 7px; background: {bg}; font-weight: 600; }}
    QTableWidget {{ gridline-color: {border}; }}
    QProgressBar {{ background: {border}; border: 0; border-radius: 3px; height: 6px; }}
    QProgressBar::chunk {{ background: {primary}; border-radius: 3px; }}
    QCheckBox {{ spacing: 8px; padding: 4px 0; }}
    """)


def label(text="", style="", wrap=False):
    w = QLabel(text)
    w.setTextFormat(Qt.TextFormat.PlainText)
    w.setObjectName(style)
    w.setWordWrap(wrap)
    return w


def button(title, action, style="", tip=""):
    w = QPushButton(title)
    w.setAutoDefault(False)
    w.setObjectName(style)
    w.setCursor(Qt.CursorShape.PointingHandCursor)
    w.setAccessibleName(tip or title)
    if tip:
        w.setToolTip(tip)
    w.clicked.connect(lambda checked=False: action())
    return w


def row(*widgets, gap=8):
    layout = QHBoxLayout()
    layout.setSpacing(gap)
    layout.setContentsMargins(0, 0, 0, 0)
    for w in widgets:
        if w is None:
            layout.addStretch()
        else:
            layout.addWidget(w)
    return layout


def combo(choices, value=None):
    w = QComboBox()
    for code, text in choices.items():
        w.addItem(text, code)
    if value is not None:
        w.setCurrentIndex(max(w.findData(value), 0))
    return w


def column(parent, margin=16, gap=12):
    layout = QVBoxLayout(parent)
    layout.setSpacing(gap)
    layout.setContentsMargins(margin, margin, margin, margin)
    return layout


def scroll(content):
    w = QScrollArea()
    w.setWidgetResizable(True)
    w.setWidget(content)
    return w


def question(parent, title, message):
    return (
        QMessageBox.question(parent, title, message, QMessageBox.Yes | QMessageBox.No, QMessageBox.No)
        == QMessageBox.Yes
    )


def shortcut(parent, key, action):
    item = QShortcut(QKeySequence(key), parent)
    item.activated.connect(action)
    return item


class Window(QWidget):
    def __init__(self, context, title, width=640, height=515):
        super().__init__()
        self.ctx = context
        self.setProperty("windowSurface", True)
        self.setWindowIcon(context.icon)
        self.setWindowTitle(title + " · TTS")
        self.setAttribute(Qt.WidgetAttribute.WA_DeleteOnClose)
        area = QGuiApplication.primaryScreen().availableGeometry()
        self.resize(min(width, area.width() - 20), min(height, area.height() - 60))
        shortcut(self, "Esc", self.close)

    def closeEvent(self, event):
        self.ctx.jobs.cancel(self)
        super().closeEvent(event)

    def notify(self, text):
        self.status.setText(text)

    def show_at(self, pos=None, passive=False):
        if pos is not None:
            screen = QGuiApplication.screenAt(pos) or QGuiApplication.primaryScreen()
            area = screen.availableGeometry()
            x = max(area.left(), min(pos.x(), area.right() - self.width() - 10))
            y = max(area.top(), min(pos.y(), area.bottom() - self.height() - 45))
            self.move(x, y)
        self.setAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating, passive)
        self.show()
        if not passive:
            self.raise_()
            self.activateWindow()

    def pin(self, checked):
        self.setWindowFlag(Qt.WindowType.WindowStaysOnTopHint, checked)
        self.show()
