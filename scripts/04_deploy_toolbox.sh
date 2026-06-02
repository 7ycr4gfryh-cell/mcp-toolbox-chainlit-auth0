#!/usr/bin/env bash
# Deploy the MCP Toolbox to Cloud Run (IAM-only; useClientOAuth via tools.yaml). Idempotent.
# Not public: the agent invokes it with its SA ID token in X-Serverless-Authorization, leaving the
# Authorization header free for the user's forwarded BigQuery token (no header clash).
source "$(dirname "$0")/lib.sh"

gcloud run deploy "$TOOLBOX_SERVICE" --quiet \
  --image us-central1-docker.pkg.dev/database-toolbox/toolbox/toolbox:latest \
  --region "$REGION" --no-allow-unauthenticated \
  --service-account "$TOOLBOX_SA_EMAIL" --max-instances "$MAX_INSTANCES" \
  --update-secrets="/app/tools.yaml=${SECRET_TOOLS}:latest" \
  --port=8080 \
  --args=--config,/app/tools.yaml,--address,0.0.0.0,--port,8080

# Only the agent SA may invoke the Toolbox.
gcloud run services add-iam-policy-binding "$TOOLBOX_SERVICE" --region "$REGION" --quiet \
  --member="serviceAccount:${AGENT_SA_EMAIL}" --role="roles/run.invoker" >/dev/null

echo "Toolbox deployed (IAM-only): $(service_url "$TOOLBOX_SERVICE")"
