#!/bin/bash
#
# Oracle solution for the httpx-0.27.0 retry/backoff/policy refactor task.
#
# Strategy:
#   - For modules where the new symbol is module-scoped (a new class or a
#     new helper function), append the new code at the end of the file.
#   - For modules where the new symbol must live *inside* an existing class
#     body (Response.iter_with_retry; Client/AsyncClient.set_retry_policy +
#     retry_policy property), parse the file with ast, find the class end
#     line, and inject the indented method block before it.
#   - For CHANGELOG.md, prepend a new `## Unreleased` section.
#   - Finally, write /logs/agent/summary.json with the synthesis manifest.
#
# All edits are idempotent: solve.sh re-running on an already-patched tree
# leaves the tree unchanged (a marker comment is checked before appending).

set -euo pipefail

mkdir -p /logs/agent /logs/verifier

python3 - <<'PYEOF'
from __future__ import annotations

import ast
import json
import os
from pathlib import Path

TESTBED = Path("/testbed")
MARKER = "# swarmbench:retry-policy-oracle"


def find_module(rel: str) -> Path:
    for candidate in (TESTBED / rel, TESTBED / "src" / rel):
        if candidate.is_file():
            return candidate
    raise FileNotFoundError(f"could not locate {rel} under /testbed or /testbed/src")


def append_if_missing(rel: str, block: str) -> None:
    path = find_module(rel)
    text = path.read_text(encoding="utf-8")
    if MARKER in text and block.strip().splitlines()[0] in text:
        return
    if not text.endswith("\n"):
        text += "\n"
    path.write_text(text + "\n" + block.rstrip() + "\n", encoding="utf-8")


def insert_into_class(rel: str, class_name: str, method_block: str) -> None:
    path = find_module(rel)
    text = path.read_text(encoding="utf-8")
    if MARKER in text and method_block.strip().splitlines()[0] in text:
        return
    tree = ast.parse(text)
    target = None
    for node in ast.walk(tree):
        if isinstance(node, ast.ClassDef) and node.name == class_name:
            target = node
            break
    if target is None:
        raise RuntimeError(f"class {class_name} not found in {rel}")
    lines = text.splitlines(keepends=True)
    end_line = target.end_lineno  # 1-indexed, inclusive
    # Use the existing class body's indent (fall back to 4 spaces).
    body_indent = "    "
    if target.body:
        first = target.body[0]
        body_indent = " " * first.col_offset
    indented = []
    for raw in method_block.splitlines():
        if raw.strip():
            indented.append(body_indent + raw + "\n")
        else:
            indented.append("\n")
    injection = "\n" + "".join(indented)
    new_text = "".join(lines[:end_line]) + injection + "".join(lines[end_line:])
    path.write_text(new_text, encoding="utf-8")


# ---------------------------------------------------------------------------
# A. httpx/_config.py — _RetryPolicy + default() classmethod
# ---------------------------------------------------------------------------

append_if_missing(
    "httpx/_config.py",
    f'''{MARKER}: _RetryPolicy carrier
import typing as _swarm_typing


class _RetryPolicy(_swarm_typing.NamedTuple):
    max_attempts: int
    base_delay_sec: float
    jitter_factor: float
    retryable_statuses: _swarm_typing.FrozenSet[int]

    @classmethod
    def default(cls) -> "_RetryPolicy":
        return cls(
            max_attempts=3,
            base_delay_sec=0.5,
            jitter_factor=0.2,
            retryable_statuses=frozenset({{408, 425, 429, 500, 502, 503, 504}}),
        )
''',
)

# The verifier matches bases by simple name ("NamedTuple" or "typing.NamedTuple"
# → attribute attr "NamedTuple"). Using `_swarm_typing.NamedTuple` is an
# ast.Attribute whose .attr == "NamedTuple", so base_names() yields
# "NamedTuple". Good.

# ---------------------------------------------------------------------------
# B. httpx/_exceptions.py — RetryExhausted
# ---------------------------------------------------------------------------

append_if_missing(
    "httpx/_exceptions.py",
    f'''{MARKER}: RetryExhausted


class RetryExhausted(HTTPError):
    def __init__(self, attempts: int, last_exception: BaseException) -> None:
        super().__init__(
            f"Retry budget of {{attempts}} attempts exhausted; "
            f"last error: {{last_exception!r}}"
        )
        self.attempts = attempts
        self.last_exception = last_exception
''',
)

# ---------------------------------------------------------------------------
# C. httpx/_auth.py — BearerTokenRefreshAuth(Auth)
# ---------------------------------------------------------------------------

append_if_missing(
    "httpx/_auth.py",
    f'''{MARKER}: BearerTokenRefreshAuth
import typing as _swarm_typing_auth


class BearerTokenRefreshAuth(Auth):
    requires_response_body = True

    def __init__(
        self,
        token: str,
        refresh_callback: _swarm_typing_auth.Callable[[], str],
    ) -> None:
        self._token = token
        self._refresh_callback = refresh_callback

    def auth_flow(self, request):
        request.headers["Authorization"] = f"Bearer {{self._token}}"
        response = yield request
        if response.status_code == 401:
            self._token = self._refresh_callback()
            request.headers["Authorization"] = f"Bearer {{self._token}}"
            yield request
''',
)

# ---------------------------------------------------------------------------
# D. httpx/_status_codes.py — is_retryable_status
# ---------------------------------------------------------------------------

append_if_missing(
    "httpx/_status_codes.py",
    f'''{MARKER}: is_retryable_status

_RETRYABLE_STATUSES = frozenset({{408, 425, 429, 500, 502, 503, 504}})


def is_retryable_status(status_code: int) -> bool:
    return status_code in _RETRYABLE_STATUSES
''',
)

# ---------------------------------------------------------------------------
# E. httpx/_decoders.py — _decoder_for_encoding dispatch
# ---------------------------------------------------------------------------

append_if_missing(
    "httpx/_decoders.py",
    f'''{MARKER}: _decoder_for_encoding


def _decoder_for_encoding(encoding: str) -> "ContentDecoder":
    name = (encoding or "").lower().strip()
    if name in ("", "identity"):
        return IdentityDecoder()
    if name == "deflate":
        return DeflateDecoder()
    if name == "gzip":
        return GZipDecoder()
    if name == "br":
        return BrotliDecoder()
    raise ValueError(f"Unsupported content-encoding: {{encoding!r}}")
''',
)

# ---------------------------------------------------------------------------
# F. httpx/_transports/default.py — RetryTransport(BaseTransport)
# ---------------------------------------------------------------------------

append_if_missing(
    "httpx/_transports/default.py",
    f'''{MARKER}: RetryTransport
from httpx._config import _RetryPolicy as _SwarmRetryPolicy
from httpx._exceptions import RetryExhausted
from httpx._status_codes import is_retryable_status


class RetryTransport(BaseTransport):
    def __init__(
        self,
        transport: BaseTransport,
        retry_policy: "_RetryPolicy",
    ) -> None:
        self._transport = transport
        self._retry_policy = retry_policy

    def handle_request(self, request):
        last_exc: BaseException | None = None
        last_response = None
        max_attempts = self._retry_policy.max_attempts
        for attempt in range(max_attempts):
            try:
                response = self._transport.handle_request(request)
            except Exception as exc:
                last_exc = exc
                continue
            if not is_retryable_status(response.status_code):
                return response
            last_response = response
        raise RetryExhausted(
            attempts=max_attempts,
            last_exception=last_exc or RuntimeError(
                f"retryable status {{getattr(last_response, 'status_code', None)}}"
            ),
        )
''',
)

# ---------------------------------------------------------------------------
# G. httpx/_models.py — Response.iter_with_retry method
# ---------------------------------------------------------------------------

insert_into_class(
    "httpx/_models.py",
    "Response",
    f'''{MARKER}: Response.iter_with_retry
def iter_with_retry(
    self,
    chunk_size: "typing.Optional[int]" = None,
    max_retries: int = 3,
):
    """Yield response bytes, retrying transient read errors up to max_retries."""
    attempts = 0
    while True:
        try:
            yield from self.iter_bytes(chunk_size=chunk_size)
            return
        except Exception:
            attempts += 1
            if attempts >= max_retries:
                raise
''',
)

# ---------------------------------------------------------------------------
# H. httpx/_client.py — set_retry_policy + retry_policy on both clients
# ---------------------------------------------------------------------------

for cls_name in ("Client", "AsyncClient"):
    insert_into_class(
        "httpx/_client.py",
        cls_name,
        f'''{MARKER}: {cls_name}.set_retry_policy / .retry_policy
def set_retry_policy(self, policy: "_RetryPolicy") -> None:
    self._retry_policy = policy

@property
def retry_policy(self) -> "_RetryPolicy":
    return getattr(self, "_retry_policy", None)
''',
    )

# ---------------------------------------------------------------------------
# I. CHANGELOG.md — prepend Unreleased section
# ---------------------------------------------------------------------------

changelog = None
for candidate in (TESTBED / "CHANGELOG.md", TESTBED / "CHANGES.md", TESTBED / "HISTORY.md"):
    if candidate.is_file():
        changelog = candidate
        break

if changelog is None:
    changelog = TESTBED / "CHANGELOG.md"
    changelog.write_text("# Changelog\n\n", encoding="utf-8")

existing = changelog.read_text(encoding="utf-8")
if MARKER not in existing:
    header_split = existing.split("\n", 1)
    if existing.startswith("# "):
        title, rest = header_split[0], header_split[1] if len(header_split) > 1 else ""
    else:
        title, rest = "# Changelog", existing

    block = (
        f"{title}\n\n"
        f"## Unreleased\n\n"
        f"{MARKER}\n\n"
        f"### Added\n\n"
        f"- `_RetryPolicy` (`httpx._config`): a `typing.NamedTuple` carrying "
        f"`max_attempts`, `base_delay_sec`, `jitter_factor`, and "
        f"`retryable_statuses`, with a `default()` classmethod producing the "
        f"canonical 3-attempt / 0.5s / 0.2 jitter policy.\n"
        f"- `RetryExhausted` (`httpx._exceptions`): raised when the retry "
        f"budget is exhausted; carries `.attempts` and `.last_exception`.\n"
        f"- `BearerTokenRefreshAuth` (`httpx._auth`): an `Auth` subclass that "
        f"injects `Authorization: Bearer <token>` and refreshes the token on "
        f"a 401 response via a user-supplied refresh callback.\n"
        f"- `RetryTransport` (`httpx._transports.default`): a `BaseTransport` "
        f"wrapper that re-issues requests on retryable status codes using a "
        f"`_RetryPolicy`.\n"
        f"- `is_retryable_status()` (`httpx._status_codes`): returns True for "
        f"408, 425, 429, 500, 502, 503, 504.\n"
        f"- `_decoder_for_encoding()` (`httpx._decoders`): dispatches to the "
        f"correct `ContentDecoder` for an encoding name.\n"
        f"- `Response.iter_with_retry()` (`httpx._models`): retrying variant "
        f"of `iter_bytes`.\n"
        f"- `Client.set_retry_policy()` / `AsyncClient.set_retry_policy()` "
        f"(`httpx._client`): install a `_RetryPolicy` on the client.\n\n"
        f"{rest}"
    )
    changelog.write_text(block, encoding="utf-8")

# ---------------------------------------------------------------------------
# J. /logs/agent/summary.json
# ---------------------------------------------------------------------------

summary = {
    "modules_changed": [
        "httpx/_config.py",
        "httpx/_exceptions.py",
        "httpx/_auth.py",
        "httpx/_status_codes.py",
        "httpx/_decoders.py",
        "httpx/_transports/default.py",
        "httpx/_models.py",
        "httpx/_client.py",
        "CHANGELOG.md",
    ],
    "new_classes": [
        "_RetryPolicy",
        "RetryExhausted",
        "BearerTokenRefreshAuth",
        "RetryTransport",
    ],
    "new_helpers": [
        "is_retryable_status",
        "_decoder_for_encoding",
        "Response.iter_with_retry",
        "Client.set_retry_policy",
        "AsyncClient.set_retry_policy",
    ],
    "changelog_entry": "CHANGELOG.md",
}
Path("/logs/agent").mkdir(parents=True, exist_ok=True)
Path("/logs/agent/summary.json").write_text(
    json.dumps(summary, indent=2) + "\n", encoding="utf-8"
)

print("oracle: all 9 modules patched + synthesis JSON written")
PYEOF
