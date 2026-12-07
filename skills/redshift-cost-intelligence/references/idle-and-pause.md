# Dimension: Idle and pause

## What this dimension measures

**Whether the cluster is billing while doing nothing.** Idle hours, pause and resume opportunity, and
whether a scheduled pause already exists.

The clearest waste in the skill: a provisioned cluster bills for every hour it exists, whether or not
a query runs. It is also the dimension with the most shape-dependent constraints, and getting those
wrong produces a recommendation the customer cannot act on.

## The constraints that decide whether this dimension applies at all

Check these **before** calculating anything.

| Shape | Pause available |
|---|---|
| Provisioned, single-AZ | **yes** |
| Provisioned, **Multi-AZ** | **no — a Multi-AZ deployment cannot be paused or resumed** |
| Serverless | **not applicable** — serverless does not bill idle compute |

For a Multi-AZ target, this dimension is `null` with a reason. For serverless, it is `null` with a
reason. **Do not score an opportunity that the shape forbids** — that is a recommendation the customer
cannot take, and it costs the report credibility.

**Storage still bills while paused.** A paused RA3 or RG cluster continues to pay for managed storage.
Every saving figure here is a **compute** saving, and saying so is part of the figure.

## Data collection

### Step 1 — confirm the shape permits it

```
CLI:
  aws redshift describe-clusters --cluster-identifier <id> \
    --profile <p> --region <r> \
    --query 'Clusters[0].{MultiAZ:MultiAZ,NodeType:NodeType,Nodes:NumberOfNodes,Status:ClusterStatus}'
```

### Step 2 — existing scheduled actions

```
CLI:
  aws redshift describe-scheduled-actions --profile <p> --region <r> \
    --query 'ScheduledActions[].{Name:ScheduledActionName,Schedule:Schedule,
             State:State,Target:TargetAction}'
```

A pause schedule that already exists changes the finding from "no pause" to "pause exists, and here is
how well it matches the idle profile". Check before recommending.

### Step 3 — measure the idle profile

```sql
SELECT date_trunc('hour', start_time) AS hour_bucket,
       count(*)                       AS query_count
FROM sys_query_history
WHERE start_time > dateadd(day, -30, getdate())
GROUP BY 1 ORDER BY 1;
```

Hours absent from this result had no queries. Enumerate them by day-of-week and hour-of-day, because a
pause schedule is expressed that way.

**This requires `SYS:MONITOR`.** Without it, the result covers only the connecting identity's queries,
and hours will look idle that were not. An idle-hour count derived without `SYS:MONITOR` is **not a
finding** — it is UNKNOWN, and acting on it would pause a cluster other people are using.

Corroborate with CloudWatch `DatabaseConnections`: a cluster with open connections and no queries is
idle for billing purposes but has clients attached, and pausing it drops them.

### Step 4 — check that idle is not retention

If the observation window is shorter than expected, or the earliest `SYS_*` timestamp is recent, apparent
idleness may be missing history rather than absent work:

```sql
SELECT min(start_time) AS earliest, max(start_time) AS latest FROM sys_query_history;
```

Report the earliest timestamp with the idle count.

## Waste calculation

Show every step.

```
Shape:    provisioned single-AZ, 2 x ra3.4xlarge — pause is available
Price:    $3.26 /node/hour, us-east-1 on-demand, Pricing API, read 2026-08-19
Monthly:  2 x $3.26 x 730 = $4,759

Idle:     Zero queries Sat 00:00 - Sun 23:59 across all 4 weekends observed
          plus weeknights 22:00-06:00 across 20 of 22 weeknights
Hours:    weekends 4 x 48 = 192 h; weeknights 20 x 8 = 160 h; total 352 h/month

Compute saving: 2 nodes x $3.26 x 352 h = $2,295 /month
Storage:  continues to bill while paused — not included above
Net:      $2,295 /month compute only
```

Then state the caveats that make it actionable rather than theoretical:

- **Resume takes time.** A cluster resumed at 06:00 is not immediately warm; the first queries
  compile. If a 06:05 report matters, schedule the resume earlier.
- **Two idle weeknights out of 22 had activity.** A blanket weeknight pause would have failed those
  two. Either exclude them or accept the failure mode explicitly.
- **Automated snapshots do not run while paused.** The recovery position ages during the pause window.

## Scoring

**Counting unit: one finding per pausable window pattern**, not per idle hour. "Weekends idle" and
"weeknights idle" are two findings; 352 idle hours is not 352 findings.

**Scoring home:** this dimension owns **idle time**. It does not own:

- **the shape of compute while running** — [`compute-rightsizing.md`](compute-rightsizing.md)
- **discount coverage** — [`purchase-options.md`](purchase-options.md)

The interaction with purchase-options is the one to get right: **a Reserved Node bills whether the
cluster is paused or not.** So pause savings and Reserved Node savings are **mutually exclusive** for
the same hours. If the cluster is Reserved, the pause saving for covered hours is **zero** — say so
rather than reporting a saving the customer will not see on the invoice.

Deduction cap: **15**.

| Condition | Deduction |
|---|---|
| Pausable shape, a material idle window, no pause schedule, no Reserved coverage | 10 |
| Same, but Reserved coverage makes the saving zero | 2, and report the saving as $0 with the reason |
| A pause schedule exists but misses a material idle window | 5 |
| Idle profile unmeasurable (`SYS:MONITOR` absent) | 3, and mark UNKNOWN |
| Multi-AZ or serverless | **0** — `null` with a reason; the shape forbids it |

## Remediation

All customer-run. **Pausing a cluster drops all connections.** That is the blast radius and it belongs
on every recommendation here.

**Create a pause schedule.**

```bash
aws redshift create-scheduled-action \
  --scheduled-action-name pause-weeknights \
  --target-action '{"PauseCluster":{"ClusterIdentifier":"<id>"}}' \
  --schedule "cron(0 22 ? * MON-FRI *)" \
  --iam-role <scheduler-role-arn> \
  --profile <p> --region <r>
```

**Create the matching resume schedule.** A pause without a resume is an outage, not a saving — always
recommend them as a pair, and put the resume earlier than the first expected query to allow for warm-up.

```bash
aws redshift create-scheduled-action \
  --scheduled-action-name resume-weekdays \
  --target-action '{"ResumeCluster":{"ClusterIdentifier":"<id>"}}' \
  --schedule "cron(0 5 ? * MON-FRI *)" \
  --iam-role <scheduler-role-arn> \
  --profile <p> --region <r>
```

**Consider serverless instead** when the workload is genuinely intermittent — it removes the scheduling
problem because idle is not billed. Whether the move is reachable is `redshift-migration-check`'s
question; cite it rather than asserting the move is easy.

The scheduler needs an IAM role. **Never propose an IAM user or access key for it.**

## Edge cases

- **Multi-AZ cannot be paused.** The single most important constraint in this dimension.
- **Serverless does not bill idle compute.** There is no pause opportunity to find.
- **Storage bills while paused.** Every figure here is compute-only.
- **`SYS:MONITOR` absent means the idle profile is one user's.** Do not recommend a pause on it.
- **Open connections with no queries** still break on pause. Check `DatabaseConnections`.
- **Automated snapshots do not run while paused**, so the recovery position ages. Cross-reference
  `redshift-operation-review`'s availability area rather than rating it here.
- **A paused cluster cannot be resized**, and resume-then-resize is two operations. Relevant when a
  migration and a pause schedule are both being planned.
- **Reserved Nodes bill through a pause.** Zero saving on covered hours.

## Reference links

- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — a Multi-AZ deployment cannot be paused or resumed
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — scheduling resize actions with `create-scheduled-action`, and the `CreateScheduledAction` API
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_QUERY_HISTORY` for the idle profile; `SYS_SERVERLESS_USAGE` is serverless-only
- [Monitoring Amazon Redshift using CloudWatch metrics](https://docs.aws.amazon.com/redshift/latest/mgmt/metrics-listing.html) — `DatabaseConnections` for corroborating idleness
- [Amazon Redshift DC2 migration approach with a customer case study](https://aws.amazon.com/blogs/big-data/amazon-redshift-dc2-migration-approach-with-a-customer-case-study/) — provisioned clusters can be optimized by scheduling pause and resume; serverless bills per use
