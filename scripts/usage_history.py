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
import re
import sqlite3
import tempfile
from contextlib import closing, nullcontext


MAX_SNAPSHOT_BYTES = 32 * 1024 * 1024
MAX_RECORDS = 150_000
MAX_COUNTER = 10**15
REQUIRED_COUNTERS = ('requests', 'inputTokens', 'outputTokens', 'cacheReadTokens',
                     'cacheWriteTokens', 'totalTokens', 'missingTokenRows')
TIMING_COUNTERS = ('speedOutputTokens', 'speedGenerationMs', 'speedSamples',
                   'estimatedSpeedOutputTokens', 'estimatedSpeedDurationMs', 'estimatedSpeedSamples')


def snapshot_time(value):
    text = value.get('capturedAt', '')
    if not re.fullmatch(r'[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(?:Z|[+-][0-9]{2}:[0-9]{2})', text):
        raise ValueError('Invalid capture time')
    return dt.datetime.fromisoformat(text.replace('Z', '+00:00'))


def validate_snapshot(value):
    """Keep scheduled imports within the same format and bounds as the macOS reader."""
    prefixes = {'account': 'cursor-account:', 'device': 'cc-switch:', 'native': 'native:'}
    source = value['sourceID']
    scope = value['scope']
    records = value['records']
    if (type(value['version']) is not int or value['version'] != 1 or scope not in prefixes
            or not source.startswith(prefixes[scope]) or not len(prefixes[scope]) < len(source) <= 200
            or not isinstance(value['label'], str) or not 0 < len(value['label']) <= 120
            or not isinstance(records, list) or len(records) > MAX_RECORDS):
        raise ValueError('Unsupported usage snapshot')
    warning = value.get('timingWarning')
    if warning is not None and (not isinstance(warning, str) or len(warning) > 300):
        raise ValueError('Invalid timing warning')
    snapshot_time(value)
    keys = set()
    totals = dict.fromkeys(REQUIRED_COUNTERS + TIMING_COUNTERS, 0)
    for row in records:
        day, tool, model = row['day'], row['tool'], row['model']
        key = day, tool, model, row.get('projectID')
        if 'projectParts' in row:
            parts = row['projectParts']
            if (scope != 'device' or not isinstance(parts, list) or not 1 <= len(parts) <= 10000
                    or row['missingTokenRows'] != 0):
                raise ValueError('Invalid project split')
            ids = set()
            remaining = [row[k] for k in REQUIRED_COUNTERS[:5]]
            if sum(remaining[1:]) != row['totalTokens']:
                raise ValueError('Invalid project total')
            for part in parts:
                pid, name, counts = part.get('projectID'), part.get('project'), part['counts']
                if (pid in ids or len(counts) != 5 or any(type(n) is not int or n < 0 for n in counts)
                        or not ((pid is None and name is None) or (isinstance(name,str) and 0 < len(name) <= 120
                                and re.fullmatch('[0-9a-f]{24}', pid or '')))):
                    raise ValueError('Invalid project breakdown')
                ids.add(pid)
                remaining = [a-b for a,b in zip(remaining,counts)]
            if any(remaining):
                raise ValueError('Unbalanced project breakdown')
        if 'localSessions' in row and (scope != 'native' or tool != 'cursor'
                or type(row['localSessions']) is not int or not 0 < row['localSessions'] <= 1000000
                or row['requests'] or row['totalTokens']):
            raise ValueError('Invalid activity')
        if row.get('projectID') is not None or row.get('project') is not None:
            if (scope != 'native' or not isinstance(row.get('project'), str)
                    or not 0 < len(row['project']) <= 120
                    or not re.fullmatch('[0-9a-f]{24}', row.get('projectID') or '')):
                raise ValueError('Invalid project')
        if (dt.date.fromisoformat(day).isoformat() != day or key in keys
                or not isinstance(tool, str) or len(tool) > 100
                or not isinstance(model, str) or len(model) > 300):
            raise ValueError('Invalid or duplicate history bucket')
        keys.add(key)
        for field in totals:
            count = row.get(field)
            if count is None and field in TIMING_COUNTERS:
                continue
            if type(count) is not int or count < 0 or totals[field] + count > MAX_COUNTER:
                raise ValueError('Invalid history counter')
            totals[field] += count
        cost, missing = row.get('costUSD'), row.get('missingCostRows')
        if (row['missingTokenRows'] > row['requests']
                or (missing is not None and (type(missing) is not int or not 0 <= missing <= row['requests']))
                or (cost is not None and (type(cost) not in (int, float) or not 0 <= cost <= 10**12))):
            raise ValueError('Invalid cost or coverage')
        if type(row.get('reasoningTokens',0)) is not int or not 0 <= row.get('reasoningTokens',0) <= row['outputTokens']:
            raise ValueError('Invalid reasoning counter')
        timing_source = row.get('speedTimingSource')
        if timing_source is not None and ((timing_source,tool) not in {('antigravity-native','agy'),('codex-native','codex')}):
            raise ValueError('Invalid timing source')
        for clock in (TIMING_COUNTERS[:3], TIMING_COUNTERS[3:]):
            output, duration, samples = (row.get(k) or 0 for k in clock)
            if (samples > row['requests'] or output > row['outputTokens']
                    or bool(samples) != bool(output) or bool(samples) != bool(duration)):
                raise ValueError('Incomplete timing information')


def save_snapshot(path, value):
    """Validate the final merged snapshot before replacing the previous file."""
    path = Path(path)
    validate_snapshot(value)
    if path.exists():
        if path.stat().st_size > MAX_SNAPSHOT_BYTES:
            raise ValueError('Existing snapshot is too large')
        old = json.loads(path.read_text(encoding='utf-8'))
        validate_snapshot(old)
        if snapshot_time(old) > snapshot_time(value):
            raise ValueError('Older snapshot cannot replace newer data')
        value = merge_snapshot(old, value)
        validate_snapshot(value)
    atomic_json(path, value, byte_limit=MAX_SNAPSHOT_BYTES)
    return value


def atomic_json(path, value, byte_limit=None):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temp = tempfile.mkstemp(dir=path.parent, prefix='.usage-', suffix='.tmp')
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as f:
            json.dump(value, f, ensure_ascii=False, allow_nan=False, separators=(',', ':'))
            if byte_limit is not None and f.tell() > byte_limit:
                raise ValueError('Usage snapshot exceeds size limit')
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
    if new.get('timingWarning') or new.get('scope') == 'device':
        previous = {(r['day'],r['tool'],r['model'],r.get('projectID')):r for r in old['records']}
        for r in new['records']:
            prior = previous.get((r['day'],r['tool'],r['model'],r.get('projectID')),{})
            if ('projectParts' in prior and 'projectParts' not in r
                    and all(prior[k] == r[k] for k in REQUIRED_COUNTERS)):
                r['projectParts'] = prior['projectParts']
            if (prior.get('speedTimingSource') == 'codex-native' and not r.get('speedSamples')
                    and all(prior[k] == r[k] for k in REQUIRED_COUNTERS)):
                for field in ('speedTimingSource','speedSamples','speedGenerationMs','speedOutputTokens'):
                    r[field] = prior[field]
            if prior.get('speedTimingSource') != 'antigravity-native' or r.get('speedTimingSource') is not None:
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


def export_cc(db_path, sql_path, device_id, label, *, timing=True):
    # A single read transaction sees either the pre-rollup or post-rollup state, never both.
    with closing(sqlite3.connect(Path(db_path).resolve().as_uri()+'?mode=ro', uri=True, timeout=8)) as c:
        c.row_factory = sqlite3.Row
        c.execute('PRAGMA query_only=ON')
        c.execute('BEGIN')
        rows = []
        for row in c.execute(Path(sql_path).read_text(encoding='utf-8')):
            if len(rows) >= MAX_RECORDS:
                raise ValueError('Too many history buckets')
            rows.append(dict(row))
        result = snapshot('cc-switch:'+device_id, label, 'device', rows)
        if timing and any(r['tool']=='agy' for r in rows):
            try:
                from antigravity_speed import enrich
                known={r[0] for r in c.execute("SELECT request_id FROM session_usage_dedup WHERE data_source='agy_session'")}
                enrich(result,known)
            except Exception:
                result['timingWarning']='Antigravity 原生计时暂不可用；用量仍更新，已有原生速度样本会保留。'
    return result


def cursor_csv(path, account_id):
    buckets = {}
    # The segmented dashboard export is combined in memory.
    source = nullcontext(path) if hasattr(path, 'read') else Path(path).open(encoding='utf-8-sig', newline='')
    with source as f:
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
    data = save_snapshot(args.output, data)
    print(json.dumps(dict(source=data['sourceID'], buckets=len(data['records']),
        tokens=sum(r['totalTokens'] for r in data['records']),
        missing=sum(r['missingTokenRows'] for r in data['records']))))


if __name__ == '__main__':
    main()
