<#
.SYNOPSIS
    Diagnoses and attempts to fix "You don't have an RDP listener. Check your registry."
    on a Windows Server intended to act as an RD Session Host.

.DESCRIPTION
    Checks, in order:
      1. fDenyTSConnections (local + effective/GPO-applied value)
      2. Which GPO is applying Remote Desktop policy (if any)
      3. Presence/health of the RDP-Tcp WinStation registry key
      4. TermService and dependent service states
      5. Windows Firewall rules for Remote Desktop
    Then offers to recreate the RDP-Tcp listener if it's missing, and restart services.

.NOTES
    Run AS ADMINISTRATOR on the affected server (e.g. APP-03).
#>

[CmdletBinding()]
param(
    [switch]$AttemptFix
)

Write-Host "=== 1. Checking fDenyTSConnections (local) ===" -ForegroundColor Cyan
$localKey = "HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server"
$localVal = Get-ItemProperty -Path $localKey -Name fDenyTSConnections -ErrorAction SilentlyContinue
if ($localVal) {
    $state = if ($localVal.fDenyTSConnections -eq 0) { "ENABLED (good)" } else { "DISABLED (this blocks RDP)" }
    Write-Host "  fDenyTSConnections = $($localVal.fDenyTSConnections)  -> Remote Desktop is $state"
} else {
    Write-Warning "  Could not read fDenyTSConnections from $localKey"
}

Write-Host "`n=== 2. Checking for GPO-managed policy (Group Policy path) ===" -ForegroundColor Cyan
$gpoKey = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services"
$gpoVal = Get-ItemProperty -Path $gpoKey -Name fDenyTSConnections -ErrorAction SilentlyContinue
if ($gpoVal) {
    $gpoState = if ($gpoVal.fDenyTSConnections -eq 0) { "ALLOWING RDP" } else { "BLOCKING RDP <-- likely cause" }
    Write-Host "  GPO fDenyTSConnections = $($gpoVal.fDenyTSConnections)  -> $gpoState" -ForegroundColor Yellow
    Write-Host "  This value is coming from Group Policy, NOT the local Settings app." -ForegroundColor Yellow
    Write-Host "  Run 'gpresult /h C:\Certs\gpresult.html' and check which GPO sets:" -ForegroundColor Yellow
    Write-Host "  Computer Configuration > Administrative Templates > Windows Components >" -ForegroundColor Yellow
    Write-Host "  Remote Desktop Services > Remote Desktop Session Host > Connections >" -ForegroundColor Yellow
    Write-Host "  'Allow users to connect remotely by using Remote Desktop Services'" -ForegroundColor Yellow
} else {
    Write-Host "  No GPO-level fDenyTSConnections policy found on this box." -ForegroundColor Green
}

Write-Host "`n=== 3. Checking RDP-Tcp WinStation registry key ===" -ForegroundColor Cyan
$winStationPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp"
$winStationExists = Test-Path $winStationPath
if ($winStationExists) {
    Write-Host "  RDP-Tcp WinStation key exists." -ForegroundColor Green
    $portNum = (Get-ItemProperty -Path $winStationPath -Name PortNumber -ErrorAction SilentlyContinue).PortNumber
    Write-Host "  Listening port configured: $portNum"
} else {
    Write-Warning "  RDP-Tcp WinStation key is MISSING. This matches 'check your registry' exactly."
}

Write-Host "`n=== 4. Checking Terminal Services related services ===" -ForegroundColor Cyan
$services = @("TermService", "UmRdpService", "SessionEnv")
foreach ($svc in $services) {
    $s = Get-Service -Name $svc -ErrorAction SilentlyContinue
    if ($s) {
        Write-Host "  $svc : $($s.Status) / StartType $($s.StartType)"
    } else {
        Write-Warning "  Service $svc not found."
    }
}

Write-Host "`n=== 5. Checking Windows Firewall rules for Remote Desktop ===" -ForegroundColor Cyan
Get-NetFirewallRule -DisplayGroup "Remote Desktop" -ErrorAction SilentlyContinue |
    Select-Object DisplayName, Enabled, Direction, Action |
    Format-Table -AutoSize

if (-not $AttemptFix) {
    Write-Host "`nRun this script again with -AttemptFix to have it try to repair what it can." -ForegroundColor Cyan
    return
}

Write-Host "`n=== Attempting fixes ===" -ForegroundColor Magenta

# Fix 1: local fDenyTSConnections
if ($localVal -and $localVal.fDenyTSConnections -ne 0) {
    Write-Host "Setting local fDenyTSConnections to 0..."
    Set-ItemProperty -Path $localKey -Name fDenyTSConnections -Value 0
}

# Fix 2: recreate RDP-Tcp WinStation key if missing
if (-not $winStationExists) {
    Write-Host "Recreating RDP-Tcp WinStation key from defaults..."
    New-Item -Path $winStationPath -Force | Out-Null
    New-ItemProperty -Path $winStationPath -Name "PortNumber" -PropertyType DWord -Value 3389 -Force | Out-Null
    New-ItemProperty -Path $winStationPath -Name "fEnableWinStation" -PropertyType DWord -Value 1 -Force | Out-Null
    New-ItemProperty -Path $winStationPath -Name "UserAuthentication" -PropertyType DWord -Value 1 -Force | Out-Null
    New-ItemProperty -Path $winStationPath -Name "SecurityLayer" -PropertyType DWord -Value 2 -Force | Out-Null
    Write-Warning "Recreated a MINIMAL RDP-Tcp key. This is a fallback — ideally restore it from a known-good server's exported .reg instead (see notes below)."
}

# Fix 3: restart services
Write-Host "Restarting TermService and dependents..."
try {
    Restart-Service -Name TermService -Force -ErrorAction Stop
    Write-Host "  TermService restarted." -ForegroundColor Green
}
catch {
    Write-Warning "  Could not restart TermService: $($_.Exception.Message). A reboot may be required instead."
}

# Fix 4: enable firewall group
Write-Host "Ensuring Remote Desktop firewall rules are enabled..."
Enable-NetFirewallRule -DisplayGroup "Remote Desktop" -ErrorAction SilentlyContinue

Write-Host "`n=== Done. Recheck the Settings > System > Remote Desktop page. If the GPO check above showed a policy, that must be fixed at the GPO level (or via a local/OU-scoped exception) or it will keep overriding this. ===" -ForegroundColor Magenta