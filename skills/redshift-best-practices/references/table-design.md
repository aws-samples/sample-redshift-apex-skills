# Table design

## The decision

**How rows are spread across slices, and in what order they sit on disk.** Distribution style,
distribution key, sort key, and compression. These four choices determine how much data a query moves
between nodes and how much it reads from disk — the two things that dominate Redshift query time.

This file is **advisory**. It answers design questions without reading a live environment. To assess an
existing warehouse's table design, route to `redshift-recon` for the facts or
`redshift-operation-review` for a rating.

## Decision rules

### Distribution style

| Situation | Choice | Why |
|---|---|---|
| Large fact table joined repeatedly on one high-cardinality column | `DISTKEY` on that column | Co-locates matching rows so the join needs no redistribution |
| Small dimension table, read by many queries, joined on varying columns | `DISTSTYLE ALL` | A full copy on every node removes redistribution entirely |
| Large table with no dominant join key, or several equally-used ones | `DISTSTYLE EVEN` | Spreads evenly; accepts redistribution rather than optimising for one join |
| You do not yet know the access pattern, or the table is not yet large | `DISTSTYLE AUTO` | Redshift observes and converges. A legitimate end state, not a placeholder. |
| Staging table loaded and dropped | `EVEN` or `AUTO` | Not worth designing for |

The size threshold for "small" is a judgment, not a documented number. `ALL` multiplies storage by the
node count, so the question is whether that multiplied size is acceptable — a 50 MB dimension on a
4-node cluster costs 200 MB, which is nothing; a 50 GB table costs 200 GB, which is not.

### Distribution key selection

Pick the column that appears in the **join predicate**, not the one that looks like an identifier.

Two properties matter and they trade against each other:

- **High cardinality** — enough distinct values to spread across all slices.
- **Even value frequency** — no single value holding a large share of rows.

A `customer_id` where one customer is 30% of the rows distributes badly despite high cardinality. A
`country_code` distributes badly because there are too few values. A `status` column with four values is
the worst case.

### Sort key

| Situation | Choice |
|---|---|
| Queries filter on a date or timestamp range | Compound sort key with the date column **first** |
| Queries filter on a low-cardinality column then a date | Compound, low-cardinality column first, then date |
| Queries join on the same column they filter on | Sort key matching the distribution key, which also helps merge joins |
| Genuinely unpredictable multi-column filtering | `SORTKEY AUTO`, and see the interleaved caveat below |
| Small table | No sort key needed |

Compound is the default and the right answer nearly always. Column **order** is what makes it work: a
compound sort key only prunes blocks when the query filters on a **leading prefix** of it. A sort key of
`(region, event_date)` does nothing for a query filtering only on `event_date`.

### Interleaved sort keys

Interleaved sort keys give equal weight to several columns, which suits unpredictable filtering. Two
costs make them a narrow choice:

- **Concurrency Scaling does not support queries on interleaved-sorted tables.** Choosing interleaved
  forfeits burst capacity for that table.
- A DC2.large to RA3.large resize **automatically converts interleaved sort keys to compound**, which is
  what enables Concurrency Scaling. Recreating them afterwards forfeits it again.

Choose interleaved only when the multi-column filtering benefit is measured and Concurrency Scaling is
not needed for that table.

### Compression

Let Redshift choose. `COPY` applies compression automatically on an empty table, and `ANALYZE
COMPRESSION` recommends encodings for an existing one. Hand-picking encodings is rarely better than the
automatic choice.

One exception worth knowing: the **sort key's first column** is sometimes better left unencoded, because
compression can reduce the effectiveness of block-level range pruning on it.

## Tradeoffs

Every choice costs something. Name the cost.

| Choice | What it buys | What it costs |
|---|---|---|
| `DISTKEY` | No redistribution on that join | Skew if the values are uneven; the wrong choice is worse than `EVEN` |
| `DISTSTYLE ALL` | No redistribution on any join | Storage multiplied by node count; every write goes to every node |
| `DISTSTYLE EVEN` | Even spread, no skew | Redistribution on every join |
| Sort key | Block pruning on range-restricted scans | Slower loads; needs `VACUUM` as data arrives out of order |
| Interleaved sort key | Equal weight across columns | **Forfeits Concurrency Scaling** for the table; more expensive to maintain |
| `AUTO` | No decision needed; converges over time | Convergence takes observation; not instant |
| Compression | Less I/O and storage | CPU to decompress; possible pruning loss on the leading sort column |

## Common mistakes

**Distributing on a low-cardinality column.** Symptom: one slice does most of the work, queries take as
long as the slowest slice, CPU looks low overall.

**Distributing both sides of a join on different columns.** Symptom: redistribution on every join
despite both tables having a `DISTKEY`. The keys have to match the join column on both sides.

**Sort key column order not matching the filter.** Symptom: full scans despite a sort key existing.
Compound keys prune on a leading prefix only.

**Relying on `UNIQUE`, `PRIMARY KEY`, or `FOREIGN KEY` for correctness.** On Redshift these are
**informational only and not enforced**. The optimizer trusts them, so a declared constraint that the
data violates produces **wrong plans and wrong results**. Declare them for the optimizer's benefit and
enforce them in the pipeline.

**Reaching for an index.** Redshift has no `CREATE INDEX`. The sort key is the closest analogue. For SQL
dialect questions, defer to the `redshift-guide` skill.

**Designing for a load pattern instead of a query pattern.** Distribution and sort keys serve reads.
Optimising them for `COPY` throughput usually costs more than it saves.

**Never running `VACUUM` or `ANALYZE`.** A well-designed table with stale statistics plans badly, and a
sorted table that has accumulated unsorted rows stops pruning.

## Verifying the choice

Design decisions need measurement, not argument. After implementing:

| What to check | Where |
|---|---|
| Actual skew, unsorted percentage, statistics staleness | `SVV_TABLE_INFO` — via `redshift-recon`'s storage module |
| Whether redistribution still happens | The query plan — `redshift-query-tuning` |
| Redshift's own view of the right choice | `SVV_ALTER_TABLE_RECOMMENDATIONS` (superuser-only; returns **zero rows** rather than an error otherwise) |
| Whether the design change actually helped | [Redshift Test Drive](https://aws.amazon.com/blogs/big-data/find-the-best-amazon-redshift-configuration-for-your-workload-using-redshift-test-drive/), replaying the real workload |

On a **provisioned Multi-AZ** deployment, `SVV_TABLE_INFO` does not exist — Multi-AZ supports `SYS_*`
views only. Table design cannot be verified from system views there, which is worth knowing before
choosing that shape for a warehouse whose table design is still being tuned.

`ALTER TABLE ... ALTER DISTKEY` and `VACUUM FULL` **take locks on production tables.** Changing a
distribution key is not an online operation on a large table — plan a window.

## Serverless versus provisioned

Table design is **the same on both**. Distribution styles, sort keys, and compression behave identically;
there is no serverless-specific table design.

Two differences in the surrounding context:

- **Verification.** `SVV_TABLE_INFO` is available on serverless and on provisioned single-AZ, but not on
  provisioned Multi-AZ.
- **Slice count.** Provisioned slice counts follow the node type, and elastic resize changes slices per
  node while keeping the cluster total. Serverless manages this. Designing around a specific slice count
  is fragile on both.

## Reference links

- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — interleaved sort keys convert to compound on a DC2.large to RA3.large resize, enabling Concurrency Scaling, which does not support queries on interleaved-sorted tables; elastic resize does not sort tables or reclaim space; slices per node can change on elastic resize while the cluster total is preserved
- [Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-clusters.html) — default slices per node by node type, and how restore-from-snapshot with a node type change affects slice count
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `SVV_` is unavailable on Multi-AZ, so table design cannot be verified from system views there
- [System tables and views reference](https://docs.aws.amazon.com/redshift/latest/dg/cm_chap_system-tables.html) — `SVV_` views reference transient `STV_` tables and do not follow the regular-table consistency model
- [Redshift Test Drive](https://aws.amazon.com/blogs/big-data/find-the-best-amazon-redshift-configuration-for-your-workload-using-redshift-test-drive/) — replaying a real workload to compare design choices with measurement
