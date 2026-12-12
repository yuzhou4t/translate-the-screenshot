"""Per-provider quota readers. No scans of desktop login databases or browser secrets."""

from dataclasses import dataclass
import datetime as dt
import json
import math
import subprocess

from PySide6.QtCore import QObject, QTimer, Signal

from . import cli, network
from .config import QUOTAS, UserError, ROOT
from .quota_cache import Snapshots


def number(value):
    if type(value) not in (float, int, str):
        return None
    try:
        parsed = float(value)
        return parsed if math.isfinite(parsed) and parsed >= 0 else None
    except ValueError:
        return None


def reset_date(value):
    if isinstance(value, dict):
        value = value.get("seconds")
    try:
        seconds = number(value)
        if seconds:
            stamp = dt.datetime.fromtimestamp(seconds / 1000 if seconds >= 1e12 else seconds)
        else:
            stamp = dt.datetime.fromisoformat(str(value).replace("Z", "+00:00")).astimezone()
        return stamp.strftime("%m-%d %H:%M")
    except (ValueError, OSError, OverflowError):
        return ""


@dataclass(frozen=True)
class Metric:
    name: str
    text: str
    percent: float | None = None
    reset: str = ""


def remaining(label, amount, end):
    pct = min(100.0, max(0.0, amount))
    return Metric(label, f"{pct:.1f}% 剩余", pct, reset_date(end))


def usage(label, used, end):
    return remaining(label, 100 - used, end)


def codex(data):
    base = data.get("rateLimits") or data.get("rate_limits") or {}
    extras = data.get("rateLimitsByLimitId") or data.get("rate_limits_by_limit_id") or {}
    main_id = base.get("limitId") or base.get("limit_id") or "codex"
    items = [("", base)]
    for key, bucket in extras.items():
        if main_id not in (key, bucket.get("limitId"), bucket.get("limit_id")):
            items.append((bucket.get("limitName") or bucket.get("limit_name") or key, bucket))
    for title, limits in items:
        for name, default in (("primary", "短时额度"), ("secondary", "长期额度")):
            window = limits.get(name) or {}
            used = number(window.get("usedPercent", window.get("used_percent")))
            if used is None:
                continue
            duration = number(window.get("windowDurationMins", window.get("window_duration_mins"))) or 0
            label = (
                "5 小时"
                if 270 <= duration <= 330
                else "周额度"
                if 9000 <= duration <= 11500
                else "月额度"
                if duration >= 40000
                else default
            )
            yield usage(
                f"{title} · {label}" if title else label,
                used,
                window.get("resetsAt", window.get("resets_at")),
            )
    credits = base.get("credits") or {}
    if credits.get("unlimited"):
        yield Metric("Credits", "不限量")
    elif number(credits.get("balance")) is not None:
        yield Metric("Credits", str(credits["balance"]))


def cursor(data):
    individual = data.get("individualUsage") or data
    plan = data.get("planUsage") or individual.get("plan") or {}
    reset = data.get("billingCycleEnd") or data.get("billingCycleEndDate")
    found = False
    for name, label in (("autoPercentUsed", "Cursor 模型"), ("apiPercentUsed", "其他模型")):
        used = number(plan.get(name))
        if used is not None:
            yield usage(label, used, reset)
            found = True
    if not found:
        total = number(plan.get("totalPercentUsed"))
        limit = number(plan.get("limit"))
        spent = number(plan.get("includedSpend", plan.get("used", 0)))
        if total is not None:
            yield usage("总额度", total, reset)
        elif limit and spent is not None:
            yield Metric(
                "套餐余额",
                f"$ {max(0, limit - spent) / 100:.2f}",
                max(0, 100 * (1 - spent / limit)),
                reset_date(reset),
            )
    payg = data.get("spendLimitUsage") or individual.get("onDemand") or {}
    limit = number(payg.get("individualLimit", payg.get("limit")))
    used = number(payg.get("individualUsed", payg.get("used", 0)))
    if limit and used is not None and payg.get("enabled") is not False:
        yield Metric(
            "按量付费上限剩余",
            f"$ {max(0, limit - used) / 100:.2f}",
            max(0, 100 * (1 - used / limit)),
            reset_date(reset),
        )


def grok_bot(data):
    if data.get("usesPooledEnterpriseAllowance"):
        raise UserError("企业共享套餐没有单独的个人周额度。")
    used = number(data.get("usagePercent", 0 if data.get("hasNonZeroIncludedLimit") else None))
    if used is not None:
        yield usage("周额度", used, data.get("nextResetTimestampUtc"))


def grok(data):
    config = data.get("config") or {}
    period = config.get("currentPeriod") or {}
    used = number(config.get("creditUsagePercent"))
    if used is None and (period or config.get("isUnifiedBillingUser")):
        used = 0
    if used is None:
        limit = number((config.get("monthlyLimit") or data.get("monthlyLimit") or {}).get("val"))
        paid = number((config.get("used") or (data.get("usage") or {}).get("totalUsed") or {}).get("val"))
        if limit and paid is not None:
            used = 100 * paid / limit
    if used is not None:
        yield usage(
            "共享周额度" if "WEEK" in period.get("type", "") else "共享额度",
            used,
            period.get("end") or config.get("billingPeriodEnd"),
        )
    prepaid = number((config.get("prepaidBalance") or {}).get("val"))
    if prepaid:
        yield Metric("额外 Credits", f"$ {prepaid / 100:.2f}")
    for item in config.get("productUsage") or []:
        pct = number(item.get("usagePercent"))
        if pct is not None:
            yield Metric(item.get("product", "").removeprefix("PRODUCT_").title(), f"已用 {pct:.1f}%")


def agy(data):
    command = data.get("command") or {}
    if data.get("status") != "SUCCESS" or command.get("name") != "usage":
        return
    for group in command.get("data", {}).get("groups", []):
        for bucket in group.get("buckets", []):
            fraction = number(bucket.get("remainingFraction"))
            if fraction is None or fraction > 1 or bucket.get("disabled"):
                continue
            name = " · ".join(x for x in [group.get("name"), bucket.get("window") or bucket.get("name")] if x)
            yield remaining(name, 100 * fraction, bucket.get("resetTime"))


def minimax(data):
    if (data.get("base_resp") or {}).get("status_code", 0) != 0:
        raise UserError("请检查 MiniMax Coding Plan 监控 Key 与地区。")
    rows = (data.get("data") or data).get("model_remains") or []
    item = next((row for row in rows if row.get("model_name") == "general"), rows[0] if rows else {})
    for key, label, reset in (("interval", "5 小时", "end_time"), ("weekly", "周额度", "weekly_end_time")):
        prefix = "current_" + key + "_"
        if item.get(prefix + "status") == 3:
            yield Metric(label, "不限量")
            continue
        value = number(item.get(prefix + "remaining_percent"))
        total, used = number(item.get(prefix + "total_count")), number(item.get(prefix + "usage_count"))
        if value is None and total and used is not None:
            value = 100 * (1 - used / total)
        if value is not None:
            yield remaining(label, value, item.get(reset))


def deepseek(data):
    for balance in data.get("balance_infos", []):
        total = number(balance.get("total_balance"))
        if total is not None:
            yield Metric("余额", f"{total:,.2f} {balance.get('currency', '')}")
        for field, title in (("topped_up_balance", "充值"), ("granted_balance", "赠送")):
            value = number(balance.get(field))
            if value is not None:
                yield Metric(title, f"{value:,.2f} {balance.get('currency', '')}")


PARSERS = {
    "codex": codex,
    "cursor": cursor,
    "grokBot": grok_bot,
    "grok": grok,
    "agy": agy,
    "minimax": minimax,
    "deepseek": deepseek,
}


def parsed(name, data):
    try:
        metrics = list(PARSERS[name](data))
        if metrics:
            return metrics
    except (ValueError, TypeError, KeyError, AttributeError):
        pass
    raise UserError("服务未返回可用的个人额度。上次成功结果已保留。")


def dashboard(name, interactive, disconnect=False, *, history=False):
    helper = ROOT / "runtime" / "dashboard" / "TTS-Dashboard.exe"
    if not helper.is_file():
        helper = ROOT / "build" / "dashboard" / "TTS-Dashboard.exe"
    if not helper.is_file():
        raise UserError("需安装 Windows 发布包中的账号连接组件，或先运行 build_dashboard.ps1。")
    mode = "history" if history else "disconnect" if disconnect else "connect" if interactive else "refresh"
    reply = subprocess.run(
        [str(helper), name, mode],
        capture_output=True,
        timeout=600 if interactive else 90 if history else 35,
        creationflags=cli.HIDDEN,
    )
    if history:
        if reply.returncode or not reply.stdout or len(reply.stdout) > 32 * 1024**2 + 25:
            raise UserError("无法获取 Cursor 历史。请先连接 Cursor 网页账号，或导入手动导出的官方 CSV。")
        return reply.stdout
    if reply.returncode or len(reply.stdout) > 512_000:
        raise UserError("请点击“连接账号”登录并检查用量页。若已登录，当前账号可能未开放此额度。")
    if disconnect:
        return None
    try:
        return json.loads(reply.stdout.decode("utf-8-sig"))
    except ValueError:
        raise UserError("用量页未返回可解析的额度。") from None


def fetch(name, settings, vault, token, interactive=False):
    token.check()
    if name == "codex":
        from .accounts import SESSION_LOCK

        with SESSION_LOCK, cli.codex_session(token=token) as session:
            session.init_codex()
            data = session.call("account/rateLimits/read")
    elif name == "grok":
        data = cli.grok_usage(token)
    elif name == "agy":
        data = cli.agy_usage()
    else:
        key = vault.read("quota-" + name)
        if name == "deepseek" and not key and settings["reuseDeepSeek"]:
            key = vault.read("deepseek")
        if name in ("cursor", "grokBot"):
            if interactive or not key:
                data = dashboard(name, interactive)
            else:
                method = "GetSandUsageStatus" if name == "grokBot" else "GetCurrentPeriodUsage"
                data = network.send(
                    "https://api2.cursor.sh/aiserver.v1.DashboardService/" + method,
                    body={},
                    headers={"Authorization": "Bearer " + key, "Connect-Protocol-Version": "1"},
                    timeout=15,
                )
        elif not key:
            raise UserError("请在订阅监控中配置监控 Key。")
        elif name == "deepseek":
            data = network.send(
                "https://api.deepseek.com/user/balance",
                headers={"Authorization": "Bearer " + key},
                timeout=12,
            )
        elif name == "minimax":
            host = (
                "https://api.minimaxi.com" if settings["minimaxRegion"] == "cn" else "https://api.minimax.io"
            )
            for path in ("/v1/token_plan/remains", "/v1/api/openplatform/coding_plan/remains"):
                token.check()
                try:
                    data = network.send(host + path, headers={"Authorization": "Bearer " + key}, timeout=12)
                    return parsed(name, data)
                except UserError as exc:
                    error = exc
            raise error
        else:
            raise UserError("未知订阅服务。")
    token.check()
    return parsed(name, data)


class QuotaStore(QObject):
    changed = Signal(str)

    def __init__(self, context):
        super().__init__()
        self.ctx = context
        self.snapshot = Snapshots(context)
        self.results = self.snapshot.load(context.settings["monitors"], Metric)
        self.attempted = {}
        self.errors = {}
        self.pending = set()
        self.timer = QTimer(self)
        self.timer.timeout.connect(self.refresh_all)
        self.switching = False

    def configure(self):
        if self.ctx.settings["monitors"]:
            self.timer.start(max(2, min(1440, self.ctx.settings["refresh"])) * 60_000)
        else:
            self.timer.stop()
        for name in QUOTAS:
            if name not in self.ctx.settings["monitors"]:
                self.invalidate(name)

    def invalidate(self, name):
        self.ctx.jobs.cancel(self, name)
        self.pending.discard(name)
        self.snapshot.remove(name)
        self.attempted.pop(name, None)
        self.results.pop(name, None)
        self.errors.pop(name, None)
        self.changed.emit(name)

    def refresh_stale(self, now=None):
        now = now or dt.datetime.now()
        for name in self.ctx.settings["monitors"]:
            last = self.attempted.get(name) or self.results.get(name, (None,))[0]
            if name not in self.pending and (not last or not 0 <= (now - last).total_seconds() <= 60):
                self.refresh(name)

    def summary(self):
        normal = attention = missing = 0
        for name in self.ctx.settings["monitors"]:
            if name not in self.results:
                missing += 1
            elif name in self.errors or any(
                (m.percent is not None and m.percent <= 20 and m.name != "按量付费上限剩余")
                or (m.name == "余额" and m.text.split()[0] == "0.00")
                for m in self.results[name][1]
            ):
                attention += 1
            else:
                normal += 1
        return normal, attention, missing

    def refresh_all(self):
        for name in self.ctx.settings["monitors"]:
            if name in QUOTAS and name not in self.pending:
                self.refresh(name)

    def refresh(self, name, interactive=False):
        if self.switching and name == "codex":
            return
        if interactive:
            self.invalidate(name)
        self.attempted[name] = dt.datetime.now()
        self.pending.add(name)
        self.changed.emit(name)

        def success(metrics):
            self.pending.discard(name)
            self.results[name] = dt.datetime.now(), metrics
            if name in self.ctx.settings["monitors"]:
                self.snapshot.save(name, *self.results[name])
            self.errors.pop(name, None)
            self.changed.emit(name)

        def fail(message):
            self.pending.discard(name)
            self.errors[name] = message
            self.changed.emit(name)

        self.ctx.jobs.start(
            self,
            name,
            lambda t: fetch(name, self.ctx.settings, self.ctx.vault, t, interactive),
            success,
            fail,
        )
