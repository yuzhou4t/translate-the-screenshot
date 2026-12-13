import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from cursor_history import read_parts
from native_usage import native_snapshot
from usage_history import atomic_json, snapshot, validate_snapshot
from usage_history_sync import run


class DailyTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name)

    def test_incremental_duplicate_counters_replay_and_archive(self):
        folder = self.home/'.codex/sessions/2026/11'
        folder.mkdir(parents=True)
        path = folder/'session.jsonl'
        usage = dict(input_tokens=25, cached_input_tokens=15, output_tokens=5, total_tokens=30)
        def log(count):
            return dict(type='event_msg', timestamp='2026-11-10T17:00:00Z',
                        payload=dict(type='token_count', info=dict(last_token_usage=usage,
                                     total_token_usage=dict(total_tokens=count))))
        lines = [dict(type='turn_context', payload=dict(cwd='/tmp/Example', model='test')),
                 log(30), log(30), log(60)]
        path.write_text(''.join(json.dumps(v)+'\n' for v in lines))
        def load():
            return native_snapshot(self.home/'cache', 'test', self.home)['records']
        row, = load()
        self.assertEqual((row['project'], row['day'], row['requests'], row['totalTokens'], row['inputTokens']),
                         ('Example', '2026-11-11', 2, 60, 20))
        self.assertNotIn('/tmp/Example', (self.home/'cache').read_text())
        before = (self.home/'cache').stat().st_mtime_ns
        self.assertEqual(load(), [row])
        self.assertEqual((self.home/'cache').stat().st_mtime_ns, before)
        archived = self.home/'.codex/archived_sessions'
        archived.mkdir()
        (archived/'copy.jsonl').write_bytes(path.read_bytes())
        path.rename(archived/path.name)
        self.assertEqual(load(), [row])
        (archived/path.name).write_text('{"type":"token_count",bad}\n')
        self.assertEqual(load(), [row])

    def test_cloud_overlap_and_identity(self):
        header = 'Date,Model,Input (w/ Cache Write),Input (w/o Cache Write),Cache Read,Output Tokens,Total Tokens\n'
        lines = [f'2026-12-{i:02}T10:00:00Z,m,2,2,3,4,9\n' for i in (1, 2)]
        atomic_json(self.home/'meta', dict(accountHash='a'*24, parts=2))
        (self.home/'0.csv').write_text(header+lines[0]*10)
        (self.home/'1.csv').write_text(header+lines[0]+lines[1]*12)
        value = read_parts(self.home)
        self.assertEqual(sum(r['requests'] for r in value['records']),22)
        old = dict(value, sourceID='cursor-account:old')
        self.assertEqual(read_parts(self.home,old)['sourceID'],old['sourceID'])
        with self.assertRaises(ValueError):
            read_parts(self.home,dict(old,records=old['records'][:1]))

    def test_daily_schedule_does_not_repeat_monthly_download(self):
        config = self.home/'config'
        atomic_json(config,dict(deviceID='test',directory=str(self.home/'history'),ego='fake',database='',sql=''))
        with patch('native_usage.native_snapshot',return_value=snapshot('native:test','Mac','native',[])) as local, \
             patch('usage_history_sync.export_cc',return_value=snapshot('cc-switch:test','Mac','device',[])), \
             patch('cursor_history.export_cursor',return_value=snapshot('cursor-account:test','Account','account',[])) as cloud:
            self.assertEqual(run(config),0)
            state = self.home/'history/sync-status.state'
            data = json.loads(state.read_bytes())
            data['sources']['Native'].update(cycle='2000-01-01',attemptDate='2000-01-01')
            atomic_json(state,data)
            self.assertEqual(run(config),0)
            self.assertEqual(run(config),0)
            self.assertEqual(local.call_count,2)
            self.assertEqual(cloud.call_count,1)

    def test_device_splits_survive_refresh_only_if_ledger_still_matches(self):
        from project_history import attribute
        from usage_history import merge_snapshot
        row = dict(day='2026-10-01', tool='codex', model='m', requests=10, inputTokens=20,
                   outputTokens=20, cacheReadTokens=60, cacheWriteTokens=0, totalTokens=100,
                   missingTokenRows=0)
        old = snapshot('cc-switch:mac','Mac','device',[dict(row)])
        group = [[row['day'],'m',[['b'*24,'Example',9,18,18,54,0]]]]
        attribute(old, [[], group, group, group])
        validate_snapshot(old)
        self.assertEqual(old['records'][0]['projectParts'][1]['counts'], [1,2,2,6,0])
        updated = merge_snapshot(old,dict(old,records=[dict(row)]))
        self.assertEqual(updated,old)
        changed = merge_snapshot(old,dict(old,records=[dict(row,requests=11)]))
        self.assertNotIn('projectParts', changed['records'][0])
        old['records'][0]['projectParts'][0]['counts'][0] = 10
        with self.assertRaises(ValueError):
            validate_snapshot(old)

    def test_old_cursor_counts_only_real_conversations(self):
        for i in range(3):
            folder = self.home/'.cursor/chats/example'/str(i)
            folder.mkdir(parents=True)
            atomic_json(folder/'meta.json', dict(hasConversation=i != 0, cwd='/tmp/Example', createdAtMs=1790812800000))
        row, = native_snapshot(self.home/'cache','test',self.home)['records']
        self.assertEqual((row['localSessions'], row['requests'], row['totalTokens']), (2, 0, 0))

    def test_grok_multimodel_and_duplicate_turn(self):
        folder = self.home/'.grok/agent-host/sessions/x'
        folder.mkdir(parents=True)
        atomic_json(folder/'meta.json',dict(sessionId='x',workspacePaths=['/tmp/Example']))
        usage = dict(modelCalls=1,totalTokens=40,cachedReadTokens=20,outputTokens=5)
        turn = dict(turnId='one',endedAt='2026-12-10T01:00:00Z',modelCalls=2,
                    totalTokens=80,modelUsage={'model1':usage,'model2':usage})
        atomic_json(folder/'usage.json',dict(sessionId='x',turns=[turn,turn]))
        data = native_snapshot(self.home/'cache','test',self.home)
        validate_snapshot(data)
        self.assertEqual(sum(r['totalTokens'] for r in data['records']),80)
        self.assertEqual(sum(r['inputTokens'] for r in data['records']),30)
