---
name: update-pulse
description: Check for claude-pulse updates and apply them
user_invocable: true
---

# Update claude-pulse

Check for new releases and apply updates.

## Steps

### 1. Show current version

Read line 2 of `~/.claude/statusline-command.sh` to extract the current version:
```bash
sed -n '2s/.*v\([0-9.]*\).*/\1/p' ~/.claude/statusline-command.sh
```

Display it to the user.

### 2. Check for staged update (notify mode)

If `~/.cache/claude-pulse/update_available` exists, a new version is already staged:
- Read the version from line 1
- Read the staging path from line 2
- Ask the user: "v{version} is staged and ready. Apply now?" using `AskUserQuestion`
- If yes: run `~/.claude/update.sh` with `CLAUDE_PULSE_AUTO_UPDATE=auto` to apply
- If no: done

### 3. Force check for updates

If no staged update, run the updater with rate limit bypass:
```bash
rm -f ~/.cache/claude-pulse/last_update_check && ~/.claude/update.sh
```

### 4. Report result

Check `~/.cache/claude-pulse/update_notification` — if it exists, the update was applied:
- Show: "Updated to v{version}!"

Check `~/.cache/claude-pulse/update_available` — notify mode:
- Show: "v{version} available, not installed yet. Run /update-pulse again to apply." In notify mode nothing is installed before that.

If neither file exists:
- Show: "Already up to date (v{current_version})"

If an update was applied, read the version again as in step 1 and show it. Then tell the user what is left to do:
- **macOS:** "Open a new Claude Code session." From v3.8.1 on, the updater also restarts the alert daemon at once. If `~/.local/state/claude-pulse/daemon_restart_requested` still exists, the old daemon may still run until that new session.
- **Linux:** "Open a new Claude Code session, and restart the alert daemon by hand if you use Red Alert."
- **Windows:** the updater does not include the Windows script. Copy the new `claude-pulse.ps1` by hand, as described in the README.

### 5. Offer the redraw timer

Do this step every time, also when no update was found. Check if the status line has a redraw timer:
```bash
jq -r 'if (.statusLine.command // "" | contains("statusline-command.sh")) and (.statusLine | has("refreshInterval") | not) then "MISSING" else "OK" end' ~/.claude/settings.json
```

If it prints `MISSING`, ask with `AskUserQuestion`: "Redraw the status line every 3 seconds? Without this, a quiet window can show an old sign or miss a new alert." Options: "Yes (recommended)", "No".
- **Yes:** Read then Edit `~/.claude/settings.json`. Add `"refreshInterval": 3` to `statusLine` and change nothing else.
- **No:** change nothing. Tell the user that `"CLAUDE_PULSE_HIDE_REFRESH_HINT": "1"` in `env` hides the reminder.

### 6. Show changelog (optional)

If an update was applied or is available, fetch the release notes:
```bash
curl -s "https://api.github.com/repos/omriariav/claude-pulse/releases/latest" | jq -r '.body // "No changelog available"'
```

Display the changelog to the user.
