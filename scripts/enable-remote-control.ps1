<#
.SYNOPSIS
    Make Claude Code sessions survive a terminal crash.

.DESCRIPTION
    Sets "remoteControlAtStartup": true in ~/.claude/settings.json so every new
    Claude Code session registers with claude.ai/code automatically.

    Why this matters when your terminal crashes:
    Windows Terminal hosts every tab in ONE process. When it dies, all tabs die
    with it -- including every Claude Code session you had running. With Remote
    Control on, the session is reachable from claude.ai/code and your phone, so
    a dead terminal window stops meaning a dead session.

    Optionally sets daemonColdStart, which controls what happens when a session
    starts and no background service is running:
      transient  spawn one for this login session, no prompt, nothing installed
      ask        offer to install it persistently so it survives reboots

    No admin rights needed. Takes effect on your NEXT session, not the current
    one -- settings are read at startup.

.PARAMETER DaemonColdStart
    'transient', 'ask', or 'skip' to leave the key unset. Default: transient.

.EXAMPLE
    .\enable-remote-control.ps1
    .\enable-remote-control.ps1 -DaemonColdStart ask
    .\enable-remote-control.ps1 -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidateSet('transient', 'ask', 'skip')]
    [string]$DaemonColdStart = 'transient'
)

$ErrorActionPreference = 'Stop'

$path = Join-Path $env:USERPROFILE '.claude\settings.json'

# ------------------------------------------------- check for a policy block
$policyBlocked = $false
foreach ($m in @('C:\Program Files\ClaudeCode\managed-settings.json',
                 'C:\ProgramData\ClaudeCode\managed-settings.json')) {
    if (Test-Path -LiteralPath $m) {
        try {
            $mj = Get-Content -LiteralPath $m -Raw | ConvertFrom-Json
            if ($mj.disableRemoteControl -eq $true) {
                Write-Host "Remote Control is disabled by managed settings:" -ForegroundColor Red
                Write-Host "  $m" -ForegroundColor DarkGray
                Write-Host "Your administrator controls this. Nothing to change." -ForegroundColor Red
                $policyBlocked = $true
            }
        } catch { }
    }
}
if ($policyBlocked) { exit 1 }

# ---------------------------------------------------------- ensure the file
if (-not (Test-Path -LiteralPath $path)) {
    $dir = Split-Path -Parent $path
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
    }
    if ($PSCmdlet.ShouldProcess($path, 'create settings.json')) {
        [System.IO.File]::WriteAllText($path, "{`r`n}`r`n")
        Write-Host "Created $path" -ForegroundColor DarkGray
    }
}

Write-Host ""
Write-Host "Target: $path" -ForegroundColor Cyan

$raw = [System.IO.File]::ReadAllText($path)

# Verify the existing file is valid before touching it. A broken settings.json
# silently disables EVERY setting in it, so refuse to compound the problem.
try {
    $null = $raw | ConvertFrom-Json
} catch {
    Write-Host "  Existing settings.json is not valid JSON. Fix it first." -ForegroundColor Red
    Write-Host "  $($_.Exception.Message)" -ForegroundColor DarkGray
    exit 1
}

function Set-JsonKey {
    param(
        [string]$Text,
        [string]$Key,
        [string]$Literal,   # raw JSON literal: true / "value" / 42
        [ref]$Changed
    )
    if ($Text -match "`"$Key`"\s*:\s*$([regex]::Escape($Literal))\s*[,}]") {
        Write-Host "  $Key already set. Skipping." -ForegroundColor Green
        $Changed.Value = $false
        return $Text
    }
    if ($Text -match "`"$Key`"\s*:") {
        $out = [regex]::Replace(
            $Text,
            "(`"$Key`"\s*:\s*)(`"[^`"]*`"|true|false|[0-9]+)",
            "`${1}$Literal",
            [Text.RegularExpressions.RegexOptions]::None,
            [TimeSpan]::FromSeconds(5))
        Write-Host "  $Key updated -> $Literal" -ForegroundColor Yellow
    } else {
        $idx = $Text.IndexOf('{')
        $nl  = if ($Text -match "`r`n") { "`r`n" } else { "`n" }
        $out = $Text.Substring(0, $idx + 1) + $nl + "  `"$Key`": $Literal," + $Text.Substring($idx + 1)
        Write-Host "  $Key added -> $Literal" -ForegroundColor Green
    }
    $Changed.Value = $true
    return $out
}

if (-not $PSCmdlet.ShouldProcess($path, 'enable remote control at startup')) { return }

# Backup before any edit.
$stamp  = Get-Date -Format 'yyyyMMdd-HHmmss'
$backup = "$path.bak-$stamp"
Copy-Item -LiteralPath $path -Destination $backup -Force
Write-Host "  Backup: $backup" -ForegroundColor DarkGray

$any = $false
$c = $false

$raw = Set-JsonKey -Text $raw -Key 'remoteControlAtStartup' -Literal 'true' -Changed ([ref]$c)
$any = $any -or $c

if ($DaemonColdStart -ne 'skip') {
    $raw = Set-JsonKey -Text $raw -Key 'daemonColdStart' -Literal "`"$DaemonColdStart`"" -Changed ([ref]$c)
    $any = $any -or $c
}

if (-not $any) {
    Write-Host "  Nothing to change." -ForegroundColor Green
    Remove-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue
    exit 0
}

# Validate the result before committing.
try {
    $parsed = $raw | ConvertFrom-Json
} catch {
    Write-Host "  Result did not parse as JSON. Aborting, file unchanged." -ForegroundColor Red
    Write-Host "  $($_.Exception.Message)" -ForegroundColor DarkGray
    exit 1
}

[System.IO.File]::WriteAllText($path, $raw)

Write-Host ""
Write-Host "  Verified keys:" -ForegroundColor White
$parsed.PSObject.Properties | ForEach-Object {
    Write-Host ("    {0,-34} {1}" -f $_.Name, $_.Value) -ForegroundColor DarkGray
}

Write-Host ""
Write-Host "Done. Applies to your NEXT session, not this one." -ForegroundColor White
Write-Host "After a crash, reattach with:  claude --continue" -ForegroundColor DarkGray
Write-Host "Or pick the session up at:     https://claude.ai/code" -ForegroundColor DarkGray
Write-Host ""
