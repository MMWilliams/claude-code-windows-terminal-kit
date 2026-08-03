<#
.SYNOPSIS
    Make Windows Terminal restore your tabs after a crash.

.DESCRIPTION
    Sets "firstWindowPreference": "persistedWindowLayout" in the Windows
    Terminal settings.json.

    This does NOT stop the crash. It makes the crash non-destructive: on
    relaunch, Terminal reopens your tab layout and each tab's working
    directory instead of dropping you into a single blank shell.

    What is restored : tab/pane layout, profiles, working directories
    What is NOT      : scrollback contents, running processes, your
                       Claude Code conversation (use enable-remote-control.ps1
                       and `claude --continue` for that)

    Edits are made by targeted text insertion rather than a JSON round-trip,
    so comments and formatting in your settings.json survive. A timestamped
    backup is written first.

    No admin rights needed. Terminal hot-reloads the file; no restart required.

.EXAMPLE
    .\enable-tab-restore.ps1
    .\enable-tab-restore.ps1 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param()

$ErrorActionPreference = 'Stop'

$candidates = @(
    "$env:LOCALAPPDATA\Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json"
    "$env:LOCALAPPDATA\Packages\Microsoft.WindowsTerminalPreview_8wekyb3d8bbwe\LocalState\settings.json"
    "$env:LOCALAPPDATA\Microsoft\Windows Terminal\settings.json"
)

$targets = $candidates | Where-Object { Test-Path -LiteralPath $_ }

if (-not $targets) {
    Write-Host "No Windows Terminal settings.json found. Looked in:" -ForegroundColor Red
    $candidates | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
    exit 1
}

$key   = 'firstWindowPreference'
$value = 'persistedWindowLayout'

foreach ($path in $targets) {
    Write-Host ""
    Write-Host "Target: $path" -ForegroundColor Cyan

    $raw = [System.IO.File]::ReadAllText($path)

    # Already set to the value we want?
    if ($raw -match "`"$key`"\s*:\s*`"$value`"") {
        Write-Host "  Already enabled. Nothing to do." -ForegroundColor Green
        continue
    }

    if (-not $PSCmdlet.ShouldProcess($path, "set $key=$value")) { continue }

    # Backup first.
    $stamp  = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backup = "$path.bak-$stamp"
    Copy-Item -LiteralPath $path -Destination $backup -Force
    Write-Host "  Backup: $backup" -ForegroundColor DarkGray

    if ($raw -match "`"$key`"\s*:\s*`"[^`"]*`"") {
        # Key exists with a different value -> replace just the value.
        $new = [regex]::Replace(
            $raw,
            "(`"$key`"\s*:\s*`")[^`"]*(`")",
            "`${1}$value`${2}",
            [Text.RegularExpressions.RegexOptions]::None,
            [TimeSpan]::FromSeconds(5))
        Write-Host "  Updated existing key." -ForegroundColor Yellow
    } else {
        # Insert as the first property after the opening brace. Preserves
        # comments and formatting everywhere else in the file.
        $idx = $raw.IndexOf('{')
        if ($idx -lt 0) {
            Write-Host "  Could not find an opening brace. Add this line manually:" -ForegroundColor Red
            Write-Host "      `"$key`": `"$value`"," -ForegroundColor White
            continue
        }
        $nl  = if ($raw -match "`r`n") { "`r`n" } else { "`n" }
        $new = $raw.Substring(0, $idx + 1) + $nl + "    `"$key`": `"$value`"," + $raw.Substring($idx + 1)
        Write-Host "  Inserted new key." -ForegroundColor Green
    }

    # Validate before committing. Terminal allows JSONC, so strip // and /* */
    # comments for the parse check only -- we still write the original text.
    $probe = [regex]::Replace($new, '(?m)^\s*//.*$', '')
    $probe = [regex]::Replace($probe, '/\*[\s\S]*?\*/', '')
    try {
        $null = $probe | ConvertFrom-Json
    } catch {
        Write-Host "  Result did not parse as JSON. Aborting, file unchanged." -ForegroundColor Red
        Write-Host "  $($_.Exception.Message)" -ForegroundColor DarkGray
        continue
    }

    [System.IO.File]::WriteAllText($path, $new)
    Write-Host "  Wrote settings.json. Terminal picks this up immediately." -ForegroundColor Green
}

Write-Host ""
Write-Host "Done. Your tabs will come back after the next crash." -ForegroundColor White
Write-Host "Scrollback will not -- pair with enable-remote-control.ps1." -ForegroundColor DarkGray
Write-Host ""
