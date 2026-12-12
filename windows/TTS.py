"""Entry point shared by the isolated portable runtime and a source checkout."""

from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent / "scripts")]


def main():
    if sys.argv[1:] == ["--verify-installation"]:
        from tts_win.verify import verify

        return verify()
    if sys.argv[1:] in (["--export-usage"], ["--export-usage", "--due"]):
        from tts_win.history import Archive
        from tts_win.config import data_dir

        Archive(data_dir()).local(due="--due" in sys.argv)
        return 0
    if sys.argv[1:]:
        return 2
    if sys.platform != "win32":
        print("The TTS Windows client requires Windows 10/11 x64.", file=sys.stderr)
        return 2
    from tts_win.app import run

    return run()


if __name__ == "__main__":
    try:
        status = main()
    except Exception as exc:
        if len(sys.argv) == 1 and sys.platform == "win32":
            import ctypes

            detail = "请将压缩包完整解压到本机文件夹，并检查系统和文件权限。"
            if type(exc).__name__ == "UserError":
                detail = str(exc)
            ctypes.windll.user32.MessageBoxW(None, detail + "\n" + type(exc).__name__, "TTS 启动失败", 16)
            status = 1
        else:
            raise
    sys.exit(status)
