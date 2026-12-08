<#
.SYNOPSIS
  Publishes the Foundry agent to Microsoft 365 (Teams and Microsoft 365 Copilot).

.DESCRIPTION
  POST {project}/agents/{agentName}/microsoft365/publish registers a bot (Azure Bot Service) and an M365 app
  package for the agent.
    - publishScope 'Shared': available to you and the people you share it with (no admin approval).
      'Tenant' / organization-wide publishing goes through Microsoft 365 admin approval (Foundry portal: Publish > Microsoft 365).
    - The app version must increase on every republish; by default this script bumps the patch number it saved
      in config\state.local.json (1.0.0, 1.0.1, ...). Pass -AppVersion to force one.
    - Keep foundry.agentName stable: a different agent name creates a second app.
    - Teams / Copilot cache app names and versions; changes can take several minutes to show.
#>
param([string]$ConfigPath, [string]$AppVersion, [string]$Scope)
. "$PSScriptRoot\common.ps1" -ConfigPath $ConfigPath
Assert-AzLogin

$m = $CFG.m365
if (-not $Scope) { $Scope = if (Test-Set $m.publishScope) { $m.publishScope } else { 'Shared' } }
if (-not $AppVersion) {
  $prev = (Get-State).m365AppVersion
  $AppVersion = if (Test-Set $prev) { $v = [version]$prev; "$($v.Major).$($v.Minor).$($v.Build + 1)" } else { '1.0.0' }
}

function Get-IconB64([string]$Path, [int]$Size) {
  $p = Resolve-RepoPath $Path
  if (-not $p -or -not (Test-Path $p)) { throw "Icon not found: $Path (needs a ${Size}x${Size} PNG)" }
  [Convert]::ToBase64String([IO.File]::ReadAllBytes($p))
}

$body = [ordered]@{
  agentDisplayName       = $m.displayName
  performBotRegistration = $true
  publishScope           = $Scope
  publishAsAutopilot     = $false
  appVersion             = $AppVersion
  shortDescription       = $m.shortDescription
  fullDescription        = $m.fullDescription
  developerName          = $m.developerName
  developerWebsiteUrl    = $m.developerWebsiteUrl
  privacyUrl             = $m.privacyUrl
  termsOfUseUrl          = $m.termsOfUseUrl
  colorIconBase64        = (Get-IconB64 $m.colorIcon 192)
  outlineIconBase64      = (Get-IconB64 $m.outlineIcon 32)
}
foreach ($k in 'displayName', 'shortDescription', 'fullDescription', 'developerName') { if (-not (Test-Set $m.$k)) { throw "m365.$k is not set." } }

Write-Host "Publishing '$($m.displayName)' (agent $($CFG.foundry.agentName)) version $AppVersion, scope $Scope"
$tok = Get-AzToken 'https://ai.azure.com/.default'
$r = Invoke-Json POST "$(Get-FoundryEndpoint)/agents/$($CFG.foundry.agentName)/microsoft365/publish?api-version=v1" $tok $body -TimeoutSec 600
Set-StateValue 'm365AppVersion' $AppVersion
$r | ConvertTo-Json -Depth 8
Write-Host "`nOpen Teams or https://m365.cloud.microsoft > Agents and look for '$($m.displayName)'."
