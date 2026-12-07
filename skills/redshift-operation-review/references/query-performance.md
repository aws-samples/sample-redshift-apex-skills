# Area: Query performance

## What this area settles

**Whether the workload as a whole is being served acceptably.** Queue time, disk-spilling queries,
compile overhead, aborted queries, and the shape of the latency distribution.

This area assesses the **environment's posture**, not any single query. When the customer names one
query, that is `redshift-query-tuning`. Running this area does not license a per-query diagnosis,
and one slow query does not characterise a cluster.

Needs SQL: **yes**. Tier required: **any** — the `SYS_*` path works on all three tiers, with more
detail available on `full`.

## The privilege that decides whether this area means anything

By default a database identity **sees only its own queries** in the `SYS_*` monitoring views.
Without `SYS:MONITOR`, every number here describes one user rather than the warehouse.

That is worse than missing data because the output looks complete. Pre-flight gate 4 covers it. If
the grant is absent, this entire area is **UNKNOWN** — not GREEN, and not rated from a single
user's queries.

## Detection

### Step 1 — establish the window that actually exists

```sql
SELECT min(start_time) AS earliest, max(start_time) AS latest, count(*) AS total
FROM sys_query_history;
```

`SYS_*` retention is bounded. Report the **earliest timestamp present**. A quiet window may reflect
retention rather than idleness, and that distinction changes every conclusion drawn from it.

### Step 2 — the time breakdown across the workload

```sql
SELECT count(*)                                   AS queries,
       sum(queue_time)   / 1000000.0              AS queue_sec,
       sum(compile_time) / 1000000.0              AS compile_sec,
       sum(execution_time) / 1000000.0            AS exec_sec,
       sum(planning_time)  / 1000000.0            AS planning_sec,
       sum(elapsed_time)   / 1000000.0            AS elapsed_sec
FROM sys_query_history
WHERE start_time > dateadd(day, -7, getdate());
```

`elapsed_time`, `queue_time`, `compile_time`, `execution_time`, and `planning_time` are in
**microseconds**. Divide by 1,000,000. Reporting microseconds as seconds inflates every figure by a
million, and it is the most likely arithmetic error in this area.

Express queue and compile as a **share of elapsed**, not as absolute totals. "4,182 queue seconds"
means nothing without the denominator.

### Step 3 — latency distribution, not averages

```sql
SELECT query_type, status, count(*) AS n,
       percentile_cont(0.5)  WITHIN GROUP (ORDER BY elapsed_time) / 1000000.0 AS p50_sec,
       percentile_cont(0.95) WITHIN GROUP (ORDER BY elapsed_time) / 1000000.0 AS p95_sec,
       percentile_cont(0.99) WITHIN GROUP (ORDER BY elapsed_time) / 1000000.0 AS p99_sec
FROM sys_query_history
WHERE start_time > dateadd(day, -7, getdate())
GROUP BY 1, 2 ORDER BY n DESC;
```

An average on a mixed workload describes nothing. Report p50, p95, p99, and split by `query_type` —
a slow `COPY` and a slow `SELECT` are different problems with different owners.

### Step 4 — disk spill

```sql
SELECT count(*) AS spilling_queries
FROM sys_query_detail
WHERE start_time > dateadd(day, -7, getdate())
  AND spilled_block_local_disk > 0;
```

The spill columns are `spilled_block_local_disk` and `spilled_block_remote_disk`. The same view
also carries `is_rrscan` (range-restricted scan), `data_skewness`, `time_skewness`, `input_rows`,
`output_rows`, `blocks_read`, `local_read_io`, and `remote_read_io` — all of which
[`../../redshift-query-tuning/references/analysis-flow.md`](../../redshift-query-tuning/references/analysis-flow.md)
uses for single-query diagnosis. Use the same column names here so the two skills agree.

On the `full` tier, `STL_ALERT_EVENT_LOG` adds optimizer alerts — missing statistics, very selective
scans, nested loops. It is **provisioned single-AZ only**; do not reach for it on `sys-only` or
`sys-strict`.

### Step 5 — aborted and failed queries

```sql
SELECT status, error_message_category, count(*) AS n
FROM sys_query_history
WHERE start_time > dateadd(day, -7, getdate())
  AND status <> 'success'
GROUP BY 1, 2 ORDER BY n DESC;
```

Distinguish causes, because they have different owners: WLM timeout rules, `statement_timeout`,
client disconnects, and out-of-memory. An abort rate driven by a deliberate timeout rule is working
as designed, not a defect.

**Never paste `query_text` into the report.** `SYS_QUERY_TEXT` carries literal values from
`INSERT`, `UPDATE`, and `DELETE`. Report counts, categories, and `query_id`.

## Rating criteria

Thresholds are **this skill's**, not AWS guidance. Label them as such.

| Observation | Rating | Why |
|---|---|---|
| Queue time under 5% of elapsed, spill under 1% of queries, abort rate under 1% | GREEN | The workload is being served |
| Queue time 5-15% of elapsed | AMBER | Concurrency pressure; Concurrency Scaling or WLM tuning is indicated |
| Queue time above 15% of elapsed | RED | Queries wait longer than they run; capacity or WLM is misconfigured |
| Spill above 5% of queries | RED | Working sets exceed memory; slot memory or table design is wrong |
| Compile time above 10% of elapsed | AMBER | Low plan reuse, typically from literal-embedded SQL instead of parameters |
| Abort rate above 5%, not explained by a deliberate timeout rule | RED | Users are losing work |
| p99 more than 50x p50 on a single `query_type` | AMBER | A long tail hidden by the median |
| Aborts explained by a documented WLM timeout rule | GREEN | Working as configured |
| `SYS:MONITOR` absent | **UNKNOWN** | The numbers describe one user, not the warehouse |
| Observation window shorter than the business cycle | **UNKNOWN** for peak behaviour | A month-end batch does not appear in 7 days |
| Spill predicate unvalidated | **UNKNOWN** for spill | A zero from a wrong column name is not evidence |

## Recommendations for RED and AMBER

All customer-run.

**Enable Concurrency Scaling** for queue pressure on provisioned. It is set per WLM queue and
changes the parameter group.

Note the trap: a cluster above 32 nodes that **classic-resizes** to `rg.12xlarge` loses Concurrency
Scaling; elastic resize or snapshot-restore retains it. If a migration is planned, cite
`redshift-migration-check`.

**Move to Auto WLM** when Manual WLM queues are starving each other. On serverless the provisioned
WLM keys do not exist at all — `max_execution_time`, `short_query_queue`, `auto_wlm`,
`concurrency_scaling`, `priority`, `queue_type`, `query_concurrency`, `memory_percent_to_use`,
`user_group`, `user_group_wild_card` are all unsupported, as are the `hop` and
`change_query_priority` actions. Do not recommend a WLM change on a serverless target.

**Address spill at the table** rather than by adding memory: distribution key to remove
redistribution, sort key to reduce scanned blocks, and current statistics so the planner allocates
correctly. That is [`table-design.md`](table-design.md)'s area — cite it, do not re-rate it.

**Refresh statistics** for compile and plan quality. Cheap, low risk.

```sql
ANALYZE <schema>.<table>;
```

**Parameterize client SQL** to raise plan reuse when compile share is high. That is application
work, not a Redshift change — say so rather than implying a cluster fix.

`VACUUM FULL` and `ALTER TABLE ... ALTER DISTKEY` take locks on production tables. A resize causes
downtime. State the blast radius on each.

## Edge cases

- **Queue time is a WLM outcome, not only a capacity outcome.** A cluster at 20% CPU with heavy
  queueing has a WLM problem, not a sizing problem. Read CPU from the `utilization` module before
  recommending capacity.
- **Compile time is per unique plan.** A first run after a deploy legitimately compiles. Check
  whether the compile share is steady or a one-off spike.
- **Concurrency Scaling activity appears in `SYS_*` on the main cluster.** `SVCS_` views split main
  from concurrency-scaling clusters but are provisioned single-AZ only.
- **`sys-strict` (Multi-AZ)** loses `STL_ALERT_EVENT_LOG` and `SVV_TABLE_INFO`, so optimizer alerts
  and table-design correlation are unavailable. The `SYS_*` time breakdown still works — rate what
  you have and mark the rest UNKNOWN.
- **A single dominant query can skew every aggregate.** Report the top query by total elapsed
  contribution by `query_id`, and if one query is most of the workload, say so rather than rating
  the cluster on it.
- **Do not diagnose a named query here.** Route to `redshift-query-tuning`.

## Findings output

| # | Area | Finding | Rating | Recommendation |
|---|------|---------|--------|----------------|
| 1 | Query performance | Queue time 4,182s of 22,900s elapsed = 18% over 7 days | RED | Enable Concurrency Scaling on the default queue, or move to Auto WLM |
| 2 | Query performance | 6.2% of queries spilled to local disk | RED | Address at the table: see table design findings 1 and 2 |
| 3 | Query performance | p99 612s against p50 0.8s on `SELECT` | AMBER | Identify the tail by `query_id` and route to query tuning |
| 4 | Query performance | Workload posture could not be assessed: `SYS:MONITOR` not held | UNKNOWN | Grant `sys:monitor` and re-run |

## Reference links

- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_QUERY_HISTORY`, `SYS_QUERY_DETAIL`, `SYS_QUERY_EXPLAIN`, `SYS_SESSION_HISTORY`; available on clusters and serverless workgroups
- [Simplify Amazon Redshift monitoring using the new unified SYS views](https://aws.amazon.com/blogs/big-data/simplify-amazon-redshift-monitoring-using-the-new-unified-sys-views/) — `planning_time`, `lock_wait_time`, `remote_read_io`, `local_read_io`; `SYS_*` logs the user-submitted query rather than the rewritten one
- [System monitoring (provisioned only)](https://docs.aws.amazon.com/redshift/latest/dg/c_intro_system_views.html) — `STL_ALERT_EVENT_LOG`, `SVL_QUERY_SUMMARY`, `SVCS_` are provisioned-only
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `SYS_*` only on Multi-AZ
- [Setting query queues (serverless)](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-workgroup-query-queues.html) — the ten unsupported WLM keys and unsupported actions
- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) — Concurrency Scaling eligibility above 32 nodes on `rg.12xlarge` by resize path
- [Why can't I match query IDs across system tables](https://repost.aws/knowledge-center/redshift-query-id-match-tables) — `query_id` in `SYS_*` versus `query` in `STL_`/`SVL_`
