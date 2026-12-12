"""Explicit Codex profile registration and validated switching, with local rollback.

Only user-selected Codex CLI file logins are supported. Each saved Windows profile
is DPAPI-encrypted. No credential enters the settings JSON or CLI command line.
"""

from dataclasses import asdict, dataclass
import hashlib
import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import threading

from usage_history import atomic_json

from . import cli
from .config import UserError
from .storage import atomic_bytes, exclusive

SESSION_LOCK = threading.RLock()


@dataclass(frozen=True)
class Identity:
    account: str
    email: str

    @property
    def key(self):
        if not (self.account or self.email):
            raise UserError("Codex 未返回可核对的账号。")
        return hashlib.sha256((self.account + "\n" + self.email.lower()).encode()).hexdigest()

    @property
    def label(self):
        return self.email or "Codex · " + self.account[-6:]


def validate(home):
    with cli.codex_session(home=home) as session:
        session.init_codex()
        account = session.call("account/read", {"refreshToken": False}).get("account")
        if not isinstance(account, dict):
            raise UserError("请先在 Codex CLI 中登录 ChatGPT 账号。")
        ident = Identity(
            account.get("accountId")
            or account.get("accountID")
            or account.get("chatgptAccountId")
            or account.get("id")
            or "",
            account.get("email") or "",
        )
        _ = ident.key
        session.call("account/rateLimits/read")
        return ident


def read_login(home):
    file = home / "auth.json"
    if home.is_symlink() or file.is_symlink():
        raise UserError("不支持链接形式的登录目录或文件。")
    try:
        for entry in (home, file):
            info = entry.stat(follow_symlinks=False)
            if getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT:
                raise UserError("不支持重解析点形式的登录路径。")
        if not stat.S_ISREG(info.st_mode) or info.st_size > 4 * 1024**2 or info.st_nlink > 1:
            raise UserError("无法安全使用该登录文件。")
        data = file.read_bytes()
        if not isinstance(json.loads(data), dict):
            raise ValueError
        return data
    except (OSError, ValueError):
        raise UserError("需要 Codex CLI 的文件登录。请先完成登录或检查凭据存储设置。") from None


class Accounts:
    def __init__(self, folder, crypto, home=None, verify=validate):
        self.folder = folder / "CodexProfiles"
        self.home = home or Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex")
        self.crypto = crypto
        self.verify = verify
        self.registry = self.folder / "profiles.json"

    def list(self):
        if not self.registry.exists():
            return {}
        raw = json.loads(self.registry.read_bytes())
        result = {}
        for row in raw:
            identity = Identity(**row)
            result[identity.key] = identity
        return result

    def _save(self, identity, data):
        entries = self.list()
        encrypted = self.crypto.CryptProtectData(data, "TTS Codex profile", None, None, None, 1)
        atomic_bytes(self.folder / (identity.key + ".dpapi"), encrypted)
        entries[identity.key] = identity
        atomic_json(self.registry, [asdict(i) for i in entries.values()])

    def current(self):
        with SESSION_LOCK:
            return self.verify(self.home)

    def remember(self):
        with SESSION_LOCK, exclusive(self.folder / "switch.lock"):
            identity = self.verify(self.home)
            self._save(identity, read_login(self.home))
            return identity

    def register(self, expected_key=None):
        """The official CLI owns the interactive browser login in an isolated profile."""
        with SESSION_LOCK, exclusive(self.folder / "switch.lock"):
            with tempfile.TemporaryDirectory(dir=self.folder) as name:
                home = Path(name)
                env = dict(os.environ, CODEX_HOME=str(home))
                status = subprocess.run(
                    [cli.executable("codex"), "-c", "cli_auth_credentials_store='file'", "login"],
                    cwd=home,
                    env=env,
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=600,
                    creationflags=cli.HIDDEN,
                )
                if status.returncode:
                    raise UserError("浏览器登录未完成。当前账号未变更。")
                identity = self.verify(home)
                if expected_key is not None and (
                    identity.key != expected_key or expected_key not in self.list()
                ):
                    raise UserError("浏览器登录与所选账号不一致，未保存此次登录。")
                # A new browser login must not silently switch an active CLI.
                # Keep its exact encrypted backup until the next validated switch,
                # even when the old session can no longer be checked online.
                if identity.key in self.list() and (self.home / "auth.json").is_file():
                    try:
                        encrypted = (self.folder / (identity.key + ".dpapi")).read_bytes()
                        previous = self.crypto.CryptUnprotectData(encrypted, None, None, None, 1)[1]
                    except Exception:
                        previous = None  # Permit recovery of a missing or damaged profile.
                    if previous is not None and previous == read_login(self.home):
                        atomic_bytes(self.folder / (identity.key + ".previous.dpapi"), encrypted)
                self._save(identity, read_login(home))
                return identity

    def remove(self, key):
        with SESSION_LOCK, exclusive(self.folder / "switch.lock"):
            entries = self.list()
            if key in entries:
                del entries[key]
                atomic_json(self.registry, [asdict(i) for i in entries.values()])
                (self.folder / (key + ".dpapi")).unlink(missing_ok=True)
                (self.folder / (key + ".previous.dpapi")).unlink(missing_ok=True)

    def _known_file(self, data):
        # An expired login may no longer be readable via the online account API.
        # Leaving it is safe only if the exact original is already backed up.
        for key in self.list():
            for suffix in (".dpapi", ".previous.dpapi"):
                try:
                    encrypted = (self.folder / (key + suffix)).read_bytes()
                    saved = self.crypto.CryptUnprotectData(encrypted, None, None, None, 1)[1]
                except Exception:
                    continue
                if saved == data:
                    return True
        return False

    def switch(self, key):
        with SESSION_LOCK, exclusive(self.folder / "switch.lock"):
            expected = self.list().get(key)
            if expected is None:
                raise UserError("找不到已登记账号，请重新登录。")
            current_file = self.home / "auth.json"
            original = None
            if current_file.exists() or current_file.is_symlink():
                original = read_login(self.home)
                try:
                    current = self.verify(self.home)
                except UserError:
                    if not self._known_file(original):
                        raise UserError(
                            "无法核对当前登录，且没有匹配的备份。请先在 Codex 中重新登录。"
                        ) from None
                else:
                    if read_login(self.home) != original:
                        raise UserError("登录文件刚刚发生变化，已取消切换。")
                    self._save(current, original)
                    if current.key == expected.key:
                        return current
            elif (
                self.home.is_symlink()
                or not self.home.is_dir()
                or getattr(self.home.stat(), "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT
            ):
                raise UserError("请先在本机完成 Codex CLI 登录。")
            with tempfile.TemporaryDirectory(dir=self.folder) as directory:
                candidate = Path(directory)
                encrypted = (self.folder / (key + ".dpapi")).read_bytes()
                data = self.crypto.CryptUnprotectData(encrypted, None, None, None, 1)[1]
                atomic_bytes(candidate / "auth.json", data)
                try:
                    verified = self.verify(candidate)
                except UserError:
                    raise UserError(
                        "目标账号无法在线验证。请检查网络，或选中该账号后点击“重新登录”。"
                    ) from None
                if verified.key != expected.key:
                    raise UserError("校验结果与目标账号不一致，未切换。请重新添加该账号。")
                data = read_login(candidate)
                self._save(expected, data)
            # Never overwrite a concurrent login in the original CLI.
            if (original is not None and read_login(self.home) != original) or (
                original is None and (current_file.exists() or current_file.is_symlink())
            ):
                raise UserError("登录文件刚刚发生变化，已取消切换。")
            atomic_bytes(current_file, data)
            try:
                if self.verify(self.home).key != expected.key:
                    raise UserError("切换后的在线账号不匹配。")
            except Exception:
                if read_login(self.home) != data:
                    raise UserError(
                        "验证期间登录文件再次变化，请在 Codex 中检查当前账号。未覆盖新登录。"
                    ) from None
                if original is None:
                    current_file.unlink()
                else:
                    atomic_bytes(current_file, original)
                raise UserError("目标账号验证失败，已恢复原登录。请重新登记目标账号。") from None
            for account_key in self.list():
                try:
                    (self.folder / (account_key + ".previous.dpapi")).unlink(missing_ok=True)
                except OSError:
                    pass  # A locked backup cannot invalidate a successful switch.
            return expected
