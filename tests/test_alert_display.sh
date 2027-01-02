#!/bin/bash
# Tests for Red Alert display in claude-pulse statusline

source "$(dirname "$0")/helpers.sh"
setup
setup_mock_daemon

echo "Testing alert display..."

# test_no_alert: no state file, no env vars → no alert in output
unset RED_ALERT_CITIES RED_ALERT_MODE
output=$(run_pulse)
assert_not_contains "$output" "🚀" "no alert without config"
assert_not_contains "$output" "MISSILES" "no MISSILES label without config"

# test_no_state_file: env set but no state file → normal output, no alert
export RED_ALERT_MODE="all"
rm -f "$RED_ALERT_STATE_FILE"
output=$(run_pulse)
assert_not_contains "$output" "🚀" "no alert without state file"
assert_contains "$output" "🧠" "normal output preserved without state file"

# test_active_alert: mock state with cat=1, 2 cities → alert line shown
export RED_ALERT_MODE="all"
setup_mock_state "1" '["תל אביב - מרכז העיר","רמת גן - מערב"]'
output=$(run_pulse)
assert_contains "$output" "🚀" "active alert shows rocket emoji"
assert_contains "$output" "MISSILES" "active alert shows MISSILES label"
assert_contains "$output" "MISSILES · Rocket and missile fire · 2 areas, check the app" "cities without an English name are counted"

# Legacy state can contain raw terminal controls in either city list.
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"cat":"1","cities_en":["Haifa\u001b[2KWest"],"last_seen_unix":$(date +%s),
 "concurrent":[{"cat":"6","cities":["Acre\u001b[2KEast"],"display_until_unix":$(($(date +%s)+120))}]}
EOF
for density in minimal regular heavy taboola; do
    output=$(run_pulse "" "$density")
    assert_contains "$output" "Haifa [2KWest" "$density cleans English city"
    assert_contains "$output" "Acre [2KEast" "$density cleans fallback city"
    assert_not_contains "$output" $'\033[2K' "$density removes city escape"
done

# The same for a nested notice, the recent line and a long list. A line break
# inside one name must not turn it into two cities.
now=$(date +%s)
for list in cities cities_en; do
    for density in minimal regular heavy taboola; do
        cat > "$RED_ALERT_STATE_FILE" <<EOF
{"cat":"1","last_seen_unix":0,"pre_alert":{"cat":"14","title":"Fixture notice","$list":["Haifa\u001b[2K\u009b1mWest\nBay"],"display_until_unix":$((now+120))}}
EOF
        output=$(run_pulse "" "$density")
        assert_contains "$output" "$UNKNOWN_TITLE · Haifa [2K 1mWest Bay"$'\033' "$density nested $list cleaned"
        cat > "$RED_ALERT_STATE_FILE" <<EOF
{"cat":"1","$list":["Haifa\u001b[2KWest\nBay"],"first_seen_unix":$((now-100)),"display_until_unix":$((now-1))}
EOF
        output=$(run_pulse "" "$density")
        assert_contains "$output" "Recent:" "$density recent line shown"
        assert_contains "$output" " · Haifa [2KWest Bay · 1m ago" "$density recent $list cleaned"
        cat > "$RED_ALERT_STATE_FILE" <<EOF
{"cat":"1","$list":["A\n\u001b[2KB","A\n\u001b[2KB","A\n\u001b[2KB","A\n\u001b[2KB"],"display_until_unix":$((now+120))}
EOF
        assert_contains "$(run_pulse "" "$density")" "4 cities · A  [2KB" "$density long $list cleaned"
    done
done
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"cat":"1","cities":["חיפה\nמערב","תל\tאביב"],"cities_en":["Haifa\nWest","Tel\tAviv"],"display_until_unix":$((now+120))}
EOF
output=$(RED_ALERT_MODE="" RED_ALERT_CITIES="Tel Aviv" run_pulse)
assert_contains "$output" "MISSILES" "filter still matches a cleaned name"
assert_contains "$output" " · Tel Aviv"$'\033' "filter shows only its own city"
# A list with only blank names is a warning without a place, not one to hide.
printf '{"cat":"1","cities":["\\n"],"display_until_unix":%s}' "$((now+120))" > "$RED_ALERT_STATE_FILE"
assert_contains "$(RED_ALERT_MODE="" RED_ALERT_CITIES=Eilat run_pulse)" "MISSILES" "blank name cannot hide an alert"

# test_expired_alert: state older than 60s (no display_until) → shows listening
export RED_ALERT_MODE="all"
setup_expired_state "1" '["תל אביב"]'
output=$(run_pulse)
assert_not_contains "$output" "🚀" "expired alert not shown"
assert_contains "$output" "🟢" "expired alert shows daemon ON indicator"

# test_recent_alert: display_until passed but within 5 min → shows "Recent"
export RED_ALERT_MODE="all"
now=$(date +%s)
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"alert_id":"test_recent","cat":"1","title":"ירי רקטות וטילים","cities":["תל אביב"],"cities_en":["Tel Aviv"],"last_seen_unix":$((now-120)),"cleared_unix":0,"first_seen_unix":$((now-120)),"display_until_unix":$((now-10))}
EOF
output=$(run_pulse)
assert_contains "$output" "Recent" "recent alert shows Recent label"
assert_contains "$output" "🔴" "recent alert shows red dot"

# test_active_display_until: within display_until → shows red banner
export RED_ALERT_MODE="all"
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"alert_id":"test_active","cat":"1","title":"ירי רקטות וטילים","cities":["תל אביב"],"cities_en":["Tel Aviv"],"last_seen_unix":$((now-90)),"cleared_unix":0,"first_seen_unix":$((now-90)),"display_until_unix":$((now+90))}
EOF
output=$(run_pulse)
assert_contains "$output" "🚀" "display_until active shows rocket"
assert_contains "$output" "MISSILES" "display_until active shows MISSILES"

# test_priority: expired missile + active pre_alert → shows pre-alert, not recent missile
export RED_ALERT_MODE="all"
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"alert_id":"m1","cat":"1","title":"missiles","cities":["תל אביב"],"cities_en":["Tel Aviv"],"last_seen_unix":$((now-200)),"cleared_unix":0,"first_seen_unix":$((now-200)),"display_until_unix":$((now-100)),"pre_alert":{"alert_id":"p1","cat":"14","title":"התרעה מוקדמת","cities":["תל אביב"],"cities_en":["Tel Aviv"],"last_seen_unix":$((now-60)),"first_seen_unix":$((now-60)),"display_until_unix":$((now+120))}}
EOF
output=$(run_pulse)
assert_contains "$output" "Pre-alert" "priority: active pre-alert beats recent missile"
assert_not_contains "$output" "Recent" "priority: recent missile hidden by active pre-alert"

# test_pre_alert_fallback: main alert active but no city match, pre_alert matches
export RED_ALERT_CITIES="Tel Aviv"
unset RED_ALERT_MODE
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"alert_id":"uav1","cat":"6","title":"t","cities":["מטולה"],"cities_en":["Metula"],"last_seen_unix":$now,"cleared_unix":0,"first_seen_unix":$now,"display_until_unix":$((now+120)),"pre_alert":{"alert_id":"p1","cat":"14","title":"התרעה מוקדמת","cities":["תל אביב - עבר הירקון"],"cities_en":["Tel Aviv - Across the Yarkon"],"last_seen_unix":$now,"first_seen_unix":$now,"display_until_unix":$((now+120))}}
EOF
output=$(run_pulse)
assert_contains "$output" "Pre-alert" "pre_alert fallback: shows pre-alert when main has no city match"
assert_not_contains "$output" "daemon ON" "pre_alert fallback: not showing daemon ON"

# test_city_filter: only matching cities shown
export RED_ALERT_CITIES="Tel Aviv"
unset RED_ALERT_MODE
# State has both Hebrew and English cities
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"alert_id":"test_123","cat":"1","title":"ירי רקטות וטילים","cities":["תל אביב - מרכז העיר","חיפה - כרמל"],"cities_en":["Tel Aviv - City Center","Haifa - Carmel"],"last_seen_unix":$(date +%s),"cleared_unix":0}
EOF
output=$(run_pulse)
assert_contains "$output" "Tel Aviv" "city filter: Tel Aviv shown"
assert_not_contains "$output" "Haifa" "city filter: Haifa filtered out"

# test_mode_all: all cities shown regardless of filter
export RED_ALERT_CITIES="Tel Aviv"
export RED_ALERT_MODE="all"
setup_mock_state "1" '["תל אביב - מרכז העיר","חיפה - כרמל"]'
output=$(run_pulse)
assert_contains "$output" "· 2 areas, check the app" "mode all: both cities counted"

# test_many_cities: >3 cities shows count
export RED_ALERT_MODE="all"
setup_mock_state "1" '["תל אביב","רמת גן","חיפה","אשדוד","אשקלון"]'
output=$(run_pulse)
assert_contains "$output" "5 areas, check the app" "many cities: shows count"

# test_alert_categories: each category shows correct icon
for pair in \
    "1:🚀:MISSILES" \
    "2:⚠️:ALERT" \
    "3:🌍:EARTHQUAKE" \
    "4:☢️:RADIOLOGICAL" \
    "5:🌊:TSUNAMI" \
    "6:✈️:UAV" \
    "7:⚠️:HAZARDOUS MATERIALS" \
    "8:⚠️:ALERT" \
    "10:⚠️:ALERT" \
    "13:🔫:INFILTRATION" \
    "14:⚠️:Pre-alert" \
    "101:🔔:DRILL" \
    "102:🔔:DRILL" \
    "103:🔔:DRILL" \
    "104:🔔:DRILL" \
    "105:🔔:DRILL" \
    "106:🔔:DRILL" \
    "107:🔔:DRILL" \
    "110:🔔:DRILL" \
    "113:🔔:DRILL"; do
    cat_val="${pair%%:*}"
    rest="${pair#*:}"
    icon="${rest%%:*}"
    label="${rest##*:}"
    export RED_ALERT_MODE="all"
    if [[ "$cat_val" == "13" ]]; then
        setup_mock_state "$cat_val" '["תל אביב"]' "חדירת מחבלים - היכנסו מייד למרחב המוגן"
    elif [[ "$cat_val" == "14" ]]; then
        # Pre-alert
        setup_mock_state "$cat_val" '[]' "התרעה מוקדמת"
    else
        setup_mock_state "$cat_val" '["תל אביב"]'
    fi
    output=$(run_pulse)
    assert_contains "$output" "$icon" "category $cat_val: icon"
    assert_contains "$output" "$label" "category $cat_val: shows $label"
done

# test_red_background: alert line uses red background ANSI code
export RED_ALERT_MODE="all"
setup_mock_state "1" '["תל אביב"]'
output=$(run_pulse)
assert_contains "$output" "[41;97m" "alert has red background ANSI"

# test_priority_active_main_beats_pre: active missile with city match beats active pre-alert
export RED_ALERT_CITIES="Tel Aviv"
unset RED_ALERT_MODE
now=$(date +%s)
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"alert_id":"m1","cat":"1","title":"missiles","cities":["תל אביב"],"cities_en":["Tel Aviv"],"last_seen_unix":$now,"cleared_unix":0,"first_seen_unix":$now,"display_until_unix":$((now+120)),"pre_alert":{"alert_id":"p1","cat":"14","title":"התרעה מוקדמת","cities":["תל אביב"],"cities_en":["Tel Aviv"],"last_seen_unix":$now,"first_seen_unix":$now,"display_until_unix":$((now+120))}}
EOF
output=$(run_pulse)
assert_contains "$output" "MISSILES" "priority matrix: active missile beats active pre-alert"
assert_not_contains "$output" "Pre-alert" "priority matrix: pre-alert hidden by active missile"

# test_priority_pre_beats_no_match_main: active pre-alert shown when main has no city match
export RED_ALERT_CITIES="Tel Aviv"
unset RED_ALERT_MODE
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"alert_id":"m2","cat":"1","title":"missiles","cities":["מטולה"],"cities_en":["Metula"],"last_seen_unix":$now,"cleared_unix":0,"first_seen_unix":$now,"display_until_unix":$((now+120)),"pre_alert":{"alert_id":"p2","cat":"14","title":"התרעה מוקדמת","cities":["תל אביב"],"cities_en":["Tel Aviv"],"last_seen_unix":$now,"first_seen_unix":$now,"display_until_unix":$((now+120))}}
EOF
output=$(run_pulse)
assert_contains "$output" "Pre-alert" "priority matrix: pre-alert shown when main no city match"

# A missing location list means the notice has no city restriction.
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"cat":"1","cities":["Haifa"],"last_seen_unix":$now,"pre_alert":{"cat":"14","title":"Fixture notice","cities":[],"last_seen_unix":$now,"display_until_unix":$((now+120))}}
EOF
output=$(run_pulse)
assert_contains "$output" "$UNKNOWN_TITLE" "unscoped pre-alert survives filtered main"
assert_not_contains "$output" "🟢" "unscoped pre-alert cannot look healthy"
output=$(RED_ALERT_CITIES=Haifa run_pulse)
assert_contains "$output" "MISSILES" "matching active alert still wins"
assert_not_contains "$output" "$UNKNOWN_TITLE" "lower-priority pre-alert hidden"

# Old daemons marked 13 as cleared and set its display deadline to zero.
now=$(date +%s)
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"cat":"13","title":"חדירת מחבלים - היכנסו מייד למרחב המוגן","cities":["תל אביב"],"last_seen_unix":$((now-25)),"cleared_unix":$((now-25)),"display_until_unix":0}
EOF
for density in minimal regular heavy taboola; do
    output=$(echo '{"cwd":"/test","context_window":{"total_input_tokens":5000}}' | CLAUDE_PULSE_DENSITY="$density" "$SCRIPT_DIR/claude-pulse")
    assert_contains "$output" "INFILTRATION" "$density: legacy 13"
    assert_contains "$output" "[41;97m" "$density: urgent background"
    assert_not_contains "$output" "All clear" "$density: never clear"
done
printf '%s %s ok\n' "$$" "$((now-60))" > "$TEST_TMPDIR/feed_status"
output=$(run_pulse)
assert_contains "$output" "Alerts feed stale" "feed warning alongside legacy 13"
assert_contains "$output" "INFILTRATION" "outage must not suppress cached infiltration"
assert_contains "$output" "[41;97m" "cached infiltration remains red"
setup_mock_daemon
assert_contains "$output" "Terrorist infiltration: enter the protected space now" "heavy: includes the title"
setup_mock_state "13" '["חיפה"]'
assert_not_contains "$(run_pulse)" "INFILTRATION" "13 respects the city filter"

# Before the first message there may be no transcript or no token usage.
setup_mock_state "13" '["תל אביב"]' "Fixture warning"
for kind in missing empty; do
    path="$TEST_TMPDIR/transcript"
    if [[ "$kind" == empty ]]; then : > "$path"; fi
    output=$(printf '{"cwd":"/test","transcript_path":"%s"}' "$path" | "$SCRIPT_DIR/claude-pulse")
    assert_contains "$output" INFILTRATION "$kind transcript still shows active alert"
done
rm -f "$RED_ALERT_STATE_FILE" "$RED_ALERT_STATE_DIR/feed_status"
output=$(echo '{"cwd":"/test"}' | "$SCRIPT_DIR/claude-pulse")
assert_contains "$output" "Alerts feed stale" "startup also reports stale feed"

printf '%s %s mock\n' "$$" "$((now-90))" > "$TEST_TMPDIR/feed_status"
for density in minimal regular heavy taboola; do
    output=$(echo '{"cwd":"/test","context_window":{"total_input_tokens":5000}}' | CLAUDE_PULSE_DENSITY="$density" "$SCRIPT_DIR/claude-pulse")
    assert_contains "$output" "TEST alerts" "$density: identifies mock after 90 seconds"
    assert_not_contains "$output" "feed" "$density: no live feed warning for mock"
    assert_not_contains "$output" "🟢" "$density: mock never looks live"
done

cleanup
report
