import copy
from pathlib import Path
import shutil
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

from antigravity_speed import enrich
from usage_history import merge_snapshot


def varint(n):
    data=bytearray()
    while n>=128:
        data.append((n&127)|128);n>>=7
    data.append(n)
    return bytes(data)


def integer(field,value): return varint(field<<3)+varint(value)
def msg(field,data): return varint((field<<3)|2)+varint(len(data))+data


class AntigravitySpeedTests(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory();self.addCleanup(self.temp.cleanup)
        self.root=Path(self.temp.name)/'native'
        (self.root/'conversations').mkdir(parents=True)
        self.path=self.root/'conversations/session.db'
        self.snapshot={'sourceID':'cc-switch:test','scope':'device','records':[dict(day='2026-10-01',tool='agy',
            model='gemini-test',requests=1,outputTokens=1200,totalTokens=1300)]}
        self.known={'agy:session:0'}

    def database(self,stream=2,wait=3,nanos=0,root_id=b'own-step'):
        usage=integer(3,1200)+integer(9,1000)+integer(10,200)
        response=msg(4,usage)+msg(12,integer(1,stream)+integer(2,nanos))+msg(21,b'gemini-test')
        if wait is not None:response+=msg(11,integer(1,wait))
        generation=msg(1,response)+msg(4,root_id)
        # Generation index zero is valid even when protobuf omits its scalar field.
        metadata=msg(1,integer(1,1790812800))+msg(12,b'own-step')+msg(20,b'')
        with sqlite3.connect(self.path) as c:
            c.executescript('CREATE TABLE steps(idx INTEGER PRIMARY KEY,step_type INTEGER,status INTEGER,metadata BLOB);'
                'CREATE TABLE gen_metadata(idx INTEGER PRIMARY KEY,data BLOB);')
            c.execute('INSERT INTO steps VALUES(0,15,3,?)',(metadata,))
            c.execute('INSERT INTO gen_metadata VALUES(0,?)',(generation,))
        c.close()

    def run_enrich(self,roots=None):
        enrich(self.snapshot,self.known,roots or [self.root])
        return self.snapshot['records'][0]

    def test_text_streaming_and_total_output_have_different_denominators(self):
        self.database();before=copy.deepcopy(self.snapshot['records'][0]);raw=self.path.read_bytes()
        r=self.run_enrich()
        self.assertEqual((r['speedOutputTokens'],r['speedGenerationMs'],r['speedSamples']),(200,2000,1))
        self.assertEqual((r['estimatedSpeedOutputTokens'],r['estimatedSpeedDurationMs'],r['estimatedSpeedSamples']),(1200,5000,1))
        for k,v in before.items():self.assertEqual(r[k],v)
        self.assertEqual(raw,self.path.read_bytes())

    def test_no_first_token_latency_still_allows_text_speed(self):
        self.database(wait=None);r=self.run_enrich()
        self.assertEqual(r['speedSamples'],1)
        self.assertEqual(r['estimatedSpeedSamples'],0)

    def test_invalid_duration_does_not_become_a_zero_time_sample(self):
        self.database(nanos=1_000_000_000);r=self.run_enrich()
        self.assertNotIn('speedTimingSource',r)

    def test_retry_cannot_borrow_another_steps_clock(self):
        self.database(root_id=b'another-step');r=self.run_enrich()
        self.assertNotIn('speedTimingSource',r)

    def test_calls_not_yet_counted_by_cc_switch_are_not_added(self):
        self.database();self.known=set();r=self.run_enrich()
        self.assertEqual(r['requests'],1)
        self.assertNotIn('speedTimingSource',r)

    def test_copied_native_database_is_counted_once(self):
        self.database()
        other=Path(self.temp.name)/'copied';(other/'conversations').mkdir(parents=True)
        shutil.copy2(self.path,other/'conversations/session.db')
        self.assertEqual(self.run_enrich([self.root,other])['speedSamples'],1)

    def test_conflicting_copies_do_not_publish_partial_timings(self):
        self.database()
        other=Path(self.temp.name)/'other';(other/'conversations').mkdir(parents=True)
        self.path=other/'conversations/session.db'
        self.database(stream=3)
        before=copy.deepcopy(self.snapshot)
        with self.assertRaises(ValueError):self.run_enrich([self.root,other])
        self.assertEqual(before,self.snapshot)

    def test_committed_wal_is_not_ignored(self):
        self.database()
        writer=sqlite3.connect(self.path)
        try:
            writer.execute('PRAGMA journal_mode=WAL')
            writer.execute('DELETE FROM gen_metadata');writer.commit()
            self.assertGreater(self.path.with_name(self.path.name+'-wal').stat().st_size,0)
            self.assertNotIn('speedTimingSource',self.run_enrich())
        finally:writer.close()

    def test_scan_budget_failure_does_not_partially_enrich(self):
        self.database();before=copy.deepcopy(self.snapshot)
        with patch('antigravity_speed.MAX_ROWS',0),self.assertRaises(ValueError):self.run_enrich()
        self.assertEqual(before,self.snapshot)

    def test_step_metadata_budget_is_checked_even_when_no_generation_matches(self):
        self.database()
        with sqlite3.connect(self.path) as c:
            c.execute('DELETE FROM gen_metadata')
        c.close()
        with patch('antigravity_speed.MAX_BYTES', 1), self.assertRaises(ValueError):
            self.run_enrich()
        self.known.clear()
        with patch('antigravity_speed.MAX_BYTES', 1):
            self.assertNotIn('speedTimingSource', self.run_enrich())

    def test_failed_native_read_keeps_previous_speed_during_merge(self):
        self.database();self.run_enrich()
        new=copy.deepcopy(self.snapshot)
        for k in list(new['records'][0]):
            if k.startswith(('speed','estimatedSpeed')):del new['records'][0][k]
        new['timingWarning']='Unavailable'
        merged=merge_snapshot(self.snapshot,new)
        self.assertEqual(merged['records'][0]['speedSamples'],1)
        self.assertEqual(merged['records'][0]['estimatedSpeedDurationMs'],5000)


if __name__=='__main__':unittest.main()
