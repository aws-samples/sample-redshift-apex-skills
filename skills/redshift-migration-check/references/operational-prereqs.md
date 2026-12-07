# Area: Operational prerequisites

## What this area settles

**Whether the customer can recover if the move goes wrong.** The smallest deduction cap in the
skill (5) and the most consequential in practice: a migration without a rollback position is a
one-way door, and DC2-to-RA3 and provisioned-to-serverless are both hard to reverse.

Three checks only. They are cheap, and each one is a question the customer will wish they had
answered.

Needs SQL: **no**. Tier required: any.

## Detection

### Step 1 — a recent snapshot exists

```
MCP:  the Redshift MCP server reports snapshot state
CLI fallback (provisioned):
  aws redshift describe-cluster-snapshots --cluster-identifier <id> \
    --snapshot-type manual --profile <p> --region <r> \
    --query 'reverse(sort_by(Snapshots,&SnapshotCreateTime))[:5].{Id:SnapshotIdentifier,Created:SnapshotCreateTime,Status:Status,Size:TotalBackupSizeInMegaBytes}'
CLI fallback (serverless):
  aws redshift-serverless list-snapshots --namespace-name <ns> \
    --profile <p> --region <r>
```

Two different bars apply, and conflating them understates the requirement:

- **The rollback bar** — any recent, `available` snapshot is enough to restore from if the move
  fails.
- **The classic-resize-to-RG/RA3 bar** — a **manual snapshot no more than 10 hours old** must
  exist before the resize is initiated, and **that snapshot must not be used for a table restore
  or any other purpose** during the resize. Miss this and the resize still runs but loses the
  read/write availability benefit, degrading to standard classic behaviour.

So when the chosen path is classic resize to an RG or RA3 target, "there is a snapshot from last
week" does not satisfy the prerequisite. Check the age.

One more interaction worth surfacing: **elastic resize takes a snapshot first.** If automated
snapshots are disabled the backup step takes longer, and if a snapshot operation is already in
progress the resize can fail when that snapshot does not complete within a few minutes. Recommend
taking a manual snapshot before starting, or enabling automated snapshots.

Check retention too — an automated snapshot retention period of 1 day gives a very short window
to notice a problem and roll back.

### Step 2 — the environment is managed as code

```
CLI:
  aws cloudformation describe-stack-resources --physical-resource-id <cluster-id> \
    --profile <p> --region <r>
```

A `ValidationError` means the cluster is not in a CloudFormation stack. That is not proof of no
IaC — Terraform and CDK-synthesised stacks look different — so ask rather than concluding. Tags
are a useful signal: `aws:cloudformation:stack-name`, or a Terraform-convention tag.

Why this matters for a migration specifically: **the resize changes the cluster's node type and
count out of band.** If the environment is managed as code, the definition now disagrees with
reality, and the next apply may attempt to resize it back. Recommend updating the definition as a
step in the plan, positioned **before** the production move, not after.

When IaC status cannot be determined, report UNKNOWN and score it as unmanaged — the risk is the
same either way, and the customer can correct the record.

### Step 3 — a rollback plan exists

This is not discoverable by API. It is a question, and the report should ask it explicitly rather
than scoring silence as compliance.

What a rollback plan has to answer:

- **Where is the point of no return?** For snapshot-restore, cutover. For classic resize to RG or
  RA3, **the resize cannot be cancelled** — for other targets it can be cancelled before the
  final stage. For elastic resize, it cannot be cancelled, though rollback happens automatically
  in most failure cases.
- **What restores the old state?** Restoring the pre-migration snapshot into a new cluster of the
  original node type. Confirm the original node type is still orderable in the Region — if the
  source family is being retired, the rollback target may not be available, and that reframes the
  whole risk.
- **How does traffic get back?** If the endpoint is pinned by DNS, restoring produces a new
  endpoint. Renaming or a CNAME cutover is a step, and it belongs in the plan.
- **What is the data-loss window?** For snapshot-restore, everything written after the snapshot
  unless it was copied across. Name it in time, not in adjectives.

## Scoring

**Counting unit: binary per prerequisite.** Deduction cap: 5. Rules from
[`report-generation.md`](report-generation.md):

| Condition | Deduction |
|---|---|
| No recent snapshot | 2 |
| Not managed as code | 2 |
| No rollback plan | 2 |

The cap is 5, so all three firing is 5 rather than 6. Show the raw subtotal alongside the capped
value in the Master Finding List, as the format requires.

**None of these is a hard blocker.** They are cheap to fix and the fix belongs in the plan's
prerequisite steps. A missing snapshot is not a reason to refuse the assessment; it is a reason
the first plan step is "take a manual snapshot".

**Required IAM permissions missing is a different thing entirely.** That is hard blocker #7, and
it stops the assessment in Step 0 Action 4 with **no partial score** — because an area that could
not be assessed is not the same as an area that passed. Do not score it here.

## Edge cases

- **A snapshot exists but its status is not `available`.** In progress or failed is not a rollback
  position. Check `Status`, not just existence.
- **Serverless namespaces use `list-snapshots` under `redshift-serverless`**, and recovery points
  are a separate concept from snapshots. Both matter for a serverless source; name which one you
  read.
- **Cross-Region snapshot copy** widens the rollback options and is worth reporting as an
  informational finding when present.
- **The customer says a rollback plan exists but will not share it.** Record that it was asserted
  and not verified. Do not score it as present, and do not score it as absent. This is a Gap.
- **Multi-AZ source.** Cannot be paused or resumed, and cannot be relocated to another
  Availability Zone — Redshift determines relocation. That narrows the mitigation options
  available mid-migration.
- **Automated snapshots disabled.** Common on clusters treated as rebuildable. It makes the
  elastic-resize snapshot step slower and removes the cheap rollback position. Worth stating even
  when a manual snapshot exists.

## Findings output

| # | Category | Finding | Counting Unit | Severity | Pts | Rule Applied |
|---|---|---|---|---|---|---|
| 1 | Operational prerequisites | Most recent manual snapshot is 6 days old; classic resize to RG requires one under 10 hours | binary | MEDIUM | 2 | `no_recent_snapshot` |
| 2 | Operational prerequisites | Cluster is not in a CloudFormation stack and no IaC tags found; status asked, not confirmed | binary | MEDIUM | 2 | `not_managed_as_code` |
| 3 | Operational prerequisites | No rollback plan supplied; classic resize to RG cannot be cancelled once started | binary | HIGH | 2 (capped) | `no_rollback_plan` |

## Reference links

- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — the classic-resize-to-RG/RA3 checklist including the 10-hour manual snapshot requirement and the restriction on reusing that snapshot; elastic resize takes a snapshot first and can fail if one is already in progress; cancellation semantics per path; the snapshot, restore, and resize procedure
- [Amazon Redshift snapshots and backups](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-snapshots.html) — snapshot types, retention, and cross-Region copy
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — Multi-AZ cannot be paused, resumed, or manually relocated
