# Bottleneck Patterns

Seven named patterns. Each entry gives the **symptoms**, the **evidence that establishes it**
(not merely suggests it), the **fix**, and the **tradeoff**.

Two rules govern their use:

1. **One piece of evidence maps to one pattern.** A spill is Pattern C. Do not also count it
   under B because it involved I/O.
2. **A pattern is established by evidence, not by plausibility.** If you cannot point at a
   metric, the pattern is a *hypothesis* and must be reported as a gap, not a finding.

Severity is assigned by consequence, not by pattern letter:

- **HIGH** — this is the dominant cost of the query; fixing it changes the outcome.
- **MEDIUM** — a real contributor, but not dominant.
- **LOW** — present, small, worth noting.

---

## Pattern A — Data redistribution / inefficient join

**Symptoms**

- The execution plan contains `DS_BCAST_INNER`, `DS_DIST_BOTH`, or `DS_DIST_ALL_INNER`
- A nested loop join appears where a hash or merge join was expected
- A broadcast or redistribution step carries a large `input_rows`

**What the plan labels mean**

| Label | Meaning |
|---|---|
| `DS_BCAST_INNER` | The inner table is broadcast to every node. Cost scales with inner size × node count. |
| `DS_DIST_BOTH` | Both sides are redistributed. The most expensive shape. |
| `DS_DIST_ALL_INNER` | The outer table is `ALL`-distributed, forcing the entire inner table onto one slice. Serializes work. |
| `DS_DIST_NONE` | No redistribution needed. This is the target state. |
| `DS_DIST_INNER` | Only the inner side is redistributed. Better than a broadcast. |

**Established by** — the label present in `SYS_QUERY_EXPLAIN` **and** a matching
broadcast/redistribution step in `SYS_QUERY_DETAIL` with meaningful `input_rows`. A label on a
step that moved 40 rows is not the bottleneck; say so.

**Fix**

```sql
-- Align the join key with the distribution key on both sides
ALTER TABLE <table> ALTER DISTKEY <join_column>;

-- Or make the small side ALL-distributed (dimension tables only)
ALTER TABLE <small_dim> ALTER DISTSTYLE ALL;
```

**Tradeoff and blast radius**

- `ALTER DISTKEY` rewrites the table and takes a lock. On a large production table this is
  an outage-window decision.
- A distribution key optimizes the joins that use it and can penalize others. Name which
  queries benefit and which may regress.
- `DISTSTYLE ALL` copies the table to every node. It costs storage on every node and slows
  writes. Only viable for genuinely small, slow-changing dimensions.
- If the table's `diststyle` is `AUTO`, a manual `ALTER DISTKEY` **opts the table out of
  automatic table optimization**. State that.

---

## Pattern B — Unnecessary I/O

**Symptoms**

- `input_rows` on a scan step is far larger than `output_rows`
- Range-restricted scan is not engaged on a filtered scan
- Large `blocks_read` relative to the result size

**Established by** — the input/output ratio **and** confirmation that a filter exists in the
query that could have reduced the scan. A scan reading everything because the query genuinely
needs everything is not a defect.

**Fix**

```sql
-- Make the filter column the leading sort key
ALTER TABLE <table> ALTER COMPOUND SORTKEY(<filter_column>, ...);
```

Then re-sort so the new key takes effect on existing data:

```sql
-- Run by the customer. VACUUM FULL is I/O-heavy and can run for hours on a large table.
VACUUM FULL <table>;
```

**Tradeoff and blast radius**

- `VACUUM FULL` competes with production workload for I/O. Schedule it.
- A sort key helps the predicates it matches and nothing else.
- Check first whether the query can filter earlier, or whether a materialized view would
  serve the access pattern. Changing the table is not always the cheapest fix.

---

## Pattern C — Disk spill

**Symptoms**

- Non-zero spilled blocks to local disk, or to remote disk (worse)
- A hash, aggregate, or sort step with a large working set

**Established by** — non-zero spill counters in `SYS_QUERY_DETAIL` on a specific step.

**Fix — in order of preference**

1. Reduce the intermediate result. Push predicates earlier, project fewer columns, or split
   the query.
2. Pre-compute the expensive aggregation as a materialized view.
3. Give the query more memory — via WLM queue assignment on provisioned, or a higher base
   RPU on serverless. This is an environment change, not a query change; note that
   `redshift-operation-review` owns WLM posture.

**Tradeoff**

- Remote-disk spill is substantially worse than local. Distinguish them in the finding.
- A materialized view adds refresh cost and staleness. State the refresh strategy alongside
  the proposal.
- Raising memory shifts capacity away from other queries. It is not free.

---

## Pattern D — Data or time skew

**Symptoms**

- Elevated `data_skewness` or `time_skewness` on a step
- Elevated `skew_rows` on a table in `SVV_TABLE_INFO`

**Established by** — the skew metric on the step **and** the table's distribution style. Skew
on an `EVEN`-distributed table has a different cause than skew on a `KEY`-distributed one.

**Fix**

```sql
-- Distribute on a higher-cardinality, evenly-distributed column
ALTER TABLE <table> ALTER DISTKEY <higher_cardinality_column>;

-- Or stop distributing on a key at all, when the table rarely joins on it
ALTER TABLE <table> ALTER DISTSTYLE EVEN;
```

**Tradeoff and blast radius**

- Same rewrite-and-lock cost as Pattern A.
- Moving to `EVEN` removes skew but reintroduces redistribution for joins that relied on the
  key. Check Pattern A before recommending it — the two fixes can conflict, and when they
  do, say so instead of proposing both.
- Skew driven by genuine data distribution (one tenant holding most rows) may not be fixable
  by key choice. Say so rather than proposing a key that will not help.

---

## Pattern E — Ineffective sort key

**Symptoms**

- A sort key exists but range-restricted scan is not engaged
- High `unsorted` percentage in `SVV_TABLE_INFO`
- A function is applied to the sort-key column in the predicate

**Established by** — sort key present, range-restricted scan absent, **and** an identified
cause among: stale sort order, predicate shape, or wrong column.

**Three distinct causes, three different fixes.** Do not collapse them.

**Cause 1 — stale sort order.** `unsorted` is high. The key is right; the data is not sorted.

```sql
VACUUM <table>;      -- run by the customer
```

**Cause 2 — predicate shape.** A function on the sort-key column prevents its use. This is a
**query fix, not a table fix**, and it is the cheapest of the three.

```sql
-- Before: the sort key on `d` cannot be used
SELECT * FROM sales WHERE DATE_TRUNC('month', d) = '2026-08-01';

-- After: the same rows, expressed as a range
SELECT * FROM sales WHERE d >= '2026-08-01' AND d < '2026-09-01';
```

**Cause 3 — wrong column.** The sort key does not match the predicates the workload uses.

```sql
ALTER TABLE <table> ALTER COMPOUND SORTKEY(<column_actually_filtered>, ...);
```

**Tradeoff**

- Prefer Cause 2 when it applies. Rewriting a predicate costs nothing and locks nothing.
- For compound sort keys, column order matters: the leading column is the one that
  restricts. A key whose leading column is never filtered on is close to useless.
- If `sortkey` is `AUTO`, a manual `ALTER` opts the table out of automatic optimization.

---

## Pattern F — Stale statistics

**Symptoms**

- High `stats_off` in `SVV_TABLE_INFO`
- Planner row estimates diverge widely from actual `output_rows`
- The plan chose a join order or method that the actual cardinalities do not justify

**Established by** — `stats_off` **and** an observed estimate-vs-actual divergence. `stats_off`
alone on a table the query barely touches is not the bottleneck.

**Fix**

```sql
ANALYZE <table>;     -- run by the customer
```

**Tradeoff**

- Cheap and low-risk relative to the other patterns. When it applies, it usually belongs at
  the top of the remediation order.
- If statistics go stale repeatedly, the real finding is that the maintenance schedule is
  not keeping up — an operational issue, not a query one.

---

## Pattern G — Compile overhead

**Symptoms**

- `compile_time` dominates the breakdown in `SYS_QUERY_HISTORY`
- The pattern appears on first execution and not on repeats

**Established by** — the stage breakdown **and** evidence that repeat executions of the same
statement are materially faster.

**Fix**

There is often nothing to fix. Compilation is a one-time cost per plan shape. Before
proposing anything, confirm whether the query runs repeatedly:

- If it runs on a schedule, the cost is amortized. Report it as informational.
- If every execution recompiles, look for a statement shape that varies per run —
  concatenated literals rather than parameters will defeat plan reuse.

**Tradeoff**

Do not propose table changes for a compile-bound query. That is the classic misdiagnosis this
pattern exists to prevent.

---

## Reporting the patterns

For each finding, state in this order:

1. **Pattern ID and name**
2. **Severity** — HIGH / MEDIUM / LOW, by consequence
3. **Evidence** — the metric, its value, and where you read it
4. **Why it establishes the pattern** — one sentence
5. **Fix** — the SQL, marked as customer-run
6. **Blast radius** — the lock, the duration, the tradeoff

If the evidence is suggestive but not conclusive, it is a **gap**, not a finding. Say what
additional evidence would settle it.
