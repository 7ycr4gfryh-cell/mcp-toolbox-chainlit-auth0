#!/usr/bin/env bash
# Start the self-contained supply-chain stack: OAuth AS (:9000), API (:9001), FastMCP (:9100).
# Ctrl-C stops all three. Activate the venv first (see README) or it uses whatever python3 is on PATH.
set -euo pipefail
cd "$(dirname "$0")"

PY="${PYTHON:-python3}"
pids=()
cleanup() { echo; echo "stopping..."; kill "${pids[@]}" 2>/dev/null || true; }
trap cleanup EXIT INT TERM

echo "starting oauth AS  -> http://localhost:${SC_AS_PORT:-9000}"
"$PY" oauth_as.py &  pids+=($!)
echo "starting API       -> http://localhost:${SC_API_PORT:-9001}"
"$PY" api.py &       pids+=($!)
# Give the API a moment so mcp_server can fetch its /openapi.json at import time.
sleep 2
echo "starting FastMCP   -> http://localhost:${SC_MCP_PORT:-9100}/mcp"
"$PY" mcp_server.py & pids+=($!)

echo
echo "supply-chain stack up. MCP endpoint: http://127.0.0.1:${SC_MCP_PORT:-9100}/mcp"
echo "point the agent at it via MCP_SERVERS (see ../README and supplychain/README.md). Ctrl-C to stop."
wait
