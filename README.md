# AI Agents Usage for Omarchy

A native Omarchy bar widget and panel for local usage, limits, pace, recent history, and model statistics from available Claude Code, Codex, Fireworks, Hermes, Grok, Antigravity, and OpenCode Go records.

## What it does

- Shows available local AI-agent usage records in one bar widget for Claude Code, Codex, Fireworks, Hermes, Grok, Antigravity, and OpenCode Go.
- Claude Code, Codex, Fireworks, Hermes, Grok, Antigravity, and OpenCode Go provider slots are enabled by default; **Claude (Hermes)** is off until you switch it on in Settings, because it reads Hermes's login; other providers can appear through standard records and Hermes route discovery.
- Shows **Local models · this PC** at the foot of the panel, folded to a count until you click it: the coding models in Omarchy's local-models catalog (Omarchy 4.6+, `omarchy models list`) that this machine can download and run, the engine's recommended pick first, with memory, speed, context and download size, and hover naming the `omarchy models use` command. When none fit, it says so and names the catalog models that are too big. `local-models-scan.py` reads the engine's `list.json` and `status.json` under `~/.local/state/omarchy/agent-local/` read-only, under a size cap and without following symlinks; the engine decides the fit, never the panel.
- Ships an in-panel settings view (gear button or `s`) that pins a **default tab** — the chosen harness is shown first and opened every time — and switches individual harnesses off or on; a switched-off harness disappears from the tabs and bar and is skipped by refresh until it is switched back on.
- Marks the Hermes tab with the Nous girl artwork from the Hermes desktop app, bundled locally as `assets/hermes.png` plus a light-surface twin; the marks are part of this repository and no network fetch is ever made for them.
- Displays limits, today, last-7-days, and all-time token cards, a daily activity chart, and model token breakdowns with four model-period filters: **Today**, **7 days**, **1 month** (rolling 30 days), and **All time**.
- Normalizes provider limit records to show only windows actually supplied by upstream providers (session/5-hour, weekly, monthly, reset times, used/limit/remaining, and plan labels).
- Shows a truthful "Limit unavailable / usage-only" status when a provider lacks a safe official quota source, preserving local usage metrics without fabricating quotas.
- Collects Hermes usage from the local `~/.hermes/state.db` database in read-only mode, counting every local session source (TUI, desktop app, delegated subagents, automation) so the totals match Hermes's own insights report.
- Collects Grok CLI usage from documented per-session `usage.json` files under `$GROK_HOME/sessions` (default `~/.grok/sessions`). SuperGrok and X Premium+ weekly/monthly reset meters come from the signed-in Grok CLI over ACP; a reported billing period with an omitted credit percentage reads as zero usage for that period, while SuperGrok Heavy's absent percentage stays unknown. If Omarchy later ships `omarchy-agent-usage-grok`, this plugin defers to that packaged collector and does not write `grok.json` itself.
- Automatically discovers Hermes provider/subscription routes from recorded models and usage, grouping all models and metrics under safe route identities (such as OpenAI Codex, OpenCode Go, Grok API, Grok Subscription, Google Gemini, Anthropic, OpenRouter, and Nous). Hermes’ `xai-oauth` route remains distinct from the API-key `xai` route and is shown as **Grok Subscription**.
- Keeps Hermes API transport modes (e.g., chat_completions, codex_responses, anthropic_messages) aggregated under their respective provider identities without splitting one identity. Distinct identities such as `xai` and `xai-oauth` remain separate.
- Never infers subscriptions from model names alone (for example, grok-4.6 routed through OpenCode Go remains OpenCode Go).
- Writes Hermes’ display record to the user’s local `~/.local/state/omarchy/agents/usage/hermes.json`.
- Writes Grok’s display record to `~/.local/state/omarchy/agents/usage/grok.json` when the packaged Omarchy Grok collector is absent.
- The Hermes and Grok collectors never read or send prompt text, message content, API keys, or credentials. Grok SuperGrok weekly/monthly meters come from the Grok CLI (`grok agent --no-leader stdio`, `_x.ai/billing`); the collector does not read `auth.json` or call billing URLs itself.
- Claude Code, Codex, and Fireworks records are collected through Omarchy’s existing provider tools.
- **Claude (Hermes)** (opt-in: off by default; enable it under Settings → Harnesses) shows the 5-hour and weekly limits of a second Claude subscription that only Hermes is signed in to (`hermes auth add anthropic --type oauth`), next to the Claude Code tab. The collector reads the first Hermes-only `anthropic` OAuth entry in `~/.hermes/auth.json` (or `$HERMES_HOME/auth.json`), skips the `claude_code` entry that the stock Claude collector already reports, also skips any login that is the same account as Claude Code (it asks `https://api.anthropic.com/api/oauth/profile` for each login's account id at most hourly, or as soon as Claude Code changes account, and compares it in memory with `oauthAccount.accountUuid` in `~/.claude.json`), and sends only that entry's access token, as an `Authorization` header, to the fixed `https://api.anthropic.com/api/oauth/usage` endpoint; redirects are refused. It never refreshes the login (Anthropic refresh tokens are single use, so a refresh would sign Hermes out), so after Hermes's copy of the token expires the tab keeps the last measured limits and says how old they are until Hermes next uses that account. The record holds only the pool label, a same-account yes/no per label, a short one-way fingerprint of Claude Code's account id (to notice a change of account) and the limits, never a token or account id.
- Antigravity quota and credit limits are collected from the official CLI (`agy --print /usage` and `/credits`) via a bounded subprocess when Omarchy's native collector is absent.
- OpenCode Go quota comes from the Go plan's own usage endpoint (`https://opencode.ai/zen/go/v1/usage`) with the Go API key, which the collector reads read-only from `OPENCODE_GO_API_KEY` / `OPENCODE_API_KEY`, `~/.hermes/.env`, or OpenCode's own `~/.local/share/opencode/auth.json`; the key is sent only to that fixed HTTPS endpoint and never written into the record. Local Go token statistics merge the Hermes record's `opencode-go` billing route with the OpenCode CLI's own message metadata (model, provider, token counts, timestamp only).
- Optional cross-device aggregation is off by default and is enabled only through the user’s explicit widget settings. Snapshot scans are bounded (at most 64 files, 256 KiB per file, 2 MiB per scan); oversized, empty, non-regular, and symlinked entries are skipped (the read itself refuses to follow a symlink, so a swap after the checks is skipped too), and skipped or truncated input is reported in the panel instead of being loaded. Local provider records and the model-history sidecar are read through the same bounded reader (`sync-scan.sh`), never loaded whole by the shell, and capped scans are reported instead of silently shortened.

The plugin runs with the user’s normal desktop permissions inside the Omarchy shell. Review the source before enabling it, as with every third-party Omarchy plugin.

## Hermes subscription routes

When your local Hermes installation records usage across backend providers, a subscription filter appears within the Hermes tab, folded to the current choice until you click it:

- **Automatic discovery & local-only selector**: The option bar discovers routes directly from models and billing providers in local Hermes usage. It allows switching between "All subscriptions" and specific discovered route groups (e.g., OpenAI Codex, OpenCode Go, Grok API, Grok Subscription, Google Gemini, Anthropic, or Unattributed), filtering the Hermes summary, token cards and daily activity chart, activity metrics (API calls, sessions, active days), and model breakdown. This selector and its route data stay local to the machine running Hermes; route/subscription fields are omitted from synced snapshots and are never transmitted or merged across synced devices.
- **Transport mode aggregation**: Transport modes (such as `chat_completions`, `codex_responses`, `anthropic_messages`) are treated as API transport channels rather than subscriptions, and do not divide a single provider subscription into separate routes.
- **Strict attribution boundaries**: Subscriptions are never inferred from model names alone. Missing, unknown, URL-like, or secret-like metadata safely collapses into an explicit Unattributed fallback.
- **Meaning and local accounting**: Route metrics are calculated entirely from the local `~/.hermes/state.db` database (`session_model_usage`). There is no remote quota, plan, balance, or rate-limit lookup against provider APIs. If you configure multiple accounts that share the exact same provider identifier, their metrics are grouped under that provider route.

## Model-token periods

The **TOKENS BY MODEL** section defaults to **Today** and offers four local-calendar filters: **Today**, **7 days**, **1 month** (today plus the previous 29 days), and **All time**. The panel renders all valid models in the selected period; it does not silently truncate the list.

Hovering any model row opens a small card with the tokens behind that model's total: **In**, **Out**, **Cache read**, and **Cache write**, with an em dash for a bucket the record does not report. Records without per-bucket detail show a single Total row instead.

- Hermes publishes exact per-model period totals directly from its read-only usage tables.
- Older/native provider records that expose only current-day and cumulative model totals are tracked by the local hidden `~/.local/state/omarchy/agents/usage/.model-history.json` sidecar. It reads standard usage records only, keeps at most 31 daily buckets, and begins 7-day/month coverage at the first safe observation; it never assigns historical all-time totals to the first day.
- The sidecar is local-only, mode `0600`, atomic, and contains only bounded provider/model token aggregates. It never reads transcripts, prompts, conversations, databases, credentials, or endpoints. Native provider records remain authoritative whenever they publish a period.
- Providers that do not publish model-token history show a generic unavailable message; quota and credit fields are never relabeled as token usage.

## Interface

Version 1.11.0 refreshes the dashboard with a wider layout, clearer provider and subscription filters, usage totals and the daily chart before secondary details, and compact refresh, settings, and close controls. The panel uses an opaque, theme-coloured reading surface without changing global theme settings. That visual refresh did not change collector logic, token accounting, settings persistence, or process protections.

Version 1.14.2 makes the **Claude (Hermes)** tab notice at the next refresh that Claude Code has signed in to a different account; before, both Claude tabs could show the same account for up to an hour. Version 1.14.1 fixes the **All Time** card, which showed 0 for providers that publish only per-model totals (Claude Code and Grok); it now adds those up, matching the All time model list. Version 1.14.0 reorganises the dashboard. Limits and prepaid balance now sit above the token cards for providers that report them, the Hermes subscription filter folds into one line, API calls, sessions and active days share a line under the chart, and the model period filter sits beside its heading. The bar icon shows a red dot when **any** enabled provider has used 90% of a limit or has 10% of its prepaid credit left, and hovering names it; before, only the tab last opened could warn. A limit whose reset time has passed is dimmed, says so, and no longer warns. Marks are looked up by name instead of by probing files, which ends the missing-image warnings in the shell log.

Version 1.13.1 stops the **Claude (Hermes)** tab repeating Claude Code's account: when a Hermes login is the same Claude account Claude Code is signed in to, the tab skips it and shows the next one. Version 1.13.0 adds the **Local models · this PC** section, a searchable Settings harness list with record names and marks for every provider Omarchy collects, and retires Omarchy's stale `agy` record, which duplicated Antigravity. Version 1.12.2 closes three review findings: the bounded reader opens each record with `O_NOFOLLOW`, so an entry swapped for a symlink after its checks is refused instead of followed out of the folder; the plugin's own collectors write records as mode `0600`; and an oversized Grok reply line is refused before it is parsed. Version 1.12.1 makes that tab opt-in: nothing reads `auth.json` or calls Anthropic until you switch it on in Settings. Version 1.12.0 added the **Claude (Hermes)** tab for a second Claude subscription signed in to Hermes (see the feature list above for exactly what it reads and sends).

Version 1.11.4 bounds every internal read for the marketplace review: Antigravity CLI output, Grok RPC replies, the Hermes usage query and whole-file reads are capped inside the collectors, and the panel now reads usage records only through the bounded scan helper (see [Bounded reads inside the collectors](#bounded-reads-inside-the-collectors)). Records refresh after each collector run and once a minute. Version 1.11.3 keeps Claude Code and Grok refreshing on Omarchy 4.5. Omarchy's stock collectors now require `OMARCHY_PATH`, so the plugin passes the fixed `/usr/share/omarchy` root in its otherwise minimal child environment. The stock Hermes and `agy` collectors are skipped, because this plugin's own Hermes and Antigravity collectors already write those records.

Version 1.11.2 refuses a redirect from the usage endpoint instead of reading that reply. Version 1.11.1 caps the final usage download at 64 KiB. A larger reply is discarded before parsing, and the quota is reported unavailable. Local token totals are unchanged.

![AI Agents Usage dashboard in Labra with sample data, showing provider tabs, limits, Today, Last 7 Days, All Time, daily activity, and tokens by model](preview.png)

### Theme previews

These are real captures of the same local dashboard after switching Omarchy themes. Backgrounds, text, cards, chart bars, and borders follow the active theme without restarting the shell; the dashboard layout stays the same. Provider artwork keeps its original colours. The usage shown is made-up sample data; every installation shows its own records.

| Labra | Catppuccin | Catppuccin Latte |
| --- | --- | --- |
| ![Dashboard in Labra](docs/screenshots/labra.png) | ![Dashboard in Catppuccin dark](docs/screenshots/catppuccin.png) | ![Dashboard in Catppuccin Latte light](docs/screenshots/catppuccin-latte.png) |

## Settings

A gear button in the panel hero (or the `s` key; Esc returns) opens the in-panel settings view:

- **Harnesses** — an on/off switch per harness: Claude Code, Codex, Fireworks, Hermes, Grok, Antigravity, plus any other discovered route, the plugin's own first and the rest alphabetical, each under the name its record gives and with its mark. A search field (`/` focuses it, Esc clears it, Enter toggles a single match) filters the list by name or id. Omarchy's stock `agy` record is not listed, because this plugin's own Antigravity collector replaces it. A switched-off harness disappears from the tabs and the bar, and its collector is skipped until it is switched back on here. If every harness is switched off, the bar icon stays clickable so the settings view remains reachable.
- **Default tab on open** — pin any enabled harness to the front: it is shown first in the tab row and opened every time the panel opens. **Auto** restores the natural order and opens the last tab you viewed.

Both write through the shell's own widget-settings API into this widget's inline entry in `~/.config/omarchy/shell.json`, so they persist exactly like any other widget setting and survive plugin updates. They can also be set from the CLI:

```bash
omarchy bar set io.github.murali-lns.agents-usage defaultProvider hermes
```

(Any harness id works, e.g. `codex`, `grok`; an empty value restores Auto.)

## Requirements

- Omarchy Quattro with the Omarchy shell running.
- Python 3 for Hermes collection.
- Omarchy’s built-in agent usage tools for Claude Code, Codex, and Fireworks records.
- A local Grok CLI home (`~/.grok` or `$GROK_HOME`) for the Grok tab when Omarchy has not yet shipped `omarchy-agent-usage-grok`.
- A Hermes installation and local `~/.hermes/state.db` are needed for Hermes statistics; the widget remains usable without Hermes.
- An Antigravity CLI installation (`agy`) is needed for Antigravity quota and credit meters; the widget remains usable without Antigravity.
- An OpenCode Go subscription and its API key (in `OPENCODE_GO_API_KEY`, `~/.hermes/.env`, or OpenCode's `auth.json`) are needed for the Go tab's quota meters; without a key the tab still reports local OpenCode Go token usage.

## Install

```bash
omarchy plugin add https://github.com/Murali-lns/omarchy-agents-usage.git --enable
```

The standard Omarchy plugin command clones and validates the repository. It runs with ordinary user permissions and this repository has no install hook.

## Remove

```bash
omarchy plugin remove io.github.murali-lns.agents-usage
```

Removing the plugin removes only its installed plugin directory and shell entry. It does not remove Hermes data, agent records, or user configuration.

## Update

```bash
omarchy plugin update io.github.murali-lns.agents-usage
```

## Manual refresh

```bash
omarchy-shell io.github.murali-lns.agents-usage refresh
```

## Process boundary

Every command the plugin runs (the collectors, the shared Omarchy updater, the bounded record and sync reader, and the process-group reaper itself) is launched through a supervisor (`supervised-run.sh`):

- **Dedicated process group per command.** The supervisor re-execs itself through the pinned `/usr/bin/setsid` so the direct child leads its own process group and session (PID == PGID == SID), re-verifies that ownership from `/proc` before the command runs, and refuses to run anything otherwise. A hard deadline TERMs the child; the supervisor traps that signal and forwards TERM to its entire group (the command pipeline runs backgrounded so the trap fires promptly, and the trap disarms its own handler first so the group-wide signal cannot race the exit path). The bounded reaper (`reap-group.sh`) validates group ownership again and completes the KILL escalation of exactly that group — so no descendant survives a timeout, even if the reaper itself were unavailable. Reap requests are serialized through a queue: the single reaper process is never reconfigured mid-run, so overlapping timeouts each get their own cleanup.
- **Producer-side stream caps.** stdout and stderr are each relayed through a pinned `head -c` cap (256 KiB per stream) before they can reach the long-lived shell process, so a flooding child is severed at the pipe instead of being buffered. The sync scan has its own wider cap above the helper's 2 MiB budget.
- **No PATH resolution.** Every binary and interpreter is invoked by absolute trusted path (`/usr/bin/bash`, `/usr/bin/python3`, `/usr/bin/setsid`, `/usr/bin/head`, the Omarchy updater under `/usr/share/omarchy`), children get a cleared environment plus an explicit `HOME` and the fixed `OMARCHY_PATH=/usr/share/omarchy` only, and no shebang is ever consulted.
- **Grandchildren stay in the group.** The two collectors that start an external CLI (`agy` for Antigravity, `grok agent stdio` for Grok) start it without a new session, so the CLI and anything it spawns stay in the supervised group and the deadline TERM/KILL reaches them. The Antigravity CLI also has its own 15 s per-call deadline and the Grok RPC a 12 s per-request deadline inside the 120 s supervisor deadline.

## Bounded reads inside the collectors

The supervisor caps what a collector can send to the shell. Inside each collector, every read of external data is bounded too, so a large or hostile input cannot exhaust the collector before its deadline:

- **Claude (Hermes) usage reply:** read with `read(limit + 1)` and discarded past 64 KiB (or when `Content-Length` already exceeds it); a redirect is refused before any body is read.
- **Antigravity CLI output:** read in chunks while the CLI runs; if it passes 64 KiB the CLI is killed and its output discarded (it is never fully captured first).
- **Grok ACP replies:** read with `os.read` into the collector's own buffer, never `readline()`. One reply line may be at most 256 KiB and one request may read at most 1 MiB in total, or the request fails.
- **Hermes database:** the usage query streams rows (no `fetchall`), newest first, stops after 200,000 rows and then says so in the record, and cuts text columns in SQL (session id 128, model 200, route 64 characters).
- **OpenCode database:** the message query has a 200,000-row `LIMIT` and cuts the model and session ids in SQL.
- **Whole-file reads** (Grok `usage.json` files, the OpenCode key files, cached records, records read by the model-history sidecar): read with a byte cap judged on the bytes actually read, so a file that grows after a size check still cannot be loaded beyond its cap.
- **The shell:** usage records, the sidecar and synced snapshots reach QML only through `sync-scan.sh` (at most 64 files, 256 KiB each, 2 MiB per scan). The only `FileView`s left are a write-only one for this machine's sync snapshot (`preload: false`, so its target is never read) and `/etc/hostname`.

## Filesystem and native dependencies

| What | Path | Access |
|---|---|---|
| Usage records | `$XDG_STATE_HOME/omarchy/agents/usage/*.json` (default `~/.local/state/...`) | Read through `sync-scan.sh`; the plugin writes `hermes.json`, `grok.json`, `antigravity.json`, `opencode-go.json`, `claude-hermes.json` and `.model-history.json` by same-directory temp file and atomic rename (an interrupted run can leave a `.<id>.*.tmp` file, which is never read) |
| Hermes database | `$HERMES_HOME/state.db` or `~/.hermes/state.db` | Read-only SQLite (`mode=ro`, `query_only`) |
| OpenCode database | `~/.local/share/opencode/opencode.db` | Read-only SQLite |
| OpenCode Go key | `OPENCODE_GO_API_KEY` / `OPENCODE_API_KEY`, `~/.hermes/.env`, `~/.local/share/opencode/auth.json` | Read-only, 64 KiB cap |
| Hermes Claude login | `$HERMES_HOME/auth.json` or `~/.hermes/auth.json` | Read-only, 1 MiB cap; only the access token of the first Hermes-only `anthropic` OAuth entry that is not Claude Code's account is used, sent to `https://api.anthropic.com/api/oauth/usage` (and each entry's token to `/api/oauth/profile`, at most hourly, to tell accounts apart) (10 s timeout, 64 KiB reply cap, redirects refused), never refreshed or written |
| Grok usage | `$GROK_HOME/sessions/*/usage.json` (default `~/.grok`) | Read-only, 2 MiB per file |
| Sync folder | the folder set in the widget settings (off by default) | `mkdir -p`, one write-only snapshot, bounded reads |
| Host name | `/etc/hostname` | Read for the default sync device name |

Native programs the plugin relies on, all by absolute path: `/usr/bin/bash`, `/usr/bin/python3` (standard library only, including `sqlite3` with SQLite's built-in JSON functions), `/usr/bin/setsid`, `/usr/bin/head`, `/usr/bin/find`, `/usr/bin/stat`, `/usr/bin/sleep`, `/usr/bin/mkdir`, and Omarchy's own `/usr/share/omarchy/bin/omarchy-agent-usage-update` with its stock collectors. Two user-installed CLIs are optional and found in fixed user locations: `agy` (`ANTIGRAVITY_CLI`, then `~/.local/bin`, `/usr/local/bin`, `/usr/bin`, `~/.gemini/antigravity-cli/bin`) and `grok` (`GROK_BIN`, then `$GROK_HOME/bin`, `~/.local/bin`, mise shims). Neither is installed or updated by the plugin.

## Privacy and data boundaries

The Hermes collector reads only the active Hermes database path selected by `HERMES_HOME`, or `~/.hermes/state.db` when that variable is unset. It counts every session source (terminal, desktop app, delegated subagents and automation, as `hermes insights` does) and aggregates counts and token totals by model and discovered provider route. The OpenCode Go collector resolves the Go API key read-only from `OPENCODE_GO_API_KEY` / `OPENCODE_API_KEY`, `~/.hermes/.env`, or `~/.local/share/opencode/auth.json`, sends it only as an `Authorization` header to the fixed `https://opencode.ai/zen/go/v1/usage` endpoint, and never writes it into a record, a snapshot, or a log; from the OpenCode CLI it reads only numeric message metadata (model id, provider id, token counts, timestamp) and from Hermes only the aggregate `opencode-go` route, never prompts or message content. The model-history sidecar reads only standard Omarchy usage JSON records and stores bounded local period totals; it never opens a provider database or transcript. Route/subscription data remains local-only and is deliberately omitted from synced snapshots; synced aggregation contains provider-level count and model totals only. The cross-device scan helper reads at most 64 snapshot files of 256 KiB each within a 2 MiB per-scan budget, rejects symlinked and non-regular entries, and bounds every parsed array, key, string, and number before merging. The repository contains no user database, generated usage JSON, shell configuration, cache, credential, API key, prompt, or message content.

## License and attribution

This project is MIT-licensed. Parts of the QML widget are adapted from Omarchy’s Agents shell plugin. See [`LICENSE`](LICENSE) and [`NOTICE.md`](NOTICE.md) for attribution.
