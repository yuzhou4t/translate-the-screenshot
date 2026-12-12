"""Verify the ZIP through its GUI launcher with developer tools absent from PATH."""

import hashlib
import os
from pathlib import Path
import subprocess
import tempfile
import zipfile

from package import BUNDLE, ZIP_NAME, BUILD
from verify_desktop import verify_desktop


def run():
    package = BUNDLE / ZIP_NAME
    with package.open("rb") as f:
        actual = hashlib.file_digest(f, "sha256").hexdigest()
    if (BUNDLE / "SHA256SUMS.txt").read_text().split() != [actual, ZIP_NAME]:
        raise RuntimeError("SHA-256 mismatch")
    with tempfile.TemporaryDirectory(prefix="tts-") as directory:
        work = Path(directory) / "中文 路径"
        with zipfile.ZipFile(package) as z:
            z.extractall(work)
        dest = work / "TTS"
        windows = os.environ["WINDIR"]
        env = {
            k: v
            for k, v in os.environ.items()
            if k.upper() not in ("PYTHONPATH", "PYTHONHOME", "VIRTUAL_ENV", "PATH")
        }
        env["PATH"] = windows + "\\System32;" + windows
        env["TTS_VERIFY_OUTPUT"] = str(BUILD / "windows-preview")
        model = BUILD / "en_zh-1_9.argosmodel"
        if model.is_file():
            env["TTS_VERIFY_MODEL"] = str(model)
        elif os.getenv("GITHUB_ACTIONS") == "true":
            raise RuntimeError("Missing offline smoke-test fixture")
        env["LOCALAPPDATA"] = str(work / "fresh user")
        Path(env["LOCALAPPDATA"]).mkdir()
        check = subprocess.run(
            [str(dest / "TTS.exe"), "--verify-installation"], cwd=work, env=env, timeout=100
        )
        if check.returncode != 0:
            # pythonw.exe normally has no console. Reproduce under the *packaged*
            # console interpreter to show a useful error in the failed CI log.
            subprocess.run(
                [
                    str(dest / "runtime/python.exe"),
                    "-I",
                    "-B",
                    "-X",
                    "utf8",
                    str(dest / "windows/TTS.py"),
                    "--verify-installation",
                ],
                cwd=work,
                env=env,
                timeout=100,
            )
            raise RuntimeError(f"Packaged launcher exited with {check.returncode}")
        screens = list((BUILD / "windows-preview").glob("*.png"))
        if len(screens) < (15 if model.is_file() else 13):
            raise RuntimeError("Missing verification screenshots")
        if (Path(env["LOCALAPPDATA"]) / "TTS").exists():
            raise RuntimeError("Verification unexpectedly used a persistent user profile")
        helper = dest / "runtime/dashboard/TTS-Dashboard.exe"
        result = subprocess.run([str(helper), "verify"], cwd=work, env=env, timeout=15)
        if result.returncode not in (0, 4):
            raise RuntimeError("The packaged WebView2 helper did not load")
        print(
            "WebView2 Runtime detected."
            if not result.returncode
            else "Optional WebView2 Runtime unavailable."
        )
        verify_desktop(dest, env)
        print(
            f"Portable TTS.exe passed a clean profile, private runtime, Unicode path and {len(screens)} GUI checks."
        )


if __name__ == "__main__":
    run()
