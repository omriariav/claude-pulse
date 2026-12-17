#!/bin/bash
# Tests for the "day ~$X" segment: today's estimated AI spend, read from a cache file (never scanned here)

TESTS_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$TESTS_DIR/helpers.sh"
setup

PULSE="$TESTS_DIR/../claude-pulse"
SPEND_FILE="${TEST_TMPDIR}/today.json"
TODAY=$(TZ=Asia/Jerusalem date +%Y-%m-%d)
strip() { sed $'s/\033\[[0-9;]*m//g'; }
iso_ago() { date -u -r $(( $(date +%s) - $1 )) +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$(( $(date +%s) - $1 ))" +%Y-%m-%dT%H:%M:%SZ; }
# write the cache: day usd over tz seconds-since-updated
put() { echo "{\"v\":1,\"day\":\"$1\",\"tz\":\"${4:-Asia/Jerusalem}\",\"usd\":$2,\"cap\":300,\"over\":$3,\"updated\":\"$(iso_ago "${5:-30}")\",\"unpriced\":[]}" > "$SPEND_FILE"; }

# density as $1; the cache file is the one the test wrote (CLAUDE_PULSE_SPEND_FILE)
run_spend() {
    echo '{"cwd":"/test","model":{"id":"claude-opus-4-8"},"context_window":{"total_input_tokens":50000,"total_output_tokens":5000,"context_window_size":200000},"rate_limits":{"five_hour":{"used_percentage":10},"seven_day":{"used_percentage":20}}}' \
        | env -u NO_COLOR CLAUDE_PULSE_DENSITY="$1" CLAUDE_PULSE_SPEND_FILE="$SPEND_FILE" "$PULSE" 2>/dev/null | strip
}

echo "Testing the spend segment..."

put "$TODAY" 29.4263 false
for d in minimal regular heavy taboola; do
    out=$(run_spend "$d")
    assert_contains "$out" 'day ~$29' "spend: shown in $d for today's cache"
    assert_not_contains "$out" 'day ~$29!' "spend: no over marker under the cap in $d"
done

put "$TODAY" 312.9 true
for d in minimal regular heavy taboola; do
    out=$(run_spend "$d")
    assert_contains "$out" 'day ~$312!' "spend: marked when over in $d"
done

put 2000-01-01 99 false
for d in minimal regular heavy taboola; do
    out=$(run_spend "$d")
    assert_not_contains "$out" 'day ~' "spend: another day's cache shows nothing in $d"
done

# freshness: .updated at most 900 s old
put "$TODAY" 5 false Asia/Jerusalem 850
out=$(run_spend heavy); assert_contains "$out" 'day ~$5' "spend: a cache 850 s old is shown"
put "$TODAY" 5 false Asia/Jerusalem 1000
for d in minimal regular heavy taboola; do
    out=$(run_spend "$d")
    assert_not_contains "$out" 'day ~' "spend: a cache 1000 s old shows nothing in $d"
done

# the timezone comes from the file's .tz, not from the script
TZ_A=Etc/GMT-14; TZ_B=Etc/GMT+12
DAY_A=$(TZ=$TZ_A date +%Y-%m-%d); DAY_B=$(TZ=$TZ_B date +%Y-%m-%d)
put "$DAY_A" 7 false "$TZ_A"
out=$(run_spend heavy); assert_contains "$out" 'day ~$7' "spend: today in the file's own timezone is shown"
put "$DAY_B" 7 false "$TZ_A"
out=$(run_spend heavy); assert_not_contains "$out" 'day ~' "spend: a day that is not today in the file's timezone shows nothing"
put "$TODAY" 7 false "Not/A Zone; echo x"
out=$(run_spend heavy); assert_not_contains "$out" 'day ~' "spend: a malformed timezone shows nothing"

rm -f "$SPEND_FILE"
out=$(run_spend heavy)
assert_not_contains "$out" 'day ~' "spend: no file shows nothing"

echo 'not json' > "$SPEND_FILE"
out=$(run_spend heavy)
assert_not_contains "$out" 'day ~' "spend: a broken file shows nothing"

echo "{\"v\":1,\"day\":\"$TODAY\",\"usd\":5,\"over\":false}" > "$SPEND_FILE"
out=$(run_spend heavy)
assert_not_contains "$out" 'day ~' "spend: a file without .tz and .updated shows nothing"

put "$TODAY" 5 false
out=$(echo '{"cwd":"/test","model":{"id":"claude-opus-4-8"}}' | CLAUDE_PULSE_HIDE_SPEND=1 CLAUDE_PULSE_DENSITY=heavy CLAUDE_PULSE_SPEND_FILE="$SPEND_FILE" "$PULSE" 2>/dev/null | strip)
assert_not_contains "$out" 'day ~' "spend: CLAUDE_PULSE_HIDE_SPEND hides it"

cleanup
report
