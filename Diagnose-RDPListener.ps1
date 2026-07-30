<#
.SYNOPSIS
    Deep-level diagnostics for a broken RDP listener when the standard checks
    (cert, GPO, services, firewall, role state, licensing) have all come back clean.

.DESCRIPTION
    Checks:
      1. Whether anything is actually bound/listening on TCP 3389
      2. Whether a pending reboot is blocking the RDS role from finishing initialization
      3. Recent errors in the TerminalServices-related event logs
      4. Current session/listener state via qwinsta

.NOTES
    Run AS ADMINISTRATOR on APP-01.
#>

Write-Host "=== 1. Is anything actually listening on TCP 3389? ===" -ForegroundColor Cyan
$listening = Get-NetTCPConnection -LocalPort 3389 -State Listen -ErrorAction SilentlyContinue
if ($listening) {
    $listening | Format-Table LocalAddress, LocalPort, OwningProcess -AutoSize
    foreach ($conn in $listening) {
        $proc = Get-Process -Id $conn.OwningProcess -ErrorAction SilentlyContinue
        Write-Host "  PID $($conn.OwningProcess) = $($proc.ProcessName)"
    }
} else {
    Write-Host "  NOTHING is listening on 3389. This confirms the listener genuinely never came up," -ForegroundColor Red
    Write-Host "  despite TermService reporting 'Running'. The service is up but the RDP-Tcp" -ForegroundColor Red
    Write-Host "  listener object inside it failed to initialize." -ForegroundColor Red
}

Write-Host "`n=== 2. Checking for a pending reboot ===" -ForegroundColor Cyan
$rebootPending = $false
$pendingChecks = @(
    "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending",
    "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired",
    "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\PendingFileRenameOperations"
)
foreach ($path in $pendingChecks) {
    if (Test-Path $path) {
        Write-Host "  Pending reboot indicator found: $path" -ForegroundColor Yellow
        $rebootPending = $true
    }
}
if (-not $rebootPending) {
    Write-Host "  No pending reboot indicators found." -ForegroundColor Green
} else {
    Write-Host "  A pending reboot can leave the RDS role half-initialized even though" -ForegroundColor Yellow
    Write-Host "  Get-WindowsFeature reports it as Installed. Worth rebooting APP-01 if you haven't" -ForegroundColor Yellow
    Write-Host "  done so since the last role change." -ForegroundColor Yellow
}

Write-Host "`n=== 3. Recent TerminalServices-related event log errors/warnings ===" -ForegroundColor Cyan
$logs = @(
    "Microsoft-Windows-TerminalServices-RemoteConnectionManager/Operational",
    "Microsoft-Windows-TerminalServices-LocalSessionManager/Operational",
    "Microsoft-Windows-TerminalServices-PnPDevices/Admin",
    "System"
)
foreach ($logName in $logs) {
    Write-Host "  -- $logName --"
    try {
        $events = Get-WinEvent -LogName $logName -MaxEvents 500 -ErrorAction Stop |
            Where-Object { $_.LevelDisplayName -in @("Error","Warning") -and $_.TimeCreated -gt (Get-Date).AddDays(-7) } |
            Select-Object -First 10 TimeCreated, Id, LevelDisplayName, Message
        if ($events) {
            $events | Format-Table -Wrap -AutoSize
        } else {
            Write-Host "     No errors/warnings in the last 7 days."
        }
    }
    catch {
        Write-Host "     Log not found or inaccessible: $($_.Exception.Message)"
    }
}

Write-Host "`n=== 4. Current session/listener state (qwinsta) ===" -ForegroundColor Cyan
qwinsta