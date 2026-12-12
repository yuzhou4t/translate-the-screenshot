"""Freeze every display before showing any controls. Pick within a single display."""

from PySide6.QtCore import QPoint, QRect, Qt
from PySide6.QtGui import QColor, QPainter, QPen
from PySide6.QtWidgets import QApplication, QWidget, QInputDialog, QButtonGroup

from .config import UserError, error_text
from .imaging import Mark, annotated, scaled_rect
from .ui import row, button, label


def clamped(box, bounds):
    box = QRect(box)
    box.moveLeft(max(0, min(box.x(), bounds.width() - box.width())))
    box.moveTop(max(0, min(box.y(), bounds.height() - box.height())))
    return box


def edges(rect, point):
    if not rect.adjusted(-5, -5, 5, 5).contains(point):
        return ""
    hor = "l" if abs(rect.left() - point.x()) <= 5 else "r" if abs(rect.right() - point.x()) <= 5 else ""
    ver = "t" if abs(rect.top() - point.y()) <= 5 else "b" if abs(rect.bottom() - point.y()) <= 5 else ""
    return hor + ver


class Picker(QWidget):
    def __init__(self, screen, frozen, mode, finish, cancel):
        super().__init__(
            None, Qt.WindowType.FramelessWindowHint | Qt.WindowType.WindowStaysOnTopHint | Qt.WindowType.Tool
        )
        self.mode, self.finish, self.cancel = mode, finish, cancel
        self.screen_ref = screen
        self.setScreen(screen)
        self.setGeometry(screen.geometry())
        self.scale = frozen.width() / self.width()
        self.frozen = frozen
        self.frozen.setDevicePixelRatio(1)
        self.setMouseTracking(True)
        self.setCursor(Qt.CursorShape.CrossCursor)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        self.box = QRect()
        self.marks = []
        self.drag = ""
        self.draft = None
        self.tool = "move"
        self.preview = None
        self.tools = QWidget(self)
        self.tools.setObjectName("card")
        self.group = QButtonGroup(self.tools)
        entries = []
        if mode == "capture":
            for name, title in (
                ("move", "移动"),
                ("rect", "矩形"),
                ("arrow", "箭头"),
                ("text", "文字"),
                ("mosaic", "马赛克"),
            ):
                item = button(title, lambda n=name: self.set_tool(n))
                item.setCheckable(True)
                item.setChecked(name == "move")
                self.group.addButton(item)
                entries.append(item)
            self.undo_button = button("撤销", self.undo, tip="撤销上一步标注 (Ctrl+Z)")
            self.undo_button.setEnabled(False)
            entries.append(self.undo_button)
        title = {"capture": "复制", "record": "选定区域"}.get(mode, "确定")
        entries.extend([button("取消", self.cancel), button(title, self.accept, "primary")])
        toolbar = row(*entries, gap=4)
        toolbar.setContentsMargins(6, 6, 6, 6)
        self.tools.setLayout(toolbar)
        self.tools.adjustSize()
        self.tools.hide()
        self.badge = label("拖动框选   ·   Esc 取消")
        self.badge.setParent(self)
        self.badge.setStyleSheet("background: #142540; color: white; border-radius: 5px; padding: 6px 10px;")
        self.badge.adjustSize()
        self.badge.move((self.width() - self.badge.width()) // 2, 25)

    def set_tool(self, name):
        self.tool = name
        self.setCursor(Qt.CursorShape.SizeAllCursor if name == "move" else Qt.CursorShape.CrossCursor)

    def undo(self):
        if self.marks:
            self.marks.pop()
            self.preview = None
            self.undo_button.setEnabled(bool(self.marks))
            self.update(self.box)

    def _move(self, amount):
        self.box = clamped(self.box.translated(amount), self.rect())
        self.preview = None
        self._position()
        self.update()

    def _position(self):
        rect = self.box
        dims = scaled_rect(rect, self.scale)
        self.badge.setText(f"{dims.width()} × {dims.height()} px")
        self.badge.adjustSize()
        self.badge.move(
            max(0, min(rect.left(), self.width() - self.badge.width())),
            max(0, rect.top() - self.badge.height() - 5),
        )
        y = rect.bottom() + 9
        if y + self.tools.height() > self.height():
            y = rect.top() - self.tools.height() - 8
        if y < 0:
            y = self.height() - self.tools.height() - 5
        self.tools.move(max(0, min(rect.right() - self.tools.width(), self.width() - self.tools.width())), y)

    def _crop(self):
        return self.frozen.copy(scaled_rect(self.box, self.scale).intersected(self.frozen.rect()))

    def accept(self):
        if self.drag or min(self.box.width(), self.box.height()) < 3:
            return
        try:
            image = annotated(self._crop(), self.marks, self.scale)
        except Exception as error:
            self.badge.setText(error_text(error))
            self.badge.adjustSize()
            return
        self.finish(image, self.screen_ref, scaled_rect(self.box, self.scale))

    def mousePressEvent(self, event):
        if event.button() == Qt.MouseButton.RightButton:
            self.cancel()
            return
        if event.button() != Qt.MouseButton.LeftButton:
            return
        self.setFocus()
        self.start = point = event.position().toPoint()
        self.original = QRect(self.box)
        if self.box.isEmpty():
            self.drag = "new"
        elif self.tool == "move":
            edge = edges(self.box, point)
            if edge:
                self.drag = edge
            elif self.box.contains(point):
                self.drag = "move"
            elif not self.marks:
                self.drag = "new"
            else:
                return
        elif self.box.contains(point):
            if self.tool == "text":
                value, ok = QInputDialog.getText(self, "文字标注", "输入标注文字")
                if ok and value.strip():
                    self._add(Mark("text", point - self.box.topLeft(), QPoint(), value.strip()))
                return
            self.drag = "draw"
        else:
            return
        self.tools.hide()

    def _add(self, mark):
        self.marks.append(mark)
        self.preview = None
        self.undo_button.setEnabled(True)
        self.update(self.box)

    def mouseMoveEvent(self, event):
        point = event.position().toPoint()
        point.setX(max(0, min(point.x(), self.width() - 1)))
        point.setY(max(0, min(point.y(), self.height() - 1)))
        if not self.drag:
            edge = edges(self.box, point) if self.tool == "move" else ""
            shape = {
                "l": Qt.SizeHorCursor,
                "r": Qt.SizeHorCursor,
                "t": Qt.SizeVerCursor,
                "b": Qt.SizeVerCursor,
                "lt": Qt.SizeFDiagCursor,
                "rb": Qt.SizeFDiagCursor,
                "rt": Qt.SizeBDiagCursor,
                "lb": Qt.SizeBDiagCursor,
            }
            self.setCursor(
                shape.get(
                    edge,
                    Qt.SizeAllCursor if self.tool == "move" and self.box.contains(point) else Qt.CrossCursor,
                )
            )
            return
        old = QRect(self.box)
        if self.drag == "new":
            self.box = QRect(self.start, point).normalized()
        elif self.drag == "move":
            self.box = clamped(self.original.translated(point - self.start), self.rect())
        elif self.drag == "draw":
            point.setX(max(old.left(), min(old.right(), point.x())))
            point.setY(max(old.top(), min(old.bottom(), point.y())))
            self.draft = Mark(self.tool, self.start - old.topLeft(), point - old.topLeft())
        else:
            box = QRect(self.original)
            if "l" in self.drag:
                box.setLeft(min(point.x(), box.right() - 2))
            if "r" in self.drag:
                box.setRight(max(point.x(), box.left() + 2))
            if "t" in self.drag:
                box.setTop(min(point.y(), box.bottom() - 2))
            if "b" in self.drag:
                box.setBottom(max(point.y(), box.top() + 2))
            self.box = box
        self.preview = None
        self._position()
        self.update(old.united(self.box).adjusted(-10, -10, 10, 10))

    def mouseReleaseEvent(self, event):
        if not self.drag or event.button() != Qt.MouseButton.LeftButton:
            return
        self.mouseMoveEvent(event)
        if self.draft and self.draft.start != self.draft.end:
            self._add(self.draft)
        if self.drag not in ("move", "new", "draw") and self.marks:
            shift = self.original.topLeft() - self.box.topLeft()
            self.marks = [Mark(m.tool, m.start + shift, m.end + shift, m.text, m.size) for m in self.marks]
        self.drag = ""
        self.draft = None
        if min(self.box.width(), self.box.height()) < 3:
            self.box = QRect()
        else:
            self.tools.show()
            self._position()
        self.update()

    def mouseDoubleClickEvent(self, event):
        if self.tool == "move" and self.box.contains(event.position().toPoint()):
            self.drag = ""
            self.accept()

    def keyPressEvent(self, event):
        key = event.key()
        if key == Qt.Key_Escape:
            self.cancel()
        elif key in (Qt.Key_Return, Qt.Key_Enter):
            self.accept()
        elif key == Qt.Key_Z and event.modifiers() & Qt.ControlModifier:
            self.undo()
        elif self.tool == "move" and not self.box.isEmpty():
            vectors = {
                Qt.Key_Left: QPoint(-1, 0),
                Qt.Key_Up: QPoint(0, -1),
                Qt.Key_Right: QPoint(1, 0),
                Qt.Key_Down: QPoint(0, 1),
            }
            if key in vectors:
                self._move(vectors[key])

    def paintEvent(self, event):
        p = QPainter(self)
        try:
            p.drawImage(self.rect(), self.frozen)
            p.fillRect(self.rect(), QColor(7, 16, 32, 112))
            if self.box.isEmpty():
                return
            if self.marks or self.draft:
                if self.preview is None:
                    try:
                        marks = self.marks + ([self.draft] if self.draft else [])
                        self.preview = annotated(self._crop(), marks, self.scale)
                    except UserError:
                        p.fillRect(self.box, QColor("#142540"))
                        return
                p.drawImage(self.box, self.preview)
            else:
                p.drawImage(self.box, self.frozen, scaled_rect(self.box, self.scale))
            p.setPen(QPen(QColor("#2185ff"), 2))
            p.drawRect(self.box.adjusted(-1, -1, 1, 1))
            if self.tool == "move":
                for x in (self.box.left(), self.box.center().x(), self.box.right()):
                    for y in (self.box.top(), self.box.center().y(), self.box.bottom()):
                        if QPoint(x, y) != self.box.center():
                            p.fillRect(QRect(x - 3, y - 3, 7, 7), QColor("white"))
                            p.drawRect(x - 3, y - 3, 7, 7)
        finally:
            p.end()


class Capture:
    def __init__(self):
        self.pickers = []

    def start(self, mode, done, cancelled):
        if self.pickers:
            raise UserError("请先完成或取消当前框选。")
        frames = [(s, s.grabWindow(0).toImage()) for s in QApplication.screens()]
        if not frames or any(image.isNull() for _, image in frames):
            raise UserError("无法读取桌面，请检查当前会话的屏幕录制权限。")

        def finish(*args):
            if not self.pickers:
                return
            for w in self.pickers:
                w.hide()
                w.deleteLater()
            self.pickers.clear()
            if args:
                done(*args)
            else:
                cancelled()

        self.pickers = [Picker(screen, image, mode, finish, finish) for screen, image in frames]
        for w in self.pickers:
            w.show()
            w.raise_()
        self.pickers[0].activateWindow()

    def cancel(self):
        if self.pickers:
            self.pickers[0].cancel()
