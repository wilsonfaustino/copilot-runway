# Core

Pure logic for Copilot Runway. The app target only renders what this module returns.

## Linux build

`Package.swift` builds this module and its tests on Linux. It needs `libsqlite3-dev`, and the tests need `python3`.
CI runs `swift test` in the `swift:6.4-bookworm` image (Debian 12). To run the same check on a Mac:

```bash
docker run --rm -v "$PWD:/src" -w /src swift:6.4-bookworm sh -c \
  'apt-get update -qq && apt-get install -y -qq libsqlite3-dev python3 && swift test --scratch-path /tmp/build'
```

## Session files

The parsers keep only assistant messages billed through GitHub Copilot (provider `github-copilot`, or
`copilot` without BYOK in Copilot CLI and app sessions) with a timestamp at or after the cycle start (`Runway.cycleStart`). Each message becomes a
`UsageRecord`: model id, timestamp, and tokens (input, cached input, cache write, output).
Output always includes reasoning tokens, because reasoning bills at the output rate.
Portkey messages are kept apart, as `PortkeyRecord`s (see Portkey below), never as `UsageRecord`s.

Format reference: codeburn (MIT)
[docs/providers/opencode.md](https://github.com/getagentseal/codeburn/blob/main/docs/providers/opencode.md) and
[docs/providers/pi.md](https://github.com/getagentseal/codeburn/blob/main/docs/providers/pi.md).
The details below are what we found on disk in October 2026.

### Docker sessions

`DockerSync` checks the Docker endpoint before discovery and passes the same local Unix socket
to both `ps` and `exec`. It lists containers without inspecting their environment variables.
Only selected running container IDs receive the bundled `container_usage.py` script, run
directly with Python in isolated mode. Compose project, service and replica identify a
selection across rebuilds. Other containers use the devcontainer folder and config labels
when available, or the container ID. Selections are scoped to the socket.

The last `remoteUser` in the `devcontainer.metadata` label selects the user for `docker exec`.
The collector looks up that user's home by effective UID because the image can set `HOME`
to another account. Without this label it uses the default user's home. It uses the Swift
OpenCode SQL projections, including the separate tool parts table. It sends usage and
billing fields, model and session IDs, project names, parent relationships and the signals
needed for task classification. File hashes support the repeated-edit rule and a boolean
represents review commands. The app prices and categorizes the results with the same
code as Mac sessions. Response IDs (Pi and omp), usage IDs (Copilot) and message IDs
(OpenCode) are deduplicated before aggregation. For JSONL entries missing a request ID,
both parsers use the session ID and nonempty line number to match shared logs.

Each selected environment has a JSON snapshot under
`~/Library/Application Support/CopilotRunway/Containers/`. Changed JSONL files replace
their entries. For OpenCode, each new snapshot updates matching messages by ID and
retains earlier messages across database replacements. Only the current and previous
billing cycles contribute to the report. When the cycle is unknown, discovery can run
without modifying selected snapshots.

The collector checks modification and change times, including SQLite WAL writes. The
checkpoint uses the earlier of the Mac and container start times with a two-second overlap.
Daily scans, cycle changes and container replacements reread all eligible sources. Partial
reads report a warning and leave the checkpoint unchanged. Deselecting an environment
cancels pending writes and removes its snapshot. Startup retries any unfinished cleanup.

The Sonar workflow runs the bundled collector tests with Python coverage enabled and
imports both the Swift and Python coverage reports. Containers need only the standard library.

### Pi (`PiSessionParser`)

- Path: `~/.pi/agent/sessions/<encoded cwd>/<ISO timestamp>_<session id>.jsonl`, one file per session.
- Each line is one JSON entry with `type`. Types seen: `session`, `message`, `model_change`,
  `thinking_level_change`, `context_edit`, `compaction`.
- Usage lives on `type: "message"` entries whose `message.role` is `assistant`:
  - `message.provider`, for example `github-copilot`
  - `message.model`, for example `gpt-6.1-sol`, `gpt-6-luna`
  - `message.responseId`
  - `message.timestamp`: Unix time in milliseconds
  - `message.usage`: `input`, `output`, `cacheRead`, `cacheWrite`, `reasoning`, `totalTokens`, `cost`
- `usage.input` excludes cached tokens. `usage.output` already includes reasoning:
  `totalTokens = input + output + cacheRead + cacheWrite`.
- Missing token fields count as 0.
- A forked session repeats earlier entries, so records are unique by `responseId` across all files.
- Files last modified before the cycle start are skipped.
- `compaction` entries also carry `usage` but no model, so they are not counted.
- The first `type: "session"` entry is the header: `id`, `cwd`, `version`, `timestamp`. The parser reads
  only `id` (as `Turn.sessionId`) and `cwd` (as `Turn.directory`) and sets them on every turn of the file.
  The folder name in the path is lossy (a `-` in a folder name reads like a `/`), so `cwd` is the source.
  A file without a header gives turns with no session id and no folder. The parser does not read
  `session_info` (a session name in some Pi files).
- A line that does not decode is skipped, because Pi can be writing the last line. A file that has
  lines but no line that decodes sets `hasUndecodableFile`, for example after a Pi format change.
  `SessionCredits.load` then adds the warning "Cannot read some Pi sessions.", and the app shows it
  where it shows the OpenCode warning.

### omp (`PiSessionParser`, source `omp`)

omp (oh-my-pi) is a Pi fork. Checked on omp 18.12.3 in October 2026.

- Path: `~/.omp/agent/sessions/<encoded cwd>/<ISO timestamp>_<session id>.jsonl`, one file per session.
- Same format as Pi, so `PiSessionParser` reads it with `source: .omp`. Provider, `responseId`,
  `timestamp` and `usage` match the Pi fields above.
- Extra entry types, all skipped: `title` (before `session`), `custom`, `custom_message`, `title_change`.
  The header is the first `session` entry, after the `title` entry, with the same `id` and `cwd` as Pi.
- Records are unique by `responseId` across both roots. `SessionCredits.load` reads Pi first and passes one set to both reads,
  so a response found in both `~/.pi` and `~/.omp` counts once, as Pi.
- A missing `~/.omp` folder gives no turns and no warning, as for Pi. A file with no line that
  decodes adds the warning "Cannot read some omp sessions."

### Copilot CLI and Copilot app (`CopilotSessionParser`)

The Copilot CLI and the GitHub Copilot desktop app (bundle `com.github.githubapp`) write the same
format to the same folder. Checked on CLI 1.0.105 and app 1.1.34 (embedded CLI 1.0.102) in November 2026.

- Path: `~/.copilot/session-state/<session id>/`, one folder per session, with `events.jsonl` and
  `workspace.yaml`. `COPILOT_HOME` is not read: an app started from the Dock or Finder does not get it.
- `workspace.yaml` is flat `key: value` lines. The parser reads `id` (as `Turn.sessionId`), `cwd`
  (as `Turn.directory`) and `client_name`, which sets the source:
  - `github/cli`: `copilotCli`, shown as "Copilot CLI".
  - `github/autopilot`: `copilotApp`, shown as "Copilot app". Its `cwd` is the app chat folder
    `~/.copilot/chats/<date>/<name>-<short id>`.
  - Any other value (`hermes-agent`, `vscode-agent-host`) and a folder without `workspace.yaml`
    (CLI 0.0.38x, `optimistic-chat-*`) are skipped.
- `events.jsonl` has one JSON event per line: `type`, `id`, `parentId`, `timestamp` (ISO 8601 UTC with
  milliseconds), `data`. The parser decodes only `user.message` (turn start, no text), `session.usage_record`,
  `assistant.message` (`data.toolRequests` only) and `tool.execution_complete` (`data.toolCallId` and
  `data.fileEdits[].path` only). Prompt, answer and tool result text is never decoded.
- Usage: `session.usage_record.data.usage`, one per model request:
  - `model`, for example `gpt-6-luna`
  - `provider.id` must be `copilot` and `isByok` must be `false`. Other records are skipped.
  - `inputTokens` includes cache reads and writes, so `TokenUsage.input` is
    `inputTokens - cacheReadTokens - cacheWriteTokens`. `outputTokens` already includes `reasoningTokens`.
  - `copilotUsage.totalNanoAiu` is the billed amount. `UsageRecord.billedCredits` is
    `totalNanoAiu / 1e9` (1 credit = $0.01 = 1e9 nano AIU), and `Credits` uses it instead of `PriceTable`.
    On the CLI fixture this equals the `PriceTable` credits on every record. The app fixture was billed at
    70% of the price card (cause unknown; that session ran with model `auto`), so `PriceTable` would
    read 1.43x too high there.
    A record without `totalNanoAiu` falls back to `PriceTable`.
  - `accounting.usageId` is unique per request. Records are unique by it across all folders.
- Not read: `~/.copilot/session-store.db` (its CLI rows repeat `events.jsonl`, and the app writes none),
  `~/.copilot/data.db` (app private), `session.shutdown` and `session.usage_checkpoint` rollups (the app
  and ACP hosts often write no shutdown).
- Files last modified before the cycle start are skipped. A line that does not decode is skipped. A file
  with lines but no line that decodes adds the warning "Cannot read some Copilot sessions." A missing
  `~/.copilot/session-state` gives no turns and no warning.

### OpenCode (`OpenCodeSessionParser`)

- Path: `~/.local/share/opencode/opencode*.db` (SQLite, WAL mode). Opened read only.
  Backups such as `opencode.db.bak-*` do not match and are ignored.
- OpenCode 2.x table `session_message`: `id`, `session_id`, `type`, `seq`, `time_created` (ms), `data` (JSON).
  Rows with `type = 'assistant'` carry:
  - `data.model.id`, `data.model.providerID`
  - `data.tokens.input`, `data.tokens.output`, `data.tokens.reasoning`,
    `data.tokens.cache.read`, `data.tokens.cache.write`
- OpenCode 2.x table `session_part`: `message_id` (the `session_message.id`), `session_id`, `ordinal` (order in
  the message), `type`, `data` (JSON). Since 2026-11-24, OpenCode writes tool calls here, not in `data.content`.
  Older messages keep their inline tool calls and have no `session_part` rows. Older databases have no
  `session_part` table.
- OpenCode 1.x table `message`: `id`, `session_id`, `time_created` (ms), `data` (JSON) with
  `data.role = 'assistant'`, `data.providerID`, `data.modelID`, and the same `data.tokens` shape.
  2.x stops writing this table but keeps the old rows. The parser does not read this table.
- `tokens.input` excludes cached tokens. `tokens.output` excludes reasoning, so the parser adds
  `tokens.reasoning` to output.
- 2.x copies 1.x messages into `session_message` under the same id, so reading only
  `session_message` counts each copied message once.
- Child (subagent) sessions have their own rows, so the parser reads all rows and needs no session walk.
- Session table `session_v2`: `id`, `project_id`, `parent_id` (set for subagent sessions), `directory`
  (the folder the session ran in), `title` and others. Project table `project`: `id`, `worktree` (the main
  repo root, also for a session in a linked git worktree; `/` for the `global` project with no repo).
  The turn query joins `session_v2.id = session_message.session_id` and `project.id = session_v2.project_id`
  with `LEFT JOIN`, so a message without a session row still counts. It reads `session_v2.directory`,
  `session_v2.parent_id` and `project.worktree` into `Turn.directory`, `Turn.parentSessionId` and
  `Turn.projectRoot`. When a database has no `session_v2` or `project` table, or the table lacks one of
  these columns, the query selects `NULL` instead and the turns get no folder.
- One repo path can have two `project` ids (an old one and a new one), so projects group by name, never by id.
- The queries select only time, agent, model, token, cost and tool call fields (tool name, file path,
  shell command) with `json_extract`, plus the session folder, parent session and project root columns
  above, so prompt and answer text never leaves the database. Session titles (`session_v2.title`) are not read.
- Not read: the file based JSON store under `~/.local/share/opencode/storage/`
  (only older sessions on our machines).

### Portkey (`PortkeyRecord`, `PortkeySpend`)

Some sessions go through the Portkey gateway. Portkey bills in USD against its own budget, so these messages
never count as Copilot credits. Checked on real data in November 2026.

- A message is Portkey when its provider id contains `portkey`, in any letter case. Seen:
  `message.provider = "portkey"` (Pi, omp) and `data.model.providerID` equal to `portkey` or `portkey-openai-compatible` (OpenCode).
- Model ids are gateway paths, for example
  `@fireworks-ai-global/accounts/fireworks/models/deepseek-v4p1-flash-1017`.
- `recordedCostUSD` comes from Pi and omp `message.usage.cost.total` or OpenCode `data.cost` on
  assistant rows. Missing or malformed costs and nonpositive amounts with tokens count as unpriced
  before local estimation. Zero cost with zero tokens stays free.
- `costUSD` uses the local estimate when available and falls back to the recorded cost.
  An unpriced record still counts as a request and contributes zero USD.
- Each record has model id, timestamp, source (Pi, omp or OpenCode), tokens and the optional cost. Prompt and answer text
  are never read.
- Pi and omp records are unique by `responseId`, with the same set as Copilot records, so a message copied
  between `~/.pi` and `~/.omp` counts once, as Pi.
- Portkey records are never in `Turn.records`, but each gets the `TaskCategorizer` category of the turn that holds
  its message (`PortkeyRecord.category`), set by the parser when the turn ends. A turn with only Portkey messages
  has no Copilot record: the parser categorizes it, then drops it, so it is in no Copilot aggregate. See
  Turns and task categories.
- `SessionCredits.load` returns them as `portkey`, with records before the cycle start left out.
- `PortkeySpend` gives the total, request count, unpriced count, average per priced request, spend by model, by
  source and by model and source, and an insight sentence. `PortkeyBudget.usage` maps the spend and a monthly
  budget in USD onto `QuotaUsage` with the reset date the caller passes (the Copilot reset with Copilot, the
  calendar month reset in Portkey-only mode), so `Runway` and `RunwayHealth` compute the Portkey runway with the Copilot
  rules. No budget, or a budget of 0 or less, gives no usage. `PortkeyBudget.entry` refuses text that is not
  fully a number, and amounts above `maximumBudgetUSD` (1,000,000 USD), so the days left always fit in an `Int`.
- `CopilotAbsenceTracker` decides when Copilot is absent: one no-Copilot response counts at launch. After a good
  response, a second no-Copilot response counts when it comes at least 240 seconds after the first one.
  `PortkeyOnly` maps a Copilot error to a no-Copilot cause, gives the reset date (1st of next month, 00:00 UTC)
  and the cause and spend copy.

#### Portkey recorded and estimated costs

`SessionCredits.load` applies `PortkeyPricing` once to each deduplicated host or container request
before aggregating either cycle. A nil Portkey price URL selects recorded costs only. The default
reads `~/.config/copilot-runway/portkey-prices.json` with the same `ModelPrice` schema as Copilot,
independently of Copilot prices. An invalid file produces a warning and the bundled rates still apply.
Exact route overrides take priority over the upstream model path after stripping a single
`@integration/` prefix. A router, region or model suffix must match exactly.

Standard rates checked December 18, 2026 come from Fireworks
[DeepSeek 1017](https://fireworks.ai/models/deepseek-ai/deepseek-v4p1-flash-1017),
[DeepSeek 1214](https://fireworks.ai/models/deepseek-ai/deepseek-v4p1-flash-1214),
[GLM 5.3 Flash](https://fireworks.ai/models/fireworks/glm-5p3-flash) and
[Bedrock Ergo Global CRIS](https://docs.aws.amazon.com/bedrock/latest/userguide/model-card-amazon-ergo-1-0.html).
Estimates require nonnegative counts, at least one token and a positive finite result.
Output includes reasoning. The current rate table applies to both cycles.

`PortkeySpend` compares each agent's recorded amount against the estimate for the same tokens.
The warning ignores differences within half a millionth of a dollar or 0.1% of the estimate,
whichever is larger. It identifies historical differences and reports whether the latest
comparable request matches. Missing prices filled by Runway count separately.

## Turns and task categories

### Turns (`Turn`)

A turn is one user message plus all assistant messages and tool calls until the next user message.
Each turn keeps its timestamp, source (`pi`, `opencode`, `omp`, `copilotCli` or `copilotApp`), agent (OpenCode only), tool calls
(name, file path for read and edit tools, command for shell tools), the Copilot `UsageRecord`s
of its assistant messages, and its session: session id, folder, and for OpenCode the project root and
parent session (see Session files). The parsers keep only the records that pass the filters in
[Session files](#session-files), and keep only turns with at least one record. So every record is in exactly one turn, and `Credits.byCategory` adds up
to the priced models in `Credits.byModel`.

- Pi: only `message.role = "user"` starts a turn. `system` and `toolResult` messages do not.
  Tool calls are the `content` items with `type: "toolCall"`: `name`, `arguments.path`,
  `arguments.command`, and the optional `arguments.input` (only for its `[<path>#<hash>]` header, see omp). Only these fields are decoded. Message text is not.
  Assistant messages before the first user message form a turn of their own.
- omp: same as Pi. The omp `edit` tool has no `arguments.path`. Its `arguments.input` starts with a
  `[<path>#<hash>]` header, so when `path` is missing and `input` starts with `[`, the file path is
  the text between the first `[` and the first `#` of the first line. This rule applies to Pi too.
  An `input` that is not a string is ignored.
- OpenCode: rows of `session_message` in `session_id, seq` order. Only `type = 'user'` starts a turn.
  `synthetic`, `system`, `shell`, `agent-switched` and other rows do not. The agent is
  `data.agent` of the first assistant message. Tool calls are the `data.content` items with
  `type: "tool"`: `name`, `state.input.path` (2.x) or `state.input.filePath` (1.x copies), and
  `state.input.command`. A `patch` call becomes one tool call per file in `state.metadata.files[].file`.
  A patch without metadata (16 of 217 in our data, all with `state.status = "error"`) has no file path.
  The parser also reads the `session_part` rows with `type = 'tool'`, in `ordinal` order. Their `data` has the
  same fields as the inline items. The parser reads `session_part` only when the table exists.
- Copilot CLI and app: only `user.message` starts a turn. Usage records and `assistant.message` events
  join the turn of the last `user.message` before them, in file order. Tool calls are
  `assistant.message.data.toolRequests[]`: `name`, `arguments.path`, `arguments.command`. `tool.execution_start`
  repeats them and is not read. `apply_patch` has no path argument (its `arguments` is the patch text), so the
  call becomes one tool call per path in `tool.execution_complete.data.fileEdits[]` of the same `toolCallId`.
  Records before the first `user.message` form a turn of their own.
  Unverified: a new `user.message` that arrives before the late completion of the previous request. The
  late usage record and tools then join the new turn, because the parser does not join `apiCallId` or
  `interactionId`. No sample session shows this.
- OpenCode turns read only the 2.x table. The 158 legacy `message` rows that 2.x did not copy end in
  April 2026, so they cannot be in a current cycle.
- A turn that starts before the cycle keeps only its messages in the cycle. OpenCode also drops its
  tool calls from before the cycle. Pi keeps them.
- `SessionCredits.load` reads every parser from the last cycle start (see Last cycle comparison), so
  the cut above happens one cycle earlier. To keep this cycle's turns unchanged, OpenCode gets
  `splitAt: cycleStart`: rows before it build their own turns, so the turns from the reset on equal a
  read that starts at the reset. Pi and omp need no split, because a read from the reset already keeps the
  earlier tool calls. One edge stays: a row whose `seq` order disagrees with its time order.

### Tool names

| Kind | Pi | omp | OpenCode | Copilot CLI and app |
|---|---|---|---|---|
| Read (read, search, fetch) | `read`, `grep`, `find`, `ls` | Pi names plus `glob`, `ast_grep` | `read`, `grep`, `glob`, `list`, `webfetch`, `websearch` | `view`, `glob`, `grep`, `rg`, `semantic_code_search`, `web_fetch`, `web_search`, `fetch_copilot_cli_documentation` |
| Shell | `bash` | `bash` | `shell`, `bash` (1.x) | `bash`, `write_bash`, `read_bash` |
| Edit | `edit`, `write` | `edit`, `write`, `ast_edit` | `patch`, `apply_patch`, `edit`, `write`, `multiedit` (1.x) | `apply_patch`, `edit`, `create` |
| Neutral | all others, for example `codemode`, `tool_search`, `mcp__*` | all others, for example `task` | all others, for example `execute`, `skill`, `question`, `subagent`, `todowrite` | all others, for example `skill`, `task`, `report_intent`, `ask_user` |

Copilot names seen in the 1.0.x fixtures (`CoreTests/Fixtures/copilot/`): `view`, `bash`, `apply_patch`,
`skill`, `web_search`, `web_fetch`. Not seen in a 1.0.x session yet, so their mapping is unverified:

- `glob`, `rg`, `semantic_code_search`, `fetch_copilot_cli_documentation`: from the 1.0.105 tool list
  in `session.usage_checkpoint`. The path argument key of `glob` and `rg` is unknown.
- `grep`, `edit`, `create`, `write_bash`, `read_bash`: seen only in CLI 0.0.38x sessions. 1.0.x GPT
  sessions use `rg` and `apply_patch` instead; Claude models on 1.0.x may still use them.
- `github-mcp-server-pull_request_read` (Review, see below): seen only in CLI 0.0.38x sessions.
- `read_bash` counts as shell, so an edit, a `read_bash` and an edit of the same file is Debugging.

The Review rule for MCP pull request reads also matches `get_pull_request`, `get_pull_request_diff` and
`get_pull_request_files` with any prefix (for example `github_get_pull_request` in OpenCode or
`mcp__github__get_pull_request_files`). These names come from the GitHub MCP server tool names. No
fixture of any client holds them.

Neutral tools do not change the category. `execute` and `codemode` run code that can call other
tools, and the session does not record which ones, so they stay neutral.

A call whose file path starts with `xd://` is neutral, except `read`, for every source. omp runs
a mounted tool with a `write` to `xd://<tool>`, and that changes no file. A `read` of `xd://<tool>`
reads the tool, so it stays a read. A staged `ast_edit` that a later `write` to `xd://resolve`
applies is not counted as an edit.

### Categories (`TaskCategorizer`)

Rules, checked in this order. The first match wins.

| Category | Rule |
|---|---|
| Debugging | An edit, then a shell call, then an edit of the same file path |
| Implementation | Any edit. Every edited file counts as a source file, docs included |
| Review | A shell command that contains `gh pr diff` or `gh pr view`, or a GitHub MCP pull request read, no edits. Substring match, so `rtk gh pr view` also counts. An MCP read is a tool name that ends with `pull_request_read`, `get_pull_request`, `get_pull_request_diff` or `get_pull_request_files`, for every source, so the server prefix does not matter (`github-mcp-server-`, `github_`, `mcp__github__`) |
| Planning | The OpenCode `plan` agent, no edits and no review command. Read and shell calls do not change this |
| Investigation | Any read or shell call, no edits |
| Planning | No read, shell or edit calls, and at least 1,000 output tokens (reasoning included) |
| Uncategorized | None of the above |

Portkey messages are in the same session files and turns as Copilot messages, and their tool calls join the turn
the same way. The Pi and OpenCode parsers give each `PortkeyRecord` the category of its turn when the turn ends, so
a turn with Copilot and Portkey messages gives both the same category, as one task. A turn with only Portkey
messages is categorized before it drops out. The Planning output token rule counts only Copilot records, so a
Portkey-only turn without read, shell or edit calls is Uncategorized, unless it runs the OpenCode `plan` agent or a
pull request review tool.
A Pi or omp turn can cross the cycle start. `SessionCredits` passes the cycle start as `splitAt`, and the parser
counts only the Copilot records on the Portkey record's side of it, as `SessionCredits.aggregate` does for the
Copilot turn, so both get the same category.

## Dashboard aggregates

All dashboard numbers come from the same turns, so they add up to the same local total.
`SessionCredits.load` reads the Pi, omp, OpenCode and Copilot turns once, picks the prices, and builds every
aggregate. It takes the records for `Credits.byModel` and `Credits.byDay` from the current cycle turns
after the split at the cycle start (see Last cycle comparison).
A record with `billedCredits` (Copilot CLI and app) counts those credits. Every other record is priced
with `PriceTable`. Messages from models without a price and without billed credits add 0, as in `Credits.byCategory`.

- `Credits.byDay`: one entry per day from the cycle start through now, days without messages at 0.
  The caller passes the calendar. The app uses `Runway.utcCalendar` (UTC days), because the cycle
  starts and resets at midnight UTC: every bucket is a whole day inside the cycle. With local days,
  a user at UTC-3 gets a first bucket of 3 hours (September 30, 21:00 to midnight) and loses the
  last 3 hours of the cycle. The chart labels days in UTC too.
- `Credits.bySource`: priced credits per `Turn.source` (OpenCode, Pi, omp, Copilot CLI, Copilot app). `UsageRecord` has no source.
- `Credits.byModelAndCategory`: priced credits per model and task. A turn can mix models, so each record
  goes to its own model and the category of its turn. The totals per model equal `byModel` and the
  totals per category equal `byCategory`.
- `Runway.runOutDate`: now plus `daysLeft` days. It can fall after the reset date.
  `nil` for unlimited plans and when no credits are used.
- `Runway.dailyHeadroom`: `allowedDailyBurn` minus `averageDailyBurn`. `allowedDailyBurn` is the credits
  remaining divided by the real fractional days until the reset, with no minimum, so the sign always
  agrees with `runOutDate` against the reset date. `nil` for unlimited plans, with no credits used or
  left, and at or after the reset. `RunwayInsight.headroomText` shows it as "N credits/day of
  headroom" or "N credits/day over budget", on the second line under the popover runway figure and at
  the end of the dashboard banner run-out sentences.
- `ShareBreakdown`: the items of the By task, By model and By agent split bars, with whole-percent shares.
  `Credits.sharePercents(_:of:)` allocates them with the largest remainder method, so the shares of one
  breakdown add up to 100 (for example 34, 33 and 33 for three equal parts). On a tie the first item wins.
  - `local(entries:)` keeps the order of the entries. Shares are of the local total.
  - `tasks(_:)` is `local(entries:)` for the By task card. It always has an Uncategorized item, at 0
    credits when no turn falls in it. The card shows an item with credits and a 0% share as "<1%"
    (`Credits.shareLabel(percent:of:)`). The other cards show the share.
  - `models(_:githubCredits:namedModelLimit:)` skips models without a price and sorts by credits. With more
    than `namedModelLimit` models (3 in the popover, 5 in the dashboard), the top ones keep their names and
    the rest fold into one "Other models" item. When GitHub
    credits are more than local credits, a last "Not in local sessions" item holds the difference and
    shares are of the GitHub total. A gap under 1% is left out. When local credits are more than GitHub
    credits, shares and `shareTotal` are of the local total and `unit` is "local credits". With no local
    credits there are no items, `shareTotal` is the GitHub total and the card shows its empty text.
  - `copilotReviewNote(reviewCount:modelCredits:)` is the line under the "Not in local sessions" item.
    See Copilot code reviews.
  - `unpricedModelsNote(_:)` is the dashboard By model note: "1 model has no price: <name>" or
    "2 models have no price: <name1>, <name2>", sorted by id. `nil` when every model has a price.
  - `unit` names what `shareTotal` counts ("local credits", "GitHub credits", or "local" for USD). `isEmpty` is
    true when there is no bar to draw. `isUSD` is true when the amounts are USD. `formattedAmount(_:)` shows
    whole credits, or USD with cents (`PortkeySpend.formatted`).
- `CombinedTaskSpend`: the Overview By task card, in USD. `byCategory(copilot:portkeyRecords:)` adds
  `Credits.byCategory` credits at US$0.01 each to the cost of the Portkey records of each category
  (`PortkeyRecord.category`), highest first, then by category. An unpriced Portkey record adds no amount and no
  category row. The card says "No priced spend in this cycle." when it has no amount.
  `breakdown(copilot:portkeyRecords:)` is `ShareBreakdown.tasks(_:)` on those amounts, with the same
  categories, order, Uncategorized item and largest remainder shares, and `isUSD` true. With no Copilot data
  (Portkey only mode) it is Portkey alone. With no Portkey records it is Copilot credits in USD.
- `ModelTaskSplit`: the dashboard By model card draws one full-width bar per model item, split by task.
  The segments of a bar are the `byModelAndCategory` credits of that model, so they show its task mix.
  "Other models" sums the folded models. "Not in local sessions" has no task and keeps its striped bar.
  Every bar draws its segments in one order, highest category total first, and leaves out categories at 0.
  `segmentPercents` holds the whole percent of each segment, allocated like the `ShareBreakdown` shares so
  the segments of a bar add up to 100. The hover text and the VoiceOver summary read these values.

## Projects and sessions

The Copilot By project and Top sessions cards come from the same current cycle turns as
`Credits.byModel`, so their totals equal the priced model total. Project names and session labels stay in
the dashboard: they are not in Copy summary (`QuotaSummary`), the Share image or the Share text.

`CombinedBreakdown.projects` converts Copilot credits to dollars, merges project names with Portkey
spend, then ranks the combined amounts before folding the remainder. `PortkeySession.top` groups
current requests by agent and session ID, folding OpenCode children into their root. Only sessions
with positive recorded spend and a known ID are ranked. The share denominator includes all spend.

### Project name (`ProjectName`)

`ProjectName.of(directory:projectRoot:)` names a project from folders only. Rules, in order:

1. OpenCode project root (`Turn.projectRoot`): its last folder component. A root of `/` is the OpenCode
   `global` project (no repo), so the next rules decide.
2. Git root on disk: the nearest folder with a `.git` entry, from the session folder up to but not
   including the home folder and `/`. A dotfiles repo in the home folder must not name every folder below it.
   Symlinks of folders that exist are resolved first, so a link and its target name one repo and a link to
   the home folder stops the walk. A folder that is gone keeps its recorded path.
   A `.git` file with `gitdir: <repo>/.git/worktrees/<name>` (a linked worktree) gives `<repo>`. A relative
   `gitdir` is relative to the folder. Any other `.git` file (a submodule) makes the folder the root.
3. Copilot app chats: a folder under `~/.copilot/chats/` gives "Copilot app chats". Each app chat has its own
   folder and no repo, so all chats are one project. A chat folder with a `.git` entry is named by rule 2.
4. Orca workspace: `~/orca/workspaces/<repo>/<branch>` and its subfolders give `<repo>`. Orca removes these
   folders after a merge, so this rule needs no disk.
5. The last component of the session folder.

Any rule's folder under `/tmp`, `/private/tmp`, `/var/folders` or `/private/var/folders` gives "Temporary".
The home folder and `/` give "Home". A turn with no folder gives "Unknown folder".
`ProjectName.names(of:)` looks up each distinct folder once. The home folder and the `.git` lookup are
parameters, so tests use a fake disk.

- `Credits.byProject`: priced credits per project name, highest first. The same repo under two folders
  (a main checkout and an Orca worktree) has one name, so it counts once.
- `ProjectName.breakdown(_:)`: the top 5 projects by name, the rest folded into "Other projects" (its own
  `ShareItem.ID.otherProjects`, so a project of that name stays separate), with
  shares allocated like the other split bars. `ProjectName.insight(_:)` reads "<project> took 67% of local
  credits this cycle.", with the share the legend shows.

### Sessions (`SessionSpend`)

`Credits.bySession` gives one `SessionSpend` per session, highest credits first: id, project, source, turn
count, credits, first and last record time, top model and biggest task by credits.

- Sessions are keyed by source and session id. Turns without a session id form one entry per source.
- OpenCode subagent sessions fold into their root session. `OpenCodeSessionParser.parentSessions` reads every
  `session_v2` `id` and `parent_id`, also for sessions with no usage in the cycle, and the walk follows these
  edges up to the first session with no known parent. Pi and omp have no parents and never fold. Without
  `session_v2` or `parent_id` the walk uses `Turn.parentSessionId`. A root with no turn in this cycle keeps its
  id as the entry id. The ids of a parent cycle fold into the smallest id of the cycle.
- Top model ties go by id. When no model has a price, the top model is the first id. Biggest task ties go
  as in `Credits.byCategory`.
- Only this cycle's records count, so a session that started in the last cycle shows only its part in this cycle.
- `label(locale:)`: "<day> · <agent> · <top model> · <biggest task>", for example
  "Oct 7 · Pi · Gemini 3.8 Flash · Debugging". Days are UTC days, as in the Daily burn chart. A session over
  two days in one month reads "Oct 14 to 15", across months "Oct 31 to Nov 1". The label uses no title and
  no message text.
- `topShare(_:of:)`: the rounded percent of local credits in the top 5 sessions. `topSentence(_:)`: "The top
  session cost 1,489 credits in 9 turns, 41% of it debugging." `sharePercentText(of:)`: one decimal, "11.9%".

## Last cycle comparison (`CycleComparison`)

`BurnSeries` keeps the dated local amounts and their running totals for each cycle separately.
The daily reference is the provider or combined average. The cumulative reference allocates the
budget in proportion to counted time through the end of each UTC day, including fractional local
workdays. It is absent without a limit or counted time. The optional dotted comparison line uses
local records only. Unmatched GitHub usage has no known date or project.

`DashboardForecast` subtracts the current burn times the remaining counted days from the balance.
A negative result is a shortfall. Overview checks the provider run-out dates independently before
showing combined headroom. Unlimited plans and expired cycles have no projected balance.

- Parse window: `SessionCredits.load(since: cycleStart)` reads Pi, omp and OpenCode from
  `Runway.cycleStart(resetDate: cycleStart)`, one cycle earlier. On our data this adds about 20 ms
  per refresh (33 ms OpenCode, Pi flat), so there is no cache.
- Split: `SessionCredits.aggregate` keeps only records at or after `cycleStart` in each turn and drops
  turns with no record left. Every current aggregate (`byModel`, `byCategory`, `byModelAndCategory`,
  `bySource`, `byDay`, `cacheHits`, the notes) reads these turns. The earlier records feed only
  `previousByDay`: `Credits.byDay` from the last cycle start through the day before `cycleStart`.
  OpenCode turns that cross the reset are split in the parser, see Turns.
- Pairing: days pair by index from each cycle start (day 1 with day 1). The chart labels current UTC dates
  and retains the previous dates in the tooltip, including any extra days at the end of a longer cycle.
- `CycleComparison.compare(current:previous:)` compares totals so far, through yesterday. The last
  `byDay` entry is today, which is not over, so it is left out. The last cycle total runs through the
  same day index. Past the last cycle's final day (day 31 against a 30-day cycle), it is the whole last
  cycle. The percent is `(current - previous) / previous * 100`, rounded.
- Minimum data: `nil` without a full day in this cycle, with fewer than 5 days above 0 credits in the
  paired last cycle days, or with a paired last cycle total of 0. Missing old sessions (OpenCode
  pruning, deleted Pi folders) look like quiet days, so the minimum also guards the "below" sentence.
- `sentence(locale:)`: "Local credits through Oct 17 are 35% above the same days of last cycle.",
  "... 12% below ..." or, when the percent rounds to 0, "Local credits through Oct 17 are about the
  same as last cycle." The day is the UTC day (`RunwayInsight.day`). `SessionCredits` keeps it as
  `cycleComparisonSentence`.
- Prices load once per refresh and apply to both cycles, so the comparison is token volume at the
  current rates, not what GitHub billed.
- The chart hides the line and its legend when the last cycle has 0 credits.

## Model display names (`ModelDisplayName`)

`ModelDisplayName.bundled` maps each id in `PriceTable.bundled` to the name GitHub writes on the
[models and pricing page](https://docs.github.com/en/copilot/reference/copilot-billing/models-and-pricing),
for example `gpt-6.1-sol` to "GPT-6.1 Sol". `name(for:)` returns the id itself for an id not in the map.
A second map names Portkey models by the last path part of their id, for example `glm-5p3-flash` to
"GLM 5.3 Flash". `portkeyName(for:)` uses only that map, and returns the last path part of the id (the id itself
when it has no `/`) for an id not in it. The Portkey views and the Portkey insight use `portkeyName(for:)`.
Display names appear in text and legends: the By model rows, the unpriced models note, the low cache hit
note, the model efficiency note and "Copy summary". Keys, sorting, pricing and grouping use raw ids. The map
has no override file. A new price table entry needs a new name, and a test checks that the two have the same ids.

## Model efficiency (`ModelEfficiency`)

- An edit turn is a turn that `TaskCategorizer` puts in Implementation or Debugging. A retry is a
  Debugging turn. Retry rate is retries divided by edit turns.
- The model of a turn is the model of its records. Turns with no records, turns with records from 2 or
  more models, and models without a price are left out.
- Credits per edit turn is `Credits.byModel` over the model's edit turn records, divided by its edit turns.
- A model needs at least `ModelEfficiency.minimumEditTurns` (10) edit turns. Under that, one turn moves
  the retry rate by 10 or more points.
- `note(_:locale:)` is the dashboard By model note. With 2 or more models, it compares the 2 with the
  most edit turns (ties by model id), the cheaper one first: "GPT-6 Luna costs 40% less per edit turn
  than GPT-6.1 Sol. Retry rate 22% against 18%." A difference that rounds to 0% gives "cost the same".
  With 1 model, it gives its credits per edit turn and retry rate. Under 1 credit, the credits show 2
  significant digits, so a cheap model does not show 0. With no model, there is no note.
- The codeburn "One-shot rate" (docs/how-it-works.md in github.com/getagentseal/codeburn, MIT) gave the
  idea. No code or thresholds come from it.

## Cache hit and run-out notices

### Cache hit (`CacheHit`)

- Rate per model: `cachedInput / promptTokens`, summed over the model's records in the cycle.
  `promptTokens = input + cachedInput + cacheWrite`. Our `input` excludes cached tokens, so the
  codeburn formula `cacheRead / (input + cacheRead)` does not apply as is. A model with 0 prompt
  tokens has no rate.
- A rate under `CacheHit.lowThreshold` (0.5) is low. Exactly 50% is not low. A low rate that
  rounds to 50% shows as 49%.
- `SessionCredits.load` builds `cacheHits` (same order as `byModel`) and `lowCacheSentences`
  (one per low model, highest credits first) from the same records and prices.
- The sentence names the standard price ratio `cachedInput / input`: one twentieth, one tenth,
  one quarter, half, else "P% of the price". A model with no price or no cached price gets the
  rate sentence only.

### Run-out notices (`RunwayNotice`)

- `RunwayNotice.toSend(usage:now:sentKeys:)` gives the notices to send now, in this order:
  `used80` (80% of the entitlement used), `short` and `critical` (from `RunwayHealth`, critical
  only while credits remain), `limitReached` (no credits remain).
- The key is the kind plus the reset date as an ISO 8601 UTC day, for example
  `used80-2026-11-01`. The app stores sent keys. A key in `sentKeys` does not fire again, and
  the next cycle has a new reset date, so each kind fires once per billing cycle.
- Each kind is independent. A more severe notice does not cancel a less severe one that was
  never sent. `critical` and `limitReached` never fire together, because one needs credits left
  and the other needs none.
- Missing usage, an unlimited plan, and usage from a past cycle (now at or after the reset)
  give no notices.

## Workday counting (`RunwayDays`)

`RunwayDays` is `.calendar` or `.workdays(TimeZone, daysOff:)`. The runway math takes it as a trailing
`days:` parameter that defaults to `.calendar`. The app passes `.workdays(.autoupdatingCurrent, daysOff:)` when
"Count only weekdays" is on, with only the days off in the current cycle (`keepingDaysOff(inCycleEndingAt:)`). `daysOff` is a set of `LocalDay` dates (empty by default) that count
as non-workdays, like weekends. Each date is matched in the given time zone.

- `dayCount(from:to:)` counts the time that falls on Monday to Friday, except days off, in the given time zone. A
  weekend adds nothing. Calendar mode counts all elapsed time.
- `date(addingDays:to:)` is the reverse. It skips Saturdays, Sundays and days off and returns the earliest
  instant that has the wanted count of workdays after the start.
- The average burn counts at least 1 day or workday of elapsed time, so the first hours of a cycle
  do not inflate it. The minimum is 1 workday in workday mode.
- `dailyHeadroom` is nil when no workday is left before the reset, for example on a weekend
  before a Monday reset.
- `dayWord(count:)` gives "day" or "workday", with an "s" unless the count is 1. Core text uses it.
- "N days before the reset" and "N days early" in the run-out sentences count the UTC days from the
  run-out day to the reset day, the run-out day included. In workday mode only Monday to Friday, except
  days off, count, and the text says "workdays". With no workday left, the text leaves out the count:
  "Runs out Jan 30, before the reset."

`DaysOffGrid` lays out the Settings days off calendar. It lists the calendar days of the cycle's UTC
month, marks weekends and gives the blank cells before the 1st for a first weekday (1 is Sunday).
Weekdays are judged on the calendar date itself. `inCycle` drops marked days outside the cycle month
and weekend dates. `range(from:to:)` returns the Monday to Friday dates between two days, in either order.

## Quota summary (`QuotaSummary`)

"Copy summary" puts this plain text on the clipboard. It holds only numbers, dates, model names and
category names: no login, org, token, file path, prompt or command. At most 13 lines.

```
GitHub Copilot AI credits, cycle 2026-10-01 to 2026-10-31 (UTC)
Used: 6,000 of 12,000 credits (50% remaining)
Average daily burn: 600 credits/day
Projected run-out: 2026-10-21, before the reset on 2026-11-01
Outcomes: 10 PRs (8 merged, 2 open), 20 PRs reviewed; 600 credits per PR authored
Top models (share of 1,300 credits in local sessions):
- GPT-6.1 Sol: 900 credits (69%)
- GPT-6 Luna: 300 credits (23%)
- Gemini 3.8 Flash: 60 credits (5%)
Top categories (same local sessions):
- Implementation: 700 credits (54%)
- Investigation: 400 credits (31%)
- Planning: 150 credits (11%)
```

- Cycle dates, reset and run-out dates are UTC days in ISO 8601. Numbers use `en_US` grouping,
  so the text is the same on every machine.
- Used, remaining and the average daily burn come from the GitHub API. Shares are of the priced
  local session total, allocated over all models or categories before the top 3 are listed (see
  `Credits.sharePercents`), so the category percents equal the By task card. Models without a price are left out.
- When the run-out falls on or after the reset, the line says "after the reset on <date>".
  Unlimited plans have no limit and no run-out line. Sections with no local credits are left out.
- The outcomes line holds only the PR and PR reviewed counts and credits per PR authored, no
  organization or repo name. It has no commits. It is left out until an organization is set and the
  first search succeeds. "PRs" is open plus merged PRs (see GitHub outcomes). With no PRs it says
  "credits per PR authored: none, no PRs yet".

## Credits used and limit (`CopilotUsageClient`)

- The app polls `copilot_internal/user` every 5 minutes. It keeps the ETag of the last good response in
  memory and sends it in `If-None-Match`. A `304` keeps the last usage and does not count against the
  core rate limit.

## GitHub outcomes (`GitHubOutcomesClient`)

Outcomes are counted for the `gh` user (`@me`) in one organization, set in Settings and stored in
`UserDefaults` under `githubOrganization`. With no organization the app works as before and the
dashboard asks for one.

The client runs `gh api graphql` and `gh api search/commits` through `Process`, with gh found the same
way as for `gh auth token`. gh reads its own login, so the app never reads or passes the token for these
calls. `<cycle start>` is `Runway.cycleStart` in ISO 8601 UTC, for example `2026-10-01T00:00:00Z`.

One refresh (`GitHubOutcomesClient.fetchActivity`) runs these gh processes, in this order:

| Request | Runs | Command |
|---|---|---|
| Commits | Organization set | `gh api --method=GET search/commits -f q=<commit search> -f per_page=1` |
| Login | Organization set, first refresh of the app session | `gh api graphql -f query={ viewer { login } }` |
| First page of every search | Every refresh | `gh api graphql -f query=<document> -f openQuery=<search> -f mergedQuery=<search> -f reviewedQuery=<search> -f login=<login> -f copilotQuery=<search>` |
| Later pages | Only for a search that has more pages, one search per request | `gh api graphql -f query=<document> -f q=<search> [-f login=<login>] -f after=<cursor>` |

The searches in the GraphQL request, one alias each:

| Alias | Search | Reads |
|---|---|---|
| `openPullRequests` | `org:<org> is:pr author:@me is:open created:>=<cycle start>` | `issueCount`, with `first: 0` |
| `mergedPullRequests` | `org:<org> is:pr author:@me is:merged created:>=<cycle start>` | `issueCount`, with `first: 0` |
| `reviewed` | `org:<org> is:pr reviewed-by:@me -author:@me updated:>=<cycle start>` | Your last review on each PR, 100 PRs per page |
| `copilotReviews` | `author:@me is:pr reviewed-by:copilot-pull-request-reviewer[bot] updated:>=<cycle start>` | The reviews on each PR, 100 PRs per page |

The commit search is `author:@me author-date:>=<cycle start> user:<org>`. These are the qualifiers that
`gh search commits --owner` sent before. GraphQL search has no commit type, so commits use REST.

- Without an organization the GraphQL request holds only `copilotReviews`, and the commits and login
  requests do not run. GraphQL rejects a declared variable that the document does not use, so
  `outcomesDocument(includesOrganization:)` gives one document for each case.
- Request count: 1 gh process per refresh without an organization. With an organization, 2 per refresh,
  and 3 on the first refresh, which also gets the login. Each later page adds 1. Before, a refresh with
  an organization ran at least 5 (`gh search prs`, the login, the reviewed pages, `gh search commits`
  and the Copilot review pages), and `gh search prs` and `gh search commits` downloaded up to 1,000
  results each. In October 2026 one account had 33 candidates in each paged search, so a refresh went
  from 5 processes to 2.
- Only counts leave Core. The PR counts read only `issueCount`, the commit count reads only
  `total_count`, and the paged searches decode only review dates and reviewer logins. No PR title, repo
  name or commit message is kept.
- Each value goes in as a `-f` field (a GraphQL string variable, or a REST query field), never into the
  query document. A `-f` value has the form `name=value`, so an organization that starts with `-` stays
  a value. `--method=GET` puts the REST fields in the URL query. Without it gh sends a POST.
- The organization must be a GitHub login (ASCII letters, digits and hyphens, not starting with a
  hyphen). Any other value gives "Organization not found" before an organization request runs, because
  the organization goes into search strings, where a space or `:` could add qualifiers.
- PRs: the PRs created in the cycle that are open or merged, so PRs = `openPullRequests` +
  `mergedPullRequests`. A PR closed without a merge does not count. A draft is open, so it counts. The
  values are in `GitHubOutcomes.prsMerged` and `GitHubOutcomes.prsOpen`, and `prs` is their sum.
  `issueCount` is the exact total, also above 1,000. In October 2026 one account
  had 2 open and 17 merged PRs, the same 19 as the old list search.
- PRs reviewed: search has no review date qualifier. `reviewed-by:@me` matches a PR that you reviewed
  at any time, and `updated:` filters on any PR activity. So the search
  `org:<org> is:pr reviewed-by:@me -author:@me updated:>=<cycle start>` only finds candidates. For each
  candidate the query reads your last submitted review (`reviews(author: $login, last: 1, states:
  [APPROVED, CHANGES_REQUESTED, COMMENTED, DISMISSED])`), and the PR counts only if its `submittedAt`
  is at or after the cycle start. A pending review has no `submittedAt`, and the states filter leaves
  it out. Search gives one node per PR, so each PR counts once. In October 2026 this changed one
  account's count from 32 to 23: 9 PRs had their last review before the cycle and only changed in it.
- `reviews(author:)` needs the login, and GraphQL cannot pass `viewer.login` into it in the same query,
  so the login comes from a separate call. `UsageStore` gets it on the first refresh with an
  organization and keeps it in memory until the app quits. It is not written to disk. A `gh auth switch`
  to another account takes effect after the app restarts. `viewerLatestReview` needs no login, but it
  has no states filter and its behavior with a pending review is not documented, so it is not used.
- `-author:@me` removes your own PRs: without it, `reviewed-by:@me` also matches your PRs where you
  replied to a review.
- gh exits with 1 when the response has an `errors` list, and stderr is classified as for search. The
  parser also rejects an `errors` list, so a response with exit 0 never counts as 0. The messages are
  classified like stderr and never go to the UI.
- An unknown organization gives 0 results in GraphQL search, not an error. REST search gives HTTP 422
  with "cannot be searched", so the commits request runs first and reports it.
- A failed organization request (an invalid name, the commits request or the login request) fails only
  the outcomes. The GraphQL request then runs without the organization searches, so the Copilot review
  count still loads. A failed GraphQL request fails both.
- Commits: commit search covers only the default branch of each repo, so commits on branches that are
  not merged do not count. `author-date` is the date the commit was written, not pushed.
  `total_count` is the exact total, also above 1,000.
- Credits per PR authored = credits used from the usage API / PRs. Credits used is `entitlement - quota_remaining`
  (`credits_used` on unlimited plans). PRs reviewed and commits are
  shown as counts but are not in the divisor. With 0 PRs there is no value. Credits used is all Copilot use on
  the account, also outside the organization.
- `GitHubOutcomes.usdPerPRAuthored` is the USD form on the Dashboard Overview tab ("Cost per authored PR"): combined Copilot plus Portkey
  spend when a combined budget exists, else Copilot credits used x US$0.01, divided by the same PRs. With 0 PRs there is no value.

### Copilot code reviews

This count is separate from PRs reviewed. It counts Copilot code reviews on your own PRs.

- What it counts: reviews by `copilot-pull-request-reviewer` with `submittedAt` at or after the cycle
  start, on PRs where you are the author.
- The query: the `copilotReviews` alias in the outcomes request, with search type `ISSUE` and the search
  `author:@me is:pr reviewed-by:copilot-pull-request-reviewer[bot] updated:>=<cycle start>`. The `[bot]`
  suffix is necessary: without it the search finds nothing. It reads `reviews(first: 100)` for each PR. Later pages
  use `copilotReviewDocument` with `-f q=<search> -f after=<cursor>`. There is no organization
  qualifier, because automatic reviews bill the PR author on any repo. The count does not need the
  organization setting: without one, the request holds only this search.
- Only the reviewer login and `submittedAt` are decoded. No PR title, repo name or review text is kept.
- The app refreshes this count in the same request as the outcomes, on the 30 minute schedule. An error
  hides the count, and the count is nil until the first request succeeds.
- The popover and the dashboard By model card show the count in a line under the "Not in local sessions"
  item (`ShareBreakdown.copilotReviewNote`), for example "Likely 14 Copilot reviews, ~95 each". The
  credits per review are that item's credits divided by the count. The line is hidden without reviews,
  without that item, and when a local model has no price, because the item then holds that model's use too.
- Limits:
  - It does not count reviews that you requested on other people's PRs. Those reviews also bill you.
  - It counts reviews on PRs where the organization pays. Those reviews do not use your credits.
  - It counts reviews, not credits. The API the app can read has no per-feature credit split. Exact
    credits need the billing `ai_credit/usage` endpoint with the user token scope (rows with model
    `Code Review model`). The app does not use that endpoint.

### Limits

- The search API allows 30 requests per minute, and GitHub also has a secondary rate limit.
  In October 2026, 8 fast searches after a few others hit the secondary limit.
- Search returns at most 1,000 results per query. The PR and commit counts are totals, so they are
  exact. The reviewed and Copilot review counts stop after 1,000 candidates, and show the matches among
  them. Such a count is then a lower bound, but it shows no `+`.
- So outcomes refresh on launch (after the first good usage response, which gives the cycle start),
  when the organization changes, and when a credits refresh finds the last search 30 minutes old or
  more (`OutcomesFetch.isDue`). A new cycle start also refreshes. The organization saves on Return or
  when Settings closes, not on each key. The searches run off the main thread.

### Errors

gh stderr can hold the organization and the query, so it never reaches the UI. `GitHubOutcomesClient.error`
maps it to one short line. For a REST error gh writes only the status, for example
`gh: Validation Failed (HTTP 422)`, to stderr, and the response body to stdout. So after a failed exit
the client classifies stderr and stdout together. The samples are what gh 2.102 printed in October 2026.

| Error | Signal |
|---|---|
| gh missing | No gh in the install folders, or it does not start |
| Not logged in | Exit status 4 ("please run: gh auth login"), or `401` / `Bad credentials` in the output |
| Organization not found or no access | "cannot be searched either because the resources do not exist or you do not have permission" |
| Rate limited | "rate limit" in the output, for example "HTTP 403: You have exceeded a secondary rate limit" |
| Other | Any other failure, gh still running after 30 seconds, a commit response without `total_count`, or a GraphQL response that does not decode |

After an error the app keeps the last outcome counts, hides the Copilot review count, and tries again
after 30 minutes.

## Release check (`ReleaseCheck`)

- The app requests `https://api.github.com/repos/wilsonfaustino/copilot-runway/releases/latest` with the
  `Accept: application/vnd.github+json` header. The request has no `Authorization` header and no `gh` call.
- The check reads `tag_name` and removes a leading `v`.
- The numeric dot components are compared. Missing components count as 0, so `0.2` equals `0.2.0`.
  A version that does not parse never counts as an update.
- The check also reads `body` and takes the first `Requires macOS N` match. When N is newer than the
  running macOS, the release is not offered and Check for Updates names the macOS it needs. Notes
  without the line count as installable.
- The app runs the check on launch and at most once every 24 hours. A failure keeps the last result
  and shows no error.
- When a newer version exists, the UI offers "Copy brew command", which copies `brew upgrade --cask copilot-runway`.

## Prices (`PriceTable`)

Bundled rates, in USD per 1 million tokens, from GitHub's
[Models and pricing for GitHub Copilot](https://docs.github.com/en/copilot/reference/copilot-billing/models-and-pricing):

| Model id | Tier | Input | Cached input | Cache write | Output |
|---|---|---|---|---|---|
| `gpt-5-mini` | Default, no tier | 0.25 | 0.025 | 0 | 2.00 |
| `gpt-5.3-codex` | Default, no tier | 1.75 | 0.175 | 0 | 14.00 |
| `gpt-5.4` | Default, prompt <= 272K | 2.50 | 0.25 | 0 | 15.00 |
| `gpt-5.4` | Long context, prompt > 272K | 5.00 | 0.50 | 0 | 22.50 |
| `gpt-5.4-mini` | Default, no tier | 0.75 | 0.075 | 0 | 4.50 |
| `gpt-5.4-nano` | Default, no tier | 0.20 | 0.02 | 0 | 1.25 |
| `gpt-5.5` | Default, prompt <= 272K | 5.00 | 0.50 | 0 | 30.00 |
| `gpt-5.5` | Long context, prompt > 272K | 10.00 | 1.00 | 0 | 45.00 |
| `gpt-5.6-luna` | Default, prompt <= 200K | 0.20 | 0.02 | 0.25 | 1.20 |
| `gpt-5.6-luna` | Long context, prompt > 200K | 0.40 | 0.04 | 0.50 | 1.80 |
| `gpt-5.6-sol` | Default, prompt <= 272K | 4.00 | 0.40 | 5.00 | 20.00 |
| `gpt-5.6-sol` | Long context, prompt > 272K | 8.00 | 0.80 | 10.00 | 30.00 |
| `gpt-5.6-terra` | Default, prompt <= 272K | 2.00 | 0.20 | 2.50 | 12.00 |
| `gpt-5.6-terra` | Long context, prompt > 272K | 4.00 | 0.40 | 5.00 | 18.00 |
| `gpt-6-astra` | Default, prompt <= 272K | 10.00 | 1.00 | 12.50 | 50.00 |
| `gpt-6-astra` | Long context, prompt > 272K | 20.00 | 2.00 | 25.00 | 75.00 |
| `gpt-6-luna` | Default, prompt <= 272K | 0.10 | 0.01 | 0.125 | 0.50 |
| `gpt-6-luna` | Long context, prompt > 272K | 0.20 | 0.02 | 0.25 | 0.75 |
| `gpt-6-sol` | Default, prompt <= 272K | 2.00 | 0.20 | 2.50 | 10.00 |
| `gpt-6-sol` | Long context, prompt > 272K | 4.00 | 0.40 | 5.00 | 15.00 |
| `gpt-6.1-sol` | Default, prompt <= 272K | 2.00 | 0.10 | 2.50 | 10.00 |
| `gpt-6.1-sol` | Long context, prompt > 272K | 4.00 | 0.20 | 5.00 | 15.00 |
| `gpt-6.1-terra` | Default, prompt <= 272K | 1.00 | 0.05 | 1.25 | 5.00 |
| `gpt-6.1-terra` | Long context, prompt > 272K | 2.00 | 0.10 | 2.50 | 7.50 |
| `gpt-6.2-astra` | Default, prompt <= 272K | 8.00 | 0.40 | 10.00 | 40.00 |
| `gpt-6.2-astra` | Long context, prompt > 272K | 16.00 | 0.80 | 20.00 | 60.00 |
| `gpt-6.2-sol` | Default, prompt <= 272K | 2.00 | 0.10 | 2.50 | 10.00 |
| `gpt-6.2-sol` | Long context, prompt > 272K | 4.00 | 0.20 | 5.00 | 15.00 |
| `gpt-6.3-astra` | Default, prompt <= 272K | 8.00 | 0.40 | 10.00 | 40.00 |
| `gpt-6.3-astra` | Long context, prompt > 272K | 16.00 | 0.80 | 20.00 | 60.00 |
| `claude-haiku-4.5` | Default, no tier | 1.00 | 0.10 | 1.25 | 5.00 |
| `claude-haiku-5.5` | Default, prompt <= 100K | 0.10 | 0.01 | 0.125 | 0.50 |
| `claude-haiku-5.5` | Long context, prompt > 100K | 0.50 | 0.05 | 0.625 | 2.50 |
| `claude-sonnet-4` | Default, no tier | 3.00 | 0.30 | 3.75 | 15.00 |
| `claude-sonnet-4.6` | Default, no tier | 3.00 | 0.30 | 3.75 | 15.00 |
| `claude-opus-4.8` | Default, no tier | 5.00 | 0.50 | 6.25 | 25.00 |
| `claude-opus-5` | Default, no tier | 5.00 | 0.50 | 6.25 | 25.00 |
| `claude-opus-5.5` | Default, no tier | 4.00 | 0.20 | 5.00 | 20.00 |
| `claude-sonnet-5` | Default, no tier | 2.00 | 0.20 | 2.50 | 10.00 |
| `claude-sonnet-5.5` | Default, no tier | 2.00 | 0.10 | 2.50 | 10.00 |
| `claude-fable-5` | Default, no tier | 10.00 | 1.00 | 12.50 | 50.00 |
| `claude-fable-5.1` | Default, no tier | 10.00 | 0.25 | 12.50 | 50.00 |
| `claude-fable-5.2` | Default, no tier | 8.00 | 0.20 | 10.00 | 40.00 |
| `gemini-3.7-flash` | Default, no tier | 0.75 | 0.075 | 0 | 3.75 |
| `gemini-3.8-flash` | Default, no tier | 0.75 | 0.075 | 0 | 3.75 |
| `gemini-4-argon` | Default, no tier | 4.00 | 0.20 | 0 | 20.00 |
| `gemini-4-carbon` | Default, no tier | 4.00 | 0.20 | 0 | 20.00 |
| `gemini-4-hydrogen` | Default, no tier | 1.50 | 0.075 | 0 | 7.50 |
| `gemini-4-neon` | Default, no tier | 3.00 | 0.15 | 0 | 15.00 |
| `mai-code-1.1-flash` | Default, no tier | 0.20 | 0.02 | 0 | 1.20 |
| `mai-code-2` | Default, no tier | 0.50 | 0.025 | 0 | 2.50 |
| `mai-code-2-flash` | Default, no tier | 0.05 | 0.005 | 0 | 0.25 |
| `grok-4.5` | Default, prompt <= 200K | 2.00 | 0.50 | 0 | 6.00 |
| `grok-4.5` | Long context, prompt > 200K | 4.00 | 1.00 | 0 | 12.00 |
| `grok-4.6` | Default, prompt <= 200K | 2.00 | 0.50 | 0 | 6.00 |
| `grok-4.6` | Long context, prompt > 200K | 4.00 | 1.00 | 0 | 12.00 |
| `grok-4.7` | Default, prompt <= 200K | 2.00 | 0.50 | 0 | 6.00 |
| `grok-4.7` | Long context, prompt > 200K | 4.00 | 1.00 | 0 | 12.00 |
| `kimi-k3` | Default, no tier | 3.00 | 0.30 | 0 | 15.00 |

- The same page says: "1 AI credit = $0.01 USD". So credits = USD x 100.
- GitHub lists a cache write rate for GPT-5.6 and later OpenAI models and for all Anthropic models.
  For all other models the page shows "Not applicable" or has no cache write column, so the table has 0.
- The table has every token-priced chat model on that page except Claude Opus 4.8 (fast mode), which has a
  price but no known model id. Add it to `prices.json` when you know the id OpenCode or Pi writes.
  GPT Image 2.5 Flare is also left out: it has text and image rates, not the four chat rates.
- `gpt-5-mini`, `gpt-5.4`, `gpt-5.4-mini`, `gpt-5.5` and `gemini-3.7-flash` stay in the table although
  the page (checked 2026-11-03) no longer lists them, because old sessions still use them.
- Model ids are the page names in lowercase with hyphens, for example `claude-opus-5.5`. Ids seen in
  OpenCode and Pi session files follow this form. Ids for models not yet seen in a session file
  (for example `grok-4.5` and `kimi-k3`) come from the same rule and are not checked.
- The tier threshold uses the page value with 1K = 1,000 tokens. Most tiers are 272K. GPT-5.6 Luna and
  the Grok models use 200K. Claude Haiku 5.5 uses 100K.
- Tier rule: the long context rates apply to the whole request when
  input + cached input + cache write > the model threshold (272,000 for most models).
  A prompt of exactly the threshold uses the default rates.
  The GitHub page labels the threshold "input tokens" and does not define it further.
  Pi stores per message costs that match this rule exactly.
- Credits are computed per message and then summed per model, because the tier depends on each request.
- The Gemini 3.7 Flash and Gemini 3.8 Flash rates are promotional "through December 31, 2026"
  (footnote on the same page). The Gemini 4 Argon and Gemini 4 Carbon promotional rates ended on
  December 1, 2026. Both are 4.00 / 0.20 / 20.00 since then.
  The MAI Code 2 and MAI Code 2 Flash rates are promotional "until May 17, 2027", then 1.00 / 0.05 / 5.00
  and 0.10 / 0.01 / 0.50.
  GitHub lists no cache write rate for Google models, so it is 0. Pi records 0 cache write tokens for Gemini 3.8 Flash.
- Models without a price show as "no price". The parsers keep only `github-copilot` records, so models
  that you call with your own provider key never reach the price table.

### Override

Optional file: `~/.config/copilot-runway/prices.json`. Each entry replaces the bundled entry with
the same model id. Models not in the file keep the bundled price. All four rates are required.
`longContextThreshold` and `longContext` are optional. If the file is not valid, the app uses the
bundled prices and shows a warning.

```json
{
  "gpt-6.1-sol": {
    "standard": { "input": 2.0, "cachedInput": 0.1, "cacheWrite": 2.5, "output": 10.0 },
    "longContextThreshold": 272000,
    "longContext": { "input": 4.0, "cachedInput": 0.2, "cacheWrite": 5.0, "output": 15.0 }
  },
  "example-model": {
    "standard": { "input": 0.5, "cachedInput": 0.05, "cacheWrite": 0, "output": 3.0 }
  }
}
```

(The `example-model` rates above only show the shape. They are not real prices.)
