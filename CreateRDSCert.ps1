<#
.SYNOPSIS
    Requests a certificate from an internal (Enterprise) CA for use with Remote Desktop Services,
    and applies it either to an RDS Deployment (Connection Broker) or a standalone RDSH server.

.DESCRIPTION
    This does NOT create a true "self-signed" cert (those aren't trusted by clients).
    Instead it:
      1. Builds a certificate request (INF + REQ) with the correct EKUs/SANs for RDS
      2. Submits it to your internal CA via certreq
      3. Installs the issued cert into LocalMachine\My
      4. Exports it to PFX
      5. Applies it to RDS (Set-RDCertificate for a full deployment, or WMI binding for a single RDSH box)

.NOTES
    Run this AS ADMINISTRATOR on the target RDS server (e.g. APP-01 / APP-03 in your lab).
    Requires network/RPC access to the CA (e.g. DC-01) and that your account can enroll
    against the certificate template you specify (default: WebServer — clone it if you need
    "Server Authentication" + exportable private key, since the built-in WebServer template
    often isn't exportable/subject-alternative-name-friendly out of the box).
#>

[CmdletBinding()]
param(
    # CA config name, e.g. "DC-01.mistrylabs.com\MistryLabs-CA"
    [Parameter(Mandatory = $true)]
    [string]$CAConfig,

    # Certificate template name (Common Name, not display name)
    [Parameter(Mandatory = $false)]
    [string]$TemplateName = "WebServer",

    # Primary subject / CN — usually the RDS Connection Broker or RDSH FQDN
    [Parameter(Mandatory = $true)]
    [string]$Subject,

    # Additional DNS SANs (RD Web, RD Gateway, farm name, NetBIOS name, etc.)
    [Parameter(Mandatory = $false)]
    [string[]]$SubjectAltNames = @(),

    # Password to protect the exported PFX
    [Parameter(Mandatory = $true)]
    [securestring]$PfxPassword,

    # Where to drop the working files
    [string]$WorkingDir = "C:\Certs\RDS",

    # If this is a full RDS Deployment (Connection Broker present), set this true.
    # If false, script binds cert directly to the RDP-Tcp listener via WMI (single RDSH server).
    [switch]$IsRdsDeployment,

    # Only needed if -IsRdsDeployment is used and you're not running this on the broker itself
    [string]$ConnectionBroker
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path $WorkingDir)) {
    New-Item -Path $WorkingDir -ItemType Directory -Force | Out-Null
}

$infPath   = Join-Path $WorkingDir "RDSCertRequest.inf"
$reqPath   = Join-Path $WorkingDir "RDSCertRequest.req"
$cerPath   = Join-Path $WorkingDir "RDSCert.cer"
$pfxPath   = Join-Path $WorkingDir "RDSCert.pfx"

Write-Host "==> Building certificate request INF..." -ForegroundColor Cyan

# Build the SAN block (must include the primary Subject as a DNS entry too)
$allSans = @($Subject) + $SubjectAltNames | Select-Object -Unique
$sanLines = ($allSans | ForEach-Object { "dns=$_" }) -join "&"

$infContent = @"
[Version]
Signature="`$Windows NT`$"

[NewRequest]
Subject = "CN=$Subject"
KeySpec = 1
KeyLength = 2048
Exportable = TRUE
MachineKeySet = TRUE
SMIME = FALSE
PrivateKeyArchive = FALSE
UserProtected = FALSE
UseExistingKeySet = FALSE
ProviderName = "Microsoft RSA SChannel Cryptographic Provider"
ProviderType = 12
RequestType = PKCS10
KeyUsage = 0xa0

[EnhancedKeyUsageExtension]
OID=1.3.6.1.5.5.7.3.1 ; Server Authentication

[Extensions]
2.5.29.17 = "{text}"
_continue_ = "$sanLines"

[RequestAttributes]
CertificateTemplate = $TemplateName
"@

Set-Content -Path $infPath -Value $infContent -Encoding ascii

Write-Host "==> Generating CSR..." -ForegroundColor Cyan
certreq -new $infPath $reqPath

Write-Host "==> Submitting request to CA ($CAConfig)..." -ForegroundColor Cyan
certreq -submit -config $CAConfig $reqPath $cerPath

if (-not (Test-Path $cerPath)) {
    throw "Certificate was not returned. It may be pending CA manager approval — check the CA's Pending Requests, issue it, then re-run certreq -retrieve, or download the .cer manually and re-run from the 'accept' step."
}

Write-Host "==> Installing issued certificate into LocalMachine\My..." -ForegroundColor Cyan
certreq -accept $cerPath

# Find the cert we just installed (matches on subject CN, most recent NotBefore)
$cert = Get-ChildItem -Path Cert:\LocalMachine\My |
    Where-Object { $_.Subject -like "CN=$Subject*" } |
    Sort-Object NotBefore -Descending |
    Select-Object -First 1

if (-not $cert) {
    throw "Could not locate the newly installed certificate in the local machine store."
}

Write-Host "==> Found certificate, thumbprint: $($cert.Thumbprint)" -ForegroundColor Green

Write-Host "==> Exporting to PFX..." -ForegroundColor Cyan
Export-PfxCertificate -Cert $cert -FilePath $pfxPath -Password $PfxPassword | Out-Null

# ---- Apply to RDS ----
if ($IsRdsDeployment) {
    Write-Host "==> Applying certificate to RDS Deployment via Set-RDCertificate..." -ForegroundColor Cyan

    $rdsRoles = @("RDPublishing", "RDWebAccess", "RDRedirector", "RDGateway")
    $cbParam  = @{}
    if ($ConnectionBroker) { $cbParam["ConnectionBroker"] = $ConnectionBroker }

    foreach ($role in $rdsRoles) {
        try {
            Write-Host "    - Setting role: $role"
            Set-RDCertificate -Role $role -ImportPath $pfxPath -Password $PfxPassword -Force @cbParam
        }
        catch {
            Write-Warning "Could not set role '$role' (it may not be deployed): $($_.Exception.Message)"
        }
    }
}
else {
    Write-Host "==> Binding certificate directly to RDP-Tcp listener (single RDSH host)..." -ForegroundColor Cyan

    $wmiPath = "Win32_TSGeneralSetting"
    $tsSetting = Get-WmiObject -Class $wmiPath -Namespace "root\cimv2\terminalservices" `
        -Filter "TerminalName='RDP-tcp'"

    $tsSetting.SSLCertificateSHA1Hash = $cert.Thumbprint
    $tsSetting.Put() | Out-Null

    Write-Host "    RDP-Tcp listener now bound to thumbprint $($cert.Thumbprint)" -ForegroundColor Green
}

Write-Host "`n==> Done." -ForegroundColor Green
Write-Host "Certificate Subject : CN=$Subject"
Write-Host "SANs                : $($allSans -join ', ')"
Write-Host "Thumbprint          : $($cert.Thumbprint)"
Write-Host "PFX exported to     : $pfxPath"
Write-Host "`nRemember: clients (or the RDS servers themselves) need to trust the issuing CA's root cert,"
Write-Host "otherwise you'll still get the 'certificate not trusted' prompt even though it's CA-issued."