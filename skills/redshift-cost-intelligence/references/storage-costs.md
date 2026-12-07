# Dimension: Storage costs

## What this dimension measures

**What is being stored, and whether it needs to be.** Managed storage consumption, snapshot
accumulation, cross-Region copy volume, and reclaimable space.

Usually a smaller line than compute, and it has one property that makes it worth attention:
**storage bills while a cluster is paused.** For a customer who has already optimised compute
through a pause schedule, storage becomes the remaining bill.

## Data collection

### Step 1 — measured storage spend

**Enumerate first. Never filter on a usage-type string you have not seen in this account.**

```
CLI (step 1a — enumerate, always):
  aws ce get-cost-and-usage --time-period Start=<YYYY-MM-DD>,End=<YYYY-MM-DD> \
    --granularity MONTHLY --metrics UnblendedCost \
    --filter '{"Dimensions":{"Key":"SERVICE","Values":["Amazon Redshift"]}}' \
    --group-by Type=DIMENSION,Key=USAGE_TYPE \
    --profile <p> --region us-east-1

CLI (step 1b — then filter on a value that actually appeared):
  aws ce get-cost-and-usage --time-period Start=<YYYY-MM-DD>,End=<YYYY-MM-DD> \
    --granularity MONTHLY --metrics UnblendedCost \
    --filter '{"And":[{"Dimensions":{"Key":"SERVICE","Values":["Amazon Redshift"]}},
                      {"Dimensions":{"Key":"USAGE_TYPE","Values":["<observed value>"]}}]}' \
    --profile <p> --region us-east-1
```

Cost Explorer is a **global** endpoint — use `us-east-1`. Passing the cluster's Region returns nothing,
which reads as zero spend.

**AWS does not publish the set of Redshift `USAGE_TYPE` or `USAGE_TYPE_GROUP` strings, and they are
Region-prefixed.** This is not an open question to be settled later — it is why enumeration is the
first step rather than a fallback. A storage usage type in one Region does not carry the same literal
string as the same charge in another, so any hardcoded value is wrong somewhere.

**The failure mode is silent.** A filter that matches nothing returns a successful response with a
zero total. That is indistinguishable in the output from a customer who genuinely stores nothing. So:

| Situation | Report |
|---|---|
| Enumeration ran, storage usage types found, filtered total obtained | The figure, `confidence: high` |
| Enumeration ran, **no** storage-related usage type present | Zero storage spend, and say the enumeration was the basis. This is a real zero |
| Enumeration could not run | Storage spend **UNKNOWN**. Do not fall back to a guessed filter |

**Backup storage is free up to 100% of provisioned storage.** Per the
[cost model](https://docs.aws.amazon.com/whitepapers/latest/data-warehousing-on-aws/cost-model.html),
backup storage up to the provisioned storage size carries no additional charge; beyond that, and for
backups retained after a cluster is terminated, standard S3 rates apply. There is no data transfer
charge between S3 and Redshift. So snapshot volume below that threshold is **not a finding**, and a
snapshot-sprawl finding must show that the total exceeds provisioned storage before attaching a dollar
figure to it.

### Step 2 — how much data is actually stored

```sql
SELECT sum(size) / 1024.0             AS approx_gb,
       sum(size) / 1024.0 / 1024.0    AS approx_tb,
       count(*)                       AS table_count
FROM svv_table_info;
```

`svv_table_info` is superuser-only, covers the **current database only**, and is **unavailable on
Multi-AZ** (`sys-strict`). For Multi-AZ, use CloudWatch percentage-disk-used against the node type's
documented managed storage limit, or snapshot size.

The managed storage limits are documented per node type — for RG: `rg.large` 8 TB per node,
`rg.xlarge` 32 TB, `rg.4xlarge` 128 TB. Multiply by node count for the cluster ceiling. Report the
percentage with its denominator, because the denominator differs by node type.

### Step 3 — snapshot accumulation

```
CLI:
  aws redshift describe-cluster-snapshots --cluster-identifier <id> \
    --profile <p> --region <r> \
    --query 'Snapshots[].{Id:SnapshotIdentifier,Type:SnapshotType,
             Created:SnapshotCreateTime,Status:Status,
             SizeMB:TotalBackupSizeInMegaBytes,
             Retention:ManualSnapshotRetentionPeriod}'
```

Two distinct things, and conflating them produces wrong figures:

- **Automated snapshots** are incremental and expire on the retention period. Usually small and not the
  problem.
- **Manual snapshots** persist until deleted. A manual snapshot with **no retention period set never
  expires**, and manual snapshots **outlive the cluster**. This is where accumulation happens.

`TotalBackupSizeInMegaBytes` is the **backup** size and is incremental for automated snapshots. Do not
present it as the data volume, and do not sum incremental snapshot sizes as if each were a full copy.

### Step 4 — cross-Region copy

```
CLI:
  aws redshift describe-clusters --cluster-identifier <id> \
    --profile <p> --region <r> --query 'Clusters[0].ClusterSnapshotCopyStatus'
```

Cross-Region copy incurs **both** transfer charges and storage in the destination Region, with its own
retention period. A destination retention longer than the source's is a common and invisible cost.

This is a DR control, not just a cost line. Recommending its removal is a **DR posture change** —
cross-reference `redshift-operation-review`'s availability area and say so.

### Step 5 — reclaimable space

```sql
SELECT "schema", "table", size, tbl_rows, unsorted, encoded
FROM svv_table_info
WHERE unsorted > 20 OR encoded = 'f'
ORDER BY size DESC LIMIT 50;
```

Two reclaim paths:

- **Unsorted regions** — `VACUUM` reclaims space from deleted rows.
- **Unencoded columns** — compression reduces stored bytes.

Both are `redshift-operation-review`'s table-design findings. **Quantify the storage cost here; cite
that skill for the remediation.** Do not re-rate the table design.

## Waste calculation

Show every step.

```
Stored data:        8.7 TB (svv_table_info, current database only)
Manual snapshots:   6 snapshots, 3 with no retention set
                    Oldest: 2024-11-03 (21 months)
Cross-Region copy:  enabled to us-west-2, retention 35 days vs source 7 days

Storage price:      $0.024 /GB/month, us-east-1 RMS, Pricing API, read 2026-08-19

3 never-expiring manual snapshots, 412 GB, 890 GB, 1,020 GB = 2,322 GB
  2,322 GB x $0.024 = $56 /month

Cross-Region: 35-day retention in us-west-2 against 7 days at source.
  The extra 28 days of destination retention is deliberate DR or an oversight.
  ASK. Do not price a removal that changes the DR position.
```

**Prices above are illustrative placeholders.** Read real values at runtime with Region and date, per
[`reporting-conventions.md`](reporting-conventions.md).

## Scoring

**Counting unit: each distinct storage waste category**, not each object. "3 never-expiring manual
snapshots" is **one** finding.

**Scoring home:** this dimension owns **stored bytes**. It does not own:

- **compute shape** — [`compute-rightsizing.md`](compute-rightsizing.md)
- **the table-design defect** causing reclaimable space — `redshift-operation-review`, cited here for
  its cost
- **whether storage fits a migration target** — `redshift-migration-check`

Deduction cap: **15**.

| Condition | Deduction |
|---|---|
| Manual snapshots with no retention period, older than 12 months | 6 |
| Cross-Region copy retention materially exceeding source, unexplained | 4 |
| Reclaimable space above 20% of stored bytes | 5 |
| Large unencoded tables | 3 |
| Storage consumption unmeasurable (`sys-strict` and no CloudWatch) | 3, and mark UNKNOWN |
| Snapshots retained deliberately for a stated compliance period | **0** — not waste |

## Remediation

All customer-run.

**Delete obsolete manual snapshots.** **Irreversible, and it removes a recovery position.** Confirm
with the customer which are needed — a snapshot retained for a compliance period is not waste, and this
is the recommendation most likely to destroy something the customer needed.

```bash
aws redshift delete-cluster-snapshot --snapshot-identifier <id> \
  --profile <p> --region <r>
```

**Set a retention period on manual snapshots** so they expire rather than accumulating.

```bash
aws redshift modify-cluster-snapshot --snapshot-identifier <id> \
  --manual-snapshot-retention-period 90 --profile <p> --region <r>
```

**Align cross-Region copy retention** with the DR requirement. This changes the DR position — do not
present it as a pure cost saving.

```bash
aws redshift modify-snapshot-copy-retention-period \
  --cluster-identifier <id> --retention-period 7 --profile <p> --region <r>
```

**Reclaim space** with `VACUUM`. `VACUUM FULL` **takes a lock on the table**; `VACUUM SORT ONLY` is
narrower. Maintenance-window work on production data.

**Apply compression** to unencoded columns. Requires a table rewrite.

## Edge cases

- **Storage bills while paused.** After a pause schedule, this is the remaining bill.
- **Manual snapshots outlive the cluster.** Deleting a cluster does not clean them up, and they keep
  billing. Worth checking for snapshots belonging to clusters that no longer exist.
- **Automated snapshot sizes are incremental.** Do not sum them as full copies.
- **`svv_table_info` covers one database.** A multi-database warehouse needs a pass each, or the figure
  is understated. Say which databases were covered.
- **`sys-strict` (Multi-AZ)** loses `svv_table_info`. CloudWatch percentage-disk-used against the
  documented per-node limit is the fallback.
- **Cross-Region copy of an encrypted cluster** needs a snapshot copy grant in the destination Region.
  A copy configured without one fails — so the customer may be paying for a DR position that does not
  exist. Cross-reference `redshift-operation-review`.
- **Used storage can increase after a classic resize** because the cluster gains slices. A storage
  figure taken before a migration is not the figure after it.

## Reference links

- [Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-clusters.html) — managed storage limit per node and total managed storage capacity per node type
- [Amazon Redshift snapshots and backups](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-snapshots.html) — automated versus manual snapshot behaviour, retention, cross-Region copy and copy grants
- [STV_NODE_STORAGE_CAPACITY](https://docs.aws.amazon.com/redshift/latest/dg/r_STV_NODE_STORAGE_CAPACITY.html) — for RG and RA3 the reported capacity equals the total managed storage quota; note `STV_` is provisioned single-AZ only
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — used storage can increase after a classic resize due to additional data slices; elastic resize does not reclaim disk space
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `SVV_` unavailable on Multi-AZ, removing `svv_table_info`
- [Monitoring Amazon Redshift using CloudWatch metrics](https://docs.aws.amazon.com/redshift/latest/mgmt/metrics-listing.html) — percentage disk space used, the Multi-AZ fallback signal
