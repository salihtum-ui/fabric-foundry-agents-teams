<#
.SYNOPSIS
  Runs the whole deployment in order. Each step is idempotent and can also be run on its own.

.EXAMPLE
  az login --tenant <tenant-id>
  powershell -ExecutionPolicy Bypass -File scripts\deploy-all.ps1
  powershell -ExecutionPolicy Bypass -File scripts\deploy-all.ps1 -SkipProvision -SkipPublish
#>
param([string]$ConfigPath, [switch]$SkipProvision, [switch]$SkipFileService, [switch]$SkipTests, [switch]$SkipPublish)
$ErrorActionPreference = 'Stop'
$a = @{}
if ($ConfigPath) { $a.ConfigPath = $ConfigPath }

function Step([string]$Title, [string]$Script) {
  Write-Host "`n=== $Title" -ForegroundColor Cyan
  & (Join-Path $PSScriptRoot $Script) @a
}

Step 'Fabric data agent' '01-deploy-data-agent.ps1'
if (-not $SkipTests) { Step 'Test data agent (MCP)' '02-test-data-agent.ps1' }
if (-not $SkipProvision) { Step 'Foundry resource, project and model' '03-provision-foundry.ps1' }
if (-not $SkipFileService) { Step 'File service (Container Apps)' '04-deploy-file-service.ps1' }
Step 'Foundry agent' '05-create-foundry-agent.ps1'
if (-not $SkipTests) { Step 'Test Foundry agent' '06-test-foundry-agent.ps1' }
if (-not $SkipPublish) { Step 'Publish to Teams / Microsoft 365 Copilot' '07-publish-to-m365.ps1' }

Write-Host "`nDone. Manual step left: publish the Fabric data agent to the Agent Store from the Fabric portal if you want it as a standalone Copilot agent (docs\teams-m365.md)." -ForegroundColor Green
