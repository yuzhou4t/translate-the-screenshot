from concurrent.futures import ThreadPoolExecutor
import datetime as dt
import os
from pathlib import Path
import tempfile
import threading
import time
import unittest

from tts_win.recording import (
    Target,
    Timeline,
    AudioTrack,
    Movie,
    Options,
    Recorder,
    DesktopFrames,
    SAMPLES,
    FPS,
    unique_video,
    displays,
)


class Recording(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)

    def test_monotonic_pause_and_stop(self):
        now = [22.0]
        log = Timeline(lambda: now[0])
        log.start()
        now[0] += 5
        log.toggle()
        now[0] += 91
        self.assertEqual(log.elapsed(), 5)
        log.toggle()
        now[0] += 0.5
        log.stop()
        now[0] += 5
        self.assertEqual(log.elapsed(), 5.5)

    def test_paths_do_not_replace_old_file(self):
        when = dt.datetime.now()
        original = unique_video(self.folder, when)
        original.write_bytes(b"old")
        output = unique_video(self.folder, when)
        self.assertNotEqual(output, original)
        self.assertEqual(output.suffix, ".mp4")

    def test_audio_mixer_and_capture_silence(self):
        import numpy as np

        track = AudioTrack(1, 44100)
        self.assertFalse(track.read(0).any())
        track.push(np.full(1470, 8192, dtype="int16").tobytes(), 1 / 30)
        samples = track.read(0)
        self.assertEqual(samples.shape, (1600, 2))
        self.assertAlmostEqual(float(samples.mean()), 0.25, places=4)
        track.clear()
        self.assertFalse(track.read(0).any())

    def test_encode_reopen_decode_audio_video(self):
        import numpy as np
        import av

        path = self.folder / "带空格 sample.mp4"
        movie = Movie(path, (91, 165, 4), True)
        block = np.sin(2 * np.pi * 330 * np.arange(SAMPLES) / 48000) * 0.3
        for i in range(45):
            frame = np.zeros((91, 165, 4), dtype=np.uint8)
            frame[:, :, i // 23] = 240
            movie.write(frame, np.column_stack([block, block]))
        movie.close()
        with av.open(str(path)) as video:
            stream = video.streams.video[0]
            self.assertEqual((stream.name, stream.width, stream.height), ("h264", 164, 90))
            frames = list(video.decode(video=0))
            self.assertEqual(stream.average_rate, FPS)
            self.assertEqual(len(frames), 45)
            self.assertAlmostEqual(frames[-1].time - frames[0].time, 44 / FPS, places=3)
            self.assertGreater(frames[0].to_ndarray(format="rgb24")[:, :, 2].mean(), 190)
            self.assertGreater(frames[-1].to_ndarray(format="rgb24")[:, :, 1].mean(), 190)
        with av.open(str(path)) as clip:
            self.assertEqual(clip.streams.audio[0].name, "aac")
            self.assertTrue(any(abs(f.to_ndarray()).mean() > 0.01 for f in clip.decode(audio=0)))

    def test_stop_save_cancel_and_release(self):
        import numpy as np
        import av

        ready = threading.Event()
        closed = threading.Event()

        class Fake:
            def __init__(self, *args):
                pass

            def get(self):
                ready.set()
                return np.zeros((82, 124, 4), dtype=np.uint8)

            def close(self):
                closed.set()

        for discard in (True, False):
            ready.clear()
            closed.clear()
            r = Recorder(self.folder, Target("screen"), Options(False, False))
            with ThreadPoolExecutor(max_workers=1) as pool:
                job = pool.submit(r.run, Fake)
                try:
                    self.assertTrue(ready.wait(3))
                    time.sleep(0.22)
                    r.timeline.toggle()
                    paused = r.timeline.elapsed()
                    time.sleep(0.25)
                    self.assertEqual(r.timeline.elapsed(), paused)
                    r.timeline.toggle()
                    time.sleep(0.18)
                finally:
                    r.stop(discard)
                result = job.result(timeout=5)
            self.assertTrue(closed.is_set())
            self.assertFalse(list(self.folder.glob("*.part.mp4")))
            if discard:
                self.assertIsNone(result)
                self.assertFalse(list(self.folder.iterdir()))
            else:
                with av.open(str(result)) as clip:
                    count = len(list(clip.decode(video=0)))
                    self.assertAlmostEqual(count / FPS, r.timeline.elapsed(), delta=0.12)

    @unittest.skipUnless(
        os.name == "nt" and os.getenv("GITHUB_ACTIONS") == "true", "isolated Windows desktop"
    )
    def test_win32_capture(self):
        import pyaudiowpatch
        from windows_capture import WindowsCapture

        self.assertTrue(hasattr(WindowsCapture, "start_free_threaded"))
        self.assertTrue(hasattr(pyaudiowpatch.PyAudio, "get_default_wasapi_loopback"))
        self.assertTrue(displays())
        for cursor in (True, False):
            source = DesktopFrames(Target("test", (0, 0, 160, 96)), cursor)
            try:
                self.assertEqual(source.get().shape, (96, 160, 4))
            finally:
                source.close()
