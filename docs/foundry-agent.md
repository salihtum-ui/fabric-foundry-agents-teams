# Foundry agent

The Foundry agent is a **prompt agent** in a Microsoft Foundry project. It reasons over Fabric data through **Fabric IQ tools** and creates files through the **file service**.

## 1. Provision (optional)

`scripts/03-provision-foundry.ps1` creates these resources through ARM:

- an AI Services account with project management enabled (`foundry.account`, which also becomes the custom sub-domain);
- a project (`foundry.project`);
- a model deployment (`foundry.model`: name, version, SKU, capacity in thousands of TPM);
- role assignments for the signed-in user (`Azure AI User` / `Azure AI Project Manager`, or the `Foundry *` equivalents, whichever exist in the tenant).

If you already have a project, skip this script and fill in `foundry.subscriptionId`, `resourceGroup`, `account`, `project` and `model.name`.

Check that the model is available in your region before you run it:

```powershell
az cognitiveservices model list -l eastus2 --query "[?model.name=='gpt-5.4-mini'].{v:model.version,status:model.lifecycleStatus}" -o table
az cognitiveservices usage list -l eastus2 --query "[?name.value=='OpenAI.GlobalStandard.gpt-5.4-mini']" -o table
```

Pick a model whose `lifecycleStatus` is `GenerallyAvailable`; models marked `Legacy` can be heavily throttled even with a large deployment capacity. A typical turn with Fabric IQ tools and a file costs 25–40K tokens, so plan for at least 100K TPM (`capacity: 100`) per concurrent user.

## 2. Tools and connections

`scripts/05-create-foundry-agent.ps1` creates one **project connection** per tool. It uses `PUT .../accounts/{account}/projects/{project}/connections/{name}` with api-version `2025-10-01-preview`. Connection names are `<agentName>-<label>`.

| Tool (`foundry.tools`) | Connection | Target |
|---|---|---|
| `semanticModel` | `RemoteTool`, `UserEntraToken`, audience `https://analysis.windows.net/powerbi/api` | `https://api.fabric.microsoft.com/v1/mcp/fabricaihub/integrations/m365` |
| `ontology` | same | `https://api.fabric.microsoft.com/v1/mcp/dataPlane/workspaces/{ws}/items/{ontologyId}/ontologyEndpoint` |
| `dataAgent` | same | `https://api.fabric.microsoft.com/v1/mcp/workspaces/{ws}/dataagents/{dataAgentId}/agent` |
| `fileService` | `CustomKeys` with `x-api-key` | the Container App URL |

The agent definition then references them:

```json
{
  "kind": "prompt",
  "model": "gpt-5.4-mini",
  "instructions": "...",
  "tools": [
    { "type": "fabric_iq_preview", "server_label": "semantic-model", "server_url": "<target>", "project_connection_id": "<connection id>", "require_approval": "never" },
    { "type": "fabric_iq_preview", "server_label": "ontology",       "server_url": "<target>", "project_connection_id": "<connection id>", "require_approval": "never" },
    { "type": "fabric_iq_preview", "server_label": "data-agent",     "server_url": "<target>", "project_connection_id": "<connection id>", "require_approval": "never" },
    { "type": "openapi", "openapi": { "name": "files", "spec": { "...": "file-service/openapi.json with servers[0].url = Container App URL" },
                                      "auth": { "type": "project_connection", "security_scheme": { "project_connection_id": "<connection id>" } } } }
  ]
}
```

Notes:

- The **semantic-model** endpoint is shared across models. The instructions pass the model `artifactId` and tell the agent never to call `DiscoverArtifacts`. Without that, the agent may pick the wrong model.
- `UserEntraToken` means **on-behalf-of the user**: Foundry stores no Fabric secret. See [security.md](security.md).
- Set a tool to `false` in `foundry.tools` to leave it out. Its section of the instructions is removed automatically.
- **Code Interpreter is intentionally not used.** Its `sandbox:` file links are empty in Teams and Microsoft 365 Copilot.

## 3. Instructions

`templates/foundry/instructions.md` holds the instructions. It contains:

- **Tools**: when to use each tool and how. For the semantic model: schema once, `ValueSearch` for named members, then DAX `ExecuteQuery` with the governed measures.
- **Definitions**: replace this with your business rules (periods, KPI formulas, code lists).
- **Charts, dashboards and files**: which file operation to call, chart type rules, value formats, insight titles. It also tells the agent to *paste the returned `markdown` verbatim*.
- **Answer style** and **guardrails**: read-only, no guessing, minimal personal data.

| Placeholders | Conditional blocks |
|---|---|
| `{{AGENT_NAME}}` `{{SOLUTION_NAME}}` `{{LANGUAGE}}` `{{DISCLAIMER}}` `{{SEMANTIC_MODEL_LABEL}}` `{{SEMANTIC_MODEL_NAME}}` `{{SEMANTIC_MODEL_ID}}` `{{ONTOLOGY_LABEL}}` `{{ONTOLOGY_NAME}}` `{{DATA_AGENT_LABEL}}` `{{DATA_AGENT_NAME}}` `{{FILES_LABEL}}` `{{LAKEHOUSE_NAME}}` | `if:semanticModel` `if:ontology` `if:dataAgent` `if:fileService` |

Labels come from `foundry.toolLabels`. If you change a label, the instructions follow automatically.

Preview the result without creating anything:

```powershell
powershell -ExecutionPolicy Bypass -File scripts\05-create-foundry-agent.ps1 -DryRun
# -> out\foundry-agent-definition.json and out\foundry-instructions.md
```

## 4. Versions

Each run of `05` creates a **new version** of the agent `foundry.agentName` (`POST {endpoint}/agents/{name}/versions?api-version=v1`, token scope `https://ai.azure.com/.default`). The published Teams app uses the latest version after you republish (`07`). Keep `agentName` stable.

## 5. Test

```powershell
powershell -ExecutionPolicy Bypass -File scripts\06-test-foundry-agent.ps1 -Question "Revenue by region vs last year as a chart and an Excel file"
```

The script creates a conversation (`/openai/v1/conversations`) and calls `/openai/v1/responses` with an `agent_reference`. It prints the tool calls and the answer, then downloads every file-service link into `out\`. It warns if the answer contains `sandbox:` links, which means the agent tried to use Code Interpreter. If you see that, tighten the instructions.

You can also test in the Foundry portal playground (**Agents → your agent → Try in playground**).

## Tuning checklist

- The agent answers without calling a tool: strengthen "always query the tools; never answer from memory".
- Wrong model or measure: check that the artifactId is in the instructions and that the measure names are exact.
- Slow answers: prefer the semantic model for aggregates, and use the data agent for detail only (each data agent call can take 15–60 s).
- Files with made-up numbers: keep the rule "only build files from numbers returned by the tools".
