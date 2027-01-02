#!/bin/bash
# test_ota_update.sh: End-to-end OTA update simulation
# Serve a local patch release and verify successful and interrupted updates.

set -euo pipefail

PASS=0
FAIL=0
SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

pass() { PASS=$((PASS + 1)); printf "  \033[32mPASS\033[0m %s\n" "$1"; }
fail() { FAIL=$((FAIL + 1)); printf "  \033[31mFAIL\033[0m %s\n" "$1"; }
check() { if eval "$2"; then pass "$1"; else fail "$1 — $2"; fi; }

# --- Setup isolated test environment ---
TEST_DIR=$(mktemp -d)
export HOME="$TEST_DIR/home"
FAKE_CLAUDE_DIR="$HOME/.claude"
FAKE_CACHE_DIR="$HOME/.cache/claude-pulse"
FAKE_STATE_DIR="$HOME/.local/state/claude-pulse"
FAKE_STAGING="${FAKE_CACHE_DIR}/staging"
MOCK_RELEASE_DIR="${TEST_DIR}/mock-release"
MOCK_SERVER_PORT=$((RANDOM % 10000 + 20000))
MOCK_SERVER_PID=""

cleanup() {
    if [[ -n "$MOCK_SERVER_PID" ]]; then
        kill "$MOCK_SERVER_PID" 2>/dev/null || true
        wait "$MOCK_SERVER_PID" 2>/dev/null || true
    fi
    rm -rf "$TEST_DIR"
}
trap cleanup EXIT

mkdir -p "$FAKE_CLAUDE_DIR" "$FAKE_CACHE_DIR" "$FAKE_STATE_DIR" "$MOCK_RELEASE_DIR"

# A restart is tried after a successful update. Never contact launchd.
mkdir "$TEST_DIR/bin"
export LAUNCHCTL_LOG="$TEST_DIR/launchctl.log"
: > "$LAUNCHCTL_LOG"
cat > "$TEST_DIR/bin/launchctl" <<'SH'
#!/bin/bash
printf '%s\n' "$@" "" >> "$LAUNCHCTL_LOG"
SH
chmod +x "$TEST_DIR/bin/launchctl"
export PATH="$TEST_DIR/bin:$PATH"
unset BASH_ENV RED_ALERT_MODE RED_ALERT_CITIES CLAUDE_PULSE_CACHE_DIR
PULSE_INPUT='{"cwd":"/test","model":{"id":"claude-opus-4-6"},"context_window":{"total_input_tokens":50000,"total_output_tokens":5000,"context_window_size":200000}}'

run_update() {
    if [[ "$(command -v launchctl)" != "$TEST_DIR/bin/launchctl" ]]; then
        echo "Refusing to run updater without fake launchctl" >&2
        exit 1
    fi
    CLAUDE_PULSE_AUTO_UPDATE="$1" bash "${2:-$TEST_DIR/test_update.sh}" 2>&1
}

# Both BSD and GNU sed accept a backup suffix attached to -i.
edit_fixture() {
    sed -i.bak "$1" "$2"
    rm -f "$2.bak"
}

echo "=== OTA Update QA Test ==="
echo "Test dir: $TEST_DIR"
echo ""

# --- Phase 1: Install the current version ---
echo "--- Setup: Install current version ---"
cp "$SCRIPT_DIR/claude-pulse" "$FAKE_CLAUDE_DIR/statusline-command.sh"
cp "$SCRIPT_DIR/red-alert-daemon.sh" "$FAKE_CLAUDE_DIR/red-alert-daemon.sh"
cp "$SCRIPT_DIR/update.sh" "$FAKE_CLAUDE_DIR/update.sh"
chmod +x "$FAKE_CLAUDE_DIR"/*.sh

current_ver=$(sed -n '2s/.*v\([0-9.]*\).*/\1/p' "$FAKE_CLAUDE_DIR/statusline-command.sh")
echo "Installed version: v${current_ver}"
check "current version extracted" '[[ -n "$current_ver" ]]'

# --- Phase 2: Create fake release (current version + 0.0.1) ---
echo ""
# Compute fake version: bump patch by 1
_cur_patch=${current_ver##*.}
FAKE_VER="${current_ver%.*}.$((_cur_patch + 1))"
echo "--- Setup: Create fake v${FAKE_VER} release ---"
FAKE_RELEASE_SRC="${MOCK_RELEASE_DIR}/omriariav-claude-pulse-abc1234"
mkdir -p "$FAKE_RELEASE_SRC/static" "$FAKE_RELEASE_SRC/commands"

# Copy real files and bump version
cp "$SCRIPT_DIR/claude-pulse" "$FAKE_RELEASE_SRC/claude-pulse"
cp "$SCRIPT_DIR/red-alert-daemon.sh" "$FAKE_RELEASE_SRC/red-alert-daemon.sh"
cp "$SCRIPT_DIR/update.sh" "$FAKE_RELEASE_SRC/update.sh"

# Copy command files (management skills)
for cmd in setup-statusline update-pulse uninstall-statusline uninstall-red-alert; do
    cp "$SCRIPT_DIR/.claude/commands/${cmd}.md" "$FAKE_RELEASE_SRC/commands/" 2>/dev/null || \
        echo "# placeholder ${cmd}" > "$FAKE_RELEASE_SRC/commands/${cmd}.md"
done

# Bump version in the fake release
edit_fixture "s/v${current_ver}/v${FAKE_VER}/" "$FAKE_RELEASE_SRC/claude-pulse"
edit_fixture "s/v${current_ver}/v${FAKE_VER}/" "$FAKE_RELEASE_SRC/red-alert-daemon.sh"
edit_fixture "s/v${current_ver}/v${FAKE_VER}/" "$FAKE_RELEASE_SRC/update.sh"

# Create tarball (GitHub format: top-level directory)
(cd "$MOCK_RELEASE_DIR" && tar czf release.tar.gz omriariav-claude-pulse-abc1234/)
check "tarball created" '[[ -f "$MOCK_RELEASE_DIR/release.tar.gz" ]]'

new_ver_in_tarball=$(tar -xzOf "$MOCK_RELEASE_DIR/release.tar.gz" omriariav-claude-pulse-abc1234/claude-pulse 2>/dev/null | sed -n '2s/.*v\([0-9.]*\).*/\1/p')
check "tarball has v${FAKE_VER}" '[[ "$new_ver_in_tarball" == "$FAKE_VER" ]]'

# --- Phase 3: Start mock HTTP server ---
echo ""
echo "--- Setup: Start mock HTTP server ---"

# Generate SHA256 checksum for the tarball
TARBALL_HASH=$(shasum -a 256 "$MOCK_RELEASE_DIR/release.tar.gz" | cut -d' ' -f1)
echo "${TARBALL_HASH}  claude-pulse-v${FAKE_VER}.tar.gz" > "${MOCK_RELEASE_DIR}/checksums.sha256"

# Create mock GitHub API response (with release assets for checksum verification)
cat > "${MOCK_RELEASE_DIR}/api_response.json" <<EOF
{
  "tag_name": "v${FAKE_VER}",
  "tarball_url": "http://localhost:${MOCK_SERVER_PORT}/release.tar.gz",
  "name": "v${FAKE_VER}",
  "body": "Test release for OTA QA",
  "assets": [
    {
      "name": "claude-pulse-v${FAKE_VER}.tar.gz",
      "browser_download_url": "http://localhost:${MOCK_SERVER_PORT}/release.tar.gz"
    },
    {
      "name": "checksums.sha256",
      "browser_download_url": "http://localhost:${MOCK_SERVER_PORT}/checksums.sha256"
    }
  ]
}
EOF

# Start simple HTTP server
REQUEST_LOG="$TEST_DIR/requests.log"
(cd "$MOCK_RELEASE_DIR" && exec python3 -m http.server "$MOCK_SERVER_PORT" --bind 127.0.0.1 >/dev/null 2>>"$REQUEST_LOG") &
MOCK_SERVER_PID=$!

# Poll for readiness instead of a fixed sleep — a loaded CI runner can take
# well over a second to bind the port, which previously flaked as a failure.
mock_server_ready=""
for _ in $(seq 1 30); do
    if curl -sf "http://localhost:${MOCK_SERVER_PORT}/api_response.json" > /dev/null 2>&1; then
        mock_server_ready=1
        break
    fi
    # Bail early if the server process died (e.g. port already in use).
    kill -0 "$MOCK_SERVER_PID" 2>/dev/null || break
    sleep 0.5
done

# Verify server is running
if [[ -n "$mock_server_ready" ]]; then
    pass "mock server running on port $MOCK_SERVER_PORT"
else
    fail "mock server failed to start"
    echo "Cannot continue without mock server"
    exit 1
fi

# --- Phase 4: Create patched update.sh for testing ---
echo ""
echo "--- Test: Semver comparison ---"

# Source just the semver function for unit testing
eval "$(sed -n '/^semver_gt/,/^}/p' "$SCRIPT_DIR/update.sh")"
if semver_gt "3.0.1" "3.0.0"; then pass "3.0.1 > 3.0.0"; else fail "3.0.1 > 3.0.0"; fi
if semver_gt "3.1.0" "3.0.9"; then pass "3.1.0 > 3.0.9"; else fail "3.1.0 > 3.0.9"; fi
if ! semver_gt "3.0.0" "3.0.0"; then pass "3.0.0 == 3.0.0 (not gt)"; else fail "3.0.0 == 3.0.0"; fi
if ! semver_gt "2.9.0" "3.0.0"; then pass "2.9.0 < 3.0.0 (not gt)"; else fail "2.9.0 < 3.0.0"; fi

# Create patched update.sh: keep the real paths under the temporary HOME
cp "$SCRIPT_DIR/update.sh" "${TEST_DIR}/test_update.sh"
chmod +x "${TEST_DIR}/test_update.sh"
# Override GitHub API URL to point at local mock server
edit_fixture "s|https://api.github.com/repos/\${REPO}/releases/latest|http://localhost:${MOCK_SERVER_PORT}/api_response.json|" "${TEST_DIR}/test_update.sh"
# Remove HTTPS-only restriction for local HTTP mock server
edit_fixture "s|--proto '=https' --tlsv1.2 ||g" "${TEST_DIR}/test_update.sh"
# The fake launchctl starts nothing. Do not wait long for a daemon.
edit_fixture 's/^RESTART_WAIT=15 .*/RESTART_WAIT=1/' "${TEST_DIR}/test_update.sh"
check "restart wait shortened" 'grep -qx "RESTART_WAIT=1" "${TEST_DIR}/test_update.sh"'
# Disable gh CLI in test (mock server is HTTP, not GitHub API)
edit_fixture 's|command -v gh|command -v _gh_disabled_for_test|g' "${TEST_DIR}/test_update.sh"
# Allow localhost in domain pinning for mock server
edit_fixture "s|ALLOWED_HOSTS=\"github.com api.github.com\"|ALLOWED_HOSTS=\"github.com api.github.com localhost\"|" "${TEST_DIR}/test_update.sh"

# --- Phase 5: Rejected releases and interrupted apply ---
UPDATE_LOG="$FAKE_STATE_DIR/update.log"
ARCHIVE="$MOCK_RELEASE_DIR/release.tar.gz"

check_old_install() {
    local scenario="$1" file source output
    for file in statusline-command.sh red-alert-daemon.sh update.sh; do
        source="$SCRIPT_DIR/$file"
        if [[ "$file" == statusline-command.sh ]]; then source="$SCRIPT_DIR/claude-pulse"; fi
        if cmp -s "$source" "$FAKE_CLAUDE_DIR/$file" && [[ -x "$FAKE_CLAUDE_DIR/$file" ]] &&
            bash -n "$FAKE_CLAUDE_DIR/$file"; then
            pass "$scenario: original $file intact and executable"
        else
            fail "$scenario: original $file missing, changed or unusable"
        fi
    done
    # Exercise the installed entry point without starting the daemon or updater.
    if output=$(CLAUDE_PULSE_DENSITY=heavy "$FAKE_CLAUDE_DIR/statusline-command.sh" \
        <<< "$PULSE_INPUT") &&
        [[ "$output" == *"Opus 4.6"* ]]; then
        pass "$scenario: installed statusline runs"
    else
        fail "$scenario: installed statusline failed"
    fi
}

check_rejected_archive() {
    local scenario="$1" reason="$2" hash
    # Recompute the checksum so the broken archive reaches validation.
    hash=$(shasum -a 256 "$ARCHIVE" | cut -d' ' -f1)
    echo "$hash  claude-pulse-v$FAKE_VER.tar.gz" > "$MOCK_RELEASE_DIR/checksums.sha256"
    rm -f "$FAKE_CACHE_DIR/last_update_check"
    : > "$UPDATE_LOG"
    if run_update auto; then
        fail "$scenario: updater accepted the archive"
    else
        pass "$scenario: updater rejected the archive"
    fi
    check "$scenario: checksum verified" 'grep -Fq "Checksum verified" "$UPDATE_LOG"'
    check "$scenario: logged $reason" 'grep -Fq "$reason" "$UPDATE_LOG"'
    check "$scenario: staging removed" '[[ ! -e "$FAKE_STAGING" ]]'
    check_old_install "$scenario"
}

echo "--- Test: Invalid archives with matching checksums ---"
cp "$ARCHIVE" "$TEST_DIR/good.tar.gz"
head -c 32 "$TEST_DIR/good.tar.gz" > "$ARCHIVE"
check_rejected_archive "truncated archive" "Extraction failed"

(cd "$MOCK_RELEASE_DIR" && tar czf release.tar.gz \
    omriariav-claude-pulse-abc1234/claude-pulse omriariav-claude-pulse-abc1234/update.sh)
check_rejected_archive "missing daemon" "Validation failed: missing red-alert-daemon.sh"
cp "$TEST_DIR/good.tar.gz" "$ARCHIVE"
echo "$TARBALL_HASH  claude-pulse-v$FAKE_VER.tar.gz" > "$MOCK_RELEASE_DIR/checksums.sha256"

echo "--- Test: Interrupted apply ---"
# Stop just after the first real swap, before the daemon or updater is replaced.
interrupted="$TEST_DIR/interrupted.sh"
cp "$TEST_DIR/test_update.sh" "$interrupted"
edit_fixture '/mv -f .*\/statusline-command\.sh"$/s/$/; exit 97/' "$interrupted"
rm -f "$FAKE_CACHE_DIR/last_update_check"
: > "$UPDATE_LOG"
: > "$REQUEST_LOG"
status=0
run_update auto "$interrupted" || status=$?
if [[ "$status" == 97 ]] && cmp -s "$FAKE_RELEASE_SRC/claude-pulse" "$FAKE_CLAUDE_DIR/statusline-command.sh"; then
    pass "interrupted after first swap"
else
    fail "did not interrupt after the first swap (exit $status)"
fi
check "daemon not swapped" 'cmp -s "$SCRIPT_DIR/red-alert-daemon.sh" "$FAKE_CLAUDE_DIR/red-alert-daemon.sh"'
check "apply marker survives interruption" '[[ -f "$FAKE_CACHE_DIR/apply_in_progress" ]]'

# Keep the real check timestamp and the newer release available on retry.
check "interrupted updater checked for a release" 'grep -Fq "GET /api_response.json" "$REQUEST_LOG"'
: > "$REQUEST_LOG"
mkdir "$FAKE_CACHE_DIR/update.lock"
run_update auto
check "held lock defers recovery" '[[ -f "$FAKE_CACHE_DIR/apply_in_progress" ]] && cmp -s "$FAKE_RELEASE_SRC/claude-pulse" "$FAKE_CLAUDE_DIR/statusline-command.sh"'
rmdir "$FAKE_CACHE_DIR/update.lock"

run_update auto
check "logged interrupted apply and rollback" 'grep -Fq "Crash recovery: incomplete apply of v$FAKE_VER detected, rolling back to v$current_ver" "$UPDATE_LOG"'
check "recovery cleared apply marker" '[[ ! -e "$FAKE_CACHE_DIR/apply_in_progress" ]]'
check "immediate recovery made no HTTP requests" '[[ ! -s "$REQUEST_LOG" ]]'
check_old_install "interrupted apply"

run_update auto
check "ordinary retry within the hour made no HTTP requests" '[[ ! -s "$REQUEST_LOG" ]]'

check "no restart without a successful update" '[[ ! -s "$LAUNCHCTL_LOG" && ! -e "$FAKE_STATE_DIR/daemon_restart_requested" ]]'

echo "--- Test: Failed health check ---"
unhealthy="$TEST_DIR/unhealthy.sh"
cp "$TEST_DIR/test_update.sh" "$unhealthy"
edit_fixture 's/^    new_ver=\$(get_installed_version)$/    new_ver=0.0.0/' "$unhealthy"
rm -f "$FAKE_CACHE_DIR/last_update_check"
: > "$UPDATE_LOG"
RED_ALERT_MODE=all run_update auto "$unhealthy" || true
check "failed health check rolls back" 'grep -Fq "Rolled back to v$current_ver" "$UPDATE_LOG"'
check "no restart after a rollback" '[[ ! -s "$LAUNCHCTL_LOG" && ! -e "$FAKE_STATE_DIR/daemon_restart_requested" ]]'
check_old_install "failed health check"

echo "--- Test: Full OTA auto-update flow ---"
# Make the successful apply create its own backup.
rm -rf "$FAKE_CACHE_DIR/versions/v$current_ver"
: > "$UPDATE_LOG"
rm -f "${FAKE_CACHE_DIR}/last_update_check"

# Run auto-update, for a Red Alert user whose daemon does not come back
status=0
RED_ALERT_MODE=all run_update auto || status=$?
check "a failed restart does not fail the update" '[[ "$status" == 0 && ! -e "$FAKE_CACHE_DIR/apply_in_progress" ]]'

# Verify results
echo ""
echo "--- Verify: Auto-update results ---"

updated_ver=$(sed -n '2s/.*v\([0-9.]*\).*/\1/p' "$FAKE_CLAUDE_DIR/statusline-command.sh")
check "statusline updated to v${FAKE_VER}" '[[ "$updated_ver" == "$FAKE_VER" ]]'

daemon_ver=$(sed -n '2s/.*v\([0-9.]*\).*/\1/p' "$FAKE_CLAUDE_DIR/red-alert-daemon.sh")
check "daemon updated to v${FAKE_VER}" '[[ "$daemon_ver" == "$FAKE_VER" ]]'

updater_ver=$(sed -n '2s/.*v\([0-9.]*\).*/\1/p' "$FAKE_CLAUDE_DIR/update.sh" 2>/dev/null || echo "")
check "update.sh self-updated to v${FAKE_VER}" '[[ "$updater_ver" == "$FAKE_VER" ]]'

check "backup directory created" '[[ -d "$FAKE_CACHE_DIR/versions/v${current_ver}" ]]'

backup_ver=$(sed -n '2s/.*v\([0-9.]*\).*/\1/p' "$FAKE_CACHE_DIR/versions/v${current_ver}/statusline-command.sh" 2>/dev/null)
check "backup has original v${current_ver}" '[[ "$backup_ver" == "$current_ver" ]]'

check "update notification file created" '[[ -f "$FAKE_CACHE_DIR/update_notification" ]]'

notif_ver=$(head -1 "$FAKE_CACHE_DIR/update_notification" 2>/dev/null)
check "notification shows v${FAKE_VER}" '[[ "$notif_ver" == "$FAKE_VER" ]]'

check "restart request stays after a failed restart" '[[ "$(cat "$FAKE_STATE_DIR/daemon_restart_requested")" == "$FAKE_VER" ]]'
service="gui/$(id -u)/com.claude-pulse.red-alert"
if [[ "$OSTYPE" == darwin* ]]; then
    check "failed restart is logged" 'grep -Fq "Daemon restart failed, the next session tries again" "$UPDATE_LOG"'
    check "one restart, then one start without -k" '[[ "$(grep -A2 kickstart "$LAUNCHCTL_LOG" | tr "\n" " ")" == "kickstart -k $service "*"kickstart $service "* ]]'
    : > "$LAUNCHCTL_LOG"
    run_update auto
    check "no second update within the hour" '[[ ! -s "$LAUNCHCTL_LOG" ]]'
else
    check "no launchctl calls outside macOS" '[[ ! -s "$LAUNCHCTL_LOG" ]]'
fi

check "staging cleaned up" '[[ ! -d "$FAKE_STAGING" ]]'

# Verify management skills were copied
check "OTA copied setup-statusline command" '[[ -f "$FAKE_CLAUDE_DIR/commands/setup-statusline.md" ]]'
check "OTA copied update-pulse command" '[[ -f "$FAKE_CLAUDE_DIR/commands/update-pulse.md" ]]'
check "OTA copied uninstall-statusline command" '[[ -f "$FAKE_CLAUDE_DIR/commands/uninstall-statusline.md" ]]'
check "OTA copied uninstall-red-alert command" '[[ -f "$FAKE_CLAUDE_DIR/commands/uninstall-red-alert.md" ]]'

check "rate limit file updated" '[[ -f "$FAKE_CACHE_DIR/last_update_check" ]]'

# Check update log
check "update log exists" '[[ -f "$FAKE_STATE_DIR/update.log" ]]'
if [[ -f "$FAKE_STATE_DIR/update.log" ]]; then
    check "log mentions new version" 'grep -q "v${FAKE_VER}" "$FAKE_STATE_DIR/update.log"'
    check "log mentions success" 'grep -q "successfully" "$FAKE_STATE_DIR/update.log"'
    check "log mentions checksum verified" 'grep -q "Checksum verified" "$FAKE_STATE_DIR/update.log"'
fi

# --- Phase 5b: Test bad checksum rejection ---
echo ""
echo "--- Test: Bad checksum rejection ---"

# Reset to the current version.
cp "$SCRIPT_DIR/claude-pulse" "$FAKE_CLAUDE_DIR/statusline-command.sh"
cp "$SCRIPT_DIR/red-alert-daemon.sh" "$FAKE_CLAUDE_DIR/red-alert-daemon.sh"
rm -f "${FAKE_CACHE_DIR}/last_update_check"
rm -rf "${FAKE_CACHE_DIR}/update.lock"

# Corrupt the checksum file on the server
echo "0000000000000000000000000000000000000000000000000000000000000000  claude-pulse-v${FAKE_VER}.tar.gz" > "${MOCK_RELEASE_DIR}/checksums.sha256"

run_update auto || true
check "restart marker consumed" '[[ ! -e "$FAKE_STATE_DIR/daemon_restart_requested" ]]'

bad_cksum_ver=$(sed -n '2s/.*v\([0-9.]*\).*/\1/p' "$FAKE_CLAUDE_DIR/statusline-command.sh")
check "bad checksum: files NOT updated" '[[ "$bad_cksum_ver" == "$current_ver" ]]'
check "bad checksum: logged mismatch" 'grep -qi "checksum mismatch" "$FAKE_STATE_DIR/update.log"'

# Restore correct checksum for remaining tests
echo "${TARBALL_HASH}  claude-pulse-v${FAKE_VER}.tar.gz" > "${MOCK_RELEASE_DIR}/checksums.sha256"

# --- Phase 6: Test notify mode ---
echo ""
echo "--- Test: Notify-only mode ---"

# Reset to the current version.
cp "$SCRIPT_DIR/claude-pulse" "$FAKE_CLAUDE_DIR/statusline-command.sh"
cp "$SCRIPT_DIR/red-alert-daemon.sh" "$FAKE_CLAUDE_DIR/red-alert-daemon.sh"
rm -f "$FAKE_CACHE_DIR/last_update_check" "$FAKE_CACHE_DIR/update_notification" "$FAKE_CACHE_DIR/update_available"
rm -rf "$FAKE_CACHE_DIR/update.lock"

run_update notify

notify_ver=$(sed -n '2s/.*v\([0-9.]*\).*/\1/p' "$FAKE_CLAUDE_DIR/statusline-command.sh")
check "notify mode: files NOT updated (still v${current_ver})" '[[ "$notify_ver" == "$current_ver" ]]'
check "notify mode: update_available file created" '[[ -f "$FAKE_CACHE_DIR/update_available" ]]'

avail_ver=$(head -1 "$FAKE_CACHE_DIR/update_available" 2>/dev/null)
check "notify mode: available version is v${FAKE_VER}" '[[ "$avail_ver" == "$FAKE_VER" ]]'

# --- Phase 7: Test singleton lock ---
echo ""
echo "--- Test: Singleton lock ---"

rm -f "$FAKE_CACHE_DIR/last_update_check"
rm -rf "$FAKE_CACHE_DIR/update.lock"
mkdir -p "$FAKE_CACHE_DIR/update.lock"  # simulate held lock

run_update auto
lock_ver=$(sed -n '2s/.*v\([0-9.]*\).*/\1/p' "$FAKE_CLAUDE_DIR/statusline-command.sh")
check "singleton lock: second run exits without updating" '[[ "$lock_ver" == "$current_ver" ]]'

rm -rf "$FAKE_CACHE_DIR/update.lock"

# --- Phase 8: Test rate limiting ---
echo ""
echo "--- Test: Rate limiting ---"

rm -rf "$FAKE_CACHE_DIR/update.lock"
date +%s > "$FAKE_CACHE_DIR/last_update_check"  # just checked

run_update auto
still_ver=$(sed -n '2s/.*v\([0-9.]*\).*/\1/p' "$FAKE_CLAUDE_DIR/statusline-command.sh")
check "rate limit: skips check within 1 hour" '[[ "$still_ver" == "$current_ver" ]]'

# --- Phase 9: Test update badge in statusline ---
echo ""
echo "--- Test: Update badge display ---"

# Badge tests use a sandboxed cache via CLAUDE_PULSE_CACHE_DIR — never the
# developer's real ~/.cache/claude-pulse (no save/restore dance needed).
BADGE_CACHE="${TEST_DIR}/badge-cache"
mkdir -p "$BADGE_CACHE"

# Simulate auto-update notification
printf '%s\n%s' "$FAKE_VER" "$(date +%s)" > "$BADGE_CACHE/update_notification"
badge_output=$(echo "$PULSE_INPUT" | CLAUDE_PULSE_CACHE_DIR="$BADGE_CACHE" CLAUDE_PULSE_DENSITY=heavy bash "$SCRIPT_DIR/claude-pulse" 2>/dev/null)
check "badge: shows update version" 'echo "$badge_output" | grep -q "Updated to v${FAKE_VER}"'
check "badge: shows refresh emoji" 'echo "$badge_output" | grep -q "🔄"'
rm -f "$BADGE_CACHE/update_notification"

# Simulate notify-mode available
printf '%s\n%s' "$FAKE_VER" "/tmp/staged" > "$BADGE_CACHE/update_available"
avail_output=$(echo "$PULSE_INPUT" | CLAUDE_PULSE_CACHE_DIR="$BADGE_CACHE" CLAUDE_PULSE_DENSITY=heavy bash "$SCRIPT_DIR/claude-pulse" 2>/dev/null)
check "badge: shows available version" 'echo "$avail_output" | grep -q "available"'
rm -f "$BADGE_CACHE/update_available"

echo "--- Test: Update without Red Alert ---"
# install.sh creates this file for everyone.
mkdir -p "$HOME/Library/LaunchAgents"
echo '<key>HOME</key>' > "$HOME/Library/LaunchAgents/com.claude-pulse.red-alert.plist"
rm -f "$FAKE_CACHE_DIR/last_update_check" "$FAKE_CACHE_DIR/update_available"
run_update auto
check "update applied" 'cmp -s "$FAKE_RELEASE_SRC/red-alert-daemon.sh" "$FAKE_CLAUDE_DIR/red-alert-daemon.sh"'
check "no restart without Red Alert" '[[ ! -s "$LAUNCHCTL_LOG" ]]'
if [[ "$OSTYPE" == darwin* ]]; then
    check "no restart request without Red Alert" '[[ ! -e "$FAKE_STATE_DIR/daemon_restart_requested" ]]'
fi

# Exercise the actual SessionStart restart hook, even inside the one-hour
# update cooldown. Only this fixture's child process can be stopped.
echo "--- Test: Replacing a hand-edited running daemon ---"
(
    export HOME="$TEST_DIR/restart-home"
    installed="$HOME/.claude"
    export RED_ALERT_STATE_DIR="$HOME/.local/state/claude-pulse"
    export RED_ALERT_SOUND=off RED_ALERT_POLL_INTERVAL=0.1
    unset RED_ALERT_STATE_FILE RED_ALERT_PID_FILE
    mkdir -p "$installed" "$TEST_DIR/feed-stub"
    cp "$SCRIPT_DIR/claude-pulse" "$installed/statusline-command.sh"
    cp "$SCRIPT_DIR/red-alert-daemon.sh" "$installed/red-alert-daemon.sh"
    cp "$SCRIPT_DIR/update.sh" "$installed/update.sh"
    edit_fixture 's|^API_URL=.*|API_URL="https://www.oref.org.il/warningMessages/alert/Alerts.json?hand-edited"|' "$installed/red-alert-daemon.sh"
    cat > "$TEST_DIR/feed-stub/curl" <<'SH'
#!/bin/bash
printf '%s\n' "${!#}" > "$HOME/polled"
printf '\n200 '
SH
    chmod +x "$TEST_DIR/feed-stub/curl"
    child=""
    stop_fixture() {
        if [[ -n "$child" ]]; then
            kill "$child" 2>/dev/null || true
            wait "$child" 2>/dev/null || true
            child=""
        fi
    }
    trap stop_fixture EXIT
    start_fixture() {
        local expected="$1" suffix="$2" i
        PATH="$TEST_DIR/feed-stub:$PATH" RED_ALERT_MODE=all "$installed/red-alert-daemon.sh" &
        child=$!
        for ((i=0; i<80; i++)); do
            if kill -0 "$child" 2>/dev/null &&
               [[ "$(cat "$RED_ALERT_STATE_DIR/daemon_version" 2>/dev/null)" == "$expected" ]] &&
               grep -q "^$child [0-9]* ok$" "$RED_ALERT_STATE_DIR/feed_status" 2>/dev/null &&
               [[ "$(cat "$HOME/polled" 2>/dev/null)" == *"$suffix" ]]; then
                return 0
            fi
            sleep 0.1
        done
        echo "Fixture daemon failed to poll for $expected" >&2
        return 1
    }
    start_fixture "$current_ver" '?hand-edited'
    old_child="$child"
    run_update auto
    cmp "$installed/red-alert-daemon.sh" "$FAKE_RELEASE_SRC/red-alert-daemon.sh"
    kill -0 "$old_child"
    before=$(RED_ALERT_MODE=all CLAUDE_PULSE_DENSITY=regular "$installed/statusline-command.sh" <<< "$PULSE_INPUT")
    [[ "$before" == *"Daemon v$current_ver"* && "$before" != *"🟢"* ]]

    # Only simulate launchd's stop/start on the exact kickstart request.
    launchctl() {
        [[ "$*" == "kickstart -k gui/$(id -u)/com.claude-pulse.red-alert" ]] || return 1
        stop_fixture
        start_fixture "$FAKE_VER" '/Alerts.json'
    }
    hook=$(sed -n 's/^ *RESTART_HOOK="\(.*\)"$/\1/p' "$SCRIPT_DIR/install.sh" | sed 's/\\\$/\$/g')
    setup_hook=$(sed -n 's/^.*"command":"\(if .*daemon_restart_requested.*\)","timeout".*/\1/p' "$SCRIPT_DIR/.claude/commands/setup-statusline.md")
    expected_hook='if [ -f ~/.local/state/claude-pulse/daemon_restart_requested ]; then rm -f ~/.local/state/claude-pulse/daemon_restart_requested; launchctl kickstart -k gui/$(id -u)/com.claude-pulse.red-alert 2>/dev/null; fi'
    [[ "$hook" == "$expected_hook" && "$setup_hook" == "$expected_hook" ]]
    eval "$expected_hook"
    [[ "$child" != "$old_child" && ! -e "$RED_ALERT_STATE_DIR/daemon_restart_requested" ]]
    if kill -0 "$old_child" 2>/dev/null; then exit 1; fi
    after=$(RED_ALERT_MODE=all CLAUDE_PULSE_DENSITY=regular "$installed/statusline-command.sh" <<< "$PULSE_INPUT")
    [[ "$after" == *"🟢 Alerts daemon ON"* ]]
)
pass "edited daemon replaced, old child stopped and updated child polling after SessionStart"

# The update itself replaces the daemon. launchctl is a stub that stops and
# starts only the daemon it recorded, after a check that it is still that one.
if [[ "$OSTYPE" == darwin* ]]; then
echo "--- Test: The update restarts the daemon ---"
(
    export HOME="$TEST_DIR/onestep-home"
    installed="$HOME/.claude"
    state="$HOME/.local/state/claude-pulse"
    unset RED_ALERT_STATE_DIR RED_ALERT_STATE_FILE RED_ALERT_PID_FILE
    export RED_ALERT_SOUND=off RED_ALERT_POLL_INTERVAL=0.1 DAEMON_PATH="$TEST_DIR/onestep-bin:$PATH"
    mkdir -p "$installed" "$state" "$TEST_DIR/onestep-bin" "$TEST_DIR/onestep-launchctl"
    printf '#!/bin/bash\nprintf "\\n200 "\n' > "$TEST_DIR/onestep-bin/curl"
    cat > "$TEST_DIR/onestep-launchctl/daemonctl" <<'SH'
#!/bin/bash
# daemonctl stop|start: only the process recorded in $HOME/daemon.pid.
daemon="$HOME/.claude/red-alert-daemon.sh"
if [[ "$1" == stop ]]; then
    pid=$(cat "$HOME/daemon.pid" 2>/dev/null) || exit 0
    [[ "$pid" =~ ^[1-9][0-9]+$ && "$(ps -p "$pid" -o command=)" == *"$daemon"* ]] || exit 0
    kill "$pid"
    for ((i = 0; i < 100; i++)); do ps -p "$pid" >/dev/null || break; sleep 0.1; done
else
    PATH="$DAEMON_PATH" RED_ALERT_MODE=all nohup "$daemon" >/dev/null 2>&1 &
    echo "$!" > "$HOME/daemon.pid"
fi
SH
    cat > "$TEST_DIR/onestep-launchctl/launchctl" <<'SH'
#!/bin/bash
here=$(dirname "$0")
echo "$*" >> "$HOME/launchctl.log"
case "$*" in
    "kickstart -k gui/$(id -u)/com.claude-pulse.red-alert")
        "$here/daemonctl" stop
        [[ "$(cat "$HOME/mode")" == lost ]] || "$here/daemonctl" start ;;
    "kickstart gui/$(id -u)/com.claude-pulse.red-alert") "$here/daemonctl" start ;;
    *) exit 1 ;;
esac
SH
    chmod +x "$TEST_DIR/onestep-bin/curl" "$TEST_DIR/onestep-launchctl/"*
    daemonctl="$TEST_DIR/onestep-launchctl/daemonctl"
    trap '"$daemonctl" stop' EXIT
    wait_until() { local i; for ((i = 0; i < 80; i++)); do if eval "$1"; then return 0; fi; sleep 0.1; done; echo "Timed out: $1" >&2; return 1; }
    updater="$TEST_DIR/onestep.sh"
    cp "$TEST_DIR/test_update.sh" "$updater"
    edit_fixture 's/^RESTART_WAIT=.*/RESTART_WAIT=5/' "$updater"
    # "lost": launchd stops the old daemon and the new one does not start.
    for mode in normal lost; do
        echo "$mode" > "$HOME/mode"
        "$daemonctl" stop
        cp "$SCRIPT_DIR/claude-pulse" "$installed/statusline-command.sh"
        cp "$SCRIPT_DIR/red-alert-daemon.sh" "$SCRIPT_DIR/update.sh" "$installed/"
        rm -f "$HOME/.cache/claude-pulse/last_update_check" "$HOME/launchctl.log"
        "$daemonctl" start
        wait_until 'grep -q " ok$" "$state/feed_status" 2>/dev/null && [[ "$(cat "$state/daemon_version" 2>/dev/null)" == "$current_ver" ]]'
        old=$(cat "$state/red_alert_daemon.pid")
        now=$(date +%s)
        echo "{\"alert_id\":\"a\",\"cat\":\"1\",\"title\":\"\",\"cities\":[\"Haifa\"],\"last_seen_unix\":$now,\"first_seen_unix\":$now,\"display_until_unix\":$((now + 300))}" > "$state/red_alert_state.json"
        cp "$state/red_alert_state.json" "$HOME/before.json"
        # Without the settings in the environment: the running daemon says enough.
        PATH="$TEST_DIR/onestep-launchctl:$PATH" CLAUDE_PULSE_AUTO_UPDATE=auto bash "$updater"
        new=$(cat "$state/red_alert_daemon.pid")
        [[ "$new" != "$old" && "$(cat "$state/daemon_version")" == "$FAKE_VER" ]]
        if kill -0 "$old" 2>/dev/null; then echo "Old daemon still runs" >&2; exit 1; fi
        kill -0 "$new"
        [[ ! -e "$state/daemon_restart_requested" ]]
        grep -q "Daemon restarted" "$state/update.log"
        wait_until 'grep -q "^$new [0-9]* ok$" "$state/feed_status"'
        cmp "$HOME/before.json" "$state/red_alert_state.json"
        show() { RED_ALERT_MODE=all CLAUDE_PULSE_DENSITY=regular "$installed/statusline-command.sh" <<< "$PULSE_INPUT"; }
        output=$(show)
        [[ "$output" == *"MISSILES"*"Haifa"* && "$output" != *"🟡"* ]]
        rm "$state/red_alert_state.json"
        [[ "$(show)" == *"🟢 Alerts daemon ON"* ]]
        [[ "$(grep -c -- ' -k ' "$HOME/launchctl.log")" == 1 ]]
    done
)
pass "one update: new daemon polls, no session start, the active warning stays, also when the first restart is lost"
fi

# --- Results ---
echo ""
echo "=============================="
TOTAL=$((PASS + FAIL))
echo "Results: ${PASS}/${TOTAL} passed"
if (( FAIL > 0 )); then
    printf "\033[31m%d test(s) failed\033[0m\n" "$FAIL"
    exit 1
else
    printf "\033[32mAll OTA tests passed\033[0m\n"
fi
