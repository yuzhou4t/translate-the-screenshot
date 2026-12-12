"""Run a clone's double-click path offline against the just-built portable ZIP."""

import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

from package import BUNDLE, ROOT, ZIP_NAME


def main():
    script = (ROOT / "Start-TTS.cmd").read_text(encoding="ascii")
    pinned = re.search(r'set "TTS_SHA256=([a-f0-9]{64})"', script)
    if not pinned:
        raise RuntimeError("The source launcher must pin a SHA-256")
    expected = (BUNDLE / "SHA256SUMS.txt").read_text(encoding="ascii").split()[0]
    # Rebuilt archives differ in timestamps. Replace only the digest in the
    # disposable copy so CI can exercise new code before a release is public.
    test_script = script.replace(pinned.group(1), expected)
    with tempfile.TemporaryDirectory(prefix="boot-") as d:
        local = Path(d) / "user"
        repo = Path(d) / "TTS 源码 & copy"
        repo.mkdir()
        env = dict(os.environ, LOCALAPPDATA=str(local), TTS_BOOTSTRAP_VERIFY="1")
        cmd = repo / "Start-TTS.cmd"
        cmd.write_text(test_script, encoding="ascii", newline="\r\n")
        args = [str(Path(os.environ["SystemRoot"]) / "System32/cmd.exe"), "/d", "/c", "Start-TTS.cmd"]
        fixture = repo / ZIP_NAME
        fixture.write_bytes(b"corrupt download")
        check = subprocess.run(args, cwd=repo, env=env, timeout=30, capture_output=True)
        if (
            check.returncode == 0
            or b"Invalid TTS archive" not in check.stderr + check.stdout
            or list(local.rglob("TTS.exe"))
        ):
            raise RuntimeError("Launcher did not stop at the SHA-256 check: " + repr(check.stderr[:500]))
        shutil.copyfile(BUNDLE / ZIP_NAME, fixture)
        subprocess.run(args, cwd=repo, env=env, timeout=150, check=True)
        if len(list(local.rglob("TTS.exe"))) != 1:
            raise RuntimeError("Unexpected bootstrap destination")
        # A second run must work from cache with the local ZIP removed.
        fixture.unlink()
        subprocess.run(args, cwd=repo, env=env, timeout=100, check=True)
        print(
            "Start-TTS.cmd rejected a corrupt ZIP, started the verified release and reused the local cache."
        )


if __name__ == "__main__":
    main()
