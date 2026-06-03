#!/usr/bin/env bash
# Delete everything this project created (Cloud Run services, secrets, datasets). Careful!
source "$(dirname "$0")/lib.sh"

read -rp "Delete Cloud Run services, secrets (incl. per-user token vault), and demo datasets in '${PROJECT_ID}'? [y/N] " ok
[[ "${ok:-N}" == "y" ]] || { echo "Aborted."; exit 0; }

# Optional API Gateway (scripts/07): gateway, then its immutable configs, then the api
gcloud api-gateway gateways delete "$APIGW_GW_ID" --location="$REGION" --quiet 2>/dev/null || true
for c in $(gcloud api-gateway api-configs list --api="$APIGW_API_ID" --format='value(name)' 2>/dev/null); do
  gcloud api-gateway api-configs delete "$c" --api="$APIGW_API_ID" --quiet 2>/dev/null || true
done
gcloud api-gateway apis delete "$APIGW_API_ID" --quiet 2>/dev/null || true

gcloud run services delete "$AGENT_SERVICE"   --region "$REGION" --quiet 2>/dev/null || true
gcloud run services delete "$GATEWAY_SERVICE" --region "$REGION" --quiet 2>/dev/null || true
gcloud run services delete "$TOOLBOX_SERVICE" --region "$REGION" --quiet 2>/dev/null || true

# Optional second stamp (scripts/08): supply-chain services + its image repo
gcloud run services delete "$SC_AS_SERVICE"  --region "$REGION" --quiet 2>/dev/null || true
gcloud run services delete "$SC_MCP_SERVICE" --region "$REGION" --quiet 2>/dev/null || true
gcloud artifacts repositories delete supplychain --location="$REGION" --quiet 2>/dev/null || true

# Static secrets
for s in "$SECRET_TOOLS" "$SECRET_CHAINLIT" "$SECRET_LINK" "$SECRET_GOOGLE_OAUTH" "$SECRET_AUTH0" \
         "$SECRET_SC_SIGNING" "$SECRET_SC_CLIENT"; do
  gcloud secrets delete "$s" --quiet 2>/dev/null || true
done

# Dynamic per-user token-vault secrets (tok-*) created by the gateway
for s in $(gcloud secrets list --filter="name~tok-" --format='value(name)' 2>/dev/null); do
  gcloud secrets delete "$s" --quiet 2>/dev/null || true
done

bq rm -r -f -d "${PROJECT_ID}:${DS_A}" 2>/dev/null || true
bq rm -r -f -d "${PROJECT_ID}:${DS_B}" 2>/dev/null || true

# Custom vault role (soft-deleted; can be undeleted within 7 days)
gcloud iam roles delete "$VAULT_ROLE_ID" --project="$PROJECT_ID" --quiet 2>/dev/null || true

# Dedicated runtime/front SAs
for sa in "$AGENT_SA_EMAIL" "$GATEWAY_SA_EMAIL" "$TOOLBOX_SA_EMAIL" "$APIGW_SA_EMAIL" "$SC_SA_EMAIL"; do
  gcloud iam service-accounts delete "$sa" --quiet 2>/dev/null || true
done

echo "Torn down. (OAuth clients/Auth0 app/consent screen and project IAM bindings left intact — remove manually if desired.)"
