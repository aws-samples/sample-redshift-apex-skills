# Area: Workload management

## What this area settles

**Whether concurrent work is allocated deliberately.** WLM mode, queue definitions, query
monitoring rules, Concurrency Scaling, and usage limits.

This area rates the **configuration**. Whether the configuration is producing queue pressure is
[`query-performance.md`](query-performance.md)'s measurement. Rate the config here, cite the
outcome there, and do not produce two ratings on the same problem.

Needs SQL: **no** for configuration. Tier required: **any**.

## Detection

### Step 1 — read the WLM configuration verbatim

```
CLI:
  aws redshift describe-cluster-parameters --parameter-group-name <pg> \
    --profile <p> --region <r> \
    --query 'Parameters[?ParameterName==`wlm_json_configuration`].{Value:ParameterValue,Source:Source}'
```

**Report `Source`.** `engine-default` means nobody chose this configuration; `user` means someone
did. A default that happens to be wrong is a different finding from a deliberate choice that is
wrong, and the recommendation differs accordingly.

Parse and report: queue count, Auto or Manual WLM, per-queue concurrency and memory percentages,
user and query group assignments, query monitoring rules, and Concurrency Scaling per queue.

Keep the raw JSON in Evidence. A misread queue definition is a silent error, and the raw value lets
the reader check your reading.

### Step 2 — distinguish Auto WLM from Manual WLM

Auto WLM lets Redshift manage concurrency and memory. Manual WLM fixes slots and memory
percentages per queue.

Auto WLM is not automatically GREEN and Manual WLM is not automatically AMBER. What matters:

- Manual WLM with memory percentages that do not sum sensibly, or with a queue at very high
  concurrency and a small memory share, causes spill by construction.
- Auto WLM with query priorities set is the normal modern posture.
- Manual WLM tuned deliberately for a known, stable workload is a legitimate choice — rate the
  tuning, not the mode.

### Step 3 — query monitoring rules

Query monitoring rules abort or log queries that exceed a metric threshold. Report each rule's
predicate and action.

The `hop` action moves a query to another queue. `abort` kills it. `log` records it. A rule with
`abort` is a deliberate source of query failures — [`query-performance.md`](query-performance.md)
must not rate those aborts as a defect. Cross-reference so the two areas agree.

### Step 4 — Concurrency Scaling

Read whether Concurrency Scaling is enabled per queue. It absorbs concurrency spikes on provisioned
clusters and is the usual first answer to queue pressure.

The eligibility trap: **a cluster above 32 nodes that classic-resizes to `rg.12xlarge` loses
Concurrency Scaling.** Elastic resize and snapshot-restore retain it, and freshly created
`rg.12xlarge` clusters above 32 nodes do not support it. If a migration is planned, note that the
burst headroom goes with it and cite `redshift-migration-check`.

Concurrency Scaling also does not support queries on tables with **interleaved sort keys**. A
cluster with Concurrency Scaling enabled and interleaved-sorted large tables is not getting it where
it matters — cross-reference [`table-design.md`](table-design.md).

### Step 5 — usage limits

```
CLI (provisioned):
  aws redshift describe-usage-limits --cluster-identifier <id> \
    --profile <p> --region <r>
CLI (serverless):
  aws redshift-serverless list-usage-limits \
    --resource-arn <workgroup-arn> --profile <p> --region <r>
```

Report the feature, limit type, amount, period, and **breach action**. `log` and `disable` behave
completely differently: one records, one stops the feature. A Concurrency Scaling usage limit with
`disable` silently removes the burst capacity mid-month.

### Step 6 — serverless has a different model entirely

Serverless does **not** accept these WLM configuration keys: `max_execution_time`,
`short_query_queue`, `auto_wlm`, `concurrency_scaling`, `priority`, `queue_type`,
`query_concurrency`, `memory_percent_to_use`, `user_group`, `user_group_wild_card`. The `hop` and
`change_query_priority` **actions** are unsupported, and **queue priorities are provisioned-only**.

Serverless manages scaling and resource allocation automatically. For a serverless target, rate:

- base capacity and max capacity RPU
- whether query monitoring rules are defined in the workgroup config
- usage limits

**Do not report "Manual WLM not configured" as a finding on serverless.** There is nothing to
configure. Rating an absent capability as a gap is a false RED.

## Rating criteria

| Observation | Rating | Why |
|---|---|---|
| Auto WLM with priorities set, Concurrency Scaling on where needed, `Source: user` | GREEN | Deliberate and modern |
| Manual WLM tuned for a stable known workload, memory shares coherent | GREEN | A legitimate deliberate choice |
| `wlm_json_configuration` at `engine-default` on a production cluster | AMBER | Nobody chose it; likely a single default queue |
| Manual WLM with a high-concurrency queue holding a small memory share | RED | Causes spill by construction |
| Manual WLM memory percentages leaving a large unallocated remainder | AMBER | Memory is being wasted or implicitly assigned |
| No query monitoring rules on a cluster with a history of runaway queries | AMBER | Nothing stops a bad query |
| Concurrency Scaling off while queue time exceeds 15% of elapsed | RED | The available remedy is unused |
| Concurrency Scaling on, but large tables use interleaved sort keys | AMBER | Not effective where it is needed |
| Usage limit on Concurrency Scaling with `breach-action: disable` | AMBER | Burst capacity vanishes mid-period |
| Serverless with `maxCapacity` unset | AMBER | Uncapped scaling; a cost exposure for `redshift-cost-intelligence` to quantify |
| `describe-cluster-parameters` denied | **UNKNOWN** | Not GREEN |
| `wlm_json_configuration` present but unparseable | **UNKNOWN** | Report the raw value; do not guess its meaning |

## Recommendations for RED and AMBER

All customer-run. Parameter group changes may require a cluster reboot to take effect — state that.

**Move to Auto WLM** when Manual queues starve each other.

```bash
aws redshift modify-cluster-parameter-group \
  --parameter-group-name <pg> \
  --parameters ParameterName=wlm_json_configuration,ParameterValue='<json>' \
  --profile <p> --region <r>
```

**Enable Concurrency Scaling** on the queues that queue. Concurrency Scaling incurs charges beyond
the free credits — say so; the customer is choosing to spend.

**Add a query monitoring rule** with `abort` for genuinely runaway queries, and coordinate with
[`query-performance.md`](query-performance.md) so the resulting aborts are not later rated as a
defect.

**Set `maxCapacity`** on a serverless workgroup to bound scaling. This can cause queries to queue
when demand exceeds the cap — state the tradeoff rather than presenting it as free.

```bash
aws redshift-serverless update-workgroup --workgroup-name <name> \
  --max-capacity <rpu> --profile <p> --region <r>
```

## Edge cases

- **Serverless is not a WLM target.** Do not port provisioned recommendations to it.
- **An unattached custom parameter group** is not in effect. Rate the attached one.
- **`engine-default` on a development cluster** is fine. Weigh it against the environment, and use
  tags or the customer's statement rather than inferring from the cluster name.
- **Query monitoring rule aborts are intentional.** They must not be double-counted as a
  performance defect.
- **Interleaved sort keys and Concurrency Scaling.** A DC2.large to RA3.large resize converts
  interleaved to compound automatically, which is what enables Concurrency Scaling. Recreating
  interleaved keys afterwards forfeits it.
- **This area needs no system views**, so it rates identically on all three tiers including
  `sys-strict`. Only the cross-reference to measured queue time is constrained there.

## Findings output

| # | Area | Finding | Rating | Recommendation |
|---|------|---------|--------|----------------|
| 1 | Workload management | `wlm_json_configuration` at `engine-default`; one queue, concurrency 5 | AMBER | Define queues deliberately, or move to Auto WLM with priorities |
| 2 | Workload management | Concurrency Scaling off while measured queue time is 18% of elapsed | RED | Enable it on the default queue; note the per-second charges beyond free credits |
| 3 | Workload management | Usage limit on Concurrency Scaling with `breach-action: disable` at 10 hours/month | AMBER | Change to `log`, or raise the limit deliberately |
| 4 | Workload management | Serverless workgroup has `maxCapacity` unset | AMBER | Set a cap; queries may queue above it |

## Reference links

- [Setting query queues (serverless)](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-workgroup-query-queues.html) — the ten WLM configuration keys unsupported on serverless, unsupported `hop` and `change_query_priority` actions, provisioned-only queue priorities, automatic scaling
- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) — Concurrency Scaling eligibility above 32 nodes on `rg.12xlarge` and its dependence on the resize path
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — interleaved to compound sort key conversion on DC2.large to RA3.large, and Concurrency Scaling's lack of support for interleaved-sorted tables
- [DescribeClusterParameters](https://docs.aws.amazon.com/redshift/latest/APIReference/API_DescribeClusterParameters.html) — the `Source` field distinguishing `user` from `engine-default`
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `SYS_*` only, which constrains the cross-reference to measured queue time
