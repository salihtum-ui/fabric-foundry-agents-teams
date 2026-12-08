<#
.SYNOPSIS
  Creates (a new version of) the Microsoft Foundry agent wired to Fabric IQ and to the file service.

.DESCRIPTION
  1. Project connections (ARM, category RemoteTool, authType UserEntraToken = on-behalf-of the signed-in user):
       semantic model  https://api.fabric.microsoft.com/v1/mcp/fabricaihub/integrations/m365
       ontology        https://api.fabric.microsoft.com/v1/mcp/dataPlane/workspaces/{ws}/items/{ontology}/ontologyEndpoint
       data agent      https://api.fabric.microsoft.com/v1/mcp/workspaces/{ws}/dataagents/{agent}/agent
     plus a CustomKeys connection holding the file-service API key (sent as the x-api-key header).
  2. Agent version (POST {project}/agents/{name}/versions): a prompt agent with fabric_iq_preview tools and an
     OpenAPI tool for the file service. Instructions come from templates\foundry\instructions.md.

  Each run creates a new agent version; Teams / M365 Copilot pick it up after 07-publish-to-m365.ps1.
  Code Interpreter is intentionally not attached: its sandbox: file links are empty in Teams / M365 Copilot.

.PARAMETER DryRun
  Writes the agent definition to out\foundry-agent-definition.json without creating connections or an agent version.
#>
param([string]$ConfigPath, [switch]$DryRun)
. "$PSScriptRoot\common.ps1" -ConfigPath $ConfigPath
Assert-AzLogin

$f = $CFG.foundry
$src = $CFG.fabric.dataAgent.sources
$state = Get-State
$endpoint = Get-FoundryEndpoint
$armProj = "https://management.azure.com$(Get-FoundryArmId)/projects/$($f.project)"
$connApi = 'api-version=2025-10-01-preview'
$fabricAudience = 'https://analysis.windows.net/powerbi/api'
$arm = if ($DryRun) { $null } else { Get-AzToken 'https://management.azure.com' }

# Creates or updates a project connection; returns its id (a placeholder in dry-run mode).
function Set-Connection([string]$Name, [hashtable]$Properties) {
  if ($DryRun) { return "<connection-id:$Name>" }
  (Invoke-Json PUT "$armProj/connections/${Name}?$connApi" $arm @{ properties = $Properties }).id
}

function Get-Label([string]$Key, [string]$Default) { if (Test-Set $f.toolLabels.$Key) { $f.toolLabels.$Key } else { $Default } }
function Get-ConnName([string]$Label) { (($f.agentName + '-' + $Label).ToLower() -replace '[^a-z0-9_-]', '-') }

$dataAgentId = Get-DataAgentId
$use = @{
  semanticModel = [bool]($f.tools.semanticModel -and $src.semanticModel -and (Test-Set $src.semanticModel.id))
  ontology      = [bool]($f.tools.ontology -and $src.ontology -and (Test-Set $src.ontology.id))
  dataAgent     = [bool]($f.tools.dataAgent -and (Test-Set $dataAgentId))
  fileService   = [bool]($f.tools.fileService)
}
if ($f.tools.dataAgent -and -not $use.dataAgent) { Write-Warning 'Data agent tool skipped: no data agent id (run 01-deploy-data-agent.ps1).' }

$servers = @()
if ($use.semanticModel) { $servers += @{ key = 'semanticModel'; label = (Get-Label 'semanticModel' 'semantic-model'); url = 'https://api.fabric.microsoft.com/v1/mcp/fabricaihub/integrations/m365' } }
if ($use.ontology) { $servers += @{ key = 'ontology'; label = (Get-Label 'ontology' 'ontology'); url = "https://api.fabric.microsoft.com/v1/mcp/dataPlane/workspaces/$WS/items/$($src.ontology.id)/ontologyEndpoint" } }
if ($use.dataAgent) { $servers += @{ key = 'dataAgent'; label = (Get-Label 'dataAgent' 'data-agent'); url = "https://api.fabric.microsoft.com/v1/mcp/workspaces/$WS/dataagents/$dataAgentId/agent" } }
if (-not $servers -and -not $use.fileService) { throw 'No tools enabled: check foundry.tools and the fabric sources.' }

# 1. Connections
$tools = @()
foreach ($s in $servers) {
  $name = Get-ConnName $s.label
  $cid = Set-Connection $name @{ category = 'RemoteTool'; authType = 'UserEntraToken'; target = $s.url; audience = $fabricAudience; isSharedToAll = $true }
  Write-Host "connection $name -> $($s.url)"
  $tools += @{ type = 'fabric_iq_preview'; project_connection_id = $cid; server_label = $s.label; server_url = $s.url; require_approval = 'never' }
}

$filesLabel = Get-Label 'fileService' 'files'
if ($use.fileService) {
  $fs = $state.fileService
  if (-not $fs -or -not (Test-Set $fs.url) -or -not (Test-Set $fs.apiKey)) { throw 'File service not deployed: run 04-deploy-file-service.ps1 or set foundry.tools.fileService to false.' }
  $name = Get-ConnName $filesLabel
  $cid = Set-Connection $name @{ category = 'CustomKeys'; authType = 'CustomKeys'; target = $fs.url; isSharedToAll = $true; credentials = @{ keys = @{ 'x-api-key' = $fs.apiKey } } }
  Write-Host "connection $name -> $($fs.url)"
  $spec = [IO.File]::ReadAllText((Join-Path $REPO 'file-service\openapi.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
  $spec.servers = @(@{ url = $fs.url })
  $tools += @{ type = 'openapi'; openapi = @{
      name        = $filesLabel
      description = 'Creates branded PNG charts, PNG dashboards, Excel workbooks and PowerPoint decks from data already retrieved, and returns HTTPS download links.'
      spec        = $spec
      auth        = @{ type = 'project_connection'; security_scheme = @{ project_connection_id = $cid } }
    }
  }
}

# 2. Instructions
$vars = @{
  AGENT_NAME           = $(if (Test-Set $CFG.m365.displayName) { $CFG.m365.displayName } else { $CFG.solution.name })
  SOLUTION_NAME        = $CFG.solution.name
  LANGUAGE             = $CFG.solution.language
  DISCLAIMER           = $CFG.solution.disclaimer
  FILES_LABEL          = $filesLabel
  SEMANTIC_MODEL_LABEL = (Get-Label 'semanticModel' 'semantic-model')
  ONTOLOGY_LABEL       = (Get-Label 'ontology' 'ontology')
  DATA_AGENT_LABEL     = (Get-Label 'dataAgent' 'data-agent')
  DATA_AGENT_NAME      = $CFG.fabric.dataAgent.displayName
}
if ($use.semanticModel) { $vars.SEMANTIC_MODEL_ID = $src.semanticModel.id; $vars.SEMANTIC_MODEL_NAME = $src.semanticModel.displayName }
if ($use.ontology) { $vars.ONTOLOGY_NAME = $src.ontology.displayName }
if ($src.lakehouse -and (Test-Set $src.lakehouse.id)) { $vars.LAKEHOUSE_NAME = $src.lakehouse.displayName }
$instructions = Expand-Template (Read-TextFile $f.instructionsFile) $vars $use

# 3. Agent version
$body = @{
  description = $f.agentDescription
  definition  = @{ kind = 'prompt'; model = $f.model.name; instructions = $instructions; tools = $tools }
}
if ($DryRun) {
  $out = Join-Path $REPO 'out'
  New-Item -ItemType Directory -Force $out | Out-Null
  [IO.File]::WriteAllText((Join-Path $out 'foundry-agent-definition.json'), (ConvertTo-JsonText $body), (New-Object Text.UTF8Encoding $false))
  [IO.File]::WriteAllText((Join-Path $out 'foundry-instructions.md'), $instructions, (New-Object Text.UTF8Encoding $false))
  Write-Host "Dry run: definition written to $out\foundry-agent-definition.json and foundry-instructions.md"
  return
}
$ai = Get-AzToken 'https://ai.azure.com/.default'
$agent = Invoke-Json POST "$endpoint/agents/$($f.agentName)/versions?api-version=v1" $ai $body
Set-StateValue 'foundryAgentVersion' $agent.version
Write-Host "Agent $($agent.name) version $($agent.version) with $($tools.Count) tools: $(($tools | ForEach-Object { if ($_.server_label) { $_.server_label } else { $_.openapi.name } }) -join ', ')"
Write-Host 'Next: scripts\06-test-foundry-agent.ps1, then scripts\07-publish-to-m365.ps1'
