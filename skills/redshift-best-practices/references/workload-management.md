# Workload management

## The decision

**How concurrent work is allocated, and what happens when demand exceeds capacity.** Auto WLM versus
Manual WLM, queue design, query priorities, query monitoring rules, and Concurrency Scaling.

This file is **advisory**. To assess an existing WLM configuration, route to `redshift-recon` for the
facts or `redshift-operation-review` for a rating.

**On serverless, most of this does not apply.** See the fork at the bottom before designing anything.

## Decision rules

### Auto WLM or Manual WLM

| Situation | Choice | Why |
|---|---|---|
| Mixed or changing workload; you do not know the memory profile | **Auto WLM** with priorities | Redshift allocates memory and concurrency per query based on observed need |
| New warehouse | **Auto WLM** | You do not yet have the information Manual WLM requires |
| Stable, well-understood workload with a hard tenancy boundary between groups | Manual WLM | Fixed slots give predictable isolation |
| A specific group must never be starved regardless of other load | Manual WLM with a dedicated queue | Only fixed allocation guarantees it |

**Auto WLM is the default answer.** Manual WLM requires knowing each workload's memory footprint, and
getting it wrong causes spill by construction — a queue with high concurrency and a small memory share
gives every query too little memory to finish in RAM.

Manual WLM is not obsolete. It is the right choice when isolation must be **guaranteed** rather than
prioritised.

### Queue design, if using Manual WLM

Keep it small. Two or three queues, not eight.

| Queue purpose | Concurrency | Memory share |
|---|---|---|
| Short interactive queries | Higher | Smaller each |
| Long analytical or batch queries | Lower | Larger each |
| Loads and maintenance | Low | Moderate |

Two rules that prevent the common failures:

- **Concurrency and memory trade directly.** Memory per slot is the queue's share divided by its
  concurrency. Raising concurrency without raising the share reduces memory per query.
- **Leave no large unallocated remainder.** Unallocated memory is not held in reserve for bursts in a
  useful way; it is simply not assigned.

### Query priorities

Priorities are an **Auto WLM** feature and are **provisioned-only**. Assign them by business
consequence, not by who complains: a dashboard a customer sees ranks above an internal batch that has
until morning.

### Query monitoring rules

Rules abort, log, or hop a query that exceeds a metric threshold. Use them for **runaway protection**,
not for tuning.

| Intent | Action |
|---|---|
| Learn what the workload does before constraining it | `log` |
| Stop a genuinely runaway query | `abort` |
| Move a misclassified query to a better-suited queue | `hop` |

Start with `log`. A rule written before observing the workload usually aborts something legitimate.

Note the reporting consequence: **aborts caused by a deliberate rule are working as designed.** Whoever
reviews query failures needs to know the rule exists, or they will rate the aborts as a defect.

### Concurrency Scaling

Concurrency Scaling adds transient capacity for queue pressure on provisioned clusters. It is the usual
first answer to queueing, ahead of resizing.

Three constraints that decide whether it will actually help:

- **It does not support queries on interleaved-sorted tables.** A cluster with interleaved keys on its
  large tables pays for Concurrency Scaling and does not get it where it matters.
- **A cluster above 32 nodes that classic-resizes to `rg.12xlarge` loses it.** Elastic resize and
  snapshot-restore retain it. Freshly created `rg.12xlarge` clusters above 32 nodes do not support it.
- **It bills beyond the accrued free credits.** Set a usage limit with `breach-action: log`, not
  `disable` — `disable` silently removes burst capacity mid-period, which is a performance incident
  dressed as a cost control.

## Tradeoffs

| Choice | What it buys | What it costs |
|---|---|---|
| Auto WLM | Adaptive allocation, no tuning | Less predictable isolation between groups |
| Manual WLM | Guaranteed isolation | Requires knowing memory profiles; wrong values cause spill |
| More queues | Finer separation | Each queue holds memory whether used or not |
| Higher queue concurrency | More queries run at once | Less memory each, so more spill |
| Query priorities | Business-aligned ordering | Low-priority work can wait a long time |
| `abort` rules | Runaway protection | Legitimately long queries get killed |
| Concurrency Scaling | Absorbs spikes without resizing | Charges beyond free credits; no help on interleaved tables |

## Common mistakes

**Manual WLM with high concurrency and a small memory share.** Symptom: most queries spill to disk;
adding nodes helps less than expected. Memory per slot is the share divided by the concurrency.

**Too many queues.** Symptom: several queues idle while one is saturated. Each queue reserves memory
whether or not it is used.

**Leaving WLM at `engine-default` on a production cluster.** Symptom: a single queue with low
concurrency, everything queueing behind everything else. Nobody chose this — it is the absence of a
decision, and it is worth distinguishing from a deliberate configuration.

**Writing `abort` rules before observing the workload.** Symptom: the month-end batch dies every month.

**Enabling Concurrency Scaling on a cluster whose large tables are interleaved-sorted.** Symptom: paying
for it, still queueing.

**Setting a Concurrency Scaling usage limit to `disable`.** Symptom: performance falls off a cliff
mid-month with no configuration change.

**Porting a provisioned WLM design to serverless.** It will not apply. See the fork below.

## Verifying the choice

| What to check | Where |
|---|---|
| Queue time as a share of elapsed | `SYS_QUERY_HISTORY` — via `redshift-operation-review`'s query performance area |
| Whether queries are spilling | `SYS_QUERY_DETAIL` |
| Which queue a query landed in, and its wait | `redshift-query-tuning` for a named query |
| Concurrency Scaling usage against credits | `describe-usage-limits` plus Cost Explorer — `redshift-cost-intelligence` |
| Whether the configuration is deliberate | The parameter's `Source`: `user` or `engine-default` |

All of these need `SYS:MONITOR` on the connecting identity, or the numbers describe one user rather than
the warehouse.

`SYS_*` views work on all three tiers, so WLM outcomes are measurable even on Multi-AZ.

## Serverless versus provisioned

**This is a hard fork, not a variation.** Serverless does **not** accept these WLM configuration keys:

`max_execution_time`, `short_query_queue`, `auto_wlm`, `concurrency_scaling`, `priority`, `queue_type`,
`query_concurrency`, `memory_percent_to_use`, `user_group`, `user_group_wild_card`

The `hop` and `change_query_priority` **actions** are also unsupported, and **queue priorities are
provisioned-only**. Serverless manages scaling and resource allocation automatically.

So for serverless, the design surface is:

| Knob | Decision |
|---|---|
| `baseCapacity` (RPU) | The floor. Higher means faster cold queries and more cost at idle-ish load |
| `maxCapacity` (RPU) | The ceiling. Unset means uncapped scaling, which is a cost exposure. Set it, and accept that queries may queue above it |
| Query monitoring rules | Supported in the workgroup config, for runaway protection |
| Usage limits | Supported, and the main cost guardrail |

**Do not tell a serverless customer to configure Manual WLM**, and do not report its absence as a gap.
There is nothing to configure.

## Reference links

- [Setting query queues (serverless)](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-workgroup-query-queues.html) — the ten WLM configuration keys unsupported on serverless, the unsupported `hop` and `change_query_priority` actions, provisioned-only queue priorities, and automatic scaling and resource allocation
- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) — Concurrency Scaling eligibility above 32 nodes on `rg.12xlarge` and its dependence on the resize path
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — Concurrency Scaling does not support queries on interleaved-sorted tables; interleaved keys convert to compound on a DC2.large to RA3.large resize
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_QUERY_HISTORY` and `SYS_QUERY_DETAIL` for measuring queue time and spill on both shapes
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `SYS_*` views only, which still covers WLM outcome measurement
- [DescribeClusterParameters](https://docs.aws.amazon.com/redshift/latest/APIReference/API_DescribeClusterParameters.html) — the `Source` field distinguishing a deliberate configuration from `engine-default`
