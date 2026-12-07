# Analysis Flow

Five phases. Run them in order — Phase 1 is a gate that determines whether Phases 2-4 are
even relevant.

**Show every SQL statement to the user before executing it.** Use at least a 120 second
timeout.

---

## Phase 1 — Where did the time go?

The gate. If the time is not in execution, table design is not the answer.

```sql
SELECT
    query_id,
    query_type,
    status,
    user_id,
    database_name,
    elapsed_time,
    planning_time,
    compile_time,
    queue_time,
    execution_time,
    result_cache_hit,
    returned_rows,
    returned_bytes,
    start_time,
    end_time
FROM sys_query_history
WHERE query_id = <query_id>;
```

`elapsed_time` is the whole wall clock. The four component times decompose it.

**Route on the dominant stage.**

| Dominant | Meaning | Action |
|---|---|---|
| `result_cache_hit = true` | This execution measured cache retrieval | **STOP.** Ask for a non-cached execution. Nothing here is tunable. |
| `queue_time` | The query waited for a slot | Pattern is concurrency/WLM, not the query. Report and note `redshift-operation-review` owns WLM posture. Phases 2-4 will not help. |
| `compile_time` | Plan compilation | **Pattern G.** Check whether repeat executions are fast before proposing anything. |
| `planning_time` | Planning | Unusual. Look for very large plans or many table references. |
| `execution_time` | Actual work | Continue to Phase 2. |

Record the breakdown as absolute values **and** as a share of `elapsed_time`. A 400 ms
`compile_time` on a 6 minute query is noise; the same value on a 500 ms query is the whole
story.

---

## Phase 2 — Which segment and step?

```sql
SELECT
    query_id,
    child_query_sequence,
    stream_id,
    segment_id,
    step_id,
    step_name,
    table_id,
    COALESCE(table_name, '') || COALESCE(source, '') AS table_name,
    duration,
    input_rows,
    output_rows,
    blocks_read,
    local_read_io,
    remote_read_io,
    is_rrscan,
    data_skewness,
    time_skewness,
    spilled_block_local_disk,
    spilled_block_remote_disk,
    start_time,
    end_time
FROM sys_query_detail
WHERE query_id = <query_id>
ORDER BY child_query_sequence, stream_id, segment_id, step_id;
```

**Read it in this order.**

1. **Sort by `duration` descending** to find the dominant step. That step is the subject of
   the investigation; everything else is context.
2. **`input_rows` vs `output_rows`** on that step. A large gap means rows were read and
   discarded → Pattern B candidate.
3. **`is_rrscan`** on scan steps. `false` on a filtered scan means the range-restricted scan
   did not engage → Pattern B or E.
4. **`blocks_read`, `local_read_io`, `remote_read_io`** for I/O volume. Remote reads are
   materially more expensive than local.
5. **`spilled_block_local_disk`, `spilled_block_remote_disk`** — any non-zero value is
   Pattern C. Remote spill is worse than local; distinguish them.
6. **`data_skewness`, `time_skewness`** — elevated values are Pattern D.
7. **`step_name`** identifies what the step was doing (scan, hash, aggregate, broadcast,
   redistribute, sort). Carry it into the finding so the reader can locate it in the plan.

**`child_query_sequence` matters.** CTAS, `INSERT ... SELECT`, and stored procedure calls
produce multiple child sequences. Aggregate within each sequence and report per sequence — do
not read the first sequence as the whole statement.

---

## Phase 3 — What did the planner decide?

```sql
SELECT
    query_id,
    plan_node_id,
    plan_parent_id,
    plan_node,
    plan_info
FROM sys_query_explain
WHERE query_id = <query_id>
ORDER BY plan_node_id;
```

**Check, in order:**

1. **Warnings.** A warning at the head of a plan node is the planner telling you something
   directly. Read it before interpreting anything else.
2. **Redistribution labels** in `plan_info`:
   - `DS_BCAST_INNER` — inner table broadcast to every node
   - `DS_DIST_BOTH` — both sides redistributed, the most expensive shape
   - `DS_DIST_ALL_INNER` — outer is `ALL`-distributed, forcing the inner onto one slice
   - `DS_DIST_INNER` — only the inner redistributed
   - `DS_DIST_NONE` — no redistribution, the target state
3. **Join methods.** A nested loop where a hash or merge join was expected is a Pattern A
   signal.
4. **Estimated vs actual rows.** Compare the plan's estimates against Phase 2's
   `output_rows`. A wide divergence is Pattern F.

**A label alone does not establish Pattern A.** Cross-check against Phase 2: a broadcast step
that moved 40 rows is not the bottleneck. Pair the label with the step's `input_rows` and
`duration`.

---

## Phase 4 — What is the physical design?

For each table named in the dominant steps:

```sql
SELECT
    "database",
    "schema",
    "table",
    diststyle,
    sortkey1,
    sortkey_num,
    size,
    tbl_rows,
    skew_rows,
    skew_sortkey1,
    unsorted,
    stats_off,
    encoded
FROM svv_table_info
WHERE "table" IN (<tables from Phase 2>);
```

**Read for:**

| Field | Establishes |
|---|---|
| `diststyle` | Whether the join key is the distribution key. `AUTO(...)` means Redshift manages it. |
| `sortkey1`, `sortkey_num` | Whether the filtered column leads the sort key |
| `skew_rows` | Pattern D at the table level |
| `unsorted` | Pattern E cause 1 — stale sort order |
| `stats_off` | Pattern F |
| `encoded` | Whether compression is applied |
| `tbl_rows` | Denominator for judging the Phase 2 `input_rows` ratio |

**`AUTO` changes the recommendation.** A table whose `diststyle` or sortkey is `AUTO` is under
automatic table optimization. A manual `ALTER` opts it out. Note that in the tradeoff rather
than proposing the `ALTER` as though it were free.

**Sort-key effectiveness.** Combine Phase 2 and Phase 4:

- `is_rrscan = true` → the range-restricted scan engaged
- `input_rows` small relative to `tbl_rows` → the restriction was selective
- `input_rows` close to `output_rows` → the restriction was precise

All three together mean the sort key is working. Missing one tells you which cause of
Pattern E applies.

**Check the predicate shape before blaming the sort key.** A function applied to the sort-key
column (`DATE_TRUNC('month', d)`) prevents its use even when the key is correct. That is
Pattern E cause 2, and it is a query fix, not a table fix.

---

## Phase 5 — Escalation (single-AZ provisioned only)

**Only run this when all three hold:**

1. The target is a provisioned cluster
2. It is single-AZ (`STL_/STV_/SVL_/SVCS_` are **disabled** on Multi-AZ)
3. Phases 1-4 were inconclusive

`STL_ALERT_EVENT_LOG` is what earns the escalation — the engine names its own concerns.

```sql
SELECT query, slice, segment, step, event, solution, event_time
FROM stl_alert_event_log
WHERE query = <query_id>
ORDER BY event_time;
```

Typical events include a nested-loop join, missing statistics, an overly selective filter, a
very large broadcast, and a distribution-key skew warning. Each carries a `solution` string
from the engine.

**Treat these as evidence, not as the report.** Map each event to a pattern in
`bottleneck-patterns.md` and apply that pattern's fix and tradeoff. Do not paste the engine's
`solution` string as your recommendation — it lacks the blast-radius statement the customer
needs.

Also available at this tier for step-level timing detail:

```sql
SELECT query, stm, seg, step, label, rows, bytes, is_rrscan, is_diskbased,
       workmem, maxtime, avgtime
FROM svl_query_summary
WHERE query = <query_id>
ORDER BY stm, seg, step;
```

`is_diskbased = true` corroborates Pattern C. `avgtime` vs `maxtime` across slices
corroborates Pattern D.

---

## Recording the evidence

Before writing the report, build a Finding List. It is the single source of truth for what
you concluded and why, and it goes into the report so the reader can audit the reasoning.

| # | Pattern | Evidence | Value read | Source | Severity |
|---|---|---|---|---|---|
| 1 | C | Spill to local disk on hash step | 18,400 blocks | `SYS_QUERY_DETAIL` step 4 | HIGH |
| 2 | F | Statistics stale on `fact_orders` | `stats_off` 34 | `SVV_TABLE_INFO` | MEDIUM |

**Every row must name a value you actually read.** If you cannot fill the `Value read` and
`Source` columns, it is not a finding — it is a gap, and it belongs in the Gaps section with a
statement of what evidence would settle it.
