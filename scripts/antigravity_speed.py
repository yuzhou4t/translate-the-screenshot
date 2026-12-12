"""Read only native Antigravity streaming durations; enrich existing CC Switch buckets."""
import datetime as dt
from pathlib import Path
import sqlite3
import time

MAX_DATABASES = 256
MAX_ROWS = 50_000
MAX_BYTES = 512 * 1024 * 1024
MAX_SECONDS = 20


def varint(data, offset, end):
    value = 0
    for shift in range(0, 70, 7):
        if offset >= end:
            raise ValueError('Truncated protobuf')
        byte = data[offset]
        offset += 1
        value |= (byte & 127) << shift
        if byte < 128:
            return value, offset
    raise ValueError('Oversized protobuf integer')


def fields(data, wanted):
    """Skip unneeded payloads without decoding or copying conversation text."""
    data = memoryview(data)
    result = {}
    offset, end, count = 0, len(data), 0
    while offset < end:
        tag, offset = varint(data, offset, end)
        number, wire = tag >> 3, tag & 7
        count += 1
        if not number or count > 20_000:
            raise ValueError('Unexpected protobuf fields')
        if wire == 0:
            value, offset = varint(data, offset, end)
        elif wire in (1, 5):
            size = 8 if wire == 1 else 4
            value = data[offset:offset+size]
            offset += size
        elif wire == 2:
            size, offset = varint(data, offset, end)
            value = data[offset:offset+size]
            offset += size
        else:
            raise ValueError('Unsupported protobuf wire type')
        if offset > end:
            raise ValueError('Truncated protobuf field')
        if number in wanted:
            if number in result:
                raise ValueError('Ambiguous duplicate metadata field')
            result[number] = value
    return result


def message(data, wanted):
    if not isinstance(data, (bytes, memoryview)):
        raise ValueError('Expected protobuf message')
    return fields(data, wanted)


def duration_ms(data):
    d = message(data, {1, 2})
    seconds, nanos = d.get(1, 0), d.get(2, 0)
    if not isinstance(seconds, int) or not isinstance(nanos, int):
        return None
    ns = seconds * 1_000_000_000 + nanos
    if not 0 <= nanos < 1_000_000_000 or not 0 <= ns <= 3_600_000_000_000:
        return None
    return (ns + 500_000) // 1_000_000


def normalized_model(value):
    if ' ' in value:
        return '-'.join(value.lower().replace(' (', '-').replace('(', '').replace(')', '').split())
    return value


def read_only(path):
    try:
        c = sqlite3.connect(path.resolve().as_uri()+'?mode=ro', uri=True, timeout=1)
        c.execute('SELECT name FROM sqlite_master LIMIT 1').fetchall()
        return c
    except sqlite3.OperationalError:
        if 'c' in locals():
            c.close()
        wal = path.with_name(path.name+'-wal')
        if wal.exists() and wal.stat().st_size:
            raise ValueError('Cannot safely read active Antigravity WAL')
        return sqlite3.connect(path.resolve().as_uri()+'?mode=ro&immutable=1', uri=True)


def enrich(snapshot, known_request_ids, roots=None):
    """Attach timings only to calls already counted by CC Switch; never add token usage."""
    roots = roots if roots is not None else [Path.home()/'.gemini/antigravity', Path.home()/'.gemini/antigravity-cli']
    buckets = {(r['day'], r['model']): r for r in snapshot['records'] if r['tool'] == 'agy'}
    if not buckets:
        return
    paths = []
    for root in roots:
        folder = Path(root)/'conversations'
        for path in folder.glob('*.db'):
            if path.is_symlink() or path.resolve().parent != folder.resolve():
                raise ValueError('Unexpected native database location')
            if len(paths) >= MAX_DATABASES:
                raise ValueError('Native database budget exceeded')
            paths.append(path)
    if not paths:
        raise ValueError('Native Antigravity sources unavailable')
    deadline = time.monotonic()+MAX_SECONDS
    byte_count = row_count = 0
    generations = {}
    for path in sorted(paths):
        c = read_only(path)
        try:
            c.set_progress_handler(lambda: int(time.monotonic() > deadline), 10000)
            c.execute('PRAGMA query_only=ON')
            c.execute('BEGIN')
            # Check identity and length before fetching a blob, even if decoding later
            # skips the row. Unrelated steps never need to load their metadata.
            steps = c.execute('SELECT idx,length(metadata) FROM steps WHERE step_type=15 AND status=3 ORDER BY idx')
            for step, metadata_size in steps:
                row_count += 1
                if row_count > MAX_ROWS or time.monotonic() > deadline:
                    raise ValueError('Native scan budget exceeded')
                request_id = f'agy:{path.stem}:{step}'
                if request_id not in known_request_ids:
                    continue
                metadata_size = metadata_size or 0
                if metadata_size > min(1024 * 1024, MAX_BYTES - byte_count):
                    raise ValueError('Native step metadata budget exceeded')
                byte_count += metadata_size
                metadata = c.execute('SELECT metadata FROM steps WHERE idx=?', (step,)).fetchone()[0]
                m = fields(metadata or b'', {1, 12, 20})
                if 20 not in m:
                    continue
                index = message(m[20], {3}).get(3, 0)
                if not isinstance(index, int) or not 0 <= index < 2**63:
                    raise ValueError('Invalid generation reference')
                remaining = min(16 * 1024 * 1024, MAX_BYTES - byte_count)
                found = c.execute('SELECT length(data),CASE WHEN length(data)<=? THEN data END '
                                  'FROM gen_metadata WHERE idx=?', (remaining, index)).fetchone()
                if not found:
                    continue
                if found[0] is None or found[0] > remaining:
                    raise ValueError('Native metadata byte budget exceeded')
                byte_count += found[0]
                g = fields(found[1], {1, 4})
                # Only the generation's own step can supply its clock; never borrow it for a retry.
                if 1 not in g or 4 not in g or 12 not in m or g[4] != m[12]:
                    continue
                response = message(g[1], {4, 11, 12, 19, 21})
                if 4 not in response or 12 not in response or 1 not in m:
                    continue
                usage = message(response[4], {3, 9, 10})
                output = usage.get(3, 0)
                if not isinstance(output, int) or output != usage.get(9, 0)+usage.get(10, 0):
                    raise ValueError('Native output token mismatch')
                duration = duration_ms(response[12])
                wait = duration_ms(response[11]) if 11 in response else None
                total = wait+duration if wait is not None and duration is not None else None
                visible = usage.get(10, 0)
                measured = visible >= 100 and duration is not None and duration >= 100
                overall = output >= 200 and total is not None and total >= 1000
                if not measured and not overall:
                    continue
                stamp = message(m[1], {1, 2})
                seconds, nanos = stamp.get(1, 0), stamp.get(2, 0)
                if not isinstance(seconds, int) or not isinstance(nanos, int) or not 0 <= nanos < 1_000_000_000:
                    raise ValueError('Invalid native timestamp')
                day = dt.datetime.fromtimestamp(seconds, dt.timezone(dt.timedelta(hours=8))).date().isoformat()
                model = bytes(response.get(21) or b'').decode('utf-8').strip()
                model = model or bytes(response.get(19) or b'unknown').decode('utf-8').strip()
                key = day, normalized_model(model)
                if key not in buckets:
                    continue
                identity = path.stem, index
                value = (key, request_id, visible if measured else 0, duration if measured else 0, int(measured),
                         output if overall else 0, total if overall else 0, int(overall))
                if identity in generations and generations[identity] != value:
                    raise ValueError('Conflicting native database copies')
                generations[identity] = value
        finally:
            c.close()
    totals = {}
    for key, _, *values in generations.values():
        t = totals.setdefault(key, [0]*6)
        for i,value in enumerate(values):
            t[i] += value
    for key, values in totals.items():
        r = buckets[key]
        if max(values[0],values[3]) > r['outputTokens'] or max(values[2],values[5]) > r['requests']:
            raise ValueError('Native timing exceeds imported token coverage')
    # Commit only after the entire bounded read and coverage validation succeeds.
    for key, (output, duration, samples, overall_output, overall_ms, overall_samples) in totals.items():
        buckets[key].update(speedOutputTokens=output, speedGenerationMs=duration, speedSamples=samples,
            estimatedSpeedOutputTokens=overall_output, estimatedSpeedDurationMs=overall_ms, estimatedSpeedSamples=overall_samples,
            speedTimingSource='antigravity-native')
