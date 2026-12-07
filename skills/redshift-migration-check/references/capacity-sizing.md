# Area: Capacity sizing

## What this area settles

**Whether the named target can hold the data and carry the compute.** Three dimensions:
storage headroom, compute shape, and — for a serverless target — the RPU range. An unresolved
dimension is a finding in its own right, because "we will size it later" is how a migration
becomes a rollback.

This area does **not** predict performance. Nothing here licenses a claim like "30% faster".
Measured comparison is [Redshift Test Drive](https://aws.amazon.com/blogs/big-data/find-the-best-amazon-redshift-configuration-for-your-workload-using-redshift-test-drive/)'s
job, and a validation step naming it is mandatory in the migration plan.

Needs SQL: **yes** for current data size. Tier required: any for the API path; `SVV_TABLE_INFO`
needs `full` or `sys-only`.

## Detection

### Step 1 — ask AWS which target configurations are valid, with disk utilization

```
MCP:  not covered — use the CLI
CLI:
  aws redshift describe-node-configuration-options \
    --cluster-identifier <id> --action-type resize-cluster \
    --profile <p> --region <r>
```

Each returned option carries a recommended node type, node count, and **estimated disk
utilization**. This is the primary evidence for this area. Put the output verbatim in the
report's Evidence section under "Target Configuration Options" — the customer needs to see that
the sizing came from AWS, not from the agent.

If the customer has named a target that does not appear in this list, that is the finding.

### Step 2 — establish current data size

```sql
SELECT
    sum(size)                        AS total_blocks_1mb,
    sum(size) / 1024.0               AS approx_gb,
    sum(size) / 1024.0 / 1024.0      AS approx_tb,
    count(*)                         AS table_count
FROM svv_table_info;
```

`svv_table_info` is superuser-visible only, and is **unavailable on a Multi-AZ source**
(`sys-strict` tier: `SYS_*` only). When it cannot be read, fall back to snapshot size, and if
that is also unavailable emit the storage dimension as unresolved rather than guessing.

### Step 3 — for RG or RA3 targets, check against documented managed storage limits

RG and RA3 separate compute from storage, but managed storage is still bounded — per node and
per cluster.

RG specifications, from
[Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-clusters.html):

| Node type | vCPU | RAM (GiB) | Default slices/node | Managed storage limit per node | Node range **at create** | Max nodes **after elastic resize** | Total managed storage capacity |
|---|---|---|---|---|---|---|---|
| rg.large (multi-node) | 2 | 16 | 2 | 8 TB | 2-16 | 16 | 128 TB |
| rg.xlarge (multi-node) | 4 | 32 | 2 | 32 TB | 2-16 | **32** | 1024 TB |
| rg.4xlarge | 16 | 128 | 8 | 128 TB | 2-32 | **64** | 8192 TB |
| rg.12xlarge | 48 | 384 | 16 | 128 TB | 2-128 | 128 | 16,384 TB |

RA3, from the same page:

| Node type | vCPU | RAM (GiB) | Default slices/node | Managed storage limit per node | Node range **at create** | Max nodes **after elastic resize** | Total managed storage capacity |
|---|---|---|---|---|---|---|---|
| ra3.large (single-node) | 2 | 16 | 2 | 1 TB | 1 | — | 1 TB |
| ra3.large (multi-node) | 2 | 16 | 2 | 8 TB | 2-16 | 16 | 128 TB |
| ra3.xlplus (single-node) | 4 | 32 | 2 | 4 TB | 1 | — | 4 TB |
| ra3.xlplus (multi-node) | 4 | 32 | 2 | 32 TB | 2-16 | **32** | 1024 TB |
| ra3.4xlarge | 12 | 96 | 4 | 128 TB | 2-32 | **64** | 8192 TB |
| ra3.16xlarge | 48 | 384 | 16 | 128 TB | 2-128 | 128 | 16,384 TB |

DC2, for the source side of the comparison:

| Node type | vCPU | RAM (GiB) | Default slices/node | Storage per node | Node range | Total capacity |
|---|---|---|---|---|---|---|
| dc2.large | 2 | 15 | 2 | 160 GB NVMe-SSD | 1-32 | 5.12 TB |
| dc2.8xlarge | 32 | 244 | 16 | 2.56 TB NVMe-SSD | 2-128 | 326 TB |

**"Node range at create" and the elastic-resize maximum are different numbers, and confusing them
sizes the target wrong.** `rg.xlarge` and `ra3.xlplus` can be *created* with up to 16 nodes but
elastic-resized to 32; `rg.4xlarge` and `ra3.4xlarge` create up to 32 and elastic-resize to 64. So a
target that appears to be at its ceiling at create time may still have headroom, and a sizing plan
that assumes the create range is the hard limit understates what is reachable.

**Managed storage limits are hard limits.** Total managed storage capacity is simply the maximum node
count times the per-node limit — it is not a separate, larger allowance.

**`ra3.large` and `ra3.xlplus` single-node clusters can only go multi-node via classic resize.**
Elastic resize does not handle it. Cross-reference [`resize-path.md`](resize-path.md) rather than
scoring it here.

**Two shapes have identical headline specs but are not interchangeable:** `rg.12xlarge` and
`ra3.16xlarge` are both 48 vCPU / 384 GiB / 16 slices / 2-128 nodes / 16,384 TB. Do not present a
move between them as a capacity change — the difference is elsewhere, including the Spectrum
execution model and the cursor ceiling. See
[`feature-compatibility.md`](feature-compatibility.md).

**`ra3.4xlarge` is 12 vCPU / 96 GiB, not 16 / 128.** `rg.4xlarge` is the 16 / 128 shape. The names
match but the specs do not, so an RA3-to-RG move at the same size label is a compute *increase* per
node.

The account's quota in the selected Region may restrict the node count further than the node
range implies. Check
[Quotas and limits](https://docs.aws.amazon.com/redshift/latest/mgmt/amazon-redshift-limits.html)
rather than assuming the documented maximum is available.

### Step 4 — project utilization, not just current size

Two adjustments to the current figure, both easy to miss:

1. **Classic resize can increase used storage** even at the same node count, because the
   cluster gains data slices. Do not compute headroom from the source's current utilization as
   if it carried over unchanged.
2. **Growth.** Establish the trend. If load history is available, use it; if not, say the
   projection is based on current size only, and state that.

State the arithmetic:

> Current data 8.7 TB against an `rg.large` 2-node target capacity of 16 TB (2 nodes x 8 TB
> per node) = 54% projected utilization.

### Step 5 — for a serverless target, establish the RPU range

```
MCP:  the Redshift MCP server reports workgroup configuration
CLI fallback:
  aws redshift-serverless get-workgroup --workgroup-name <name> \
    --profile <p> --region <r> --query 'workgroup.{Base:baseCapacity,Max:maxCapacity}'
```

Base capacity sets the starting RPU; max capacity caps scaling. **An unset `maxCapacity` is a
cost exposure, not a migration blocker** — scored, never capped.

Also confirm the subnet configuration can carry a serverless workgroup at all: **two
Availability Zones without Enhanced VPC Routing, three with it**. A subnet group that does not
meet this is a genuine blocker for a provisioned-to-serverless move, not a sizing note.

## Scoring

**Counting unit: each sizing dimension that is unresolved or out of range.** Dimensions are
storage headroom, compute shape, and RPU range (serverless target only). Deduction cap: 20.
The deduction rules live in [`report-generation.md`](report-generation.md); do not restate them.

Two interactions to get right:

- **`storage_would_exceed_target_capacity` is both a 10-point deduction and hard blocker #3.**
  Score it once here and set the blocker flag. Do not also score it under feature
  compatibility.
- **A lower headline vCPU or memory figure on the target is not a finding.** RG and RA3
  separate compute from storage and RG is Graviton-based, so a straight core-count comparison
  does not predict throughput. Do not deduct for it, and do not reassure the customer that it
  is fine either. Test Drive settles it.

## Edge cases

- **No target named.** The customer asking "should we move to RA3?" without a shape is the
  common case. Run Step 1, present the returned options, and score
  `target_shape_not_determined` — do not silently pick the cheapest or the same-size option.
- **Multi-AZ source.** `SVV_TABLE_INFO` is unavailable. Use snapshot size. Also note Multi-AZ
  requires two or more nodes per Availability Zone and a subnet group spanning three or more
  Availability Zones, so single-node targets are invalid there.
- **`describe-node-configuration-options` returns nothing.** UNKNOWN, not "no valid target".
  Report which, and say that IAM permissions or cluster status are the usual causes.
- **Serverless source, provisioned target.** RPU does not map to a node count. Size from
  observed `SYS_SERVERLESS_USAGE` consumption and state that the mapping is inferred, not
  documented.
- **Spectrum-heavy workloads on an RG target.** RG runs the integrated data lake query engine
  on the cluster's compute nodes rather than a separate Spectrum fleet, so a Spectrum-heavy
  workload may need more nodes or a larger node type than the storage math alone suggests.
  Cross-reference `feature-compatibility.md`.

## Findings output

| # | Category | Finding | Counting Unit | Severity | Pts | Rule Applied |
|---|---|---|---|---|---|---|
| 1 | Capacity sizing | No target shape named and `describe-node-configuration-options` unread | dimension | HIGH | 10 | `target_shape_not_determined` |
| 2 | Capacity sizing | Projected utilization 8.7 TB / 16 TB = 54%, within range | dimension | LOW | 0 | no rule fired |
| 3 | Capacity sizing | Serverless target has `maxCapacity` unset, leaving scaling uncapped | dimension | MEDIUM | 3 | `serverless_target and max_rpu_unset` |

## Reference links

- [Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-clusters.html) — node type details: vCPU, RAM, slices, managed storage limit per node, node range, total managed storage capacity
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — `describe-node-configuration-options --action-type resize-cluster` returns disk utilization per option; storage growth after classic resize; 2 PB classic-resize ceiling
- [STV_NODE_STORAGE_CAPACITY](https://docs.aws.amazon.com/redshift/latest/dg/r_STV_NODE_STORAGE_CAPACITY.html) — for RG and RA3 the reported capacity equals the total managed storage quota for the cluster (note: `STV_` is provisioned single-AZ only)
- [Considerations when using Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-usage-considerations.html) — Availability Zone requirements (two without Enhanced VPC Routing, three with), cursor result-set ceiling
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — node and subnet minimums, `SVV_` unavailability
- [Redshift Test Drive](https://aws.amazon.com/blogs/big-data/find-the-best-amazon-redshift-configuration-for-your-workload-using-redshift-test-drive/) — the only supported way to compare configurations with measurement
