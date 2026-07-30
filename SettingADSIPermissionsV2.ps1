#Requires -Modules ActiveDirectory
<#
.SYNOPSIS
    Configures minimum Active Directory permissions for a Delinea Secret Server RPC service account.
 
.DESCRIPTION
    Automates the following two sections from the Delinea Secret Server docs:
 
      1. Setting ADSI Permissions
         Grants Read on CN=Password Settings Container,CN=System,<DomainDN>
 
      2. Setting Delegate Control Permissions
         Delegates the following permissions on User objects within the target OU (or domain root):
           - Change Password / Reset Password
           - Read / Write lockoutTime
           - Read / Write pwdLastSet
           - Read / Write UserAccountControl
 
    Uses dsacls.exe throughout — no .NET LDAP binding required.
 
.PARAMETER RPCAccountSamAccountName
    SAM account name of the Delinea Secret Server RPC service account (e.g. svc_ss_rpc).
 
.PARAMETER TargetOU
    Distinguished name of the OU to delegate RPC control permissions to.
    Defaults to the domain root if omitted.
 
.PARAMETER DomainDN
    Domain distinguished name (e.g. DC=corp,DC=contoso,DC=com).
    Auto-detected from the current domain if omitted.
 
.EXAMPLE
    .\Set-DelineaRPCPermissions.ps1 -RPCAccountSamAccountName "svc_ss_rpc"
 
.EXAMPLE
    .\Set-DelineaRPCPermissions.ps1 -RPCAccountSamAccountName "svc_ss_rpc" `
        -TargetOU "OU=Managed Accounts,DC=corp,DC=contoso,DC=com"
 
.EXAMPLE
    .\Set-DelineaRPCPermissions.ps1 -RPCAccountSamAccountName "svc_ss_rpc" -WhatIf
 
.NOTES
    Must be run on a Domain Controller or a machine with dsacls.exe in PATH (included with RSAT).
    Requires Domain Admin (or equivalent) rights.
#>
 
[CmdletBinding(SupportsShouldProcess)]
param (
    [Parameter(Mandatory)]
    [string]$RPCAccountSamAccountName,
 
    [Parameter()]
    [string]$TargetOU,
 
    [Parameter()]
    [string]$DomainDN
)
 
$ErrorActionPreference = 'Stop'
 
# ── Verify dsacls.exe is available ────────────────────────────────────────────
 
if (-not (Get-Command dsacls.exe -ErrorAction SilentlyContinue)) {
    Write-Error "dsacls.exe not found. Run this script on a Domain Controller or a machine with RSAT installed."
    exit 1
}
 
# ── Resolve domain and account ────────────────────────────────────────────────
 
$domain = Get-ADDomain
if (-not $DomainDN) { $DomainDN = $domain.DistinguishedName }
if (-not $TargetOU)  { $TargetOU  = $DomainDN }
 
$netbiosDomain = $domain.NetBIOSName
 
try {
    $rpcAccount = Get-ADUser -Identity $RPCAccountSamAccountName -ErrorAction Stop
} catch {
    Write-Error "Could not find AD account '$RPCAccountSamAccountName'. Verify the SAM account name and try again."
    exit 1
}
 
# dsacls expects DOMAIN\sAMAccountName
$accountArg = "$netbiosDomain\$RPCAccountSamAccountName"
 
Write-Host "`nAccount    : $($rpcAccount.DistinguishedName)" -ForegroundColor Cyan
Write-Host "Target OU  : $TargetOU"                          -ForegroundColor Cyan
Write-Host "Domain DN  : $DomainDN`n"                        -ForegroundColor Cyan
 
 
# ── Helper: run dsacls and check exit code ────────────────────────────────────
 
function Invoke-Dsacls {
    param(
        [string]$ObjectDN,
        [string]$GrantArg,   # everything after /G — e.g. "DOMAIN\acct:RP;lockoutTime;user"
        [string]$Label,
        [switch]$Inherited   # adds /I:S (apply to child objects)
    )
 
    $inheritFlag = if ($Inherited) { '/I:S' } else { '' }
    $cmd         = "dsacls.exe `"$ObjectDN`" /G `"${accountArg}:${GrantArg}`" $inheritFlag".Trim()
 
    if ($PSCmdlet.ShouldProcess($ObjectDN, "dsacls /G `"${accountArg}:${GrantArg}`"")) {
        $output = & dsacls.exe "$ObjectDN" /G "${accountArg}:${GrantArg}" $(if ($Inherited) { '/I:S' }) 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "  [!] dsacls failed for '$Label' (exit $LASTEXITCODE): $output"
        } else {
            Write-Host "  [+] $Label" -ForegroundColor Green
        }
    } else {
        # -WhatIf path — just show what would run
        Write-Host "  [?] WhatIf: $cmd" -ForegroundColor DarkCyan
    }
}
 
 
# ══════════════════════════════════════════════════════════════════════════════
# STEP 1 — ADSI Permissions
#          Grant Read on CN=Password Settings Container
# ══════════════════════════════════════════════════════════════════════════════
 
Write-Host "--- Step 1: ADSI Permissions ---" -ForegroundColor Yellow
 
$pscDN = "CN=Password Settings Container,CN=System,$DomainDN"
 
# RP = Read Property (generic read on the container itself, no inheritance needed)
Invoke-Dsacls -ObjectDN $pscDN -GrantArg 'RP' -Label "Read on CN=Password Settings Container"
 
 
# ══════════════════════════════════════════════════════════════════════════════
# STEP 2 — Delegate Control Permissions
#          Property-specific ACEs on User objects within the target OU
# ══════════════════════════════════════════════════════════════════════════════
 
Write-Host "`n--- Step 2: Delegate Control Permissions on '$TargetOU' ---" -ForegroundColor Yellow
 
# dsacls permission strings:
#   CA  = Control Access (extended right)  — Change/Reset Password
#   RP  = Read Property
#   WP  = Write Property
#   /I:S = Inherit to child objects (Sub-objects)
#   ;property;user  = scoped to that attribute on user objects
 
Invoke-Dsacls -ObjectDN $TargetOU -GrantArg 'CA;Change Password;user'      -Label 'Change Password'          -Inherited
Invoke-Dsacls -ObjectDN $TargetOU -GrantArg 'CA;Reset Password;user'       -Label 'Reset Password'           -Inherited
Invoke-Dsacls -ObjectDN $TargetOU -GrantArg 'RP;lockoutTime;user'          -Label 'Read lockoutTime'         -Inherited
Invoke-Dsacls -ObjectDN $TargetOU -GrantArg 'WP;lockoutTime;user'          -Label 'Write lockoutTime'        -Inherited
Invoke-Dsacls -ObjectDN $TargetOU -GrantArg 'RP;pwdLastSet;user'           -Label 'Read pwdLastSet'          -Inherited
Invoke-Dsacls -ObjectDN $TargetOU -GrantArg 'WP;pwdLastSet;user'           -Label 'Write pwdLastSet'         -Inherited
Invoke-Dsacls -ObjectDN $TargetOU -GrantArg 'RP;userAccountControl;user'   -Label 'Read userAccountControl'  -Inherited
Invoke-Dsacls -ObjectDN $TargetOU -GrantArg 'WP;userAccountControl;user'   -Label 'Write userAccountControl' -Inherited
 
Write-Host "`n=== Complete — verify permissions in ADSI Edit and AD Users & Computers. ===`n" -ForegroundColor Magenta