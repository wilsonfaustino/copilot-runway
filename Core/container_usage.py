"""Executed with python3 -I -B -c inside a selected container. Only emit usage metadata."""
import datetime
import hashlib
import json
import math
import os
from pathlib import Path
import pwd
import re
import sqlite3
import sys
import time

since, split = map(int, sys.argv[1:3])
checkpoint, config = map(json.loads, sys.argv[3:5])
# Docker can retain the image user's HOME even when exec selects the editor user.
home = Path(pwd.getpwuid(os.geteuid()).pw_dir) if config["remoteUser"] else Path.home()


def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()


def obj(value):
    return value if isinstance(value, dict) else {}


def items(value):
    return value if isinstance(value, list) else []


def text(value):
    return value if isinstance(value, str) else ""


def number(value):
    if type(value) in (float, int) and 0 <= value <= 1e18 and math.isfinite(value):
        return value
    return None


def count(value):
    if value is None:
        return 0
    if number(value) is None or value > 1_000_000_000 or int(value) != value:
        raise ValueError("Invalid token count")
    return int(value)


def project(folder):
    if not text(folder) or folder == "/":
        return None
    path = Path(folder)
    for parent in (path, *path.parents):
        if parent == Path("/workspace") or (parent / ".git").exists():
            return parent.name
    return path.name


def tool(name, path=None, command=None):
    # Keep only the signals TaskCategorizer uses. Never export commands, patch bodies or paths.
    name = text(name)
    if name not in config["tools"]:
        name = next((s for s in config["suffixes"] if name.endswith(s)), "")
    path = text(path)
    key = digest(path) if path else None
    if path.startswith("xd://"):
        key = "xd://"
    return {"name": name, "path": key, "review": any(c in text(command) for c in config["review"])}


def turn(session=None, folder=None):
    return {"session": text(session) or None, "project": project(folder), "tools": [], "records": []}


def record(row, stamp, identifier, provider, model, usage, cost=None, credits=None):
    portkey = "portkey" in text(provider).lower()
    if not text(model) or not number(stamp) or stamp < since or not (provider == "github-copilot" or portkey):
        return
    row["records"].append({
        "id": text(identifier) or None, "ms": stamp, "model": model, "portkey": portkey,
        "cost": number(cost), "credits": number(credits),
        "input": count(usage.get("input")), "output": count(usage.get("output")),
        "read": count(usage.get("cacheRead")), "write": count(usage.get("cacheWrite")),
    })


def lines(path):
    decoded = False
    with path.open("rb") as stream:
        for index, line in enumerate((line for line in stream if line != b"\n"), 1):
            try:
                entry = json.loads(line)
            except ValueError:
                continue  # A writer may still be finishing the last line.
            decoded = True
            yield index, obj(entry)
    if not decoded and path.stat().st_size:
        raise ValueError("Unreadable session")


def pi_tool(item):
    args = obj(item.get("arguments"))
    file = args.get("path")
    header = text(args.get("input"))
    if not file and header.startswith("[") and "#" in header.split("\n", 1)[0]:
        file = header[1:].split("#", 1)[0]
    return tool(item.get("name"), file, args.get("command"))


def fallback_id(row, index):
    session = row["session"]
    return f"session:{session}:line:{index}" if session else None


def pi_assistant(row, msg, index):
    for item in items(msg.get("content")):
        if obj(item).get("type") == "toolCall":
            row["tools"].append(pi_tool(item))
    usage = obj(msg.get("usage"))
    if usage or "portkey" in text(msg.get("provider")).lower():
        identifier = text(msg.get("responseId")) or fallback_id(row, index)
        record(row, msg.get("timestamp"), identifier, msg.get("provider"),
               msg.get("model"), usage, obj(usage.get("cost")).get("total"))


def pi(path):
    session = folder = None
    row = turn()
    for index, entry in lines(path):
        if entry.get("type") == "session" and session is None:
            session, folder = text(entry.get("id")) or None, entry.get("cwd")
            row.update(session=session, project=project(folder))
        if entry.get("type") != "message":
            continue
        msg = obj(entry.get("message"))
        if msg.get("role") == "user":
            yield row
            row = turn(session, folder)
        elif msg.get("role") == "assistant":
            try:
                pi_assistant(row, msg, index)
            except ValueError:
                errors.add("pi" if ".pi" in path.parts else "omp")
    yield row


def workspace_fields(path):
    workspace = path.with_name("workspace.yaml")
    fields = {}
    if workspace.exists():
        for line in workspace.read_text().splitlines():
            key, _, value = line.partition(":")
            if key in ("client_name", "id", "cwd"):
                fields[key] = value.strip().strip("\"'")
    return fields


def tool_requests(row, calls, data):
    for req in items(data.get("toolRequests")):
        request = obj(req)
        args = obj(request.get("arguments"))
        signal = tool(request.get("name"), args.get("path"), args.get("command"))
        row["tools"].append(signal)
        call_id = text(request.get("toolCallId"))
        if call_id:
            calls[call_id] = signal


def tool_edits(row, calls, data):
    signal = calls.pop(text(data.get("toolCallId")), None)
    if signal and not signal["path"]:
        i = next(i for i, entry in enumerate(row["tools"]) if entry is signal)
        edits = [tool(signal["name"], f["path"]) for f in items(data.get("fileEdits")) if obj(f).get("path")]
        if edits:
            row["tools"][i:i+1] = edits


def copilot_record(row, event, usage, index):
    if obj(usage.get("provider")).get("id") != "copilot" or usage.get("isByok") is not False:
        return
    # Python 3.8 through 3.10 only accept three or six fractional digits.
    timestamp = text(event.get("timestamp")).replace("Z", "+00:00")
    timestamp = re.sub(r"(?<=:\d\d)\.(\d+)", lambda m: "." + m[1][:6].ljust(6, "0"), timestamp)
    stamp = datetime.datetime.fromisoformat(timestamp)
    read, write = count(usage.get("cacheReadTokens")), count(usage.get("cacheWriteTokens"))
    tokens = {"input": max(0, count(usage.get("inputTokens")) - read - write),
              "output": usage.get("outputTokens"), "cacheRead": read, "cacheWrite": write}
    nano = number(obj(usage.get("copilotUsage")).get("totalNanoAiu"))
    identifier = text(obj(usage.get("accounting")).get("usageId")) or fallback_id(row, index)
    record(row, round(stamp.timestamp() * 1000), identifier,
           "github-copilot", usage.get("model"), tokens, credits=nano / 1e9 if nano is not None else None)


def copilot(path):
    fields = workspace_fields(path)
    if fields.get("client_name") != "github/cli":
        return
    session, folder = fields.get("id") or path.parent.name, fields.get("cwd")
    row, calls = turn(session, folder), {}
    for index, event in lines(path):
        kind, data = event.get("type"), obj(event.get("data"))
        if kind == "user.message":
            yield row
            row, calls = turn(session, folder), {}
        elif kind == "assistant.message":
            tool_requests(row, calls, data)
        elif kind == "tool.execution_complete":
            tool_edits(row, calls, data)
        elif kind == "session.usage_record":
            try:
                copilot_record(row, event, obj(data.get("usage")), index)
            except (ValueError, OverflowError):
                errors.add("copilotCli")
    yield row


def opencode_query(db, parents):
    columns = {r[1] for r in db.execute("PRAGMA table_info(session_v2)")}
    if {"id", "parent_id"} <= columns:
        parents.update((sid, parent) for sid, parent in db.execute(config["parents"]) if text(sid) and text(parent))
    if not {"id", "parent_id", "directory", "project_id"} <= columns:
        return "messages"
    project_columns = {r[1] for r in db.execute("PRAGMA table_info(project)")}
    return "projects" if {"id", "worktree"} <= project_columns else "sessions"


def opencode_tools(db, tables):
    tools = {}
    for sql in ["inline"] + (["parts"] if "session_part" in tables else []):
        for mid, name, file, command in db.execute(config[sql], (since,)):
            tools.setdefault(mid, []).append(tool(name, file, command))
    return tools


def opencode_folder(root, folder):
    # The global project uses "/" for unrelated workspaces.
    return root if root and root != "/" else folder


def opencode_turns(messages, tools):
    current, row = None, None
    for result in messages:
        (mid, sid, role, ms, agent, provider, model, inp, out, reasoning, read, write,
         folder, _, root, cost) = result
        if current != (sid, ms < split) or role == "user":
            if row:
                yield row
            current = (sid, ms < split)
            row = turn(sid, opencode_folder(root, folder))
        if role != "assistant":
            continue
        if agent:
            row.setdefault("plan", agent == "plan")
        row["tools"].extend(tools.get(mid, []))
        try:
            usage = {"input": inp, "output": count(out) + count(reasoning), "cacheRead": read, "cacheWrite": write}
            record(row, ms, mid, provider, model, usage, cost)
        except ValueError:
            errors.add("opencode")
    if row:
        yield row


def opencode(path, parents):
    # Run the Mac parser's projections against one read-only SQLite snapshot.
    db = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=2)
    try:
        db.execute("BEGIN")
        tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        if "session_message" in tables:
            query = opencode_query(db, parents)
            tools = opencode_tools(db, tables)
            yield from opencode_turns(db.execute(config[query], (since,)), tools)
    finally:
        db.close()


def changed(source, path):
    stats = [path.stat()]
    if source == "copilotCli":
        workspace = path.with_name("workspace.yaml")
        if workspace.exists():
            stats.append(workspace.stat())
    modified = max(s.st_mtime_ns for s in stats)
    if source == "opencode":
        # SQLite can change WAL ctime on a read. Only written frames carry new usage.
        try:
            wal = Path(str(path) + "-wal").stat()
            if wal.st_size:
                modified = max(modified, wal.st_mtime_ns)
        except FileNotFoundError:
            pass
    return modified >= since * 1_000_000 and max(modified, *(s.st_ctime_ns for s in stats)) >= checkpoint


def collect(source, paths):
    for path in sorted(paths):
        try:
            if not changed(source, path):
                continue
            parents = {}
            if source == "opencode":
                rows = opencode(path, parents)
            elif source == "copilotCli":
                rows = copilot(path)
            else:
                rows = pi(path)
            snapshots[digest(str(path))] = {
                "source": source, "turns": [r for r in rows if r["records"]], "parents": parents,
            }
        except (OSError, sqlite3.Error, ValueError, TypeError, OverflowError):
            errors.add(source)


started = time.time_ns()
if checkpoint > started:
    checkpoint = 0  # VM clock moved backwards since the previous scan.
snapshots, errors = {}, set()
collect("pi", (home / ".pi/agent/sessions").rglob("*.jsonl"))
collect("omp", (home / ".omp/agent/sessions").rglob("*.jsonl"))
collect("copilotCli", (home / ".copilot/session-state").glob("*/events.jsonl"))
collect("opencode", (home / ".local/share/opencode").glob("opencode*.db"))
print(json.dumps({"started": started, "files": snapshots, "errors": sorted(errors)}, separators=(",", ":"), allow_nan=False))
