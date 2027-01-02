#!/bin/bash
# A name in RED_ALERT_CITIES that matches no official city never shows an alert.
# The status line must say so instead of green, and only when it is sure.
source "$(dirname "$0")/helpers.sh"
setup
export HOME="$TEST_TMPDIR/home" RED_ALERT_SOUND=off
unset RED_ALERT_MODE RED_ALERT_CITIES
mkdir -p "$HOME/.claude" "$TEST_TMPDIR/bin"
unset RED_ALERT_DISTRICTS_FILE
LIST="$HOME/.claude/districts_eng.json"
SAVED="$RED_ALERT_STATE_DIR/city_filter_check"
HINT="no known city matches"
setup_mock_daemon

write_list() {
    cat > "$LIST" <<'JSON'
[{"label":"Metulla","label_he":"מטולה","areaname":"Upper Galilee"},
 {"label":"Tel Aviv - City Center","label_he":"תל אביב - מרכז העיר","areaname":"Dan"},
 {"label":"Haifa - Carmel","label_he":"חיפה - כרמל"},
 {"label":"","label_he":"כפר ללא תרגום"}, null, {"label":null,"label_he":7}]
JSON
    touch -t 202001010000 "$LIST"
}
# Every case starts without a saved answer.
hint_for() { rm -f "$SAVED"; RED_ALERT_CITIES="$1" run_pulse "" "${2:-minimal}"; }

echo "Testing the city filter hint..."
write_list
for density in minimal regular heavy taboola; do
    setup_mock_daemon
    output=$(hint_for "Metulla,Metula" "$density")
    assert_contains "$output" "🟡 Alerts: $HINT \"Metula\"" "$density names the wrong filter"
    assert_contains "$output" $'\033'"[" "$density hint has a colour"
    assert_not_contains "$output" "🟢" "$density hint replaces green"
    assert_contains "$(hint_for "Metulla" "$density")" "🟢" "$density green for a known city"
    setup_mock_state 1 '["מטולה"]'
    output=$(hint_for "Metulla,מטולה,Nowhere" "$density")
    assert_contains "$output" "MISSILES" "$density alert is shown"
    assert_not_contains "$output" "$HINT" "$density alert has priority"
    rm -f "$RED_ALERT_STATE_FILE" "$RED_ALERT_STATE_DIR/feed_status"
    output=$(hint_for "Nowhere" "$density")
    assert_contains "$output" "Alerts feed stale" "$density stale feed is shown"
    assert_not_contains "$output" "$HINT" "$density stale feed has priority"
done
setup_mock_daemon
# Yellow as the other hints, in RGB and in the 16 colours of taboola.
yellow=$(sed -n "s/^ *C_YELLOW=[\"']\(.*\)[\"']\$/\1/p" "$SCRIPT_DIR/claude-pulse" | head -1)
assert_contains "$(hint_for Nowhere minimal)" "$(printf '%b' "$yellow")🟡 Alerts: $HINT" "hint is yellow"
assert_contains "$(hint_for Nowhere taboola)" $'\033[33m🟡 Alerts: '"$HINT" "taboola hint is yellow"

while IFS= read -r filter; do
    assert_contains "$(hint_for "$filter")" "🟢" "known: $filter"
done <<'KNOWN'
metulla
 METULLA , haifa
Carmel
City Center
Tel Aviv - City Center
מטולה
תל אביב - מרכז העיר
כרמל
כפר ללא תרגום
Eilat
beersheva
Ra'anana
Metulla,
,Metulla,,
KNOWN
assert_contains "$(hint_for "Nowhere,Metulla,Elsewhere,Third")" "$HINT \"Nowhere\" and 2 more" "several wrong names"
assert_contains "$(hint_for "Dan")" "$HINT \"Dan\"" "an area name is not in an alert"
assert_contains "$(hint_for ".*")" "$HINT \".*\"" "a filter is not a pattern"
assert_contains "$(hint_for " , ,")" "🟡 Alerts: the city filter is empty" "only commas"
# English only, and no control of the terminal.
output=$(hint_for "Metulla,עיר שאינה קיימת")
assert_contains "$output" "$HINT name 2 in your filter" "Hebrew name is counted, not shown"
assert_not_contains "$output" "עיר" "no Hebrew in the status line"
output=$(hint_for $'x\033[2Jy')
assert_contains "$output" "$HINT name 1 in your filter" "control characters are not shown"
assert_not_contains "$output" $'\033[2J' "no terminal control from a filter"
assert_contains "$(hint_for 'a\033[2Jb%s')" 'matches "a\033[2Jb%s"' "backslash and percent are plain text"
RED_ALERT_MODE=all
export RED_ALERT_MODE
assert_contains "$(hint_for Nowhere)" "🟢" "mode all has no filter"
unset RED_ALERT_MODE

# Not sure means no hint.
for content in missing '' '[' '{}' '[]' '[1,null]' '{"error":"blocked"}' '<html>' '[{"label":"Haifa"}]' '[{"label_he":"חיפה"}]' \
    '[{"label":"Haifa","label_he":"חיפה"}'; do
    printf '%s' "$content" > "$LIST"
    [[ "$content" == missing ]] && rm -f "$LIST"
    assert_contains "$(hint_for Nowhere)" "🟢" "no hint with this city list: ${content:-empty}"
done
write_list; chmod 000 "$LIST"
[[ -r "$LIST" ]] || assert_contains "$(hint_for Nowhere)" "🟢" "no hint with an unreadable city list"
chmod 600 "$LIST"

echo "Testing that a redraw stays cheap..."
real_jq=$(command -v jq)
cat > "$TEST_TMPDIR/bin/jq" <<SH
#!/bin/bash
[[ "\$*" != *districts_eng.json* ]] || echo x >> "$TEST_TMPDIR/list.log"
exec "$real_jq" "\$@"
SH
chmod +x "$TEST_TMPDIR/bin/jq"
reads() { wc -l < "$TEST_TMPDIR/list.log" | tr -d ' '; }
redraw() { PATH="$TEST_TMPDIR/bin:$PATH" RED_ALERT_CITIES="$1" run_pulse "" minimal; }
write_list; rm -f "$SAVED"; : > "$TEST_TMPDIR/list.log"
for run in 1 2 3; do assert_contains "$(redraw Nowhere)" "$HINT" "redraw $run"; done
assert_equals "$(reads)" 1 "the list is read once for many redraws"
for run in 1 2; do assert_contains "$(redraw Metulla)" "🟢" "changed filter, redraw $run"; done
assert_equals "$(reads)" 2 "a changed filter is checked once"
assert_contains "$(redraw Newtown)" "$HINT" "not in the list yet"
echo '[{"label":"Newtown","label_he":"עיר"}]' > "$LIST"
touch -t 203001010000 "$LIST"
assert_contains "$(redraw Newtown)" "🟢" "a new list is read"
echo '[' > "$LIST"; touch -t 202001010000 "$LIST"; rm -f "$SAVED"; : > "$TEST_TMPDIR/list.log"
redraw Nowhere >/dev/null; redraw Nowhere >/dev/null
assert_equals "$(reads)" 1 "a broken list is read once"
assert_equals "$(find "$RED_ALERT_STATE_DIR" -name 'city_filter_check.*')" "" "no temporary files left"

cleanup
report
