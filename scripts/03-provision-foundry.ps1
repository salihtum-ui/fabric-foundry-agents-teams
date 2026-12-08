<#
.SYNOPSIS
  Provisions the Microsoft Foundry resource, project and model deployment, and grants the signed-in user Foundry roles.

.DESCRIPTION
  Idempotent. Creates (in foundry.subscriptionId / foundry.resourceGroup / foundry.location):
    - an AIServices account with project management enabled (custom sub-domain = foundry.account)
    - a Foundry project (foundry.project)
    - a model deployment (foundry.model.name / version / sku / capacity)
  Skip this script if you already have a Foundry project: just fill foundry.* in the config.

  Check model availability in your region first:
    az cognitiveservices model list -l <location> --query "[?model.name=='gpt-5.4-mini'].model.version" -o tsv
#>
param([string]$ConfigPath)
. "$PSScriptRoot\common.ps1" -ConfigPath $ConfigPath
Assert-AzLogin

$f = $CFG.foundry
foreach ($k in 'subscriptionId', 'resourceGroup', 'location', 'account', 'project') { if (-not (Test-Set $f.$k)) { throw "foundry.$k is not set." } }
$armId = Get-FoundryArmId
$arm = "https://management.azure.com$armId"
$tok = Get-AzToken 'https://management.azure.com'

Invoke-Az group create -n $f.resourceGroup -l $f.location -o none
if ($LASTEXITCODE) { throw "Could not create resource group $($f.resourceGroup)." }

Write-Host "Foundry account $($f.account)"
Invoke-Json PUT "${arm}?api-version=2025-06-01" $tok @{
  location   = $f.location; kind = 'AIServices'; sku = @{ name = 'S0' }; identity = @{ type = 'SystemAssigned' }
  properties = @{ allowProjectManagement = $true; customSubDomainName = $f.account; publicNetworkAccess = 'Enabled' }
} | Out-Null
for ($i = 0; $i -lt 60; $i++) {
  $state = (Invoke-Json GET "${arm}?api-version=2025-06-01" $tok).properties.provisioningState
  if ($state -in 'Succeeded', 'Failed') { break }
  Start-Sleep 10
}
if ($state -ne 'Succeeded') { throw "Foundry account provisioning: $state" }

Write-Host "Project $($f.project)"
$projName = if (Test-Set $f.projectDisplayName) { $f.projectDisplayName } else { $f.project }
Invoke-Json PUT "$arm/projects/$($f.project)?api-version=2025-06-01" $tok @{
  location = $f.location; identity = @{ type = 'SystemAssigned' }
  properties = @{ displayName = $projName; description = $CFG.foundry.agentDescription }
} | Out-Null

$m = $f.model
Write-Host "Model deployment $($m.name) $($m.version) ($($m.sku), capacity $($m.capacity))"
Invoke-Json PUT "$arm/deployments/$($m.name)?api-version=2025-06-01" $tok @{
  sku        = @{ name = $m.sku; capacity = [int]$m.capacity }
  properties = @{ model = @{ format = 'OpenAI'; name = $m.name; version = $m.version } }
} | Out-Null

# Role names differ between tenants (Azure AI User / Foundry User...); assign whichever exist.
$me = Invoke-Az ad signed-in-user show --query id -o tsv
foreach ($role in 'Azure AI User', 'Azure AI Project Manager', 'Foundry User', 'Foundry Project Manager') {
  Invoke-Az role assignment create --assignee-object-id $me --assignee-principal-type User --role $role --scope $armId -o none
  if ($LASTEXITCODE -eq 0) { Write-Host "  role: $role" }
}
Write-Host "Foundry project endpoint: $(Get-FoundryEndpoint)"
