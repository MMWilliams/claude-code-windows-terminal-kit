<#
.SYNOPSIS
    Diagnose why Windows Terminal closes on its own.

.DESCRIPTION
    Reads the Windows event logs and system state to distinguish between the
    four things that look identical from the user's seat:

      1. Terminal CRASHED           (Application log, Event 1000)
      2. The shell EXITED           (no crash event; your shell returned)
      3. The system went down       (System log, Event 41 / 6008)
      4. Something KILLED it        (memory pressure / OOM / external kill)

    Read-only. Makes no changes. Needs no admin rights.

.PARAMETER Days
    How far back to search the event logs. Default 30.

.EXAMPLE
    .\diagnose.ps1
    .\diagnose.ps1 -Days 90
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 365)]
    [int]$Days = 30
)

$ErrorActionPreference = 'Continue'
$since = (Get-Date).AddDays(-$Days)

function Write-Section($Text) {
    Write-Host ""
    Write-Host "=== $Text " -NoNewline -ForegroundColor Cyan
    Write-Host ("=" * [Math]::Max(0, 60 - $Text.Length)) -ForegroundColor Cyan
}

# Exception codes seen in terminal-host crashes, decoded.
$ExceptionCodes = @{
    '0xc000027b' = 'STATUS_APPLICATION_INTERNAL_EXCEPTION - XAML failfast (unhandled exception in a UI event handler). Process killed instantly, no dialog.'
    '0xc0000005' = 'STATUS_ACCESS_VIOLATION - bad memory access. Often a renderer/driver bug.'
    '0xc0000409' = 'STATUS_STACK_BUFFER_OVERRUN - /GS security check or __fastfail. Frequently a deliberate abort, not a real overflow.'
    '0xc0000374' = 'STATUS_HEAP_CORRUPTION - heap metadata damaged.'
    '0xc00000fd' = 'STATUS_STACK_OVERFLOW - runaway recursion.'
    '0xe0434352' = '.NET unhandled managed exception.'
    '0x80000003' = 'STATUS_BREAKPOINT - a debug break reached a non-debugged process.'
}

Write-Host ""
Write-Host "  Windows Terminal crash diagnostic" -ForegroundColor White
Write-Host "  Window: last $Days days (since $($since.ToString('yyyy-MM-dd')))" -ForegroundColor DarkGray

# ---------------------------------------------------------------- 1. Crashes
Write-Section "1. Terminal / console host crashes"

$hostPattern = 'WindowsTerminal|OpenConsole|conhost|powershell\.exe|pwsh\.exe|cmd\.exe|wt\.exe'

$crashes = @()
try {
    $crashes = Get-WinEvent -FilterHashtable @{
        LogName = 'Application'; Id = 1000; StartTime = $since
    } -ErrorAction Stop | Where-Object { $_.Message -match $hostPattern }
} catch {
    Write-Host "  No Application/1000 events in this window." -ForegroundColor DarkGray
}

if (-not $crashes) {
    Write-Host "  No terminal-host crashes found." -ForegroundColor Green
    Write-Host "  -> If your window still vanishes, it is NOT a crash. Your shell is" -ForegroundColor Yellow
    Write-Host "     exiting (stray 'exit', Ctrl+D, a script calling exit) or something" -ForegroundColor Yellow
    Write-Host "     is killing the process. See sections 3 and 4." -ForegroundColor Yellow
} else {
    Write-Host "  Found $($crashes.Count) crash(es)." -ForegroundColor Red

    # Event 1000 hands these back as BARE HEX STRINGS ("c000027b"), not numbers.
    # Casting to [uint32] throws, so normalize as text instead.
    function Format-Hex([object]$Value, [switch]$TrimLeadingZeros) {
        if ($null -eq $Value) { return '' }
        $s = "$Value".Trim()
        if ($s -eq '') { return '' }
        if ($s -like '0x*') { $s = $s.Substring(2) }
        if ($s -notmatch '^[0-9a-fA-F]+$') { return "$Value" }
        $s = $s.ToLower()
        if ($TrimLeadingZeros) {
            $s = $s.TrimStart('0')
            if ($s -eq '') { $s = '0' }
        }
        return "0x$s"
    }

    $parsed = foreach ($e in $crashes) {
        # Event 1000 InsertionStrings: 0=app 1=ver 3=module 4=modver 6=exception 7=offset
        $p = $e.Properties
        [pscustomobject]@{
            Time      = $e.TimeCreated
            App       = if ($p.Count -gt 0 -and $p[0].Value) { "$($p[0].Value)" } else { 'unknown' }
            AppVer    = if ($p.Count -gt 1 -and $p[1].Value) { "$($p[1].Value)" } else { '-' }
            Module    = if ($p.Count -gt 3 -and $p[3].Value) { "$($p[3].Value)" } else { 'unknown' }
            Exception = if ($p.Count -gt 6) { Format-Hex $p[6].Value } else { '-' }
            Offset    = if ($p.Count -gt 7) { Format-Hex $p[7].Value -TrimLeadingZeros } else { '-' }
        }
    }

    $parsed | Sort-Object Time -Descending |
        Format-Table Time, App, AppVer, Module, Exception, Offset -AutoSize | Out-Host

    # Group to find the dominant signature.
    Write-Section "1b. Crash signature analysis"
    $groups = $parsed | Group-Object App, Module, Exception, Offset |
              Sort-Object Count -Descending

    foreach ($g in $groups) {
        $s = $g.Group[0]
        Write-Host ""
        Write-Host "  $($g.Count)x  $($s.App) faulting in $($s.Module)" -ForegroundColor White
        Write-Host "      exception $($s.Exception)  offset $($s.Offset)"

        $desc = $ExceptionCodes[$s.Exception]
        if ($desc) { Write-Host "      $desc" -ForegroundColor DarkGray }

        # An identical offset across many crashes means one deterministic bug.
        if ($g.Count -ge 3) {
            $distinctOffsets = ($g.Group | Select-Object -ExpandProperty Offset -Unique).Count
            if ($distinctOffsets -eq 1) {
                Write-Host "      => Identical fault offset every time. This is ONE deterministic" -ForegroundColor Yellow
                Write-Host "         bug in that module, not random corruption or bad hardware." -ForegroundColor Yellow
            } else {
                Write-Host "      => Offsets vary ($distinctOffsets distinct). Suggests memory" -ForegroundColor Yellow
                Write-Host "         corruption or pressure rather than a single code path." -ForegroundColor Yellow
            }
        }
    }
}

# ------------------------------------------------------- 2. System stability
Write-Section "2. System-level stability"

$bugchecks = @()
try {
    $bugchecks = Get-WinEvent -FilterHashtable @{
        LogName = 'System'; Id = 41, 6008; StartTime = $since
    } -ErrorAction Stop
} catch { }

if ($bugchecks) {
    Write-Host "  $($bugchecks.Count) unexpected shutdown/bugcheck event(s):" -ForegroundColor Red
    $bugchecks | Select-Object TimeCreated, Id, ProviderName |
        Format-Table -AutoSize | Out-Host
    Write-Host "  -> The machine itself is going down. Fix that before chasing app crashes." -ForegroundColor Yellow
} else {
    Write-Host "  No BSODs or unexpected shutdowns. System stability is fine." -ForegroundColor Green
}

# --------------------------------------------------------- 3. Memory / commit
Write-Section "3. Memory and commit pressure"

$os = Get-CimInstance Win32_OperatingSystem
$ramGB         = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
$commitLimitGB = [math]::Round($os.TotalVirtualMemorySize / 1MB, 1)
$commitFreeGB  = [math]::Round($os.FreeVirtualMemory / 1MB, 1)
$commitUsedGB  = [math]::Round($commitLimitGB - $commitFreeGB, 1)
$commitPct     = if ($commitLimitGB -gt 0) { [math]::Round(100 * $commitUsedGB / $commitLimitGB, 1) } else { 0 }

Write-Host ("  Physical RAM     : {0} GB" -f $ramGB)
Write-Host ("  Commit limit     : {0} GB" -f $commitLimitGB)
Write-Host ("  Commit in use    : {0} GB ({1}%)" -f $commitUsedGB, $commitPct)
Write-Host ("  Uptime           : {0:dd}d {0:hh}h" -f ((Get-Date) - $os.LastBootUpTime))

if ($commitPct -ge 85) {
    Write-Host "  -> HIGH. At this level allocations start failing, which can trigger" -ForegroundColor Red
    Write-Host "     the XAML failfast above. Run set-pagefile-floor.ps1." -ForegroundColor Red
} elseif ($commitPct -ge 70) {
    Write-Host "  -> Elevated. Watch this; bursts can reach the limit." -ForegroundColor Yellow
} else {
    Write-Host "  -> Healthy." -ForegroundColor Green
}

foreach ($pf in (Get-CimInstance Win32_PageFileUsage -ErrorAction SilentlyContinue)) {
    $peakPct = if ($pf.AllocatedBaseSize -gt 0) {
        [math]::Round(100 * $pf.PeakUsage / $pf.AllocatedBaseSize, 1)
    } else { 0 }
    Write-Host ""
    Write-Host ("  Pagefile {0}" -f $pf.Name)
    Write-Host ("    allocated {0} MB / current {1} MB / peak {2} MB ({3}% of allocation)" -f `
        $pf.AllocatedBaseSize, $pf.CurrentUsage, $pf.PeakUsage, $peakPct)
    if ($peakPct -ge 90) {
        Write-Host "    -> Peak nearly exhausted the pagefile. Strong signal that commit" -ForegroundColor Red
        Write-Host "       exhaustion is your crash trigger." -ForegroundColor Red
    }
}

$auto = (Get-CimInstance Win32_ComputerSystem).AutomaticManagedPagefile
Write-Host ""
Write-Host ("  Pagefile is system-managed: {0}" -f $auto)
if ($auto) {
    Write-Host "    System-managed grows REACTIVELY. A fast allocation burst can outrun" -ForegroundColor DarkGray
    Write-Host "    it. A fixed floor removes that lag. See set-pagefile-floor.ps1." -ForegroundColor DarkGray
}

Write-Host ""
Write-Host "  Top 10 processes by commit:"
Get-Process | Sort-Object PagedMemorySize64 -Descending | Select-Object -First 10 `
    Name, Id, @{n = 'Commit_MB'; e = { [math]::Round($_.PagedMemorySize64 / 1MB) } } |
    Format-Table -AutoSize | Out-Host

# ------------------------------------------------- 4. Can Terminal even update
Write-Section "4. Can Windows Terminal update itself?"

$pkg = Get-AppxPackage -Name 'Microsoft.WindowsTerminal*' -ErrorAction SilentlyContinue
if ($pkg) {
    foreach ($p in $pkg) {
        Write-Host ("  {0}  version {1}" -f $p.Name, $p.Version)
    }
} else {
    Write-Host "  No Store-installed Windows Terminal found (maybe portable/winget install)." -ForegroundColor DarkGray
}

$updateFails = @()
try {
    $updateFails = Get-WinEvent -FilterHashtable @{
        LogName = 'System'; ProviderName = 'Microsoft-Windows-WindowsUpdateClient'
        Id = 20; StartTime = $since
    } -ErrorAction Stop
} catch { }

if ($updateFails) {
    $blocked = $updateFails | Where-Object { $_.Message -match '0x80073D02' }
    if ($blocked) {
        Write-Host ""
        Write-Host "  $($blocked.Count) Store update(s) failed with 0x80073D02" -ForegroundColor Red
        Write-Host "  (ERROR_INSTALL_RESOURCES_IN_USE - the app was running and could not" -ForegroundColor Red
        Write-Host "   be replaced). If Terminal is always open it can NEVER update, so you" -ForegroundColor Red
        Write-Host "   stay pinned on a build with a known crash bug." -ForegroundColor Red
        Write-Host ""
        Write-Host "  Fix: close ALL Terminal windows, then from a standalone conhost" -ForegroundColor Yellow
        Write-Host "  (Win+R -> cmd) run:  winget upgrade Microsoft.WindowsTerminal" -ForegroundColor Yellow
    } else {
        Write-Host "  Store update failures present, but none with the in-use code." -ForegroundColor DarkGray
    }
} else {
    Write-Host "  No Store update failures logged." -ForegroundColor Green
}

# ---------------------------------------------------------------- 5. Verdict
Write-Section "5. Verdict"

if ($crashes) {
    $top = ($parsed | Group-Object App, Module, Exception | Sort-Object Count -Descending)[0]
    $s = $top.Group[0]
    Write-Host "  Your terminal is CRASHING, not exiting." -ForegroundColor Red
    Write-Host ("  Dominant signature: {0} in {1} ({2}), {3} time(s)." -f `
        $s.App, $s.Module, $s.Exception, $top.Count)
    Write-Host ""
    Write-Host "  Because Windows Terminal hosts every tab in ONE process, a single" -ForegroundColor White
    Write-Host "  crash takes down all your tabs and every Claude Code session in them." -ForegroundColor White
    Write-Host ""
    Write-Host "  Recommended, in order:" -ForegroundColor White
    Write-Host "    1. .\enable-tab-restore.ps1        make crashes non-destructive"
    Write-Host "    2. .\enable-remote-control.ps1     survive crashes via claude.ai"
    Write-Host "    3. winget upgrade Microsoft.WindowsTerminal   (all windows closed)"
    if ($commitPct -ge 70) {
        Write-Host "    4. .\set-pagefile-floor.ps1        relieve commit pressure (admin)"
    }
    Write-Host "    5. .\enable-crash-dumps.ps1        capture a real stack next time (admin)"
} else {
    Write-Host "  No crash evidence. Your window is closing for a non-crash reason." -ForegroundColor Yellow
    Write-Host "  Most likely: the shell exited. Check for a stray 'exit' in your profile," -ForegroundColor White
    Write-Host "  an accidental Ctrl+D, or a script that calls exit on the parent shell." -ForegroundColor White
    Write-Host ""
    Write-Host "  Still run enable-remote-control.ps1 so sessions survive regardless." -ForegroundColor White
}
Write-Host ""
