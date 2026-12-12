"""Exercise a clone's double-click path against a local build or the pinned public release."""

import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

from package import BUNDLE, ROOT, ZIP_NAME


def main(published=False):
    script = (ROOT / "Start-TTS.cmd").read_text(encoding="ascii")
    pinned = re.search(r'set "TTS_SHA256=([a-f0-9]{64})"', script)
    if not pinned:
        raise RuntimeError("The source launcher must pin a SHA-256")
    with tempfile.TemporaryDirectory(prefix="boot-") as d:
        local = Path(d) / "user"
        repo = Path(d) / "TTS 源码 & copy"
        repo.mkdir()
        env = dict(os.environ, LOCALAPPDATA=str(local), TTS_BOOTSTRAP_VERIFY="1")
        cmd = repo / "Start-TTS.cmd"
        args = [str(Path(os.environ["SystemRoot"]) / "System32/cmd.exe"), "/d", "/c", "Start-TTS.cmd"]
        if published:
            # The checked-out launcher, no substituted hash and no adjacent archive.
            # Downloads from GitHub with the ordinary anonymous PowerShell code path.
            shutil.copyfile(ROOT / "Start-TTS.cmd", cmd)
            subprocess.run(args, cwd=repo, env=env, timeout=750, check=True)
            caches = list((local / "TTS" / "Releases").glob("*/TTS.exe"))
            if len(caches) != 1 or not caches[0].parent.name.endswith(pinned.group(1)[:12]):
                raise RuntimeError("Expected the pinned release under the isolated user profile")
            print("Start-TTS.cmd downloaded the published release, verified its pinned hash and ran TTS.exe.")
            return
        # Rebuilt archives differ in timestamps. Replace only the digest in
        # this disposable copy so new code can be checked before publication.
        expected = (BUNDLE / "SHA256SUMS.txt").read_text(encoding="ascii").split()[0]
        test_script = script.replace(pinned.group(1), expected)
        cmd.write_text(test_script, encoding="ascii", newline="\r\n")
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
    main(published=sys.argv[1:] == ["--published"])
