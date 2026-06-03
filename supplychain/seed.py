"""Shared demo seed data + constants for the supply-chain stamp.

Everything here is demo-grade and in-memory: seeded end users, the one OAuth client
(the token-gateway), demo orders, and the issuer/audience/port wiring. No secrets of
consequence; this whole stack is a local reference harness.
"""

import os

# --- service wiring (override via env if ports clash) ---
AS_PORT = int(os.environ.get("SC_AS_PORT", "9000"))
API_PORT = int(os.environ.get("SC_API_PORT", "9001"))
MCP_PORT = int(os.environ.get("SC_MCP_PORT", "9100"))

AS_URL = os.environ.get("SC_AS_URL", f"http://localhost:{AS_PORT}")
API_URL = os.environ.get("SC_API_URL", f"http://localhost:{API_PORT}")

ISSUER = AS_URL
AUDIENCE = "supplychain-api"  # baked into issued tokens; the API validates it
JWKS_URL = f"{AS_URL}/.well-known/jwks.json"

# --- the single confidential OAuth client: the token-gateway ---
# These match what you put in gateway/.env (SUPPLYCHAIN_CLIENT_ID / _SECRET).
GATEWAY_CLIENT_ID = os.environ.get("SUPPLYCHAIN_CLIENT_ID", "gateway-supplychain")
GATEWAY_CLIENT_SECRET = os.environ.get("SUPPLYCHAIN_CLIENT_SECRET", "gateway-supplychain-secret")
# The gateway's OAuth callback (its /connect/callback). Default = local gateway on :8001.
GATEWAY_REDIRECT_URI = os.environ.get(
    "SUPPLYCHAIN_REDIRECT_URI", "http://localhost:8001/connect/callback"
)

# --- seeded end users (the "data" identities, distinct from the Auth0 login) ---
# password is trivial on purpose; this is a demo login at the data provider.
USERS = {
    "alice": {"password": "demo", "name": "Alice (Acme Foods)"},
    "bob": {"password": "demo", "name": "Bob (Borealis Mfg)"},
}

# --- demo orders; `owner` is the AS `sub`, which the API authorizes on ---
ORDERS = [
    {"id": "SO-1001", "owner": "alice", "item": "Olive oil, 12x1L", "qty": 40, "status": "shipped"},
    {"id": "SO-1002", "owner": "alice", "item": "Sea salt, 25kg", "qty": 8, "status": "processing"},
    {"id": "SO-2001", "owner": "bob", "item": "Steel brackets, M8", "qty": 5000, "status": "shipped"},
    {"id": "SO-2002", "owner": "bob", "item": "Hex bolts, M6x20", "qty": 20000, "status": "backorder"},
    {"id": "SO-2003", "owner": "bob", "item": "Lubricant drums, 200L", "qty": 12, "status": "processing"},
]

SCOPES = ["openid", "orders.read", "offline_access"]
ACCESS_TOKEN_TTL = 3600  # seconds
