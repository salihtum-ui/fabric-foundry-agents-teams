# Fabric data agent

`scripts/01-deploy-data-agent.ps1` creates or updates a [Fabric data agent](https://learn.microsoft.com/fabric/data-science/concept-data-agent) from the `fabric.dataAgent` section of the config. It doesn't use the portal UI, so the agent is versionable and repeatable.

## Sources

Configure one to three sources under `fabric.dataAgent.sources`. Leaving a source's `id` empty, or removing the source, disables it. The template sections for that source are then dropped too.

| Source | Config | What the script does |
|---|---|---|
| `lakehouse` | `id`, `displayName`, `description`, `instructions`, `includeTables`, `excludeTables`, `descriptionsFile`, `fewShotsFile` | Discovers every schema, table and column from the lakehouse **SQL analytics endpoint** (`INFORMATION_SCHEMA.COLUMNS`) and selects tables that match `includeTables` but not `excludeTables` (wildcards). It then adds table and column descriptions and few-shot examples. If discovery fails, it falls back to the tables listed in `descriptionsFile`. |
| `semanticModel` | `id`, `displayName`, `description`, `instructions` | Adds the model. The agent reads measures, columns and relationships itself. |
| `ontology` | `id`, `displayName`, `entityDescriptionsFile` | Reads the ontology definition (`EntityTypes/*/definition.json`), selects every entity type and adds your descriptions. |

Tips:

- Expose **curated gold tables** only. Use `excludeTables` for staging and technical tables.
- Give the semantic model the governed KPIs, and point the lakehouse at detail and pre-aggregated `kpi_*` tables.
- `dataSourceInstructions` (the `instructions` of each source) are sent to the source-specific query generator. Put SQL dialect hints there, such as "TOP n, never LIMIT" or join keys.

## Templates

| File | Purpose |
|---|---|
| `templates/data-agent/instructions.md` | Agent-level instructions: role, which source to use for what, **business definitions** (replace the placeholder section), answer style, guardrails. Placeholders: `{{DATA_AGENT_NAME}}`, `{{SOLUTION_NAME}}`, `{{LANGUAGE}}`, `{{DISCLAIMER}}`, `{{LAKEHOUSE_NAME}}`, `{{SEMANTIC_MODEL_NAME}}`, `{{ONTOLOGY_NAME}}`. Conditional blocks: `if:lakehouse`, `if:semanticModel`, `if:ontology`. |
| `templates/data-agent/lakehouse-descriptions.json` | `{ "tables": { "<table>": { "description": "...", "columns": { "<column>": "..." } } } }`. Keys are table names without the schema. When discovery fails, the tables and columns listed here are used, in the `dbo` schema. |
| `templates/data-agent/fewshots.json` | `[ { "question": "...", "query": "SELECT TOP 10 ..." } ]`. These are T-SQL examples for the lakehouse. Write 5–20 that cover your typical questions and tricky joins. |
| `templates/data-agent/ontology-descriptions.json` | `{ "<EntityTypeName>": "description" }` |

Template syntax, handled by `Expand-Template` in `scripts/common.ps1`:

```markdown
{{PLACEHOLDER}}                         replaced from config
<!-- if:lakehouse --> ... <!-- endif --> kept only when the source is enabled
<!-- any other comment -->               removed (use for authoring notes)
```

## Definition format

The script builds the `DataAgent` item definition and pushes it with the Fabric REST API (`POST /v1/workspaces/{ws}/items` or `.../updateDefinition`):

```text
Files/Config/data_agent.json                       $schema dataAgent/2.1.0
Files/Config/publish_info.json                     publishInfo/1.0.0 + description
Files/Config/{draft,published}/stage_config.json   aiInstructions
Files/Config/{draft,published}/lakehouse-tables-<name>/datasource.json   schema/table/column tree, selections, descriptions
Files/Config/{draft,published}/lakehouse-tables-<name>/fewshots.json
Files/Config/{draft,published}/semantic-model-<name>/datasource.json
Files/Config/{draft,published}/ontologies/<name>/ontology.json
```

The **draft** and **published** stages get the same content, so the MCP endpoint and Copilot serve the new version straight away. Node IDs are stable UUIDv5 values, which keeps re-deployments clean.

Run with `-DryRun` to write the definition to `out\data-agent-definition\` and review it without deploying.

## Testing through MCP

Every data agent is an MCP server:

```text
POST https://api.fabric.microsoft.com/v1/mcp/workspaces/{workspaceId}/dataagents/{dataAgentId}/agent
Authorization: Bearer <Entra token, audience https://api.fabric.microsoft.com>
```

The server exposes one tool, `DataAgent_<display name with underscores>`, with a `userQuestion` argument. `scripts/02-test-data-agent.ps1` runs `initialize`, `tools/list` and `tools/call`:

```powershell
powershell -ExecutionPolicy Bypass -File scripts\02-test-data-agent.ps1 -Question "Top 5 customers by revenue this year?"
```

Expect 15–60 seconds per answer. The query runs with your own permissions.

## Improving answer quality

1. Ask 20–30 real user questions and note the wrong answers.
2. Fix them in this order: **descriptions** (tables and columns), then **few-shots**, then **definitions** in the instructions, then **semantic model** measures and synonyms.
3. Re-run `01` (seconds) and `02`.
4. Keep a regression list of questions and expected numbers, and re-run it after every change.

## Publishing

See [teams-m365.md](teams-m365.md#1-fabric-data-agent-in-microsoft-365-copilot). Publishing the data agent to Microsoft 365 Copilot is a portal step.
