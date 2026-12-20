"""Disposable LR4 transport contract tests. No workers or network."""
import os,subprocess as sp,json,runpy,tempfile
from pathlib import Path
pkg=Path(__file__).resolve().parent
def git(*args):return sp.check_output(['git',*args],text=True).strip()
def reject(fn,*args):
    try:fn(*args)
    except ValueError:return
    raise AssertionError('unexpected approval')
with tempfile.TemporaryDirectory() as tmp:
    os.chdir(tmp)
    git('init','-q')
    git('config','user.name','Fixture')
    git('config','user.email','test@invalid.test')
    Path('docs/agents').mkdir(parents=True)
    Path('.gitignore').write_text('.scratch/\n')
    for f in ['AGENTS.md','docs/agents/worker.md','docs/agents/orchestration.md']:
        Path(f).write_text('## LR4.3 routing override\n')
    git('add','.');git('commit','-qm','base')
    m=runpy.run_path(str(pkg/'ds-loop'))
    g=m['launch'].__globals__
    d=json.loads((pkg/'example.json').read_text())
    d.update(id='N1',files=['code.py'],model='gpt-6.3-astra',effort='low')
    for role in ('implementation','ui','test','optimization','diagnosis','language'):
        m['validate'](dict(d,role=role,files=[]))
    reject(m['validate'],dict(d,transport='unknown'))
    reject(m['validate'],dict(d,effort='unknown'))
    reject(m['validate'],dict(d,role='support'))
    reject(m['validate'],dict(d,files=['scripts/ui/foo.gd']))
    reject(m['validate'],dict(d,role='ui',files=['tests/goldens/new']))
    with m['locked']():m['plan'](d)
    t=m['load']('N1')
    assert t['transport']=='native' and 'lr4-signals' not in t['prompt']
    m['verify'](t)
    reject(m['verify'],dict(t,transport='cli'))
    reject(m['checkout'],dict(t,worktree=str(Path.cwd())))
    # Isolate routing and cursor handling from actual worktree creation.
    work=Path.cwd()/'.scratch/mock-clone'
    git('clone','-q','--no-local','.',str(work))
    g['checkout']=lambda t:work
    calls=[];events=[]
    def rpc(*a):
        calls.append(a)
        if a[0]=='events':return dict(agentId=t['agent'],turnId='turn1',events=events)
        return dict(id=t['agent'],turnId='turn1',branch=t['branch'],worktree=str(Path.cwd()),status='running')
    g['ds_json']=rpc
    m['launch'](t)
    assert 'allowed' in calls[0] and '--worktree' in calls[0] and 'low' in calls[0]
    events.append(dict(seq=1,type='message',text='DECISION N1 approve?'))
    m['sync_native']();m['sync_native']()
    assert m['pending'](t)==['DECISION N1 approve?']
    assert len((m['folder']('N1')/'messages.jsonl').read_text().splitlines())==1
    events.extend([dict(seq=2,type='message',text='DELIVERY N1 none'),dict(seq=3,type='turn_completed',status='completed')])
    m['sync_native']()
    assert m['load']('N1')['state']=='delivered'
    assert len([a for a in calls if a[0]=='run'])==1
    (work/'bad.py').write_text('x')
    assert m['inspect'](t)['violations']==['bad.py']
    (work/'bad.py').unlink()
    t.update(seq=1);m['save'](t,'running')
    events[-1]['droppedEvents']=1
    m['sync_native']()
    assert m['load']('N1')['state']=='failed'
    m['save'](t,'running');events.pop(1)
    m['sync_native']()
    assert m['load']('N1')['warning'].startswith('event gap')
    assert len([a for a in calls if a[0]=='run'])==1
    print('native contract tests PASS')
