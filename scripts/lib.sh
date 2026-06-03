#!/usr/bin/env bash
# Sourced by every script. Loads setup.env and derives shared values.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [[ ! -f "$ROOT/setup.env" ]]; then
  echo "ERROR: $ROOT/setup.env not found. Run: cp setup.env.example setup.env  then edit it." >&2
  exit 1
fi
set -a; source "$ROOT/setup.env"; set +a

: "${PROJECT_ID:?set PROJECT_ID in setup.env}"
: "${USER_A_EMAIL:?set USER_A_EMAIL in setup.env}"
: "${USER_B_EMAIL:?set USER_B_EMAIL in setup.env}"
REGION="${REGION:-us-central1}"

PROJECT_NUMBER="$(gcloud projects describe "$PROJECT_ID" --format='value(projectNumber)')"
RUNTIME_SA="${PROJECT_NUMBER}-compute@developer.gserviceaccount.com"

TOOLBOX_SERVICE="${TOOLBOX_SERVICE:-toolbox}"
GATEWAY_SERVICE="${GATEWAY_SERVICE:-token-gateway}"
AGENT_SERVICE="${AGENT_SERVICE:-analytics-agent}"
DS_A="${DS_A:-demo_finance}"
DS_B="${DS_B:-demo_marketing}"

# Second stamp (FastMCP supply-chain demo, scripts/08). sc-oauth-as is public (app-layer auth);
# sc-fastmcp is IAM-only (FastMCP + the co-located API) and invoked by the agent.
SC_AS_SERVICE="${SC_AS_SERVICE:-sc-oauth-as}"
SC_MCP_SERVICE="${SC_MCP_SERVICE:-sc-fastmcp}"
SC_SA="${SC_SA:-supplychain-sa}"
SC_SA_EMAIL="${SC_SA}@${PROJECT_ID}.iam.gserviceaccount.com"
SECRET_SC_SIGNING="supplychain-signing-key"      # stable RSA private key (PEM) for the AS
SECRET_SC_CLIENT="supplychain-client-secret"     # the gateway's OAuth client secret at the AS
SC_CLIENT_ID="${SC_CLIENT_ID:-gateway-supplychain}"
# API Gateway that publicly fronts the IAM-only sc-oauth-as (reuses apigw-sa as the invoker).
SC_APIGW_API_ID="${SC_APIGW_API_ID:-supplychain-oauth-as}"
SC_APIGW_GW_ID="${SC_APIGW_GW_ID:-supplychain-oauth-as-gw}"

# Static secrets (per-user data tokens are created dynamically by the gateway vault as tok-*).
SECRET_TOOLS="toolbox-tools"               # rendered tools.yaml (Toolbox)
SECRET_CHAINLIT="chainlit-auth-secret"     # Chainlit session signing (agent)
SECRET_LINK="link-signing-secret"          # connect-link signing, shared agent<->gateway
SECRET_GOOGLE_OAUTH="google-oauth-client-secret"  # Google Web client secret (gateway/BigQuery)
SECRET_AUTH0="auth0-client-secret"         # Auth0 app client secret (agent/identity)

# Minimal custom role for the gateway vault (create/get secrets + add/access versions).
VAULT_ROLE_ID="tokenVaultManager"

# Dedicated per-service runtime SAs (least privilege; created in 03_secrets_iam.sh).
AGENT_SA="${AGENT_SA:-agent-sa}"
GATEWAY_SA="${GATEWAY_SA:-gateway-sa}"
TOOLBOX_SA="${TOOLBOX_SA:-toolbox-sa}"
APIGW_SA="${APIGW_SA:-apigw-sa}"
APIGW_API_ID="${APIGW_API_ID:-token-gateway-connect}"   # optional API Gateway (scripts/07)
APIGW_GW_ID="${APIGW_GW_ID:-token-gateway-gw}"
sa_email() { echo "$1@${PROJECT_ID}.iam.gserviceaccount.com"; }
AGENT_SA_EMAIL="$(sa_email "$AGENT_SA")"
GATEWAY_SA_EMAIL="$(sa_email "$GATEWAY_SA")"
TOOLBOX_SA_EMAIL="$(sa_email "$TOOLBOX_SA")"
APIGW_SA_EMAIL="$(sa_email "$APIGW_SA")"

# Cloud Run instance cap (DoS/cost guardrail).
MAX_INSTANCES="${MAX_INSTANCES:-4}"

# Predicted Cloud Run URLs (default service-<projnum>-<region> form).
TOOLBOX_URL="https://${TOOLBOX_SERVICE}-${PROJECT_NUMBER}.${REGION}.run.app"
GATEWAY_URL="https://${GATEWAY_SERVICE}-${PROJECT_NUMBER}.${REGION}.run.app"
AGENT_URL="https://${AGENT_SERVICE}-${PROJECT_NUMBER}.${REGION}.run.app"

gcloud config set project "$PROJECT_ID" >/dev/null 2>&1 || true

# Real URL of a deployed service (empty if not deployed yet).
service_url() { gcloud run services describe "$1" --region "$REGION" --format='value(status.url)' 2>/dev/null || true; }
