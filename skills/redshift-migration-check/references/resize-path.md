# Area: Resize path

## What this area settles

**Which mechanism moves the data, and what downtime shape that implies.** Three paths exist —
elastic resize, classic resize, and snapshot-restore — and they are not interchangeable. The
path is determined by the source node type, the source node count, and the target shape, not
by preference. This area establishes which paths are actually available and what each costs in
availability.

It does **not** decide whether the target is valid (that is `target-validity.md`) or whether
the target is big enough (that is `capacity-sizing.md`).

Needs SQL: **no** for path determination, **yes** for the 2 PB classic-resize precondition.
Tier required: any.

## Detection

### Step 1 — enumerate the configurations the API will actually accept

Do not reason about eligibility from node types alone. Ask AWS.

```
MCP:  not covered — use the CLI
CLI:
  aws redshift describe-node-configuration-options \
    --cluster-identifier <id> --action-type resize-cluster \
    --profile <p> --region <r>
```

This returns an option list with recommended node types, node counts, and **estimated disk
utilization for each option**. It is the authoritative answer to "can we resize to X" and it
also feeds `capacity-sizing.md`. Record it verbatim into the report's Evidence section.

An empty or error response is not "no path" — it is UNKNOWN. Report which.

### Step 2 — determine elastic resize eligibility

Elastic resize is the fastest path (typically around ten minutes) and is the first choice when
available. It is constrained four ways.

**a. Source node type must be on the eligible list.** Per the
[ResizeCluster API reference](https://docs.aws.amazon.com/redshift/latest/APIReference/API_ResizeCluster.html):
`dc2.large`, `dc2.8xlarge`, `rg.large`, `rg.xlarge`, `rg.4xlarge`, `rg.12xlarge`, `ra3.large`,
`ra3.xlplus`, `ra3.4xlarge`, `ra3.16xlarge`.

**`ds2.xlarge` and `ds2.8xlarge` are absent from this list, and absent from the growth/reduction
table in the Management Guide.** Two authoritative pages omit DS2.

**Why they omit it: DS2 is no longer available.** The Node type details section of
[Amazon Redshift provisioned
clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-clusters.html) states that
dense storage (DS2) node types are no longer available, and DS2 has no specification row there at
all. The omission from the eligible list is consistent with a family that can no longer be
provisioned — it is not evidence that elastic resize refuses an existing DS2 cluster.

> **要検証 — a recorded contradiction, not an unread page.** The
> [`aws_cdk.aws_redshift_alpha` README](https://docs.aws.amazon.com/cdk/api/v2/docs/aws-redshift-alpha-readme.html)
> does list `ds2.xlarge` and `ds2.8xlarge` as elastic-resize eligible. Given that DS2 is no longer
> available, the likeliest explanation is that the CDK alpha module documents a state that predates
> the family's withdrawal — but **that is an inference, and this file does not ship inferences as
> facts.**
>
> Treat a DS2 source as **elastic path UNKNOWN** and settle it with
> `describe-node-configuration-options` against the actual cluster (Step 1). That call returns what
> Redshift itself considers reachable *for this cluster today*, which is the only authority that
> matters for a customer who already has a DS2 cluster running.
>
> Do not assert "DS2 has no elastic path" from this file, and do not assume it has one.

The practical consequence for a DS2 customer is worth stating in the report regardless of which way
the elastic question resolves: **there is no DS2 target to resize *to*.** Any move off DS2 is a
node-family change, and any capacity problem on the existing cluster cannot be solved by adding DS2
nodes of the same type.

**b. Growth and reduction limits.** Elastic resize caps how far the node count can move in one
operation. Exceeding the cap forces classic resize.

| Original node type | Growth limit | Reduction limit |
|---|---|---|
| rg.12xlarge | 4x | to one quarter |
| rg.4xlarge | 4x | to one quarter |
| rg.xlarge | 2x | to one half |
| rg.large | 2x | to one half |
| ra3.16xlarge | 4x | to one quarter |
| ra3.4xlarge | 4x | to one quarter |
| ra3.xlplus | 2x | to one quarter |
| ra3.large | 2x | to one half |
| dc2.8xlarge | 2x | to one half |
| dc2.large | 2x | to one half |

The limits are based on the original node type and the node count in the original cluster **or
its last classic resize** — not the current count if it has been elastically resized since.

**c. Single-node sources have no elastic path.** Elastic resize does not support single-node
clusters. Classic resize handles switching *to or from* single-node in either direction.

**d. Platform.** Elastic resize is available only for clusters on the EC2-VPC platform.

One further constraint on RG/RA3 sources: removing nodes is sometimes rejected by elastic
resize — for example when a 2:1 node-count upgrade would put slices per node at 32. Step 1
settles it; do not predict it.

### Step 3 — if the target is RG or RA3, check the classic-resize preconditions

Classic resize to an RG or RA3 target gets an enhanced path: the source restarts briefly, then
serves **reads and writes** while migration continues in the background. That benefit is
conditional. All four must hold:

1. **Data size below 2 PB.**

   ```sql
   SELECT sum(size) AS total_blocks_1mb,
          sum(size) / 1024.0 / 1024.0 AS approx_tb
   FROM svv_table_info;
   ```

   `svv_table_info` is visible only to superusers, and is **unavailable on Multi-AZ**
   (`sys-strict`). If you cannot read it, take a snapshot and check its size instead, or report
   this precondition UNKNOWN.

2. **A manual snapshot no more than 10 hours old** exists before the resize is initiated.
3. **That snapshot is not used for a table restore or any other purpose** during the resize.
4. **The cluster is in a VPC.**

When the checklist is not met, the resize still runs but loses the read/write availability
benefit — it degrades to the standard classic behaviour, which can take **days or weeks** on a
large dataset.

### Step 4 — establish the snapshot-restore fallback

When elastic resize is unavailable and the workload needs near-constant write access, the
documented approach is snapshot, restore into a new cluster, then resize the target. The cost
is explicit: **data written to the source after the snapshot must be copied to the target
manually**, and depending on how long the copy takes this may need to be repeated before
cutover.

This path is only infeasible if snapshots themselves are unavailable. If neither elastic,
classic, nor snapshot-restore is available, that is **hard blocker #6 (no resize path)**.

## Path comparison

| Property | Elastic | Classic | Snapshot-restore |
|---|---|---|---|
| Typical duration | ~10 minutes | minutes to weeks by data size and target | snapshot + restore + manual delta |
| Availability during | brief unavailability, then read/write | RG/RA3 target: read/write after restart. Other targets: **read-only** throughout | source stays writable; target catches up |
| System log data | **retained** | **not retained** | not retained |
| Sessions and queries | retained only if node type is unchanged | dropped | dropped |
| Cancellable | no | yes, except to RG/RA3 | n/a |
| `BACKUP NO` relations | included in snapshot for RG/RA3; DC2 supports no-backup tables | **not retained** when target is not RG/RA3 | not retained |

Two consequences worth surfacing as findings rather than footnotes:

- **Classic resize does not retain system tables.** Query history, and therefore the baseline
  the customer would compare against after the move, is lost. If post-migration comparison
  matters, snapshot the relevant `SYS_*` output before starting.
- **Used storage can increase after a classic resize**, even when the node count is unchanged,
  because the cluster gains data slices. This is normal system behaviour, and it means the
  storage headroom calculation in `capacity-sizing.md` must not be run against the source's
  current utilization alone.

## Capability loss that depends on the path

This is the one place where the resize path determines whether a capability survives, so it
cannot be assessed in `feature-compatibility.md` alone.

**Concurrency Scaling on a >32-node cluster moving to `rg.12xlarge`:**

| Path | Outcome |
|---|---|
| Elastic resize | Concurrency Scaling **retained** |
| Snapshot-restore | Concurrency Scaling **retained** |
| Classic resize | Concurrency Scaling **lost** |

Freshly created `rg.12xlarge` clusters with more than 32 nodes also do not support Concurrency
Scaling. If the workload depends on Concurrency Scaling and the only available path is classic
resize, this is a **blocking capability gap** — score it in Category 1 (feature
compatibility) and set hard blocker #4. Do not score it here as well.

## Scoring

**Counting unit: binary per path property.** This area is the SCORING HOME for downtime-shape
findings. Deduction cap: 15. Rules are in
[`report-generation.md`](report-generation.md) — do not restate them here.

The one rule worth repeating because it is easy to get backwards: **elastic resize being
unavailable is NOT a hard blocker.** A longer-downtime path still exists. It is scored, not
capped.

## Edge cases

- **Target is a legacy node type.** Resizing from RG or RA3 *to* DC2 fails validation and will
  not complete, for both elastic and classic. That is `target-validity.md`'s call and hard
  blocker #2 — not a path finding.
- **Elastic resize takes a snapshot first.** If automated snapshots are disabled the backup
  step takes longer, and if a snapshot operation is already in progress the resize can fail
  when that snapshot does not complete within a few minutes. Surface this as an
  operational prerequisite, not a path defect.
- **Interleaved sort keys on a DC2.large to RA3.large move** are automatically converted to
  compound sort keys. That is a data-readiness and feature-compatibility finding — see
  `data-readiness.md`.
- **Multi-AZ sources cannot be paused**, and a paused or resizing cluster fails pre-flight
  before this area runs.
- **Datasharing producers.** Elastic resize drops consumer connections while cluster metadata
  migrates, and classic resize closes them at restart. Name the consumer impact when the source
  is a producer.

## Findings output

| # | Category | Finding | Counting Unit | Severity | Pts | Rule Applied |
|---|---|---|---|---|---|---|
| 1 | Resize path | Source is single-node, so elastic resize is unavailable; path is classic resize | binary | MEDIUM | 3 | `source_is_single_node` |
| 2 | Resize path | Continuous writes with a snapshot-restore path require a manual post-snapshot delta copy | binary | HIGH | 4 | `continuous_writes and path_is_snapshot_restore` |
| 3 | Resize path | Classic resize does not retain system tables; pre-move `SYS_*` baseline will be lost | binary | LOW | 0 | informational, no rule |

## Reference links

- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — elastic growth/reduction limits, EC2-VPC restriction, classic resize checklist and 2 PB limit, elastic-vs-classic behaviour table, snapshot-restore-and-resize procedure, legacy node type validation failure, post-resize storage growth
- [ResizeCluster API reference](https://docs.aws.amazon.com/redshift/latest/APIReference/API_ResizeCluster.html) — the authoritative list of elastic-resize eligible node types
- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) — Concurrency Scaling eligibility on >32-node rg.12xlarge by path; RG/RA3 node-count change guidance
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — Multi-AZ cannot be paused; `SVV_` unavailable
- [How do I choose the right cluster size and scaling strategy](https://repost.aws/knowledge-center/redshift-choose-cluster-size) — classic resize is the path for switching to or from a single-node cluster
