# File service

The file service is a small Flask app (`file-service/`) that turns data the agent already retrieved into **branded files**. It returns **HTTPS download links** that work in Teams and Microsoft 365 Copilot.

| Endpoint | Operation (OpenAPI) | Output |
|---|---|---|
| `POST /api/chart` | `createChart` | PNG chart: `bar`, `barh`, `grouped_bar`, `stacked_bar`, `line`, `area`, `combo` (bars + line on a secondary axis), `pie`, `donut` |
| `POST /api/dashboard` | `createDashboard` | One-page PNG: title, up to 6 KPI cards (value, delta, status), up to 6 charts |
| `POST /api/excel` | `createExcel` | `.xlsx`: one sheet per table, header styling, number formats, optional native Excel chart |
| `POST /api/powerpoint` | `createPowerPoint` | `.pptx`: title slide plus slides with a chart, bullets and/or a table, with speaker notes |
| `GET /files/{token}/{name}` | – | Download (no auth, unguessable token, expires) |
| `GET /healthz`, `GET /openapi.json` | – | Health check and the spec |

Every `POST` requires the `x-api-key` header and returns:

```json
{
  "url": "https://<app>/files/<token>/Revenue-by-region.png",
  "filename": "Revenue-by-region.png",
  "sizeBytes": 47842,
  "expiresUtc": "2026-01-08T10:00:00Z",
  "markdown": "**[Open the chart: Revenue by region](https://...png)**\n\n![Revenue by region](https://...png)\n\n[Download Revenue-by-region.png](https://...png?download=1)"
}
```

The agent is told to paste `markdown` **verbatim**, at the start of its answer. The Microsoft 365 Copilot app strips images from external domains and only keeps links, so the **Open the chart** link comes first: it opens the PNG in the browser (served inline; `?download=1` forces a download). Clients that render markdown images still show the preview.

Example chart request:

```json
{
  "type": "grouped_bar",
  "title": "East grew 14% while West declined",
  "subtitle": "Revenue, current year vs last year",
  "categories": ["East", "West", "North"],
  "series": [
    { "name": "2026", "values": [1250000, 830000, 46000] },
    { "name": "2025", "values": [1100000, 900000, 40000] }
  ],
  "value_format": "currency",
  "highlight": ["East"],
  "footer": "Source: Sales Model"
}
```

The full schema is in [`file-service/openapi.json`](../file-service/openapi.json). `05-create-foundry-agent.ps1` loads it into the agent's OpenAPI tool and sets `servers[0].url` to your Container App.

## Branding

Branding comes from environment variables, which `04-deploy-file-service.ps1` sets from `fileService.branding`:

| Config | Env var | Default | Effect |
|---|---|---|---|
| `name` | `BRAND_NAME` | `Analytics Agent` | Default dashboard and deck title |
| `primaryColor` | `BRAND_PRIMARY` | `#0F6CBD` | Titles, first series, table headers |
| `accentColor` | `BRAND_ACCENT` | `#F7630C` | Second series, highlights |
| `disclaimer` | `BRAND_DISCLAIMER` | empty | Footer on images, Excel sheets and slides |
| `numberLocale` | `NUMBER_LOCALE` | `en` | `en`: `$1.23M`, `89.1%`; `fr`: `1,23 M$`, `89,1 %` |
| `currencySymbol` | `CURRENCY_SYMBOL` | `$` | Currency formatting |
| `logo` / `logoWhite` | copied to `assets/logo.png` / `assets/logo-white.png` in the image | none | Logo on dashboards / white logo on the PowerPoint title slide |

Other variables: `API_KEY` (a Container Apps secret), `RETENTION_DAYS` (default 7), `DATA_DIR` (default `/tmp/agent-files`), `PUBLIC_BASE_URL` (optional; otherwise taken from the request host), `PORT`.

## Deployment

`scripts/04-deploy-file-service.ps1`:

1. Creates an Azure Container Registry (Basic) in the Foundry resource group and runs `az acr build`. No local Docker is needed.
2. Creates a Container Apps environment and app: external HTTPS ingress, 1 vCPU / 2 GiB, **1 replica**, gunicorn with 2 workers.
3. Generates an API key (or reuses it; `-RotateKey` makes a new one), stores it as a secret, and writes `url` / `apiKey` to `config/state.local.json`.

After rotating the key, re-run `05` so the Foundry connection gets the new key.

## Storage and retention

Files are written to the replica's local disk under a random 24-character token and deleted after `RETENTION_DAYS`. A restart or redeploy also deletes them. That is fine for chat. For durable or multi-replica storage, do one of these:

- mount an **Azure Files** share on `DATA_DIR` and raise `--max-replicas`; or
- change `_store()` in `app.py` to upload to **Blob Storage** and return a short-lived **SAS URL**. For private data, use user-delegation SAS.

## Run locally

```powershell
cd file-service
python -m venv .venv; .\.venv\Scripts\Activate.ps1
pip install -r requirements.txt
$env:API_KEY = "dev-key"; $env:BRAND_NAME = "Contoso"; python app.py
# another terminal
$b = '{"type":"bar","title":"Test","categories":["A","B"],"series":[{"name":"2026","values":[3,5]}]}'
Invoke-RestMethod http://localhost:8000/api/chart -Method Post -Headers @{ 'x-api-key' = 'dev-key' } -ContentType 'application/json' -Body $b
```
