# Reporting conventions — query tuning

**The canonical rules live in
[`../../redshift-operation-review/references/reporting-conventions.md`](../../redshift-operation-review/references/reporting-conventions.md).**
Read that file. Do not restate its rules here; duplicated rules drift.

This file adds only what is specific to diagnosing a single query.

## Additions for a query diagnosis

### Never paste the query text

`SYS_QUERY_TEXT`, `SYS_CHILD_QUERY_TEXT`, `STL_QUERY`, and `STL_QUERYTEXT` carry the **full text
of the statement**, including literal values from `INSERT`, `UPDATE`, and `DELETE`. A tuning
report is shared, forwarded, and stored.

- Identify the query by **`query_id`**, not by its text.
- When the shape matters — a join order, a missing predicate — write a **normalized** version
  with literals replaced by placeholders, and say it is normalized.
- Never quote a literal value. Not a customer name, not an account number, not a date range that
  identifies a business event.

### Attribute the evidence to the view it came from

Every claim in the diagnosis names its source, because the reader needs to know whether it was
measured or inferred:

> Queue time 41.2s of 58.9s total, from `SYS_QUERY_HISTORY.queue_time`.

Not:

> The query spent most of its time queuing.

### State the tier, and what it cost you

The available evidence differs by deployment shape, and the reader cannot judge the diagnosis
without knowing which half you had:

- `full` (provisioned single-AZ) — `SYS_*`, `SVV_TABLE_INFO`, plus `SVL_QUERY_SUMMARY`,
  `SVL_QUERY_REPORT`, `STL_ALERT_EVENT_LOG`
- `sys-only` (serverless) — `SYS_*` plus `SVV_TABLE_INFO`
- `sys-strict` (provisioned Multi-AZ) — **`SYS_*` only; no `SVV_TABLE_INFO`**

On `sys-strict` the table-design half of the analysis is gone. Report the redistribution,
ineffective-sort-key, and stale-statistics patterns as **UNKNOWN** with the reason. Do not infer
a table-design bottleneck from timing alone.

### One query, one report

Do not generalize. "This query is slow because the cluster is undersized" is an environment
claim, and it needs `redshift-operation-review` or `redshift-cost-intelligence` to support it.
If the diagnosis points outward, say so and name the skill — do not smuggle a posture verdict
into a query report.

### Remediation is proposed, never applied

`ALTER TABLE ... ALTER DISTKEY`, `ALTER TABLE ... ALTER SORTKEY`, `VACUUM`, and `ANALYZE` are
writes. `VACUUM FULL` and `ALTER DISTKEY` take **locks on production tables**. Surface each as a
customer-run command with:

- the exact statement
- the lock or downtime it implies
- what it is expected to change, and which metric would confirm it

### No unquantified improvement claims

Forbidden: "should be roughly 3x faster", "will significantly reduce I/O", "about 40% less spill".

Allowed: the measured before-figure, the mechanism, and what to re-measure afterwards.

> Scan reads 4.2 GB against a 180 MB result. A sort key on `event_date` would let the scan
> range-restrict. Re-measure `SYS_QUERY_DETAIL` scan bytes after the change.

## Report skeleton

Section order is a contract. Write every heading; use the placeholder when a section is empty.

```markdown
# Redshift Query Diagnosis — query_id <id>

DRAFT — for review. Validate every finding against your environment before acting.

| | |
|---|---|
| Target | <cluster-identifier or workgroup-name> |
| Deployment shape | <serverless / provisioned Multi-AZ / provisioned single-AZ> |
| System view tier | <full / sys-only / sys-strict> |
| query_id | <id> |
| Assessment date | <YYYY-MM-DD HH:MM> |

## Verdict
<the dominant bottleneck, named, in one sentence>

## Time breakdown
| Phase | Duration | Share | Source |
<planning / compile / queue / execution>

## Bottleneck patterns identified
| Pattern | Evidence | Confidence |
<named patterns only; UNKNOWN where the tier withheld the evidence>

## Recommended actions
<customer-run commands, blast radius, what to re-measure>

## Evidence
<per-view output, query text normalized or omitted>

## Gaps
<what could not be determined, and what would settle it>

## Reference links
<only URLs verified this session>
```

Convert with the bundled script, never by hand:

```bash
python3 <repo>/misc/tools/report_to_html.py <report>.md
```
