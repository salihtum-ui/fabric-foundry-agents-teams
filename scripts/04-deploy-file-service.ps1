<#
.SYNOPSIS
  Builds and deploys the file service (PNG charts, PNG dashboards, Excel, PowerPoint) to Azure Container Apps.

.DESCRIPTION
  Foundry agents published to Teams / Microsoft 365 Copilot cannot hand out Code Interpreter files
  (sandbox:/mnt/data links render as empty links there). The agent calls this service through an OpenAPI tool
  instead, and the service returns public HTTPS download links (unguessable token, expires after retentionDays).

  Idempotent. Creates in the Foundry resource group:
    - Azure Container Registry (Basic) + cloud build of file-service/Dockerfile (az acr build: no local Docker needed)
    - Container Apps environment and app (1 replica, external HTTPS ingress, API key stored as a secret)
  Branding (colours, name, disclaimer, number format, optional logos) comes from fileService.branding.
  Writes fileService.url / apiKey to config\state.local.json (git-ignored).

  Files live on the replica's local disk; a restart or redeploy clears them. For durable files, mount an Azure Files
  share or switch _store() in app.py to Blob Storage with SAS links.
#>
param([string]$ConfigPath, [switch]$RotateKey)
. "$PSScriptRoot\common.ps1" -ConfigPath $ConfigPath
Assert-AzLogin

$ErrorActionPreference = 'Continue'   # az writes warnings to stderr; failures are checked with $LASTEXITCODE
$rg = $CFG.foundry.resourceGroup
$loc = $CFG.foundry.location
$fsCfg = $CFG.fileService
$app = if (Test-Set $fsCfg.appName) { $fsCfg.appName } else { 'agent-files' }
$retention = if ($fsCfg.retentionDays) { [string]$fsCfg.retentionDays } else { '7' }
$b = $fsCfg.branding

$rgId = Invoke-Az group show -n $rg --query id -o tsv
if (-not $rgId) { throw "Resource group $rg not found (run 03-provision-foundry.ps1 or create it)." }
$md5 = [Security.Cryptography.MD5]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($rgId.ToLower()))
$acr = 'agentfiles' + (-join ($md5[0..3] | ForEach-Object { $_.ToString('x2') }))
$envName = "$app-env"

foreach ($p in 'Microsoft.App', 'Microsoft.ContainerRegistry', 'Microsoft.OperationalInsights') {
  if ((Invoke-Az provider show -n $p --query registrationState -o tsv) -ne 'Registered') { Invoke-Az provider register -n $p --wait -o none }
}
Invoke-Az extension add -n containerapp --upgrade -y -o none

# Build context = file-service + optional logos (copied, so logos never need to be committed).
$ctx = Join-Path ([IO.Path]::GetTempPath()) "agent-files-build-$([guid]::NewGuid().ToString('N').Substring(0,8))"
Copy-Item (Join-Path $REPO 'file-service') $ctx -Recurse
Remove-Item (Join-Path $ctx '__pycache__') -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force (Join-Path $ctx 'assets') | Out-Null
if (Test-Set $b.logo) { Copy-Item (Resolve-RepoPath $b.logo) (Join-Path $ctx 'assets\logo.png') }
if (Test-Set $b.logoWhite) { Copy-Item (Resolve-RepoPath $b.logoWhite) (Join-Path $ctx 'assets\logo-white.png') }

if (-not (Invoke-Az acr show -n $acr -g $rg --query name -o tsv)) {
  Write-Host "Creating container registry $acr"
  Invoke-Az acr create -n $acr -g $rg -l $loc --sku Basic --admin-enabled true -o none
  if ($LASTEXITCODE) { throw 'ACR creation failed' }
}
$tag = "agent-files:" + (Get-Date -Format 'yyyyMMddHHmmss')
Write-Host "Building $tag in ACR (cloud build, ~2-4 min)"
Invoke-Az acr build -r $acr -t $tag $ctx --no-logs -o none
$buildExit = $LASTEXITCODE
Remove-Item $ctx -Recurse -Force -ErrorAction SilentlyContinue
if ($buildExit) { throw 'ACR build failed (run: az acr build -r <acr> -t test file-service to see the logs)' }
$image = "$acr.azurecr.io/$tag"
$acrUser = Invoke-Az acr credential show -n $acr --query username -o tsv
$acrPwd = Invoke-Az acr credential show -n $acr --query 'passwords[0].value' -o tsv

if (-not (Invoke-Az containerapp env show -n $envName -g $rg --query name -o tsv)) {
  Write-Host "Creating Container Apps environment $envName"
  Invoke-Az containerapp env create -n $envName -g $rg -l $loc -o none
  if ($LASTEXITCODE) { throw 'Container Apps environment creation failed' }
}

$key = (Get-State).fileService.apiKey
if ($RotateKey -or -not (Test-Set $key)) {
  $bytes = New-Object byte[] 24
  [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
  $key = -join ($bytes | ForEach-Object { $_.ToString('x2') })
}

function Env-Pair([string]$Name, $Value, [string]$Default) {
  $v = if (Test-Set $Value) { [string]$Value } else { $Default }
  if ($v) { "$Name=$v" }
}
$envVars = @(
  'API_KEY=secretref:api-key', "RETENTION_DAYS=$retention",
  (Env-Pair 'BRAND_NAME' $b.name $CFG.solution.name),
  (Env-Pair 'BRAND_PRIMARY' $b.primaryColor '#0F6CBD'),
  (Env-Pair 'BRAND_ACCENT' $b.accentColor '#F7630C'),
  (Env-Pair 'BRAND_DISCLAIMER' $b.disclaimer ''),
  (Env-Pair 'NUMBER_LOCALE' $b.numberLocale 'en'),
  (Env-Pair 'CURRENCY_SYMBOL' $b.currencySymbol '$')
) | Where-Object { $_ }

if (Invoke-Az containerapp show -n $app -g $rg --query name -o tsv) {
  Write-Host "Updating container app $app"
  Invoke-Az containerapp secret set -n $app -g $rg --secrets "api-key=$key" -o none
  Invoke-Az containerapp update -n $app -g $rg --image $image --set-env-vars @envVars -o none
} else {
  Write-Host "Creating container app $app"
  Invoke-Az containerapp create -n $app -g $rg --environment $envName --image $image `
    --registry-server "$acr.azurecr.io" --registry-username $acrUser --registry-password $acrPwd `
    --ingress external --target-port 8000 --min-replicas 1 --max-replicas 1 --cpu 1 --memory 2Gi `
    --secrets "api-key=$key" --env-vars @envVars -o none
}
if ($LASTEXITCODE) { throw 'Container app deployment failed' }
$fqdn = Invoke-Az containerapp show -n $app -g $rg --query properties.configuration.ingress.fqdn -o tsv
$url = "https://$fqdn"

$ok = $false
for ($i = 0; $i -lt 30 -and -not $ok; $i++) {
  try { $ok = (Invoke-RestMethod "$url/healthz" -TimeoutSec 10).status -eq 'ok' } catch { Start-Sleep 10 }
}
if (-not $ok) { Write-Warning "Health check did not pass yet: $url/healthz" }

Set-StateValue 'fileService' ([pscustomobject]@{ url = $url; apiKey = $key; app = $app; acr = $acr })
Write-Host "File service ready: $url (url and API key saved to $STATE_PATH)"
