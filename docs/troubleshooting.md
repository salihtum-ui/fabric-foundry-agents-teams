# Troubleshooting

## Scripts and tooling

| Symptom | Cause | Fix |
|---|---|---|
| `... cannot be loaded because running scripts is disabled` | Execution policy | Run `powershell -ExecutionPolicy Bypass -File scripts\<script>.ps1`. |
| `Config not found` | No `config\agent.config.json` | Copy the sample, or pass `-ConfigPath` / set `$env:AGENT_CONFIG`. |
| `Azure CLI is signed in to tenant X, config expects Y` | `az` is signed in to another tenant | `az login --tenant <azure.tenantId>`. |
| Accented text is garbled after editing a template | Editor saved it in ANSI | Save templates as UTF-8. The scripts read and write UTF-8 without a BOM. |
| `Unresolved template placeholders` warning | The template uses a value the config doesn't provide | Fill the matching config field, or remove the placeholder. |
| `az ... --query` errors in PowerShell | JMESPath with braces or quotes | Quote the whole query in single quotes. |

## Fabric data agent

| Symptom | Cause | Fix |
|---|---|---|
| `Schema discovery failed`, then the descriptions file is used | The SQL endpoint isn't reachable (firewall, no SQL endpoint yet) or you lack access | Check the lakehouse has a SQL analytics endpoint and that you can query it. Otherwise list every table and column in `descriptionsFile`. |
| New tables missing from the agent | SQL endpoint metadata not synced | Open the SQL endpoint once or call `POST /v1/workspaces/{ws}/sqlEndpoints/{id}/refreshMetadata?preview=true`, then re-run `01`. |
| The agent ignores the semantic model | Model declared with `elements: []` and not yet indexed | Open the data agent in the portal, refresh the model source, publish. Make the routing explicit in the instructions too. |
| Wrong business term or code (e.g. two similar KPIs confused) | Ambiguous vocabulary | Add an explicit vocabulary rule in the instructions' **Definitions** section, add a few-shot, and re-run `01` (updates draft and published). |
| `No ontology entity types found` | Empty ontology or unexpected definition | List the entity names in `entityDescriptionsFile`, or leave the ontology `id` empty. |
| MCP `tools/call` fails with *tool not found* | The tool name is derived from the display name | Run `02-test-data-agent.ps1`: it prints `tools/list`. |
| MCP answer takes 30–60 s | Normal for the data agent | Prefer the semantic model for aggregates in the Foundry agent. |
| The data agent isn't visible in Microsoft 365 Copilot | Not published to the Agent Store, tenant setting off, or no Copilot licence | See [teams-m365.md](teams-m365.md#1-fabric-data-agent-in-microsoft-365-copilot). |

## Foundry

| Symptom | Cause | Fix |
|---|---|---|
| Role assignment warnings in `03` | Role names differ between tenants (`Azure AI User` vs `Foundry User`) | At least one must succeed. Otherwise assign *Azure AI User* on the account manually. |
| `429 rate_limit_exceeded` from the Responses API | Model deployment TPM too low; tool schemas and tool results consume many tokens per turn | Raise `foundry.model.capacity` (100+ recommended) and re-run `03-provision-foundry.ps1`. If it persists, check `az cognitiveservices model list` for a `Legacy` lifecycle status and switch to a `GenerallyAvailable` model. |
| Model deployment fails | Model or version not available in the region, or no quota | `az cognitiveservices model list -l <region>`, pick another version, region or SKU, or lower `capacity`. |
| `401` / `403` calling the project endpoint | Missing data-plane role, or token audience | Make sure you have *Azure AI User* on the account. Scripts use the scope `https://ai.azure.com/.default`. |
| Semantic-model tool returns 404 or picks another model | Item-scoped URL used, or no artifactId | Use `.../v1/mcp/fabricaihub/integrations/m365` and keep the artifactId rule in the instructions. |
| Tool calls fail with *unauthorized* for some users | The user can't read the Fabric item (OBO) | Grant Read on the data agent, model, ontology and lakehouse, or a workspace Viewer role. |
| The agent answers without calling tools | Instructions too weak | Keep "always query the tools; never answer from memory" near the top. |

## File service

| Symptom | Cause | Fix |
|---|---|---|
| Chart or Excel links are **empty** in Teams | `sandbox:` links from Code Interpreter | Don't attach Code Interpreter (the scripts never do). `06-test-foundry-agent.ps1` warns about `sandbox:` links. |
| The PNG doesn't show in the Microsoft 365 Copilot chat, only a link | M365 Copilot strips markdown images from external domains | Expected. The agent leads with an **Open the chart** link that opens the PNG in the browser. Re-run `04`, `05` and `07` if your agent still returns the old `markdown`. |
| `401` from the file service | The connection key doesn't match the Container App secret (e.g. after a key rotation) | Re-run `05`, then `07`. |
| `404` on an older link | File expired or replica restarted | Expected. Ask again, or use durable storage (see [file-service.md](file-service.md#storage-and-retention)). |
| ACR build fails | Policy or quota on the registry | Run `az acr build -r <acr> -t test file-service` to see the logs. |
| Line chart looks flat | Small differences on a zero-based axis | The agent can pass `y_min` / `y_max` for line charts. Bars always start at zero. |
| Percentages 100× too small | Model measures return fractions | The instructions tell the agent to multiply by 100 for `value_format: percent`. |

## Teams and Microsoft 365 Copilot

| Symptom | Cause | Fix |
|---|---|---|
| Publish fails: version already exists | App version not increased | Re-run `07` (auto-bump) or pass a higher `-AppVersion`. |
| Teams still shows the old name, icon or behaviour | Manifest cache | Republish with a higher version, keep `agentName`, then remove and re-add the agent or wait 5–30 minutes. |
| Two copies of the agent | `foundry.agentName` was changed | Keep it stable. Remove the old app in the Teams admin center. |
| Users can't find the agent | `Shared` scope not shared with them, admin approval pending (`Tenant`), or no licence | Share it, approve it in the Microsoft 365 admin center, check Copilot licences and app policies. |
