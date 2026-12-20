"""LR4.1 acceptance tests. Real Git fixtures, disposable checkouts, simulated provider RPC."""
import contextlib,io,json,os,runpy,subprocess,sys,tempfile,unittest
from pathlib import Path
from unittest.mock import patch
PKG=Path(__file__).resolve().parent
FIX=json.loads((PKG/'test_usage.json').read_text())
def git(*args):
    return subprocess.check_output(['git',*args],text=True).strip()
def plan(i='X',**kw):
    return dict(dict(id=i,family='demo',role='diagnosis',objective='Measure latency',
                     files=[],scratch=[],protected=['protected.txt'],
                     gate={'commands':['true'],'pass':'observed','produces':[]}),**kw)
def report():
    return plan(scratch=['report.md'],gate={'commands':['test -s .scratch/X/report.md'],
                'pass':'report available','produces':['.scratch/X/report.md']})
class Tests(unittest.TestCase):
    def setUp(self):
        folder=tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.addCleanup(os.chdir,os.getcwd())
        os.chdir(folder.name)
        git('init','-q');git('config','user.name','Test');git('config','user.email','fixture@example.invalid')
        Path('docs/agents').mkdir(parents=True)
        for f in ['AGENTS.md','docs/agents/worker.md','docs/agents/orchestration.md']:
            Path(f).write_text('## LR4.2 routing override\n')
        Path('protected.txt').write_text('fixed')
        Path('.gitignore').write_text('.scratch/\n*.ignored\n')
        git('add','.');git('commit','-qm','base')
        self.g=runpy.run_path(str(PKG/'ds-loop'))['main'].__globals__
        self.requests=[]
        self.events=[]
        self.work=Path.cwd()/'.scratch/mock-worktree'
        self.out=self.work/'.scratch/X'
        self.snapshot=Path('.scratch/lr4/X/scratch')
        self.g.update(ds_json=self.rpc,checkout=lambda t:self.work)
    def rpc(self,*a):
        if a[0]=='run':
            self.requests.append(a)
            self.agent=a[a.index('--request-id')+1]
            self.branch=a[a.index('--branch')+1]
            git('clone','--quiet','--no-local','.',str(self.work))
        if a[0]=='events':return dict(agentId=self.agent,turnId='turn-a',events=self.events)
        return dict(id=self.agent,turnId='turn-a',branch=self.branch,worktree=str(self.work),status='running')
    def cmd(self,*args,obj=None):
        out=io.StringIO()
        with patch.object(sys,'argv',['ds-loop',*args]),patch.object(sys,'stdin',io.StringIO(json.dumps(obj))),contextlib.redirect_stdout(out):
            self.g['main']()
        return json.loads(out.getvalue())
    def start(self,d):
        self.cmd('plan','-',obj=d)
        return self.cmd('dispatch',d['id'])
    def finish(self):
        self.events=[dict(seq=1,type='tool_started'),dict(seq=2,type='message',text='DELIVERY X none'),
                     dict(seq=3,type='turn_completed',status='completed')]
        return next(r for r in self.cmd('status')['tasks'] if r['id']=='X')
    def write_report(self):
        self.start(report()); self.out.mkdir(parents=True)
        (self.out/'report.md').write_text('measured')
        self.finish()
        return self.cmd('review','X')
    def approve(self,v,**extra):
        return self.cmd('approve','X','-',obj=dict(dict(candidate=v['candidate'],reviewer='Claude',
            gate='pass',objective='pass',evidence='checked result'),**extra))
    def test_01_minimal(self):
        self.assertEqual(self.cmd('plan','-',obj=plan('P'))['attempt'],1)
        self.assertIn('Protocol: LR4.2',self.cmd('show','P')['prompt'])
        self.cmd('cancel','P','fixture')
        unit=dict(id='measure',outcome='measured',gate=plan()['gate'])
        self.start(plan(units=[unit,dict(unit,id='other')]))
        self.finish()
        v=self.cmd('review','X')
        with self.assertRaisesRegex(ValueError,'unresolved unit'):self.approve(v)
        self.approve(v,units={k:dict(gate='pass',objective='pass') for k in ('measure','other')})
    def test_02_undeclared(self):
        with self.assertRaisesRegex(ValueError,'undeclared'):
            self.start(dict(report(),scratch=[]))
        self.assertFalse(self.requests)
        a=plan(role='implementation',files=['source.py'])
        self.cmd('plan','-',obj=a)
        self.cmd('plan','-',obj=dict(a,id='Y',family='y'))
        self.cmd('dispatch','X')
        with self.assertRaisesRegex(ValueError,'overlapping'):self.cmd('dispatch','Y')
        with self.assertRaisesRegex(ValueError,'overlapping'):self.cmd('plan','-',obj=dict(a,id='Z',family='z'))
        self.assertEqual(len(self.requests),1)
    def test_03_scratch_only(self):
        self.write_report()
        self.assertIn('allowed',self.requests[0])
        self.assertIn('.scratch/X/',self.requests[0][-1])
        self.assertEqual(self.cmd('status')['tasks'][0]['scratch_path'],str(self.out))
    def test_04_scope(self):
        self.start(plan());self.finish()
        (self.work/'protected.txt').write_text('changed')
        (self.work/'foo.ignored').write_text('outside')
        v=self.cmd('review','X')
        self.assertEqual(v['violations'],['foo.ignored','protected.txt'])
        with self.assertRaisesRegex(ValueError,'scope'):self.approve(v)
    def test_05_snapshot(self):
        v=self.write_report()
        self.assertEqual((self.snapshot/'report.md').read_text(),'measured')
        self.assertFalse(v['patch'])
        self.approve(v)
        self.assertEqual(self.cmd('accept','X','none')['state'],'verified')
    def test_06_ceiling(self):
        for i in range(3):
            d=plan('T'+str(i),split_reason='independent probe')
            self.assertEqual(self.cmd('plan','-',obj=d)['attempt'],i+1)
        with self.assertRaisesRegex(ValueError,'family limit'):
            self.cmd('plan','-',obj=plan('T3',split_reason='extra'))
    def test_07_split(self):
        self.cmd('plan','-',obj=plan())
        with self.assertRaisesRegex(ValueError,'split_reason'):self.cmd('plan','-',obj=plan('Y'))
        self.cmd('cancel','X','not needed')
        self.assertEqual(self.cmd('plan','-',obj=plan('Y'))['attempt'],1)
    def test_08_review(self):
        v=self.write_report()
        with self.assertRaisesRegex(ValueError,'different-model'):self.approve(v,reviewer='GPT-6.3-ASTRA')
        self.approve(v)
        self.assertEqual(self.cmd('show','X')['review']['author'],'gpt-6.3-astra')
    def test_09_smoke(self):
        for i,smoke in [('X',False),('Y',True)]:
            if smoke:
                import shutil
                shutil.rmtree(self.work)
            self.events=[]
            self.start(plan(i,role='implementation',files=[i+'.py'],family=i,**({'smoke':True} if smoke else {})))
            (self.work/(i+'.py')).write_text('print(1)\n')
            self.events=[dict(seq=1,type='message',text='DELIVERY '+i+' none'),dict(seq=2,type='turn_completed',status='completed')]
            v=self.cmd('review',i)
            self.cmd('approve',i,'-',obj=dict(candidate=v['candidate'],reviewer='Claude',gate='pass',objective='pass',evidence='verified'))
            git('apply','--index',v['patch_file']);git('commit','-qm','fixture')
            r=self.cmd('accept',i,git('rev-parse','HEAD'))
            self.assertEqual(r['state'],'integrated' if smoke else 'verified')
            if smoke:self.assertEqual(self.cmd('smoke',i,'pass','smoke ok')['state'],'verified')
    def test_10_usage(self):
        self.start(plan())
        self.events=[dict(seq=1,type='tool_started'),dict(seq=2,type='turn_completed',status='failed',
                     usage=dict(input_tokens=500,cached_input_tokens=300,output_tokens=42))]
        r=self.cmd('status')['tasks'][0]['usage']
        self.assertEqual((r['input_tokens'],r['cached_input_tokens'],r['output_tokens'],r['tool_calls']),(500,300,42,1))
        self.assertIsNotNone(r['duration_s'])
        self.assertIsNone(r['model_calls'])
    def test_11_legacy_gate(self):
        for gate in (FIX['C6-UX1']['gate'],dict(commands=['true'],**{'pass':'ok'})):
            with self.assertRaises(ValueError):self.start(plan(gate=gate))
        self.assertFalse(self.requests)
        self.start(plan())
    def test_12_evidence(self):
        for name in ('../x','/tmp/x','a/../../x','a//x'):
            with self.assertRaises(ValueError):self.start(plan(scratch=[name]))
        d=report();d['scratch'].append('probes/a.gd')
        self.start(d);self.finish()
        (self.out/'probes').mkdir(parents=True)
        (self.out/'probes/a.gd').write_text('probe')
        self.assertTrue(self.cmd('review','X')['violations'])
        f=self.out/'report.md';f.symlink_to(self.work/'protected.txt')
        with self.assertRaises(ValueError):self.cmd('review','X')
        f.unlink();f.write_text('A')
        bad=self.out.parent/'other';bad.mkdir();(bad/'x').write_text('bad')
        self.assertIn('.scratch/other/x',self.cmd('review','X')['violations'])
        (bad/'x').unlink()
        v=self.cmd('review','X')
        self.assertTrue((self.snapshot/'probes/a.gd').exists())
        f.write_text('B')
        with self.assertRaises(ValueError):self.approve(v)
        f.write_text('A');(self.snapshot/'report.md').write_text('C')
        with self.assertRaises(ValueError):self.approve(v)
    def test_13_read_only(self):
        with self.assertRaises(ValueError):self.start(plan(role='support',scratch=['bad']))
        self.start(plan())
        self.assertIn('read_only',self.requests[0])
        self.assertEqual(subprocess.check_output(['sh','-c','printf "1\\n2\\n" | tail -1'],cwd=self.work),b'2\n')
        self.assertFalse((self.work/'.scratch').exists())
    def test_14_legacy(self):
        for i in (1,2):
            key='old'+str(i)
            p=Path('.scratch/lr4')/key;p.mkdir(parents=True)
            (p/'state.json').write_text(json.dumps(dict(id=key,attempt=i,base='base',state='failed',updated='then',
                      family='demo',provider='codex',plan=dict(files=[]))))
        self.start(plan(split_reason='retry'))
        for _ in range(2):
            rows=self.cmd('bootstrap')['tasks']
            self.assertEqual(next(t['attempt'] for t in rows if t['id']=='X'),3)
        with self.assertRaises(ValueError):self.cmd('dispatch','X')
        self.assertEqual(len(self.requests),1)
    def test_15_metering(self):
        for name,expect in [('C6-R3',(23,32,1094733)),('C6-UX1',(28,13,441710))]:
            fx=FIX[name]
            rows=[dict(type='event_msg',payload=dict(type='token_count',info=dict(total_token_usage=dict(total_tokens=t),
                     last_token_usage=dict(input_tokens=i,cached_input_tokens=c,output_tokens=o)))) for t,i,c,o in fx['tokens']]
            u=self.g['metered'](rows+[rows[-1]],[dict(type=e) for e in fx['events']])
            self.assertEqual((u['tool_calls'],u['model_calls'],u['input_tokens']),expect)
        self.start(plan())
        self.assertIsNone(self.finish()['usage']['input_tokens'])
if __name__=='__main__':unittest.main(verbosity=2)
