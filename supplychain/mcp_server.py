"""FastMCP stamp: turns the supply-chain API's OpenAPI spec into MCP tools, forwarding the
caller's bearer token downstream per request.

This is the FastMCP equivalent of MCP Toolbox's `useClientOAuth: true`. FastMCP has no
declarative passthrough flag, so we wire it with a custom httpx auth flow that reads the
inbound Authorization header (set by the agent's header_provider) at call time and stamps it
onto the outgoing request to the API. The API then enforces per-user access on that token.

Run:  python mcp_server.py   ->  streamable HTTP MCP at http://127.0.0.1:<MCP_PORT>/mcp
"""

import os

import httpx
from fastmcp import FastMCP
from fastmcp.server.dependencies import get_http_headers

import seed


class ForwardCallerToken(httpx.Auth):
    """Forward the inbound MCP caller's Authorization header to the downstream API."""

    def auth_flow(self, request):
        # include={"authorization"} is REQUIRED: get_http_headers() strips it by default.
        # Note we deliberately forward ONLY authorization, so an X-Serverless-Authorization
        # invoker header (used in a cloud IAM-only deploy) never leaks to the backend.
        auth = get_http_headers(include={"authorization"}).get("authorization")
        if auth:
            request.headers["Authorization"] = auth
        yield request


def build() -> FastMCP:
    client = httpx.AsyncClient(base_url=seed.API_URL, auth=ForwardCallerToken(), timeout=30.0)
    spec = httpx.get(f"{seed.API_URL}/openapi.json", timeout=10).json()
    return FastMCP.from_openapi(openapi_spec=spec, client=client, name="supplychain")


mcp = build()


if __name__ == "__main__":
    # Cloud Run sets $PORT and requires 0.0.0.0; locally fall back to the seed port on localhost.
    port = int(os.environ.get("PORT", seed.MCP_PORT))
    host = "0.0.0.0" if os.environ.get("PORT") else "127.0.0.1"
    mcp.run(transport="http", host=host, port=port, path="/mcp")
