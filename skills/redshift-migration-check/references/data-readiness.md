# Area: Data readiness

## What this area settles

**Whether the data is in a state that survives the move cleanly.** Physical defects — stale
statistics, unsorted regions, distribution skew — do not usually block a migration, but they
distort the post-migration comparison. A cluster that was already 40% unsorted will look slow on
the target, and the customer will blame the target.

The point of this area is to make the customer fix or at least record these before the move, so
the comparison afterwards is honest.

Needs SQL: **yes**. Tier required: `full` or `sys-only` — **this area has no path on
`sys-strict` (Multi-AZ)**.

## Detection

### Step 1 — the primary query

```sql
SELECT "database", "schema", "table", table_id,
       diststyle, sortkey1, sortkey_num,
       size,          -- 1 MB blocks
       tbl_rows,
       unsorted,      -- percent of rows unsorted
       stats_off,     -- percent staleness of statistics
       skew_rows,     -- ratio, highest to lowest rows per slice
       encoded
FROM svv_table_info
ORDER BY size DESC
LIMIT 200;
```

`svv_table_info` is **superuser-visible only**, shows only tables in the **current session's
database**, and is **unavailable on Multi-AZ**. All three constraints produce a silently narrow
answer rather than an error, so each needs an explicit check.

### Step 2 — handle the Multi-AZ case honestly

On a Multi-AZ source the tier is `sys-strict`: `SYS_*` only. There is no `SYS_*` view carrying
`diststyle`, `sortkey1`, `unsorted`, `stats_off`, and `skew_rows` together. **This area has no
path.** Emit:

```yaml
data_readiness:
  unavailable: true
  reason: "svv_table_info is unavailable on provisioned Multi-AZ; Multi-AZ supports SYS_* views only"
```

Do not substitute a `SYS_*` view and present partial fields as a completed area. An
`unavailable` area contributes **zero deduction** and appears in the report's Gaps section with
what would settle it — running the assessment against a restored single-AZ copy, or asking the
customer for the output from a superuser session.

### Step 3 — multi-database coverage

`svv_table_info` covers one database. If `SVV_REDSHIFT_DATABASES` shows more than one
user database, either run the query per database or state which databases were **not** covered.
A table count that silently excludes half the warehouse is worse than no count.

### Step 4 — `BACKUP NO` relations, when the target is not RG or RA3

Relations created with `BACKUP NO` — including materialized views — are **not retained through a
classic resize when the target node type is not RG or RA3**. For RG and RA3 targets, no-backup
tables are included in the snapshot.

This is a genuine data-loss surface if the customer assumes those objects survive. Enumerate
them and name them in the plan as objects to recreate.

### Step 5 — interleaved sort keys, for a DC2.large to RA3.large move

Resizing from DC2.large to RA3.large **automatically converts interleaved sort keys to compound
sort keys.** The conversion is what enables Concurrency Scaling, which does not support queries
on interleaved-sorted tables.

The tradeoff is real and the customer needs it stated before the move, not discovered after:

- Accept the conversion, and queries tuned for interleaved multi-column filtering may change
  shape.
- Recreate the tables with interleaved keys afterwards, and **Concurrency Scaling will not be
  usable for those tables**.

**`SVV_TABLE_INFO` does not distinguish interleaved from compound.** It reports `sortkey1` and
`sortkey_num`, and both look identical for the two styles. Do not write the predicate against it.

Two sources do distinguish them:

```sql
-- Preferred. Negative sortkey values mean INTERLEAVED; positive mean COMPOUND.
SELECT schemaname, tablename, "column", sortkey
FROM pg_table_def
WHERE sortkey < 0
ORDER BY schemaname, tablename, abs(sortkey);
```

```sql
-- Superuser-only, and its purpose is interleaved tables specifically.
SELECT * FROM svv_interleaved_columns;
```

The negative-value convention is shown explicitly in the
[PG_TABLE_DEF reference](https://docs.aws.amazon.com/redshift/latest/dg/r_PG_TABLE_DEF.html): a
compound-sorted table returns `sortkey` 1, 2, 3, 4, 5, while the interleaved equivalent returns
-1, 2, -3, 4, -5. **Any negative value on the table means interleaved** — note that not every column
in an interleaved key shows negative, so test for `sortkey < 0` anywhere on the table rather than
expecting all of its sort columns to be negative.

**Three traps in this check:**

1. **`PG_TABLE_DEF` only returns tables in schemas on the current `search_path`.** A table in an
   unlisted schema returns **nothing, not an error**, so a zero-row result reads as "no interleaved
   tables". Set the search path explicitly, or enumerate schemas and confirm coverage, before
   reporting zero.
2. **`SVV_INTERLEAVED_COLUMNS` is superuser-only** — see
   [the reference](https://docs.aws.amazon.com/redshift/latest/dg/r_SVV_INTERLEAVED_COLUMNS.html).
   Zero rows for a non-superuser is a privilege artifact.
3. **It is an `SVV_` view, so it does not exist on `sys-strict`.** `PG_TABLE_DEF` is standard
   catalog and survives, which is the other reason to prefer it here.

Enumerate the affected tables by name. If neither source can be read with confidence, mark this
check UNKNOWN rather than reporting no interleaved tables.

## Scoring

**Counting unit: each distinct defect TYPE, not each affected table.** "12 tables have stale
statistics" is **one** item, with severity scaled by breadth. This is the rule that prevents a
warehouse with many small tables from scoring worse than one with a few large broken ones.

| Condition | Deduction |
|---|---|
| Defect type affects over 25% of tables **by size** | 5 |
| Otherwise | 2 |

Deduction cap: 15.

Breadth is measured **by size, not by count**. Show the arithmetic:

> Stale statistics on 12 of 240 tables by count, but those 12 hold 31% of total blocks —
> 5 points.

Defect types to enumerate separately:

- statistics staleness (`stats_off` above the threshold)
- unsorted regions (`unsorted` above the threshold)
- distribution skew (`skew_rows` above the threshold)
- tables with no sort key where the access pattern implies one
- unencoded columns on large tables
- `BACKUP NO` relations that will not survive the path

**These thresholds are this skill's judgment, not AWS guidance.** Label them as such in the
report. Do not present "stats_off > 10%" as an AWS-documented threshold.

## Edge cases

- **Zero rows from `svv_table_info` for a non-superuser.** Ambiguous between "not a superuser"
  and "no tables". Report `unavailable` with the reason, never `table_count: 0`.
- **A brand-new cluster** has no statistics because nothing has run, not because maintenance is
  neglected. Check cluster age before rating staleness.
- **Skew on a small table is not a finding.** Redistribution cost scales with size. Apply a size
  floor and state it.
- **`VACUUM` and `ANALYZE` are the remediation and both are writes.** `VACUUM FULL` takes table
  locks on production tables. Surface the commands as customer-run with the blast radius stated;
  never execute them.
- **Elastic resize does not sort tables or reclaim disk space.** It is not a substitute for
  `VACUUM`. A customer expecting the resize to clean up unsorted regions is mistaken — say so.
- **Post-classic-resize storage growth.** Used capacity can rise after a classic resize because
  the cluster gains slices. That is a capacity consideration, not a data defect —
  [`capacity-sizing.md`](capacity-sizing.md) owns it.

## Findings output

| # | Category | Finding | Counting Unit | Severity | Pts | Rule Applied |
|---|---|---|---|---|---|---|
| 1 | Data readiness | Stale statistics on 12 of 240 tables holding 31% of blocks by size | defect type | HIGH | 5 | `affects_over_25_pct_of_tables_by_size` |
| 2 | Data readiness | Distribution skew above 4.0 on 3 tables holding 6% of blocks | defect type | MEDIUM | 2 | below breadth threshold |
| 3 | Data readiness | 2 materialized views created `BACKUP NO` will not survive classic resize to a DC2 target | defect type | HIGH | 5 | data-loss surface |

## Reference links

- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — `BACKUP NO` relations not retained through classic resize to non-RG/RA3 targets; no-backup tables included in snapshots for RG and RA3; interleaved to compound sort key conversion on DC2.large to RA3.large and its Concurrency Scaling relationship; elastic resize does not sort or reclaim space; the 2 PB classic-resize data ceiling and its `svv_table_info` query
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `SVV_` unavailable on Multi-AZ, which removes this area's only source
- [System tables and views reference](https://docs.aws.amazon.com/redshift/latest/dg/cm_chap_system-tables.html) — `SVV_` views reference transient `STV_` tables and do not follow the regular-table consistency model
