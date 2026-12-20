"""Storage regression tests with disposable Mac-style homes and no provider I/O."""
import json
import os
from pathlib import Path
import runpy
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

PKG = Path(__file__).resolve().parent


class WorkerStorage(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.base = Path(tmp.name).resolve()
        (self.base/".devspace").mkdir()
        env = patch.dict(os.environ, HOME=str(self.base), CODEX_SQLITE_HOME='/wrong')
        env.start()
        self.addCleanup(env.stop)
        self.worker = runpy.run_path(str(PKG/'codex-worker'))
        self.loop = runpy.run_path(str(PKG/'ds-loop'))
        d = self.base/'.local/share/devspace'
        d.mkdir(parents=True)
        db = sqlite3.connect(d/'devspace.sqlite')
        db.executescript("""
            CREATE TABLE local_agent_sessions(id, workspace_root, provider_session_id);
            CREATE TABLE local_agent_turns(id, turn_id, created_at, completed_at, agent_id);
            CREATE TABLE local_agent_turn_events(type, turn_row_id);
            INSERT INTO local_agent_turns VALUES (1,'turn','2026-01-01T00:00:00Z','2026-01-01T00:00:03Z','agent');
            INSERT INTO local_agent_turn_events VALUES ('tool_started',1);
        """)
        db.execute("INSERT INTO local_agent_sessions VALUES ('agent',?,'sid')", (str(Path.cwd().resolve()),))
        db.commit()
        db.close()

    def index(self, root, folder='sessions'):
        path = root/folder/'fixture.jsonl'
        path.parent.mkdir(parents=True,exist_ok=True)
        counts = dict(input_tokens=120,cached_input_tokens=80,output_tokens=10,total_tokens=130)
        event = dict(type='event_msg',payload=dict(type='token_count',info=dict(
            total_token_usage=counts,last_token_usage=counts)))
        path.write_text((json.dumps(event)+'\n')*2)
        db = sqlite3.connect(root/'state_5.sqlite')
        db.execute('CREATE TABLE threads(id,rollout_path)')
        db.execute("INSERT INTO threads VALUES ('sid',?)",(str(path),))
        db.commit()
        db.close()
        return path

    def usage(self, transport):
        t = dict(turn='turn',agent='agent',transport=transport)
        self.loop['local_usage'](t)
        return t['usage']

    def test_persistence_and_accounting(self):
        for provider,transport in [('codex','native'),('codex-ds','devspace')]:
            root, env = self.worker['isolated'](provider)
            self.assertEqual(root.stat().st_mode & 0o777, 0o700)
            self.assertEqual(env['CODEX_HOME'],env['CODEX_SQLITE_HOME'])
            self.assertEqual(Path(env['CODEX_HOME']),root)
            path = self.index(root)
            self.assertEqual(self.worker['isolated'](provider)[0],root)
            self.assertTrue(path.exists())
            u = self.usage(transport)
            self.assertEqual([u[k] for k in ('input_tokens','cached_input_tokens','output_tokens','model_calls','tool_calls')],
                             [120,80,10,1,1])
        self.assertFalse((self.base/'.codex').exists())

    def test_archived_desktop(self):
        self.index(self.base/'.codex','archived_sessions')
        self.assertEqual(self.usage('native')['input_tokens'],120)
        with self.assertRaises(ValueError):
            self.usage('devspace')

    def test_reject_foreign_rollout(self):
        self.index(self.worker['isolated']('codex')[0],'outside')
        with self.assertRaisesRegex(ValueError,'invalid worker rollout'):
            self.usage('native')

    def test_reject_linked_home(self):
        root = self.worker['isolated']('codex')[0]
        (root.parent/'codex-ds').symlink_to(root)
        with self.assertRaises(SystemExit):
            self.worker['isolated']('codex-ds')

if __name__=='__main__':
    unittest.main()
