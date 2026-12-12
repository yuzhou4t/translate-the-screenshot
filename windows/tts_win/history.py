"""Use the same schema, SQL, calendar, deduplication and atomic merge as macOS."""

import datetime as dt
from collections import Counter, defaultdict
from dataclasses import dataclass, field
import hashlib
import io
import re
import json
from pathlib import Path
import threading
import uuid

from usage_history import (
    MAX_SNAPSHOT_BYTES,
    atomic_json,
    cursor_csv,
    export_cc,
    save_snapshot,
    snapshot_time,
    validate_snapshot,
    is_due,
)
from .config import ASSETS, UserError
from .storage import exclusive, atomic_bytes


def today():
    return dt.datetime.now(dt.timezone(dt.timedelta(hours=8))).date()


def compact(count):
    for unit, threshold in (("B", 1_000_000_000), ("M", 1_000_000), ("K", 1000)):
        if count >= threshold:
            return f"{count / threshold:.1f}".removesuffix(".0") + unit
    return f"{count:,}"


def read_snapshot(file):
    if file.stat().st_size > MAX_SNAPSHOT_BYTES:
        raise UserError("统计文件超过 32 MiB。")
    try:
        value = json.loads(file.read_bytes())
        validate_snapshot(value)
        return value
    except (ValueError, KeyError, TypeError, AttributeError, OverflowError):
        raise UserError("统计文件格式不正确，原统计已保留。") from None


def digest(source):
    return hashlib.sha256(source.encode()).hexdigest()


class Archive:
    def __init__(self, folder):
        self.folder = folder / "UsageHistory"
        self.cache = {}
        self.lock = threading.Lock()

    def load(self):
        with self.lock:
            sources, warnings, keep = {}, [], {}
            paths = sorted(self.folder.glob("*.json"))
            if len(paths) > 32:
                warnings.append("最多读取 32 份统计文件。")
            for file in paths[:32]:
                try:
                    stat = file.stat()
                    stamp = (stat.st_size, stat.st_mtime_ns, stat.st_ino)
                    old = self.cache.get(file)
                    item = old[1] if old and old[0] == stamp else read_snapshot(file)
                    keep[file] = stamp, item
                except (UserError, OSError):
                    warnings.append("部分统计文件无法读取，保留可用统计。")
                    if file not in self.cache:
                        continue
                    item = self.cache[file][1]
                    keep[file] = self.cache[file]
                key = item["sourceID"]
                if key not in sources or snapshot_time(sources[key]) < snapshot_time(item):
                    sources[key] = item
                if item.get("timingWarning"):
                    warnings.append(item["timingWarning"])
            self.cache = keep
            return list(sources.values()), "  ".join(dict.fromkeys(warnings))

    def store(self, item):
        with exclusive(self.folder / "writer.lock"):
            path = self.folder / (digest(item["sourceID"]) + ".json")
            if not path.exists() and len(list(self.folder.glob("*.json"))) >= 32:
                raise UserError("最多保留 32 个来源，请检查统计文件。")
            try:
                return save_snapshot(path, item)
            except (ValueError, TypeError, KeyError, AttributeError, OverflowError):
                raise UserError("快照过旧、已损坏或来源不符，未覆盖现有统计。") from None

    def import_file(self, path, account=""):
        path = Path(path)
        if path.suffix.lower() == ".csv":
            if not account.strip():
                raise UserError("请填写账号标识。仅使用哈希值来去重。")
            if path.stat().st_size > 128 * 1024**2:
                raise UserError("CSV 超过 128 MiB，请分时段导出。")
            try:
                data = cursor_csv(path, account)
            except (ValueError, KeyError, TypeError, AttributeError):
                raise UserError("Cursor CSV 格式异常，请重新导出带 Tokens 的记录。") from None
        else:
            data = read_snapshot(path)
        return self.store(data)

    def cursor(self, due=False, check=lambda: None):
        """Use only the separate, user-connected dashboard. Never keep a raw export."""
        from .quota import dashboard

        with exclusive(self.folder / "cursor.lock"):
            state = self.folder / "cursor-success.state"
            if due and not is_due(state):
                return None
            check()
            payload = dashboard("cursor", False, history=True)
            check()
            try:
                key, _, data = payload.partition(b"\n")
                if not re.fullmatch(b"[0-9a-f]{24}", key) or not data or len(data) > 32 * 1024**2:
                    raise ValueError
                with io.StringIO(data.decode("utf-8-sig"), newline="") as stream:
                    item = cursor_csv(stream, key.decode("ascii"))
                # The dashboard already computed the shared, normalized account hash.
                item["sourceID"] = "cursor-account:" + key.decode("ascii")
                if not item["records"]:
                    raise ValueError
            except (ValueError, KeyError, TypeError, AttributeError):
                raise UserError("账号或 CSV 格式发生变化，已保留上次统计。可改用手动导入。") from None
            check()
            value = self.store(item)
            atomic_json(state, {"capturedAt": value["capturedAt"]})
            return value

    def adopt_device(self, legacy):
        """Reuse a previous standalone collector's identity without modifying its files."""
        legacy = Path(legacy)
        with exclusive(self.folder / "local.lock"):
            try:
                if legacy.stat().st_size > 128:
                    raise ValueError
                device = str(uuid.UUID(legacy.read_text(encoding="utf-8-sig").strip()))
            except (ValueError, OSError):
                raise UserError("未读到有效的设备 ID。请选择原采集目录中的 device-id.txt。") from None
            identity = self.folder / "device-id.txt"
            if identity.exists():
                previous = str(uuid.UUID(identity.read_text(encoding="ascii").strip()))
                old = self.folder / (digest("cc-switch:" + previous) + ".json")
                if previous != device and old.exists():
                    raise UserError("本机已使用其他设备 ID 保存数据。为防止重复统计，未更改来源。")
            atomic_bytes(identity, device.encode("ascii"))

    def export_local(self, destination):
        with exclusive(self.folder / "local.lock"):
            identity = self.folder / "device-id.txt"
            if not identity.is_file():
                raise UserError("请先导入本机 CC Switch 数据。")
            key = "cc-switch:" + str(uuid.UUID(identity.read_text(encoding="ascii").strip()))
            file = self.folder / (digest(key) + ".json")
            if not file.is_file():
                raise UserError("尚未导入本机 CC Switch 统计。")
            data = read_snapshot(file)
            if data["sourceID"] != key or data["scope"] != "device":
                raise UserError("快照与本机设备标识不一致，已停止导出。")
            target = Path(destination)
            if target.resolve().is_relative_to(self.folder.resolve()):
                raise UserError("请选择统计目录以外的导出位置。")
            if target.exists():
                existing = read_snapshot(target)
                if existing["sourceID"] != key or snapshot_time(existing) > snapshot_time(data):
                    raise UserError("目标已有其他来源或更新的统计，请另选文件名。")
            atomic_json(target, data, byte_limit=MAX_SNAPSHOT_BYTES)

    def local(self, due=False, db=None):
        with exclusive(self.folder / "local.lock"):
            identity = self.folder / "device-id.txt"
            if not identity.exists():
                atomic_bytes(identity, str(uuid.uuid4()).encode())
            device = str(uuid.UUID(identity.read_text(encoding="ascii").strip()))
            path = self.folder / (digest("cc-switch:" + device) + ".json")
            if due and path.exists() and not is_due(path):
                return None
            db = db or Path.home() / ".cc-switch" / "cc-switch.db"
            if not db.is_file():
                raise UserError("未找到 CC Switch 数据库，请先完成本机用量采集。")
            data = export_cc(db, ASSETS / "cc-switch-usage.sql", device, "Windows")
            return self.store(data)


TOOL_LABELS = {
    "agy": "Antigravity",
    "claude": "Claude Code",
    "codex": "Codex",
    "grok": "Grok Build",
    "grokBot": "Grok Bot",
    "cursor": "Cursor",
    "gemini": "Gemini",
    "opencode": "OpenCode",
}
GROUPS = {"tool": "工具", "model": "模型", "source": "数据来源", "month": "月度汇总"}


@dataclass
class Summary:
    tokens: int = 0
    requests: int = 0
    fresh: int = 0
    output: int = 0
    cache: int = 0
    writes: int = 0
    missing: int = 0
    unpriced: int = 0
    cost: float | None = None
    timed: int = 0
    duration: int = 0
    samples: int = 0
    generation: int = 0
    generated: int = 0
    native: int = 0

    def add(self, record):
        self.tokens += record["totalTokens"]
        self.requests += record["requests"]
        self.fresh += record["inputTokens"]
        self.output += record["outputTokens"]
        self.cache += record["cacheReadTokens"]
        self.writes += record["cacheWriteTokens"]
        self.missing += record["missingTokenRows"]
        price = record.get("costUSD")
        absent = record.get("missingCostRows")
        self.unpriced += (record["requests"] if price is None else 0) if absent is None else absent
        if price is not None:
            self.cost = (self.cost or 0) + price
        self.timed += record.get("estimatedSpeedOutputTokens") or 0
        self.duration += record.get("estimatedSpeedDurationMs") or 0
        self.samples += record.get("estimatedSpeedSamples") or 0
        self.generated += record.get("speedOutputTokens") or 0
        self.generation += record.get("speedGenerationMs") or 0
        if record.get("speedTimingSource") == "antigravity-native":
            self.native += record.get("estimatedSpeedSamples") or 0

    @property
    def price(self):
        if self.cost is None:
            return "未计价" if self.unpriced else "—"
        return f"$ {self.cost:,.2f}" + (" *" if self.unpriced else "")

    @property
    def rate(self):
        return f"{self.cache / max(1, self.cache + self.writes + self.fresh):.1%}"

    @property
    def speed(self):
        return f"≈{self.timed * 1000 / self.duration:.1f}" if self.duration and self.samples else "—"

    def tooltip(self):
        extra = f"\n纯生成速率 {self.generated * 1000 / self.generation:.1f} tok/s" if self.generation else ""
        return (
            f"输入 {self.fresh:,}  ·  输出 {self.output:,}  ·  写缓存 {self.writes:,}\n"
            f"缓存命中 {self.cache:,} ({self.rate})  ·  请求 {self.requests:,}\n"
            f"未报告 Tokens {self.missing:,} 条   ·   未计价 {self.unpriced:,} 条\n"
            f"含等待速率 {self.speed} tok/s，按总输出 ÷ 总耗时计算\n"
            f"有效样本 {self.samples:,}，其中 Antigravity 原生计时 {self.native:,}" + extra
        )


@dataclass
class Report:
    total: Summary = field(default_factory=Summary)
    days: dict = field(default_factory=lambda: defaultdict(Summary))
    top: dict = field(default_factory=lambda: defaultdict(Counter))
    rows: dict = field(default_factory=lambda: defaultdict(Summary))
    labels: dict = field(default_factory=dict)

    @classmethod
    def build(
        cls,
        snapshots,
        *,
        period="all",
        source="",
        tool="",
        day="",
        group="tool",
        now=None,
        check=lambda: None,
    ):
        report = cls()
        now = now or today()
        start = {
            "all": "",
            "month": now.replace(day=1).isoformat(),
            "30": (now - dt.timedelta(days=29)).isoformat(),
            "365": (now - dt.timedelta(days=364)).isoformat(),
        }[period]
        end = now.isoformat()
        first = (now - dt.timedelta(days=364 + now.weekday())).isoformat()
        for item in snapshots:
            sid = item["sourceID"]
            if source and source != sid:
                continue
            for index, row in enumerate(item["records"]):
                if not index % 1024:
                    check()
                d, name = row["day"], row["tool"]
                if not start <= d <= end or (tool and name != tool):
                    continue
                report.total.add(row)
                if d >= first:
                    report.days[d].add(row)
                    report.top[d][TOOL_LABELS.get(name, name)] += row["totalTokens"]
                if day and day != d:
                    continue
                if group == "source":
                    key, label = sid, item["label"]
                elif group == "month":
                    key = label = d[:7]
                elif group == "tool":
                    key, label = name, TOOL_LABELS.get(name, name)
                else:
                    key = label = row["model"] or "未注明模型"
                report.rows[key].add(row)
                report.labels[key] = label
        return report
