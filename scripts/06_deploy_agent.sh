#!/usr/bin/env bash
# Deploy the Chainlit + ADK agent to Cloud Run (source build). Idempotent.
# Identity via Auth0; data tokens fetched from the token-gateway using the agent SA's ID token.
source "$(dirname "$0")/lib.sh"
: "${AUTH0_DOMAIN:?set AUTH0_DOMAIN in setup.env (run scripts/print_oauth_setup.sh)}"
: "${AUTH0_CLIENT_ID:?set AUTH0_CLIENT_ID in setup.env}"

TOOLBOX_URL_ACTUAL="$(service_url "$TOOLBOX_SERVICE")"
[[ -n "$TOOLBOX_URL_ACTUAL" ]] || { echo "Toolbox not deployed yet — run scripts/04_deploy_toolbox.sh first." >&2; exit 1; }
GATEWAY_URL_ACTUAL="$(service_url "$GATEWAY_SERVICE")"
[[ -n "$GATEWAY_URL_ACTUAL" ]] || { echo "Gateway not deployed yet — run scripts/05_deploy_gateway.sh first." >&2; exit 1; }

# One MCP server (BigQuery via Toolbox); onboard more by extending this JSON. No GATEWAY_DEV_TOKEN
# in cloud -> gateway_client mints an SA ID token for the gateway audience automatically.
# TOOLBOX_INVOKER_AUTH=1 -> agent sends X-Serverless-Authorization (its SA ID token) so the IAM-only
# Toolbox authorizes the call while Authorization stays free for the user's BigQuery token.
MCP_SERVERS="[{\"name\":\"bigquery\",\"url\":\"${TOOLBOX_URL_ACTUAL}/mcp\",\"resource\":\"bigquery\"}]"
# Optional second stamp (FastMCP supply-chain): include it when its IAM-only service is deployed
# (scripts/08 sets SC_FASTMCP_URL). TOOLBOX_INVOKER_AUTH=1 already makes the agent send its SA ID
# token in X-Serverless-Authorization to every IAM-only MCP server, so this needs no other change.
if [[ -n "${SC_FASTMCP_URL:-}" ]]; then
  MCP_SERVERS="[{\"name\":\"bigquery\",\"url\":\"${TOOLBOX_URL_ACTUAL}/mcp\",\"resource\":\"bigquery\"},{\"name\":\"supplychain\",\"url\":\"${SC_FASTMCP_URL}/mcp\",\"resource\":\"supplychain\"}]"
fi
# Browser-facing gateway front for connect links (API Gateway/LB); falls back to the run.app URL.
GATEWAY_PUBLIC_URL="${GATEWAY_PUBLIC_HOST:-$GATEWAY_URL_ACTUAL}"

gcloud run deploy "$AGENT_SERVICE" --quiet \
  --source "$ROOT/adk" --region "$REGION" --allow-unauthenticated \
  --service-account "$AGENT_SA_EMAIL" --max-instances "$MAX_INSTANCES" \
  --set-env-vars="^##^GOOGLE_GENAI_USE_VERTEXAI=TRUE##GOOGLE_CLOUD_PROJECT=${PROJECT_ID}##GOOGLE_CLOUD_LOCATION=${REGION}##OAUTH_AUTH0_CLIENT_ID=${AUTH0_CLIENT_ID}##OAUTH_AUTH0_DOMAIN=${AUTH0_DOMAIN}##GATEWAY_URL=${GATEWAY_URL_ACTUAL}##GATEWAY_PUBLIC_URL=${GATEWAY_PUBLIC_URL}##MCP_SERVERS=${MCP_SERVERS}##TOOLBOX_INVOKER_AUTH=1" \
  --set-secrets="OAUTH_AUTH0_CLIENT_SECRET=${SECRET_AUTH0}:latest,CHAINLIT_AUTH_SECRET=${SECRET_CHAINLIT}:latest,LINK_SIGNING_SECRET=${SECRET_LINK}:latest"

AGENT_URL_ACTUAL="$(service_url "$AGENT_SERVICE")"
# Point Chainlit at its real public URL (for the Auth0 redirect) + sticky sessions (in-memory ADK).
gcloud run services update "$AGENT_SERVICE" --region "$REGION" --quiet \
  --update-env-vars="CHAINLIT_URL=${AGENT_URL_ACTUAL}" --session-affinity >/dev/null

echo "Agent deployed: ${AGENT_URL_ACTUAL}"
echo "Confirm this callback URL is registered on the Auth0 application:"
echo "   ${AGENT_URL_ACTUAL}/auth/oauth/auth0/callback"
