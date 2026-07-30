$tenant   = Read-Host "Enter tenant hostname (e.g. mattlab2026.delinea.app)"
$cred     = Get-Credential -Message "Enter Platform Service User credentials"
$clientId     = $cred.UserName
$clientSecret = $cred.GetNetworkCredential().Password

$BaseURL = "https://$tenant/identity"

$ServiceUserAccessToken = curl.exe "$BaseURL/api/oauth2/token/xpmplatform" `
  --header 'Content-Type: application/x-www-form-urlencoded' `
  --data-urlencode 'grant_type=client_credentials' `
  --data-urlencode 'scope=xpmheadless' `
  --data-urlencode "client_id=$clientId" `
  --data-urlencode "client_secret=$clientSecret" 2> $null

$jsonResponse = $ServiceUserAccessToken | ConvertFrom-Json
$accessToken = $jsonResponse.access_token

if (-not $accessToken) {
    Write-Warning "No access token retrieved. Raw response:"
    $ServiceUserAccessToken
    return
}
Write-Host "Token retrieved successfully."

$headers = @{ "Authorization" = "Bearer $accessToken" }

$response = Invoke-RestMethod "$BaseURL/api/CDirectoryService/GetUsers" `
  -Method Post `
  -Headers $headers `
  -ContentType "application/json" `
  -Body '{"Args": {"PageNumber": 0, "PageSize": 1000}}'

$users = $response.Result.Results | ForEach-Object {
    [PSCustomObject]@{
        UUID        = $_.Row.Uuid
        Username    = $_.Row.Name
        DisplayName = $_.Row.DisplayName
        Email       = $_.Row.Mail
        Mobile      = $_.Row.MobileNumber
    }
}

$users | Format-Table -AutoSize