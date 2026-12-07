# Area: Table design

## What this area settles

**Whether the physical layout of the data suits how it is queried.** Distribution style,
distribution key choice, sort keys, compression, and the maintenance state that follows from them —
skew, unsorted regions, and statistics staleness.

Needs SQL: **yes**. Tier required: `full` or `sys-only`.

## This area has no path on `sys-strict`

`SVV_TABLE_INFO` is the only source that carries `diststyle`, `sortkey1`, `skew_rows`, `unsorted`,
and `stats_off` together. **It does not exist on a provisioned Multi-AZ deployment** — Multi-AZ
supports `SYS_*` monitoring views only, and `SVV_` is disabled along with the legacy families.

There is no `SYS_*` equivalent. On `sys-strict`, this entire area is:

```
Rating: UNKNOWN
Reason: SVV_TABLE_INFO is unavailable on provisioned Multi-AZ; Multi-AZ supports SYS_* views only.
Settled by: running this area against a snapshot restored to a single-AZ cluster, or having a
            superuser supply the SVV_TABLE_INFO output.
```

**Do not substitute a `SYS_*` view and rate the fields it does carry.** A partial answer presented
as a completed area is the failure this rule exists to prevent. UNKNOWN is excluded from the
denominator, so an honest UNKNOWN does not penalise the score — a fabricated GREEN corrupts it.

## Detection

### Step 1 — the primary read

```sql
SELECT "database", "schema", "table", table_id,
       diststyle, sortkey1, sortkey_num,
       size, tbl_rows,
       unsorted, stats_off, skew_rows, skew_sortkey1,
       encoded, max_varchar
FROM svv_table_info
ORDER BY size DESC
LIMIT 200;
```

Three constraints, each of which narrows the result **silently** rather than erroring:

- **superuser-only** — a non-superuser gets fewer rows or none
- **current database only** — a multi-database warehouse needs one pass per database
- **unavailable on Multi-AZ** — covered above

Check each and state which held. Order by `size` because remediation effort should follow data
volume, not table count.

### Step 2 — multi-database coverage

```sql
SELECT database_name FROM svv_redshift_databases;
```

If more than one user database exists, either repeat Step 1 per database or **name the databases
not covered**. A table count that silently excludes half the warehouse is worse than no count.

### Step 3 — Redshift's own recommendations

```sql
SELECT type, database, table_id, group_id, ddl, auto_eligible
FROM svv_alter_table_recommendations;
```

**This view returns zero rows to a non-superuser rather than an error.** Zero rows is therefore
ambiguous between three situations: the identity is not a superuser, the cluster is too new for
recommendations to exist, or there genuinely are none.

Establish which. Report `UNKNOWN` with the reason rather than "no recommendations" — the latter is
a claim you cannot support.

### Step 4 — automatic table optimization

```sql
SELECT * FROM svv_table_info WHERE diststyle ILIKE '%AUTO%' OR sortkey1 IS NULL;
SELECT * FROM sys_auto_table_optimization
WHERE start_time > dateadd(day, -30, getdate());
```

`SYS_AUTO_TABLE_OPTIMIZATION` and `SYS_AUTOMATIC_OPTIMIZATION` are `SYS_*` views and work on all
tiers. On `sys-strict` they are the only table-related signal available — they show what Redshift
changed, not the current layout, so they support a narrow observation and not a rating.

`AUTO` distribution and sort keys mean Redshift is managing the choice. That is a reasonable
posture, not a gap. Rate it GREEN unless the workload has a known access pattern that AUTO has
demonstrably not converged on.

## Rating criteria

Thresholds below are **this skill's thresholds, not AWS guidance.** Label them as such in the
report.

| Observation | Rating | Why |
|---|---|---|
| Large tables carry deliberate DISTKEY or DISTSTYLE ALL matching join patterns; sort keys present; `stats_off` under 10%; `skew_rows` under 3.0 | GREEN | Layout matches access pattern and maintenance is current |
| `diststyle AUTO` and `sortkey AUTO` with no known unconverged pattern | GREEN | Redshift is managing it; that is a valid choice |
| `stats_off` above 10% on tables holding over 25% of blocks by size | RED | The optimizer is planning on stale numbers, which produces bad plans warehouse-wide |
| `unsorted` above 20% on tables holding over 25% of blocks by size | RED | Range-restricted scans are not being served by the sort key |
| `skew_rows` above 4.0 on a table above the size floor | AMBER | One slice does disproportionate work; parallelism is degraded |
| Large tables with `sortkey1` null and a date or range predicate in the workload | AMBER | A likely sort key is missing |
| `encoded` false on large tables | AMBER | Uncompressed columns increase I/O and storage |
| `DISTSTYLE ALL` on a large table | AMBER | Storage is multiplied by the node count; justified only for small, read-often dimensions |
| Interleaved sort keys present | AMBER | Concurrency Scaling does not support queries on interleaved-sorted tables |
| `svv_alter_table_recommendations` returned zero rows and superuser status unconfirmed | **UNKNOWN** | Zero rows is ambiguous |
| Tier is `sys-strict` | **UNKNOWN** | `SVV_TABLE_INFO` does not exist on Multi-AZ |
| Non-superuser connection, enumeration incomplete | **UNKNOWN** | Cannot claim coverage |
| Cluster newer than a few days | **UNKNOWN** for statistics | No statistics because nothing has run yet, not neglect |

Apply a **size floor** before rating skew or distribution style. Redistribution cost scales with
size; skew on a 50 MB table is noise. State the floor you used.

Breadth is measured **by size, not by table count**. Show the arithmetic:

> `stats_off` above 10% on 12 of 240 tables by count, but those 12 hold 31% of total blocks — RED.

## Recommendations for RED and AMBER

All customer-run. State the lock and duration on each — this area produces the most disruptive
remediation in the skill.

**Refresh statistics.** Cheap, low risk, and the correct first action for a stale-stats RED.

```sql
ANALYZE <schema>.<table>;
```

**Reclaim unsorted space.** `VACUUM FULL` takes a lock on the table. `VACUUM SORT ONLY` is
narrower. Both are maintenance-window work on a production table.

```sql
VACUUM SORT ONLY <schema>.<table>;
```

**Change the distribution key.** `ALTER TABLE ... ALTER DISTKEY` **takes a lock on the table** and
rewrites data. It is not an online operation on a large table.

```sql
ALTER TABLE <schema>.<table> ALTER DISTKEY <column>;
```

**Apply Redshift's own recommendation** when `svv_alter_table_recommendations` supplied DDL — it is
already validated against the workload, which is a stronger basis than inference from a single
snapshot of table state.

**Let AUTO manage it** where no specific pattern is known:

```sql
ALTER TABLE <schema>.<table> ALTER DISTSTYLE AUTO;
ALTER TABLE <schema>.<table> ALTER SORTKEY AUTO;
```

**Elastic resize is not a substitute for `VACUUM`.** It does not sort tables or reclaim disk space.
A customer expecting a resize to clean up unsorted regions is mistaken; say so where relevant.

## Edge cases

- **Zero rows from `svv_table_info`** for a non-superuser is UNKNOWN, never `table_count: 0`.
- **External tables are not in `svv_table_info`.** They belong to the data integration area. Do not
  reconcile the two table counts — they count different things.
- **A recently loaded table** shows high `unsorted` legitimately until the next `VACUUM`. Check
  load history before rating.
- **Interleaved to compound conversion.** A DC2.large to RA3.large resize converts interleaved sort
  keys to compound automatically, which is what enables Concurrency Scaling. Recreating them
  afterwards forfeits Concurrency Scaling for those tables. That tradeoff belongs to
  `redshift-migration-check`; cite it rather than re-rating.
- **`UNIQUE`, `PRIMARY KEY`, and `FOREIGN KEY` are informational only on Redshift and are not
  enforced.** The optimizer trusts them, so a declared constraint that the data violates produces
  wrong plans. A declared-but-violated constraint is a genuine RED — but detecting it requires
  querying the data, which is outside this area's read-only-metadata scope. Note it as a question
  for the customer.
- **Do not recommend `CREATE INDEX`.** Redshift has no indexes. For SQL dialect questions defer to
  the `redshift-guide` skill.

## Findings output

| # | Area | Finding | Rating | Recommendation |
|---|------|---------|--------|----------------|
| 1 | Table design | `stats_off` above 10% on 12 tables holding 31% of blocks by size | RED | `ANALYZE` the 12 named tables; enable `auto_analyze` if disabled |
| 2 | Table design | `skew_rows` 6.2 on `fact_events` (1.2 TB), DISTKEY on a low-cardinality column | AMBER | Evaluate a higher-cardinality DISTKEY; `ALTER DISTKEY` locks the table |
| 3 | Table design | Table design could not be assessed: Multi-AZ target, `SVV_TABLE_INFO` unavailable | UNKNOWN | Re-run against a single-AZ restore, or supply the view output |

## Reference links

- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `STL`, `SVCS`, `SVL`, `SVV`, and `STV` are all unusable on Multi-AZ, which supports `SYS_*` views only
- [System tables and views reference](https://docs.aws.amazon.com/redshift/latest/dg/cm_chap_system-tables.html) — `SVV_` views reference transient `STV_` tables and do not follow the regular-table consistency model
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_AUTO_TABLE_OPTIMIZATION`, `SYS_AUTOMATIC_OPTIMIZATION`, `SYS_ANALYZE_HISTORY`, `SYS_VACUUM_HISTORY` availability on both shapes
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — elastic resize does not sort tables or reclaim disk space; interleaved to compound sort key conversion on DC2.large to RA3.large and its Concurrency Scaling relationship; the `svv_table_info` size query
