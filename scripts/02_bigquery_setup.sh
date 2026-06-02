#!/usr/bin/env bash
# Create the two demo datasets + sample tables and grant per-user access.
# USER_A -> READER on demo_finance; USER_B -> READER on demo_marketing. Idempotent.
source "$(dirname "$0")/lib.sh"

# Datasets (-f: no error if they already exist)
bq --location=US mk -f -d "${PROJECT_ID}:${DS_A}" >/dev/null
bq --location=US mk -f -d "${PROJECT_ID}:${DS_B}" >/dev/null

# Sample tables (CREATE OR REPLACE = idempotent; kilobytes, free tier)
bq query --use_legacy_sql=false \
  "CREATE OR REPLACE TABLE \`${PROJECT_ID}.${DS_A}.revenue\` AS
   SELECT * FROM UNNEST([STRUCT('Q1' AS period,100 AS amount),('Q2',120),('Q3',90)])" >/dev/null
bq query --use_legacy_sql=false \
  "CREATE OR REPLACE TABLE \`${PROJECT_ID}.${DS_B}.campaigns\` AS
   SELECT * FROM UNNEST([STRUCT('email' AS channel,4.2 AS roi),('ads',2.1),('social',3.3)])" >/dev/null

# Project-level jobUser (required to run any query)
for u in "$USER_A_EMAIL" "$USER_B_EMAIL"; do
  gcloud projects add-iam-policy-binding "$PROJECT_ID" \
    --member="user:${u}" --role="roles/bigquery.jobUser" --condition=None >/dev/null
done

# Dataset-level READER via ACL (dataset IAM API needs allowlisting; ACL works everywhere)
grant_reader() {  # $1=dataset  $2=email
  local ds="$1" email="$2" tmp; tmp="$(mktemp)"
  bq show --format=prettyjson "${PROJECT_ID}:${ds}" > "$tmp"
  python3 - "$tmp" "$email" <<'PY'
import json,sys
p,email=sys.argv[1],sys.argv[2]
d=json.load(open(p)); acc=d.get("access",[])
if not any(e.get("userByEmail")==email and e.get("role")=="READER" for e in acc):
    acc.append({"role":"READER","userByEmail":email}); d["access"]=acc
    json.dump(d,open(p,"w"))
PY
  bq update --source "$tmp" "${PROJECT_ID}:${ds}" >/dev/null
  rm -f "$tmp"
}
grant_reader "$DS_A" "$USER_A_EMAIL"
grant_reader "$DS_B" "$USER_B_EMAIL"

echo "BigQuery ready: ${DS_A} (READER: ${USER_A_EMAIL}), ${DS_B} (READER: ${USER_B_EMAIL})."
