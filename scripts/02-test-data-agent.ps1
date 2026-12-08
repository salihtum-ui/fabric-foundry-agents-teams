<#
.SYNOPSIS
  Asks the Fabric data agent a question through its MCP endpoint (JSON-RPC over HTTP).

.DESCRIPTION
  initialize -> tools/list -> tools/call { userQuestion }. Expect 20-60 seconds per answer.
  Runs with the signed-in user's identity, so it also validates the user's access to the underlying data.
#>
param(
  [string]$Question = 'What tables or measures can you use, and what are the three most important metrics?',
  [string]$ConfigPath,
  [string]$DataAgentId
)
. "$PSScriptRoot\common.ps1" -ConfigPath $ConfigPath
Assert-AzLogin
if (-not $DataAgentId) { $DataAgentId = Get-DataAgentId }
if (-not (Test-Set $DataAgentId)) { throw 'No data agent id: run 01-deploy-data-agent.ps1 or set fabric.dataAgent.id.' }

$url = "https://api.fabric.microsoft.com/v1/mcp/workspaces/$WS/dataagents/$DataAgentId/agent"
$script:session = $null
$script:rpcId = 0

function Invoke-Mcp([string]$Method, $Params = @{}) {
  $script:rpcId++
  $h = @{ Authorization = "Bearer $(Get-AzToken 'https://api.fabric.microsoft.com')"; Accept = 'application/json, text/event-stream' }
  if ($script:session) { $h['Mcp-Session-Id'] = $script:session }
  $body = @{ jsonrpc = '2.0'; id = $script:rpcId; method = $Method; params = $Params } | ConvertTo-Json -Depth 10
  try {
    $r = Invoke-WebRequest $url -Method Post -Headers $h -ContentType 'application/json' -Body ([Text.Encoding]::UTF8.GetBytes($body)) -UseBasicParsing -TimeoutSec 600
  } catch { throw "MCP $Method failed: $($_.Exception.Message) $($_.ErrorDetails.Message)" }
  if ($r.Headers['Mcp-Session-Id']) { $script:session = [string]$r.Headers['Mcp-Session-Id'] }
  $text = [Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray())
  # Responses are either plain JSON or a server-sent-events stream whose last data: line holds the result.
  if ($text -match '(?m)^data:') { $text = (($text -split "`n") | Where-Object { $_ -like 'data:*' } | Select-Object -Last 1).Substring(5) }
  $j = $text | ConvertFrom-Json
  if ($j.error) { throw "MCP $Method error: $($j.error | ConvertTo-Json -Depth 5 -Compress)" }
  $j.result
}

$init = Invoke-Mcp 'initialize' @{ protocolVersion = '2025-03-26'; capabilities = @{}; clientInfo = @{ name = 'agent-test'; version = '1.0' } }
Write-Host "Server: $($init.serverInfo.name) $($init.serverInfo.version)"
$tools = (Invoke-Mcp 'tools/list').tools
Write-Host "Tools: $(($tools | ForEach-Object name) -join ', ')"
$tool = $tools | Select-Object -First 1
Write-Host "`nQ: $Question`n"
$sw = [Diagnostics.Stopwatch]::StartNew()
$res = Invoke-Mcp 'tools/call' @{ name = $tool.name; arguments = @{ userQuestion = $Question } }
$res.content | Where-Object type -eq 'text' | ForEach-Object { $_.text }
Write-Host "`n($([int]$sw.Elapsed.TotalSeconds) s)"
