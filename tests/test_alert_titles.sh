#!/bin/bash
# The status line is English only: titles, instructions, threats and city names.
source "$(dirname "$0")/helpers.sh"
setup
export HOME="$TEST_TMPDIR" RED_ALERT_SOUND=off
unset RED_ALERT_MODE RED_ALERT_CITIES
setup_mock_daemon
STATE_FILE="$RED_ALERT_STATE_FILE"
export LOG_FILE="$TEST_TMPDIR/daemon.log" SOUND_DIR="$TEST_TMPDIR" DISTRICTS_FILE="$TEST_TMPDIR/districts.json"
for func in log write_state is_resolution_title is_enter_title handle_alert build_state translate_cities cities_match_filter; do
    eval "$(sed -n "/^${func}()/,/^}/p" "$SCRIPT_DIR/red-alert-daemon.sh")"
done
play_sound() { :; }
RED_ON=$'\033[41;97m'; YELLOW_ON=$'\033[43;30m'

# Letters and presentation forms, U+0590 to U+05FF and U+FB1D to U+FB4F.
assert_english() {
    assert_equals "$(printf '%s' "$1" | jq -Rs 'test("[\u0590-\u05FF\uFB1D-\uFB4F]")')" false "no Hebrew: $2"
}
colour_of() {
    case "$1" in *"$RED_ON"*) echo red ;; *"$YELLOW_ON"*) echo yellow ;; *) echo none ;; esac
}
now=$(date +%s)
save_state() { # cat, title, cities, cities_en, display until, extra
    local more='{}'
    now=$(date +%s)
    [[ -n "${6:-}" ]] && more=$6
    jq -n --arg cat "$1" --arg title "$2" --argjson he "$3" --argjson en "$4" --argjson until "$5" --argjson now "$now" --argjson more "$more" '
        {cat:$cat, title:$title, cities:$he, cities_en:$en, last_seen_unix:($now - 100),
         first_seen_unix:($now - 100), display_until_unix:$until} + $more' > "$STATE_FILE"
}

echo "Testing the title table..."
assert_english "ok" "plain text"
assert_equals "$(printf 'א' | jq -Rs 'test("[\u0590-\u05FF\uFB1D-\uFB4F]")')" true "the Hebrew check finds Hebrew"
assert_equals "$(jq -Rrn '[inputs | split("\t")[0]] as $have | input_filename | empty, ($have | length > 100)' "$SCRIPT_DIR/tests/alert-titles.tsv")" true "fixture read"
assert_equals "$(jq -rn --rawfile rows "$SCRIPT_DIR/tests/alert-titles.tsv" --slurpfile official "$SCRIPT_DIR/tests/cat10-titles.json" '
    ($rows | split("\n") | map(split("\t")[0])) as $have | ($official[0].flash + $official[0].update | unique) - $have | length')" 0 "every official title has an English text"
# One table, twice: the same lines in both status lines.
bash_table=$(sed -n "/^ALERT_TITLES='\$/,/^'\$/p" "$SCRIPT_DIR/claude-pulse" | sed '1d;$d')
ps_table=$(sed -n "/^        foreach (\$line in @'\$/,/^'@ /p" "$SCRIPT_DIR/claude-pulse.ps1" | sed '1d;$d')
assert_equals "$(printf '%s\n' "$bash_table" | wc -l | tr -d ' ')" 110 "title table has all its lines"
assert_equals "$ps_table" "$bash_table" "Bash and PowerShell have the same titles"
assert_equals "$(printf '%s\n' "$bash_table" | LC_ALL=C grep -Ecv '^[^|]+\|[ -{}~]+\|(threat|do|place|title)$')" 0 "every line is complete"
assert_equals "$(printf '%s\n' "$bash_table" | cut -d'|' -f1 | LC_ALL=C sort | LC_ALL=C uniq -d)" "" "no title twice"
eval "$(sed -n '/^normal_title()/,/^}/p' "$SCRIPT_DIR/claude-pulse")"
while IFS='|' read -r title _; do
    normal_title "$title"
    [[ "$_normal" == "$title" ]] || assert_equals "$_normal" "$title" "title is stored as it is looked up"
done <<< "$bash_table"

# Every title from saved state, also the endings that only 3.7.x saved. The
# colour comes from type 10 here, so a title of a threat is red too.
while IFS=$'\t' read -r title text colour; do
    [[ "$colour" == "not shown" ]] && colour=red
    for cat in 10 14; do
        save_state "$cat" "$title" '["Haifa"]' '["Haifa"]' "$((now+120))"
        output=$(RED_ALERT_CITIES=Haifa run_pulse "" minimal)
        assert_contains "$output" "$text" "$cat text: $text"
        assert_english "$output" "$cat $text"
        case "$title" in בדקות*|התרעה\ מוקדמת) [[ "$output" == *"Pre-alert — be prepared · $text"* ]] || assert_equals "$output" "$text" "advance notice" ;; esac
        assert_equals "$(colour_of "$output")" "$colour" "$cat colour: $text"
    done
done < "$SCRIPT_DIR/tests/alert-titles.tsv"

# The first instruction of each type, as a real alert for a user in the area.
cat > "$DISTRICTS_FILE" <<'EOF'
[{"label_he":"תל אביב - עבר הירקון","label":"Tel Aviv - Across the Yarkon"},{"label_he":"חיפה - כרמל","label":"Haifa - Carmel"}]
EOF
yarkon="תל אביב - עבר הירקון"
export RED_ALERT_CITIES="Tel Aviv"
while IFS='|' read -r cat label title text; do
    rm -f "$STATE_FILE"
    handle_alert real "$cat" "$title" "[\"$yarkon\"]" "$now"
    assert_equals "$(jq -r .title "$STATE_FILE")" "$title" "saved state keeps the original: $text"
    setup_mock_daemon
    now=$(date +%s)
    for density in minimal regular heavy taboola; do
        output=$(run_pulse "" "$density")
        assert_contains "$output" "$label" "$density $cat label: $label"
        assert_contains "$output" " · Tel Aviv - Across the Yarkon"$'\033' "$density $cat city: $text"
        assert_equals "$(colour_of "$output")" red "$density $cat is red: $text"
        assert_english "$output" "$density $cat $text"
        [[ "$density" == regular || "$density" == heavy || "$label" == ALERT ]] &&
            assert_contains "$output" "$label · $text · " "$density $cat: $text"
    done
done <<'FIRST'
1|MISSILES|ירי רקטות וטילים - היכנסו למרחב המוגן|Rocket and missile fire: enter the protected space
1|MISSILES|ירי רקטות וטילים - היכנסו מייד למרחב המוגן|Rocket and missile fire: enter the protected space now
1|MISSILES|ירי רקטות וטילים - היכנסו למרחב מוגן|Rocket and missile fire: enter a protected space
1|MISSILES|ירי רקטות וטילים - התקרבו למרחב מוגן|Rocket and missile fire: move near a protected space
2|ALERT|ירי בלתי קונבנציונלי|Non-conventional fire
6|UAV|חדירת כלי טיס עוין - היכנסו למרחב המוגן|Hostile aircraft intrusion: enter the protected space
6|UAV|כלי טייס עוין - היכנסו מייד למרחב המוגן|Hostile aircraft intrusion: enter the protected space now
6|UAV|כלי טיס עוין - היכנסו מיד למרחב המוגן|Hostile aircraft intrusion: enter the protected space now
6|UAV|כלי טיס עוין - היכנסו למרחב המוגן|Hostile aircraft intrusion: enter the protected space
3|EARTHQUAKE|רעידת אדמה - צאו לשטח פתוח|Earthquake: go out to an open area
4|RADIOLOGICAL|אירוע רדיולוגי - הסתגרו במבנה|Radiological event: seclude indoors immediately
5|TSUNAMI|חשש לצונמי - התרחקו מייד מחוף הים|Fear of tsunami: move away from the beach now
7|HAZARDOUS MATERIALS|אירוע חומרים מסוכנים - הסתגרו מייד במבנה|Hazardous materials event: seclude indoors immediately
13|INFILTRATION|חדירת מחבלים - היכנסו מייד למרחב המוגן|Terrorist infiltration: enter the protected space now
10|ALERT|היכנסו מייד למרחב המוגן|Enter the protected space now
10|ALERT|הודעה לציבור:|Public announcement, check the app
101|DRILL|תרגיל ירי רקטות וטילים|Rocket and missile fire drill
103|DRILL|תרגיל רעידת אדמה|Earthquake drill
105|DRILL|תרגיל צונאמי|Tsunami drill
107|DRILL|תרגיל חומרים מסוכנים|Hazardous materials drill
113|DRILL|תרגיל חדירת מחבלים|Terrorist infiltration drill
1|MISSILES|כותרת חדשה|Home Front Command alert, check the app
999|ALERT|כותרת חדשה|Home Front Command alert, check the app
FIRST
assert_contains "$(cat "$LOG_FILE")" "title=ירי רקטות וטילים - היכנסו למרחב המוגן id=real cities=[\"$yarkon\"]" "log keeps the Hebrew original"

# The spelling must not decide whether the instruction is seen. A half-known
# title, a negation or an addition must not pass for the known one.
while IFS='|' read -r title text; do
    save_state 1 "$title" '["Tel Aviv"]' '["Tel Aviv"]' "$((now+120))"
    output=$(run_pulse)
    assert_contains "$output" "MISSILES · $text · Tel Aviv" "$text: $title"
    assert_english "$output" "$title"
done <<SPELLING
ירי רקטות וטילים – היכנסו  מיד למרחב המוגן|Rocket and missile fire: enter the protected space now
  ירי רקטות  וטילים  —  היכנסו למרחב המוגן  |Rocket and missile fire: enter the protected space
ירי רקטות וטילים -היכנסו למרחב המוגן|Rocket and missile fire: enter the protected space
חדירת כלי טייס עוין־ היכנסו מייד למרחב המוגן|Hostile aircraft intrusion: enter the protected space now
חשש לצונאמי - התרחקו מיד מחוף הים|Fear of tsunami: move away from the beach now
חדירת מחבלים - החשש הוסר|Terrorist infiltration: no longer suspected
איום מקפריסין - התקרבו למרחב המוגן|Threat alert: move near a protected space
ירי רקטות וטילים - לא היכנסו למרחב המוגן|$UNKNOWN_TITLE
ירי רקטות וטילים - אין להיכנס למרחב המוגן|$UNKNOWN_TITLE
ירי רקטות וטילים - היכנסו למרחב המוגן - האירוע הסתיים|$UNKNOWN_TITLE
ירי רקטות וטילים - האירוע הסתיים לא|$UNKNOWN_TITLE
ירי רקטות וטילים - היכנסו|$UNKNOWN_TITLE
רעידת אדמה - ירי רקטות וטילים|$UNKNOWN_TITLE
היכנסו למרחב המוגן - ירי רקטות וטילים|$UNKNOWN_TITLE
איום מלבנון|$UNKNOWN_TITLE
לבנון|$UNKNOWN_TITLE
threat|$UNKNOWN_TITLE
.*|$UNKNOWN_TITLE
SPELLING

echo "Testing city names..."
unnamed="1 area, check the app"
for density in minimal regular heavy taboola; do
    setup_mock_daemon  # a fresh heartbeat, this suite runs for minutes
    while IFS='|' read -r filter he en want; do
        for cat in 1 10; do
            title="היכנסו למרחב המוגן"
            save_state "$cat" "$title" "$he" "$en" "$((now+120))"
            if [[ "$filter" == all ]]; then output=$(RED_ALERT_MODE=all RED_ALERT_CITIES="" run_pulse "" "$density")
            else output=$(RED_ALERT_CITIES="$filter" run_pulse "" "$density"); fi
            assert_contains "$output" " · $want"$'\033' "$density $cat filter $filter: $want"
            assert_equals "$(colour_of "$output")" red "$density $cat filter $filter in full colour"
            assert_english "$output" "$density $cat filter $filter"
        done
    done <<CITIES
all|["מקום חדש"]|["מקום חדש"]|$unnamed
all|["מקום","חיפה"]|["מקום","Haifa"]|Haifa · +$unnamed
all|["א","ב","חיפה"]|["א","ב","Haifa"]|Haifa · +2 areas, check the app
all|["א","ב"]|["א","ב"]|2 areas, check the app
all|["א","ב"]|[]|2 areas, check the app
all|["A","B"]|["Haifa מערב","Haïfa’s – Bay"]|Haïfa’s – Bay · +$unnamed
all|["A"]|["Хайфа"]|$unnamed
מקום חדש|["חיפה","מקום חדש"]|["Haifa","מקום חדש"]|$unnamed
Tel Aviv|["תל אביב - דרום","חיפה"]|["תל אביב - דרום","Haifa"]|Tel Aviv
Haifa, tel aviv |["תל אביב - דרום","תל אביב - צפון","חיפה"]|["תל אביב - דרום","תל אביב - צפון","Haifa"]|Haifa · tel aviv
תל אביב|["תל אביב - דרום"]|["תל אביב - דרום"]|$unnamed
CITIES
    # More than three names take turns. The rest is still counted.
    save_state 1 "" '["א","b","c","d","e"]' '["א","Same","Same","Same","Same"]' "$((now+120))"
    assert_contains "$(RED_ALERT_MODE=all run_pulse "" "$density")" "4 cities · Same · +$unnamed"$'\033' "$density long list"
    # The recent line, the yellow instruction, and state of 3.7.x and 3.8.0.
    save_state 1 "ירי רקטות וטילים" '["מקום"]' '["מקום"]' "$((now-1))"
    output=$(RED_ALERT_CITIES=מקום run_pulse "" "$density")
    assert_contains "$output" " · $unnamed · 1m ago" "$density recent line"
    assert_english "$output" "$density recent line"
    near="איום מלבנון - התקרבו למרחב מוגן"
    nested=$(jq -nc --arg title "$near" --argjson until "$((now+120))" '{pre_alert:{cat:"14",title:$title,cities:["מקום"],cities_en:["מקום"],display_until_unix:$until}}')
    for state in "10|$((now+120))|{}" "14|$((now+120))|{}" "1|1|$nested"; do
        IFS='|' read -r cat until extra <<< "$state"
        save_state "$cat" "$near" '["מקום"]' '["מקום"]' "$until" "$extra"
        output=$(RED_ALERT_CITIES=מקום run_pulse "" "$density")
        assert_contains "$output" "${YELLOW_ON}⚠️ Threat from Lebanon: move near a protected space · $unnamed"$'\033' "$density yellow from type $cat"
        assert_english "$output" "$density yellow from type $cat"
    done
done
# Without a districts file, from the feed to the screen.
rm -f "$DISTRICTS_FILE" "$STATE_FILE"
handle_alert lost 1 "ירי רקטות וטילים - היכנסו למרחב המוגן" '["תל אביב - עבר הירקון","מקום חדש"]' "$now"
output=$(RED_ALERT_CITIES="Tel Aviv" run_pulse)
assert_contains "$output" "enter the protected space · Tel Aviv"$'\033' "missing districts file: the filter names its city"
output=$(RED_ALERT_CITIES="מקום חדש" run_pulse)
assert_contains "$output" "enter the protected space · $unnamed" "missing districts file: Hebrew filter"
assert_english "$output" "missing districts file"

cleanup
report
