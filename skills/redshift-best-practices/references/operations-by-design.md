# Operations by design

## The decision

**What to build in at the start so it does not have to be retrofitted.** Availability posture, backup
strategy, monitoring, audit logging, infrastructure as code, and the choices that are cheap now and
expensive later.

This file is **advisory**. To assess an existing environment's operational posture, route to
`redshift-operation-review`.

The theme: several Redshift decisions are **effectively irreversible or costly to reverse**, and they are
all made at creation time. This file is about not painting yourself into those corners.

## The choices that are expensive to change later

### Encryption

**Encryption cannot be enabled in place, and cannot be disabled.** Changing it means snapshot, restore
into a new cluster, and an endpoint cutover — with downtime.

Consequence: **encrypt at creation, with a customer-managed key.** The incremental cost at creation is
nothing; the cost of adding it to a production warehouse a year later is a maintenance window and a
cutover.

A related constraint that surprises people: **a Multi-AZ deployment cannot be created unencrypted.** An
unencrypted cluster cannot convert to Multi-AZ without being re-encrypted first.

### Subnet group Availability Zone span

**Multi-AZ requires a subnet group spanning three or more Availability Zones.** Serverless requires two
without Enhanced VPC Routing, three with it.

Consequence: **create the subnet group across three Availability Zones from the start**, even for a
single-AZ cluster. It costs nothing and it keeps Multi-AZ reachable. A two-AZ subnet group is the most
common blocker to enabling Multi-AZ later, and fixing it means changing the cluster's subnet group.

### Port

**Multi-AZ deployments cannot run outside ports 5431-5455 and 8191-8215.**

Consequence: **stay inside those ranges.** A cluster on port 5000 works fine and cannot become Multi-AZ.

### Elastic IP

**A cluster with an attached Elastic IP cannot convert from single-AZ to Multi-AZ**, and an Elastic IP
cannot be attached to an existing Multi-AZ cluster.

Consequence: avoid Elastic IPs unless something genuinely requires a fixed address.

### Node count

**Multi-AZ requires two or more nodes per Availability Zone**, and single-node RG and RA3 clusters cannot
be Multi-AZ.

Consequence: a single-node cluster is a development shape, not a production one.

### EC2-VPC platform

**RG and RA3 node types require an EC2-VPC cluster**, and **elastic resize is available only on the
EC2-VPC platform.**

## Decision rules

### Availability posture

| Requirement | Choice |
|---|---|
| Automatic failover, minimal recovery time | **Multi-AZ** — and design the subnet group, encryption, port, and node count for it from day one |
| Tolerate a short recovery, no standby cost | Single-AZ with **Availability Zone relocation enabled** |
| Development or rebuildable | Single-AZ, relocation off |

Note the tradeoff before choosing Multi-AZ: **it cannot be paused or resumed**, which removes pause-based
cost control, and **it supports `SYS_*` monitoring views only** — `STL_`, `STV_`, `SVL_`, `SVCS_`, and
`SVV_` are all unavailable. That second point is easy to miss and it matters: **table design cannot be
inspected from system views on Multi-AZ**, because `SVV_TABLE_INFO` does not exist there.

If the warehouse's table design is still being tuned, that is a real cost of choosing Multi-AZ early.

### Backup

- **Set automated snapshot retention deliberately.** The default is short; `0` disables snapshots
  entirely. A retention of 1 day gives very little time to notice a problem and roll back.
- **Enable cross-Region snapshot copy** if a Region event is in scope. For an encrypted cluster this needs
  a **snapshot copy grant** in the destination Region — configured without one, the copy fails, and the
  customer believes they have a DR position they do not have.
- **Set a retention period on manual snapshots.** A manual snapshot with none **never expires** and
  **outlives the cluster**, billing indefinitely.

### Monitoring and audit logging

Both are cheap to enable at creation and produce **no retrospective data** when enabled later. That
asymmetry is the whole argument for doing it now.

- **Audit logging** to CloudWatch Logs is the portable choice — it is the **only** destination on
  serverless, while provisioned supports S3 or CloudWatch. Choosing CloudWatch from the start means a
  later move to serverless does not break the log pipeline.
- **Enable user-activity logging.** On provisioned it needs `enable_user_activity_logging` in the
  parameter group **in addition to** logging being enabled. Logging without it yields no query record —
  the most common false sense of coverage.
- **Set an explicit log retention** matching the evidence requirement. Serverless log groups default to
  Never Expire, which is unbounded growth; and **retention only covers time after it is set**, so
  shortening it later destroys past evidence while lengthening it creates none.
- **Alarms need actions.** An alarm with an empty action list is not monitoring.
- **A CloudTrail trail** covers control-plane changes, which Redshift audit logs do not.

### Monitoring queries: use `SYS_*` from the start

Write dashboards and jobs against **`SYS_*`**, not `STL_`, `STV_`, `SVL_`, or `SVCS_`.

Those legacy families exist **only on provisioned single-AZ**. A move to serverless or Multi-AZ breaks
every query built on them, silently, and `SVV_` breaks on Multi-AZ too. `SYS_*` works everywhere.

This is the cheapest decision in this file and the most commonly skipped, because the legacy views are
what older examples use.

### Infrastructure as code

Define the cluster, parameter group, subnet group, and IAM roles in code from the start.

The Redshift-specific reason, beyond general practice: **a resize changes the node type and node count out
of band.** After any resize or migration, a definition naming the old shape disagrees with reality and the
next apply may try to resize it back. Making IaC currency part of the migration plan is only possible if
the IaC exists.

## Tradeoffs

| Choice | What it buys | What it costs |
|---|---|---|
| Multi-AZ | Automatic failover | Higher cost; **no pause**; **`SYS_*` views only** |
| Availability Zone relocation | Cheap resilience | Recovery is not instant |
| Long snapshot retention | More rollback positions | Storage cost |
| Cross-Region copy | Region-event survival | Transfer plus destination storage; needs a copy grant when encrypted |
| Audit logging on | Investigable, evidenceable | Ingestion and storage cost |
| User-activity logging | A query record | Larger volume, and the log contains customer data |
| Encrypt with a customer-managed key | Control and auditability of the key | Key management |
| Three-AZ subnet group | Keeps Multi-AZ reachable | Nothing |
| `SYS_*`-only monitoring queries | Portable across all shapes | Slightly less detail than `SVL_` on single-AZ provisioned |

Two rows there cost **nothing** and are the highest-value items in this file: the three-AZ subnet group,
and writing monitoring against `SYS_*`.

## Common mistakes

**Creating unencrypted "for now".** Encryption is snapshot-and-restore to add. Multi-AZ becomes
unreachable until it is done.

**A two-AZ subnet group.** The most common Multi-AZ blocker.

**A non-standard port.** Blocks Multi-AZ silently.

**`AutomatedSnapshotRetentionPeriod: 0` on something that turned out to be production.** No recovery
position at all.

**Manual snapshots with no retention.** They never expire and outlive the cluster.

**Cross-Region copy on an encrypted cluster with no copy grant.** A DR position that does not exist.

**Audit logging enabled without `enable_user_activity_logging`.** Looks enabled; no query record.

**Dashboards built on `STL_` and `SVL_`.** They break on any shape change, silently.

**Alarms with no actions.** Monitoring theatre.

**No IaC, then a migration.** Nothing to update, and no way to rebuild.

## Verifying the choice

| What to check | Where |
|---|---|
| Whether the whole posture holds up | `redshift-operation-review` — all ten areas |
| Current facts without a verdict | `redshift-recon` |
| Whether a shape change is even reachable | `redshift-migration-check` — it checks these prerequisites explicitly |
| Security posture and compliance mapping | `redshift-security` |

## Serverless versus provisioned

Serverless removes several of these decisions and adds others.

**Removed:** node count, maintenance window, parameter group, WLM configuration, pause scheduling —
serverless does not bill idle compute, so there is nothing to schedule.

**Added or changed:**

- **Availability Zone requirement** — two subnets without Enhanced VPC Routing, three with it.
- **Online patching** — updates land within 14 days during an idle period, typically up to 15 minutes.
  **If no 15-minute idle window occurs within 14 days, the endpoint may become briefly unavailable.** For
  a genuinely 24x7 workload that is a real availability characteristic to design around.
- **Audit logging** — CloudWatch Logs only; no S3 destination.
- **`maxCapacity`** — unset means uncapped scaling, which is a cost exposure. Set it deliberately and
  accept that queries may queue above it.
- **Recovery points and snapshots are different things** — recovery points are automatic and
  short-window; snapshots are explicit and retained. A namespace with recovery points and no snapshots has
  short-term protection only.

## Reference links

- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — cannot be created unencrypted; two or more nodes per Availability Zone; subnet group needs three or more Availability Zones; no pause or resume; no manual relocation; ports 5431-5455 and 8191-8215; Elastic IP restrictions; Region availability; `STL`/`SVCS`/`SVL`/`SVV`/`STV` all unavailable
- [Considerations when using Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-usage-considerations.html) — Availability Zone requirements with and without Enhanced VPC Routing; online patching within 14 days during idle periods and the brief-unavailability case; track behaviour; cursor result set ceiling
- [Audit logging for Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-audit-logging.html) — CloudWatch Logs is the only serverless destination; log group created with Never Expire retention
- [Use CloudWatch as a destination for Amazon Redshift audit logs](https://aws.amazon.com/blogs/big-data/using-aws-cloudwatch-as-destination-for-amazon-redshift-audit-logs/) — provisioned supports S3 or CloudWatch; system tables retain two to five days; audit log files retained indefinitely by default
- [Amazon Redshift snapshots and backups](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-snapshots.html) — automated versus manual retention, cross-Region copy and snapshot copy grants
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — elastic resize requires the EC2-VPC platform; a resize changes node type and count out of band
- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) — RG and RA3 require an EC2-VPC cluster
- [System monitoring (provisioned only)](https://docs.aws.amazon.com/redshift/latest/dg/c_intro_system_views.html) — `STL`/`STV`/`SVCS`/`SVL` are provisioned-only, which is why monitoring should target `SYS_*`
