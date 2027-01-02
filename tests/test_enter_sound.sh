#!/bin/bash
# A general message (type 10 or 14) that orders people to enter a protected
# space or a building now has the urgent sound, with its own cooldown.
source "$(dirname "$0")/helpers.sh"
setup
export HOME="$TEST_TMPDIR"
STATE_DIR="$TEST_TMPDIR" STATE_FILE="$RED_ALERT_STATE_FILE" LOG_FILE="$TEST_TMPDIR/daemon.log"
SOUND_DIR="$TEST_TMPDIR/static" DISTRICTS_FILE="$TEST_TMPDIR/missing" PLAYED="$TEST_TMPDIR/played"
mkdir -p "$SOUND_DIR"; touch "$SOUND_DIR/go.m4a" "$SOUND_DIR/early.m4a"
unset RED_ALERT_SOUND RED_ALERT_SOUND_COOLDOWN_PRE RED_ALERT_SOUND_COOLDOWN_MISSILE RED_ALERT_SOUND_COOLDOWN RED_ALERT_CITIES
export RED_ALERT_MODE=all
for func in log write_state is_resolution_title is_enter_title handle_alert build_state translate_cities cities_match_filter play_sound; do
    eval "$(sed -n "/^${func}()/,/^}/p" "$SCRIPT_DIR/red-alert-daemon.sh")"
done
# No real sound. play_sound finds this function first.
afplay() { basename "$1" .m4a >> "$PLAYED"; }

reset() { wait; rm -f "$PLAYED" "$STATE_FILE" "$STATE_DIR"/red_alert_last_sound_*; }
alert() { handle_alert "id" "$1" "$2" "${3:-[\"Haifa\"]}" "$(date +%s)"; wait; }
played() { [[ ! -f "$PLAYED" ]] || tr '\n' ' ' < "$PLAYED"; }
age() { echo "$(( $(date +%s) - $2 ))" > "$STATE_DIR/red_alert_last_sound_$1"; }
near="איום מלבנון - התקרבו למרחב מוגן"
enter="היכנסו מייד למרחב המוגן"

echo "Testing which titles are urgent..."
while IFS='|' read -r expected title; do
    for cat in 10 14; do
        reset; alert "$cat" "$title"
        assert_equals "$(played)" "${expected:+$expected }" "$cat ${expected:-silent}: $title"
    done
done <<'TITLES'
go|היכנסו למרחב המוגן
go|היכנסו למרחב מוגן
go|היכנסו מיד למרחב המוגן
go|היכנסו מייד למרחב המוגן
go|היכנסו מיד למרחב מוגן
go|היכנסו למבנה
go|היכנסו מייד למבנה
go|הסתגרו במבנה
go|הסתגרו מיד במבנה
go|הסתגרו מייד במבנה
go|ירי רקטות וטילים - היכנסו למרחב המוגן
go|ירי רקטות וטילים - היכנסו מייד למרחב המוגן
go|ירי רקטות וטילים – היכנסו  מייד למרחב המוגן
go|ירי רקטות וטילים -היכנסו למרחב המוגן
go|איום חדש - היכנסו למרחב המוגן
go|פיקוד העורף: היכנסו למרחב המוגן
go|אירוע במרחב הקרייה למחקר גרעיני  - היכנסו למבנה
go|אירוע רדיולוגי - הסתגרו במבנה
go|אירוע רדיולוגי - הסתגרו במבנה!
go|היכנסו למרחב המוגן ושהו בו עד להודעה חדשה
go|היכנסו למרחב המוגן, אין לצאת ממנו
early|התקרבו למרחב המוגן
early|איום מלבנון - התקרבו למרחב מוגן
early|המשך שהייה במרחב המוגן
early|המשך שהייה במבנה
early|המשך הסתגרות במבנה
early|שהו במרחב המוגן
early|יש לשהות במרחב מוגן
early|שהו בסמוך למרחב מוגן
early|שהייה בסמיכות למרחב מוגן
early|יציאה ממרחב מוגן ושהייה בסמוך
early|אין לצאת מהמרחב המוגן
early|אין להיכנס למרחב המוגן
early|לא להיכנס למבנה
early|אין צורך להסתגר במבנה
early|לא היכנסו למרחב המוגן
early|בעת אזעקה היכנסו למרחב המוגן
early|הישמעו להנחיות פיקוד העורף
early|תרגיל ירי רקטות וטילים
early|תרגיל ירי רקטות וטילים - היכנסו למרחב המוגן
early|בדקות הקרובות צפויות להתקבל התרעות באזורך
early|שיבושים בצופרים
early|Unknown title
early|היכנסו לאתר פיקוד העורף
early|היכנסו למבנהו
|ניתן לצאת מהמרחב המוגן
|האירוע הסתיים
TITLES

echo "Testing cooldowns..."
reset; alert 10 "$near"; alert 10 "$enter"
assert_equals "$(played)" "early go " "enter after move near plays both"
alert 10 "$enter"; alert 10 "הסתגרו במבנה"; alert 10 "$near"
assert_equals "$(played)" "early go " "repeats within the cooldown are silent"
# A fixed clock for the two edges: age and play_sound read the same second.
NOW=$(command date +%s)
date() { if [[ "$*" == "+%s" ]]; then echo "$NOW"; else command date "$@"; fi; }
age enter 59; alert 10 "$enter"
assert_equals "$(played)" "early go " "enter is silent at 59 seconds"
age enter 60; alert 10 "$enter"
assert_equals "$(played)" "early go go " "enter plays again at 60 seconds"
unset -f date
reset; alert 10 "$enter"; alert 1 ""; alert 1 ""
assert_equals "$(played)" "go go " "enter does not silence a missile alert"
reset; alert 1 ""; alert 10 "$enter"; alert 1 ""
assert_equals "$(played)" "go go " "a missile alert does not silence enter"
reset; age missile 30; alert 10 "$enter"; before=$(cat "$STATE_DIR/red_alert_last_sound_missile")
alert 1 ""
assert_equals "$(played)|$(cat "$STATE_DIR/red_alert_last_sound_missile")" "go |$before" "the missile cooldown is not changed"

echo "Testing the user's settings..."
reset; RED_ALERT_SOUND=off; alert 10 "$enter"; unset RED_ALERT_SOUND
assert_equals "$(played)" "" "sound off"
RED_ALERT_SOUND_COOLDOWN_MISSILE=5; reset; age enter 6; alert 10 "$enter"; unset RED_ALERT_SOUND_COOLDOWN_MISSILE
assert_equals "$(played)" "go " "the user's urgent cooldown"
RED_ALERT_MODE="" RED_ALERT_CITIES="Haifa"
reset; alert 10 "$enter" '["Eilat"]'
assert_equals "$(played)" "" "another city"
alert 10 "$enter" '["Eilat","Haifa"]'
assert_equals "$(played)" "go " "a city of the filter"

reset
cleanup
report
