"""Local fixture only. Never resolve or call a real provider."""
import os, subprocess as sp, tempfile, json, pathlib, sys, runpy, shutil
P=pathlib.Path
src=P(__file__).resolve().parent
cli=src/'ds-loop'
checks=[]
def test(name,val):
    assert val,name
    checks.append(name)
def git(*args):
    return sp.check_output(['git',*args],text=True).strip()
def invoke(*args,obj=None,ok=True):
    r=sp.run([str(cli),*args],input=json.dumps(obj),text=True,capture_output=True)
    assert (r.returncode==0)==ok,(args,r.stdout[:400],r.stderr[:500])
    return json.loads(r.stdout) if ok else r.stderr
def simulate(t):
    p=P('.scratch/lr4')/t['id']
    runner=mod['run_codex'].__globals__
    # Exercise the clone, patch and parser with recorded JSON shapes, no worker.
    original=sp.Popen
    class Fixture:
        def __init__(self,*a,**kw):
            import io
            self.stdin=io.StringIO()
            self.stdout=iter(map(json.dumps,[
              {'type':'thread.started','thread_id':'fixture-id'},
              {'type':'item.completed','item':{'type':'agent_message','text':'FINDING A1 confirmed'}},
              {'type':'item.completed','item':{'type':'agent_message','text':'DECISION A1\nQuestion: use substitute?'}},
              {'type':'item.completed','item':{'type':'agent_message','text':'DELIVERY A1 none'}}]))
            w=kw['cwd']
            (w/'src/parser.py').write_text('changed\n')
            (w/'tests/test_blank.py').write_text('regression\n')
        def __enter__(self):return self
        def __exit__(self,*args):pass
        def wait(self):return 0
    def fake(cmd,*args,**kwargs):
        if cmd[0]=='fixture':return Fixture(cmd,*args,**kwargs)
        assert cmd[0]=='git',cmd
        return original(cmd,*args,**kwargs)
    sp.Popen=fake
    old=runner['executable']
    runner['executable']=lambda:'fixture'
    try: mod['run_codex'](t)
    finally:sp.Popen=original;runner['executable']=old
with tempfile.TemporaryDirectory() as tmp:
    os.chdir(tmp)
    git('init','-q');git('config','user.name','LR Fixture');git('config','user.email','lr@invalid.test')
    for s in ['docs/agents','tests','src']:P(s).mkdir(parents=True)
    for s in ['docs/agents/orchestration.md','AGENTS.md','docs/agents/worker.md']:P(s).write_text('## LR4.2 routing override\n')
    P('.gitignore').write_text('.scratch/\n')
    P('src/parser.py').write_text('original\n')
    P('tests/test_valid.py').write_text('protected\n')
    git('add','.');git('commit','-qm','fixture')
    mod=runpy.run_path(str(cli))
    d=json.loads((src/'example.json').read_text());d['id']='A1';d['transport']='cli';d['smoke']=True
    test('bootstrap',not invoke('bootstrap')['blocked_rules'])
    for update in [dict(role='support'),dict(files=['scenes/a']),dict(files=['tests/test_valid.py']),dict(prior_attempts=3),dict(id='../A'),dict(units=[{}]),dict(gate='')]:
        test(str(update),invoke('plan','-',obj=dict(d,**update),ok=False))
    test('plan',invoke('plan','-',obj=d)['provider']=='codex')
    test('duplicate',invoke('plan','-',obj=d,ok=False))
    old=P('AGENTS.md').read_text();P('AGENTS.md').write_text(old+'dirty')
    test('rule block','uncommitted' in invoke('dispatch','A1',ok=False))
    P('AGENTS.md').write_text(old)
    queue=invoke('dispatch','A1')
    test('queue',queue['state']=='queued')
    test('repeat dispatch',invoke('dispatch','A1',ok=False))
    test('wrong digest',invoke('run','A1','invalid',ok=False))
    mod['run'].__globals__['run_codex']=simulate
    mod['run']('A1',queue['run_from_main_checkout'][-1])
    test('delivery',invoke('status')['tasks'][0]['state']=='delivered')
    test('decision',len(invoke('pending')['A1'])==1)
    test('pending blocks approval','pending' in invoke('approve','A1','-',obj={},ok=False))
    invoke('answer','A1','1','Preserve original gate')
    test('inbox','Preserve original' in P('.scratch/inbox/A1.md').read_text() and not invoke('pending'))
    x=P('.scratch/lr4/A1/checkout/tests/test_valid.py');x.write_text('tamper')
    test('protected',invoke('review','A1')['violations']==['tests/test_valid.py'])
    x.write_text('protected\n')
    v=invoke('review','A1')
    test('diff',len(v['changed'])==2 and not v['violations'])
    r=json.loads((src/'review-example.json').read_text());r.update(candidate=v['candidate'],reviewer='gpt-6.3-astra',evidence='verified candidate',answer_evidence='answer applied')
    test('same model','different-model' in invoke('approve','A1','-',obj=r,ok=False))
    r['reviewer']='independent'
    test('approval',invoke('approve','A1','-',obj=r)['state']=='approved')
    test('wrong SHA',invoke('accept','A1',git('rev-parse','HEAD'),ok=False))
    git('apply','--index',v['patch_file']);git('commit','-qm','candidate')
    test('integrated',invoke('accept','A1',git('rev-parse','HEAD'))['state']=='integrated')
    test('smoke',invoke('smoke','A1','pass','log')['state']=='verified')
    invoke('audit','A1','-',obj=dict(id='parse',reviewer='independent',evidence='fixture',delegable=True))
    test('audit',P('.devspace/loop-audits.jsonl').exists())
    print(len(checks),'checks passed')
    # No actual providers are contacted. Use a disposable git checkout and
    # synthetic output while a second CLI instance handles the web commands.
    g=mod['serve'].__globals__
    def fake_codex(t):
        id=t['id']
        test('correct pickup',id=='L1')
        fresh=invoke('bootstrap')
        test('bootstrap while busy',fresh['runner']['busy']==id)
        test('running after reload',invoke('show',id)['state']=='running')
        try: g['serve']('family',1,1)
        except ValueError as e: test('second runner rejected','another runner' in str(e))
        else:raise AssertionError('concurrent lease')
        g['message'](t,'FINDING L1 confirmed\nClaim: base measured 34ms')
        g['message'](t,'DECISION L1\nQuestion: change the threshold?')
        test('live pending',invoke('pending')['L1']['1'].startswith('DECISION L1'))
        invoke('answer',id,'1','Retain 28.6 ms. CODE-17')
        test('receipt from absolute inbox','CODE-17' in g['inbox'](id).read_text())
        test('pending cleared after restart',not invoke('pending'))
        g['message'](t,'DELIVERY L1 none\nUnmet 34 ms, CODE-17 applied.')
    def fixture(id,family):
        return dict(d,id=id,family=family,files=[],smoke=False,split_reason='independent fixture')
    def fake_dispatch(seconds):
        test('runner idle',invoke('status')['runner']['accepting'])
        invoke('plan','-',obj=fixture('B1','other'))
        test('different family',not invoke('dispatch','B1')['local_pickup'])
        invoke('plan','-',obj=dict(fixture('S1','family'),role='support',transport='devspace'))
        test('support excluded',not g['can_pick'](g['load']('S1'),g['runner_status']()))
        invoke('plan','-',obj=fixture('L1','family'))
        r=invoke('dispatch','L1')
        test('automatic pickup',r['local_pickup'] and r['run_from_main_checkout'] is None)
        invoke('plan','-',obj=fixture('L2','family'))
        test('limit',not invoke('dispatch','L2')['local_pickup'])
        g['time'].sleep=lambda _: (_ for _ in ()).throw(AssertionError('no job selected'))
    g['readiness']=lambda: {'codex_login_available_here':True}
    g['run_codex']=fake_codex
    old_sleep=g['time'].sleep
    g['time'].sleep=fake_dispatch
    try:g['serve']('family',1,1)
    finally:g['time'].sleep=old_sleep
    test('lease released',invoke('bootstrap')['runner'] is None)
    test('pickup ended',invoke('show','L1')['state']=='delivered')
    test('queue preserved',invoke('show','L2')['state']=='queued')
    test('preexisting queue excluded',not g['next_job'](dict(accepting=True,session='future',family='family',rules=g['revision'](),head=git('rev-parse','HEAD'),expires=10**11)))
    g['readiness']=lambda: {'codex_login_available_here':False}
    try:g['serve']('family',2,1)
    except ValueError as e:test('no auth', 'signed-in' in str(e))
    else:raise AssertionError('missing auth check')
    test('support read only',not g['writable'](g['load']('S1')['plan']))
    test('support runner blocked','CLI fallback' in invoke('run','S1',g['load']('S1')['seal'],ok=False))
    def fail(t):raise ValueError('synthetic interruption')
    g['run_codex']=fail
    try:g['run']('L2',g['load']('L2')['seal'])
    except ValueError as e:test('failed turn retained',str(e)=='synthetic interruption')
    test('failure recovered after bootstrap','L2' in invoke('bootstrap')['unresolved'])
    print(len(checks),'total offline checks passed')
