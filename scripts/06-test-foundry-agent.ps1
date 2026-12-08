<#
.SYNOPSIS
  Asks the Foundry agent a question through the Responses API and downloads every file link it returns.

.DESCRIPTION
  Creates a conversation, sends the question with an agent_reference, prints tool calls and the answer, then
  downloads links produced by the file service into out\ and warns about sandbox: links (unusable in Teams).
#>
param(
  [string]$Question = 'Give me the three headline KPIs for the latest period versus last year, as a bar chart PNG and an Excel file.',
  [string]$ConfigPath,
  [string]$OutDir
)
. "$PSScriptRoot\common.ps1" -ConfigPath $ConfigPath
Assert-AzLogin
if (-not $OutDir) { $OutDir = Join-Path $REPO 'out' }
$ep = Get-FoundryEndpoint
$tok = Get-AzToken 'https://ai.azure.com/.default'

$conv = Invoke-Json POST "$ep/openai/v1/conversations" $tok @{}
Write-Host "Q: $Question`n"
$sw = [Diagnostics.Stopwatch]::StartNew()
$r = Invoke-Json POST "$ep/openai/v1/responses" $tok @{
  conversation = $conv.id; input = $Question
  agent_reference = @{ type = 'agent_reference'; name = $CFG.foundry.agentName }
} -TimeoutSec 900

$texts = @()
foreach ($o in $r.output) {
  if ($o.type -ne 'message') { Write-Host "[$($o.type)] $($o.server_label) $($o.name)" -ForegroundColor DarkGray; continue }
  foreach ($c in $o.content) { if ($c.text) { $c.text; $texts += $c.text } }
}
$all = $texts -join "`n"
Write-Host "`nstatus: $($r.status)  ($([int]$sw.Elapsed.TotalSeconds) s, tokens in=$($r.usage.input_tokens) out=$($r.usage.output_tokens))"

# File-service links look like https://<host>/files/<token>/<name>
$links = [regex]::Matches($all, 'https://[^\s\)\]"<>/]+/files/[A-Za-z0-9_-]{16,64}/[^\s\)\]"<>]+') | ForEach-Object { $_.Value } | Select-Object -Unique
foreach ($u in $links) {
  New-Item -ItemType Directory $OutDir -Force | Out-Null
  $file = Join-Path $OutDir ([Uri]::UnescapeDataString(($u -split '/')[-1]))
  try {
    Invoke-WebRequest $u -OutFile $file -UseBasicParsing
    Write-Host "downloaded: $file ($((Get-Item $file).Length) bytes)"
  } catch { Write-Warning "Could not download $u : $($_.Exception.Message)" }
}
if ($all -match 'sandbox:') { Write-Warning 'The answer contains sandbox: links, which are empty in Teams / M365 Copilot. Use the file service instead of Code Interpreter.' }
