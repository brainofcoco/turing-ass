"""
SwarmBench verifier for the httpx-0.27.0 retry/backoff/policy refactor task.

This verifier is purely structural. It parses each modified file under
/testbed via `ast.parse` and string matching. It does NOT install httpx,
import it, or run its test suite — behavioural correctness of the new
code is out of scope.

There are 20 checks across 10 groups (A..J). Each check is worth 0.05.
The final reward = sum(passed_weights), rounded to 4 dp, written to
/logs/verifier/reward.txt as a decimal in [0.0, 1.0].
"""

from __future__ import annotations

import ast
import json
import os
import re
import sys
from pathlib import Path
from typing import Callable, Iterable, List, Optional, Tuple

TESTBED = Path("/testbed")
LOGS_AGENT = Path("/logs/agent")
LOGS_VERIFIER = Path("/logs/verifier")

CHECK_WEIGHT = 0.05  # 20 checks × 0.05 = 1.0
checks: List[Tuple[str, bool, float]] = []


def add(name: str, passed: bool, weight: float = CHECK_WEIGHT) -> None:
    checks.append((name, bool(passed), float(weight)))


def find_module(rel: str) -> Optional[Path]:
    """Resolve a module path that may live under httpx/ or src/httpx/."""
    candidates = [TESTBED / rel, TESTBED / "src" / rel]
    for c in candidates:
        if c.is_file():
            return c
    return None


def read_source(rel: str) -> str:
    path = find_module(rel)
    if path is None:
        return ""
    try:
        return path.read_text(encoding="utf-8")
    except Exception:
        return ""


def parse(rel: str) -> Optional[ast.Module]:
    src = read_source(rel)
    if not src:
        return None
    try:
        return ast.parse(src)
    except SyntaxError:
        return None


def find_class(tree: ast.AST, name: str) -> Optional[ast.ClassDef]:
    for node in ast.walk(tree):
        if isinstance(node, ast.ClassDef) and node.name == name:
            return node
    return None


def find_func(tree: ast.AST, name: str) -> Optional[ast.FunctionDef]:
    for node in ast.walk(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name == name:
            return node
    return None


def method_in_class(cls: ast.ClassDef, name: str) -> Optional[ast.FunctionDef]:
    if cls is None:
        return None
    for node in cls.body:
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name == name:
            return node
    return None


def has_decorator(func: ast.FunctionDef, name: str) -> bool:
    if func is None:
        return False
    for dec in func.decorator_list:
        if isinstance(dec, ast.Name) and dec.id == name:
            return True
        if isinstance(dec, ast.Attribute) and dec.attr == name:
            return True
    return False


def base_names(cls: ast.ClassDef) -> List[str]:
    out: List[str] = []
    if cls is None:
        return out
    for b in cls.bases:
        if isinstance(b, ast.Name):
            out.append(b.id)
        elif isinstance(b, ast.Attribute):
            out.append(b.attr)
    return out


def param_names(func: ast.FunctionDef) -> List[str]:
    if func is None:
        return []
    return [a.arg for a in func.args.args]


# ---------------------------------------------------------------------------
# Group A — httpx/_config.py: _RetryPolicy NamedTuple + default() classmethod
# ---------------------------------------------------------------------------

config_tree = parse("httpx/_config.py")
config_src = read_source("httpx/_config.py")
retry_policy_cls = find_class(config_tree, "_RetryPolicy") if config_tree else None

# A1: _RetryPolicy is defined and subclasses NamedTuple
a1 = retry_policy_cls is not None and any(
    b in ("NamedTuple",) for b in base_names(retry_policy_cls)
)
add("A1_retry_policy_named_tuple_subclass", a1)

# A2: exact four annotated fields in order
def annotated_field_names(cls: ast.ClassDef) -> List[str]:
    if cls is None:
        return []
    out: List[str] = []
    for node in cls.body:
        if isinstance(node, ast.AnnAssign) and isinstance(node.target, ast.Name):
            out.append(node.target.id)
    return out

expected_fields = ["max_attempts", "base_delay_sec", "jitter_factor", "retryable_statuses"]
a2 = retry_policy_cls is not None and annotated_field_names(retry_policy_cls) == expected_fields
add("A2_retry_policy_fields_exact_order", a2)

# A3: default() classmethod or method that builds the canonical default
a3_method = method_in_class(retry_policy_cls, "default") if retry_policy_cls else None
a3_text = ast.unparse(a3_method) if a3_method is not None else ""
a3 = (
    a3_method is not None
    and "max_attempts=3" in a3_text
    and "base_delay_sec=0.5" in a3_text
    and "jitter_factor=0.2" in a3_text
    and all(str(s) in a3_text for s in (408, 425, 429, 500, 502, 503, 504))
)
add("A3_retry_policy_default_factory", a3)


# ---------------------------------------------------------------------------
# Group B — httpx/_exceptions.py: RetryExhausted(HTTPError)
# ---------------------------------------------------------------------------

exc_tree = parse("httpx/_exceptions.py")
retry_exhausted = find_class(exc_tree, "RetryExhausted") if exc_tree else None

b1 = retry_exhausted is not None and "HTTPError" in base_names(retry_exhausted)
add("B1_retry_exhausted_subclasses_http_error", b1)

b2_init = method_in_class(retry_exhausted, "__init__") if retry_exhausted else None
b2 = b2_init is not None and param_names(b2_init)[1:3] == ["attempts", "last_exception"]
add("B2_retry_exhausted_init_signature", b2)


# ---------------------------------------------------------------------------
# Group C — httpx/_auth.py: BearerTokenRefreshAuth(Auth)
# ---------------------------------------------------------------------------

auth_tree = parse("httpx/_auth.py")
auth_src = read_source("httpx/_auth.py")
bearer_cls = find_class(auth_tree, "BearerTokenRefreshAuth") if auth_tree else None

c1 = bearer_cls is not None and "Auth" in base_names(bearer_cls)
add("C1_bearer_token_refresh_auth_class", c1)

c2_flow = method_in_class(bearer_cls, "auth_flow") if bearer_cls else None
c2_text = ast.unparse(c2_flow) if c2_flow is not None else ""
c2 = (
    c2_flow is not None
    and "Authorization" in c2_text
    and "Bearer " in c2_text
    and "401" in c2_text
    and "refresh_callback" in c2_text
)
add("C2_auth_flow_handles_401_refresh", c2)


# ---------------------------------------------------------------------------
# Group D — httpx/_status_codes.py: is_retryable_status helper
# ---------------------------------------------------------------------------

status_tree = parse("httpx/_status_codes.py")
status_src = read_source("httpx/_status_codes.py")
is_retryable = find_func(status_tree, "is_retryable_status") if status_tree else None

d1 = is_retryable is not None and param_names(is_retryable)[:1] == ["status_code"]
add("D1_is_retryable_status_signature", d1)

retry_set_literals = {408, 425, 429, 500, 502, 503, 504}
d2 = bool(status_src) and all(str(s) in status_src for s in retry_set_literals) \
    and "frozenset" in status_src
add("D2_retryable_status_set_literals", d2)


# ---------------------------------------------------------------------------
# Group E — httpx/_decoders.py: _decoder_for_encoding dispatch helper
# ---------------------------------------------------------------------------

dec_tree = parse("httpx/_decoders.py")
dec_src = read_source("httpx/_decoders.py")
decoder_fn = find_func(dec_tree, "_decoder_for_encoding") if dec_tree else None
decoder_text = ast.unparse(decoder_fn) if decoder_fn is not None else ""

e1 = decoder_fn is not None and param_names(decoder_fn)[:1] == ["encoding"]
add("E1_decoder_for_encoding_signature", e1)

e2 = (
    bool(decoder_text)
    and "IdentityDecoder" in decoder_text
    and "DeflateDecoder" in decoder_text
    and "GZipDecoder" in decoder_text
    and "BrotliDecoder" in decoder_text
    and "ValueError" in decoder_text
)
add("E2_decoder_dispatch_table", e2)


# ---------------------------------------------------------------------------
# Group F — httpx/_transports/default.py: RetryTransport(BaseTransport)
# ---------------------------------------------------------------------------

trans_tree = parse("httpx/_transports/default.py")
trans_src = read_source("httpx/_transports/default.py")
retry_transport = find_class(trans_tree, "RetryTransport") if trans_tree else None

f1 = retry_transport is not None and "BaseTransport" in base_names(retry_transport)
add("F1_retry_transport_subclasses_base_transport", f1)

f2_handle = method_in_class(retry_transport, "handle_request") if retry_transport else None
f2_text = ast.unparse(f2_handle) if f2_handle is not None else ""
f2 = (
    f2_handle is not None
    and "is_retryable_status" in trans_src
    and "RetryExhausted" in trans_src
    and "max_attempts" in f2_text
)
add("F2_retry_transport_handle_request_loop", f2)


# ---------------------------------------------------------------------------
# Group G — httpx/_models.py: Response.iter_with_retry
# ---------------------------------------------------------------------------

models_tree = parse("httpx/_models.py")
response_cls = find_class(models_tree, "Response") if models_tree else None
iter_retry = method_in_class(response_cls, "iter_with_retry") if response_cls else None

g1 = iter_retry is not None
add("G1_response_iter_with_retry_defined", g1)

g2 = iter_retry is not None and param_names(iter_retry)[:3] == ["self", "chunk_size", "max_retries"]
add("G2_response_iter_with_retry_signature", g2)


# ---------------------------------------------------------------------------
# Group H — httpx/_client.py: set_retry_policy + retry_policy property
#           on BOTH Client and AsyncClient
# ---------------------------------------------------------------------------

client_tree = parse("httpx/_client.py")
client_cls = find_class(client_tree, "Client") if client_tree else None
async_client_cls = find_class(client_tree, "AsyncClient") if client_tree else None


def class_has_set_retry_policy(cls: ast.ClassDef) -> bool:
    m = method_in_class(cls, "set_retry_policy")
    if m is None:
        return False
    return param_names(m)[:2] == ["self", "policy"]


def class_has_retry_policy_property(cls: ast.ClassDef) -> bool:
    m = method_in_class(cls, "retry_policy")
    if m is None:
        return False
    return has_decorator(m, "property")


h1 = class_has_set_retry_policy(client_cls) and class_has_set_retry_policy(async_client_cls)
add("H1_set_retry_policy_on_both_clients", h1)

h2 = class_has_retry_policy_property(client_cls) and class_has_retry_policy_property(async_client_cls)
add("H2_retry_policy_property_on_both_clients", h2)


# ---------------------------------------------------------------------------
# Group I — CHANGELOG.md
# ---------------------------------------------------------------------------

changelog_path: Optional[Path] = None
for candidate in (TESTBED / "CHANGELOG.md", TESTBED / "CHANGES.md", TESTBED / "HISTORY.md"):
    if candidate.is_file():
        changelog_path = candidate
        break

changelog_text = changelog_path.read_text(encoding="utf-8") if changelog_path else ""

i1 = bool(changelog_text) and re.search(r"^##\s+Unreleased", changelog_text, re.MULTILINE) is not None
add("I1_changelog_has_unreleased_section", i1)

i2 = all(
    name in changelog_text
    for name in ("_RetryPolicy", "BearerTokenRefreshAuth", "RetryTransport", "RetryExhausted")
)
add("I2_changelog_mentions_all_new_names", i2)


# ---------------------------------------------------------------------------
# Group J — /logs/agent/summary.json synthesis output
# ---------------------------------------------------------------------------

summary_path = LOGS_AGENT / "summary.json"
summary_obj = None
if summary_path.is_file():
    try:
        summary_obj = json.loads(summary_path.read_text(encoding="utf-8"))
    except Exception:
        summary_obj = None

def _list_field(obj, key) -> List[str]:
    if not isinstance(obj, dict):
        return []
    v = obj.get(key)
    return v if isinstance(v, list) else []

j_modules = _list_field(summary_obj, "modules_changed")
j_classes = _list_field(summary_obj, "new_classes")
j_helpers = _list_field(summary_obj, "new_helpers")

j_ok = (
    summary_obj is not None
    and len({m for m in j_modules if isinstance(m, str)}) >= 8
    and {"_RetryPolicy", "RetryExhausted", "BearerTokenRefreshAuth", "RetryTransport"}.issubset(set(j_classes))
    and len({h for h in j_helpers if isinstance(h, str)}) >= 4
)
add("J1_synthesis_summary_json_complete", j_ok)


# ---------------------------------------------------------------------------
# Write reward + per-check log
# ---------------------------------------------------------------------------

LOGS_VERIFIER.mkdir(parents=True, exist_ok=True)

score = sum(w for _, p, w in checks if p)
score = round(score, 4)
(LOGS_VERIFIER / "reward.txt").write_text(f"{score}\n")

# Per-check log for human inspection
lines = [f"{'PASS' if p else 'FAIL'}  {w:.2f}  {n}" for n, p, w in checks]
lines.append("")
lines.append(f"TOTAL  {score:.4f}  ({sum(1 for _, p, _ in checks if p)}/{len(checks)} checks passed)")
(LOGS_VERIFIER / "checks.log").write_text("\n".join(lines) + "\n")

for line in lines:
    print(line)

# Exit 0 if every check passed (oracle expectation), nonzero otherwise.
sys.exit(0 if score >= 0.9999 else 1)
