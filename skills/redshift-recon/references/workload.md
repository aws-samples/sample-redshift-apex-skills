# Module: workload

## What this module reports

**How much work the warehouse actually does, and in what shape.** Query volume over time, queue
time, execution time distribution, load activity, concurrency, and error counts.

Facts only. "The cluster is overloaded" is a verdict — report the queue seconds and let
`redshift-operation-review` or `redshift-cost-intelligence` rate them.

Needs SQL: **yes**. Tier required: **any** — this module runs entirely on `SYS_*` views and so
works on all three tiers, including `sys-strict`.

## The privilege that decides whether this module is meaningful

By default a database identity **sees only its own queries** in the `SYS_*` monitoring views.
Without `SYS:MONITOR`, every number this module produces describes one user, not the warehouse.

That is worse than missing data, because the output looks complete. Establish it first:

```sql
SELECT current_user AS identity,
       (SELECT count(*) FROM svv_user_grants
        WHERE user_name = current_user AND role_name = 'sys:monitor') AS has_sys_monitor;
```

`SVV_USER_GRANTS` columns, per
[the system-view reference](https://docs.aws.amazon.com/redshift/latest/dg/r_SVV_USER_GRANTS.html):
`user_id`, `user_name`, `role_id`, `role_name`, `admin_option`. The predicate above is correct.

> **`svv_user_grants` is an `SVV_` view, so it does not exist on `sys-strict`.** On Multi-AZ the
> check cannot run at all — that is a third state, distinct from held and absent. Report
> `sys_monitor_confirmed: null` and set the module's `scope: unverified`. Do not assume either
> way: assuming held overstates the data, and assuming absent understates it.

When `SYS:MONITOR` is absent, still emit the numbers but set `scope: caller_only` on every count.
Never emit warehouse-scoped figures you cannot justify.

## Detection

### Step 1 — establish the observation window that actually exists

```sql
SELECT min(start_time) AS earliest,
       max(start_time) AS latest,
       count(*)        AS total_queries
FROM sys_query_history;
```

`SYS_*` retention is bounded. Report the **earliest timestamp actually present**, not the window
you asked for. A quiet 30-day window may reflect retention rather than idleness, and that
distinction changes every conclusion drawn from it.

### Step 2 — volume and temporal shape

```sql
SELECT date_trunc('hour', start_time)      AS hour_bucket,
       count(*)                            AS query_count,
       sum(elapsed_time) / 1000000.0       AS elapsed_seconds,
       sum(queue_time) / 1000000.0         AS queue_seconds
FROM sys_query_history
WHERE start_time > dateadd(day, -30, getdate())
GROUP BY 1
ORDER BY 1;
```

Report the counts and the derived shape as numbers: hours with activity out of hours observed,
busiest hour relative to the median, and total queue seconds. Do not label it "steady" or "bursty"
— that classification is `redshift-migration-check`'s workload-fit judgment.

**Always bound the time range.** An unbounded scan of query history is slow and can be expensive
on a large workload.

### Step 3 — duration distribution and queue time

```sql
SELECT query_type,
       status,
       count(*)                                    AS n,
       percentile_cont(0.5)  WITHIN GROUP (ORDER BY elapsed_time) / 1000000.0 AS p50_sec,
       percentile_cont(0.95) WITHIN GROUP (ORDER BY elapsed_time) / 1000000.0 AS p95_sec,
       max(elapsed_time) / 1000000.0               AS max_sec,
       sum(queue_time) / 1000000.0                 AS queue_sec
FROM sys_query_history
WHERE start_time > dateadd(day, -7, getdate())
GROUP BY 1, 2
ORDER BY n DESC;
```

Percentiles, not averages. An average query time on a mixed workload describes nothing.

### Step 4 — concurrency

```sql
SELECT date_trunc('minute', start_time) AS minute_bucket,
       count(*)                          AS starts_in_minute
FROM sys_query_history
WHERE start_time > dateadd(day, -7, getdate())
GROUP BY 1
ORDER BY starts_in_minute DESC
LIMIT 25;
```

This is starts per minute, which approximates concurrency rather than measuring it. Label it as
an approximation in the output — do not present it as a concurrent-session count.

### Step 5 — load activity

```sql
SELECT date_trunc('day', start_time) AS day,
       count(*)                      AS load_count,
       sum(CASE WHEN status <> 'success' THEN 1 ELSE 0 END) AS failed_loads
FROM sys_load_history
WHERE start_time > dateadd(day, -30, getdate())
GROUP BY 1 ORDER BY 1;
```

`SYS_LOAD_HISTORY` and `SYS_LOAD_ERROR_DETAIL` cover `COPY` activity. **`SYS_LOAD_ERROR_DETAIL`
echoes fragments of rejected rows** — treat its output as customer data. Report error **counts and
error codes**, never the row fragments.

### Step 6 — serverless consumption

```sql
-- SYS_SERVERLESS_USAGE: start_time, end_time, compute_seconds, compute_capacity,
--   data_storage, cross_region_transferred_data, charged_seconds,
--   charged_extra_compute_for_automatic_optimization_seconds
SELECT date_trunc('day', start_time)          AS day,
       sum(charged_seconds)                   AS charged_seconds,
       sum(compute_seconds)                   AS compute_seconds,
       avg(compute_capacity)                  AS avg_rpu,
       avg(data_storage)                      AS avg_storage_mb,
       sum(cross_region_transferred_data)     AS cross_region_bytes
FROM sys_serverless_usage
WHERE start_time > dateadd(day, -7, getdate())
GROUP BY 1 ORDER BY 1;
```

`SYS_SERVERLESS_USAGE` is serverless-only. On provisioned, emit `null`.

Three constraints from
[SYS_SERVERLESS_USAGE](https://docs.aws.amazon.com/redshift/latest/dg/SYS_SERVERLESS_USAGE.html):

- **Retention is 7 days**, not 30. A 30-day window returns 7 days of data. Report the actual
  window rather than the requested one, or the figures read as a month's worth.
- **Visible only to superusers.** Not merely narrowed — a non-superuser gets nothing. Report
  `unavailable: true` with the reason rather than zero.
- **`charged_seconds` and `compute_seconds` are different facts and are not interchangeable.**
  `charged_seconds` is computed after transactions end, so it can be 0 while a transaction runs,
  and it includes minimum charges — it is the one to use for cost. `compute_seconds` is real-time
  and excludes minimum charges. Either can be 0 while the other is not, which is documented normal
  behaviour. Report both, labelled, and never present one as the other.

## Output Schema

```yaml
workload:
  unavailable: false
  scope: warehouse                       # warehouse | caller_only
  sys_monitor_confirmed: true            # null when it could not be checked
  observation_window:
    earliest: "2026-07-20T00:00:00Z"
    latest: "2026-08-19T09:00:00Z"
    days_available: 30
    retention_bounded: true
  volume:
    total_queries: 184203
    hours_with_activity: 618
    hours_observed: 720
    busiest_hour_vs_median: 1.8
  duration:
    p50_sec: 0.8
    p95_sec: 14.2
    max_sec: 612.0
  queue:
    total_queue_seconds: 4182.0
    queries_that_queued: 2201
  concurrency:
    max_starts_per_minute: 94
    note: "approximation from query starts, not a concurrent-session count"
  loads:
    load_count_30d: 892
    failed_loads_30d: 4
    error_codes: [1216]
  errors:
    aborted_queries: 37
  serverless:                            # null on provisioned
    charged_seconds_30d: null
```

## Degradation

| Situation | Emit |
|---|---|
| SQL unreachable | whole module `unavailable: true` + `reason:` |
| `SYS:MONITOR` absent | keep the numbers, set `scope: caller_only`, and add `reason:` naming the grant |
| `SYS:MONITOR` status unverifiable (`sys-strict`) | `sys_monitor_confirmed: null`, `scope: unverified` |
| History empty but query succeeded | real zero; `total_queries: 0` is reportable with the window stated |
| `sys_load_history` denied | `loads: {unavailable: true, reason: "..."}`, keep the rest |

## Edge cases

- **Never emit `total_queries: 0` for a failed query.** Zero is a confirmed fact and reads as an
  idle warehouse.
- **Retention versus idleness.** Always report `earliest`. Without it, a short window is
  indistinguishable from a quiet one.
- **Observation window shorter than the business cycle.** A month-end batch does not appear in
  7 days. Report the window; whether it covers the peak is a question for the customer.
- **Concurrency Scaling activity** shows on the main cluster in `SYS_*` views. `SVCS_` views split
  main from concurrency-scaling clusters but are provisioned single-AZ only. On `full` they are
  available; do not reach for them on other tiers.
- **Query text is sensitive.** `SYS_QUERY_TEXT` carries literal values from
  `INSERT`/`UPDATE`/`DELETE`. This module reports counts and timings — it has no reason to select
  query text at all.
- **`elapsed_time` and `queue_time` are microseconds.** Divide by 1,000,000. Reporting
  microseconds as seconds inflates every figure by a million, which is the most likely arithmetic
  error in this module.

## Reference links

- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_QUERY_HISTORY`, `SYS_LOAD_HISTORY`, `SYS_LOAD_ERROR_DETAIL`, `SYS_SESSION_HISTORY`, `SYS_SERVERLESS_USAGE`; all available on clusters and serverless workgroups unless noted
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `SYS_*` is the only family available on Multi-AZ, which is why this module works there
- [System monitoring (provisioned only)](https://docs.aws.amazon.com/redshift/latest/dg/c_intro_system_views.html) — `SVCS_` covers main plus concurrency scaling clusters; provisioned-only
- [Why can't I match query IDs across system tables](https://repost.aws/knowledge-center/redshift-query-id-match-tables) — `query_id` in `SYS_*` versus `query` in `STL_`/`SVL_`, and the rewritten-child-query distinction
