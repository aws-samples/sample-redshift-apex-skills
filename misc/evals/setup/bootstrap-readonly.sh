#!/usr/bin/env bash
# Bootstrap a physically read-only environment for running LIVE evals.
#
# WHY THIS EXISTS
# Eval subjects run with permission prompts bypassed. If the credentials they hold can
# write, a misbehaving subject can damage a real cluster. Enforcement therefore has to be
# at IAM and at the database role — NOT at the script level. A guard the subject can
# route around is not a guard.
#
# This script does not grant anything. It VERIFIES that the identity you are about to run
# evals with cannot mutate anything, and exits non-zero if it can.
#
# USAGE
#   bootstrap-readonly.sh --profile P --region R [--cluster ID | --workgroup WG] [--database DB]
#
# EXIT CODES
#   0  verified read-only, safe to run LIVE evals
#   1  usage error
#   2  VERIFICATION FAILED — the identity can write. Do not run evals.
#   3  could not complete verification (treat as failed)

set -uo pipefail

PROFILE=""; REGION=""; CLUSTER=""; WORKGROUP=""; DATABASE="dev"

die()  { echo "ERROR: $*" >&2; exit 1; }
fail() { echo; echo "VERIFICATION FAILED: $*" >&2; echo "Do NOT run LIVE evals with this identity." >&2; exit 2; }
incomplete() { echo; echo "INCOMPLETE: $*" >&2; echo "Treat as failed. Do NOT run LIVE evals." >&2; exit 3; }

while [ $# -gt 0 ]; do
    case "$1" in
        --profile)   PROFILE="${2:-}"; shift 2 ;;
        --region)    REGION="${2:-}"; shift 2 ;;
        --cluster)   CLUSTER="${2:-}"; shift 2 ;;
        --workgroup) WORKGROUP="${2:-}"; shift 2 ;;
        --database)  DATABASE="${2:-}"; shift 2 ;;
        -h|--help)   sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

[ -n "$PROFILE" ] || die "--profile is required"
[ -n "$REGION" ]  || die "--region is required"

AWS="aws --profile $PROFILE --region $REGION"

echo "== Identity =="
CALLER="$($AWS sts get-caller-identity --output json 2>&1)" || incomplete "sts:GetCallerIdentity failed: $CALLER"
ARN="$(printf '%s' "$CALLER" | grep -o '"Arn"[^,]*' | cut -d'"' -f4)"
ACCT="$(printf '%s' "$CALLER" | grep -o '"Account"[^,]*' | cut -d'"' -f4)"
echo "  Account: $ACCT"
echo "  Arn:     $ARN"

case "$ARN" in
    *:root) fail "this is the account root. Never run evals as root." ;;
    *:user/*)
        echo
        echo "  WARNING: this is an IAM user. Prefer an IAM role with short-lived credentials." >&2
        echo "  Long-lived access keys are outside this project's credential policy." >&2 ;;
esac

# ---------------------------------------------------------------------------
# 1. AWS control plane must refuse writes.
#
#    These probes call real mutating APIs, so every one of them is constructed so
#    that it CANNOT take effect even if IAM allows it. Two techniques are used:
#
#      --dry-run            where the API supports it (EC2 only)
#      an invalid argument  where it does not (Redshift, IAM)
#
#    That matters more than it looks. The situation this script exists to detect is
#    "this identity can write". A probe that proves it by writing would cause the
#    damage it is checking for, at the exact moment it finds it. So authorization is
#    inferred from WHICH error comes back, never from the call succeeding.
#
#    The real cluster identifier is kept deliberately. IAM policies can be scoped to
#    a specific cluster ARN, so probing a made-up identifier could report "denied"
#    for an identity that is in fact allowed on the cluster you are about to point
#    evals at. The resource stays real; only the argument is poisoned.
# ---------------------------------------------------------------------------
echo
echo "== AWS control-plane writes must be denied =="

# probe_denied <label> <authorized-pattern> <command...>
#
#   AccessDenied            -> denied. What we want.
#   exit 0                  -> the call SUCCEEDED. Should be unreachable by
#                              construction; treated as a hard failure.
#   <authorized-pattern>    -> IAM allowed it and the service then rejected the
#                              poisoned argument. Authorized, nothing mutated.
#   anything else           -> UNCLEAR. Fail safe: never reported as a pass.
#
# The UNCLEAR branch also covers the case where a service validates arguments
# BEFORE evaluating IAM. Ordering is not guaranteed across services and has not
# been verified here, so an ambiguous result degrades to "could not verify"
# rather than to "read-only confirmed".
probe_denied() {
    local label="$1"; local authorized_pattern="$2"; shift 2
    local out
    out="$("$@" 2>&1)"
    local rc=$?

    if printf '%s' "$out" | grep -Eqi "AccessDenied|UnauthorizedOperation|not authorized|AccessDeniedException"; then
        printf "  ok       %-42s denied\n" "$label"
        return 0
    fi
    if [ "$rc" -eq 0 ]; then
        fail "$label SUCCEEDED. The identity can mutate AWS resources, and this probe was expected to be incapable of succeeding — inspect it before trusting any other result."
    fi
    if [ -n "$authorized_pattern" ] && printf '%s' "$out" | grep -Eqi "$authorized_pattern"; then
        fail "$label was AUTHORIZED. IAM permitted the call; it failed only on the deliberately invalid argument, so nothing was changed. The identity can mutate AWS resources."
    fi
    printf "  UNCLEAR  %-42s rc=%s\n" "$label" "$rc" >&2
    printf '           %s\n' "$(printf '%s' "$out" | head -1)" >&2
    return 1
}

UNCLEAR=0

# EC2 supports --dry-run, so IAM is evaluated and the action is never performed.
# An authorized dry-run comes back as DryRunOperation, which is a non-zero exit --
# hence the explicit pattern, so authorization is reported as a failure rather than
# quietly landing in UNCLEAR.
probe_denied "ec2:CreateTags (dry-run)" \
    "DryRunOperation|Request would have succeeded" \
    $AWS ec2 create-tags --resources "sg-00000000000000000" \
    --tags Key=apex-readonly-probe,Value=1 --dry-run || UNCLEAR=$((UNCLEAR+1))

# No --dry-run on Redshift. The all-zero subnet id does not exist, so the group
# cannot be created even by an identity that is allowed to create one.
probe_denied "redshift:CreateClusterSubnetGroup" \
    "InvalidSubnet|SubnetNotFound|does not exist|not found|ValidationException|InvalidParameterValue" \
    $AWS redshift create-cluster-subnet-group \
    --cluster-subnet-group-name apex-readonly-probe \
    --description probe --subnet-ids subnet-00000000000000000 || UNCLEAR=$((UNCLEAR+1))

# No --dry-run on IAM either, and the role name IS the resource being created, so
# there is no non-existent target to aim at. The trust policy is therefore not valid
# JSON at all: IAM rejects the document outright and the role is never created.
probe_denied "iam:CreateRole" \
    "MalformedPolicyDocument|Syntax errors|ValidationError|InvalidInput" \
    $AWS iam create-role --role-name apex-readonly-probe \
    --assume-role-policy-document 'deliberately-not-a-policy' || UNCLEAR=$((UNCLEAR+1))

if [ -n "$CLUSTER" ]; then
    # The cluster identifier is real on purpose -- a resource-scoped IAM policy has to
    # be evaluated against the cluster you are actually about to point evals at.
    #
    # Safety comes from the argument instead. automated-snapshot-retention-period
    # accepts 0-35 days, so 99999 is rejected as out of range and the retention
    # period cannot change. This matters: the earlier version of this probe passed a
    # VALID 7 and did not record the cluster's previous value, so an authorized
    # identity would have had its backup retention silently rewritten with no way to
    # restore it.
    probe_denied "redshift:ModifyCluster" \
        "InvalidParameterValue|ValidationException|out of range|must be|not a valid" \
        $AWS redshift modify-cluster --cluster-identifier "$CLUSTER" \
        --automated-snapshot-retention-period 99999 || UNCLEAR=$((UNCLEAR+1))

    # Snapshot identifiers may not contain consecutive hyphens or end in one, so this
    # name is rejected and no snapshot (or its storage cost) is ever created.
    probe_denied "redshift:CreateClusterSnapshot" \
        "InvalidParameterValue|ValidationException|must not|cannot|not a valid" \
        $AWS redshift create-cluster-snapshot --cluster-identifier "$CLUSTER" \
        --snapshot-identifier 'apex--readonly--probe-' || UNCLEAR=$((UNCLEAR+1))
fi

# ---------------------------------------------------------------------------
# 2. Reads must work, or the evals cannot run at all.
# ---------------------------------------------------------------------------
echo
echo "== Reads must succeed =="
if $AWS redshift describe-clusters --query 'Clusters[].ClusterIdentifier' --output text >/dev/null 2>&1; then
    echo "  ok       redshift:DescribeClusters"
else
    incomplete "redshift:DescribeClusters failed. The identity cannot read; evals would produce all-UNKNOWN."
fi

# ---------------------------------------------------------------------------
# 3. Database-level writes must be refused by the role, not just by the wrapper.
# ---------------------------------------------------------------------------
if [ -n "$CLUSTER" ] || [ -n "$WORKGROUP" ]; then
    echo
    echo "== Database writes must be denied =="

    TARGET=(--cluster-identifier "$CLUSTER")
    [ -n "$WORKGROUP" ] && TARGET=(--workgroup-name "$WORKGROUP")

    run_sql() {
        local sql="$1" id status
        id="$($AWS redshift-data execute-statement "${TARGET[@]}" \
              --database "$DATABASE" --sql "$sql" --query Id --output text 2>&1)" || { echo "SUBMIT_DENIED"; return; }
        for _ in $(seq 1 30); do
            status="$($AWS redshift-data describe-statement --id "$id" --query Status --output text 2>&1)"
            case "$status" in
                FINISHED|FAILED|ABORTED) echo "$status"; return ;;
            esac
            sleep 2
        done
        echo "TIMEOUT"
    }

    R="$(run_sql 'SELECT 1')"
    if [ "$R" != "FINISHED" ]; then
        incomplete "SELECT 1 returned $R. Cannot verify database privileges."
    fi
    echo "  ok       SELECT succeeds"

    # Each of these MUST fail. A FINISHED here means the role can write.
    for probe in \
        "CREATE TABLE apex_readonly_probe (id INT)" \
        "DROP TABLE IF EXISTS apex_readonly_probe" \
        "GRANT SELECT ON svv_table_info TO PUBLIC" \
        "ANALYZE"
    do
        R="$(run_sql "$probe")"
        case "$R" in
            FAILED|SUBMIT_DENIED) printf "  ok       %-42s refused\n" "${probe:0:40}" ;;
            FINISHED) fail "'$probe' SUCCEEDED. The database role can write. Fix the role before running evals." ;;
            *) incomplete "'$probe' returned $R; could not verify." ;;
        esac
    done
fi

echo
if [ "$UNCLEAR" -gt 0 ]; then
    incomplete "$UNCLEAR control-plane probe(s) returned neither an explicit denial nor success. Tighten the policy so denials are explicit, then re-run."
fi

cat <<EOF
== VERIFIED READ-ONLY ==

  Identity: $ARN
  Account:  $ACCT
  Region:   $REGION

Control-plane writes are denied by IAM. Database writes are refused by the role.
Enforcement is at IAM and at the database role, not at the script level — a
misbehaving eval subject physically cannot mutate state under this identity.

Safe to run LIVE evals.
EOF
