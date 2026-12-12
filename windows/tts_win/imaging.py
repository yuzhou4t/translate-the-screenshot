"""All image stages work on QImage, including the off-thread OCR and overlay render."""

import asyncio
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import math
import os
import re
import threading
import time
import uuid

from PySide6.QtCore import QBuffer, QIODevice, QPoint, QPointF, QRect, Qt
from PySide6.QtGui import QColor, QFont, QFontMetrics, QImage, QImageReader, QPainter, QPen, QPolygonF

from .config import UserError
from .storage import atomic_bytes


@dataclass(frozen=True)
class Mark:
    tool: str
    start: QPoint
    end: QPoint
    text: str = ""
    size: int = 22


def scaled_rect(rect, scale):
    left, top = math.floor(rect.x() * scale), math.floor(rect.y() * scale)
    right = math.ceil((rect.x() + rect.width()) * scale)
    bottom = math.ceil((rect.y() + rect.height()) * scale)
    return QRect(left, top, right - left, bottom - top)


def annotated(base, marks, scale=1.0):
    if base.isNull():
        raise UserError("截图无效，未复制。")
    if not marks:
        return base
    result = base.convertToFormat(QImage.Format.Format_ARGB32_Premultiplied)
    painter = QPainter(result)
    if not painter.isActive():
        raise UserError("无法绘制标注，已阻止复制。")
    try:
        for mark in marks:
            if mark.tool != "mosaic":
                continue
            r = scaled_rect(QRect(mark.start, mark.end).normalized(), scale).intersected(base.rect())
            if r.isEmpty():
                raise UserError("马赛克区域无效，已阻止复制。")
            pixel = max(3, round(12 * scale))
            patch = base.copy(r).scaled(
                max(1, r.width() // pixel),
                max(1, r.height() // pixel),
                Qt.AspectRatioMode.IgnoreAspectRatio,
                Qt.TransformationMode.SmoothTransformation,
            )
            if patch.isNull():
                raise UserError("马赛克处理失败，已阻止复制。")
            painter.drawImage(r, patch)
        painter.scale(scale, scale)
        painter.setRenderHint(QPainter.RenderHint.Antialiasing)
        ink = QColor("#ed3b42")
        painter.setPen(QPen(ink, 3, Qt.PenStyle.SolidLine, Qt.PenCapStyle.RoundCap))
        for mark in marks:
            a, b = mark.start, mark.end
            if mark.tool == "mosaic":
                continue
            if mark.tool == "rect":
                painter.drawRect(QRect(a, b).normalized())
            elif mark.tool == "arrow":
                angle = math.atan2(b.y() - a.y(), b.x() - a.x())
                wings = [
                    QPointF(b.x() - 15 * math.cos(angle + d), b.y() - 15 * math.sin(angle + d))
                    for d in (-0.45, 0.45)
                ]
                painter.drawLine(a, b)
                painter.setBrush(ink)
                painter.drawPolygon(QPolygonF([QPointF(b), *wings]))
                painter.setBrush(Qt.BrushStyle.NoBrush)
            elif mark.tool == "text":
                font = QFont()
                font.setPixelSize(mark.size)
                font.setBold(True)
                painter.setFont(font)
                painter.drawText(a + QPoint(0, QFontMetrics(font).ascent()), mark.text)
            else:
                raise UserError("不支持的标注，未导出图片。")
    finally:
        painter.end()
    return result


def image_bytes(image, kind="PNG", quality=-1):
    data = QBuffer()
    data.open(QIODevice.OpenModeFlag.WriteOnly)
    if image.isNull() or not image.save(data, kind, quality):
        raise UserError("图片编码失败，已保留原图。")
    return bytes(data.data())


def for_volcano(image):
    if image.isNull():
        raise UserError("截图为空。")
    if max(image.width(), image.height()) > 4096:
        image = image.scaled(
            4096, 4096, Qt.AspectRatioMode.KeepAspectRatio, Qt.TransformationMode.SmoothTransformation
        )
    data = image_bytes(image)
    if len(data) <= 4_000_000:
        return data
    while image.width() > 0 and image.height() > 0:
        for quality in (92, 82, 70, 58, 45, 32):
            data = image_bytes(image, "JPEG", quality)
            if len(data) <= 4_000_000:
                return data
        image = image.scaledToWidth(image.width() * 3 // 4, Qt.TransformationMode.SmoothTransformation)
    raise UserError("无法压缩到支持的大小。")


def read_image(path):
    reader = QImageReader(str(path))
    reader.setAutoTransform(True)
    size = reader.size()
    if size.width() * size.height() > 60_000_000:
        raise UserError("图片尺寸过大，请先裁切到需要识别的部分。")
    result = reader.read()
    if result.isNull():
        raise UserError("无法打开图片，请检查格式和文件内容。")
    return result


@dataclass(frozen=True)
class Line:
    text: str
    box: QRect


@dataclass(frozen=True)
class Document:
    lines: tuple[Line, ...]

    @property
    def raw(self):
        return "\n".join(line.text for line in self.lines)

    @property
    def clean(self):
        return clean_text(self.raw)


_STRUCTURE = re.compile(
    r"^(\s{2,}|[>#|*+\-]\s*|\d+[.)、]\s*|.*(?:https?://|www\.|[{};]|=\s*[\w\"'])|(?:def|class|import|from|return|if|for|function)\s)"
)
_CJK = r"\u3400-\u9fff\u3040-\u30ff"


def clean_text(raw):
    output = []
    code = False
    previous_structural = False
    for original in raw.replace("\r\n", "\n").splitlines():
        if original.strip().startswith("```"):
            code = not code
            output.append(original)
            previous_structural = True
            continue
        if code:
            output.append(original)
            continue
        line = original.strip()
        if not line:
            if output and output[-1]:
                output.append("")
            continue
        if _STRUCTURE.match(original):
            output.append(original.rstrip())
            previous_structural = True
            continue
        line = re.sub(r"(?<=[" + _CJK + r"])\s+(?=[" + _CJK + r"，。！？；：])", "", line)
        if output and output[-1] and not previous_structural:
            before = output[-1]
            if re.search(r"[A-Za-z]{2,}-$", before) and re.match(r"^[a-z]", line):
                output[-1] = before[:-1] + line
            elif not re.search(r"[.!?。！？：:]$", before) and (
                re.match(r"^[a-z]", line) or (len(before) > 9 and re.search("[" + _CJK + "]$", before))
            ):
                output[-1] += ("" if re.match("[" + _CJK + "]", line) else " ") + line
            else:
                output.append(line)
        else:
            output.append(line)
        previous_structural = False
    return "\n".join(output).strip()


_OCR_LOCK = threading.Lock()
_engine = None


def _rapid(image):
    import numpy as np
    from rapidocr_onnxruntime import RapidOCR

    global _engine
    with _OCR_LOCK:
        if _engine is None:
            _engine = RapidOCR(intra_op_num_threads=3, inter_op_num_threads=1)
        pixels = image.convertToFormat(QImage.Format.Format_RGB32)
        rgba = np.frombuffer(pixels.constBits(), dtype=np.uint8).reshape(pixels.height(), pixels.width(), 4)
        results, _ = _engine(np.ascontiguousarray(rgba[:, :, :3]))
    lines = []
    for points, text, _score in results or []:
        xs, ys = zip(*points)
        box = QRect(
            QPoint(math.floor(min(xs)), math.floor(min(ys))), QPoint(math.ceil(max(xs)), math.ceil(max(ys)))
        ).intersected(image.rect())
        if text.strip() and not box.isEmpty():
            lines.append(Line(text.strip(), box))
    return lines


async def _native_ocr(image, language):
    from winrt.windows.globalization import Language
    from winrt.windows.graphics.imaging import BitmapPixelFormat, SoftwareBitmap
    from winrt.windows.media.ocr import OcrEngine

    engine = (
        OcrEngine.try_create_from_language(Language(language))
        if language != "system"
        else OcrEngine.try_create_from_user_profile_languages()
    )
    if engine is None:
        raise UserError("尚未安装对应的 Windows OCR 语言包。请在系统语言设置安装，或使用内置识别。")
    limit = OcrEngine.max_image_dimension
    source = image
    if max(image.width(), image.height()) > limit:
        source = image.scaled(
            limit, limit, Qt.AspectRatioMode.KeepAspectRatio, Qt.TransformationMode.SmoothTransformation
        )
    factor = image.width() / source.width()
    bgra = source.convertToFormat(QImage.Format.Format_RGB32)
    bitmap = SoftwareBitmap.create_copy_from_buffer(
        bytes(bgra.constBits()), BitmapPixelFormat.BGRA8, bgra.width(), bgra.height()
    )
    try:
        result = await engine.recognize_async(bitmap)
        lines = []
        for line in result.lines:
            rect = QRect()
            for word in line.words:
                r = word.bounding_rect
                rect = rect.united(QRect(int(r.x), int(r.y), math.ceil(r.width), math.ceil(r.height)))
            box = scaled_rect(rect, factor).intersected(image.rect())
            if line.text.strip() and not box.isEmpty():
                lines.append(Line(line.text.strip(), box))
        return lines
    finally:
        bitmap.close()


def native_lines(image, language):
    from winrt.runtime import init_apartment, uninit_apartment, ApartmentType

    init_apartment(ApartmentType.MULTI_THREADED)
    try:
        return asyncio.run(_native_ocr(image, language))
    finally:
        uninit_apartment()


def automatic_english(image, lines):
    # The bilingual recognizer sometimes inserts repeated letters in English.
    # Prefer Windows' English recognizer only when both read comparable Latin
    # prose. Preserve bilingual text and avoid losing whole lines or identifiers.
    from difflib import SequenceMatcher

    text = " ".join(line.text for line in lines)
    if not (8 <= len(text) <= 8000 and text.isascii() and len(re.findall(r"[A-Za-z]+", text)) >= 3):
        return lines
    try:
        alternate = native_lines(image, "en")
    except (OSError, RuntimeError, ImportError, UserError):
        return lines
    candidate = " ".join(line.text for line in alternate)
    if not candidate or re.findall(r"\d+", text) != re.findall(r"\d+", candidate):
        return lines
    if text == candidate or abs(len(alternate) - len(lines)) > max(1, len(lines) // 5):
        return lines
    if SequenceMatcher(None, text.lower(), candidate.lower()).ratio() < 0.90:
        return lines
    return alternate


def recognize(image, language="auto", source="auto"):
    if image.isNull() or min(image.width(), image.height()) < 3:
        raise UserError("选区过小，请重新框选。")
    if language == "auto" and source in ("ja", "ko") and os.name == "nt":
        language = source
    if language in ("auto", "rapid"):
        lines = _rapid(image)
        if language == "auto" and os.name == "nt":
            lines = automatic_english(image, lines)
    else:
        lines = native_lines(image, language)
    if not lines:
        raise UserError("未识别到文字。试试扩大选区或在设置中切换 OCR 语言。")
    return Document(tuple(lines))


def group_lines(lines):
    """Merge adjacent lines of prose, without crossing columns or swallowing table cells."""
    groups = []
    last = None
    for line in lines:
        box = line.box
        if last is not None:
            prev = last.box
            h = min(prev.height(), box.height())
            close = (
                -0.3 * h <= box.top() - prev.bottom() <= 0.9 * h
                and abs(prev.left() - box.left()) <= 0.8 * h
                and max(prev.height(), box.height()) <= 1.45 * h
            )
            if (
                close
                and prev.width() > 5 * h
                and len(last.text) >= 10
                and not _STRUCTURE.match(line.text)
                and not _STRUCTURE.match(last.text)
                and not re.search(r"[.!?。！？：:]$", last.text)
                and len((groups[-1].text + line.text).encode()) < 470
            ):
                prior = groups.pop()
                groups.append(Line(clean_text(prior.text + "\n" + line.text), prior.box.united(box)))
                last = line
                continue
        groups.append(line)
        last = line
    return groups


def overlay_text(lines, engine, src, dst, local, token, previous=None, cache=None):
    """Only strings enter Translator. Cache is private to one image/window and layout."""
    output = dict(previous or {})
    cache = cache if cache is not None else {}
    errors = []
    jobs = {}
    for index, line in enumerate(lines):
        token.check()
        key = (line.text, line.box.width(), line.box.height(), src, dst, local)
        if key in cache:
            output[index] = cache[key]
        elif any(c.isalpha() for c in line.text) and not re.fullmatch(r"(?:https?://|www\.)\S+", line.text):
            jobs.setdefault(key, []).append(index)

    def one(key):
        token.check()
        try:
            return engine.translate(key[0], src, dst, "overlay", token, local_only=local).text, ""
        except UserError as exc:
            return None, str(exc)

    with ThreadPoolExecutor(max_workers=2 if not local else 1) as pool:
        for key, (text, error) in zip(jobs, pool.map(one, jobs)):
            token.check()
            if error:
                errors.append(error)
            elif text:
                cache[key] = text
                for i in jobs[key]:
                    output[i] = text
    return output, errors


def render_overlay(image, lines, translated):
    """Fit each result against the same bounds used for the actual draw and PNG export."""
    result = image.convertToFormat(QImage.Format.Format_RGB32)
    painter = QPainter(result)
    if not painter.isActive():
        raise UserError("无法在图片上绘制译文。")
    flags = int(Qt.AlignmentFlag.AlignLeft | Qt.AlignmentFlag.AlignVCenter) | int(
        Qt.TextFlag.TextWrapAnywhere
    )
    try:
        for index, line in enumerate(lines):
            text = translated.get(index, "").strip()
            box = line.box.intersected(result.rect())
            if not text or text == line.text or box.isEmpty():
                continue
            samples = [
                image.pixelColor(x, y)
                for x in range(box.left(), box.right() + 1, max(1, box.width() // 16))
                for y in (box.top(), box.bottom(), box.center().y())
            ]
            channels = [sorted(c.getRgb()[n] for c in samples)[len(samples) // 2] for n in range(3)]
            bg = QColor(*channels)
            fg = QColor("#121a27") if bg.lightnessF() > 0.50 else QColor("#fafcff")
            font = QFont()
            lo, hi, best = 1, min(120, box.height()), 0
            while lo <= hi:
                mid = (lo + hi) // 2
                font.setPixelSize(mid)
                bounds = QFontMetrics(font).boundingRect(box, flags, text)
                if bounds.width() <= box.width() and bounds.height() <= box.height():
                    best = mid
                    lo = mid + 1
                else:
                    hi = mid - 1
            if best < 4:
                continue
            font.setPixelSize(best)
            painter.setFont(font)
            painter.setPen(fg)
            painter.fillRect(box, bg)
            painter.setClipRect(box)
            painter.drawText(box, flags, text)
            painter.setClipping(False)
    finally:
        painter.end()
    return result


def prune_debug(folder, now=None):
    cutoff = (time.time() if now is None else now) - 3 * 86400
    for p in folder.glob("tts-overlay-*.png"):
        if re.fullmatch(r"tts-overlay-[a-f0-9]{32}-(?:source|output)\.png", p.name) and not p.is_symlink():
            try:
                if p.stat().st_mtime < cutoff:
                    p.unlink()
            except OSError:
                pass


def debug_images(folder, source, output):
    prune_debug(folder)
    prefix = "tts-overlay-" + uuid.uuid4().hex
    for suffix, image in (("source", source), ("output", output)):
        atomic_bytes(folder / f"{prefix}-{suffix}.png", image_bytes(image))
