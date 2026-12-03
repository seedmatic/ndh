"""LiteLLM callback: inject the x-opencode-session header required by OpenCode Go/Zen.

OpenCode Go rejects requests without it (400 MissingSessionID). OpenCode Zen's
free tier also checks that the id has OpenCode's own shape, so for Zen models an
inbound id that does not is replaced by a generated one. Resolution order:
inbound x-opencode-session header, litellm session id / metadata, then a stable
per-caller hash so one client keeps hitting the same route.
"""

import hashlib
import re
import time
import uuid

from litellm.integrations.custom_logger import CustomLogger

HEADER = "x-opencode-session"

# OpenCode's identifier: ses_ + 12 hex chars (descending time and counter) + 14 base62 chars.
OPENCODE_ID = re.compile(r"^ses_[0-9a-f]{12}[0-9A-Za-z]{14}$")
BASE62 = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
# OpenCode Zen deployments (the free tier is the only Zen model on the gateway).
ZEN_MODELS = ("subq-savant-1.4-free",)


def _inbound_headers(data):
    meta = data.get("metadata") or data.get("litellm_metadata") or {}
    headers = meta.get("headers") or {}
    proxy_req = data.get("proxy_server_request") or {}
    headers = {**(proxy_req.get("headers") or {}), **headers}
    return {str(k).lower(): v for k, v in headers.items()}


def _zen_model(model, meta):
    deployment = str(meta.get("deployment_model") or "")
    return any(name in model or name in deployment for name in ZEN_MODELS)


def _opencode_id(seed):
    """An id OpenCode's own validator accepts: real timestamp, small counter, base62 tail."""
    digest = hashlib.sha256(str(seed).encode()).digest()
    counter = digest[0] % 15 + 1
    raw = ((int(time.time() * 1000) & ((1 << 36) - 1)) << 12) | counter
    tail = "".join(BASE62[b % len(BASE62)] for b in digest[1:15])
    return f"ses_{(~raw) & 0xFFFFFFFFFFFF:012x}{tail}"


class OpencodeSessionHook(CustomLogger):
    async def async_pre_call_hook(self, user_api_key_dict, cache, data, call_type):
        model = str(data.get("model", ""))
        meta = data.get("metadata") or data.get("litellm_metadata") or {}
        if not model.startswith("go-") and "opencode_go" not in model:
            deployment = meta.get("deployment_model") or ""
            if "opencode_go" not in str(deployment) and not _zen_model(model, meta):
                return data

        extra = dict(data.get("extra_headers") or {})
        if any(k.lower() == HEADER for k in extra):
            return data

        session = str(
            _inbound_headers(data).get(HEADER)
            or data.get("litellm_session_id")
            or meta.get("session_id")
            or _stable_id(user_api_key_dict)
        )
        if _zen_model(model, meta) and not OPENCODE_ID.match(session):
            session = _opencode_id(session)
        extra[HEADER] = session
        data["extra_headers"] = extra
        return data


def _stable_id(user_api_key_dict):
    token = getattr(user_api_key_dict, "token", None) or getattr(
        user_api_key_dict, "user_id", None
    )
    if not token:
        return str(uuid.uuid4())
    return str(uuid.UUID(hashlib.sha256(str(token).encode()).hexdigest()[:32]))


session_hook = OpencodeSessionHook()
