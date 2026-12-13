import datetime as dt
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest

from codex_timing import zstd
from native_usage import codex, enrich_history, native_snapshot, reference_prices


class GenerationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.file = self.home/'.codex/sessions/turn.jsonl'
        self.file.parent.mkdir(parents=True)
        self.end = 1797112800000
        self.reply = dict(type='item_completed', item=dict(type='AgentMessage'),
                          started_at_ms=self.end-2000, completed_at_ms=self.end)
        self.usage = dict(output_tokens=180, reasoning_output_tokens=20,
                          cached_input_tokens=10, total_tokens=200)

    def write(self, events, usage=None, **finish):
        usage = usage or self.usage
        stamp = dt.datetime.fromtimestamp(self.end/1000, dt.timezone.utc).isoformat()
        rows = [dict(type='event_msg',payload=dict(type='task_started')),
                dict(type='turn_context',payload=dict(model='test',cwd='/tmp/project'))]
        for event in events:
            rows.append(dict(type='response_item' if event['type']=='function_call' else 'event_msg',payload=event))
        rows.append(dict(type='event_msg',payload=dict(type='token_count',
                    info=dict(last_token_usage=usage,total_token_usage=usage))))
        rows.append(dict(type='event_msg',payload=dict(type='task_complete',**finish)))
        self.file.write_text(''.join(json.dumps(dict(timestamp=stamp,**r))+'\n' for r in rows))
        return list(codex(self.file))[0][1]

    def test_response_window_excludes_tool_execution_and_idle_time(self):
        r = self.write([self.reply],duration_ms=120000,time_to_first_token_ms=30000)
        self.assertEqual((r['speedGenerationMs'], r['speedOutputTokens']), (2000,160))
        self.assertEqual((r['totalTokens'],r['reasoningTokens']),(200,20))
        for event in [dict(type='function_call'),dict(type='item_completed',item=dict(type='CommandExecution')),
                      dict(type='item_completed',item=dict(type='McpToolCall')),self.reply]:
            self.assertNotIn('speedSamples',self.write([self.reply,event]))
        self.assertNotIn('speedSamples',self.write([dict(self.reply,completed_at_ms=self.end+1)]))

    def test_legacy_clock_never_uses_total_alone(self):
        answer = dict(self.reply, started_at_ms=None)
        usage = dict(self.usage,reasoning_output_tokens=0)
        self.assertNotIn('speedSamples', self.write([answer],usage,duration_ms=10000))
        self.assertNotIn('speedSamples', self.write([answer],duration_ms=10000,time_to_first_token_ms=7000))
        self.assertEqual(self.write([answer],usage,duration_ms=10000,time_to_first_token_ms=7000)['speedGenerationMs'],3000)

    @unittest.skipUnless(zstd, 'requires Zstandard')
    def test_compressed_copy_and_preexisting_ledger_do_not_inflate_usage(self):
        r = self.write([self.reply])
        cache = self.home/'cache.state'
        with zstd.open(str(self.file)+'.zst','wb') as f:
            f.write(self.file.read_bytes())
        row, = native_snapshot(cache,'test',self.home)['records']
        self.assertEqual((row['totalTokens'],row['speedSamples']),(200,1))
        self.file.unlink()
        cache.with_suffix('.boundary').write_text(r['day'])
        cache.unlink()
        self.assertFalse(native_snapshot(cache,'test',self.home)['records'])
        old = dict(records=[dict(day=r['day'],tool='codex',model='test',requests=1,outputTokens=180,totalTokens=200)])
        enrich_history(old,cache)
        self.assertEqual((old['records'][0]['totalTokens'],old['records'][0]['speedSamples']),(200,1))

    def test_price_table_never_guesses_an_alias(self):
        r = self.write([self.reply])
        alias = dict(r,model='test-v2')
        db = self.home/'cc.db'
        conn = sqlite3.connect(db)
        conn.execute('CREATE TABLE model_pricing(model_id,input_cost_per_million,output_cost_per_million,'
                     'cache_read_cost_per_million,cache_creation_cost_per_million)')
        conn.execute("INSERT INTO model_pricing VALUES('test',2,5,1,0)")
        conn.commit()
        conn.close()
        reference_prices([r,alias],db)
        self.assertAlmostEqual(r['costUSD'],930/1e6)
        self.assertNotIn('costUSD',alias)
