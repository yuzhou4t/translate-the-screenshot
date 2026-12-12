"""Small, two-tone Windows tool glyphs for the tray dashboard."""

from PySide6.QtCore import Qt
from PySide6.QtGui import QPainter, QPixmap
from PySide6.QtSvg import QSvgRenderer
from PySide6.QtWidgets import QApplication

PATHS = {
    "capture": "M3 9V4H8 M16 4H21V9 M21 15V20H16 M8 20H3V15 M7 8H17V16H7Z",
    "selection": "M6 3H10Q12 3 12 6V18Q12 21 10 21H6 M18 3H14Q12 3 12 6 M12 18Q12 21 14 21H18 M3 9V15 M21 9V15",
    "input": "M2 5H22V19H2Z M5 9H6 M9 9H10 M14 9H15 M18 9H19 M5 12H6 M9 12H10 M14 12H15 M18 12H19 M8 15H16",
    "translate": "M3 6H15 M9 3V6 M13 6Q11 14 4 17 M6 9Q8 13 12 15 M13 21L17 11L21 21 M14.5 18H19.5",
    "ocr": "M3 8V4H8 M16 4H21V8 M21 16V20H16 M8 20H3V16 M7 9H17 M12 9V16 M9 16H15",
    "silent": "M7 15H4V3H15V6 M9 9H20V21H9Z M12 13H17 M12 17H16",
    "file": "M4 3H15L20 8V21H4Z M14 3V9H20 M4 18L9 13L12 16L15 13L20 18 M8 8H9",
    "local": "M3 4H21V17H3Z M8 21H16 M12 17V21 M9 13L12 7L15 13 M10 11H14",
    "api": "M7 18H6A4 4 0 0 1 5 10A7 7 0 0 1 19 10A4 4 0 0 1 18 18H17 M12 21V12 M9 15L12 12L15 15",
    "volc": "M2 20L8 10L12 15L15 9L22 20Z M8 6L6 3 M12 8L12 3 M16 6L18 3",
    "record": "M3 6H15V18H3Z M15 10L21 7V17L15 14Z M6 9H8",
}


def glyph(name):
    color = "#8ec7ff" if QApplication.instance().property("dark") else "#226dcc"
    svg = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><path d="{PATHS[name]}" stroke="{color}" stroke-linejoin="round" stroke-linecap="round" fill="none" stroke-width="1.8"/></svg>'
    canvas = QPixmap(40, 40)
    canvas.fill(Qt.transparent)
    painter = QPainter(canvas)
    QSvgRenderer(svg.encode()).render(painter)
    painter.end()
    canvas.setDevicePixelRatio(2)
    return canvas
