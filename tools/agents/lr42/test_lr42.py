"""Nine LR4.2 acceptance cases. Disposable Git repositories and simulated DevSpace RPC."""
import unittest, json, shutil
from pathlib import Path
import test_lr41 as fixtures
from test_lr41 import git, plan

class LR42(unittest.TestCase):
    setUp=fixtures.Tests.setUp
    cmd=fixtures.Tests.cmd
    start=fixtures.Tests.start
    approve=fixtures.Tests.approve
    def rpc(self,*a):
        if a[0]=='targets':
            return dict(targets=[dict(name='ds-explorer',provider='codex-ds',model='deepseek-v4.1-flash')])
        if a[0]=='run': self.support=a[1]=='ds-explorer'
        if self.support:
            if a[0]=='run':
                self.requests.append(a)
                self.agent=a[a.index('--request-id')+1]
            if a[0]=='events':return dict(agentId=self.agent,turnId='turn-s',events=self.events)
            return dict(id=self.agent,turnId='turn-s',status='running')
        return fixtures.Tests.rpc(self,*a)
    def scout(self):
        d=plan(role='support')
        del d['gate']
        return self.start(d)
    def complete(self,i='X',tail=''):
        self.events+=[dict(seq=len(self.events)+1,type='message',text='DELIVERY '+i+' none'+tail),
                      dict(seq=len(self.events)+2,type='turn_completed',status='completed')]
        return self.cmd('review',i)
    def test_01_async(self):
        r=self.scout()
        self.assertEqual((r['transport'],r['agent'],r['turn']),('devspace',self.agent,'turn-s'))
        self.events=[dict(seq=1,type='message',text='FINDING X confirmed'),dict(seq=2,type='message',text='DECISION X which?')]
        row=self.cmd('bootstrap')['tasks'][0]
        self.assertEqual(row['state'],'running')
        self.assertTrue(row['findings'])
        self.assertIn('X',self.cmd('pending'))
        self.cmd('answer','X','1','Use base')
        v=self.complete(tail='\nsummary: Used base.')
        self.assertFalse(v['patch'])
        self.assertIn('DELIVERY X',self.cmd('status')['tasks'][0]['delivery'])
        self.assertEqual(len(self.requests),1)
        self.cmd('approve','X','-',obj=dict(candidate=v['candidate'],reviewer='Claude',evidence='checked',answer_evidence='Used base',objective='pass'))
        self.assertEqual(self.cmd('accept','X','none')['state'],'verified')
    def test_02_read_only(self):
        for bad in (dict(files=['a']),dict(scratch=['x']),dict(transport='support'),dict(transport='cli')):
            with self.assertRaises(ValueError):self.start(plan(role='support',**bad))
        self.scout()
        a=self.requests[0]
        self.assertEqual(a[:4],('run','ds-explorer','--write-mode','read_only'))
        self.assertFalse(set(a)&{'--worktree','--branch','full_access','allowed'})
        self.events=[dict(seq=1,type='turn_completed',status='completed')]
        self.assertEqual(self.cmd('status')['tasks'][0]['state'],'failed')
    def test_03_codex(self):
        r=self.start(plan(role='implementation',files=['a']))
        self.assertEqual(r['transport'],'native')
        self.assertEqual(self.requests[0][:2],('run','codex'))
        self.assertIn('--worktree',self.requests[0])
        self.assertIn('allowed',self.requests[0])
    def test_04_hints(self):
        for i,items in enumerate([['report.md'],['probe.gd'],['report.md','probe.gd']]):
            r=self.cmd('plan','-',obj=plan('D'+str(i),scratch=items,family='d'+str(i)))
            self.assertEqual('hint' in r,i==0)
            self.assertEqual('collection_hint' in r,i==2)
            self.assertEqual(r['provider'],'codex')
    def test_05_environment(self):
        f=Path('docs/agents/env-facts.md')
        f.write_text('fact A')
        self.cmd('plan','-',obj=plan())
        f.write_text('fact B')
        self.assertFalse(self.cmd('status')['blocked_rules'])
        self.cmd('dispatch','X')
        self.assertIn('Known environment:\nfact A',self.requests[0][-1])
        self.assertNotIn('fact B',self.requests[0][-1])
    def test_06_override(self):
        self.start(plan())
        v=self.complete(tail='\ngAtE: FAIL\n624 assertions')
        with self.assertRaisesRegex(ValueError,'gate_override'):self.approve(v)
        reason='624 verified against this base. Rerun after R3b.'
        self.approve(v,gate_override=reason)
        self.assertEqual(self.cmd('status')['tasks'][0]['gate_override'],reason)
    def pair(self,changed):
        base=git('rev-parse','HEAD')
        for i in ('A','B'):
            if self.work.exists():shutil.rmtree(self.work)
            self.events=[]
            self.start(plan(i,role='implementation',files=[i+'.py'],family=i))
            (self.work/(i+'.py')).write_text('x = 1\n')
            v=self.complete(i)
            self.cmd('approve',i,'-',obj=dict(candidate=v['candidate'],reviewer='Claude',gate='pass',objective='pass',evidence='checked'))
        git('branch','side',base)
        main=git('branch','--show-current')
        def apply(i):
            git('apply','--index','.scratch/lr4/'+i+'/candidate.patch')
            git('commit','-qm',i)
        apply('A')
        first=git('rev-parse','HEAD')
        self.assertEqual(self.cmd('accept','A',first)['state'],'verified')
        git('checkout','-q','side')
        apply('B')
        git('checkout','-q',main)
        git('merge','--no-ff','--no-commit','side')
        if changed:
            Path('B.py').write_text('x = 2\n')
            git('add','B.py')
        git('commit','-qm','merge B')
        return first,git('rev-parse','HEAD')
    def test_07_rebased(self):
        first,sha=self.pair(False)
        self.assertEqual(self.cmd('accept','B',sha)['state'],'integrated')
        t=self.cmd('show','B')
        self.assertEqual((t['integration'],t['onto']),('rebased',first))
        self.assertEqual(self.cmd('smoke','B','pass','gate passed on '+sha)['state'],'verified')
    def test_08_changed(self):
        _,sha=self.pair(True)
        with self.assertRaisesRegex(ValueError,'patch changed during integration'):self.cmd('accept','B',sha)
        self.assertEqual(self.cmd('show','B')['state'],'approved')
    def test_09_cli(self):
        self.scout()
        with self.assertRaisesRegex(ValueError,'CLI fallback'):self.cmd('run','X',self.g['load']('X')['seal'])
        self.complete()
        r=self.start(plan('Y',transport='cli'))
        self.assertEqual(r['state'],'queued')
        self.g['readiness']=lambda:dict(codex_login_available_here=True)
        self.g['run_codex']=lambda t:self.g['message'](t,'DELIVERY Y none')
        self.g['run']('Y',r['run_from_main_checkout'][-1])
        self.assertEqual(self.g['load']('Y')['state'],'delivered')
if __name__=='__main__':unittest.main(verbosity=2)
