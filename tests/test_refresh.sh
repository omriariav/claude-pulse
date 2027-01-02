#!/bin/bash
# With "refreshInterval" the status line runs every few seconds. Test the
# setting, the hint when it is missing, and that one redraw stays cheap.
source "$(dirname "$0")/helpers.sh"
setup
export HOME="$TEST_TMPDIR/home" RED_ALERT_SOUND=off
unset RED_ALERT_MODE RED_ALERT_CITIES CLAUDE_CONFIG_DIR CLAUDE_PULSE_HIDE_REFRESH_HINT
unset ANTHROPIC_API_KEY OPENAI_API_KEY GEMINI_API_KEY
SETTINGS="$HOME/.claude/settings.json"
HINT="Alerts can be old: run /update-pulse"
mkdir -p "$HOME/.claude" "$TEST_TMPDIR/bin" "$TEST_TMPDIR/project/.claude"

echo "Testing install.sh..."
# No network and no live service.
for tool in curl launchctl; do printf '#!/bin/bash\nexit 1\n' > "$TEST_TMPDIR/bin/$tool"; chmod +x "$TEST_TMPDIR/bin/$tool"; done
install_with() {
    if [[ -n "$1" ]]; then printf '%s' "$1" > "$SETTINGS"; else rm -f "$SETTINGS"; fi
    ( cd "$SCRIPT_DIR" && PATH="$TEST_TMPDIR/bin:$PATH" OSTYPE=linux-gnu /bin/bash ./install.sh <<< "" >/dev/null 2>&1 )
    jq -cS "${2:-.statusLine}" "$SETTINGS"
}
ours='"command":"~/.claude/statusline-command.sh"'
assert_equals "$(install_with "")" "{$ours,\"refreshInterval\":3,\"type\":\"command\"}" "new install has the timer"
assert_equals "$(install_with "{\"statusLine\":{\"type\":\"command\",$ours,\"refreshInterval\":10,\"padding\":2}}")" \
    "{$ours,\"padding\":2,\"refreshInterval\":10,\"type\":\"command\"}" "the user's interval and padding stay"
assert_equals "$(install_with "{\"statusLine\":{\"type\":\"command\",$ours,\"hideVimModeIndicator\":true}}")" \
    "{$ours,\"hideVimModeIndicator\":true,\"refreshInterval\":3,\"type\":\"command\"}" "the timer is added next to other fields"
assert_equals "$(install_with '{"statusLine":null,"env":{"A":"1"},"model":"x"}' '[.env.A, .model, .statusLine.refreshInterval]')" '["1","x",3]' "other settings stay"

echo "Testing the hint..."
setup_mock_daemon
export RED_ALERT_MODE=all
in_project="{\"cwd\":\"/test\",\"workspace\":{\"project_dir\":\"$TEST_TMPDIR/project\"}}"
without="{\"statusLine\":{\"type\":\"command\",$ours},\"env\":{\"X\":\"{}\"}}"
with="{\"statusLine\": {\"type\": \"command\", $ours, \"refreshInterval\": 5}}"
for density in minimal regular heavy taboola; do
    printf '%s' "$without" > "$SETTINGS"
    output=$(run_pulse "$in_project" "$density")
    assert_contains "$output" "🟡 $HINT" "$density hint without the timer"
    assert_not_contains "$output" "🟢" "$density hint replaces green"
    assert_not_contains "$(CLAUDE_PULSE_HIDE_REFRESH_HINT=1 run_pulse "$in_project" "$density")" "$HINT" "$density hint can be turned off"
    assert_not_contains "$(RED_ALERT_MODE='' run_pulse "$in_project" "$density")" "$HINT" "$density no hint without Red Alert"
    setup_mock_state 1 '["Haifa"]'
    output=$(run_pulse "$in_project" "$density")
    assert_contains "$output" "MISSILES" "$density alert is shown"
    assert_not_contains "$output" "$HINT" "$density alert has priority"
    rm -f "$RED_ALERT_STATE_FILE"
    printf '%s' "$with" > "$SETTINGS"
    output=$(run_pulse "$in_project" "$density")
    assert_contains "$output" "🟢" "$density green with the timer"
    assert_not_contains "$output" "$HINT" "$density no hint with the timer"
done
printf '%s' "$without" | jq . > "$SETTINGS"
assert_contains "$(run_pulse "$in_project")" "$HINT" "settings on many lines"
jq '.hooks = {a: "~/.claude/statusline-command.sh"} | .statusLine.command = "my-line.sh"' "$SETTINGS" > "$TEST_TMPDIR/s" && cp "$TEST_TMPDIR/s" "$SETTINGS"
assert_contains "$(run_pulse "$in_project")" "🟢" "another status line: no hint"
for text in '{}' '' 'broken {"statusLine":' '{"statusLine":"~/.claude/statusline-command.sh"}'; do
    printf '%s' "$text" > "$SETTINGS"
    assert_contains "$(run_pulse "$in_project")" "🟢" "no hint for settings: $text"
done
rm -f "$SETTINGS"
assert_contains "$(run_pulse "$in_project")" "🟢" "no settings file: no hint"
printf '%s' "$without" > "$SETTINGS"
for file in settings.json settings.local.json; do
    printf '{"statusLine":{}}' > "$TEST_TMPDIR/project/.claude/$file"
    assert_contains "$(run_pulse "$in_project")" "🟢" "not sure, $file in the project has a statusLine: no hint"
    printf '{"env":{}}' > "$TEST_TMPDIR/project/.claude/$file"
    assert_contains "$(run_pulse "$in_project")" "$HINT" "$file without a statusLine changes nothing"
done
assert_contains "$(CLAUDE_CONFIG_DIR=/elsewhere run_pulse "$in_project")" "🟢" "another settings folder: no hint"
rm -f "$RED_ALERT_STATE_DIR/feed_status"
assert_not_contains "$(run_pulse "$in_project")" "$HINT" "a stale feed is more important"
setup_mock_daemon
before=$(ls -l "$SETTINGS"; cat "$SETTINGS"); run_pulse "$in_project" >/dev/null
assert_equals "$(ls -l "$SETTINGS"; cat "$SETTINGS")" "$before" "a redraw never changes the settings"
unset RED_ALERT_MODE

echo "Testing what one redraw does..."
repo="$TEST_TMPDIR/repo"
git init -q -b feature "$repo"
git -C "$repo" config user.name test; git -C "$repo" config user.email test@example.invalid; git -C "$repo" config commit.gpgsign false
printf 'a\n' > "$repo/same"; printf 'a\n' > "$repo/changed"
git -C "$repo" add .; git -C "$repo" commit -qm one
printf 'b\n' >> "$repo/changed"
touch -t 202001010000 "$repo/same"  # only the time differs, git would refresh the index
index_state() { ls -lT "$repo/.git/index" 2>/dev/null || stat -c '%y %i' "$repo/.git/index"; ls -i "$repo/.git/index"; }
before=$(index_state)
# macOS checks a new executable at its first run, which can take over a second.
# Run each stub once, so that this does not count against the time limits.
printf '#!/bin/bash\n[[ "$1" == warm ]] && exit\necho x >> "%s/gh.log"\n' "$TEST_TMPDIR" > "$TEST_TMPDIR/bin/gh"; chmod +x "$TEST_TMPDIR/bin/gh"
"$TEST_TMPDIR/bin/gh" warm
for density in heavy taboola; do
    output=$(PATH="$TEST_TMPDIR/bin:$PATH" run_pulse "{\"cwd\":\"$repo\"}" "$density")
    [[ "$density" == heavy ]] && assert_contains "$output" "1 file" "diff is shown"
    [[ "$density" == taboola ]] && assert_contains "$output" "*" "dirty marker is shown"
    assert_equals "$(index_state)" "$before" "$density does not write the git index"
done
assert_equals "$(wc -l < "$TEST_TMPDIR/gh.log" | tr -d ' ')" 1 "one pull request lookup for many redraws"

# A repository too large for the timer. The alert must still be shown in time.
real_git=$(command -v git)
cat > "$TEST_TMPDIR/bin/git" <<EOF
#!/bin/bash
case " \$* " in *" diff "*) echo x >> "$TEST_TMPDIR/diff.log"; exec sleep 8 ;; esac
exec "$real_git" "\$@"
EOF
chmod +x "$TEST_TMPDIR/bin/git"
"$TEST_TMPDIR/bin/git" --version >/dev/null
setup_mock_state 1 '["Haifa"]'
for density in heavy taboola; do
    rm -rf "$CLAUDE_PULSE_CACHE_DIR"; : > "$TEST_TMPDIR/diff.log"
    start=$(date +%s)
    for run in 1 2 3; do
        output=$(PATH="$TEST_TMPDIR/bin:$PATH" RED_ALERT_MODE=all run_pulse "{\"cwd\":\"$repo\"}" "$density")
        assert_contains "$output" "MISSILES" "$density alert in a slow repository, run $run"
    done
    took=$(( $(date +%s) - start ))
    (( took <= 5 )) && took=ok
    assert_equals "$took" ok "$density three redraws in a slow repository"
    assert_equals "$(wc -l < "$TEST_TMPDIR/diff.log" | tr -d ' ')" 1 "$density slow diff is not tried again at once"
done

# Only the staged diff is slow. Taboola asks for it after a clean working tree.
git -C "$repo" add changed
cat > "$TEST_TMPDIR/bin/git" <<EOF
#!/bin/bash
case " \$* " in *" diff --cached "*) exec sleep 8 ;; esac
exec "$real_git" "\$@"
EOF
"$TEST_TMPDIR/bin/git" --version >/dev/null
setup_mock_state 1 '["Haifa"]'
rm -rf "$CLAUDE_PULSE_CACHE_DIR"
start=$(date +%s)
output=$(PATH="$TEST_TMPDIR/bin:$PATH" RED_ALERT_MODE=all run_pulse "{\"cwd\":\"$repo\"}" taboola)
took=$(( $(date +%s) - start ))
(( took <= 3 )) && took=ok
assert_equals "$took" ok "taboola redraw with a slow staged diff"
assert_contains "$output" "MISSILES" "taboola alert with a slow staged diff"
assert_not_contains "$output" "+" "no staged marker when too slow to know"
rm -rf "$CLAUDE_PULSE_CACHE_DIR"
assert_contains "$(run_pulse "{\"cwd\":\"$repo\"}" taboola)" "+" "staged marker is shown"
rm -f "$TEST_TMPDIR/bin/git" "$RED_ALERT_STATE_FILE"

# The newest usage of this session, without reading the rest of the transcript.
transcript="$TEST_TMPDIR/one.jsonl"
{
    echo 'not json'
    echo '{"sessionId":"s1","message":{"usage":{"input_tokens":10000}}}'
    echo '{"sessionId":"s1","type":"assistant","message":{"content":[{"type":"text","text":"Fix the login page"}],"usage":{"input_tokens":1000,"cache_read_input_tokens":98000,"cache_creation_input_tokens":1000}}}'
    echo '{"sessionId":"s2","message":{"usage":{"input_tokens":150000}}}'
    echo '{"sessionId":"s1","message":{"content":[]}}'
} > "$transcript"
session="{\"session_id\":\"s1\",\"transcript_path\":\"$transcript\"}"
assert_contains "$(CLAUDE_PULSE_TAB_TITLE=off run_pulse "$session")" " 50%" "newest usage of the session"

# A name request that is cancelled is not sent again, and the name is shown.
sed 1d "$transcript" > "$TEST_TMPDIR/two.jsonl"
session="{\"session_id\":\"s1\",\"transcript_path\":\"$TEST_TMPDIR/two.jsonl\"}"
# The stub ends by itself. Nothing here searches for processes to stop.
printf '#!/bin/bash\n[[ "$1" == warm ]] && exit\necho x >> "%s/curl.log"\nexec sleep 4\n' "$TEST_TMPDIR" > "$TEST_TMPDIR/bin/curl"
"$TEST_TMPDIR/bin/curl" warm
json=$(jq -nc --argjson more "$session" '{cwd:"/test",model:{id:"claude-opus-4-6"}} + $more')
printf '%s' "$json" > "$TEST_TMPDIR/json"
for run in 1 2 3; do
    PATH="$TEST_TMPDIR/bin:$PATH" ANTHROPIC_API_KEY=test CLAUDE_PULSE_TAB_TITLE=off CLAUDE_PULSE_DENSITY=heavy \
        "$SCRIPT_DIR/claude-pulse" < "$TEST_TMPDIR/json" > "$TEST_TMPDIR/out" 2>/dev/null &
    pulse=$!
    sleep 1.5
    # Stop this one process, and only if it is still the child started above.
    [[ "$(ps -o ppid= -p "$pulse" | tr -d ' ')" == "$$" ]] && kill "$pulse"
    wait "$pulse" 2>/dev/null
done
assert_equals "$(wc -l < "$TEST_TMPDIR/curl.log" | tr -d ' ')" 1 "one name request, though the run was cancelled"
assert_contains "$(cat "$TEST_TMPDIR/out")" "Fix the login" "the next redraw has a name"

# Two open sessions must not rewrite the tab title for ever.
sed 's/s1/s3/; s/Fix the login page/Write more tests/' "$TEST_TMPDIR/two.jsonl" > "$TEST_TMPDIR/three.jsonl"
other="{\"session_id\":\"s3\",\"transcript_path\":\"$TEST_TMPDIR/three.jsonl\"}"
# Without a terminal of its own, so that no title is written to the real one.
run_detached() {
    jq -nc --argjson more "$1" '{cwd:"/test",model:{id:"claude-opus-4-6"}} + $more' |
        CLAUDE_PULSE_DENSITY=heavy python3 -I -c 'import os, sys; os.setsid(); os.execv(sys.argv[1], sys.argv[1:])' "$SCRIPT_DIR/claude-pulse" >/dev/null 2>&1
}
run_detached "$session"; run_detached "$other"
assert_equals "$(find "$CLAUDE_PULSE_CACHE_DIR" -name '*.title' | wc -l | tr -d ' ')" 2 "each session has its own title"
find "$CLAUDE_PULSE_CACHE_DIR" -type f -exec touch -t 202001010000 {} +
for run in 1 2; do run_detached "$session"; run_detached "$other"; done
assert_equals "$(find "$CLAUDE_PULSE_CACHE_DIR" -type f -newermt 2021-01-01)" "" "no cache file is written again"

# The request for a restart is written once, not at every redraw.
export RED_ALERT_MODE=all
marker="$RED_ALERT_STATE_DIR/daemon_restart_requested"
cp "$SCRIPT_DIR/red-alert-daemon.sh" "$HOME/.claude/"
echo 1.0.0 > "$RED_ALERT_STATE_DIR/daemon_version"
for state in outdated stopped; do
    [[ "$state" == stopped ]] && rm -f "$RED_ALERT_PID_FILE"
    rm -f "$marker"; run_pulse >/dev/null
    assert_equals "$([[ -e "$marker" ]] && echo yes)" yes "$state daemon: restart requested"
    touch -t 202001010000 "$marker"; run_pulse >/dev/null
    assert_equals "$(find "$marker" -newermt 2021-01-01)" "" "$state daemon: request not written again"
done

cleanup
report
