#!/bin/bash
# Tests for responsive wrapping: when Claude Code passes the terminal width in COLUMNS, a row that does not fit is broken between segments
# onto extra rows; when the width is unknown, or the row fits, the output is exactly what it was.

TESTS_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$TESTS_DIR/helpers.sh"
setup

PULSE="$TESTS_DIR/../claude-pulse"
strip() { sed $'s/\033\[[0-9;]*m//g'; }
JSON='{"cwd":"/Users/x/omri-mem","model":{"id":"claude-opus-4-8"},"session_name":"model picker dev","effort":{"level":"medium"},"context_window":{"total_input_tokens":60000,"total_output_tokens":4000,"context_window_size":200000},"rate_limits":{"five_hour":{"used_percentage":23},"seven_day":{"used_percentage":41}},"cost":{"total_cost_usd":3.42}}'

# density as $1; COLUMNS as $2 ("" = unset); further VAR=value pairs go to env. Isolated from the host: no colours switch, no squad, and no
# Red Alert settings (so no alert glyph) unless a test passes RED_ALERT_MODE itself.
run_w() {
    local d="$1" c="$2"; shift 2
    local iso=(-u NO_COLOR -u AM_ROOT -u AM_ME -u AM_BASE_ROOT -u RED_ALERT_CITIES -u RED_ALERT_MODE)
    if [[ -n "$c" ]]; then
        echo "$JSON" | env "${iso[@]}" COLUMNS="$c" CLAUDE_PULSE_DENSITY="$d" "$@" "$PULSE" 2>/dev/null
    else
        echo "$JSON" | env "${iso[@]}" -u COLUMNS CLAUDE_PULSE_DENSITY="$d" "$@" "$PULSE" 2>/dev/null
    fi
}
rows() { printf '%s\n' "$1" | grep -c ''; }
# widest row of $1 in characters, colour codes removed (use only on text without emoji, which take two columns)
widest() {
    local line n max=0
    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$(printf '%s' "$line" | strip | LC_ALL=en_US.UTF-8 wc -m | tr -d ' ')
        (( n > max )) && max=$n
    done <<< "$1"
    echo "$max"
}
# $1 with its row breaks and the separator $2 removed: the same for a wrapped and an unwrapped rendering of the same content
flat() { local s="${1//$'\n'/}"; echo "${s//"$2"/}"; }

echo "Testing responsive wrapping..."

DIM_SEP=$' \033[2m│\033[0m '
GRAY_SEP=$' \033[38;2;128;128;128m│\033[0m '

# --- width unknown, wide, switched off or nonsense: byte-identical to before -----------------------------------------------------------
for d in minimal regular heavy taboola; do
    base=$(run_w "$d" "")
    assert_equals "$(run_w "$d" 300)" "$base" "wrap: a wide terminal changes nothing in $d"
    assert_equals "$(run_w "$d" 47 CLAUDE_PULSE_WRAP=off)" "$base" "wrap: CLAUDE_PULSE_WRAP=off changes nothing in $d"
    for c in 0 4 abc -5 08x; do
        assert_equals "$(run_w "$d" "$c")" "$base" "wrap: COLUMNS=$c is not a usable width, nothing changes in $d"
    done
done
assert_equals "$(rows "$(run_w taboola "")")" "1" "wrap: taboola is one row when the width is unknown"
assert_equals "$(rows "$(run_w minimal "")")" "1" "wrap: minimal is one row when the width is unknown"

# --- a phone-width terminal (47 columns, 43 usable) ------------------------------------------------------------------------------------
base=$(run_w taboola "")
out=$(run_w taboola 47)
assert_equals "$(( $(rows "$out") > 1 ))" "1" "wrap: taboola breaks onto more rows at 47 columns"
assert_equals "$(( $(widest "$out") <= 43 ))" "1" "wrap: no taboola row is wider than the usable 43 columns"
assert_equals "${out//$'\n'/$DIM_SEP}" "$base" "wrap: taboola rows joined by the separator are the original line, colours included"
assert_not_contains "$(printf '%s' "$out" | strip | sed 's/ *$//' | grep -E '(^│|│$)')" "│" "wrap: no taboola row starts or ends with a separator"

base=$(run_w minimal "")
out=$(run_w minimal 47)
assert_equals "$(( $(rows "$out") > 1 ))" "1" "wrap: minimal breaks onto more rows at 47 columns"
assert_equals "${out//$'\n'/$GRAY_SEP}" "$base" "wrap: minimal rows joined by the separator are the original line, colours included"

for d in regular heavy; do
    case "$d" in regular) sep="  " ;; *) sep=" · " ;; esac
    base=$(run_w "$d" "")
    out=$(run_w "$d" 47)
    assert_equals "$(( $(rows "$out") > $(rows "$base") ))" "1" "wrap: $d breaks onto more rows at 47 columns"
    assert_equals "$(flat "$out" "$sep")" "$(flat "$base" "$sep")" "wrap: $d keeps every segment, in order"
done

# the usable width is COLUMNS - 4, exactly: the line fits at its own width + 4 and breaks one column below that
line=$(run_w taboola "" NO_COLOR=1)
assert_not_contains "$line" "🟢" "wrap: the line under test has no emoji"
w=$(widest "$line")
assert_equals "$(rows "$(run_w taboola $(( w + 4 )) NO_COLOR=1)")" "1" "wrap: a line exactly as wide as the usable width stays on one row"
assert_equals "$(rows "$(run_w taboola $(( w + 3 )) NO_COLOR=1)")" "2" "wrap: one column less and it breaks"
assert_equals "$(run_w taboola 47 NO_COLOR=1 | tr '\n' '|')" "$(run_w taboola 47 | strip | tr '\n' '|')" "wrap: NO_COLOR breaks at the same places"

# an emoji takes two columns: the idle alert glyph makes the line one column wider than its character count
setup_mock_daemon
line=$(run_w taboola "" NO_COLOR=1 RED_ALERT_MODE=all)
assert_contains "$line" "🟢" "wrap: the idle alert glyph is in the line under test"
w=$(( $(widest "$line") + 1 ))
assert_equals "$(rows "$(run_w taboola $(( w + 4 )) NO_COLOR=1 RED_ALERT_MODE=all)")" "1" "wrap: with the emoji counted as two columns the line fits"
assert_equals "$(rows "$(run_w taboola $(( w + 3 )) NO_COLOR=1 RED_ALERT_MODE=all)")" "2" "wrap: one column less and it breaks (the emoji is not counted as one)"

# the answer does not depend on the locale
for d in minimal regular heavy taboola; do
    assert_equals "$(run_w "$d" 47 LC_ALL=C RED_ALERT_MODE=all)" "$(run_w "$d" 47 LC_ALL=en_US.UTF-8 RED_ALERT_MODE=all)" "wrap: same rows under LC_ALL=C and a UTF-8 locale in $d"
done

# --- an alert banner is never split, though it contains heavy's separator -------------------------------------------------------------
setup_mock_state "1" '["Tel Aviv - City Center","Ramat Gan - West"]'
for d in minimal regular heavy taboola; do
    out=$(run_w "$d" 47 RED_ALERT_MODE=all | strip)
    assert_contains "$out" "Tel Aviv - City Center · Ramat Gan - West" "wrap: the alert banner stays whole on one row in $d"
    assert_equals "$(printf '%s\n' "$out" | grep -c 'MISSILES')" "1" "wrap: the alert banner appears once in $d"
done
rm -f "$RED_ALERT_STATE_FILE"

# --- a segment wider than the terminal is left whole (and the run still ends) ----------------------------------------------------------
out=$(run_w taboola 9 NO_COLOR=1)
assert_equals "$(flat "$out" " │ ")" "$(flat "$(run_w taboola "" NO_COLOR=1)" " │ ")" "wrap: at 9 columns every segment is still there"
assert_contains "$out" "5h:23% 7d:41%" "wrap: a segment wider than the terminal is not cut by the script"
echo "$JSON" | env COLUMNS=9 CLAUDE_PULSE_DENSITY=taboola "$PULSE" >/dev/null 2>&1
assert_equals "$?" "0" "wrap: exit status is 0 at a very narrow width"

# --- taboola with a session name writes nothing to stderr (the name length went negative) ---------------------------------------------
err=$(echo "$JSON" | env -u COLUMNS CLAUDE_PULSE_DENSITY=taboola /bin/bash "$PULSE" 2>&1 >/dev/null)
assert_equals "$err" "" "taboola: a session name causes no error output"

cleanup
report
