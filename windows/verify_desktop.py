"""Exercise the ordinary no-argument launcher only on the disposable Windows CI desktop."""

import os
from pathlib import Path
import subprocess
import time


def wait_for(read, label, timeout=15):
    stop = time.monotonic() + timeout
    while time.monotonic() < stop:
        result = read()
        if result:
            return result
        time.sleep(0.1)
    raise RuntimeError(label)


def verify_desktop(dest, env):
    if os.getenv("GITHUB_ACTIONS") != "true" or os.getenv("RUNNER_ENVIRONMENT") != "github-hosted":
        return
    import ctypes
    import win32api
    import win32gui
    import win32process
    import win32con

    command = [str(dest / "TTS.exe")]
    lock = Path(env["LOCALAPPDATA"]) / "TTS/running.lock"

    def launch():
        subprocess.run(command, cwd=dest.parent, env=env, check=True, timeout=25)

    def home():
        matches = []

        def inspect(hwnd, _):
            if win32process.GetWindowThreadProcessId(hwnd)[1] == pid and win32gui.IsWindowVisible(hwnd):
                if win32gui.GetWindowText(hwnd) == "TTS · 截图与翻译":
                    matches.append(hwnd)
            return True

        win32gui.EnumWindows(inspect, None)
        if len(matches) > 1:
            raise RuntimeError("More than one TTS dashboard is visible")
        return matches[0] if matches else None

    launch()
    wait_for(lock.is_file, "TTS did not acquire its single-instance lock")
    pid = int(lock.read_bytes().splitlines()[0])
    handle = win32api.OpenProcess(win32con.SYNCHRONIZE, False, pid)
    try:
        hwnd = wait_for(home, "The first launch did not show the dashboard")
        win32gui.PostMessage(hwnd, win32con.WM_CLOSE, 0, 0)
        wait_for(lambda: not home(), "The dashboard failed to hide")
        if not lock.is_file():
            raise RuntimeError("Closing the dashboard unexpectedly stopped the tray app")
        launch()
        hwnd = wait_for(home, "A second launch did not activate the existing process")
        if int(lock.read_bytes().splitlines()[0]) != pid:
            raise RuntimeError("Launching twice replaced the original process")
        # Click the existing bottom-right Exit button. Target only this test
        # process, without changing global input state or the mouse position.
        _, _, width, height = win32gui.GetClientRect(hwnd)
        scale = ctypes.windll.user32.GetDpiForWindow(hwnd) / 96
        pos = win32api.MAKELONG(width - round(54 * scale), height - round(34 * scale))
        win32gui.PostMessage(hwnd, win32con.WM_LBUTTONDOWN, win32con.MK_LBUTTON, pos)
        win32gui.PostMessage(hwnd, win32con.WM_LBUTTONUP, 0, pos)
        wait_for(lambda: not lock.exists(), "Exit did not release the process lock")
        import win32event

        if win32event.WaitForSingleObject(handle, 15000) != win32event.WAIT_OBJECT_0:
            raise RuntimeError("The tray process failed to exit")
    finally:
        handle.Close()
    print("The real TTS.exe opened, stayed in the tray, reopened in the original process and quit.")
