# Second MCP stamp: FastMCP + OpenAPI (supply-chain demo)

A self-contained, **second implementation** of the same per-user-authorization pattern — built with
[FastMCP's OpenAPI integration](https://gofastmcp.com/integrations/openapi) instead of MCP Toolbox.
It plugs into the **same** ADK/Chainlit agent + token-gateway used by the BigQuery stamp.

The Toolbox stamp proves the pattern against Google/BigQuery. This stamp proves two more things:

1. **The token-gateway is provider-agnostic.** The "data" trust domain here is a *non-Google* OAuth
   server (embedded, below). Onboarding it was **config only** — one entry in
   `../gateway/resources.yaml`, no gateway code change.
2. **FastMCP can reproduce the Toolbox token-passthrough.** Toolbox has a declarative
   `useClientOAuth: true`; FastMCP does not, so we wire the equivalent with a custom `httpx.Auth`
   flow that forwards the caller's bearer per request (`mcp_server.py`). Downstream fine-grained
   access control then holds exactly as it does with Toolbox.

## What's in the box (all local, pure-pip, no GCP backend)

| File | Role | Maps to |
|---|---|---|
| `oauth_as.py` | Embedded OAuth2/OIDC **authorization server** (auth-code + PKCE, refresh, RFC 7009 revoke; RS256 JWTs + JWKS) | the "data" provider (was Google) |
| `api.py` | Dummy **supply-chain API**: validates the JWT via JWKS, returns only orders whose `owner == sub`; 403 cross-user, 401 unauth | the protected resource (was BigQuery) |
| `mcp_server.py` | **FastMCP** server: `from_openapi(api.openapi)` + `ForwardCallerToken` — forwards the caller's token downstream | the **MCP Toolbox** box |
| `seed.py` | Demo users (`alice`/`bob`), the gateway OAuth client, demo orders, ports | — |

Trust domains stay separate, same as the main demo: **identity** is still Auth0 (the app login);
**data authority** is this supply-chain OAuth server. Signing into the app does not grant order
access — the user must separately **Connect supplychain** (authenticate to this AS as `alice`/`bob`).

```
agent (ADK/Chainlit) ──Authorization: Bearer <user's supplychain token>──► FastMCP (:9100/mcp)
                                                     │  ForwardCallerToken httpx.Auth (passthrough)
                                                     ▼
                              supply-chain API (:9001)  ──validates JWT via JWKS, owner==sub──►  orders
   token-gateway (:8001) ── delegated OAuth (auth-code+PKCE) ─► OAuth AS (:9000) ─► vault (refresh token)
```

## The passthrough seam (the crux)

```python
class ForwardCallerToken(httpx.Auth):
    def auth_flow(self, request):
        # include={"authorization"} is REQUIRED: get_http_headers() strips it by default.
        auth = get_http_headers(include={"authorization"}).get("authorization")
        if auth:
            request.headers["Authorization"] = auth
        yield request
```

Two non-obvious facts this verified on FastMCP 3.3.1: (1) `get_http_headers()` **drops
`authorization`** unless you pass `include=`; (2) the inbound token (a `ContextVar` set by the HTTP
transport) **is** visible inside the httpx auth flow during tool execution — so no middleware
workaround is needed. Forwarding *only* `authorization` also means a cloud `X-Serverless-Authorization`
invoker header would never leak to the backend.

## Run it

### A) Standalone (prove the passthrough in isolation)
```bash
python -m venv .venv && . .venv/bin/activate && pip install -r requirements.txt
./run_local.sh        # OAuth AS :9000, API :9001, FastMCP :9100
# in another shell (same venv):
pytest -v             # alice->only her orders, bob->only his, cross-user 403, no token 401
```

### B) Through the full agent harness, locally (same UI as the BigQuery demo)
1. Start this stack: `./run_local.sh`.
2. Gateway: ensure `gateway/.env` has `SUPPLYCHAIN_CLIENT_ID/SECRET` + `SUPPLYCHAIN_AS_URL`
   (defaults already match `seed.py`), then run the gateway as in the main README.
3. Agent: set `MCP_SERVERS` to the supplychain entry (see `adk/.env.example`) and
   `chainlit run app.py`.
4. In the browser: sign in via Auth0 → **Connect supplychain** → log into the AS as **alice**
   (password `demo`) → ask *"show my orders"* (you see only alice's). Repeat incognito as **bob**.
   Ask for an order you don't own → 403, the agent explains. **Disconnect** → token revoked at the AS.

### C) Cloud Run (hardened, org-compliant) — `scripts/08_deploy_supplychain.sh`
Mirrors the BigQuery topology — **nothing uses `--allow-unauthenticated`**; the only public edge is
API Gateway:
- `sc-oauth-as` — IAM-only Cloud Run behind **its own API Gateway**; single-instance with a stable
  RSA signing key from Secret Manager (so the JWKS is consistent). Because ESPv2 moves the caller's
  `Authorization` to `X-Forwarded-Authorization`, the AS reads the gateway's client creds from there.
- `sc-fastmcp` — IAM-only; the agent invokes it with its SA ID token in `X-Serverless-Authorization`
  (the same header trick as the Toolbox), leaving `Authorization` for the user's supplychain token.
  The supply-chain API is co-located on `localhost` inside this service.

`08` builds one image (role chosen at runtime by `$SC_ROLE`), deploys both services, redeploys the
gateway (hardened) so it learns the `supplychain` resource, and updates the agent's `MCP_SERVERS` in
place. Prereq: the BigQuery stack is already deployed + hardened (`scripts/01`–`07`). Teardown is
covered by `scripts/teardown.sh`.

## Out of scope (deliberately)
- **FastMCP `JWTVerifier`** on the MCP server itself (validate the inbound token's issuer/audience
  *before* forwarding) — a natural security upgrade over Toolbox's blind forward; not wired here.
- **Hardening the embedded AS** — it's demo-grade: in-memory users/clients/codes and a trivial login.
  In cloud it runs single-instance with a stable key; a restart still drops issued refresh tokens
  (users reconnect; the gateway self-heals). Don't use this AS for anything real.
