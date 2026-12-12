"""Per-user state. Keep secrets out of settings, backups, the repository and logs."""

import json
import os
from contextlib import contextmanager
from dataclasses import dataclass, asdict, fields
from pathlib import Path
from threading import RLock
from urllib.parse import urlsplit

from usage_history import atomic_json

ROOT = Path(__file__).resolve().parents[2]
ASSETS = ROOT / "App" / "Resources"


class UserError(Exception):
    """Safe to display. Other exception messages may contain URLs, keys or input."""


def error_text(error):
    if isinstance(error, UserError):
        return str(error)
    if isinstance(error, PermissionError):
        return "没有访问权限，请检查文件或系统设置。"
    if isinstance(error, TimeoutError):
        return "请求超时，请稍后再试。"
    return f"操作失败（{type(error).__name__}），请检查配置和文件后重试。"


def data_dir():
    return Path(os.environ.get("LOCALAPPDATA", Path.home() / ".local" / "share")) / "TTS"


@dataclass(frozen=True)
class Service:
    name: str
    endpoint: str = ""
    models: tuple[str, ...] = ()
    identifier: str = ""
    secret: str = "API Key"
    region: str = ""
    ai: bool = False


VOLC = "https://translate.volcengineapi.com"
SERVICES = {
    "mymemory": Service("MyMemory · 免费", "https://api.mymemory.translated.net/get", secret=""),
    "local": Service("本地离线翻译", secret=""),
    "openai": Service(
        "OpenAI 兼容接口",
        "https://api.openai.com/v1/chat/completions",
        ("gpt-6-luna", "gpt-6.1-terra", "gpt-6.1-sol", "gpt-6-astra", "gpt-4.1-mini"),
        ai=True,
    ),
    "codex": Service("Codex · ChatGPT 订阅", models=("gpt-6-luna",), secret="", ai=True),
    "glm": Service(
        "智谱 GLM",
        "https://open.bigmodel.cn/api/paas/v4/chat/completions",
        ("glm-5.3-flash", "glm-5.3-flashx", "glm-5.3", "glm-5.2"),
        ai=True,
    ),
    "siliconflow": Service(
        "硅基流动",
        "https://api.siliconflow.cn/v1/chat/completions",
        ("Qwen/Qwen3.8-27B", "zai-org/GLM-5.3-Flash", "Qwen/Qwen3.8-Plus", "deepseek-ai/DeepSeek-V4.1-Flash"),
        ai=True,
    ),
    "deepseek": Service(
        "DeepSeek",
        "https://api.deepseek.com/chat/completions",
        ("deepseek-flash", "deepseek-v4-pro"),
        ai=True,
    ),
    "gemini": Service(
        "Gemini",
        "https://generativelanguage.googleapis.com/v1beta",
        ("gemini-3.8-flash", "gemini-3.5-flash-lite", "gemini-4-argon"),
        ai=True,
    ),
    "deepl": Service("DeepL", "https://api-free.deepl.com/v2/translate"),
    "google": Service("Google Cloud", "https://translation.googleapis.com/language/translate/v2"),
    "bing": Service("Microsoft / Bing", "https://api.cognitive.microsofttranslator.com/translate"),
    "baidu": Service(
        "百度翻译",
        "https://fanyi-api.baidu.com/api/trans/vip/translate",
        identifier="App ID",
        secret="Secret Key",
    ),
    "tencent": Service(
        "腾讯云 TMT",
        "https://tmt.tencentcloudapi.com",
        identifier="Secret ID",
        secret="Secret Key",
        region="ap-guangzhou",
    ),
    "volcengine": Service(
        "火山翻译", VOLC, identifier="AccessKey ID", secret="Secret Access Key", region="cn-north-1"
    ),
}
QUOTAS = {
    "codex": "Codex",
    "grok": "Grok Build",
    "grokBot": "Grok Bot",
    "cursor": "Cursor",
    "deepseek": "DeepSeek",
    "minimax": "MiniMax",
    "agy": "Antigravity",
}
ACTIONS = {
    "capture": ("截图到剪贴板", "Ctrl+Alt+Q"),
    "selection": ("划词翻译", "Ctrl+Alt+D"),
    "input": ("输入翻译", "Ctrl+Alt+A"),
    "translate": ("截图翻译", "Ctrl+Alt+S"),
    "ocr": ("截图 OCR", "Ctrl+Alt+O"),
    "silent": ("静默截图 OCR", "Ctrl+Alt+C"),
    "file": ("图片文件 OCR", ""),
    "local": ("本地坐标翻译", "Ctrl+Alt+W"),
    "api": ("API 高质量坐标翻译", ""),
    "volc": ("火山图片翻译 Beta", ""),
    "record": ("录屏", "Ctrl+Shift+Z"),
}
DIRECTIONS = {
    "自动检测 → 中文": ("auto", "zh-CN"),
    "自动检测 → 英文": ("auto", "en"),
    "英文 → 中文": ("en", "zh-CN"),
    "中文 → 英文": ("zh-CN", "en"),
    "日文 → 中文": ("ja", "zh-CN"),
    "韩文 → 中文": ("ko", "zh-CN"),
    "自定义目标语言": ("auto", ""),
}
MODES = {"fast": "快速翻译", "accurate": "准确翻译", "natural": "自然表达"}


def endpoint(value):
    try:
        url = urlsplit(value)
        host = url.hostname
        local = host in {"127.0.0.1", "::1", "localhost"}
        if (
            not host
            or url.username is not None
            or url.query
            or url.fragment
            or any(c.isspace() or c == "\\" for c in value)
            or (url.scheme != "https" and not (url.scheme == "http" and local))
        ):
            raise ValueError
        _ = url.port
    except ValueError:
        raise UserError("请使用 HTTPS 服务地址，勿在地址中填写密钥或查询参数。本机可使用 HTTP。") from None
    return value.rstrip("/")


@dataclass(frozen=True)
class Profile:
    endpoint: str
    model: str
    identifier: str
    region: str
    timeout: int

    @classmethod
    def default(cls, name):
        svc = SERVICES[name]
        return cls(svc.endpoint, next(iter(svc.models), ""), "", svc.region, 45 if name == "codex" else 30)

    def validate(self, name):
        svc = SERVICES[name]
        if any(
            not isinstance(v, str) or any(ord(c) < 32 for c in v)
            for v in (self.endpoint, self.model, self.identifier, self.region)
        ):
            raise UserError("配置包含无效字符，请检查地址、模型、区域和服务商 ID。")
        if svc.endpoint:
            endpoint(self.endpoint)
        if svc.models and not self.model.strip():
            raise UserError("请填写模型名称。")
        if type(self.timeout) is not int or not 3 <= self.timeout <= 180:
            raise UserError("超时时间应为 3 至 180 秒。")
        if svc.region and not self.region.strip():
            raise UserError("请填写服务区域。")
        if name in {"tencent", "volcengine"} and urlsplit(self.endpoint).path.strip("/"):
            raise UserError("签名服务需使用根地址。")
        if name == "mymemory" and self.endpoint != svc.endpoint:
            raise UserError("MyMemory 仅使用官方地址。")


def defaults():
    return {
        "primary": "mymemory",
        "backup": "",
        "direction": next(iter(DIRECTIONS)),
        "target": "fr",
        "mode": "fast",
        "profiles": {},
        "keys": {a: hotkey for a, (_, hotkey) in ACTIONS.items()},
        "upload": False,
        "monitors": [],
        "order": list(QUOTAS),
        "quick": list(ACTIONS),
        "quickOrder": list(ACTIONS),
        "refresh": 5,
        "minimaxRegion": "cn",
        "reuseDeepSeek": False,
        "theme": "system",
        "ocr": "auto",
        "debug": False,
        "monthly": False,
        "monthlyCursor": False,
    }


class Settings:
    def __init__(self, folder):
        self.folder = Path(folder)
        self.path = self.folder / "settings.json"
        self.lock = RLock()
        self.data = defaults()
        if self.path.exists():
            try:
                raw = json.loads(self.path.read_bytes())
                for k, v in self.data.items():
                    if k in raw and type(raw[k]) is type(v):
                        self.data[k] = raw[k]
                self.data["keys"] = {
                    key: self.data["keys"].get(key, v) for key, v in defaults()["keys"].items()
                }
                for key, choices in (
                    ("primary", SERVICES),
                    ("backup", ["", *SERVICES]),
                    ("mode", MODES),
                    ("direction", DIRECTIONS),
                    ("theme", ["system", "light", "dark"]),
                ):
                    if self.data[key] not in choices:
                        self.data[key] = defaults()[key]
                for visible, ordered, options in (
                    ("monitors", "order", QUOTAS),
                    ("quick", "quickOrder", ACTIONS),
                ):
                    self.data[ordered] = list(
                        dict.fromkeys([k for k in self.data[ordered] if k in options] + list(options))
                    )
                    self.data[visible] = [k for k in self.data[ordered] if k in self.data[visible]]
                for name in self.data["profiles"]:
                    self.profile(name).validate(name)
            except (KeyError, TypeError, AttributeError, ValueError, UserError):
                raise UserError(
                    "设置文件无法读取。已保留原文件，请检查 %LOCALAPPDATA%\\TTS\\settings.json。"
                ) from None

    def __getitem__(self, key):
        return self.data[key]

    def update(self, **changes):
        with self.lock:
            if changes.keys() - self.data.keys():
                raise ValueError("Unknown setting")
            state = {**self.data, **changes}
            atomic_json(self.path, state)
            self.data = state

    def profile(self, name):
        raw = self["profiles"].get(name)
        if raw is None:
            return Profile.default(name)
        return Profile(**{f.name: raw[f.name] for f in fields(Profile)})

    def save_profile(self, name, profile):
        profile.validate(name)
        self.update(profiles={**self["profiles"], name: asdict(profile)})

    def commit_profile(self, vault, name, profile, key, use_default=False):
        # Do not let a concurrent worker observe a new key with the previous endpoint.
        profile.validate(name)
        with self.lock, vault.lock:
            if self.changed_origin(name, profile) and not key.strip() and vault.has(name):
                raise UserError("服务地址已更改，请重新填写此地址使用的密钥。")
            changes = {"profiles": {**self["profiles"], name: asdict(profile)}}
            if use_default:
                changes["primary"] = name
                if name == self["backup"]:
                    changes["backup"] = ""
            with vault.replace(name, key):
                self.update(**changes)

    def changed_origin(self, name, profile):
        def origin(url):
            u = urlsplit(url)
            return u.scheme, u.netloc.lower()

        return origin(profile.endpoint) != origin(self.profile(name).endpoint)

    def languages(self):
        source, target = DIRECTIONS[self["direction"]]
        return source, target or self["target"]


class Vault:
    """DPAPI, bound to the signed-in Windows user. No plaintext fallback."""

    def __init__(self, folder, crypto=None):
        if crypto is None:
            import win32crypt as crypto
        self.crypto = crypto
        self.folder = Path(folder) / "Secrets"
        self.lock = RLock()

    def _file(self, name):
        if name not in {*SERVICES, *("quota-" + k for k in QUOTAS)}:
            raise ValueError("Unknown key")
        return self.folder / (name + ".dpapi")

    def has(self, name):
        return self._file(name).is_file()

    def read(self, name):
        with self.lock:
            if not self.has(name):
                return ""
            try:
                raw = self._file(name).read_bytes()
                return self.crypto.CryptUnprotectData(raw, None, None, None, 1)[1].decode()
            except Exception:
                raise UserError("无法解锁本机密钥。请使用保存密钥的 Windows 账号，或重新填写。") from None

    def save(self, name, value):
        from .storage import atomic_bytes

        if value.strip():
            if any(ord(c) < 32 for c in value.strip()):
                raise UserError("密钥含有换行或控制字符，请重新填写。")
            with self.lock:
                data = self.crypto.CryptProtectData(value.strip().encode(), "TTS", None, None, None, 1)
                atomic_bytes(self._file(name), data)

    @contextmanager
    def replace(self, name, value):
        from .storage import atomic_bytes

        with self.lock:
            if not value.strip():
                yield
                return
            path = self._file(name)
            previous = path.read_bytes() if path.exists() else None
            self.save(name, value)
            try:
                yield
            except Exception:
                if previous is None:
                    path.unlink(missing_ok=True)
                else:
                    atomic_bytes(path, previous)
                raise

    def delete(self, name, *, confirmed):
        if confirmed:
            with self.lock:
                self._file(name).unlink(missing_ok=True)
