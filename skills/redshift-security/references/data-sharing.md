# Layer: Data sharing boundaries

## What this layer settles

**Where data leaves this warehouse's control.** Datashares, Spectrum and external schemas, Lake
Formation-managed catalogues, and `UNLOAD` destinations.

This layer exists because every other layer assumes the data stays inside the boundary. Datashares
and external catalogues move it, and the permissions that govern the move are **not** the local
grants that [`authorization.md`](authorization.md) reads.

Needs SQL: **yes** for definitions. Tier required: `full` or `sys-only` for the `SVV_` catalogue
views; the `SYS_*` usage views work on all tiers.

## Detection

### Step 1 — datashares, both directions

```sql
SELECT share_name, share_type, share_owner, source_database, consumer_database,
       is_publicaccessible, share_acl, producer_account, producer_namespace, managed_by, createdate
FROM svv_datashares;

SELECT share_type, share_name, object_type, object_name, include_new
FROM svv_datashare_objects ORDER BY share_name, object_name;

SELECT share_name, consumer_account, consumer_namespace, share_date
FROM svv_datashare_consumers;
```

Column names verified against
[SVV_DATASHARES](https://docs.aws.amazon.com/redshift/latest/dg/r_SVV_DATASHARES.html),
[SVV_DATASHARE_OBJECTS](https://docs.aws.amazon.com/redshift/latest/dg/r_SVV_DATASHARE_OBJECTS.html),
and
[SVV_DATASHARE_CONSUMERS](https://docs.aws.amazon.com/redshift/latest/dg/r_SVV_DATASHARE_CONSUMERS.html).

**The three views do not share a visibility rule, and the difference decides whether a zero-row
result is reportable:**

| View | Visible to | A zero-row result means |
|---|---|---|
| `SVV_DATASHARES` | Superusers, datashare owners, holders of ALTER or USAGE on a datashare | Nothing, unless you established the privilege. **Other users see no rows at all** |
| `SVV_DATASHARE_CONSUMERS` | Same as above | Same as above |
| `SVV_DATASHARE_OBJECTS` | **All users** — superusers see everything, regular users see only their own data | Still narrowed for a regular user, but the view itself is readable |

So an unprivileged identity gets **an empty result, not an error**, from two of the three. Report
`unavailable` with the privilege named, never "no datashares".

**Two columns are findings in their own right:**

- **`is_publicaccessible`** — true means this datashare may be consumed by a **publicly accessible**
  cluster. That is an exposure independent of the producer's own `PubliclyAccessible` setting, and it
  is easy to miss because the producer can be correctly private while sharing outward to something
  that is not.
- **`include_new`** on an OUTBOUND schema row — future tables, views, and SQL UDFs created in that
  schema are **added to the share automatically**. The boundary is therefore not fixed at what
  `SVV_DATASHARE_OBJECTS` lists today. Raise it whenever the share crosses an account.

**`share_owner` is an integer, not a name.** The reference suggests joining `SVL_USER_INFO` on
`usesysid` to resolve it — but `SVL_` is provisioned-single-AZ only, so that join fails on
`sys-only` and `sys-strict`. Report the numeric owner rather than dropping the row.

Report both directions and keep them apart:

- **Outbound** — data leaving. This is the exposure. Who consumes it, and are they in this account?
- **Inbound** — data arriving from a producer the customer does not control. Not an exposure of the
  customer's data, but a dependency and a supply-chain consideration.

The `SYS_*` usage views work on every tier and are the fallback on `sys-strict`:
`SYS_DATASHARE_USAGE_PRODUCER`, `SYS_DATASHARE_USAGE_CONSUMER`, `SYS_DATASHARE_CHANGE_LOG`, and
`SYS_DATASHARE_CROSS_REGION_USAGE`.

`SYS_DATASHARE_CHANGE_LOG` is the one to read carefully: it records **when a share's definition
changed**. A share that gained objects recently, without a corresponding change record on the
customer's side, is worth surfacing.

### Step 2 — the scope of each outbound share

Three questions per share, in increasing order of exposure:

1. **What objects are in it?** A share granting a whole schema will silently include tables added
   later. A share listing specific tables will not.
2. **Who consumes it?** A namespace in the same account is a different exposure from a namespace in
   another AWS account or another Region.
3. **Is consumer access scoped inside the share?** A consumer with access to the whole share sees
   everything in it.

**A schema-level share is the finding worth flagging even when nothing is currently wrong**, because
the exposure grows without any further action by anyone.

Cross-account consumer account IDs are customer-identifying. Report them, and mask them if the report
leaves the account.

### Step 3 — external schemas and Spectrum

```sql
SELECT schemaname, esoptions, databasename, schema_type FROM svv_external_schemas;
SELECT schemaname, tablename, location FROM svv_external_tables LIMIT 200;
```

External schemas point outward, and the direction of trust runs both ways:

- **Reading S3** — the cluster's IAM role governs what it can reach. An over-broad role means the
  warehouse can read buckets it has no business reading. That is a lateral-movement surface: anyone
  who can create an external table can read anything the role can reach.
- **The catalogue** — an AWS Glue Data Catalog, a Hive metastore, or a federated database. Report
  which.

Read the role's scope:

```
CLI:
  aws iam list-attached-role-policies --role-name <role> --profile <p> --region <r>
  aws iam get-role-policy --role-name <role> --policy-name <policy> --profile <p> --region <r>
```

Report whether the S3 resource ARNs are scoped to specific buckets and prefixes, or use `*`. Do not
paste the policy document verbatim if it names principals.

**RG clusters can query S3 buckets in a different Region**, which RA3 and DC2 cannot. That widens the
reachable surface for an over-broad role on RG, and it incurs cross-Region data transfer charges. Both
facts belong in the finding.

### Step 4 — Lake Formation

When the catalogue is Lake Formation-managed, permissions are enforced **outside Redshift's grants
entirely**. The `SVV_` grant views will not show them, and a Redshift-only authorization review will
report access that Lake Formation may be denying — or miss access it is allowing.

Report that the catalogue is Lake Formation-managed and state plainly that the effective permission
set is not visible from Redshift. Do not attempt to synthesise the combined permission set; say what
would settle it, which is a Lake Formation permissions review.

### Step 5 — `UNLOAD` destinations

```sql
SELECT date_trunc('day', start_time) AS day, count(*) AS unloads
FROM sys_unload_history
WHERE start_time > dateadd(day, -30, getdate())
GROUP BY 1 ORDER BY 1;
```

`SYS_UNLOAD_HISTORY` and `SYS_UNLOAD_DETAIL` are `SYS_*` views and work on all tiers.

**An `UNLOAD` to a bucket outside the account is a data egress path** and belongs in this layer
rather than in data integration. Report the destination buckets; whether each is authorised is a
question for the customer, and asking it is the finding.

Do not report the unloaded data, only destinations and counts.

## Rating criteria

| Observation | Rating | Why |
|---|---|---|
| No outbound shares, or shares scoped to named tables with in-account consumers; IAM role scoped to specific buckets and prefixes | GREEN | Data stays within a controlled boundary |
| Outbound shares to in-account namespaces, table-scoped, with a recorded owner | GREEN | Deliberate and reviewable |
| Outbound share granting a whole schema | AMBER | Objects added later are shared automatically, without review |
| Cross-account outbound share with no recorded business owner | AMBER | Data leaves the account with no accountable party |
| Inbound shares with no recorded producer contact | AMBER | An uncontrolled dependency |
| External schema whose IAM role has `s3:GetObject` on `*` | RED | Anyone able to create an external table can read any bucket the role reaches |
| **Cross-Region or cross-account outbound share the customer cannot account for** | RED | Data is leaving to a destination nobody owns |
| `UNLOAD` to a bucket outside the account, unaccounted for | RED | An active egress path |
| Lake Formation-managed catalogue | **UNKNOWN** for effective permissions | Not visible from Redshift; state it rather than guessing |
| Tier is `sys-strict` | **UNKNOWN** for definitions; rate the `SYS_*` usage facts | `SVV_` unavailable on Multi-AZ |
| Predicate unvalidated, zero rows | **UNKNOWN** | Ambiguous |

## Hardening

All customer-run. Revoking a datashare or narrowing a role **breaks the consumer immediately** — that
is the blast radius, and it must be stated on every item here.

**Narrow a schema-level share to named tables.** The consumer loses access to anything not named —
enumerate what they currently reach before changing it.

```sql
ALTER DATASHARE <name> REMOVE SCHEMA <schema>;
ALTER DATASHARE <name> ADD TABLE <schema>.<table>;
```

**Revoke an unaccounted-for share.** Irreversible from the consumer's perspective in the sense that
their queries fail at once.

```sql
REVOKE USAGE ON DATASHARE <name> FROM ACCOUNT '<account-id>';
```

**Scope the Spectrum IAM role** to specific buckets and prefixes. Any external table outside the new
scope stops working — enumerate the locations from `svv_external_tables` first. This is the
highest-value change in the layer.

**Record an owner for every share, inbound and outbound.** Not a technical change, and it is what makes
the next review possible.

**Restrict `UNLOAD` destinations** through the role's policy rather than by asking people not to.

### Horizon placement

| Finding | Horizon |
|---|---|
| Unaccounted-for cross-account or cross-Region share | 30 days |
| Spectrum role with `s3:*` or bucket `*` | 30 days |
| Unaccounted-for `UNLOAD` egress path | 30 days |
| Schema-level share narrowed to tables | 60 days |
| Owners recorded for all shares | 60 days |
| Lake Formation permissions review | 90 days |
| Multi-tenancy and boundary redesign | 90 days |

## Edge cases

- **A consumer's access is not in local grants.** A Redshift-only grant review will not show what a
  datashare consumer can read. This layer is the only place it appears.
- **Lake Formation permissions are invisible from Redshift.** UNKNOWN, stated plainly.
- **A resize closes datasharing connections** — elastic resize while metadata migrates, classic resize
  at restart. Consumers see an outage. Relevant when a migration is planned; cite
  `redshift-migration-check`.
- **Inbound is a dependency, not an exposure of the customer's data.** Do not rate it as a leak.
- **Cross-Region share usage incurs charges** and appears in `SYS_DATASHARE_CROSS_REGION_USAGE`. Cost
  belongs to `redshift-cost-intelligence`.
- **External tables are not in `SVV_TABLE_INFO`**, so a table-design review will not see them. That is
  expected, not a gap.
- **Consumer account IDs are customer-identifying.** Mask them when the report leaves the account.

## Findings output

| # | Layer | Finding | Rating | Exposure | Remediation | Horizon |
|---|-------|---------|--------|----------|-------------|---------|
| 1 | Data sharing | The Spectrum IAM role grants `s3:GetObject` on `arn:aws:s3:::*` | RED | Any user who can create an external table can read every bucket the role reaches, including buckets unrelated to analytics | Scope to the buckets and prefixes named in `svv_external_tables` | 30 days |
| 2 | Data sharing | `sales_share` shares schema `sales` rather than named tables, to a cross-account consumer | AMBER | Tables added to `sales` later are shared automatically with no review | Replace the schema grant with explicit table grants | 60 days |
| 3 | Data sharing | 2 inbound datashares with no recorded producer contact | AMBER | An uncontrolled external dependency; the producer can alter or revoke it | Record owner and contact for each | 60 days |
| 4 | Data sharing | Catalogue `logs_db` is Lake Formation-managed | UNKNOWN | Effective permissions are not visible from Redshift | Conduct a Lake Formation permissions review | 90 days |

## Reference links

- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_DATASHARE_USAGE_PRODUCER`, `SYS_DATASHARE_USAGE_CONSUMER`, `SYS_DATASHARE_CHANGE_LOG`, `SYS_DATASHARE_CROSS_REGION_USAGE`, `SYS_UNLOAD_HISTORY`, `SYS_UNLOAD_DETAIL`, `SYS_EXTERNAL_QUERY_DETAIL`; available on both shapes
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `SVV_` unavailable on Multi-AZ, which removes the catalogue and datashare definition views
- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) — RG supports querying S3 in a different Region with data transfer charges; RA3 and DC2 are same-Region only; RG runs the data lake query engine on compute nodes
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — datasharing connections close during both elastic and classic resize
