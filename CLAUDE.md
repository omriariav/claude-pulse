# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

claude-pulse is a bash script that displays real-time token usage in the Claude Code status line with adaptive density (minimal/regular/heavy) that auto-detects terminal width. Color-coded warnings (green/yellow/red based on percentage thresholds).

## Architecture

The project consists of:

- **`claude-pulse`**: Main bash script for macOS/Linux
- **`claude-pulse.ps1`**: PowerShell version for Windows
- **`red-alert-daemon.sh`**: Background daemon for Pikud HaOref alert polling
- **`install.sh`**: Cross-platform installer
- **`tests/`**: Test suite (run with `bash tests/run_tests.sh`)

### How claude-pulse works

1. Reads JSON input from stdin (provided by Claude Code)
2. **Primary**: Parses transcript JSONL for `input_tokens` (billing API) - includes ALL context
3. **Fallback**: Uses native `context_window` data if transcript unavailable
4. Calculates percentage and applies color coding (green <50%, yellow 50-79%, red 80%+)
5. Converts model ID to friendly name (e.g., "Sonnet 4.5", "Opus 4.6", "Haiku 3.5")
6. Looks up or infers a conversation name (via AI API or fallback)
7. Outputs density-aware statusline (minimal: 1 line, regular/heavy: 2 lines)

### Key implementation details

- Uses `jq` for JSON parsing (macOS/Linux only)
- Billing API `input_tokens` includes: messages + system prompt + tools + MCP tools + memory
- Native `context_window` only includes conversation tokens (missing MCP/system overhead)
- >100% is normal when context exceeds limit - Claude Code will auto-compact
- Context limit defaults to 200k but is dynamically overridden by `context_window.context_window_size` from JSON input (handles 1M context for Opus 4.6 etc.)
- Auto-detects `tac` vs `tail -r` for Linux/macOS compatibility
- ANSI RGB color palette using `$'...'` bash literals (not double-quoted `"\033..."`)

### Adaptive density (v3.0.0)

Three tiers auto-detected from terminal width, overridable with `CLAUDE_PULSE_DENSITY` env var:

- **Minimal** (< 100 cols): Single line, `│` separators, no bar, abbreviated model (`Son4.6`), rates + alerts inline
- **Regular** (100–159 cols): Two lines, emoji dividers (double-space), 10-char bare bar, `%2d` rate padding for alignment
- **Heavy** (≥ 160 cols): Two lines, ` · ` dot separators, 20-char bracketed bar, full branch, optional session cost
- **Taboola** (opt-in only, never auto-detected): Single line, dim `│` separators, mimics `taboola-sales-skills/.claude/statusline.sh` (blue last-folder-only dir via `short_cwd`, green branch + yellow `[↑n ↓n]` ahead/behind + `*`/`+` dirty marker, cyan short model label `model_short` e.g. `Op4.8`). Deliberately emoji-free (matches the reference's slick look) — plain colored tokens only. Uses the reference's exact palette: **standard 16-color ANSI** (`\033[34m` blue, `32` green, `33` yellow, `35` magenta, `36` cyan, `31` red, `\033[2m` dim) — theme-adaptive, *not* claude-pulse's truecolor RGB — and honors **`NO_COLOR`** (taboola branch only; the other densities keep their RGB palette). Enriched with claude-pulse data: **amq-squad** identity for the *current pane* (`amq:<profile>/<session>@<handle>`, e.g. `amq:codex-v2-11-0/v2-11-0@developer`; profile is omitted when it equals the session, so `foo/foo@dev` collapses to `amq:foo@dev`; dim `amq:n/a` when `amq` is installed but the project isn't a squad; yellow `amq:?` when a squad context exists but the active profile can't be proven), model **effort** (magenta, abbreviated `low→L medium→M high→H xhigh→XH max→MAX`), context **remaining %** (health-colored red ≤20 / yellow ≤40 / green, billing-accurate `100 - percent`), **5h/7d/Fable** rate limits (`5h:23% 7d:41% Fable:96%`, health-colored red ≥80 / yellow ≥50 / green), **API cost** (`$0.42`, cents precision, neutral default-fg — cost isn't a health signal), and the **red-alert** indicator (idle daemon compacts to a bare glyph; a live alert keeps its full banner). Fable is capability-detected and omitted when Claude Code does not advertise a separate quota. Respects `CLAUDE_PULSE_HIDE_COST`. Set via `CLAUDE_PULSE_DENSITY=taboola`.
  - **amq-squad detection** (`_resolve_amq_identity`): resolves the **current pane's** profile/session/handle rather than the first profile found on disk — earlier versions read `.workstream` from the nearest `.amq-squad/team.json` (the *default* profile) and so mislabeled panes launched from a *named* profile (e.g. showed the stale default workstream `v1-0-0-reshape` instead of `codex-v2-11-0/v2-11-0`). Precedence ladder (highest first):
    1. **Current env + launch record.** `AM_ROOT` + `AM_ME` point straight at this agent's dir (`$AM_ROOT/agents/$AM_ME`); the amq-squad `launch.json` there (under `extensions/io.github.omriariav.amq-squad/`, or bare) carries the authoritative `team_profile` (null → `default`), `session`, and `handle`. `AM_ROOT` is normalized to absolute (amq may export it relative). When `AM_ME` is absent, this session's agent dirs are matched by tmux pane id (`$TMUX_PANE` vs `.tmux.pane_id`).
    2. **Launch metadata by pane id.** With no `AM_ROOT`, `launch.json` files under the base root are matched to `$TMUX_PANE`.
    - **Pane-id liveness guard (`_amq_launch_alive`, issue #48).** tmux recycles pane ids after panes close, so *both* pane-id match paths above (the tier-1 loop and tier-2) require the record's `agent_pid` to still be alive (`kill -0` — a signal-free existence probe) before trusting the match. A dead pid means the pane id was recycled from a long-gone agent (e.g. a plain session landing in a former squad tree), so the record is skipped rather than shown as the current pane's identity — resolution then degrades honestly to tier 3/4 (`amq:?`/`amq:n/a`). Records from older amq without `agent_pid` keep prior behavior (can't disprove → trust the pane match). The env fast path (tier 1, `AM_ROOT`+`AM_ME`) is **not** gated — it reads *this* process's own env, so it needs no liveness proof. Residual edge (PID reuse *and* pane-id reuse coinciding on one record) is left unguarded; a `started_at` cross-check is the noted follow-up.
    3. **Env/amq-derived session.** `session` = `basename $AM_ROOT`, else `amq env --session-name`; the owning profile is disambiguated from disk by scanning `team.json` + `teams/*.json` for a member/workstream with that session (unique → use it; multiple → ambiguous).
    4. **Discovery fallback** — only when no current identity is provable. A single configured profile shows its workstream as context (`amq:<workstream>`, no `@handle`); multiple profiles with no proof → `amq:?` (degraded marker). Never silently picks the first profile.
    - Base root = `$AM_BASE_ROOT` else the nearest `.agent-mail` walking up from `cwd`; the squad config dir is the nearest `.amq-squad`. The common live-pane path costs ~1 `jq` (reads one `launch.json`) and **no** `amq` subprocess; `amq env` only runs in the tier-3 fallback.

### Responsive wrap (all densities)

When a rendered row is wider than the terminal, it is broken **between segments** onto extra rows instead of Claude Code cutting it off with `…` (the motivating case: `taboola` in a ~47-column phone terminal). One generic mechanism serves every density.

- **Width source: `COLUMNS` only.** Claude Code exports the terminal width as `COLUMNS` for each status line run and documents the usable width as **`COLUMNS - 4`** (`wrap_width`). `tput cols` is *not* trusted for wrapping: the script has no terminal, so it answers the terminfo default (80). With `COLUMNS` unset or not a positive integer (`0`, `abc`, older Claude Code) nothing is wrapped. `CLAUDE_PULSE_WRAP=off` disables it.
- **Byte-identical when not wrapping.** The density `case` lives in `_render_statusline`. With `wrap_width == 0` it is called directly, exactly as before. Otherwise its output is captured (one subshell) and each row goes through `_wrap_row`; a row that fits is returned unchanged.
- **`_wrap_row row sep max`** splits a row at the density's separator exactly as printed (minimal `" ${SEP} "`, regular two spaces, heavy `" · "`, taboola the dim `│`, or plain `" │ "` under `NO_COLOR`) and greedily repacks the segments; the separator at a break is dropped. A separator **inside an open colour span** is not a break point (`_sgr_closed`: the text so far has no SGR code, or its last one is a reset), which is what keeps an alert banner (`MISSILES · city · city`, heavy's own separator inside a red background) whole. A single segment wider than the terminal is left for Claude Code to cut.
- **`_vis_width`** measures display columns without a subprocess: strips SGR codes, then counts under a temporary `LC_ALL=C` so the result is locale-independent — every byte that is not a UTF-8 continuation byte is one column, each 4-byte character (most emoji) one more, plus the BMP icons `⚡`, `✅` and `⏱`. Emoji with VS16 (`✈️ ⚠️ ☢️`) come out as two because the selector counts as one. CJK text (3-byte, double width) is under-counted; such a row can still be cut by Claude Code, as before.
- Alignment padding in regular/heavy (`%2d`, `%4s`) is designed for the two-row form and is kept as-is on wrapped rows.
- PowerShell uses `Join-PulseRow` when a timer is visible. It keeps the original layout for payloads without timers.

Key alignment rules:
- **Regular** line 2: `%2d` for 5h/7d/Fable
- **Heavy** line 2: `%2d` for 5h, `%3d` for 7d/Fable, `%4s` for cost

Env vars: `CLAUDE_PULSE_DENSITY` (minimal/regular/heavy/taboola), `CLAUDE_PULSE_HIDE_RESET` (hide both rate countdowns), `CLAUDE_PULSE_HIDE_DURATION` (hide elapsed session time), `CLAUDE_PULSE_HIDE_COST` (set to hide `💰` in heavy/taboola mode — recommended for Max/Pro users), `CLAUDE_PULSE_HIDE_DIFF` (set to hide `📝` git diff stats), `CLAUDE_PULSE_HIDE_SPEND` (set to hide the `day ~$X` spend segment), `CLAUDE_PULSE_SPEND_FILE` (spend cache path override), `CLAUDE_PULSE_HIDE_REFRESH_HINT` (hide the hint about a missing `refreshInterval`), `CLAUDE_PULSE_WRAP` (`off` disables responsive wrapping), `CLAUDE_PULSE_DEBUG_RATE_LIMITS=1` (one-shot privacy-safe dump of received rate-limit key names — see the Statusline JSON schema section)

### Daily spend segment (`day ~$X`)

Shows today's estimated AI spend, read from a local cache file another tool writes (`~/.cache/spend-today/today.json`, written by `spend-today refresh`; path override `CLAUDE_PULSE_SPEND_FILE`). claude-pulse only reads it — one `jq` call, no transcript scanning, no network. Bash only (not in `claude-pulse.ps1`).

- **Cache shape**: `{"v":1,"day":"YYYY-MM-DD","tz":"<IANA zone>","usd":<number>,"over":<bool>,"updated":"<ISO 8601>"}`. `usd` is floored to whole dollars.
- **Shown only when** `.v == 1`, `.day` is today in the timezone `.tz` names (the *file's* zone, not the machine's), and `.updated` is at most 900 s old (and at most 300 s in the future). Missing, broken, stale or other-day file → nothing, silently.
- **Unresolvable `.tz`** (no TZif file under `${TZDIR:-/usr/share/zoneinfo}` — checked as a regular file starting with the `TZif` magic, so a directory like `Asia` or a non-zone file like `+VERSION` does not count: a typo, an abbreviation like `IST`, or a host without tzdata): `TZ=<bogus> date` does not fail, it prints UTC, so comparing against it would hide a correct cache for hours every day. Instead the day only has to be "today somewhere on Earth" (between the dates at `TZ=UTC+12` and `TZ=UTC-14`, POSIX strings that need no tzdata), and the 900 s freshness check does the rest.
- **`.updated` formats**: `fromdateiso8601` alone accepts only `YYYY-MM-DDTHH:MM:SSZ`, so the `_ts` jq helper also parses fractional seconds and numeric offsets (`.123Z`, `+00:00`, `+0200`, `-05:30`) by regex and applies the offset. Anything else reads as epoch 0, which the age check rejects. Plain `Z` timestamps never touch the regex path (so a jq built without oniguruma still works for them).
- **Hidden while a Red Alert banner is up** (`alert_segment` non-empty: active, pre-alert, recent) so the alert line is byte-identical to what it would be without a spend cache. It still shows beside the idle daemon indicator.
- **Rendering**: dim `day ~$29`; red `day ~$312!` when the cache says `over` (soft cap — an indication only). In minimal/regular/heavy it is prepended to `alert_part`; taboola has its own `_tb_spend` segment between cost and alert.
- **`CLAUDE_PULSE_HIDE_SPEND`** hides it. The test suite sandboxes `CLAUDE_PULSE_SPEND_FILE` and unsets the `CLAUDE_PULSE_HIDE_*` switches in `helpers.sh setup()` so the developer's real cache and settings can't leak into other suites.

### Git diff stats (v3.1.0)

Shows uncommitted changes (staged + unstaged) via `LC_ALL=C git diff HEAD --shortstat`. Color-coded: cyan for file count, green for insertions, red for deletions. Hidden when working tree is clean or `CLAUDE_PULSE_HIDE_DIFF` is set. Works in detached HEAD (gated on `git rev-parse --is-inside-work-tree`, not branch detection). Parsing uses bash `=~` regex (no sed subprocesses). In heavy mode, appears on line 2 with column alignment between model and alert sections.

### Model detection

- **Generic-first parsing (no per-model maintenance)**: modern IDs follow `claude-<family>-<major>-<minor>` and are parsed by one regex (`^claude-(opus|sonnet|haiku)-([0-9]+)-([0-9]+)`), so new releases (Opus 4.8, a future Sonnet 5.0, …) are recognized with **zero code changes**. A ≤2-digit minor guard (bash) / `(?![0-9])` lookahead (PowerShell) rejects 8-digit release dates like `claude-opus-4-20250512` so they don't read as "Opus 4.20250512".
- **Legacy table** handles only irregular IDs the parser can't: version-first names (`claude-3-5-sonnet`, `claude-4-5-haiku`), no-minor base-4 models (`claude-opus-4*` → "Opus 4.5", `claude-sonnet-4*` → "Sonnet 4.5"), and `claude-opus-3`/`claude-3-opus` → "Opus 3", `claude-3-7-sonnet` → "Sonnet 3.7".
- **Unknown IDs** fall back to Claude Code's own `model.display_name` from the statusline JSON (it already computes a friendly name), and only then to the literal "Claude".
- Recognized today: Opus 4.8, Opus 4.7, Opus 4.6, Opus 4.5, Sonnet 4.6, Sonnet 4.5, Sonnet 3.7, Sonnet 3.5, Haiku 4.5, Haiku 3.5, Opus 3 — plus any future modern-scheme release automatically.
- **Effort/thinking level — now exposed** (Claude Code added it after 2.1.114; confirmed present in 2.1.181): `.effort.level` (`low|medium|high|xhigh|max`; `xhigh` covers ultracode; absent when the model doesn't support the param) and `.thinking.enabled`. Parsed into the `effort` variable and rendered by **taboola** mode. The older claim in https://github.com/anthropics/claude-code/issues/31987 is obsolete.

### Conversation name feature

- **Primary: native `session_name`**: Claude Code exposes `session_name` in the statusline JSON input (set by `/rename` or auto-generated). Used directly when present — zero API calls, no caching needed.
- **Fallback (older Claude Code)**: When `session_name` is absent, falls back to: (1) session summary from `sessions-index.json`, (2) first 3 assistant messages from the transcript JSONL
- **AI API providers** (fallback only): Tries Anthropic → OpenAI → Gemini in order; falls back to first 3 words if no API available
- **Caching** (fallback only): Names cached in `~/.cache/claude-pulse/{session_id}.name` with MD5 hash of source text for invalidation
- **Key learning**: `sessions-index.json` only gets populated after a session ends or user runs `/rename` — for active sessions, the transcript fallback is essential
- **Transcript structure**: User-typed prompts are NOT stored as plain text in `type: "user"` entries (those are mostly tool results). The `type: "assistant"` entries with `content[].type == "text"` contain the best topic signals
- API call logic is extracted into reusable functions (`generate_name_via_api` in bash, `Get-ConversationName` in PowerShell) to avoid duplication

### Dynamic tab title (v3.0.0)

- Sets terminal tab title to conversation name via OSC escape sequence (`\033]0;...\007`)
- Only fires when Claude Code doesn't provide its own `session_name` (avoids overwriting `/rename`)
- Sanitizes control characters to prevent terminal escape injection
- Deduped via `~/.cache/claude-pulse/{session_id}.title` — only writes when name changes
- Uses delayed background write (300ms) to fire after Claude Code's own title-setting
- Works across all modern terminals: Warp, iTerm2, WezTerm, Terminal.app, Kitty, Alacritty
- Configurable: `CLAUDE_PULSE_TAB_TITLE=off` to disable (on by default)

### Red Alert feature

- `red-alert-daemon.sh` polls `https://www.oref.org.il/warningMessages/alert/Alerts.json`. The Bash and PowerShell status lines read local state. Keep their category handling and feed indicators in sync.
- State lives in `~/.local/state/claude-pulse/` by default. The daemon writes `red_alert_state.json`, `red_alert_daemon.pid`, `daemon_version` and `feed_status`. The last file contains the PID, Unix timestamp and `checking`, `mock` or `ok`. Only a recent `ok` from the running PID permits green.
- On macOS `update.sh` restarts the daemon after a successful update (`restart_daemon`: launchd label only, never by process name) and checks that the installed version runs. `daemon_restart_requested` stays until that worked; the SessionStart hook processes it too. Nothing after the apply marker may fail the update. No restart after a rollback or without Red Alert settings. The daemon exits after Claude Code closes. On Linux, restart the daemon manually after updates.
- `check_city_filter` warns about a name in `RED_ALERT_CITIES` that matches no city in `districts_eng.json`. It saves the answer in `city_filter_check`, so a redraw stays cheap. Without a usable list it says nothing. It replaces green only, never an alert or a feed notice. Bash only: the PowerShell script has no city list.
- `is_enter_title` in the daemon decides which general messages (live 10 or 14) order people to go inside now. They have the urgent sound and their own cooldown, `enter`. Sounds exist only in the daemon.
- `refreshInterval` in `statusLine` runs the script every few seconds in every window, and Claude Code cancels a run that is still busy. Keep one redraw well under a second: limit slow commands with `run_limited`, save a cache before a slow request, never write the git index (`-c diff.autoRefreshIndex=false`), never start or stop the daemon. `needs_refresh_timer` shows a hint when the user's settings lack the timer. Updates never edit `settings.json`.
- Live numbers differ from historical categories. Live 13 means infiltration. Store it as `cat=infiltration` with `live_cat=13` for older readers. Never infer an all-clear from a number or from a missing one: an entry that names a city but has no number is stored as `cat=unknown`. Without a city it is not an alert. Only confirmed ending titles suppress an update. They never remove an earlier warning.
- “Move near a protected space” (live 10, or 14 saved by 3.7.x) is the only yellow instruction. `is_move_near_title` and `$moveNear` compare the whole title. Every other title is red, and unsure means red. It is drawn after the red warnings, without the cities of an active threat or of an instruction to be inside. The colour tables in `test_alert_routing.sh` and `test_timing.ps1` list every official title.
- The status line never shows Hebrew. `ALERT_TITLES` in `claude-pulse` holds one fixed English text for each title, and `claude-pulse.ps1` has the same lines. Spelling is normalized for that lookup only, never for the colour. Change a text in both scripts and in `tests/alert-titles.tsv`. Never soften one, never drop an unknown title or an unnamed city. The daemon log and the saved state keep the Hebrew original.
- Keep city mappings compatible with Bash 3.2. `cities` and `cities_en` are paired by index, so never sort or filter one alone. Merge active waves of the same type and retain other warnings in `concurrent`. Advance notices can live in `pre_alert`. Display through the later of 60 seconds after the last sighting and 180 seconds after the first.
- `RED_ALERT_MODE=mock` uses offline scenarios. For tests use a temporary HOME and `RED_ALERT_STATE_DIR`, with sound off or a stub player.

- **Testable paths**: `RED_ALERT_STATE_FILE` and `RED_ALERT_PID_FILE` env vars override defaults for isolated testing. Similarly, `CLAUDE_PULSE_CACHE_DIR` overrides `~/.cache/claude-pulse` (name/PR caches, update badges, diagnostics) — the test suite sandboxes it in `helpers.sh setup()` so runs are hermetic against the developer's real cache.

## Development

No build process - pure bash/PowerShell project. To test changes:

```bash
# Test bash script with full JSON input (model, transcript, session)
echo '{"cwd":"/test","model":{"id":"claude-opus-4-6"},"session_id":"SESSION_ID","transcript_path":"PATH_TO_JSONL","context_window":{"total_input_tokens":50000,"total_output_tokens":5000,"context_window_size":200000}}' | ./claude-pulse

# Quick test without conversation name (minimal JSON)
echo '{"cwd":"/test","model":{"id":"claude-opus-4-6"},"context_window":{"total_input_tokens":50000,"total_output_tokens":5000,"context_window_size":200000}}' | ./claude-pulse

# Install locally
./install.sh
# Or manually: cp claude-pulse ~/.claude/statusline-command.sh

# Run tests
bash tests/run_tests.sh

# Test with mock alerts
RED_ALERT_MODE=mock echo '{"cwd":"/test","model":{"id":"claude-opus-4-6"},"context_window":{"total_input_tokens":50000,"total_output_tokens":5000,"context_window_size":200000}}' | ./claude-pulse
```

### OTA update system (v3.0.0)

- **`update.sh`**: Singleton-locked updater triggered by SessionStart hook. Checks GitHub releases (gh CLI for private repos, curl fallback), downloads tarball, verifies SHA256 checksum (fail-closed), validates scripts (syntax + shebang), applies atomically with backup/rollback.
- **`release.sh`**: Builds release tarball, computes SHA256, uploads both as GitHub release assets. Validates version consistency, clean tree, no existing tag.
- **Advice to users**: run `/update-pulse` until it says the new version, then open a new session. In `notify` mode nothing is installed until `/update-pulse` runs.
- **Statusline badges**: `🔄 Updated to vX.Y.Z` (auto-applied) or `🔄 vX.Y.Z available` (notify mode). Read-only file checks, no network I/O.
- **Security**: Domain pinning (github.com only), fail-closed checksums, `umask 077`, crash recovery via `apply_in_progress` marker, stale lock recovery (10 min TTL).
- **Config**: `CLAUDE_PULSE_AUTO_UPDATE` — `auto` (default) or `notify`. `CLAUDE_PULSE_TAB_TITLE` — `on` (default) or `off`.

### Release process

Use `/release` skill or `./release.sh` directly. The skill enforces the full checklist.

**Version bump files** (ALL must match):
1. `claude-pulse` line 2 — `# claude-pulse vX.Y.Z:`
2. `claude-pulse.ps1` line 1 — `# claude-pulse.ps1 vX.Y.Z:`
3. `red-alert-daemon.sh` line 2 — `# red-alert-daemon.sh vX.Y.Z:`
4. `update.sh` line 2 — `# claude-pulse update.sh vX.Y.Z:`

**Documentation updates**:
5. `README.md` — version references + release highlights
6. `RELEASE.md` — add new release entry at the top

**Publish**: `./release.sh` builds tarball + checksums, uploads to GitHub. OTA delivers to users automatically.

## Dependencies

- **macOS/Linux**: bash, jq, curl (for AI API calls)
- **Windows**: PowerShell (built-in)

## Statusline JSON schema

Claude Code provides these fields to the statusline command via stdin:

```
session_id, transcript_path, cwd, model.id, model.display_name,
workspace, version, cost (total_cost_usd, total_duration_ms), context_window (total_input_tokens,
total_output_tokens, context_window_size, used_percentage,
remaining_percentage), rate_limits (five_hour/seven_day .used_percentage/.resets_at — nothing else as of 2.1.207 and 2.1.215),
effort.level, thinking.enabled
```

The [Claude Code status line schema](https://code.claude.com/docs/en/statusline) gives `resets_at` in Unix seconds. At 50% or more, keep a future reset inside its own percentage segment. `cost.total_duration_ms` counts running time across resumes, excluding time while stopped. The existing input filter reads the clock once with `now` and formats each timer independently. Use whole minutes below an hour, hours and minutes below a day, then days and hours. Hide zero remainders. Use `<1m` for less than one minute. No timer reads a transcript. The PowerShell renderer applies the same timer rules in taboola and the shared default layout, omitting the stopwatch for minimal and taboola.

**Not available**: conversation name — still not exposed by Claude Code in the statusline JSON (native `session_name` from `/rename` is, however). Effort/thinking level became available after 2.1.114.

**Fable weekly quota — NOT exposed to statuslines (verified against the 2.1.207 and 2.1.215 binaries)**: `/usage` shows "Current week (Fable)", but that row comes from a separate OAuth fetch (`GET /api/oauth/usage`) rendered only inside the dialog (and mirrored to the SDK-only `get_usage` control request as `rate_limits.model_scoped`). The subtlety (traced in 2.1.215): Claude Code's header parser (`yhu`) *does* read **four** unified buckets — `five_hour`, `seven_day`, `seven_day_overage_included` ("Fable 5 limit"), `overage` — from `anthropic-ratelimit-unified-*` response headers into its in-memory cache (`zxt`), which is the statusline's own data source. But the statusline **serializer** then spreads only `five_hour` and `seven_day` into the payload, dropping the Fable/overage buckets. So the gate is the serializer, not data availability — and it has no model conditional, so switching to the Fable model does **not** surface it. There is no supported, credential-free local source: the OAuth endpoint needs Claude Code's stored credentials, and nothing rate-limit-related is persisted to disk (verified — the state dirs hold no usage data). Nor can it be **derived** from `seven_day`: per [support](https://support.claude.com/en/articles/15424964-claude-fable-5-on-your-plan), on Max/premium Fable *shares* the weekly pool (capped at 50% of it) so its consumption is a non-separable subset of `seven_day`, and on Pro/standard it's a separate usage-credit (`overage`) bucket entirely — either way the numerator isn't in the payload. claude-pulse therefore hides the Fable segment and keeps the payload-based detection (semantic keys → Fable-scoped metadata → `seven_day_overage_included`) so it lights up automatically if a future Claude Code adds the one-line serializer spread ([anthropics/claude-code#27915](https://github.com/anthropics/claude-code/issues/27915)). `CLAUDE_PULSE_DEBUG_RATE_LIMITS=1` writes a one-shot privacy-safe diagnostic (capture time, Claude Code version, model id, rate-limit key names only) to `~/.cache/claude-pulse/rate-limits-debug.json` (path override for tests: `CLAUDE_PULSE_DEBUG_RATE_LIMITS_FILE`); delete the file to re-capture.
