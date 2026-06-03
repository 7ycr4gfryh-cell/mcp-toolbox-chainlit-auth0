#!/usr/bin/env bash
# Deploy the token-gateway to Cloud Run (source build). Idempotent.
#
# Default mode (GATEWAY_PUBLIC=1): public; the browser reaches /connect/* directly, and /token +
#   /disconnect are protected at the app layer by require_agent (agent SA ID token, aud=GATEWAY_URL).
# Hardened mode (GATEWAY_PUBLIC=0): IAM-only (no allUsers). The browser reaches /connect/* via an
#   API Gateway front (run scripts/07_deploy_apigateway.sh first; pass its URL as GATEWAY_PUBLIC_HOST),
#   which invokes this service as apigw-sa; the agent invokes /token directly as agent-sa.
source "$(dirname "$0")/lib.sh"
: "${GOOGLE_OAUTH_CLIENT_ID:?set GOOGLE_OAUTH_CLIENT_ID in setup.env (run scripts/print_oauth_setup.sh)}"
GATEWAY_PUBLIC="${GATEWAY_PUBLIC:-1}"

ENV="GOOGLE_CLOUD_PROJECT=${PROJECT_ID}##GOOGLE_OAUTH_CLIENT_ID=${GOOGLE_OAUTH_CLIENT_ID}##AGENT_SA_EMAIL=${AGENT_SA_EMAIL}##RESOURCES_FILE=resources.yaml"
SECRETS="GOOGLE_OAUTH_CLIENT_SECRET=${SECRET_GOOGLE_OAUTH}:latest,LINK_SIGNING_SECRET=${SECRET_LINK}:latest"

# Optional second stamp: wire the 'supplychain' resource when its AS is deployed (scripts/08 sets
# SUPPLYCHAIN_AS_URL). resources.yaml expands ${SUPPLYCHAIN_AS_URL}; client secret comes from SM.
if [[ -n "${SUPPLYCHAIN_AS_URL:-}" ]]; then
  ENV="${ENV}##SUPPLYCHAIN_AS_URL=${SUPPLYCHAIN_AS_URL}##SUPPLYCHAIN_CLIENT_ID=${SC_CLIENT_ID}"
  SECRETS="${SECRETS},SUPPLYCHAIN_CLIENT_SECRET=${SECRET_SC_CLIENT}:latest"
fi

if [[ "$GATEWAY_PUBLIC" == "1" ]]; then
  AUTH_FLAG="--allow-unauthenticated"
else
  AUTH_FLAG="--no-allow-unauthenticated"
  : "${GATEWAY_PUBLIC_HOST:?hardened mode needs GATEWAY_PUBLIC_HOST (the API Gateway https URL from scripts/07)}"
  ENV="${ENV}##PUBLIC_BASE_URL=${GATEWAY_PUBLIC_HOST}"
fi

# resources.yaml uses client_secret_ref: env:GOOGLE_OAUTH_CLIENT_SECRET — injected from Secret Manager.
gcloud run deploy "$GATEWAY_SERVICE" --quiet \
  --source "$ROOT/gateway" --region "$REGION" $AUTH_FLAG \
  --service-account "$GATEWAY_SA_EMAIL" --max-instances "$MAX_INSTANCES" \
  --set-env-vars="^##^${ENV}" \
  --set-secrets="${SECRETS}"

GATEWAY_URL_ACTUAL="$(service_url "$GATEWAY_SERVICE")"
# Pin GATEWAY_URL to its real https URL: the require_agent ID-token audience (and callback base in public mode).
gcloud run services update "$GATEWAY_SERVICE" --region "$REGION" --quiet \
  --update-env-vars="GATEWAY_URL=${GATEWAY_URL_ACTUAL}" >/dev/null

if [[ "$GATEWAY_PUBLIC" != "1" ]]; then
  # IAM-only: allow the agent (direct /token) and the API Gateway front (/connect/*) to invoke.
  gcloud run services add-iam-policy-binding "$GATEWAY_SERVICE" --region "$REGION" --quiet \
    --member="serviceAccount:${AGENT_SA_EMAIL}" --role="roles/run.invoker" >/dev/null
  gcloud run services add-iam-policy-binding "$GATEWAY_SERVICE" --region "$REGION" --quiet \
    --member="serviceAccount:${APIGW_SA_EMAIL}" --role="roles/run.invoker" >/dev/null
fi

echo "Gateway deployed (${GATEWAY_PUBLIC:+public=$GATEWAY_PUBLIC}): ${GATEWAY_URL_ACTUAL}"
if [[ "$GATEWAY_PUBLIC" == "1" ]]; then
  echo "Confirm this redirect URI is registered on the Google Web OAuth client:"
  echo "   ${GATEWAY_URL_ACTUAL}/connect/callback"
else
  echo "Confirm this redirect URI is registered on the Google Web OAuth client:"
  echo "   ${GATEWAY_PUBLIC_HOST%/}/connect/callback"
fi
