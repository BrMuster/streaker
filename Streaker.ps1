# Streaker
# Opens Discord, then each chosen Steam game for a set number of seconds (one at a time),
# then closes Discord. Each step is written to streak_log.txt.
#   No arguments  -> opens the window (pick games, Start now, daily schedule)
#   -Run          -> runs the routine with no window (what the daily schedule uses)
#   -Check        -> prints the games it can see and the settings, then exits
# Stored next to this file: settings.json (games, seconds per game, schedule time) and streak_log.txt.

param(
    [switch]$Run,
    [switch]$Check,
    [string]$SettingsPath
)

$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$ScriptPath = $MyInvocation.MyCommand.Path
$SettingsFile = if ($SettingsPath) { $SettingsPath } else { Join-Path $Here 'settings.json' }
$LogFile = Join-Path $Here 'streak_log.txt'
$RunIdFile = Join-Path $env:TEMP 'streaker_run.pid'   # process id of the run going now
$MutexName = 'Local\StreakerRoutine'
$TaskName = 'Streaker daily'

# ---------------------------------------------------------------- settings

function Get-Settings {
    $s = [ordered]@{
        games        = @()
        seconds      = 300
        scheduleTime = '09:00'
        theme        = 'Dark'
        textSize     = 'Normal'
        webhookUrl   = ''
    }
    if (Test-Path $SettingsFile) {
        $j = Get-Content $SettingsFile -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $j.PSObject.Properties) { $s[$p.Name] = $p.Value }
        # older settings stored whole minutes; turn them into seconds
        if (-not $j.PSObject.Properties['seconds'] -and $j.PSObject.Properties['minutes']) {
            $s.seconds = [int]([double]$j.minutes * 60)
        }
    }
    $s.Remove('minutes')
    $s.seconds = [math]::Max(5, [int]$s.seconds)
    $s.games = @($s.games | Where-Object { $_ })
    return $s
}

function Save-Settings($s) {
    ($s | ConvertTo-Json -Depth 5) | Set-Content $SettingsFile -Encoding UTF8
}

# ---------------------------------------------------------------- steam

function Get-SteamGames {
    $steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue).SteamPath
    if (-not $steam) { return @() }
    $libs = @($steam)
    $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
    if (Test-Path $vdf) {
        $libs += Select-String -Path $vdf -Pattern '"path"\s+"([^"]+)"' |
            ForEach-Object { $_.Matches[0].Groups[1].Value -replace '\\\\', '\' }
    }
    $seen = @{}
    $list = foreach ($lib in $libs) {
        $apps = Join-Path $lib 'steamapps'
        Get-ChildItem $apps -Filter 'appmanifest_*.acf' -ErrorAction SilentlyContinue | ForEach-Object {
            $t = Get-Content $_.FullName -Raw -Encoding UTF8
            $id = [regex]::Match($t, '"appid"\s+"(\d+)"').Groups[1].Value
            $name = [regex]::Match($t, '"name"\s+"([^"]+)"').Groups[1].Value.Trim()
            $dir = [regex]::Match($t, '"installdir"\s+"([^"]+)"').Groups[1].Value
            if (-not $id -or $seen[$id]) { return }
            $seen[$id] = $true
            if ($name -match 'Soundtrack|Official Score|Redistributable') { return }
            [pscustomobject]@{
                id   = $id
                name = $name
                dir  = [IO.Path]::GetFullPath((Join-Path $apps "common\$dir"))
            }
        }
    }
    return @($list | Sort-Object name)
}

function Get-GameProcesses($dir) {
    $prefix = $dir.TrimEnd('\') + '\'
    @(Get-Process | Where-Object {
        $p = $null
        try { $p = $_.Path } catch { }
        $p -and $p.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)
    })
}

# ---------------------------------------------------------------- routine

function Format-Duration([int]$sec) {
    if ($sec -ge 60 -and $sec % 60 -eq 0) { return "$($sec / 60) min" }
    return "$sec sec"
}

function Write-Log($msg) {
    $line = '{0:yyyy-MM-dd HH:mm:ss}  {1}' -f (Get-Date), $msg
    # The window reads this file every second to show it; if a write lands at that moment Windows refuses it.
    # Try again for a few seconds, and never let a log line stop the run.
    for ($try = 0; $try -lt 25; $try++) {
        try { Add-Content -Path $LogFile -Value $line -Encoding UTF8 -ErrorAction Stop; break }
        catch { Start-Sleep -Milliseconds 200 }
    }
    try { Write-Host $line } catch { }
}

$WebhookPattern = '^https://(?:canary\.|ptb\.)?discord(?:app)?\.com/api/webhooks/\d+/[\w-]+/?$'

function Send-DiscordAlert($url, $text) {
    if ($url -notmatch $WebhookPattern) { throw 'That is not a Discord webhook link' }
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $body = @{ username = 'Streaker'; content = $text; allowed_mentions = @{ parse = @() } } | ConvertTo-Json -Compress -Depth 4
    Invoke-RestMethod -Uri $url -Method Post -ContentType 'application/json; charset=utf-8' `
        -Body ([Text.Encoding]::UTF8.GetBytes($body)) -TimeoutSec 20 | Out-Null
}

function Close-Game($game) {
    $procs = Get-GameProcesses $game.dir
    foreach ($p in $procs) { try { [void]$p.CloseMainWindow() } catch { } }
    $deadline = (Get-Date).AddSeconds(20)
    while ((Get-Date) -lt $deadline -and (Get-GameProcesses $game.dir).Count) { Start-Sleep 2 }
    $left = Get-GameProcesses $game.dir
    if ($left.Count) {
        $left | ForEach-Object { try { Stop-Process -Id $_.Id -Force } catch { } }
        Write-Log "  $($game.name) did not close by itself, forced it closed"
        # Some games (CivIdle) start a hidden helper as they are forced closed, and Windows won't tell its path;
        # find leftovers by their command line instead, so Steam doesn't still think the game is running
        $dirText = $game.dir.TrimEnd('\') + '\'
        for ($sweep = 0; $sweep -lt 2; $sweep++) {
            Start-Sleep 3
            try {
                Get-CimInstance Win32_Process -ErrorAction Stop |
                    Where-Object { $_.CommandLine -and $_.CommandLine.IndexOf($dirText, [StringComparison]::OrdinalIgnoreCase) -ge 0 } |
                    ForEach-Object { try { Stop-Process -Id $_.ProcessId -Force -ErrorAction Stop } catch { } }
            } catch { }
        }
    }
}

function Invoke-Routine {
    $mutex = New-Object Threading.Mutex($false, $MutexName)
    if (-not $mutex.WaitOne(0)) { Write-Log 'A run is already going, this one was skipped'; return }
    try { Set-Content $RunIdFile $PID -Encoding ASCII } catch { }
    $s = Get-Settings
    $results = New-Object Collections.Generic.List[string]
    $started = Get-Date
    $failed = $null
    try {
        Write-Log '=== Run started ==='
        $update = Join-Path $env:LOCALAPPDATA 'Discord\Update.exe'
        if (Test-Path $update) {
            Start-Process $update -ArgumentList '--processStart', 'Discord.exe'
            Write-Log 'Opened Discord'
            $results.Add('Discord: opened')
            Start-Sleep -Seconds 20
        } else {
            Write-Log 'Discord is not installed where expected'
            $results.Add('Discord: not found')
        }

        if (-not $s.games.Count) { Write-Log 'No games are in the routine' }
        $seconds = [int]$s.seconds
        $howLong = Format-Duration $seconds
        foreach ($g in $s.games) {
            Write-Log "Opening $($g.name)"
            Start-Process "steam://rungameid/$($g.id)"
            $deadline = (Get-Date).AddMinutes(3)
            $running = @()
            while ((Get-Date) -lt $deadline) {
                $running = Get-GameProcesses $g.dir
                if ($running.Count) { break }
                Start-Sleep 5
            }
            if (-not $running.Count) {
                Write-Log "  $($g.name) did not show up within 3 minutes, moving on"
                $results.Add("$($g.name): did not start (it may use its own launcher)")
                continue
            }
            Write-Log "  $($g.name) is running, waiting $howLong"
            Start-Sleep -Seconds $seconds
            Close-Game $g
            Write-Log "  Closed $($g.name)"
            $results.Add("$($g.name): ran $howLong, closed")
            Start-Sleep -Seconds 10   # let Steam finish syncing before the next game
        }

        if (Get-Process -Name Discord -ErrorAction SilentlyContinue) {
            for ($try = 0; $try -lt 5 -and (Get-Process -Name Discord -ErrorAction SilentlyContinue); $try++) {
                Get-Process -Name Discord -ErrorAction SilentlyContinue |
                    ForEach-Object { try { Stop-Process -Id $_.Id -Force } catch { } }
                Start-Sleep 3
            }
            if (Get-Process -Name Discord -ErrorAction SilentlyContinue) {
                Write-Log 'Discord would not close'
                $results.Add('Discord: would not close')
            } else {
                Write-Log 'Closed Discord'
                $results.Add('Discord: closed')
            }
        }
    } catch {
        $failed = $_.Exception.Message
        Write-Log "Run stopped with an error: $failed"
    }

    $mins = [math]::Round(((Get-Date) - $started).TotalMinutes, 1)
    Write-Log "Summary: $($results -join '; ')"
    if ($s.webhookUrl) {
        $dot = [char]0x2022
        if ($failed) {
            $text = [char]::ConvertFromUtf32(0x26A0) + " **Streak run stopped** after $mins min`n$failed"
        } else {
            $text = [char]::ConvertFromUtf32(0x1F525) + " **Streak run done** ($mins min)"
        }
        $text += "`n" + (($results | ForEach-Object { "$dot $_" }) -join "`n")
        try { Send-DiscordAlert $s.webhookUrl $text; Write-Log 'Sent the Discord alert' }
        catch { Write-Log "Discord alert failed: $($_.Exception.Message)" }
    }
    Write-Log "=== Run finished ($mins min) ==="
    Remove-Item $RunIdFile -ErrorAction SilentlyContinue
    $mutex.ReleaseMutex()
}

# ---------------------------------------------------------------- schedule

function Get-ScheduleText {
    $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if (-not $t) { return 'Daily run is off' }
    $when = ([datetime]$t.Triggers[0].StartBoundary).ToString('h:mm tt')
    if ($t.State -eq 'Disabled') { return "Daily run is paused ($when)" }
    return "Daily run is ON at $when"
}

function Set-Schedule([datetime]$time) {
    $arg = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ScriptPath`" -Run"
    $action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $arg -WorkingDirectory $Here
    $trigger = New-ScheduledTaskTrigger -Daily -At $time
    $set = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 8) `
        -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    $who = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $set `
        -Principal $who -Description 'Opens Discord and Steam games one at a time, then closes them. Made by Streaker.ps1' -Force | Out-Null
}

function Remove-Schedule {
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    }
}

# ---------------------------------------------------------------- modes

if ($Check) {
    $games = Get-SteamGames
    "Steam games found: $($games.Count)"
    $games | Select-Object -First 5 | ForEach-Object { "  $($_.id)  $($_.name)  ->  $($_.dir)" }
    "Settings file: $SettingsFile"
    "Schedule: $(Get-ScheduleText)"
    return
}

if ($Run) { Invoke-Routine; return }

# ---------------------------------------------------------------- window

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

$settings = Get-Settings
$allGames = Get-SteamGames
$byName = @{}
foreach ($g in $allGames) { $byName[$g.name] = $g }
foreach ($g in $settings.games) { if (-not $byName[$g.name]) { $byName[$g.name] = $g } }

Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class GRNative {
    [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr h, int attr, ref int val, int size);
    [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)] public static extern int SetWindowTheme(IntPtr h, string app, string idList);
}
'@

# Text size: the whole window is scaled to fit the text, but never bigger than the screen.
$TextSizes = [ordered]@{ 'Small' = 9; 'Normal' = 10; 'Large' = 11; 'Extra large' = 12 }
if (-not $TextSizes.Contains([string]$settings.textSize)) { $settings.textSize = 'Normal' }
$wa = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$k = [math]::Min($TextSizes[$settings.textSize] / 9.0, [math]::Min(($wa.Height - 60) / 704.0, ($wa.Width - 40) / 830.0))
$fontPt = [single](9 * $k)

function New-Ctl($type, $x, $y, $w, $h, $text) {
    $c = New-Object "Windows.Forms.$type"
    $c.Location = New-Object Drawing.Point([int]($x * $k), [int]($y * $k))
    if ($w) { $c.Size = New-Object Drawing.Size([int]($w * $k), [int]($h * $k)) }
    if ($text) { $c.Text = $text }
    return $c
}

$form = New-Object Windows.Forms.Form
$form.Text = 'Streaker'
$form.Font = New-Object Drawing.Font('Segoe UI', $fontPt)
$form.ClientSize = New-Object Drawing.Size([int](824 * $k), [int](694 * $k))
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedSingle'
$form.MaximizeBox = $false
$iconFile = Join-Path $Here 'fire.ico'
if (Test-Path $iconFile) { try { $form.Icon = New-Object Drawing.Icon($iconFile) } catch { } }

$form.Controls.Add((New-Ctl Label 10 8 360 20 'Your Steam games (double-click to add)'))
$form.Controls.Add((New-Ctl Label 10 34 50 20 'Search:'))
$txtSearch = New-Ctl TextBox 62 31 308 23; $form.Controls.Add($txtSearch)
$lstAll = New-Ctl ListBox 10 60 360 260; $lstAll.IntegralHeight = $false; $form.Controls.Add($lstAll)

$btnAdd = New-Ctl Button 374 130 72 30 'Add >'; $form.Controls.Add($btnAdd)
$btnRemove = New-Ctl Button 374 170 72 30 '< Remove'; $form.Controls.Add($btnRemove)

$form.Controls.Add((New-Ctl Label 450 8 300 20 'Routine (runs top to bottom)'))
$lstRoutine = New-Ctl ListBox 450 31 300 289; $lstRoutine.IntegralHeight = $false; $form.Controls.Add($lstRoutine)
$btnUp = New-Ctl Button 758 130 56 30 'Up'; $form.Controls.Add($btnUp)
$btnDown = New-Ctl Button 758 170 56 30 'Down'; $form.Controls.Add($btnDown)

$form.Controls.Add((New-Ctl Label 10 334 120 20 'Seconds per game:'))
$numMin = New-Ctl NumericUpDown 130 331 70 23
$numMin.Minimum = 5; $numMin.Maximum = 14400; $numMin.Increment = 5
$numMin.Value = [decimal][math]::Min(14400, $settings.seconds)
$form.Controls.Add($numMin)
$lblDur = New-Ctl Label 206 334 200 20; $form.Controls.Add($lblDur)
function Update-DurLabel { $lblDur.Text = '(' + (Format-Duration ([int]$numMin.Value)) + ' each, 60 = 1 min)' }
Update-DurLabel

$grpSched = New-Ctl GroupBox 10 366 804 58 'Daily schedule'; $form.Controls.Add($grpSched)
$grpSched.Controls.Add((New-Ctl Label 10 26 40 20 'Time:'))
$cboTime = New-Ctl ComboBox 52 22 100 23
$cboTime.DropDownStyle = 'DropDownList'; $cboTime.MaxDropDownItems = 16
$inv = [Globalization.CultureInfo]::InvariantCulture
for ($m = 0; $m -lt 1440; $m += 15) { [void]$cboTime.Items.Add([datetime]::Today.AddMinutes($m).ToString('h:mm tt', $inv)) }
$want = [datetime]::Today.Add([timespan]::Parse($settings.scheduleTime)).ToString('h:mm tt', $inv)
if (-not $cboTime.Items.Contains($want)) { [void]$cboTime.Items.Add($want) }
$cboTime.SelectedItem = $want
$grpSched.Controls.Add($cboTime)
$btnSchedOn = New-Ctl Button 165 20 150 27 'Turn on daily run'; $grpSched.Controls.Add($btnSchedOn)
$btnSchedOff = New-Ctl Button 325 20 110 27 'Turn off'; $grpSched.Controls.Add($btnSchedOff)
$lblSched = New-Ctl Label 450 26 340 20; $grpSched.Controls.Add($lblSched)

$grpHook = New-Ctl GroupBox 10 430 804 58 'Discord alert when finished'; $form.Controls.Add($grpHook)
$btnHook = New-Ctl Button 10 20 170 27 'Set webhook link...'; $grpHook.Controls.Add($btnHook)
$lblHook = New-Ctl Label 190 26 290 20; $grpHook.Controls.Add($lblHook)
$btnHookTest = New-Ctl Button 490 20 140 27 'Send test alert'; $grpHook.Controls.Add($btnHookTest)
$btnHookOff = New-Ctl Button 640 20 100 27 'Remove'; $grpHook.Controls.Add($btnHookOff)

$btnStart = New-Ctl Button 10 498 150 36 'Start now'
$btnStart.Font = New-Object Drawing.Font('Segoe UI', ($fontPt + 1), [Drawing.FontStyle]::Bold)
$form.Controls.Add($btnStart)
$btnStop = New-Ctl Button 170 498 100 36 'Stop'; $form.Controls.Add($btnStop)
$lblRun = New-Ctl Label 280 500 230 34 'Not running'; $lblRun.TextAlign = 'MiddleLeft'; $form.Controls.Add($lblRun)

$form.Controls.Add((New-Ctl Label 515 508 52 20 'Theme:'))
$cboTheme = New-Ctl ComboBox 567 504 85 23; $cboTheme.DropDownStyle = 'DropDownList'
[void]$cboTheme.Items.AddRange(@('Dark', 'Light'))
$cboTheme.SelectedItem = if ($settings.theme -eq 'Light') { 'Light' } else { 'Dark' }
$form.Controls.Add($cboTheme)
$form.Controls.Add((New-Ctl Label 660 508 66 20 'Text size:'))
$cboSize = New-Ctl ComboBox 726 504 88 23; $cboSize.DropDownStyle = 'DropDownList'
foreach ($n in $TextSizes.Keys) { [void]$cboSize.Items.Add($n) }
$cboSize.SelectedItem = $settings.textSize
$form.Controls.Add($cboSize)

$txtLog = New-Ctl TextBox 10 542 804 140
$txtLog.Multiline = $true; $txtLog.ReadOnly = $true; $txtLog.ScrollBars = 'Vertical'
$txtLog.Font = New-Object Drawing.Font('Consolas', $fontPt)
$form.Controls.Add($txtLog)

# ---- theme

function Set-Theme([bool]$dark) {
    if ($dark) {
        $bg = [Drawing.Color]::FromArgb(30, 31, 34);  $fg = [Drawing.Color]::FromArgb(230, 230, 232)
        $box = [Drawing.Color]::FromArgb(43, 45, 49); $btn = [Drawing.Color]::FromArgb(56, 58, 64)
        $hover = [Drawing.Color]::FromArgb(70, 73, 80); $border = [Drawing.Color]::FromArgb(78, 81, 89)
    } else {
        $bg = [Drawing.SystemColors]::Control; $fg = [Drawing.SystemColors]::ControlText
        $box = [Drawing.SystemColors]::Window
    }
    $form.BackColor = $bg; $form.ForeColor = $fg
    $paint = {
        param($parent)
        foreach ($c in $parent.Controls) {
            if ($c -is [Windows.Forms.Button]) {
                if ($dark) {
                    $c.FlatStyle = 'Flat'; $c.BackColor = $btn; $c.ForeColor = $fg
                    $c.FlatAppearance.BorderColor = $border; $c.FlatAppearance.MouseOverBackColor = $hover
                } else {
                    $c.FlatStyle = 'Standard'; $c.BackColor = [Drawing.SystemColors]::Control
                    $c.ForeColor = $fg; $c.UseVisualStyleBackColor = $true
                }
            } elseif ($c -is [Windows.Forms.ComboBox]) {
                $c.BackColor = $box; $c.ForeColor = $fg
                $c.FlatStyle = if ($dark) { 'Flat' } else { 'Standard' }
            } elseif ($c -is [Windows.Forms.TextBox] -or $c -is [Windows.Forms.ListBox] -or $c -is [Windows.Forms.NumericUpDown]) {
                $c.BackColor = $box; $c.ForeColor = $fg
                $c.BorderStyle = if ($dark) { 'FixedSingle' } else { 'Fixed3D' }
            } elseif ($c -is [Windows.Forms.GroupBox]) {
                $c.ForeColor = $fg; & $paint $c
            }
        }
    }
    & $paint $form
    if ($dark) {
        $btnStart.BackColor = [Drawing.Color]::FromArgb(88, 101, 242); $btnStart.ForeColor = [Drawing.Color]::White
        $btnStart.FlatAppearance.MouseOverBackColor = [Drawing.Color]::FromArgb(71, 82, 196)
        $btnStart.FlatAppearance.BorderColor = [Drawing.Color]::FromArgb(88, 101, 242)
    }
    if ($form.IsHandleCreated) {
        $on = [int]$dark
        [void][GRNative]::DwmSetWindowAttribute($form.Handle, 20, [ref]$on, 4)
        $scroll = if ($dark) { 'DarkMode_Explorer' } else { 'Explorer' }
        foreach ($c in @($lstAll, $lstRoutine, $txtLog)) { [void][GRNative]::SetWindowTheme($c.Handle, $scroll, $null) }
        $form.Refresh()
    }
}

# ---- behaviour

# A run holds the named mutex for as long as it goes, so that is the dependable sign.
function Test-RunGoing {
    $m = $null
    if ([Threading.Mutex]::TryOpenExisting($MutexName, [ref]$m)) { $m.Dispose(); return $true }
    return $false
}

# Process ids of the run: the id the run saved, plus any found in the process list.
function Get-RunIds {
    $ids = @()
    try {
        $id = [int](Get-Content $RunIdFile -ErrorAction Stop | Select-Object -First 1)
        $p = Get-Process -Id $id -ErrorAction Stop
        if ($p.ProcessName -eq 'powershell') { $ids += $id }
    } catch { }
    try {
        $ids += @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction Stop |
            Where-Object { $_.CommandLine -like '*Streaker.ps1*' -and $_.CommandLine -match '\s-Run\b' } |
            ForEach-Object { [int]$_.ProcessId })
    } catch { }
    @($ids | Where-Object { $_ -ne $PID } | Select-Object -Unique)
}

function Update-AllList {
    $q = $txtSearch.Text.Trim()
    $lstAll.BeginUpdate(); $lstAll.Items.Clear()
    foreach ($g in $allGames) { if (-not $q -or $g.name -like "*$q*") { [void]$lstAll.Items.Add($g.name) } }
    $lstAll.EndUpdate()
}

function Get-PickedTime { [datetime]::ParseExact([string]$cboTime.SelectedItem, 'h:mm tt', $inv) }

function Save-FromWindow {
    $settings.games = @($lstRoutine.Items | ForEach-Object { $byName[$_] })
    $settings.seconds = [int]$numMin.Value
    $settings.scheduleTime = (Get-PickedTime).ToString('HH:mm')
    $settings.theme = [string]$cboTheme.SelectedItem
    $settings.textSize = [string]$cboSize.SelectedItem
    Save-Settings $settings
}

function Update-Log {
    try {
        if (Test-Path $LogFile) {
            # open it so a run can keep writing while the window reads
            $fs = New-Object IO.FileStream($LogFile, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
            try { $all = (New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)).ReadToEnd() } finally { $fs.Dispose() }
            $lines = $all.TrimEnd() -split "`r?`n"
            $text = ($lines | Select-Object -Last 200) -join "`r`n"
            if ($txtLog.Text -ne $text) {
                $txtLog.Text = $text; $txtLog.SelectionStart = $txtLog.Text.Length; $txtLog.ScrollToCaret()
            }
        }
    } catch { }   # the run may be writing the log right now; try again next tick
    $busy = (Test-RunGoing) -or ((Get-RunIds).Count -gt 0)
    $lblRun.Text = if ($busy) { 'Running... (safe to close this window)' } else { 'Not running' }
    $btnStart.Enabled = -not $busy
    $btnStop.Enabled = $busy
}

foreach ($g in $settings.games) { [void]$lstRoutine.Items.Add($g.name) }
function Update-HookLabel {
    $lblHook.Text = if ($settings.webhookUrl) { 'Link saved: alerts are on' } else { 'No link yet: alerts are off' }
    $btnHookTest.Enabled = [bool]$settings.webhookUrl
    $btnHookOff.Enabled = [bool]$settings.webhookUrl
}

Update-AllList; Update-HookLabel; $lblSched.Text = Get-ScheduleText
Set-Theme ($settings.theme -ne 'Light')
Update-Log

$txtSearch.Add_TextChanged({ Update-AllList })
$addSel = {
    $n = $lstAll.SelectedItem
    if ($n -and -not $lstRoutine.Items.Contains($n)) { [void]$lstRoutine.Items.Add($n); Save-FromWindow }
}
$btnAdd.Add_Click($addSel)
$lstAll.Add_DoubleClick($addSel)
$btnRemove.Add_Click({
    $i = $lstRoutine.SelectedIndex
    if ($i -ge 0) { $lstRoutine.Items.RemoveAt($i); Save-FromWindow }
})
$lstRoutine.Add_DoubleClick({ $btnRemove.PerformClick() })
$move = {
    param($dir)
    $i = $lstRoutine.SelectedIndex; $j = $i + $dir
    if ($i -lt 0 -or $j -lt 0 -or $j -ge $lstRoutine.Items.Count) { return }
    $n = $lstRoutine.Items[$i]; $lstRoutine.Items.RemoveAt($i); $lstRoutine.Items.Insert($j, $n)
    $lstRoutine.SelectedIndex = $j; Save-FromWindow
}
$btnUp.Add_Click({ & $move -1 })
$btnDown.Add_Click({ & $move 1 })
$numMin.Add_ValueChanged({ Save-FromWindow; Update-DurLabel })
$cboTime.Add_SelectedIndexChanged({ Save-FromWindow })

$cboTheme.Add_SelectedIndexChanged({ Save-FromWindow; Set-Theme ($cboTheme.SelectedItem -eq 'Dark') })
$cboSize.Add_SelectedIndexChanged({
    Save-FromWindow
    # reopen the window at the new size
    $arg = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ScriptPath`""
    Start-Process powershell.exe -ArgumentList $arg -WindowStyle Hidden
    $form.Close()
})

$btnSchedOn.Add_Click({
    Save-FromWindow
    try { Set-Schedule (Get-PickedTime) } catch { [void][Windows.Forms.MessageBox]::Show("Could not set the schedule:`n$($_.Exception.Message)", 'Streaker') }
    $lblSched.Text = Get-ScheduleText
})
$btnSchedOff.Add_Click({ Remove-Schedule; $lblSched.Text = Get-ScheduleText })

$btnHook.Add_Click({
    $d = New-Object Windows.Forms.Form
    $d.Text = 'Discord webhook link'
    $d.Font = $form.Font; $d.BackColor = $form.BackColor; $d.ForeColor = $form.ForeColor
    $d.ClientSize = New-Object Drawing.Size([int](460 * $k), [int](150 * $k))
    $d.StartPosition = 'CenterParent'; $d.FormBorderStyle = 'FixedDialog'; $d.MaximizeBox = $false; $d.MinimizeBox = $false
    $d.Controls.Add((New-Ctl Label 12 10 436 54 ("In Discord: channel settings > Integrations > Webhooks > New Webhook > Copy Webhook URL. " +
        "Paste it here. It is saved only on this PC.")))
    $t = New-Ctl TextBox 12 70 436 23; $t.Text = $settings.webhookUrl
    $t.BackColor = $txtSearch.BackColor; $t.ForeColor = $txtSearch.ForeColor; $t.BorderStyle = $txtSearch.BorderStyle
    $d.Controls.Add($t)
    $ok = New-Ctl Button 272 108 85 30 'Save'; $ok.DialogResult = 'OK'; $d.Controls.Add($ok); $d.AcceptButton = $ok
    $no = New-Ctl Button 363 108 85 30 'Cancel'; $no.DialogResult = 'Cancel'; $d.Controls.Add($no); $d.CancelButton = $no
    foreach ($b in @($ok, $no)) { $b.FlatStyle = $btnHook.FlatStyle; $b.BackColor = $btnHook.BackColor; $b.ForeColor = $btnHook.ForeColor }
    if ($d.ShowDialog($form) -eq 'OK') {
        $url = $t.Text.Trim()
        if ($url -and $url -notmatch $WebhookPattern) {
            [void][Windows.Forms.MessageBox]::Show("That doesn't look like a Discord webhook link.`nIt should start with https://discord.com/api/webhooks/", 'Streaker')
        } else {
            $settings.webhookUrl = $url; Save-FromWindow; Update-HookLabel
        }
    }
    $d.Dispose()
})
$btnHookTest.Add_Click({
    $form.Cursor = 'WaitCursor'
    try {
        Send-DiscordAlert $settings.webhookUrl ([char]::ConvertFromUtf32(0x1F525) + ' Streaker test: alerts are working!')
        [void][Windows.Forms.MessageBox]::Show('Test alert sent. Check Discord.', 'Streaker')
    } catch {
        [void][Windows.Forms.MessageBox]::Show("Could not send:`n$($_.Exception.Message)", 'Streaker')
    }
    $form.Cursor = 'Default'
})
$btnHookOff.Add_Click({ $settings.webhookUrl = ''; Save-FromWindow; Update-HookLabel })

$btnStart.Add_Click({
    Save-FromWindow
    if (-not $lstRoutine.Items.Count) {
        if ([Windows.Forms.MessageBox]::Show('No games are in the routine. Run anyway (Discord only)?', 'Streaker', 'YesNo') -ne 'Yes') { return }
    }
    $arg = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ScriptPath`" -Run"
    Start-Process powershell.exe -ArgumentList $arg -WindowStyle Hidden
    Start-Sleep -Milliseconds 800
    Update-Log
})
$btnStop.Add_Click({
    $ids = Get-RunIds
    if ($ids.Count) {
        $ids | ForEach-Object { try { Stop-Process -Id $_ -Force } catch { } }
        Remove-Item $RunIdFile -ErrorAction SilentlyContinue
        Write-Log 'Stopped by you (any game that was open is left open)'
    } elseif (Test-RunGoing) {
        [void][Windows.Forms.MessageBox]::Show('A run is going but Streaker could not find it to stop it.', 'Streaker')
    }
    Start-Sleep -Milliseconds 500
    Update-Log
})

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 2000
$timer.Add_Tick({ Update-Log })
$timer.Start()

$form.Add_Shown({ Set-Theme ($cboTheme.SelectedItem -eq 'Dark') })
$form.Add_FormClosing({ $timer.Stop(); Save-FromWindow })
[void]$form.ShowDialog()
