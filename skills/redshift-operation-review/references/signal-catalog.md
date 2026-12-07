# Signal catalog — quantified rubric for the 10 areas

This is the catalog of **measured signals** the review uses across the 10 areas. Each signal
is a threshold on a system-view fact and carries an associated recommendation. The signals
supply the *evidence and the recommendation text*; the area reference file
(`table-design.md`, `query-performance.md`, `workload-management.md`, etc.) still owns the
*rating*.

Each catalog row below lists:

- **Signal (tool threshold)** — a measurable condition on `SYS_*` / `SVV_*` data.
- **Rec ids** — reference tags into the recommendation catalog kept alongside each area.
- **Severity guide** — how a triggered signal maps to a rating tier, subject to the area
  reference file's canonical thresholds.

---

## Division of authority — read this first

- **The area reference file owns the RATING.** `table-design.md`, `query-performance.md`,
  `workload-management.md`, etc. define the GREEN/AMBER/RED thresholds and the UNKNOWN rules.
  Those are canonical.
- **The catalog owns the EVIDENCE and the recommendation text.** A triggered signal gives you
  the exact count, its associated recommendation, and an effort estimate.
- When a signal fires but the area threshold is not met, record it as **AMBER/LOW evidence**,
  not the signal's implied severity. Severity is by consequence (reporting-conventions
  Rule 14), never by which catalog row matched.
- **Never let a signal threshold override an area UNKNOWN.** A signal that "did not fire"
  because the underlying view returned zero rows under a non-superuser session is UNKNOWN,
  not GREEN (reporting-conventions Rule 2). Verify visibility first (recon Action 5/6).

---

## Signal → area → severity

Thresholds shown are **catalog defaults**, not AWS guidance — label them as such in the
report. The "Area rating" column is where the finding scores; the area reference sets the
actual GREEN/AMBER/RED cut. Recommendation ids refer to the recommendation catalog kept
alongside each area reference file.

### Area 3 — Table design  (`TableInfo`, `AlterTableRecommendations`)

| Signal (tool threshold) | Rec ids | Severity guide |
|---|---|---|
| `stats_off > 10` (or null) | 3 | RED if the affected tables hold >25% of blocks by size (per `table-design.md`), else AMBER |
| large table `vacuum_sort_benefit >= 10` (unsorted) | 13 | RED if >25% of blocks, else AMBER |
| large table `skew_rows >= 4` and not AUTO | 8 | AMBER (size floor applies) |
| large table `sortkey1 = ''` and not AUTO | 7 | AMBER |
| `diststyle like %KEY%date/timestamp%` on large table | 8 | AMBER |
| `encoded_column_pct < 80` on large table | 4 | AMBER |
| `sortkey1_enc != none` on large table | 10 | AMBER |
| interleaved sort key present | 14 | AMBER (also blocks Concurrency Scaling) |
| `max_varchar > 1000` (wide) | 11 | AMBER — ties to spill (Area 4) |
| small table with sort key / without ALL | 7 / 8 | LOW |
| `AlterTableRecommendations` row with `auto_eligible='f'` | 4/7/8 | AMBER — Redshift's own validated DDL; stronger basis than inference |

### Area 4 — Query performance  (`UsagePattern`, `Top50QueriesByRunTime`, `WorkloadEvaluation`)

| Signal (tool threshold) | Rec ids | Severity guide |
|---|---|---|
| `total_disk_spill_count > 10` (hour) / `total_disk_spill_mb > 100` (query) | 5, 11, 22, 24 | AMBER; escalate toward RED when remote spill is present or spill volume is large. **Carry the aggregate total** (Σ `total_local/remote_disk_spill_mb`) as the headline number |
| Top50 alert `Missing statistics` | 3 | AMBER (cross-ref Area 3) |
| Top50 alert `Large nljoin` (nested loop) | 22, 9 | AMBER→RED (cross-join risk) |
| Top50 alert `Large broadcast` / `Large distribution` | 8 | AMBER |
| Top50 alert `Scanning unsorted data` | 7 | AMBER |
| `compiled_queries > 100` | 25 | LOW/AMBER |
| named slow `query_id` | — | Hand to `redshift-query-tuning`; do not diagnose one query here |

### Area 5 — Workload management  (`WLMConfig` provisioned; `RPUDetails`/`ServerlessScaling` serverless; `UsagePattern`)

| Signal (tool threshold) | Rec ids | Severity guide |
|---|---|---|
| manual WLM in use | 15 | AMBER |
| memory allocation ≠ 100% | 16 | AMBER |
| total slots > 20 | 17 | AMBER |
| single queue | 18 | LOW/AMBER |
| concurrency scaling not enabled | 19 | AMBER |
| SQA not enabled | 20 | LOW |
| all queues same priority | 21 | LOW |
| **no QMR rules** / no QMR for `query_execution_time` / `query_temp_blocks_to_disk` / `spectrum_scan` | 22 | AMBER — the "runaway query has no ceiling" finding |
| `pct_wlm_queue_time > 5` | 19, 26, 20 | AMBER |
| serverless: `ServerlessScaling` variable, AI-scaling off | AI-scaling rec | AMBER (sizing) |
| serverless: max RPU ceiling unknown | — | **UNKNOWN** — `ServerlessScaling` is measured RPU; the configured ceiling needs `get-workgroup` (API) |

> Serverless has no WLM queues. On serverless, Area 5 rates the RPU range, AI-scaling, and QMR
> equivalents — never RED for "no WLM". (SKILL.md gotcha 4.)

### Area 7 — Maintenance  (`ATOWorkerActions`, `TableInfo`, `AlterTableRecommendations`)

| Signal (tool threshold) | Rec ids | Severity guide |
|---|---|---|
| ATO action not `AUTO` / aborted "not AUTO" | 4/7/8 | AMBER — Redshift tried to optimize but the table is pinned off AUTO |
| large table `pct_rows_marked_for_deletion > 10` | 2 | RED if >25% of blocks, else AMBER |
| `auto_analyze` / VACUUM history | — | **UNKNOWN** unless the API/history supplies it |

### Area 9 — Data integration  (`CopyPerformance`, `MaterializedView`, `ExtQueryPerformance`, `DataShare*`, `SmallInsertQueries`, `UsagePattern`)

| Signal (tool threshold) | Rec ids | Severity guide |
|---|---|---|
| `small_insert_count > 100` (single-row INSERT antipattern) | 29 | AMBER — carry the worst offender from `SmallInsertQueries` (user, table, execution_count) |
| `copy_count > 100` / COPY small files (`avg_file_size_mb < 10`, `avg_files_per_copy < slices`) | 23 | AMBER |
| Spectrum `pct_of_query_using_partition_pruning < 95` (long, many partitions) | 27 | AMBER |
| MV `is_stale='t'` | catalog uuid | AMBER — "fast but stale answers" |
| MV `state=0` (full refresh) | 30 | AMBER |
| MV `state>1 & stale & autorefresh` (cannot auto refresh) | 31 | AMBER→RED (broken by DDL) |
| shared MV not incremental | 34 | AMBER |
| datashare consumer `avg_request_duration_secs > 60` | 28, 34 | AMBER |
| datashare consumer high `total_request_error_count` | — | AMBER — **origin not in the export**; state the count, route cause to `SYS_QUERY_HISTORY.error_message` |

### Area 2 — Availability / sizing  (`NodeDetails` provisioned; `RPUDetails`/`WorkloadEvaluation` serverless)

| Signal (tool threshold) | Rec ids | Severity guide |
|---|---|---|
| `storage_utilization_pct > 70` (DC2/DS2) | 5,1,6,4,2 | AMBER→RED as it approaches full |
| node data skew ≥ 10% across nodes | 8 | AMBER |
| legacy `ds2` / previous-gen node | 1 / 39 | LOW — migration signal; **defer the decision to `redshift-migration-check`** |
| RG local-cache headroom exceeded | 40 / 41 | LOW — migration/cost concern; cite, do not re-rate |
| `WorkloadEvaluation` busy < 75% of day | 35 | LOW — serverless-suitability; **defer to `redshift-cost-intelligence`** |

---

## The API-only bridge → your UNKNOWN areas

Several diagnostics live outside the SQL surface — in the AWS control plane. Treat each as an
explicit UNKNOWN unless an API pass (recon's `backup`/`networking`/`monitoring`/`iac`
modules) supplies the fact:

| `[SA to Validate]` observation | Area it belongs to | Rate UNKNOWN until |
|---|---|---|
| CPU consistently >80% (ATO/vacuum may not run) | 2 availability / 7 maintenance | CloudWatch `get-metric-data` |
| SSD cache misses / disk-usage spikes | 4 query performance | CloudWatch |
| connections consistently high | 5 / 8 | CloudWatch, `rec 36` |
| on 'Current' track (not trailing) | 2 availability | `describe-clusters`/`get-workgroup` — `rec 37` |
| on-demand pricing / RI coverage | cost | `redshift-cost-intelligence` — `rec 35` |
| AI-driven scaling disabled (serverless) | 5 | `get-workgroup` |
| QMR rules not set up | 5 | `rec 22` |
| **backup / DR, monitoring alarms, encryption, IaC** | 1 / 6 / 8 / 10 | **not on the SQL surface at all** — API pass required, else UNKNOWN |

Areas **1 (Backup/DR), 6 (Monitoring), 10 (IaC)** have **no SQL signals**. If the API pass did
not run, they are UNKNOWN — never GREEN. This is the discipline that distinguishes an APEX
review from an SQL-only health check: the health check is silent on what it cannot see; APEX
names it.

---

## Evaluation notes

- **Signals are evaluated by this skill, not by any external tool.** Run the underlying SQL
  read-only, then evaluate each row against the `Signal` threshold (respecting the population
  filter noted per row), count by enumeration (reporting-conventions Rule 4), and attach the
  recommendation text.
- **Multi-workgroup.** Evaluate signals per workgroup, then reconcile into one review with a
  per-workgroup rating column. Do not average ratings across workgroups.
- **Visibility calibration.** Before recording GREEN or a zero-row "clean" result, confirm the
  session had the visibility to see the whole workload (recon Action 5/6). A signal that did
  not fire because the caller could see only their own queries is UNKNOWN, not GREEN.
