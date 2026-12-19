#!/usr/bin/env bash
# Creates or updates the CloudFormation stack, then (re)provisions the host. Safe to re-run.
#
#   ADMIN_EMAIL=you@example.com scripts/local/deploy-stack.sh [--yes] [--skip-provision]
#
#  1. validates the template (cfn-lint, if installed);
#  2. creates the SSH key pair if needed (private key -> secrets/, git-ignored);
#  3. creates a change set and shows it; asks for confirmation only if a resource would be REPLACED;
#  4. executes it; on first creation enables termination protection;
#  5. uploads the configuration bundle (scripts, Nginx, PHP, PostgreSQL, systemd, ...) to S3;
#  6. runs /opt/notiref/bin/provision.sh on the instance through SSM (idempotent).
source "$(dirname "$0")/common.sh"

yes=0 provision=1
for a in "$@"; do
  case "$a" in
    --yes) yes=1 ;;
    --skip-provision) provision=0 ;;
    *) die "unknown option $a" ;;
  esac
done

ADMIN_EMAIL=${ADMIN_EMAIL:-$(param AdminEmail)}
[[ -n "$ADMIN_EMAIL" ]] || die "set AdminEmail in parameters/production.params or ADMIN_EMAIL=..."

state=$(aws cloudformation describe-stacks --stack-name "$STACK_NAME" --query 'Stacks[0].StackStatus' --output text 2>/dev/null || echo NONE)
case "$state" in
  NONE | *_COMPLETE) ;;
  DELETE_FAILED)
    die "stack $STACK_NAME is half-deleted (DELETE_FAILED). Finish the deletion first: see the CloudFormation
       console (Events tab) for the resources that blocked it, then delete the stack again." ;;
  *_IN_PROGRESS) die "stack $STACK_NAME is busy ($state) - wait until it finishes, then run again" ;;
  *) die "stack $STACK_NAME is in state $state - fix it in the CloudFormation console, then run again" ;;
esac
if [[ "$state" == ROLLBACK_COMPLETE ]]; then
  die "the first creation of $STACK_NAME failed (ROLLBACK_COMPLETE): delete the stack in the console, then run again"
fi

if command -v cfn-lint >/dev/null; then cfn-lint "$INFRA_DIR/main.yaml"; else log "cfn-lint not installed: template not linted"; fi

# ---- SSH key pair and allowed address
KEY_NAME=$(param Ec2KeyPair); KEY_NAME=${KEY_NAME:-notiref}
KEY_FILE=$INFRA_DIR/../secrets/$KEY_NAME-ssh.pem
if ! aws ec2 describe-key-pairs --key-names "$KEY_NAME" >/dev/null 2>&1; then
  [[ ! -f "$KEY_FILE" ]] || die "$KEY_FILE exists but key pair $KEY_NAME is not in AWS - import it or move the file"
  mkdir -p "$(dirname "$KEY_FILE")"
  aws ec2 create-key-pair --key-name "$KEY_NAME" --key-type ed25519 --query KeyMaterial --output text >"$KEY_FILE"
  chmod 0600 "$KEY_FILE"
  log "SSH key pair $KEY_NAME created; private key saved in secrets/$KEY_NAME-ssh.pem (keep it safe)"
elif [[ -f "$KEY_FILE" ]]; then
  log "SSH key pair $KEY_NAME already exists; private key: secrets/$KEY_NAME-ssh.pem"
else
  log "WARNING: SSH key pair $KEY_NAME exists in AWS but secrets/$KEY_NAME-ssh.pem is not on this machine"
fi
SSH_CIDR=$(param SshAllowedCidr)
log "SSH allowed from: CloudShell VPC environment (security group notiref-cloudshell)${SSH_CIDR:+ and $SSH_CIDR}"

params=$(mktemp)
trap 'rm -f "$params"' EXIT
{
  for k in Ec2InstanceType RootVolumeSize ProductionApiDomain DevelopmentApiDomain AdminDomain AdminDevDomain SsmParameterPrefix \
    BackupRetentionDays BudgetMonthlyUsd BudgetStopPercent CreateGithubOidcProvider AdminGithubRepo \
    AdminGithubSubjectPrefix; do
    jq -n --arg k "$k" --arg v "$(param "$k")" '{ParameterKey: $k, ParameterValue: $v}'
  done
  jq -n --arg v "$KEY_NAME" '{ParameterKey: "Ec2KeyPair", ParameterValue: $v}'
  jq -n --arg v "$SSH_CIDR" '{ParameterKey: "SshAllowedCidr", ParameterValue: $v}'
  jq -n --arg v "$ADMIN_EMAIL" '{ParameterKey: "AdminEmail", ParameterValue: $v}'
  if aws cloudformation describe-stacks --stack-name "$STACK_NAME" >/dev/null 2>&1; then
    # Never replace the instance for a newer AMI: updates are installed in place.
    jq -n '{ParameterKey: "AmiId", UsePreviousValue: true}'
  else
    ami=$(aws ssm get-parameter --name /aws/service/canonical/ubuntu/server/24.04/stable/current/arm64/hvm/ebs-gp3/ami-id \
      --query Parameter.Value --output text)
    log "new stack: latest Ubuntu 24.04 ARM64 AMI is $ami"
    jq -n --arg v "$ami" '{ParameterKey: "AmiId", ParameterValue: $v}'
  fi
} | jq -s . >"$params"
if aws cloudformation describe-stacks --stack-name "$STACK_NAME" >/dev/null 2>&1; then type=UPDATE; else type=CREATE; fi

cs=notiref-$(date +%Y%m%d%H%M%S)
aws cloudformation create-change-set --stack-name "$STACK_NAME" --change-set-name "$cs" \
  --change-set-type "$type" --template-body "file://$INFRA_DIR/main.yaml" \
  --capabilities CAPABILITY_IAM --parameters "file://$params" \
  --tags Key=Project,Value=notiref >/dev/null
log "waiting for change set $cs"
if ! aws cloudformation wait change-set-create-complete --stack-name "$STACK_NAME" --change-set-name "$cs" 2>/dev/null; then
  reason=$(aws cloudformation describe-change-set --stack-name "$STACK_NAME" --change-set-name "$cs" --query StatusReason --output text)
  aws cloudformation delete-change-set --stack-name "$STACK_NAME" --change-set-name "$cs" >/dev/null 2>&1 || true
  if [[ "$reason" == *"didn't contain changes"* || "$reason" == *"No updates"* ]]; then
    log "infrastructure already up to date"
  else
    die "change set failed: $reason"
  fi
else
  changes=$(aws cloudformation describe-change-set --stack-name "$STACK_NAME" --change-set-name "$cs" --output json)
  echo "$changes" | jq -r '.Changes[].ResourceChange | [.Action, .LogicalResourceId, .ResourceType, (.Replacement // "-")] | @tsv' |
    column -t | sed $'s/.*\tTrue$/\e[31m&\e[0m/'
  replacing=$(echo "$changes" | jq '[.Changes[].ResourceChange | select(.Replacement == "True")] | length')
  ((replacing == 0)) || echo "!! $replacing resource(s) would be REPLACED (see the Replacement column)"
  if ((replacing > 0 && yes == 0)); then
    read -r -p "Apply this change set? [y/N] " answer
    [[ "$answer" == y || "$answer" == Y ]] || { aws cloudformation delete-change-set --stack-name "$STACK_NAME" --change-set-name "$cs"; die "cancelled"; }
  fi
  aws cloudformation execute-change-set --stack-name "$STACK_NAME" --change-set-name "$cs"
  log "applying ($type)..."
  if [[ $type == CREATE ]]; then
    aws cloudformation wait stack-create-complete --stack-name "$STACK_NAME"
    aws cloudformation update-termination-protection --stack-name "$STACK_NAME" --enable-termination-protection >/dev/null
    log "stack created; termination protection enabled"
    log "confirm the SNS subscription e-mail sent to $ADMIN_EMAIL"
  else
    aws cloudformation wait stack-update-complete --stack-name "$STACK_NAME"
  fi
fi

((provision)) || exit 0

# ---- configuration bundle
bucket=$(stack_output BackupBucketName)
build=$(mktemp -d)
trap 'rm -rf "$build" "$params"' EXIT
mkdir -p "$build/bundle"
cp -R "$INFRA_DIR/scripts/instance" "$build/bundle/bin"
for d in config nginx php postgresql systemd security; do cp -R "$INFRA_DIR/$d" "$build/bundle/$d"; done
version=$(git -C "$INFRA_DIR" describe --always --dirty 2>/dev/null || echo local)-$(date -u +%Y%m%d%H%M%S)
echo "$version" >"$build/bundle/BUNDLE_VERSION"
COPYFILE_DISABLE=1 tar -czf "$build/bundle.tar.gz" -C "$build/bundle" .
aws s3 cp --only-show-errors "$build/bundle.tar.gz" "s3://$bucket/deploy/history/bundle-$version.tar.gz"
aws s3 cp --only-show-errors "$build/bundle.tar.gz" "s3://$bucket/deploy/bundle-current.tar.gz"
log "bundle $version uploaded"

instance=$(stack_output Ec2InstanceId)
log "waiting for the SSM agent on $instance"
for _ in $(seq 1 60); do
  online=$(aws ssm describe-instance-information --filters "Key=InstanceIds,Values=$instance" \
    --query 'InstanceInformationList[0].PingStatus' --output text 2>/dev/null || true)
  [[ "$online" == Online ]] && break
  sleep 10
done
[[ "$online" == Online ]] || die "the instance is not registered with SSM yet - re-run this script in a few minutes"

run_on_instance "set -e; export PATH=/snap/bin:\$PATH
for i in \$(seq 1 60); do command -v aws >/dev/null && break; sleep 5; done
aws s3 cp --only-show-errors s3://$bucket/deploy/bundle-current.tar.gz /root/bundle.tar.gz
rm -rf /opt/notiref.new && mkdir -p /opt/notiref.new && tar -xzf /root/bundle.tar.gz -C /opt/notiref.new
rm -rf /opt/notiref.old && { [ -d /opt/notiref ] && mv /opt/notiref /opt/notiref.old || true; } && mv /opt/notiref.new /opt/notiref
rc=0; /opt/notiref/bin/provision.sh >/root/provision.out 2>&1 || rc=\$?
tail -n 40 /root/provision.out; exit \$rc"

log "done. Outputs:"
aws cloudformation describe-stacks --stack-name "$STACK_NAME" --query 'Stacks[0].Outputs[].[OutputKey,OutputValue]' --output text
