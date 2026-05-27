# httpx: introduce a coordinated retry / backoff / policy layer

The working directory is `/testbed` and contains the **httpx 0.27.0** source
tree (the public `encode/httpx` repository at the `0.27.0` tag, with `.git`
stripped). All paths in this document are relative to `/testbed`.

The httpx connection layer today has retry logic scattered across user code
and ad-hoc transport wrappers. Add a small, internally-consistent retry layer
that ties together `_config`, `_exceptions`, `_auth`, `_status_codes`,
`_decoders`, `_transports/default.py`, `_models`, `_client` and the public
`CHANGELOG.md`. The changes are independent at the source level but must
cite the same `_RetryPolicy` carrier so the resulting code reads as one
coherent feature.

> **Scope note.** The verifier (`/tests/verify.py`) is purely *structural /
> AST-level*: it parses the modified source files under `/testbed/httpx/` and
> checks for class definitions, method names, exact field tuples, function
> signatures, header strings, and a final synthesis JSON. It does **not**
> install httpx, import it, or run its test suite — behavioural correctness
> of the new code is out of scope for grading. Getting the 20 structural
> checks in the 10 groups below right scores 20/20 (reward = 1.0).

---

## A. `httpx/_config.py` — `_RetryPolicy` carrier

Define a new `typing.NamedTuple` subclass at module scope:

```python
class _RetryPolicy(typing.NamedTuple):
    max_attempts: int
    base_delay_sec: float
    jitter_factor: float
    retryable_statuses: typing.FrozenSet[int]
```

It must:

- be a `typing.NamedTuple` subclass (verifier walks the AST for
  `class _RetryPolicy(typing.NamedTuple)` or `class _RetryPolicy(NamedTuple)`),
- declare those four fields **in that order, with those exact names**,
- expose a classmethod `default() -> "_RetryPolicy"` that returns
  `_RetryPolicy(max_attempts=3, base_delay_sec=0.5, jitter_factor=0.2,
  retryable_statuses=frozenset({408, 425, 429, 500, 502, 503, 504}))`.

## B. `httpx/_exceptions.py` — `RetryExhausted`

Add a new exception class:

```python
class RetryExhausted(HTTPError):
    def __init__(self, attempts: int, last_exception: BaseException) -> None:
        ...
```

It must:

- be a class defined in `httpx/_exceptions.py`,
- subclass `HTTPError` (the existing base in that module),
- accept exactly `attempts` and `last_exception` as `__init__` parameters
  and assign them to instance attributes of the same names.

## C. `httpx/_auth.py` — `BearerTokenRefreshAuth`

Add:

```python
class BearerTokenRefreshAuth(Auth):
    requires_response_body = True

    def __init__(
        self,
        token: str,
        refresh_callback: typing.Callable[[], str],
    ) -> None:
        ...

    def auth_flow(self, request):
        request.headers["Authorization"] = f"Bearer {self._token}"
        response = yield request
        if response.status_code == 401:
            self._token = self._refresh_callback()
            request.headers["Authorization"] = f"Bearer {self._token}"
            yield request
```

It must:

- be a class in `httpx/_auth.py` subclassing `Auth`,
- have an `auth_flow` method whose body includes the literal string
  `'Authorization'` and an `f"Bearer {` token-formatting expression,
- handle the 401-refresh branch (the verifier looks for `401` and a call to
  `self._refresh_callback` inside `auth_flow`).

## D. `httpx/_status_codes.py` — `is_retryable_status`

Add at module scope:

```python
def is_retryable_status(status_code: int) -> bool:
    return status_code in _RETRYABLE_STATUSES
```

with the module-level set `_RETRYABLE_STATUSES = frozenset({408, 425, 429,
500, 502, 503, 504})`. The verifier checks that the function exists with
exactly one positional parameter named `status_code` and that the seven
integer literals appear together in the module source.

## E. `httpx/_decoders.py` — `_decoder_for_encoding`

Add a dispatch helper at module scope:

```python
def _decoder_for_encoding(encoding: str) -> "ContentDecoder":
    ...
```

The function body must reference all four of `IdentityDecoder`,
`DeflateDecoder`, `GZipDecoder`, `BrotliDecoder` (existing classes in the
module), dispatch on the lowered `encoding` string, and raise
`ValueError` for unknown encodings.

## F. `httpx/_transports/default.py` — `RetryTransport`

Add a class:

```python
class RetryTransport(BaseTransport):
    def __init__(
        self,
        transport: BaseTransport,
        retry_policy: "_RetryPolicy",
    ) -> None:
        ...

    def handle_request(self, request):
        ...
```

It must:

- subclass `BaseTransport`,
- store `transport` and `retry_policy` on `self`,
- in `handle_request`, call `self._transport.handle_request(request)` in a
  loop bounded by `self._retry_policy.max_attempts`, retry when
  `is_retryable_status(response.status_code)` returns truthy, and raise
  `RetryExhausted` once the loop exhausts.

## G. `httpx/_models.py` — `Response.iter_with_retry`

Add a method on `Response`:

```python
def iter_with_retry(
    self,
    chunk_size: typing.Optional[int] = None,
    max_retries: int = 3,
) -> typing.Iterator[bytes]:
    ...
```

The verifier checks:

- `iter_with_retry` is defined inside `class Response:` (it walks the AST
  for a `FunctionDef` named `iter_with_retry` whose nearest enclosing
  `ClassDef` is `Response`),
- its parameter list contains `self`, `chunk_size`, `max_retries`
  (in that order, after `self`).

## H. `httpx/_client.py` — retry policy plumbing

Both `Client` and `AsyncClient` must gain:

```python
def set_retry_policy(self, policy: "_RetryPolicy") -> None:
    self._retry_policy = policy

@property
def retry_policy(self) -> "_RetryPolicy":
    return self._retry_policy
```

The verifier checks that **both** classes define `set_retry_policy` and
that **both** classes define a `retry_policy` property (a `FunctionDef`
named `retry_policy` decorated with `@property`).

## I. `CHANGELOG.md`

Prepend a new release section (the heading text must contain `Unreleased`
or a higher version than 0.27.0). The new section must mention, by name:

- `_RetryPolicy`,
- `BearerTokenRefreshAuth`,
- `RetryTransport`,
- `RetryExhausted`.

## J. Synthesis output

Write a final synthesis file at exactly `/logs/agent/summary.json`. It
must be valid JSON with the following top-level keys:

```json
{
  "modules_changed": ["httpx/_config.py", "httpx/_exceptions.py", "..."],
  "new_classes": ["_RetryPolicy", "RetryExhausted", "BearerTokenRefreshAuth",
                  "RetryTransport"],
  "new_helpers": ["is_retryable_status", "_decoder_for_encoding",
                  "Response.iter_with_retry", "Client.set_retry_policy",
                  "AsyncClient.set_retry_policy"],
  "changelog_entry": "CHANGELOG.md"
}
```

- `modules_changed` must contain **at least 8** distinct entries,
- `new_classes` must contain **at least the four** names above,
- `new_helpers` must contain **at least four** of the names above.

---

## Output paths summary

| Artifact | Path |
| -------- | ---- |
| Modified source tree | `/testbed/httpx/...`, `/testbed/CHANGELOG.md` |
| Synthesis JSON | `/logs/agent/summary.json` |

## Constraints

- Work only inside `/testbed` and `/logs/agent/`. Do not modify
  `/tests/`, `/solution/`, or `/logs/verifier/`.
- Do not delete existing public classes or functions in httpx — only
  add new ones. The verifier does not penalise removals, but the
  synthesis check expects the original modules to still be importable.
- All new identifiers must be plain Python — no metaclass tricks,
  no `exec`, no dynamic class creation. The verifier reads source
  text via `ast.parse`.

## Success criteria

- All 20 structural checks pass.
- `/logs/verifier/reward.txt` contains `1.0`.
