# claude-pulse.ps1 v3.8.0: Real-time token usage for Claude Code status line (Windows)
# Uses billing API (transcript) for accurate FULL context usage
# Falls back to native context_window when transcript unavailable
# Displays current model name and AI-generated conversation names
# Supports Anthropic, OpenAI, and Gemini APIs for name generation

# Read JSON from stdin
$inputJson = [Console]::In.ReadToEnd()
$data = $inputJson | ConvertFrom-Json

function Get-NestedValue {
    param($Object, [string[]]$Path)
    $current = $Object
    foreach ($part in $Path) {
        if ($null -eq $current) { return $null }
        $prop = $current.PSObject.Properties[$part]
        if ($null -eq $prop) { return $null }
        $current = $prop.Value
    }
    return $current
}

function Convert-ToPulseString {
    param($Value)
    if ($null -eq $Value) { return "" }
    if ($Value -is [array]) {
        if ($Value.Count -eq 0 -or $null -eq $Value[0]) { return "" }
        return [string]$Value[0]
    }
    return [string]$Value
}

# amq-squad layer id used in launch.json extension paths (see record.go).
$script:AmqSquadLayer = "io.github.omriariav.amq-squad"

# Read team_profile/session/handle/pane/agent_pid out of one agent dir's
# launch.json. Tries the extensions-layer path first, then the bare path.
# Returns a hashtable with Profile/Session/Handle/Pane/Pid on success, or $null.
# Pid (empty on older amq) feeds the liveness guard on pane-id matches.
function Read-AmqLaunchRecord {
    param([string]$Dir)
    $f = $null
    $ext = [System.IO.Path]::Combine($Dir, "extensions", $script:AmqSquadLayer, "launch.json")
    $bare = [System.IO.Path]::Combine($Dir, "launch.json")
    if (Test-Path $ext) { $f = $ext } elseif (Test-Path $bare) { $f = $bare } else { return $null }
    try {
        $j = Get-Content $f -Raw | ConvertFrom-Json
    } catch { return $null }
    $rec = @{
        Profile = Convert-ToPulseString (Get-NestedValue $j @('team_profile'))
        Session = Convert-ToPulseString (Get-NestedValue $j @('session'))
        Handle  = Convert-ToPulseString (Get-NestedValue $j @('handle'))
        Pane    = Convert-ToPulseString (Get-NestedValue $j @('tmux', 'pane_id'))
        Pid     = Convert-ToPulseString (Get-NestedValue $j @('agent_pid'))
    }
    # Reject identity-less records (matches bash _amq_read_launch_record), so a
    # stray file never synthesizes a bogus default/<basename> identity.
    if (-not ($rec.Profile -or $rec.Session -or $rec.Handle)) { return $null }
    return $rec
}

# Liveness guard for a tmux-pane-id match (mirrors bash _amq_launch_alive).
# tmux recycles pane ids after panes close, so a launch record whose pane id
# equals $TMUX_PANE may belong to a long-dead agent whose pane id this session
# merely inherited. Return $true only if the recorded process is still alive;
# a missing pid can't be disproven, so keep prior behavior ($true).
function Test-AmqLaunchAlive {
    param([string]$RecPid)
    if (-not $RecPid) { return $true }
    if ($RecPid -notmatch '^[0-9]+$') { return $true }
    # A statusline must never abort, so guard the Int32 cast: a malformed pid
    # string that overflows Int32 (no legitimate amq install produces one) would
    # otherwise throw a terminating error. Treat it as not-alive so the record is
    # skipped — matches bash `kill -0` returning non-zero on an invalid pid.
    try {
        return [bool](Get-Process -Id ([int]$RecPid) -ErrorAction SilentlyContinue)
    } catch {
        return $false
    }
}

# Find which profile config under $SquadDir owns $Want (default team.json ->
# "default"; teams/<name>.json -> "<name>"). Returns @{Profile=...} for a unique
# owner, @{Ambiguous=$true} for >1, or $null for none.
function Resolve-AmqProfileForSession {
    param([string]$SquadDir, [string]$Want)
    if (-not $SquadDir) { return $null }
    $matchesList = @()
    $test = {
        param($File, $Name)
        try {
            $j = Get-Content $File -Raw | ConvertFrom-Json
        } catch { return $false }
        $ws = Convert-ToPulseString (Get-NestedValue $j @('workstream'))
        if ($ws -eq $Want) { return $true }
        $members = Get-NestedValue $j @('members')
        if ($members) {
            foreach ($m in $members) {
                if ((Convert-ToPulseString (Get-NestedValue $m @('session'))) -eq $Want) { return $true }
            }
        }
        return $false
    }
    $teamJson = [System.IO.Path]::Combine($SquadDir, "team.json")
    if ((Test-Path $teamJson) -and (& $test $teamJson "default")) { $matchesList += "default" }
    $teamsDir = [System.IO.Path]::Combine($SquadDir, "teams")
    if (Test-Path $teamsDir) {
        foreach ($pf in (Get-ChildItem -Path $teamsDir -Filter "*.json" -File -ErrorAction SilentlyContinue)) {
            $name = [System.IO.Path]::GetFileNameWithoutExtension($pf.Name)
            if (& $test $pf.FullName $name) { $matchesList += $name }
        }
    }
    if ($matchesList.Count -eq 0) { return $null }
    if ($matchesList.Count -eq 1) { return @{ Profile = $matchesList[0] } }
    return @{ Ambiguous = $true }
}

# Resolve the CURRENT pane's amq-squad identity. Returns a hashtable with
# Profile/Session/Handle (any may be empty) and Ambiguous, mirroring the bash
# _resolve_amq_identity precedence ladder:
#   1. env (AM_ROOT/AM_ME) -> this pane's launch record (authoritative profile)
#   2. launch metadata matched by tmux pane id ($TMUX_PANE)
#   3. env/amq-derived session, profile disambiguated from disk
#   4. discovery fallback (unambiguous only; else Ambiguous marker)
function Resolve-AmqIdentity {
    param([string]$Cwd)
    $res = @{ Profile = ""; Session = ""; Handle = ""; Ambiguous = $false }

    # Locate base root (.agent-mail) and squad config dir, walking up from cwd.
    $baseRoot = if ($env:AM_BASE_ROOT) { $env:AM_BASE_ROOT } else { "" }
    $squadDir = ""
    $d = $Cwd
    while ($d) {
        if (-not $baseRoot) {
            $cand = [System.IO.Path]::Combine($d, ".agent-mail")
            if (Test-Path $cand -PathType Container) { $baseRoot = $cand }
        }
        if (-not $squadDir) {
            $cand2 = [System.IO.Path]::Combine($d, ".amq-squad")
            if (Test-Path $cand2 -PathType Container) { $squadDir = $cand2 }
        }
        if ($baseRoot -and $squadDir) { break }
        $root = [System.IO.Path]::GetPathRoot($d)
        if ($d -eq $root) { break }
        $parent = Split-Path -Parent $d
        if (-not $parent -or $parent -eq $d) { break }
        $d = $parent
    }

    # Normalize AM_ROOT to absolute (amq may export it relative).
    $amRoot = if ($env:AM_ROOT) { $env:AM_ROOT } else { "" }
    if ($amRoot -and -not [System.IO.Path]::IsPathRooted($amRoot)) {
        if ($baseRoot) { $amRoot = [System.IO.Path]::Combine((Split-Path -Parent $baseRoot), $amRoot) }
        else { $amRoot = [System.IO.Path]::Combine($Cwd, $amRoot) }
    }

    # --- Tier 1: launch record for the current pane (env-keyed) ---
    if ($amRoot -and $env:AM_ME) {
        $rec = Read-AmqLaunchRecord ([System.IO.Path]::Combine($amRoot, "agents", $env:AM_ME))
        if ($rec) {
            $res.Profile = if ($rec.Profile) { $rec.Profile } else { "default" }
            $res.Session = if ($rec.Session) { $rec.Session } else { Split-Path -Leaf $amRoot }
            $res.Handle  = if ($rec.Handle) { $rec.Handle } else { $env:AM_ME }
            return $res
        }
    }
    if ($amRoot -and $env:TMUX_PANE) {
        $agentsDir = [System.IO.Path]::Combine($amRoot, "agents")
        if (Test-Path $agentsDir -PathType Container) {
            foreach ($adir in (Get-ChildItem -Path $agentsDir -Directory -ErrorAction SilentlyContinue)) {
                $rec = Read-AmqLaunchRecord $adir.FullName
                if ($rec -and $rec.Pane -eq $env:TMUX_PANE -and (Test-AmqLaunchAlive $rec.Pid)) {
                    $res.Profile = if ($rec.Profile) { $rec.Profile } else { "default" }
                    $res.Session = if ($rec.Session) { $rec.Session } else { Split-Path -Leaf $amRoot }
                    $res.Handle  = $rec.Handle
                    return $res
                }
            }
        }
    }

    # --- Tier 2: launch record matched by tmux pane id across the base root ---
    # Runs whenever Tier 1 didn't resolve — including when AM_ROOT is set but
    # STALE (deleted session): fall back to the authoritative pane-id lookup
    # rather than letting a stale AM_ROOT suppress recovery and degrade to amq:?.
    if ($env:TMUX_PANE -and $baseRoot -and (Test-Path $baseRoot -PathType Container)) {
        foreach ($f in (Get-ChildItem -Path $baseRoot -Filter "launch.json" -Recurse -File -ErrorAction SilentlyContinue)) {
            $adir = Split-Path -Parent $f.FullName
            if ((Split-Path -Leaf $adir) -eq $script:AmqSquadLayer) {
                $adir = Split-Path -Parent (Split-Path -Parent $adir)  # strip extensions/<layer>
            }
            $rec = Read-AmqLaunchRecord $adir
            if ($rec -and $rec.Pane -eq $env:TMUX_PANE -and (Test-AmqLaunchAlive $rec.Pid)) {
                $res.Profile = if ($rec.Profile) { $rec.Profile } else { "default" }
                $res.Session = $rec.Session
                $res.Handle  = $rec.Handle
                return $res
            }
        }
    }

    # --- Tier 3: env / amq-derived session, profile disambiguated from disk ---
    # Only trust AM_ROOT when it actually exists — a stale path must not win
    # over a live `amq env --session-name`.
    $sess = ""
    if ($amRoot -and (Test-Path $amRoot -PathType Container)) {
        $sess = Split-Path -Leaf $amRoot
    } else {
        # Clear AM_ROOT for the fallback so a stale value can't be echoed back by
        # amq env — resolve the session from cwd (.amqrc / .agent-mail) instead.
        $savedAmRoot = $env:AM_ROOT
        try {
            Push-Location $Cwd -ErrorAction Stop
            $env:AM_ROOT = $null
            $amqOutput = & amq env --session-name 2>&1
            $amqExit = $LASTEXITCODE
            if ($amqExit -eq 0 -and $amqOutput -and -not (($amqOutput | Out-String) -match '(?i)\b(error|exception|failed|traceback|not found|command not found)\b')) {
                $sess = Convert-ToPulseString $amqOutput
            }
        } catch { $sess = "" } finally { $env:AM_ROOT = $savedAmRoot; Pop-Location -ErrorAction SilentlyContinue }
    }
    if ($sess) {
        $res.Session = $sess
        $res.Handle = if ($env:AM_ME) { $env:AM_ME } else { "" }
        $owner = Resolve-AmqProfileForSession $squadDir $sess
        if ($owner) {
            if ($owner.Ambiguous) { $res.Ambiguous = $true }
            elseif ($owner.Profile) { $res.Profile = $owner.Profile }
        }
        return $res
    }

    # --- Tier 4: discovery fallback (no provable current identity) ---
    if (-not $squadDir) { return $res }
    $cfgs = @()
    $teamJson = [System.IO.Path]::Combine($squadDir, "team.json")
    if (Test-Path $teamJson) { $cfgs += $teamJson }
    $teamsDir = [System.IO.Path]::Combine($squadDir, "teams")
    if (Test-Path $teamsDir) {
        foreach ($pf in (Get-ChildItem -Path $teamsDir -Filter "*.json" -File -ErrorAction SilentlyContinue)) { $cfgs += $pf.FullName }
    }
    if ($cfgs.Count -eq 1) {
        try { $res.Session = Convert-ToPulseString (Get-NestedValue (Get-Content $cfgs[0] -Raw | ConvertFrom-Json) @('workstream')) } catch { }
    } elseif ($cfgs.Count -gt 1) {
        $res.Ambiguous = $true
    }
    return $res
}

$cwd = $data.cwd
$model_id = if ($data.model.id) { $data.model.id } else { "claude-sonnet-4-5-20250929" }
$display_name = if ($data.model.display_name) { $data.model.display_name } else { "" }

# Convert model ID to friendly name.
#
# The modern naming scheme is regular — claude-<family>-<major>-<minor> — so we
# parse it generically and NEVER need a new branch per release (Opus 4.8, a
# future Sonnet 5.0, etc. all "just work"). Only the irregular legacy IDs need
# explicit rows, and anything unknown defers to Claude Code's own display_name.
$model_name = $null
if ($model_id -match '^claude-(opus|sonnet|haiku)-([0-9]+)-([0-9]{1,2})(?![0-9])') {
    # The (?![0-9]) guard rejects 8-digit release dates (claude-opus-4-20250512),
    # letting those fall through to the legacy table below.
    $family = switch ($matches[1]) {
        "opus"   { "Opus" }
        "sonnet" { "Sonnet" }
        "haiku"  { "Haiku" }
    }
    $model_name = "$family $($matches[2]).$($matches[3])"
}

if (-not $model_name) {
    # Legacy / irregular IDs only — modern releases are handled above.
    $model_name = switch -Wildcard ($model_id) {
        "claude-opus-4*" { "Opus 4.5"; break }
        "claude-sonnet-4*" { "Sonnet 4.5"; break }
        "claude-4-5-haiku*" { "Haiku 4.5"; break }
        "claude-3-5-haiku*" { "Haiku 3.5"; break }
        "claude-3-5-sonnet*" { "Sonnet 3.5"; break }
        "claude-opus-3*" { "Opus 3"; break }
        "claude-3-opus*" { "Opus 3"; break }
        "claude-3-7-sonnet*" { "Sonnet 3.7"; break }
        default { if ($display_name) { $display_name } else { "Claude" } }
    }
}

# Short model label for compact densities (Opus 4.8 -> Op4.8, Sonnet 3.7 -> Son3.7)
$model_short = $model_name -replace '^Opus ', 'Op' -replace '^Sonnet ', 'Son' -replace '^Haiku ', 'Hai'

# Rate limits / cost / effort (Pro/Max + recent Claude Code only; null when absent)
$rate_5h = Convert-ToPulseString (Get-NestedValue $data @('rate_limits', 'five_hour', 'used_percentage'))
$rate_7d = Convert-ToPulseString (Get-NestedValue $data @('rate_limits', 'seven_day', 'used_percentage'))
# Fable weekly quota — NOT emitted by Claude Code as of 2.1.207; the lookups
# below (semantic keys -> Fable-scoped metadata -> seven_day_overage_included)
# are future-proofing so the segment lights up when a newer Claude Code emits
# any of them. Absent -> hidden. Mirrors the bash script; investigation notes
# in CLAUDE.md "Statusline JSON schema". CLAUDE_PULSE_DEBUG_RATE_LIMITS=1
# captures the keys you receive.
$fableRateNode = Get-NestedValue $data @('rate_limits', 'seven_day_fable')
if ($null -eq $fableRateNode) { $fableRateNode = Get-NestedValue $data @('rate_limits', 'fable') }
if ($null -eq $fableRateNode -and $null -ne $data.rate_limits) {
    $fableRateNode = $data.rate_limits.PSObject.Properties |
        Where-Object {
            $_.Name -match 'fable' -or
            (Convert-ToPulseString (Get-NestedValue $_.Value @('scope', 'model', 'display_name'))) -match 'fable' -or
            (Convert-ToPulseString (Get-NestedValue $_.Value @('model', 'display_name'))) -match 'fable' -or
            (Convert-ToPulseString (Get-NestedValue $_.Value @('display_name'))) -match 'fable'
        } | Select-Object -First 1 -ExpandProperty Value
}
if ($null -eq $fableRateNode) { $fableRateNode = Get-NestedValue $data @('rate_limits', 'seven_day_overage_included') }
$rate_fable = if ($fableRateNode -is [ValueType] -or $fableRateNode -is [string]) { Convert-ToPulseString $fableRateNode } else { Convert-ToPulseString (Get-NestedValue $fableRateNode @('used_percentage')) }
if (-not $rate_fable) { $rate_fable = Convert-ToPulseString (Get-NestedValue $fableRateNode @('percent')) }
if (-not $rate_fable) {
    $fableUtilization = Convert-ToPulseString (Get-NestedValue $fableRateNode @('utilization'))
    $fableUtilParsed = 0.0
    if ([double]::TryParse("$fableUtilization", [ref]$fableUtilParsed)) {
        $rate_fable = if ($fableUtilParsed -le 1) { $fableUtilParsed * 100 } else { $fableUtilParsed }
    }
}
$cost_usd = Convert-ToPulseString (Get-NestedValue $data @('cost', 'total_cost_usd'))
$effort = Convert-ToPulseString (Get-NestedValue $data @('effort', 'level'))

# Cache directory (conversation names, PR status, diagnostics).
# CLAUDE_PULSE_CACHE_DIR overrides for isolated testing.
$cache_dir = if ($env:CLAUDE_PULSE_CACHE_DIR) {
    $env:CLAUDE_PULSE_CACHE_DIR
} else {
    Join-Path (Join-Path $HOME ".cache") "claude-pulse"
}

# One-shot rate-limits diagnostic (CLAUDE_PULSE_DEBUG_RATE_LIMITS=1). Mirrors
# the bash script's diagnostic — see claude-pulse for the rationale. Only key
# NAMES are written (sorted, matching jq `keys`), never values/ids/paths.
if ($env:CLAUDE_PULSE_DEBUG_RATE_LIMITS -eq '1') {
    $rlDebugFile = if ($env:CLAUDE_PULSE_DEBUG_RATE_LIMITS_FILE) {
        $env:CLAUDE_PULSE_DEBUG_RATE_LIMITS_FILE
    } else {
        Join-Path $cache_dir "rate-limits-debug.json"
    }
    if (-not (Test-Path $rlDebugFile)) {
        try {
            $rlDebugDir = Split-Path $rlDebugFile -Parent
            if (-not $rlDebugDir) {
                $rlDebugDir = '.'
            } elseif (-not (Test-Path $rlDebugDir)) {
                New-Item -ItemType Directory -Path $rlDebugDir -Force | Out-Null
            }
            $rlKeys = @()
            # PSCustomObject check keeps a non-object rate_limits (string,
            # number) from reporting its .NET properties (e.g. Length) as keys.
            if ($data.rate_limits -is [System.Management.Automation.PSCustomObject]) {
                $rlKeys = @($data.rate_limits.PSObject.Properties.Name | Sort-Object)
            }
            # Empty -> $null so missing fields serialize as JSON null, matching
            # the bash artifact (`.version // null`).
            $rlVersion = Convert-ToPulseString (Get-NestedValue $data @('version'))
            $rlModel = Convert-ToPulseString (Get-NestedValue $data @('model', 'id'))
            $rlJson = [ordered]@{
                captured_at         = [DateTime]::UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [System.Globalization.CultureInfo]::InvariantCulture)
                claude_code_version = if ($rlVersion) { $rlVersion } else { $null }
                model               = if ($rlModel) { $rlModel } else { $null }
                rate_limit_keys     = $rlKeys
            } | ConvertTo-Json -Compress
            # WriteAllText for BOM-less UTF-8 — Windows PowerShell 5.1's
            # Set-Content -Encoding UTF8 prepends a BOM that jq rejects.
            $rlResolvedDir = (Resolve-Path -LiteralPath $rlDebugDir).Path
            $rlResolvedFile = Join-Path $rlResolvedDir (Split-Path $rlDebugFile -Leaf)
            [System.IO.File]::WriteAllText($rlResolvedFile, $rlJson)
        } catch {
            # Never leave a partial file behind — it would block the one-shot
            # retry (mirrors the bash `|| rm -f`).
            Remove-Item -LiteralPath $rlDebugFile -Force -ErrorAction SilentlyContinue
        }
    }
}

$context_limit = 200000

# Check for actual context window size from JSON (overrides hardcoded default)
if ($null -ne $data.context_window -and $null -ne $data.context_window.context_window_size) {
    $context_limit = $data.context_window.context_window_size
}

# Format context limit for display (200000 → "200k", 1000000 → "1M")
if ($context_limit -ge 1000000 -and $context_limit % 1000000 -eq 0) {
    $context_label = "$([math]::Floor($context_limit / 1000000))M"
} else {
    $context_label = "$([math]::Floor($context_limit / 1000))k"
}

# Primary: Billing API from transcript (includes ALL context: messages + system + MCP tools)
# Sum: input_tokens + cache_creation_input_tokens + cache_read_input_tokens
# This matches what /context shows
if ($data.transcript_path -and (Test-Path $data.transcript_path)) {
    $session_id = $data.session_id
    # Read from the end and stop at the newest match. A long session has a
    # transcript of many megabytes, and this can run every few seconds.
    $usage = $null
    $lines = @(Get-Content $data.transcript_path -ReadCount 0 | ForEach-Object { $_ })
    for ($i = $lines.Count - 1; $i -ge 0 -and -not $usage; $i--) {
        if (-not $lines[$i].Contains('"usage"')) { continue }
        try { $entry = $lines[$i] | ConvertFrom-Json } catch { continue }
        if ($entry.sessionId -eq $session_id -and $entry.message.usage) { $usage = $entry }
    }
    if ($usage) {
        $u = $usage.message.usage
        # Start with a numeric zero so absent token counts contribute zero on PowerShell 5.1 too.
        $input_tokens = 0L + $u.input_tokens + $u.cache_creation_input_tokens + $u.cache_read_input_tokens
    }
}

# Fallback: Native context_window (conversation only, missing MCP/system overhead)
if ($null -eq $input_tokens -and $null -ne $data.context_window -and $null -ne $data.context_window.total_input_tokens) {
    $input_tokens = $data.context_window.total_input_tokens + $data.context_window.total_output_tokens
    if ($null -ne $data.context_window.context_window_size) {
        $context_limit = $data.context_window.context_window_size
    }
}

$esc = [char]27  # The `e escape requires PowerShell 6 or later.
$reset = "${esc}[0m"
$usageFallback = ''
if ($null -eq $input_tokens) {
    if (-not $data.transcript_path -or -not (Test-Path $data.transcript_path)) {
        $usageFallback = "🧠 Transcript not found 📁 $cwd"
    } else {
        $usageFallback = "🧠 No token usage yet 📁 $cwd"
    }
} else {
# Calculate percentage
$percent = [math]::Round(($input_tokens / $context_limit) * 100)

# Cap percentage for display
$display_percent = [math]::Min($percent, 100)

# Progress bar (20-char, shows context consumed)
$bar_width = 20
$bar_filled = [math]::Floor(($display_percent * $bar_width + 50) / 100)
if ($bar_filled -gt $bar_width) { $bar_filled = $bar_width }
if ($bar_filled -lt 0) { $bar_filled = 0 }
$bar_empty = $bar_width - $bar_filled

$bar = "[" + ("█" * $bar_filled) + ("░" * $bar_empty) + "]"

# Color based on usage (green=low, yellow=moderate, red=high)
if ($percent -ge 80) {
    $color = "${esc}[31m"  # Red — running high
} elseif ($percent -ge 50) {
    $color = "${esc}[33m"  # Yellow — moderate usage
} else {
    $color = "${esc}[32m"  # Green — plenty of room
}

# Generate a short name via AI APIs
function Get-ConversationName {
    param([string]$Prompt)
    $name = ""

    # Try Anthropic API
    if ($env:ANTHROPIC_API_KEY) {
        try {
            $body = @{
                model = "claude-haiku-4-5-20251001"
                max_tokens = 20
                messages = @(@{ role = "user"; content = $Prompt })
            } | ConvertTo-Json -Depth 3
            $headers = @{
                "content-type" = "application/json"
                "x-api-key" = $env:ANTHROPIC_API_KEY
                "anthropic-version" = "2023-06-01"
            }
            $resp = Invoke-RestMethod -Uri "https://api.anthropic.com/v1/messages" -Method Post -Headers $headers -Body $body -TimeoutSec 3
            $name = $resp.content[0].text
        } catch {}
    }

    # Try OpenAI API
    if (-not $name -and $env:OPENAI_API_KEY) {
        try {
            $body = @{
                model = "gpt-4o-mini"
                max_tokens = 20
                messages = @(@{ role = "user"; content = $Prompt })
            } | ConvertTo-Json -Depth 3
            $headers = @{
                "content-type" = "application/json"
                "authorization" = "Bearer $env:OPENAI_API_KEY"
            }
            $resp = Invoke-RestMethod -Uri "https://api.openai.com/v1/chat/completions" -Method Post -Headers $headers -Body $body -TimeoutSec 3
            $name = $resp.choices[0].message.content
        } catch {}
    }

    # Try Gemini API
    if (-not $name -and $env:GEMINI_API_KEY) {
        try {
            $body = @{
                contents = @(@{ parts = @(@{ text = $Prompt }) })
            } | ConvertTo-Json -Depth 3
            $headers = @{
                "content-type" = "application/json"
                "x-goog-api-key" = $env:GEMINI_API_KEY
            }
            $resp = Invoke-RestMethod -Uri "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent" -Method Post -Headers $headers -Body $body -TimeoutSec 3
            $name = $resp.candidates[0].content.parts[0].text
        } catch {}
    }

    return $name
}

# Conversation name lookup
$conv_name = ""

# Primary: session_name from Claude Code (native field, available after /rename or auto-generated)
if ($data.session_name) {
    $conv_name = $data.session_name
# Fallback: AI-generated name from transcript/sessions-index (for older Claude Code versions)
} elseif ($data.transcript_path -and $data.session_id) {
    $project_dir = Split-Path $data.transcript_path -Parent
    $sessions_index = Join-Path $project_dir "sessions-index.json"
    $cache_file = Join-Path $cache_dir "$($data.session_id).name"

    # Source 1: Session summary from sessions-index.json (set by /rename or conversation end)
    $summary = ""
    if (Test-Path $sessions_index) {
        $sessions = Get-Content $sessions_index | ConvertFrom-Json
        $session = $sessions.entries | Where-Object { $_.sessionId -eq $data.session_id } | Select-Object -First 1
        if ($session -and $session.summary) {
            $summary = $session.summary
        }
    }

    # Source 2: Infer from first assistant messages in transcript (for active sessions without summary)
    if (-not $summary -and (Test-Path $data.transcript_path)) {
        $lines = Get-Content $data.transcript_path | ForEach-Object { $_ | ConvertFrom-Json }
        $assistantTexts = $lines | Where-Object { $_.type -eq "assistant" } | ForEach-Object {
            $_.message.content | Where-Object { $_.type -eq "text" } | Select-Object -First 1 -ExpandProperty text
        } | Where-Object { $_ } | Select-Object -First 3
        if ($assistantTexts) {
            $summary = ($assistantTexts -join " ").Substring(0, [Math]::Min(300, ($assistantTexts -join " ").Length))
        }
    }

    if ($summary) {
        $hasher = [System.Security.Cryptography.MD5]::Create()
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($summary)
        $summary_hash = [BitConverter]::ToString($hasher.ComputeHash($bytes)).Replace("-","").ToLower()

        # Check cache
        if (Test-Path $cache_file) {
            $cached = Get-Content $cache_file
            if ($cached[0] -eq $summary_hash) {
                $conv_name = $cached[1]
            }
        }

        # Generate name if not cached
        if (-not $conv_name) {
            $prompt = "Generate a 2-3 word short name for this conversation topic. Reply with ONLY the short name, nothing else: $summary"
            # Fallback: first 3 words. Save it before asking an API, so that a
            # cancelled run does not send the same paid request again.
            $fallback_name = ($summary -split '\s+' | Select-Object -First 3) -join ' '

            # Cache the result atomically (only if valid)
            foreach ($step in 'fallback', 'api') {
                $conv_name = if ($step -eq 'fallback') { $fallback_name } else { Get-ConversationName -Prompt $prompt }
                if (-not $conv_name -or $conv_name -eq "null") { $conv_name = $fallback_name; continue }
                if (-not (Test-Path $cache_dir)) {
                    New-Item -ItemType Directory -Path $cache_dir -Force | Out-Null
                    $acl = Get-Acl $cache_dir
                    $acl.SetAccessRuleProtection($true, $false)
                    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
                    $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($identity, "FullControl", "ContainerInherit,ObjectInherit", "None", "Allow")
                    $acl.SetAccessRule($rule)
                    Set-Acl $cache_dir $acl
                }
                $tmp_file = "$cache_file.$PID"
                @($summary_hash, $conv_name) | Set-Content $tmp_file
                Move-Item -Path $tmp_file -Destination $cache_file -Force
            }
        }
    }
}

# Truncate long conversation names
if ($conv_name -and $conv_name.Length -gt 20) {
    $conv_name = $conv_name.Substring(0, 18) + ".."
}

# Build name segment
$name_segment = ""
if ($conv_name) {
    $name_segment = " · 💬 $conv_name"
}

# Git branch detection
$branch = ""
try {
    $branch = git -C $cwd branch --show-current 2>$null
} catch {}

# Git diff stats (files changed, insertions, deletions)
$diff_segment = ""
$is_git_repo = $false
try { $is_git_repo = (git -C $cwd rev-parse --is-inside-work-tree 2>$null) -eq "true" } catch {}
if ($is_git_repo -and -not $env:CLAUDE_PULSE_HIDE_DIFF) {
    $diff_stat = & { $env:LC_ALL = "C"; git -C $cwd -c diff.autoRefreshIndex=false diff HEAD --shortstat 2>$null }
    if ($diff_stat) {
        $df = 0; $di = 0; $dd = 0
        if ($diff_stat -match '(\d+) file') { $df = [int]$Matches[1] }
        if ($diff_stat -match '(\d+) insertion') { $di = [int]$Matches[1] }
        if ($diff_stat -match '(\d+) deletion') { $dd = [int]$Matches[1] }
        if ($df -gt 0) {
            $cyan = "${esc}[38;2;139;233;253m"
            $fl = if ($df -eq 1) { "file" } else { "files" }
            $plus = if ($di -gt 0) { "${esc}[38;2;80;250;123m+$di${esc}[0m" } else { "" }
            $minus = if ($dd -gt 0) { "${esc}[38;2;255;85;85m-$dd${esc}[0m" } else { "" }
            $ch = @($plus, $minus) | Where-Object { $_ } | Join-String -Separator " "
            $ch_suffix = if ($ch) { " $ch" } else { "" }
            $diff_segment = " · 📝 ${cyan}${df} ${fl}${esc}[0m${ch_suffix}"
        }
    }
}

# Git branch + PR number segment
$pr_segment = ""
if ($branch) {
    $pr_segment = " · 🌿 $branch"

    # PR lookup with caching (only if gh is available and not on main/master)
    if ((Get-Command gh -ErrorAction SilentlyContinue) -and $branch -ne "main" -and $branch -ne "master") {
        $cwd_hash = [BitConverter]::ToString(
            [System.Security.Cryptography.MD5]::Create().ComputeHash(
                [System.Text.Encoding]::UTF8.GetBytes($cwd)
            )
        ).Replace("-","").ToLower()
        # Sanitize branch name for safe cache filename (feat/bar -> feat-bar)
        $safe_branch = $branch -replace '/', '-'
        $pr_cache_file = Join-Path $cache_dir "pr-$cwd_hash-$safe_branch"
        $pr_number = ""

        # Check cache (valid for 10 min)
        if (Test-Path $pr_cache_file) {
            $cache_age = ((Get-Date) - (Get-Item $pr_cache_file).LastWriteTime).TotalSeconds
            if ($cache_age -lt 600) {
                $pr_number = Get-Content $pr_cache_file -Raw
            }
        }

        # Fetch PR number if not cached (with 1s timeout)
        if (-not $pr_number) {
            try {
                $job = Start-Job { gh pr view --json number -q .number 2>$null }
                $completed = $job | Wait-Job -Timeout 1
                if ($completed) { $pr_number = Receive-Job $job }
                Remove-Job $job -Force
            } catch {}
            if (-not $pr_number) { $pr_number = "none" }
            if (-not (Test-Path $cache_dir)) {
                New-Item -ItemType Directory -Path $cache_dir -Force | Out-Null
            }
            $tmp_file = "$pr_cache_file.$PID"
            Set-Content -Path $tmp_file -Value $pr_number -NoNewline
            Move-Item -Path $tmp_file -Destination $pr_cache_file -Force
        }

        if ($pr_number -and $pr_number -ne "none") {
            $pr_segment = " · 🌿 $branch (#$pr_number)"
        }
    }
}

} # token usage available

# Red Alert: read-only — daemon is managed by launchd (macOS) or systemd (Linux)
$alert_segment = ""
if ($env:RED_ALERT_CITIES -or $env:RED_ALERT_MODE) {
    # State/PID files use user-owned directory
    $state_dir = if ($env:RED_ALERT_STATE_DIR) { $env:RED_ALERT_STATE_DIR } elseif ($IsWindows -or $env:OS -eq "Windows_NT") { Join-Path $env:LOCALAPPDATA "claude-pulse" } else { Join-Path $HOME ".local" "state" "claude-pulse" }
    $state_file = Join-Path $state_dir "red_alert_state.json"
    $pid_file = Join-Path $state_dir "red_alert_daemon.pid"

    if (Test-Path $state_file) {
        try {
            $alert_data = Get-Content $state_file -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
        } catch {
            $alert_data = $null
        }
        $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
        # Consider the nested pre-alert only after checking all active warnings.
        $nestedPre = $alert_data.pre_alert
        $alerts = @($alert_data) + @($alert_data.concurrent) + @($nestedPre)
        # "Move near a protected space" is yellow. Every other instruction is red,
        # so compare the whole title. SYNC: is_move_near_title in claude-pulse
        $moveNear = '^(התקרבו למרחב ה?מוגן|איום מ[א-ת]+( [א-ת]+)? - התקרבו למרחב ה?מוגן)\z'
        $beInside = 'היכנסו|המשך שהייה במרחב|לשהות במרחב|שהו במרחב|אין לצאת מהמרחב|במבנה'
        # The status line is English only. One fixed text for each official title.
        # Hebrew|English|kind: "threat" and "do" may be joined as "<threat> - <do>",
        # "place" only names the threat. SYNC: ALERT_TITLES in claude-pulse
        $alertTitles = New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
        foreach ($line in @'
ירי רקטות וטילים|Rocket and missile fire|threat
חדירת כלי טיס עוין|Hostile aircraft intrusion|threat
כלי טיס עוין|Hostile aircraft intrusion|threat
חדירת מחבלים|Terrorist infiltration|threat
אירוע חדירת מחבלים|Terrorist infiltration event|threat
רעידת אדמה|Earthquake|threat
צונמי|Tsunami|threat
חשש לצונמי|Fear of tsunami|threat
אירוע צונמי|Tsunami event|threat
אירוע רדיולוגי|Radiological event|threat
אירוע חומרים מסוכנים|Hazardous materials event|threat
חומרים מסוכנים|Hazardous materials|threat
סכנת פיצוץ והדף חזק|Danger of explosion and strong blast|threat
ירי בלתי קונבנציונלי|Non-conventional fire|threat
תרגיל ירי רקטות וטילים|Rocket and missile fire drill|threat
תרגיל חדירת כלי טיס עוין|Hostile aircraft intrusion drill|threat
תרגיל רעידת אדמה|Earthquake drill|threat
תרגיל צונמי|Tsunami drill|threat
תרגיל חומרים מסוכנים|Hazardous materials drill|threat
תרגיל חדירת מחבלים|Terrorist infiltration drill|threat
היכנסו למרחב המוגן|Enter the protected space|do
היכנסו למרחב מוגן|Enter a protected space|do
היכנסו מיד למרחב המוגן|Enter the protected space now|do
היכנסו מיד למרחב מוגן|Enter a protected space now|do
היכנסו למבנה|Enter a building|do
הסתגרו במבנה|Seclude indoors|do
הסתגרו מיד במבנה|Seclude indoors immediately|do
המשך הסתגרות במבנה|Stay shut inside the building|do
המשך שהייה במבנה|Stay inside the building|do
המשך שהייה במרחב המוגן|Stay in the protected space|do
יש להמשיך לשהות במרחב המוגן|Stay in the protected space|do
שהו במרחב המוגן|Stay in the protected space|do
יש לשהות במרחב מוגן|Stay in a protected space|do
אין לצאת מהמרחב המוגן|Do not leave the protected space|do
המשיכו לשהות בסמיכות למרחב המוגן|Stay near the protected space|do
המשך שהייה בסמוך למרחב המוגן|Stay near the protected space|do
יש לשהות בסמיכות למרחב המוגן|Stay near the protected space|do
שהו בסמוך למרחב המוגן|Stay near the protected space|do
שהו בסמוך למרחב מוגן|Stay near a protected space|do
שהייה בסמיכות למרחב מוגן|Stay near a protected space|do
יציאה ממרחב מוגן ושהייה בסמוך|You may leave the protected space but must stay near it|do
התקרבו למרחב המוגן|Move near the protected space|do
התקרבו למרחב מוגן|Move near a protected space|do
צאו לשטח פתוח|Go out to an open area|do
הישארו בשטח פתוח|Stay in an open area|do
התרחקו מיד מחוף הים|Move away from the beach now|do
התרחקו מחוף הים|Move away from the beach|do
הישארו הרחק מחוף הים|Stay far from the seashore|do
אין לשוב לחופי הים|Do not return to the beaches|do
הישמעו להנחיות פיקוד העורף|Follow the Home Front Command instructions|do
יש להישמע להנחיות פיקוד העורף|Follow the Home Front Command instructions|do
לבנון|Lebanon|place
סוריה|Syria|place
איראן|Iran|place
עיראק|Iraq|place
תימן|Yemen|place
עזה|Gaza|place
רצועת עזה|the Gaza Strip|place
אירוע במרחב המרכז למחקר גרעיני - היכנסו למבנה|Event in the Soreq nuclear research center area: enter a building|title
אירוע במרחב הקרייה למחקר גרעיני - היכנסו למבנה|Event in the Negev nuclear research center area: enter a building|title
אירוע רדיולוגי - הסתגרו במבנה|Radiological event: seclude indoors immediately|title
אירוע רדיולוגי - הסתגרו במבנה!|Radiological event: seclude indoors immediately|title
בדקות הקרובות צפויות להתקבל התרעות באזורים הבאים:|Alerts expected in the listed areas in the coming minutes|title
בדקות הקרובות צפויות להתקבל התרעות באזורך|Alerts expected in your area in the coming minutes|title
הגברת המוכנות|Increasing readiness|title
הגברת מוכנות|Increasing readiness|title
הגברת מוכנות:|Increasing readiness|title
הנחיות בעקבות רעידת האדמה|Instructions following the earthquake|title
פיקוד העורף מעדכן|Home Front Command update|title
שיבושים במערך ההתרעה - יש לשהות במרחב מוגן|Alert system disruptions: stay in a protected space|title
שיבושים במערך הצופרים - שהו במרחב המוגן|Siren system disruptions: stay in the protected space|title
שיבושים בצופרי פיקוד העורף|Home Front Command siren disruptions|title
שיבושים בצופרים|Siren disruptions|title
אירוע במרכז למחקר גרעיני - אין הנחיות לציבור|Soreq nuclear research center event: no instructions for the public|title
אירוע במרכז למחקר גרעיני בשורק - ניתן לצאת ממבנים|Soreq nuclear research center event: you may leave buildings|title
אירוע בקריה למחקר גרעיני - אין הנחיות לציבור|Negev nuclear research center event: no instructions for the public|title
אירוע בקריה למחקר גרעיני - ניתן לחזור לבתים|Negev nuclear research center event: you may return home|title
אירוע בקריה למחקר גרעיני בנגב - ניתן לצאת ממבנים|Negev nuclear research center event: you may leave buildings|title
אירוע חדירת מחבלים הסתיים|Terrorist infiltration event over|title
אירוע חומרים מסוכנים - הסכנה באזורכם חלפה|Hazardous materials event: the danger in your area has passed|title
אירוע כלי טיס עוין הסתיים|Hostile aircraft event over|title
בעקבות רעידת האדמה - הנחיות לחזרה למבנים|After the earthquake: instructions for returning to buildings|title
האירוע הסתיים|Event over|title
הוסר החשש לחדירת מחבלים|Terrorist infiltration no longer suspected|title
הסרת אזהרת צונמי|Tsunami warning lifted|title
הסתיים אירוע חדירת מחבלים - ניתן לצאת מהבתים|Terrorist infiltration event over: you may leave your homes|title
הצופרים חזרו לפעול|The sirens are working again|title
התרעה על צונמי - ניתן לחזור לשגרה|Tsunami alert: you may return to routine|title
התרעה על רעידת אדמה - ניתן לחזור לשגרה|Earthquake alert: you may return to routine|title
התרעת שווא על רעידת אדמה|False earthquake alert|title
חדירת כלי טיס עוין - האירוע הסתיים|Hostile aircraft intrusion: event over|title
חדירת מחבלים - החשש הוסר|Terrorist infiltration: no longer suspected|title
חומרים מסוכנים - האירוע הסתיים|Hazardous materials: event over|title
ירי רקטות וטילים - האירוע הסתיים|Rocket and missile fire: event over|title
מערך הצופרים חזר לפעול|The siren system is working again|title
ניתן לצאת מהמרחב המוגן|You may leave the protected space|title
ניתן לצאת מהמרחב המוגן אך יש להישאר בקרבתו|You may leave the protected space but must stay near it|title
סיום אירוע במרכז למחקר גרעיני בשורק|Soreq nuclear research center event over|title
סיום אירוע בקרייה למחקר גרעיני בנגב|Negev nuclear research center event over|title
סיום אירוע חומרים מסוכנים|Hazardous materials event over|title
סיום אירוע סכנת פיצוץ והדף|Explosion and blast danger over|title
סיום שהייה במרחב המוגן|End of stay in the protected space|title
סיום שהייה בסמוך למרחב המוגן|End of stay near the protected space|title
סיום שהייה בסמיכות למרחב המוגן|End of stay near the protected space|title
סכנת פיצוץ והדף חזק - ניתן לצאת מהמרחב המוגן|Danger of explosion and strong blast: you may leave the protected space|title
רעידת אדמה - הנחיות חזרה למבנים|Earthquake: instructions for returning to buildings|title
שלילת סכנת חומרים מסוכנים|Hazardous materials danger ruled out|title
התרעה מוקדמת|Preliminary guideline, check the app|title
הודעה לציבור|Public announcement, check the app|title
הודעה לציבור:|Public announcement, check the app|title
'@ -split '\r?\n') {
            $part = $line.Split('|')
            $alertTitles[$part[0]] = @{ Text = $part[1]; Kind = $part[2] }
        }
        function Get-PulseAlertTitle($Title) {
            # One spelling for the lookup only. Never drop a word.
            $t = ([string]$Title) -replace '\p{Cc}|\u00A0', ' ' -replace '[\u200E\u200F]', '' -replace '[\u05BE\u2010-\u2015]', '-'
            $t = $t.Replace('מייד', 'מיד').Replace('טייס', 'טיס').Replace('צונאמי', 'צונמי')
            $t = ($t.Replace(' -', ' - ').Replace('- ', ' - ') -replace ' +', ' ').Trim()
            if (-not $t) { return '' }
            $entry = $null
            if ($alertTitles.TryGetValue($t, [ref]$entry) -and $entry.Kind -ne 'place') { return $entry.Text }
            $cut = $t.IndexOf(' - ', [StringComparison]::Ordinal)
            if ($t -match $moveNear) {
                if ($alertTitles.TryGetValue($t.Substring(6, $cut - 6), [ref]$entry) -and $entry.Kind -eq 'place') {
                    return "Threat from $($entry.Text): move near a protected space"
                }
                return 'Threat alert: move near a protected space'
            }
            $act = $null
            if ($cut -gt 0 -and $alertTitles.TryGetValue($t.Substring(0, $cut), [ref]$entry) -and $entry.Kind -eq 'threat' -and
                $alertTitles.TryGetValue($t.Substring($cut + 3), [ref]$act) -and $act.Kind -eq 'do') {
                return "$($entry.Text): $($act.Text.Substring(0, 1).ToLowerInvariant())$($act.Text.Substring(1))"
            }
            # An unknown title never disappears: it sends the reader to the app.
            return 'Home Front Command alert, check the app'
        }
        # Yellow instructions wait until every red warning is known.
        $nearAlerts = @()
        $redCities = @()
        function Format-PulseAlert($Background, $Icon, $Label, $Cities) {
            # After a tab there can be the English filter that found the city. A city
            # with a letter that is not Latin is counted, never shown and never dropped.
            $latin = '^[\u0020-\u024F\u2010-\u2027]+\z'
            $named = @(); $byFilter = @(); $rest = 0
            foreach ($city in @($Cities | Where-Object { $_ })) {
                $name, $filterName = $city -split "`t", 2
                if ($name -match $latin) { $named += $name }
                elseif ($filterName -and $filterName -match $latin) { $byFilter += $filterName }
                else { $rest++ }
            }
            $named += @($byFilter | Select-Object -Unique | Where-Object { $named -cnotcontains $_ })
            $shown = $named -join " · "
            if ($named.Count -gt 3) {
                $shown = "$($named.Count) cities · $($named[[math]::Floor($now / 2) % $named.Count])"
            }
            if ($rest) {
                $plus = if ($shown) { ' · +' } else { '' }
                $plural = if ($rest -eq 1) { '' } else { 's' }
                $shown += "$plus$rest area$plural, check the app"
            }
            if ($shown) { $shown = " · $shown" }
            return "$Background $Icon $Label$shown $reset"
        }
        foreach ($alert_data in $alerts) {
            if (-not $alert_data) { continue }
            $isNestedPre = [Object]::ReferenceEquals($nestedPre, $alert_data)
            if ($isNestedPre -and ($alert_segment -or $nearAlerts)) { continue }
            $alert_cat = [string]$alert_data.cat
            $alert_last_seen = [long]$alert_data.last_seen_unix

            # Determine if alert is active (within persistence windows)
            $alert_active = $false
            if ($alert_cat -and $alert_cat -ne "" -and $alert_cat -ne "null") {
                $age = $now - $alert_last_seen
                if ($alert_data.display_until_unix -gt 0) {
                    $alert_active = $now -le $alert_data.display_until_unix
                } elseif ($alert_cat -eq "14") {
                    $alert_active = $age -le 1200
                } else {
                    $alert_active = $age -le 60
                }
            }

            $isMoveNear = $alert_cat -in '10','14' -and ([string]$alert_data.title -replace '\p{Cc}', ' ').Trim() -match $moveNear
            # 3.7.x saved it as an advance notice, which everyone sees. It is an
            # instruction for the listed cities only.
            if ($isMoveNear) { $alert_cat = '10' }

            if ($alert_active) {
                # Get alert icon and label
                switch ($alert_cat) {
                    "1"   { $alert_icon = "🚀"; $alert_label = "MISSILES" }
                    "3"   { $alert_icon = "🌍"; $alert_label = "EARTHQUAKE" }
                    "4"   { $alert_icon = "☢️"; $alert_label = "RADIOLOGICAL" }
                    "5"   { $alert_icon = "🌊"; $alert_label = "TSUNAMI" }
                    "6"   { $alert_icon = "✈️";  $alert_label = "UAV" }
                    "7"   { $alert_icon = "⚠️"; $alert_label = "HAZARDOUS MATERIALS" }
                    { $_ -in '13','infiltration' } { $alert_icon = "🔫"; $alert_label = "INFILTRATION" }
                    "14"  { $alert_icon = "⚠️"; $alert_label = "PRE-ALERT" }
                    { $_ -match '^(10[1-7]|110|113)$' } { $alert_icon = "🔔"; $alert_label = "DRILL" }
                    default { $alert_icon = "⚠️"; $alert_label = "ALERT" }
                }
                if ($alert_cat -eq '14' -and $alert_data.title -notmatch '^(בדקות הקרובות צפויות להתקבל התרעות (באזורים הבאים:|באזורך)|התרעה מוקדמת)$') {
                    $alert_label = 'ALERT'
                }
                if ($alert_data.title -and ($alert_label -in 'ALERT','PRE-ALERT' -or $env:CLAUDE_PULSE_DENSITY -notin 'minimal','taboola')) {
                    $title_en = Get-PulseAlertTitle $alert_data.title
                    if ($title_en) { $alert_label += " · $title_en" }
                }

                # City name mapping (English → Hebrew)
                $city_map = @{
                    "tel aviv" = "תל אביב"; "ramat gan" = "רמת גן"; "jerusalem" = "ירושלים"
                    "haifa" = "חיפה"; "beer sheva" = "באר שבע"; "beersheba" = "באר שבע"
                    "beersheva" = "באר שבע"; "ashdod" = "אשדוד"; "ashkelon" = "אשקלון"
                    "netanya" = "נתניה"; "herzliya" = "הרצליה"; "petah tikva" = "פתח תקווה"
                    "rishon lezion" = "ראשון לציון"; "holon" = "חולון"; "bat yam" = "בת ים"
                    "bnei brak" = "בני ברק"; "rehovot" = "רחובות"; "kfar saba" = "כפר סבא"
                    "ra'anana" = "רעננה"; "raanana" = "רעננה"; "modiin" = "מודיעין"
                    "eilat" = "אילת"; "nazareth" = "נצרת"; "acre" = "עכו"; "akko" = "עכו"
                    "tiberias" = "טבריה"; "sderot" = "שדרות"; "kiryat shmona" = "קריית שמונה"
                    "nahariya" = "נהריה"; "lod" = "לוד"; "ramla" = "רמלה"
                    "givatayim" = "גבעתיים"; "hod hasharon" = "הוד השרון"
                }

                # Prefer English city names, fall back to Hebrew
                if ($alert_data.cities_en -and $alert_data.cities_en.Count -gt 0) {
                    $all_cities = @($alert_data.cities_en)
                } else {
                    $all_cities = @($alert_data.cities)
                }
                $all_cities = @($all_cities -replace '\p{Cc}', ' ')

                # City filtering (unless mode=all)
                if ($env:RED_ALERT_MODE -eq "all" -or -not $env:RED_ALERT_CITIES) {
                    $filtered_cities = $all_cities
                } else {
                    # An empty name, as after a last comma, would match every city.
                    $filters = @($env:RED_ALERT_CITIES -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
                    $filtered_cities = @()
                    $hebrew_cities = @($alert_data.cities -replace '\p{Cc}', ' ')
                    for ($i = 0; $i -lt $all_cities.Count; $i++) {
                        $city = $all_cities[$i]
                        if (-not $city) { continue }
                        # A filter can name the city in either language.
                        $names = "$city`n$($hebrew_cities[$i])"
                        $found = ''
                        foreach ($written in $filters) {
                            $filter = $written.ToLower()
                            $hebrew = $city_map[$filter]
                            if ($hebrew -and $names -match [regex]::Escape($hebrew)) {
                                $found = "$city`t$written"; break
                            }
                            if ($names.ToLower() -match [regex]::Escape($filter)) { $found = $city }
                        }
                        if ($found) { $filtered_cities += $found }
                    }
                }

                # Build alert display
                if ($filtered_cities.Count -gt 0 -or -not $all_cities -or ($alert_cat -eq "14" -and -not $isNestedPre)) {
                    if ($isMoveNear) {
                        $nearAlerts += @{ Title = (Get-PulseAlertTitle $alert_data.title); Cities = $filtered_cities }
                        continue
                    }
                    $separator = if ($alert_segment) { " · " } else { "`n" }
                    $alert_segment += $separator + (Format-PulseAlert "${esc}[41;97m" $alert_icon $alert_label $filtered_cities)
                    # A threat, or an instruction to be inside, replaces "move near" for
                    # its cities. A drill, a siren fault or an unknown title does not.
                    if ($alert_cat -match '^([1-8]|13|infiltration)$' -or ($alert_cat -in '10','14' -and $alert_data.title -match $beInside)) {
                        $redCities += $filtered_cities
                    }
                }
            }
        } # end foreach alert
        # The other cities keep the yellow line, and it comes back for all of them
        # when the red one runs out.
        foreach ($near in $nearAlerts) {
            $left = @($near.Cities | Where-Object { $_ -and $redCities -cnotcontains $_ })
            if (@($near.Cities | Where-Object { $_ }).Count -gt 0 -and $left.Count -eq 0) { continue }
            $separator = if ($alert_segment) { " · " } else { "`n" }
            $alert_segment += $separator + (Format-PulseAlert "${esc}[43;30m" "⚠️" $near.Title $left)
        }
    }

    # Match the daemon's PID, timestamp and state, even if the previous
    # version left a recent success in the same directory.
    $daemonPid = Get-Content $pid_file -ErrorAction SilentlyContinue
    if ($daemonPid -match '^[1-9][0-9]*$' -and (Test-AmqLaunchAlive $daemonPid)) {
        $feed = Get-Content (Join-Path $state_dir 'feed_status') -Raw -ErrorAction SilentlyContinue
        $notice = 'Alerts feed stale'
        if ($feed -match '^([0-9]+) ([1-9][0-9]{0,10}) (ok|checking|mock)\r?\n?$' -and $Matches[1] -eq $daemonPid) {
            $age = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [long]$Matches[2]
            if ($Matches[3] -eq 'mock') {
                $notice = 'TEST alerts'
            } elseif ($age -ge 0 -and $age -lt 30) {
                $notice = if ($Matches[3] -eq 'ok') { '' } else { 'Checking alerts feed' }
            }
        }
        if ($notice) {
            $separator = if ($alert_segment) { ' ' } else { "`n" }
            $alert_segment += "$separator${esc}[33m🟡 $notice${reset}"
        } elseif (-not $alert_segment) {
            $alert_segment = "`n${esc}[32m🟢 Alerts daemon ON${reset}"
        }
    } elseif (-not $alert_segment) {
        $alert_segment = "`n${esc}[90m🔕 Alerts daemon not running${reset}"
    }
}

if ($usageFallback) {
    Write-Host "$usageFallback$alert_segment"
    exit 0
}

function Test-PulseTimeValue($Value) {
    # Reject strings, arrays and booleans rather than coercing them to numbers.
    return (($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal]) -and
        $Value -ge 0 -and $Value -le 9007199254740991 -and $Value -eq [math]::Floor([double]$Value))
}

function Format-PulseTime([long]$Minutes) {
    if ($Minutes -lt 1) { return '<1m' }
    if ($Minutes -lt 60) { return "${Minutes}m" }
    $hours = [math]::Floor($Minutes / 60)
    if ($hours -lt 24) {
        if ($Minutes % 60 -eq 0) { return "${hours}h" }
        return "${hours}h$($Minutes % 60)m"
    }
    $days = [math]::Floor($hours / 24)
    if ($hours % 24 -eq 0) { return "${days}d" }
    return "${days}d$($hours % 24)h"
}

function Get-PulseCountdown($Window, $Clock) {
    if ($env:CLAUDE_PULSE_HIDE_RESET -or $null -eq $Window -or $Window -is [array]) { return '' }
    $stamp = $Window.resets_at
    $used = $Window.used_percentage
    if (-not ($used -is [int] -or $used -is [long] -or $used -is [double] -or $used -is [decimal]) -or $used -lt 50 -or
        -not (Test-PulseTimeValue $stamp) -or $stamp -le $Clock -or $stamp -gt 253402300799) { return '' }
    $minutes = [math]::Floor(($stamp - $Clock) / 60)
    return " ($(Format-PulseTime $minutes))"
}

$pulseClock = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$reset5 = Get-PulseCountdown $data.rate_limits.five_hour $pulseClock
$reset7 = Get-PulseCountdown $data.rate_limits.seven_day $pulseClock
$duration = ''
if (-not $env:CLAUDE_PULSE_HIDE_DURATION -and $data.cost -isnot [array] -and
    (Test-PulseTimeValue $data.cost.total_duration_ms)) {
    $duration = Format-PulseTime ([math]::Floor($data.cost.total_duration_ms / 60000))
    if ($env:CLAUDE_PULSE_DENSITY -notin @('minimal', 'taboola')) { $duration = "⏱ $duration" }
}

# Keep the legacy layout when no timer is visible. Wrap only at segment
# boundaries so the space before a countdown never becomes a line break.
$wrapAt = 0
if (($reset5 -or $reset7 -or $duration) -and $env:CLAUDE_PULSE_WRAP -ne 'off' -and
    $env:COLUMNS -match '^[0-9]+$' -and [int]::TryParse($env:COLUMNS, [ref]$wrapAt)) {
    $wrapAt -= 4
}
function Join-PulseRow([string[]]$Segments, [string]$Separator) {
    if ($wrapAt -le 0) { return ($Segments -join $Separator) }
    $row = ''
    $result = ''
    foreach ($part in $Segments) {
        $candidate = if ($row) { $row + $Separator + $part } else { $part }
        # UTF-16 counts most emoji twice. Allow an extra column for BMP icons.
        $plain = $candidate -replace '\x1b\[[0-9;]*m', '' -replace '[⚡✅⏱]', 'xx'
        if ($row -and $plain.Length -gt $wrapAt) {
            $result += "$row`n"
            $row = $part
        } else { $row = $candidate }
    }
    return $result + $row
}

# Taboola density — single line, reference's 16-color ANSI palette (theme-adaptive),
# NO_COLOR honored. Mirrors the bash `taboola` branch. Opt-in via CLAUDE_PULSE_DENSITY=taboola.
if ($env:CLAUDE_PULSE_DENSITY -eq 'taboola') {
    if (-not $env:NO_COLOR) {
        $tRst = "${esc}[0m"; $tDim = "${esc}[2m"; $tRed = "${esc}[31m"; $tGrn = "${esc}[32m"
        $tYel = "${esc}[33m"; $tBlu = "${esc}[34m"; $tMag = "${esc}[35m"; $tCyn = "${esc}[36m"
    } else {
        $tRst = ""; $tDim = ""; $tRed = ""; $tGrn = ""; $tYel = ""; $tBlu = ""; $tMag = ""; $tCyn = ""
    }
    $tSep = "$tDim│$tRst"

    # Working dir: last folder only
    $segDir = "$tBlu$(Split-Path -Leaf $cwd)$tRst"

    # Git: branch + ahead/behind (cached refs) + dirty/staged marker
    $segGit = ""
    if ($branch) {
        $segGit = "$tGrn$branch$tRst"
        $up = ""
        try {
            $up = git -C $cwd rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>$null
            if ($LASTEXITCODE -ne 0) { $up = "" }
        } catch { $up = "" }
        if ($up) {
            $ahead = "0"
            $behind = "0"
            try {
                $ahead = git -C $cwd rev-list --count "$up..HEAD" 2>$null
                if ($LASTEXITCODE -ne 0 -or -not $ahead) { $ahead = "0" }
            } catch { $ahead = "0" }
            try {
                $behind = git -C $cwd rev-list --count "HEAD..$up" 2>$null
                if ($LASTEXITCODE -ne 0 -or -not $behind) { $behind = "0" }
            } catch { $behind = "0" }
            $sync = ""
            if ($ahead -and $ahead -ne "0") { $sync = "↑$ahead" }
            if ($behind -and $behind -ne "0") { if ($sync) { $sync += " " }; $sync += "↓$behind" }
            if ($sync) { $segGit += " $tYel[$sync]$tRst" }
        }
        $dirtyExit = 0
        try {
            git -C $cwd -c diff.autoRefreshIndex=false diff --quiet 2>$null
            $dirtyExit = $LASTEXITCODE
        } catch { $dirtyExit = 0 }
        if ($dirtyExit -eq 1) {
            $segGit += " $tRed*$tRst"
        } elseif ($dirtyExit -eq 0) {
            $stagedExit = 0
            try {
                git -C $cwd -c diff.autoRefreshIndex=false diff --cached --quiet 2>$null
                $stagedExit = $LASTEXITCODE
            } catch { $stagedExit = 0 }
            if ($stagedExit -eq 1) { $segGit += " $tGrn+$tRst" }
        }
    }

    # amq-squad identity for the CURRENT pane (amq:<profile>/<session>@<handle>,
    # profile omitted when it equals the session), resolved via the precedence
    # ladder in Resolve-AmqIdentity — never the first profile found on disk.
    $segAmq = ""
    if (Get-Command amq -ErrorAction SilentlyContinue) {
        $amqId = Resolve-AmqIdentity $cwd
        if ($amqId.Ambiguous) {
            # Squad context exists but the active profile can't be proven.
            $segAmq = "${tYel}amq:?$tRst"
        } else {
            $amqTxt = ""
            if ($amqId.Profile -and $amqId.Session) {
                # Dedup when profile == session — don't print it twice.
                if ($amqId.Profile -eq $amqId.Session) { $amqTxt = "amq:$($amqId.Session)" }
                else { $amqTxt = "amq:$($amqId.Profile)/$($amqId.Session)" }
            }
            elseif ($amqId.Session) { $amqTxt = "amq:$($amqId.Session)" }
            elseif ($amqId.Profile) { $amqTxt = "amq:$($amqId.Profile)" }
            if ($amqTxt) {
                if ($amqId.Handle) { $amqTxt += "@$($amqId.Handle)" }
                $segAmq = "$tYel$amqTxt$tRst"
            } else {
                $segAmq = "${tDim}amq:n/a$tRst"
            }
        }
    }

    # Model + effort (effort absent when the model doesn't support the param).
    # Effort abbreviated (low→L medium→M high→H xhigh→XH max→MAX), magenta (readable, not dim).
    $segModel = "$tCyn$model_short$tRst"
    if ($effort) {
        $effShort = switch ($effort) {
            'low' { 'L' } 'medium' { 'M' } 'high' { 'H' } 'xhigh' { 'XH' } 'max' { 'MAX' }
            default { $effort }
        }
        $segModel += " $tMag$effShort$tRst"
    }

    # Context remaining %, health-colored
    $rem = 100 - $percent
    if ($rem -lt 0) { $rem = 0 }
    $cc = if ($rem -le 20) { $tRed } elseif ($rem -le 40) { $tYel } else { $tGrn }
    $segCtx = "$cc$rem%$tRst"

    # 5h / 7d / Fable rate limits, health-colored
    $segRates = ""
    $rateParts = @()
    $rate5Parsed = 0.0
    if ($null -ne $rate_5h -and "$rate_5h" -ne "" -and [double]::TryParse("$rate_5h", [ref]$rate5Parsed)) {
        $r5 = [int][math]::Floor($rate5Parsed)
        $c5 = if ($r5 -ge 80) { $tRed } elseif ($r5 -ge 50) { $tYel } else { $tGrn }
        $rateParts += "${c5}5h:$r5%$reset5$tRst"
    }
    $rate7Parsed = 0.0
    if ($null -ne $rate_7d -and "$rate_7d" -ne "" -and [double]::TryParse("$rate_7d", [ref]$rate7Parsed)) {
        $r7 = [int][math]::Floor($rate7Parsed)
        $c7 = if ($r7 -ge 80) { $tRed } elseif ($r7 -ge 50) { $tYel } else { $tGrn }
        $rateParts += "${c7}7d:$r7%$reset7$tRst"
    }
    $rateFableParsed = 0.0
    if ($null -ne $rate_fable -and "$rate_fable" -ne "" -and [double]::TryParse("$rate_fable", [ref]$rateFableParsed)) {
        $rf = [int][math]::Floor($rateFableParsed)
        $cf = if ($rf -ge 80) { $tRed } elseif ($rf -ge 50) { $tYel } else { $tGrn }
        $rateParts += "${cf}Fable:$rf%$tRst"
    }
    $segRates = $rateParts -join " "

    # API cost (cents precision; skip $0 and when hidden). TryParse guards a
    # non-numeric/empty value from throwing on the cast (which would blank the line).
    $segCost = ""
    $costParsed = 0.0
    if (-not $env:CLAUDE_PULSE_HIDE_COST -and "$cost_usd" -ne "" -and
        [double]::TryParse("$cost_usd", [ref]$costParsed) -and $costParsed -gt 0) {
        $costStr = $costParsed.ToString('0.00')
        # Neutral color (default fg) — cost isn't a health signal.
        $segCost = "`$${costStr}"
    }

    # Alert: full text for a real alert; compact the idle daemon line to its glyph
    $segAlert = ""
    if ($alert_segment) {
        $a = $alert_segment -replace "^`n", ""
        if ($a -eq "${esc}[32m🟢 Alerts daemon ON${reset}") { $segAlert = "$tGrn🟢$tRst" }
        elseif ($a -eq "${esc}[90m🔕 Alerts daemon not running${reset}") { $segAlert = "$tDim🔕$tRst" }
        else { $segAlert = $a }
    }

    # NOTE: no update_badge segment here — OTA update notifications are a bash-only
    # feature (update.sh); the PowerShell statusline has never rendered them.
    $parts = @($segDir, $segGit, $segAmq, $segModel, $segCtx, $segRates, $duration, $segCost, $segAlert) | Where-Object { $_ }
    Write-Host (Join-PulseRow $parts " $tSep ")
    exit 0
}

# Output format: "🧠 [████░░] 72% · 🤖 Model · 💬 Topic · 🌿 branch 📁 /path"
$defaultRateParts = @()
foreach ($rateSpec in @(
    @{ Label = '5h'; Value = $rate_5h; Countdown = $reset5 },
    @{ Label = '7d'; Value = $rate_7d; Countdown = $reset7 },
    @{ Label = 'Fable'; Value = $rate_fable }
)) {
    $parsedRate = 0.0
    if ($null -ne $rateSpec.Value -and "$($rateSpec.Value)" -ne "" -and
        [double]::TryParse("$($rateSpec.Value)", [ref]$parsedRate)) {
        $roundedRate = [int][math]::Floor($parsedRate)
        $rateColor = if ($roundedRate -ge 80) { "${esc}[31m" } elseif ($roundedRate -ge 50) { "${esc}[33m" } else { "${esc}[32m" }
        $defaultRateParts += "$rateColor$($rateSpec.Label):$roundedRate%$($rateSpec.Countdown)$reset"
    }
}
$defaultRateSegment = ''
if ($defaultRateParts.Count -gt 0) {
    $defaultRateParts[0] = '⚡ ' + $defaultRateParts[0]
    $defaultRateSegment = "`n" + (Join-PulseRow $defaultRateParts ' · ')
}
$mainRow = "${color}🧠 $bar ${percent}%${reset} · 🤖 ${model_name} (${context_label})${name_segment}${pr_segment}${diff_segment} · 📁 ${cwd}"
if ($duration) { $mainRow += " · $duration" }
if ($wrapAt -gt 0) { $mainRow = Join-PulseRow ($mainRow -split ' · ') ' · ' }
Write-Host "${mainRow}${defaultRateSegment}${alert_segment}"

# Always exit success — a non-zero exit makes Claude Code render an empty statusline
exit 0
