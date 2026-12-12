"""Persist only the latest formatted metrics. Ignore corrupted or foreign entries."""

from dataclasses import asdict
import datetime as dt
import json
import re

from .config import QUOTAS
from .storage import atomic_bytes


def safe(m):
    return bool(
        isinstance(m.name, str)
        and re.fullmatch(r"[\w .·()/$%+-]{1,72}", m.name)
        and not re.search(r"[\w-]{30,}", m.name, re.ASCII)
        and re.fullmatch(r"[\d.,% $+-]{1,24}([A-Z]{3}|剩余)?|已用 [\d.]+%|不限量", m.text)
        and re.fullmatch(r"[\d :/-]{0,24}", m.reset)
        and (m.percent is None or 0 <= m.percent <= 100)
    )


class Snapshots:
    def __init__(self, context):
        self.folder = context.settings.folder / "Quota"
        self.crypto = getattr(context.vault, "crypto", None)

    def path(self, name):
        if name not in QUOTAS:
            raise ValueError("Unknown subscription")
        return self.folder / (name + ".dpapi")

    def remove(self, name):
        try:
            self.path(name).unlink(missing_ok=True)
        except OSError:
            pass

    def save(self, name, when, metrics):
        if not self.crypto:
            return
        try:
            if not 1 <= len(metrics) <= 100 or not all(safe(m) for m in metrics):
                self.remove(name)
                return
            data = json.dumps(
                [name, when.isoformat(), [asdict(m) for m in metrics]], ensure_ascii=False
            ).encode()
            encrypted = self.crypto.CryptProtectData(data, "TTS quota", None, None, None, 1)
            atomic_bytes(self.path(name), encrypted)
        except Exception:
            # Quota display still works in memory, never switch to plaintext.
            self.remove(name)

    def load(self, names, metric):
        values = {}
        if not self.crypto:
            return values
        for name in names:
            try:
                file = self.path(name)
                if not file.is_file() or file.stat().st_size > 128 * 1024:
                    continue
                data = self.crypto.CryptUnprotectData(file.read_bytes(), None, None, None, 1)[1]
                stored, stamp, items = json.loads(data)
                when = dt.datetime.fromisoformat(stamp)
                if stored != name or not (dt.timedelta() <= dt.datetime.now() - when < dt.timedelta(days=7)):
                    continue
                metrics = [metric(**row) for row in items]
                if 1 <= len(metrics) <= 100 and all(safe(m) for m in metrics):
                    values[name] = when, metrics
            except Exception:
                continue
        return values
