# Dimension: Data access and elasticity

## What this dimension measures

**What the cluster pays to reach data and to burst.** Spectrum and data-lake scan charges, Concurrency
Scaling charges, cross-Region transfer, and serverless RPU scaling behaviour.

The dimension with the most **variable** spend, which makes it the one most likely to produce a
surprise invoice. Unlike compute, these charges scale with what queries do rather than with what is
provisioned.

## Data collection

### Step 1 — measured spend, split by usage type

```
CLI:
  aws ce get-cost-and-usage --time-period Start=<YYYY-MM-DD>,End=<YYYY-MM-DD> \
    --granularity DAILY --metrics UnblendedCost \
    --filter '{"Dimensions":{"Key":"SERVICE","Values":["Amazon Redshift"]}}' \
    --group-by Type=DIMENSION,Key=USAGE_TYPE \
    --profile <p> --region us-east-1
```

Cost Explorer is a **global** endpoint — use `us-east-1`. **`DAILY` granularity here, not `MONTHLY`**:
these charges are spiky, and a monthly total hides the single bad day that caused most of it.

Enumerate the usage types that actually appear rather than filtering on a guessed name. Spectrum,
Concurrency Scaling, and data transfer each surface as their own usage type.

**AWS does not publish the set of Redshift usage-type strings, and they are Region-prefixed.** The
`--group-by USAGE_TYPE` call above is therefore mandatory, not a convenience — there is no correct
literal to hardcode. Read the values from its output, then filter.

**A filter that matches nothing returns success with a zero total**, which is indistinguishable from
"this customer does not use Spectrum". Distinguish the two explicitly:

| Situation | Report |
|---|---|
| Enumeration found a Spectrum or Concurrency Scaling usage type | The figure, `confidence: high` |
| Enumeration ran and found neither | Genuinely unused. Say the enumeration was the basis, and skip the sub-finding rather than reporting $0 waste |
| Enumeration could not run | **UNKNOWN.** Do not guess a filter, and do not infer spend from query counts |

**Concurrency Scaling accrues one free hour of credit for every 24 hours the main cluster is in use**
— see the
[cost model](https://docs.aws.amazon.com/whitepapers/latest/data-warehousing-on-aws/cost-model.html).
Usage within accrued credit is billed at zero, so it appears in the usage-type breakdown with little
or no cost attached. **Compare usage against accrued credit before calling any of it waste**, and
never derive a Concurrency Scaling finding from usage seconds alone.

### Step 2 — Spectrum and data-lake scan volume

Spectrum bills on **bytes scanned**, so the cost is a query-design outcome rather than a configuration
one.

```sql
SELECT date_trunc('day', start_time)                    AS day,
       count(DISTINCT query_id)                         AS external_queries,
       sum(returned_bytes)                              AS scanned_bytes,
       sum(returned_bytes) / 1024.0 / 1024 / 1024 / 1024 AS scanned_tb,
       sum(scanned_files)                               AS scanned_files,
       sum(total_partitions)                            AS total_partitions,
       sum(qualified_partitions)                        AS qualified_partitions
FROM sys_external_query_detail
WHERE start_time > dateadd(day, -30, getdate())
  AND source_type = 'S3'
GROUP BY 1 ORDER BY 1;
```

**The scanned-bytes column is `returned_bytes`, and the name is misleading.** Per
[the reference](https://docs.aws.amazon.com/redshift/latest/dg/SYS_EXTERNAL_QUERY_DETAIL.html), it is
"the number of **scanned** bytes for an Amazon S3 query, or the number of **returned** bytes for a
federated query". One column, two meanings, selected by `source_type`:

| `source_type` | What `returned_bytes` means | Billable as Spectrum scan |
|---|---|---|
| `S3` | Bytes **scanned** | Yes |
| `PG` | Bytes **returned** by a federated query | No |

**`WHERE source_type = 'S3'` is therefore mandatory, not a refinement.** Summing without it mixes
federated result sizes into a Spectrum scan-cost figure. `returned_rows` carries the same overload.

**Rows are segment-level.** Each row is one segment of one WLM query, so `count(*)` counts segments,
not queries — use `count(DISTINCT query_id)`. Summing `returned_bytes` across segments is correct for
scan volume.

**Visibility: all users, but a regular user sees only their own rows** — superusers see all. A low
scan total from a non-superuser is a privilege artifact. Establish the privilege level or report
`confidence: low`.

`total_partitions` against `qualified_partitions` is the partition-pruning evidence: equal values mean
no pruning happened, which is the single largest lever on this bill.

`SYS_EXTERNAL_QUERY_DETAIL` is a `SYS_*` view and works on all three tiers. Note the unit mismatch
inside it: `duration` is microseconds while `s3list_time` is milliseconds.

What drives the bill down, in order of effect:

- **Partition pruning.** An unpartitioned external table means every query scans everything.
- **Columnar format.** Parquet or ORC scans only the columns referenced; CSV and JSON scan whole rows.
- **Compression.** Fewer bytes scanned.
- **Predicate pushdown.** A query that filters after scanning still pays for the scan.

Read external table locations and formats from `redshift-recon`'s `integration` module rather than
re-querying.

### Step 3 — Concurrency Scaling usage against its credits

```
CLI:
  aws redshift describe-usage-limits --cluster-identifier <id> \
    --profile <p> --region <r> \
    --query 'UsageLimits[].{Feature:FeatureType,Type:LimitType,
             Amount:Amount,Period:Period,Action:BreachAction}'
```

Concurrency Scaling accrues free credits and bills beyond them. Two failure modes, in opposite
directions:

- **No usage limit** — spend is unbounded. A concurrency spike bills without a ceiling.
- **A usage limit with `breach-action: disable`** — the burst capacity **silently disappears** mid-period.
  That is a performance incident dressed as a cost control, and it is the more damaging of the two.
  Report the action, not just the amount.

### Step 4 — cross-Region transfer

Two sources:

- **RG clusters can query S3 in a different Region**, which RA3 and DC2 cannot. Cross-Region queries
  incur data transfer charges, so an RG cluster is capable of a cost RA3 could not incur.
- **Cross-Region datashare usage** appears in `SYS_DATASHARE_CROSS_REGION_USAGE`.

Read the bucket Regions from the `integration` module and compare against the cluster's Region.

### Step 5 — serverless scaling behaviour

```sql
SELECT date_trunc('hour', start_time) AS hour,
       sum(charged_seconds)           AS charged_seconds
FROM sys_serverless_usage
WHERE start_time > dateadd(day, -30, getdate())
GROUP BY 1 ORDER BY charged_seconds DESC LIMIT 25;
```

Confirmed columns:
[SYS_SERVERLESS_USAGE](https://docs.aws.amazon.com/redshift/latest/dg/SYS_SERVERLESS_USAGE.html)
carries `start_time`, `end_time`, `compute_seconds`, `compute_capacity`, `data_storage`,
`cross_region_transferred_data`, `charged_seconds`, and
`charged_extra_compute_for_automatic_optimization_seconds`.

**Use `charged_seconds` for cost**, not `compute_seconds` — it is computed after transactions end
and includes minimum charges. `cross_region_transferred_data` is the serverless counterpart to the
cross-Region transfer this dimension tracks. Retention is **7 days**, and the view is **superuser-only**.

For serverless, an unset `maxCapacity` means scaling is uncapped. That is the cost exposure this
dimension owns for serverless — one runaway query pattern can scale RPU without a ceiling.

## Waste calculation

```
Spectrum:  measured $412 /month (Cost Explorer, usage type <as read>, 30 days to 2026-08-19)
           Daily split shows $180 on a single day, 2026-08-04.

External tables: 3 of 7 are CSV, unpartitioned, on the largest prefix.
Effect:    every query against them scans the full prefix and all columns.

Cannot quantify the saving without scanned-bytes per query.
Report qualitatively: converting to partitioned Parquet typically reduces scanned bytes,
and the reduction is proportional to the fraction of columns and partitions actually needed.
Measure after the change rather than predicting a percentage.
```

That is the honest shape of a finding here. **A specific percentage saving from a format conversion is
not derivable** from configuration alone, so it must not be asserted. Name the mechanism and what to
re-measure.

Concurrency Scaling, by contrast, is directly quantifiable from the measured usage type — report the
measured figure.

## Scoring

**Counting unit: each distinct cost driver.** "3 unpartitioned CSV external tables" is **one** finding.

**Scoring home:** this dimension owns **variable charges from reaching data and bursting**. It does not
own:

- **stored bytes** — [`storage-costs.md`](storage-costs.md)
- **provisioned compute shape** — [`compute-rightsizing.md`](compute-rightsizing.md)
- **the query performance defect** behind a scan — `redshift-operation-review` or
  `redshift-query-tuning`, cited for cost here

Deduction cap: **15**.

| Condition | Deduction |
|---|---|
| Unpartitioned or row-format external tables with material Spectrum spend | 6 |
| Concurrency Scaling with no usage limit and material spend | 4 |
| Usage limit with `breach-action: disable` on Concurrency Scaling | 3 |
| Cross-Region data access not explained by a requirement | 4 |
| Serverless `maxCapacity` unset | 3 |
| Spend unmeasurable (Cost Explorer denied) | 3, and mark UNKNOWN |
| Spectrum spend present but scanned bytes unmeasurable | 2, and mark the quantification UNKNOWN |

## Remediation

All customer-run.

**Partition and convert external tables** to Parquet or ORC. This is data-pipeline work outside
Redshift, not a cluster change — say so, because the effort lands on a different team.

**Set a Concurrency Scaling usage limit with `breach-action: log`**, not `disable`. `log` bounds
surprise without removing capacity.

```bash
aws redshift create-usage-limit --cluster-identifier <id> \
  --feature-type concurrency-scaling --limit-type time \
  --amount <minutes> --period monthly --breach-action log \
  --profile <p> --region <r>
```

**Set `maxCapacity`** on a serverless workgroup. Queries may queue above the cap — state the tradeoff
rather than presenting it as free.

```bash
aws redshift-serverless update-workgroup --workgroup-name <name> \
  --max-capacity <rpu> --profile <p> --region <r>
```

**Co-locate data and cluster** where cross-Region access is not a requirement. Moving data has its own
transfer cost — the payback needs the volume, so do not present it as an immediate win.

**Address the underlying query** where a scan is large because a query is badly shaped. Route to
`redshift-query-tuning`; do not re-diagnose it here.

## Edge cases

- **Spectrum cost is a query-design outcome**, so it changes when queries change. A snapshot figure is
  not a forecast.
- **Daily granularity matters.** A single bad day can dominate the month, and a monthly total hides it.
- **`breach-action: disable` is a performance risk**, not a cost win.
- **RG can query S3 cross-Region; RA3 and DC2 cannot.** An RG migration enables a cost that was
  previously impossible. Worth noting when a migration is planned.
- **Concurrency Scaling free credits** accrue, so a low bill does not mean low usage. Read the usage
  type, not just the cost.
- **Concurrency Scaling does not support queries on interleaved-sorted tables**, so a cluster paying for
  it may not be getting it where it matters. Cross-reference `redshift-operation-review`.
- **A cluster above 32 nodes classic-resizing to `rg.12xlarge` loses Concurrency Scaling entirely.** The
  charge disappears along with the capability.
- **Cost Explorer needs `us-east-1`.** Wrong Region reads as zero spend.

## Reference links

- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) — RG runs the integrated data lake query engine on compute nodes and supports cross-Region S3 queries with data transfer charges; RA3 and DC2 are same-Region only; Concurrency Scaling eligibility above 32 nodes on `rg.12xlarge`
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_EXTERNAL_QUERY_DETAIL`, `SYS_DATASHARE_CROSS_REGION_USAGE`, `SYS_SERVERLESS_USAGE`; available on both shapes unless noted
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — Concurrency Scaling does not support queries on interleaved-sorted tables, and interleaved keys convert to compound on a DC2.large to RA3.large move
- [Setting query queues (serverless)](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-workgroup-query-queues.html) — `concurrency_scaling` is not a configurable key on serverless; scaling is automatic
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `SYS_*` views only, which is why this dimension relies on them
