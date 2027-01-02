#!/bin/bash
# red-alert-daemon.sh v3.8.1: Background daemon for Pikud HaOref alert monitoring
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
# Source: https://www.oref.org.il/alerts/alertsTranslation.json, matrixCatId 10.
# Only the 34 update titles absent from flash (tests/cat10-titles.json).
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
        *) return 1 ;;
    esac
}

# Does a general message order people to go inside now? The only place that
# decides this. The status line colours more than that red: also "stay", and any
# title it is not sure about. The order must be the last part of the title, after
# the threat, and start with the verb: "stay", "do not" or "if" before it is no
# order to enter now.
is_enter_title() {
    local LC_ALL=C title="$1" mark word
    # An official drill title starts with the word "drill".
    [[ "$title" != "תרגיל"* ]] || return 1
    # One spelling: hyphens and dashes, spaces, invisible direction marks.
    for mark in $'\xd6\xbe' $'\xe2\x80'{$'\x90',$'\x91',$'\x92',$'\x93',$'\x94',$'\x95'}; do
        title=${title//"$mark"/-}
    done
    title=${title//$'\xc2\xa0'/ }
    for mark in $'\xe2\x80\x8e' $'\xe2\x80\x8f'; do title=${title//"$mark"/}; done
    title=${title##*-}
    title=${title##*: }
    read -ra word <<< "$title"
    title="${word[*]}"
    case "${word[1]}" in "מיד"|"מייד") title="${word[0]} ${word[*]:2}" ;; esac
    case "$title" in
        "היכנסו למרחב המוגן"|"היכנסו למרחב מוגן"|"היכנסו למבנה"|"הסתגרו במבנה") return 0 ;;
        "היכנסו למרחב המוגן"[\ .,\!]*|"היכנסו למרחב מוגן"[\ .,\!]*|\
        "היכנסו למבנה"[\ .,\!]*|"הסתגרו במבנה"[\ .,\!]*) return 0 ;;
    esac
    return 1
}

# Live cat is the matrix ID, not the category ID used by the history API.
# 14 is our legacy pre-alert state. Never persist a live 13 verbatim in cat:
# older clients would render it as a green all-clear instead of a red warning.
handle_alert() {
    local id="$1" cat="$2" title="$3" cities="$4" seen="$5" cities_en sound="" unknown=false
    case "$cat" in
        10|14)
            if is_resolution_title "$title"; then
                log "RESOLUTION cat=$cat title=$title id=$id"
                return
            fi
            sound=pre_alert
            if is_enter_title "$title"; then sound=enter; fi
            # Reserve pre-alert wording for announcements of alerts to come.
            # Other flashes carry their own instructions, even in compact mode.
            case "$title" in
                "בדקות הקרובות צפויות להתקבל התרעות באזורים הבאים:"|\
                "בדקות הקרובות צפויות להתקבל התרעות באזורך"|\
                "התרעה מוקדמת") cat=14 ;;
                *) cat=10 ;;
            esac
            ;;
        13) cat=infiltration; sound=infiltration ;;
        1) sound=missile ;;
        2) sound=category2 ;;
        6) sound=uav ;;
        3|4|5|7|8|101|102|103|104|105|106|107|110|113) ;;
        *)
            if is_resolution_title "$title"; then
                log "RESOLUTION Unknown category: $cat title=$title id=$id"
                return
            fi
            log "Unknown category: $cat title=$title id=$id"
            unknown=true
            ;;
    esac
    if [[ "$unknown" == false ]]; then
        log "ALERT cat=$2 title=$title id=$id cities=$cities"
    fi
    cities_en=$(translate_cities "$cities")
    write_state "$(build_state "$id" "$cat" "$title" "$cities" "$cities_en" "$seen" 0)"
    if [[ -n "$sound" ]] && cities_match_filter "$cities" "$cities_en"; then
        case "$sound" in
            pre_alert) play_sound pre_alert "$SOUND_DIR/early.m4a" "$id" ;;
            missile|category2|uav|infiltration|enter) play_sound "$sound" "$SOUND_DIR/go.m4a" "$id" ;;
        esac
    fi
}

# Build state JSON safely using jq (handles quotes/escapes in API data)
build_state() {
    local id="$1" cat="$2" title="$3" cities="$4" cities_en="$5" last_seen="$6" cleared="$7"
    # Flatten the previous snapshot before merging. A wave may match the
    # primary alert, an earlier concurrent alert, or a nested pre-alert.
    local previous=""
    if [[ -s "$STATE_FILE" ]]; then
        previous=$(jq -c 'select(type == "object")' "$STATE_FILE" 2>/dev/null) || previous=""
    fi
    [[ -n "$previous" ]] || previous='{}'
    jq --arg id "$id" --arg cat "$cat" --arg title "$title" \
        --argjson cities "$cities" --argjson cities_en "$cities_en" \
        --argjson seen "$last_seen" --argjson cleared "$cleared" '
        def active:
            (del(.concurrent, .pre_alert), .pre_alert, .concurrent[]?)
            | select(.cat and .cat != "" and .display_until_unix >= $seen)
            | if .cat == "13" then .cat = "infiltration" | .live_cat = "13" else . end;
        # A warning without a city list must stay visible outside a later
        # local wave. A shared or missing alert ID never joins two categories.
        def same_wave:
            .cat == $cat and (($cat != "10" and $cat != "unknown") or .title == $title)
            and ((.cities | length == 0) == ($cities | length == 0));
        # Merge each city with its own translation. Two lists sorted apart would
        # pair a name with another city, and the filter would show the wrong one.
        def pairs($he; $en): [range($he | length) | {he:$he[.], en:($en[.] // $he[.])}];
        def updated($prior):
            (pairs($cities; $cities_en) + pairs($prior.cities // []; $prior.cities_en // [])
             | if $prior then unique_by(.he) else . end) as $merged |
            ([$seen, ($prior.first_seen_unix | select(. > 0))] | min) as $first |
            {alert_id:$id, cat:$cat, title:$title, last_seen_unix:$seen,
             cleared_unix:$cleared, first_seen_unix:$first,
             cities:($merged | map(.he)), cities_en:($merged | map(.en)),
             display_until_unix:([($seen + 60), ($first + 180), ($prior.display_until_unix // 0)] | max)}
            | if $cat == "infiltration" then .live_cat = "13" else . end;
        if $cleared != 0 or $cat == "" then
            updated(null) | .display_until_unix = 0 | .pre_alert = null
        else
            [active] as $old |
            updated($old | map(select(same_wave)) | first) as $new |
            ([$new] + ($old | map(select(same_wave | not)))) as $all |
            # Keep the newest main warning first for older statuslines.
            ($all | map(select(.cat != "14"))) as $warnings |
            ($all | map(select(.cat == "14"))) as $early |
            if ($warnings | length) > 0 then
                $warnings[0] + {pre_alert:$early[0], concurrent:($warnings[1:] + $early[1:])}
            else
                $early[0] + {pre_alert:null, concurrent:$early[1:]}
            end
            | if .concurrent == [] then del(.concurrent) else . end
        end' <<< "$previous"
}

# Play alert sound with per-class cooldown (non-blocking)
# Args: $1=sound_class (one per threat type), $2=sound_file, $3=alert_id
play_sound() {
    local sound_class="$1"
    local sound_file="$2"
    local current_alert_id="$3"
    if [[ "$RED_ALERT_SOUND" == "off" ]]; then return; fi
    # Each urgent type has its own 60s cooldown. Pre-alerts keep 120s.
    local cooldown
    case "$sound_class" in
        missile|category2|uav|infiltration|enter) cooldown="${RED_ALERT_SOUND_COOLDOWN_MISSILE:-60}" ;;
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
    # Each city is looked up on its own. One without a label keeps its Hebrew
    # name, so the list stays complete and in the order of the Hebrew one.
    # A zone that is not listed ("City - Zone") takes the label of its city,
    # but only when exactly one listed name fits before a " - ".
    jq -c --slurpfile districts "$DISTRICTS_FILE" '
        (reduce ($districts[0][] | objects) as $d ({};
            if ($d.label_he | type) == "string" and ($d.label | type) == "string"
                and $d.label != "" and (has($d.label_he) | not)
            then .[$d.label_he] = $d.label else . end)) as $label |
        map(. as $city | if type != "string" then . else
            $label[$city] // (
                ($city | split(" - ")) as $part |
                [range(1; $part | length) | $label[$part[:.] | join(" - ")] // empty] |
                if length == 1 then .[0] else $city end)
        end)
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
    local filters filter hebrew terms=""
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
        terms+="${filter}"$'\n'"${hebrew}"$'\n'
    done
    [[ -n "$terms" ]] || return 1
    # One awk pass: English names in lower case, a control character that no
    # cleaned name contains, then Hebrew names. Terms come from the environment
    # and index() is literal, so no name or filter acts as a pattern or code.
    {
        echo "$cities_en" | jq -r '.[]?' 2>/dev/null | tr '[:upper:]' '[:lower:]'
        printf '\036\n'
        echo "$cities_he" | jq -r '.[]?' 2>/dev/null
    } | CITY_TERMS="$terms" LC_ALL=C awk '
        BEGIN { n = split(ENVIRON["CITY_TERMS"], term, "\n") }
        $0 == "\036" { hebrew = 1; next }
        !found && $0 != "" {
            for (t = 1; t < n; t += 2)
                if (index($0, term[t]) ||
                    (hebrew && term[t+1] != "" && index($0, term[t+1]))) { found = 1; break }
        }
        END { exit !found }'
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
                # Accept one alert or a list. Keep readable alerts and cities
                # even when another entry is malformed. Emit one compact row
                # per alert, with no raw control characters in terminal text.
                printf '%s' "$body" | jq -cse '
                    def clean: gsub("[[:cntrl:]]"; " ") | gsub("^\\s+|\\s+$"; "");
                    if length != 1 then error("invalid feed") else .[0] end |
                    if . == [] or . == {} then {}
                    else
                        [if type == "array" then .[] else . end
                         | select(type == "object")
                         | .cat |= (if type == "number" or type == "string" then tostring | clean else "" end)
                         | .title |= (if type == "string" then clean else "" end)
                         | .id |= ((. // "") | tostring | clean)
                         | .data |= [if type == "array" then .[] else . end
                                     | strings | clean | select(length > 0)]
                         | select(.cat != "" or .title != "" or .data != [])
                         # Without a number it is a warning of an unknown type, but
                         # only if it names a city. An error page has a title too.
                         | if .cat == "" and .data != [] then .cat = "unknown" else . end]
                        | if all(.[]; .cat == "") then error("no readable alert") else .[] end
                    end' 2>/dev/null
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
skipped_entries=$'\n'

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
    while IFS= read -r row; do
        IFS=$'\x1f' read -r alert_id cat_val title cities < <(
            printf '%s' "$row" | jq -r '[.id, .cat, .title, (.data | tojson)] | join("\u001f")'
        )
        if [[ -z "$cat_val" ]]; then
            # The feed repeats an entry at every poll. Log it once.
            if [[ "$skipped_entries" != *$'\n'"$alert_id $title"$'\n'* ]]; then
                log "Skipped entry without category or city: title=$title id=$alert_id"
                (( ${#skipped_entries} < 10000 )) || skipped_entries=$'\n'
                skipped_entries+="$alert_id $title"$'\n'
            fi
            continue
        fi
        handle_alert "$alert_id" "$cat_val" "$title" "$cities" "$now"
    done <<< "$response"

    sleep "$POLL_INTERVAL"
done
