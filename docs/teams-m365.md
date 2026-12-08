# Teams and Microsoft 365 Copilot

Both agents can be used in **Teams** and in **Microsoft 365 Copilot** (`https://m365.cloud.microsoft` → Agents). They are published in different ways.

```mermaid
flowchart LR
  subgraph Fabric
    da["Data agent"]
  end
  subgraph Foundry
    fa["Foundry agent"]
  end
  da -- "Fabric portal:<br/>Publish → Publish to Agent Store" --> store[("Microsoft 365<br/>Agent Store")]
  fa -- "07-publish-to-m365.ps1<br/>(bot registration + app package)" --> store
  store --> teams["Teams"]
  store --> copilot["Microsoft 365 Copilot"]
```

## Prerequisites

- Users have a **Microsoft 365 Copilot** licence.
- The Teams admin center allows custom apps / agents for these users, and *Shared* agents if you use that scope.
- **Fabric admin portal**: Copilot and Azure OpenAI Service enabled, data agent enabled, and the *publish data agents to Microsoft 365 Copilot* setting enabled (the name depends on the release).
- Users have at least **Read** on the Fabric items: the data agent plus the lakehouse, semantic model and ontology behind it. Both agents query **as the user**.

## 1. Fabric data agent in Microsoft 365 Copilot

This is a portal step. There is no public API for it yet.

1. Run `01-deploy-data-agent.ps1` so the published stage is up to date.
2. In Fabric, open the workspace and the data agent.
3. Click **Publish**, add a description, and confirm. This publishes the current draft.
4. Choose **Publish to Agent Store** (Microsoft 365 Copilot), or tick that option in the publish dialog.
5. After a few minutes, users find the agent in **Microsoft 365 Copilot → Agents** (search for the display name) and can pin it. In Teams, it appears in Copilot chat's agent list.

When you change it later, re-run `01` and publish again from the portal if the store version doesn't pick up the change.

## 2. Foundry agent in Teams and Microsoft 365 Copilot

```powershell
powershell -ExecutionPolicy Bypass -File scripts\07-publish-to-m365.ps1              # Shared scope, auto version bump
powershell -ExecutionPolicy Bypass -File scripts\07-publish-to-m365.ps1 -Scope Tenant
powershell -ExecutionPolicy Bypass -File scripts\07-publish-to-m365.ps1 -AppVersion 2.0.0
```

The script calls `POST {project endpoint}/agents/{agentName}/microsoft365/publish?api-version=v1`. Foundry then:

- registers an **Azure Bot Service** bot for the agent (`performBotRegistration: true`);
- builds a Teams / M365 **app package** from the `m365` section of the config (display name, descriptions, developer info, URLs) and the icons (`colorIcon` 192×192, `outlineIcon` 32×32 white on transparent);
- makes it available in the chosen scope:

| Scope | Who sees it | Approval |
|---|---|---|
| `Shared` | You, and the people you share it with | None |
| `Tenant` | Whole organization | A Microsoft 365 admin approves it in the admin center (Integrated apps / Agents) |

You can also publish from the Foundry portal: **Agents → your agent → Publish → Microsoft 365 and Teams**.

### Versions and updates

- **The app version must increase on every publish.** The script saves the last version in `state.local.json` and bumps the patch number.
- Changing the instructions or tools (`05`) creates a new agent version. **Republish (`07`)** so the app uses it.
- **Keep `foundry.agentName` stable.** A new name creates a second bot and app.
- Teams and Copilot cache app metadata, so new names or icons can take 5–30 minutes to appear. Restart Teams, or start a new chat with the agent.

## 3. Using the agents

- **Teams**: open **Apps → your agent** (or the Copilot agent list), then **Add / Open**. Chat with it in a 1:1 conversation.
- **Microsoft 365 Copilot**: open `https://m365.cloud.microsoft`, go to **Agents**, select the agent and pin it.
- Ask for files in plain language, for example "as a chart", "give me an Excel file", "make a 3-slide deck for my meeting". The Foundry agent returns image previews and download links from the file service.

## Limitations

- Code Interpreter files (`sandbox:` links) don't work in Teams or Copilot. That is why the file service exists.
- Long answers (several data agent calls) can take 30–90 s. Prefer the semantic model for aggregates.
- Both publishing paths are **preview** features and the UI labels can change. Check the current Microsoft Learn pages:
  - [Fabric data agent in Microsoft 365 Copilot](https://learn.microsoft.com/fabric/data-science/data-agent-microsoft-365-copilot)
  - [Publish Foundry agents to Microsoft 365 Copilot and Teams](https://learn.microsoft.com/azure/ai-foundry/agents/how-to/publish-copilot)
