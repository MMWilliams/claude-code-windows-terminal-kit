<#
.SYNOPSIS
    Give the pagefile a fixed floor so allocation bursts cannot outrun it.

.DESCRIPTION
    Windows manages the pagefile REACTIVELY by default: it grows only after
    pressure appears. A fast allocation burst -- a compile, a model load, forty
    Chrome tabs, several Claude Code sessions -- can outrun that growth. When
    commit hits the limit, allocations start failing, and a UI framework that
    does not handle a failed allocation gracefully will failfast. That is one
    of the ways Windows Terminal dies with 0xc000027b.

    Setting an explicit InitialSize reserves the space up front and removes the
    growth lag. The MaximumSize still allows growth under real pressure.

    REQUIRES ADMIN. REQUIRES A REBOOT to take effect.

    The script refuses to run if the requested ceiling would leave less than
    -MinFreeGB free on the drive, so it will not fill your disk.

.PARAMETER InitialMB
    Pagefile floor in MB. Default 32768 (32 GB).

.PARAMETER MaximumMB
    Pagefile ceiling in MB. Default 40960 (40 GB).

.PARAMETER MinFreeGB
    Abort if the worst case would leave less than this free. Default 40.

.PARAMETER Revert
    Hand the pagefile back to Windows (AutomaticManagedPagefile = true).

.EXAMPLE
    .\set-pagefile-floor.ps1
    .\set-pagefile-floor.ps1 -InitialMB 16384 -MaximumMB 24576
    .\set-pagefile-floor.ps1 -Revert

.NOTES
    Sizing guidance -- floor roughly half your RAM is a reasonable default for
    a workstation that runs many processes. There is no need to match the old
    "1.5x RAM" folklore; what matters is that the floor is high enough that
    normal bursts never trigger growth.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidateRange(1024, 1048576)]
    [int]$InitialMB = 32768,

    [ValidateRange(1024, 1048576)]
    [int]$MaximumMB = 40960,

    [ValidateRange(0, 10000)]
    [int]$MinFreeGB = 40,

    [switch]$Revert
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

# ------------------------------------------------------------------- revert
if ($Revert) {
    if ($PSCmdlet.ShouldProcess('pagefile', 'hand back to Windows')) {
        $cs = Get-CimInstance Win32_ComputerSystem
        Set-CimInstance -InputObject $cs -Property @{ AutomaticManagedPagefile = $true }
        Write-Host "Pagefile returned to system management. Reboot to apply." -ForegroundColor Green
    }
    exit 0
}

if ($MaximumMB -lt $InitialMB) {
    Write-Host "MaximumMB ($MaximumMB) must be >= InitialMB ($InitialMB)." -ForegroundColor Red
    exit 1
}

# ------------------------------------------------------------- disk safety
$sysDrive = $env:SystemDrive              # e.g. "C:"
$disk     = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$sysDrive'"
$currentMB = 0
$pfUsage = Get-CimInstance Win32_PageFileUsage -ErrorAction SilentlyContinue |
           Where-Object { $_.Name -like "$sysDrive*" }
if ($pfUsage) { $currentMB = [int]$pfUsage.AllocatedBaseSize }

$deltaMB      = $MaximumMB - $currentMB
$freeNowGB    = [math]::Round($disk.FreeSpace / 1GB, 1)
$freeAfterGB  = [math]::Round(($disk.FreeSpace / 1MB - $deltaMB) / 1024, 1)
$freePctNow   = [math]::Round(100 * $disk.FreeSpace / $disk.Size, 1)

Write-Host ""
Write-Host "  Drive $sysDrive free now  : $freeNowGB GB ($freePctNow%)"
Write-Host "  Pagefile allocated now  : $currentMB MB"
Write-Host "  Requested floor/ceiling : $InitialMB MB / $MaximumMB MB"
Write-Host "  Worst-case free after   : $freeAfterGB GB"
Write-Host ""

if ($freeAfterGB -lt $MinFreeGB) {
    Write-Host "ABORT: that ceiling would leave only $freeAfterGB GB free" -ForegroundColor Red
    Write-Host "       (minimum is $MinFreeGB GB)." -ForegroundColor Red
    Write-Host ""
    Write-Host "Either free up disk space, lower -MaximumMB, or lower -MinFreeGB" -ForegroundColor Yellow
    Write-Host "if you genuinely accept the risk." -ForegroundColor Yellow
    exit 1
}

if ($freePctNow -lt 10) {
    Write-Host "WARNING: $sysDrive is under 10% free. A fuller pagefile makes that" -ForegroundColor Yellow
    Write-Host "         worse. Consider cleaning up disk space first." -ForegroundColor Yellow
    Write-Host ""
}

if (-not $PSCmdlet.ShouldProcess("$sysDrive\pagefile.sys", "set floor $InitialMB MB / ceiling $MaximumMB MB")) {
    exit 0
}

# ------------------------------------------------------------------- apply
# Automatic management must be off before an explicit size will stick.
$cs = Get-CimInstance Win32_ComputerSystem
if ($cs.AutomaticManagedPagefile) {
    Set-CimInstance -InputObject $cs -Property @{ AutomaticManagedPagefile = $false }
    Write-Host "  AutomaticManagedPagefile -> False"
}

# The setting object only materializes once automatic management is off.
$pf = Get-CimInstance Win32_PageFileSetting -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -like "$sysDrive*" }

if ($pf) {
    Set-CimInstance -InputObject $pf -Property @{ InitialSize = $InitialMB; MaximumSize = $MaximumMB }
    Write-Host "  Updated existing pagefile setting."
} else {
    New-CimInstance -ClassName Win32_PageFileSetting -Property @{
        Name        = "$sysDrive\pagefile.sys"
        InitialSize = $InitialMB
        MaximumSize = $MaximumMB
    } | Out-Null
    Write-Host "  Created pagefile setting."
}

# ------------------------------------------------------------------ verify
Write-Host ""
Write-Host "  === Result ===" -ForegroundColor Cyan
Write-Host ("  AutomaticManaged : {0}" -f (Get-CimInstance Win32_ComputerSystem).AutomaticManagedPagefile)
Get-CimInstance Win32_PageFileSetting |
    Select-Object Name, InitialSize, MaximumSize |
    Format-Table -AutoSize | Out-Host

Write-Host "  REBOOT REQUIRED before the new size takes effect." -ForegroundColor Yellow
Write-Host "  Until you reboot, Win32_PageFileUsage still shows the old size." -ForegroundColor DarkGray
Write-Host ""
Write-Host "  To undo:  .\set-pagefile-floor.ps1 -Revert" -ForegroundColor DarkGray
Write-Host ""
