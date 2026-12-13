"""Bounded, private dashboard exports, with an overlap check for legacy identities."""
import csv
import datetime as dt
import io
import json
from pathlib import Path
import re
import subprocess
import tempfile

from usage_history import cursor_csv, validate_snapshot

ZONE = dt.timezone(dt.timedelta(hours=8))


def read_parts(folder, old=None):
    meta = json.loads((folder/'meta').read_bytes())
    account = meta['accountHash']
    if not re.fullmatch('[0-9a-f]{24}', account) or not 1 <= meta['parts'] <= 512:
        raise ValueError('Invalid export metadata')
    stream = io.StringIO()
    writer = csv.writer(stream)
    header, seen = None, set()
    for i in range(meta['parts']):
        with (folder/f'{i}.csv').open(encoding='utf-8-sig', newline='') as f:
            reader = csv.reader(f)
            columns = next(reader)
            if header is None:
                header = columns
                writer.writerow(header)
            if columns != header:
                raise ValueError('Header changed')
            previous, seen = seen, set()
            for row in reader:
                if len(row) != len(header):
                    raise ValueError('Partial export')
                key = tuple(row)
                if key not in previous:
                    writer.writerow(row)
                seen.add(key)
    stream.seek(0)
    data = cursor_csv(stream, account)
    data['sourceID'] = 'cursor-account:'+account
    if old and old['sourceID'] != data['sourceID']:
        # A profile label may have changed. Do not join accounts on a name or date alone.
        def counters(rows):
            return {(r['day'], r['tool'], r['model'], r['requests'], r['totalTokens'],
                     r['outputTokens'], r['cacheReadTokens']) for r in rows if r['totalTokens']}
        matches = counters(old['records']) & counters(data['records'])
        if len({r[0] for r in matches}) < 2 or sum(r[3] for r in matches) < 20:
            raise ValueError('Unconfirmed account change')
        data['sourceID'] = old['sourceID']
    if old and old['records'] and not data['records']:
        raise ValueError('Unexpected empty export')
    return data


def export_cursor(config, sync_dir):
    folder = Path(config['directory'])
    accounts = []
    for file in folder.glob('*.json'):
        if file.stat().st_size > 32*1024*1024:
            raise ValueError('Oversized snapshot')
        item = json.loads(file.read_bytes())
        if item.get('scope') == 'account':
            validate_snapshot(item)
            accounts.append(item)
    if len(accounts) > 1:
        raise ValueError('Select account before automatic export')
    old = accounts[0] if accounts else None
    since = 0
    if old and old['records']:
        last = max(row['day'] for row in old['records'])
        start = dt.datetime.fromisoformat(last).replace(tzinfo=ZONE) - dt.timedelta(days=7)
        since = int(start.timestamp()*1000)
    with tempfile.TemporaryDirectory(prefix='tts-cursor-') as temp:
        module = (sync_dir/'usage_history_cursor.mjs').resolve().as_uri()
        entry = f"""const m = await import({json.dumps(module)});
const task = await taskSpace('tts-usage-history-sync');
try {{ await m.collect(task.page('p1'), {json.dumps(temp)}, {since}); }}
finally {{ await task.finish({{keep:[]}}); }}"""
        subprocess.run([config['ego'],'nodejs','-e',entry], capture_output=True, timeout=300, check=True)
        return read_parts(Path(temp), old)
