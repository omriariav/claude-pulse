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
# write today's cache (usd 5, under the cap) with .updated given verbatim
put_updated() { echo "{\"v\":1,\"day\":\"$TODAY\",\"tz\":\"Asia/Jerusalem\",\"usd\":5,\"cap\":300,\"over\":false,\"updated\":\"$1\",\"unpriced\":[]}" > "$SPEND_FILE"; }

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

# a timezone name with no zone file (typo, abbreviation, host without tzdata): `date` would silently answer in UTC, so the day is
# not compared against it; it only has to be today somewhere on Earth. At any moment DAY_A or DAY_B differs from the UTC date.
put "$DAY_A" 7 false "Nowhere/Nozone"
out=$(run_spend heavy); assert_contains "$out" 'day ~$7' "spend: an unknown timezone still shows a fresh cache (day at UTC+14)"
put "$DAY_B" 7 false "Nowhere/Nozone"
out=$(run_spend heavy); assert_contains "$out" 'day ~$7' "spend: an unknown timezone still shows a fresh cache (day at UTC-12)"
put "$TODAY" 7 false "IST"
out=$(run_spend taboola); assert_contains "$out" 'day ~$7' "spend: a timezone abbreviation still shows a fresh cache"
# a name that exists in the timezone database's folder but is not a zone: a directory, and a plain file (macOS has "+VERSION")
for z in Asia +VERSION; do
    put "$DAY_A" 7 false "$z"
    out=$(run_spend heavy); assert_contains "$out" 'day ~$7' "spend: the non-zone name $z still shows a fresh cache (day at UTC+14)"
    put "$DAY_B" 7 false "$z"
    out=$(run_spend heavy); assert_contains "$out" 'day ~$7' "spend: the non-zone name $z still shows a fresh cache (day at UTC-12)"
done
put 2000-01-01 7 false "Nowhere/Nozone"
out=$(run_spend heavy); assert_not_contains "$out" 'day ~' "spend: an unknown timezone with a day that is today nowhere shows nothing"
put 2999-01-01 7 false "Nowhere/Nozone"
out=$(run_spend heavy); assert_not_contains "$out" 'day ~' "spend: an unknown timezone with a future day shows nothing"
put "$TODAY" 7 false "Nowhere/Nozone" 1000
out=$(run_spend heavy); assert_not_contains "$out" 'day ~' "spend: an unknown timezone with a cache 1000 s old shows nothing"
out=$(put "$TODAY" 7 false Asia/Jerusalem; TZDIR="${TEST_TMPDIR}/no-tzdata" run_spend heavy)
assert_contains "$out" 'day ~$7' "spend: a host without a timezone database still shows a fresh cache"

rm -f "$SPEND_FILE"
out=$(run_spend heavy)
assert_not_contains "$out" 'day ~' "spend: no file shows nothing"

echo 'not json' > "$SPEND_FILE"
out=$(run_spend heavy)
assert_not_contains "$out" 'day ~' "spend: a broken file shows nothing"

echo "{\"v\":1,\"day\":\"$TODAY\",\"usd\":5,\"over\":false}" > "$SPEND_FILE"
out=$(run_spend heavy)
assert_not_contains "$out" 'day ~' "spend: a file without .tz and .updated shows nothing"

# .updated in the other common ISO 8601 forms (fractional seconds, numeric offsets), each 30 s old
Z30=$(iso_ago 30)
put_updated "${Z30%Z}.123Z"
out=$(run_spend heavy); assert_contains "$out" 'day ~$5' "spend: fractional seconds in .updated are accepted"
put_updated "${Z30%Z}+00:00"
out=$(run_spend heavy); assert_contains "$out" 'day ~$5' "spend: a +00:00 offset in .updated is accepted"
put_updated "${Z30%Z}.123456+00:00"
out=$(run_spend heavy); assert_contains "$out" 'day ~$5' "spend: fractional seconds with an offset are accepted"
AHEAD=$(iso_ago $(( 30 - 7200 )))      # the same instant written as local time at +02:00
put_updated "${AHEAD%Z}+02:00"
out=$(run_spend heavy); assert_contains "$out" 'day ~$5' "spend: a +02:00 offset in .updated is accepted"
put_updated "${AHEAD%Z}+0200"
out=$(run_spend heavy); assert_contains "$out" 'day ~$5' "spend: a +0200 offset in .updated is accepted"
BEHIND=$(iso_ago $(( 30 + 19800 )))    # the same instant written as local time at -05:30
put_updated "${BEHIND%Z}-05:30"
out=$(run_spend heavy); assert_contains "$out" 'day ~$5' "spend: a -05:30 offset in .updated is accepted"
# the offset is applied, not dropped: these read as 2 h old and 2 h ahead
put_updated "${Z30%Z}+02:00"
out=$(run_spend heavy); assert_not_contains "$out" 'day ~' "spend: an offset that makes the cache 2 h ahead shows nothing"
put_updated "${AHEAD%Z}.5Z"
out=$(run_spend heavy); assert_not_contains "$out" 'day ~' "spend: a fractional timestamp 2 h ahead shows nothing"
OLD=$(iso_ago 1000)
put_updated "${OLD%Z}.123+00:00"
out=$(run_spend heavy); assert_not_contains "$out" 'day ~' "spend: a fractional, offset timestamp 1000 s old shows nothing"
put_updated "yesterday"
out=$(run_spend heavy); assert_not_contains "$out" 'day ~' "spend: an unparseable .updated shows nothing"

# the switch: shown without it, hidden with it, on the same input
put "$TODAY" 5 false
for d in minimal regular heavy taboola; do
    out=$(run_spend "$d")
    assert_contains "$out" 'day ~$5' "spend: shown in $d before CLAUDE_PULSE_HIDE_SPEND is set"
    out=$(CLAUDE_PULSE_HIDE_SPEND=1 run_spend "$d")
    assert_not_contains "$out" 'day ~' "spend: CLAUDE_PULSE_HIDE_SPEND hides it in $d"
done

# a Red Alert banner takes the place: the line is the one it would be with no spend cache
setup_mock_daemon
export RED_ALERT_MODE="all"
put "$TODAY" 312.9 true
for d in minimal regular heavy taboola; do
    rm -f "$RED_ALERT_STATE_FILE"
    out=$(run_spend "$d")
    assert_contains "$out" 'day ~$312!' "spend: shown beside the idle alert indicator in $d"
    setup_mock_state "1" '["תל אביב - מרכז העיר"]'
    out=$(run_spend "$d")
    assert_contains "$out" 'MISSILES' "spend: the alert banner is shown in $d"
    assert_not_contains "$out" 'day ~' "spend: hidden while an alert banner is up in $d"
    assert_equals "$out" "$(CLAUDE_PULSE_HIDE_SPEND=1 run_spend "$d")" "spend: an alert line is unchanged by the spend cache in $d"
done
unset RED_ALERT_MODE

cleanup
report
