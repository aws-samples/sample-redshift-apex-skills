# Module: iac

## What this module reports

**Whether the environment appears to be managed as code, and by what.** CloudFormation stack
membership, Terraform and CDK signals from tags, and drift indicators.

Facts only, and this module is unusually **inferential** — there is no API that answers "is this
managed by Terraform". Say what you observed and what you could not establish. Do not present an
inference as a fact.

Needs SQL: **no**. Tier required: **any**.

## Detection

### Step 1 — CloudFormation stack membership

```
MCP:  not covered — use the CLI
CLI:
  aws cloudformation describe-stack-resources \
    --physical-resource-id <cluster-id> --profile <p> --region <r>
```

A `ValidationError` response means the resource is not in a CloudFormation stack. That is a real
result, but it is **not** proof of no IaC — Terraform-managed and hand-built clusters return the
same error.

When it succeeds, record the stack name, the logical resource ID, and the resource status.

### Step 2 — read the tags, which carry the actual signal

```
CLI (provisioned):
  aws redshift describe-tags --resource-name <cluster-arn> \
    --profile <p> --region <r>
CLI (serverless):
  aws redshift-serverless list-tags-for-resource \
    --resource-arn <workgroup-arn> --profile <p> --region <r>
```

Tag conventions worth reporting when present:

| Tag key | Indicates |
|---|---|
| `aws:cloudformation:stack-name`, `aws:cloudformation:stack-id`, `aws:cloudformation:logical-id` | CloudFormation, applied automatically |
| `aws:cdk:path` or a CDK metadata tag | AWS CDK, which synthesises to CloudFormation |
| Terraform convention tags such as `ManagedBy=terraform`, `terraform`, or a workspace tag | Terraform, by convention only |
| `Environment`, `Owner`, `CostCenter` | tagging discipline, which is a different fact |

The CloudFormation tags are authoritative because AWS applies them. Everything else is a
**convention**, not a guarantee — a `ManagedBy=terraform` tag can be stale or hand-applied. Report
the tag as read and label the conclusion as inferred.

### Step 3 — CDK is CloudFormation underneath

A CDK-managed cluster appears as a CloudFormation stack. If Step 1 succeeds and the stack name
looks CDK-generated, or a `aws:cdk:path` tag is present, report both facts: it is CloudFormation
at the API level and CDK at the authoring level.

### Step 4 — drift, where it is cheaply observable

```
CLI:
  aws cloudformation detect-stack-drift --stack-name <name> \
    --profile <p> --region <r>
  aws cloudformation describe-stack-resource-drifts --stack-name <name> \
    --profile <p> --region <r>
```

`detect-stack-drift` starts an asynchronous detection operation. It is a **read** in effect — it
does not modify resources — but it is a state-changing API call on the stack in that it creates a
detection record.

**Do not call it without saying so.** Prefer reading the results of a previous detection with
`describe-stack-resource-drifts` and reporting `drift_status: NOT_CHECKED` when none exists. If
drift detection is genuinely needed, surface the command for the customer to run.

Drift matters for a specific downstream reason worth stating: **a resize changes the node type and
count out of band.** After a migration, an IaC definition that still names the old shape disagrees
with reality, and the next apply may try to resize it back. That makes drift a migration
prerequisite, which is why `redshift-migration-check` scores `not_managed_as_code`.

## Output Schema

```yaml
iac:
  unavailable: false
  confidence: inferred                   # authoritative | inferred | unknown
  cloudformation:
    in_stack: true
    stack_name: prod-warehouse
    logical_id: RedshiftCluster
    resource_status: UPDATE_COMPLETE
  cdk_signals:
    present: false
    evidence: []
  terraform_signals:
    present: false
    evidence: []
  drift:
    status: NOT_CHECKED                  # IN_SYNC | DRIFTED | NOT_CHECKED | unavailable
    checked_at: null
    drifted_resource_count: null
  tags:
    - key: Environment
      value: production
  conclusion: "CloudFormation-managed per AWS-applied stack tags"
```

`confidence` is mandatory:

- **`authoritative`** — AWS-applied CloudFormation tags or a successful
  `describe-stack-resources`.
- **`inferred`** — convention tags only.
- **`unknown`** — no signal either way, or the calls were denied.

A `conclusion` string without a `confidence` value is the failure mode this schema exists to
prevent.

## Degradation

| Situation | Emit |
|---|---|
| `cloudformation:DescribeStackResources` denied | `cloudformation: {unavailable: true, reason: "..."}`, `confidence: unknown` |
| `ValidationError` from `describe-stack-resources` | `in_stack: false` — this is a real result, keep going to tags |
| `describe-tags` denied | `tags: {unavailable: true, reason: "..."}`, `confidence: unknown` |
| No signal at all, calls succeeded | `confidence: unknown`, `conclusion: "no IaC signal found; not evidence of absence"` |
| Drift never detected | `drift.status: NOT_CHECKED` — **never `IN_SYNC`** |

The last row is the important one. `IN_SYNC` asserts a check happened. `NOT_CHECKED` is the honest
value and costs nothing.

## Edge cases

- **Absence of a signal is not absence of IaC.** Terraform leaves no mandatory trace. The correct
  output is `confidence: unknown` plus a note that the question should be asked, not
  `managed: false`.
- **The downstream skill treats UNKNOWN as unmanaged for scoring**, because the migration risk is
  the same either way. That is `redshift-migration-check`'s decision, not a licence for this module
  to assert it.
- **Stale convention tags.** A `ManagedBy=terraform` tag on a cluster later modified by hand is
  worse than no tag. Report the tag; do not conclude the environment is in sync from it.
- **`detect-stack-drift` is asynchronous and creates a detection record.** Prefer reading existing
  results. Surface the command rather than calling it, and say which you did.
- **Serverless namespaces and workgroups are separate resources** and can be managed differently.
  Check both ARNs; report per resource rather than collapsing them.
- **Multiple stacks.** A cluster in one stack with its parameter group or subnet group in another
  is common. Report each resource's stack, not just the cluster's.
- **This module needs no system views**, so it behaves identically on all three tiers.

## Reference links

- [DescribeStackResources](https://docs.aws.amazon.com/AWSCloudFormation/latest/APIReference/API_DescribeStackResources.html) — resolving a physical resource ID to its stack
- [DetectStackDrift](https://docs.aws.amazon.com/AWSCloudFormation/latest/APIReference/API_DetectStackDrift.html) — asynchronous detection semantics and the separate call to read results
- [Tagging resources in Amazon Redshift](https://docs.aws.amazon.com/redshift/latest/mgmt/amazon-redshift-tagging.html) — tag reads for clusters and serverless resources
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — a resize changes node type and count, which is what puts an IaC definition out of sync
