# Data lake integration

## The decision

**What lives in Redshift managed storage and what stays in S3.** Spectrum and external tables, external
schema and catalogue choice, file layout for external data, and zero-ETL as an alternative to a pipeline.

This file is **advisory**. To assess an existing integration, route to `redshift-recon` for the facts,
`redshift-operation-review` for reliability, `redshift-cost-intelligence` for scan cost, or
`redshift-security` for the boundary.

## Decision rules

### Load it or query it in place

| Situation | Choice | Why |
|---|---|---|
| Queried often, joined to core tables, latency matters | **Load** into Redshift | Managed storage with distribution and sort keys |
| Large, queried rarely, historical or archival | **Leave in S3**, query with Spectrum | No storage cost in Redshift, no pipeline |
| Very large and only a small slice is ever needed | Leave in S3, **partitioned** | Partition pruning means only the slice is scanned |
| Landing zone for a load | S3, then `COPY` | Standard ingest path |
| Replicating an operational database | **Zero-ETL integration** | No pipeline to build or maintain |
| Shared with non-Redshift consumers too | Leave in S3 | One copy serves Athena, EMR, and Redshift |

The economics differ in kind, not degree: **managed storage bills for bytes stored, Spectrum bills for
bytes scanned.** A table stored once and scanned a thousand times is cheap to store and expensive to
scan. Route on read frequency.

### File layout for external data

This is where Spectrum cost is decided, and it is decided upstream rather than in Redshift.

| Property | Choice | Effect |
|---|---|---|
| Format | **Parquet or ORC** | Only referenced columns are scanned |
| Partitioning | By the columns queries filter on, usually date | Only matching partitions are scanned |
| File size | Moderate and even | Very small files add overhead; one huge file limits parallelism |
| Compression | Compressed | Fewer bytes scanned |

**An unpartitioned CSV external table means every query scans everything, all columns, uncompressed.**
That is the worst case and it is common, because it is what a raw landing zone looks like.

Partitions must be **registered** with the catalogue, not merely present as S3 prefixes. A partitioned
layout with unregistered partitions prunes nothing.

### Catalogue choice

| Catalogue | When |
|---|---|
| **AWS Glue Data Catalog** | Default. Shared with Athena and EMR, so one definition serves all |
| Hive metastore | An existing EMR-centric estate |
| Redshift external schema over a federated database | Querying live operational data without copying |
| **Lake Formation-managed Glue catalogue** | Central permission management across engines |

Lake Formation is worth calling out because it changes the security model, not just the plumbing:
**permissions are enforced outside Redshift's grants entirely.** Redshift's `SVV_` grant views will not
show them. That is the point of Lake Formation, and it means a Redshift-only permission review is
incomplete — say so rather than reporting local grants as the whole picture.

### Zero-ETL versus a pipeline

Zero-ETL removes the pipeline for replicating an operational database. The tradeoff is control: you get
the source's shape and timing rather than choosing them. When the target needs a different model — a
star schema rather than the operational tables — a transformation step is still needed, and zero-ETL
becomes the ingest half rather than the whole answer.

## Tradeoffs

| Choice | What it buys | What it costs |
|---|---|---|
| Load into Redshift | Fast repeated reads, distribution and sort keys | Managed storage cost, a pipeline, staleness |
| Query in place with Spectrum | No storage cost, no pipeline, always current | Scan charges per query; no distribution or sort keys |
| Partitioned Parquet | Far less scanned | Upstream conversion and partition registration |
| Glue Data Catalog | One definition across engines | A shared dependency across teams |
| Lake Formation | Central permissions | Permissions invisible from Redshift |
| Zero-ETL | No pipeline | Source shape and timing, not yours |
| Materialized view over an external table | Fast reads of external data | Refresh cost; staleness |

That last row is a useful pattern worth knowing: a materialized view over a Spectrum table converts a
repeated scan charge into a storage cost plus a refresh charge. When the same external aggregate is
queried many times a day, it usually wins.

## Common mistakes

**Unpartitioned CSV external tables.** Symptom: Spectrum spend unrelated to result sizes. Every query
scans everything.

**Partitions present in S3 but not registered.** Symptom: partitioned layout, no pruning.

**Filtering after the scan.** Spectrum bills on bytes scanned, so a predicate applied late still pays for
the whole scan. Push it down.

**`SELECT *` on an external table.** Discards the columnar advantage entirely.

**Expecting external tables to appear in `SVV_TABLE_INFO`.** They do not. A table-design review will not
see them, which is expected rather than a gap.

**An over-broad IAM role on the external schema.** A role with `s3:GetObject` on `*` means **anyone who
can create an external table can read any bucket the role reaches.** Scope it to the buckets and prefixes
actually used. This is a security finding as much as a design one — see `redshift-security`.

**Assuming Redshift grants describe Lake Formation access.** They do not.

**Ignoring the RG Spectrum difference.** See the fork below.

## Verifying the choice

| What to check | Where |
|---|---|
| External schemas, catalogue type, table locations and formats | `SVV_EXTERNAL_SCHEMAS`, `SVV_EXTERNAL_TABLES` — via `redshift-recon`'s integration module |
| External query volume and behaviour | `SYS_EXTERNAL_QUERY_DETAIL`, `SYS_EXTERNAL_QUERY_ERROR` |
| Spectrum spend | Cost Explorer at **daily** granularity — `redshift-cost-intelligence` |
| Whether a format change helped | Measure scanned bytes before and after; do not predict a percentage |
| Whether the IAM role is appropriately scoped | `redshift-security`'s data sharing layer |

The `SVV_` catalogue views do **not** exist on **provisioned Multi-AZ**, which supports `SYS_*` only. The
`SYS_EXTERNAL_*` views work on all three tiers, so usage is visible on Multi-AZ but definitions are not.

## Serverless versus provisioned

External schemas, Spectrum, and zero-ETL work on **both**. The important difference is not
serverless-versus-provisioned but **RG-versus-everything-else**:

- **RG runs the integrated data lake query engine on the cluster's compute nodes**, rather than on a
  separate Spectrum fleet. Spectrum-heavy workloads may run **slower** after moving to RG, and the
  documented remedy is more nodes or a larger RG node type. That makes data-lake-heavy design a **sizing
  input** on RG in a way it is not on RA3 or DC2.
- **RG can query S3 buckets in a different Region**, removing the same-Region limitation that applies to
  RA3 and DC2. Cross-Region queries incur data transfer charges.

So for a warehouse whose primary pattern is querying a data lake in place, RG's node sizing and its
cross-Region capability both belong in the design conversation.

## Reference links

- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) — RG runs the integrated data lake query engine directly on compute nodes rather than a separate Spectrum fleet, so Spectrum-heavy workloads may be slower, with more nodes or a larger node type as the remedy; RG supports querying S3 in a different Region, which RA3 and DC2 do not, with data transfer charges
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_EXTERNAL_QUERY_DETAIL`, `SYS_EXTERNAL_QUERY_ERROR`, `SYS_INTEGRATION_ACTIVITY`, `SYS_INTEGRATION_TABLE_ACTIVITY`; available on both shapes
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `SVV_` unavailable on Multi-AZ, which removes the external schema and table definition views
- [Amazon Redshift DC2 migration approach with a customer case study](https://aws.amazon.com/blogs/big-data/amazon-redshift-dc2-migration-approach-with-a-customer-case-study/) — both provisioned and serverless support the same feature set including zero-ETL and Federated Query
- [Meet Amazon Redshift RG](https://aws.amazon.com/blogs/big-data/meet-amazon-redshift-rg-aws-graviton-based-instances-with-an-integrated-data-lake-query-engine-delivering-up-to-2-4x-better-performance-at-30-lower-price-than-ra3/) — the integrated data lake query engine and available RG instance sizes
