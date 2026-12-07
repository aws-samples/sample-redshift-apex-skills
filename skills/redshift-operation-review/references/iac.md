# Area: Infrastructure as code

## What this area settles

**Whether the environment can be rebuilt and whether its definition matches reality.** Stack
membership, IaC tooling signals, drift, and change-control posture.

This is the most **inferential** area in the skill. There is no API that answers "is this managed by
Terraform". Rate what you observed, and where you observed nothing, rate **UNKNOWN** rather than
`false`. Absence of a signal is not evidence of absence.

Needs SQL: **no**. Tier required: **any**.

## Detection

Read the facts from the `iac` module in `redshift-recon` rather than re-querying. That module reports
CloudFormation stack membership, CDK and Terraform tag signals, drift status, and — importantly — a
`confidence` value of `authoritative`, `inferred`, or `unknown`.

**Rate against the `confidence` value, not just the conclusion.** A conclusion of
"Terraform-managed" with `confidence: inferred` from a single convention tag does not support a
GREEN.

### Step 1 — CloudFormation stack membership

```
CLI:
  aws cloudformation describe-stack-resources \
    --physical-resource-id <cluster-id> --profile <p> --region <r>
```

A `ValidationError` means not in a CloudFormation stack. That is a real result and **not** proof of
no IaC.

### Step 2 — tags

```
CLI (provisioned):
  aws redshift describe-tags --resource-name <cluster-arn> --profile <p> --region <r>
CLI (serverless):
  aws redshift-serverless list-tags-for-resource \
    --resource-arn <workgroup-arn> --profile <p> --region <r>
```

`aws:cloudformation:stack-name` and `aws:cdk:path` are applied by AWS and are **authoritative**.
`ManagedBy=terraform` is a **convention** and can be stale or hand-applied.

### Step 3 — drift, read rather than triggered

```
CLI:
  aws cloudformation describe-stack-resource-drifts --stack-name <name> \
    --profile <p> --region <r>
```

`detect-stack-drift` starts an asynchronous detection and creates a detection record on the stack.
**Prefer reading the results of a previous detection.** When none exists, the status is
`NOT_CHECKED` — never `IN_SYNC`, which asserts a check that did not happen. If detection is genuinely
needed, surface the command for the customer.

### Step 4 — the resize consequence

Worth stating because it is the operational reason this area exists rather than being a tidiness
concern: **a resize changes the node type and node count out of band.** After a migration an IaC
definition still naming the old shape disagrees with reality, and the next apply may try to resize
it back.

That makes IaC currency a **migration prerequisite**, which is why `redshift-migration-check` scores
`not_managed_as_code`. Cite it rather than re-scoring.

### Step 5 — serverless has two resources

A serverless deployment is a **namespace** and a **workgroup**, and they can be managed differently
— one in code, one by hand. Check both ARNs and rate per resource rather than collapsing them.

## Rating criteria

| Observation | Rating | Why |
|---|---|---|
| In a CloudFormation stack, drift `IN_SYNC` from a recent detection | GREEN | Rebuildable and current |
| In a stack (or CDK), drift `NOT_CHECKED`, no manual-change evidence | GREEN | Managed; drift unverified is a Gap note, not a downgrade |
| Authoritative IaC signal, drift `DRIFTED` | AMBER | The definition no longer matches reality |
| Terraform convention tags only, `confidence: inferred` | AMBER | Probably managed; unverifiable from the API |
| Serverless namespace in code, workgroup not (or the reverse) | AMBER | Partial coverage; the unmanaged half is not rebuildable |
| No IaC signal, and the customer confirms the cluster was built by hand | RED | Not rebuildable; every change is manual |
| No IaC signal and the question was not asked | **UNKNOWN** | Absence of a signal is not evidence of absence |
| `cloudformation:DescribeStackResources` or `describe-tags` denied | **UNKNOWN** | Not GREEN, and not RED either |
| Drift never detected and no other signal | **UNKNOWN** for currency | `NOT_CHECKED` is the honest value |

The UNKNOWN rows matter more here than anywhere else in the skill. This area's detection is
inferential by nature, and the temptation to convert "no tag found" into "not managed as code" is the
specific error to avoid.

Note the asymmetry with `redshift-migration-check`: **that** skill scores UNKNOWN as unmanaged,
because the migration risk is identical either way. This skill does not, because a rating is a claim
about the customer's practice. Both are correct for their purpose.

## Recommendations for RED and AMBER

**Ask the question** before recommending anything. "Is this environment managed by Terraform, CDK,
or CloudFormation?" resolves most UNKNOWNs at zero cost, and it is a better first action than any
tooling change.

**Reconcile drift** when `DRIFTED`. The definition and reality disagree, and the next apply will pick
one. Which one it picks is the risk.

**Import the resource** into an existing stack or module when it is unmanaged but the rest of the
estate is not, so the two do not diverge further.

**Update the definition after a resize.** Position this **before** the production move in a migration
plan, not after — the point is that the next apply does not undo the migration.

**Tag deliberately** if convention tags are the only signal, so the next reviewer is not guessing.

`detect-stack-drift` creates a detection record. Importing a resource changes stack state. Both are
customer-run.

## Edge cases

- **`ValidationError` is a real answer** to the CloudFormation question and not an error to swallow.
  Record it and continue to tags.
- **CDK is CloudFormation underneath.** Report both facts: CloudFormation at the API level, CDK at
  the authoring level.
- **Stale convention tags** are worse than none. A `ManagedBy=terraform` tag on a hand-modified
  cluster invites a false GREEN.
- **Multiple stacks.** A cluster in one stack with its parameter group or subnet group in another is
  common. Rate coverage across the related resources, not just the cluster.
- **Drift detection has cost and latency.** Do not trigger it silently as part of a read-only review.
- **This area needs no system views**, so it rates identically on all three tiers.

## Findings output

| # | Area | Finding | Rating | Recommendation |
|---|------|---------|--------|----------------|
| 1 | Infrastructure as code | Cluster is in stack `prod-warehouse`; drift `NOT_CHECKED` | GREEN | Run drift detection to confirm currency; noted as a Gap, not a downgrade |
| 2 | Infrastructure as code | Serverless namespace is in a CDK stack; the workgroup carries no IaC signal | AMBER | Bring the workgroup under the same stack |
| 3 | Infrastructure as code | No IaC signal found and the question was not put to the customer | UNKNOWN | Ask which tool manages this environment |

## Reference links

- [DescribeStackResources](https://docs.aws.amazon.com/AWSCloudFormation/latest/APIReference/API_DescribeStackResources.html) — resolving a physical resource ID to its stack
- [DetectStackDrift](https://docs.aws.amazon.com/AWSCloudFormation/latest/APIReference/API_DetectStackDrift.html) — asynchronous detection and the separate call to read results
- [Tagging resources in Amazon Redshift](https://docs.aws.amazon.com/redshift/latest/mgmt/amazon-redshift-tagging.html) — tag reads for clusters and serverless resources
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — a resize changes node type and count, which is what puts an IaC definition out of sync
- [Amazon Redshift Construct Library](https://docs.aws.amazon.com/cdk/api/v2/docs/aws-redshift-alpha-readme.html) — CDK resize guidance: resize via CDK so the change is registered in the CloudFormation template
