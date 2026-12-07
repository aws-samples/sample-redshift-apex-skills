# Reporting conventions — cost intelligence

**The canonical rules live in
[`../../redshift-operation-review/references/reporting-conventions.md`](../../redshift-operation-review/references/reporting-conventions.md).**
Read that file. Do not restate its rules here; duplicated rules drift.

This file adds only what is specific to a dollar-denominated report.

## Show the arithmetic or omit the number

This is the single most important rule in this skill. A fabricated cost figure in a customer
report is a trust failure that is expensive to walk back, and it is the failure this skill is
most prone to because dollar figures read as authoritative.

**Forbidden**, without exception:

- "roughly 30% cheaper"
- "significant savings"
- "about $500/month"
- "up to 2x better price-performance" — unless quoted from AWS documentation **with the URL**

**Required** — the inputs, the operation, and the result, inline:

> 2 x `ra3.4xlarge` at $3.26/node/hour on-demand, us-east-1, read from the Pricing API on
> 2026-08-19 = $4,758/month at 730 hours. Reserved 1-year no-upfront at $2.09/node/hour =
> $3,051/month. Delta **$1,707/month**.

If you cannot derive it, describe the finding qualitatively and name the data that would
quantify it. A qualitative finding with an honest gap is worth more than a number nobody can
reproduce.

## State the pricing basis every time

Every dollar figure carries four attributes or it is not usable:

| Attribute | Why |
|---|---|
| **Region** | Prices differ materially between Regions |
| **Purchase model** | On-demand, Reserved 1-year, Reserved 3-year, or serverless RPU-hour |
| **Date read** | Prices change; a figure without a date cannot be re-verified |
| **Source** | Cost Explorer, CUR, the Pricing API, or the customer's invoice |

Put these in the report header, not in a footnote.

**Never hardcode a price into a finding.** Read it at runtime. Any price appearing in this repo's
files is an illustrative placeholder and must be labelled as one.

## Monthly is the default unit

- Normalize to **monthly at 730 hours** and say so.
- Give the annual figure alongside it only for Reserved Node comparisons, where the commitment
  term is the point.
- Never mix units in one table.
- Round to whole dollars. Cents imply a precision the inputs do not have.

## Savings are ranges when the input is a range

Utilization varies. When the recommendation depends on a usage assumption, give the assumption
and the resulting range rather than a single number:

> At the observed 34% average utilization, downsizing to 1 node saves $2,379/month. If the
> month-end peak requires 2 nodes for 3 days, the saving is $2,144/month.

## Separate what is measured from what is modelled

Two different confidences, and the reader needs to see which is which:

- **Measured** — actual spend from Cost Explorer or CUR, actual utilization from CloudWatch,
  actual RPU-seconds from `SYS_SERVERLESS_USAGE`.
- **Modelled** — the cost of a configuration the customer does not run yet.

Label modelled figures **estimated** and state the assumption. Never present a model as an
observation.

## Score reconciliation is a hard gate

Following the pattern in
[`../../redshift-migration-check/references/report-generation.md`](../../redshift-migration-check/references/report-generation.md):

```
score_in_header == 100 - sum(Pts column in Master Finding List)
```

If the equality fails, you have a counting error — go back to the Finding List. **Do not write a
score you cannot reconcile.** State the counting unit and the scoring home for every finding so
the customer can audit it.

## Remediation carries its commitment

Cost remediation is unusual in that the risk is often financial rather than operational. State
it:

| Action | What it commits |
|---|---|
| Buy a Reserved Node | **1 or 3 years**, non-refundable. The largest commitment this skill will ever recommend. |
| Resize down | **Downtime**, and a re-resize if the sizing was wrong |
| Pause a cluster | Not available on **Multi-AZ**. Storage still bills while paused. |
| Cap serverless `maxCapacity` | Queries may queue or fail when demand exceeds the cap |
| Delete old snapshots | **Irreversible**, and it removes rollback positions |

Every one is customer-run. Never execute one.

## Do not double-count with sibling skills

This skill quantifies waste in the **current** shape. Route elsewhere and cite rather than
re-scoring:

- whether a different shape is reachable — `redshift-migration-check`
- operational health — `redshift-operation-review`
- inventory — `redshift-recon`

When a recommendation conflicts with an availability recommendation from operation-review, **name
the conflict.** A right-sizing that removes headroom the availability review asked for is a
tradeoff for the customer to make, not one to resolve silently.

## Report header

```markdown
# Redshift Cost Efficiency Assessment

DRAFT — for review. Validate every finding against your environment before acting.

| | |
|---|---|
| Target | <cluster-identifier or workgroup-name> |
| Deployment shape | <serverless / provisioned Multi-AZ / provisioned single-AZ> |
| Region | <region> |
| Pricing basis | <on-demand / reserved-1yr / RPU-hour>, read <YYYY-MM-DD> from <source> |
| Billing window analyzed | <YYYY-MM-DD to YYYY-MM-DD> |
| Current monthly spend | $<measured, from Cost Explorer or CUR> |
| Identified monthly waste | $<sum of quantified findings> |
| Assessment date | <YYYY-MM-DD HH:MM> |

## Cost Score: XX/100 — [RATING]
```

`Current monthly spend` is **measured**, never modelled. If Cost Explorer and CUR are both
unavailable, that field is UNKNOWN and every downstream dollar figure is a model — say so in the
header rather than filling it with an estimate.
