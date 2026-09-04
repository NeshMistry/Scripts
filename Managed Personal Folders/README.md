# Platform-Managed Personal Folders (with Managed / Unmanaged subfolders)

PowerShell script and setup guide for an automated workflow in the Delinea Platform
that provisions a per-user privileged folder tree whenever a user is added to a
specific group. Built on top of Jake Needham's *Managed Personal Folders Script –
Platform Native Service User* (v1.0, 17/12/2025), extended to create two policy-
backed subfolders per user.

## What it creates

For each target user, the script creates the following tree under a configurable
parent folder (the "Staff" root, in the original guide):

```
Staff/
  <FolderName>                <- top-level folder (typically the username)
    |-- Managed               <- read-only for the target user, managed/rotated secrets
    |-- Unmanaged             <- full self-service for the target user, ad-hoc secrets
```

Each level has independently configurable owners, secret policy, and allowed
templates. The script is **idempotent at the folder level** — if any of the three
folders already exists it is left alone and the script continues with the next
one. Re-running for the same user is safe.

---

# Platform Setup Guide

The following steps mirror the original Delinea guide but are adjusted for the
three-folder tree. If you have already completed Steps 1–4 from the original
guide, you can skip ahead to Step 5.

## Prerequisites

1. **Admin access to Delinea Platform Tenant** — `https://<tenant>.delinea.app`.
2. **Configure WinRM for PowerShell** on the Distributed Engine servers:
   - [WinRM for PowerShell](https://docs.delinea.com/online-help/secret-server/api-scripting/scripting/powershell-scripts/powershell-winrm/configuring-winrm-powershell/index.htm)
   - [CredSSP for WinRM with PowerShell](https://docs.delinea.com/online-help/secret-server/api-scripting/scripting/powershell-scripts/powershell-winrm/configuring-winrm-powershell/index.htm)
   - [PowerShell Wellness Checker](http://updates.thycotic.net/tools/powershell.wellnesschecker.zip) (ignore network adapter error if domain joined) - Follow any remediation steps in this thoroughly, CredSSP Client and Server need to enabled on the server, but the group policy for 'Allow delegating fresh credentials' will need to be set using 'wsman/servername.FQDN' (case sensitive).
3. **Webservices enabled in Secret Server** — enabled out of the box on Platform.

## Step 1: Create a Service User

Create the identity that will run the automation.

1. Log in to the Delinea Platform.
2. Navigate to **Settings → Access → Users**.
3. Click **More → Add Service User**.
4. Enter a **Username** (e.g. `svc_folder_api@corp`) and **Display Name**.
5. Let the system generate a password — **copy and save it securely**, it is needed in Step 3.
6. Click **Save**.

## Step 2: Create Role and Assign Permissions

Define the permissions the Service User needs.

1. Navigate to **Settings → Access → Roles**.
2. Click **Create Role** and name it (e.g. `Folder API Role`).
3. Click **Add Permissions** and select:
   - Administer Secret Server Folders
   - Assign Secret Policy
   - View Identity Settings
   - View Other User/Group Permissions
   - View Platform Groups
   - View Platform Users
   - View Roles
   - View Secret Policy
   - View Secret Server Folders
   - View Secret Server Templates
4. Click **Save Permissions**.
5. Open the **Members** tab → **Add Member** → select the Service User from Step 1.

## Step 3: Create Web Password Secret

Store the Service User's credentials so the pipeline can read them at run time.

1. Navigate to **Secrets → Create Secret**.
2. Select the **Web Password** template.
3. Enter the **Username** and **Password** for the Service User (from Step 1).
4. Name the secret (e.g. `svc_folder_automation_creds`) and click **Create Secret**.
5. Open the **Sharing** tab → **Edit** → add the Service User and grant **View** access.

## Step 4: Create Local Groups

Create the trigger group (membership of which fires the pipeline) and the admin
group used as a folder owner.

1. Navigate to **Settings → Access → Groups**.
2. **Create Trigger Group:**
   - **Create Group → Local Group**.
   - Name: `Corp - Personal Folder Users`.
   - **Save**.
3. **Create Admin Group:**
   - **Create Group → Local Group**.
   - Name: `Corp - Personal Folder Admins`.
   - **Save**.
   - Add the Service User from Step 1 as a member.
## Step 5: Create Root Parent Folder & Assign Access

Create the parent folder under which each user's personal tree will live.

1. Navigate to **Secrets** (Folder view).
2. Right-click on **Folders** (or the desired parent path) and select **New Folder**.
3. Name the folder `Staff` (or any name you prefer).
4. Right-click the new folder → **Edit Permissions**.
5. Assign:
   - `Corp - Personal Folder Users` (Group) → **View** access.
   - `Corp - Personal Folder Admins` (Group) → **Owner** access.
   - Service User (from Step 1) → **Owner** access.
6. Click **Save**.
7. **Note the folder ID** — open the folder and copy the `folderId` from the URL.
   You will need this for `$PFolderBaseID` in Step 6.

## Step 5b (Optional): Create Secret Policies for Managed and Unmanaged

This step is only needed if you want different secret behaviour on the two
subfolders (the original guide does not cover this — it is specific to the
three-folder version). If you skip it, both subfolders will inherit from the
parent.

Typical pattern:

| Policy             | Purpose                                          | Suggested settings                                                                 |
| ------------------ | ------------------------------------------------ | ---------------------------------------------------------------------------------- |
| `Privileged Accounts` | Applied to **Managed** folder                  | Heartbeat enabled, auto-change passwords on schedule, RPC required, launcher-only |
| `Unmanaged Accounts`  | Applied to **Unmanaged** folder                | No heartbeat, no auto-change, manual rotation, no launcher restriction            |

1. Navigate to **Admin → Secret Policy**.
2. Click **Create New Secret Policy** and configure each policy as above.
3. **Save**, then re-open each policy and **note the numeric `Secret Policy ID`**
   from the URL — you will need these for `$ManagedSecretPolicyId` and
   `$UnmanagedSecretPolicyId` in Step 6.

You can also restrict each subfolder to specific secret templates. To find
template IDs go to **Admin → Secret Templates** and note the ID column. Common
choices:

- **Managed:** Active Directory Account, Windows Account, SSH Key Rotation, Unix Account (SSH)
- **Unmanaged:** Password, Web Password

## Step 6: Add the PowerShell Script to Platform

Import the automation logic.

1. Open `Platform-Managed-Personal-Folders-WithSubfolders.ps1` in a text editor.
2. Edit the **CONFIGURATION** block at the top of the script. The values you must
   review are:

   **Parent**
   - `$PFolderBaseID = "0"` — Set to the ID of the `Staff` folder from Step 5.

   **Top-level folder** (per-user folder)
   - `$TopFolderOwnerUsers = @("Administrator")` — replace `Administrator` with your platform admin username (or leave the service user out — it self-cleans).
   - `$TopFolderOwnerGroups = @("Folder Administrators")` — change to `"Corp - Personal Folder Admins"` (Step 4).
   - `$TopAllowedTemplateIDs = @()` — leave empty for no template restriction at the top level.
   - `$TopSecretPolicyId = -1` — `-1` means inherit from parent.
   - `$TopTargetFolderRole = "View"` / `$TopTargetSecretRole = "List"` — target user can navigate down but has no rights here.

   **Managed subfolder** (read-only for target user)
   - `$ManagedOwnerUsers` / `$ManagedOwnerGroups` — typically the same admins as the top folder.
   - `$ManagedAllowedTemplateIDs = @()` — populate with privileged template IDs (e.g. `@(6001, 6003)`).
   - `$ManagedSecretPolicyId = -1` — replace with the ID of your `Privileged Accounts` policy (Step 5b).
   - `$ManagedTargetFolderRole = "View"` / `$ManagedTargetSecretRole = "List"` — read-only for the user.

   **Unmanaged subfolder** (self-service for target user)
   - `$UnmanagedOwnerUsers` / `$UnmanagedOwnerGroups` — typically the same admins as the top folder.
   - `$UnmanagedAllowedTemplateIDs = @()` — populate with template IDs like `@(2, 6010)` for Password / Web Password.
   - `$UnmanagedSecretPolicyId = -1` — replace with the ID of your `Unmanaged Accounts` policy (Step 5b).
   - `$UnmanagedTargetFolderRole = "Owner"` / `$UnmanagedTargetSecretRole = "Owner"` — full self-service.

3. In Platform, navigate to **Settings → Secret Server Administration → Scripts**.
4. Click **Create New** and fill in:
   - **Name:** `Automation - Create Personal Folder Tree`
   - **Script Type:** PowerShell
   - **Type:** Untyped
   - **Script:** paste the full edited script content.
5. Click **Save**.

## Step 7: Create Event Pipeline and Event Policy

### A. Create the Event Pipeline

1. Navigate to **Settings → Secret Server Administration → Event Pipeline Policy**.
2. Click **Pipelines → Add Pipeline → Pipeline Type: User → Create**.
3. **Add Trigger:** `Added to Group`.
4. **Add Filter:** None.
5. **Add Task:**
   - Select **Run Script**.
   - Select the script `Automation - Create Personal Folder Tree`.
   - **Run Secret:** an account with permission to run PowerShell on the DEs (this is *not* the platform service account — typically an AD account with WinRM rights on the engine).
   - **Script Args:**
     ```
     "$[add:1]$url" "$[add:1]$username" "$[add:1]$password" "$targetuserid" "$targetuser.displayname"
     ```
   - **Run Site:** select the site configured for this engine.
   - **Additional Secret 1:** the Web Password secret from Step 3 (`svc_folder_automation_creds`).
6. Click **Save**.

### B. Create the Event Policy

1. Navigate to the **Event Policies** tab (under Event Pipelines).
2. Click **Add Policy**.
3. **Name:** `Policy - Trigger Personal Folders`.
4. **Pipeline:** select the pipeline you just created.
5. **Target:** select **Groups** → `Corp - Personal Folder Users`.
6. Click **Save** and ensure the policy is **Enabled**.

When a user is added to `Corp - Personal Folder Users` the pipeline will fire,
the engine will run the script under the Run Secret account, and the script will
provision the three-folder tree for that user.

---

# Reference

## Script Parameters

The script takes **5 positional arguments** in this order:

| Position | Name           | Description                                                       | Pipeline token            |
| -------- | -------------- | ----------------------------------------------------------------- | ------------------------- |
| 0        | `PlatformURL`  | e.g. `https://example.delinea.app`                                | `$[add:1]$url`            |
| 1        | `ClientID`     | OAuth2 client_id of the service account (no `@domain`)            | `$[add:1]$username`       |
| 2        | `ClientSecret` | OAuth2 client_secret                                              | `$[add:1]$password`       |
| 3        | `TargetUserID` | Numeric Secret Server user ID of the user receiving access        | `$targetuserid`           |
| 4        | `FolderName`   | Name of the top-level folder (typically the username)             | `$targetuser.displayname` |

### Manual invocation (for testing)

```powershell
.\Platform-Managed-Personal-Folders-WithSubfolders.ps1 `
    "https://example.delinea.app" `
    "svc_folder_api" `
    "abc123secretvalue" `
    "42" `
    "jsmith"
```

## Default target-user role per folder

| Folder    | Folder role | Secret role | Effect                                                |
| --------- | ----------- | ----------- | ----------------------------------------------------- |
| Top       | View        | List        | Can navigate down but no rights on the folder itself  |
| Managed   | View        | List        | Read-only — sees managed/rotated secrets, cannot edit |
| Unmanaged | Owner       | Owner       | Full self-service — can create, edit, delete secrets  |

## Permissions model

- Every folder is created with `inheritPermissions=false`. Configured owners and
  the target user are applied explicitly at each level.
- The service account is automatically added as Owner by the API when it creates
  each folder. The script removes that permission entry at the end of each folder
  creation, so the service account cannot see what it provisioned.
- Service-account removal matches on `userName` **or** `userDisplayName` against
  the supplied `ClientID`. This covers both classic and Platform-native OAuth2
  service accounts.

## Finding policy and template IDs

- **Secret Policy IDs** — Secret Server UI: *Admin → Secret Policy*, or
  `GET /api/v1/secret-policy/search`.
- **Template IDs** — Secret Server UI: *Admin → Secret Templates*, or
  `GET /api/v1/secret-templates`.

## Troubleshooting

| Symptom                                              | Likely cause / fix                                                                                                              |
| ---------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------- |
| `Token Error: ...`                                   | Wrong `ClientID` / `ClientSecret`, missing `xpmheadless` scope, or wrong `PlatformURL`.                                          |
| 401/403 at `Discovering Vault URL...`                | Service account lacks the role permissions in Step 2. Re-check role membership.                                                  |
| Folder created but no owners visible                 | Configured owner usernames/groups don't exist. Look for `WARN: User/Group not found` lines.                                      |
| Service account still owns the folder after run      | `WARN: Service account '...' not found` indicates the API returned the account under a different name. Check the printed `Current:` list and adjust `ClientID` to match. |
| Subfolder skipped on second run with stale perms     | Idempotency is folder-level only. Delete the folder manually and rerun for a clean apply.                                        |
| FolderName with spaces or special characters         | The script does not URL-encode `FolderName`. Avoid `$targetuser.displayname` if your users have spaces — switch to `$targetuser.username` in the pipeline Script Args. |
| Pipeline fires 3× per user-added-to-group event      | Known platform behaviour. Script is idempotent, so subsequent runs see existing folders and skip cleanly.                        |

## Files

- `Platform-Managed-Personal-Folders-WithSubfolders.ps1` — the script
- `README.md` — this file
