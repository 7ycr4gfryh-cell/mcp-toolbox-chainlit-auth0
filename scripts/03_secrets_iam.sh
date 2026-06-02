#!/usr/bin/env bash
# Render tools.yaml, create secrets, and grant the runtime service account its roles. Idempotent.
source "$(dirname "$0")/lib.sh"

# Render tools.yaml from the template (gitignored output)
sed "s/\${PROJECT_ID}/${PROJECT_ID}/g" "$ROOT/tools.yaml.tmpl" > "$ROOT/tools.yaml"

upsert_secret_file() {  # $1=name  $2=file
  if gcloud secrets describe "$1" >/dev/null 2>&1; then
    gcloud secrets versions add "$1" --data-file="$2" >/dev/null
  else
    gcloud secrets create "$1" --data-file="$2" >/dev/null
  fi
}

create_random_secret() {  # $1=name (create once; random urlsafe value)
  if ! gcloud secrets describe "$1" >/dev/null 2>&1; then
    python3 -c "import secrets;print(secrets.token_urlsafe(48))" \
      | gcloud secrets create "$1" --data-file=- >/dev/null
  fi
}

prompt_secret() {  # $1=name  $2=prompt label (create once; value never echoed/stored in history)
  if ! gcloud secrets describe "$1" >/dev/null 2>&1; then
    read -rsp "Paste the $2 (input hidden): " _v; echo
    printf '%s' "$_v" | gcloud secrets create "$1" --data-file=- >/dev/null
    unset _v
  fi
}

# tools.yaml -> secret (Toolbox)
upsert_secret_file "$SECRET_TOOLS" "$ROOT/tools.yaml"

# Random, create-once secrets
create_random_secret "$SECRET_CHAINLIT"   # Chainlit session signing (agent)
create_random_secret "$SECRET_LINK"       # connect-link signing, shared agent<->gateway

# Client secrets (prompted once each)
prompt_secret "$SECRET_GOOGLE_OAUTH" "Google Web OAuth client SECRET (data/BigQuery)"
prompt_secret "$SECRET_AUTH0"        "Auth0 application client SECRET (identity)"

# --- Dedicated, least-privilege runtime SAs (one per service) ---
ensure_sa() {  # $1=id  $2=display name
  gcloud iam service-accounts describe "$(sa_email "$1")" >/dev/null 2>&1 \
    || gcloud iam service-accounts create "$1" --display-name="$2" >/dev/null
}
grant_secret() {  # $1=secret  $2=sa-email
  gcloud secrets add-iam-policy-binding "$1" \
    --member="serviceAccount:$2" --role="roles/secretmanager.secretAccessor" >/dev/null
}

ensure_sa "$AGENT_SA"   "Analytics agent (Chainlit/ADK) runtime"
ensure_sa "$GATEWAY_SA" "Token gateway runtime"
ensure_sa "$TOOLBOX_SA" "MCP Toolbox runtime"

# Minimal custom role for the gateway VAULT: it dynamically *creates* per-user tok-* secrets (no
# predefined role grants secrets.create except admin/owner) and reads static secrets it needs.
VAULT_PERMS="secretmanager.secrets.create,secretmanager.secrets.get,secretmanager.secrets.delete,secretmanager.versions.add,secretmanager.versions.access"
if gcloud iam roles describe "$VAULT_ROLE_ID" --project="$PROJECT_ID" >/dev/null 2>&1; then
  gcloud iam roles update "$VAULT_ROLE_ID" --project="$PROJECT_ID" --permissions="$VAULT_PERMS" --stage=GA >/dev/null
else
  gcloud iam roles create "$VAULT_ROLE_ID" --project="$PROJECT_ID" \
    --title="Token Vault Manager" \
    --description="Gateway: manage per-user token-vault secrets + read static secrets" \
    --permissions="$VAULT_PERMS" --stage=GA >/dev/null
fi

# agent-sa: Vertex (LLM) + read only the secrets it mounts.
gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --member="serviceAccount:${AGENT_SA_EMAIL}" --role="roles/aiplatform.user" --condition=None >/dev/null
grant_secret "$SECRET_AUTH0"    "$AGENT_SA_EMAIL"
grant_secret "$SECRET_CHAINLIT" "$AGENT_SA_EMAIL"
grant_secret "$SECRET_LINK"     "$AGENT_SA_EMAIL"

# gateway-sa: the vault role (its versions.access also reads google-oauth + link secrets it mounts).
gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --member="serviceAccount:${GATEWAY_SA_EMAIL}" \
  --role="projects/${PROJECT_ID}/roles/${VAULT_ROLE_ID}" --condition=None >/dev/null

# toolbox-sa: NO project roles (it uses the caller's forwarded token); just read its tools.yaml mount.
grant_secret "$SECRET_TOOLS" "$TOOLBOX_SA_EMAIL"

# Build identity (the default compute SA runs Cloud Build for --source deploys) keeps builder role.
gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --member="serviceAccount:${RUNTIME_SA}" --role="roles/cloudbuild.builds.builder" --condition=None >/dev/null

echo "Secrets + dedicated SAs ready: ${AGENT_SA_EMAIL}, ${GATEWAY_SA_EMAIL}, ${TOOLBOX_SA_EMAIL}."
echo "(run.invoker bindings are granted by the deploy scripts, once the target services exist.)"
