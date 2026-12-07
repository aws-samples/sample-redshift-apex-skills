# Query patterns

## The decision

**How to write SQL that Redshift executes well.** Join shape, predicate placement, aggregation strategy,
materialized views, and the PostgreSQL habits that do not transfer.

This file covers **design judgment about query shape**. For SQL **syntax** — what a function is called,
what DDL is valid, how `COPY` options work — defer to the `redshift-guide` skill. For diagnosing a
specific slow query against a live cluster, route to `redshift-query-tuning`.

## Decision rules

### Join shape

| Situation | Approach |
|---|---|
| Fact joined to dimension on a high-cardinality key | Distribute the fact on that key; the dimension `ALL` if small |
| Two large facts joined | Distribute both on the **same** join column, or accept redistribution |
| Join predicate on a computed expression | Materialize the expression as a column and distribute on it |
| Many small dimensions | `DISTSTYLE ALL` on each; joins become local |

The single rule that matters: **a join needs matching rows on the same slice.** If they are not there,
Redshift moves them, and that movement is usually the dominant cost. Distribution style is how you avoid
it — see [`table-design.md`](table-design.md).

### Predicates

- **Filter on the leading columns of the sort key** to get block pruning. A compound sort key prunes only
  on a leading prefix, so filtering on the second column alone does nothing.
- **Do not wrap a sort-key column in a function.** `WHERE date_trunc('day', event_ts) = '...'` cannot
  prune; `WHERE event_ts >= '...' AND event_ts < '...'` can.
- **Push predicates down** to external tables. A filter applied after a Spectrum scan still pays for the
  full scan, because Spectrum bills on bytes scanned.
- **Avoid `SELECT *`** on wide tables. Columnar storage means unreferenced columns are never read — that
  advantage is discarded by `SELECT *`.

### Aggregation

- **Aggregate before joining** where semantics allow. Joining two large tables and then aggregating moves
  far more data than aggregating then joining.
- **`GROUP BY` on a distribution key** aggregates locally, with no redistribution.
- **Approximate counting** (`APPROXIMATE COUNT(DISTINCT ...)`) is much cheaper than exact when an estimate
  is acceptable. Decide whether it is; do not default either way.

### Materialized views

| Situation | Choice |
|---|---|
| An expensive aggregation queried far more often than the base data changes | Materialized view, with autorefresh |
| Base data changes constantly and freshness matters | Not a materialized view; the refresh cost dominates |
| A dashboard hitting the same rollup all day | Materialized view |
| An ad hoc exploratory query | Not worth materializing |

Two cautions:

- **A stale materialized view is a correctness problem disguised as a performance win.** The query is
  fast and the answer is wrong. Pair every materialized view with autorefresh or a scheduled refresh, and
  monitor staleness.
- **Materialized views created `BACKUP NO` are not retained through a classic resize** when the target
  node type is not RG or RA3. If a migration is possible, that is a data-loss surface.

### Cursors

Cursors have documented result-set ceilings that differ by shape:

- **Serverless** has a maximum total cursor result set size of **150,000 MB**.
- **RG nodes have different supported cursor sizes** from RA3 and DC2. If a workload relies heavily on
  cursors and hits a limit on RG, the documented remedy is a larger RG node type with proportionally
  fewer nodes.

A cursor-heavy design is worth reconsidering before it becomes a sizing constraint. `UNLOAD` to S3 is
usually the better pattern for extracting large result sets.

## Tradeoffs

| Choice | What it buys | What it costs |
|---|---|---|
| Aggregating before joining | Much less data moved | Only valid when semantics allow it |
| `APPROXIMATE COUNT(DISTINCT)` | Far cheaper | An estimate, not an exact answer |
| Materialized view | Fast repeated reads | Refresh cost, storage, staleness risk |
| Columnar external formats | Cheaper Spectrum scans | Upstream conversion pipeline |
| Parameterized SQL | Plan reuse, less compile time | Slightly more client complexity |
| Explicit predicates on the sort key | Block pruning | Queries must be written to the physical design |

## Common mistakes

**Wrapping a sort-key column in a function.** Symptom: full scans despite a sort key. Rewrite as a range
predicate.

**`SELECT *` on a wide table.** Symptom: I/O far larger than the result. Columnar storage only helps if
you name the columns.

**Embedding literals instead of parameters.** Symptom: high compile time share, because every distinct
literal produces a new plan. Parameterize.

**Trusting an unenforced constraint.** `UNIQUE`, `PRIMARY KEY`, and `FOREIGN KEY` are **informational only
and not enforced** on Redshift. The optimizer believes them, so a declared constraint the data violates
produces **wrong results**, not just slow ones. This is the most dangerous item on this list.

**PostgreSQL habits that do not transfer.** No `CREATE INDEX`, no sequences, `pg_catalog` is incomplete,
and `SUBSTR()` is leader-node-only — use `SUBSTRING()` on columns. Defer to `redshift-guide` for the full
set; the point here is to **assume divergence and verify** rather than answering from PostgreSQL habit.

**Filtering after a Spectrum scan.** Symptom: Spectrum spend unrelated to result size. Push the predicate
down and partition the external table.

**Building a materialized view and never refreshing it.** Symptom: fast dashboards showing last month's
numbers.

## Verifying the choice

| What to check | Where |
|---|---|
| Whether redistribution happens | The plan — `SYS_QUERY_EXPLAIN`, or `redshift-query-tuning` |
| Time split across planning, compile, queue, execution | `SYS_QUERY_HISTORY` |
| Whether the query spilled | `SYS_QUERY_DETAIL` |
| Optimizer alerts such as missing statistics or nested loops | `STL_ALERT_EVENT_LOG` — **provisioned single-AZ only** |
| Materialized view staleness and refresh history | `SVV_MV_INFO`, `SYS_MV_REFRESH_HISTORY` |
| Whether a rewrite actually helped | Measure before and after; `redshift-query-tuning` for one query, Test Drive for a workload |

`SYS_*` views work on all three tiers. `STL_ALERT_EVENT_LOG` and `SVV_MV_INFO` do not exist on
**provisioned Multi-AZ**, which supports `SYS_*` only — so optimizer alerts and materialized view
definitions are unavailable there.

## Serverless versus provisioned

Query design is **the same on both**. The optimizer, distribution semantics, sort key pruning, and join
strategies do not differ.

Differences that touch query design:

- **Cursor ceilings differ.** Serverless caps total cursor result set size at 150,000 MB; RG cursor sizes
  differ from RA3 and DC2.
- **Diagnostic depth differs.** `SVL_QUERY_SUMMARY`, `SVL_QUERY_REPORT`, and `STL_ALERT_EVENT_LOG` exist
  only on provisioned single-AZ. Serverless and Multi-AZ have the `SYS_*` path, which answers most
  questions but not all.
- **Scaling response differs.** On serverless a heavy query may cost more RPU rather than queueing. That
  makes an inefficient query a **cost** problem as much as a latency one.

## Reference links

- [Considerations when using Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-usage-considerations.html) — the 150,000 MB maximum total cursor result set size and `DECLARE` behaviour
- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) — RG cursor sizes differ from RA3 and DC2, with the documented remedy; RG runs the data lake query engine on compute nodes, affecting Spectrum-heavy queries
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_QUERY_EXPLAIN`, `SYS_QUERY_DETAIL`, `SYS_MV_REFRESH_HISTORY`, `SYS_EXTERNAL_QUERY_DETAIL` on both shapes
- [System monitoring (provisioned only)](https://docs.aws.amazon.com/redshift/latest/dg/c_intro_system_views.html) — `STL_ALERT_EVENT_LOG`, `SVL_QUERY_SUMMARY`, `SVL_QUERY_REPORT` are provisioned-only
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `SVV_` and the legacy families are unavailable on Multi-AZ
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — `BACKUP NO` materialized views are not retained through classic resize to non-RG/RA3 targets
- [Simplify Amazon Redshift monitoring using the new unified SYS views](https://aws.amazon.com/blogs/big-data/simplify-amazon-redshift-monitoring-using-the-new-unified-sys-views/) — `planning_time`, `lock_wait_time`, `remote_read_io`, `local_read_io`; `SYS_*` logs the user-submitted query rather than the rewritten one
