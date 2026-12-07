# Area: Feature compatibility

## What this area settles

**What the workload uses today that the target does not do, or does differently.** This is the
SCORING HOME for anything the target cannot do at all, and it carries the largest deduction cap
(25) because a capability with no equivalent is the failure mode that turns a migration into a
rollback.

A gap is only a gap if the workload actually depends on it. "Serverless does not support Manual
WLM" is not a finding on a cluster running Auto WLM. Establish use before scoring.

Needs SQL: **yes** for detecting what the workload uses. Tier required: varies per check.

## Detection

### Step 1 — system view families the target will not have

This is the most common real gap, because customer dashboards, scheduled jobs, and internal
tooling query these views directly.

| Target | Views available |
|---|---|
| Provisioned, single-AZ | `SYS_*`, all `SVV_*`, plus `STL_*` `STV_*` `SVL_*` `SVCS_*` |
| Provisioned, **Multi-AZ** | **`SYS_*` only** — `STL_`, `STV_`, `SVL_`, `SVCS_` **and `SVV_`** are all disabled |
| Serverless | `SYS_*` plus a **subset** of `SVV_*` |

**Multi-AZ is stricter than serverless.** `SVV_` survives a move to serverless and does not
survive a move to Multi-AZ. Getting this backwards understates the gap.

Detect dependence from query history:

```sql
SELECT user_id, count(*) AS hits
FROM sys_query_history
WHERE start_time > dateadd(day, -30, getdate())
  AND (query_text ILIKE '%stl\_%' OR query_text ILIKE '%svl\_%'
       OR query_text ILIKE '%stv\_%' OR query_text ILIKE '%svcs\_%'
       OR query_text ILIKE '%svv\_%')
GROUP BY user_id
ORDER BY hits DESC;
```

Count **per distinct view family the target lacks**, not per query and not per dashboard. Do
not paste the matched `query_text` into the report — it can carry literal customer values.

This requires `SYS:MONITOR` on the connecting identity, or the result narrows silently to the
caller's own queries. Pre-flight gate 4 covers it.

### Step 2 — WLM configuration, for a serverless target

Serverless does not accept these WLM configuration keys, per
[Setting query queues](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-workgroup-query-queues.html):

`max_execution_time`, `short_query_queue`, `auto_wlm`, `concurrency_scaling`, `priority`,
`queue_type`, `query_concurrency`, `memory_percent_to_use`, `user_group`,
`user_group_wild_card`.

The `hop` and `change_query_priority` **actions** are also unsupported, and **queue priorities
are provisioned-only**.

Note that `auto_wlm` and `concurrency_scaling` are on that list. Framing this gap as "Manual
WLM only" is too narrow — an Auto WLM cluster with Concurrency Scaling configured also loses
configuration surface.

```
CLI:
  aws redshift describe-cluster-parameters --parameter-group-name <pg> \
    --profile <p> --region <r> \
    --query 'Parameters[?ParameterName==`wlm_json_configuration`]'
```

Score a queue definition that carries unsupported keys as **requires rework** (4) when the
intent survives under serverless auto-scaling, and **blocking** (10) only when the workload
depends on a behaviour with no equivalent — a hard SLA enforced by `max_execution_time`, for
example.

### Step 3 — audit logging destination, for a serverless target

Provisioned clusters can export audit logs to **CloudWatch Logs or Amazon S3**. Redshift
Serverless exports connection, user, and user-activity logs to **CloudWatch Logs only**.

A provisioned cluster shipping audit logs to S3 — commonly because a compliance pipeline reads
that bucket — has no serverless equivalent for that destination. That is a real gap with a real
downstream owner, not a footnote.

```
CLI:
  aws redshift describe-logging-status --cluster-identifier <id> \
    --profile <p> --region <r>
```

### Step 4 — RG-specific behavioural differences

Verified from
[Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html):

- **Spectrum performance.** RG runs the integrated data lake query engine on the cluster's
  compute nodes rather than on a separate Spectrum fleet. Spectrum-heavy workloads may run
  slower after moving to RG. The documented remedy is more nodes or a larger RG node type —
  which makes this a sizing consequence as well, so cross-reference
  [`capacity-sizing.md`](capacity-sizing.md) rather than scoring it twice.
- **Spectrum cross-Region.** RG *removes* a limitation: it can query S3 buckets in a different
  Region, which RA3 and DC2 cannot. Cross-Region queries incur data transfer charges. Report
  it as an informational difference, not a gap.
- **Cursor result-set limits change with the target, and can go down.** Redshift materializes the
  entire result set on the leader node when the first row is fetched, and caps it by node type.
  Maximum total result set per cluster, in MB, from the
  [Cursor constraints](https://docs.aws.amazon.com/redshift/latest/dg/declare.html) section of
  DECLARE:

  | Target | Max result set (MB) |
  |---|---|
  | `rg.12xlarge` multi-node | 7,200,000 |
  | `rg.4xlarge` multi-node | 1,600,000 |
  | `rg.xlarge` multi-node | 240,000 |
  | `rg.large` multi-node | 100,000 |
  | `ra3.16xlarge` multi-node | 14,400,000 |
  | `ra3.4xlarge` multi-node | 3,200,000 |
  | `ra3.xlplus` multi-node / single | 1,000,000 / 64,000 |
  | `ra3.large` multi-node / single | 240,000 / 8,000 |
  | `dc2.8xlarge` multi-node | 3,200,000 |
  | `dc2.large` multi-node / single | 192,000 / 8,000 |
  | **Redshift Serverless** | **150,000** |

  **Compute source minus target and report the delta, not the target value alone.** Several common
  moves *reduce* the ceiling, and a cursor-heavy workload fails after the migration rather than
  during it:

  | Move | Source | Target | Effect |
  |---|---|---|---|
  | `dc2.large` multi -> Serverless | 192,000 | 150,000 | **Reduction of 42,000 MB** |
  | `dc2.8xlarge` multi -> Serverless | 3,200,000 | 150,000 | **Reduction of over 95%** |
  | `ra3.4xlarge` multi -> Serverless | 3,200,000 | 150,000 | **Reduction of over 95%** |
  | `dc2.8xlarge` multi -> `ra3.4xlarge` multi | 3,200,000 | 3,200,000 | No change |
  | `dc2.large` multi -> `ra3.large` multi | 192,000 | 240,000 | Increase |
  | `ra3.4xlarge` multi -> `rg.4xlarge` multi | 3,200,000 | 1,600,000 | **Halved** |

  Provisioned-to-serverless is where this bites hardest, and it is easy to miss because serverless
  is otherwise the more elastic shape. **A measured reduction with a cursor-dependent workload is a
  blocking gap; a reduction with no evidence of cursor use is an informational note.**

  Read the current configuration and active cursors from `STV_CURSOR_CONFIGURATION` (superuser) and
  `STV_ACTIVE_CURSORS` — but **both are `STV_`, so they exist only on provisioned single-AZ.** On a
  Multi-AZ source this check has no SQL path and the delta must be reported from the table above
  with the workload evidence marked UNKNOWN.

  **Do not read `max_cursor_result_set_size`.** That parameter
  [is no longer used](https://docs.aws.amazon.com/redshift/latest/dg/max_cursor_result_set_size.html).
  Reporting its value as the effective limit is wrong, and it will still appear in a parameter-group
  dump.

- **Concurrency Scaling on >32 nodes moving to `rg.12xlarge`** is retained under elastic resize
  or snapshot-restore and **lost under classic resize**. Because the outcome depends on the
  path, [`resize-path.md`](resize-path.md) detects it and this area scores it. When the only
  available path is classic resize and the workload depends on Concurrency Scaling, that is a
  **blocking gap (10)** and sets hard blocker #4.

### Step 5 — serverless network prerequisites

Serverless requires subnets spanning at least **two Availability Zones without Enhanced VPC
Routing, or three with it**. A subnet group that cannot satisfy this blocks the move outright —
treat it as a blocking gap, not a configuration note.

Serverless also applies **online patching**: updates land within 14 days during an idle period,
typically taking up to 15 minutes. If no 15-minute idle window occurs within 14 days, the
endpoint may briefly become unavailable. For a genuinely 24x7 workload this is a behavioural
change from a provisioned maintenance window. Score it here as a behavioural difference (2) and
let [`workload-fit.md`](workload-fit.md) carry the economics.

## Scoring

**Counting unit: each distinct capability the source uses that the target lacks or changes.**
"Monitoring depends on `SVL_QUERY_SUMMARY`" is one item regardless of how many dashboards read
it. Deduction cap: 25. Severity mapping is in
[`report-generation.md`](report-generation.md).

**This area is the scoring home for anything the target cannot do at all.** A blocking gap here
sets hard blocker #4 and caps the score at 59. When a finding could also be scored under
workload fit — Manual WLM is the recurring case — pick one. If it blocks, it is Category 1. If
it is a tuning-control loss the workload can absorb, it is Category 6. Never both.

## Edge cases

- **Multi-AZ target with `SVV_`-dependent tooling.** Easy to miss because `SVV_` looks portable.
  It is not, on Multi-AZ.
- **Multi-AZ target cannot be unencrypted, cannot be paused or resumed, and is restricted to
  ports 5431-5455 and 8191-8215.** A workload pinned to port 5439 is fine; one pinned outside
  those ranges is a blocking gap. Elastic IP addresses cannot be attached, and a cluster with
  one attached cannot convert from single-AZ to Multi-AZ.
- **Python UDFs.** In use anywhere, this belongs to
  [`deprecated-features.md`](deprecated-features.md), not here — it has an announced end date
  independent of the migration.
- **No query history.** Without `SYS:MONITOR` or with a short retention window, absence of
  `STL_` hits is **not** evidence that nothing depends on them. Report the check as UNKNOWN and
  say what would settle it: asking the customer which dashboards and jobs query Redshift
  directly.
- **Interleaved sort keys** on a DC2.large to RA3.large move are auto-converted to compound.
  Data readiness owns it.

## Findings output

| # | Category | Finding | Counting Unit | Severity | Pts | Rule Applied |
|---|---|---|---|---|---|---|
| 1 | Feature compatibility | Monitoring queries read `SVL_QUERY_SUMMARY`, absent on the serverless target | capability | HIGH | 10 | `gap_is_blocking` |
| 2 | Feature compatibility | WLM config uses `query_concurrency` and `priority`, unsupported on serverless | capability | MEDIUM | 4 | `gap_requires_rework` |
| 3 | Feature compatibility | Audit logs ship to S3; serverless supports CloudWatch Logs only | capability | MEDIUM | 4 | `gap_requires_rework` |
| 4 | Feature compatibility | RG runs the data lake engine on compute nodes; Spectrum-heavy queries may slow | capability | LOW | 2 | behavioural difference |

## Reference links

- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `STL`/`SVCS`/`SVL`/`SVV`/`STV` all unusable on Multi-AZ; encryption mandatory; no pause/resume; port ranges; Elastic IP restrictions; node and subnet minimums
- [System monitoring (provisioned only)](https://docs.aws.amazon.com/redshift/latest/dg/c_intro_system_views.html) — `STL`/`STV`/`SVCS`/`SVL` are provisioned-only
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_*` availability across clusters and serverless workgroups
- [Setting query queues (serverless)](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-workgroup-query-queues.html) — the ten unsupported WLM keys, unsupported `hop` and `change_query_priority` actions, provisioned-only queue priorities
- [Audit logging for Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-audit-logging.html) — CloudWatch Logs is the only serverless destination
- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) — RG Spectrum behaviour and cross-Region S3 support, cursor size differences, Concurrency Scaling eligibility by resize path
- [Considerations when using Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-usage-considerations.html) — 150,000 MB cursor ceiling, online patching behaviour, Availability Zone requirements
