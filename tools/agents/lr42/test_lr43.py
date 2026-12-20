"""LR4.3 isolated batch, supervision and failure tests. No live RPC."""
import os
import threading
import unittest
from pathlib import Path
from unittest.mock import patch
import test_lr41 as fixture
from test_lr41 import plan

class Assistance(unittest.TestCase):
    setUp=fixture.Tests.setUp
    start=fixture.Tests.start
    cmd=fixture.Tests.cmd

    def rpc(self,*args):
        if args[0]=='targets':
            return dict(targets=[dict(name='ds-explorer',provider='codex-ds',model='deepseek-v4.1-flash')])
        if args[:2]==('run','ds-explorer'):
            self.children.append(args)
            if getattr(self,'barrier',None): self.barrier.wait(timeout=3)
            aid=args[args.index('--request-id')+1]
            if getattr(self,'unknown',False):raise TimeoutError()
            return dict(id=aid,turnId='turn-s')
        if len(args)>1 and args[1].startswith('lr43-'):
            if args[0]=='show':return dict(id=args[1],turnId='turn-s')
            return dict(agentId=args[1],turnId='turn-s',events=self.child_events.get(args[1],[]))
        return fixture.Tests.rpc(self,*args)

    def parent(self,**options):
        self.children=[]
        self.child_events={}
        self.start(plan(**options))
        self.t=self.g['load']('X')
        self.a=self.g['assist']
        self.one=dict(key='one',paths=['protected.txt'],question='Read file')
        self.two=dict(self.one,key='two',question='Find the first line')

    def ask(self,*jobs):
        return self.a['ask'](self.g,self.t,list(jobs),self.work)

    def test_batch_parallel_read_only_and_idempotent(self):
        self.parent()
        self.barrier=threading.Barrier(2)
        rows=self.ask(self.one,self.two)
        self.assertEqual(len(rows),2)
        self.assertEqual(len(self.children),2)
        for a in self.children:
            self.assertEqual(a[:4],('run','ds-explorer','--write-mode','read_only'))
            self.assertNotIn('--worktree',a)
            self.assertNotIn('--branch',a)
        self.assertEqual(self.ask(self.two,self.one),rows)
        with self.assertRaises(ValueError):self.ask(dict(self.one,question='Changed'))
        self.assertEqual(len(self.children),2)
        self.assertEqual(len(self.g['tasks']()),1)
        self.assertEqual(self.g['preflight'](plan('Y',split_reason='other')),2)

    def test_evidence_resume_and_meter(self):
        self.parent()
        x=self.ask(self.one)[0]
        self.child_events[x['agent']]=[dict(seq=1,type='message',text='DELIVERY '+x['agent']+' none\nsummary: line 1'),
            dict(seq=2,type='turn_completed',status='completed',usage={'input_tokens':13})]
        row=self.cmd('bootstrap')['tasks'][0]
        self.assertEqual(row['assistants'][0]['state'],'delivered')
        self.assertNotIn('evidence',row['assistants'][0])
        evidence=self.cmd('assistants','X')[0]
        self.assertIn('line 1',evidence['evidence'])
        self.assertEqual(evidence['usage']['input_tokens'],13)
        self.assertEqual(len(self.children),1)
        self.assertFalse(self.g['signals'](self.t))

    def test_invalid_sources_and_extra_flags(self):
        self.parent()
        (self.work/'alias').symlink_to('protected.txt')
        for x in ('../protected.txt','/etc/passwd','.git','.env','.scratch/other/log','alias','missing'):
            with self.assertRaises(ValueError):self.ask(self.one,dict(self.two,paths=[x]))
        for kv in [dict(key='../key'),dict(model='other'),dict(write_mode='allowed'),dict(paths=[])]:
            with self.assertRaises(ValueError):self.ask(dict(self.one,**kv))
        self.assertEqual(self.children,[])

    def test_parent_binding(self):
        self.parent()
        with self.assertRaises(ValueError):self.a['owner'](Path.cwd())
        self.t['state']='delivered'
        self.g['save'](self.t,'delivered')
        with self.assertRaises(ValueError):self.ask(self.one)

    def test_disabled_and_no_nested(self):
        self.parent(assist=False)
        self.assertIn('No delegation',self.t['prompt'])
        with self.assertRaises(ValueError):self.g['validate'](plan(role='support',assist=True))
        with self.assertRaises(ValueError):self.g['validate'](plan(transport='cli',assist=True))
        with self.assertRaises(ValueError):self.g['validate'](plan(assist='true'))
        invoke=self.a['invoke']
        with patch.dict(invoke.__globals__,owner=lambda w:(Path.cwd(),self.t['agent'],self.t['turn'])):
            with self.assertRaisesRegex(ValueError,'disabled'): invoke('ask',dict(jobs=[self.one]))
        self.assertFalse(self.children)

    def test_no_replay_after_timeout(self):
        self.parent()
        self.unknown=True
        self.assertEqual(self.ask(self.one)[0]['state'],'starting')
        self.assertEqual(self.cmd('status')['tasks'][0]['assistants'][0]['state'],'running')
        self.ask(self.one)
        self.assertEqual(len(self.children),1)

    def test_wrong_delivery_never_counts(self):
        self.parent()
        x=self.ask(self.one)[0]
        self.child_events[x['agent']]=[dict(seq=1,type='message',text='DELIVERY wrong none\nsummary: bad'),
            dict(seq=2,type='turn_completed',status='completed')]
        self.assertEqual(self.cmd('assistants','X')[0]['state'],'failed')
        self.assertEqual(self.g['load']('X')['state'],'running')
        self.assertFalse(self.g['signals'](self.t))

    def test_case_insensitive_duplicate_keys(self):
        self.parent()
        alias=dict(self.one,key='ONE')
        with self.assertRaises(ValueError): self.ask(self.one,alias)
        self.assertFalse(self.children)
        self.ask(self.one)
        with self.assertRaises(ValueError): self.ask(alias)
        self.assertEqual(len(self.children),1)

    def test_live_parent_default_and_stale_rules(self):
        self.parent()
        invoke=self.a['invoke']
        root=Path.cwd()
        os.chdir(self.work)
        with patch.dict(invoke.__globals__,owner=lambda w:(root,self.t['agent'],self.t['turn'])):
            with patch('runpy.run_path',return_value=self.g):
                self.assertEqual(invoke('ask',dict(jobs=[self.one]))[0]['state'],'running')
                (root/'AGENTS.md').write_text('new rules')
                with self.assertRaisesRegex(ValueError,'rules'):invoke('ask',dict(jobs=[self.two]))
        self.assertEqual(len(self.children),1)

    def test_gap(self):
        self.parent()
        x=self.ask(self.one)[0]
        self.child_events[x['agent']]=[dict(seq=2,type='turn_completed',status='completed')]
        y=self.cmd('assistants','X')[0]
        self.assertIn('warning',y)
        self.assertNotIn('evidence',y)

if __name__=='__main__':unittest.main(verbosity=2)
