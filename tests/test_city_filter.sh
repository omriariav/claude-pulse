#!/bin/bash
# Tests for city filtering logic (filter_alert_cities function)

source "$(dirname "$0")/helpers.sh"
setup
setup_mock_daemon

echo "Testing city filtering..."

now=$(date +%s)

# test_hebrew_mapping: English filter matches via Hebrew→English mapping
export RED_ALERT_CITIES="Tel Aviv"
unset RED_ALERT_MODE
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"alert_id":"t1","cat":"1","title":"t","cities":["תל אביב - יפו"],"cities_en":["Tel Aviv - Jaffa"],"last_seen_unix":$now,"cleared_unix":0,"first_seen_unix":$now,"display_until_unix":$((now+120))}
EOF
output=$(run_pulse)
assert_contains "$output" "Tel Aviv" "Hebrew mapping: English filter matches Hebrew city"

# test_direct_hebrew_filter: Hebrew text as filter matches Hebrew city
export RED_ALERT_CITIES="רמלה"
unset RED_ALERT_MODE
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"alert_id":"t2","cat":"1","title":"t","cities":["רמלה"],"cities_en":["Ramla"],"last_seen_unix":$now,"cleared_unix":0,"first_seen_unix":$now,"display_until_unix":$((now+120))}
EOF
output=$(run_pulse)
assert_contains "$output" "Ramla" "Direct Hebrew filter: Hebrew text matches Hebrew city"

# test_english_fuzzy: partial English substring matches
export RED_ALERT_CITIES="Across the Yarkon"
unset RED_ALERT_MODE
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"alert_id":"t3","cat":"1","title":"t","cities":["תל אביב - עבר הירקון"],"cities_en":["Tel Aviv - Across the Yarkon"],"last_seen_unix":$now,"cleared_unix":0,"first_seen_unix":$now,"display_until_unix":$((now+120))}
EOF
output=$(run_pulse)
assert_contains "$output" "Across the Yarkon" "English fuzzy: partial substring matches"

# test_no_match: unrelated filter shows no alert
export RED_ALERT_CITIES="Eilat"
unset RED_ALERT_MODE
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"alert_id":"t4","cat":"1","title":"t","cities":["תל אביב"],"cities_en":["Tel Aviv"],"last_seen_unix":$now,"cleared_unix":0,"first_seen_unix":$now,"display_until_unix":$((now+120))}
EOF
output=$(run_pulse)
assert_not_contains "$output" "MISSILES" "No match: unrelated city filter hides alert"
assert_not_contains "$output" "Tel Aviv" "No match: unrelated filter hides cities"

# test_pre_alert_fallback_hebrew: main has no city match, pre_alert matches via Hebrew mapping
# This is the regression test for issue #16
export RED_ALERT_CITIES="Tel Aviv"
unset RED_ALERT_MODE
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"alert_id":"uav1","cat":"6","title":"t","cities":["מטולה"],"cities_en":["Metula"],"last_seen_unix":$now,"cleared_unix":0,"first_seen_unix":$now,"display_until_unix":$((now+120)),"pre_alert":{"alert_id":"p1","cat":"14","title":"התרעה מוקדמת","cities":["תל אביב - עבר הירקון"],"cities_en":["Tel Aviv - Across the Yarkon"],"last_seen_unix":$now,"first_seen_unix":$now,"display_until_unix":$((now+120))}}
EOF
output=$(run_pulse)
assert_contains "$output" "Pre-alert" "Pre-alert fallback Hebrew: shows pre-alert when main filtered out (#16)"
assert_not_contains "$output" "UAV" "Pre-alert fallback Hebrew: UAV hidden when no city match"

# test_multiple_filters: comma-separated filters match different cities
export RED_ALERT_CITIES="Tel Aviv,Haifa"
unset RED_ALERT_MODE
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"alert_id":"t5","cat":"1","title":"t","cities":["תל אביב","חיפה","אשדוד"],"cities_en":["Tel Aviv","Haifa","Ashdod"],"last_seen_unix":$now,"cleared_unix":0,"first_seen_unix":$now,"display_until_unix":$((now+120))}
EOF
output=$(run_pulse)
assert_contains "$output" "Tel Aviv" "Multiple filters: Tel Aviv matched"
assert_contains "$output" "Haifa" "Multiple filters: Haifa matched"
assert_not_contains "$output" "Ashdod" "Multiple filters: Ashdod filtered out"

# test_case_insensitive: filter is case-insensitive
export RED_ALERT_CITIES="tel AVIV"
unset RED_ALERT_MODE
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"alert_id":"t6","cat":"1","title":"t","cities":["תל אביב"],"cities_en":["Tel Aviv"],"last_seen_unix":$now,"cleared_unix":0,"first_seen_unix":$now,"display_until_unix":$((now+120))}
EOF
output=$(run_pulse)
assert_contains "$output" "Tel Aviv" "Case insensitive: mixed-case filter matches"

# test_hebrew_only_state: state with only .cities (no cities_en) still filters
export RED_ALERT_CITIES="תל אביב"
unset RED_ALERT_MODE
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"alert_id":"t7","cat":"1","title":"t","cities":["תל אביב - מרכז העיר"],"last_seen_unix":$now,"cleared_unix":0,"first_seen_unix":$now,"display_until_unix":$((now+120))}
EOF
output=$(run_pulse)
assert_contains "$output" "MISSILES" "Hebrew-only state: alert shown when cities_en missing"

# test_trailing_comma_filter: trailing comma in filter doesn't match everything
export RED_ALERT_CITIES="Eilat,"
unset RED_ALERT_MODE
cat > "$RED_ALERT_STATE_FILE" <<EOF
{"alert_id":"t8","cat":"1","title":"t","cities":["תל אביב"],"cities_en":["Tel Aviv"],"last_seen_unix":$now,"cleared_unix":0,"first_seen_unix":$now,"display_until_unix":$((now+120))}
EOF
output=$(run_pulse)
assert_not_contains "$output" "MISSILES" "Trailing comma: empty filter entry doesn't match all"
assert_not_contains "$output" "Tel Aviv" "Trailing comma: Tel Aviv not shown for Eilat filter"

# A filter and a city name are plain text: never a pattern, a program or a command.
eval "$(sed -n '/^cities_match_filter()/,/^}/p' "$SCRIPT_DIR/red-alert-daemon.sh")"
names_en='["Be\u0027er Ora","Ha\u2019Ayin \"East\"","A.B* [x] $(touch pwned) \\d","Tel Aviv - South"]'
names_he='["באר אורה","ראש העין","א.ב*","תל אביב - דרום"]'
printf '{"cat":"1","cities":%s,"cities_en":%s,"display_until_unix":%s}' \
    "$names_he" "$names_en" "$((now+600))" > "$RED_ALERT_STATE_FILE"
cd "$TEST_TMPDIR" || exit 1
for locale in C en_US.UTF-8; do
    while IFS='|' read -r filter want; do
        export RED_ALERT_CITIES="$filter"
        output=$(LC_ALL="$locale" run_pulse "" minimal)
        if [[ "$want" == none ]]; then
            assert_not_contains "$output" "MISSILES" "$locale: no city for $filter"
        else
            assert_contains "$output" "MISSILES · $want"$'\033' "$locale: only $want for $filter"
        fi
        sound=none
        LC_ALL="$locale" cities_match_filter "$names_he" "$names_en" && sound=yes
        assert_equals "$sound" "$([[ "$want" == none ]] && echo none || echo yes)" "$locale: sound for $filter"
    done <<'FILTERS'
BE'ER|Be'er Ora
ha’ayin "e|Ha’Ayin "East"
a.b* [X]|A.B* [x] $(touch pwned) \d
$(touch pwned)|A.B* [x] $(touch pwned) \d
\d|A.B* [x] $(touch pwned) \d
א.ב*|A.B* [x] $(touch pwned) \d
אורה|Be'er Ora
 - s|Tel Aviv - South
תל אביב - ד|Tel Aviv - South
 tel aviv , Nowhere|Tel Aviv - South
.*ora|none
[a-z]|none
^Tel|none
`touch pwned`|none
\1|none
Nowhere|none
, ,|none
FILTERS
done
cd "$SCRIPT_DIR" || exit 1
assert_equals "$(test -e "$TEST_TMPDIR/pwned" && echo ran || echo clean)" clean "no filter or name runs as a command"

# A nationwide wave with other warnings must be drawn before the next redraw,
# and must not hold up the next poll. A loop per city needs over 15 seconds.
names_en=$(jq -nc '[range(1500) | "Town \(.) - Regional"]')
names_he=$(jq -nc '[range(1500) | "יישוב \(.) - אזורי"]')
jq -nc --argjson en "$names_en" --argjson he "$names_he" --argjson until "$((now+600))" '
    def alert($cat): {cat:$cat,cities:$he,cities_en:$en,display_until_unix:$until};
    alert("1") + {concurrent:[alert("6"),alert("3"),alert("5")]}' > "$RED_ALERT_STATE_FILE"
export RED_ALERT_CITIES="Nowhere,Zzz,אין כזה,Qqq,town 1499"
SECONDS=0
output=$(run_pulse "" minimal)
elapsed=$SECONDS
assert_contains "$output" "TSUNAMI · Town 1499 - Regional" "large alert: all four warnings drawn"
assert_equals "$((elapsed < 5))" 1 "large alert: drawn in time (${elapsed}s)"
SECONDS=0
cities_match_filter "$names_he" "$names_en"
assert_equals "$?" 0 "large alert: sound decision"
elapsed=$SECONDS
assert_equals "$((elapsed < 5))" 1 "large alert: sound decided in time (${elapsed}s)"

cleanup
report
