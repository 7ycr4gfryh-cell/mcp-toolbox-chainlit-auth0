#!/usr/bin/env bash
# OPTIONAL second stamp: deploy the self-contained FastMCP "supply-chain" demo and wire it into the
# existing agent + gateway. Idempotent. Matches the hardened, org-compliant topology (NOTHING uses
# --allow-unauthenticated; public reach is only ever via API Gateway):
#
#   sc-oauth-as : embedded OAuth server. IAM-only Cloud Run, fronted by its OWN API Gateway (public
#                 edge). Single-instance, stable RSA signing key from Secret Manager.
#   sc-fastmcp  : FastMCP server with the supply-chain API CO-LOCATED on localhost. IAM-only; the
#                 agent invokes it with its SA ID token in X-Serverless-Authorization (same as the
#                 Toolbox), leaving Authorization free for the user's forwarded supplychain token.
#
# Then redeploys the gateway (hardened) so it learns the 'supplychain' resource, and updates the
# agent's MCP_SERVERS in place. The AS is ours, so the OAuth redirect URI is just config.
#
# Prereq: the BigQuery stack is deployed and hardened (scripts 01-07): the token-gateway sits behind
# API Gateway. Run from the repo root: scripts/08_deploy_supplychain.sh
source "$(dirname "$0")/lib.sh"
: "${GOOGLE_OAUTH_CLIENT_ID:?set GOOGLE_OAUTH_CLIENT_ID in setup.env}"

gcloud services enable artifactregistry.googleapis.com cloudbuild.googleapis.com \
  apigateway.googleapis.com servicemanagement.googleapis.com servicecontrol.googleapis.com >/dev/null

# The token-gateway's public front (API Gateway) = the OAuth redirect base the browser returns to.
APIGW_HOST="$(gcloud api-gateway gateways describe "$APIGW_GW_ID" --location="$REGION" --format='value(defaultHostname)' 2>/dev/null || true)"
[[ -n "$APIGW_HOST" ]] || { echo "API Gateway '$APIGW_GW_ID' not found — run scripts/07 first (hardened gateway needed)." >&2; exit 1; }
GATEWAY_PUBLIC_HOST="https://${APIGW_HOST}"
SC_REDIRECT_URI="${GATEWAY_PUBLIC_HOST}/connect/callback"

# --- secrets: a stable RSA signing key for the AS, and the gateway<->AS client secret ---
if ! gcloud secrets describe "$SECRET_SC_SIGNING" >/dev/null 2>&1; then
  KEYTMP="$(mktemp)"; openssl genrsa -out "$KEYTMP" 2048 2>/dev/null
  gcloud secrets create "$SECRET_SC_SIGNING" --data-file="$KEYTMP" >/dev/null
  rm -f "$KEYTMP"; echo "created secret $SECRET_SC_SIGNING"
fi
if ! gcloud secrets describe "$SECRET_SC_CLIENT" >/dev/null 2>&1; then
  printf '%s' "$(openssl rand -base64 24)" | gcloud secrets create "$SECRET_SC_CLIENT" --data-file=- >/dev/null
  echo "created secret $SECRET_SC_CLIENT"
fi

# --- dedicated least-privilege SA for both supply-chain services ---
gcloud iam service-accounts describe "$SC_SA_EMAIL" >/dev/null 2>&1 \
  || gcloud iam service-accounts create "$SC_SA" --display-name="supply-chain demo (AS + FastMCP)" >/dev/null
for s in "$SECRET_SC_SIGNING" "$SECRET_SC_CLIENT"; do
  gcloud secrets add-iam-policy-binding "$s" --quiet \
    --member="serviceAccount:${SC_SA_EMAIL}" --role="roles/secretmanager.secretAccessor" >/dev/null
done
# Reuse the API Gateway invoker SA (created by scripts/07).
gcloud iam service-accounts describe "$APIGW_SA_EMAIL" >/dev/null 2>&1 \
  || gcloud iam service-accounts create "$APIGW_SA" --display-name="API Gateway invoker" >/dev/null

# --- build one image (Dockerfile selects role at runtime via SC_ROLE) ---
REPO="supplychain"
gcloud artifacts repositories describe "$REPO" --location="$REGION" >/dev/null 2>&1 \
  || gcloud artifacts repositories create "$REPO" --repository-format=docker --location="$REGION" \
       --description="supply-chain FastMCP stamp" >/dev/null
IMAGE="${REGION}-docker.pkg.dev/${PROJECT_ID}/${REPO}/sc:latest"
echo "building image ${IMAGE} ..."
gcloud builds submit "$ROOT/supplychain" --tag "$IMAGE" --quiet >/dev/null

# --- 1) OAuth AS: IAM-only, single-instance, stable key. SC_AS_URL pinned after its front exists. ---
gcloud run deploy "$SC_AS_SERVICE" --quiet \
  --image "$IMAGE" --region "$REGION" --no-allow-unauthenticated \
  --service-account "$SC_SA_EMAIL" --max-instances 1 --min-instances 1 \
  --set-env-vars="^##^SC_ROLE=as##SUPPLYCHAIN_CLIENT_ID=${SC_CLIENT_ID}##SUPPLYCHAIN_REDIRECT_URI=${SC_REDIRECT_URI}" \
  --set-secrets="SC_SIGNING_KEY_PEM=${SECRET_SC_SIGNING}:latest,SUPPLYCHAIN_CLIENT_SECRET=${SECRET_SC_CLIENT}:latest"
SC_AS_RUN_URL="$(service_url "$SC_AS_SERVICE")"

# --- API Gateway that publicly fronts the IAM-only AS (invoked as apigw-sa) ---
SPEC="$(mktemp -d)/sc-as.yaml"
sed "s|\${SC_AS_RUN_URL}|${SC_AS_RUN_URL}|g" "$ROOT/supplychain/apigateway.yaml.tmpl" > "$SPEC"
CONFIG_ID="cfg-$(date +%Y%m%d%H%M%S)"
gcloud api-gateway apis describe "$SC_APIGW_API_ID" >/dev/null 2>&1 \
  || gcloud api-gateway apis create "$SC_APIGW_API_ID" >/dev/null
gcloud api-gateway api-configs create "$CONFIG_ID" --api="$SC_APIGW_API_ID" \
  --openapi-spec="$SPEC" --backend-auth-service-account="$APIGW_SA_EMAIL" >/dev/null
if gcloud api-gateway gateways describe "$SC_APIGW_GW_ID" --location="$REGION" >/dev/null 2>&1; then
  gcloud api-gateway gateways update "$SC_APIGW_GW_ID" --api="$SC_APIGW_API_ID" --api-config="$CONFIG_ID" --location="$REGION" --quiet >/dev/null
else
  gcloud api-gateway gateways create "$SC_APIGW_GW_ID" --api="$SC_APIGW_API_ID" --api-config="$CONFIG_ID" --location="$REGION" --quiet >/dev/null
fi
gcloud run services add-iam-policy-binding "$SC_AS_SERVICE" --region "$REGION" --quiet \
  --member="serviceAccount:${APIGW_SA_EMAIL}" --role="roles/run.invoker" >/dev/null

SC_AS_HOST="$(gcloud api-gateway gateways describe "$SC_APIGW_GW_ID" --location="$REGION" --format='value(defaultHostname)')"
SC_AS_URL="https://${SC_AS_HOST}"
# Pin the AS's public identity (token issuer / JWKS base) to its API Gateway host.
gcloud run services update "$SC_AS_SERVICE" --region "$REGION" --quiet \
  --update-env-vars="SC_AS_URL=${SC_AS_URL}" >/dev/null
echo "sc-oauth-as (IAM-only, fronted): ${SC_AS_URL}"

# --- 2) FastMCP + co-located API: IAM-only; only the agent SA may invoke it ---
gcloud run deploy "$SC_MCP_SERVICE" --quiet \
  --image "$IMAGE" --region "$REGION" --no-allow-unauthenticated \
  --service-account "$SC_SA_EMAIL" --max-instances "$MAX_INSTANCES" \
  --set-env-vars="^##^SC_ROLE=mcp##SC_AS_URL=${SC_AS_URL}##SC_API_BIND=9001"
gcloud run services add-iam-policy-binding "$SC_MCP_SERVICE" --region "$REGION" --quiet \
  --member="serviceAccount:${AGENT_SA_EMAIL}" --role="roles/run.invoker" >/dev/null
SC_FASTMCP_URL="$(service_url "$SC_MCP_SERVICE")"
echo "sc-fastmcp (IAM-only): ${SC_FASTMCP_URL}"

# --- 3) redeploy gateway (adds 'supplychain' resource), then update agent's MCP_SERVERS in place ---
echo "redeploying gateway (hardened) with the supplychain resource ..."
GATEWAY_PUBLIC=0 GATEWAY_PUBLIC_HOST="$GATEWAY_PUBLIC_HOST" SUPPLYCHAIN_AS_URL="$SC_AS_URL" \
  "$(dirname "$0")/05_deploy_gateway.sh"

echo "updating agent MCP_SERVERS in place (no redeploy) ..."
TOOLBOX_URL_ACTUAL="$(service_url "$TOOLBOX_SERVICE")"
MCP_SERVERS="[{\"name\":\"bigquery\",\"url\":\"${TOOLBOX_URL_ACTUAL}/mcp\",\"resource\":\"bigquery\"},{\"name\":\"supplychain\",\"url\":\"${SC_FASTMCP_URL}/mcp\",\"resource\":\"supplychain\"}]"
gcloud run services update "$AGENT_SERVICE" --region "$REGION" --quiet \
  --update-env-vars="^##^MCP_SERVERS=${MCP_SERVERS}" >/dev/null

cat <<EOF

Supply-chain stamp deployed (all services IAM-only; public reach only via API Gateway).
  OAuth AS front (public): ${SC_AS_URL}
  FastMCP (IAM-only)     : ${SC_FASTMCP_URL}
  Connect redirect URI   : ${SC_REDIRECT_URI}  (pre-registered in the AS, no manual step)

Test: open the agent, sign in via Auth0, click "Connect supplychain", log into the AS as
'alice' or 'bob' (password 'demo'), then ask "show my orders". Each user sees only their own.
EOF
