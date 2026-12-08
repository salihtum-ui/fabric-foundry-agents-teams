# Fabric + Foundry agents in Teams

Reusable, config-driven scripts to put **Microsoft Fabric data** in front of business users as conversational agents in **Microsoft Teams and Microsoft 365 Copilot**:

1. A **Fabric data agent**, grounded on a lakehouse, a Power BI semantic model and/or a Fabric IQ ontology, published to Microsoft 365 Copilot.
2. A **Microsoft Foundry agent** that reasons over the same data through **Fabric IQ tools** (semantic model, ontology, data agent) and returns **branded charts, dashboards, Excel workbooks and PowerPoint decks**. It is published to Teams and Microsoft 365 Copilot.
3. A small **file service** (Azure Container Apps) that renders those files and returns HTTPS links. These links work in Teams, unlike Code Interpreter `sandbox:` links.

Every query runs **on behalf of the signed-in user**, so Fabric workspace permissions, row-level security and sensitivity labels still apply.

Everything specific to your solution, including names, IDs, instructions, descriptions, examples and branding, is in one JSON config plus a few templates. The repo holds no tenant IDs, keys or customer data.

## Architecture

```mermaid
flowchart LR
  user([Business user])

  subgraph M365["Microsoft 365"]
    teams["Teams / Microsoft 365 Copilot"]
  end

  subgraph Foundry["Microsoft Foundry project"]
    agent["Foundry agent<br/>(prompt agent, gpt-5.4-mini)"]
    conn["Project connections<br/>(UserEntraToken = OBO)"]
    keyconn["Key connection<br/>(x-api-key)"]
  end

  subgraph Fabric["Microsoft Fabric workspace"]
    sm[("Semantic model<br/>governed measures")]
    onto[("Ontology<br/>Fabric IQ")]
    da["Data agent"]
    lh[("Lakehouse<br/>SQL endpoint")]
  end

  subgraph Azure["Azure Container Apps"]
    fs["File service<br/>PNG / XLSX / PPTX"]
  end

  user --> teams
  teams -- "Data agent app<br/>(Agent Store)" --> da
  teams -- "Foundry agent app<br/>(bot)" --> agent
  agent --> conn
  conn -- "MCP: fabricaihub" --> sm
  conn -- "MCP: ontologyEndpoint" --> onto
  conn -- "MCP: dataagents" --> da
  da --> lh
  da --> sm
  da --> onto
  agent -- "OpenAPI tool" --> keyconn --> fs
  fs -- "HTTPS download links" --> teams
```

More diagrams (sequence, deployment flow, file flow) are in [docs/architecture.md](docs/architecture.md).

### Two ways to reach Teams

| | Fabric data agent | Foundry agent |
|---|---|---|
| Best for | Fast, governed Q&A over Fabric data | Multi-tool reasoning, files (charts, Excel, PowerPoint), custom behaviour |
| Grounding | Lakehouse (T-SQL), semantic model (DAX), ontology | Fabric IQ: semantic model + ontology + data agent (MCP) |
| Files | No | Yes, through the file service |
| Publish | Fabric portal: **Publish → Publish to Agent Store** (manual) | `07-publish-to-m365.ps1` (API) |
| Identity | Signed-in user | Signed-in user (on-behalf-of) |

You can deploy either one, or both. The Foundry agent can also call the data agent as one of its tools.

## Repository layout

```text
config/agent.config.sample.json   all settings: copy to config/agent.config.json (git-ignored)
templates/data-agent/             data agent instructions, table/column descriptions, few-shot SQL, ontology descriptions
templates/foundry/instructions.md Foundry agent instructions (placeholders + conditional tool sections)
scripts/                          idempotent PowerShell deployment and test scripts
file-service/                     Flask + matplotlib + openpyxl + python-pptx renderer, Dockerfile, OpenAPI spec
assets/                           generic Teams icons (192x192 colour, 32x32 outline)
docs/                             architecture, per-component guides, security, troubleshooting
```

## Prerequisites

- **Microsoft Fabric**: a workspace on an F2+ (or trial) capacity, with your lakehouse, semantic model and/or ontology already built. The deploying user needs Contributor or higher on the workspace.
- **Fabric tenant settings** (admin portal): data agent (Copilot and Azure OpenAI Service), cross-geo processing/storage if your capacity region needs it, ontology / Fabric IQ (preview) if used, and *Users can use Fabric MCP servers* / API access for external tools.
- **Azure subscription** with rights to create a Foundry (AI Services) resource, Azure Container Registry and Container Apps, and to assign roles in the resource group.
- **Microsoft 365**: Microsoft 365 Copilot licences for the users, and an org policy that allows custom/shared agents in Teams and Copilot.
- **Tools**: Azure CLI 2.60+ (`az login`), Windows PowerShell 5.1 or PowerShell 7. Python is only needed to run the file service locally; the cloud build needs no Docker.

## Quick start

```powershell
# 1. Configure
Copy-Item config\agent.config.sample.json config\agent.config.json
#    edit config\agent.config.json (IDs, names, branding)
#    edit templates\* (instructions, table descriptions, few-shot questions, business definitions)

# 2. Sign in to the tenant that holds both Fabric and Azure
az login --tenant <tenant-id>

# 3. Deploy everything (each step can also be run alone)
powershell -ExecutionPolicy Bypass -File scripts\deploy-all.ps1
```

Step by step:

| Script | What it does |
|---|---|
| `01-deploy-data-agent.ps1 [-DryRun]` | Builds the data agent definition: discovers lakehouse tables (SQL endpoint) and ontology entities, adds descriptions and few-shots, then creates or updates the item. `-DryRun` writes it to `out\`. |
| `02-test-data-agent.ps1 -Question "..."` | Asks the data agent through its MCP endpoint. |
| `03-provision-foundry.ps1` | Creates the Foundry account, project and model deployment, and assigns roles. Skip it if you already have a project. |
| `04-deploy-file-service.ps1 [-RotateKey]` | Runs an ACR cloud build and deploys the container app. The URL and API key go to `config\state.local.json`. |
| `05-create-foundry-agent.ps1 [-DryRun]` | Creates the Fabric IQ / file connections and a new agent version from the template. |
| `06-test-foundry-agent.ps1 -Question "..."` | Calls the agent through the Responses API, prints tool calls and downloads the returned files. |
| `07-publish-to-m365.ps1 [-Scope Shared\|Tenant]` | Publishes the agent to Teams / M365 Copilot and bumps the app version. |
| `deploy-all.ps1` | Runs 01 → 07. Switches: `-SkipProvision -SkipFileService -SkipTests -SkipPublish`. |

Then publish the **data agent** from the Fabric portal; see [docs/teams-m365.md](docs/teams-m365.md).

To use another config file, pass `-ConfigPath path\to\file.json` or set `$env:AGENT_CONFIG`. This makes it easy to keep one config per customer or environment.

## Customising for your domain

| What | Where |
|---|---|
| Agent names, descriptions, language, disclaimer | `config/agent.config.json` (`solution`, `fabric.dataAgent`, `foundry`, `m365`) |
| Which sources / tools are enabled | `fabric.dataAgent.sources.*` (omit or leave `id` empty to disable), `foundry.tools.*` |
| Data agent behaviour, KPI definitions, guardrails | `templates/data-agent/instructions.md` |
| Table and column descriptions | `templates/data-agent/lakehouse-descriptions.json` |
| Example question → SQL pairs | `templates/data-agent/fewshots.json` |
| Ontology entity descriptions | `templates/data-agent/ontology-descriptions.json` |
| Foundry agent behaviour, chart rules | `templates/foundry/instructions.md` |
| Colours, logo, number format, disclaimer on files | `fileService.branding` |
| Teams icons and store text | `m365.*`, `assets/` |

Templates use `{{PLACEHOLDER}}` values and `<!-- if:tool -->…<!-- endif -->` blocks that are dropped when a source or tool is disabled. See [docs/data-agent.md](docs/data-agent.md) and [docs/foundry-agent.md](docs/foundry-agent.md).

## Documentation

- [Architecture](docs/architecture.md): components, identity flow, deployment flow, diagrams
- [Fabric data agent](docs/data-agent.md): sources, definition format, descriptions, few-shots, MCP endpoint
- [Foundry agent](docs/foundry-agent.md): Fabric IQ tools, connections, instructions, testing
- [Teams and Microsoft 365 Copilot](docs/teams-m365.md): publishing both agents, versions, sharing
- [File service](docs/file-service.md): API, branding, storage options
- [Security](docs/security.md): identities, secrets, data access
- [Troubleshooting](docs/troubleshooting.md)

## Security notes

- `config/agent.config.json`, `config/*.local.json` and `out/` are git-ignored. The file-service API key exists only in `state.local.json`, as a Container Apps secret, and in the Foundry key connection.
- The agents are **read-only** and act with the user's own Fabric permissions. Nobody sees data they couldn't already query.
- File links are public but unguessable, and they expire. Read [docs/security.md](docs/security.md) before using real data.

## Status

Fabric data agents, Fabric IQ / ontology, the `fabric_iq_preview` Foundry tool and Microsoft 365 publishing from Foundry are **preview** features. API versions and payloads can change, so check the docs linked in each guide.

## License

[MIT](LICENSE)
