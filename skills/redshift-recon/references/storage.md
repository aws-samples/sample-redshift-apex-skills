# Module: storage

Table design and physical health. This is the module the tuning and review skills lean on
hardest.

Needs SQL: **yes**. If SQL is unavailable, emit `unavailable: true` + `reason:`.

## Primary source: SVV_TABLE_INFO

`SVV_TABLE_INFO` is available on provisioned single-AZ clusters and on serverless workgroups.
It is the single best view for table design facts.

**It is NOT available on a provisioned Multi-AZ deployment.** Multi-AZ supports `SYS_*`
monitoring views only — `STL_`, `STV_`, `SVL_`, `SVCS_`, and `SVV_` are all disabled there.
There is no `SYS_*` equivalent that carries `diststyle`, `sortkey1`, `skew_rows`, `unsorted`,
and `stats_off` together, so on a Multi-AZ target this module has **no path**. Emit:

```yaml
storage:
  unavailable: true
  reason: "SVV_TABLE_INFO is not available on provisioned Multi-AZ deployments; Multi-AZ supports SYS_* views only"
```

Do not substitute a `SYS_*` view and present partial fields as if the module ran. Downstream
skills treat an `unavailable` module as SKIP with zero deduction, which is the correct
outcome — a fabricated partial answer is not.

Source: [Setting up Multi-AZ deployment — Limitations](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html).

```sql
SELECT
    "database",
    "schema",
    "table",
    table_id,
    diststyle,
    sortkey1,
    sortkey_num,
    size,            -- in 1 MB blocks
    tbl_rows,
    skew_rows,
    skew_sortkey1,
    unsorted,
    stats_off,
    encoded,
    max_varchar,
    pct_used
FROM svv_table_info
ORDER BY size DESC
LIMIT 200;
```

**Show the full SQL to the user before executing it.**

Field meanings worth carrying into the report verbatim:

| Field | Fact it establishes |
|---|---|
| `diststyle` | `EVEN`, `KEY(col)`, `ALL`, or `AUTO(...)`. `AUTO` means automatic table optimization is managing it. |
| `sortkey1` | First sort key column, or empty if none. |
| `sortkey_num` | Number of sort key columns. |
| `skew_rows` | Ratio of rows on the most-loaded slice to the least. Higher means more uneven. |
| `skew_sortkey1` | Ratio of the size of the first sort-key column to other columns. |
| `unsorted` | Percent of rows outside the sorted region. |
| `stats_off` | Percent by which statistics are stale. |
| `encoded` | Whether column compression is applied. |
| `pct_used` | Percent of available space used. |

**Report the numbers. Do not label them.** `unsorted: 62` is a fact;
"needs VACUUM" is a verdict belonging to `redshift-operation-review`.

## Automatic table optimization state

`SVV_TABLE_INFO` indicates whether sort key and distribution style are set to `AUTO`, which
tells you whether Redshift is managing the design. Record it — a design that looks
suboptimal but is `AUTO`-managed is a different situation from one that is pinned.

## Advisor recommendations (provisioned, superuser only)

```sql
SELECT type, database, table_id, group_id, ddl, auto_eligible
FROM svv_alter_table_recommendations;
```

**`SVV_ALTER_TABLE_RECOMMENDATIONS` is visible only to superusers.** A non-superuser gets
zero rows rather than a permission error, which is indistinguishable from "no
recommendations" unless you check. Determine superuser status first, and if the connected
identity is not a superuser, emit:

```yaml
advisor_recommendations:
  unavailable: true
  reason: "SVV_ALTER_TABLE_RECOMMENDATIONS requires superuser; connected identity is not a superuser"
```

Two more properties of this view that change how you read an empty result:

- Recommendations are inserted roughly **twice per day**, starting within hours of cluster
  creation. A very new cluster legitimately has none yet.
- A recommendation **disappears once applied**, by Redshift or by an admin. Empty therefore
  means "nothing outstanding", not "nothing was ever flagged".

State whichever of these applies alongside an empty result.

## Vacuum and analyze history

Available on both deployment types via `SYS_*`:

```sql
SELECT table_id, table_name, status, start_time, end_time,
       rows_before, rows_after
FROM sys_vacuum_history
WHERE start_time > DATEADD(day, -30, GETDATE())
ORDER BY start_time DESC;
```

```sql
SELECT table_id, status, start_time, end_time, rows_analyzed
FROM sys_analyze_history
WHERE start_time > DATEADD(day, -30, GETDATE())
ORDER BY start_time DESC;
```

Note `DATEADD` takes unit first: `DATEADD(day, -30, GETDATE())`.

Record whether maintenance is happening and when, not whether it is sufficient.

## Schema quota state

```sql
SELECT * FROM sys_schema_quota_violations;
```

Any rows mean a schema quota was hit. Record the count and the schemas; do not judge.

## Multi-database warehouses

`SVV_TABLE_INFO` shows only tables visible in the **current session's database**. If the
target has more than one database, either:

- run one pass per database and label each result, or
- state in the output which single database was inspected and set
  `databases_inspected` accordingly.

Never present a single-database result as though it covered the warehouse.

## Edge cases

- **No tables** — a fresh or empty warehouse. Emit `table_count: 0`, not `unavailable`.
- **Very wide table list** — cap at the top 200 by size and set `truncated: true` with the
  total count. Do not silently truncate.
- **Zero-row tables** — `skew_rows` and `unsorted` are meaningless. Carry them through as
  reported; do not substitute zeros.
- **External tables** — not in `SVV_TABLE_INFO`. They belong to the `integration` module.

## Output Schema

```yaml
storage:
  unavailable: false
  reason: null
  databases_inspected: [<db name>, ...]
  table_count: <int>
  truncated: <bool>
  total_size_mb: <int>
  tables:
    - database: <string>
      schema: <string>
      table: <string>
      diststyle: <string>
      sortkey1: <string | null>
      sortkey_num: <int>
      size_mb: <int>
      tbl_rows: <int>
      skew_rows: <number | null>
      skew_sortkey1: <number | null>
      unsorted_pct: <number | null>
      stats_off_pct: <number | null>
      encoded: <string>
      pct_used: <number | null>
  advisor_recommendations:
    unavailable: <bool>
    reason: <string | null>
    count: <int | null>
    items:
      - type: <string>
        table_id: <int>
        ddl: <string>
        auto_eligible: <bool>
  vacuum_history_30d:
    count: <int>
    most_recent: <ISO8601 | null>
  analyze_history_30d:
    count: <int>
    most_recent: <ISO8601 | null>
  schema_quota_violations:
    count: <int>
    schemas: [<string>, ...]
```
