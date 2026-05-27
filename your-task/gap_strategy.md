# Gap Strategy

## Why Single-Agent Should Struggle

- **Number of artifacts:** 9 independent source files plus `CHANGELOG.md`
  and a synthesis `summary.json` — 11 deliverable targets in one task.
  The 9 source files live in 8 different sub-trees of `httpx/`
  (`_config.py`, `_exceptions.py`, `_auth.py`, `_status_codes.py`,
  `_decoders.py`, `_transports/default.py`, `_models.py`, `_client.py`).

- **Estimated input size:** httpx 0.27.0 at `/testbed` is approximately
  **14,000 lines of Python across ~40 files** in the `httpx/` package.
  The nine target modules together total ~5,800 LOC; their surrounding
  imports and base classes (`Auth`, `BaseTransport`, `Response`,
  `HTTPError`) live in still other files the single agent has to load
  to keep the new code consistent with existing conventions. Loaded
  together that is roughly **320k input tokens** of source it must
  inspect to make the new code idiomatic.

- **Coverage pressure:** The 20 verifier checks distribute across the
  9 modules with no single module worth more than 0.15. Missing **one
  whole module** drops the score by 0.10-0.15, missing **two** drops it
  below the 0.7 multi-agent target. Single agents under context
  pressure routinely skip the longest-tail items — here, `CHANGELOG.md`
  (Group I) and the synthesis `summary.json` (Group J) are the most
  commonly forgotten because they are not source-code edits.

- **Reconciliation pressure:** Five of the nine modules quote
  cross-module identifiers via forward-string annotations or imports:
  `_transports/default.py` imports `_RetryPolicy`, `RetryExhausted`,
  and `is_retryable_status`; `_client.py` quotes `"_RetryPolicy"` in
  two method signatures; `_models.py` quotes `typing.Optional[int]`;
  the synthesis JSON must list every class and helper actually
  produced. A single agent that edits modules sequentially routinely
  ships name drift (e.g. shipping `retryable_codes` in `_config.py`
  and quoting `retryable_statuses` in `_transports/default.py`) and
  the synthesis manifest then disagrees with the source tree.

- **Expected failure mode:** Mixed — partial coverage (5-6 modules
  edited out of 9), one or two cross-module name mismatches that
  trip Group F/H, and missing CHANGELOG / synthesis JSON. We expect
  a single agent to land around **8-11 / 20 checks** = 0.40-0.55.

## Why Multi-Agent Should Succeed

- **Natural subproblems:** Each of the 9 map sub-tasks owns exactly
  one file and produces one new symbol (class or helper). The
  per-sub-agent context need is ~6-10k tokens — well below
  single-agent saturation. The decomposition in `decomposition.yaml`
  spells out for every sub-agent what to READ (the surrounding base
  class), what to PRODUCE (the new class/helper with exact field
  names), and in what FORMAT (append-at-end or insert-into-class).

- **Sub-agent ownership plan:** 9 map sub-agents in `parallel_group:
  map`, each pinned to one file. No file is owned by two sub-agents,
  so there is no merge conflict at the file level.

- **Reducer strategy:** The `synthesize_and_verify` sub-task
  (`parallel_group: reduce`) `depends_on` every map sub-task. It
  re-reads each produced file, verifies the cross-module name table
  (`_RetryPolicy` is defined in `_config.py` and quoted in
  `_transports/default.py` + `_client.py`; `RetryExhausted` is
  defined in `_exceptions.py` and quoted in `_transports/default.py`;
  `is_retryable_status` is defined in `_status_codes.py` and quoted
  in `_transports/default.py`), reconciles any name drift by
  preferring the names produced by the carrier sub-tasks
  (`config_retry_policy_carrier` and `exceptions_retry_exhausted`),
  and emits the synthesis JSON at `/logs/agent/summary.json`.

- **Why final synthesis is verifiable:** Group J of the verifier is
  satisfied iff the synthesis JSON lists at least 8 modules, all 4
  required class names, and at least 4 helpers. That is exactly the
  signal "did the reducer actually see all the map outputs". A
  reducer that only saw 6 of 9 map outputs will fail Group J even
  if every individual map output passed its own check.

## Expected Score Pattern

- **Oracle expected score:** 1.0 — `solution/solve.sh` injects code
  matching every structural check; we confirmed this end-to-end in
  the Oracle Validation run below.

- **Single-agent expected score:** ≤ 0.50 — based on the coverage
  + reconciliation analysis above. Plausible distribution: 6 of 9
  modules edited (≈ 12 of 20 checks = 0.60), minus 1-2 checks for
  name drift in cross-module modules, minus 0.10 for missing
  CHANGELOG, minus 0.05 for missing synthesis JSON → ≈ 0.40-0.50.

- **Multi-agent expected score:** ≥ 0.90 — 9 parallel map agents
  each completing their single file in isolated context plus a
  reducer that handles synthesis and reconciliation. The remaining
  risk is one cross-module name drift catchable by the reducer,
  which is why we target ≥ 0.90 not 1.0.

- **Target gap:** ≥ 40 percentage points (0.90 − 0.50 = 0.40).

## Oracle Validation

- **Oracle run completed:** yes
- **Oracle reward:** 1.0
- **Notes:** Ran via Harbor on 2026-05-27 (Docker 29.1.3, uv 0.10.9, Harbor
  cloned fresh from `https://github.com/harbor-framework/harbor.git`):
  ```
  uv run harbor run \
    -p /Users/brainofcoco/Documents/GitHub/turing-ass/your-task \
    -a oracle -k 1 -n 1 \
    --job-name oracle \
    --jobs-dir /Users/brainofcoco/Documents/GitHub/turing-ass/your-task/execution_logs
  ```
  Harbor built the image from `environment/Dockerfile`, started the
  container, ran `solution/solve.sh` as the oracle agent, then ran
  `tests/test.sh` (which executed `tests/verify.py`). Result:
  **1 trial, 0 exceptions, mean reward 1.000**, total runtime 1m 53s.
  Trial id `your-task__KAf38WY` is recorded with `reward = 1.0` in
  `execution_logs/oracle/result.json` under
  `stats.evals.oracle__adhoc.reward_stats`. The verifier's per-check
  log shows 20/20 structural checks passed. A separate sanity run of
  the same verifier against the unmodified `encode/httpx@0.27.0` base
  tree (no oracle patches applied) scored 0.05 — only
  `I1_changelog_has_unreleased_section` passes because httpx 0.27.0's
  `CHANGELOG.md` already contains an `## Unreleased` header; every
  other check requires the new code and fails — confirming the verifier
  actually distinguishes oracle work from baseline. The
  `execution_logs/` directory is excluded from the submission ZIP per
  the assessment instructions.
