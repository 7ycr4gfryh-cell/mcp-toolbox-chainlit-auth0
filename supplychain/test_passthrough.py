"""End-to-end proof that the FastMCP stamp forwards the caller's token (Toolbox-style
passthrough) so the downstream API's per-user access control holds.

Starts the three services (OAuth AS, API, FastMCP) as subprocesses, mints real tokens via
the PKCE auth-code flow, then drives the MCP server with a FastMCP client carrying each
user's bearer. Asserts: alice sees only alice's orders, bob only bob's, cross-access is
denied, and a missing token surfaces the downstream 401 through the tool call.
"""

import base64
import hashlib
import secrets
import subprocess
import sys
import time

import httpx
import pytest
from fastmcp import Client
from fastmcp.client.transports import StreamableHttpTransport

import seed

MCP_MCP_URL = f"http://127.0.0.1:{seed.MCP_PORT}/mcp"


def _b64url(b: bytes) -> str:
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def _wait(url: str, timeout: float = 25.0):
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            if httpx.get(url, timeout=2).status_code < 500:
                return
        except Exception:
            time.sleep(0.3)
    raise RuntimeError(f"service at {url} did not come up")


@pytest.fixture(scope="session")
def stack():
    procs = [subprocess.Popen([sys.executable, f"{m}.py"]) for m in ("oauth_as", "api", "mcp_server")]
    try:
        _wait(seed.JWKS_URL)
        _wait(f"{seed.API_URL}/health")
        _wait(MCP_MCP_URL)  # 4xx/406 from a bare GET is fine; means it's listening
        yield
    finally:
        for p in procs:
            p.terminate()
        for p in procs:
            try:
                p.wait(timeout=5)
            except Exception:
                p.kill()


def _access_token(user: str) -> str:
    verifier = secrets.token_urlsafe(32)
    challenge = _b64url(hashlib.sha256(verifier.encode()).digest())
    r = httpx.post(
        f"{seed.AS_URL}/login",
        data={
            "username": user, "password": "demo",
            "client_id": seed.GATEWAY_CLIENT_ID, "redirect_uri": seed.GATEWAY_REDIRECT_URI,
            "scope": "orders.read", "state": "s", "code_challenge": challenge,
        },
        follow_redirects=False,
    )
    assert r.status_code == 302, r.text
    code = r.headers["location"].split("code=")[1].split("&")[0]
    basic = base64.b64encode(f"{seed.GATEWAY_CLIENT_ID}:{seed.GATEWAY_CLIENT_SECRET}".encode()).decode()
    tok = httpx.post(
        f"{seed.AS_URL}/token",
        data={"grant_type": "authorization_code", "code": code,
              "redirect_uri": seed.GATEWAY_REDIRECT_URI, "code_verifier": verifier},
        headers={"Authorization": f"Basic {basic}"},
    ).json()
    return tok["access_token"]


def _client(token: str | None) -> Client:
    headers = {"Authorization": f"Bearer {token}"} if token else {}
    return Client(StreamableHttpTransport(url=MCP_MCP_URL, headers=headers))


async def test_tools_exposed(stack):
    async with _client(_access_token("alice")) as c:
        names = {t.name for t in await c.list_tools()}
    assert {"list_orders", "get_order"} <= names


async def test_each_user_sees_only_their_orders(stack):
    async with _client(_access_token("alice")) as c:
        alice = (await c.call_tool("list_orders", {})).data
    async with _client(_access_token("bob")) as c:
        bob = (await c.call_tool("list_orders", {})).data
    assert {o["id"] for o in alice["orders"]} == {"SO-1001", "SO-1002"}
    assert {o["id"] for o in bob["orders"]} == {"SO-2001", "SO-2002", "SO-2003"}


async def test_cross_user_access_denied(stack):
    # alice fetching one of bob's orders -> downstream 403 surfaces as a tool error
    async with _client(_access_token("alice")) as c:
        with pytest.raises(Exception) as ei:
            await c.call_tool("get_order", {"order_id": "SO-2001"})
    assert "403" in str(ei.value)


async def test_missing_token_is_rejected(stack):
    async with _client(None) as c:
        with pytest.raises(Exception) as ei:
            await c.call_tool("list_orders", {})
    assert "401" in str(ei.value)
