# Shared helpers for the deployment scripts. Dot-source it:  . "$PSScriptRoot\common.ps1"
# Requires the Azure CLI signed in to the tenant that hosts both Fabric and Foundry (az login --tenant <id>).
# Compatible with Windows PowerShell 5.1 and PowerShell 7.

param([string]$ConfigPath)

$ErrorActionPreference = 'Stop'
$global:REPO = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if (-not $ConfigPath) { $ConfigPath = if ($env:AGENT_CONFIG) { $env:AGENT_CONFIG } else { Join-Path $REPO 'config\agent.config.json' } }
if (-not (Test-Path $ConfigPath)) {
  throw "Config not found: $ConfigPath. Copy config\agent.config.sample.json to config\agent.config.json and fill it in."
}
$global:CONFIG_PATH = (Resolve-Path $ConfigPath).Path
$global:STATE_PATH = Join-Path (Split-Path $CONFIG_PATH) 'state.local.json'
$global:CFG = [IO.File]::ReadAllText($CONFIG_PATH, [Text.Encoding]::UTF8) | ConvertFrom-Json
$global:WS = $CFG.fabric.workspaceId
$global:FABRIC_API = 'https://api.fabric.microsoft.com/v1'
$global:TOKENS = @{}

# ---------------------------------------------------------------- config / state

# A value is "set" when it is non-empty and not a <placeholder>.
function Test-Set($Value) { return ($null -ne $Value) -and ([string]$Value).Trim() -ne '' -and -not ([string]$Value).StartsWith('<') }

function Resolve-RepoPath([string]$Path) {
  if (-not (Test-Set $Path)) { return $null }
  if ([IO.Path]::IsPathRooted($Path)) { return $Path }
  Join-Path $REPO $Path
}

function Read-TextFile([string]$Path) { [IO.File]::ReadAllText((Resolve-RepoPath $Path), [Text.Encoding]::UTF8) }

function Read-JsonFile([string]$Path) {
  $p = Resolve-RepoPath $Path
  if (-not $p -or -not (Test-Path $p)) { return $null }
  [IO.File]::ReadAllText($p, [Text.Encoding]::UTF8) | ConvertFrom-Json
}

# Outputs of the scripts (data agent id, file-service url/key, app version...) live in config\state.local.json (git-ignored).
function Get-State {
  if (Test-Path $STATE_PATH) { return [IO.File]::ReadAllText($STATE_PATH, [Text.Encoding]::UTF8) | ConvertFrom-Json }
  [pscustomobject]@{}
}

function Set-StateValue([string]$Key, $Value) {
  $s = Get-State
  if ($s.PSObject.Properties[$Key]) { $s.$Key = $Value } else { $s | Add-Member -NotePropertyName $Key -NotePropertyValue $Value }
  [IO.File]::WriteAllText($STATE_PATH, ($s | ConvertTo-Json -Depth 20), (New-Object Text.UTF8Encoding $false))
}

function Get-DataAgentId {
  $id = (Get-State).dataAgentId
  if (-not (Test-Set $id)) { $id = $CFG.fabric.dataAgent.id }
  $id
}

# Replaces {{KEY}} placeholders, keeps/removes conditional blocks and strips other HTML comments:
#   <!-- if:semanticModel --> ... <!-- endif -->   (kept only when $Flags.semanticModel is true)
function Expand-Template([string]$Text, [hashtable]$Vars, [hashtable]$Flags = @{}) {
  $Text = [regex]::Replace($Text, '(?s)<!--\s*if:(\w+)\s*-->\r?\n?(.*?)<!--\s*endif\s*-->\r?\n?', {
      param($m) if ($Flags[$m.Groups[1].Value]) { $m.Groups[2].Value } else { '' } })
  $Text = [regex]::Replace($Text, '(?s)<!--.*?-->\r?\n?', '')
  foreach ($k in $Vars.Keys) { $Text = $Text.Replace('{{' + $k + '}}', [string]$Vars[$k]) }
  $left = [regex]::Matches($Text, '\{\{[A-Z0-9_]+\}\}') | ForEach-Object { $_.Value } | Select-Object -Unique
  if ($left) { Write-Warning "Unresolved template placeholders: $($left -join ', ')" }
  $Text
}

# Deterministic RFC 4122 version-5 GUID, so re-deploying the same definition keeps the same element ids.
function New-StableGuid([string]$Name, [string]$Namespace = '6ba7b811-9dad-11d1-80b4-00c04fd430c8') {
  $ns = ([Guid]$Namespace).ToByteArray()
  [Array]::Reverse($ns, 0, 4); [Array]::Reverse($ns, 4, 2); [Array]::Reverse($ns, 6, 2)
  $data = [byte[]]($ns + [Text.Encoding]::UTF8.GetBytes($Name))
  $sha = [Security.Cryptography.SHA1]::Create()
  $h = [byte[]]($sha.ComputeHash($data)[0..15])
  $h[6] = ($h[6] -band 0x0F) -bor 0x50
  $h[8] = ($h[8] -band 0x3F) -bor 0x80
  [Array]::Reverse($h, 0, 4); [Array]::Reverse($h, 4, 2); [Array]::Reverse($h, 6, 2)
  (New-Object Guid (, $h)).ToString()
}

function ConvertTo-B64([string]$Text) { [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Text)) }

function ConvertTo-JsonText($Object) { $Object | ConvertTo-Json -Depth 50 }

# ---------------------------------------------------------------- Azure auth

# Runs the Azure CLI without turning its stderr warnings into terminating errors (Windows PowerShell 5.1).
# Check $LASTEXITCODE afterwards.
function Invoke-Az {
  $ErrorActionPreference = 'Continue'
  & az @args 2>$null
}

function Get-AzToken([string]$Resource) {
  $c = $TOKENS[$Resource]
  if ($c -and $c.exp -gt (Get-Date).AddMinutes(10)) { return $c.token }
  $arg = if ($Resource -like '*/.default') { '--scope' } else { '--resource' }
  for ($i = 1; $i -le 4; $i++) {
    $j = Invoke-Az account get-access-token $arg $Resource -o json
    if ($LASTEXITCODE -eq 0 -and $j) {
      $o = ($j | Out-String) | ConvertFrom-Json
      $TOKENS[$Resource] = @{ token = $o.accessToken; exp = [datetime]$o.expiresOn }
      return $o.accessToken
    }
    Start-Sleep (3 * $i)
  }
  throw "Could not get a token for $Resource. Run: az login --tenant <tenant-id>"
}

function Assert-AzLogin {
  $acct = Invoke-Az account show -o json
  if ($LASTEXITCODE -ne 0 -or -not $acct) { throw 'Azure CLI is not signed in. Run: az login --tenant <tenant-id>' }
  $a = ($acct | Out-String) | ConvertFrom-Json
  $want = $CFG.azure.tenantId
  if ((Test-Set $want) -and $a.tenantId -ne $want) { throw "Azure CLI is signed in to tenant $($a.tenantId), config expects $want. Run: az login --tenant $want" }
  if (Test-Set $CFG.foundry.subscriptionId) {
    Invoke-Az account set --subscription $CFG.foundry.subscriptionId | Out-Null
    if ($LASTEXITCODE) { throw "Subscription $($CFG.foundry.subscriptionId) not found for this account." }
  }
  Write-Host "Signed in as $($a.user.name) (tenant $($a.tenantId))"
}

# ---------------------------------------------------------------- generic REST

function Invoke-Json([string]$Method, [string]$Url, [string]$Token, $Body = $null, [hashtable]$Headers = @{}, [int]$TimeoutSec = 300) {
  $h = @{ Authorization = "Bearer $Token" }
  foreach ($k in $Headers.Keys) { $h[$k] = $Headers[$k] }
  $p = @{ Method = $Method; Uri = $Url; Headers = $h; TimeoutSec = $TimeoutSec; UseBasicParsing = $true }
  if ($null -ne $Body) {
    $json = if ($Body -is [string]) { $Body } else { ConvertTo-JsonText $Body }
    $p.ContentType = 'application/json; charset=utf-8'
    $p.Body = [Text.Encoding]::UTF8.GetBytes($json)
  }
  try { $r = Invoke-WebRequest @p } catch { throw "$Method $Url failed: $($_.Exception.Message) $($_.ErrorDetails.Message)" }
  # Decode as UTF-8 explicitly: Windows PowerShell 5.1 otherwise falls back to ISO-8859-1 and garbles accents.
  $text = [Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray())
  if (-not $text) { return $null }
  try { $text | ConvertFrom-Json } catch { $text }
}

# ---------------------------------------------------------------- Fabric REST

function Get-FabHeaders { @{ Authorization = "Bearer $(Get-AzToken 'https://api.fabric.microsoft.com')"; 'Content-Type' = 'application/json; charset=utf-8' } }

# Calls the Fabric REST API with retries (429/5xx) and long-running-operation polling.
function Invoke-Fab([string]$Method, [string]$Path, $Body = $null) {
  $uri = if ($Path -like 'http*') { $Path } else { "$FABRIC_API$Path" }
  $p = @{ Method = $Method; Uri = $uri; Headers = (Get-FabHeaders); UseBasicParsing = $true }
  if ($null -ne $Body) {
    $json = if ($Body -is [string]) { $Body } else { $Body | ConvertTo-Json -Depth 50 -Compress }
    $p.Body = [Text.Encoding]::UTF8.GetBytes($json)
  }
  for ($a = 1; ; $a++) {
    try { $r = Invoke-WebRequest @p; break } catch {
      $msg = $_.ErrorDetails.Message; $code = 0
      try { $code = [int]$_.Exception.Response.StatusCode } catch {}
      if ($a -lt 5 -and ($code -in 0, 429, 500, 502, 503, 504 -or $msg -match 'isRetriable":true')) { Start-Sleep (10 * $a); continue }
      throw "Fabric $Method $Path failed ($code): $msg"
    }
  }
  if ($r.StatusCode -eq 202 -and $r.Headers.Location -and ([string]$r.Headers.Location) -match '/operations/') {
    $loc = [string]$r.Headers.Location
    for ($i = 0; $i -lt 180; $i++) {
      Start-Sleep 5
      $o = Invoke-RestMethod -Uri $loc -Headers (Get-FabHeaders)
      if ($o.status -in 'Succeeded', 'Failed', 'Cancelled') { break }
    }
    if ($o.status -ne 'Succeeded') { throw "Fabric operation $Method $Path -> $($o.status): $($o.error | ConvertTo-Json -Depth 5)" }
    try { return Invoke-RestMethod -Uri "$loc/result" -Headers (Get-FabHeaders) } catch { return $o }
  }
  if ($r.Content) {
    try { return [Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray()) | ConvertFrom-Json } catch { return $r.Content }
  }
  $r
}

function Get-FabItem([string]$Type, [string]$Name) {
  (Invoke-Fab GET "/workspaces/$WS/items?type=$Type").value | Where-Object displayName -eq $Name | Select-Object -First 1
}

# Creates or updates an item from @{ path = ...; text = ... } parts. Returns the item id.
function Set-FabItem([string]$Type, [string]$Name, [array]$Parts, [string]$Description = '') {
  $def = @{ parts = @($Parts | ForEach-Object { @{ path = $_.path; payload = (ConvertTo-B64 $_.text); payloadType = 'InlineBase64' } }) }
  $existing = Get-FabItem $Type $Name
  if ($existing) {
    Invoke-Fab POST "/workspaces/$WS/items/$($existing.id)/updateDefinition" @{ definition = $def } | Out-Null
    if ($Description -and $existing.description -ne $Description) {
      Invoke-Fab PATCH "/workspaces/$WS/items/$($existing.id)" @{ description = $Description } | Out-Null
    }
    return $existing.id
  }
  $r = Invoke-Fab POST "/workspaces/$WS/items" @{ displayName = $Name; type = $Type; description = $Description; definition = $def }
  if ($r.id) { return $r.id }
  (Get-FabItem $Type $Name).id
}

# Returns the decoded definition parts of an item as @{ path = text }.
function Get-FabDefinition([string]$ItemId) {
  $d = Invoke-Fab POST "/workspaces/$WS/items/$ItemId/getDefinition"
  $out = @{}
  foreach ($p in $d.definition.parts) { $out[$p.path] = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($p.payload)) }
  $out
}

# ---------------------------------------------------------------- Foundry

function Get-FoundryEndpoint { "https://$($CFG.foundry.account).services.ai.azure.com/api/projects/$($CFG.foundry.project)" }

function Get-FoundryArmId {
  $f = $CFG.foundry
  "/subscriptions/$($f.subscriptionId)/resourceGroups/$($f.resourceGroup)/providers/Microsoft.CognitiveServices/accounts/$($f.account)"
}
