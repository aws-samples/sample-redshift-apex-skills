# Dimension: Purchase options

## What this dimension measures

**Whether the compute the customer keeps running is bought at the right price.** Reserved Node
coverage, term and payment option, expiry exposure, and over-commitment.

This dimension produces the **largest commitment** in the whole skill. A Reserved Node is a **1- or
3-year non-refundable financial commitment**, and that fact belongs in every recommendation here, not
in a footnote.

## Data collection

### Step 1 — existing Reserved Nodes

```
CLI:
  aws redshift describe-reserved-nodes --profile <p> --region <r> \
    --query 'ReservedNodes[].{Id:ReservedNodeId,NodeType:NodeType,
             Count:NodeCount,State:State,Start:StartTime,
             Duration:Duration,OfferingType:OfferingType,
             Fixed:FixedPrice,Usage:UsagePrice}'
```

`State` matters as much as existence: `payment-pending` and `retired` are not active coverage.

Compute the expiry date from `StartTime` plus `Duration`. **A Reserved Node expiring inside 90 days is
a finding in its own right** — the customer will silently return to on-demand pricing, and the first
they hear of it is the invoice.

### Step 2 — the running shape it must cover

Reserved Nodes are matched by **node type**, and coverage is per node. A reservation for
`ra3.4xlarge` does nothing for an `ra3.16xlarge` cluster.

Read the current shape from `redshift-recon`'s `inventory` module rather than re-querying.

### Step 3 — measured spend and coverage

```
CLI:
  aws ce get-cost-and-usage --time-period Start=<YYYY-MM-DD>,End=<YYYY-MM-DD> \
    --granularity MONTHLY --metrics UnblendedCost \
    --filter '{"Dimensions":{"Key":"SERVICE","Values":["Amazon Redshift"]}}' \
    --group-by Type=DIMENSION,Key=USAGE_TYPE \
    --profile <p> --region us-east-1
```

Cost Explorer is a **global** endpoint — use `us-east-1` regardless of the cluster's Region. Passing
the cluster's Region returns nothing, which looks like zero spend.

Reserved-covered hours and on-demand hours appear as different usage types. That split is the coverage
measurement, and it is **measured** rather than modelled — prefer it over inferring coverage from
`describe-reserved-nodes` alone.

### Step 4 — available offerings, priced at runtime

```
CLI:
  aws redshift describe-reserved-node-offerings --profile <p> --region <r> \
    --query 'ReservedNodeOfferings[?NodeType==`<type>`].{Id:ReservedNodeOfferingId,
             Duration:Duration,Fixed:FixedPrice,Usage:UsagePrice,
             OfferingType:OfferingType}'
```

**Never hardcode a Reserved Node price.** Read the offering at runtime and state the date.

## Waste calculation

Show every step, and be explicit about which shape is being priced.

```
Running:   2 x ra3.4xlarge, single-AZ
On-demand: $3.26 /node/hour, us-east-1, Pricing API, read 2026-08-19
           2 x $3.26 x 730 = $4,759 /month  = $57,108 /year

Reserved 1-year, no upfront, from describe-reserved-node-offerings, read 2026-08-19:
           $2.09 /node/hour
           2 x $2.09 x 730 = $3,051 /month  = $36,612 /year

Delta:     $1,708 /month  = $20,496 /year   (35.9%)
Commitment: 1 year, non-refundable

Coverage today: 0 of 2 nodes reserved (from Cost Explorer usage-type split)
```

**Prices above are illustrative placeholders.** Read the real values at runtime and state Region,
purchase model, source, and date as
[`reporting-conventions.md`](reporting-conventions.md) requires.

### Order of operations, which is where this dimension goes wrong

**Right-size first, then reserve.** Reserving two nodes and then discovering one is enough leaves the
customer paying for a year of a node they do not run.

So the correct sequence in the report is:

1. [`compute-rightsizing.md`](compute-rightsizing.md) establishes the shape that should run, priced at
   **on-demand** rates.
2. This dimension prices the discount on **that** shape, not the current one.

If right-sizing recommends going from 2 nodes to 1, the Reserved Node recommendation is for **1** node.
Pricing a reservation for the oversized shape double-counts the saving and commits the customer to the
waste for a year.

State the dependency in the finding: *"contingent on the right-sizing in finding 1."*

## Scoring

**Counting unit: one finding per coverage gap, per node type.** Not per node. Two uncovered
`ra3.4xlarge` nodes are **one** finding.

**Scoring home:** this dimension owns **the price paid for compute that runs**. It does not own:

- **how much compute should run** — [`compute-rightsizing.md`](compute-rightsizing.md)
- **hours where nothing should run** — [`idle-and-pause.md`](idle-and-pause.md)

The interaction with idle-and-pause is mutually exclusive and must be stated: **a Reserved Node bills
through a pause.** Reserved coverage and pause savings cannot both be claimed for the same hours. For a
cluster with a large idle window, pausing may be worth more than reserving — compare them and
recommend one, rather than reporting both savings additively.

Deduction cap: **20**.

| Condition | Deduction |
|---|---|
| Steady 24x7 workload, zero Reserved coverage, right-sized shape stable | 12 |
| Partial coverage well below the steady-state node count | 6 |
| Reserved Node expiring within 90 days, unacknowledged | 5 |
| Reserved coverage **exceeding** the running node count | 5 — paying for nodes that do not exist |
| Reserved node type no longer matching the running node type | 5 |
| Coverage unmeasurable (Cost Explorer and CUR denied) | 4, and mark UNKNOWN |
| Workload is intermittent, so reserving is not indicated | **0** — not a finding |

## Remediation

All customer-run, and this section's blast radius is **financial rather than operational**.

**Purchase a Reserved Node.** State the term, the payment option, and that it is **non-refundable**.

```bash
aws redshift purchase-reserved-node-offering \
  --reserved-node-offering-id <offering-id> \
  --node-count <n> --profile <p> --region <r>
```

Three things to state before recommending it:

- **The term.** 1 year or 3 years. A 3-year reservation on a warehouse the customer plans to migrate off
  is a bad trade even at a better rate.
- **Whether a migration is planned.** A DC2-to-RG or provisioned-to-serverless move inside the term
  strands the reservation. Check `redshift-migration-check`'s findings first — this is the single most
  common way a cost recommendation becomes a loss.
- **The payment option.** No upfront, partial upfront, and all upfront trade cash flow for rate.
  Present the options; the choice is the customer's finance decision, not a technical one.

**Upgrade a DC2 reservation to RG or RA3.** Reserved nodes can be upgraded when restoring from a
snapshot or performing an elastic resize, and the console guides it. Worth surfacing when the customer
holds DC2 reservations and is planning to move.

**Acknowledge an upcoming expiry** and decide deliberately whether to renew, rather than discovering it
on an invoice.

**Do nothing** is a legitimate recommendation. For an intermittent workload, or one where a migration is
planned inside the term, on-demand is correct. Say so explicitly rather than leaving the dimension
looking unaddressed.

## Edge cases

- **Reserved Nodes are node-type-specific.** A reservation stranded by a node type change is waste, not
  coverage.
- **A migration inside the term strands the reservation.** Always check migration plans first.
- **Reserved Nodes bill through a pause.** Mutually exclusive with pause savings for covered hours.
- **Serverless has no Reserved Nodes.** For a serverless target this dimension is `null` with a reason —
  do not report "no Reserved coverage" as a finding on serverless.
- **Cost Explorer needs `us-east-1`.** Wrong Region returns nothing, which reads as zero spend.
- **Coverage exceeding the running count** is real waste and easy to miss, because the usual direction of
  this dimension is under-coverage.
- **`payment-pending` is not active coverage.** Read `State`.
- **Multi-AZ pricing differs from single-AZ**, and Multi-AZ requires two or more nodes per Availability
  Zone. Do not price a reservation against a node count Multi-AZ cannot run.

## Reference links

- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — reserved nodes can be upgraded to RG or RA3 reserved nodes when restoring from a snapshot or performing an elastic resize
- [Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-clusters.html) — node type details and node ranges, which constrain the shape a reservation must match
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — Multi-AZ requires two or more nodes per Availability Zone and cannot be paused
- [Amazon Redshift DC2 migration approach with a customer case study](https://aws.amazon.com/blogs/big-data/amazon-redshift-dc2-migration-approach-with-a-customer-case-study/) — provisioned clusters can be optimized with Reserved Instances or by scheduling pause and resume; serverless is pay-per-use with no reservations
- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) — RA3 to RG migration prerequisites, relevant when a reservation would span a planned migration
