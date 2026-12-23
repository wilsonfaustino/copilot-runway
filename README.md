# Copilot Runway

Copilot Runway is a macOS menu bar app that shows your GitHub Copilot AI credit usage as
runway: how many credits are left, how fast you use them, and which models and kinds of
work use them. It is for developers on Copilot usage-based billing who code through
OpenCode, Pi Agent, omp, the Copilot CLI or the GitHub Copilot app. The menu bar shows the percent of credits left and the days until
they run out at your current pace. The app reads your existing `gh` login and the local
OpenCode, Pi, omp and Copilot CLI and app session files, so it needs no setup. Copilot is not
required: without a usable Copilot, the app shows your Portkey budget or spend (see "Without Copilot").

## Privacy

- The app is local only. It has no telemetry and no backend.
- The app sends network calls only to `api.github.com`:
  - One request for your credits used and limit, every 5 minutes and when the Mac wakes.
  - `gh search` calls for GitHub outcomes, only after you set an organization.
  - One request for the latest public release of this app, on launch, at most once a day, and when you choose Check for Updates. It sends no token.
- The app reuses your `gh` login. For the credits request, it runs `gh auth token`, keeps the
  token in memory for that one request, and sends it only in the `Authorization` header.
  The app does not store the token on disk or in `UserDefaults`, and does not log it.
  For `gh search`, gh reads its own login, so the app never reads the token.
- Session files stay on your Mac. The OpenCode database opens read only, and the queries select
  only time, agent, model, token, cost and tool call fields, plus the session folder and project root.
  From each Pi and omp file, the app reads the session id and folder from the header line.
  To name a project, the app checks the session folder and its parents for a `.git` entry on disk.
  For a linked worktree, it reads the `.git` file to find the main repo.
  The Mac parsers do not decode or keep prompt or answer text or session titles.
- Optional [dev container tracking](#dev-containers) uses the local Docker CLI. The collector
  parses JSON lines in memory inside the selected container. Prompts, answers, commands,
  full paths and credentials are excluded from its output. Runway saves usage metadata
  in your Mac account for offline access.
- "Copy summary" holds only numbers, dates, model ids and category names. It has no login,
  organization, token, file path, prompt or command.
- Project names and session labels show only in the Dashboard. They are never in "Copy summary"
  or the Share image.

## Features

### Menu bar

The title shows the percent of credits left and the whole days of runway, for example
`48% · 12d`. When the credits last past the reset date, the title shows only the percent, for
example `92%`. A runway glyph next to the title changes color with the runway health:

| Health | Rule | Color |
|---|---|---|
| Healthy | The credits last past the reset date, or the plan has no limit, or no credits are used yet | Blue |
| Short | The credits run out before the reset date | Orange |
| Critical | Less than 1 day of runway. With Count only weekdays on, the run-out must also fall before the reset | Red |
| Unavailable | No data yet | Gray |

Other titles:

| Title | Meaning |
|---|---|
| `--% · --d` | No data yet |
| `100% · --d` | No credits used yet this cycle, so there is no burn rate |
| `∞` | Unlimited plan |
| `gh missing` | The app cannot find the GitHub CLI |
| `gh login` | gh is not logged in |
| `offline` | The app cannot reach `api.github.com` |
| `error` | GitHub returned an error status or an unexpected response |

For the error states, the glyph changes to a neutral symbol.

Right-click or Control-click the title for a menu: Refresh, Copy Summary, Open Dashboard, Settings, Check for Updates and Quit.

### Popover

Click the title to open the popover:

- A ring with the percent of credits left, and the days of runway. When the credits last past the
  reset date, it shows "Lasts the cycle" and the reset date instead of the days.
- A sentence about the run-out date, for example "At this pace you run out on Oct 21,
  10 days before the reset on Nov 1."
- Cards for credits used of the limit, the average daily burn, and credits per PR authored.
- Credits per model from local sessions.
- The time of the last refresh.
- A one-line local-only notice on first launch. You can close it.
- After a fetch error, the error message shows and the last good numbers fade.
- A Share button, left of "Open dashboard". It opens the macOS share menu with an image of the
  popover and the "Copy summary" text. The image has no buttons or notices, follows the current
  light or dark mode, and has the footer "Copilot Runway · <date>". The menu also has "Copy image"
  (image only) and "Copy summary" (text only). Slack has no macOS share extension, so use
  "Copy image" and paste. The button is off when there is no usage data or the fetch failed. The
  image stays in memory and the app does not write it to disk.

### Dashboard

"Open dashboard" in the popover opens a window with a sidebar and a content panel. The title bar
shows the name of the open tab, the cycle dates and the reset date. It also has a "Copy summary"
button.

The sidebar has a row for each tab. Each row shows the tab name, a status line, for example
"1,800 credits left · 60%", and a small gauge. The gauge and the status line use the Gauge shows
setting. The row color follows the runway health. The gauge is not there while data loads, after
an error, with an unlimited plan, or with Portkey spend and no Portkey budget.

The tabs depend on your data:

| Your data | Tabs |
|---|---|
| Copilot and Portkey data | Overview, Copilot and Portkey |
| Copilot data and no Portkey data | Overview and Copilot |
| Portkey data and no Copilot (see "Without Copilot") | Overview and Portkey. The Copilot tab shows "Copilot data is off" and you cannot select it. |
| No data | Overview only |

The Portkey tab shows when there are Portkey messages this cycle or a Portkey budget (see "Portkey").
In Portkey only mode, the Overview row shows the Portkey status.

Open or hide the sidebar with the sidebar button in the toolbar, Cmd-Ctrl-S, or View > Show
Sidebar or Hide Sidebar. The width is 200 to 260 pt. The app saves the last tab, the open or
hidden state and the width. If the saved tab is not in the sidebar, the window opens on Overview.

Each tab scrolls on its own. The chart controls carry across tabs while the window is open.

- **Daily** shows local usage by UTC date. The dashed line shows the same average as the daily
  burn card, including GitHub usage that does not appear in local sessions.
- **Cumulative** shows the running local total. With a budget, the dashed line shows how much
  of the budget you could use by the end of each date at an even pace. It follows the workday
  and days off settings.
- **Last cycle** adds a dotted line for the previous cycle. Hover over a date for the amounts.
  The comparison sentence uses complete days through yesterday and needs at least five active
  days in the corresponding part of the previous cycle.

#### Overview

The banner calls out the first provider projected to run out before reset, even when the combined
budget has money left. The cards show the amount remaining, average burn, projected balance or
shortfall at reset, and cost per authored PR. Click a provider row to inspect its budget.

With both budgets set, Overview converts Copilot credits at $0.01 each and adds Portkey spend.
Without a combined budget, the budget cards and chart follow Copilot when available. The local
task, project, model and agent breakdowns include priced sessions from both providers in USD.
The attribution line explains differences between GitHub usage and local estimates.

#### Copilot

The cards and chart use credits. The model bars show the task mix within each model. Below them
are credits by agent, task and project, followed by the five most expensive sessions. Linked
worktrees count with their repo. The five largest projects appear by name, with the rest grouped
under "Other projects".

#### Portkey

The cards and chart use USD. Cost per 1,000 requests uses only requests with a recorded price.
The model table shows active agents, followed by spend by agent, task, project and session.
Requests without session IDs still count toward spend but cannot be ranked as sessions.
Session labels on both tabs use the date, agent, top model and biggest task. They exclude
prompts and session titles.

#### Copy summary

The "Copy summary" button puts a short plain-text report on the clipboard that you can paste
into a quota request:

```
GitHub Copilot AI credits, cycle 2026-10-01 to 2026-10-31 (UTC)
Used: 6,000 of 12,000 credits (50% remaining)
Average daily burn: 600 credits/day
Projected run-out: 2026-10-21, before the reset on 2026-11-01
Outcomes: 10 PRs (8 merged, 2 open), 20 PRs reviewed; 600 credits per PR authored
Top models (share of 1,300 credits in local sessions):
- gpt-6.1-sol: 900 credits (69%)
- gpt-6-luna: 300 credits (23%)
- gemini-3.8-flash: 60 credits (5%)
Top categories (same local sessions):
- Implementation: 700 credits (54%)
- Investigation: 400 credits (31%)
- Planning: 150 credits (12%)
```

### Portkey

When your Pi, omp or OpenCode sessions send messages through Portkey (any provider id that
contains "portkey"), the popover shows a Portkey card under the Copilot numbers, and the
Dashboard has a Portkey tab. The amounts are USD, not Copilot credits. With a Portkey
budget set, the gauge, the runway days and the run-out date combine the Copilot limit in USD
and the Portkey budget, and the gauge draws them in two tones. Copy summary stays Copilot only.

- The card shows the spend this cycle, the request count, the spend by model and by agent, and
  one insight sentence. With Copilot, the cycle is the Copilot cycle. Without Copilot, see "Without Copilot".
- The Portkey tab shows the spend, the requests, the cost per 1,000 priced requests, a model by
  agent table and agent share bars.
- Runway estimates spend from local token counts and known rates. The Portkey tab compares
  those estimates with the totals recorded by each agent and flags differences by model.
  A request with no matching rate keeps its recorded cost. If neither source supplies a cost,
  the request still counts and a note shows how many requests the total excludes.
- Runway makes no call to Portkey. These estimates can differ from your bill. To use the original
  amounts, turn on **Use only costs recorded by agents** in Settings > Sources.
- Set a monthly Portkey budget in Settings to see the dollars left, the days of runway and the
  health color, with the Copilot rules. With Copilot, the budget resets with the Copilot cycle, so when
  the money reaches the reset, the text says "lasts the cycle" instead of a day count. Without Copilot,
  the budget resets on the calendar month (see "Without Copilot").
- The card is hidden when there are no Portkey messages this cycle and no budget.
- The Share image shows the card when the popover shows it, without the note on where the cost
  comes from.
- With a budget, Runway notifications also cover Portkey: the same four notices, once per cycle,
  with the dollar budget in place of credits.
- With Copilot, the Portkey budget is part of the combined gauge, and the menu bar and "Copy summary"
  stay Copilot-only. Without Copilot, Portkey drives the menu bar (see "Without Copilot").

#### Portkey rates

Runway includes standard prices for Fireworks DeepSeek V4.1 Flash 1017 and 1214, Fireworks
GLM 5.3 Flash and Amazon Bedrock global Ergo 1.0. [Rate sources](Core/README.md#portkey-recorded-and-estimated-costs)
are listed in the Core documentation. Each refresh applies the current rates to the current and
previous cycles, including dev containers. Session files stay unchanged.

To add a model or use a negotiated rate, create `~/.config/copilot-runway/portkey-prices.json`.
Use USD per million tokens and the same fields as the Copilot price file. A full Portkey model ID
matches one integration. Omit the `@integration/` prefix to match that upstream path across integrations.

```json
{
  "@example/accounts/fireworks/models/deepseek-v4p1-flash-1214": {
    "standard": { "input": 0.15, "cachedInput": 0.003, "cacheWrite": 0, "output": 0.6 }
  }
}
```

OpenCode 2.6 supports native Portkey discovery with `experimental.portkey`. The gateway catalog
provides model IDs. Check the inferred rates against your route before relying on them. The
setup prompt in Settings > Sources helps configure missing agent prices.

### Without Copilot

When you have no usable Copilot and the app finds Portkey data, it shows Portkey runway or
Portkey spend in place of an error. The mode is on when:

- `gh` is missing.
- You are logged out of `gh` (`gh auth token` fails, or GitHub answers 401).
- GitHub answers with any other 4xx status except 429, for example when the account has no
  Copilot seat, or the response is not what the app expects.

Network errors, 429 and 5xx statuses never turn the mode on. For a GitHub outage in Copilot mode, the app
shows the Copilot error as before. If the mode is already on, an outage keeps it on and the app refreshes the
local Portkey spend. After a good Copilot response in the same run, the app needs a second no-Copilot response,
at least 4 minutes after the first, to switch. At launch, one response is enough. The app does not save the mode between launches.

In this mode:

- The cycle is the calendar month. It resets on the 1st at 00:00 UTC.
- With a Portkey monthly budget, the menu bar shows the percent and the days left of that budget.
  Without a budget, it shows the amount spent this month.
- The header shows a "Portkey only" chip and a sentence on why Copilot data is off.
- With no Portkey requests this month and no budget, the app shows the error and a short card
  that explains how to set a budget.
- The popover and Dashboard hide Copilot credits and GitHub outcomes. Overview and Portkey show
  the available local spending breakdowns in USD.
- "Copy summary" is off. Share sends only the image.

### Dev containers

To include sessions from a local Docker container, open **Settings → Containers**, turn on
**Track dev container usage**, and select the container where the agent runs. For a Compose
stack, choose the development service, such as `web`. Only select containers you trust and
use for your own accounts. Tracking is off by default.

- Runway needs the Docker CLI on your Mac and a local Docker context using a Unix socket.
  The container needs Python 3.8 or newer with SQLite support. No image or repository edits
  are required.
- Every five minutes, on wake and on refresh, Runway uses `docker exec` to read OpenCode 2,
  Pi, omp and Copilot CLI usage. Runway uses the home directory of the devcontainer's
  `remoteUser` when the image declares one in `devcontainer.metadata`. Otherwise it uses
  the default container user's home. Custom data directories, IDE chat and Codex sessions
  are outside this scan.
- In the Dashboard, use **Breakdowns** to see all environments, this Mac, or a selected
  container. The filter covers token counts and breakdowns by model, task, agent, project
  and session. Budgets, charts, notifications and shared summaries keep their overall scope.
  When the same request ID is present in multiple places, the Mac takes priority, followed
  by selected containers in name order. For shared session logs without request IDs,
  Runway matches the session ID and line number. Records with neither ID can count twice.
- Runway never starts a stopped container. Settings shows the last successful sync and any
  errors. Saved usage still counts while the container is stopped or after a rebuild. Deselect
  it to remove its cache or turn tracking off to clear all selections and caches.

### Task categories

The app puts each turn of each local session in one category: Debugging, Implementation,
Review, Investigation, Planning or Uncategorized. Fixed rules on the tool calls of the turn
decide the category, checked in this order: Debugging, Implementation, Review, Planning by agent,
Investigation, Planning by output tokens, Uncategorized. No model call is made.
Portkey requests in a turn get the category of that turn, for the Overview By task card.
See [Category rules](#category-rules).

### Credits per PR authored

When you set a GitHub organization, the app counts your PRs merged and open, and your PRs
reviewed, in that organization for the current cycle, and divides the credits used by the PRs
you authored. See [Credits per PR authored](#credits-per-pr-authored-1).

### Settings

Open Settings with the gear button in the popover. It has 5 tabs:

- General: Open at login, Runway notifications and Colorblind-safe task colors.
- Runway:
  - Gauge shows. Two picture tiles, Credits left (the default) and Credits spent, drawn with
    your current usage. With Credits spent, the menu bar, the popover ring, the dashboard, the
    Share card and Copy summary show the share of credits spent in the cycle. With a Portkey
    budget, the tiles show the Copilot and Portkey split.
  - Count only weekdays. Off by default. When on, the burn rate, run-out date, runway and the
    Portkey days of runway count Monday to Friday only, in your local time zone. The text says
    "workday" instead of "day". Saturdays and Sundays do not add to the burn rate or use up runway.
  - Days off. With Count only weekdays on, click workdays in the calendar of the current cycle to
    mark holidays and vacation days, which the runway skips like weekends.
- Sources:
  - The GitHub account source ("From gh auth. No token stored.").
  - GitHub organization for outcomes. The status line under it shows if gh can search it.
  - Portkey monthly budget in USD. Empty means no budget. The field refuses a negative amount.
  - The path of the price override file.
- Containers lets you select local Docker containers and check the last sync.
- About: the app version, the author, a Star on GitHub link and the license.

## Screenshots

<img width="102" height="33" alt="image" src="https://github.com/user-attachments/assets/5162a701-c3bb-4b6e-863e-428ff33e7e4e" />
<br />

<img width="360" height="472" alt="image" src="https://github.com/user-attachments/assets/c9cde478-4e3f-45cc-b1d6-69777186d076" />


<img width="1305" height="842" alt="image" src="https://github.com/user-attachments/assets/b87826c9-284b-4b38-bce5-e64e268be385" />


<img width="480" height="476" alt="image" src="https://github.com/user-attachments/assets/73d7f4ed-9be3-4746-a274-e9a89d2a2413" />


## Requirements

- macOS 26 (Tahoe) or later.
- The [GitHub CLI](https://cli.github.com) (`gh`), logged in with `gh auth login`. The app looks
  for gh in `/opt/homebrew/bin`, `/usr/local/bin` and `/usr/bin`, because apps opened from Finder
  do not get your shell `PATH`.
- A GitHub Copilot plan with usage-based billing (AI credits).
- Optional: OpenCode, Pi Agent or omp with the `github-copilot` provider, or the Copilot CLI or GitHub
  Copilot app. Without them, the app shows
  the GitHub numbers but no per-model, per-category or daily data.

## Install

### From a Homebrew tap

Install with the fully qualified name:

```sh
brew install --cask wilsonfaustino/tap/copilot-runway
```

Since Homebrew 6.0.0, Homebrew loads code from a third-party tap only after you trust it.
A fully qualified install trusts this one cask and nothing else in the tap
([Tap Trust](https://docs.brew.sh/Tap-Trust)).

When a new version is out, the popover and Settings > About show an Update button. It runs
`brew update --force` and `brew upgrade --cask wilsonfaustino/tap/copilot-runway`, then
relaunches the app. If brew is missing, the app was not installed with the cask, or the update
fails, use Copy brew command and run the command in Terminal.

### With an AI agent

Paste this prompt into an AI coding agent such as Claude Code, OpenCode, Pi or Codex. The agent
installs the app and tells you what to do by hand.

```text
Install Copilot Runway, a macOS menu bar app, on this Mac. Do these steps in order.

1. Run `sw_vers -productVersion`. If the version is lower than 15, stop and tell me.
2. Run `brew --version`. If Homebrew is missing, stop and point me to https://brew.sh.
   Do not install Homebrew without asking me.
3. Run `gh --version`. If gh is missing, run `brew install gh`. Run `gh auth status`.
   If I am not logged in, ask me to run `gh auth login` myself, because it is interactive.
   Never print, copy or ask for my token.
4. Run `brew install --cask wilsonfaustino/tap/copilot-runway`.
5. Run `brew list --cask --versions copilot-runway` and read the installed version.
   Version 1.0.0 and later is signed with a Developer ID and notarized. Tell me that it needs
   no Open Anyway override, and that macOS can still ask me to confirm that I want to open an
   app downloaded from the Internet. Version 0.9.0 and older is ad-hoc signed and not
   notarized. For those, tell me to open the app from /Applications, click Done on the
   warning, then open System Settings > Privacy & Security and click Open Anyway. Do not
   remove the quarantine attribute (xattr) unless I explicitly ask, because that turns off a
   macOS security check.
6. After I confirm I did this, run `pgrep -x CopilotRunway` to check that the app runs.
   Ask me to read the menu bar title. It should show the percent left and the days left,
   for example `62% · 9d`. If it shows `gh missing` or `gh login`, fix gh as in step 3.
7. Tell me that the app is local only and calls only the GitHub API.
```

### First launch

Version 1.0.0 and later is signed with a Developer ID and notarized by Apple. It needs no
"Open Anyway" override. macOS can still show its normal confirmation that the app was
downloaded from the Internet the first time you open it. Click Open.

Version 0.9.0 and older is ad-hoc signed and not notarized. Gatekeeper blocks its first
launch. Click Done on the warning, then click "Open Anyway" in System Settings > Privacy &
Security. See Apple's steps:
[Safely open apps on your Mac](https://support.apple.com/en-us/102445).

### Build from source

Requires Xcode 27.2 or later.

```sh
./scripts/release.sh
```

The script builds the Release configuration, ad-hoc signs the app, verifies the signature
and writes `dist/CopilotRunway-<version>.zip`. It prints the zip's sha256. Unzip it and
move `CopilotRunway.app` to `/Applications`.

To sign with a Developer ID and notarize, set both environment variables:

| Variable | Value |
|---|---|
| `DEVELOPER_ID_IDENTITY` | The codesign identity, for example `Developer ID Application: <name> (<team id>)` |
| `NOTARY_KEYCHAIN_PROFILE` | The name of a notarytool keychain profile |

```sh
DEVELOPER_ID_IDENTITY="Developer ID Application: <name> (<team id>)" \
NOTARY_KEYCHAIN_PROFILE="<profile>" ./scripts/release.sh
```

This needs the team's Developer ID Application certificate in your login keychain and a
notarytool profile. To make the profile, run `xcrun notarytool store-credentials <profile>`.
The script signs with the hardened runtime, sends the app to Apple's notary service, staples
the ticket and checks the app with Gatekeeper. Then it writes the zip. If you set only one of
the two variables, the script stops before it builds. CI builds are ad-hoc signed.

### Terminal command for Linux

`runway` prints the same report as "Copy summary": credits used and left, average daily burn,
projected run-out date, top models and top categories. It works on Debian 12 or later, and also on a Mac.

Releases after 1.8.1 have a package for Debian on amd64. Download `copilot-runway_<version>_amd64.deb` from the
[latest release](https://github.com/wilsonfaustino/copilot-runway/releases/latest), then:

```sh
sudo apt install ./copilot-runway_*_amd64.deb
gh auth login
runway
```

`apt` also installs `gh`, unless you turned off recommended packages. Then run `sudo apt install gh`.
There is no apt repository, so to update, download and install the new package. To remove it, run
`sudo apt remove copilot-runway`.

On other processors, build it from source with [Swift 6.4](https://www.swift.org/install/linux/):

```sh
sudo apt-get install libsqlite3-dev
swift build -c release --product runway --static-swift-stdlib
install -D "$(swift build -c release --show-bin-path)/runway" ~/.local/bin/runway
```

It needs `gh`, logged in with `gh auth login`. It looks in the folders above, then in your `PATH`.
`runway` makes one request to `api.github.com` each time you run it, and it stores nothing.
Errors go to stderr. The exit status is 0 for a report, 1 for an error and 2 for a wrong argument.

It has no Portkey spend, dev containers, weekday mode or GitHub outcomes. If you use these in the
app, some numbers differ.

### Signing and Homebrew policy

Version 1.0.0 and later is signed with a Developer ID and the hardened runtime, and
notarized. CI builds stay ad-hoc signed (`codesign --sign -`) and hold no signing secrets.
The maintainer builds the notarized zip on a Mac and replaces the release asset before
publishing (see "Release" below). Without both variables (see "Build from source" above),
the release script signs ad-hoc and skips the hardened runtime. With an ad-hoc signature,
the hardened runtime's library validation needs a Team ID, so dyld refuses to load
`Core.framework`. Version 0.9.0 and older is ad-hoc signed.

Homebrew policy as of Homebrew 7.0.9 (October 2026):

- Homebrew 5.0.0 deprecated `--no-quarantine`
  ([release notes](https://brew.sh/2025/11/12/homebrew-5.0.0/)). The flag is not in
  Homebrew 6.0.0 or later. The source of `Library/Homebrew/cmd/install.rb` confirms this.
  The flag was removed in the "Homebrew 6 deprecations" commit. There is no replacement
  flag. A notarized app (1.0.0 and later) does not need one.
- Homebrew applies quarantine to cask downloads so that Gatekeeper checks them
  ([Security and Supply Chain](https://docs.brew.sh/Homebrew-Security-and-Supply-Chain)).
- Casks that fail Gatekeeper checks are not allowed in the official Homebrew/homebrew-cask
  repository ([Acceptable Casks](https://docs.brew.sh/Acceptable-Casks)). Homebrew planned to
  disable those casks in September 2026
  ([6.0.0 release notes](https://brew.sh/2026/06/11/homebrew-6.0.0/)). This rule applies to
  the official repository, not to third-party taps. That is why this app ships through its
  own tap.
- Apple's steps for "Open Anyway":
  [Safely open apps on your Mac](https://support.apple.com/en-us/102445).

## How the numbers work

### Runway

GitHub gives the credits used, the credits remaining, the limit and the reset date. The app
calculates the rest:

- Cycle start: the reset date minus one calendar month. The cycle starts and resets at
  midnight UTC.
- Average daily burn: credits used / days since the cycle start. The app counts at least 1 day,
  so the first hours of a cycle do not give a very high burn.
- Days left: credits remaining / average daily burn. The menu bar, the popover and the dashboard
  round it down to whole days. There is no value for an unlimited plan or when no credits are used.
- Run-out date: now plus the days left. It can fall after the reset date.
- Target burn: credits remaining / days until the reset, rounded down. The dashboard shows it when
  the run-out date is before the reset.

Example: 10 days after the cycle start, with 6,000 of 12,000 credits used, the average daily burn is
600 credits/day and the days left are 6,000 / 600 = 10.

### Local credits and the GitHub total

The two totals come from different sources, so they do not match:

- The GitHub total is all Copilot use on your account, from every client and every machine.
- Local credits come from the OpenCode, Pi, omp and Copilot CLI and app session files on this Mac,
  including usage from any selected dev containers.
  The app keeps only assistant messages billed through the `github-copilot` provider (or the `copilot`
  provider without BYOK in Copilot CLI and app sessions) since the cycle start. It prices the tokens of
  each OpenCode, Pi and omp message with the price table. Copilot CLI and app sessions record the
  credits GitHub billed for each request (`totalNanoAiu`), so the app uses those.

So the local total is lower when you also use Copilot in other clients or on other Macs. It can
also differ when the price table is not the same as the rates GitHub billed, or when a model has no
price. The dashboard shows the percent of GitHub credits that local sessions do not explain.
The runway always uses the GitHub numbers. The per-model, per-category, per-agent and daily
numbers use the local credits.

### Prices

Copilot bills AI credits at published per-model rates for input, cached input, cache write and
output tokens. 1 AI credit is $0.01 USD, so credits = USD x 100. The app has a bundled price table
for every model on GitHub's
[Models and pricing for GitHub Copilot](https://docs.github.com/en/copilot/reference/copilot-billing/models-and-pricing)
page: OpenAI GPT-5 to GPT-6.3, Anthropic Claude Haiku, Sonnet, Opus and Fable, Google Gemini,
Microsoft MAI-Code, xAI Grok and Moonshot AI Kimi. Core/README.md has the full list of ids and rates.
For models with a long context tier, the long context rates apply to the whole request when the
prompt is more than the tier threshold (272,000 tokens for most models). The app prices each
message and then adds them per model. Claude Opus 4.8 (fast mode) is not in the table because its
model id is not known.

To change or add a price, write `~/.config/copilot-runway/prices.json`. Each entry replaces the
bundled entry with the same model id. Models not in the file keep the bundled price. All four
`standard` rates are required, in USD per 1 million tokens. `longContextThreshold` and
`longContext` are optional.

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

The `example-model` rates only show the shape. They are not real prices. If the file is not
valid, the app uses the bundled prices and shows "prices.json is invalid. Using bundled prices."
A negative rate makes the whole file not valid. A rate of 0 is valid.

### Category rules

A turn is one user message plus all assistant messages and tool calls until the next user
message. The app checks these rules in this order. The first match wins.

| Category | Rule |
|---|---|
| Debugging | An edit, then a shell call, then an edit of the same file path |
| Implementation | Any edit. Every edited file counts, docs included |
| Review | A shell command that contains `gh pr diff` or `gh pr view`, or a GitHub MCP pull request read (for example `pull_request_read`), and no edits |
| Planning | The OpenCode `plan` agent, no edits and no review command. Read and shell calls do not change this |
| Investigation | Any read or shell call, and no edits |
| Planning | No read, shell or edit calls, and at least 1,000 output tokens |
| Uncategorized | None of the above |

[Core/README.md](Core/README.md) lists which tool names count as read, shell and edit calls.

### Credits per PR authored

Credits per PR authored = credits used (from GitHub) / (PRs merged + PRs open). PRs reviewed show
next to it as a count and are not in the divisor. With 0 PRs there is no value.

The app counts these for your `gh` user in one organization since the cycle start, with
`gh search`:

- PRs opened: PRs you created in the cycle that are open (drafts included) or merged. A PR
  closed without a merge does not count.
- PRs reviewed: PRs by other people where your most recent review was submitted in the cycle.
  Your own PRs are left out.
- Commits: commit search covers only the default branch of each repo, so commits on branches
  that are not merged do not count. The date is the author date, not the push date.

Limits:

- Credits used is all Copilot use on the account, also work outside the organization.
- Search returns at most 1,000 results per query. A count at the cap shows as `1,000+`.
- The search rate limit is low, so outcomes refresh on launch, when the organization changes, and
  at most every 30 minutes. After an error the app keeps the last counts and tries again after
  30 minutes.

## Configuration

The app works with no configuration. Two settings are optional:

| Setting | Where | Default |
|---|---|---|
| GitHub organization for outcomes | Settings window. It saves on Return or when the window closes. | Not set. Outcomes are off. |
| Price overrides | `~/.config/copilot-runway/prices.json` | The bundled price table |

## Development

Requirements: Xcode 27.2 or later.
`CopilotRunway.xcodeproj` is committed. It uses synchronized folders, so new files in `App/`,
`Core/` and `CoreTests/` join their target without a project change.

```sh
xcodebuild -scheme CopilotRunway build
xcodebuild test -scheme CopilotRunway -destination 'platform=macOS'
```

The tests use Swift Testing and cover the Core module.

### Debug demo scenarios

A Debug build accepts `-demo <name>` as a launch argument and shows fixture data. Three names
cover the mode without Copilot:

- `portkey-only`: no Copilot, with a Portkey budget.
- `portkey-only-no-budget`: no Copilot, with Portkey spend and no budget.
- `no-copilot-empty`: no Copilot, no Portkey requests and no budget.

The `typical-portkey` name has the typical Copilot data and Portkey requests with a budget. The Dashboard
shows the Overview, Copilot and Portkey tabs.

### Repo layout

```
CopilotRunway.xcodeproj   Xcode project
App/                 SwiftUI app target: menu bar, popover, dashboard, settings
CLI/                 The `runway` terminal command, built with Package.swift
Core/                Pure logic: usage client, session parsers, prices, runway, categories, outcomes
CoreTests/           Unit tests, with sample sessions in CoreTests/Fixtures/
packaging/Casks/     Homebrew cask
scripts/release.sh   Release build: ad-hoc signed zip in dist/
scripts/build-deb.sh   Debian package of the terminal command in dist/
scripts/upload-release.sh   Notarized build and upload to the draft release
```

The app and the terminal command only render. All parsing, pricing, runway math and categories live in `Core`.
[Core/README.md](Core/README.md) documents the session file paths and formats, the turn and
category rules, the dashboard totals, the summary format, the outcome searches and the price table.

### Release

Bump `MARKETING_VERSION` in the `CopilotRunway` target build settings (Debug and Release) and merge the PR. When the release has user-visible
changes, add an entry for the new version to `WhatsNew.bundledNotes` in `Core/WhatsNew.swift`
in the same PR. Then:

1. Push the tag `vX.Y.Z`. The release workflow builds an ad-hoc signed zip with
   `./scripts/release.sh` and creates a draft release. CI holds no signing secrets.
2. On your Mac, check out the tagged commit. Build the notarized zip, replace the
   release asset and check its digest:

   ```sh
   DEVELOPER_ID_IDENTITY="Developer ID Application: <name> (<team id>)" \
   NOTARY_KEYCHAIN_PROFILE="<profile>" ./scripts/upload-release.sh
   ```

   The script stops unless both variables are set, the working tree is clean, HEAD is the
   tag's commit and the GitHub release is a draft. It runs `./scripts/release.sh`, uploads the
   zip with `--clobber` and fails unless the asset digest equals the local sha256. It does not
   edit notes, publish or touch tags.

3. Edit the draft release notes and click Publish. The sha256 in the draft notes is for the
   ad-hoc zip, so replace it. Add the line `Requires macOS N (<Name>) or later.`, with N from
   `MACOSX_DEPLOYMENT_TARGET`. The CI draft does not have it. The app reads it and does not
   offer an update that this Mac cannot install.
   The `verify` job runs on macOS first. It downloads the zip and
   fails unless the app passes `codesign --verify --deep --strict`, has `TeamIdentifier=PX9G95LY8C`,
   passes `xcrun stapler validate`, and `spctl` reports `Notarized Developer ID` (a warning
   only if the runner has Gatekeeper assessments off). If it fails, upload the notarized zip
   and use "Re-run all jobs" on the release-event run (the run for the published release, not
   the tag-push run). A successful `verify` that is kept on a re-run of failed jobs holds the old
   sha256. Then the `tap` job downloads the zip again, stops if its sha256
   differs from the one `verify` checked, and writes `version` and `sha256` into
   `Casks/copilot-runway.rb` of `wilsonfaustino/homebrew-tap`. The tap updates itself.
4. The "Debian package" workflow also starts when you publish. It builds the `.deb`, installs and runs it on a
   clean Debian, and adds it to the release some minutes later. It is separate from the release workflow, so
   it cannot stop the Mac release. If it fails, re-run it.

The tap step needs the repo secret `HOMEBREW_TAP_TOKEN`: a fine-grained token with contents
write access to `homebrew-tap` only.

## Known limitations

- The credits request uses `api.github.com/copilot_internal/user`, the same request as the
  OpenCode and Pi plugins. It is not part of the documented GitHub REST API, so GitHub can change it.
- Outcomes cover one organization.
- The bundled price table has the models on GitHub's pricing page. Other models show "no price" until
  you add them to `prices.json`. The Gemini 3.7 Flash and 3.8 Flash rates are promotional rates through
  December 31, 2026. The Gemini 4 Argon and Gemini 4 Carbon rates are promotional until
  December 1, 2026. The MAI Code 2 and MAI Code 2 Flash rates are promotional until May 17, 2027.
- The app does not read the older OpenCode JSON file store under
  `~/.local/share/opencode/storage/`.

## Author

Wilson Faustino ([@wilsonfaustino](https://github.com/wilsonfaustino))

## License

MIT. See [LICENSE](LICENSE). One exception: `scripts/xccov-to-sonarqube-generic.sh` is LGPL-3.0,
copied from [SonarSource sonar-scanning-examples](https://github.com/SonarSource/sonar-scanning-examples).
It runs only in CI and is not part of the app.

## Credits

The session file formats for OpenCode and Pi follow the provider docs in
[codeburn](https://github.com/getagentseal/codeburn) (MIT):
[docs/providers/opencode.md](https://github.com/getagentseal/codeburn/blob/main/docs/providers/opencode.md)
and [docs/providers/pi.md](https://github.com/getagentseal/codeburn/blob/main/docs/providers/pi.md).
omp writes the Pi format. The Copilot CLI and app format comes from local sessions, checked against
[docs/providers/copilot.md](https://github.com/getagentseal/codeburn/blob/main/docs/providers/copilot.md).
