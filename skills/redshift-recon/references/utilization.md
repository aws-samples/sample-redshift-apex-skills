# Module: utilization

## What this module reports

**Resource consumption over time, from CloudWatch.** CPU, storage percentage, disk-based query
counts, connection counts, and — for serverless — RPU consumption.

Facts only. "The cluster is underutilized" is a verdict for `redshift-cost-intelligence`. This
module reports the percentages and the window they came from.

Needs SQL: **no** — CloudWatch only. Tier required: **any**, including `sys-strict`. This makes it
one of the few modules that works fully on Multi-AZ.

## Detection

### Step 1 — establish the metric namespace and dimensions

Provisioned clusters and serverless workgroups publish to different dimensions, and using the
wrong one returns empty results that look like zero usage.

```
MCP:  not covered — use the CLI
CLI (provisioned):
  aws cloudwatch get-metric-statistics \
    --namespace AWS/Redshift --metric-name CPUUtilization \
    --dimensions Name=ClusterIdentifier,Value=<id> \
    --start-time <ISO8601> --end-time <ISO8601> \
    --period 3600 --statistics Average Maximum \
    --profile <p> --region <r>
CLI (serverless):
  aws cloudwatch get-metric-statistics \
    --namespace AWS/Redshift-Serverless --metric-name ComputeCapacity \
    --dimensions Name=Workgroup,Value=<name> \
    --start-time <ISO8601> --end-time <ISO8601> \
    --period 3600 --statistics Average Maximum \
    --profile <p> --region <r>
```

**Serverless metric names and dimension sets**, verified against
[Audit logging for Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-audit-logging.html):

| Metric | Unit | Dimension sets |
|---|---|---|
| `ComputeCapacity` | RPU | `{Workgroup}` |
| `ComputeSeconds` | RPU-seconds | `{Workgroup}` |
| `ExtraComputeForAutomaticOptimizationChargedSeconds` | RPU-seconds | `{Workgroup}` |
| `QueriesCompletedPerSecond` | queries | `{Database, LatencyRange, Workgroup}`, `{LatencyRange, Workgroup}` |
| `QueryDuration` | **microseconds** | `{Database, LatencyRange, Workgroup}`, `{LatencyRange, Workgroup}` |
| `QueriesRunning` / `QueriesQueued` | queries | `{Database, QueryType, Workgroup}`, `{QueryType, Workgroup}` |
| `QueriesSucceeded` / `QueriesFailed` | queries | `{Database, QueryType, Workgroup}`, `{QueryType, Workgroup}` |
| `DatabaseConnections` | connections | `{Database, Workgroup}`, `{Workgroup}` |
| `QueryRuntimeBreakdown` | **milliseconds** | `{Database, Stage, Workgroup}`, `{Stage, Workgroup}` |
| `UsageLimitAvailable` / `UsageLimitConsumed` | RPU-hours or TB | `{UsageLimitId, UsageType, Workgroup}` |
| `TotalTableCount` | tables | `{Database, Namespace}` |
| `DataStorage` | MB | `{Namespace}` |
| `ServerlessUniqueSnapshotStorage` | MB | `{}` — namespace- and workgroup-agnostic |

**Compute metrics carry `Workgroup`; data and storage metrics carry `Namespace`.** Querying
`DataStorage` with a `Workgroup` dimension returns nothing, which reads as zero storage.

**`ComputeCapacity` and `ComputeSeconds` are 30-minute aggregates**, and `QueriesSucceeded` /
`QueriesFailed` are 5-minute. A `--period` shorter than the metric's own aggregation window produces
gaps that are an artifact, not idleness.

**Two different time units in one table.** `QueryDuration` is microseconds and
`QueryRuntimeBreakdown` is milliseconds. Convert per metric, not per namespace.

**Still run `list-metrics` first.** The table above is what the documentation publishes; what a
specific target emits depends on its shape and enabled features:

```
aws cloudwatch list-metrics --namespace AWS/Redshift \
  --dimensions Name=ClusterIdentifier,Value=<id> --profile <p> --region <r>
aws cloudwatch list-metrics --namespace AWS/Redshift-Serverless --profile <p> --region <r>
```

**Do not report a metric as zero because a name returned no datapoints.** An empty result from a
metric the target does not publish is UNKNOWN, not zero.

### Step 2 — read each metric over a stated window

For every metric, record the window, the period, and the statistic. A percentage without its
window is not interpretable.

Metrics worth reading when they exist:

| Metric | What it establishes |
|---|---|
| CPU utilization | compute pressure; `Average` and `Maximum` tell different stories |
| Percentage disk space used | storage headroom, which feeds migration sizing |
| Disk-based query count | queries that spilled to disk |
| Database connections | concurrency pressure at the connection layer |
| Read and write IOPS or throughput | I/O pressure |
| Query duration | latency trend |
| Concurrency Scaling activity | whether burst capacity is being used |
| Compute capacity and usage, serverless | RPU consumed |

Report `Average` **and** `Maximum` for pressure metrics. A cluster averaging 20% CPU and peaking
at 98% is a different fact from one flat at 20%, and only reporting the average hides it.

### Step 3 — state the window honestly

```yaml
window:
  start: "2026-07-20T00:00:00Z"
  end:   "2026-08-19T00:00:00Z"
  period_seconds: 3600
  datapoints_returned: 720
  datapoints_expected: 720
```

`datapoints_returned` below `datapoints_expected` means gaps. Gaps have causes worth naming: the
cluster was paused, it did not exist yet, or CloudWatch retention has aged the data out. Report
the gap; do not interpolate across it and do not average as if the gap were zero.

CloudWatch retention reduces resolution over time — older data is available only at coarser
periods. If a 30-day window at 5-minute resolution returns nothing, that is a retention effect,
not an idle cluster.

## Output Schema

```yaml
utilization:
  unavailable: false
  source: cloudwatch
  window:
    start: "2026-07-20T00:00:00Z"
    end: "2026-08-19T00:00:00Z"
    period_seconds: 3600
    datapoints_returned: 718
    datapoints_expected: 720
    gaps_present: true
  metrics_published: [CPUUtilization, PercentageDiskSpaceUsed, DatabaseConnections]
  cpu:
    average_pct: 18.4
    maximum_pct: 96.2
  storage:
    average_pct_used: 41.0
    maximum_pct_used: 44.7
  disk_based_queries:
    total: 1204
  connections:
    average: 12.1
    maximum: 88
  concurrency_scaling:
    active_seconds: null
  serverless:                            # null on provisioned
    compute_capacity_rpu_average: null   # ComputeCapacity, {Workgroup}, 30-min aggregate
    compute_capacity_rpu_maximum: null
    compute_seconds: null                # ComputeSeconds, {Workgroup}, 30-min aggregate
    data_storage_mb: null                # DataStorage, {Namespace} — NOT {Workgroup}
```

The serverless keys name their CloudWatch metric and dimension set deliberately. `charged_seconds`
is **not** here: it exists only in `SYS_SERVERLESS_USAGE`, which is a SQL view with 7-day retention
and superuser-only visibility. Mixing it into a CloudWatch block invites reporting a 30-day figure
from a 7-day source.

Keys for metrics the target does not publish are present with `null` and listed out of
`metrics_published`, so a reader can distinguish "not published" from "not read".

## Degradation

| Situation | Emit |
|---|---|
| `cloudwatch:GetMetricStatistics` denied | whole module `unavailable: true`, `reason: "cloudwatch:GetMetricStatistics denied for the connected identity"` |
| `list-metrics` denied | `metrics_published: {unavailable: true, reason: "..."}` and mark every metric value `null` — you cannot confirm a name |
| Metric exists but no datapoints in window | `null` with `reason: "no datapoints in window"`, **never `0`** |
| Cluster was paused during part of the window | keep the values, set `gaps_present: true`, and name the pause in `reason` |
| Metric absent from `list-metrics` for this target | `null` with `reason: "not published by this target"`, and leave it out of `metrics_published` |
| Queried with the wrong dimension set — for example `DataStorage` with `Workgroup` | Do not emit the empty result. Re-query with the documented dimension. An empty result from a wrong dimension is a bug in the query, not a fact about the target |
| `--period` shorter than the metric's own aggregation window | Re-query at or above the metric's window (30 min for `ComputeCapacity`/`ComputeSeconds`, 5 min for `QueriesSucceeded`/`QueriesFailed`). Gaps from too fine a period are an artifact |

**Zero and null are different facts and this module is the easiest place to confuse them.** A CPU
average of `0` says the cluster ran and did nothing. `null` says nobody looked, or nothing came
back. Only the first is a finding.

## Edge cases

- **Averages hide peaks.** Always carry `Maximum` alongside `Average` for CPU, connections, and
  storage. Downstream right-sizing built on averages alone removes the headroom the peaks needed.
- **A paused cluster publishes no metrics.** Absence during a pause is expected, not a gap in
  monitoring. Establish pause history before calling it a gap. Note that **Multi-AZ cannot be
  paused**, so this explanation never applies there.
- **Storage percentage on RG and RA3** is measured against managed storage, which is bounded per
  node type. The percentage is meaningful, but the denominator differs by node type — the
  `inventory` module carries the node type, so report the percentage and let the consumer combine.
- **Serverless has no CPU metric** in the provisioned sense. RPU consumption is the analogue. Do
  not report `cpu: null` as though a metric were missing; note that the shape does not publish it.
- **Concurrency Scaling metrics only exist when it is configured.** Absent is not zero.
- **Cross-Region reads.** CloudWatch is regional. Passing the wrong `--region` returns empty
  results that look like an idle cluster. Confirm the Region matches the target's.
- **This module works on `sys-strict`.** It needs no system views at all, so Multi-AZ loses nothing
  here. Where the `storage` and `data_readiness` modules go dark on Multi-AZ, CloudWatch storage
  percentage is one of the few remaining capacity signals — say so in the report's Gaps section.

## Reference links

- [Monitoring Amazon Redshift using CloudWatch metrics](https://docs.aws.amazon.com/redshift/latest/mgmt/metrics-listing.html) — the published metric list and dimensions for provisioned clusters and serverless workgroups
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — Multi-AZ cannot be paused or resumed; `SYS_*` only, which is why CloudWatch matters more on this shape
- [Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-clusters.html) — managed storage limit per node, the denominator behind storage percentage
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_SERVERLESS_USAGE` as the in-database counterpart to serverless CloudWatch metrics
