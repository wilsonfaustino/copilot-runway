# Copilot Runway (working name)

A native macOS menu bar app that shows GitHub Copilot AI credit usage as **runway**:
how much is left, how fast it burns, and where it goes. Built for a team of Mac users
on Copilot usage-based billing who code through OpenCode, Pi Agent, omp, the Copilot CLI and the GitHub Copilot app with
GPT-6.1 Sol, GPT-6 Luna and Gemini 3.8 Flash.

Codeburn already covers spend across agents. This app covers what codeburn does not:
the Copilot limit as the primary view, burn rate, projected run-out date, and
credits spent per kind of task.

## Principles (non-negotiable)

- **Zero setup.** Install, open, see numbers. Reuse the user's existing `gh` auth.
  Auto-detect OpenCode, Pi, omp, Copilot CLI and Copilot app session files. No config file required to start.
- **Local only.** No telemetry, no backend. The only network calls go to the GitHub API.
  The app must say this on its first screen.
- **Insights over numbers.** Prefer a sentence that changes behavior over another table.
- **Thin UI, tested core.** All parsing, pricing, runway math and categorization live in a
  pure Swift module with unit tests. Views only render.

## Stack

- The Xcode project (`CopilotRunway.xcodeproj`, JSON format `project.xcproj`, Xcode 27.2 or later) is committed and uses synchronized folders for `App`, `Core` and `CoreTests`.
- `Package.swift` builds `Core`, `CoreTests` and the `runway` terminal command (`CLI`) for Linux. `Core` must compile on macOS and Linux. The `linux` CI job checks this.
- `scripts/build-deb.sh` builds the Debian package of `runway`. `.github/workflows/deb.yml` tests it on each PR and adds it to a published release. It stays out of `release.yml`, because `scripts/finish-release.sh` fails when a job there fails.
- Not sandboxed (distributed via Homebrew cask, not the App Store), so shelling out to `gh` is allowed

## Data sources

1. **Credits used and limit.** Wilson's existing OpenCode/Pi plugin already polls this every
   5 minutes with his `gh` account. Its code is in `reference/`. Port that exact call.
   Do not guess a different endpoint. Get the token with `gh auth token`.
   Note: the reference plugins send the Copilot OAuth token from `auth.json`, not the `gh` token.
   Confirm the endpoint accepts the `gh` token before you build on it.
   Token handling: keep the token in memory only, for the length of one request. Send it only in the
   `Authorization` header to `api.github.com`. Never log it, print it, write it to disk or
   `UserDefaults`, put it in a URL, or include it in error messages or "Copy summary" output.
2. **Per-model token usage.** OpenCode, Pi, omp, the Copilot CLI and the Copilot app write local session files. Locate and parse them.
   Codeburn (MIT) documents both formats: `docs/providers/opencode.md` and `docs/providers/pi.md`
   in github.com/getagentseal/codeburn. Document the paths you find in `Core/README.md`.
3. **Pricing.** Copilot credits are consumed at published API rates per model (input, output,
   cached tokens). Ship a small bundled price table for Sol, Luna and Gemini 3.8 Flash and allow a JSON override
   at `~/.config/copilot-runway/prices.json`.
4. **GitHub outcomes (later milestone).** `gh search prs/commits` scoped to `@me` and one org.

## Milestones

Do **one milestone per session**. Stop at the end of each, summarize what changed and how
to verify it, and wait for review. Do not start the next milestone on your own.

### M3. Task categories
Deterministic rules from tool calls in each session turn. No model calls.

| Category | Signal |
|---|---|
| Investigation | reads, greps, shell commands, no edits |
| Planning | OpenCode plan agent, or long turns with no tool calls |
| Implementation | edits or writes to source files |
| Debugging | edit, run, edit the same file again |
| Review | `gh pr diff` / `gh pr view` in shell, no edits |

Each rule gets unit tests with fixture sessions in `CoreTests/Fixtures/`.

### M6. Distribution
- Homebrew tap with a cask, signed and notarized build.
- Decision (2026-10-15): releases were ad-hoc signed, not notarized.
- Decision (2026-10-31): sign with the Developer ID of the team PX9G95LY8C.
- `scripts/release.sh` is ad-hoc by default, without hardened runtime. Library validation needs a Team ID, and dyld refuses `Core.framework` under an ad-hoc signature. With `DEVELOPER_ID_IDENTITY` and `NOTARY_KEYCHAIN_PROFILE` set, it signs with hardened runtime and a timestamp, notarizes, staples and checks with spctl.
- CI builds stay ad-hoc and hold no signing secrets (decision 2026-10-31).
- The maintainer runs `scripts/upload-release.sh` locally. It builds the notarized zip with `scripts/release.sh`, replaces the draft release asset (`gh release upload --clobber`) and checks the asset digest. Notes and Publish stay manual.
- After the "Release X.Y.Z" PR merges, run `scripts/finish-release.sh upload` (tag, wait for the draft, notarized upload). After the release is published, `scripts/finish-release.sh check` waits for `verify` and `tap` and prints the cask. The script reads the identity and notary profile from the local git config (`runway.signingIdentity`, `runway.notaryProfile`). If they are missing, ask the user. Do not search shell history or the keychain for them.
- The `verify` job in `release.yml` runs on the xcode-27 image before the `tap` job. It fails unless the release zip passes `codesign --verify --deep --strict`, has `TeamIdentifier=PX9G95LY8C`, passes `xcrun stapler validate`, and `spctl` reports `Notarized Developer ID` (a warning only when the runner has Gatekeeper assessments off). The `tap` job fails if its sha256 differs from the one `verify` checked.
- Notarization starts with 1.0.0. Versions 0.9.0 and older are ad-hoc signed.
- Ask the user before choosing or using any identity.
- Creating repos or releases is outward-facing, so ask first.

## Out of scope

Jira integration, team or org-wide aggregation, Windows, a Linux desktop UI, any backend, telemetry.
If a task seems to need one of these, stop and ask.

A terminal command for Linux (Debian) is in scope (decision 2026-12-22). It uses the same `Core`.

## Code style

- Never use em dashes anywhere, including comments, strings and docs
- 2-space indent, LF line endings, UTF-8, trim trailing whitespace, final newline
- Small types with clear names. No protocols or abstractions until a second implementation exists.

## Agent skills

### Issue tracker

Issues and specs live in GitHub Issues (gh CLI). See `docs/agents/issue-tracker.md`.

### Triage labels

Default five labels: needs-triage, needs-info, ready-for-agent, ready-for-human, wontfix. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.
