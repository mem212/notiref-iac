#!/usr/bin/env bash
# Static checks, no AWS access needed: cfn-lint, Checkov, ShellCheck, bash -n, JSON syntax.
#   pip install cfn-lint checkov shellcheck-py   (once)
#   scripts/local/validate.sh
set -uo pipefail
INFRA_DIR=$(cd "$(dirname "$0")/../.." && pwd)
rc=0
step() { echo "== $*"; }

step "cfn-lint"; cfn-lint "$INFRA_DIR/main.yaml" || rc=1
step "checkov"; checkov -f "$INFRA_DIR/main.yaml" --config-file "$INFRA_DIR/security/checkov.yaml" --quiet --compact || rc=1
step "bash -n"; for f in "$INFRA_DIR"/scripts/*/*.sh; do bash -n "$f" || rc=1; done
step "shellcheck"; shellcheck -x -P SCRIPTDIR "$INFRA_DIR"/../deploy.sh "$INFRA_DIR"/scripts/*/*.sh || rc=1
step "json"; for f in "$INFRA_DIR"/security/*.json; do jq empty "$f" || rc=1; done
((rc == 0)) && echo "all checks passed" || echo "some checks FAILED"
exit $rc
