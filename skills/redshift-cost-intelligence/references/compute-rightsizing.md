# Dimension: Compute right-sizing

## What this dimension measures

**Whether the provisioned compute matches the work being done.** Node type, node count, and observed
utilization for provisioned clusters; base and max RPU against observed consumption for serverless.

The largest single source of Redshift waste, and the one with the most tempting shortcut — reading an
average and recommending a smaller cluster. That shortcut removes the headroom the peaks needed.

## Data collection

### Step 1 — the current shape

```
MCP:  the Redshift MCP server reports cluster configuration
CLI fallback (provisioned):
  aws redshift describe-clusters --cluster-identifier <id> \
    --profile <p> --region <r> \
    --query 'Clusters[0].{NodeType:NodeType,Nodes:NumberOfNodes,
             MultiAZ:MultiAZ,Status:ClusterStatus}'
CLI fallback (serverless):
  aws redshift-serverless get-workgroup --workgroup-name <name> \
    --profile <p> --region <r> \
    --query 'workgroup.{Base:baseCapacity,Max:maxCapacity}'
```

### Step 2 — measured spend, not modelled

```
CLI:
  aws ce get-cost-and-usage --time-period Start=<YYYY-MM-DD>,End=<YYYY-MM-DD> \
    --granularity MONTHLY --metrics UnblendedCost \
    --filter '{"Dimensions":{"Key":"SERVICE","Values":["Amazon Redshift"]}}' \
    --group-by Type=DIMENSION,Key=USAGE_TYPE \
    --profile <p> --region us-east-1
```

Cost Explorer is a **global** endpoint — use `us-east-1` regardless of the cluster's Region.

This figure is **measured**. Every other number in this dimension is modelled against it. If Cost
Explorer and CUR are both unavailable, say so in the report header and label every subsequent dollar
figure as an estimate.

### Step 3 — utilization, with peaks

```
CLI:
  aws cloudwatch get-metric-statistics --namespace AWS/Redshift \
    --metric-name CPUUtilization \
    --dimensions Name=ClusterIdentifier,Value=<id> \
    --start-time <ISO8601> --end-time <ISO8601> \
    --period 3600 --statistics Average Maximum \
    --profile <p> --region <r>
```

Metric names and dimensions confirmed against
[Performance data in Amazon Redshift](https://docs.aws.amazon.com/redshift/latest/mgmt/metrics-listing.html).
The `AWS/Redshift` metrics this dimension uses:

| Metric | Dimensions | Unit |
|---|---|---|
| `CPUUtilization` | `ClusterIdentifier`, or `ClusterIdentifier` + `NodeID` | Percent |
| `PercentageDiskSpaceUsed` | `ClusterIdentifier`, or + `NodeID` | Percent |
| `DatabaseConnections` | `ClusterIdentifier` | Count |
| `RedshiftManagedStorageTotalCapacity` | `ClusterIdentifier` | Megabytes |
| `ConcurrencyScalingSeconds` | `ClusterIdentifier` | Count |
| `HealthStatus` | `ClusterIdentifier` | 1 / 0 |

Two traps worth naming:

- **Cluster-level `CPUUtilization` aggregates the leader node with the compute nodes.** For a
  right-sizing judgment, read it per `NodeID` too — a leader-heavy workload looks like broad CPU
  pressure at cluster level, and downsizing compute will not fix it.
- **`QueriesCompletedPerSecond` and `QueryDuration` are reported in 5-minute intervals and are not
  supported on single-node clusters.** Absent datapoints there are expected, not a gap.

Still run `aws cloudwatch list-metrics` against the target first: what is published depends on the
shape and on which features are enabled. **Never report a metric as zero because a name returned no
datapoints** — distinguish "not published" from "published and zero".

Read `Average` **and** `Maximum`, and report both. Report `datapoints_returned` against expected — a
gap means the cluster was paused, did not exist, or CloudWatch retention aged the data out. Do not
average across a gap as if it were zero.

### Step 4 — corroborate with the workload

CPU alone does not establish that a cluster is oversized. A cluster at 20% CPU with heavy queueing has
a **WLM** problem, not a sizing problem, and downsizing it makes things worse.

Read queue time and concurrency from `redshift-recon`'s `workload` module before recommending any
reduction. If queue time exceeds 5% of elapsed, right-sizing down is not the recommendation — cite
`redshift-operation-review`'s workload management finding instead.

This requires `SYS:MONITOR`, or the workload figures describe one user.

## Waste calculation

Show every step. This is the dimension where a fabricated figure does the most damage.

```
Current:  2 x ra3.4xlarge
Price:    $3.26 /node/hour, us-east-1 on-demand, Pricing API, read 2026-08-19
Monthly:  2 x $3.26 x 730 = $4,759

Observed: CPU average 18.4%, maximum 96.2% over 30 days (718 of 720 datapoints)
          Queue time 4,182s of 22,900s elapsed = 18%

Finding:  Average utilization is low, but the maximum reaches 96% and queue time is 18%.
          Reducing node count is NOT indicated. The queueing is a workload-management
          finding, not a sizing finding.
Waste:    $0 attributable to this dimension.
```

The counter-example, where reduction **is** indicated:

```
Observed: CPU average 11.2%, maximum 31.0% over 30 days, queue time 0.4% of elapsed
Target:   1 x ra3.4xlarge = 1 x $3.26 x 730 = $2,380
Saving:   $4,759 - $2,380 = $2,379 /month

Caveat:   Month-end batch on the 1st reaches 31% on 2 nodes, which is 62% on 1.
          Within range. If the batch grows, headroom is gone.
```

**Prices above are illustrative placeholders.** Read the real price at runtime, and state the Region,
purchase model, source, and date, as
[`reporting-conventions.md`](reporting-conventions.md) requires.

### Serverless

Serverless bills RPU-seconds. Waste here is a `baseCapacity` set higher than the workload needs, not
idle time — serverless does not bill idle.

```sql
-- 7 days, because that is all this view retains. See the retention warning below.
SELECT min(start_time)          AS window_start,
       max(end_time)            AS window_end,
       sum(charged_seconds)     AS charged_seconds,
       sum(compute_seconds)     AS compute_seconds,
       avg(compute_capacity)    AS avg_rpu,
       max(compute_capacity)    AS peak_rpu
FROM sys_serverless_usage
WHERE start_time > dateadd(day, -7, getdate());
```

Columns verified against
[SYS_SERVERLESS_USAGE](https://docs.aws.amazon.com/redshift/latest/dg/SYS_SERVERLESS_USAGE.html):
`start_time`, `end_time`, `compute_seconds`, `compute_capacity`, `data_storage`,
`cross_region_transferred_data`, `charged_seconds`,
`charged_extra_compute_for_automatic_optimization_seconds`. Granularity is 1 minute.

**Three constraints on this view, each of which produces a wrong number if ignored:**

1. **Retention is 7 days.** A 30-day `WHERE` clause does not error — it returns 7 days of rows and
   `sum()` reports them as if they were the month. That understates spend by roughly four times.
   Query 7 days, state the window, and **extrapolate explicitly or not at all**. If the assessment
   window is 30 days, this dimension's serverless evidence is `confidence: medium` at best, because
   the measured period is shorter than the period being reported on.
2. **Superuser-only.** A non-superuser gets **zero rows, not an error**. Zero `charged_seconds` reads
   as a free workgroup. Establish the privilege or report `unavailable`.
3. **`compute_seconds` and `charged_seconds` are different numbers and either can be zero while the
   other is not.** `charged_seconds` is computed after transactions end, so it reads 0 while a
   transaction is still running. The reference is explicit that this is normal and that the data
   should be aggregated. **Bill against `charged_seconds`**; treat `compute_seconds` as consumption,
   not cost.

`charged_extra_compute_for_automatic_optimization_seconds` is billed separately for automatic
optimization work. Include it in the cost figure or state that it is excluded — silently dropping it
understates the bill.

## Scoring

**Counting unit: each right-sizing opportunity, one per resource.** Not per metric, not per node. A
two-node cluster that should be one node is **one** finding.

**Scoring home:** this dimension owns findings about the **shape of provisioned compute**. It does
not own:

- **idle time and pause opportunities** — [`idle-and-pause.md`](idle-and-pause.md)
- **discount coverage on the shape you keep** — [`purchase-options.md`](purchase-options.md)
- **whether a different node family is reachable** — `redshift-migration-check`

A cluster that is both oversized and un-Reserved produces **two** findings in two dimensions, and
neither figure may include the other's saving. Compute the right-sizing saving at on-demand rates,
then let purchase-options price the discount on the **resulting** shape. Doing it the other way round
double-counts.

Deduction cap: **25** — the largest in the skill.

| Condition | Deduction |
|---|---|
| Sustained low utilization with peaks also low, and no queueing | 12 |
| Same, but headroom would be tight after reduction | 6 |
| Serverless `baseCapacity` above observed need | 8 |
| Utilization unmeasurable (metrics denied or names unverified) | 4, and mark UNKNOWN |
| Low average with high peaks or material queueing | **0** — not a finding in this dimension |

## Remediation

All customer-run.

**Resize down.** Causes downtime, and re-resizing costs downtime again if the sizing was wrong.

```bash
aws redshift resize-cluster --cluster-identifier <id> \
  --node-type ra3.4xlarge --number-of-nodes 1 \
  --profile <p> --region <r>
```

Before recommending it, confirm the target configuration is valid and that storage fits:

```bash
aws redshift describe-node-configuration-options \
  --cluster-identifier <id> --action-type resize-cluster \
  --profile <p> --region <r>
```

**Lower serverless `baseCapacity`.** Queries may take longer at a lower base; scaling still applies.

```bash
aws redshift-serverless update-workgroup --workgroup-name <name> \
  --base-capacity <rpu> --profile <p> --region <r>
```

**Validate with Redshift Test Drive** before any production resize. It replays the extracted workload
against candidate configurations, which is the only supported way to compare shapes with measurement
rather than assertion.

## Edge cases

- **Averages hide peaks.** Always carry `Maximum`. This is the error that turns a cost recommendation
  into an incident.
- **Queueing invalidates a downsize.** Check it first.
- **A paused cluster publishes no metrics.** Absence during a pause is not low utilization. Note that
  **Multi-AZ cannot be paused**, so that explanation never applies there.
- **Multi-AZ pricing is not single-AZ pricing**, and Multi-AZ requires two or more nodes per
  Availability Zone — so single-node targets are invalid there. Do not model a reduction Multi-AZ
  cannot accept.
- **`describe-node-configuration-options` returning nothing** is UNKNOWN, not "no valid target".
- **RG is Graviton-based and RA3 separates compute from storage**, so a vCPU comparison between
  families does not predict throughput. Cross-family sizing belongs to `redshift-migration-check`;
  route there rather than modelling it here.
- **Cost Explorer needs `us-east-1`** regardless of the cluster's Region. Passing the cluster's Region
  returns nothing, which looks like zero spend.

## Reference links

- [Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-clusters.html) — node type details: vCPU, RAM, slices, managed storage limit per node, node ranges
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — `describe-node-configuration-options --action-type resize-cluster` returns disk utilization per option; elastic growth and reduction limits; resize downtime shapes
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — Multi-AZ cannot be paused or resumed; two or more nodes per Availability Zone
- [Monitoring Amazon Redshift using CloudWatch metrics](https://docs.aws.amazon.com/redshift/latest/mgmt/metrics-listing.html) — published metrics and dimensions per shape
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_SERVERLESS_USAGE` for serverless consumption
- [Redshift Test Drive](https://aws.amazon.com/blogs/big-data/find-the-best-amazon-redshift-configuration-for-your-workload-using-redshift-test-drive/) — workload replay against candidate configurations
- [How do I choose the right cluster size and scaling strategy](https://repost.aws/knowledge-center/redshift-choose-cluster-size) — resize method selection
