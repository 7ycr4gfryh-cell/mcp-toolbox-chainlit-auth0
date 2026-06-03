"""Embedded OAuth2 / OIDC authorization server for the supply-chain stamp.

The new *data* trust domain (distinct from the app's Auth0 *identity* login). Implements just
enough of OAuth2 for the token-gateway's generic client: authorization-code + PKCE (S256),
refresh-token grant, and RFC 7009 revocation. Access tokens are RS256 JWTs validated by the API
offline via the JWKS endpoint.

Demo-grade: in-memory clients/users/codes, a trivial login. Not for production.

  GET  /authorize                 -> login form (carries the OAuth params)
  POST /login                     -> authenticate user, issue code, redirect to client
  POST /token                     -> authorization_code | refresh_token grants
  POST /revoke                    -> RFC 7009 (drops the refresh token)
  GET  /.well-known/jwks.json     -> public signing key
"""

import base64
import hashlib
import os
import secrets
import time

from authlib.jose import JsonWebKey, jwt
from fastapi import FastAPI, Form, Request
from fastapi.responses import HTMLResponse, JSONResponse, RedirectResponse

import seed

app = FastAPI(title="supplychain-oauth-as")

# RSA signing key. In cloud, mount a stable private key (PEM) via SC_SIGNING_KEY_PEM so the JWKS
# stays consistent across instances/restarts; locally we just generate one per boot.
_KID = "sc-1"
_pem = os.environ.get("SC_SIGNING_KEY_PEM")
if _pem:
    _KEY = JsonWebKey.import_key(_pem, {"kty": "RSA", "kid": _KID})
else:
    _KEY = JsonWebKey.generate_key("RSA", 2048, options={"kid": _KID}, is_private=True)

# In-memory state.
_codes: dict[str, dict] = {}          # auth_code -> {sub, client_id, redirect_uri, code_challenge, scope, exp}
_refresh: dict[str, dict] = {}        # refresh_token -> {sub, client_id, scope}


def _b64url(b: bytes) -> str:
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def _pkce_ok(verifier: str, challenge: str) -> bool:
    expected = _b64url(hashlib.sha256(verifier.encode()).digest())
    return secrets.compare_digest(expected, challenge)


def _mint_access_token(sub: str, scope: str) -> tuple[str, int]:
    now = int(time.time())
    payload = {
        "iss": seed.ISSUER,
        "sub": sub,
        "aud": seed.AUDIENCE,
        "iat": now,
        "exp": now + seed.ACCESS_TOKEN_TTL,
        "scope": scope,
        "jti": secrets.token_urlsafe(12),
    }
    header = {"alg": "RS256", "kid": _KID, "typ": "JWT"}
    token = jwt.encode(header, payload, _KEY).decode()
    return token, seed.ACCESS_TOKEN_TTL


def _authenticate_client(request: Request, form: dict) -> bool:
    """Confidential-client auth via HTTP Basic or form body (oauthlib uses Basic by default).

    Behind API Gateway (ESPv2) the original Authorization is moved to X-Forwarded-Authorization
    (ESPv2 puts its own backend ID token in Authorization), so check that header first.
    """
    cid = csecret = None
    basic = request.headers.get("x-forwarded-authorization", "") or request.headers.get("authorization", "")
    if basic.startswith("Basic "):
        try:
            cid, csecret = base64.b64decode(basic[6:]).decode().split(":", 1)
        except Exception:
            return False
    else:
        cid, csecret = form.get("client_id"), form.get("client_secret")
    return cid == seed.GATEWAY_CLIENT_ID and secrets.compare_digest(
        csecret or "", seed.GATEWAY_CLIENT_SECRET
    )


@app.get("/.well-known/jwks.json")
def jwks():
    pub = _KEY.as_dict(is_private=False)
    pub.update({"use": "sig", "alg": "RS256", "kid": _KID})
    return {"keys": [pub]}


@app.get("/authorize", response_class=HTMLResponse)
def authorize(
    request: Request,
    response_type: str = "",
    client_id: str = "",
    redirect_uri: str = "",
    scope: str = "",
    state: str = "",
    code_challenge: str = "",
    code_challenge_method: str = "",
):
    if response_type != "code" or client_id != seed.GATEWAY_CLIENT_ID:
        return HTMLResponse("invalid client or response_type", status_code=400)
    if redirect_uri != seed.GATEWAY_REDIRECT_URI:
        return HTMLResponse("invalid redirect_uri", status_code=400)
    if code_challenge_method != "S256" or not code_challenge:
        return HTMLResponse("PKCE (S256) required", status_code=400)

    # A minimal login form that round-trips the OAuth params as hidden fields.
    hidden = "".join(
        f'<input type="hidden" name="{k}" value="{v}">'
        for k, v in {
            "client_id": client_id, "redirect_uri": redirect_uri, "scope": scope,
            "state": state, "code_challenge": code_challenge,
        }.items()
    )
    return HTMLResponse(
        f"""<!doctype html><meta charset=utf-8>
        <title>Supply-chain sign-in</title>
        <body style="font-family:system-ui;max-width:24rem;margin:4rem auto">
        <h3>Supply-chain portal</h3>
        <p>Authorize <b>{client_id}</b> to read your orders.</p>
        <form method="post" action="/login">
          {hidden}
          <p><label>User <input name="username" autofocus></label></p>
          <p><label>Password <input name="password" type="password"></label></p>
          <button type="submit">Sign in &amp; allow</button>
        </form>
        <p style="color:#888;font-size:.85em">Demo users: <code>alice</code> / <code>bob</code>, password <code>demo</code></p>
        </body>"""
    )


@app.post("/login")
def login(
    username: str = Form(...),
    password: str = Form(...),
    client_id: str = Form(...),
    redirect_uri: str = Form(...),
    scope: str = Form(""),
    state: str = Form(""),
    code_challenge: str = Form(...),
):
    user = seed.USERS.get(username)
    if not user or not secrets.compare_digest(user["password"], password):
        return HTMLResponse("Invalid credentials. Go back and try again.", status_code=401)

    code = secrets.token_urlsafe(24)
    _codes[code] = {
        "sub": username,
        "client_id": client_id,
        "redirect_uri": redirect_uri,
        "code_challenge": code_challenge,
        "scope": scope,
        "exp": time.time() + 300,
    }
    sep = "&" if "?" in redirect_uri else "?"
    url = f"{redirect_uri}{sep}code={code}"
    if state:
        url += f"&state={state}"
    return RedirectResponse(url, status_code=302)


@app.post("/token")
async def token(request: Request):
    form = dict(await request.form())
    if not _authenticate_client(request, form):
        return JSONResponse({"error": "invalid_client"}, status_code=401)
    grant = form.get("grant_type")

    if grant == "authorization_code":
        c = _codes.pop(form.get("code", ""), None)
        if not c or c["exp"] < time.time():
            return JSONResponse({"error": "invalid_grant"}, status_code=400)
        if form.get("redirect_uri") != c["redirect_uri"]:
            return JSONResponse({"error": "invalid_grant", "detail": "redirect_uri"}, status_code=400)
        if not _pkce_ok(form.get("code_verifier", ""), c["code_challenge"]):
            return JSONResponse({"error": "invalid_grant", "detail": "pkce"}, status_code=400)
        sub, scope = c["sub"], c["scope"]
        access, ttl = _mint_access_token(sub, scope)
        rt = secrets.token_urlsafe(32)
        _refresh[rt] = {"sub": sub, "client_id": c["client_id"], "scope": scope}
        return JSONResponse({
            "access_token": access, "token_type": "Bearer", "expires_in": ttl,
            "refresh_token": rt, "scope": scope,
        })

    if grant == "refresh_token":
        r = _refresh.get(form.get("refresh_token", ""))
        if not r:
            return JSONResponse({"error": "invalid_grant"}, status_code=400)
        access, ttl = _mint_access_token(r["sub"], r["scope"])
        return JSONResponse({
            "access_token": access, "token_type": "Bearer", "expires_in": ttl,
            "scope": r["scope"],
        })

    return JSONResponse({"error": "unsupported_grant_type"}, status_code=400)


@app.post("/revoke")
async def revoke(request: Request):
    # RFC 7009: revoke the presented token. Public (no client auth) so the gateway's vault.delete,
    # which posts only {token}, can revoke. Always 200, even for an unknown token.
    form = dict(await request.form())
    _refresh.pop(form.get("token", ""), None)
    return JSONResponse({})


if __name__ == "__main__":
    import uvicorn
    # Cloud Run sets $PORT and requires binding 0.0.0.0; locally fall back to the seed port.
    port = int(os.environ.get("PORT", seed.AS_PORT))
    host = "0.0.0.0" if os.environ.get("PORT") else "127.0.0.1"
    uvicorn.run(app, host=host, port=port)
