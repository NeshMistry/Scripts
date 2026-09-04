# Parameters (positional, same as the original working script)
# 0: Platform URL  (e.g. https://example.delinea.app)
# 1: Client ID     (Service Account Username - NO @domain)
# 2: Client Secret
# 3: Target User ID (The user receiving access)
# 4: Folder Name   (top-level folder name, typically the user's username)
#
# Creates the following tree under $PFolderBaseID:
#
#     <FolderName>
#       |-- Managed     (read-only for target user)
#       |-- Unmanaged   (full self-service for target user)
#
# Each level has its OWN configurable owners, secret policy, and allowed
# template list. The script is idempotent at the folder level: if any of the
# three folders already exists it is left alone and the script continues with
# the next one.

if ($args.count -lt 5) {
    Write-Error "Missing arguments. Usage: .\Script.ps1 <PlatformURL> <ClientID> <ClientSecret> <TargetUserID> <FolderName>"
    exit
}

$PlatformUrl  = $args[0]
$ClientID     = "$($args[1])" # Force string
$ClientSecret = "$($args[2])"
$TargetUserID = $args[3]
$FolderName   = $args[4]

# ============================================================================
# CONFIGURATION
# ============================================================================
# Parent folder under which the top-level user folder will be created.
# "0" means root.
$PFolderBaseID = "0"

# ---------- TOP-LEVEL FOLDER (named after the user) ----------
# Owners get Owner / Owner role.
$TopFolderOwnerUsers   = @("Administrator")
$TopFolderOwnerGroups  = @("Folder Administrators")
# Allowed secret template IDs (empty = no restriction). Look these up in
# Secret Server: Admin > Secret Templates, ID column.
$TopAllowedTemplateIDs = @()
# Secret policy ID. -1 = inherit from parent.
$TopSecretPolicyId     = -1
# Target user's role on the TOP folder. View/List lets them navigate down
# into Managed and Unmanaged without granting any rights on the top folder
# itself.
$TopTargetFolderRole   = "View"
$TopTargetSecretRole   = "List"

# ---------- MANAGED SUBFOLDER (read-only for the target user) ----------
$ManagedOwnerUsers         = @("Administrator")
$ManagedOwnerGroups        = @("Folder Administrators")
$ManagedAllowedTemplateIDs = @()    # e.g. @(6001, 6003) for AD / Windows / SSH
$ManagedSecretPolicyId     = -1     # e.g. ID of "Privileged Accounts" policy
$ManagedTargetFolderRole   = "View"
$ManagedTargetSecretRole   = "List"

# ---------- UNMANAGED SUBFOLDER (self-service for the target user) ----------
$UnmanagedOwnerUsers         = @("Administrator")
$UnmanagedOwnerGroups        = @("Folder Administrators")
$UnmanagedAllowedTemplateIDs = @()  # e.g. @(2, 6010) for Password / Web Password
$UnmanagedSecretPolicyId     = -1   # e.g. ID of "Unmanaged Accounts" policy
$UnmanagedTargetFolderRole   = "Owner"
$UnmanagedTargetSecretRole   = "Owner"
# ============================================================================


function Log-Debug {
    param([string]$Message)
    $Time = Get-Date -Format "HH:mm:ss"
    Write-Host "[$Time] $Message" -ForegroundColor Cyan
}

function Get-PlatformToken {
    param ($Url, $Id, $Secret)
    Log-Debug "Requesting Access Token..."

    $auth_payload = @{
        client_id     = $Id
        client_secret = $Secret
        scope         = "xpmheadless"
        grant_type    = "client_credentials"
    }

    $tokenUrl = "$Url/identity/api/oauth2/token/xpmplatform"

    try {
        $response = Invoke-RestMethod $tokenUrl -Method Post -Body $auth_payload -ErrorAction Stop
        return $response.access_token
    }
    catch {
        $err = $_.Exception.Message
        if ($_.Exception.Response) {
            try {
                $reader = New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream())
                $err = $reader.ReadToEnd()
            } catch {}
        }
        Throw "Token Error: $err"
    }
}

# Returns the folder ID if an *exact* name match exists under $ParentId, else $null.
# The API's searchText is a substring match, so we filter again client-side.
function Find-Folder {
    param($Application, $Headers, $ParentId, $Name)
    $r = Invoke-RestMethod "$Application/api/v1/folders?filter.parentFolderId=$ParentId&filter.searchText=$Name" -Method 'GET' -Headers $Headers
    if ($r.total -lt 1) { return $null }
    $exact = $r.records | Where-Object { $_.folderName -eq $Name }
    if ($exact) { return $exact[0].id }
    return $null
}

function New-PlatformFolder {
    param(
        $Application,
        $Headers,
        $Name,
        $ParentId,
        [int]$SecretPolicyId = -1
    )
    # If no specific policy, inherit; otherwise apply the supplied policy.
    $inheritPolicy = if ($SecretPolicyId -le 0) { "true" } else { "false" }
    $body = @{
        "folderName"          = "$Name"
        "folderTypeId"        = "1"
        "parentFolderId"      = "$ParentId"
        "inheritPermissions"  = "false"
        "inheritSecretPolicy" = "$inheritPolicy"
        "secretPolicyId"      = "$SecretPolicyId"
    }
    $result = Invoke-RestMethod "$Application/api/v1/folders" -Method 'POST' -Headers $Headers -Body $body
    return $result.id
}

function Add-OwnerUserPermissions {
    param($Application, $Headers, $FolderId, $Users)
    foreach ($u in $Users) {
        Log-Debug "  Adding owner user: $u"
        $get = Invoke-RestMethod "$Application/api/v1/users/lookup?filter.includeInactive=false&filter.searchFields=username&filter.searchText=$u" -Method 'GET' -Headers $Headers
        if ($get.records.count -gt 0) {
            $body = @{
                "breakInheritance"     = "true"
                "folderAccessRoleName" = "Owner"
                "folderId"             = "$FolderId"
                "userId"               = "$($get.records[0].id)"
                "secretAccessRoleName" = "Owner"
            }
            $null = Invoke-RestMethod "$Application/api/v1/folder-permissions" -Method 'POST' -Headers $Headers -Body $body
        } else {
            Log-Debug "    WARN: User '$u' not found."
        }
    }
}

function Add-OwnerGroupPermissions {
    param($Application, $Headers, $FolderId, $Groups)
    foreach ($g in $Groups) {
        Log-Debug "  Adding owner group: $g"
        $get = Invoke-RestMethod "$Application/api/v1/groups?filter.includeInactive=false&filter.searchText=$g" -Method 'GET' -Headers $Headers
        if ($get.records.count -gt 0) {
            $body = @{
                "breakInheritance"     = "true"
                "folderAccessRoleName" = "Owner"
                "folderId"             = "$FolderId"
                "groupId"              = "$($get.records[0].id)"
                "secretAccessRoleName" = "Owner"
            }
            $null = Invoke-RestMethod "$Application/api/v1/folder-permissions" -Method 'POST' -Headers $Headers -Body $body
        } else {
            Log-Debug "    WARN: Group '$g' not found."
        }
    }
}

function Add-TargetUserPermission {
    param($Application, $Headers, $FolderId, $UserId, $FolderRole, $SecretRole)
    Log-Debug "  Adding target user (ID: $UserId) as $FolderRole / $SecretRole"
    $body = @{
        "breakInheritance"     = "true"
        "folderAccessRoleName" = "$FolderRole"
        "folderId"             = "$FolderId"
        "userId"               = "$UserId"
        "secretAccessRoleName" = "$SecretRole"
    }
    $null = Invoke-RestMethod "$Application/api/v1/folder-permissions" -Method 'POST' -Headers $Headers -Body $body
}

function Set-AllowedTemplates {
    param($Application, $Headers, $FolderId, $TemplateIds)
    if (-not $TemplateIds -or $TemplateIds.Count -lt 1) { return }
    Log-Debug "  Setting allowed templates on folder $FolderId : $($TemplateIds -join ', ')"
    $bodyObj  = @{ "data" = @{ "allowedTemplates" = $TemplateIds } }
    $bodyJson = $bodyObj | ConvertTo-Json -Depth 3
    $null = Invoke-RestMethod "$Application/api/v1/folder/$FolderId" -Method 'PATCH' -ContentType "application/json" -Headers $Headers -Body $bodyJson
}

# Ensures the service account KEEPS Owner on the folder it created. When a
# folder is created with inheritance broken, Secret Server auto-grants the
# creating account Owner/Owner, so on the normal path this simply confirms and
# leaves that entry in place (this replaces the previous "remove" step, which
# deleted it). If the entry is somehow absent, it is (re)added as Owner/Owner
# via a username lookup. Matches by userName OR userDisplayName against the
# OAuth2 ClientId (platform service accounts surface that way). Idempotent.
function Confirm-ServiceAccountOwner {
    param($Application, $Headers, $FolderId, $ClientID)
    $perms = Invoke-RestMethod "$Application/api/v1/folder-permissions?filter.folderId=$FolderId" -Method 'GET' -Headers $Headers
    $svc   = $perms.records | Where-Object {
        $_.userName -eq $ClientID -or $_.userDisplayName -eq $ClientID
    }

    if ($svc) {
        $role = ($svc | Select-Object -First 1).folderAccessRoleName
        Log-Debug "  Service account '$ClientID' retained on folder $FolderId (folder role: $role)."
        return
    }

    # Not present (unexpected on a folder this account just created) — grant it.
    Log-Debug "  Service account '$ClientID' not present on folder $FolderId; granting Owner."
    $get = Invoke-RestMethod "$Application/api/v1/users/lookup?filter.includeInactive=false&filter.searchFields=username&filter.searchText=$ClientID" -Method 'GET' -Headers $Headers
    if ($get.records.count -lt 1) {
        Log-Debug "  WARN: Service account '$ClientID' not found via lookup; could not grant Owner on folder $FolderId."
        return
    }
    $body = @{
        "breakInheritance"     = "true"
        "folderAccessRoleName" = "Owner"
        "folderId"             = "$FolderId"
        "userId"               = "$($get.records[0].id)"
        "secretAccessRoleName" = "Owner"
    }
    $null = Invoke-RestMethod "$Application/api/v1/folder-permissions" -Method 'POST' -Headers $Headers -Body $body
    Log-Debug "  Granted Owner/Owner to service account '$ClientID' on folder $FolderId"
}

# Wraps the common pattern: create folder + apply owners + apply target user
# + apply allowed templates + confirm the service account keeps Owner.
# Idempotent at the folder level (returns existing ID untouched if the folder
# already exists).
function Invoke-CreateFolderWithPerms {
    param(
        $Application,
        $Headers,
        $ParentId,
        $Name,
        $OwnerUsers,
        $OwnerGroups,
        $TargetUserId,
        $TargetFolderRole,
        $TargetSecretRole,
        [int]$SecretPolicyId = -1,
        $AllowedTemplateIDs = @(),
        $ServiceAccountClientId
    )
    Log-Debug "Checking folder '$Name' under parent $ParentId..."
    $existing = Find-Folder -Application $Application -Headers $Headers -ParentId $ParentId -Name $Name
    if ($existing) {
        Log-Debug "Folder '$Name' already exists (id=$existing). Skipping create."
        return $existing
    }

    Log-Debug "Creating folder '$Name'..."
    $id = New-PlatformFolder -Application $Application -Headers $Headers -Name $Name -ParentId $ParentId -SecretPolicyId $SecretPolicyId
    Log-Debug "Created '$Name' (id=$id)"

    Add-OwnerUserPermissions        -Application $Application -Headers $Headers -FolderId $id -Users  $OwnerUsers
    Add-OwnerGroupPermissions       -Application $Application -Headers $Headers -FolderId $id -Groups $OwnerGroups
    Add-TargetUserPermission        -Application $Application -Headers $Headers -FolderId $id -UserId $TargetUserId -FolderRole $TargetFolderRole -SecretRole $TargetSecretRole
    Set-AllowedTemplates            -Application $Application -Headers $Headers -FolderId $id -TemplateIds $AllowedTemplateIDs
    Confirm-ServiceAccountOwner     -Application $Application -Headers $Headers -FolderId $id -ClientID $ServiceAccountClientId

    return $id
}

# ============================================================================
# MAIN
# ============================================================================
try {
    # 1. Authenticate
    $Token   = Get-PlatformToken -Url $PlatformUrl -Id $ClientID -Secret $ClientSecret
    $headers = @{ "Authorization" = "Bearer $Token" }
    Log-Debug "Authentication Successful."

    # 2. Discover Vault
    Log-Debug "Discovering Vault URL..."
    $vaults      = Invoke-RestMethod "$PlatformUrl/vaultbroker/api/vaults" -Method GET -Headers $headers -ErrorAction Stop
    $application = $vaults.vaults[0].connection.url
    Log-Debug "Target Vault: $application"

    # 3. Top-level folder
    $topId = Invoke-CreateFolderWithPerms `
        -Application            $application `
        -Headers                $headers `
        -ParentId               $PFolderBaseID `
        -Name                   $FolderName `
        -OwnerUsers             $TopFolderOwnerUsers `
        -OwnerGroups            $TopFolderOwnerGroups `
        -TargetUserId           $TargetUserID `
        -TargetFolderRole       $TopTargetFolderRole `
        -TargetSecretRole       $TopTargetSecretRole `
        -SecretPolicyId         $TopSecretPolicyId `
        -AllowedTemplateIDs     $TopAllowedTemplateIDs `
        -ServiceAccountClientId $ClientID

    # 4. Managed subfolder
    $managedId = Invoke-CreateFolderWithPerms `
        -Application            $application `
        -Headers                $headers `
        -ParentId               $topId `
        -Name                   "Managed" `
        -OwnerUsers             $ManagedOwnerUsers `
        -OwnerGroups            $ManagedOwnerGroups `
        -TargetUserId           $TargetUserID `
        -TargetFolderRole       $ManagedTargetFolderRole `
        -TargetSecretRole       $ManagedTargetSecretRole `
        -SecretPolicyId         $ManagedSecretPolicyId `
        -AllowedTemplateIDs     $ManagedAllowedTemplateIDs `
        -ServiceAccountClientId $ClientID

    # 5. Unmanaged subfolder
    $unmanagedId = Invoke-CreateFolderWithPerms `
        -Application            $application `
        -Headers                $headers `
        -ParentId               $topId `
        -Name                   "Unmanaged" `
        -OwnerUsers             $UnmanagedOwnerUsers `
        -OwnerGroups            $UnmanagedOwnerGroups `
        -TargetUserId           $TargetUserID `
        -TargetFolderRole       $UnmanagedTargetFolderRole `
        -TargetSecretRole       $UnmanagedTargetSecretRole `
        -SecretPolicyId         $UnmanagedSecretPolicyId `
        -AllowedTemplateIDs     $UnmanagedAllowedTemplateIDs `
        -ServiceAccountClientId $ClientID

    Log-Debug "Script Finished. Tree: top=$topId, managed=$managedId, unmanaged=$unmanagedId"

} Catch {
    Write-Error "FATAL ERROR: $_"
    if ($_.Exception.Response) {
        $reader = New-Object System.IO.StreamReader($_.Exception.Response.GetResponseStream())
        Write-Host "API RESPONSE: $($reader.ReadToEnd())" -ForegroundColor Red
    }
}
