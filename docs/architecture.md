# Architecture

## Components

| Component | Service | Role |
|---|---|---|
| Lakehouse | Fabric | Curated (gold) Delta tables read through the SQL analytics endpoint (T-SQL). |
| Semantic model | Fabric / Power BI | Governed measures, relationships and RLS (DAX). |
| Ontology | Fabric IQ (preview) | Business entities, relationships and definitions on top of the data. |
| Data agent | Fabric | Natural-language Q&A over the three sources. Exposed as an MCP server and in Microsoft 365 Copilot. |
| Foundry agent | Microsoft Foundry | Prompt agent (e.g. gpt-5.4-mini) that orchestrates the Fabric IQ tools and the file service. |
| Project connections | Microsoft Foundry | `RemoteTool` / `UserEntraToken` connections to the Fabric MCP endpoints, plus a `CustomKeys` connection for the file service. |
| File service | Azure Container Apps | Renders branded PNG charts, PNG dashboards, Excel and PowerPoint files and returns HTTPS links. |
| Teams / M365 Copilot | Microsoft 365 | Where users chat with both agents. |

```mermaid
flowchart TB
  subgraph Users["Users"]
    u1([Teams chat])
    u2([Microsoft 365 Copilot])
  end

  subgraph Foundry["Microsoft Foundry"]
    direction TB
    bot["M365 publish<br/>(Azure Bot + app package)"]
    agent["Foundry agent version<br/>instructions + tools"]
    model["Model deployment<br/>gpt-5.4-mini"]
    c1["conn: semantic-model"]
    c2["conn: ontology"]
    c3["conn: data-agent"]
    c4["conn: files (x-api-key)"]
  end

  subgraph Fabric["Microsoft Fabric workspace"]
    direction TB
    mcp1["MCP fabricaihub/integrations/m365"]
    mcp2["MCP ontologyEndpoint"]
    mcp3["MCP dataagents/{id}/agent"]
    sm[("Semantic model")]
    onto[("Ontology")]
    da["Data agent"]
    lh[("Lakehouse")]
  end

  subgraph ACA["Azure Container Apps"]
    fs["File service<br/>/api/chart, /api/dashboard,<br/>/api/excel, /api/powerpoint"]
    disk[("Local disk<br/>token/file, expires")]
  end

  u1 & u2 --> bot --> agent
  agent --- model
  agent --> c1 --> mcp1 --> sm
  agent --> c2 --> mcp2 --> onto
  agent --> c3 --> mcp3 --> da
  da --> lh & sm & onto
  agent --> c4 --> fs --> disk
  u1 & u2 -. "Agent Store app" .-> da
  u1 & u2 -. "GET /files/{token}/{name}" .-> fs
```

## Identity flow (on-behalf-of)

The Fabric connections use `authType: UserEntraToken`. Foundry swaps the user's token for one with the Power BI audience (`https://analysis.windows.net/powerbi/api`), so **each Fabric query runs as the user who asked**. Workspace roles, item permissions, RLS/OLS and sensitivity labels all apply. Foundry stores no Fabric credentials.

```mermaid
sequenceDiagram
  autonumber
  actor U as User (Teams)
  participant T as Teams / M365 Copilot
  participant A as Foundry agent
  participant M as Model
  participant F as Fabric MCP (semantic model / ontology / data agent)
  participant S as File service

  U->>T: "Revenue by region vs last year, as a chart and an Excel file"
  T->>A: message + user identity
  A->>M: instructions + tools + question
  M-->>A: call semantic-model GetSemanticModelSchema / ExecuteQuery (DAX)
  A->>F: MCP tools/call (OBO token, Power BI audience)
  F-->>A: rows (filtered by the user's permissions / RLS)
  M-->>A: call files createChart + createExcel (numbers from step 6)
  A->>S: POST /api/chart, /api/excel (x-api-key)
  S-->>A: { url, markdown } per file
  A-->>T: answer + image + download links
  U->>S: GET /files/{token}/{name}.xlsx (unguessable, expiring link)
```

The **data agent published to Microsoft 365 Copilot** follows the same principle: Copilot calls the data agent as the signed-in user.

## Deployment flow

```mermaid
flowchart LR
  cfg[/"config/agent.config.json<br/>+ templates/*"/] --> s1
  s1["01 deploy data agent<br/>discover tables + entities,<br/>push draft + published"] --> s2["02 test data agent<br/>(MCP)"]
  s2 --> s3["03 provision Foundry<br/>account, project, model, roles"]
  s3 --> s4["04 deploy file service<br/>ACR build + Container App"]
  s4 --> s5["05 create Foundry agent<br/>connections + agent version"]
  s5 --> s6["06 test Foundry agent<br/>(Responses API)"]
  s6 --> s7["07 publish to M365<br/>(bot + app, version bump)"]
  s1 -. "manual: Fabric portal<br/>Publish to Agent Store" .-> m365[("Teams / M365 Copilot")]
  s7 --> m365
  state[("config/state.local.json<br/>dataAgentId, fileService url/key,<br/>agent version, app version")]
  s1 & s4 & s5 & s7 --> state
```

Every script is **idempotent**: re-running it updates the existing items instead of creating duplicates. The exceptions are `05`, which creates a new agent version each run, and `07`, which bumps the app version. Runtime values go to `config/state.local.json` (git-ignored), next to the config file.

## File flow

Foundry agents published to Teams cannot share Code Interpreter output: `sandbox:/mnt/data/...` links show up as empty links. The agent therefore calls the file service through an **OpenAPI tool**:

```mermaid
flowchart LR
  q["User asks for a chart / Excel / deck"] --> d["Agent queries Fabric IQ<br/>(real numbers only)"]
  d --> call["OpenAPI tool call<br/>createChart / createDashboard /<br/>createExcel / createPowerPoint"]
  call --> r["File service renders with brand palette,<br/>logo, number format, disclaimer"]
  r --> st["Stores under /files/{random token}/{name}<br/>expires after retentionDays"]
  st --> md["Returns { url, markdown }"]
  md --> ans["Agent pastes markdown verbatim<br/>image preview + download link in Teams"]
```

## Design choices

- **Config + templates instead of code changes.** A new domain needs a new config, new descriptions, new few-shots and new definitions. No script changes.
- **Semantic model first.** Governed measures give consistent numbers. The data agent and lakehouse handle row-level detail and serve as a fallback.
- **Data agent as an MCP tool.** The same governed agent serves Copilot directly and serves the Foundry agent.
- **No Code Interpreter.** The file service gives deterministic, branded output and links that work in Teams.
- **Stable agent name.** Each change creates a new Foundry agent version under the same name, and republishing bumps the M365 app version. Users keep the same app.
