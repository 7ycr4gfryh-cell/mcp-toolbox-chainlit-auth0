"""Client for the token-gateway service.

- connect_url(resource, uid): a signed "Connect <resource>" link the user clicks once.
- get_token(resource, uid): fetch a fresh access token for that user+resource (or None).
- disconnect(resource, uid): revoke + forget that user's token.

Agent->gateway auth: a shared dev token locally, or the runtime SA's ID token in cloud.
GATEWAY_URL is the agent-reachable (run.app) URL; GATEWAY_PUBLIC_URL is the browser-facing
front (API Gateway/LB) used only for the user-clicked connect link. They're the same by default.
"""

import json
import os
import urllib.error
import urllib.parse
import urllib.request

from itsdangerous import URLSafeTimedSerializer

GATEWAY_URL = os.environ.get("GATEWAY_URL", "http://127.0.0.1:8001").rstrip("/")
GATEWAY_PUBLIC_URL = os.environ.get("GATEWAY_PUBLIC_URL", GATEWAY_URL).rstrip("/")
_SIGNER = URLSafeTimedSerializer(os.environ.get("LINK_SIGNING_SECRET", "dev"), salt="connect-state")
_DEV_TOKEN = os.environ.get("GATEWAY_DEV_TOKEN")


def connect_url(resource: str, uid: str) -> str:
    state = _SIGNER.dumps({"uid": uid, "resource": resource})
    q = urllib.parse.urlencode({"resource": resource, "state": state})
    return f"{GATEWAY_PUBLIC_URL}/connect/start?{q}"


def _auth_header() -> str:
    if _DEV_TOKEN:
        return f"Bearer {_DEV_TOKEN}"
    # Cloud: mint an ID token for the gateway audience using the runtime service account.
    from google.oauth2 import id_token
    from google.auth.transport.requests import Request
    return f"Bearer {id_token.fetch_id_token(Request(), GATEWAY_URL)}"


def get_token(resource: str, uid: str):
    q = urllib.parse.urlencode({"resource": resource, "user": uid})
    req = urllib.request.Request(f"{GATEWAY_URL}/token?{q}", headers={"Authorization": _auth_header()})
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            return json.loads(r.read()).get("access_token")
    except urllib.error.HTTPError as e:
        if e.code == 404:  # not connected / unknown resource
            return None
        raise


def disconnect(resource: str, uid: str) -> bool:
    """Revoke + forget the user's token for this resource. Returns True on success."""
    q = urllib.parse.urlencode({"resource": resource, "user": uid})
    req = urllib.request.Request(f"{GATEWAY_URL}/disconnect?{q}", headers={"Authorization": _auth_header()})
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            return bool(json.loads(r.read()).get("ok"))
    except urllib.error.HTTPError:
        return False
