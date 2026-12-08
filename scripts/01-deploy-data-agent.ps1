<#
.SYNOPSIS
  Creates or updates a Microsoft Fabric data agent from config\agent.config.json.

.DESCRIPTION
  Builds the DataAgent item definition (instructions, data sources, table/column selections, descriptions and
  few-shot examples) and pushes it to both the draft and the published stage, so the agent is immediately
  usable through its MCP endpoint and by the Foundry agent.

  Supported sources (each optional, at least one required):
    - lakehouse      tables and columns are discovered from the SQL analytics endpoint (INFORMATION_SCHEMA),
                     filtered with includeTables / excludeTables, and enriched from descriptionsFile.
    - semanticModel  Power BI semantic model (measures and relationships are read by the agent itself).
    - ontology       Fabric IQ ontology; entity types are discovered from the ontology definition and enriched
                     from entityDescriptionsFile.

  The data agent id is written to config\state.local.json (dataAgentId).

  Publishing the data agent to Microsoft 365 Copilot / Teams is a portal step (Publish > "Publish to Agent Store"),
  see docs\teams-m365.md.

.PARAMETER DryRun
  Writes the generated definition to out\data-agent-definition\ instead of deploying it.
#>
param([string]$ConfigPath, [switch]$DryRun)
. "$PSScriptRoot\common.ps1" -ConfigPath $ConfigPath

$SCHEMA = 'https://developer.microsoft.com/json-schemas/fabric/item/dataAgent/definition'
$da = $CFG.fabric.dataAgent
$src = $da.sources
if (-not (Test-Set $WS)) { throw 'fabric.workspaceId is not set.' }
Assert-AzLogin

function New-Node([string]$Id, [string]$Name, [string]$Type, [bool]$Selected, $Description, $Children, [string]$DataType) {
  $n = [ordered]@{ id = $Id; is_selected = $Selected; display_name = $Name; type = $Type }
  if ($DataType) { $n.data_type = $DataType }
  $n.description = $Description
  $n.children = @($Children)
  $n
}

function Test-Like([string]$Name, $Patterns) {
  foreach ($p in @($Patterns)) { if ($p -and $Name -like $p) { return $true } }
  $false
}

# Reads table and column metadata from the lakehouse SQL analytics endpoint with an Entra token.
function Get-LakehouseColumns($Lakehouse) {
  $lh = Invoke-Fab GET "/workspaces/$WS/lakehouses/$($Lakehouse.id)"
  $server = $lh.properties.sqlEndpointProperties.connectionString
  if (-not $server) { throw "Lakehouse $($Lakehouse.displayName) has no SQL analytics endpoint yet." }
  $cn = New-Object System.Data.SqlClient.SqlConnection("Server=tcp:$server,1433;Database=$($lh.displayName);Encrypt=True;TrustServerCertificate=False;Connection Timeout=60")
  $cn.AccessToken = Get-AzToken 'https://database.windows.net/'
  $cn.Open()
  try {
    $cmd = $cn.CreateCommand()
    $cmd.CommandTimeout = 120
    $cmd.CommandText = @"
SELECT c.TABLE_SCHEMA, c.TABLE_NAME, c.COLUMN_NAME, c.DATA_TYPE
FROM INFORMATION_SCHEMA.COLUMNS c
JOIN INFORMATION_SCHEMA.TABLES t ON t.TABLE_SCHEMA = c.TABLE_SCHEMA AND t.TABLE_NAME = c.TABLE_NAME
WHERE t.TABLE_TYPE = 'BASE TABLE' AND c.TABLE_SCHEMA NOT IN ('sys', 'INFORMATION_SCHEMA', 'queryinsights')
ORDER BY c.TABLE_SCHEMA, c.TABLE_NAME, c.ORDINAL_POSITION
"@
    $rd = $cmd.ExecuteReader()
    $rows = @()
    while ($rd.Read()) { $rows += [pscustomobject]@{ schema = $rd.GetString(0); table = $rd.GetString(1); column = $rd.GetString(2); type = $rd.GetString(3) } }
    $rd.Close()
    $rows
  } finally { $cn.Close() }
}

function Get-LakehouseElements($Lakehouse) {
  $desc = Read-JsonFile $Lakehouse.descriptionsFile
  $include = if ($Lakehouse.includeTables) { $Lakehouse.includeTables } else { @('*') }
  try {
    $cols = Get-LakehouseColumns $Lakehouse
    Write-Host "  discovered $(@($cols | Select-Object schema, table -Unique).Count) tables from the SQL endpoint"
  } catch {
    if (-not $desc) { throw "Could not read the lakehouse schema ($($_.Exception.Message)) and no descriptionsFile to fall back on." }
    Write-Warning "Schema discovery failed ($($_.Exception.Message)); using the tables and columns listed in $($Lakehouse.descriptionsFile)."
    $cols = foreach ($t in $desc.tables.PSObject.Properties) {
      foreach ($c in $t.Value.columns.PSObject.Properties) { [pscustomobject]@{ schema = 'dbo'; table = $t.Name; column = $c.Name; type = 'varchar' } }
    }
  }
  $root = "$($Lakehouse.id)"
  $schemas = foreach ($sg in ($cols | Group-Object schema)) {
    $tables = foreach ($tg in ($sg.Group | Group-Object table)) {
      $t = $tg.Name
      if (-not (Test-Like $t $include) -or (Test-Like $t $Lakehouse.excludeTables)) { continue }
      $td = if ($desc -and $desc.tables.$t) { $desc.tables.$t } else { $null }
      $columns = foreach ($c in $tg.Group) {
        $cd = if ($td -and $td.columns) { $td.columns.($c.column) } else { $null }
        New-Node (New-StableGuid "$root/$($sg.Name)/$t/$($c.column)") $c.column 'lakehouse_tables.column' $true $cd @() $c.type
      }
      New-Node (New-StableGuid "$root/$($sg.Name)/$t") $t 'lakehouse_tables.table' $true $(if ($td) { $td.description } else { $null }) $columns
    }
    if (-not $tables) { continue }
    $grp = New-Node (New-StableGuid "$root/$($sg.Name)/Tables") 'Tables' 'table_grouping' $false $null $tables
    New-Node (New-StableGuid "$root/$($sg.Name)") $sg.Name 'lakehouse_tables.schema' $false $null @($grp)
  }
  if (-not $schemas) { throw "No lakehouse tables matched includeTables/excludeTables." }
  @(New-Node (New-StableGuid "$root/Schemas") 'Schemas' 'schema_grouping' $false $null $schemas)
}

function Get-OntologyElements($Ontology) {
  $desc = Read-JsonFile $Ontology.entityDescriptionsFile
  $names = @()
  try {
    $parts = Get-FabDefinition $Ontology.id
    foreach ($k in $parts.Keys) {
      if ($k -match '^EntityTypes/.+/definition\.json$') { $n = ($parts[$k] | ConvertFrom-Json).name; if ($n) { $names += $n } }
    }
    Write-Host "  discovered $($names.Count) ontology entity types"
  } catch { Write-Warning "Could not read the ontology definition ($($_.Exception.Message))." }
  if (-not $names -and $desc) { $names = @($desc.PSObject.Properties.Name) }
  if (-not $names) { throw 'No ontology entity types found; add them to entityDescriptionsFile.' }
  $names = $names | Sort-Object -Unique
  $elements = foreach ($n in $names) { New-Node $n $n 'ontology.entity' $true $(if ($desc) { $desc.$n } else { $null }) @() }
  [ordered]@{
    '$schema'                            = "$SCHEMA/ontology/1.0.0/schema.json"
    artifactId                           = $Ontology.id
    workspaceId                          = $WS
    displayName                          = $Ontology.displayName
    elements                             = @($elements)
    entitiesWithUserAuthoredDescriptions = @($names | Where-Object { $desc -and $desc.$_ })
  }
}

# ---------------------------------------------------------------- build the definition
$stage = @()   # @{ rel = 'lakehouse-tables-X/datasource.json'; text = ... }

if ($src.lakehouse -and (Test-Set $src.lakehouse.id)) {
  $lh = $src.lakehouse
  Write-Host "Lakehouse source: $($lh.displayName)"
  $ds = [ordered]@{
    '$schema'              = "$SCHEMA/dataSource/1.0.0/schema.json"
    artifactId             = $lh.id
    workspaceId            = $WS
    dataSourceInstructions = $lh.instructions
    displayName            = $lh.displayName
    type                   = 'lakehouse_tables'
    userDescription        = $lh.description
    metadata               = $null
    elements               = (Get-LakehouseElements $lh)
  }
  $stage += @{ rel = "lakehouse-tables-$($lh.displayName)/datasource.json"; text = (ConvertTo-JsonText $ds) }
  $shots = Read-JsonFile $lh.fewShotsFile
  if ($shots) {
    $fs = [ordered]@{
      '$schema' = "$SCHEMA/fewShots/1.0.0/schema.json"
      fewShots  = @($shots | ForEach-Object { [ordered]@{ id = (New-StableGuid "$($lh.id)/fewshot/$($_.question)"); question = $_.question; query = $_.query } })
    }
    $stage += @{ rel = "lakehouse-tables-$($lh.displayName)/fewshots.json"; text = (ConvertTo-JsonText $fs) }
    Write-Host "  $(@($shots).Count) few-shot examples"
  }
}

if ($src.semanticModel -and (Test-Set $src.semanticModel.id)) {
  $sm = $src.semanticModel
  Write-Host "Semantic model source: $($sm.displayName)"
  $ds = [ordered]@{
    '$schema'              = "$SCHEMA/dataSource/1.0.0/schema.json"
    artifactId             = $sm.id
    workspaceId            = $WS
    dataSourceInstructions = $sm.instructions
    displayName            = $sm.displayName
    type                   = 'semantic_model'
    userDescription        = $sm.description
    metadata               = $null
    elements               = @()
  }
  $stage += @{ rel = "semantic-model-$($sm.displayName)/datasource.json"; text = (ConvertTo-JsonText $ds) }
}

if ($src.ontology -and (Test-Set $src.ontology.id)) {
  Write-Host "Ontology source: $($src.ontology.displayName)"
  $stage += @{ rel = "ontologies/$($src.ontology.displayName)/ontology.json"; text = (ConvertTo-JsonText (Get-OntologyElements $src.ontology)) }
}

if (-not $stage) { throw 'No data source configured under fabric.dataAgent.sources (set at least one id).' }

$vars = @{ DATA_AGENT_NAME = $da.displayName; SOLUTION_NAME = $CFG.solution.name; LANGUAGE = $CFG.solution.language; DISCLAIMER = $CFG.solution.disclaimer }
$flags = @{
  lakehouse     = [bool]($src.lakehouse -and (Test-Set $src.lakehouse.id))
  semanticModel = [bool]($src.semanticModel -and (Test-Set $src.semanticModel.id))
  ontology      = [bool]($src.ontology -and (Test-Set $src.ontology.id))
}
if ($flags.lakehouse) { $vars.LAKEHOUSE_NAME = $src.lakehouse.displayName }
if ($flags.semanticModel) { $vars.SEMANTIC_MODEL_NAME = $src.semanticModel.displayName }
if ($flags.ontology) { $vars.ONTOLOGY_NAME = $src.ontology.displayName }
$instructions = Expand-Template (Read-TextFile $da.instructionsFile) $vars $flags
$stageConfig = ConvertTo-JsonText ([ordered]@{ '$schema' = "$SCHEMA/stageConfiguration/1.0.0/schema.json"; aiInstructions = $instructions })

$parts = @(
  @{ path = 'Files/Config/data_agent.json'; text = (ConvertTo-JsonText ([ordered]@{ '$schema' = "$SCHEMA/dataAgent/2.1.0/schema.json" })) },
  @{ path = 'Files/Config/publish_info.json'; text = (ConvertTo-JsonText ([ordered]@{ '$schema' = "$SCHEMA/publishInfo/1.0.0/schema.json"; description = $da.description })) }
)
foreach ($s in 'draft', 'published') {
  $parts += @{ path = "Files/Config/$s/stage_config.json"; text = $stageConfig }
  foreach ($p in $stage) { $parts += @{ path = "Files/Config/$s/$($p.rel)"; text = $p.text } }
}

if ($DryRun) {
  $out = Join-Path $REPO 'out\data-agent-definition'
  if (Test-Path $out) { Remove-Item $out -Recurse -Force }
  foreach ($p in $parts) {
    $f = Join-Path $out ($p.path -replace '/', '\')
    New-Item -ItemType Directory -Force (Split-Path $f) | Out-Null
    [IO.File]::WriteAllText($f, $p.text, (New-Object Text.UTF8Encoding $false))
  }
  Write-Host "Dry run: $($parts.Count) definition parts written to $out"
  return
}

$id = Set-FabItem 'DataAgent' $da.displayName $parts $da.description
Set-StateValue 'dataAgentId' $id
Write-Host "Data agent '$($da.displayName)' deployed: $id"
Write-Host "MCP endpoint: https://api.fabric.microsoft.com/v1/mcp/workspaces/$WS/dataagents/$id/agent"
Write-Host 'Next: scripts\02-test-data-agent.ps1, then publish it to Microsoft 365 from the Fabric portal if needed (docs\teams-m365.md).'
