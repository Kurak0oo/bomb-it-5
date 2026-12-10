"""Report how fast each worker turn's findings reached the orchestrator and merged.

    python3 tools/agents/loop_report.py [AGENT_ID ...] [--ledger PATH] [--inbox DIR]
        [--repo DIR] [--events-dir DIR] [--since YYYY-MM-DD] [--json]

Only an agent's latest turn is available: ``devspace agents events`` reports one turn.
The command reads the ledger, inbox and git history without writing to any of them.
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass, field
from datetime import date, datetime, time, timezone
import json
from pathlib import Path
import re
import subprocess
import sys
from typing import List, Optional, Tuple


TYPED_KINDS = {"FINDING", "DECISION", "DELIVERY"}
HEX_SHA = re.compile(r"(?<![0-9A-Fa-f])[0-9A-Fa-f]{7,40}(?![0-9A-Fa-f])")
AGENT_ID = re.compile(r"agt_[A-Za-z0-9]+")
SEPARATOR_CELL = re.compile(r"^:?-+:?$")
WORD = re.compile(r"[A-Za-z]+")
LATE_FINDING = re.compile(
    r"^[\s>*#`\-]*FINDING\s+\S+\s+.*?\b(confirmed|hypothesis)\b")
LEADING_MARKDOWN = " \t\r\n>*#`-"

COLUMNS = [
    "task", "family", "agent", "start", "turn_min", "tool_calls", "narration",
    "findings", "findings_late", "decisions", "first_finding_min",
    "answer_after_decision_min", "idle_after_decision_min", "delivery",
    "report_chars", "report_to_merge_min", "status", "attempts", "failure",
]


@dataclass
class Message:
    at: datetime
    minute: float
    kind: str
    label: str
    text: str


@dataclass
class Turn:
    agent: str
    turn: str
    start: datetime
    end: Optional[datetime]
    tool_calls: int
    messages: List[Message]
    tool_starts: List[datetime] = field(default_factory=list)
    report_text: str = ""
    report_full: bool = False


@dataclass
class Row:
    id: str
    family: str = ""
    status: str = ""
    attempts: str = ""
    failure: str = ""
    verified: str = ""
    sha: str = ""


def parse_time(text: str) -> datetime:
    """Parse an ISO time, including a trailing Z, as a UTC datetime."""
    stamp = text.strip()
    if stamp.endswith("Z"):
        stamp = stamp[:-1] + "+00:00"
    parsed = datetime.fromisoformat(stamp)
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=timezone.utc)
    return parsed.astimezone(timezone.utc)


def _minutes(start: datetime, end: datetime) -> float:
    return round((end - start).total_seconds() / 60.0, 1)


def _iso_minute(stamp: datetime) -> str:
    return stamp.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%MZ")


def classify(text: str, is_last: bool):
    """Return (kind, label) for one message's text."""
    stripped = text.strip()
    if not stripped:
        return ("report" if is_last else "narration"), ""
    words = stripped.split(None, 1)
    first = words[0]
    first_line = stripped.splitlines()[0]
    if first in TYPED_KINDS:
        label = ""
        if first == "FINDING":
            line_words = {w.lower() for w in WORD.findall(first_line)}
            if "confirmed" in line_words:
                label = "confirmed"
            elif "hypothesis" in line_words:
                label = "hypothesis"
        return first, label
    return ("report" if is_last else "narration"), ""


def full_report(last_text: str, response: Optional[str]) -> str:
    """Return the last message's full report, recovered from the turn's response.

    ``devspace agents events`` cuts each message at 2,000 characters;
    ``devspace agents show`` joins every message of the latest turn with no
    separator, so the report is the tail starting at the last message's head.
    """
    if not response or not last_text:
        return last_text
    at = response.rfind(last_text[:200])
    return response[at:] if at >= 0 else last_text


def late_findings(report: str) -> List[Tuple[str, str]]:
    """Return (label, first line) for each FINDING line inside a report."""
    found = []
    for line in report.splitlines():
        match = LATE_FINDING.match(line)
        if match is not None:
            found.append((match.group(1), line.lstrip(LEADING_MARKDOWN)))
    return found


def parse_events(doc: dict, response: Optional[str] = None) -> Turn:
    """Build a Turn from one ``devspace agents events --json`` object."""
    events = sorted(doc.get("events") or [], key=lambda e: e.get("seq", 0))
    started = next((e for e in events if e.get("type") == "turn_started"), None)
    if started is not None:
        start = parse_time(started["at"])
    elif events:
        start = parse_time(events[0]["at"])
    else:
        raise ValueError("no events")
    turn_id = doc.get("turnId") or (started or {}).get("turnId") or ""

    completed = [e for e in events if e.get("type") == "turn_completed"]
    end = parse_time(completed[-1]["at"]) if completed else None

    tool_starts = [parse_time(e["at"]) for e in events if e.get("type") == "tool_started"]
    message_events = [e for e in events if e.get("type") == "message"]
    messages = []
    for index, event in enumerate(message_events):
        at = parse_time(event["at"])
        text = event.get("text") or ""
        kind, label = classify(text, index == len(message_events) - 1)
        messages.append(Message(at=at, minute=_minutes(start, at), kind=kind,
                                label=label, text=text))

    last_text = messages[-1].text if messages else ""
    report_text = full_report(last_text, response)
    report_full = bool(last_text and response and response.rfind(last_text[:200]) >= 0)

    return Turn(agent=doc.get("agentId", ""), turn=turn_id, start=start, end=end,
                tool_calls=len(tool_starts), messages=messages,
                tool_starts=tool_starts, report_text=report_text,
                report_full=report_full)


def _table_cells(line: str):
    stripped = line.strip()
    if not stripped.startswith("|"):
        return None
    body = stripped[1:]
    if body.endswith("|"):
        body = body[:-1]
    return [cell.strip() for cell in body.split("|")]


def _is_separator(cells) -> bool:
    return bool(cells) and all(SEPARATOR_CELL.match(cell.replace(" ", "")) for cell in cells)


def _cell(cells, index) -> str:
    return cells[index].strip() if 0 <= index < len(cells) else ""


def parse_ledger(text: str) -> dict:
    """Parse every markdown table in the ledger, keyed by agent id.

    A table continues across note and prose lines until a ``#`` heading or the next
    header row (a table row followed by a separator row).
    """
    rows = {}
    lines = text.splitlines()
    positions = None
    index = 0
    while index < len(lines):
        line = lines[index]
        cells = _table_cells(line)
        if cells is None:
            if positions is not None and line.lstrip().startswith("#"):
                positions = None
            index += 1
            continue
        following = _table_cells(lines[index + 1]) if index + 1 < len(lines) else None
        if following is not None and _is_separator(following):
            positions = {name: at for at, name in
                         enumerate(cell.strip().lower() for cell in cells)}
            index += 2
            continue
        if positions is None:
            index += 1
            continue
        index += 1
        if _is_separator(cells):
            continue
        agent_cell = _cell(cells, positions.get("agent", -1))
        match = AGENT_ID.search(agent_cell)
        if match is None:
            continue
        verified = _cell(cells, positions.get("verified", -1))
        sha_match = HEX_SHA.search(verified)
        rows[match.group(0)] = Row(
            id=_cell(cells, positions.get("id", -1)),
            family=_cell(cells, positions.get("family", -1)),
            status=_cell(cells, positions.get("status", -1)),
            attempts=_cell(cells, positions.get("attempts", -1)),
            failure=_cell(cells, positions.get("failure", -1)),
            verified=verified,
            sha=sha_match.group(0) if sha_match else "",
        )
    return rows


def _git(repo: Path, args: List[str]):
    return subprocess.run(["git", "-C", str(repo)] + args, capture_output=True,
                          text=True, timeout=30)


def merge_time(repo: Path, sha: str, ref: str = "HEAD") -> Optional[datetime]:
    """UTC committer time of the merge commit that lists ``sha`` as a later parent."""
    if not sha:
        return None
    try:
        resolved = _git(repo, ["rev-parse", "--verify", "%s^{commit}" % sha])
        if resolved.returncode != 0 or not resolved.stdout.strip():
            return None
        full = resolved.stdout.strip().splitlines()[0]
        merged = _git(repo, ["rev-list", "--merges", "--parents", "--ancestry-path",
                             "%s..%s" % (full, ref)])
        if merged.returncode != 0:
            return None
        merge = None
        for line in merged.stdout.splitlines():
            parts = line.split()
            if len(parts) >= 3 and full in parts[2:]:
                merge = parts[0]
        if merge is None:
            return None
        shown = _git(repo, ["show", "-s", "--format=%cI", merge])
        if shown.returncode != 0 or not shown.stdout.strip():
            return None
        return parse_time(shown.stdout.strip().splitlines()[0])
    except (OSError, subprocess.SubprocessError, ValueError):
        return None


def inbox_mtime(inbox_dir: Path, task_id: str) -> Optional[datetime]:
    path = Path(inbox_dir) / (task_id + ".md")
    try:
        return datetime.fromtimestamp(path.stat().st_mtime, timezone.utc)
    except OSError:
        return None


def _finding_text(message: Message) -> str:
    return ("%.1fm %s" % (message.minute, message.label)).strip()


def report_row(turn: Turn, row: Row, merged_at: Optional[datetime],
               inbox_at: Optional[datetime]) -> dict:
    """Turn one parsed turn and ledger row into the report's row dict."""
    findings = [m for m in turn.messages if m.kind == "FINDING"]
    decisions = [m for m in turn.messages if m.kind == "DECISION"]

    answer_after = None
    if inbox_at is not None and decisions:
        answer_after = _minutes(decisions[0].at, inbox_at)

    idle_after = None
    for decision in decisions:
        following = next((at for at in sorted(turn.tool_starts) if at >= decision.at), None)
        if following is not None:
            gap = _minutes(decision.at, following)
            idle_after = gap if idle_after is None else max(idle_after, gap)

    turn_min = _minutes(turn.start, turn.end) if turn.end is not None else None
    report_to_merge = None
    if merged_at is not None and turn.end is not None:
        report_to_merge = _minutes(turn.end, merged_at)

    last_kind = turn.messages[-1].kind if turn.messages else ""
    late = late_findings(turn.report_text) if last_kind in ("DELIVERY", "report") else []

    return {
        "task": row.id,
        "family": row.family,
        "agent": turn.agent,
        "start": _iso_minute(turn.start),
        "turn_min": turn_min,
        "tool_calls": turn.tool_calls,
        "narration": sum(1 for m in turn.messages if m.kind == "narration"),
        "findings": [_finding_text(m) for m in findings],
        "findings_late": len(late),
        "late_findings": [("%s %s" % (label, line))[:200] for label, line in late],
        "decisions": ["%.1fm" % m.minute for m in decisions],
        "first_finding_min": findings[0].minute if findings else None,
        "answer_after_decision_min": answer_after,
        "idle_after_decision_min": idle_after,
        "delivery": bool(turn.messages and turn.messages[-1].kind == "DELIVERY"),
        "report_chars": len(turn.report_text),
        "report_full": turn.report_full,
        "report_to_merge_min": report_to_merge,
        "status": row.status,
        "attempts": row.attempts,
        "failure": row.failure,
    }


def _message_payload(message: Message) -> dict:
    return {
        "at": _iso_minute(message.at),
        "minute": message.minute,
        "kind": message.kind,
        "label": message.label,
        "text": message.text[:200],
    }


def _markdown_cell(value) -> str:
    if value is None:
        return ""
    if isinstance(value, bool):
        return "True" if value else "False"
    if isinstance(value, list):
        value = ", ".join(str(item) for item in value)
    return str(value).replace("\\", "\\\\").replace("|", "\\|").replace("\n", " ")


def _markdown(rows: List[dict]) -> str:
    lines = ["| " + " | ".join(COLUMNS) + " |",
             "|" + "|".join("---" for _ in COLUMNS) + "|"]
    for report in rows:
        lines.append("| " + " | ".join(_markdown_cell(report.get(column))
                                       for column in COLUMNS) + " |")
    return "\n".join(lines)


def _load_events(agent: str, events_dir: Optional[Path]) -> dict:
    if events_dir is not None:
        path = Path(events_dir) / (agent + ".json")
        try:
            return json.loads(path.read_text())
        except FileNotFoundError:
            raise ValueError("events file not found: %s" % path)
    done = subprocess.run(["devspace", "agents", "events", agent, "--json"],
                          capture_output=True, text=True, timeout=30)
    if done.returncode != 0:
        detail = (done.stderr or done.stdout or "").strip().splitlines()
        raise ValueError("devspace exited %d%s" % (
            done.returncode, (": " + detail[0]) if detail else ""))
    return json.loads(done.stdout)


def _show_failure(agent: str, detail: str) -> None:
    print("%s: devspace agents show: %s" % (agent, detail), file=sys.stderr)


def _load_response(agent: str, events_dir: Optional[Path]) -> Optional[str]:
    """Return the latest turn's full response, or None when it is unavailable."""
    if events_dir is not None:
        path = Path(events_dir) / (agent + ".show.json")
        if not path.exists():
            return None
        try:
            doc = json.loads(path.read_text())
        except (OSError, ValueError) as exc:
            _show_failure(agent, exc)
            return None
    else:
        try:
            done = subprocess.run(["devspace", "agents", "show", agent, "--json"],
                                  capture_output=True, text=True, timeout=30)
        except subprocess.TimeoutExpired:
            _show_failure(agent, "timed out after 30 s")
            return None
        except OSError as exc:
            _show_failure(agent, exc)
            return None
        if done.returncode != 0:
            detail = (done.stderr or done.stdout or "").strip().splitlines()
            _show_failure(agent, "exited %d%s" % (
                done.returncode, (": " + detail[0]) if detail else ""))
            return None
        try:
            doc = json.loads(done.stdout)
        except ValueError as exc:
            _show_failure(agent, exc)
            return None
    response = doc.get("response") if isinstance(doc, dict) else None
    if not isinstance(response, str):
        _show_failure(agent, "no response")
        return None
    return response


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(
        description="Report one row per worker turn: how fast findings reached the "
                    "orchestrator and how fast the work merged.",
        epilog="Only each agent's latest turn is available; earlier turns are not reported.")
    parser.add_argument("agents", nargs="*", metavar="AGENT_ID")
    parser.add_argument("--ledger", type=Path, default=Path(".devspace/ledger.md"))
    parser.add_argument("--inbox", type=Path, default=Path(".scratch/inbox"))
    parser.add_argument("--repo", type=Path, default=Path("."))
    parser.add_argument("--events-dir", type=Path)
    parser.add_argument("--since", metavar="YYYY-MM-DD")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)

    since = None
    if args.since:
        try:
            since = datetime.combine(date.fromisoformat(args.since), time.min,
                                     tzinfo=timezone.utc)
        except ValueError:
            parser.error("--since must be YYYY-MM-DD")

    try:
        ledger = parse_ledger(args.ledger.read_text())
    except OSError:
        ledger = {}

    agents = list(dict.fromkeys(args.agents or list(ledger)))
    reports = []
    for agent in agents:
        try:
            doc = _load_events(agent, args.events_dir)
            if not isinstance(doc, dict):
                raise ValueError("events JSON is not an object")
            turn = parse_events(doc, _load_response(agent, args.events_dir))
        except subprocess.TimeoutExpired:
            print("%s: devspace timed out after 30 s" % agent, file=sys.stderr)
            continue
        except (OSError, ValueError, KeyError, TypeError) as exc:
            print("%s: %s" % (agent, exc), file=sys.stderr)
            continue

        if since is not None and turn.start < since:
            continue
        row = ledger.get(agent, Row(id=agent))
        merged_at = merge_time(args.repo, row.sha) if row.sha else None
        inbox_at = inbox_mtime(args.inbox, row.id)
        reports.append((report_row(turn, row, merged_at, inbox_at), turn.messages))

    reports.sort(key=lambda item: item[0]["start"])

    if args.json:
        payload = []
        for report, messages in reports:
            item = dict(report)
            item["messages"] = [_message_payload(m) for m in messages]
            payload.append(item)
        if payload:
            print(json.dumps(payload, indent=2, ensure_ascii=False))
    elif reports:
        print(_markdown([report for report, _ in reports]))
    return 0 if reports else 1


if __name__ == "__main__":
    sys.exit(main())
