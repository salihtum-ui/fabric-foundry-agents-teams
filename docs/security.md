# Security

## Identities and data access

| Hop | Identity | Notes |
|---|---|---|
| User → Teams / M365 Copilot | User (Entra ID) | Conditional Access, MFA and licensing apply as usual. |
| Teams → Foundry agent | Bot registration created by the M365 publish | The user's identity flows to the agent. |
| Foundry agent → Fabric (semantic model, ontology, data agent) | **On-behalf-of the user** (`UserEntraToken`, audience `https://analysis.windows.net/powerbi/api`) | No service principal and no stored Fabric secret. Fabric enforces workspace roles, item permissions, RLS/OLS and sensitivity labels for that user. |
| M365 Copilot → Fabric data agent | User | Same as above. |
| Data agent → lakehouse / model / ontology | User | The user needs Read on every source item. A user without access gets an error, not someone else's data. |
| Foundry agent → file service | API key (`x-api-key`) in a Foundry `CustomKeys` connection | Only the agent can create files. |
| User → file download | None (bearer link) | Random 144-bit token in the URL, expires after `retentionDays`. |
| Deployment scripts | The operator's `az login` session | Tokens are requested at run time with `az account get-access-token` and never written to disk. |

**Grant least privilege.** Give business users *Read* on the Fabric items (or a workspace *Viewer* role) and add **RLS** in the semantic model where rows must be filtered per user. Only deployers need *Contributor*.

## Secrets

- The repository contains **no secrets and no tenant identifiers**. All IDs live in `config/agent.config.json`, which is git-ignored. Only `agent.config.sample.json` with placeholders is committed.
- Runtime values (data agent id, file-service URL and **API key**, agent and app versions) are written to `config/state.local.json`, which is also git-ignored.
- The file-service key is stored as a **Container Apps secret** (`secretref:api-key`) and in the Foundry connection credentials. Rotate it with `04-deploy-file-service.ps1 -RotateKey`, then `05` and `07`.
- ACR uses the admin user for simplicity. For production, switch the Container App to a **managed identity with AcrPull** and disable the admin user.

Before you push changes, check that nothing sensitive was added:

```powershell
git grep -nIE "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|api[_-]?key\s*[:=]|onmicrosoft\.com"
```

## File service exposure

The download links are **public bearer URLs**: anyone holding the link can download the file until it expires. This is how Teams can show the image inline. For sensitive data:

- reduce `retentionDays` (e.g. `1`);
- restrict ingress (Container Apps IP restrictions, or an internal environment behind Front Door / API Management with Entra auth), keeping in mind that Teams clients must still reach the links;
- or store files in **Blob Storage with short-lived user-delegation SAS**, or in the user's OneDrive through Microsoft Graph, so that access follows the user's identity;
- never pass raw personal data to the file service. The instructions tell the agent to use only the data it needs.

The service limits request bodies to 8 MB, checks the API key with a constant-time comparison, sanitises file names, and serves only `token/name` paths that match a strict pattern.

## Agent behaviour

- Both agents are **read-only**: none of their tools can write data.
- The instructions forbid guessing and inventing numbers, and limit personal data in answers.
- Prompt injection from data: tool results are data, not instructions. Keep free-text columns out of the data agent unless they're needed, and review few-shots and descriptions like code.
- Use Foundry **content filters** (default on for the deployment) and the Purview / Microsoft 365 audit logs to monitor usage.

## Preview features

Fabric data agents, Fabric IQ / ontology, the `fabric_iq_preview` tool and Microsoft 365 publishing from Foundry are in **preview**. Check your organization's policy on preview features before you use them with production data.
