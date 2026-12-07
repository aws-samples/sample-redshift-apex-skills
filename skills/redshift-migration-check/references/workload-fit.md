# Area: Workload fit

## What this area settles

**Whether the target's economics and scaling model suit how this workload actually runs.** This
is a price-performance question, not a blocking one — the deduction cap is 10 and nothing here
sets a hard blocker.

The core question is shape over time. Serverless economics favour intermittent workloads
because idle time is not billed. Provisioned economics favour steady-state workloads because
Reserved Nodes and predictable capacity are available. Putting a 24x7 warehouse on serverless is
not broken, it is just paying for a flexibility it never uses.

Needs SQL: **yes**. Tier required: `SYS_*` suffices — this area works on all three tiers.

## Detection

### Step 1 — establish the temporal shape

```sql
SELECT date_trunc('hour', start_time) AS hour_bucket,
       count(*)                       AS query_count,
       sum(elapsed_time) / 1000000.0  AS total_seconds
FROM sys_query_history
WHERE start_time > dateadd(day, -30, getdate())
GROUP BY 1
ORDER BY 1;
```

Then characterise it, showing the arithmetic:

- **Steady-state 24x7** — activity in most hours across the window, with the busiest hour under
  roughly 3x the median. Favours provisioned.
- **Highly intermittent** — a large share of hours with no activity. Favours serverless.
- **Peaked** — long idle stretches punctuated by heavy bursts. Serverless handles the bursts;
  quantify how much of the day is genuinely idle before recommending it.

State the numbers: "activity in 22 of 24 hours on 28 of 30 days; busiest hour 1.8x median" is a
finding. "The workload appears steady" is not.

**This requires `SYS:MONITOR`.** Without it, `SYS_QUERY_HISTORY` returns only the connecting
identity's own queries and the shape you measure is one user's, not the warehouse's. Pre-flight
gate 4 covers this. If the grant is missing, this area is **UNKNOWN**, not "intermittent".

### Step 2 — measure the concurrency profile

```sql
SELECT date_trunc('minute', start_time) AS minute_bucket,
       count(*)                          AS concurrent_starts,
       sum(queue_time) / 1000000.0       AS queue_seconds
FROM sys_query_history
WHERE start_time > dateadd(day, -7, getdate())
GROUP BY 1
ORDER BY concurrent_starts DESC
LIMIT 50;
```

An unmeasured concurrency profile is itself a finding (3 points) because both target shapes size
around it: provisioned needs enough slots, serverless scales on it.

### Step 3 — for a serverless source, read actual consumption

```sql
SELECT date_trunc('day', start_time) AS day,
       sum(charged_seconds)          AS charged_seconds,
       sum(compute_capacity)         AS rpu_observed
FROM sys_serverless_usage
WHERE start_time > dateadd(day, -30, getdate())
GROUP BY 1 ORDER BY 1;
```

`SYS_SERVERLESS_USAGE` gathers data for Redshift Serverless only. Use it when sizing a
provisioned target from a serverless source, and state that the RPU-to-node mapping is inferred
rather than documented.

Columns confirmed against
[SYS_SERVERLESS_USAGE](https://docs.aws.amazon.com/redshift/latest/dg/SYS_SERVERLESS_USAGE.html):
`start_time`, `end_time`, `compute_seconds`, `compute_capacity`, `data_storage`,
`cross_region_transferred_data`, `charged_seconds`.

Two constraints that matter for sizing a provisioned target from a serverless source:

- **Retention is 7 days.** A 30-day request returns 7 days. State the window you actually got, or a
  week of consumption reads as a month's.
- **`compute_capacity` is the average RPU during the interval and changes dynamically.** Use it for
  the observed shape; use `charged_seconds` for cost. They answer different questions.

The view is **superuser-only**, so a non-superuser assessment reports this step UNKNOWN.

### Step 4 — serverless online patching, for a 24x7 workload

Serverless applies updates within 14 days of release **during idle periods**, typically taking
up to 15 minutes. **If no 15-minute idle window occurs within 14 days, the endpoint may become
briefly unavailable** and application connections may fail.

For a genuinely 24x7 workload with no idle window, this is a behavioural change from a
provisioned maintenance window that the customer chose. It belongs in the report. Score it here
as a fit concern; if the workload has a hard availability contract that this breaks, it becomes
a blocking gap and [`feature-compatibility.md`](feature-compatibility.md) is the scoring home.
Pick one.

## Scoring

**Counting unit: each fit concern.** Deduction cap: 10. Rules from
[`report-generation.md`](report-generation.md):

| Condition | Deduction |
|---|---|
| Serverless target and workload is steady-state 24x7 | 4 |
| Provisioned target and workload is highly intermittent | 4 |
| Concurrency profile unmeasured | 3 |
| Serverless target and Manual WLM in use, as a tuning-loss concern | 3 |

**The Manual WLM row is the double-counting trap.** Its scoring home is Category 1 (feature
compatibility) when it blocks. It is scored here **only** when it is a loss of tuning control
the workload can absorb. Score it in exactly one place and say which.

Nothing in this area sets a hard blocker. A poor fit means the customer will pay more or tune
more, not that the migration fails.

## What this area must not do

- **No unquantified performance or cost claims.** "Serverless would be about 30% cheaper" is
  forbidden unless the arithmetic is shown from prices read this session with the Region and
  date stated. Dollar quantification is `redshift-cost-intelligence`'s job; route there rather
  than approximating.
- **No throughput predictions from node specifications.** RG is Graviton-based and RA3 separates
  compute from storage, so a vCPU comparison does not predict query time. Direct the customer
  to [Redshift Test Drive](https://aws.amazon.com/blogs/big-data/find-the-best-amazon-redshift-configuration-for-your-workload-using-redshift-test-drive/),
  which replays the extracted workload against candidate configurations. A Test Drive validation
  step is mandatory in the migration plan.

## Edge cases

- **Observation window shorter than the workload's cycle.** A month-end batch will not appear in
  7 days of history. State the window and ask whether it covers the customer's peak. A 30-day
  window that misses quarter-end is a Gap, not a clean result.
- **`SYS_*` retention.** History is bounded, and a quiet window may reflect retention rather
  than idleness. Report the earliest timestamp actually present.
- **Multi-AZ source.** `SYS_*` works, so this area runs — unlike data readiness. But Multi-AZ
  **cannot be paused or resumed**, so pause-based idle savings are not part of the comparison
  for that source.
- **A batch-only workload with a tight completion window** is intermittent by clock but
  latency-sensitive in its window. Serverless cold-start and scaling behaviour matters more than
  the idle ratio here. Say which of the two dominates rather than applying the idle-ratio rule
  mechanically.
- **Concurrency Scaling in use on the source.** For a provisioned RG target above 32 nodes the
  path determines whether it survives — see [`resize-path.md`](resize-path.md). For a serverless
  target `concurrency_scaling` is not a configurable key at all.

## Findings output

| # | Category | Finding | Counting Unit | Severity | Pts | Rule Applied |
|---|---|---|---|---|---|---|
| 1 | Workload fit | Activity in 22 of 24 hours across 28 of 30 days; steady-state shape against a serverless target | fit concern | MEDIUM | 4 | `serverless_target and workload_is_steady_state_24x7` |
| 2 | Workload fit | Concurrency profile unmeasured; `SYS:MONITOR` absent so history is single-user | fit concern | MEDIUM | 3 | `concurrency_profile_unmeasured` |
| 3 | Workload fit | No 15-minute idle window in the observation period; serverless online patching may cause brief unavailability | fit concern | LOW | 0 | informational |

## Reference links

- [Considerations when using Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-usage-considerations.html) — online patching within 14 days during idle periods, up to 15 minutes, and the brief-unavailability case when no idle window occurs
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_*` views work on both clusters and serverless workgroups; `SYS_SERVERLESS_USAGE` is serverless-only
- [Setting query queues (serverless)](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-workgroup-query-queues.html) — `concurrency_scaling` and `priority` are not configurable on serverless; serverless manages scaling automatically
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — Multi-AZ cannot be paused or resumed
- [Amazon Redshift DC2 migration approach with a customer case study](https://aws.amazon.com/blogs/big-data/amazon-redshift-dc2-migration-approach-with-a-customer-case-study/) — provisioned suits large predictable workloads; serverless suits variable workloads
- [Redshift Test Drive](https://aws.amazon.com/blogs/big-data/find-the-best-amazon-redshift-configuration-for-your-workload-using-redshift-test-drive/) — workload extraction and replay against candidate targets
