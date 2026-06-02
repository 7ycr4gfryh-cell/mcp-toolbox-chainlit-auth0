"""Signing for connect-link state + flow cookie, and auth for the agent-only endpoints."""

import os

from itsdangerous import URLSafeTimedSerializer

_signer = URLSafeTimedSerializer(os.environ["LINK_SIGNING_SECRET"], salt="connect-state")
# Separate salt so a connect-state token can never be replayed as a flow cookie or vice versa.
_cookie = URLSafeTimedSerializer(os.environ["LINK_SIGNING_SECRET"], salt="connect-flow-cookie")
STATE_MAX_AGE = 600  # seconds
COOKIE_MAX_AGE = 600  # seconds

_DEV_TOKEN = os.environ.get("GATEWAY_DEV_TOKEN")
_AGENT_SA = os.environ.get("AGENT_SA_EMAIL")
_GATEWAY_URL = os.environ.get("GATEWAY_URL")  # used as the ID-token audience in cloud


def sign_state(uid: str, resource: str, csrf: str | None = None) -> str:
    d = {"uid": uid, "resource": resource}
    if csrf is not None:
        d["csrf"] = csrf
    return _signer.dumps(d)


def verify_state(state: str) -> dict:
    return _signer.loads(state, max_age=STATE_MAX_AGE)  # raises BadSignature/SignatureExpired


def sign_flow(payload: dict) -> str:
    """Signed value for the per-flow browser cookie (carries csrf + PKCE code_verifier)."""
    return _cookie.dumps(payload)


def verify_flow(token: str) -> dict:
    return _cookie.loads(token, max_age=COOKIE_MAX_AGE)  # raises BadSignature/SignatureExpired


def require_agent(authorization_header: str | None) -> bool:
    """True if the caller is the agent: a shared dev token (local) or the agent SA's ID token (cloud)."""
    if not authorization_header or not authorization_header.startswith("Bearer "):
        return False
    token = authorization_header[7:]
    if _DEV_TOKEN and token == _DEV_TOKEN:
        return True
    if _AGENT_SA:
        try:
            from google.oauth2 import id_token as gid
            from google.auth.transport import requests as greq
            info = gid.verify_oauth2_token(token, greq.Request(), audience=_GATEWAY_URL)
            return info.get("email") == _AGENT_SA
        except Exception:
            return False
    return False
