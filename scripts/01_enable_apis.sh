#!/usr/bin/env bash
# Enable every GCP API the project needs. Idempotent.
source "$(dirname "$0")/lib.sh"

gcloud services enable \
  run.googleapis.com \
  cloudbuild.googleapis.com \
  artifactregistry.googleapis.com \
  secretmanager.googleapis.com \
  bigquery.googleapis.com \
  aiplatform.googleapis.com

echo "APIs enabled for ${PROJECT_ID}."
