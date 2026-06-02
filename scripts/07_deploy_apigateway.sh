#!/usr/bin/env bash
# OPTIONAL: stand up an API Gateway that publicly fronts the token-gateway's /connect/* endpoints,
# so the gateway Cloud Run service can be IAM-only (no --allow-unauthenticated / allUsers). Idempotent.
#
# Run AFTER scripts/05_deploy_gateway.sh (needs the gateway's run.app URL). Then redeploy the gateway
# in hardened mode using the printed host (see the final instructions). The browser's public path
# becomes: API Gateway -> (apigw-sa ID token) -> IAM-only gateway /connect/*.
source "$(dirname "$0")/lib.sh"

GATEWAY_URL_ACTUAL="$(service_url "$GATEWAY_SERVICE")"
[[ -n "$GATEWAY_URL_ACTUAL" ]] || { echo "Gateway not deployed yet — run scripts/05_deploy_gateway.sh first." >&2; exit 1; }

gcloud services enable apigateway.googleapis.com servicemanagement.googleapis.com servicecontrol.googleapis.com

# SA that API Gateway uses to invoke the backend (granted run.invoker on the gateway by 05 hardened).
gcloud iam service-accounts describe "$APIGW_SA_EMAIL" >/dev/null 2>&1 \
  || gcloud iam service-accounts create "$APIGW_SA" --display-name="API Gateway -> token-gateway" >/dev/null

SPEC="$(mktemp -d)/spec.yaml"
sed "s|\${GATEWAY_RUN_URL}|${GATEWAY_URL_ACTUAL}|g" "$ROOT/gateway/apigateway.yaml.tmpl" > "$SPEC"

API_ID="$APIGW_API_ID"
GW_ID="$APIGW_GW_ID"
CONFIG_ID="cfg-$(date +%Y%m%d%H%M%S)"   # api-configs are immutable; create a new one each run

gcloud api-gateway apis describe "$API_ID" >/dev/null 2>&1 \
  || gcloud api-gateway apis create "$API_ID" >/dev/null

gcloud api-gateway api-configs create "$CONFIG_ID" --api="$API_ID" \
  --openapi-spec="$SPEC" --backend-auth-service-account="$APIGW_SA_EMAIL" >/dev/null

if gcloud api-gateway gateways describe "$GW_ID" --location="$REGION" >/dev/null 2>&1; then
  gcloud api-gateway gateways update "$GW_ID" --api="$API_ID" --api-config="$CONFIG_ID" --location="$REGION" --quiet >/dev/null
else
  gcloud api-gateway gateways create "$GW_ID" --api="$API_ID" --api-config="$CONFIG_ID" --location="$REGION" --quiet >/dev/null
fi

HOST="$(gcloud api-gateway gateways describe "$GW_ID" --location="$REGION" --format='value(defaultHostname)')"
echo "API Gateway host: https://${HOST}"
echo
echo "Next steps to go IAM-only:"
echo "  1) Register this redirect URI on the Google Web OAuth client:"
echo "       https://${HOST}/connect/callback"
echo "  2) Redeploy the gateway hardened + the agent with the public host:"
echo "       GATEWAY_PUBLIC=0 GATEWAY_PUBLIC_HOST=https://${HOST} scripts/05_deploy_gateway.sh"
echo "       GATEWAY_PUBLIC_HOST=https://${HOST} scripts/06_deploy_agent.sh"
