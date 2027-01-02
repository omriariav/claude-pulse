#!/bin/bash
# Compare rendering and sound selection against the live matrix IDs, not history IDs.
source "$(dirname "$0")/helpers.sh"
setup
export HOME="$TEST_TMPDIR" RED_ALERT_MODE=all RED_ALERT_SOUND=off
setup_mock_daemon
STATE_FILE="$RED_ALERT_STATE_FILE"
export LOG_FILE="$TEST_TMPDIR/daemon.log"
export DISTRICTS_FILE="$TEST_TMPDIR/missing"
export SOUND_DIR="$TEST_TMPDIR"

for func in log write_state is_resolution_title handle_alert build_state translate_cities cities_match_filter; do
    eval "$(sed -n "/^${func}()/,/^}/p" "$SCRIPT_DIR/red-alert-daemon.sh")"
done
# No audio subprocess. Record the requested sound class before cooldown.
play_sound() { requested="$1"; }

# Source: https://www.oref.org.il/alerts/alertCategories.json (matrix_id).
while IFS='|' read -r cat label sound; do
    rm -f "$STATE_FILE"
    requested=none
    handle_alert "fixture-$cat" "$cat" "Fixture title" '["Test City"]' "$(date +%s)"
    output=$(run_pulse)
    assert_contains "$output" "$label" "live $cat label"
    assert_contains "$output" "Fixture title" "live $cat title"
    assert_equals "$requested" "$sound" "live $cat sound"
    assert_not_contains "$output" "🟢" "live $cat never green"
done <<'CASES'
1|MISSILES|missile
2|ALERT|category2
3|EARTHQUAKE|none
4|RADIOLOGICAL|none
5|TSUNAMI|none
6|UAV|uav
7|HAZARDOUS MATERIALS|none
8|ALERT|none
10|Fixture title|pre_alert
13|INFILTRATION|infiltration
14|Fixture title|pre_alert
101|DRILL|none
102|DRILL|none
103|DRILL|none
104|DRILL|none
105|DRILL|none
106|DRILL|none
107|DRILL|none
110|DRILL|none
113|DRILL|none
999|ALERT|none
CASES

rm -f "$STATE_FILE"
requested=none
while IFS= read -r title; do
    handle_alert ended 10 "$title" '["Test City"]' "$(date +%s)"
done < <(jq -r '(.update - .flash)[]' "$SCRIPT_DIR/tests/cat10-titles.json")
assert_equals "$requested" none "stand-down messages never request audio"
assert_contains "$(cat "$LOG_FILE")" "RESOLUTION cat=10 title=האירוע הסתיים" "ending logged with number and title"
assert_equals "$(test -f "$STATE_FILE" && echo written || echo absent)" absent "no stand-down banner"

handle_alert enter 10 "היכנסו מייד למרחב המוגן" '["Test City"]' "$(date +%s)"
assert_equals "$(jq -r '.cat' "$STATE_FILE")" 10 "entry instruction is a main alert"
assert_contains "$(run_pulse)" "היכנסו מייד" "urgent title stays visible"
assert_equals "$requested" pre_alert "urgent message keeps its sound"
for title in "יש להמשיך לשהות במרחב המוגן" "אירוע רדיולוגי - הסתגרו במבנה"; do
    rm -f "$STATE_FILE"
    handle_alert notice 10 "$title" '["Test City"]' "$(date +%s)"
    output=$(run_pulse)
    assert_contains "$output" "$title" "instruction in force shown verbatim"
    assert_not_contains "$output" "be prepared" "instruction is not a future warning"
    assert_equals "$requested" pre_alert "instruction keeps its sound"
    assert_equals "$(jq -r '.advisory' "$STATE_FILE")" true "instruction keeps advisory colour"
done
rm -f "$STATE_FILE"
handle_alert future 10 "בדקות הקרובות צפויות להתקבל התרעות באזורך" '["Test City"]' "$(date +%s)"
assert_equals "$(jq -r '.cat' "$STATE_FILE")" 14 "future warning stored as pre-alert"
assert_equals "$requested" pre_alert "future warning keeps its sound"
assert_contains "$(run_pulse)" "Pre-alert" "future warning uses pre-alert label"
rm -f "$STATE_FILE"
handle_alert missile 1 "Missile warning" '["Haifa"]' "$(date +%s)"
requested=none
handle_alert infiltration 13 "חדירת מחבלים - היכנסו מייד למרחב המוגן" '["Tel Aviv"]' "$(date +%s)"
assert_equals "$requested" infiltration "infiltration requests the urgent sound"
assert_equals "$(jq -r '.cat' "$STATE_FILE")" infiltration "legacy clients cannot read 13 as clear"
assert_equals "$(jq -r '.live_cat' "$STATE_FILE")" 13 "original matrix ID preserved"
output=$(run_pulse)
assert_contains "$output" "INFILTRATION" "infiltration visible"
assert_contains "$output" "MISSILES" "overlapping missile still visible"
assert_contains "$output" "חדירת מחבלים" "October warning title"
unset RED_ALERT_MODE
export RED_ALERT_CITIES=Haifa
output=$(run_pulse)
assert_contains "$output" "MISSILES" "original city still warned"
assert_not_contains "$output" "INFILTRATION" "other city filtered"
handle_alert missile 1 "Missile warning" '["Haifa"]' "$(date +%s)"
export RED_ALERT_CITIES="Tel Aviv"
assert_contains "$(run_pulse)" "INFILTRATION" "infiltration survives a new missile poll"
handle_alert unknown 999 "Unknown warning" '[]' "$(date +%s)"
output=$(run_pulse)
assert_contains "$output" "Unknown warning" "unknown without cities stays visible"
assert_not_contains "$output" "🟢" "unknown without cities never green"

# A third wave must find the first one even after it moved to concurrent.
export RED_ALERT_CITIES=Haifa
while IFS='|' read -r first second label; do
    rm -f "$STATE_FILE"
    now=$(date +%s)
    handle_alert a "$first" first '["Haifa"]' "$((now-10))"
    handle_alert b "$second" second '["Tel Aviv"]' "$((now-5))"
    assert_contains "$(run_pulse)" "$label" "$first then $second keeps Haifa"
    handle_alert c "$first" third '["Eilat"]' "$now"
    assert_contains "$(run_pulse)" "$label" "$first then $second then $first keeps Haifa"
    assert_equals "$(jq -r '.first_seen_unix' "$STATE_FILE")" "$((now-10))" "original display window"
    assert_equals "$(jq -r '.concurrent | length' "$STATE_FILE")" 1 "no nested or duplicate category"
    handle_alert d "$second" later '["Jerusalem"]' "$((now+181))"
    assert_not_contains "$(jq -r '.cities, .concurrent' "$STATE_FILE")" Haifa "expired cities stay expired"
done <<'WAVES'
1|13|MISSILES
13|1|INFILTRATION
1|6|MISSILES
6|1|UAV
1|3|MISSILES
WAVES

# Replay the same state through the actual executable in every layout.
check_city() {
    local density output
    for density in minimal regular heavy taboola; do
        output=$(RED_ALERT_CITIES="$1" run_pulse "" "$density")
        assert_contains "$output" "$2" "$density $1 sees $2"
        assert_contains "$output" "$1" "$density city filter matches $1"
        assert_not_contains "$output" "🟢" "$density $1 cannot be green"
    done
}
unset RED_ALERT_MODE RED_ALERT_CITIES
now=$(date +%s)
flash="היכנסו מייד למרחב המוגן"
for order in missile-first flash-first; do
    rm -f "$STATE_FILE"
    if [[ "$order" == missile-first ]]; then
        handle_alert m1 1 missiles '["Tel Aviv"]' "$((now-2))"
        handle_alert k1 10 "$flash" '["Kiryat Shmona"]' "$now"
    else
        handle_alert k1 10 "$flash" '["Kiryat Shmona"]' "$((now-2))"
        handle_alert m1 1 missiles '["Tel Aviv"]' "$now"
    fi
    check_city "Tel Aviv" MISSILES
    check_city "Kiryat Shmona" "$flash"
done
rm -f "$STATE_FILE"
handle_alert m1 1 missiles '["Tel Aviv"]' "$now"
handle_alert i1 13 infiltration '["Evyatar"]' "$((now+2))"
handle_alert m2 1 missiles '["Haifa"]' "$((now+4))"
handle_alert m2 1 missiles '["Haifa"]' "$((now+6))"
check_city "Tel Aviv" MISSILES
check_city Evyatar INFILTRATION
check_city Haifa MISSILES

rm -f "$STATE_FILE"
handle_alert m1 1 missiles '["Tel Aviv"]' "$now"
handle_alert u1 6 aircraft '["Metula"]' "$((now+2))"
check_city "Tel Aviv" MISSILES
check_city Metula UAV
handle_alert q1 3 quake '["Haifa"]' "$((now+4))"
for count in 3 4; do
    if [[ "$count" == 4 ]]; then
        handle_alert i1 13 infiltration '["Evyatar"]' "$((now+6))"
        handle_alert ended 10 "האירוע הסתיים" '["Haifa"]' "$((now+8))"
        check_city Evyatar INFILTRATION
    fi
    assert_equals "$(jq '.concurrent | length + 1' "$STATE_FILE")" "$count" "keep $count different types"
    check_city "Tel Aviv" MISSILES
    check_city Metula UAV
    check_city Haifa EARTHQUAKE
done

cleanup
report
