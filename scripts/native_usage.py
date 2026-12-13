"""Incremental local counters. Only hashed identities, project names and metrics persist."""
from contextlib import closing
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import sqlite3
from urllib.parse import unquote, urlsplit

from antigravity_speed import fields, duration_ms, normalized_model, read_only
from usage_history import atomic_json, snapshot, validate_snapshot

ZONE = dt.timezone(dt.timedelta(hours=8))


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()[:24]


def day(stamp):
    value = dt.datetime.fromisoformat(stamp.replace('Z', '+00:00'))
    if value.tzinfo is None:
        raise ValueError('Missing timezone')
    return value.astimezone(ZONE).date().isoformat()


def project(path):
    if not path or not os.path.isabs(path):
        return None, None
    root = Path(os.path.normpath(path))
    # Use the enclosing checkout for subdirectories. Never open the working files.
    for parent in (root, *root.parents):
        if (parent / '.git').exists():
            root = parent
            break
    if root == Path.home() or not root.name:
        return None, None
    return root.name[:120], digest(str(root))


def event(date, tool, model, folder, fresh, output, cache, writes=0, requests=1, elapsed=0):
    name, identity = folder
    row = dict(day=date, tool=tool, model=model or 'unknown', requests=requests,
               inputTokens=fresh, outputTokens=output, cacheReadTokens=cache,
               cacheWriteTokens=writes, totalTokens=fresh+output+cache+writes,
               missingTokenRows=0, missingCostRows=requests, project=name, projectID=identity)
    if elapsed and elapsed >= 1000 and output >= 200:
        row.update(estimatedSpeedOutputTokens=output, estimatedSpeedDurationMs=elapsed,
                   estimatedSpeedSamples=1)
        if tool == 'agy':
            row['speedTimingSource'] = 'antigravity-native'
    return row


def cursor_activity(path):
    meta = json.loads(path.read_bytes())
    if meta.get('hasConversation') and meta.get('createdAtMs'):
        date = dt.datetime.fromtimestamp(meta['createdAtMs']/1000, ZONE).date().isoformat()
        row = event(date, 'cursor', 'unknown', project(meta.get('cwd')), 0, 0, 0, requests=0)
        row['localSessions'] = 1
        yield digest('cursor:' + path.parent.name), row


def grok(path):
    value = json.loads(path.read_bytes())
    meta = json.loads(path.with_name('meta.json').read_bytes())
    if meta['sessionId'] != value['sessionId']:
        raise ValueError('Session mismatch')
    roots = meta.get('workspacePaths') or []
    folder = project(roots[0] if len(roots) == 1 else None)
    for turn in value['turns']:
        if not turn.get('modelCalls'):
            continue
        models = turn.get('modelUsage') or {turn.get('primaryModelId'): turn}
        if sum(m['totalTokens'] for m in models.values()) != turn['totalTokens']:
            raise ValueError('Model usage mismatch')
        for model, usage in models.items():
            cache, writes = usage.get('cachedReadTokens', 0), usage.get('cacheCreationTokens', 0)
            fresh = usage['totalTokens'] - usage['outputTokens'] - cache - writes
            key = digest(str(value['sessionId']) + ':' + turn['turnId'] + ':' + str(model))
            row = event(day(turn['endedAt']), 'grokbuild', model, folder, fresh,
                        usage['outputTokens'], cache, writes, usage['modelCalls'])
            if 0 <= usage.get('reasoningTokens', 0) <= row['outputTokens']:
                row['reasoningTokens'] = usage.get('reasoningTokens', 0)
            yield key, row


def codex(path):
    from codex_timing import read
    yield from read(path, project, event, day, digest)


def agy(path):
    with closing(read_only(path)) as db:
        db.execute('BEGIN')
        folder = (None, None)
        if db.execute("SELECT 1 FROM sqlite_master WHERE name='trajectory_metadata_blob'").fetchone():
            raw = db.execute('SELECT data FROM trajectory_metadata_blob WHERE length(data)<=1048576 LIMIT 1').fetchone()
            if raw:
                try:
                    meta = fields(raw[0], {1, 7})
                    uri = bytes(fields(meta[1], {1})[1])
                    if uri == meta.get(7) and uri.startswith(b'file:///'):
                        folder = project(unquote(urlsplit(uri.decode()).path))
                except (KeyError, TypeError, ValueError):
                    pass
        steps = db.execute('SELECT metadata FROM steps WHERE step_type=15 AND status=3 '
                           'AND length(metadata)<=1048576 ORDER BY idx')
        for (raw,) in steps:
            m = fields(raw, {1, 12, 20})
            if not {1, 12, 20} <= m.keys():
                continue
            index = fields(m[20], {3}).get(3, 0)
            r = db.execute('SELECT data FROM gen_metadata WHERE idx=? AND length(data)<=16777216', (index,)).fetchone()
            if not r:
                continue
            g = fields(r[0], {1, 4})
            if g.get(4) != m[12] or 1 not in g:
                continue
            response = fields(g[1], {4, 11, 12, 19, 21})
            if 4 not in response:
                continue
            u = fields(response[4], {2, 3, 5, 9, 10})
            if u.get(3, 0) != u.get(9, 0) + u.get(10, 0):
                raise ValueError('Output count mismatch')
            seconds = fields(m[1], {1})[1]
            date = dt.datetime.fromtimestamp(seconds, ZONE).date().isoformat()
            model = bytes(response.get(21) or response.get(19) or b'unknown').decode().strip()
            wait, stream = (duration_ms(response[k]) if k in response else None for k in (11, 12))
            elapsed = wait + stream if wait is not None and stream is not None else None
            row = event(date, 'agy', normalized_model(model), folder, u.get(2, 0), u.get(3, 0),
                        u.get(5, 0), elapsed=elapsed)
            row['reasoningTokens'] = u.get(9, 0)
            if stream and stream >= 100 and u.get(10, 0) >= 100:
                row.update(speedTimingSource='antigravity-native', speedOutputTokens=u[10],
                           speedGenerationMs=stream, speedSamples=1)
            yield digest(path.stem + ':' + str(index)), row


def aggregate(entries):
    groups, seen = {}, set()
    for entry in entries:
        for key, row in entry['events']:
            if key in seen:
                continue
            seen.add(key)
            bucket = (row['day'], row['tool'], row['model'], row['projectID'])
            group = groups.setdefault(bucket, {})
            for k, value in row.items():
                group[k] = group.get(k, 0) + value if type(value) is int else value
    return list(groups.values())


def native_snapshot(cache_path, device, home=None, label='Mac', *, database=None):
    home = home or Path.home()
    if cache_path.exists() and cache_path.stat().st_size > 128*1024*1024:
        raise ValueError('Local cache too large')
    cache = json.loads(cache_path.read_bytes()) if cache_path.exists() else {}
    database = database or home/'.cc-switch/cc-switch.db'
    # Freeze the archive boundary at first import. A subsequent CC refresh must
    # not cause old sessions to move between ledgers or disappear from cache.
    boundary = cache_path.with_suffix('.boundary')
    if boundary.exists():
        cutoff = boundary.read_text().strip()
        dt.date.fromisoformat(cutoff)
    else:
        cutoff = '1970-01-01'
        if Path(database).exists():
            with closing(sqlite3.connect(Path(database).resolve().as_uri()+'?mode=ro', uri=True)) as db:
                cutoff = db.execute("""SELECT max(d) FROM (
                    SELECT max(date(created_at,'unixepoch','+8 hours')) d FROM proxy_request_logs
                    WHERE app_type='codex' UNION ALL SELECT max(date) FROM usage_daily_rollups
                    WHERE app_type='codex')""").fetchone()[0] or cutoff
        boundary.parent.mkdir(parents=True,exist_ok=True)
        boundary.write_text(cutoff)
    errors = 0
    sources = [(codex, '.codex/sessions/**/*.jsonl'), (codex, '.codex/archived_sessions/*.jsonl'),
               (cursor_activity, '.cursor/chats/*/*/meta.json'),
               (grok, '.grok/agent-host/sessions/*/usage.json'),
               (agy, '.gemini/antigravity/conversations/*.db'),
               (agy, '.gemini/antigravity-cli/conversations/*.db')]
    from codex_timing import zstd
    archive_errors = (zstd.ZstdError,) if zstd else ()
    if zstd:
        sources += [(codex, '.codex/sessions/**/*.jsonl.zst'), (codex, '.codex/archived_sessions/*.jsonl.zst')]
    changed = False
    for reader, pattern in sources:
        for path in sorted(home.glob(pattern)):
            if path.is_symlink() or not path.is_file():
                continue
            key = digest(reader.__name__ + ':' + (path.parent.name if reader in (grok, cursor_activity) else path.name))
            extra = path.with_name('meta.json') if reader == grok else path.with_name(path.name+'-wal')
            try:
                stamp = [[s.st_mtime_ns, s.st_size, s.st_ino] for s in
                         [path.stat()] + ([extra.stat()] if extra.is_file() else [])]
                stamp.append('generation-v1')
                if cache.get(key, {}).get('stamp') == stamp:
                    continue
                events = list(reader(path))
                clocks = []
                if path.suffix == '.zst':
                    clocks = [(k,r) for k,r in events if r['day'] <= cutoff and r.get('speedSamples')]
                    events = [(k,r) for k,r in events if r['day'] > cutoff]
                if not events and cache.get(key, {}).get('events'):
                    raise ValueError('Unexpected empty session')
                if any(any(type(v) is int and v < 0 for v in r.values()) for _, r in events):
                    raise ValueError('Negative usage')
                cache[key] = dict(stamp=stamp, events=events, clocks=clocks)
                changed = True
            except (OSError, ValueError, TypeError, KeyError, OverflowError, EOFError, sqlite3.Error, *archive_errors):
                errors += 1
    data = snapshot('native:'+device, label+' · 本地会话', 'native', aggregate(cache.values()))
    reference_prices(data['records'],database)
    if errors:
        data['timingWarning'] = f'{errors} 份本地会话未能更新，已保留此前读取的用量。'
    if not zstd and any((home/'.codex/sessions').rglob('*.jsonl.zst')):
        data['timingWarning'] = '缺少 Zstandard 解压支持，压缩会话未更新。请使用 Python 3.14 或安装 zstandard。'
    validate_snapshot(data)
    if changed:
        atomic_json(cache_path, cache, byte_limit=128*1024*1024)
    return data


def reference_prices(rows, database):
    """Exact local price-table matches only. A missing or free placeholder is not a quote."""
    import math
    try:
        with closing(sqlite3.connect(Path(database).resolve().as_uri()+'?mode=ro', uri=True)) as db:
            prices = {r[0]: r[1:] for r in db.execute(
                'SELECT model_id,input_cost_per_million,output_cost_per_million,'
                'cache_read_cost_per_million,cache_creation_cost_per_million FROM model_pricing')}
    except sqlite3.Error:
        return
    for row in rows:
        if not row['requests'] or row.get('costUSD') is not None or row['model'] not in prices:
            continue
        try:
            rates = [float(n) for n in prices[row['model']]]
        except (TypeError, ValueError):
            continue
        counts = [row[k] for k in ('inputTokens','outputTokens','cacheReadTokens','cacheWriteTokens')]
        if any(not math.isfinite(n) or n < 0 for n in rates) or not all(rates[:2]):
            continue
        if any(n and not rate for n, rate in zip(counts, rates)):
            continue
        cost = sum(n * rate for n, rate in zip(counts,rates))/1e6
        if 0 < cost <= 1e12:
            row.update(costUSD=cost, missingCostRows=0)


def enrich_history(data, cache_path):
    """Attach generation clocks to CC buckets without adding a single billed token."""
    if not cache_path.exists():
        return data
    cache = json.loads(cache_path.read_bytes())
    clocks, seen = {}, set()
    for entry in cache.values():
        for k, r in entry.get('clocks', []) + entry['events']:
            if r.get('speedTimingSource') != 'codex-native' or k in seen:
                continue
            seen.add(k)
            group = clocks.setdefault((r['day'],r['model']), [0,0,0])
            for i,field in enumerate(('speedOutputTokens','speedGenerationMs','speedSamples')):
                group[i] += r[field]
    for r in data['records']:
        val = clocks.get((r['day'],r['model']))
        if (r['tool'] == 'codex' and val and not r.get('speedSamples')
                and val[0] <= r['outputTokens'] and val[2] <= r['requests']):
            r.update(speedOutputTokens=val[0],speedGenerationMs=val[1],speedSamples=val[2],
                     speedTimingSource='codex-native')
    return data
