# deployment-model

## The decision

Not "which is better". The decision is **who owns capacity planning** — you or Redshift —
and **what you are willing to pay to not own it**.

Four things are actually being chosen, and they are separable:

1. **Serverless or provisioned.** Whether an RPU range or a node count is the sizing unit.
2. **Node family** (provisioned only): RG, RA3, or DC2.
3. **Node count / RPU base capacity.**
4. **One warehouse or several.** Covered in `data-sharing.md`; named here because it is
   often the real answer to "what size cluster do we need".

This file is advisory. It cannot tell you what your workload needs, because it does not read
your workload. Every rule below is conditioned on facts you supply.

---

## Decision rules

### Serverless vs provisioned

| Situation | Choice | Why |
|---|---|---|
| Greenfield, workload shape unknown | **Serverless** | You cannot size what you have not measured. Serverless lets the workload reveal itself before you commit to a node count. |
| Intermittent or spiky usage with real idle periods (dev, test, batch-only, business-hours BI) | **Serverless** | You are not billed for compute while idle. A provisioned cluster is billed whether or not it is queried unless you pause it. |
| Steady 24/7 utilization, workload stable for months | **Provisioned** | Reserved nodes are the only mechanism that discounts steady-state compute, and they exist only for provisioned clusters. |
| You need manual WLM queues, queue priorities, or `hop` | **Provisioned** | Not available on serverless. See `workload-management.md`. |
| You need Multi-AZ | **Provisioned** | Provisioned Multi-AZ is a distinct deployment; it also disables `STL_/STV_/SVL_/SVCS_/SVV_` views in favor of `SYS_*` only. |
| Sub-1 TB compressed dataset, cost-sensitive, price/performance is the whole question | **DC2, or serverless at low base RPU** | AWS recommends DC2 for datasets under 1 TB compressed for best performance at the lowest price; but if growth is expected, RG or RA3 so compute and storage scale independently. |
| Cannot tolerate the concurrency-scaling limitation list (interleaved sort keys, temp tables, Python/Lambda UDFs, system tables) | Neither solves it — **redesign the query** | Concurrency scaling is not a workaround for an ineligible query. |

Do **not** answer this question on price. You cannot derive the price delta between a candidate
node count and a candidate RPU range without measuring the workload. Route to
**Redshift Test Drive**, which replays extracted queries against candidate configurations and
compares them.

### Node family (provisioned)

| Situation | Choice | Why |
|---|---|---|
| New provisioned cluster, no constraint forcing otherwise | **RG** | Graviton-based; includes an integrated data lake query engine that runs on the cluster's own compute rather than Redshift Spectrum. |
| Existing RA3 fleet, no data-lake query need, migration cost matters | **Stay RA3** | RA3 also separates compute from managed storage. The move to RG is a migration, not a config change — route to `redshift-migration-check`. |
| Dataset under 1 TB compressed, no growth expected, lowest price | **DC2** | Local SSD, no managed-storage charge. Storage is coupled to compute: growing the data forces adding nodes. |
| Concurrency scaling for **write** operations required | **RG or RA3** | Write concurrency scaling is supported only on RG and RA3 nodes. |
| Anyone proposes DS2 | **Reject** | Dense storage (DS2) node types are no longer available. |

### Node sizing (provisioned)

Node specifications, verified from the Management Guide:

| Node type | vCPU | RAM (GiB) | Default slices/node | Managed storage limit per node | Node range at create |
|---|---|---|---|---|---|
| `rg.large` (multi-node) | 2 | 16 | 2 | 8 TB | 2–16 |
| `rg.xlarge` (multi-node) | 4 | 32 | 2 | 32 TB | 2–16 (elastic resize to 32) |
| `rg.4xlarge` | 16 | 128 | 8 | 128 TB | 2–32 (elastic resize to 64) |
| `rg.12xlarge` | 48 | 384 | 16 | 128 TB | 2–128 |
| `ra3.large` (multi-node) | 2 | 16 | 2 | 8 TB | 2–16 |
| `ra3.xlplus` (multi-node) | 4 | 32 | 2 | 32 TB | 2–16 (elastic resize to 32) |
| `ra3.4xlarge` | 12 | 96 | 4 | 128 TB | 2–32 (elastic resize to 64) |
| `ra3.16xlarge` | 48 | 384 | 16 | 128 TB | 2–128 |
| `dc2.large` | 2 | 15 | 2 | 160 GB NVMe-SSD (local) | 1–32 |
| `dc2.8xlarge` | 32 | 244 | 16 | 2.56 TB NVMe-SSD (local) | 2–128 |

Rules that follow from the table:

- **Size RG/RA3 on the volume of data processed daily, not total stored volume.** Managed
  storage scales independently; compute does not.
- **Slice count is what COPY parallelism keys off.** A 2-node `ra3.xlplus` cluster has 4
  slices; the file-splitting rule in `data-loading.md` depends on this number.
- **Single-node is not a production shape.** AWS states single-node clusters are not
  recommended for production; and resizing single-node to multi-node requires classic resize.
- **Elastic resize changes slices per node but preserves total slice count.** Do not promise a
  slice-count change from elastic resize.

### Base capacity (serverless)

| Situation | Choice | Why |
|---|---|---|
| Under 32 TB managed storage, light workload | **4 RPUs** | Entry point. Caps at 32 TB storage, 64 GB memory, and a recommended ceiling of 100 columns per table. Available only in a subset of Regions. |
| Under 128 TB managed storage | **8, 16, or 24 RPUs** | Documented target range. |
| Over 128 TB managed storage | **32 RPUs minimum** | You cannot set base below 32 RPU above 128 TB. |
| Wide tables, many joins, high concurrency, heavy data-lake scans | **32+ RPUs** | Documented as the case where a higher base pays. |
| You do not know | **Leave the default (128 RPUs) and set a Max capacity plus an RPU-hour usage limit** | Default base capacity is 128 RPUs. Bound the cost while you learn. |

Range: 4 RPUs, then units of 8 from 8 to 512. Up to 1024 base RPUs in us-east-1, us-east-2,
us-west-2, eu-west-1, and eu-central-1, in increments of 32 above 512. One RPU is 16 GB of
memory.

---

## Tradeoffs

| Choice | What you gain | What it costs |
|---|---|---|
| Serverless | No capacity planning; no charge while idle; automatic scaling and AI-driven price-performance targeting | No Reserved Node discount. No manual WLM, no queue priorities. No Multi-AZ. Editing base capacity may cancel running queries. Vacuum boost requires 8+ RPUs. |
| Provisioned | Reserved Node discounts; manual WLM if you need it; Multi-AZ; pause/resume for dev environments | You own sizing, and a wrong size is either wasted spend or a queueing problem. Resize is an operation, not a setting. |
| RG over RA3 | Graviton price-performance; data lake queries on cluster compute instead of Spectrum | Moving an existing RA3 cluster is a migration with prerequisites (patch version, orderability). Not a free switch. |
| DC2 | Cheapest at small scale, local SSD | Storage is coupled to compute. Growth forces node additions. No write concurrency scaling. |
| Higher base RPU | Faster complex queries, more headroom | You pay the base whenever the workgroup is active, idle-ish or not. Serverless does not scale back down to 4 RPUs once it has scaled past it. |
| Larger node count | More slices, more parallelism | `DISTSTYLE ALL` storage cost multiplies by node count (see `table-design.md`). Skew hurts more, not less. |
| Multi-AZ | AZ-failure survival | `SVV_TABLE_INFO` and all `STL_/STV_/SVL_/SVCS_` views are unavailable; monitoring must be `SYS_*` only. This narrows what any assessment can see. |

---

## Common mistakes

**Choosing provisioned then never buying Reserved Nodes.** The symptom is an on-demand bill
for a cluster that has run at steady state for a year. The whole reason to accept capacity
planning was the discount; not taking it means you paid the cost and skipped the benefit.

**Choosing serverless for a 24/7 workload to "save money".** The symptom is RPU-hour spend
that exceeds what an equivalently sized reserved provisioned cluster would have cost. Idle-time
savings are worth nothing if there is no idle time.

**Sizing on total stored data.** The symptom is an oversized cluster whose CPU sits low while
the storage number looks reassuring. For RG/RA3, storage is decoupled — size on daily
processed volume.

**Setting serverless Max capacity and calling it a cost control.** Max capacity caps scaling;
it does not stop spend. The RPU-hour usage limit is the one that can log, alert, or stop
queries. Use both.

**Assuming a resize is reversible and quick.** Resize to legacy node types is not supported
at all, and cross-family moves carry prerequisites. If the question is "can *we* move", that
is `redshift-migration-check`, not this file.

**Quoting a performance multiple.** "RG is Nx faster than RA3" is not derivable here. AWS
describes RG as delivering superior price performance for analytics workloads; any number
beyond that must come from Test Drive on the customer's own workload.

---

## Verifying the choice

After implementing, measure these — none of which this skill can read:

- **Utilization vs capacity.** Provisioned: CPU and queue wait. Serverless: RPU-hours from
  `SYS_SERVERLESS_USAGE` against the base and max settings.
- **Queue wait and concurrency-scaling activity.** If queries wait while CPU is idle, the
  problem is WLM, not size.
- **Storage headroom** against the per-node managed storage limit in the table above.
- **Cost per query trend** over a full business cycle, not a week.

| Question | Skill |
|---|---|
| What is actually deployed, and how is it configured? | `redshift-recon` |
| Is this configuration operationally sound? | `redshift-operation-review` |
| Where is money being wasted on this warehouse? | `redshift-cost-intelligence` |
| Can this cluster legally move to that node type? | `redshift-migration-check` |
| Why is a specific query slow on it? | `redshift-query-tuning` |
| Redshift SQL or DDL syntax | `redshift-guide` |

For a measured comparison of two candidate shapes, the answer is **Redshift Test Drive** —
extract the workload from the source warehouse logs and replay it against each candidate.

---

## Serverless vs provisioned

Where the deployment fork changes the answer:

- **Sizing unit.** RPU base/max range vs node type × node count.
- **WLM.** Manual WLM, queue priorities, and the `hop` action are provisioned-only.
- **Reserved capacity.** Provisioned only.
- **Pause/resume.** Provisioned clusters pause to suspend on-demand billing. Serverless has no
  pause because idle is already unbilled.
- **Patching.** Serverless applies updates automatically within 14 days of release during idle
  periods, typically within 15 minutes; if no 15-minute idle window occurs in 14 days the
  endpoint may become briefly unavailable. Provisioned uses maintenance windows and tracks.
- **Data lake queries.** RG and serverless use their own compute; RA3 uses Redshift Spectrum.
- **Cursor result-set limit.** Serverless caps cursor total result set at 150,000 MB.
- **Cost controls.** Serverless: Max capacity + RPU-hour usage limits. Provisioned: usage
  limits on concurrency scaling and Spectrum.

Whether Redshift Serverless is available in a given Region is a live check, not a memory
check — route it to `redshift-migration-check`, which reads the API.

---

## Reference links

Verified this session:

- [Amazon Redshift provisioned clusters — node type details, determining node count, Reserved Nodes, pause](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-clusters.html)
- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html)
- [Compute capacity for Amazon Redshift Serverless — RPUs, base capacity, 4-RPU limits, AI-driven scaling](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-capacity.html)
- [Billing for on-demand compute capacity — Max capacity vs RPU-hour usage limits](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-billing-on-demand.html)
- [Considerations when using Amazon Redshift Serverless — online patching, tracks, cursor size](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-usage-considerations.html)
- [Setting query queues (Redshift Serverless) — unsupported WLM keys and actions](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-workgroup-query-queues.html)
- [Concurrency scaling — limitations, write support on RG and RA3 only](https://docs.aws.amazon.com/redshift/latest/dg/concurrency-scaling.html)
- [STV_NODE_STORAGE_CAPACITY — managed storage quota semantics](https://docs.aws.amazon.com/redshift/latest/dg/r_STV_NODE_STORAGE_CAPACITY.html)
- [Find the best Amazon Redshift configuration for your workload using Redshift Test Drive](https://aws.amazon.com/blogs/big-data/find-the-best-amazon-redshift-configuration-for-your-workload-using-redshift-test-drive/)
- [Conduct a proof of concept (POC) for Amazon Redshift — Test Drive in step 5](https://docs.aws.amazon.com/redshift/latest/dg/proof-of-concept-playbook.html)
