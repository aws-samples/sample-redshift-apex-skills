---
name: redshift-query-tuning
description: Diagnose why a specific Amazon Redshift query is slow and produce prioritized, evidence-backed remediation. Walks the time breakdown (planning, compile, queue, execution), segment and step durations, the execution plan, and the table design behind it, then maps the evidence to named bottleneck patterns — data redistribution, unnecessary I/O, disk spill, skew, ineffective sort key, stale statistics, compile overhead. Use whenever someone names or can identify one query and asks why it is slow — "analyze query 123456", "this used to take 2 minutes", "what is the bottleneck", "why did this report time out" — even if they never say "tuning". Works on provisioned and serverless. Read-only — proposes ALTER TABLE and VACUUM as commands for the customer to run, never executes them. Not for environment-wide audits (redshift-operation-review), cost (redshift-cost-intelligence), inventory (redshift-recon), migration (redshift-migration-check), or design advice with no live query (redshift-best-practices).
allowed-tools: Read, Grep, Glob
---

# Redshift Query Tuning

## Overview

Take one query, establish where its time actually goes, name the bottleneck, and propose
fixes ordered by expected impact. Every conclusion is tied to a metric you read.

The failure mode this skill exists to prevent is the plausible-sounding guess: "add a sort
key" offered without evidence that scan I/O is the problem.

> Access Model: **read-only, advisory**.
> CAN — `SELECT` against `SYS_*`/`SVV_*`/`SVL_*`, read table metadata, generate a report.
> CANNOT — run `ALTER TABLE`, `VACUUM`, `ANALYZE`, or any DDL/DML. Those are surfaced as
> commands for the customer to run out of band, with their blast radius stated.

## When to use

- "Analyze query 123456"
- "This query takes 4 minutes and used to take 30 seconds"
- "Where is the bottleneck in this SQL?"
- "Why did this dashboard query time out?"
- "Validate my tuning theory before I change the table"

**Do NOT use for:**

- Environment-wide performance posture across 10 areas — `redshift-operation-review`
- Cost or right-sizing questions — `redshift-cost-intelligence`
- "What are we running?" — `redshift-recon`
- "Should we move to RA3?" — `redshift-migration-check`
- "How do I choose a distribution key?" with no live query — `redshift-best-practices`
- Writing new SQL, or debugging a SQL syntax error
- COPY / load failures and load throughput — those read `SYS_LOAD_*`, a different diagnostic
  path. Say so and stop rather than half-applying this skill.

## Step 0 — Pre-flight

**Action 1 — Establish the deployment type and system-view tier.**

**STOP.** This determines which views you can read at all.

| Target | Tier | Use |
|---|---|---|
| Provisioned, Multi-AZ | `sys-strict` | `SYS_QUERY_HISTORY`, `SYS_QUERY_DETAIL`, `SYS_QUERY_EXPLAIN` — **no `SVV_TABLE_INFO`**, and no `STL_/STV_/SVL_/SVCS_` |
| Serverless workgroup | `sys-only` | the `SYS_*` views above, plus `SVV_TABLE_INFO` |
| Provisioned, single-AZ | `full` | the above, plus `SVL_QUERY_SUMMARY`, `SVL_QUERY_REPORT`, `STL_ALERT_EVENT_LOG` |

**On `sys-strict` the table-design half of the analysis is unavailable.** `SVV_TABLE_INFO`
supplies diststyle, sortkey, skew, unsorted, and stats staleness — the evidence behind the
data-redistribution, ineffective-sort-key, and stale-statistics patterns. Without it, report
those patterns as `UNKNOWN` with the reason, and confine the diagnosis to what the `SYS_*`
time breakdown and plan actually show. Do not infer a table-design bottleneck you have no
table-design evidence for.

**Default to `sys-only`.** The `SYS_*` path answers most questions and works everywhere.
Escalate to the `full` tier only when you have confirmed single-AZ provisioned *and* the
`SYS_*` evidence was inconclusive. `STL_ALERT_EVENT_LOG` is the one that earns the escalation
— it names nested loops, missing statistics, and overly selective filters directly.

**Action 2 — Obtain the query identity.**

Accept a `query_id`, or a SQL text the user wants located. If given SQL, find candidate
executions rather than guessing:

```sql
SELECT query_id, query_type, status, user_id, database_name,
       start_time, end_time, elapsed_time, result_cache_hit
FROM sys_query_history
WHERE start_time > DATEADD(hour, -24, GETDATE())
  AND query_text ILIKE '%<distinctive fragment>%'
ORDER BY elapsed_time DESC
LIMIT 20;
```

If more than one candidate matches, **STOP and ask which one**. Do not analyze the slowest
by default — the user may care about a typical run, not the worst.

**Action 3 — Check the visibility ceiling.**

If the query belongs to another user and you get zero rows, the connected identity likely
lacks the `SYS:MONITOR` role. Report that as the cause rather than concluding the query does
not exist. Granting it is a persistent write — **surface, do not run**:

```sql
-- run by the customer, out of band
GRANT ROLE sys:monitor TO "IAM:<role-or-user-name>";
```

**Action 4 — Reject a cache hit.**

**STOP** if `result_cache_hit` is true. That execution measured cache retrieval, not query
work, and tuning conclusions drawn from it are meaningless. Say so and ask for a
non-cached execution.

## Analysis phases

**Loading the reference file is mandatory, not advisory.** Read
[references/analysis-flow.md](references/analysis-flow.md) before running a phase's checks —
it carries the exact SQL and the per-field reading guide. The verified API calls, SQL, and edge
cases live there; a check run from memory is how a command that does not exist reaches a
customer report.

The shape is:

| Phase | Question | Primary source |
|---|---|---|
| 1 | Which stage consumed the time? | `SYS_QUERY_HISTORY` |
| 2 | Which segment and step, and with what I/O and skew? | `SYS_QUERY_DETAIL` |
| 3 | What did the planner decide, and did it warn? | `SYS_QUERY_EXPLAIN` |
| 4 | What is the physical design of the tables involved? | `SVV_TABLE_INFO` |
| 5 | (escalation, single-AZ provisioned) What did the engine flag? | `STL_ALERT_EVENT_LOG` |

**Phase 1 is a gate, not a formality.** If `queue_time` or `compile_time` dominates, the
bottleneck is not table design and Phases 2-4 will mislead you. Route on the stage:

- `queue_time` dominant → concurrency and WLM, not the query. Report it and note that
  `redshift-operation-review` owns WLM posture.
- `compile_time` dominant → first-execution compile overhead. Check whether repeat
  executions are fast before proposing anything.
- `planning_time` dominant → unusual; check for very large plans or many table references.
- `execution_time` dominant → continue to Phase 2.

**Always read the reference file for a phase before running its checks.**

## Bottleneck patterns

Seven named patterns, each with symptoms, the metric evidence that establishes it, and a fix
template. Full detail in [references/bottleneck-patterns.md](references/bottleneck-patterns.md).

| ID | Pattern | Established by |
|---|---|---|
| A | Data redistribution / inefficient join | `DS_BCAST_INNER`, `DS_DIST_BOTH`, `DS_DIST_ALL_INNER`, nested loop in the plan |
| B | Unnecessary I/O | high `input_rows` vs low `output_rows`, range-restricted scan not engaged, large `blocks_read` |
| C | Disk spill | non-zero spilled blocks to local or remote disk |
| D | Data or time skew | elevated `data_skewness` / `time_skewness`, elevated `skew_rows` |
| E | Ineffective sort key | sort key present but no range-restricted scan, high `unsorted`, function applied to the sort-key column |
| F | Stale statistics | high `stats_off`, planner row estimates far from actual |
| G | Compile overhead | `compile_time` dominant, first-execution only |

**Assign each finding exactly one pattern.** A query can exhibit several patterns, but one
piece of evidence maps to one pattern — do not count the same spill under both C and B.

## Output

`redshift-query-tuning-<query_id>-<YYYY-MM-DD>-<HHMM>.md` in the workspace.
`allowed-tools` pre-approves only file reads, so writing the report asks the user first. That
prompt is intended.

Structure is a contract, not a suggestion. See
[references/report-generation.md](references/report-generation.md).

```
① Query Overview            identity, time breakdown, cache status
② Evidence                  the metrics that drove the conclusion, with a Finding List
③ Bottleneck Analysis       pattern(s), severity, why the evidence establishes it
④ Remediation               ordered by expected impact, each with SQL + blast radius
⑤ Gaps                      what could not be determined and why
```

No 0-100 score. A query's duration has no absolute yardstick — 5 seconds is fast or slow
depending on the workload. Severity per finding (HIGH / MEDIUM / LOW) plus an ordered
remediation list carries the same information honestly.

## Rules

1. **Do NOT call any tools when this skill is first activated.** Wait for the user to ask.
2. **Show every SQL statement to the user before executing it.**
3. **Read the phase's reference file before running its checks.**
4. **Do NOT execute `ALTER TABLE`, `VACUUM`, `ANALYZE`, or any DDL/DML.** Surface them with
   blast radius. `ALTER TABLE ... ALTER DISTKEY` and `VACUUM FULL` take locks on the table;
   on a production table that is an outage decision belonging to the customer.
5. **Do NOT retry a failed command more than once.**
6. **Never state an expected improvement as a number you cannot derive.** "This removes a
   broadcast of 40M rows" is derivable from `input_rows`. "This will be 3x faster" is not.
7. **Never paste raw query text into the report.** Normalize it: collapse whitespace, replace
   literals with `?`, truncate. Literal values in a shared report are a data leak.
8. **Use at least 120 second timeouts.** `SYS_QUERY_DETAIL` on a large query is slow.
9. **One pattern per finding.** No double-counting.

## Gotchas

1. **`result_cache_hit = true` invalidates the analysis.** Caught in Step 0 Action 4 — but
   re-check if the user supplies a different `query_id` mid-session.
2. **`SYS_*` retention is bounded.** A `query_id` older than the retention window returns
   zero rows **with no error**. Zero rows is not "query not found" — state the window.
3. **`STL_/SVL_/STV_/SVCS_` are provisioned single-AZ only.** On Multi-AZ or serverless they
   are unavailable. Do not attempt them without confirming the tier.
4. **CTAS, `INSERT ... SELECT`, and stored procedures produce multiple rows** in
   `SYS_QUERY_DETAIL` across child query sequences. Aggregate per child sequence; do not read
   the first row as the whole query.
5. **One execution is one sample.** Concurrency, data volume, and cache state vary between
   runs. Say so rather than presenting a single execution as the steady state.
6. **A function on the sort-key column defeats the sort key.** `WHERE DATE_TRUNC('month', d)
   = '2026-08-01'` cannot use a sort key on `d`; the equivalent range predicate can. Check
   the predicate shape before concluding the sort key is wrong.
7. **`DATEADD`/`DATEDIFF` take the unit first.** `DATEADD(day, -30, GETDATE())`.
8. **`AUTO` diststyle/sortkey means Redshift is managing the design.** Proposing a manual
   `ALTER` on an `AUTO` table opts it out of automatic optimization. Say so in the tradeoff.
9. **`SVV_TABLE_INFO` covers only the current session's database.** A cross-database query
   needs a pass per database.

## Surfaces

- **Claude/Kiro skill:** this file (`SKILL.md`)

## Acknowledgments

- Bottleneck patterns and the phased analysis flow distill the Redshift Query Tuning
  approach and the `SYS_*` monitoring view reference.
- Report contract, Finding List, and score-reconciliation conventions are adapted from the
  APEX skill suite.
