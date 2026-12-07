# Verified documentation URL map

**Canonical for every Redshift APEX skill.** Cite from this file.

## Why this file exists

Two reasons, and the second is the one that matters.

1. **Latency and cost.** Searching AWS documentation during report generation adds round trips
   and tokens to every run.
2. **Fabricated URLs.** An agent asked for "the AWS doc on X" will produce a plausible URL that
   404s. A broken link in a customer deliverable costs more credibility than a missing one.

**Do not perform documentation lookups while generating a report.** Cite from this map. If the
claim you need is not covered here, either drop the citation or add the URL to this file in a
separate change, having actually fetched it.

Every URL below was fetched and its content confirmed. The "Establishes" column states what the
page actually says, so you can tell whether it supports the claim you are making before you cite
it.

---

## Deployment shapes and system views

| URL | Establishes |
|---|---|
| [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) | **`STL`, `SVCS`, `SVL`, `SVV`, `STV` are ALL unusable on Multi-AZ** — `SYS_*` only. Cannot be created unencrypted. Two or more nodes per Availability Zone. Subnet group needs three or more Availability Zones. No pause or resume. No manual relocation. Ports 5431-5455 and 8191-8215. Elastic IP restrictions. Region availability list. |
| [Converting Single-AZ to Multi-AZ](https://docs.aws.amazon.com/redshift/latest/mgmt/convert-saz-to-maz.html) | The `modify-cluster --multi-az` path, and the same system-view consequence |
| [System monitoring (provisioned only)](https://docs.aws.amazon.com/redshift/latest/dg/c_intro_system_views.html) | `STL`, `STV`, `SVCS`, `SVL` are provisioned-only. `SVCS` covers main plus concurrency-scaling clusters; `SVL` covers the main cluster only, except `SVL_STATEMENTTEXT` |
| [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) | Full `SYS_*` view list. Available on clusters **and** serverless workgroups unless noted. `SYS_SERVERLESS_USAGE` is serverless-only |
| [System tables and views reference](https://docs.aws.amazon.com/redshift/latest/dg/cm_chap_system-tables.html) | The six view families and what each is. `SVV_` references transient `STV_` tables, which is why `SVV_` follows `STV_` availability. System views do not use the regular-table consistency model |
| [Unified SYS views](https://aws.amazon.com/blogs/big-data/simplify-amazon-redshift-monitoring-using-the-new-unified-sys-views/) | `planning_time`, `lock_wait_time`, `remote_read_io`, `local_read_io`. `SYS_*` logs the user-submitted query rather than the optimizer-rewritten one |
| [Query ID mismatch across system tables](https://repost.aws/knowledge-center/redshift-query-id-match-tables) | `query_id` in `SYS_*` versus `query` in `STL_`/`SVL_`, and the rewritten-child-query distinction |

## System view columns and visibility

Verified column lists. **Visibility is as load-bearing as the column names** — five of these return
zero rows rather than an error to an under-privileged identity, which is the single most common way
these skills produce a confident wrong answer.

| URL | Establishes |
|---|---|
| [SVV_USER_GRANTS](https://docs.aws.amazon.com/redshift/latest/dg/r_SVV_USER_GRANTS.html) | `user_id`, `user_name`, `role_id`, `role_name`, `admin_option`. **`SVV_`, so absent on `sys-strict`** — the `SYS:MONITOR` check is then *unverifiable*, a third state beyond held and absent |
| [SVV_DATASHARES](https://docs.aws.amazon.com/redshift/latest/dg/r_SVV_DATASHARES.html) | `share_name`, `share_id`, `share_owner` (integer), `source_database`, `consumer_database`, `share_type` (INBOUND/OUTBOUND), `createdate`, **`is_publicaccessible`**, `share_acl`, `producer_account`, `producer_namespace`, `managed_by`. **Visible only to superusers, datashare owners, and holders of ALTER or USAGE — others see no rows and no error** |
| [SVV_DATASHARE_OBJECTS](https://docs.aws.amazon.com/redshift/latest/dg/r_SVV_DATASHARE_OBJECTS.html) | `share_type`, `share_name`, `object_type`, `object_name`, `producer_account`, `producer_namespace`, **`include_new`** (future objects auto-added, OUTBOUND schema rows only). **Visible to all users**, regular users see only their own data — a *different* rule from the other two datashare views |
| [SVV_DATASHARE_CONSUMERS](https://docs.aws.amazon.com/redshift/latest/dg/r_SVV_DATASHARE_CONSUMERS.html) | `share_name`, `consumer_account`, `consumer_namespace`, `share_date`. Same restricted visibility as `SVV_DATASHARES` |
| [SYS_SERVERLESS_USAGE](https://docs.aws.amazon.com/redshift/latest/dg/SYS_SERVERLESS_USAGE.html) | `start_time`, `end_time`, `compute_seconds`, `compute_capacity`, `data_storage`, `cross_region_transferred_data`, **`charged_seconds`**, `charged_extra_compute_for_automatic_optimization_seconds`. 1-minute granularity, **7-day retention**, **superuser-only**. **Bill against `charged_seconds`**; either it or `compute_seconds` can be 0 while the other is not, and the reference says to aggregate |
| [SYS_EXTERNAL_QUERY_DETAIL](https://docs.aws.amazon.com/redshift/latest/dg/SYS_EXTERNAL_QUERY_DETAIL.html) | Segment-level rows. **`returned_bytes` is scanned bytes when `source_type = 'S3'` and returned bytes when `'PG'`** — same for `returned_rows`. `total_partitions`/`qualified_partitions` are the pruning evidence. `duration` microseconds, `s3list_time` milliseconds. Visible to all users; regular users see only their own rows |
| [PG_TABLE_DEF](https://docs.aws.amazon.com/redshift/latest/dg/r_PG_TABLE_DEF.html) | **A negative `sortkey` means INTERLEAVED; positive means COMPOUND.** `SVV_TABLE_INFO` does not distinguish them. **Only returns tables in schemas on the current `search_path`** — a zero-row result is not evidence of absence |
| [SVV_INTERLEAVED_COLUMNS](https://docs.aws.amazon.com/redshift/latest/dg/r_SVV_INTERLEAVED_COLUMNS.html) | Interleaved-table identification and VACUUM REINDEX need. **Superuser-only**, and `SVV_`, so absent on `sys-strict` |
| [CREATE FUNCTION](https://docs.aws.amazon.com/redshift/latest/dg/r_CREATE_FUNCTION.html) | The `LANGUAGE` clause accepts **`plpythonu` or `sql`** and nothing else — those are the only two UDF language values. **`plpgsql` is stored procedures and is NOT affected by the Python UDF deadline.** Match `plpythonu` exactly, never a `%pl%` pattern |
| [DECLARE — Cursor constraints](https://docs.aws.amazon.com/redshift/latest/dg/declare.html) | Max total cursor result set per cluster, in MB: `rg.12xlarge` 7,200,000; `rg.4xlarge` 1,600,000; `rg.xlarge` 240,000; `rg.large` 100,000; `ra3.16xlarge` 14,400,000; `ra3.4xlarge` 3,200,000; `ra3.xlplus` 1,000,000 multi / 64,000 single; `ra3.large` 240,000 multi / 8,000 single; **Serverless 150,000**; `dc2.8xlarge` 3,200,000; `dc2.large` 192,000 multi / 8,000 single. **Provisioned-to-serverless usually reduces the ceiling.** `STV_CURSOR_CONFIGURATION` and `STV_ACTIVE_CURSORS` are `STV_`, so provisioned single-AZ only |
| [max_cursor_result_set_size](https://docs.aws.amazon.com/redshift/latest/dg/max_cursor_result_set_size.html) | **This parameter is no longer used.** It still appears in a parameter-group dump; do not report its value as the effective limit |
| [RecoveryPoint API](https://docs.aws.amazon.com/redshift-serverless/latest/APIReference/API_RecoveryPoint.html) | Serverless recovery points are created **every 30 minutes and kept for 24 hours**. Convert to a snapshot to retain longer. Restoring replaces all of the namespace's databases. Corroborated by the [CloudFormation reference](https://docs.aws.amazon.com/AWSCloudFormation/latest/TemplateReference/aws-resource-redshiftserverless-recoverypoint.html) |

## Node types, sizing, quotas

| URL | Establishes |
|---|---|
| [Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-clusters.html) | Node type details: vCPU, RAM, default slices per node, **managed storage limit per node**, node range, total managed storage capacity. RG: `rg.large` 2/16/2/8 TB/2-16/128 TB; `rg.xlarge` 4/32/2/32 TB/2-16 create, **elastic to 32**/1024 TB; `rg.4xlarge` 16/128/8/128 TB/2-32 create, **elastic to 64**/8192 TB; `rg.12xlarge` 48/384/16/128 TB/2-128/**16,384 TB**. RA3: `ra3.large` single 1 node 1 TB, multi 2-16/128 TB; `ra3.xlplus` single 1 node 4 TB, multi 2-16 create elastic to 32/1024 TB; `ra3.4xlarge` **12 vCPU / 96 GiB** /4/2-32 create elastic to 64/8192 TB; `ra3.16xlarge` 48/384/16/2-128/16,384 TB. DC2: `dc2.large` 2/15/2/160 GB NVMe/1-32/5.12 TB; `dc2.8xlarge` 32/244/16/2.56 TB/2-128/326 TB. **"Node range with create cluster" and the elastic-resize maximum are different numbers.** Managed storage limits are **hard** limits. `ra3.large`/`ra3.xlplus` single-to-multi node requires **classic resize only**. **Dense storage (DS2) node types are no longer available** — no DS2 specification row exists. `rg.12xlarge` and `ra3.16xlarge` have identical headline specs. Slices per node can change on elastic resize while the cluster total is preserved |
| [STV_NODE_STORAGE_CAPACITY](https://docs.aws.amazon.com/redshift/latest/dg/r_STV_NODE_STORAGE_CAPACITY.html) | For RG and RA3, reported capacity equals the total managed storage quota for the cluster. `STV_` is provisioned single-AZ only |
| [Quotas and limits](https://docs.aws.amazon.com/redshift/latest/mgmt/amazon-redshift-limits.html) | Account and Region quotas, which can restrict node count below the documented node range |

## Resize and migration

| URL | Establishes |
|---|---|
| [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) | Elastic **growth and reduction limit table** per node type (2x or 4x; to one half or one quarter). Elastic resize is EC2-VPC only. `describe-node-configuration-options --action-type resize-cluster` returns disk utilization per option. **Resize to legacy node types is not supported**, for both elastic and classic. Classic-resize-to-RG/RA3 checklist: **data below 2 PB**, **manual snapshot under 10 hours old**, that snapshot not reusable, cluster in a VPC. Classic resize **does not retain system tables**. **Used storage can increase after classic resize** due to added slices. `BACKUP NO` relations not retained through classic resize to non-RG/RA3 targets. **Interleaved sort keys convert to compound on DC2.large to RA3.large**, enabling Concurrency Scaling, which does not support interleaved-sorted tables. Elastic resize does not sort or reclaim space. Cancellation semantics per path. Snapshot-restore-and-resize procedure with manual post-snapshot delta. Reserved nodes can be upgraded to RG or RA3 on restore or elastic resize. Carries the **Python UDF end-of-support banner: June 30, 2026, enforced in phases** |
| [ResizeCluster API](https://docs.aws.amazon.com/redshift/latest/APIReference/API_ResizeCluster.html) | The authoritative elastic-resize-eligible node type list. **`ds2.*` is absent** |
| [Considerations for provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) | **RA3 to RG minimum patch: P201 for `rg.xlarge`/`rg.4xlarge`, P202 for `rg.large`/`rg.12xlarge`. DC2 migrates regardless of patch version.** RG runs the integrated data lake engine on compute nodes, so Spectrum-heavy workloads may slow. RG supports cross-Region S3 queries; RA3 and DC2 do not. RG cursor sizes differ. **Above 32 nodes, classic resize to `rg.12xlarge` loses Concurrency Scaling**; elastic or snapshot-restore retains it. RG and RA3 require an EC2-VPC cluster |
| [Cluster size and scaling strategy](https://repost.aws/knowledge-center/redshift-choose-cluster-size) | Resize method selection. **Classic resize handles switching to or from a single-node cluster** |
| [Meet Amazon Redshift RG](https://aws.amazon.com/blogs/big-data/meet-amazon-redshift-rg-aws-graviton-based-instances-with-an-integrated-data-lake-query-engine-delivering-up-to-2-4x-better-performance-at-30-lower-price-than-ra3/) | Available RG sizes and the integrated data lake engine. **Any performance multiplier must be quoted from here with this URL, never asserted** |
| [DC2 to RG upgrade guide](https://aws.amazon.com/blogs/big-data/upgrade-amazon-redshift-dc2-clusters-to-the-new-amazon-redshift-rg/) | RG instance specs table and DC2-to-RG node mapping ratios |
| [RA3 to RG best practices](https://aws.amazon.com/blogs/big-data/modernize-amazon-redshift-ra3-to-rg-migration-best-practices/) | RA3-to-RG node mapping, within-family ratios, elastic-vs-classic behaviour comparison |
| [DC2 migration case study](https://aws.amazon.com/blogs/big-data/amazon-redshift-dc2-migration-approach-with-a-customer-case-study/) | Provisioned suits predictable workloads; serverless suits variable. Both support the same feature set including zero-ETL and Federated Query |
| [Redshift Test Drive](https://aws.amazon.com/blogs/big-data/find-the-best-amazon-redshift-configuration-for-your-workload-using-redshift-test-drive/) | Workload extraction and replay against candidate configurations. **The only supported way to compare shapes with measurement** |
| [Proof of concept playbook](https://docs.aws.amazon.com/redshift/latest/dg/proof-of-concept-playbook.html) | Test Drive's place in a POC |

## Serverless

| URL | Establishes |
|---|---|
| [Considerations when using Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-usage-considerations.html) | **Two Availability Zones without Enhanced VPC Routing, three with it.** **Online patching within 14 days during an idle period, typically up to 15 minutes; if no 15-minute idle window occurs in 14 days the endpoint may become briefly unavailable.** Cursor maximum total result set size **150,000 MB**. Track behaviour |
| [Setting query queues (serverless)](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-workgroup-query-queues.html) | The **ten unsupported WLM keys**: `max_execution_time`, `short_query_queue`, `auto_wlm`, `concurrency_scaling`, `priority`, `queue_type`, `query_concurrency`, `memory_percent_to_use`, `user_group`, `user_group_wild_card`. `hop` and `change_query_priority` actions unsupported. Queue priorities are provisioned-only |
| [Serverless GA announcement](https://aws.amazon.com/blogs/aws/amazon-redshift-serverless-now-generally-available-with-new-capabilities/) | Namespace holds data, workgroup holds compute. **Each namespace has at most one workgroup. A namespace can exist with no workgroup**, for data sharing |

## Security, logging, backup

| URL | Establishes |
|---|---|
| [Serverless audit logging](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-audit-logging.html) | **CloudWatch Logs is the only serverless destination.** `userlog`, `connectionlog`, `useractivitylog`. Log group created with **Never Expire** retention |
| [CloudWatch as an audit log destination](https://aws.amazon.com/blogs/big-data/using-aws-cloudwatch-as-destination-for-amazon-redshift-audit-logs/) | Provisioned supports **S3 or CloudWatch**. **System tables retain two to five days.** Audit log files retained indefinitely by default. The three log types |
| [Turning on audit logging](https://repost.aws/knowledge-center/redshift-audit-logging) | `enable-logging` and `update-namespace --log-exports` paths |
| [Snapshots and backups](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-snapshots.html) | Automated versus manual behaviour, retention, schedules, **cross-Region copy requires a snapshot copy grant when encrypted** |
| [Config rule: serverless logs to CloudWatch](https://docs.aws.amazon.com/config/latest/developerguide/redshift-serverless-publish-logs-to-cloudwatch.html) | Publishing is an expected control; usable as continuous-monitoring evidence |

## Monitoring and cost

| URL | Establishes |
|---|---|
| [CloudWatch metrics for Redshift](https://docs.aws.amazon.com/redshift/latest/mgmt/metrics-listing.html) | Published metric names and dimensions per shape. **Confirm against `list-metrics` on the target before reporting a metric as absent** |
| [Serverless audit logging — CloudWatch metrics section](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-audit-logging.html) | The **`AWS/Redshift-Serverless` metric table**. Compute metrics carry **`Workgroup`**: `ComputeCapacity` (RPU), `ComputeSeconds`, `ExtraComputeForAutomaticOptimizationChargedSeconds`, `QueriesCompletedPerSecond`, `QueryDuration` (**microseconds**), `QueriesRunning`, `QueriesQueued`, `QueriesSucceeded`, `QueriesFailed`, `DatabaseConnections`, `QueryRuntimeBreakdown` (**milliseconds**), `UsageLimitAvailable`, `UsageLimitConsumed`. Data and storage metrics carry **`Namespace`**: `TotalTableCount`, `DataStorage` (MB). `ServerlessUniqueSnapshotStorage` is dimension-less. **`ComputeCapacity`/`ComputeSeconds` are 30-minute aggregates; `QueriesSucceeded`/`QueriesFailed` are 5-minute** |
| [Tagging Redshift resources](https://docs.aws.amazon.com/redshift/latest/mgmt/amazon-redshift-tagging.html) | Tag reads for clusters and serverless resources |
| [Cost model](https://docs.aws.amazon.com/whitepapers/latest/data-warehousing-on-aws/cost-model.html) | **Backup storage is free up to 100% of provisioned storage**; beyond that, and after cluster termination, standard S3 rates. No data transfer charge between S3 and Redshift. **Concurrency Scaling accrues one free hour per 24 hours the main cluster runs.** Spectrum bills on bytes scanned |

## API references

| URL | Establishes |
|---|---|
| [DescribeClusters](https://docs.aws.amazon.com/redshift/latest/APIReference/API_DescribeClusters.html) | Field list: `Encrypted`, `KmsKeyId`, `IamRoles` with `ApplyStatus`, `MasterPasswordSecretArn`, `MultiAZ`, `AvailabilityZoneRelocationStatus`, `ElasticIpStatus`, `PendingModifiedValues` |
| [DescribeClusterParameters](https://docs.aws.amazon.com/redshift/latest/APIReference/API_DescribeClusterParameters.html) | The **`Source` field distinguishing `user` from `engine-default`** |
| [DescribeClusterSnapshots](https://docs.aws.amazon.com/redshift/latest/APIReference/API_DescribeClusterSnapshots.html) | Snapshot field list including `TotalBackupSizeInMegaBytes` |
| [RestoreFromClusterSnapshot](https://docs.aws.amazon.com/sdk-for-ruby/v3/api/Aws/Redshift/Types/RestoreFromClusterSnapshotMessage.html) | `encrypted`, `kms_key_id`, `manage_master_password`. **A DC instance type must restore into the same instance type** |
| [DescribeStackResources](https://docs.aws.amazon.com/AWSCloudFormation/latest/APIReference/API_DescribeStackResources.html) | Resolving a physical resource ID to its stack |
| [DetectStackDrift](https://docs.aws.amazon.com/AWSCloudFormation/latest/APIReference/API_DetectStackDrift.html) | **Asynchronous** detection; results read separately |
| [CDK Redshift construct](https://docs.aws.amazon.com/cdk/api/v2/docs/aws-redshift-alpha-readme.html) | CDK resize guidance, and Multi-AZ requirements (RA3 node type, `MULTI_NODE`, 2+ nodes, VPC with 3 AZs). **Note: its elastic-resize node list includes `ds2.*`, contradicting the ResizeCluster API reference.** Since DS2 is no longer available, the CDK alpha list likely predates the withdrawal — but that is an inference. Treat DS2 elastic eligibility as UNKNOWN and settle it with `describe-node-configuration-options` |

---

## Rules for using this map

1. **No documentation search during report generation.** Cite from here.
2. **Cite only what the page establishes.** The Establishes column is the check. If it does not
   cover your claim, the citation does not support it.
3. **Adding a URL requires fetching it.** In a separate change, with the Establishes column
   filled from the actual content.
4. **The CDK row is a known contradiction**, recorded deliberately so nobody resolves it by
   picking the convenient side.
5. **Reference links sections list only URLs from this map**, or URLs verified in that session
   and then added here.
