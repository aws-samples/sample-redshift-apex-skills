# Data sharing

## The decision

**Whether to run one warehouse or several that share data.** Datashares, multi-warehouse topology,
producer and consumer roles, and when a single cluster is still the right answer.

This file is **advisory**. To assess an existing datashare topology, route to `redshift-recon` for the
facts, `redshift-operation-review` for operational dependency, or `redshift-security` for the boundary
verdict.

## Decision rules

### One warehouse or several

| Situation | Choice | Why |
|---|---|---|
| One team, one workload profile, no isolation requirement | **One cluster** | Sharing adds topology for no benefit |
| ETL writes contend with analyst reads | Producer cluster plus consumer cluster, via a datashare | Isolates the contention without copying data |
| Several teams with different scaling and cost-attribution needs | One producer, one consumer per team | Each scales and bills independently |
| Another AWS account needs read access to a subset | Cross-account datashare | No copy, no pipeline, revocable |
| Consumers need to write to the shared data | **Not a datashare** | Datashares are read-only for consumers |
| A dev environment needs production-like data | Snapshot restore, or a datashare if read-only is enough | Weigh copy cost against staleness |

**Start with one cluster.** Multi-warehouse topology solves contention, isolation, and cost attribution.
If none of those is a problem, it adds operational surface with no return.

### The signal that a second warehouse is warranted

Not "we feel it is slow". Specifically:

- **Measured queue time** where one workload class waits behind another, and WLM tuning has not resolved
  it.
- **A cost-attribution requirement** that a single bill cannot satisfy.
- **An isolation requirement** that shared compute cannot meet.

The first should be tested against Auto WLM and Concurrency Scaling before splitting — see
[`workload-management.md`](workload-management.md). Splitting a warehouse to fix a WLM problem leaves you
with two badly configured warehouses.

### What to put in a share

| Approach | When |
|---|---|
| Named tables and views | **Default.** Explicit, reviewable, and it does not grow on its own |
| A whole schema | Only when the consumer genuinely needs everything added later |

**A schema-level share includes tables added later, with no review.** That is convenient and it is how
data ends up shared with nobody deciding to share it. Prefer named objects and accept the maintenance.

### Producer and consumer design

- **The producer owns the data and the share definition.** Consumers cannot write; datashares are
  read-only on the consumer side.
- **A namespace can exist without a workgroup.** That is a valid serverless configuration for a
  data-sharing-only namespace, not a broken setup.
- **Each namespace has at most one workgroup**, and each workgroup belongs to one namespace.
- **Consumers pay for their own compute.** That is the cost-attribution benefit; say so when it is the
  motivation.

### Cross-account and cross-Region

Cross-account sharing needs the consumer's account or namespace authorised. Cross-Region sharing works
and **incurs data transfer charges**, visible in `SYS_DATASHARE_CROSS_REGION_USAGE`.

Record an **owner** for every share, in both directions, at the time it is created. An inbound share is a
dependency on a producer you do not control — they can alter or revoke it — and an outbound share is a
commitment. Neither is reviewable later without a recorded owner.

## Tradeoffs

| Choice | What it buys | What it costs |
|---|---|---|
| One cluster | Simplest operationally | Workloads contend; one bill |
| Producer plus consumers | Isolation, independent scaling, per-team cost | More clusters to manage, patch, and monitor |
| Datashare instead of a copy | No pipeline, no staleness, no duplicate storage | Consumers are read-only; producer availability matters to them |
| Copying data instead | Consumers fully independent | Duplicate storage, a pipeline, and staleness |
| Named-object share | Explicit and reviewable | Maintenance when objects are added |
| Schema-level share | No maintenance | Grows without review |
| Cross-Region share | Data stays in one place | Transfer charges, and latency |

## Common mistakes

**Splitting a warehouse to solve a WLM problem.** Symptom: two clusters, same queueing. Fix WLM first.

**Sharing a schema when named tables were meant.** Symptom: a consumer can read a table nobody decided
to share.

**Expecting consumers to write.** Datashares are read-only on the consumer side. A design assuming
otherwise needs a different pattern.

**No recorded owner on an inbound share.** Symptom: the share changes or disappears and nobody knows who
to ask.

**Forgetting the producer is a dependency.** A resize on the producer **closes consumer connections** —
elastic resize while cluster metadata migrates, classic resize at restart. Consumers see an outage they
did not schedule. Tell them before resizing.

**Treating a workgroup-less namespace as broken.** It is a valid data-sharing-only configuration.

**Assuming local grants describe consumer access.** They do not. A consumer's reach is defined by the
share, not by the producer's table grants — which is why `redshift-security` treats data sharing as its
own layer.

## Verifying the choice

| What to check | Where |
|---|---|
| Which shares exist, in both directions, and their objects | `SVV_DATASHARES`, `SVV_DATASHARE_OBJECTS`, `SVV_DATASHARE_CONSUMERS` — via `redshift-recon`'s integration module |
| Whether a share's definition changed | `SYS_DATASHARE_CHANGE_LOG` |
| Actual usage, producer and consumer side | `SYS_DATASHARE_USAGE_PRODUCER`, `SYS_DATASHARE_USAGE_CONSUMER` |
| Cross-Region transfer volume | `SYS_DATASHARE_CROSS_REGION_USAGE` |
| Whether the split actually resolved contention | Queue time before and after — `redshift-operation-review` |
| Whether the boundary is appropriate | `redshift-security`'s data sharing layer |

The `SVV_` definition views do **not** exist on **provisioned Multi-AZ**, which supports `SYS_*` only.
The `SYS_DATASHARE_*` usage views work on all three tiers — so on Multi-AZ you can see usage but not
definitions. Worth knowing before choosing Multi-AZ for a producer whose share definitions need
auditing.

## Serverless versus provisioned

Datashares work on **both**, and a producer on one shape can serve a consumer on the other.

Differences that affect the design:

- **Serverless namespaces and workgroups are separate resources**, with a namespace holding the data and
  a workgroup holding the compute. A namespace can exist with no workgroup for sharing-only use — there
  is no provisioned equivalent of that.
- **Consumer cost shape differs.** A provisioned consumer bills for its cluster whether or not it queries;
  a serverless consumer bills for RPU consumed. For an intermittent consumer, serverless is usually the
  better economics.
- **Resize disruption applies to provisioned producers.** Serverless has no resize, though online patching
  applies.

## Reference links

- [Amazon Redshift Serverless is now generally available](https://aws.amazon.com/blogs/aws/amazon-redshift-serverless-now-generally-available-with-new-capabilities/) — namespaces hold data and workgroups hold compute; each namespace has at most one workgroup; a namespace can exist with no workgroup, for sharing with other namespaces in the same or another account or Region
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_DATASHARE_USAGE_PRODUCER`, `SYS_DATASHARE_USAGE_CONSUMER`, `SYS_DATASHARE_CHANGE_LOG`, `SYS_DATASHARE_CROSS_REGION_USAGE`; available on both shapes
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `SVV_` unavailable on Multi-AZ, which removes the datashare definition views
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — elastic resize on a datasharing producer prevents consumer connections while cluster metadata migrates; classic resize closes consumer connections at restart; the target cluster becomes the producer on completion
- [Considerations when using Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-usage-considerations.html) — online patching behaviour on serverless producers and consumers
