#!/usr/bin/env bash
# Prints the manual OAuth steps for BOTH trust domains, with the exact URLs to register.
# (URLs use the predicted Cloud Run hostnames; they match the real ones for default services.)
source "$(dirname "$0")/lib.sh"

cat <<EOF
================= Manual OAuth setup — TWO trust domains =================
Project: ${PROJECT_ID}  (number ${PROJECT_NUMBER})

--- 1) IDENTITY: Auth0 (logs the user in to the agent; no data access) ---
  In the Auth0 dashboard -> Applications -> create a "Regular Web Application":
   - Allowed Callback URLs (add both):
       ${AGENT_URL}/auth/oauth/auth0/callback
       http://localhost:8000/auth/oauth/auth0/callback
   - From its Settings, put into setup.env:
       AUTH0_DOMAIN=<your-tenant>.<region>.auth0.com   (e.g. dev-xxxx.us.auth0.com)
       AUTH0_CLIENT_ID=<client id>
   - Keep the Client SECRET handy; scripts/03_secrets_iam.sh will prompt for it.

--- 2) DATA: Google Web OAuth client (token-gateway -> BigQuery) ---
  a) OAuth consent screen (APIs & Services -> OAuth consent screen)
     - User type: External    Publishing status: Testing
     - Add scope:   https://www.googleapis.com/auth/bigquery
     - Add test users:  ${USER_A_EMAIL}, ${USER_B_EMAIL}, and your own account
  b) Credentials -> Create credentials -> OAuth client ID
     - Application type: Web application
     - Authorized redirect URIs (add both):
         ${GATEWAY_URL}/connect/callback
         http://localhost:8001/connect/callback
     - Put the Client ID into setup.env:   GOOGLE_OAUTH_CLIENT_ID=...
     - Keep the Client SECRET handy; scripts/03_secrets_iam.sh will prompt for it.
=========================================================================
EOF
