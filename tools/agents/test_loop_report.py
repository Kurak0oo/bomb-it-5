"""Unit checks for the loop report's event, ledger and merge-time logic.

    python3 -m unittest tools/agents/test_loop_report.py -v
"""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))

import loop_report


FIXTURES = Path(__file__).resolve().parent / "fixtures"
REPO = Path(__file__).resolve().parents[2]


def utc(text):
    return loop_report.parse_time(text)


def row_for(agent):
    return loop_report.parse_ledger((FIXTURES / "ledger.md").read_text())["agt_" + agent]


class FixtureTurns(unittest.TestCase):
    def turn(self, agent):
        doc = json.loads((FIXTURES / ("agt_%s.json" % agent)).read_text())
        return loop_report.parse_events(doc)

    def turn_with_show(self, agent):
        doc = json.loads((FIXTURES / ("agt_%s.json" % agent)).read_text())
        response = json.loads(
            (FIXTURES / ("agt_%s.show.json" % agent)).read_text())["response"]
        return loop_report.parse_events(doc, response)

    def test_hs1f_fixture(self):
        turn = self.turn("f1958028")
        self.assertEqual(turn.tool_calls, 130)
        self.assertEqual(turn.messages[-1].kind, "report")
        self.assertEqual(sum(m.kind == "narration" for m in turn.messages), 4)
        report = loop_report.report_row(turn, row_for("f1958028"), None, None)
        self.assertEqual(report["turn_min"], 43.8)

    def test_hs2c_fixture(self):
        turn = self.turn("ddf8e863")
        self.assertEqual(turn.tool_calls, 213)
        self.assertEqual(sum(m.kind == "narration" for m in turn.messages), 0)
        report = loop_report.report_row(turn, row_for("ddf8e863"), None, None)
        self.assertEqual(report["turn_min"], 132.9)

    def test_hc1_late_findings_from_show(self):
        turn = self.turn_with_show("25abb267")
        self.assertTrue(turn.report_full)
        self.assertEqual(len(turn.report_text), 13718)
        report = loop_report.report_row(turn, loop_report.Row(id="HC1"), None, None)
        self.assertEqual(report["report_chars"], 13718)
        self.assertTrue(report["report_full"])
        self.assertEqual(report["findings_late"], 2)
        self.assertEqual(
            [label for label, _ in loop_report.late_findings(turn.report_text)],
            ["confirmed", "hypothesis"])
        self.assertEqual(report["findings"], [])
        self.assertTrue(report["delivery"])

    def test_du1_late_findings_from_show(self):
        turn = self.turn_with_show("4c8c649e")
        self.assertTrue(turn.report_full)
        report = loop_report.report_row(turn, loop_report.Row(id="DU1"), None, None)
        self.assertEqual(report["report_chars"], 3861)
        self.assertTrue(report["report_full"])
        self.assertEqual(report["findings_late"], 2)
        self.assertEqual(
            [label for label, _ in loop_report.late_findings(turn.report_text)],
            ["confirmed", "confirmed"])

    def test_hs2c_without_show_keeps_the_cut_report(self):
        turn = self.turn("ddf8e863")
        self.assertFalse(turn.report_full)
        report = loop_report.report_row(turn, row_for("ddf8e863"), None, None)
        self.assertEqual(report["report_chars"], 2000)
        self.assertFalse(report["report_full"])
        self.assertEqual(report["findings_late"], 0)


class MergeTime(unittest.TestCase):
    def test_fixture_history_merge_commits(self):
        first = loop_report.merge_time(REPO, "02f250b")
        self.assertIsNotNone(first, "repo history lacks 02f250b; expected the fixture merge c9b634e")
        self.assertEqual(first, utc("2026-12-07T18:45:49-05:00"))
        second = loop_report.merge_time(REPO, "ea11c4a")
        self.assertIsNotNone(second, "repo history lacks ea11c4a; expected the fixture merge f5fbf0c")
        self.assertEqual(second, utc("2026-12-08T09:37:06-05:00"))

    def test_fixture_report_to_merge(self):
        ledger = loop_report.parse_ledger((FIXTURES / "ledger.md").read_text())
        for agent, sha, expected in (("agt_f1958028", "02f250b", 1.1),
                                     ("agt_ddf8e863", "ea11c4a", 33.2)):
            doc = json.loads((FIXTURES / (agent + ".json")).read_text())
            turn = loop_report.parse_events(doc)
            merged = loop_report.merge_time(REPO, sha)
            self.assertIsNotNone(merged, "repo history lacks %s" % sha)
            report = loop_report.report_row(turn, ledger[agent], merged, None)
            self.assertEqual(report["report_to_merge_min"], expected)

    def test_real_history_merge_edges(self):
        self.assertIsNone(loop_report.merge_time(REPO, "bdaa783"))
        third = loop_report.merge_time(REPO, "c80d904")
        self.assertIsNotNone(third, "repo history lacks c80d904; expected the merge 87f96d7")
        self.assertEqual(third, utc("2026-12-07T21:03:39Z"))

    def test_temporary_repo_no_ff_merge(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            git = ["git", "-C", str(repo)]
            subprocess.run(git + ["init", "-q"], check=True)
            subprocess.run(git + ["config", "user.email", "test@example.com"], check=True)
            subprocess.run(git + ["config", "user.name", "Test"], check=True)
            main = subprocess.run(git + ["branch", "--show-current"], check=True,
                                  capture_output=True, text=True).stdout.strip()
            (repo / "base.txt").write_text("base\n")
            subprocess.run(git + ["add", "."], check=True)
            subprocess.run(git + ["commit", "-q", "-m", "base"], check=True)
            subprocess.run(git + ["checkout", "-q", "-b", "feature"], check=True)
            (repo / "feature.txt").write_text("feature\n")
            subprocess.run(git + ["add", "."], check=True)
            subprocess.run(git + ["commit", "-q", "-m", "feature"], check=True)
            feature = subprocess.run(git + ["rev-parse", "HEAD"], check=True,
                                     capture_output=True, text=True).stdout.strip()
            subprocess.run(git + ["checkout", "-q", main], check=True)
            subprocess.run(git + ["merge", "-q", "--no-ff", "-m", "merge feature", "feature"], check=True)
            expected = subprocess.run(git + ["show", "-s", "--format=%cI", "HEAD"], check=True,
                                      capture_output=True, text=True).stdout.strip()
            self.assertEqual(loop_report.merge_time(repo, feature), utc(expected))

            subprocess.run(git + ["checkout", "-q", "-b", "side"], check=True)
            (repo / "side.txt").write_text("side\n")
            subprocess.run(git + ["add", "."], check=True)
            subprocess.run(git + ["commit", "-q", "-m", "side"], check=True)
            unmerged = subprocess.run(git + ["rev-parse", "HEAD"], check=True,
                                      capture_output=True, text=True).stdout.strip()
            subprocess.run(git + ["checkout", "-q", main], check=True)
            (repo / "later.txt").write_text("later\n")
            subprocess.run(git + ["add", "."], check=True)
            subprocess.run(git + ["commit", "-q", "-m", "later"], check=True)
            self.assertIsNone(loop_report.merge_time(repo, unmerged))

            direct = subprocess.run(git + ["rev-parse", "HEAD"], check=True,
                                    capture_output=True, text=True).stdout.strip()
            subprocess.run(git + ["checkout", "-q", "-b", "other"], check=True)
            (repo / "other.txt").write_text("other\n")
            subprocess.run(git + ["add", "."], check=True)
            subprocess.run(git + ["commit", "-q", "-m", "other"], check=True)
            subprocess.run(git + ["checkout", "-q", main], check=True)
            subprocess.run(git + ["merge", "-q", "--no-ff", "-m", "merge other", "other"], check=True)
            self.assertIsNone(loop_report.merge_time(repo, direct))


class Classify(unittest.TestCase):
    def test_typed_first_words(self):
        self.assertEqual(loop_report.classify("FINDING LR1 confirmed\nClaim: x", False),
                         ("FINDING", "confirmed"))
        self.assertEqual(loop_report.classify("FINDING LR1 hypothesis", False),
                         ("FINDING", "hypothesis"))
        self.assertEqual(loop_report.classify("DECISION LR1\nQuestion: x", False),
                         ("DECISION", ""))
        self.assertEqual(loop_report.classify("DELIVERY LR1 abc1234", True),
                         ("DELIVERY", ""))


class LateFindings(unittest.TestCase):
    def test_markdown_prefixed_findings_match(self):
        self.assertEqual(loop_report.late_findings("## FINDING X confirmed"),
                         [("confirmed", "FINDING X confirmed")])
        self.assertEqual(loop_report.late_findings("- **FINDING X hypothesis**"),
                         [("hypothesis", "FINDING X hypothesis**")])

    def test_mentions_and_summary_lines_do_not_match(self):
        self.assertEqual(loop_report.late_findings("...see the FINDING below)"), [])
        self.assertEqual(
            loop_report.late_findings("Findings: FINDING X confirmed — x"), [])


class FullReport(unittest.TestCase):
    def test_tail_found(self):
        last = "DELIVERY T1 abc1234\n## FINDING X confirmed\n" + "z" * 50
        self.assertEqual(loop_report.full_report(last, "earlier\n" + last), last)

    def test_tail_not_found(self):
        last = "DELIVERY T1 abc1234\nline two"
        self.assertEqual(loop_report.full_report(last, "something else"), last)

    def test_no_response_returns_last_text(self):
        self.assertEqual(loop_report.full_report("x", None), "x")
        self.assertEqual(loop_report.full_report("x", ""), "x")


class SyntheticTurn(unittest.TestCase):
    def test_decision_latency(self):
        doc = {
            "agentId": "agt_test0001",
            "turnId": "trn_test",
            "events": [
                {"type": "turn_started", "seq": 1, "at": "2026-12-01T00:00:00.000Z"},
                {"type": "message", "seq": 2, "at": "2026-12-01T00:10:00.000Z",
                 "text": "DECISION LR1\nQuestion: x\nDefault: A"},
                {"type": "tool_started", "seq": 3, "at": "2026-12-01T00:12:00.000Z",
                 "summary": "bash"},
                {"type": "turn_completed", "seq": 4, "at": "2026-12-01T00:20:00.000Z"},
            ],
        }
        turn = loop_report.parse_events(doc)
        report = loop_report.report_row(
            turn, loop_report.Row(id="LR1"), None, utc("2026-12-01T00:15:00.000Z"))
        self.assertEqual(report["idle_after_decision_min"], 2.0)
        self.assertEqual(report["answer_after_decision_min"], 5.0)

    def test_finding_message_then_delivery_summary_is_not_late(self):
        doc = {
            "agentId": "agt_test0002",
            "turnId": "trn_late",
            "events": [
                {"type": "turn_started", "seq": 1, "at": "2026-12-01T00:00:00.000Z"},
                {"type": "message", "seq": 2, "at": "2026-12-01T00:05:00.000Z",
                 "text": "FINDING T1 confirmed\nClaim: x"},
                {"type": "message", "seq": 3, "at": "2026-12-01T00:20:00.000Z",
                 "text": "DELIVERY T1 abc1234\nFindings: FINDING T1 confirmed — x\n"
                         "summary: done"},
                {"type": "turn_completed", "seq": 4, "at": "2026-12-01T00:25:00.000Z"},
            ],
        }
        turn = loop_report.parse_events(doc)
        report = loop_report.report_row(turn, loop_report.Row(id="T1"), None, None)
        self.assertEqual(report["findings"], ["5.0m confirmed"])
        self.assertEqual(report["findings_late"], 0)
        self.assertFalse(report["report_full"])
        self.assertEqual(report["report_chars"], len(turn.messages[-1].text))


class ParseLedger(unittest.TestCase):
    def test_two_tables_with_and_without_family(self):
        text = """
# Ledger: test

| id | task | status | attempts | failure | agent | verified |
|----|------|--------|----------|---------|-------|----------|
| A1 | one | done | 1 | | agt_aaaa | abc1234 green |

| id | family | task | status | attempts | failure | agent | verified |
|----|--------|------|--------|----------|---------|-------|----------|
| B2 | fam | two | done | 2 | | agt_bbbb | def5678 red |
"""
        rows = loop_report.parse_ledger(text)
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows["agt_aaaa"].family, "")
        self.assertEqual(rows["agt_aaaa"].status, "done")
        self.assertEqual(rows["agt_aaaa"].attempts, "1")
        self.assertEqual(rows["agt_aaaa"].failure, "")
        self.assertEqual(rows["agt_aaaa"].sha, "abc1234")
        self.assertEqual(rows["agt_bbbb"].family, "fam")
        self.assertEqual(rows["agt_bbbb"].sha, "def5678")

    def test_note_line_between_rows_keeps_the_table_columns(self):
        text = """
| id | task | status | attempts | failure | agent | verified |
|----|------|--------|----------|---------|-------|----------|
| A1 | one | done | 1 | | agt_aaaa | abc1234 green |
Rule (owner, 2026-11-19): a note line inside the table, not a row.
Redirect 25: another note line.
| A2 | two | red | 2 | brief | agt_bbbb | def5678 red |
"""
        rows = loop_report.parse_ledger(text)
        self.assertEqual(len(rows), 2)
        self.assertEqual(rows["agt_aaaa"].sha, "abc1234")
        self.assertEqual(rows["agt_bbbb"].status, "red")
        self.assertEqual(rows["agt_bbbb"].attempts, "2")
        self.assertEqual(rows["agt_bbbb"].failure, "brief")
        self.assertEqual(rows["agt_bbbb"].family, "")

    def test_note_line_then_new_header_uses_new_columns(self):
        text = """
| id | task | status | attempts | failure | agent | verified |
|----|------|--------|----------|---------|-------|----------|
| A1 | one | done | 1 | | agt_aaaa | abc1234 green |
close7: a note line before the next header.
| id | family | task | status | attempts | failure | agent | verified |
|----|--------|------|--------|----------|---------|-------|----------|
| B2 | fam | two | done | 2 | | agt_bbbb | def5678 red |
"""
        rows = loop_report.parse_ledger(text)
        self.assertEqual(rows["agt_aaaa"].family, "")
        self.assertEqual(rows["agt_bbbb"].family, "fam")
        self.assertEqual(rows["agt_bbbb"].id, "B2")

    def test_fixture_rows(self):
        rows = loop_report.parse_ledger((FIXTURES / "ledger.md").read_text())
        self.assertEqual(rows["agt_f1958028"].family, "")
        self.assertEqual(rows["agt_f1958028"].sha, "02f250b")
        self.assertEqual(rows["agt_ddf8e863"].sha, "ea11c4a")


class Cli(unittest.TestCase):
    def run_cli(self, *args):
        return subprocess.run(
            [sys.executable, str(Path(loop_report.__file__))] + list(args),
            cwd=str(REPO), capture_output=True, text=True)

    def test_fixture_json_rows_in_start_order(self):
        with tempfile.TemporaryDirectory() as inbox:
            done = self.run_cli(
                "--events-dir", str(FIXTURES),
                "--ledger", str(FIXTURES / "ledger.md"),
                "--inbox", inbox,
                "--json", "agt_f1958028", "agt_ddf8e863")
        self.assertEqual(done.returncode, 0, done.stderr)
        rows = json.loads(done.stdout)
        self.assertEqual(len(rows), 2)
        self.assertEqual([r["agent"] for r in rows], ["agt_f1958028", "agt_ddf8e863"])
        self.assertEqual(rows[0]["turn_min"], 43.8)
        self.assertEqual(rows[0]["report_to_merge_min"], 1.1)
        self.assertEqual(rows[1]["turn_min"], 132.9)
        self.assertEqual(rows[1]["report_to_merge_min"], 33.2)

    def test_late_columns_json(self):
        with tempfile.TemporaryDirectory() as inbox:
            done = self.run_cli(
                "--events-dir", str(FIXTURES),
                "--ledger", str(FIXTURES / "ledger.md"),
                "--inbox", inbox,
                "--json", "agt_25abb267", "agt_4c8c649e", "agt_ddf8e863")
        self.assertEqual(done.returncode, 0, done.stderr)
        rows = {row["agent"]: row for row in json.loads(done.stdout)}
        self.assertEqual(len(rows), 3)
        self.assertEqual(rows["agt_25abb267"]["report_chars"], 13718)
        self.assertEqual(rows["agt_25abb267"]["findings_late"], 2)
        self.assertTrue(rows["agt_25abb267"]["report_full"])
        self.assertEqual(rows["agt_4c8c649e"]["report_chars"], 3861)
        self.assertEqual(rows["agt_4c8c649e"]["findings_late"], 2)
        self.assertTrue(rows["agt_4c8c649e"]["report_full"])
        self.assertEqual(rows["agt_ddf8e863"]["report_chars"], 2000)
        self.assertEqual(rows["agt_ddf8e863"]["findings_late"], 0)
        self.assertFalse(rows["agt_ddf8e863"]["report_full"])
        self.assertEqual(len(rows["agt_25abb267"]["late_findings"]), 2)

    def test_markdown_header_positions(self):
        with tempfile.TemporaryDirectory() as inbox:
            done = self.run_cli(
                "--events-dir", str(FIXTURES),
                "--ledger", str(FIXTURES / "ledger.md"),
                "--inbox", inbox,
                "agt_25abb267", "agt_4c8c649e", "agt_ddf8e863")
        self.assertEqual(done.returncode, 0, done.stderr)
        header = [cell.strip() for cell in
                  done.stdout.splitlines()[0].strip().strip("|").split("|")]
        self.assertEqual(header[header.index("findings") + 1], "findings_late")
        self.assertEqual(header[header.index("delivery") + 1], "report_chars")
        self.assertEqual(len(done.stdout.splitlines()), 5)

    def test_missing_events_file_reports_agent_and_continues(self):
        with tempfile.TemporaryDirectory() as tmp, tempfile.TemporaryDirectory() as inbox:
            events = Path(tmp)
            shutil.copy(FIXTURES / "agt_f1958028.json", events / "agt_f1958028.json")
            done = self.run_cli(
                "--events-dir", str(events),
                "--ledger", str(FIXTURES / "ledger.md"),
                "--inbox", inbox,
                "--json", "agt_f1958028", "agt_ddf8e863")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(len(json.loads(done.stdout)), 1)
        self.assertIn("agt_ddf8e863", done.stderr)

    def test_json_message_text_is_cut_to_200(self):
        doc = {
            "agentId": "agt_cut0001",
            "turnId": "trn_cut",
            "events": [
                {"type": "turn_started", "seq": 1, "at": "2026-12-01T00:00:00.000Z"},
                {"type": "message", "seq": 2, "at": "2026-12-01T00:01:00.000Z",
                 "text": "x" * 250},
                {"type": "turn_completed", "seq": 3, "at": "2026-12-01T00:02:00.000Z"},
            ],
        }
        with tempfile.TemporaryDirectory() as tmp, tempfile.TemporaryDirectory() as inbox:
            Path(tmp, "agt_cut0001.json").write_text(json.dumps(doc))
            done = self.run_cli(
                "--events-dir", tmp, "--ledger", str(Path(tmp, "missing.md")),
                "--inbox", inbox, "--json", "agt_cut0001")
        self.assertEqual(done.returncode, 0, done.stderr)
        messages = json.loads(done.stdout)[0]["messages"]
        self.assertEqual(messages[0]["kind"], "report")
        self.assertEqual(len(messages[0]["text"]), 200)


if __name__ == "__main__":
    unittest.main()
