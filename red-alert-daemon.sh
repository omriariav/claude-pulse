#!/bin/bash
# red-alert-daemon.sh v3.7.1: Background daemon for Pikud HaOref alert monitoring
# Polls the official alert API every 2 seconds and writes state to disk
# Supports: normal mode (API), all mode (API, no filter), mock mode (offline testing)

STATE_DIR="${RED_ALERT_STATE_DIR:-$HOME/.local/state/claude-pulse}"
mkdir -p "$STATE_DIR" 2>/dev/null
STATE_FILE="${STATE_DIR}/red_alert_state.json"
PID_FILE="${STATE_DIR}/red_alert_daemon.pid"
LOG_FILE="${STATE_DIR}/red_alert_daemon.log"
VERSION_FILE="${STATE_DIR}/daemon_version"
FEED_FILE="${STATE_DIR}/feed_status"
DAEMON_VERSION=$(sed -n '2s/.*v\([0-9.]*\).*/\1/p' "$0" 2>/dev/null)
POLL_INTERVAL="${RED_ALERT_POLL_INTERVAL:-2}"
API_URL="https://www.oref.org.il/warningMessages/alert/Alerts.json"

# Mock data for testing (cycles through these)
MOCK_SCENARIOS=(
    '{"cat":"1","title":"ירי רקטות וטילים","data":["תל אביב - מרכז העיר","רמת גן - מערב"]}'
    '{"cat":"6","title":"חדירת כלי טיס עוין","data":["חיפה - כרמל","חיפה - מפרץ"]}'
    '{}'
    '{"cat":"3","title":"רעידת אדמה","data":["אילת"]}'
    '{"cat":"1","title":"ירי רקטות וטילים","data":["אשדוד","אשקלון","באר שבע","נתניה","הרצליה"]}'
    '{}'
)

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SOUND_DIR="${RED_ALERT_SOUND_DIR:-$SCRIPT_DIR/static}"
DISTRICTS_FILE="${RED_ALERT_DISTRICTS_FILE:-$HOME/.claude/districts_eng.json}"
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $1" >> "$LOG_FILE"
}

cleanup() {
    log "Daemon stopping (PID $$)"
    # Only remove PID/version files and lock if they're ours
    current_pid=$(cat "$PID_FILE" 2>/dev/null)
    if [[ "$current_pid" == "$$" ]]; then
        rm -f "$PID_FILE" "$VERSION_FILE"
        rm -rf "${STATE_DIR}/daemon.lock"
    fi
    exit 0
}

trap cleanup SIGTERM SIGINT EXIT

# Write state atomically (temp file + rename)
write_state() {
    local tmp_file="${STATE_FILE}.$$"
    echo "$1" > "$tmp_file"
    mv -f "$tmp_file" "$STATE_FILE"
}

# Exact stand-down titles only. The same generic update can be a warning,
# and a longer message can include new instructions after an ending.
# Source: alertsTranslation.json, matrixCatId 10 (see tests/cat10-titles.json).
is_resolution_title() {
    local title="$1"
    title=${title#"${title%%[![:space:]]*}"}
    title=${title%"${title##*[![:space:]]}"}
    case "$title" in
        "אירוע במרכז למחקר גרעיני - אין הנחיות לציבור") return 0 ;;
        "אירוע במרכז למחקר גרעיני בשורק  – ניתן לצאת ממבנים") return 0 ;;
        "אירוע בקריה למחקר גרעיני - אין הנחיות לציבור") return 0 ;;
        "אירוע בקריה למחקר גרעיני - ניתן לחזור לבתים") return 0 ;;
        "אירוע בקריה למחקר גרעיני בנגב  – ניתן לצאת ממבנים") return 0 ;;
        "אירוע חדירת מחבלים הסתיים") return 0 ;;
        "אירוע חומרים מסוכנים - הסכנה באזורכם חלפה") return 0 ;;
        "אירוע כלי טיס עוין הסתיים") return 0 ;;
        "בעקבות רעידת האדמה - הנחיות לחזרה למבנים") return 0 ;;
        "האירוע הסתיים") return 0 ;;
        "הוסר החשש לחדירת מחבלים") return 0 ;;
        "הסרת אזהרת צונמי") return 0 ;;
        "הסתיים אירוע חדירת מחבלים - ניתן לצאת מהבתים") return 0 ;;
        "הצופרים חזרו לפעול") return 0 ;;
        "התרעה על צונמי  - ניתן לחזור לשגרה") return 0 ;;
        "התרעה על רעידת אדמה - ניתן לחזור לשגרה") return 0 ;;
        "התרעת שווא על רעידת אדמה") return 0 ;;
        "חדירת כלי טיס עוין - האירוע הסתיים") return 0 ;;
        "חדירת מחבלים -  החשש הוסר") return 0 ;;
        "חומרים מסוכנים - האירוע הסתיים") return 0 ;;
        "ירי רקטות וטילים -  האירוע הסתיים") return 0 ;;
        "מערך הצופרים חזר לפעול") return 0 ;;
        "ניתן לצאת מהמרחב המוגן") return 0 ;;
        "ניתן לצאת מהמרחב המוגן אך יש להישאר בקרבתו") return 0 ;;
        "סיום אירוע במרכז למחקר גרעיני בשורק") return 0 ;;
        "סיום אירוע בקרייה למחקר גרעיני בנגב") return 0 ;;
        "סיום אירוע חומרים מסוכנים") return 0 ;;
        "סיום אירוע סכנת פיצוץ והדף") return 0 ;;
        "סיום שהייה במרחב המוגן") return 0 ;;
        "סיום שהייה בסמוך למרחב המוגן") return 0 ;;
        "סיום שהייה בסמיכות למרחב המוגן") return 0 ;;
        "סכנת פיצוץ והדף חזק - ניתן לצאת מהמרחב המוגן") return 0 ;;
        "רעידת אדמה - הנחיות חזרה למבנים") return 0 ;;
        "שלילת סכנת חומרים מסוכנים") return 0 ;;
        "הוסרה ההתרעה") return 0 ;;
        "הוסרו ההתרעות") return 0 ;;
        "הסתיים האירוע") return 0 ;;
        "הסתיימה ההתקפה") return 0 ;;
        "הסתיימו ההתרעות") return 0 ;;
        "בוטל האירוע") return 0 ;;
        "בוטלה ההתרעה") return 0 ;;
        "בוטלו ההתרעות") return 0 ;;
        "נשלל החשש לחדירת מחבלים") return 0 ;;
        "נשללה החדירה") return 0 ;;
        "נשללו ההתרעות") return 0 ;;
        "אין חשש לחדירת מחבלים") return 0 ;;
        *) return 1 ;;
    esac
}

# Live cat is the matrix ID, not the category ID used by the history API.
# 14 is our legacy pre-alert state. Never persist a live 13 verbatim in cat:
# older clients would render it as a green all-clear instead of a red warning.
handle_alert() {
    local id="$1" cat="$2" title="$3" cities="$4" seen="$5" cities_en sound=""
    case "$cat" in
        10|14)
            if is_resolution_title "$title"; then
                log "RESOLUTION cat=$cat id=$id"
                return
            fi
            sound=pre_alert
            if [[ "$title" =~ (היכנסו|הכנסו|להיכנס|להכנס|אין\ לצאת|הישארו|השארו) ]]; then
                cat=10
            else
                cat=14
            fi
            ;;
        13) cat=infiltration; sound=missile ;;
        1|2|6) sound=missile ;;
        3|4|5|7|8|101|102|103|104|105|106|107|110|113) ;;
        *) is_resolution_title "$title" && return ;;
    esac
    log "ALERT cat=$2 title=$title id=$id cities=$cities"
    cities_en=$(translate_cities "$cities")
    write_state "$(build_state "$id" "$cat" "$title" "$cities" "$cities_en" "$seen" 0)"
    if [[ -n "$sound" ]] && cities_match_filter "$cities" "$cities_en"; then
        case "$sound" in
            pre_alert) play_sound pre_alert "$SOUND_DIR/early.m4a" "$id" ;;
            missile) play_sound missile "$SOUND_DIR/go.m4a" "$id" ;;
        esac
    fi
}

# Build state JSON safely using jq (handles quotes/escapes in API data)
build_state() {
    local id="$1" cat="$2" title="$3" cities="$4" cities_en="$5" last_seen="$6" cleared="$7"
    # Determine first_seen: keep existing if same alert, otherwise use last_seen
    local first_seen="$last_seen"
    if [[ -f "$STATE_FILE" ]]; then
        local prev_id prev_first
        prev_id=$(jq -r '.alert_id // ""' "$STATE_FILE" 2>/dev/null)
        prev_first=$(jq -r '.first_seen_unix // 0' "$STATE_FILE" 2>/dev/null)
        if [[ "$prev_id" == "$id" ]] && [[ "$prev_first" != "0" ]] && [[ "$prev_first" != "null" ]]; then
            first_seen="$prev_first"
            # Preserve accumulated cities from prior merges (re-poll of same ID must not lose them)
            local _prev_du _now_main
            _prev_du=$(jq -r '.display_until_unix // 0' "$STATE_FILE" 2>/dev/null)
            _now_main=$(date +%s)
            if [[ "$_prev_du" != "0" ]] && (( _prev_du >= _now_main )); then
                cities=$(jq -s '.[0] + .[1] | unique' <(echo "$cities") <(jq '.cities // []' "$STATE_FILE") 2>/dev/null)
                cities_en=$(jq -s '.[0] + .[1] | unique' <(echo "$cities_en") <(jq '.cities_en // []' "$STATE_FILE") 2>/dev/null)
            fi
        fi
    fi
    # Display until: max(last_seen + 60, first_seen + 180) for active alerts
    local display_until=0
    if [[ "$cleared" == "0" ]] && [[ -n "$cat" ]] && [[ "$cat" != "" ]]; then
        local opt1=$(( last_seen + 60 ))
        local opt2=$(( first_seen + 180 ))
        display_until=$(( opt1 > opt2 ? opt1 : opt2 ))
    fi
    # Merge cities with existing main alert if same category and TTL still active
    # Different alert waves for different areas should accumulate, not replace
    if [[ -f "$STATE_FILE" ]] && [[ "$cleared" == "0" ]] && [[ -n "$cat" ]]; then
        local prev_cat prev_du
        prev_cat=$(jq -r '.cat // ""' "$STATE_FILE" 2>/dev/null)
        prev_du=$(jq -r '.display_until_unix // 0' "$STATE_FILE" 2>/dev/null)
        local now_merge
        now_merge=$(date +%s)
        if [[ "$prev_cat" == "$cat" ]] && [[ "$prev_id" != "$id" ]] && [[ "$prev_du" != "0" ]] && (( prev_du > now_merge )); then
            cities=$(jq -s '.[0] + .[1] | unique' <(echo "$cities") <(jq '.cities // []' "$STATE_FILE") 2>/dev/null)
            cities_en=$(jq -s '.[0] + .[1] | unique' <(echo "$cities_en") <(jq '.cities_en // []' "$STATE_FILE") 2>/dev/null)
            # Keep earlier first_seen for longer display window
            if [[ "$prev_first" != "0" ]] && [[ "$prev_first" != "null" ]] && (( prev_first < first_seen )); then
                first_seen="$prev_first"
            fi
            # Recalculate display_until with merged first_seen
            opt2=$(( first_seen + 180 ))
            display_until=$(( opt1 > opt2 ? opt1 : opt2 ))
            # Keep later display_until
            if (( prev_du > display_until )); then
                display_until="$prev_du"
            fi
            log "ALERT MERGE: combined ${id} with existing ${prev_id} (cat=${cat})"
        fi
    fi
    # Handle pre_alert coexistence:
    # - Urgent alert overwriting pre-alert → save pre-alert in pre_alert field
    # - Pre-alert arriving while missile is active → store in pre_alert, keep missile as main
    local pre_alert="null"
    if [[ -f "$STATE_FILE" ]]; then
        local prev_cat
        prev_cat=$(jq -r '.cat // ""' "$STATE_FILE" 2>/dev/null)
        if [[ "$cat" == "14" ]] && [[ "$prev_cat" =~ ^(1|2|6|10|13|infiltration)$ ]]; then
            # Pre-alert arriving while an urgent alert is main → don't overwrite, store as pre_alert
            # Preserve first_seen if same pre-alert ID already stored
            local pre_first_seen="$first_seen"
            local existing_pre_id
            existing_pre_id=$(jq -r '.pre_alert.alert_id // ""' "$STATE_FILE" 2>/dev/null)
            if [[ "$existing_pre_id" == "$id" ]]; then
                local existing_pre_first existing_pre_du_early
                existing_pre_first=$(jq -r '.pre_alert.first_seen_unix // 0' "$STATE_FILE" 2>/dev/null)
                existing_pre_du_early=$(jq -r '.pre_alert.display_until_unix // 0' "$STATE_FILE" 2>/dev/null)
                if [[ "$existing_pre_first" != "0" ]] && [[ "$existing_pre_first" != "null" ]]; then
                    pre_first_seen="$existing_pre_first"
                fi
                # Preserve accumulated cities from prior merges (re-poll of same ID must not lose them)
                local _now_early
                _now_early=$(date +%s)
                if [[ "$existing_pre_du_early" != "0" ]] && (( existing_pre_du_early >= _now_early )); then
                    cities=$(jq -s '.[0] + .[1] | unique' <(echo "$cities") <(jq -c '.pre_alert.cities // []' "$STATE_FILE") 2>/dev/null)
                    cities_en=$(jq -s '.[0] + .[1] | unique' <(echo "$cities_en") <(jq -c '.pre_alert.cities_en // []' "$STATE_FILE") 2>/dev/null)
                fi
            fi
            local pre_display_until
            local p_opt1=$(( last_seen + 60 ))
            local p_opt2=$(( pre_first_seen + 180 ))
            pre_display_until=$(( p_opt1 > p_opt2 ? p_opt1 : p_opt2 ))
            # Merge with existing pre_alert if its TTL is still active (different areas accumulate)
            local merged_cities="$cities"
            local merged_cities_en="$cities_en"
            local existing_pre_du
            existing_pre_du=$(jq -r '.pre_alert.display_until_unix // 0' "$STATE_FILE" 2>/dev/null)
            local now_merge
            now_merge=$(date +%s)
            if [[ "$existing_pre_du" != "0" ]] && (( existing_pre_du > now_merge )) && [[ "$existing_pre_id" != "$id" ]]; then
                # Existing pre_alert still active and different ID — merge cities (union)
                merged_cities=$(jq -s '.[0] + .[1] | unique' <(echo "$cities") <(jq '.pre_alert.cities // []' "$STATE_FILE") 2>/dev/null)
                merged_cities_en=$(jq -s '.[0] + .[1] | unique' <(echo "$cities_en") <(jq '.pre_alert.cities_en // []' "$STATE_FILE") 2>/dev/null)
                # Keep earlier first_seen for longer display
                local existing_pre_fs
                existing_pre_fs=$(jq -r '.pre_alert.first_seen_unix // 0' "$STATE_FILE" 2>/dev/null)
                if [[ "$existing_pre_fs" != "0" ]] && (( existing_pre_fs < pre_first_seen )); then
                    pre_first_seen="$existing_pre_fs"
                    p_opt2=$(( pre_first_seen + 180 ))
                    pre_display_until=$(( p_opt1 > p_opt2 ? p_opt1 : p_opt2 ))
                fi
                # Keep later display_until
                if (( existing_pre_du > pre_display_until )); then
                    pre_display_until="$existing_pre_du"
                fi
                log "PRE-ALERT MERGE: combined ${id} with existing ${existing_pre_id}"
            fi
            local pre_obj
            pre_obj=$(jq -n --arg id "$id" --arg cat "$cat" --arg title "$title" \
                --argjson cities "$merged_cities" --argjson cities_en "$merged_cities_en" \
                --argjson last_seen "$last_seen" --argjson first_seen "$pre_first_seen" \
                --argjson display_until "$pre_display_until" \
                '{alert_id:$id,cat:$cat,title:$title,cities:$cities,cities_en:$cities_en,last_seen_unix:$last_seen,first_seen_unix:$first_seen,display_until_unix:$display_until}')
            jq --argjson pa "$pre_obj" '.pre_alert = $pa' "$STATE_FILE"
            return
        elif [[ "$prev_cat" == "14" ]] && [[ "$cat" == "14" ]] && [[ "$prev_id" != "$id" ]]; then
            # New pre-alert replacing existing pre-alert with different ID → merge cities if TTL active
            local prev_du
            prev_du=$(jq -r '.display_until_unix // 0' "$STATE_FILE" 2>/dev/null)
            local now_merge
            now_merge=$(date +%s)
            if [[ "$prev_du" != "0" ]] && (( prev_du > now_merge )); then
                cities=$(jq -s '.[0] + .[1] | unique' <(echo "$cities") <(jq '.cities // []' "$STATE_FILE") 2>/dev/null)
                cities_en=$(jq -s '.[0] + .[1] | unique' <(echo "$cities_en") <(jq '.cities_en // []' "$STATE_FILE") 2>/dev/null)
                # Keep earlier first_seen
                if [[ "$prev_first" != "0" ]] && (( prev_first < first_seen )); then
                    first_seen="$prev_first"
                fi
                # Keep later display_until
                if (( prev_du > display_until )); then
                    display_until="$prev_du"
                fi
                log "PRE-ALERT MERGE (main): combined ${id} with existing ${prev_id}"
            fi
        elif [[ "$prev_cat" == "14" ]] && [[ "$cat" =~ ^(1|2|6|10|13|infiltration)$ ]]; then
            # Urgent alert overwriting pre-alert → preserve pre-alert
            pre_alert=$(jq -c '{alert_id,cat,title,cities,cities_en,last_seen_unix,first_seen_unix,display_until_unix}' "$STATE_FILE" 2>/dev/null)
        else
            # Carry forward pre_alert if its own TTL is still active, regardless of main cat
            local existing_pre
            existing_pre=$(jq -c '.pre_alert // null' "$STATE_FILE" 2>/dev/null)
            if [[ -n "$existing_pre" ]] && [[ "$existing_pre" != "null" ]]; then
                local existing_pre_du now_cf
                existing_pre_du=$(echo "$existing_pre" | jq -r '.display_until_unix // 0' 2>/dev/null)
                now_cf=$(date +%s)
                if [[ "$existing_pre_du" != "0" ]] && (( existing_pre_du >= now_cf )); then
                    pre_alert="$existing_pre"
                fi
            fi
        fi
    fi
    # Keep simultaneous threats independent. A 13 cannot replace a missile
    # warning for a different area (or vice versa). Never nest previous snapshots.
    local concurrent='[]'
    if [[ -f "$STATE_FILE" ]]; then
        concurrent=$(jq -c --arg cat "$cat" --argjson seen "$last_seen" '
            def infiltration: . == "13" or . == "infiltration";
            [(.concurrent[]?, del(.concurrent, .pre_alert))
             | select(.display_until_unix >= $seen and .cat != "14" and .cat != $cat)
             | select((.cat | infiltration) != ($cat | infiltration))]' "$STATE_FILE" 2>/dev/null) || concurrent='[]'
    fi
    jq -n --arg id "$id" --arg cat "$cat" --arg title "$title" \
        --argjson cities "$cities" --argjson cities_en "$cities_en" \
        --argjson last_seen "$last_seen" --argjson cleared "$cleared" \
        --argjson first_seen "$first_seen" --argjson display_until "$display_until" \
        --argjson concurrent "$concurrent" --argjson pre_alert "$pre_alert" \
        '{alert_id:$id,cat:$cat,title:$title,cities:$cities,cities_en:$cities_en,last_seen_unix:$last_seen,cleared_unix:$cleared,first_seen_unix:$first_seen,display_until_unix:$display_until,pre_alert:$pre_alert}
        | if $cat == "infiltration" then .live_cat = "13" else . end
        | if ($concurrent | length) > 0 then .concurrent = $concurrent else . end'
}

# Play alert sound with per-class cooldown (non-blocking)
# Args: $1=sound_class ("missile" or "pre_alert"), $2=sound_file, $3=alert_id
play_sound() {
    local sound_class="$1"
    local sound_file="$2"
    local current_alert_id="$3"
    if [[ "$RED_ALERT_SOUND" == "off" ]]; then return; fi
    # Per-class cooldown: missiles 60s, pre-alerts 120s
    local cooldown
    case "$sound_class" in
        missile)   cooldown="${RED_ALERT_SOUND_COOLDOWN_MISSILE:-60}" ;;
        pre_alert) cooldown="${RED_ALERT_SOUND_COOLDOWN_PRE:-120}" ;;
        *)         cooldown="${RED_ALERT_SOUND_COOLDOWN:-60}" ;;
    esac
    local cooldown_file="${STATE_DIR}/red_alert_last_sound_${sound_class}"
    if [[ -f "$cooldown_file" ]]; then
        local last_time
        last_time=$(cat "$cooldown_file" 2>/dev/null)
        local now_secs
        now_secs=$(date +%s)
        if [[ -n "$last_time" ]] && (( now_secs - last_time < cooldown )); then return; fi
    fi
    if [[ ! -f "$sound_file" ]]; then
        log "Sound file not found: $sound_file"
        return
    fi
    date +%s > "$cooldown_file"
    # macOS: afplay, Linux: paplay or aplay
    if command -v afplay &>/dev/null; then
        afplay "$sound_file" &
    elif command -v paplay &>/dev/null; then
        paplay "$sound_file" &
    elif command -v aplay &>/dev/null; then
        aplay "$sound_file" &
    fi
    log "Sound played: $(basename "$sound_file") [$sound_class] for alert $current_alert_id"
}

# Translate Hebrew city names to English using districts file
# Input: JSON array of Hebrew city names, Output: JSON array of English names
translate_cities() {
    local cities_json="$1"
    if [[ ! -f "$DISTRICTS_FILE" ]]; then
        echo "$cities_json"
        return
    fi
    # For each Hebrew city, find the matching English label
    jq -c --slurpfile districts "$DISTRICTS_FILE" '
        [.[] | . as $city |
            ($districts[0] | map(select(.label_he == $city)) | .[0].label // null) as $exact |
            if $exact then $exact
            else
                ($districts[0] | map(select(.label_he != null and ($city | tostring | contains(.label_he)))) | .[0].label // null) as $partial |
                if $partial then $partial
                else $city
                end
            end
        ]
    ' <<< "$cities_json" 2>/dev/null || echo "$cities_json"
}

# Check if any alert cities match the user's filter (for sound decisions)
# SYNC: keep city mapping in sync with claude-pulse:filter_alert_cities()
# Returns 0 (true) if match found or mode=all, 1 (false) otherwise
cities_match_filter() {
    local cities_he="$1"
    local cities_en="$2"
    # Mode=all or no filter → always match
    if [[ "$RED_ALERT_MODE" == "all" ]] || [[ -z "$RED_ALERT_CITIES" ]]; then
        return 0
    fi
    IFS=',' read -ra filters <<< "$RED_ALERT_CITIES"
    for filter in "${filters[@]}"; do
        filter=$(echo "$filter" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | tr '[:upper:]' '[:lower:]')
        [[ -z "$filter" ]] && continue
        # Map English filter to Hebrew (same map as statusline)
        hebrew=""
        case "$filter" in
            "tel aviv") hebrew="תל אביב" ;;
            "ramat gan") hebrew="רמת גן" ;;
            "jerusalem") hebrew="ירושלים" ;;
            "haifa") hebrew="חיפה" ;;
            "beer sheva"|"beersheba"|"beersheva") hebrew="באר שבע" ;;
            "ashdod") hebrew="אשדוד" ;;
            "ashkelon") hebrew="אשקלון" ;;
            "netanya") hebrew="נתניה" ;;
            "herzliya") hebrew="הרצליה" ;;
            "petah tikva") hebrew="פתח תקווה" ;;
            "rishon lezion") hebrew="ראשון לציון" ;;
            "holon") hebrew="חולון" ;;
            "bat yam") hebrew="בת ים" ;;
            "bnei brak") hebrew="בני ברק" ;;
            "rehovot") hebrew="רחובות" ;;
            "kfar saba") hebrew="כפר סבא" ;;
            "ra'anana"|"raanana") hebrew="רעננה" ;;
            "modiin") hebrew="מודיעין" ;;
            "eilat") hebrew="אילת" ;;
            "nazareth") hebrew="נצרת" ;;
            "acre"|"akko") hebrew="עכו" ;;
            "tiberias") hebrew="טבריה" ;;
            "sderot") hebrew="שדרות" ;;
            "kiryat shmona") hebrew="קריית שמונה" ;;
            "nahariya") hebrew="נהריה" ;;
            "lod") hebrew="לוד" ;;
            "ramla") hebrew="רמלה" ;;
            "givatayim") hebrew="גבעתיים" ;;
            "hod hasharon") hebrew="הוד השרון" ;;
        esac
        # Check against English city names
        while IFS= read -r city; do
            [[ -z "$city" ]] && continue
            city_lower=$(echo "$city" | tr '[:upper:]' '[:lower:]')
            if [[ "$city_lower" == *"$filter"* ]]; then
                return 0
            fi
        done <<< "$(echo "$cities_en" | jq -r '.[]?' 2>/dev/null)"
        # Check against Hebrew city names (mapped or direct)
        while IFS= read -r city; do
            [[ -z "$city" ]] && continue
            if [[ -n "$hebrew" ]] && [[ "$city" == *"$hebrew"* ]]; then
                return 0
            fi
            if [[ "$city" == *"$filter"* ]]; then
                return 0
            fi
        done <<< "$(echo "$cities_he" | jq -r '.[]?' 2>/dev/null)"
    done
    return 1
}

# Keep the feed clock separate from the last alert and the statusline heartbeat.
# A previous process's success must never make a newly started daemon look ready.
write_feed_status() {
    local tmp
    tmp=$(mktemp "${FEED_FILE}.XXXXXX") || return 1
    if ! { printf '%s %s %s\n' "$$" "$1" "$2" > "$tmp" &&
           [[ ! -d "$FEED_FILE" ]] && mv -f "$tmp" "$FEED_FILE"; }; then
        rm -f "$tmp"
        return 1
    fi
}

# curl resolves relative Location values for redirect_url. Check the destination
# BEFORE the next request. -q disables ~/.curlrc (including implicit -L).
read_feed() {
    local url="$API_URL" result meta body remaining hop deadline=$((SECONDS + 5))
    for ((hop = 0; hop <= 3; hop++)); do
        remaining=$((deadline - SECONDS))
        (( remaining > 0 )) || return 1
        result=$(set -o pipefail
            curl -q -s --globoff --proto '=https' --max-time "$remaining" \
                -H "Referer: https://www.oref.org.il/" \
                -H "User-Agent: Mozilla/5.0" -H "Cache-Control: no-cache" \
                -w $'\n%{http_code} %{redirect_url}' "$url" |
                LC_ALL=C tr -d '\000') || return 1
        meta=${result##*$'\n'}
        case "${meta%% *}" in
            301|302|303|307|308)
                url=${meta#* }
                [[ "$url" == https://www.oref.org.il/* ]] || return 1
                ;;
            200)
                body=${result%$'\n'*}
                body=${body#$'\xef\xbb\xbf'}
                # Quiet 200s can be entirely empty, including after BOM removal.
                # Bash 3.2 copies the whole string for each global substitution.
                # Check for one non-whitespace byte instead, even on large alerts.
                if [[ "$body" != *[!$' \t\r\n']* ]]; then
                    return 0
                fi
                # Reject error pages, partial JSON and unrelated response shapes.
                printf '%s' "$body" | jq -cse '
                    select(length == 1) | .[0] |
                    if . == [] or . == {} then {}
                    elif type == "object" and (.cat | tostring | test("^[0-9]+$"))
                         and (.data == null or (.data | type == "array" and all(.[]; . == null or type == "string")))
                    then . else error("invalid alert") end' 2>/dev/null
                return $?
                ;;
            *) return 1 ;;
        esac
    done
    return 1
}

# Atomic singleton lock (mkdir is atomic — only one process wins)
# PID stored inside lock dir so ownership is coupled with the lock
LOCK_DIR="${STATE_DIR}/daemon.lock"
LOCK_PID="${LOCK_DIR}/pid"
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    # Lock exists — check if holder is still alive via pid inside lock
    if [[ -f "$LOCK_PID" ]]; then
        existing_pid=$(cat "$LOCK_PID" 2>/dev/null)
        if [[ -n "$existing_pid" ]] && kill -0 "$existing_pid" 2>/dev/null; then
            [[ -n "$RED_ALERT_DEBUG" ]] && log "DEBUG: Lock held by live PID $existing_pid, exiting"
            exit 0
        fi
    fi
    # Stale lock (dead process or no pid yet) — wait briefly then check again
    [[ -n "$RED_ALERT_DEBUG" ]] && log "DEBUG: Lock exists but no live PID, waiting 1s..."
    sleep 1
    if [[ -f "$LOCK_PID" ]]; then
        existing_pid=$(cat "$LOCK_PID" 2>/dev/null)
        if [[ -n "$existing_pid" ]] && kill -0 "$existing_pid" 2>/dev/null; then
            [[ -n "$RED_ALERT_DEBUG" ]] && log "DEBUG: PID $existing_pid appeared after wait, exiting"
            exit 0
        fi
    fi
    # Truly stale — reclaim
    [[ -n "$RED_ALERT_DEBUG" ]] && log "DEBUG: Reclaiming stale lock (PID was: $(cat "$LOCK_PID" 2>/dev/null || echo 'none'))"
    rm -rf "$LOCK_DIR"
    if ! mkdir "$LOCK_DIR" 2>/dev/null; then
        [[ -n "$RED_ALERT_DEBUG" ]] && log "DEBUG: Failed to reclaim lock, another process won, exiting"
        exit 0
    fi
fi

# We hold the lock — write PID immediately (inside lock dir + state dir)
echo $$ > "$LOCK_PID"
feed_mode=checking
[[ "$RED_ALERT_MODE" == mock ]] && feed_mode=mock
write_feed_status "$(date +%s)" "$feed_mode" 2>/dev/null || log "Cannot initialize feed status"
echo $$ > "$PID_FILE"
[[ -n "$DAEMON_VERSION" ]] && echo "$DAEMON_VERSION" > "$VERSION_FILE"
log "Daemon started (PID $$, v${DAEMON_VERSION:-unknown}, mode=${RED_ALERT_MODE:-normal})"

mock_index=0

HEARTBEAT_FILE="${STATE_DIR}/heartbeat"
HEARTBEAT_TIMEOUT="${RED_ALERT_HEARTBEAT_TIMEOUT:-300}"
DAEMON_START_TIME=$(date +%s)
PGREP_MISS_COUNT=0
PGREP_MISS_THRESHOLD=3

# Log transitions only. Keep polling at the normal cadence through outages.
feed_failed=false
status_write_failed=false

# Touch heartbeat on startup to prevent immediate exit from stale file
touch "$HEARTBEAT_FILE" 2>/dev/null

while true; do
    now=$(date +%s)
    daemon_uptime=$(( now - DAEMON_START_TIME ))

    # Check if Claude Code is still running
    _claude_alive=false
    if (( daemon_uptime > 30 )) && command -v pgrep >/dev/null 2>&1; then
        if pgrep -x "claude" >/dev/null 2>&1; then
            PGREP_MISS_COUNT=0
            _claude_alive=true
        else
            PGREP_MISS_COUNT=$(( PGREP_MISS_COUNT + 1 ))
            if (( PGREP_MISS_COUNT >= PGREP_MISS_THRESHOLD )); then
                log "No Claude Code process for ${PGREP_MISS_COUNT} checks, exiting"
                exit 0
            fi
        fi
    fi

    # Heartbeat fallback — only check if pgrep didn't confirm claude is alive
    if [[ "$_claude_alive" == "false" ]] && (( daemon_uptime > HEARTBEAT_TIMEOUT )); then
        if [[ -f "$HEARTBEAT_FILE" ]]; then
            heartbeat_age=$(( now - $(stat -f%m "$HEARTBEAT_FILE" 2>/dev/null || stat -c%Y "$HEARTBEAT_FILE" 2>/dev/null || echo "$now") ))
            if (( heartbeat_age > HEARTBEAT_TIMEOUT )); then
                log "No statusline heartbeat for ${heartbeat_age}s, exiting"
                exit 0
            fi
        fi
    fi

    if [[ "$RED_ALERT_MODE" == "mock" ]]; then
        # Mock mode: cycle through scenarios, no network calls
        # Exit after one full cycle in mock mode
        if (( mock_index >= ${#MOCK_SCENARIOS[@]} )); then
            log "Mock cycle complete, exiting"
            exit 0
        fi
        mock_data="${MOCK_SCENARIOS[$mock_index]}"
        mock_index=$(( mock_index + 1 ))

        if [[ "$mock_data" == "{}" ]] || [[ -z "$mock_data" ]]; then
            # Quiet period — write empty state
            write_state "$(build_state "" "" "" "[]" "[]" 0 "$now")"
        else
            alert_id="mock_$(date +%s%N)"
            cat_val=$(echo "$mock_data" | jq -r '.cat // ""')
            title=$(echo "$mock_data" | jq -r '.title // ""')
            cities=$(echo "$mock_data" | jq -c '.data // []')
            handle_alert "$alert_id" "$cat_val" "$title" "$cities" "$now"
        fi

        sleep "${RED_ALERT_MOCK_INTERVAL:-10}"
        continue
    fi

    if ! response=$(read_feed); then
        if [[ "$feed_failed" == false ]]; then
            log "Alert feed read failed, retrying"
            feed_failed=true
        fi
        sleep "$POLL_INTERVAL"
        continue
    fi

    # Sample after curl returns, including when a request spans system sleep.
    now=$(date +%s)
    if [[ "$feed_failed" == true ]]; then
        log "Alert feed recovered"
        feed_failed=false
    fi
    if write_feed_status "$now" ok 2>/dev/null; then
        status_write_failed=false
    elif [[ "$status_write_failed" == false ]]; then
        log "Cannot update feed status"
        status_write_failed=true
    fi
    if [[ -z "$response" || "$response" == "{}" ]]; then
        sleep "$POLL_INTERVAL"
        continue
    fi
    cat_val=$(printf '%s' "$response" | jq -r '.cat')

    # Extract alert fields
    alert_id=$(printf '%s' "$response" | jq -r '.id // ""' 2>/dev/null)
    title=$(printf '%s' "$response" | jq -r '.title // ""' 2>/dev/null)
    cities=$(printf '%s' "$response" | jq -c '[.data[]? | select(. != null and . != "") | gsub("^\\s+|\\s+$"; "")]' 2>/dev/null)
    [[ -z "$cities" ]] && cities="[]"

    handle_alert "$alert_id" "$cat_val" "$title" "$cities" "$now"

    sleep "$POLL_INTERVAL"
done
