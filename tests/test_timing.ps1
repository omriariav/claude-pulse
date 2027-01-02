# Test the checked-out script in a child of the same PowerShell edition.
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$scriptPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'claude-pulse.ps1'
$engine = (Get-Process -Id $PID).Path
$watch = [char]0x23F1
# Keep this test script ASCII for Windows PowerShell. Read the actual Hebrew fixture.
$flashTitles = (Get-Content (Join-Path $PSScriptRoot 'cat10-titles.json') -Raw -Encoding UTF8 | ConvertFrom-Json).flash
# The English text to expect for each Hebrew title, and its colour.
$titles = @(Get-Content (Join-Path $PSScriptRoot 'alert-titles.tsv') -Encoding UTF8 | ForEach-Object {
    $part = $_.Split([char]9); @{ Hebrew = $part[0]; English = $part[1]; Colour = $part[2] } })
$unknown = 'Home Front Command alert, check the app'
function Get-English($Title) {
    foreach ($row in $titles) { if ($row.Hebrew -ceq $Title) { return $row.English } }
    return $unknown
}
$hebrewTitle = $flashTitles[0]
$advanceTitle = $flashTitles[11]
$hebrewCity = -join [char[]](0x05DE, 0x05D8, 0x05D5, 0x05DC, 0x05D4)

function Test-StatusLine {
    param($Density, $Fields, [string[]]$Want, [string[]]$Absent, $Hide = '', $Width = 120,
        $State, $Filter, $Colour)
    $payload = @{
        cwd = 'fixture'
        model = @{ id = 'claude-opus-4-8' }
        context_window = @{ total_input_tokens = 56000; total_output_tokens = 0; context_window_size = 200000 }
        rate_limits = @{ five_hour = @{ used_percentage = 82.5 }; seven_day = @{ used_percentage = 50 } }
        cost = @{}
    }
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    switch ($Fields) {
        'bad' {
            $payload.rate_limits.five_hour.resets_at = 'bad'
            $payload.rate_limits.seven_day.resets_at = $now - 1
            $payload.cost.total_duration_ms = @(60000)
        }
        'transcript' {
            # The newest usage of this session, past a line that is not JSON.
            $payload.session_id = 's1'
            $payload.session_name = 'name'
            $payload.transcript_path = Join-Path $root 'transcript.jsonl'
            [IO.File]::WriteAllLines($payload.transcript_path, [string[]]@(
                '{"sessionId":"s1","message":{"usage":{"input_tokens":20000}}}',
                '{"sessionId":"s1","message":{"usage":{"input_tokens":1000,"cache_read_input_tokens":99000}}}',
                'not json "usage"',
                '{"sessionId":"s2","message":{"usage":{"input_tokens":150000}}}',
                '{"sessionId":"s1","message":{"content":[]}}'))
        }
        'threshold' { $payload.rate_limits.five_hour.used_percentage = 49 }
    }
    if ($Fields -in @('both', 'threshold', 'reset')) {
        # Aim inside the displayed minute/hour so process startup cannot move the boundary.
        $payload.rate_limits.five_hour.resets_at = $now + 4830
        $payload.rate_limits.seven_day.resets_at = $now + 188000
    }
    if ($Fields -in @('both', 'duration')) { $payload.cost.total_duration_ms = 4980000 }

    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $engine
    $info.Arguments = '-NoProfile -NonInteractive -Command "[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false); & $env:PULSE_TEST_SCRIPT; exit $LASTEXITCODE"'
    $info.UseShellExecute = $false
    $info.WorkingDirectory = $root
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8
    $envs = $info.EnvironmentVariables
    $envs['PULSE_TEST_SCRIPT'] = $scriptPath
    $envs['HOME'] = $root
    $envs['USERPROFILE'] = $root
    $envs['CLAUDE_PULSE_CACHE_DIR'] = Join-Path $root 'cache'
    $envs['CLAUDE_PULSE_DENSITY'] = $Density
    $envs['COLUMNS'] = "$Width"
    foreach ($key in 'RED_ALERT_CITIES','RED_ALERT_MODE','CLAUDE_PULSE_WRAP','CLAUDE_PULSE_HIDE_RESET',
        'CLAUDE_PULSE_HIDE_DURATION','CLAUDE_PULSE_DEBUG_RATE_LIMITS','CLAUDE_PULSE_DEBUG_RATE_LIMITS_FILE') {
        $envs.Remove($key)
    }
    if ($Fields -like 'alert-*') {
        $envs['RED_ALERT_MODE'] = 'all'
        $envs['RED_ALERT_STATE_DIR'] = $root
        $row = @{ cat = $Fields.Substring(6); title = 'Original title'; cities = @('Fixture')
                  cleared_unix = $now - 25; last_seen_unix = $now - 25; display_until_unix = 0 }
        if ($row.cat -eq 'hebrew') {
            $row.cat = '10'
            $row.title = $hebrewTitle
        }
        if ($row.cat -eq 'advance') {
            $row.cat = '14'
            $row.title = $advanceTitle
        }
        if ($row.cat -eq 'extended') {
            $row.cat = '14'
            $row.title = "$advanceTitle extra"
        }
        if ($row.cat -in 'paired','untranslated') {
            $envs['RED_ALERT_MODE'] = 'normal'
            $envs['RED_ALERT_CITIES'] = $hebrewCity
            $row.cities = @('Elsewhere', $hebrewCity)
            if ($row.cat -eq 'paired') { $row.cities_en = @('Other', 'Metula') }
            $row.cat = '1'
        }
        if ($row.cat -eq 'control') {
            $row.cat = '1'
            $row.cities = @("Haifa$([char]27)[2KWest", "Tel$([char]10)Aviv")
        }
        if ($row.cat -eq 'outage') {
            $row.cat = '13'
            Set-Content (Join-Path $root 'red_alert_daemon.pid') "$PID" -Encoding ascii
            Set-Content (Join-Path $root 'feed_status') "$PID $($now - 60) ok" -Encoding ascii
        }
        if ($row.cat -eq 'nested') {
            $row.cat = '1'
            $envs['RED_ALERT_MODE'] = 'normal'
            $envs['RED_ALERT_CITIES'] = 'Haifa'
            $row.pre_alert = @{cat = '14'; title = 'Fixture notice'; cities = @(); display_until_unix = $now + 60}
        }
        if ($row.cat -eq 'startup') {
            $row.cat = '13'
            $payload.Remove('context_window')
        }
        if ($row.cat -eq 'infiltration') {
            $row.concurrent = @(@{cat = '1'; cities = @('Second'); display_until_unix = $now + 60})
        }
        if ($row.cat -eq '999') { $row.cities = @() }
        # Match the daemon's BOM-less UTF-8 state even in Windows PowerShell 5.1.
        [IO.File]::WriteAllText((Join-Path $root 'red_alert_state.json'), ($row | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
    }
    if ($State) {
        # A complete saved state, for one city filter or for everyone.
        $envs['RED_ALERT_STATE_DIR'] = $root
        if ($Filter) { $envs['RED_ALERT_CITIES'] = $Filter } else { $envs['RED_ALERT_MODE'] = 'all' }
        [IO.File]::WriteAllText((Join-Path $root 'red_alert_state.json'), ($State | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
    }
    if ($Fields -like 'feed-*') {
        $envs['RED_ALERT_MODE'] = 'all'
        $envs['RED_ALERT_STATE_DIR'] = $root
        Set-Content (Join-Path $root 'red_alert_daemon.pid') "$PID" -Encoding ascii
        $stamp = if ($Fields -eq 'feed-ok') { $now } else { $now - 31 }
        $mode = if ($Fields -eq 'feed-mock') { 'mock' } else { 'ok' }
        Set-Content (Join-Path $root 'feed_status') "$PID $stamp $mode" -Encoding ascii
    }
    if ($Hide) { $envs["CLAUDE_PULSE_HIDE_$Hide"] = '1' }
    if ($Fields -eq 'debug') {
        $envs['CLAUDE_PULSE_DEBUG_RATE_LIMITS'] = '1'
        $envs['CLAUDE_PULSE_DEBUG_RATE_LIMITS_FILE'] = 'debug.json'
    }

    $proc = [Diagnostics.Process]::Start($info)
    try {
        $stderr = $proc.StandardError.ReadToEndAsync()
        $proc.StandardInput.WriteLine(($payload | ConvertTo-Json -Depth 5 -Compress))
        $proc.StandardInput.Close()
        $raw = $proc.StandardOutput.ReadToEnd().TrimEnd()
        $text = $raw -replace '\x1b\[[0-9;]*m', ''
        $proc.WaitForExit()
        $case = "$Density $Fields $Hide $Width"
        if ($proc.ExitCode -ne 0 -or $stderr.Result) { throw "$case exit $($proc.ExitCode) $($stderr.Result)" }
        foreach ($part in $Want) { if (-not $text.Contains($part)) { throw "$case missing $part in $text" } }
        foreach ($part in $Absent) { if ($text.Contains($part)) { throw "$case unexpected $part in $text" } }
        if ($text -match '[\u0590-\u05FF\uFB1D-\uFB4F]') { throw "$case shows Hebrew: $text" }
        if ($Colour) {
            # The backgrounds in the order they appear.
            $seen = @([regex]::Matches($raw, '\x1b\[(41;97|43;30)m') | ForEach-Object { if ($_.Groups[1].Value -eq '43;30') { 'yellow' } else { 'red' } }) -join ','
            if (-not $seen) { $seen = 'none' }
            if ($seen -ne $Colour) { throw "$case is $seen, not $Colour, in $text" }
        }
        if ($Width -eq 47) {
            if ($text -notmatch "\n") { throw "$case did not wrap" }
            foreach ($line in ($text -split '\r?\n')) {
                if ($line.Length -gt 43) { throw "$case too wide $line" }
            }
        }
        if ($Fields -eq 'debug') {
            $debugFile = Join-Path $root 'debug.json'
            $capture = Get-Content -LiteralPath $debugFile -Raw | ConvertFrom-Json
            if (($capture.rate_limit_keys -join ',') -ne 'five_hour,seven_day') {
                throw "Unexpected rate limit keys in $debugFile"
            }
        }
        Write-Host "PASS $case"
    } finally { $proc.Dispose() }
}

try {
    [void][IO.Directory]::CreateDirectory((Join-Path $root 'fixture'))
    $labels = @{
        '1' = 'MISSILES'; '2' = 'ALERT'; '3' = 'EARTHQUAKE'; '4' = 'RADIOLOGICAL'
        '5' = 'TSUNAMI'; '6' = 'UAV'; '7' = 'HAZARDOUS MATERIALS'; '8' = 'ALERT'
        '10' = 'ALERT'; '14' = 'ALERT'; '999' = 'ALERT'
    }
    foreach ($drill in (101..107) + @(110,113)) { $labels["$drill"] = 'DRILL' }
    foreach ($cat in $labels.Keys) {
        $absent = @('ALL CLEAR')
        if ($cat -eq '14') { $absent += 'PRE-ALERT' }
        Test-StatusLine 'heavy' "alert-$cat" @("$($labels[$cat]) $([char]0xB7) $unknown") $absent
    }
    Test-StatusLine 'minimal' 'alert-hebrew' @(Get-English $hebrewTitle) @('PRE-ALERT','ALL CLEAR')
    Test-StatusLine 'minimal' 'alert-advance' @("PRE-ALERT $([char]0xB7) $(Get-English $advanceTitle)") @('ALL CLEAR')
    Test-StatusLine 'minimal' 'alert-extended' @("ALERT $([char]0xB7) $unknown") @('PRE-ALERT','ALL CLEAR')
    Test-StatusLine 'minimal' 'alert-paired' @("MISSILES $([char]0xB7) Metula") @('Other','Elsewhere')
    Test-StatusLine 'minimal' 'alert-untranslated' @("MISSILES $([char]0xB7) 1 area, check the app") @('Elsewhere')
    Test-StatusLine 'heavy' 'alert-nested' @($unknown) @('MISSILES','daemon ON','PRE-ALERT')
    Test-StatusLine 'heavy' 'alert-startup' @('Transcript not found','INFILTRATION') @('ALL CLEAR')
    Test-StatusLine 'heavy' 'alert-infiltration' @('INFILTRATION','MISSILES','Second') @('ALL CLEAR')
    # "Move near a protected space" is yellow, every other official title is red.
    # Fixture order: the threat form, then the two plain forms.
    $until = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + 600
    for ($i = 0; $i -lt $flashTitles.Count; $i++) {
        $colour = if ($i -in 0, 22, 23) { 'yellow' } else { 'red' }
        $label = if ($i -in 10, 11) { 'PRE-ALERT' } elseif ($colour -eq 'yellow') { '' } else { 'ALERT' }
        $cat = if ($label -eq 'PRE-ALERT') { '14' } else { '10' }
        Test-StatusLine 'minimal' "flash-$i" @((Get-English $flashTitles[$i]), $label) @('ALL CLEAR') -Colour $colour -State @{
            cat = $cat; title = $flashTitles[$i]; cities = @('Haifa'); display_until_unix = $until }
    }
    $near = @{ cat = '10'; title = $flashTitles[0]; cities = @('Haifa','Tel Aviv - Across the Yarkon'); display_until_unix = $until }
    $nearText = Get-English $near.title
    $missile = @{ cat = '1'; title = ''; cities = @('Haifa'); display_until_unix = $until }
    $past = @{ cat = '1'; title = ''; cities = @('Haifa'); display_until_unix = 1 }
    $nested = @{ cat = '14'; title = $flashTitles[0]; cities = @('Haifa'); display_until_unix = $until }
    foreach ($density in 'minimal','regular','heavy','taboola') {
        Test-StatusLine $density 'near' @("$nearText $([char]0xB7) Tel Aviv - Across the Yarkon") @('Haifa','ALERT','MISSILES') -Filter 'Tel Aviv' -Colour yellow -State $near
        Test-StatusLine $density 'near-elsewhere' @() @($nearText) -Filter Eilat -Colour none -State $near
        foreach ($pair in @(@($near, $missile), @($missile, $near))) {
            $both = $pair[0].Clone(); $both.concurrent = @($pair[1])
            Test-StatusLine $density 'near-and-missile' @('MISSILES') @($nearText) -Filter Haifa -Colour red -State $both
            Test-StatusLine $density 'near-and-missile-all' @('MISSILES','Across the Yarkon') @() -Colour 'red,yellow' -State $both
        }
        foreach ($pair in @(@($near, $past), @($past, $near))) {
            $both = $pair[0].Clone(); $both.concurrent = @($pair[1])
            Test-StatusLine $density 'near-after-missile' @($nearText) @('MISSILES') -Filter Haifa -Colour yellow -State $both
        }
        # State saved by 3.7.x: as the main warning, or nested in another one.
        Test-StatusLine $density 'near-old' @("$nearText $([char]0xB7) Haifa") @('ALERT') -Filter Haifa -Colour yellow -State $nested
        Test-StatusLine $density 'near-old-elsewhere' @() @($nearText) -Filter Eilat -Colour none -State $nested
        $old = $past.Clone(); $old.pre_alert = $nested
        Test-StatusLine $density 'near-nested' @("$nearText $([char]0xB7) Haifa") @('ALERT') -Filter Haifa -Colour yellow -State $old
        $old = $missile.Clone(); $old.pre_alert = $nested
        Test-StatusLine $density 'near-nested-missile' @('MISSILES') @($nearText) -Filter Haifa -Colour red -State $old
    }
    foreach ($case in @(@('1', $flashTitles[23]), @('999', $flashTitles[23]), @('10', "$($flashTitles[23])!"),
        @('10', "$($flashTitles[23]) - $($flashTitles[16])"), @('10', "$($flashTitles[16]) - $($flashTitles[23])"))) {
        Test-StatusLine 'minimal' 'not-near' @() @('ALL CLEAR') -Colour red -State @{
            cat = $case[0]; title = $case[1]; cities = @('Haifa'); display_until_unix = $until }
    }
    $drill = $near.Clone(); $drill.concurrent = @(@{ cat = '101'; title = ''; cities = @('Haifa'); display_until_unix = $until })
    Test-StatusLine 'heavy' 'near-and-drill' @('DRILL', $nearText) @() -Filter Haifa -Colour 'red,yellow' -State $drill
    # The status line is English only. Many warnings in one state keep this fast.
    for ($i = 0; $i -lt $titles.Count; $i += 20) {
        $rows = @($titles[$i..([math]::Min($i + 19, $titles.Count - 1))])
        # Yellow instructions come last, and only for a city without a red one.
        $rows = @($rows | Where-Object { $_.Colour -ne 'yellow' -or $_.English -match '^(Alerts expected|Preliminary)' })
        $want = @($rows | ForEach-Object { "$($_.English) $([char]0xB7) Haifa" })
        $state = @{ cat = '1'; title = $rows[0].Hebrew; cities = @('Haifa'); display_until_unix = $until }
        $state.concurrent = @($rows | Select-Object -Skip 1 | ForEach-Object {
            @{ cat = '1'; title = $_.Hebrew; cities = @('Haifa'); display_until_unix = $until } })
        Test-StatusLine 'heavy' "titles-$i" $want @('ALL CLEAR', $unknown) -State $state
    }
    # The same table in both status lines.
    $source = @{}
    foreach ($name in 'claude-pulse','claude-pulse.ps1') {
        $file = Get-Content (Join-Path (Split-Path -Parent $PSScriptRoot) $name) -Encoding UTF8
        $source[$name] = @($file | Where-Object { $_ -match '^[\u05D0-\u05EA][^|]*\|[ -{}~]+\|(threat|do|place|title)$' })
    }
    if ($source['claude-pulse'].Count -ne 110) { throw 'Title table not found' }
    if (($source['claude-pulse'] -join "`n") -cne ($source['claude-pulse.ps1'] -join "`n")) { throw 'Title tables differ' }
    # First instructions as real alerts: type, label, line in alert-titles.tsv.
    foreach ($case in @(@('1','MISSILES','Rocket and missile fire: enter the protected space'),
        @('6','UAV','Hostile aircraft intrusion: enter the protected space now'),
        @('3','EARTHQUAKE','Earthquake: go out to an open area'),
        @('5','TSUNAMI','Fear of tsunami: move away from the beach now'),
        @('7','HAZARDOUS MATERIALS','Hazardous materials event: seclude indoors immediately'),
        @('10','ALERT','Enter the protected space now'),
        @('101','DRILL','Rocket and missile fire drill'))) {
        foreach ($row in @($titles | Where-Object { $_.English -ceq $case[2] })) {
            # Another dash and a double space must not hide the instruction.
            foreach ($title in $row.Hebrew, $row.Hebrew.Replace(' - ', "  $([char]0x2013) ")) {
                Test-StatusLine 'regular' "first-$($case[0])" @("$($case[1]) $([char]0xB7) $($case[2]) $([char]0xB7) Haifa") @() -Filter Haifa -Colour red -State @{
                    cat = $case[0]; title = $title; cities = @('Haifa'); display_until_unix = $until }
            }
        }
    }
    # Cities without an English name are counted, never shown and never dropped.
    $dot = [char]0xB7
    $telAviv = "$([string]::Join('', [char[]](0x05EA,0x05DC,0x20,0x05D0,0x05D1,0x05D9,0x05D1))) 1"
    foreach ($case in @(
        @($null, @($hebrewCity), "MISSILES $dot 1 area, check the app"),
        @($null, @($hebrewCity, 'Haifa', $telAviv), "MISSILES $dot Haifa $dot +2 areas, check the app"),
        @($null, @($hebrewCity, 'a', 'b', 'c', 'd'), "$dot +1 area, check the app"),
        @($hebrewCity, @($hebrewCity, 'Haifa'), "MISSILES $dot 1 area, check the app"),
        @('Tel Aviv', @($telAviv, 'Haifa'), "MISSILES $dot Tel Aviv"),
        @("haifa, tel aviv", @($telAviv, 'Haifa'), "MISSILES $dot Haifa $dot tel aviv"))) {
        Test-StatusLine 'minimal' 'cities' @($case[2]) @() -Filter $case[0] -Colour red -State @{
            cat = '1'; title = ''; cities = $case[1]; display_until_unix = $until }
        $yellow = @{ cat = '10'; title = $flashTitles[0]; cities = $case[1]; display_until_unix = $until }
        Test-StatusLine 'minimal' 'cities-near' @($case[2].Replace('MISSILES', $nearText)) @() -Filter $case[0] -Colour yellow -State $yellow
    }
    # An empty name in the filter must not match every city. Same as in Bash.
    $far = @{ cat = '1'; title = ''; cities = @('Haifa'); display_until_unix = $until }
    foreach ($filter in 'Eilat,', ',Eilat', 'Eilat,,Acre', 'Eilat, ,Acre', ',', ' , ') {
        Test-StatusLine 'minimal' "filter[$filter]" @() @('MISSILES','Haifa') -Filter $filter -Colour none -State $far
    }
    foreach ($filter in 'Haifa,', ',,haifa') {
        Test-StatusLine 'minimal' "filter[$filter]" @("MISSILES $dot Haifa") @() -Filter $filter -Colour red -State $far
    }
    $far.cities = @()
    Test-StatusLine 'minimal' 'filter-no-city' @('MISSILES') @() -Filter ',' -Colour red -State $far
    Remove-Item (Join-Path $root 'red_alert_state.json')
    $five = '5h:82% (1h20m)'
    $seven = '7d:50% (2d4h)'
    foreach ($density in 'minimal','regular','heavy','taboola') {
        Test-StatusLine $density 'alert-outage' @('INFILTRATION','Alerts feed stale') @('ALL CLEAR','daemon ON')
        Test-StatusLine $density 'alert-13' @('INFILTRATION') @('ALL CLEAR')
        Test-StatusLine $density 'alert-control' @("Haifa [2KWest $([char]0xB7) Tel Aviv") @("$([char]27)[2K")
        Remove-Item (Join-Path $root 'red_alert_state.json')
        Test-StatusLine $density 'feed-stale' @('Alerts feed stale') @('daemon ON')
        Test-StatusLine $density 'feed-mock' @('TEST alerts') @('feed','daemon ON')
        Test-StatusLine $density 'feed-ok' @([char]::ConvertFromUtf32(0x1F7E2)) @('feed stale')
        $compact = $density -in @('minimal','taboola')
        $time = if ($compact) { '1h23m' } else { "$watch 1h23m" }
        $absent = @()
        if ($compact) { $absent += "$watch" }
        Test-StatusLine $density both @($five, $seven, $time) $absent
    }
    Test-StatusLine taboola both @($five, $seven, '1h23m') @() -Width 47
    Test-StatusLine taboola threshold @('5h:49%', $seven) @('5h:49% (')
    foreach ($fields in 'missing','bad') {
        Test-StatusLine regular $fields @('5h:82%', '7d:50%', 'Opus 4.8') @('% (', "$watch")
    }
    Test-StatusLine heavy duration @("$watch 1h23m", '5h:82%') @('% (')
    Test-StatusLine heavy reset @($five, $seven) @("$watch")
    Test-StatusLine regular both @("$watch 1h23m", '7d:50%') @('% (') -Hide RESET
    Test-StatusLine regular both @($five, $seven) @("$watch", '1h23m') -Hide DURATION
    Test-StatusLine heavy transcript @(' 50% ') @()
    Test-StatusLine regular debug @('5h:82%') @()
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
