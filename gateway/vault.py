"""Per-(resource, user) refresh-token vault backed by Secret Manager.

Stores each user's refresh token for a given resource, and mints fresh access tokens
on demand by refreshing against that resource's token endpoint.
"""

import functools
import hashlib
import os
import urllib.parse
import urllib.request

from google.oauth2.credentials import Credentials
from google.auth.transport.requests import Request
from google.auth.exceptions import RefreshError

import registry

PROJECT = os.environ["GOOGLE_CLOUD_PROJECT"]


@functools.lru_cache(maxsize=1)
def _client():
    from google.cloud import secretmanager
    return secretmanager.SecretManagerServiceClient()


def _secret_id(resource: str, uid: str) -> str:
    return "tok-" + hashlib.sha256(f"{resource}:{uid}".encode()).hexdigest()[:40]


def _forget(sid: str) -> None:
    try:
        _client().delete_secret(name=f"projects/{PROJECT}/secrets/{sid}")
    except Exception:
        pass


def save(resource: str, uid: str, refresh_token: str) -> None:
    c = _client()
    parent = f"projects/{PROJECT}"
    sid = _secret_id(resource, uid)
    name = f"{parent}/secrets/{sid}"
    try:
        c.get_secret(name=name)
    except Exception:
        c.create_secret(parent=parent, secret_id=sid, secret={"replication": {"automatic": {}}})
    c.add_secret_version(parent=name, payload={"data": refresh_token.encode()})


def delete(resource: str, uid: str) -> None:
    """Best-effort revoke the user's refresh token at the provider, then forget the secret."""
    sid = _secret_id(resource, uid)
    name = f"projects/{PROJECT}/secrets/{sid}"
    try:
        refresh_token = _client().access_secret_version(name=f"{name}/versions/latest").payload.data.decode()
    except Exception:
        return  # nothing stored -> nothing to do
    try:
        res = registry.get_resource(resource)
        revoke_url = res.get("revoke_url", "https://oauth2.googleapis.com/revoke")
        urllib.request.urlopen(  # noqa: S310 (fixed provider URL)
            urllib.request.Request(
                revoke_url,
                data=urllib.parse.urlencode({"token": refresh_token}).encode(),
                headers={"Content-Type": "application/x-www-form-urlencoded"},
            ),
            timeout=10,
        )
    except Exception:
        pass  # revocation is best-effort; we still drop our copy below
    _forget(sid)


def access_token(resource: str, uid: str):
    """Return a fresh access token for (resource, uid), or None if not connected.

    A revoked/expired refresh token is treated as "not connected": we drop the dead
    secret and return None so the caller re-prompts to connect (instead of 500ing).
    """
    sid = _secret_id(resource, uid)
    name = f"projects/{PROJECT}/secrets/{sid}/versions/latest"
    try:
        refresh_token = _client().access_secret_version(name=name).payload.data.decode()
    except Exception:
        return None
    res = registry.get_resource(resource)
    creds = Credentials(
        token=None,
        refresh_token=refresh_token,
        token_uri=res["token_url"],
        client_id=res["client_id"],
        client_secret=registry.client_secret(res),
        scopes=res.get("scopes"),
    )
    try:
        creds.refresh(Request())
    except RefreshError:
        _forget(sid)  # self-heal: stale token, forget it
        return None
    return creds.token
