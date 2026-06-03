#!/usr/bin/env bash
# Container entrypoint. One image, three roles selected by $SC_ROLE:
#   as   -> the OAuth authorization server (public Cloud Run service)
#   mcp  -> the FastMCP server, with the supply-chain API co-located on localhost (IAM-only service)
#   api  -> the API alone (used locally / for tests; not deployed on its own in cloud)
set -euo pipefail

case "${SC_ROLE:-mcp}" in
  as)
    exec python oauth_as.py
    ;;
  api)
    exec python api.py
    ;;
  mcp)
    # Start the co-located API on localhost, wait for it, then run FastMCP on $PORT.
    SC_API_BIND="${SC_API_BIND:-9001}"
    export SC_API_BIND
    export SC_API_URL="http://127.0.0.1:${SC_API_BIND}"
    python api.py &
    for _ in $(seq 1 50); do
      if python -c "import urllib.request,os,sys; urllib.request.urlopen(os.environ['SC_API_URL']+'/health',timeout=2)" 2>/dev/null; then
        break
      fi
      sleep 0.2
    done
    exec python mcp_server.py
    ;;
  *)
    echo "unknown SC_ROLE='${SC_ROLE:-}'" >&2; exit 1
    ;;
esac
