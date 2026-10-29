"""Monthly Mac collector. Files/commands come from the user's private local config."""
import argparse
import base64
import datetime as dt
import hashlib
import json
from pathlib import Path
import subprocess
import sys

from usage_history import atomic_json, cursor_csv, cycle, export_cc, merge_snapshot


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
        previous = statuses.get(name, {})
        if not force:
            if previous.get('cycle') == cycle():
                return
            # A sleeping/offline peer or expired login is retried at most daily.
            if previous.get('attemptDate') == local_day:
                return
        try:
            data = action()
            if not data or data.get('version') != 1 or not isinstance(data.get('records'), list):
                raise ValueError('Unsupported usage snapshot')
            stamp = dt.datetime.fromisoformat(data['capturedAt'].replace('Z','+00:00'))
            if stamp.astimezone(dt.timezone(dt.timedelta(hours=8))).date().isoformat() < cycle():
                raise ValueError('Source export is out of date')
            name_hash = hashlib.sha256(data['sourceID'].encode()).hexdigest()
            output = folder/(name_hash+'.json')
            if output.exists():
                data = merge_snapshot(json.loads(output.read_text(encoding='utf-8')), data)
            atomic_json(output, data)
            statuses[name] = dict(cycle=cycle(), attemptDate=local_day,
                updatedAt=now.isoformat(timespec='seconds'), status='ok')
        except Exception:
            # Do not persist subprocess output: it might contain private page content.
            messages = {'Mac':'Mac 的 CC Switch 导入失败，已有数据已保留。',
                'Windows':'Windows 暂不可达或导出失败，已有数据已保留。',
                'Cursor':'Cursor 自动导入失败，请确认 ego 浏览器中账号仍已登录。已有数据已保留。'}
            statuses[name] = dict(cycle=previous.get('cycle'), attemptDate=local_day,
                updatedAt=previous.get('updatedAt'), status='error', message=messages[name])
            errors.append(name)
        atomic_json(status_path, dict(enabled=True, schedule='每月 15 日 09:10（上海时间）', sources=statuses))

    save_source('Mac', lambda: export_cc(config['database'], config['sql'], config['deviceID'], 'Mac'))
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
            return json.loads(output.splitlines()[-1])
        save_source('Windows', windows)
    if config.get('ego'):
        def cursor():
            sync_dir = Path(config_path).parent
            entry = "await import("+json.dumps((sync_dir/'usage_history_cursor.mjs').as_uri())+")"
            subprocess.run([config['ego'],'nodejs','-e',entry],capture_output=True,timeout=100,check=True)
            meta = json.loads((sync_dir/'cursor-meta.state').read_text())
            data = cursor_csv(sync_dir/'cursor-latest.csv', meta['accountHash'])
            data['sourceID'] = 'cursor-account:'+meta['accountHash']
            # Keep a single bounded CSV, replaced on the next successful export.
            return data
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
            sys.exit(0)
        sys.exit(run(a.config, a.force))
