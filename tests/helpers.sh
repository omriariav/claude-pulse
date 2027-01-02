#!/bin/bash
# Test helpers for claude-pulse test suite

PASS_COUNT=0
FAIL_COUNT=0
TEST_TMPDIR=""
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Colors
GREEN="\033[32m"
RED="\033[31m"
RESET="\033[0m"

setup() {
    TEST_TMPDIR=$(mktemp -d)
    # Override state/pid file locations for tests
    export RED_ALERT_STATE_DIR="$TEST_TMPDIR"
    export RED_ALERT_STATE_FILE="${TEST_TMPDIR}/red_alert_state.json"
    export RED_ALERT_PID_FILE="${TEST_TMPDIR}/red_alert_daemon.pid"
    # Sandbox the cache dir so tests never read or write the developer's real
    # ~/.cache/claude-pulse (name cache, PR cache, update badges, diagnostics)
    # — a leftover update_notification badge there used to break taboola's
    # NO_COLOR assertions and the OTA badge tests.
    export CLAUDE_PULSE_CACHE_DIR="${TEST_TMPDIR}/pulse-cache"
    # Hermetic against an ambient CLAUDE_PULSE_DEBUG_RATE_LIMITS=1 in the
    # dev's shell: disable the diagnostic by default and sandbox its path.
    # Individual tests re-enable it per-invocation with an env prefix.
    export CLAUDE_PULSE_DEBUG_RATE_LIMITS=""
    export CLAUDE_PULSE_DEBUG_RATE_LIMITS_FILE="${TEST_TMPDIR}/rl-debug-sandbox.json"
    # Hermetic against the dev's own statusline settings: an ambient
    # CLAUDE_PULSE_HIDE_COST=1 (recommended for Max/Pro, so commonly set)
    # failed "taboola: shows API cost". Tests that exercise a hide switch set
    # it per-invocation with an env prefix.
    unset CLAUDE_PULSE_HIDE_COST CLAUDE_PULSE_HIDE_DIFF CLAUDE_PULSE_HIDE_SPEND
    unset CLAUDE_PULSE_HIDE_RESET CLAUDE_PULSE_HIDE_DURATION
    # The dev's own settings.json must not replace the green sign with a hint.
    export CLAUDE_PULSE_HIDE_REFRESH_HINT=1
    # The dev's own city list must not decide about a test's city filter.
    export RED_ALERT_DISTRICTS_FILE="${TEST_TMPDIR}/no-districts.json"
    # Sandbox the spend cache so a real ~/.cache/spend-today/today.json never
    # adds a "day ~$X" segment to other suites' output. test_spend.sh points
    # this at its own file per-invocation.
    export CLAUDE_PULSE_SPEND_FILE="${TEST_TMPDIR}/no-spend-cache.json"
    # An exported COLUMNS (Claude Code sets one for the commands it runs) would
    # make rows wrap and split the text other suites assert on. test_wrap.sh
    # sets the width per-invocation.
    unset COLUMNS CLAUDE_PULSE_WRAP
}

cleanup() {
    [[ -n "$TEST_TMPDIR" ]] && rm -rf "$TEST_TMPDIR"
    unset RED_ALERT_CITIES RED_ALERT_MODE RED_ALERT_STATE_DIR RED_ALERT_STATE_FILE RED_ALERT_PID_FILE
    unset CLAUDE_PULSE_CACHE_DIR
    unset CLAUDE_PULSE_DEBUG_RATE_LIMITS CLAUDE_PULSE_DEBUG_RATE_LIMITS_FILE
    unset CLAUDE_PULSE_SPEND_FILE RED_ALERT_DISTRICTS_FILE
}

# Run claude-pulse with minimal JSON input
run_pulse() {
    local extra_json="${1:-}"
    local json='{"cwd":"/test","model":{"id":"claude-opus-4-6"},"context_window":{"total_input_tokens":50000,"total_output_tokens":5000,"context_window_size":200000}}'
    if [[ -n "$extra_json" ]]; then
        json=$(echo "$json" | jq ". + $extra_json")
    fi
    # Default to heavy rather than inheriting the dev's ambient
    # CLAUDE_PULSE_DENSITY — otherwise running the suite with e.g.
    # CLAUDE_PULSE_DENSITY=taboola set in the shell (taboola is emoji-free)
    # spuriously fails 🧠/emoji assertions in the alert/statusline suites.
    echo "$json" | CLAUDE_PULSE_DENSITY="${2:-heavy}" "$SCRIPT_DIR/claude-pulse" 2>/dev/null
}

# Fake a running daemon (write current PID to PID file so indicator shows 🔔 not 🔕)
setup_mock_daemon() {
    echo $$ > "$RED_ALERT_PID_FILE"
    printf '%s %s ok\n' "$$" "$(date +%s)" > "$RED_ALERT_STATE_DIR/feed_status"
}

# Write mock alert state file
setup_mock_state() {
    local cat="$1"
    local cities_json="$2"
    local title="${3:-ירי רקטות וטילים}"
    local last_seen="${4:-$(date +%s)}"
    mkdir -p "$(dirname "$RED_ALERT_STATE_FILE")"
    cat > "$RED_ALERT_STATE_FILE" <<EOF
{"alert_id":"test_123","cat":"$cat","title":"$title","cities":$cities_json,"last_seen_unix":$last_seen,"cleared_unix":0}
EOF
}

# Write expired alert state (older than 60s)
setup_expired_state() {
    local cat="$1"
    local cities_json="$2"
    local expired_time=$(( $(date +%s) - 120 ))
    setup_mock_state "$cat" "$cities_json" "ירי רקטות וטילים" "$expired_time"
}

# The English text the status line must show for a Hebrew title. The list is
# separate from the one in the code, so that a change there is noticed. Outside
# the C locale, awk on macOS calls different Hebrew strings equal.
UNKNOWN_TITLE="Home Front Command alert, check the app"
en_title() {
    TITLE="$1" LC_ALL=C awk -F'\t' -v unknown="$UNKNOWN_TITLE" '$1 == ENVIRON["TITLE"] { print $2; found = 1; exit }
        END { if (!found) print unknown }' "$SCRIPT_DIR/tests/alert-titles.tsv"
}

assert_contains() {
    local output="$1"
    local expected="$2"
    local test_name="$3"
    if echo "$output" | grep -qF "$expected"; then
        echo -e "  ${GREEN}PASS${RESET} $test_name"
        ((PASS_COUNT++))
    else
        echo -e "  ${RED}FAIL${RESET} $test_name"
        echo "    Expected to contain: $expected"
        echo "    Got: $output"
        ((FAIL_COUNT++))
    fi
}

assert_not_contains() {
    local output="$1"
    local unexpected="$2"
    local test_name="$3"
    if echo "$output" | grep -qF "$unexpected"; then
        echo -e "  ${RED}FAIL${RESET} $test_name"
        echo "    Expected NOT to contain: $unexpected"
        echo "    Got: $output"
        ((FAIL_COUNT++))
    else
        echo -e "  ${GREEN}PASS${RESET} $test_name"
        ((PASS_COUNT++))
    fi
}

assert_equals() {
    local actual="$1"
    local expected="$2"
    local test_name="$3"
    if [[ "$actual" == "$expected" ]]; then
        echo -e "  ${GREEN}PASS${RESET} $test_name"
        ((PASS_COUNT++))
    else
        echo -e "  ${RED}FAIL${RESET} $test_name"
        echo "    Expected: $expected"
        echo "    Got: $actual"
        ((FAIL_COUNT++))
    fi
}

report() {
    local total=$((PASS_COUNT + FAIL_COUNT))
    echo ""
    echo "Results: $PASS_COUNT/$total passed"
    if [[ $FAIL_COUNT -gt 0 ]]; then
        echo -e "${RED}$FAIL_COUNT test(s) failed${RESET}"
        return 1
    else
        echo -e "${GREEN}All tests passed${RESET}"
        return 0
    fi
}
