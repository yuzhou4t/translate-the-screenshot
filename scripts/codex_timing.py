"""Join per-response Codex token counters to isolated output intervals."""
import datetime as dt
import io
import json
import re
try:
    from compression import zstd
except ImportError:
    try:
        import zstandard as zstd
    except ImportError:
        zstd = None


def sample(row, tokens, ms):
    if 100 <= tokens <= row['outputTokens'] and 100 <= ms <= 3600000:
        row.update(speedOutputTokens=tokens, speedGenerationMs=ms, speedSamples=1,
                   speedTimingSource='codex-native')


def read(path, project, event, day, digest):
    if path.suffix == '.zst' and not zstd:
        raise ValueError('Missing Zstandard reader')
    opener = zstd.open if path.suffix == '.zst' else open
    folder, model, previous, cwd = (None, None), None, None, None
    messages, blocked, pending, turn = [], False, None, None
    # A legacy one-response turn is eligible only when its first-token clock is
    # present and the turn has neither reasoning nor tool activity.
    with opener(path, 'rb') as raw, io.BufferedReader(raw) as stream:
        for line in stream:
            head = line[:240]
            if not line.endswith(b'\n'):
                continue
            if b'"response_item"' in head:
                if re.search(rb'"type"\s*:\s*"[^"]*call(?:_output)?"',head):
                    blocked, turn = True, None
                continue
            if not any(marker in head for marker in (b'"session_meta"', b'"turn_context"', b'"event_msg"')):
                continue
            obj = json.loads(line)
            p = obj.get('payload') or {}
            if obj['type'] in ('session_meta', 'turn_context'):
                if p.get('cwd') and cwd != p['cwd']:
                    cwd = p['cwd']
                    folder = project(cwd)
                model = p.get('model') or model
                continue
            if obj['type'] != 'event_msg':
                continue
            kind = p.get('type')
            if kind == 'task_started':
                messages, blocked, turn = [], False, 0
                if pending:
                    yield pending
                    pending = None
            elif kind == 'item_completed':
                item = (p.get('item') or {}).get('type')
                if item == 'AgentMessage':
                    messages.append((p.get('started_at_ms'), p.get('completed_at_ms')))
                elif item == 'Reasoning':
                    turn = None
                elif item != 'UserMessage':
                    blocked, turn = True, None
            elif kind == 'task_complete':
                if pending:
                    row = pending[1]
                    elapsed, wait = p.get('duration_ms'), p.get('time_to_first_token_ms')
                    if (turn == 1 and not blocked and not messages and not row.get('speedSamples')
                            and not row.get('reasoningTokens') and isinstance(elapsed,int)
                            and isinstance(wait,int) and 0 < wait < elapsed):
                        sample(row, row['outputTokens'], elapsed-wait)
                    yield pending
                    pending = None
                messages, blocked, turn = [], False, None
            elif kind == 'token_count':
                info = p.get('info') or {}
                current, usage = info.get('total_token_usage'), info.get('last_token_usage')
                if not usage or not current or previous == current or not usage.get('total_tokens'):
                    continue
                if pending:
                    yield pending
                    pending = None
                previous = current
                key = digest(obj['timestamp'] + json.dumps([current, usage], sort_keys=True))
                cache = usage.get('cached_input_tokens', 0)
                writes = usage.get('cache_write_input_tokens', 0)
                output = usage['output_tokens']
                fresh = usage['total_tokens'] - output - cache - writes
                row = event(day(obj['timestamp']), 'codex', model, folder, fresh, output, cache, writes)
                reasoning = usage.get('reasoning_output_tokens', 0)
                if 0 <= reasoning <= output:
                    row['reasoningTokens'] = reasoning
                if turn is not None:
                    turn += 1
                if len(messages) == 1 and not blocked:
                    start, end = messages[0]
                    if isinstance(start,int) and isinstance(end,int) and start > 0 and end > start:
                        stamp = dt.datetime.fromisoformat(obj['timestamp'].replace('Z','+00:00'))
                        if 0 <= round(stamp.timestamp()*1000)-end <= 2000 and 0 <= reasoning <= output:
                            sample(row, output-reasoning, end-start)
                    elif start is None and turn == 1:
                        pending = key, row
                if not pending:
                    yield key, row
                messages, blocked = [], False
            elif kind not in ('thread_settings_applied', 'raw_response_completed'):
                blocked, turn = True, None
    if pending:
        yield pending
