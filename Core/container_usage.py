"""Executed with python3 -I -B -c inside a selected container. Only emit usage metadata."""
import datetime
import hashlib
import json
from pathlib import Path
import sqlite3
import sys
import time

home = Path.home()
since, split = map(int, sys.argv[1:3])
checkpoint, config = map(json.loads, sys.argv[3:5])


def digest(value):
    return hashlib.sha256(value.encode()).hexdigest()


def obj(value):
    return value if isinstance(value, dict) else {}


def text(value):
    return value if isinstance(value, str) else ""


def project(folder):
    if not folder or folder == "/":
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
    key = "xd://" if path.startswith("xd://") else digest(path) if path else None
    return dict(name=name, path=key, review=any(c in text(command) for c in config["review"]))


def turn(session=None, folder=None):
    return dict(session=session, project=project(folder), tools=[], records=[])


def record(row, stamp, identifier, provider, model, usage, cost=None, credits=None):
    portkey = "portkey" in text(provider).lower()
    if not text(model) or not stamp or stamp < since or not (provider == "github-copilot" or portkey):
        return
    row["records"].append(dict(id=text(identifier) or None, ms=stamp, model=model, portkey=portkey,
                               cost=cost if isinstance(cost, (float, int)) else None, credits=credits,
                               input=usage.get("input") or 0, output=usage.get("output") or 0,
                               read=usage.get("cacheRead") or 0, write=usage.get("cacheWrite") or 0))


def lines(path):
    decoded = False
    with path.open("rb") as stream:
        for line in stream:
            try:
                entry = json.loads(line)
            except (ValueError, UnicodeError):
                continue  # A writer may still be finishing the last line.
            decoded = True
            yield obj(entry)
    if not decoded and path.stat().st_size:
        raise ValueError("Unreadable session")


def pi(path):
    session = folder = None
    row = turn()
    for entry in lines(path):
        if entry.get("type") == "session" and session is None:
            session, folder = entry.get("id"), entry.get("cwd")
            row.update(session=session, project=project(folder))
        if entry.get("type") != "message":
            continue
        msg = obj(entry.get("message"))
        if msg.get("role") == "user":
            yield row
            row = turn(session, folder)
        if msg.get("role") != "assistant":
            continue
        content = msg.get("content")
        for item in content if isinstance(content, list) else []:
            if obj(item).get("type") == "toolCall":
                args = obj(item.get("arguments"))
                file = args.get("path")
                header = text(args.get("input"))
                if not file and header.startswith("[") and "#" in header.split("\n", 1)[0]:
                    file = header[1:].split("#", 1)[0]
                row["tools"].append(tool(item.get("name"), file, args.get("command")))
        usage = obj(msg.get("usage"))
        if usage or "portkey" in text(msg.get("provider")).lower():
            record(row, msg.get("timestamp"), msg.get("responseId"), msg.get("provider"),
                   msg.get("model"), usage, obj(usage.get("cost")).get("total"))
    yield row


def copilot(path):
    workspace = path.with_name("workspace.yaml")
    if not workspace.exists():
        return
    fields = {}
    for line in workspace.read_text().splitlines():
        key, _, value = line.partition(":")
        if key in ("client_name", "id", "cwd"):
            fields[key] = value.strip().strip("\"'")
    if fields.get("client_name") != "github/cli":
        return
    session, folder = fields.get("id") or path.parent.name, fields.get("cwd")
    row, calls = turn(session, folder), {}
    for event in lines(path):
        kind, data = event.get("type"), obj(event.get("data"))
        if kind == "user.message":
            yield row
            row, calls = turn(session, folder), {}
        elif kind == "assistant.message":
            for request in data.get("toolRequests") or []:
                args = obj(request.get("arguments"))
                signal = tool(request.get("name"), args.get("path"), args.get("command"))
                row["tools"].append(signal)
                if request.get("toolCallId"):
                    calls[request["toolCallId"]] = signal
        elif kind == "tool.execution_complete":
            signal = calls.pop(data.get("toolCallId"), None)
            if signal and not signal["path"]:
                i = next(i for i, t in enumerate(row["tools"]) if t is signal)
                edits = [tool(signal["name"], f["path"]) for f in data.get("fileEdits") or [] if f.get("path")]
                if edits:
                    row["tools"][i:i+1] = edits
        elif kind == "session.usage_record":
            u = obj(data.get("usage"))
            if obj(u.get("provider")).get("id") != "copilot" or u.get("isByok") is not False:
                continue
            try:
                stamp = datetime.datetime.fromisoformat(event["timestamp"].replace("Z", "+00:00"))
            except (KeyError, ValueError):
                continue
            read, write = u.get("cacheReadTokens") or 0, u.get("cacheWriteTokens") or 0
            usage = dict(input=max(0, (u.get("inputTokens") or 0) - read - write),
                         output=u.get("outputTokens"), cacheRead=read, cacheWrite=write)
            nano = obj(u.get("copilotUsage")).get("totalNanoAiu")
            record(row, round(stamp.timestamp() * 1000), obj(u.get("accounting")).get("usageId"),
                   "github-copilot", u.get("model"), usage, credits=nano / 1e9 if nano is not None else None)
    yield row


def opencode(path, parents):
    # Run the same projections as the Mac parser against one read-only SQLite snapshot.
    db = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=2)
    try:
        db.execute("BEGIN")
        tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        if "session_message" not in tables:
            return
        columns = {r[1] for r in db.execute("PRAGMA table_info(session_v2)")}
        if {"id", "parent_id"} <= columns:
            parents.update(db.execute(config["parents"]))
        query = "messages"
        if {"id", "parent_id", "directory", "project_id"} <= columns:
            project_columns = {r[1] for r in db.execute("PRAGMA table_info(project)")}
            query = "projects" if {"id", "worktree"} <= project_columns else "sessions"
        tools = {}
        for sql in ["inline"] + (["parts"] if "session_part" in tables else []):
            for mid, name, file, command in db.execute(config[sql], (since,)):
                tools.setdefault(mid, []).append(tool(name, file, command))
        current, row = None, None
        for result in db.execute(config[query], (since,)):
            (mid, sid, role, ms, agent, provider, model, inp, out, reasoning, read, write,
             folder, parent, root, cost) = result
            if current != (sid, ms < split) or role == "user":
                if row:
                    yield row
                current = (sid, ms < split)
                row = turn(sid, root if root and root != "/" else folder)
            if role == "assistant":
                if agent:
                    row.setdefault("plan", agent == "plan")
                row["tools"].extend(tools.get(mid, []))
                usage = dict(input=inp, output=(out or 0) + (reasoning or 0), cacheRead=read, cacheWrite=write)
                record(row, ms, mid, provider, model, usage, cost)
        if row:
            yield row
    finally:
        db.close()


def collect(source, paths):
    # A changed file replaces its complete snapshot, including any previously unfinished turn.
    for path in sorted(paths):
        key = digest(str(path))
        try:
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
            if modified < since * 1_000_000:
                continue
            if modified < checkpoint and max(s.st_ctime_ns for s in stats) < checkpoint:
                continue
            parents = {}
            rows = (opencode(path, parents) if source == "opencode" else
                    copilot(path) if source == "copilotCli" else pi(path))
            snapshots[key] = dict(source=source, turns=[r for r in rows if r["records"]], parents=parents)
        except (OSError, sqlite3.Error, ValueError, TypeError, AttributeError, KeyError):
            errors.add(source)


started = time.time_ns()
snapshots, errors = {}, set()
collect("pi", (home / ".pi/agent/sessions").rglob("*.jsonl"))
collect("omp", (home / ".omp/agent/sessions").rglob("*.jsonl"))
collect("copilotCli", (home / ".copilot/session-state").glob("*/events.jsonl"))
collect("opencode", (home / ".local/share/opencode").glob("opencode*.db"))
print(json.dumps(dict(started=started, files=snapshots, errors=sorted(errors)), separators=(",", ":")))
