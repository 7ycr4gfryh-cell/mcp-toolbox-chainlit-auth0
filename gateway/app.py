"""Generic OAuth + token-vault gateway.

One set of endpoints serves every downstream resource; the resource is selected by a
parameter and carried through the OAuth round-trip in the signed `state`, so every
provider registers the SAME callback URL (/connect/callback).

  GET /connect/start?resource=<id>&state=<signed>   -> redirect to the resource's consent
  GET /connect/callback?code&state                  -> exchange code, store refresh token in vault
  GET /token?resource=<id>&user=<uid>               -> (agent-only) fresh access token from the vault
  GET /disconnect?resource=<id>&user=<uid>          -> (agent-only) revoke + forget the user's token
  GET /health                                       -> liveness + configured resource ids
"""

import logging
import os
import secrets

# Google often returns extra/openid scopes; relax oauthlib's strict scope-equality check.
os.environ.setdefault("OAUTHLIB_RELAX_TOKEN_SCOPE", "1")

from fastapi import FastAPI, Request
from fastapi.responses import HTMLResponse, JSONResponse, RedirectResponse
from google_auth_oauthlib.flow import Flow
from itsdangerous import BadSignature

import auth
import registry
import vault

log = logging.getLogger("gateway")
app = FastAPI(title="token-gateway")

# Per-flow browser cookie binding the OAuth callback to the browser that started it (CSRF) and
# carrying the PKCE code_verifier across the separate start/callback requests.
FLOW_COOKIE = "gw_connect_flow"
COOKIE_PATH = "/connect"


def _callback_url(request: Request) -> str:
    # The browser-visible base: the public front (API Gateway/LB) when set, else this service's URL.
    base = (
        os.environ.get("PUBLIC_BASE_URL")
        or os.environ.get("GATEWAY_URL")
        or str(request.base_url).rstrip("/")
    )
    return f"{base.rstrip('/')}/connect/callback"


def _flow(resource: str, redirect_uri: str, *, pkce: bool = False, code_verifier: str | None = None) -> Flow:
    res = registry.get_resource(resource)
    flow = Flow.from_client_config(
        {
            "web": {
                "client_id": res["client_id"],
                "client_secret": registry.client_secret(res),
                "auth_uri": res["auth_url"],
                "token_uri": res["token_url"],
            }
        },
        scopes=res.get("scopes"),
        redirect_uri=redirect_uri,
        # PKCE is generated at /connect/start and the verifier is carried to /connect/callback in the
        # signed flow cookie (start/callback are separate requests/instances).
        autogenerate_code_verifier=pkce,
    )
    if code_verifier is not None:
        flow.code_verifier = code_verifier
    return flow


@app.get("/health")  # NB: /healthz is reserved by Google's frontend on Cloud Run, so use /health
def health():
    return {"ok": True, "resources": registry.resource_ids()}


@app.get("/connect/start")
def connect_start(request: Request, resource: str, state: str):
    try:
        data = auth.verify_state(state)  # agent-signed {uid, resource}
    except BadSignature:
        return HTMLResponse("Invalid or expired link.", status_code=400)
    if data.get("resource") != resource:
        return HTMLResponse("Resource mismatch.", status_code=400)
    try:
        res = registry.get_resource(resource)
    except KeyError:
        log.warning("connect_start: unknown resource %r", resource)
        return HTMLResponse("Unknown resource.", status_code=404)

    csrf = secrets.token_urlsafe(24)
    flow = _flow(resource, _callback_url(request), pkce=True)
    # Re-sign the state for the provider leg, now bound to this browser via csrf (echoed in cookie).
    gstate = auth.sign_state(data["uid"], resource, csrf=csrf)
    auth_url, _ = flow.authorization_url(state=gstate, **(res.get("authorize_extra") or {}))

    resp = RedirectResponse(auth_url)
    resp.set_cookie(
        FLOW_COOKIE,
        auth.sign_flow({"csrf": csrf, "cv": flow.code_verifier}),
        max_age=auth.COOKIE_MAX_AGE,
        httponly=True,
        secure=_callback_url(request).startswith("https"),  # off for local http
        samesite="lax",  # sent on the top-level redirect back from the provider
        path=COOKIE_PATH,
    )
    return resp


@app.get("/connect/callback")
def connect_callback(request: Request, state: str = "", code: str = "", error: str = ""):
    if error:
        log.warning("connect_callback: provider returned error %r", error)
        return HTMLResponse("Authorization failed. Close this tab and try connecting again.", status_code=400)
    try:
        data = auth.verify_state(state)
    except BadSignature:
        return HTMLResponse("Invalid state.", status_code=400)
    # Bind to the browser that started the flow: cookie csrf must match the state csrf.
    try:
        flow_ctx = auth.verify_flow(request.cookies.get(FLOW_COOKIE, ""))
    except BadSignature:
        flow_ctx = None
    if not flow_ctx or not data.get("csrf") or flow_ctx.get("csrf") != data["csrf"]:
        log.warning("connect_callback: CSRF/session binding failed")
        return HTMLResponse(
            "Couldn't verify this connection for your session. Start over from the app.",
            status_code=400,
        )

    uid, resource = data["uid"], data["resource"]
    flow = _flow(resource, _callback_url(request), code_verifier=flow_ctx.get("cv"))
    try:
        flow.fetch_token(code=code)
    except Exception:
        log.warning("connect_callback: token exchange failed")
        return HTMLResponse("Authorization failed. Close this tab and try connecting again.", status_code=400)
    creds = flow.credentials
    if not creds.refresh_token:
        return HTMLResponse(
            "No refresh token returned. Revoke prior access at myaccount.google.com/permissions and reconnect.",
            status_code=400,
        )
    vault.save(resource, uid, creds.refresh_token)
    resp = HTMLResponse(
        "<h3>Connected ✓</h3><p>You can close this tab and return to the app.</p>"
        "<script>setTimeout(function(){window.close()},800)</script>"
    )
    resp.delete_cookie(FLOW_COOKIE, path=COOKIE_PATH)  # single-use
    return resp


@app.get("/token")
def token(request: Request, resource: str, user: str):
    if not auth.require_agent(request.headers.get("authorization")):
        return JSONResponse({"error": "unauthorized"}, status_code=401)
    try:
        registry.get_resource(resource)
    except KeyError:
        return JSONResponse({"error": "unknown_resource"}, status_code=404)
    tok = vault.access_token(resource, user)
    if not tok:
        return JSONResponse({"error": "not_connected"}, status_code=404)
    return JSONResponse({"access_token": tok})


@app.get("/disconnect")
def disconnect(request: Request, resource: str, user: str):
    if not auth.require_agent(request.headers.get("authorization")):
        return JSONResponse({"error": "unauthorized"}, status_code=401)
    try:
        registry.get_resource(resource)
    except KeyError:
        return JSONResponse({"error": "unknown_resource"}, status_code=404)
    vault.delete(resource, user)  # best-effort revoke + forget; idempotent
    return JSONResponse({"ok": True})
