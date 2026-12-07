# Report Generation

The section order below is **a contract, not a suggestion**. Write every section; when one is
empty, write the placeholder rather than dropping the heading.

Output file: `redshift-query-tuning-<query_id>-<YYYY-MM-DD>-<HHMM>.md` in the workspace.

Reporting conventions shared across Redshift APEX skills are canonical in
[`../../redshift-operation-review/references/reporting-conventions.md`](../../redshift-operation-review/references/reporting-conventions.md).
Load it. The rules below are the query-tuning deltas.

---

## Before you write: three gates

### Gate 1 — Finding List first

Build the Finding List from `analysis-flow.md` **before** drafting prose. It is the single
source of truth for what you concluded. Every claim in the report traces to a row in it.

If a row cannot name a value you read and where you read it, it is not a finding. Move it to
Gaps.

### Gate 2 — No number you cannot derive

Every quantitative claim must show its arithmetic inline or in a comment.

| Allowed | Not allowed |
|---|---|
| "the broadcast moved 41.2M rows (`input_rows` on step 6)" | "this will be roughly 3x faster" |
| "18,400 blocks spilled to local disk" | "this should cut runtime in half" |
| "scan read 2.1B rows to return 84K (0.004%)" | "significant improvement expected" |

**Expected improvement is the single most tempting place to hallucinate.** State the mechanism
and the magnitude of what is removed, not a predicted speedup:

> Aligning `DISTKEY` on `order_id` removes the broadcast of 41.2M inner rows observed on
> step 6. The step accounted for 71% of `execution_time`.

That is derivable. "3x faster" is not.

### Gate 3 — Query text normalization

**Never paste raw query text.** `SYS_QUERY_TEXT` and the `STL_` query views carry literal
values from `INSERT`/`UPDATE`/`DELETE` statements, and the report is a shared artifact.

Normalize before including any SQL:

1. Collapse whitespace and newlines
2. Replace every literal with `?` — string, numeric, and date literals alike
3. Truncate to a length that conveys shape (roughly 500 characters) and mark the truncation
4. Never quote a literal value, even one that looks harmless

```
SELECT o.id, c.name FROM orders o JOIN customers c ON o.cust_id = c.id
WHERE o.order_date >= ? AND o.region = ? ORDER BY o.order_date LIMIT ?
```

If the user pasted the SQL themselves, you may echo their version — they already have it. What
you must not do is extract literals from the system views into the report.

---

## Section order

### ① Query Overview

A metadata table, then the time breakdown.

```markdown
## Query Overview

| | |
|---|---|
| Query ID | 123456 |
| Target | serverless workgroup `analytics-wg` |
| Region | us-east-1 |
| Database | prod |
| Query type | SELECT |
| Status | completed |
| Analyzed | 2026-08-19 15:40 |
| Result cache hit | false |

### Time breakdown

| Stage | Duration | Share |
|---|---|---|
| Planning | 0.12 s | 0.3% |
| Compile | 0.41 s | 1.0% |
| Queue | 0.00 s | 0.0% |
| Execution | 39.8 s | 98.7% |
| **Total elapsed** | **40.3 s** | **100%** |

Normalized SQL:

```
SELECT ... WHERE o.order_date >= ? AND o.region = ? ...
```
```

**The share column is mandatory.** Absolute durations without shares invite the reader to
optimize the wrong stage.

If `result_cache_hit` is true, this section is the whole report — state that the execution
measured cache retrieval and that no tuning conclusion can be drawn, then stop.

### ② Evidence

The Finding List, verbatim. This is what makes the analysis auditable.

```markdown
## Evidence

| # | Pattern | Evidence | Value read | Source | Severity |
|---|---|---|---|---|---|
| 1 | C | Spill to local disk on hash step | 18,400 blocks | `SYS_QUERY_DETAIL` step 4 | HIGH |
| 2 | A | `DS_BCAST_INNER` on join, 41.2M inner rows | 41,203,884 `input_rows` | `SYS_QUERY_EXPLAIN` node 7 / `SYS_QUERY_DETAIL` step 6 | HIGH |
| 3 | F | Statistics stale on `fact_orders` | `stats_off` 34 | `SVV_TABLE_INFO` | MEDIUM |

### Dominant steps

| Step | Name | Duration | Share of execution | input_rows | output_rows |
|---|---|---|---|---|---|
| 6 | broadcast | 28.2 s | 71% | 41,203,884 | 41,203,884 |
| 4 | hash | 7.1 s | 18% | 41,203,884 | 2,410 |

### Tables involved

| Table | diststyle | sortkey1 | tbl_rows | skew_rows | unsorted | stats_off |
|---|---|---|---|---|---|---|
| `fact_orders` | EVEN | — | 2,104,882,001 | 1.02 | 4 | 34 |
| `dim_customer` | KEY(cust_id) | cust_id | 41,203,884 | 1.11 | 0 | 2 |
```

**Cross-check before writing any count.** Return to the query result and enumerate the rows
rather than writing a number from memory. A count that does not match the evidence table
destroys the reader's trust in everything else.

### ③ Bottleneck Analysis

One subsection per pattern, ordered by severity. Each states why the evidence **establishes**
the pattern rather than merely suggesting it.

```markdown
## Bottleneck Analysis

### Pattern A — Data redistribution (HIGH)

The plan shows `DS_BCAST_INNER` at node 7, and step 6 in `SYS_QUERY_DETAIL` confirms the
broadcast moved 41,203,884 inner rows over 28.2 s — 71% of execution time. `dim_customer` is
`KEY(cust_id)` distributed while `fact_orders` is `EVEN`, so the join on `cust_id` cannot be
satisfied locally and the inner side is broadcast to every node.

This establishes the pattern rather than suggesting it: the label identifies the shape, and
the step timing confirms it dominates the query.
```

If a pattern is suspected but not established, it does **not** appear here. It goes in Gaps.

### ④ Remediation

Ordered by expected impact. Each entry carries five fields.

```markdown
## Remediation

Ordered by expected impact. **All SQL below is for the customer to run.** This assessment is
read-only and executes none of it.

### 1. Refresh statistics on `fact_orders` — addresses Pattern F

```sql
ANALYZE fact_orders;
```

- **Mechanism** — `stats_off` is 34, so the planner is estimating from stale row counts.
- **Blast radius** — low. `ANALYZE` is a read-mostly scan and does not lock the table for
  reads or writes.
- **Do this first** — it is the cheapest action, and a corrected plan may change which of
  the remaining findings still applies.

### 2. Align the distribution key on `fact_orders` — addresses Pattern A

```sql
ALTER TABLE fact_orders ALTER DISTKEY cust_id;
```

- **Mechanism** — removes the broadcast of 41.2M inner rows observed on step 6.
- **Blast radius** — **HIGH.** This rewrites a 2.1B-row table and holds a lock for the
  duration. Schedule it in a maintenance window.
- **Tradeoff** — optimizes joins on `cust_id` and may penalize joins on other keys. Review
  the other queries against this table before committing.
- **Note** — `fact_orders` is currently `EVEN`, not `AUTO`, so this does not opt the table
  out of automatic table optimization.
```

**Ordering rule.** Cheap and reversible before expensive and locking, unless a locking fix is
the only thing that addresses a HIGH finding. When a cheap fix might invalidate a later
finding — as statistics refresh can — say so and recommend re-measuring between steps.

**Conflict rule.** When two fixes pull against each other (Pattern A wants a `DISTKEY`,
Pattern D wants `EVEN`), do **not** list both as if independent. State the conflict, pick one,
and give the reason.

### ⑤ Gaps

What could not be determined, and what would settle it.

```markdown
## Gaps

- **Whether this runtime is typical.** One execution is one sample; concurrency and data
  volume vary. To establish a baseline, compare `elapsed_time` across the last 20 executions
  of this statement shape in `SYS_QUERY_HISTORY`.
- **Whether the `fact_orders` scan could filter earlier.** The query was supplied without the
  surrounding application logic, so it is unclear whether the date range can be narrowed at
  the source.
- **`STL_ALERT_EVENT_LOG` was not consulted.** The target is a serverless workgroup, where
  `STL_` views are unavailable.
```

**A gap is a finding about the analysis, not a failure to report.** Naming it is what keeps
the reader from over-trusting the rest.

---

## Footer

Close every report with:

```markdown
---

*Generated by a Redshift APEX skill. This is a draft for human review — validate every
recommendation against your own environment before acting on it. All remediation SQL is for
the customer to run; this assessment executed none of it.*
```

---

## Anti-patterns

| Anti-pattern | Why it fails |
|---|---|
| Predicting a speedup multiple | Not derivable from the evidence. State what is removed instead. |
| Recommending a table change for a compile-bound or queue-bound query | Phase 1 exists to prevent exactly this. |
| Listing a pattern with no metric behind it | Turns a diagnosis into a guess wearing a report's clothes. |
| Pasting raw query text | Leaks literal values into a shared artifact. |
| Proposing `ALTER` on an `AUTO` table without noting the opt-out | Silently disables automatic table optimization. |
| Writing a count from memory | Cross-check against the data first. |
| Presenting one execution as the steady state | Concurrency and data volume vary between runs. |
| Omitting the blast radius on a locking operation | The customer needs it to schedule the work. |
