"""Build project splits only for counters that reproduce the original daily ledger."""
import io
import datetime as dt
import hashlib
import json
from pathlib import Path
import sqlite3
from contextlib import closing
try:
    from compression import zstd
except ImportError:
    try:
        import zstandard as zstd
    except ImportError:
        zstd = None

ZONE = dt.timezone(dt.timedelta(hours=8))


def project(cwd):
    if not cwd or not Path(cwd).is_absolute():
        return None, None
    root = Path(cwd)
    for path in (root, *root.parents):
        if (path / '.git').exists():
            root = path
            break
    if root == Path.home() or not root.name:
        return None, None
    return hashlib.sha256(str(root).encode()).hexdigest()[:24], root.name[:120]


def events(path):
    opener = zstd.open if path.suffix == '.zst' else open
    folder = (None, None)
    cwd = model = previous = None
    with opener(path, 'rb') as raw, io.BufferedReader(raw) as stream:
        for line in stream:
            if not any(tag in line[:200] for tag in (b'"session_meta"', b'"turn_context"', b'"token_count"')):
                continue
            if not line.endswith(b'\n'):
                continue
            obj = json.loads(line)
            p = obj.get('payload') or {}
            if obj['type'] in ('session_meta','turn_context'):
                if p.get('cwd') and cwd != p['cwd']:
                    cwd = p['cwd']
                    folder = project(cwd)
                model = p.get('model') or model
                continue
            if obj['type'] != 'event_msg' or p.get('type') != 'token_count':
                continue
            info = p.get('info') or {}
            current = info.get('total_token_usage') or {}
            u = info.get('last_token_usage')
            if not u or not current or current == previous:
                continue
            previous = current
            cached = u.get('cached_input_tokens', 0)
            output = u.get('output_tokens', 0)
            writes = u.get('cache_write_input_tokens', 0)
            fresh = u.get('input_tokens', 0) - cached - writes
            if fresh < 0 or not (fresh or cached or output or writes):
                continue
            stamp = dt.datetime.fromisoformat(obj['timestamp'].replace('Z','+00:00'))
            yield (stamp.astimezone(ZONE).date().isoformat(), model, folder,
                   (1, fresh, output, cached, writes), current.get('total_tokens'), obj['timestamp'])


def add(table, key, folder, counts):
    group = table.setdefault(key, {})
    values = group.setdefault(folder, [0]*5)
    for i, n in enumerate(counts):
        values[i] += n


def details(home):
    state = home/'.codex/state_5.sqlite'
    cc = home/'.cc-switch/cc-switch.db'
    out = {}
    if not state.exists() or not cc.exists():
        return out
    with closing(sqlite3.connect(state.as_uri()+'?mode=ro', uri=True)) as db:
        paths = dict(db.execute('SELECT id,cwd FROM threads'))
    folders = {cwd: project(cwd) for cwd in set(paths.values())}
    with closing(sqlite3.connect(cc.as_uri()+'?mode=ro', uri=True)) as db:
        for day, model, sid, fresh, output, cache, writes, semantics in db.execute("""
            SELECT date(created_at,'unixepoch','+8 hours'), model, session_id, input_tokens,
                   output_tokens, cache_read_tokens, cache_creation_tokens, input_token_semantics
            FROM proxy_request_logs WHERE data_source='codex_session' AND app_type='codex'"""):
            if semantics == 1 and fresh >= cache+writes:
                fresh -= cache+writes
            elif semantics == 0 and fresh >= cache:
                fresh -= cache
            add(out, (day,model), folders.get(paths.get(sid),(None,None)), (1,fresh,output,cache,writes))
    return out


def candidates(home):
    if zstd is None:
        raise RuntimeError("Use Python 3.14 or install zstandard for archived sessions")
    exact = details(home)
    raw, unique, timed = {}, {}, {}
    seen, clocks = set(), set()
    for root in ('sessions','archived_sessions'):
        for path in sorted((home/'.codex'/root).rglob('*.jsonl*')):
            if path.is_symlink() or path.suffix not in ('.zst','.jsonl'):
                continue
            try:
                rows = list(events(path))
            except (OSError, ValueError, EOFError, KeyError, zstd.ZstdError):
                continue
            for date, model, folder, counts, total, stamp in rows:
                key = date, model
                add(raw,key,folder,counts)
                identity = total, counts
                if identity not in seen:
                    add(unique,key,folder,counts)
                    seen.add(identity)
                if (stamp,identity) not in clocks:
                    add(timed,key,folder,counts)
                    clocks.add((stamp,identity))
    return [exact, raw, unique, timed]


if __name__ == '__main__':
    print(json.dumps([[[day, model, [[*folder,*counts] for folder,counts in group.items()]]
                       for (day,model),group in table.items()] for table in candidates(Path.home())],
                     separators=(',',':')))


def attribute(snapshot, tables):
    """Never change the original ledger. Only attach a verified project breakdown."""
    if snapshot['scope'] != 'device':
        raise ValueError('Expected device ledger')
    direct, raw, unique, timed = [
        {(date, model): rows for date, model, rows in table} for table in tables
    ]
    for row in snapshot['records']:
        if row['tool'] != 'codex' or row['missingTokenRows']:
            continue
        original = [row[k] for k in ('requests','inputTokens','outputTokens','cacheReadTokens','cacheWriteTokens')]
        if sum(original[1:]) != row['totalTokens']:
            continue
        key = row['day'], row['model']
        for table in (direct, raw, unique, timed):
            if key not in table:
                continue
            parts = []
            remaining = original.copy()
            for pid, name, *counts in table[key]:
                if pid and name:
                    parts.append(dict(projectID=pid, project=name, counts=counts))
                    remaining = [a-b for a,b in zip(remaining,counts,strict=True)]
            if not parts or min(remaining) < 0:
                continue
            if any(remaining):
                # Incomplete archived files may explain a subset only when all replay
                # rules agree, or when the CC request explicitly identifies its thread.
                if table is not direct and not (raw.get(key) == unique.get(key) == timed.get(key)
                                                and remaining[0] <= original[0]*0.1):
                    continue
                if not remaining[0]:
                    continue
                parts.append(dict(counts=remaining))
            row['projectParts'] = parts
            break
    return snapshot
