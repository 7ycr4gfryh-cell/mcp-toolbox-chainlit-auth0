# Per-user BigQuery access across two trust domains (Auth0 identity + delegated-OAuth data)

A reproducible demo where **identity and data access live in separate trust domains**, yet each user
still only sees the BigQuery data their **own IAM** allows — enforced by BigQuery, never by a shared
service account.

- **Identity** comes from **Auth0** (the app login). It proves *who* you are; it grants *no* data access.
- **Data access** is brokered by a standalone **token-gateway**: the user does a one-time "Connect"
  (a separate delegated Google OAuth for the `bigquery` scope); the gateway stores that user's
  **refresh token** in a Secret Manager **vault** and mints fresh access tokens on demand.
- The **agent** forwards the user's BigQuery access token through the
  [MCP Toolbox](https://mcp-toolbox.dev) (`useClientOAuth`) down to BigQuery.

```
Browser ──Auth0 login (identity only)──► analytics-agent (Chainlit + ADK, Cloud Run, public)
   │                                        │  └─ "Connect bigquery" ─► token-gateway /connect/start
   │                                        │       Google consent (bigquery) ─► /connect/callback
   │                                        │            └─► refresh token saved in vault (Secret Manager)
   │                                        │  per query: GET gateway /token   (auth: agent SA ID token)
   │                                        ▼          └─► fresh user access token
   │                          MCP Toolbox (Cloud Run, IAM-only, useClientOAuth)
   │   Authorization: Bearer <user's BigQuery token>  +  X-Serverless-Authorization: <agent-SA ID token>
   │                          BigQuery  (enforces THAT user's IAM)
   └─ the LLM runs on Vertex AI via the agent's service account — a separate credential, by design
```

Each service runs as its own least-privilege service account; the Toolbox is **IAM-only** (the agent
authorizes the call with its SA ID token in `X-Serverless-Authorization`, leaving `Authorization`
free for the user's forwarded BigQuery token). See [SECURITY.md](SECURITY.md) for the full model.

Why a gateway? The app's IdP (Auth0) and the data's authority (Google/BigQuery) are **different
OAuth systems**. The gateway is the only place that holds the Google client secret and the per-user
refresh tokens, and it's generic: onboard another OAuth-protected backend by adding an entry to
`gateway/resources.yaml` + the agent's `MCP_SERVERS` — no code change.

The pattern is about **MCP + token-passthrough**, not any one MCP implementation. This repo ships
**two interchangeable "stamps"** behind the same agent + gateway: the **MCP Toolbox** stamp
(BigQuery, `useClientOAuth`) above, and a **FastMCP-from-OpenAPI** stamp in
[`supplychain/`](supplychain/README.md) — a self-contained demo that points the *same* gateway at a
*non-Google* OAuth provider and reproduces the passthrough with a custom `httpx` auth flow. It's the
clearest proof that the gateway is provider-agnostic and the approach isn't tied to BigQuery.

## Repo layout
| Path | What |
|---|---|
| `adk/app.py` | Chainlit front end: Auth0 login + ADK Runner + "Connect" links |
| `adk/analytics_agent/agent.py` | ADK agent; one MCP toolset per `MCP_SERVERS` entry; forwards each user's token |
| `adk/analytics_agent/gateway_client.py` | Signs "Connect" links; fetches user tokens from the gateway |
| `adk/Dockerfile` | Cloud Run image (sequential install dodges an adk/chainlit otel clash) |
| `gateway/app.py` | Generic OAuth + token-vault gateway (`/connect/*`, `/token`, `/disconnect`, `/health`) |
| `gateway/resources.yaml` | Registry of downstream OAuth resources (add one = config only) |
| `gateway/{registry,vault,auth}.py` | Config loading, Secret Manager vault, link-signing + agent auth |
| `gateway/apigateway.yaml.tmpl` | OpenAPI for the optional API Gateway front (see `scripts/07`) |
| `tools.yaml.tmpl` | Toolbox config template (`${PROJECT_ID}` injected by scripts) |
| `setup.env.example` | Copy to `setup.env`, fill in your values |
| `scripts/` | Idempotent setup + deploy scripts (`01`–`06`, optional `07`) |
| [`supplychain/`](supplychain/README.md) | **Second MCP stamp** (FastMCP + OpenAPI): a self-contained demo of the same passthrough against a non-Google OAuth provider |
| [`SECURITY.md`](SECURITY.md) | Threat model + implemented vs. deferred controls |

## Prerequisites
- A **GCP project with billing**, and `gcloud` + `bq` installed and authenticated
  (`gcloud auth login`; for local dev also `gcloud auth application-default login`).
- An **Auth0** tenant (free tier is fine).
- `python3`, `curl`. For local dev: Docker is **not** required.
- Two Google test accounts to play the two users.

## Reproduce on the cloud (≈15 min)
```bash
cp setup.env.example setup.env      # edit: PROJECT_ID, REGION, USER_A_EMAIL, USER_B_EMAIL

scripts/01_enable_apis.sh           # run/build/AR/secretmanager/bigquery/aiplatform
scripts/02_bigquery_setup.sh        # datasets + tables + per-user IAM (A->finance, B->marketing)

scripts/print_oauth_setup.sh        # prints the TWO manual setups with exact callback URLs
#   --> MANUAL: (1) create the Auth0 Regular Web App (identity), and
#               (2) create the Google Web OAuth client + consent screen (data/BigQuery).
#   --> put AUTH0_DOMAIN, AUTH0_CLIENT_ID, GOOGLE_OAUTH_CLIENT_ID into setup.env

scripts/03_secrets_iam.sh           # renders tools.yaml; creates chainlit + link-signing secrets;
                                    #   prompts for the Google + Auth0 client secrets; grants SA roles
scripts/04_deploy_toolbox.sh        # deploy Toolbox to Cloud Run (IAM-only, client-OAuth)
scripts/05_deploy_gateway.sh        # deploy token-gateway; prints /connect/callback to verify
scripts/06_deploy_agent.sh          # build + deploy the agent; prints its URL + Auth0 callback
```

This default flow gives a working, already-hardened setup (IAM-only Toolbox, dedicated SAs). The
**gateway** stays public with app-layer auth on `/token`. If your org forbids public Cloud Run
(`--allow-unauthenticated`), run the optional step to front `/connect/*` with API Gateway and flip
the gateway to IAM-only too:
```bash
scripts/07_deploy_apigateway.sh     # prints the API Gateway host + the exact follow-up commands
#   --> register https://<api-gateway-host>/connect/callback on the Google OAuth client, then:
#   GATEWAY_PUBLIC=0 GATEWAY_PUBLIC_HOST=https://<host> scripts/05_deploy_gateway.sh
#   GATEWAY_PUBLIC_HOST=https://<host> scripts/06_deploy_agent.sh
```
The predicted URLs printed in step 3 match the real Cloud Run URLs for default services, so the
callbacks you registered should already be correct. (If you customized service names, re-check the
URLs that `05`/`06` print and update the Auth0 + Google clients accordingly.)

Open the agent URL → sign in via **Auth0** → click **Connect bigquery** (one-time Google consent) →
ask a question. As `USER_A` you see `demo_finance` only; as `USER_B` (incognito) → `demo_marketing`
only. Asking for the other dataset returns a BigQuery **Access Denied**, explained by the agent.
Same app, same tools — results decided purely by who signed in and what their IAM allows.

> The OAuth/Auth0 client + consent-screen steps can't be cleanly scripted (no stable API), so
> they're documented instead. Everything else is one command each and idempotent (safe to re-run).

## Run locally (three processes)
```bash
# 1) Toolbox (downloads the binary, renders tools.yaml, serves on :9090)
scripts/local_run.sh

# 2) Gateway (:8001)
cd gateway && cp .env.example .env     # fill GOOGLE_CLOUD_PROJECT + GOOGLE_OAUTH_CLIENT_ID/SECRET
python -m venv .venv && . .venv/bin/activate && pip install -r requirements.txt
uvicorn app:app --port 8001 --env-file .env

# 3) Agent (:8000)
cd adk && cp .env.example .env         # fill OAUTH_AUTH0_* + leave the 127.0.0.1 URLs
python -m venv .venv && . .venv/bin/activate && pip install -r requirements.txt
chainlit run app.py                    # http://localhost:8000
```
Locally the agent↔gateway calls use a shared `GATEWAY_DEV_TOKEN` (set identically in both `.env`
files); in cloud that's unset and the agent authenticates with its **service-account ID token**.
Register the localhost callbacks too: `http://localhost:8000/auth/oauth/auth0/callback` (Auth0) and
`http://localhost:8001/connect/callback` (Google client). Local LLM needs ADC
(`gcloud auth application-default login`).

## Tear down
```bash
scripts/teardown.sh                  # deletes services, static secrets, the per-user token vault, datasets
```

## Notes
- **No service-account override**: BigQuery only ever sees the end user's forwarded token. The
  agent's SA is used only for Vertex (LLM) and for its ID token to the gateway/Toolbox.
- **Per-service least-privilege SAs**: `agent-sa` (Vertex + the 3 secrets it mounts), `gateway-sa`
  (a custom `tokenVaultManager` role, not `secretmanager.admin`), `toolbox-sa` (no project roles).
- In the **default** flow the gateway is public so the browser can reach `/connect/*`; `/token` +
  `/disconnect` are protected at the app layer (`gateway/auth.py`) — only the agent SA's ID token
  (audience = gateway URL, email = `agent-sa`). The optional `07` step removes even that public
  surface (API Gateway front + IAM-only gateway).
- **Disconnect**: the UI shows a "Disconnect" action per connected resource → revokes the refresh
  token at Google and deletes the vault entry; a revoked/expired token self-heals (re-prompts to connect).
- BigQuery dataset access uses dataset **ACLs** (`READER`) because dataset-level IAM needs
  allowlisting; sample tables are kilobytes (free tier).
- OAuth `bigquery` is a sensitive scope → keep the Google app in **Testing** with explicit test users.
- The user's access token lasts ~1h, but the gateway holds the **refresh token**, so the agent keeps
  getting fresh tokens without re-prompting — **except** while the Google OAuth app is in **Testing**,
  where refresh tokens are revoked after **7 days** (users must reconnect; the gateway self-heals and
  re-prompts). Publish/verify the app for long-lived refresh tokens. ADK sessions are in-memory
  (Cloud Run session affinity, which `06` enables).
- Never committed: `setup.env`, `adk/.env`, `gateway/.env`, the rendered `tools.yaml`, OAuth
  secrets/tokens, the Toolbox binary, the venvs (all gitignored).
