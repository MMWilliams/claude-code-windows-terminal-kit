<#
.SYNOPSIS
    Capture a real crash dump the next time Windows Terminal dies.

.DESCRIPTION
    Event log entries give you a module and a fault offset. That is enough to
    fingerprint a crash but not enough to explain it. A full user-mode dump
    gives you the actual stack.

    This configures WER LocalDumps for WindowsTerminal.exe (and optionally other
    executables) under:

      HKLM\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps\<exe>

    Dumps land in %LOCALAPPDATA%\CrashDumps by default.

    REQUIRES ADMIN.

    Reading the dump afterwards:
      1. Install WinDbg (`winget install Microsoft.WinDbg`)
      2. Open the .dmp
      3. Run:  !analyze -v
    For a XAML failfast (0xc000027b) also run `!pde.dpx` or check the stowed
    exception with `!analyze -v` -- the useful detail is usually in the stowed
    exception record rather than the top frame.

    A full dump of Terminal is typically 150-400 MB. DumpCount caps how many
    are kept; oldest are replaced.

.PARAMETER Executables
    Which executables to capture. Default: WindowsTerminal.exe.

.PARAMETER DumpFolder
    Where dumps go. Default %LOCALAPPDATA%\CrashDumps.

.PARAMETER DumpCount
    How many dumps to retain per executable. Default 5.

.PARAMETER DumpType
    1 = mini, 2 = full (default). Full is what you want for a real stack.

.PARAMETER Remove
    Remove the LocalDumps configuration instead of adding it.

.EXAMPLE
    .\enable-crash-dumps.ps1
    .\enable-crash-dumps.ps1 -Executables WindowsTerminal.exe,OpenConsole.exe
    .\enable-crash-dumps.ps1 -Remove
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string[]]$Executables = @('WindowsTerminal.exe'),
    [string]$DumpFolder    = "$env:LOCALAPPDATA\CrashDumps",
    [ValidateRange(1, 100)]
    [int]$DumpCount        = 5,
    [ValidateSet(1, 2)]
    [int]$DumpType         = 2,
    [switch]$Remove
)

$ErrorActionPreference = 'Stop'

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
           ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

if (-not $isAdmin) {
    Write-Host "This script needs Administrator rights." -ForegroundColor Red
    Write-Host ""
    Write-Host "Re-run it elevated:" -ForegroundColor Yellow
    Write-Host "  Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File','$PSCommandPath'" -ForegroundColor White
    exit 1
}

$base = 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps'

# ------------------------------------------------------------------ remove
if ($Remove) {
    foreach ($exe in $Executables) {
        $key = Join-Path $base $exe
        if (Test-Path -LiteralPath $key) {
            if ($PSCmdlet.ShouldProcess($key, 'remove')) {
                Remove-Item -LiteralPath $key -Recurse -Force -Confirm:$false
                Write-Host "  Removed $exe" -ForegroundColor Green
            }
        } else {
            Write-Host "  $exe was not configured." -ForegroundColor DarkGray
        }
    }
    Write-Host ""
    Write-Host "Done. Existing dumps in $DumpFolder are left alone." -ForegroundColor White
    exit 0
}

# ------------------------------------------------------------------- apply
if (-not (Test-Path -LiteralPath $DumpFolder)) {
    if ($PSCmdlet.ShouldProcess($DumpFolder, 'create dump folder')) {
        New-Item -ItemType Directory -Force -Path $DumpFolder | Out-Null
    }
}

if (-not (Test-Path -LiteralPath $base)) {
    if ($PSCmdlet.ShouldProcess($base, 'create LocalDumps key')) {
        New-Item -Path $base -Force | Out-Null
    }
}

foreach ($exe in $Executables) {
    $key = Join-Path $base $exe
    if (-not $PSCmdlet.ShouldProcess($key, "enable $(if($DumpType -eq 2){'full'}else{'mini'}) dumps")) { continue }

    if (-not (Test-Path -LiteralPath $key)) {
        New-Item -Path $key -Force | Out-Null
    }

    New-ItemProperty -LiteralPath $key -Name 'DumpFolder' -Value $DumpFolder `
        -PropertyType ExpandString -Force | Out-Null
    New-ItemProperty -LiteralPath $key -Name 'DumpCount'  -Value $DumpCount `
        -PropertyType DWord -Force | Out-Null
    New-ItemProperty -LiteralPath $key -Name 'DumpType'   -Value $DumpType `
        -PropertyType DWord -Force | Out-Null

    Write-Host "  Configured $exe" -ForegroundColor Green
}

# ------------------------------------------------------------------ verify
Write-Host ""
Write-Host "  === Result ===" -ForegroundColor Cyan
foreach ($exe in $Executables) {
    $key = Join-Path $base $exe
    if (Test-Path -LiteralPath $key) {
        $p = Get-ItemProperty -LiteralPath $key
        Write-Host "  $exe"
        Write-Host ("    DumpFolder : {0}" -f $p.DumpFolder)
        Write-Host ("    DumpCount  : {0}" -f $p.DumpCount)
        Write-Host ("    DumpType   : {0} ({1})" -f $p.DumpType, $(if ($p.DumpType -eq 2) { 'full' } else { 'mini' }))
    }
}

$freeGB = [math]::Round((Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$env:SystemDrive'").FreeSpace / 1GB, 1)
Write-Host ""
Write-Host "  Free space on $env:SystemDrive : $freeGB GB" -ForegroundColor DarkGray
Write-Host "  A full Terminal dump is roughly 150-400 MB; up to $DumpCount are kept" -ForegroundColor DarkGray
Write-Host "  per executable." -ForegroundColor DarkGray
if ($freeGB -lt 20) {
    Write-Host "  Low free space -- consider -DumpType 1 (mini) or a smaller -DumpCount." -ForegroundColor Yellow
}

Write-Host ""
Write-Host "Active immediately. The next crash writes a dump." -ForegroundColor White
Write-Host "Analyze with WinDbg:  !analyze -v" -ForegroundColor DarkGray
Write-Host "To undo:  .\enable-crash-dumps.ps1 -Remove" -ForegroundColor DarkGray
Write-Host ""
