"""Loads the resource registry (resources.yaml) and resolves client secrets.

A "resource" is a downstream OAuth-protected backend (e.g. BigQuery). Adding one is a
config change here -- no code change.
"""

import functools
import os

import yaml

_REGISTRY_PATH = os.environ.get("RESOURCES_FILE", os.path.join(os.path.dirname(__file__), "resources.yaml"))


@functools.lru_cache(maxsize=1)
def _sm():
    from google.cloud import secretmanager
    return secretmanager.SecretManagerServiceClient()


def _expand(obj):
    if isinstance(obj, str):
        return os.path.expandvars(obj)
    if isinstance(obj, list):
        return [_expand(x) for x in obj]
    if isinstance(obj, dict):
        return {k: _expand(v) for k, v in obj.items()}
    return obj


@functools.lru_cache(maxsize=1)
def _load():
    with open(_REGISTRY_PATH) as f:
        cfg = yaml.safe_load(f) or {}
    return _expand(cfg.get("resources", {}))


def get_resource(rid: str) -> dict:
    res = _load().get(rid)
    if not res:
        raise KeyError(f"unknown resource '{rid}'")
    return res


def resource_ids() -> list:
    return list(_load().keys())


def client_secret(res: dict) -> str:
    ref = res["client_secret_ref"]
    if ref.startswith("env:"):
        return os.environ[ref[4:]]
    if ref.startswith("sm:"):
        project = os.environ["GOOGLE_CLOUD_PROJECT"]
        name = f"projects/{project}/secrets/{ref[3:]}/versions/latest"
        return _sm().access_secret_version(name=name).payload.data.decode()
    return ref  # literal (local convenience)
