"""Windows screen/window sources and a single, pause-aware H.264/AAC timeline."""

import contextlib
from collections import deque
import datetime as dt
from dataclasses import dataclass
from fractions import Fraction
import os
from pathlib import Path
import threading
import time
import uuid

from .config import UserError

FPS = 30
AUDIO_RATE = 48000
SAMPLES = AUDIO_RATE // FPS


@dataclass(frozen=True)
class Target:
    title: str
    rect: tuple[int, int, int, int] | None = None
    hwnd: int | None = None
    pid: int | None = None


@dataclass(frozen=True)
class Options:
    system: bool = True
    mic: bool = False
    cursor: bool = True


def displays():
    import win32api

    return {
        info["Device"]: info["Monitor"]
        for handle, _, _ in win32api.EnumDisplayMonitors()
        if (info := win32api.GetMonitorInfo(handle))
    }


def region(screen_name, selection):
    bounds = displays().get(screen_name)
    if bounds is None:
        raise UserError("显示器布局已变化，请重新选择区域。")
    x, y, right, bottom = bounds
    a, b, w, h = selection.getRect()
    if min(w, h) < 3 or a < 0 or b < 0 or x + a + w > right or y + b + h > bottom:
        raise UserError("区域超出显示器范围，请重新选择。")
    return Target("自定义区域", (x + a, y + b, x + a + w, y + b + h))


def targets():
    import win32gui
    import win32process

    result = [
        Target(f"显示器 {index}   ·   {right - left} × {bottom - top}", (left, top, right, bottom))
        for index, (left, top, right, bottom) in enumerate(displays().values(), 1)
    ]

    def add(hwnd, _):
        try:
            pid = win32process.GetWindowThreadProcessId(hwnd)[1]
            title = win32gui.GetWindowText(hwnd).strip()
            if (
                pid != os.getpid()
                and title
                and win32gui.IsWindowVisible(hwnd)
                and not win32gui.IsIconic(hwnd)
                and win32gui.GetWindow(hwnd, 4) == 0
            ):
                result.append(Target(title, hwnd=hwnd, pid=pid))
        except Exception:
            # A window may disappear between enumeration and lookup.
            pass

    win32gui.EnumWindows(add, None)
    return result


class DesktopFrames:
    """Capture only the requested physical desktop rectangle, including negative origins."""

    def __init__(self, target, cursor):
        import win32gui
        import win32ui

        self.cursor = cursor
        self.x, self.y, right, bottom = target.rect
        self.width, self.height = right - self.x, bottom - self.y
        self.handle = win32gui.GetDC(0)
        self.source = win32ui.CreateDCFromHandle(self.handle)
        self.canvas = self.source.CreateCompatibleDC()
        self.bmp = win32ui.CreateBitmap()
        self.bmp.CreateCompatibleBitmap(self.source, self.width, self.height)
        self.old = self.canvas.SelectObject(self.bmp)

    def get(self):
        import numpy as np
        import win32con
        import win32gui

        self.canvas.BitBlt(
            (0, 0),
            (self.width, self.height),
            self.source,
            (self.x, self.y),
            win32con.SRCCOPY | 0x40000000,  # CAPTUREBLT
        )
        if self.cursor:
            visible, handle, (x, y) = win32gui.GetCursorInfo()
            if visible & 1 and handle:
                _, dx, dy, mask, color = win32gui.GetIconInfo(handle)
                try:
                    win32gui.DrawIconEx(
                        self.canvas.GetSafeHdc(),
                        x - dx - self.x,
                        y - dy - self.y,
                        handle,
                        0,
                        0,
                        0,
                        0,
                        win32con.DI_NORMAL,
                    )
                finally:
                    for obj in (mask, color):
                        if obj:
                            win32gui.DeleteObject(obj)
        return np.frombuffer(self.bmp.GetBitmapBits(True), dtype=np.uint8).reshape(
            self.height, self.width, 4
        )[::-1]

    def close(self):
        import win32gui

        self.canvas.SelectObject(self.old)
        win32gui.DeleteObject(self.bmp.GetHandle())
        self.canvas.DeleteDC()
        if hasattr(self.source, "Detach"):
            self.source.Detach()
        win32gui.ReleaseDC(0, self.handle)


class WindowFrames:
    """WGC by HWND. Never fall back to recording pixels behind the chosen window."""

    def __init__(self, target, cursor):
        import win32gui
        import win32process
        from windows_capture import WindowsCapture

        if (
            not win32gui.IsWindow(target.hwnd)
            or win32process.GetWindowThreadProcessId(target.hwnd)[1] != target.pid
        ):
            raise UserError("所选窗口已关闭，请重新选择。")
        self.last = None
        self.ready = threading.Event()
        self.closed = threading.Event()
        self.capture = WindowsCapture(cursor_capture=cursor, window_hwnd=target.hwnd)

        @self.capture.event
        def on_frame_arrived(frame, capture_control):
            self.last = frame.frame_buffer.copy()
            self.ready.set()

        @self.capture.event
        def on_closed():
            self.closed.set()
            self.ready.set()

        self.control = self.capture.start_free_threaded()
        if not self.ready.wait(6) or self.last is None:
            self.close()
            raise UserError("所选窗口不可录制，请恢复窗口并检查 Windows 录制权限。")

    def get(self):
        return None if self.closed.is_set() else self.last

    def close(self):
        if not self.control.is_finished():
            self.control.stop()


class AudioTrack:
    """Timestamped PCM blocks prevent loopback silence or a missing mic tick from stalling video."""

    def __init__(self, channels, rate):
        self.channels = channels
        self.rate = rate
        self.blocks = deque(maxlen=500)
        self.lock = threading.Lock()
        self.tail = None

    def push(self, data, end_time):
        import numpy as np

        chunk = np.frombuffer(data, dtype="<i2").reshape(-1, self.channels)
        samples = round(len(chunk) * AUDIO_RATE / self.rate)
        if not samples:
            return
        if self.channels == 1:
            chunk = np.repeat(chunk, 2, axis=1)
        else:
            chunk = chunk[:, :2]
        if len(chunk) != samples:
            positions = np.arange(samples) * len(chunk) / samples
            chunk = np.column_stack([np.interp(positions, np.arange(len(chunk)), ch) for ch in chunk.T])
        with self.lock:
            start = round(end_time * AUDIO_RATE) - samples
            if self.tail is not None and abs(start - self.tail) < AUDIO_RATE // 25:
                start = self.tail
            self.blocks.append((start, chunk.astype("float32") / 32768))
            self.tail = start + samples

    def read(self, start_time):
        import numpy as np

        mixed = np.zeros((SAMPLES, 2), dtype="float32")
        a = round(start_time * AUDIO_RATE)
        b = a + SAMPLES
        with self.lock:
            while self.blocks and self.blocks[0][0] + len(self.blocks[0][1]) <= a:
                self.blocks.popleft()
            for pos, data in self.blocks:
                if pos >= b:
                    break
                lo, hi = max(a, pos), min(b, pos + len(data))
                if hi > lo:
                    mixed[lo - a : hi - a] += data[lo - pos : hi - pos]
        return mixed

    def clear(self):
        with self.lock:
            self.blocks.clear()
            self.tail = None


def open_audio(stack, options):
    if not (options.system or options.mic):
        return []
    import pyaudiowpatch as pa

    system = pa.PyAudio()
    stack.callback(system.terminate)
    tracks = []
    for enabled, loopback in ((options.system, True), (options.mic, False)):
        if not enabled:
            continue
        try:
            device = (
                system.get_default_wasapi_loopback() if loopback else system.get_default_input_device_info()
            )
            rate, channels = int(device["defaultSampleRate"]), int(device["maxInputChannels"])
            track = AudioTrack(channels, rate)

            def callback(data, count, stamp, status, sink=track):
                if data:
                    sink.push(data, time.monotonic())
                return None, pa.paContinue

            stream = system.open(
                format=pa.paInt16,
                channels=channels,
                rate=rate,
                input=True,
                input_device_index=device["index"],
                frames_per_buffer=max(1, rate // 50),
                stream_callback=callback,
            )
            stack.callback(stream.close)
            tracks.append(track)
        except Exception:
            name = "系统声音" if loopback else "麦克风"
            raise UserError(f"无法录制{name}，请检查默认音频设备和权限，或关闭该选项后重试。") from None
    return tracks


class Movie:
    def __init__(self, path, shape, audio):
        import av

        self.av = av
        h, w, _ = shape
        self.width, self.height = w // 2 * 2, h // 2 * 2
        if min(self.width, self.height) < 2:
            raise UserError("录屏区域过小。")
        self.count = 0
        self.container = av.open(
            str(path), "w", format="mp4", options={"movflags": "frag_keyframe+delay_moov+default_base_moof"}
        )
        try:
            self.video = self.container.add_stream("libx264", rate=FPS)
            self.video.width, self.video.height = self.width, self.height
            self.video.pix_fmt = "yuv420p"
            self.video.options = {
                "preset": "ultrafast",
                "crf": "20",
                "tune": "zerolatency",
                "g": str(FPS * 2),
            }
            self.audio = self.container.add_stream("aac", rate=AUDIO_RATE) if audio else None
            if self.audio:
                self.audio.layout = "stereo"
                self.audio.bit_rate = 160000
        except BaseException:
            self.container.close()
            raise

    def write(self, pixels, samples=None):
        import numpy as np

        video = self.av.VideoFrame.from_ndarray(np.ascontiguousarray(pixels), format="bgra")
        video = video.reformat(width=self.width, height=self.height, format="yuv420p")
        video.pts = self.count
        video.time_base = Fraction(1, FPS)
        self.container.mux(self.video.encode(video))
        if self.audio:
            block = np.ascontiguousarray(np.clip(samples.T, -1, 1), dtype="float32")
            frame = self.av.AudioFrame.from_ndarray(block, format="fltp", layout="stereo")
            frame.pts = self.count * SAMPLES
            frame.sample_rate = AUDIO_RATE
            frame.time_base = Fraction(1, AUDIO_RATE)
            self.container.mux(self.audio.encode(frame))
        self.count += 1

    def close(self):
        try:
            self.container.mux(self.video.encode())
            if self.audio:
                self.container.mux(self.audio.encode())
        finally:
            self.container.close()


class Timeline:
    def __init__(self, clock=time.monotonic):
        self.clock = clock
        self.lock = threading.Lock()
        self.started = self.paused = self.stopped = None
        self.excluded = 0

    def start(self):
        with self.lock:
            self.started = self.clock()

    def toggle(self):
        with self.lock:
            if self.started is None or self.stopped is not None:
                return
            if self.paused is None:
                self.paused = self.clock()
            else:
                self.excluded += self.clock() - self.paused
                self.paused = None

    def stop(self):
        with self.lock:
            if self.stopped is None:
                self.stopped = self.clock()

    def elapsed(self):
        with self.lock:
            if self.started is None:
                return 0
            end = self.paused if self.paused is not None else self.stopped
            return max(0, (self.clock() if end is None else end) - self.started - self.excluded)


def unique_video(directory, when):
    base = "TTS录屏-" + when.strftime("%Y%m%d-%H%M%S")
    index = 0
    while True:
        name = base + (f"-{index}" if index else "") + ".mp4"
        if not (directory / name).exists():
            return directory / name
        index += 1


class Recorder:
    def __init__(self, directory, target, options):
        self.directory, self.target, self.options = Path(directory), target, options
        self.timeline = Timeline()
        self.discard = False
        self.done = threading.Event()

    def stop(self, discard=False):
        self.discard = discard
        self.timeline.stop()
        self.done.set()

    def run(self, frames_factory=None, audio_factory=open_audio):
        self.directory.mkdir(exist_ok=True, parents=True)
        partial = self.directory / (".tts-" + uuid.uuid4().hex + ".part.mp4")
        started = dt.datetime.now()
        if frames_factory is None:
            frames_factory = WindowFrames if self.target.hwnd is not None else DesktopFrames
        try:
            with contextlib.ExitStack() as stack:
                frames = frames_factory(self.target, self.options.cursor)
                stack.callback(frames.close)
                tracks = audio_factory(stack, self.options)
                pixels = frames.get()
                if self.done.is_set() or pixels is None:
                    return None
                movie = Movie(partial, pixels.shape, bool(tracks))
                stack.callback(movie.close)
                self.timeline.start()
                paused = False
                while not self.done.is_set():
                    if self.timeline.paused is not None:
                        paused = True
                        self.done.wait(0.04)
                        continue
                    if paused:
                        for track in tracks:
                            track.clear()
                        paused = False
                    delay = movie.count / FPS - self.timeline.elapsed()
                    if delay > 0:
                        self.done.wait(delay)
                        continue
                    pixels = frames.get()
                    if pixels is None:
                        break
                    # A finite audio delay allows the last WASAPI callback to arrive before mixing.
                    start = time.monotonic() - 0.075
                    due = max(1, round(self.timeline.elapsed() * FPS) - movie.count)
                    for frame in range(due):
                        if self.timeline.paused is not None:
                            break
                        samples = (
                            sum(t.read(start - (due - frame - 1) / FPS) for t in tracks) if tracks else None
                        )
                        movie.write(pixels, samples)
                        if self.done.is_set():
                            break
            if self.discard or movie.count == 0:
                partial.unlink(missing_ok=True)
                return None
            output = unique_video(self.directory, started)
            partial.rename(output)
            return output
        except Exception:
            if partial.is_file() and partial.stat().st_size > 0 and not self.discard:
                raise UserError("录屏中断，已保留可尝试恢复的文件 " + str(partial)) from None
            partial.unlink(missing_ok=True)
            raise
