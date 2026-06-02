#!/usr/bin/env bash
# Local dev: download the Toolbox binary, render tools.yaml, and run the Toolbox locally.
# Then run the SAME app locally in another terminal:
#   cd adk && cp .env.example .env   # fill OAUTH_* + leave TOOLBOX_URL=http://127.0.0.1:9090/mcp
#   chainlit run app.py              # http://localhost:8000
# (Local LLM needs ADC: gcloud auth application-default login)
source "$(dirname "$0")/lib.sh"

TOOLBOX_VERSION="${TOOLBOX_VERSION:-v1.3.0}"
OS="$(uname -s | tr '[:upper:]' '[:lower:]')"
case "$(uname -m)" in arm64|aarch64) A=arm64;; *) A=amd64;; esac
BIN="$ROOT/toolbox"

if [[ ! -x "$BIN" ]]; then
  echo "Downloading toolbox ${TOOLBOX_VERSION} (${OS}/${A})..."
  curl -fsSL -o "$BIN" "https://storage.googleapis.com/mcp-toolbox-for-databases/${TOOLBOX_VERSION}/${OS}/${A}/toolbox"
  chmod +x "$BIN"
fi

sed "s/\${PROJECT_ID}/${PROJECT_ID}/g" "$ROOT/tools.yaml.tmpl" > "$ROOT/tools.yaml"

echo "Starting Toolbox at http://127.0.0.1:9090  (Ctrl-C to stop)"
echo "In another terminal:  cd adk && cp .env.example .env  (fill OAUTH_*), then: chainlit run app.py"
exec "$BIN" --config "$ROOT/tools.yaml" --address 127.0.0.1 --port 9090
