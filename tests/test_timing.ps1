# Test the checked-out script in a child of the same PowerShell edition.
$ErrorActionPreference = 'Stop'
$root = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$scriptPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'claude-pulse.ps1'
$engine = (Get-Process -Id $PID).Path
$watch = [char]0x23F1
# Keep this test script ASCII for Windows PowerShell. Read the actual Hebrew fixture.
$flashTitles = (Get-Content (Join-Path $PSScriptRoot 'cat10-titles.json') -Raw -Encoding UTF8 | ConvertFrom-Json).flash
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
        Test-StatusLine 'heavy' "alert-$cat" @($labels[$cat], 'Original title') $absent
    }
    Test-StatusLine 'minimal' 'alert-hebrew' @($hebrewTitle) @('PRE-ALERT','ALL CLEAR')
    Test-StatusLine 'minimal' 'alert-advance' @("PRE-ALERT $([char]0xB7) $advanceTitle") @('ALL CLEAR')
    Test-StatusLine 'minimal' 'alert-extended' @("ALERT $([char]0xB7) $advanceTitle extra") @('PRE-ALERT','ALL CLEAR')
    Test-StatusLine 'minimal' 'alert-paired' @("MISSILES $([char]0xB7) Metula") @('Other','Elsewhere')
    Test-StatusLine 'minimal' 'alert-untranslated' @("MISSILES $([char]0xB7) $hebrewCity") @('Elsewhere')
    Test-StatusLine 'heavy' 'alert-nested' @('Fixture notice') @('MISSILES','daemon ON','PRE-ALERT')
    Test-StatusLine 'heavy' 'alert-startup' @('Transcript not found','INFILTRATION') @('ALL CLEAR')
    Test-StatusLine 'heavy' 'alert-infiltration' @('INFILTRATION','MISSILES','Second') @('ALL CLEAR')
    # "Move near a protected space" is yellow, every other official title is red.
    # Fixture order: the threat form, then the two plain forms.
    $until = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() + 600
    for ($i = 0; $i -lt $flashTitles.Count; $i++) {
        $colour = if ($i -in 0, 22, 23) { 'yellow' } else { 'red' }
        $label = if ($i -in 10, 11) { 'PRE-ALERT' } elseif ($colour -eq 'yellow') { '' } else { 'ALERT' }
        $cat = if ($label -eq 'PRE-ALERT') { '14' } else { '10' }
        Test-StatusLine 'minimal' "flash-$i" @($flashTitles[$i], $label) @('ALL CLEAR') -Colour $colour -State @{
            cat = $cat; title = $flashTitles[$i]; cities = @('Haifa'); display_until_unix = $until }
    }
    $near = @{ cat = '10'; title = $flashTitles[0]; cities = @('Haifa','Tel Aviv - Across the Yarkon'); display_until_unix = $until }
    $missile = @{ cat = '1'; title = ''; cities = @('Haifa'); display_until_unix = $until }
    $past = @{ cat = '1'; title = ''; cities = @('Haifa'); display_until_unix = 1 }
    $nested = @{ cat = '14'; title = $flashTitles[0]; cities = @('Haifa'); display_until_unix = $until }
    foreach ($density in 'minimal','regular','heavy','taboola') {
        Test-StatusLine $density 'near' @("$($near.title) $([char]0xB7) Tel Aviv - Across the Yarkon") @('Haifa','ALERT','MISSILES') -Filter 'Tel Aviv' -Colour yellow -State $near
        Test-StatusLine $density 'near-elsewhere' @() @($near.title) -Filter Eilat -Colour none -State $near
        foreach ($pair in @(@($near, $missile), @($missile, $near))) {
            $both = $pair[0].Clone(); $both.concurrent = @($pair[1])
            Test-StatusLine $density 'near-and-missile' @('MISSILES') @($near.title) -Filter Haifa -Colour red -State $both
            Test-StatusLine $density 'near-and-missile-all' @('MISSILES','Across the Yarkon') @() -Colour 'red,yellow' -State $both
        }
        foreach ($pair in @(@($near, $past), @($past, $near))) {
            $both = $pair[0].Clone(); $both.concurrent = @($pair[1])
            Test-StatusLine $density 'near-after-missile' @($near.title) @('MISSILES') -Filter Haifa -Colour yellow -State $both
        }
        # State saved by 3.7.x: as the main warning, or nested in another one.
        Test-StatusLine $density 'near-old' @("$($near.title) $([char]0xB7) Haifa") @('ALERT') -Filter Haifa -Colour yellow -State $nested
        Test-StatusLine $density 'near-old-elsewhere' @() @($near.title) -Filter Eilat -Colour none -State $nested
        $old = $past.Clone(); $old.pre_alert = $nested
        Test-StatusLine $density 'near-nested' @("$($near.title) $([char]0xB7) Haifa") @('ALERT') -Filter Haifa -Colour yellow -State $old
        $old = $missile.Clone(); $old.pre_alert = $nested
        Test-StatusLine $density 'near-nested-missile' @('MISSILES') @($near.title) -Filter Haifa -Colour red -State $old
    }
    foreach ($case in @(@('1', $flashTitles[23]), @('999', $flashTitles[23]), @('10', "$($flashTitles[23])!"),
        @('10', "$($flashTitles[23]) - $($flashTitles[16])"), @('10', "$($flashTitles[16]) - $($flashTitles[23])"))) {
        Test-StatusLine 'minimal' 'not-near' @() @('ALL CLEAR') -Colour red -State @{
            cat = $case[0]; title = $case[1]; cities = @('Haifa'); display_until_unix = $until }
    }
    $drill = $near.Clone(); $drill.concurrent = @(@{ cat = '101'; title = ''; cities = @('Haifa'); display_until_unix = $until })
    Test-StatusLine 'heavy' 'near-and-drill' @('DRILL', $near.title) @() -Filter Haifa -Colour 'red,yellow' -State $drill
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
    Test-StatusLine regular debug @('5h:82%') @()
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force
}
