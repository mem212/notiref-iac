#!/usr/bin/env bash
# Shared helpers for the operator scripts (run from a laptop or AWS CloudShell). Source it.
# Requires: AWS CLI v2, jq, openssl. Credentials: your normal AWS profile / CloudShell session.
# shellcheck disable=SC2034

set -euo pipefail
umask 077

INFRA_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
STACK_NAME=${STACK_NAME:-notiref}

log() { echo "[$(date +%H:%M:%S)] $*" >&2; }
die() { echo "ERROR: $*" >&2; exit 1; }

# Reads KEY=VALUE from the parameter files (environment variables of the same name win).
param() {
  local key=$1 v
  v=$(grep -h "^$key=" "$INFRA_DIR/parameters/production.params" 2>/dev/null | tail -1 | cut -d= -f2-)
  echo "${!key:-$v}"
}

AWS_REGION=${AWS_REGION:-$(param AwsRegion)}
AWS_REGION=${AWS_REGION:-us-east-1}
export AWS_REGION AWS_DEFAULT_REGION=$AWS_REGION
SSM_PREFIX=$(param SsmParameterPrefix)
SSM_PREFIX=${SSM_PREFIX:-/NOTIREF}

for tool in aws jq; do command -v "$tool" >/dev/null || die "$tool is required"; done

stack_output() {
  aws cloudformation describe-stacks --stack-name "$STACK_NAME" \
    --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text
}

env_upper() {
  case "${1:-}" in
    production) echo PRODUCTION ;;
    development) echo DEVELOPMENT ;;
    *) die "environment must be 'production' or 'development'" ;;
  esac
}

# Stores a SecureString without the value ever appearing in a command line.
# put_secure <name> <file-with-value> <overwrite:true|false>
put_secure() {
  local req; req=$(mktemp)
  jq -n --arg n "$1" --rawfile v "$2" --argjson o "$3" \
    '{Name: $n, Value: ($v | rtrimstr("\n")), Type: "SecureString", Tier: "Standard", Overwrite: $o}' >"$req"
  aws ssm put-parameter --cli-input-json "file://$req" >/dev/null
  rm -f "$req"
}

param_exists() { aws ssm get-parameter --name "$1" --query Parameter.Name --output text >/dev/null 2>&1; }

# Runs a shell command on the instance through SSM Run Command and prints its output.
run_on_instance() {
  local cmd=$1 instance id status comment
  instance=$(stack_output Ec2InstanceId)
  [[ -n "$instance" && "$instance" != None ]] || die "stack $STACK_NAME has no instance"
  # SSM accepts a single-line comment of at most 100 characters.
  comment="notiref: $(printf '%s' "$cmd" | tr '\n\t' '  ' | tr -cd '[:print:]' | cut -c1-80)"
  id=$(aws ssm send-command --instance-ids "$instance" --document-name AWS-RunShellScript \
    --comment "$comment" --timeout-seconds 600 \
    --parameters "$(jq -n --arg c "$cmd" '{commands: [$c], executionTimeout: ["3600"]}')" \
    --query Command.CommandId --output text)
  log "SSM command $id on $instance: $cmd"
  while :; do
    sleep 5
    status=$(aws ssm get-command-invocation --command-id "$id" --instance-id "$instance" \
      --query Status --output text 2>/dev/null || echo Pending)
    case "$status" in Pending | InProgress | Delayed) continue ;; esac
    break
  done
  aws ssm get-command-invocation --command-id "$id" --instance-id "$instance" \
    --query '[StandardOutputContent, StandardErrorContent]' --output text
  [[ "$status" == Success ]] || die "command finished with status $status (full log: /var/log/notiref/notiref.log on the instance)"
}
