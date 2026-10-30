"""Read-only CC Switch export and Cursor CSV conversion. Python standard library only."""
import argparse
import csv
import datetime as dt
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import sqlite3
import tempfile
from contextlib import closing


def atomic_json(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temp = tempfile.mkstemp(dir=path.parent, prefix='.usage-', suffix='.tmp')
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as f:
            json.dump(value, f, ensure_ascii=False, separators=(',', ':'))
        os.replace(temp, path)
    finally:
        if os.path.exists(temp):
            os.unlink(temp)


def merge_snapshot(old, new):
    """Replace a covered day range, preserving older history no longer retained upstream."""
    if old.get('sourceID') != new['sourceID'] or old.get('scope') != new['scope']:
        raise ValueError('Source identity mismatch')
    if not new['records']:
        return dict(new, records=old['records'])
    days = [r['day'] for r in new['records']]
    first, last = min(days), max(days)
    kept = [r for r in old['records'] if r['day'] < first or r['day'] > last]
    if new.get('timingWarning'):
        previous = {(r['day'],r['tool'],r['model']):r for r in old['records']}
        for r in new['records']:
            prior = previous.get((r['day'],r['tool'],r['model']),{})
            if prior.get('speedTimingSource') != 'antigravity-native':
                continue
            if max(prior.get('speedSamples') or 0,prior.get('estimatedSpeedSamples') or 0)>r['requests']:
                continue
            if max(prior.get('speedOutputTokens') or 0,prior.get('estimatedSpeedOutputTokens') or 0)>r['outputTokens']:
                continue
            for field in ['speedOutputTokens','speedGenerationMs','speedSamples','estimatedSpeedOutputTokens',
                          'estimatedSpeedDurationMs','estimatedSpeedSamples','speedTimingSource']:
                r[field]=prior.get(field)
    return dict(new, records=kept+new['records'])


def snapshot(source_id, label, scope, rows):
    return dict(version=1, sourceID=source_id, label=label, scope=scope,
                capturedAt=dt.datetime.now(dt.timezone.utc).isoformat(timespec='seconds'), records=rows)


def cycle(now=None):
    now = now or dt.datetime.now(dt.timezone(dt.timedelta(hours=8)))
    day = now.date().replace(day=15)
    if now.day < 15:
        day = (day.replace(day=1)-dt.timedelta(days=1)).replace(day=15)
    return day.isoformat()


def is_due(path, now=None):
    try:
        data = json.loads(Path(path).read_text(encoding='utf-8'))
        captured = dt.datetime.fromisoformat(data['capturedAt'].replace('Z','+00:00'))
        return captured.astimezone(dt.timezone(dt.timedelta(hours=8))).date().isoformat() < cycle(now)
    except (OSError, ValueError, KeyError, TypeError):
        return True


def export_cc(db_path, sql_path, device_id, label):
    # A single read transaction sees either the pre-rollup or post-rollup state, never both.
    with closing(sqlite3.connect(Path(db_path).resolve().as_uri()+'?mode=ro', uri=True, timeout=8)) as c:
        c.row_factory = sqlite3.Row
        c.execute('PRAGMA query_only=ON')
        c.execute('BEGIN')
        rows = [dict(r) for r in c.execute(Path(sql_path).read_text(encoding='utf-8'))]
        result = snapshot('cc-switch:'+device_id, label, 'device', rows)
        if any(r['tool']=='agy' for r in rows):
            try:
                from antigravity_speed import enrich
                known={r[0] for r in c.execute("SELECT request_id FROM session_usage_dedup WHERE data_source='agy_session'")}
                enrich(result,known)
            except Exception:
                result['timingWarning']='Antigravity 原生计时暂不可用；用量仍更新，已有原生速度样本会保留。'
    return result


def cursor_csv(path, account_id):
    buckets = {}
    with Path(path).open(encoding='utf-8-sig', newline='') as f:
        reader = csv.DictReader(f)
        required = {'Date', 'Model', 'Input (w/ Cache Write)', 'Input (w/o Cache Write)',
                    'Cache Read', 'Output Tokens', 'Total Tokens'}
        if not required.issubset(reader.fieldnames or []):
            raise ValueError('Cursor CSV columns changed; previous snapshot was kept')
        for row in reader:
            # Cursor timestamps are UTC; all import dates use the user's Asia/Shanghai day.
            stamp = dt.datetime.fromisoformat(row['Date'].replace('Z', '+00:00'))
            if stamp.tzinfo is None:
                raise ValueError('Cursor timestamp has no timezone')
            day = stamp.astimezone(dt.timezone(dt.timedelta(hours=8))).date().isoformat()
            model = row['Model']
            tool = 'grokBot' if model.startswith('grok-bot-') else 'cursor'
            key = day, tool, model
            b = buckets.setdefault(key, dict(day=day, tool=tool, model=model, requests=0,
                inputTokens=0, outputTokens=0, cacheReadTokens=0, cacheWriteTokens=0,
                totalTokens=0, missingTokenRows=0, costUSD=None, missingCostRows=0))
            b['requests'] += 1
            cost_text = row.get('Cost', '').strip()
            try:
                cost = 0.0 if cost_text.lower() == 'free' else float(cost_text.replace('$','').replace(',',''))
                if not math.isfinite(cost) or cost < 0:
                    raise ValueError('Invalid cost')
                b['costUSD'] = (b['costUSD'] or 0)+cost
            except ValueError:
                # Included means covered by a subscription, not a reported dollar price.
                b['missingCostRows'] += 1
            def number(name):
                value = row[name].strip().replace(',', '')
                if not value:
                    return None
                result = int(value)
                if result < 0:
                    raise ValueError('Negative token count')
                return result
            total = number('Total Tokens')
            if total is None:
                b['missingTokenRows'] += 1
                continue
            # Official total is authoritative; do not add the overlapping input columns.
            fresh = number('Input (w/o Cache Write)') or 0
            inclusive = number('Input (w/ Cache Write)') or 0
            b['inputTokens'] += fresh
            b['cacheWriteTokens'] += max(0, inclusive-fresh)
            b['outputTokens'] += number('Output Tokens') or 0
            b['cacheReadTokens'] += number('Cache Read') or 0
            b['totalTokens'] += total
    digest = hashlib.sha256(account_id.strip().lower().encode()).hexdigest()[:24]
    return snapshot('cursor-account:'+digest, 'Cursor / Grok Bot 账号', 'account', list(buckets.values()))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--db', type=Path, default=Path.home()/'.cc-switch/cc-switch.db')
    parser.add_argument('--sql', type=Path, default=Path(__file__).with_name('cc-switch-usage.sql'))
    parser.add_argument('--device-id', default=platform.node())
    parser.add_argument('--label', default='Windows' if os.name=='nt' else 'Mac')
    parser.add_argument('--cursor-csv', type=Path)
    parser.add_argument('--account-id')
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--due', action='store_true', help='Skip if already exported in the current 15th-to-15th cycle')
    args = parser.parse_args()
    if args.due and not is_due(args.output):
        print('Usage export is already current')
        return
    if args.cursor_csv:
        if not args.account_id:
            parser.error('--account-id is required with --cursor-csv')
        data = cursor_csv(args.cursor_csv, args.account_id)
    else:
        data = export_cc(args.db, args.sql, args.device_id, args.label)
    if args.output.exists():
        data = merge_snapshot(json.loads(args.output.read_text(encoding='utf-8')), data)
    atomic_json(args.output, data)
    print(json.dumps(dict(source=data['sourceID'], buckets=len(data['records']),
        tokens=sum(r['totalTokens'] for r in data['records']),
        missing=sum(r['missingTokenRows'] for r in data['records']))))


if __name__ == '__main__':
    main()
