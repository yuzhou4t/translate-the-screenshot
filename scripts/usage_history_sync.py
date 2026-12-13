"""Daily Mac collector. Files/commands come from the user's private local config."""
import argparse
import base64
import datetime as dt
import hashlib
import json
from pathlib import Path
import subprocess
import sys

from usage_history import atomic_json, cycle, export_cc, save_snapshot, snapshot_time


def run(config_path, force=False):
    config = json.loads(Path(config_path).read_text(encoding='utf-8'))
    folder = Path(config['directory'])
    folder.mkdir(parents=True, exist_ok=True)
    status_path = folder/'sync-status.state'
    try:
        state = json.loads(status_path.read_text())
    except (OSError, ValueError):
        state = {}
    now = dt.datetime.now(dt.timezone.utc)
    local_day = now.astimezone(dt.timezone(dt.timedelta(hours=8))).date().isoformat()
    statuses = state.get('sources', {})
    errors = []
    def save_source(name, action):
        target = cycle(now.astimezone(dt.timezone(dt.timedelta(hours=8)))) if name == 'Cursor' else local_day
        previous = statuses.get(name, {})
        if not force:
            if previous.get('cycle') == target and previous.get('status') == 'ok':
                return
            # A sleeping/offline peer or expired login is retried at most daily.
            if previous.get('attemptDate') == local_day:
                return
        try:
            data = action()
            stamp = snapshot_time(data)
            if stamp.astimezone(dt.timezone(dt.timedelta(hours=8))).date().isoformat() < target:
                raise ValueError('Source export is out of date')
            name_hash = hashlib.sha256(data['sourceID'].encode()).hexdigest()
            output = folder/(name_hash+'.json')
            save_snapshot(output, data)
            statuses[name] = dict(cycle=target, attemptDate=local_day,
                updatedAt=now.isoformat(timespec='seconds'), status='ok')
        except Exception:
            # Do not persist subprocess output: it might contain private page content.
            messages = {'Native':'本机原生用量更新失败，已有记录已保留。', 'Mac':'Mac 的 CC Switch 导入失败，已有数据已保留。',
                'Windows':'Windows 暂不可达或导出失败，已有数据已保留。',
                'Cursor':'Cursor 导出或账号核对失败，请检查 Ego Lite 登录和账号。已有数据已保留。'}
            statuses[name] = dict(cycle=previous.get('cycle'), attemptDate=local_day,
                updatedAt=previous.get('updatedAt'), status='error', message=messages[name])
            errors.append(name)
        atomic_json(status_path, dict(enabled=True, schedule='每天 09:10 · Cursor 每月 15 日', sources=statuses))

    def native():
        from native_usage import native_snapshot
        return native_snapshot(Path(config_path).with_name('native-cache.state'), config['deviceID'], database=config['database'])
    save_source('Native', native)
    def mac():
        from native_usage import enrich_history
        data = export_cc(config['database'], config['sql'], config['deviceID'], 'Mac', timing=False)
        return enrich_history(data, Path(config_path).with_name('native-cache.state'))
    save_source('Mac', mac)
    if remote := config.get('windows'):
        def windows():
            def quote(s): return "'"+s.replace("'", "''")+"'"
            script = "$ProgressPreference='SilentlyContinue';$ErrorActionPreference='Stop';[Console]::OutputEncoding=[Text.UTF8Encoding]::new();& "+quote(remote['python'])
            script += ' '+quote(remote['script'])+' --output '+quote(remote['output'])+' --device-id '+quote(remote['deviceID'])+' --label Windows'
            script += ';if($LASTEXITCODE -ne 0){exit 1};Get-Content -Raw -LiteralPath '+quote(remote['output'])
            encoded = base64.b64encode(script.encode('utf-16le')).decode()
            output = subprocess.run(['/usr/bin/ssh','-o','BatchMode=yes','-o','StrictHostKeyChecking=yes',
                '-o','ConnectTimeout=12',remote['target'],'powershell.exe','-NoProfile','-NonInteractive',
                '-EncodedCommand',encoded], capture_output=True, timeout=90, check=True).stdout.decode('utf-8-sig')
            # Exporter writes one summary line before the JSON document.
            result = json.loads(output.splitlines()[-1])
            if result['sourceID'] != 'cc-switch:' + remote['deviceID'] or remote['deviceID'] == config['deviceID']:
                raise ValueError('Unexpected or duplicate device identity')
            return result
        save_source('Windows', windows)
    if config.get('ego'):
        def cursor():
            from cursor_history import export_cursor
            return export_cursor(config, Path(config_path).parent)
        save_source('Cursor', cursor)
    print(json.dumps(dict(status='error' if errors else 'ok', failed=errors)))
    return 1 if errors else 0


if __name__ == '__main__':
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--config', required=True)
    p.add_argument('--force', action='store_true')
    a = p.parse_args()
    # A process lock prevents simultaneous manual and scheduled updates from overwriting each other.
    import fcntl
    lock_path = Path(a.config).with_suffix('.lock')
    with lock_path.open('w') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError:
            sys.exit(2)
        sys.exit(run(a.config, a.force))
