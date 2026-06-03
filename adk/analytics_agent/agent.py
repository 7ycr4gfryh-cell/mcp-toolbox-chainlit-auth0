"""ADK analytics agent (multi-resource, gateway-backed).

Builds one McpToolset per configured downstream MCP server (MCP_SERVERS env). Each
toolset's header_provider fetches the signed-in user's access token for that server's
`resource` from the token-gateway, per request. No tokens or secrets live here.
Onboard a new MCP server by adding an entry to MCP_SERVERS -- no code change.
"""

import json
import os

from google.adk.agents import LlmAgent
from google.adk.tools.mcp_tool import McpToolset
from google.adk.tools.mcp_tool.mcp_session_manager import (
    StreamableHTTPConnectionParams,
)

from .gateway_client import get_token

PROJECT = os.environ.get("GOOGLE_CLOUD_PROJECT", "")

# [{"name": "bigquery", "url": "http://127.0.0.1:9090/mcp", "resource": "bigquery"}, ...]
MCP_SERVERS = json.loads(
    os.environ.get(
        "MCP_SERVERS",
        '[{"name":"bigquery","url":"http://127.0.0.1:9090/mcp","resource":"bigquery"}]',
    )
)

# Distinct resources the user may need to connect (used by app.py for "Connect" prompts).
RESOURCES = list(dict.fromkeys(s["resource"] for s in MCP_SERVERS))

# When the MCP server is an IAM-only Cloud Run service, send the agent SA's ID token in
# X-Serverless-Authorization (consumed by Cloud Run for the invoker check, not forwarded), leaving
# Authorization free for the user's forwarded data token. Off by default (local server has no IAM).
TOOLBOX_INVOKER_AUTH = os.environ.get("TOOLBOX_INVOKER_AUTH") == "1"


def _invoker_header(url: str) -> str:
    from urllib.parse import urlsplit
    from google.oauth2 import id_token
    from google.auth.transport.requests import Request
    p = urlsplit(url)
    audience = f"{p.scheme}://{p.netloc}"  # Cloud Run invoker audience = the service origin
    return f"Bearer {id_token.fetch_id_token(Request(), audience)}"


def _header_provider_for(server: dict):
    resource, url = server["resource"], server["url"]

    def _hp(readonly_context):
        tok = get_token(resource, readonly_context.user_id)
        if not tok:
            return {}
        headers = {"Authorization": f"Bearer {tok}"}
        if TOOLBOX_INVOKER_AUTH:
            headers["X-Serverless-Authorization"] = _invoker_header(url)
        return headers

    return _hp


_tools = [
    McpToolset(
        connection_params=StreamableHTTPConnectionParams(url=s["url"]),
        header_provider=_header_provider_for(s),
    )
    for s in MCP_SERVERS
]

root_agent = LlmAgent(
    model="gemini-2.5-flash",
    name="analytics_agent",
    instruction=(
        "You are a data assistant for the currently signed-in user. Use only the tools available "
        "to you to answer questions about the user's own data (these may be BigQuery datasets/SQL, "
        "supply-chain orders, or other connected resources -- rely on each tool's description).\n"
        "Always: (1) briefly explain what you are about to do, and (2) summarize results in plain "
        "language.\n"
        "If a tool returns access-denied or forbidden, explain that the signed-in user's access "
        "does not cover that data, and (if known) what they CAN access. If a tool fails because no "
        "access token is present (e.g. 401/unauthorized), tell the user to click the 'Connect' link "
        "shown when the chat started, then retry.\n"
        f"When a BigQuery project is needed, use `{PROJECT}`."
    ),
    tools=_tools,
)
