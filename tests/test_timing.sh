#!/bin/bash
# Fixed-clock timing and wrap tests for the status line.
source "$(dirname "$0")/helpers.sh"
setup
unset RED_ALERT_MODE RED_ALERT_CITIES AM_ROOT AM_BASE_ROOT AM_ME TMUX_PANE NO_COLOR
PULSE="$SCRIPT_DIR/claude-pulse"
# Override jq's clock only in the status input filter. No production test flag.
export REAL_JQ="$(command -v jq)"
cat > "$TEST_TMPDIR/jq" <<'EOF'
#!/bin/bash
if [[ "$1" == -j ]]; then
    exec "$REAL_JQ" -j "def now: 1700000000; $2"
fi
exec "$REAL_JQ" "$@"
EOF
chmod +x "$TEST_TMPDIR/jq"

base='{"cwd":"/test","model":{"id":"claude-opus-4-8"},"context_window":{"used_percentage":28,"total_input_tokens":56000,"context_window_size":200000}}'
rates='{"five_hour":{"used_percentage":82},"seven_day":{"used_percentage":71}}'
timed='{"five_hour":{"used_percentage":82,"resets_at":1700004800},"seven_day":{"used_percentage":71,"resets_at":1700187200}}'
run_timed() {
    local payload
    payload=$(jq -c --argjson rates "$1" --argjson cost "$2" '. + {rate_limits:$rates,cost:$cost}' <<< "$base") || return 1
    PATH="$TEST_TMPDIR:$PATH" CLAUDE_PULSE_DENSITY="$3" COLUMNS="$4" /bin/bash "$PULSE" <<< "$payload"
}
strip_time_colors() { sed $'s/\033\\[[0-9;]*m//g'; }
widest_row() {
    LC_ALL=en_US.UTF-8 sed 's/[🧠🤖📁⚡⏱]/xx/g' |
        while IFS= read -r row || [[ -n "$row" ]]; do printf %s "$row" | LC_ALL=en_US.UTF-8 wc -m; done | sort -rn | head -1
}

full='{"five_hour":{"used_percentage":100,"resets_at":1700017940},"seven_day":{"used_percentage":100,"resets_at":1700601200},"fable":100}'
for d in minimal regular heavy taboola; do
    out=$(NO_COLOR=1 run_timed "$full" '{"total_duration_ms":4980000}' "$d" 47 | strip_time_colors)
    assert_contains "$out" '5h:100% (4h59m)' "$d: full 5h countdown at phone width"
    assert_contains "$out" '7d:100% (6d23h)' "$d: full 7d countdown at phone width"
    assert_contains "$out" 'Fable:100%' "$d: Fable still visible"
    widest=$(widest_row <<< "$out")
    assert_equals "$((widest <= 43))" 1 "$d: all three full quotas fit at 47 columns"
    legacy=$(run_timed "$rates" '{}' "$d" 47)
    hidden=$(CLAUDE_PULSE_HIDE_RESET=1 CLAUDE_PULSE_HIDE_DURATION=1 run_timed "$timed" '{"total_duration_ms":4980000}' "$d" 47)
    assert_equals "$hidden" "$legacy" "$d: both switches restore the original bytes"
    for width in 47 80; do
        out=$(run_timed "$timed" '{"total_duration_ms":4980000}' "$d" "$width" | strip_time_colors)
        assert_contains "$out" '5h:82% (1h20m)' "$d $width: 5h stays together"
        case "$d" in
            heavy) seven='7d: 71%' ;;
            *) seven='7d:71%' ;;
        esac
        assert_contains "$out" "$seven (2d4h)" "$d $width: 7d stays together"
        case "$d" in
            minimal|taboola)
                assert_contains "$out" '1h23m' "$d $width: compact duration"
                assert_not_contains "$out" '⏱' "$d $width: no stopwatch" ;;
            *) assert_contains "$out" '⏱ 1h23m' "$d $width: session duration" ;;
        esac
        widest=$(widest_row <<< "$out")
        assert_equals "$((widest <= width - 4))" 1 "$d $width: rows fit usable columns"
    done
done

for pair in '1 <1m' '59 <1m' '60 1m' '2700 45m' '3599 59m' '3600 1h' '3660 1h1m' '86399 23h59m' '86400 1d' '89999 1d' '93600 1d2h'; do
    read -r seconds expected <<< "$pair"
    limits=$(printf '{"five_hour":{"used_percentage":49.9,"resets_at":1700000900},"seven_day":{"used_percentage":50,"resets_at":%d}}' "$((1700000000 + seconds))")
    out=$(run_timed "$limits" "{\"total_duration_ms\":$((seconds * 1000))}" regular 80 | strip_time_colors)
    assert_contains "$out" "7d:50% ($expected)" "50% at $seconds seconds"
    assert_not_contains "$out" '5h:49% (' '49% hides reset'
    assert_contains "$out" "⏱ $expected" "duration at $seconds seconds"
done

for bad in 'null' '"oops"' 'true' '{}' '[1700000010]' '-1' '1.5' '1e40'; do
    limits="{\"five_hour\":{\"used_percentage\":50,\"resets_at\":$bad},\"seven_day\":{\"used_percentage\":90,\"resets_at\":1700000001}}"
    out=$(run_timed "$limits" "{\"total_duration_ms\":$bad}" regular 80 | strip_time_colors)
    assert_contains "$out" '5h:50%  7d:90% (<1m)' "bad time $bad leaves both percentages and sibling reset"
    assert_not_contains "$out" '⏱' "bad duration $bad is omitted"
done
past='{"five_hour":{"used_percentage":82,"resets_at":1699999999},"seven_day":{"used_percentage":71,"resets_at":1700000000}}'
milliseconds='{"five_hour":{"used_percentage":82,"resets_at":1700004800000},"seven_day":{"used_percentage":71,"resets_at":1700187200000}}'
assert_equals "$(run_timed "$milliseconds" '{}' minimal 47)" "$(run_timed "$rates" '{}' minimal 47)" "millisecond timestamps leave percentages alone"
assert_equals "$(run_timed "$past" '"bad"' minimal 47)" "$(run_timed "$rates" '{}' minimal 47)" "past, current and malformed cost preserve output"
out=$(CLAUDE_PULSE_HIDE_RESET=1 run_timed "$timed" '{"total_duration_ms":840000}' regular 80 | strip_time_colors)
assert_not_contains "$out" '% (' 'hide reset suppresses both countdowns'
assert_contains "$out" '⏱ 14m' 'hide reset keeps duration'
out=$(CLAUDE_PULSE_HIDE_DURATION=1 run_timed "$timed" '{"total_duration_ms":840000}' regular 80 | strip_time_colors)
assert_contains "$out" '5h:82% (1h20m)' 'hide duration keeps countdown'
assert_not_contains "$out" '14m' 'hide duration removes duration'
assert_contains "$(run_timed '{}' '{"total_duration_ms":0}' heavy 47)" '⏱ <1m' 'duration without limits at session start'
cleanup
report
