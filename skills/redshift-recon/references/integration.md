# Module: integration

## What this module reports

**What this warehouse is connected to.** Datashares produced and consumed, external schemas and
their catalogues, materialized views, zero-ETL integrations, and streaming ingestion.

Facts only. Whether a datashare boundary is appropriate is `redshift-security`'s call; whether a
materialized view refresh strategy is sound is `redshift-operation-review`'s.

Needs SQL: **yes** for most of it. Tier required: `full` or `sys-only` for the `SVV_` catalogue
views; **`sys-strict` loses them and this module degrades heavily.**

## Detection

### Step 1 — datashares, both directions

```sql
-- Shares this cluster produces, and shares it consumes
-- SVV_DATASHARES: share_name, share_id, share_owner, source_database,
--                 consumer_database, share_type, createdate, is_publicaccessible,
--                 share_acl, producer_account, producer_namespace, managed_by
SELECT share_name, share_type, source_database, consumer_database,
       is_publicaccessible, producer_account, producer_namespace, managed_by, createdate
FROM svv_datashares
ORDER BY share_type, share_name;

-- Objects inside each share
-- SVV_DATASHARE_OBJECTS: share_type, share_name, object_type, object_name,
--                        producer_account, producer_namespace, include_new
SELECT share_type, share_name, object_type, object_name, include_new
FROM svv_datashare_objects
ORDER BY share_name, object_type;
```

Three columns here carry more weight than the rest:

- **`share_type`** is `INBOUND` or `OUTBOUND` — the direction, which is the fact that matters most.
- **`is_publicaccessible`** says whether the share may be consumed by a publicly accessible
  cluster. Report it; `redshift-security` rates it.
- **`include_new`** on an `OUTBOUND` schema-level share means **objects added to that schema later
  are shared automatically**. This is the exposure that grows without anyone acting, so report it
  per share rather than only reporting the object list.

`managed_by` names the AWS service managing the share, if any.

Column names from
[SVV_DATASHARES](https://docs.aws.amazon.com/redshift/latest/dg/r_SVV_DATASHARES.html) and
[SVV_DATASHARE_OBJECTS](https://docs.aws.amazon.com/redshift/latest/dg/r_SVV_DATASHARE_OBJECTS.html).

**Visibility caveat.** `SVV_DATASHARES` is visible to superusers, datashare owners, and users with
`ALTER` or `USAGE` on a datashare. **Everyone else sees no rows at all.** Zero rows from a
non-privileged identity therefore means nothing. Establish the privilege level before reporting a
zero, and emit `unavailable: true` with the reason when it cannot be established.

`SHOW DATASHARES` is the documented discovery command and is updated as features are released;
prefer it when the connected identity can run it.

`share_type` distinguishes outbound from inbound, which is the fact that matters most here — a
cluster consuming a share depends on a producer it does not control, and that is a dependency the
customer needs recorded.

Cross-account consumers are a data boundary. Report the consumer account IDs **as returned**, and
note that they are customer-identifying when the report leaves the account.

`SYS_DATASHARE_USAGE_PRODUCER`, `SYS_DATASHARE_USAGE_CONSUMER`, `SYS_DATASHARE_CHANGE_LOG`, and
`SYS_DATASHARE_CROSS_REGION_USAGE` are `SYS_*` views and therefore available on **all three
tiers**. On `sys-strict`, use them for usage facts even though the `SVV_` definition views are
gone.

### Step 2 — external schemas and catalogues

```sql
SELECT schemaname, esoptions, databasename, schema_type
FROM svv_external_schemas;

SELECT schemaname, tablename, location, input_format, serialization_lib
FROM svv_external_tables
LIMIT 200;
```

Report the catalogue type — AWS Glue Data Catalog, a Hive metastore, a federated PostgreSQL or
MySQL source, or Redshift Spectrum on S3 — and the S3 locations for external tables.

Two facts worth pulling out because they change behaviour materially:

- **External tables are not in `SVV_TABLE_INFO`.** The `storage` module will not see them. That is
  why they belong here.
- **RG clusters can query S3 buckets in a different Region**, which RA3 and DC2 cannot. Report the
  bucket Region alongside the cluster Region when it differs, and note that cross-Region queries
  incur data transfer charges. Whether that cost matters is
  `redshift-cost-intelligence`'s to quantify.

### Step 3 — materialized views

```sql
SELECT database_name, schema_name, name, autorefresh, is_stale
FROM svv_mv_info;
```

`autorefresh` and `is_stale` together are the useful pair. Also read the `SYS_*` refresh history,
which works on every tier:

```sql
SELECT mv_name, status, start_time, elapsed_time / 1000000.0 AS elapsed_sec
FROM sys_mv_refresh_history
WHERE start_time > dateadd(day, -30, getdate())
ORDER BY start_time DESC
LIMIT 100;
```

**A materialized view created `BACKUP NO` is not retained through a classic resize when the target
node type is not RG or RA3.** Report which materialized views carry `BACKUP NO` — this is a
data-loss surface that `redshift-migration-check` scores.

### Step 4 — zero-ETL and streaming ingestion

```
CLI:
  # Inbound zero-ETL integrations. This call covers BOTH shapes -- the target is identified by
  # ARN, so a Serverless namespace is returned here too.
  aws redshift describe-inbound-integrations --profile <p> --region <r>

  # The redshift-serverless service has NO integration operation. Verified against the CLI: none
  # of its subcommands contain "integration". Do not look for a namespace-scoped equivalent --
  # enumerate the namespace, then read integration state from the SYS_* views below.
  aws redshift-serverless list-namespaces --profile <p> --region <r>
```

`SYS_INTEGRATION_ACTIVITY`, `SYS_INTEGRATION_TABLE_ACTIVITY`, and
`SYS_INTEGRATION_TABLE_STATE_CHANGE` are `SYS_*` views and work on all tiers. Use them for
zero-ETL integration state.

For streaming ingestion from Kinesis Data Streams or Amazon MSK, the external schema appears in
Step 2 and `SYS_STREAM_SCAN_STATES` and `SYS_STREAM_SCAN_ERRORS` carry the runtime facts. Report
error **counts**, not error payloads.

## Output Schema

```yaml
integration:
  unavailable: false
  datashares:
    outbound:
      - name: sales_share
        object_count: 14
        consumers: ["<namespace-guid>"]
        cross_account: false
    inbound:
      - name: ref_data_share
        producer_namespace: "<namespace-guid>"
    definitions_unavailable: false       # true on sys-strict
  external_schemas:
    - name: spectrum_logs
      type: glue
      database: logs_db
      table_count: 42
      s3_regions: ["us-east-1"]
      cross_region: false
  materialized_views:
    count: 8
    autorefresh_enabled: 5
    stale: 1
    backup_no: ["mv_daily_rollup"]
  zero_etl_integrations:
    count: 1
    states: [{name: aurora_to_rs, state: active}]
  streaming_ingestion:
    schemas: ["kinesis_events"]
    scan_errors_30d: 0
```

Keys that do not apply are present with `null`, never absent.

## Degradation

| Situation | Emit |
|---|---|
| Tier is `sys-strict` | `datashares.definitions_unavailable: true`, `external_schemas: {unavailable: true, reason: "SVV_ views unavailable on Multi-AZ"}`, `materialized_views.count: null` — but **keep** the `SYS_*`-derived usage, refresh history, and integration state |
| SQL unreachable | whole module `unavailable: true` + `reason:` |
| Non-superuser | catalogue views can return a narrowed set; keep the values and add `reason: "connected identity is not a superuser; enumeration may be incomplete"` |
| `describe-inbound-integrations` denied | `zero_etl_integrations: {unavailable: true, reason: "..."}` |
| Query succeeded, no rows | real zero; `count: 0` is reportable |

`sys-strict` is the interesting case: this module loses its **definition** views but keeps its
**usage** views. Report the split explicitly rather than declaring the whole module unavailable —
partial facts clearly labelled are more useful than none.

## Edge cases

- **A consumed datashare is an external dependency.** The producer can revoke or alter it. Report
  inbound shares distinctly from outbound; a reader scanning for "what do we share out" will
  otherwise miss what breaks when someone else changes something.
- **External tables are invisible to `SVV_TABLE_INFO`.** Do not reconcile the table counts from
  this module and the `storage` module — they count different things. Say so.
- **Cross-Region S3 access on RG** removes a limitation that applies to RA3 and DC2. Report it as
  a capability fact, not an anomaly.
- **`BACKUP NO` materialized views** are the most commonly missed data-loss surface in a migration.
  Always enumerate them by name.
- **Lake Formation-managed catalogues** apply permissions outside Redshift's grants. Report that
  the catalogue is Lake Formation-managed; the effective permission set is `redshift-security`'s
  problem, not a fact this module can read.
- **Zero-ETL integration in a failed or syncing state** is not the same as absent. Report the
  state string as returned.

## Reference links

- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_DATASHARE_*`, `SYS_MV_REFRESH_HISTORY`, `SYS_MV_STATE`, `SYS_INTEGRATION_*`, `SYS_STREAM_SCAN_*`, `SYS_EXTERNAL_QUERY_DETAIL`; available on clusters and serverless workgroups
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `SVV_` unavailable on Multi-AZ, which removes the definition views this module prefers
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — `BACKUP NO` relations, including materialized views, are not retained through classic resize to non-RG/RA3 targets; datasharing connections close during resize
- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) — RG supports querying S3 in a different Region with data transfer charges; RA3 and DC2 are same-Region only; RG runs the data lake engine on compute nodes
