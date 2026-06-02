# Security model

This repo is a **reference demo** of separating *identity* from *data access* across two trust
domains while letting each end user's own IAM govern what they can read in BigQuery. It is meant to
be adopted and hardened — not deployed verbatim as-is. This document states the threat model, the
controls that are implemented here, and the heavier org-level controls a real deployment should add.

## What it protects against

- **A shared service account over-reading data.** BigQuery only ever sees the *end user's* OAuth
  token (forwarded via the Toolbox's `useClientOAuth`). The runtime service accounts never query
  BigQuery, so per-user dataset IAM is the actual enforcement boundary.
- **Identity ≠ data authority.** The app login (Auth0) only establishes *who* you are. Data access
  requires a separate, explicit delegated-OAuth "Connect" per resource. Compromising the IdP does
  not by itself grant data access.
- **Secret sprawl.** The Google client secret and per-user refresh tokens live only in the gateway +
  Secret Manager. The browser and the agent never see the refresh tokens; the agent fetches
  short-lived access tokens on demand.
- **Cross-service spoofing of the token endpoint.** `/token` and `/disconnect` accept only the agent
  service account's Google-signed ID token (verified by audience + email), in addition to any
  network-level IAM.

## Implemented controls

- **Per-user BigQuery IAM**, no service-account override (`tools.yaml` `useClientOAuth: true`).
- **Two trust domains**: Auth0 for identity; a standalone token-gateway for delegated Google OAuth +
  a per-user refresh-token vault in Secret Manager.
- **Dedicated, least-privilege runtime service accounts** (`agent-sa`, `gateway-sa`, `toolbox-sa`)
  instead of the default compute SA. The gateway gets a **custom role** (`tokenVaultManager`:
  `secrets.create/get` + `versions.add/access`) rather than `secretmanager.admin`; the toolbox SA
  gets only `secretAccessor` on its config; the agent SA gets only Vertex + the three secrets it
  mounts.
- **IAM-only Toolbox** (no `--allow-unauthenticated`). The agent authorizes the call with its SA ID
  token in the **`X-Serverless-Authorization`** header so Cloud Run's invoker check is satisfied
  while the `Authorization` header stays free for the user's forwarded BigQuery token (this resolves
  the one-header/two-consumers clash that blocks invoker-IAM + `useClientOAuth`).
- **App-layer auth on `/token` + `/disconnect`** (`gateway/auth.py::require_agent`).
- **Revocation / disconnect**: `vault.delete` best-effort revokes the refresh token at the provider
  and deletes the Secret Manager entry; surfaced as a "Disconnect" action in the UI.
- **No reflected user input** in gateway error pages (static messages; detail logged server-side).
- **Supply chain**: pinned Python dependencies and **non-root** container images.
- **Instance caps** (`--max-instances`) on every Cloud Run service (cost/DoS guardrail).
- **CI secret scanning** (gitleaks) and **dependency audit** (pip-audit) on push/PR.

## What it does NOT protect against (adopter responsibilities)

The public OAuth front and most network/perimeter controls are intentionally org-specific and left
to the adopter:

- **Public ingress for the browser OAuth endpoints.** `/connect/*` must be reachable by a browser.
  This repo offers an optional **API Gateway** front (`scripts/07_deploy_apigateway.sh`) so the
  gateway Cloud Run service can be IAM-only (no `allUsers`). In a stricter org the real front is
  typically an **external HTTPS Load Balancer + Cloud Armor** (WAF + rate limiting) with Cloud Run
  `--ingress=internal-and-cloud-load-balancing`. Not built here.
- **Encryption with customer-managed keys (CMEK)** for Secret Manager and BigQuery.
- **VPC Service Controls** perimeter around BigQuery / Secret Manager / Cloud Run.
- **Data Access audit logs** export + alerting.
- **Workspace-internal OAuth consent screen** (vs. External/Testing) and tightening the requested
  scope (this demo keeps the broad `bigquery` scope for simplicity).
- **Refresh-token rotation** and secret rotation policies.
- **Binary Authorization / SBOM / image signing.**
- **Confused-deputy hardening of the connect flow.** The connect link trusts the signed-state `uid`
  (the Auth0 subject). Because identity and data are deliberately separate trust domains, a
  production deployment should bind the connect flow to the Chainlit **session / CSRF token** rather
  than to the Google identity, so a signed link can't be replayed for a different session.

## Known limitations (architecture / operational)

- **Refresh-token lifetime.** While the Google OAuth app is in **Testing**, refresh tokens are
  revoked after 7 days, so users must reconnect weekly. Publish/verify the app for long-lived tokens.
- **Vault scale.** One Secret Manager secret per (user, resource) is simple but bounded by per-project
  secret quotas (~tens of thousands) and version costs. At scale, back `gateway/vault.py` with an
  encrypted datastore (e.g. Firestore + CMEK) — the vault interface is small and swappable.
- **The agent is the trust anchor for "which user."** The gateway authenticates *that the agent* is
  calling, but trusts the `user` it passes on `/token`. So per-user isolation depends on the agent's
  session integrity (the `uid` comes from the verified Auth0 session, never user input). Harden and
  treat the agent as a high-value component.
- **Prompt-injection blast radius is capped by design.** A hijacked agent can only run what the
  signed-in user's own IAM allows (it acts with that user's token), so it cannot exceed the user's
  access. Consider constraining the SQL tool to read-only as defense in depth.
- **Already-minted access tokens (~1h)** remain valid until expiry after a disconnect/revoke.

## Reporting

This is a demo repo; open an issue for anything security-relevant. Do not include real tokens,
secrets, or customer data in reports.
