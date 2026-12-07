# Data loading

## The decision

**How data gets into Redshift, and at what granularity.** `COPY` versus `INSERT`, file layout, staging
strategy, upsert pattern, and streaming or zero-ETL alternatives.

This file is **advisory**. It answers design questions without reading a live environment. To assess an
existing pipeline's health, route to `redshift-recon` for load facts or `redshift-operation-review` for a
rating.

## Decision rules

### How to load

| Situation | Choice | Why |
|---|---|---|
| Bulk load from S3 | `COPY` | The only path that loads in parallel across slices |
| Continuous arrival in S3 | Auto-copy job | `COPY` semantics without an external scheduler |
| Streaming from Kinesis Data Streams or Amazon MSK | Streaming ingestion via an external schema | Avoids staging in S3 entirely |
| Replicating an operational database | Zero-ETL integration | No pipeline to maintain |
| Small reference data, occasional | `INSERT ... SELECT`, or a multi-row `INSERT` | Not worth a file round trip |
| Single-row `INSERT` at volume | **Do not** | Each statement is a full transaction against a columnar store |

**Row-by-row `INSERT` at volume is the mistake worth naming first.** Redshift is a columnar
analytical store; a per-row insert writes a block per column per statement. This is using Redshift as an
OLTP database, and no amount of table tuning fixes it. Batch into `COPY`, or put the OLTP workload in an
operational database and use zero-ETL.

### File layout for `COPY`

The parallelism rule: `COPY` distributes files across slices, so **one large file loads on one slice**
while the rest of the cluster waits.

| Property | Choice |
|---|---|
| File count | A multiple of the cluster's total slice count |
| File size | Roughly even. One large file and many small ones is the worst case |
| Format | Columnar (Parquet, ORC) where the source allows; otherwise delimited text |
| Compression | Compress the files. Fewer bytes to transfer |
| Manifest | Use one when the file set must be explicit and reproducible |

Slice counts follow the node type, and elastic resize can change slices per node while preserving the
cluster total. Design for "a multiple of the current slice count", not a hardcoded number.

### Staging and upsert

Redshift has no `UPSERT`. The pattern is:

1. `COPY` into a staging table with the same distribution and sort keys as the target.
2. `DELETE` from the target where keys match staging.
3. `INSERT` from staging into the target.
4. Wrap 2 and 3 in a single transaction.

`MERGE` is available and expresses this more directly. Prefer it where the version supports it.

Give the staging table the **same `DISTKEY` as the target** — otherwise the join in steps 2 and 3
redistributes the whole staging table.

### Error tolerance

`MAXERROR` lets a `COPY` tolerate a number of bad rows. It is a deliberate choice with a consequence: a
pipeline with `MAXERROR` set is **accepting silent data loss** at that rate. Set it deliberately, log
the rejections, and monitor the rate — do not set it to make a failing load pass.

## Tradeoffs

| Choice | What it buys | What it costs |
|---|---|---|
| `COPY` from many files | Full slice parallelism | Pipeline complexity to produce them |
| One large file | Simple pipeline | Loads on one slice; the cluster idles |
| Columnar source format | Less transferred and parsed | Upstream conversion step |
| `MAXERROR` | Loads complete despite bad rows | **Silent data loss** at the tolerated rate |
| Staging table pattern | Correct upsert semantics | Extra storage and a transaction holding locks |
| Streaming ingestion | Low latency, no S3 staging | Different failure modes; harder to replay |
| Zero-ETL | No pipeline to maintain | Less control over shape and timing |
| Frequent small loads | Fresher data | More unsorted regions, so more `VACUUM` |

That last row is the one most often missed. **Loading frequently costs sortedness**, because rows arrive
out of sort-key order. A pipeline loading every five minutes will need `VACUUM` far more than one loading
nightly.

## Common mistakes

**Single-row `INSERT` at volume.** Symptom: loads take hours, CPU is low, the table accumulates blocks
far beyond its row count.

**One large input file.** Symptom: `COPY` duration scales with file size and does not improve when nodes
are added.

**Staging table with a different `DISTKEY` from the target.** Symptom: the upsert's `DELETE` and `INSERT`
redistribute the entire staging table.

**`MAXERROR` set high to silence a failing load.** Symptom: loads succeed, row counts drift from the
source, and nobody notices for months.

**Expecting `COPY` to maintain sortedness.** It does not. Rows land where they land, and `VACUUM`
reorders them.

**Expecting a resize to clean up after loads.** **Elastic resize does not sort tables or reclaim disk
space.** It is not a substitute for `VACUUM`.

**Enhanced VPC Routing with no S3 route.** When Enhanced VPC Routing is enabled, `COPY` and `UNLOAD`
traffic is forced through the VPC, so S3 access needs a VPC endpoint, NAT, or internet gateway.
Symptom: **intermittent load failures** that look like a data problem rather than a network one. This is
the most commonly misdiagnosed loading failure.

**Loading with credentials instead of a role.** Use an IAM role attached to the cluster.
**Never embed access keys in a `COPY` statement** — the statement text is recorded in `SYS_QUERY_TEXT`
and in the user-activity log, so the credential is then in the query history and the audit logs.

## Verifying the choice

| What to check | Where |
|---|---|
| Load duration, file counts, failure rate | `SYS_LOAD_HISTORY`, `SYS_COPY_JOB_DETAIL` — via `redshift-recon`'s workload module |
| Which rows were rejected and why | `SYS_LOAD_ERROR_DETAIL` — **its output echoes fragments of rejected rows; treat it as customer data** |
| Whether loads left the table unsorted | `SVV_TABLE_INFO.unsorted` |
| Whether the pipeline is healthy overall | `redshift-operation-review`'s data integration area |

`SYS_LOAD_HISTORY` and `SYS_LOAD_ERROR_DETAIL` are `SYS_*` views and work on all three tiers, including
Multi-AZ. `SVV_TABLE_INFO` does not exist on Multi-AZ, so the sortedness consequence of a load pattern
cannot be verified there.

## Serverless versus provisioned

`COPY` semantics, file layout guidance, and the staging pattern are **identical on both**.

Differences worth knowing when designing:

- **Slice count.** Provisioned slices follow the node type, so the file-count target is computable.
  Serverless manages capacity, so "a multiple of the slice count" is less precise — aim for many evenly
  sized files rather than a specific count.
- **Scaling during a load.** Serverless scales on demand, so a large load may cost more RPU rather than
  taking longer. That is a cost consideration for `redshift-cost-intelligence`.
- **Auto-copy and streaming ingestion** work on both.

## Reference links

- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — elastic resize does not sort tables or reclaim disk space; slices per node can change on elastic resize while the cluster total is preserved; `BACKUP NO` relations are not retained through classic resize to non-RG/RA3 targets
- [Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-clusters.html) — default slices per node by node type, the basis for the file-count target
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_LOAD_HISTORY`, `SYS_LOAD_ERROR_DETAIL`, `SYS_COPY_JOB`, `SYS_COPY_JOB_DETAIL`, `SYS_STREAM_SCAN_STATES`, `SYS_INTEGRATION_ACTIVITY`; available on both shapes
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `SVV_` unavailable on Multi-AZ, so load-induced unsortedness cannot be verified from system views there
- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) — RG and RA3 require an EC2-VPC cluster, relevant to Enhanced VPC Routing and S3 reachability
