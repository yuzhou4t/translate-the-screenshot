"""Build a portable distribution from a clean Windows x64 CPython 3.11 venv."""

import hashlib
import importlib.metadata
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import zipfile

from PIL import Image

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
BUILD = ROOT / "build"
BUNDLE = BUILD / "windows-release"
ZIP_NAME = "TTS-0.3.0-Windows-x64.zip"
SITES = Path(sys.prefix) / "Lib/site-packages"
EXCLUSIONS = shutil.ignore_patterns(
    "__pycache__",
    "*.pyc",
    "*.pyo",
    "*.pdb",
    "*.lib",
    "*.exp",
    "test",
    "tests",
    ".pytest_cache",
    "*.pyi",
    "examples",
)
DASHBOARD_FILES = (
    "TTS-Dashboard.exe",
    "WebView2Loader.dll",
    "Microsoft.Web.WebView2.Core.dll",
    "Microsoft.Web.WebView2.WinForms.dll",
    "WebView2-LICENSE.txt",
    "WebView2-NOTICE.txt",
)


def copy(src, dst):
    if src.is_dir():
        shutil.copytree(src, dst, ignore=EXCLUSIONS)
    else:
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)


def runtime(dest):
    base = Path(sys.base_prefix)
    dest.mkdir(parents=True)
    for name in ("python.exe", "pythonw.exe", "python311.dll", "python3.dll", "LICENSE.txt"):
        copy(base / name, dest / name)
    copy(base / "DLLs", dest / "DLLs")
    for item in (base / "Lib").iterdir():
        if item.name.lower() not in {
            "test",
            "site-packages",
            "ensurepip",
            "idlelib",
            "tkinter",
            "turtledemo",
            "__pycache__",
        }:
            copy(item, dest / "Lib" / item.name)
    for item in SITES.iterdir():
        if item.name not in {"__pycache__", "pip"} and not item.name.startswith("pip-"):
            copy(item, dest / "Lib/site-packages" / item.name)
    # App-local VC redistributables, never copied from an OS system directory.
    studio = Path(os.environ["ProgramFiles"]) / "Microsoft Visual Studio/2022"
    crts = list(studio.glob("*/VC/Redist/MSVC/*/x64/Microsoft.VC14*.CRT"))
    if not crts:
        raise RuntimeError("Install the Visual Studio 2022 x64 C++ redistributable files first")
    crt = max(crts, key=lambda d: tuple(map(int, d.parents[1].name.split("."))))
    for source in [crt, *crt.parent.glob("Microsoft.VC14*.OpenMP")]:
        for file in source.glob("*.dll"):
            copy(file, dest / file.name)
    for name in ("msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll"):
        if not (dest / name).exists():
            raise RuntimeError("Incomplete MSVC runtime: " + name)
    # Explicitly isolate the runtime from any registered system interpreters.
    paths = [".", "DLLs", "Lib", "Lib/site-packages", "import site"]
    (dest / "python311._pth").write_text("\n".join(paths) + "\n", encoding="ascii")
    for name in DASHBOARD_FILES:
        copy(BUILD / "dashboard" / name, dest / "dashboard" / name)


def application(dest):
    for item in [
        HERE / "TTS.py",
        *sorted((HERE / "tts_win").glob("*.py")),
        *sorted((HERE / "tts_win").glob("*.svg")),
        ROOT / "scripts/usage_history.py",
        ROOT / "scripts/antigravity_speed.py",
        ROOT / "App/Resources/AppIconSource.png",
        ROOT / "App/Resources/cc-switch-usage.sql",
        *sorted((ROOT / "App/Resources").glob("ProviderIcon-*.svg")),
        *sorted((ROOT / "App/Resources").glob("*-NOTICE.txt")),
    ]:
        copy(item, dest / item.relative_to(ROOT))
    # Include the source for the native launcher and account connector as well.
    for item in ("Launcher.cs", "Dashboard.cs", "History.js"):
        copy(HERE / "native" / item, dest / "windows/native" / item)
    (dest / "README-Windows.txt").write_text(
        (HERE / "README-Windows.txt").read_text(encoding="utf8"), encoding="utf-8-sig"
    )
    icon = dest.parent / "TTS.ico"
    with Image.open(ROOT / "App/Resources/AppIconSource.png") as image:
        image.save(icon, format="ICO", sizes=[(s, s) for s in (16, 24, 32, 48, 64, 128, 256)])
    compiler = Path(os.environ["WINDIR"]) / "Microsoft.NET/Framework64/v4.0.30319/csc.exe"
    subprocess.run(
        [
            str(compiler),
            "/nologo",
            "/target:winexe",
            "/platform:x64",
            "/codepage:65001",
            "/optimize+",
            "/r:System.Windows.Forms.dll",
            "/out:" + str(dest / "TTS.exe"),
            "/win32icon:" + str(icon),
            str(HERE / "native/Launcher.cs"),
        ],
        check=True,
    )


def notices(dest):
    entries = [
        "TTS for Windows · Third-party packages and upstream source references",
        "The runtime and shared libraries are distributed unmodified as separate, replaceable files.",
        "See each package's .dist-info directory under runtime/Lib/site-packages for its metadata and notices.",
        "CPython "
        + sys.version.split()[0]
        + " · https://www.python.org/downloads/source/ · runtime/LICENSE.txt",
        "Microsoft VC x64 redistributable · https://visualstudio.microsoft.com/license-terms/",
        "Microsoft.Web.WebView2 1.0.3537.50 · runtime/dashboard/WebView2-LICENSE.txt and WebView2-NOTICE.txt",
        "Qt for Python / Qt 6.9.3 · https://download.qt.io/archive/qt/6.9/6.9.3/",
        "Qt for Python sources · https://download.qt.io/official_releases/QtForPython/pyside6/",
        "FFmpeg, x264 and related libraries in the PyAV wheel · https://github.com/PyAV-Org/pyav-ffmpeg",
        "https://ffmpeg.org/download.html · https://code.videolan.org/videolan/x264",
        "OpenCV · https://github.com/opencv/opencv-python",
        "RapidOCR · https://github.com/RapidAI/RapidOCR",
        "Argos translation model files are optional downloads. They are not included in this archive.",
        "",
    ]
    rows = []
    for dist in importlib.metadata.distributions(path=[str(SITES)]):
        name = dist.metadata["Name"]
        if name.lower() == "pip":
            continue
        license_name = dist.metadata["License-Expression"] or dist.metadata["License"] or ""
        rows.append(
            f"{name} {dist.version} · https://pypi.org/project/{name}/{dist.version}/ · "
            + license_name.split("\n")[0][:130]
        )
    (dest / "THIRD-PARTY.txt").write_text(
        "\n".join(entries + sorted(rows, key=str.lower)) + "\n", encoding="utf-8-sig"
    )


def archive(folder, output):
    count = 0
    with zipfile.ZipFile(output, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as target:
        for entry in sorted(folder.rglob("*")):
            if entry.is_symlink():
                raise RuntimeError("Link in release tree")
            if not entry.is_file():
                continue
            if entry.suffix in {".dpapi", ".pyc", ".db", ".pem", ".key", ".pfx"} or entry.name in {
                "auth.json",
                ".env",
                "settings.json",
                "profiles.json",
                "device-id.txt",
            }:
                raise RuntimeError("Unexpected file in release tree: " + entry.name)
            path = entry.relative_to(folder.parent).as_posix()
            target.write(entry, path)
            count += 1
    with output.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    output.with_name("SHA256SUMS.txt").write_text(
        digest + "  " + output.name + "\n", encoding="ascii", newline="\n"
    )
    print(f"{count} files / {output.stat().st_size:,} bytes / SHA-256 {digest}", flush=True)


def main():
    if (
        sys.version_info[:2] != (3, 11)
        or sys.base_prefix == sys.prefix
        or os.name != "nt"
        or struct.calcsize("P") != 8
    ):
        raise RuntimeError("Use a clean, dedicated Windows x64 CPython 3.11 venv")
    BUNDLE.mkdir(exist_ok=True, parents=True)
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="pack-") as temp:
        dest = Path(temp) / "TTS"
        runtime(dest / "runtime")
        application(dest)
        notices(dest)
        archive(dest, BUNDLE / ZIP_NAME)


if __name__ == "__main__":
    main()
