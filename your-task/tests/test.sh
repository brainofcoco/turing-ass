#!/bin/bash
#
# Harbor runs this script after the agent has finished. Its job is to:
#   1. install any verifier-side dependencies (this verifier has none beyond
#      the stdlib, but we run pip with --quiet to be future-proof)
#   2. run /tests/verify.py
#   3. ensure /logs/verifier/reward.txt exists and contains a number
#      even if the verifier crashed
#
# The reward MUST come from verify.py's own output. We never write a
# placeholder 1.0 before the verifier runs.

set -u

mkdir -p /logs/verifier

# Verifier dependencies (stdlib-only today, but keep the hook).
python3 -m pip install --quiet --no-input --disable-pip-version-check \
    >/logs/verifier/pip.log 2>&1 || true

# Run the verifier. tee its stdout/stderr to a log so reviewers can see
# which checks failed.
set +e
python3 /tests/verify.py 2>&1 | tee /logs/verifier/test-output.log
exit_code=${PIPESTATUS[0]}
set -e

# Crash handling: if verify.py died before writing reward.txt, fall back
# to 0 (we never silently award credit).
if [ ! -f /logs/verifier/reward.txt ]; then
    echo "0" > /logs/verifier/reward.txt
    echo "verify.py crashed before writing reward.txt; defaulting reward=0" \
        >> /logs/verifier/test-output.log
fi

# Echo the final reward for the run log.
echo "FINAL_REWARD=$(cat /logs/verifier/reward.txt)"

exit "${exit_code}"
