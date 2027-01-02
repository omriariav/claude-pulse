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

for func in log write_state is_resolution_title is_enter_title handle_alert build_state translate_cities cities_match_filter; do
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
    assert_contains "$output" "$UNKNOWN_TITLE" "live $cat title"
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
10|ALERT|pre_alert
13|INFILTRATION|infiltration
14|ALERT|pre_alert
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
assert_contains "$(run_pulse)" "ALERT · Enter the protected space now" "urgent title stays visible"
assert_equals "$requested" enter "an order to enter now has the urgent sound"
# Independent expectations for the entire official flash list, in fixture order.
flash_cases=$(cat <<'FLASH'
yellow|איום מלבנון - התקרבו למרחב מוגן
red|אירוע במרחב המרכז למחקר גרעיני - היכנסו למבנה
red|אירוע במרחב הקרייה למחקר גרעיני  - היכנסו למבנה
red|אירוע חדירת מחבלים
red|אירוע חומרים מסוכנים - המשך הסתגרות במבנה
red|אירוע חומרים מסוכנים - המשך שהייה במבנה
red|אירוע צונמי - אין לשוב לחופי הים
red|אירוע צונמי - הישארו הרחק מחוף הים
red|אירוע רדיולוגי - הסתגרו במבנה
red|אירוע רדיולוגי - הסתגרו במבנה!
yellow|בדקות הקרובות צפויות להתקבל התרעות באזורים הבאים:
yellow|בדקות הקרובות צפויות להתקבל התרעות באזורך
red|הגברת המוכנות
red|הגברת מוכנות
red|הגברת מוכנות:
red|היכנסו מיד למרחב המוגן
red|היכנסו מייד למרחב המוגן
red|הישמעו להנחיות פיקוד העורף
red|המשיכו לשהות בסמיכות למרחב המוגן
red|המשך שהייה במרחב המוגן
red|המשך שהייה בסמוך למרחב המוגן
red|הנחיות בעקבות רעידת האדמה
yellow|התקרבו למרחב המוגן
yellow|התקרבו למרחב מוגן
red|חדירת מחבלים - אין לצאת מהמרחב המוגן
red|יציאה ממרחב מוגן ושהייה בסמוך
red|יש להישמע להנחיות פיקוד העורף
red|יש להמשיך לשהות במרחב המוגן
red|יש לשהות בסמיכות למרחב המוגן
red|סכנת פיצוץ והדף חזק
red|סכנת פיצוץ והדף חזק - היכנסו מייד למרחב המוגן
red|סכנת פיצוץ והדף חזק - המשך שהייה במרחב המוגן
red|סכנת פיצוץ והדף חזק - יש להמשיך לשהות במרחב המוגן
red|פיקוד העורף מעדכן
red|רעידת אדמה - הישארו בשטח פתוח
red|שהו בסמוך למרחב המוגן
red|שהו בסמוך למרחב מוגן
red|שהייה בסמיכות למרחב מוגן
red|שיבושים במערך ההתרעה - יש לשהות במרחב מוגן
red|שיבושים במערך הצופרים - שהו במרחב המוגן
red|שיבושים בצופרי פיקוד העורף
red|שיבושים בצופרים
FLASH
)
assert_equals "$(printf '%s\n' "$flash_cases" | cut -d'|' -f2-)" \
    "$(jq -r '.flash[]' "$SCRIPT_DIR/tests/cat10-titles.json")" "colour table covers every flash title"
while IFS='|' read -r expected title; do
    rm -f "$STATE_FILE"
    requested=none
    handle_alert notice 10 "$title" '["Test City"]' "$(date +%s)"
    output=$(run_pulse)
    colour=missing
    case "$output" in
        *$'\033[41;97m'*) colour=red ;;
        *$'\033[43;30m'*) colour=yellow ;;
    esac
    assert_equals "$colour" "$expected" "flash colour for $title"
    assert_contains "$output" "$(en_title "$title")" "flash title shown in English"
    sound=pre_alert
    [[ "$(en_title "$title")" =~ (^|:\ )([Ee]nter|[Ss]eclude)\  ]] && sound=enter
    assert_equals "$requested" "$sound" "flash sound for $title"
done <<< "$flash_cases
red|Unknown flash
red|בדקות הקרובות צפויות להתקבל התרעות — extra instructions"
# The same for the endings: none of them starts a warning.
update_cases=$(cat <<'UPDATE'
none|אירוע במרכז למחקר גרעיני - אין הנחיות לציבור
none|אירוע במרכז למחקר גרעיני בשורק  – ניתן לצאת ממבנים
none|אירוע בקריה למחקר גרעיני - אין הנחיות לציבור
none|אירוע בקריה למחקר גרעיני - ניתן לחזור לבתים
none|אירוע בקריה למחקר גרעיני בנגב  – ניתן לצאת ממבנים
none|אירוע חדירת מחבלים הסתיים
none|אירוע חומרים מסוכנים - הסכנה באזורכם חלפה
none|אירוע כלי טיס עוין הסתיים
none|בעקבות רעידת האדמה - הנחיות לחזרה למבנים
none|האירוע הסתיים
none|הוסר החשש לחדירת מחבלים
none|הסרת אזהרת צונמי
none|הסתיים אירוע חדירת מחבלים - ניתן לצאת מהבתים
none|הצופרים חזרו לפעול
none|התרעה על צונמי  - ניתן לחזור לשגרה
none|התרעה על רעידת אדמה - ניתן לחזור לשגרה
none|התרעת שווא על רעידת אדמה
none|חדירת כלי טיס עוין - האירוע הסתיים
none|חדירת מחבלים -  החשש הוסר
none|חומרים מסוכנים - האירוע הסתיים
none|ירי רקטות וטילים -  האירוע הסתיים
none|מערך הצופרים חזר לפעול
none|ניתן לצאת מהמרחב המוגן
none|ניתן לצאת מהמרחב המוגן אך יש להישאר בקרבתו
none|סיום אירוע במרכז למחקר גרעיני בשורק
none|סיום אירוע בקרייה למחקר גרעיני בנגב
none|סיום אירוע חומרים מסוכנים
none|סיום אירוע סכנת פיצוץ והדף
none|סיום שהייה במרחב המוגן
none|סיום שהייה בסמוך למרחב המוגן
none|סיום שהייה בסמיכות למרחב המוגן
none|סכנת פיצוץ והדף חזק - ניתן לצאת מהמרחב המוגן
none|רעידת אדמה - הנחיות חזרה למבנים
none|שלילת סכנת חומרים מסוכנים
UPDATE
)
assert_equals "$(printf '%s\n' "$update_cases" | cut -d'|' -f2-)" \
    "$(jq -r '(.update[] as $t | select(.flash | index($t) | not) | $t)' "$SCRIPT_DIR/tests/cat10-titles.json")" "colour table covers every ending"
while IFS='|' read -r expected title; do
    rm -f "$STATE_FILE"
    handle_alert ending 10 "$title" '["Test City"]' "$(date +%s)"
    output=$(run_pulse)
    colour=none
    [[ "$output" == *$'\033[41;97m'* || "$output" == *$'\033[43;30m'* ]] && colour=shown
    assert_equals "$colour" "$expected" "ending starts no warning: $title"
done <<< "$update_cases"

# "Move near a protected space" is yellow, for the listed cities only. Nothing
# else may turn yellow, and a threat for the same city always wins.
near="איום מלבנון - התקרבו למרחב מוגן"
near_en="Threat from Lebanon: move near a protected space"
yarkon="Tel Aviv - Across the Yarkon"
red_on=$'\033[41;97m'; yellow_on=$'\033[43;30m'
unset RED_ALERT_MODE
export RED_ALERT_CITIES="Tel Aviv"
requests=""
play_sound() { requested="$1"; requests+="$1 "; }
# Each state gets a fresh time: a slow machine must not age it past its limit.
for density in minimal regular heavy taboola; do
    now=$(date +%s)
    rm -f "$STATE_FILE"
    handle_alert near 10 "$near" "[\"$yarkon\",\"Haifa\"]" "$now"
    output=$(run_pulse "" "$density")
    assert_contains "$output" "${yellow_on}⚠️ $near_en · $yarkon"$'\033' "$density move near is yellow with its city"
    assert_not_contains "$output" "$red_on" "$density move near is not red"
    assert_not_contains "$output" "Pre-alert" "$density move near is not an advance notice"
    assert_not_contains "$output" "🟢" "$density move near is not green"
    assert_not_contains "$(RED_ALERT_CITIES=Eilat run_pulse "" "$density")" "$near_en" "$density move near is hidden elsewhere"
    for order in missile-first near-first; do
        rm -f "$STATE_FILE"
        requests=""
        now=$(date +%s)
        [[ "$order" == near-first ]] && handle_alert near 10 "$near" "[\"$yarkon\"]" "$now"
        handle_alert missile 1 "Missile warning" "[\"$yarkon\"]" "$now"
        [[ "$order" == missile-first ]] && handle_alert near 10 "$near" "[\"$yarkon\"]" "$now"
        output=$(run_pulse "" "$density")
        assert_contains "$output" "${red_on}🚀 MISSILES" "$density $order: same city is red"
        assert_not_contains "$output" "$yellow_on" "$density $order: red replaces yellow"
        assert_contains "$requests" "missile" "$density $order: missile sound requested"
        # The red one runs out first.
        jq --argjson past "$((now-1))" '(.. | objects | select(.cat == "1")).display_until_unix = $past' "$STATE_FILE" > "$STATE_FILE.new"
        mv "$STATE_FILE.new" "$STATE_FILE"
        output=$(run_pulse "" "$density")
        assert_contains "$output" "${yellow_on}⚠️ $near_en · $yarkon" "$density $order: yellow returns after red"
        assert_not_contains "$output" "$red_on" "$density $order: red has run out"
    done
done
# Only the cities under the threat lose the yellow line. Red comes first.
export RED_ALERT_MODE=all
for order in missile-first near-first; do
    rm -f "$STATE_FILE"
    now=$(date +%s)
    [[ "$order" == near-first ]] && handle_alert near 10 "$near" "[\"$yarkon\",\"Haifa\"]" "$now"
    handle_alert missile 1 "" "[\"$yarkon\"]" "$now"
    [[ "$order" == missile-first ]] && handle_alert near 10 "$near" "[\"$yarkon\",\"Haifa\"]" "$now"
    assert_contains "$(run_pulse)" "${red_on}🚀 MISSILES · $yarkon"$'\033[0m · '"${yellow_on}⚠️ $near_en · Haifa"$'\033' "$order: each city once, red first"
done
# What replaces the yellow line for the same city, and what stands beside it.
while IFS='|' read -r cat title want; do
    rm -f "$STATE_FILE"
    now=$(date +%s)
    handle_alert near 10 "$near" '["Haifa"]' "$now"
    handle_alert other "$cat" "$title" '["Haifa"]' "$now"
    output=$(run_pulse)
    assert_contains "$output" "$red_on" "$cat $title is red"
    shown=replaced
    [[ "$output" == *"$yellow_on"* ]] && shown=beside
    assert_equals "$shown" "$want" "move near is $want: $cat $title"
done <<'CASES'
6|Fixture|replaced
13|Fixture|replaced
3|Fixture|replaced
10|היכנסו מייד למרחב המוגן|replaced
10|המשך שהייה במרחב המוגן|replaced
10|חדירת מחבלים - אין לצאת מהמרחב המוגן|replaced
10|אירוע רדיולוגי - הסתגרו במבנה|replaced
101|Fixture|beside
999|Fixture|beside
10|שיבושים בצופרים|beside
10|שהו בסמוך למרחב מוגן|beside
CASES
# Anything that is not exactly the instruction stays red.
while IFS='|' read -r colour cat title; do
    rm -f "$STATE_FILE"
    now=$(date +%s)
    handle_alert exact "$cat" "$title" '["Haifa"]' "$now"
    output=$(run_pulse)
    got=red
    [[ "$output" == *"$yellow_on"* ]] && got=yellow
    assert_not_contains "$output" "Pre-alert" "not an advance notice: $title"
    assert_equals "$got" "$colour" "$colour: cat $cat $title"
done <<'EXACT'
yellow|10|איום מאיראן - התקרבו למרחב המוגן
yellow|14|איום מרצועת עזה - התקרבו למרחב מוגן
red|1|איום מלבנון - התקרבו למרחב מוגן
red|6|התקרבו למרחב מוגן
red|999|התקרבו למרחב מוגן
red|10|ירי רקטות וטילים - התקרבו למרחב מוגן
red|10|התקרבו למרחב מוגן - היכנסו מייד
red|10|התקרבו למרחב מוגן מייד
red|10|התקרבו למרחב מוגן!
red|10|איום מלבנון - היכנסו מייד - התקרבו למרחב מוגן
red|10|איום מלבנון היכנסו מייד - התקרבו למרחב מוגן
red|10|איום מלבנון, היכנסו - התקרבו למרחב מוגן
red|10|איום מ - התקרבו למרחב מוגן
red|10|איום מלבנון - היכנסו למרחב מוגן
red|10|לא התקרבו למרחב מוגן
EXACT
# State saved by 3.8.0 (cat 10) and 3.7.x (cat 14, as main or nested).
unset RED_ALERT_MODE
export RED_ALERT_CITIES=Haifa
# Seen 90 seconds ago is the middle of "1m ago".
stored_times() {
    now=$(date +%s)
    seen="\"title\":\"$near\",\"cities\":[\"Haifa\"],\"last_seen_unix\":$((now-90)),\"first_seen_unix\":$((now-90))"
    active="$seen,\"display_until_unix\":$((now+120))"
}
for density in minimal regular heavy taboola; do
    stored_times
    for state in "{\"cat\":\"10\",$active}" "{\"cat\":\"14\",$active}" \
        "{\"cat\":\"1\",\"cities\":[\"Haifa\"],\"first_seen_unix\":$((now-200)),\"display_until_unix\":$((now-1)),\"pre_alert\":{\"cat\":\"14\",$active}}"; do
        printf '%s' "$state" > "$STATE_FILE"
        output=$(run_pulse "" "$density")
        assert_contains "$output" "${yellow_on}⚠️ $near_en · Haifa"$'\033' "$density stored move near is yellow"
        assert_not_contains "$output" "$red_on" "$density stored move near is not red"
        assert_not_contains "$(RED_ALERT_CITIES=Eilat run_pulse "" "$density")" "$near_en" "$density stored move near keeps the city filter"
    done
    printf '%s' "{\"cat\":\"1\",\"cities\":[\"Haifa\"],\"display_until_unix\":$((now+120)),\"pre_alert\":{\"cat\":\"14\",$active}}" > "$STATE_FILE"
    output=$(run_pulse "" "$density")
    assert_contains "$output" "${red_on}🚀 MISSILES" "$density missile wins over a nested move near"
    assert_not_contains "$output" "$yellow_on" "$density nested move near is replaced"
    for cat in 10 14; do
        stored_times
        printf '%s' "{\"cat\":\"$cat\",$seen,\"display_until_unix\":$((now-1))}" > "$STATE_FILE"
        output=$(run_pulse "" "$density")
        assert_contains "$output" "🟡 Recent: ⚠️ $near_en · Haifa · 1m ago" "$density recent move near is yellow"
        assert_not_contains "$output" "🔴" "$density recent move near is not red"
    done
done
unset RED_ALERT_CITIES
export RED_ALERT_MODE=all
play_sound() { requested="$1"; }

# State left by older daemons: 3.7.1 stored every flash as 14, an unreleased
# 3.8.0 build added "advisory". Main, nested and recent must follow the same rule.
title="יש להמשיך לשהות במרחב המוגן"
now=$(date +%s)
seen="\"cities\":[\"Test City\"],\"last_seen_unix\":$now,\"first_seen_unix\":$now"
active="$seen,\"display_until_unix\":$((now+120))"
for density in minimal regular heavy taboola; do
    for state in \
        "{\"cat\":\"10\",\"advisory\":true,\"title\":\"$title\",$active}" \
        "{\"cat\":\"14\",\"title\":\"$title\",$active}" \
        "{\"cat\":\"1\",\"last_seen_unix\":0,\"pre_alert\":{\"cat\":\"14\",\"title\":\"$title\",$active}}"; do
        printf '%s' "$state" > "$STATE_FILE"
        output=$(run_pulse "" "$density")
        assert_contains "$output" $'\033[41;97m'"⚠️ ALERT · $(en_title "$title")" "$density stored instruction is red"
        assert_not_contains "$output" $'\033[43;30m' "$density stored instruction is not yellow"
    done
    printf '%s' "{\"cat\":\"1\",\"last_seen_unix\":0,\"pre_alert\":{\"cat\":\"14\",\"title\":\"התרעה מוקדמת\",$active}}" > "$STATE_FILE"
    assert_contains "$(run_pulse "" "$density")" $'\033[43;30m'"⚠️ Pre-alert" "$density nested advance notice stays yellow"
    printf '%s' "{\"cat\":\"14\",\"title\":\"$title\",$seen,\"display_until_unix\":$((now-1))}" > "$STATE_FILE"
    assert_contains "$(run_pulse "" "$density")" "Recent: ⚠️ ALERT · $(en_title "$title")" "$density recent instruction keeps its title"
done
printf '%s' "{\"cat\":\"14\",\"title\":\"התרעה מוקדמת\",$seen,\"display_until_unix\":$((now-1))}" > "$STATE_FILE"
assert_contains "$(run_pulse)" "Recent: ⚠️ PRE-ALERT" "recent advance notice keeps its label"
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
assert_contains "$output" "Terrorist infiltration: enter the protected space now" "October warning title"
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
assert_contains "$output" "ALERT · $UNKNOWN_TITLE" "unknown without cities stays visible"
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
    check_city "Kiryat Shmona" "Enter the protected space now"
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

# One city the districts file does not know must not cost the others their
# English names: an English filter would then match nothing, with no sound.
export DISTRICTS_FILE="$TEST_TMPDIR/districts.json"
cat > "$DISTRICTS_FILE" <<'EOF'
[null,{"label_he":"מטולה","label":"Metula"},{"label_he":"מטולה","label":"Second"},{"label_he":"תל אביב","label":"Tel Aviv"},
 {"label_he":"עכו","label":"Acre"},{"label_he":"עכו - רמות ים","label":"Acre - Ramot Yam"},{"label_he":"ריק","label":""},
 {"label_he":"אילת","label":"Eilat"}]
EOF
# An unlisted zone gets its city's label only if exactly one listed name fits.
assert_equals "$(translate_cities '["מטולה","מקום חדש","מטולה - צפון","עכו - רמות ים - מזרח","כפר מטולה","מטולה הישנה","ריק","עכו"]')" \
    '["Metula","מקום חדש","Metula","עכו - רמות ים - מזרח","כפר מטולה","מטולה הישנה","ריק","Acre"]' "each city translated on its own"
for filter in Metula מטולה "מקום חדש"; do
    for cities in '["מטולה","מקום חדש"]' '["מקום חדש","מטולה"]'; do
        export RED_ALERT_CITIES="$filter"
        rm -f "$STATE_FILE"
        requested=none
        handle_alert new 1 "Missile warning" "$cities" "$(date +%s)"
        handle_alert new 1 "Missile warning" "$cities" "$(date +%s)"
        shown="${filter/מטולה/Metula}"
        shown="${shown/מקום חדש/1 area, check the app}"
        for density in minimal regular heavy taboola; do
            assert_contains "$(run_pulse "" "$density")" "· $shown"$'\033' "$density banner for $filter in $cities"
        done
        assert_equals "$requested" missile "sound for $filter in $cities"
    done
done
# Hebrew and English sort differently. A merge must keep each pair together.
rm -f "$STATE_FILE"
now=$(date +%s)
handle_alert w1 1 "Missile warning" '["אילת","תל אביב - דרום","מטולה"]' "$now"
handle_alert w2 1 "Missile warning" '["עכו","תל אביב - צפון","מטולה"]' "$((now+2))"
assert_equals "$(jq -c '[.cities,.cities_en] | transpose | map(join("=")) | sort' "$STATE_FILE")" \
    '["אילת=Eilat","מטולה=Metula","עכו=Acre","תל אביב - דרום=Tel Aviv","תל אביב - צפון=Tel Aviv"]' "merged names stay paired"
for pair in אילת:Eilat עכו:Acre מטולה:Metula; do
    assert_contains "$(RED_ALERT_CITIES="${pair%%:*}" run_pulse)" "· ${pair#*:}"$'\033' "filter ${pair%%:*} shows its own city"
done
# Without a usable districts file the alert is shown, and the city is counted.
for content in "" "{broken" "[]" "null" '{"error":"x"}' missing; do
    printf '%s' "$content" > "$DISTRICTS_FILE"
    [[ "$content" == missing ]] && rm "$DISTRICTS_FILE"
    rm -f "$STATE_FILE"
    requested=none
    export RED_ALERT_CITIES=מטולה
    handle_alert new 1 "Missile warning" '["מטולה","מקום חדש"]' "$(date +%s)"
    assert_contains "$(run_pulse)" "MISSILES · $UNKNOWN_TITLE · 1 area, check the app"$'\033' "banner with districts file: ${content:-empty}"
    assert_equals "$requested" missile "sound with districts file: ${content:-empty}"
done

cleanup
report
