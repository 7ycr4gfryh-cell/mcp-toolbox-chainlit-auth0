"""Dummy supply-chain API with fine-grained, per-user access control.

Protected by the embedded OAuth AS: every request must carry a Bearer JWT, validated offline
against the AS's JWKS. Authorization is by ownership -- a user sees only the orders whose
`owner` equals their token `sub`. This is the downstream resource the FastMCP server fronts.
"""

import functools
import os

import httpx
from authlib.jose import JsonWebKey, jwt
from authlib.jose.errors import JoseError
from fastapi import Depends, FastAPI, HTTPException
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer

import seed

app = FastAPI(title="supplychain-api", version="1.0.0")
_bearer = HTTPBearer(auto_error=True)


@functools.lru_cache(maxsize=1)
def _key_set():
    jwks = httpx.get(seed.JWKS_URL, timeout=10).json()
    return JsonWebKey.import_key_set(jwks)


def _decode(token: str):
    claims_options = {
        "iss": {"essential": True, "value": seed.ISSUER},
        "aud": {"essential": True, "value": seed.AUDIENCE},
    }
    try:
        claims = jwt.decode(token, _key_set(), claims_options=claims_options)
        claims.validate()
        return claims
    except (JoseError, ValueError):
        # The AS regenerates its key each boot; refresh the cached JWKS once and retry.
        _key_set.cache_clear()
        claims = jwt.decode(token, _key_set(), claims_options=claims_options)
        claims.validate()
        return claims


def current_user(cred: HTTPAuthorizationCredentials = Depends(_bearer)) -> str:
    try:
        return _decode(cred.credentials)["sub"]
    except Exception:
        raise HTTPException(status_code=401, detail="invalid or expired token")


@app.get(
    "/orders",
    operation_id="list_orders",
    summary="List the signed-in user's orders",
    description="Returns every supply-chain order owned by the caller. Never returns other users' orders.",
)
def list_orders(sub: str = Depends(current_user)):
    return {"orders": [o for o in seed.ORDERS if o["owner"] == sub]}


@app.get(
    "/orders/{order_id}",
    operation_id="get_order",
    summary="Get one of the signed-in user's orders by id",
    description="Returns a single order by id. 404 if it does not exist; 403 if it belongs to another user.",
)
def get_order(order_id: str, sub: str = Depends(current_user)):
    match = next((o for o in seed.ORDERS if o["id"] == order_id), None)
    if not match:
        raise HTTPException(status_code=404, detail="order not found")
    if match["owner"] != sub:
        raise HTTPException(status_code=403, detail="this order belongs to another user")
    return match


@app.get("/health", include_in_schema=False)
def health():
    return {"ok": True}


if __name__ == "__main__":
    import uvicorn
    # Co-located behind the FastMCP server in cloud; bind localhost there too (not Cloud Run's $PORT,
    # which the FastMCP process owns). SC_API_BIND lets the container pin the internal API port.
    port = int(os.environ.get("SC_API_BIND", seed.API_PORT))
    uvicorn.run(app, host="127.0.0.1", port=port)
