"""Short-lived, isolated CLI sessions. Only fixed switches go on the command line."""

import json
import os
from pathlib import Path
from queue import Queue, Empty
import subprocess
import tempfile
from threading import Thread
import time

from .config import UserError
from .translation import Cancellation

HIDDEN = getattr(subprocess, "CREATE_NO_WINDOW", 0)
CODEX = ["-a", "never", "-s", "read-only", "-c", "features.context_management=false"]
TRANSLATION = [
    "-c",
    "web_search='disabled'",
    "-c",
    "skills.include_instructions=false",
    "-c",
    "mcp_servers={}",
]
for feature in (
    "shell_tool",
    "unified_exec",
    "apps",
    "browser_use",
    "computer_use",
    "multi_agent",
    "plugins",
    "hooks",
    "goals",
    "workspace_dependencies",
):
    TRANSLATION.extend(["-c", f"features.{feature}=false"])


def executable(name):
    # Do not search the directory a download was opened from.
    if name == "codex" and os.name == "nt":
        here = Path(os.environ.get("LOCALAPPDATA", ""))
        for candidate in (Path(os.environ.get("CODEX_CLI_PATH", "")), here / "OpenAI/Codex/bin/codex.exe"):
            if candidate.is_absolute() and candidate.name.lower() == "codex.exe" and candidate.is_file():
                return str(candidate)
    paths = os.pathsep.join(p for p in os.get_exec_path() if os.path.isabs(p))
    for suffix in [".exe", ".cmd"] if os.name == "nt" else [""]:
        for path in paths.split(os.pathsep):
            candidate = Path(path) / (name + suffix)
            if path and candidate.is_file() and os.access(candidate, os.X_OK):
                return str(candidate)
    raise UserError(f"未找到 {name} CLI。请安装并登录，然后重新打开 TTS。")


def detected(vault):
    """Check only known executables and TTS's own saved-key flags. Do not query accounts."""
    found = set()
    for name in ("codex", "agy", "grok"):
        try:
            executable(name)
            found.add(name)
        except UserError:
            pass
    for name in ("cursor", "grokBot", "minimax", "deepseek"):
        if vault.has("quota-" + name):
            found.add(name)
    if os.name == "nt":
        for variable in ("LOCALAPPDATA", "ProgramFiles"):
            base = Path(os.environ.get(variable, ""))
            if base.is_absolute() and any(
                (base / rel).is_file() for rel in ("Programs/cursor/Cursor.exe", "Cursor/Cursor.exe")
            ):
                found.add("cursor")
    return found


def open_codex():
    # Launch the registered Store app without guessing a versioned WindowsApps
    # directory, terminating another process or invoking the CLI's installer.
    if os.name != "nt":
        raise UserError("请手动打开 Codex。")
    shell = Path(os.environ["SystemRoot"]) / "System32/WindowsPowerShell/v1.0/powershell.exe"
    script = (
        "$app = Get-StartApps | Where-Object { $_.AppID -match '^OpenAI[.]Codex_[A-Za-z0-9]+![A-Za-z0-9._-]+$' } "
        "| Select-Object -First 1; if (!$app) { exit 1 }; "
        "Start-Process -FilePath ($env:WINDIR + '\\explorer.exe') -ArgumentList ('shell:AppsFolder\\' + $app.AppID)"
    )
    try:
        subprocess.run(
            [str(shell), "-NoLogo", "-NoProfile", "-NonInteractive", "-Command", script],
            timeout=12,
            creationflags=HIDDEN,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=True,
        )
    except (OSError, subprocess.SubprocessError):
        raise UserError("无法从开始菜单打开 Codex，请手动打开。") from None


class RPC:
    def __init__(self, args, timeout, token=None, home=None):
        self.args = args
        self.timeout = timeout
        self.token = token or Cancellation()
        self.home = home

    def __enter__(self):
        self.token.check()
        self.deadline = time.monotonic() + self.timeout
        self.temp = tempfile.TemporaryDirectory(prefix="TTS-CLI-")
        env = os.environ.copy()
        if self.home:
            env["CODEX_HOME"] = str(self.home)
        self.messages = Queue()
        self.counter = 0
        try:
            self.proc = subprocess.Popen(
                self.args,
                cwd=self.temp.name,
                env=env,
                creationflags=HIDDEN,
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
            )
        except BaseException:
            self.temp.cleanup()
            raise
        self.reader = Thread(target=self._read, daemon=True)
        self.reader.start()
        return self

    def _read(self):
        try:
            while raw := self.proc.stdout.readline(2_097_153):
                if len(raw) > 2_097_152 or self.messages.qsize() > 4096:
                    break
                try:
                    msg = json.loads(raw)
                    if isinstance(msg, dict):
                        self.messages.put(msg)
                except ValueError:
                    continue
        except OSError:
            pass
        finally:
            self.messages.put(None)

    def next(self):
        while True:
            self.token.check()
            if time.monotonic() >= self.deadline:
                raise UserError("CLI 请求超时。请检查登录状态和网络。")
            try:
                message = self.messages.get(timeout=0.15)
            except Empty:
                continue
            if message is None:
                raise UserError("CLI 已停止响应，请检查版本和登录状态。")
            if "method" in message and "id" in message:
                # Never grant a tool, file or shell request from a translation.
                self._send({"id": message["id"], "error": {"code": -32601, "message": "Unsupported"}})
                continue
            return message

    def _send(self, message):
        self.token.check()
        self.proc.stdin.write(json.dumps({"jsonrpc": "2.0", **message}, ensure_ascii=False).encode() + b"\n")
        self.proc.stdin.flush()

    def call(self, method, params=None):
        self.counter += 1
        self._send({"id": self.counter, "method": method, "params": params or {}})
        while True:
            m = self.next()
            if m.get("id") == self.counter:
                if "error" in m or "result" not in m:
                    raise UserError("CLI 未完成请求。请检查账号、模型和 CLI 版本。")
                return m["result"]

    def init_codex(self):
        self.call("initialize", {"clientInfo": {"name": "tts", "version": "0.3.0"}})
        self._send({"method": "initialized"})

    def __exit__(self, *_):
        try:
            self.proc.stdin.close()
        except OSError:
            pass
        try:
            self.proc.wait(timeout=1)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait(timeout=3)
        self.reader.join(timeout=1)
        if not self.reader.is_alive():
            self.proc.stdout.close()
        self.temp.cleanup()


def codex_session(timeout=20, token=None, home=None, translation=False):
    flags = TRANSLATION if translation else []
    return RPC([executable("codex"), *CODEX, *flags, "app-server"], timeout, token, home)


def codex_translate(system, text, model, timeout, token):
    from .accounts import SESSION_LOCK

    with SESSION_LOCK, codex_session(timeout, token, translation=True) as cli:
        cli.init_codex()
        start = cli.call(
            "thread/start",
            {
                "model": model,
                "cwd": cli.temp.name,
                "approvalPolicy": "never",
                "sandbox": "read-only",
                "ephemeral": True,
                "baseInstructions": system,
                "developerInstructions": "Only transform the input as requested. Never call tools.",
            },
        )
        thread = start["thread"]["id"]
        turn = cli.call(
            "turn/start",
            {
                "threadId": thread,
                "input": [{"type": "text", "text": text}],
                "model": model,
                "effort": "low",
                "sandboxPolicy": {"type": "readOnly"},
                "outputSchema": {
                    "type": "object",
                    "properties": {"output": {"type": "string"}},
                    "required": ["output"],
                    "additionalProperties": False,
                },
            },
        )["turn"]["id"]
        output = None
        while True:
            event = cli.next()
            p = event.get("params", {})
            if p.get("threadId") != thread:
                continue
            if event.get("method") == "item/completed" and p.get("turnId") == turn:
                item = p["item"]
                if item.get("type") == "agentMessage":
                    output = item.get("text")
            if event.get("method") == "turn/completed" and p["turn"]["id"] == turn:
                if p["turn"].get("status") != "completed" or not output:
                    raise UserError("Codex 翻译未完成。")
                return json.loads(output)["output"]


def grok_usage(token):
    with RPC([executable("grok"), "agent", "stdio"], 20, token) as cli:
        cli.call(
            "initialize",
            {
                "protocolVersion": "1",
                "clientCapabilities": {
                    "fs": {"readTextFile": False, "writeTextFile": False},
                    "terminal": False,
                },
            },
        )
        return cli.call("x.ai/billing")


def agy_usage():
    env = dict(os.environ, AGY_CLI_DISABLE_AUTO_UPDATE="true", BROWSER=os.devnull)
    with tempfile.TemporaryDirectory(prefix="TTS-agy-") as directory:

        def run(*args, timeout=20):
            return subprocess.run(
                [executable("agy"), *args],
                cwd=directory,
                env=env,
                timeout=timeout,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                creationflags=HIDDEN,
                check=True,
            ).stdout

        version = tuple(map(int, run("--version", timeout=5).decode().strip().split(".")))
        if version < (1, 1, 11):
            raise UserError("请更新 Antigravity CLI 后刷新。")
        return json.loads(
            run(
                "--log-file",
                os.devnull,
                "--print-timeout",
                "15s",
                "--settings",
                '{"disableSlashCommands":false}',
                "--output-format",
                "json",
                "--print",
                "/usage",
            )
        )
