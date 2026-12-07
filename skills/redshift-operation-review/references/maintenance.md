# Area: Maintenance

## What this area settles

**Whether routine upkeep happens, and whether it happens at a survivable time.** Maintenance window
placement, track selection, version currency, and whether table maintenance — `VACUUM` and
`ANALYZE` — is actually running.

Needs SQL: **yes** for maintenance history. Tier required: **any** — the `SYS_*` history views work
on all three tiers.

## Detection

### Step 1 — maintenance window and track

```
CLI:
  aws redshift describe-clusters --cluster-identifier <id> \
    --profile <p> --region <r> \
    --query 'Clusters[0].{Window:PreferredMaintenanceWindow,
             Track:MaintenanceTrackName,
             Version:ClusterVersion,Revision:ClusterRevisionNumber,
             AllowVersionUpgrade:AllowVersionUpgrade,
             PendingActions:PendingActions,
             PendingModified:PendingModifiedValues}'
```

`MaintenanceTrackName` is `current` or `trailing`. `trailing` keeps the cluster one release behind,
which is a deliberate stability choice — rate it as such, not as neglect.

`AllowVersionUpgrade: false` means the cluster will not take new versions automatically. On a
production cluster with a change-control process that is intentional; without one it means the
cluster drifts out of support.

**Compare the window against the observed workload peak** from the `workload` recon module rather
than judging the window in isolation. A window at 03:00 is only good if 03:00 is quiet.

### Step 2 — pending changes

`PendingModifiedValues` and `PendingActions` reveal changes that land at the next window. A
non-empty value means current state is not future state — report it, because every other area in the
review is rating a configuration that is about to change.

### Step 3 — serverless has no maintenance window

Serverless uses **online patching**: updates land within 14 days of release during an idle period,
typically taking up to 15 minutes. **If no 15-minute idle window occurs within 14 days, the endpoint
may become briefly unavailable** and connections may fail.

For serverless, rate:

- the track (`trackName` on the workgroup)
- whether the workload has any idle window at all, from the `workload` recon module

**Do not report a missing maintenance window as a finding on serverless.** There is nothing to
configure. Rating an absent knob as a gap is a false AMBER.

### Step 4 — is table maintenance actually running

This is the check that distinguishes a review from a configuration dump.

```sql
SELECT date_trunc('day', start_time) AS day,
       count(*)                      AS vacuum_runs,
       sum(CASE WHEN status <> 'Finished' THEN 1 ELSE 0 END) AS not_finished
FROM sys_vacuum_history
WHERE start_time > dateadd(day, -30, getdate())
GROUP BY 1 ORDER BY 1;

SELECT date_trunc('day', start_time) AS day, count(*) AS analyze_runs
FROM sys_analyze_history
WHERE start_time > dateadd(day, -30, getdate())
GROUP BY 1 ORDER BY 1;
```

Confirmed against
[SYS_VACUUM_HISTORY](https://docs.aws.amazon.com/redshift/latest/dg/SYS_VACUUM_HISTORY.html), and
three details change how the query above must be written:

- **`status`** values are `Initialize`, `Sort`, `Merge`, `Delete`, `Select`, `Failed`, `Complete`,
  `Skipped`, and `Building INTERLEAVED SORTKEY order`. The success value is **`Complete`**, not
  `Finished`. `Skipped` is not a failure — Redshift skipped a table that did not need it.
- **`is_automatic`** distinguishes automatic vacuum from a manual run. This is the column that
  settles the most common false finding in this area: zero manual runs with `is_automatic = true`
  activity present is **GREEN**, not a gap.
- **`vacuum_type`** is `Delete`, `Sort`, `Reindex`, `Recluster`, or `Full`, so a `VACUUM SORT ONLY`
  recommendation can be checked against what actually ran.
- `query_id` is **null for automated VACUUM operations**, so joining on it silently drops them.

So the useful form is:

```sql
SELECT date_trunc('day', start_time) AS day,
       is_automatic,
       vacuum_type,
       count(*)                                              AS runs,
       sum(CASE WHEN status = 'Failed' THEN 1 ELSE 0 END)    AS failed,
       sum(CASE WHEN status = 'Complete' THEN 1 ELSE 0 END)  AS completed
FROM sys_vacuum_history
WHERE start_time > dateadd(day, -30, getdate())
GROUP BY 1, 2, 3 ORDER BY 1;
```

`SYS_VACUUM_HISTORY` is visible to all users, but **regular users see only their own rows**. A
non-superuser reading zero rows has not established that no maintenance ran.

Then check whether Redshift is doing it automatically:

```
CLI:
  aws redshift describe-cluster-parameters --parameter-group-name <pg> \
    --profile <p> --region <r> \
    --query 'Parameters[?ParameterName==`auto_analyze`].{Value:ParameterValue,Source:Source}'
```

`SYS_AUTO_TABLE_OPTIMIZATION` and `SYS_AUTOMATIC_OPTIMIZATION` show what Redshift changed on its
own. Automatic maintenance running is a **GREEN**, not an absence of manual maintenance.

The outcome of maintenance — `stats_off` and `unsorted` values — belongs to
[`table-design.md`](table-design.md). This area rates whether the **process** runs; that area rates
the **state** it leaves. Do not produce two ratings on one problem: if statistics are stale *and*
nothing is running `ANALYZE`, the stale state is a table-design RED and the absent process is a
maintenance RED, and each says so with a cross-reference.

### Step 5 — elastic resize does not maintain tables

Worth stating because customers assume otherwise: **elastic resize does not sort tables or reclaim
disk space.** It is not a substitute for `VACUUM`. If the customer's maintenance plan is "we resize
periodically", that plan does not maintain tables.

## Rating criteria

| Observation | Rating | Why |
|---|---|---|
| Window off the observed peak, `auto_analyze` on, `VACUUM`/`ANALYZE` activity in the last 30 days | GREEN | Upkeep happens and does not collide with the workload |
| `auto_analyze` on and automatic optimization active, no manual runs | GREEN | Redshift is maintaining it; manual runs are not required |
| Track `trailing` with `AllowVersionUpgrade: true` | GREEN | A deliberate stability posture |
| Window overlaps the busiest observed hours | AMBER | Scheduled disruption during peak |
| `AllowVersionUpgrade: false` with no stated change-control process | AMBER | The cluster drifts out of support |
| No `VACUUM` activity in 30 days **and** `auto_analyze` off | RED | Nothing maintains the tables |
| `VACUUM` runs present but a material share did not finish | AMBER | Maintenance is attempted and failing |
| `PendingModifiedValues` non-empty and unacknowledged | AMBER | Configuration is about to change |
| Serverless, 24x7 workload with no 15-minute idle window observed | AMBER | Online patching may cause brief unavailability |
| Maintenance history predicate unvalidated | **UNKNOWN** | A zero from a wrong column name is not evidence |
| `describe-cluster-parameters` denied | **UNKNOWN** | Not GREEN |
| Cluster newer than a few days | **UNKNOWN** | No history because nothing has run yet, not neglect |

## Recommendations for RED and AMBER

All customer-run.

**Move the window** off the observed peak. Causes no downtime by itself.

```bash
aws redshift modify-cluster --cluster-identifier <id> \
  --preferred-maintenance-window sun:07:00-sun:07:30 --profile <p> --region <r>
```

**Enable `auto_analyze`** so statistics are maintained without a job. Parameter group change; may
require a reboot.

**Run `VACUUM` on the tables that need it**, from [`table-design.md`](table-design.md)'s
enumeration. `VACUUM FULL` takes a lock on the table; `VACUUM SORT ONLY` is narrower. Both are
maintenance-window work on production data.

```sql
VACUUM SORT ONLY <schema>.<table>;
ANALYZE <schema>.<table>;
```

**Re-enable version upgrades**, or document the change-control process that replaces them. One or
the other — an undocumented `false` is the finding.

**Acknowledge pending changes** before acting on any other finding in the report, since they may
resolve or invalidate some of them.

## Edge cases

- **Automatic maintenance is not a gap.** A cluster with `auto_analyze` on and no manual `ANALYZE`
  jobs is correctly configured. Rating it AMBER for "no maintenance jobs" is a false finding, and it
  is the most common error in this area.
- **`trailing` track is deliberate.** Do not rate it as out of date.
- **Serverless has no window and no parameter group.** Rate the track and the idle-window
  characteristic; nothing else applies.
- **A resize is not maintenance.** Elastic resize sorts nothing and reclaims nothing.
- **Multi-AZ cannot be paused**, so "maintenance during a pause" is not available on that shape.
- **`VACUUM` on a table being loaded** contends with the load. If load history shows continuous
  ingestion, the recommendation needs a window, and saying so is part of the recommendation.
- **This area works on `sys-strict`** because `SYS_VACUUM_HISTORY` and `SYS_ANALYZE_HISTORY` are
  `SYS_*` views — even though the table **state** they would be compared against is unavailable on
  Multi-AZ. Rate the process; mark the state UNKNOWN.

## Findings output

| # | Area | Finding | Rating | Recommendation |
|---|------|---------|--------|----------------|
| 1 | Maintenance | No `VACUUM` activity in 30 days and `auto_analyze` is off | RED | Enable `auto_analyze`; `VACUUM SORT ONLY` the tables named in table design finding 1 |
| 2 | Maintenance | Maintenance window sun:03:00-03:30 overlaps the observed weekly batch peak | AMBER | Move to sun:07:00-sun:07:30 |
| 3 | Maintenance | `AllowVersionUpgrade: false` with no change-control process stated | AMBER | Re-enable, or document the process that replaces it |
| 4 | Maintenance | `auto_analyze` on and automatic optimization active in the last 30 days | GREEN | — |

## Reference links

- [Considerations when using Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-usage-considerations.html) — online patching within 14 days during idle periods, up to 15 minutes, brief unavailability when no idle window occurs; track behaviour
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_VACUUM_HISTORY`, `SYS_ANALYZE_HISTORY`, `SYS_ANALYZE_COMPRESSION_HISTORY`, `SYS_AUTO_TABLE_OPTIMIZATION`, `SYS_AUTOMATIC_OPTIMIZATION` availability on both shapes
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — elastic resize does not sort tables or reclaim disk space
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — Multi-AZ cannot be paused or resumed; `SYS_*` views only
- [DescribeClusterParameters](https://docs.aws.amazon.com/redshift/latest/APIReference/API_DescribeClusterParameters.html) — the `Source` field distinguishing `user` from `engine-default`
