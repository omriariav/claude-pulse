#!/bin/bash
# Tests for is_resolution_title() — Pikud HaOref "threat removed/cancelled" detection.
# Resolution titles arrive under cat=14 (or cat=10) and must NOT render as "be prepared".

TESTS_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$TESTS_DIR/helpers.sh"
setup

DAEMON="$TESTS_DIR/../red-alert-daemon.sh"

# Pull the function out of the daemon source without running its main loop
eval "$(sed -n '/^is_resolution_title()/,/^}/p' "$DAEMON")"

echo "Testing is_resolution_title()..."

# Resolutions — must match (return 0)
resolution_titles=(
    "ניתן לצאת מהמרחב המוגן"
    "סיום שהייה בסמוך למרחב המוגן"
    "התרעת שווא על רעידת אדמה"
    "האירוע הסתיים"
    "הוסר החשש לחדירת מחבלים"           # "concern of terrorist infiltration removed" (the original bug)
    "הוסרה ההתרעה"                       # feminine "removed"
    "הוסרו ההתרעות"                      # plural "removed"
    "הסתיים האירוע"                      # "event ended" (cat=10 precedent)
    "הסתיימה ההתקפה"                     # feminine "ended"
    "הסתיימו ההתרעות"                    # plural "ended"
    "בוטל האירוע"                        # "event cancelled"
    "בוטלה ההתרעה"                       # feminine "cancelled"
    "בוטלו ההתרעות"                      # plural "cancelled"
    "נשלל החשש לחדירת מחבלים"          # "infiltration concern ruled out"
    "נשללה החדירה"                       # feminine "ruled out"
    "נשללו ההתרעות"                      # plural "ruled out"
    "אין חשש לחדירת מחבלים"             # "no concern of infiltration"
)

for title in "${resolution_titles[@]}"; do
    if is_resolution_title "$title"; then
        echo -e "  ${GREEN}PASS${RESET} matches resolution: $title"
        ((PASS_COUNT++))
    else
        echo -e "  ${RED}FAIL${RESET} should match resolution: $title"
        ((FAIL_COUNT++))
    fi
done

# Legitimate pre-alerts — must NOT match (return 1)
pre_alert_titles=(
    "האירוע לא הסתיים"
    "חדירת מחבלים - אין לצאת מהמרחב המוגן"
    "היכנסו מייד למרחב המוגן"
    "הוסר החשש אבל היכנסו למרחב המוגן"
    "לא ניתן לצאת מהמרחב המוגן"
    "עדכון"
    "בדקות הקרובות צפויות להתקבל התרעות"  # "in the coming minutes expect alerts"
    "ירי רקטות וטילים"                      # "rocket and missile fire"
    "חדירת כלי טיס עוין"                    # "hostile aircraft infiltration"
    "חשד לחדירת מחבלים"                    # "suspected terrorist infiltration"
    "התרעה מוקדמת"                          # "early warning"
    ""                                       # empty title
)

for title in "${pre_alert_titles[@]}"; do
    if ! is_resolution_title "$title"; then
        echo -e "  ${GREEN}PASS${RESET} not a resolution: ${title:-<empty>}"
        ((PASS_COUNT++))
    else
        echo -e "  ${RED}FAIL${RESET} should NOT match resolution: $title"
        ((FAIL_COUNT++))
    fi
done

# The official table contains one title in both sets. Ambiguity means warn.
titles="$TESTS_DIR/cat10-titles.json"
assert_equals "$(jq '.flash | length' "$titles")" "42" "official flash count"
assert_equals "$(jq '.update | length' "$titles")" "35" "official update count"
while IFS= read -r title; do
    if is_resolution_title "$title"; then
        echo "FAIL: flash classified as resolution: $title"
        ((FAIL_COUNT++))
    else
        ((PASS_COUNT++))
    fi
done < <(jq -r '.flash[]' "$titles")
while IFS= read -r title; do
    if is_resolution_title " $title "; then
        ((PASS_COUNT++))
    else
        echo "FAIL: missed unambiguous update: $title"
        ((FAIL_COUNT++))
    fi
done < <(jq -r '(.update - .flash)[]' "$titles")

cleanup
report
