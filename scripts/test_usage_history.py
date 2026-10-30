import csv
import datetime as dt
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest

from usage_history import atomic_json, cursor_csv, export_cc, is_due, merge_snapshot

SQL = Path(__file__).resolve().parent.parent/'App/Resources/cc-switch-usage.sql'


class UsageHistoryTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.db = Path(self.temp.name)/'source.db'
        self.c = sqlite3.connect(self.db)
        self.addCleanup(self.c.close)
        self.c.executescript('''
        CREATE TABLE proxy_request_logs (request_id TEXT PRIMARY KEY,app_type TEXT,model TEXT,
          input_tokens INTEGER,output_tokens INTEGER,cache_read_tokens INTEGER,cache_creation_tokens INTEGER,
          input_token_semantics INTEGER,data_source TEXT,status_code INTEGER,created_at INTEGER,total_cost_usd TEXT DEFAULT '0',
          latency_ms INTEGER DEFAULT 0,first_token_ms INTEGER);
        CREATE TABLE usage_daily_rollups (date TEXT,app_type TEXT,model TEXT,request_count INTEGER,
          input_tokens INTEGER,output_tokens INTEGER,cache_read_tokens INTEGER,cache_creation_tokens INTEGER,
          input_token_semantics INTEGER,total_cost_usd TEXT DEFAULT '0');
        ''')

    def insert(self, rid='r', app='codex', semantics=1, source='codex_session', write=20):
        self.c.execute('INSERT INTO proxy_request_logs VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
            (rid,app,'test',100,10,60,write,semantics,source,200,1790812800,'0.25',0,None))
        self.c.commit()

    def export(self):
        return export_cc(self.db,SQL,'test-device','Test')

    def test_normalizes_all_three_input_semantics(self):
        for i, sem in enumerate([0,1,2]): self.insert(str(i),semantics=sem)
        self.insert('claude',app='claude',semantics=0)
        totals = {r['tool']:r['totalTokens'] for r in self.export()['records']}
        self.assertEqual(totals['codex'],130+110+190)
        self.assertEqual(totals['claude'],190)

    def test_proxy_and_session_duplicate_only_count_once(self):
        self.insert('session')
        self.insert('proxy',source='proxy')
        data = self.export()['records']
        self.assertEqual(sum(r['requests'] for r in data),1)
        self.assertEqual(sum(r['totalTokens'] for r in data),110)

    def test_rollup_move_preserves_total_and_repeat_is_idempotent(self):
        self.insert()
        before = self.export()['records']
        day = before[0]['day']
        self.c.execute('DELETE FROM proxy_request_logs')
        self.c.execute('INSERT INTO usage_daily_rollups VALUES (?,?,?,?,?,?,?,?,?,?)',
            (day,'codex','test',1,20,10,60,20,2,'0.25'))
        self.c.commit()
        self.assertEqual(before,self.export()['records'])
        self.assertEqual(before,self.export()['records'])

    def test_readonly_does_not_mutate_source(self):
        self.insert()
        before = self.db.read_bytes()
        self.export()
        self.assertEqual(before,self.db.read_bytes())

    def test_wal_transaction_is_visible(self):
        self.c.execute('PRAGMA journal_mode=WAL')
        self.insert()
        self.assertEqual(self.export()['records'][0]['totalTokens'],110)

    def test_cursor_official_total_missing_rows_and_shanghai_date(self):
        path = Path(self.temp.name)/'cursor.csv'
        fields = ['Date','Model','Input (w/ Cache Write)','Input (w/o Cache Write)','Cache Read','Output Tokens','Total Tokens']
        with path.open('w',newline='') as f:
            w = csv.writer(f); w.writerow(fields)
            w.writerow(['2026-10-01T18:00:00Z','grok-bot-test',120,100,400,30,550])
            w.writerow(['2026-10-01T18:01:00Z','grok-bot-test','','','','',''])
        data = cursor_csv(path,'test-account')
        r = data['records'][0]
        self.assertEqual((r['totalTokens'],r['requests'],r['missingTokenRows']),(550,2,1))
        self.assertEqual(r['day'],'2026-10-02')
        self.assertEqual(r['tool'],'grokBot')
        self.assertNotIn('test-account',data['sourceID'])
        self.assertEqual(data['records'],cursor_csv(path,'test-account')['records'])

    def test_bad_csv_does_not_overwrite_snapshot(self):
        path = Path(self.temp.name)/'cursor.csv'; path.write_text('Date,Model\n')
        output = Path(self.temp.name)/'old.json'; atomic_json(output,{'old':'keep'})
        with self.assertRaises(ValueError): cursor_csv(path,'account')
        self.assertEqual(json.loads(output.read_text()),{'old':'keep'})

    def test_due_crosses_months_and_year(self):
        output = Path(self.temp.name)/'snapshot.json'
        atomic_json(output,{'capturedAt':'2026-10-29T12:00:00Z'})
        zone = dt.timezone(dt.timedelta(hours=8))
        self.assertFalse(is_due(output,dt.datetime(2026,11,14,12,tzinfo=zone)))
        self.assertTrue(is_due(output,dt.datetime(2026,11,15,12,tzinfo=zone)))
        self.assertTrue(is_due(output,dt.datetime(2027,1,15,12,tzinfo=zone)))

    def test_retained_history_and_corrected_days_do_not_double_count(self):
        old = dict(sourceID='test',scope='account',records=[dict(day='2026-09-01',totalTokens=10),dict(day='2026-10-01',totalTokens=20)])
        new = dict(sourceID='test',scope='account',records=[dict(day='2026-10-01',totalTokens=25)])
        merged = merge_snapshot(old,new)
        self.assertEqual(sum(r['totalTokens'] for r in merged['records']),35)
        self.assertEqual(merge_snapshot(merged,new),merged)

    def test_costs_survive_export_and_included_is_not_zero(self):
        self.insert()
        self.assertEqual(self.export()['records'][0]['costUSD'],0.25)
        path = Path(self.temp.name)/'cursor.csv'
        fields = ['Date','Model','Input (w/ Cache Write)','Input (w/o Cache Write)','Cache Read','Output Tokens','Total Tokens','Cost']
        with path.open('w',newline='') as f:
            w=csv.writer(f); w.writerow(fields)
            w.writerow(['2026-10-01T12:00:00Z','included',1,1,0,1,2,'Included'])
            w.writerow(['2026-10-01T12:00:00Z','free',1,1,0,1,2,'Free'])
            w.writerow(['2026-10-01T12:00:00Z','paid',1,1,0,1,2,'$0.35'])
        rows={r['model']:r for r in cursor_csv(path,'test')['records']}
        self.assertIsNone(rows['included']['costUSD'])
        self.assertEqual(rows['included']['missingCostRows'],1)
        self.assertEqual(rows['free']['costUSD'],0)
        self.assertEqual(rows['paid']['costUSD'],0.35)

    def test_measured_speed_excludes_waiting_and_tiny_generations(self):
        self.insert('valid',source='proxy')
        self.insert('too-short',source='proxy')
        self.insert('too-small',source='proxy')
        self.c.execute("UPDATE proxy_request_logs SET output_tokens=200,latency_ms=1500,first_token_ms=500 WHERE request_id='valid'")
        self.c.execute("UPDATE proxy_request_logs SET output_tokens=500,latency_ms=590,first_token_ms=500 WHERE request_id='too-short'")
        self.c.execute("UPDATE proxy_request_logs SET output_tokens=50,latency_ms=1500,first_token_ms=500 WHERE request_id='too-small'")
        self.c.commit()
        r=self.export()['records'][0]
        self.assertEqual((r['speedOutputTokens'],r['speedGenerationMs'],r['speedSamples']),(200,1000,1))
        self.assertEqual(r['estimatedSpeedSamples'],0)

    def test_session_timing_is_estimated_even_with_a_first_token(self):
        self.insert()
        self.c.execute('UPDATE proxy_request_logs SET output_tokens=1000,latency_ms=5000,first_token_ms=500')
        self.c.commit()
        r=self.export()['records'][0]
        self.assertEqual((r['estimatedSpeedOutputTokens'],r['estimatedSpeedDurationMs'],r['estimatedSpeedSamples']),(1000,5000,1))
        self.assertEqual(r['speedSamples'],0)

    def test_rollup_does_not_reconstruct_timing(self):
        self.c.execute('INSERT INTO usage_daily_rollups VALUES (?,?,?,?,?,?,?,?,?,?)',
            ('2026-01-01','codex','test',20,100,20000,50,0,2,'1.00'))
        self.c.commit()
        r=self.export()['records'][0]
        self.assertEqual((r['speedSamples'],r['estimatedSpeedSamples']),(0,0))


if __name__ == '__main__': unittest.main()
