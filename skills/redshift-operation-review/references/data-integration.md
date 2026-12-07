# Area: Data integration

## What this area settles

**Whether data gets in and out reliably, and whether the connections to other systems are sound.**
`COPY` and `UNLOAD` patterns, load failure rates, datashare posture, external schemas, materialized
view freshness, and zero-ETL or streaming ingestion state.

Needs SQL: **yes**. Tier required: **any** for the `SYS_*` load and integration history; `full` or
`sys-only` for the `SVV_` catalogue views.

## Detection

### Step 1 — load activity and failure rate

```sql
SELECT date_trunc('day', start_time) AS day,
       count(*)                      AS loads,
       sum(CASE WHEN status <> 'success' THEN 1 ELSE 0 END) AS failed
FROM sys_load_history
WHERE start_time > dateadd(day, -30, getdate())
GROUP BY 1 ORDER BY 1;
```

Then the error breakdown:

```sql
SELECT error_code, count(*) AS n
FROM sys_load_error_detail
WHERE start_time > dateadd(day, -30, getdate())
GROUP BY 1 ORDER BY n DESC;
```

**`SYS_LOAD_ERROR_DETAIL` echoes fragments of rejected rows.** Treat its output as customer data:
report **error codes and counts only**, never the row fragments. This is the single easiest place in
the whole skill to leak customer data into a report.

A steady low failure rate is often deliberate — a pipeline using `MAXERROR` to tolerate a known bad
percentage. Establish whether failures are tolerated by design before rating them.

### Step 2 — load pattern quality

Read from `SYS_LOAD_HISTORY` and `SYS_COPY_JOB*`:

- **file count per `COPY`** — many small files load slower than fewer larger ones because slice
  parallelism cannot be used
- **compression** — uncompressed source files transfer more bytes
- **manifest usage** — a manifest makes the file set explicit and reproducible
- **`COPY` versus row-by-row `INSERT`** — a workload doing single-row `INSERT` at volume is using
  Redshift as an OLTP store, which is a design finding

`SYS_COPY_JOB`, `SYS_COPY_JOB_DETAIL`, and `SYS_COPY_JOB_INFO` cover auto-copy jobs and are `SYS_*`
views, so they work on all tiers.

### Step 3 — `UNLOAD` posture

```sql
SELECT date_trunc('day', start_time) AS day, count(*) AS unloads
FROM sys_unload_history
WHERE start_time > dateadd(day, -30, getdate())
GROUP BY 1 ORDER BY 1;
```

Check `SYS_UNLOAD_DETAIL` for destinations. An `UNLOAD` to a bucket outside the account is a data
egress path — report it; whether it is authorised is `redshift-security`'s call.

### Step 4 — Enhanced VPC Routing and S3 reachability

When Enhanced VPC Routing is enabled, `COPY` and `UNLOAD` traffic is forced through the VPC. S3
access then requires a VPC endpoint, a NAT gateway, or an internet gateway. **Enhanced VPC Routing
enabled with no S3 route is a RED that presents as intermittent load failures** rather than as a
configuration error, which is why it belongs in this area rather than only in networking.

```
CLI:
  aws ec2 describe-vpc-endpoints --profile <p> --region <r> \
    --query 'VpcEndpoints[?ServiceName==`com.amazonaws.<region>.s3`].{Id:VpcEndpointId,Vpc:VpcId,Type:VpcEndpointType}'
```

### Step 5 — datashares

```sql
SELECT share_name, share_type, share_owner, source_database, consumer_database,
       producer_account, producer_namespace, managed_by, createdate
FROM svv_datashares;
```

Columns verified against
[SVV_DATASHARES](https://docs.aws.amazon.com/redshift/latest/dg/r_SVV_DATASHARES.html).

> **A zero-row result here is not evidence of no datashares.** The view is visible only to
> superusers, datashare owners, and holders of ALTER or USAGE on a datashare — everyone else sees
> **no rows and no error**. Establish the privilege level, or rate this check **UNKNOWN**.
>
> `SVV_` is also unavailable on `sys-strict`, so on Multi-AZ this step has no path. Fall back to the
> `SYS_DATASHARE_*` views below, which work on every tier.

`redshift-security` owns the exposure verdict on datashares, including `is_publicaccessible` and
`include_new` — see
[`../../redshift-security/references/data-sharing.md`](../../redshift-security/references/data-sharing.md).
This area rates the **operational** dependency only. One verdict per finding.

Rate the **operational** dependency, not the security boundary:

- **Inbound** shares are dependencies on a producer the customer does not control. The producer can
  revoke or alter them.
- **Outbound** shares are commitments to consumers. A resize closes consumer connections.

`SYS_DATASHARE_USAGE_PRODUCER`, `SYS_DATASHARE_USAGE_CONSUMER`, and `SYS_DATASHARE_CHANGE_LOG` are
`SYS_*` and work on all tiers — use them on `sys-strict` where the `SVV_` definition views are gone.

Whether a cross-account share is appropriate is `redshift-security`'s verdict. Cite it.

### Step 6 — materialized view freshness

```sql
SELECT database_name, schema_name, name, autorefresh, is_stale FROM svv_mv_info;

SELECT mv_name, status, start_time, elapsed_time / 1000000.0 AS elapsed_sec
FROM sys_mv_refresh_history
WHERE start_time > dateadd(day, -30, getdate())
ORDER BY start_time DESC LIMIT 100;
```

A stale materialized view serving a dashboard is a correctness problem presented as a performance
win — the query is fast and the answer is wrong. Rate `is_stale` with `autorefresh` together.

**Materialized views created `BACKUP NO` are not retained through a classic resize when the target
node type is not RG or RA3.** Enumerate them by name; it is a data-loss surface that
`redshift-migration-check` scores.

### Step 7 — zero-ETL and streaming ingestion

`SYS_INTEGRATION_ACTIVITY`, `SYS_INTEGRATION_TABLE_ACTIVITY`, and
`SYS_INTEGRATION_TABLE_STATE_CHANGE` carry zero-ETL state. `SYS_STREAM_SCAN_STATES` and
`SYS_STREAM_SCAN_ERRORS` carry streaming ingestion state. All are `SYS_*` and work on every tier.

Report error **counts**, not payloads.

## Rating criteria

| Observation | Rating | Why |
|---|---|---|
| Loads succeed, `COPY` from compressed multi-file sets with manifests, materialized views fresh | GREEN | Ingestion is reliable and efficient |
| Load failure rate under 1%, or explained by a deliberate `MAXERROR` | GREEN | Tolerated by design |
| Load failure rate 1-5% not explained by design | AMBER | Data quality or pipeline instability |
| Load failure rate above 5% | RED | Ingestion is unreliable |
| Enhanced VPC Routing enabled with no S3 VPC endpoint, NAT, or internet gateway | RED | `COPY` and `UNLOAD` fail intermittently |
| Many small files per `COPY` | AMBER | Slice parallelism unused; loads slower than necessary |
| Row-by-row `INSERT` at volume instead of `COPY` | AMBER | Redshift used as an OLTP store |
| Materialized views `is_stale` with `autorefresh` off | AMBER | Dashboards serve stale answers quickly |
| Inbound datashares with no documented owner or dependency record | AMBER | An uncontrolled external dependency |
| Materialized views created `BACKUP NO` | AMBER | Will not survive classic resize to a non-RG/RA3 target |
| `sys_load_history` denied, or the predicate unvalidated | **UNKNOWN** | Not GREEN |
| Tier is `sys-strict`, so catalogue definitions are unreadable | **UNKNOWN** for definitions; rate the `SYS_*` usage facts | `SVV_` unavailable on Multi-AZ |
| No loads in the window | **UNKNOWN** | May be correct for a read-only mart; ask |

## Recommendations for RED and AMBER

All customer-run.

**Create an S3 VPC endpoint** when Enhanced VPC Routing has no S3 route. This is the highest-value
fix in the area because the symptom is intermittent and hard to diagnose.

```bash
aws ec2 create-vpc-endpoint --vpc-id <vpc> \
  --service-name com.amazonaws.<region>.s3 \
  --route-table-ids <rtb> --profile <p> --region <r>
```

**Consolidate load files** so the count is a multiple of the slice count, and compress them.
Pipeline work, not a Redshift change.

**Enable autorefresh** on materialized views that are stale and cheap to refresh.

```sql
ALTER MATERIALIZED VIEW <schema>.<name> AUTO REFRESH YES;
```

**Recreate `BACKUP NO` materialized views without it**, or record them as objects to recreate after
a resize.

**Replace row-by-row `INSERT` with `COPY`** or batched inserts. Application work.

Creating a VPC endpoint changes network configuration and incurs cost. `ALTER MATERIALIZED VIEW`
changes refresh behaviour and consumes capacity on refresh. State both.

## Edge cases

- **`SYS_LOAD_ERROR_DETAIL` output is customer data.** Codes and counts only.
- **External tables are not in `SVV_TABLE_INFO`**, so this area — not table design — owns them. Do
  not reconcile the two table counts.
- **RG supports cross-Region S3 queries**, which RA3 and DC2 do not, and cross-Region transfer
  incurs charges. Report the capability; cost is `redshift-cost-intelligence`'s.
- **Lake Formation-managed catalogues** apply permissions outside Redshift's grants. Report that the
  catalogue is Lake Formation-managed and route the effective permission question to
  `redshift-security`.
- **A resize closes datasharing connections** — elastic resize while migrating metadata, classic
  resize at restart. Consumers see an outage. Name it when a migration is planned.
- **Zero-ETL in a syncing or failed state** is not absent. Report the state string as returned.
- **No loads at all** can be correct. Ask rather than rating it RED.

## Findings output

| # | Area | Finding | Rating | Recommendation |
|---|------|---------|--------|----------------|
| 1 | Data integration | Enhanced VPC Routing enabled; no S3 VPC endpoint in the cluster's VPC | RED | Create an S3 VPC endpoint; loads currently fail intermittently |
| 2 | Data integration | 4 of 892 loads failed in 30 days (0.45%), error code 1216 | GREEN | Confirm the `MAXERROR` tolerance is deliberate |
| 3 | Data integration | `mv_daily_rollup` is stale with `autorefresh` off, and was created `BACKUP NO` | AMBER | Enable autorefresh; recreate without `BACKUP NO` or list it for post-resize recreation |
| 4 | Data integration | 2 inbound datashares with no recorded producer owner | AMBER | Record the dependency and the producer contact |

## Reference links

- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_LOAD_HISTORY`, `SYS_LOAD_ERROR_DETAIL`, `SYS_COPY_JOB*`, `SYS_UNLOAD_HISTORY`, `SYS_UNLOAD_DETAIL`, `SYS_MV_REFRESH_HISTORY`, `SYS_MV_STATE`, `SYS_DATASHARE_*`, `SYS_INTEGRATION_*`, `SYS_STREAM_SCAN_*`; available on clusters and serverless workgroups
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — `BACKUP NO` relations including materialized views are not retained through classic resize to non-RG/RA3 targets; datasharing connections close during resize
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `SVV_` unavailable on Multi-AZ, which removes the catalogue definition views
- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) — RG queries S3 across Regions with data transfer charges; RA3 and DC2 are same-Region only
