---
name: redshift-cost-intelligence
description: Run a live Amazon Redshift cost efficiency assessment — analyze spend across 6 dimensions (compute right-sizing, purchase options, idle and pause, storage, data access and elasticity, observability cost), calculate a weighted 0-100 Cost Score, and produce a prioritized report with dollar-quantified findings and remediation commands. Use when someone asks "how much are we wasting on Redshift?", "run a cost audit", "is this cluster right-sized?", "what is our biggest cost driver?", "should we go serverless for cost?", or needs dollar-denominated findings for a FinOps review — even if they never say "cost score". Combines Cost Explorer or CUR, CloudWatch utilization, reserved node coverage, and system-view evidence. Read-only. Distinct from redshift-best-practices (advice, no live environment), redshift-operation-review (operational health), redshift-recon (inventory only), and redshift-migration-check, which scores whether a different shape is reachable rather than what today's shape wastes.
allowed-tools: Read, Grep, Glob
---

# Redshift Cost Intelligence

## Overview

Answer "how much are we wasting, and on what" in dollars, with each finding traceable to a
value that was actually read.

The failure mode this skill exists to prevent is the confident unfounded estimate. "You could
save 30%" with no arithmetic behind it is worse than no number at all, because it gets put in
a slide.

> Access Model: **read-only**. See [`../../rules/AGENTS.md`](../../rules/AGENTS.md).
> Reporting follows
> [`../redshift-operation-review/references/reporting-conventions.md`](../redshift-operation-review/references/reporting-conventions.md).

## When to use

- "How much are we wasting on Redshift?"
- "Run a cost audit on `analytics-prod`"
- "Is this cluster right-sized?"
- "What's driving our Redshift bill?"
- "Should we move to serverless to save money?"
- FinOps review input

**Do NOT use for:**

- "How should I optimize Redshift costs?" as a **design question with no live environment** —
  that is `redshift-best-practices`
- Operational health — `redshift-operation-review`
- Inventory with no verdict — `redshift-recon`
- "Can we actually get to RA3?" — `redshift-migration-check`. This skill quantifies what
  today's shape wastes; that one scores whether a different shape is reachable. Both may name
  RA3; only migration-check gates the move.
- One slow query — `redshift-query-tuning`. A slow query costs money, but tuning it is a
  performance engagement.

## Step 0 — Pre-flight

**Action 1 — Discover the target.** Multiple candidates, none named → **STOP** and ask.

**Action 2 — Establish deployment type.** The cost model differs fundamentally: provisioned
bills node-hours plus managed storage; serverless bills RPU-seconds plus storage. **STOP**
until settled.

**Action 3 — Establish the cost data source, and record which one you got.** In order of
preference:

1. **Cost Explorer / CUR** — actual billed cost. `confidence: high`.
2. **Public pricing × measured usage** — derived. `confidence: medium`.
3. **Public pricing × inferred usage** — estimated. `confidence: low`.

```
CLI fallback:
  aws ce get-cost-and-usage --time-period Start=<YYYY-MM-DD>,End=<YYYY-MM-DD> \
    --granularity MONTHLY --metrics UnblendedCost \
    --filter '{"Dimensions":{"Key":"SERVICE","Values":["Amazon Redshift"]}}' \
    --profile <p>
```

If Cost Explorer is unavailable, say so in the report and mark every dollar figure with its
confidence. **Do not present a derived figure as billed.**

**Action 4 — Establish the observation window.** Default 30 days. State it. A 7-day window
over a holiday tells you nothing about steady state; say so rather than extrapolating.

## Dimensions and weights

**Loading the reference file is mandatory, not advisory.** Read the row's file before assessing
the dimension. The verified API calls, SQL, and edge cases live there — a check run from memory
is how a command that does not exist reaches a customer report.

| Dimension | Weight | Assesses | Reference |
|---|---|---|---|
| Compute right-sizing | 25 | Node shape or RPU range vs measured utilization | [compute-rightsizing.md](references/compute-rightsizing.md) |
| Purchase options | 20 | Reserved node coverage, expiry, on-demand share | [purchase-options.md](references/purchase-options.md) |
| Idle and pause | 15 | Zero-activity windows, pause/resume opportunity | [idle-and-pause.md](references/idle-and-pause.md) |
| Storage | 15 | Snapshot retention and sprawl, managed storage, unused tables | [storage-costs.md](references/storage-costs.md) |
| Data access and elasticity | 15 | Spectrum scan volume, concurrency scaling usage vs credits, usage limits | [data-access-costs.md](references/data-access-costs.md) |
| Observability cost | 10 | Audit log and CloudWatch Logs volume and retention | [observability-costs.md](references/observability-costs.md) |

Score bands:

| Score | Rating |
|---|---|
| 90-100 | OPTIMIZED |
| 75-89 | GOOD |
| 60-74 | FAIR |
| 40-59 | NEEDS WORK |
| 0-39 | CRITICAL |

### How this scoring differs from `redshift-migration-check`

- **No hard-blocker override.** A cost problem does not stop the warehouse from running.
  Nothing caps the score.
- **A skipped dimension deducts zero** and its weight is redistributed proportionally across
  the dimensions that ran. Report which dimensions were skipped and why. A dimension you could
  not measure must not read as a dimension that passed.

## Severity is set by the money, mechanically

Severity comes from `monthly_waste` alone. **No manual override.**

| Monthly waste | Severity |
|---|---|
| > $500 | CRITICAL |
| $200 - $500 | HIGH |
| $50 - $200 | MEDIUM |
| < $50 | LOW |

**Confidence guard:** a finding with `confidence: low` **cannot exceed HIGH**, whatever the
estimate says. An estimate you are not sure of does not get to be the headline.

*Why mechanical:* severity assigned by judgement drifts between runs and between engineers,
and a customer comparing two reports notices. Money is the one dimension that is objective
here, so let it decide.

## Findings format

Every finding carries:

```yaml
id: <dimension>.<n>
title: <one line>
dimension: <name>
monthly_waste_usd: <number>          # derivable, with the arithmetic shown
confidence: high | medium | low
confidence_reason: <why>
severity: <derived from the table above, then the confidence guard>
evidence:
  - metric: <name>
    value: <value>
    source: <Cost Explorer | CloudWatch | system view | AWS API>
    window: <the period observed>
remediation:
  command: <exact command or SQL, customer-run>
  blast_radius: <what it costs to apply>
  reversible: <yes | no | partially>
```

**Show the arithmetic.** Not "$1,200/month wasted" but "4 × ra3.4xlarge at $X/node-hour × 730
hours = $Y; measured peak CPU 11% over 30 days; 2 nodes would carry the observed load = $Y/2
avoidable". `730` is `365 × 24 ÷ 12`.

**Recompute with current rates.** Do not hardcode a price. If you cannot obtain the current
rate, say so and drop to a qualitative finding.

## Output

`redshift-cost-intelligence-<target>-<YYYY-MM-DD>-<HHMM>.md`, converted with
`misc/tools/report_to_html.py` from the repo checkout. **Do NOT generate HTML manually.**
`allowed-tools` pre-approves only file reads (`Read`, `Grep`, `Glob`), so every `aws` call,
writing the report, and running the converter ask the user first. That prompt is intended.

Section order and all shared rules per the canonical
[reporting-conventions.md](../redshift-operation-review/references/reporting-conventions.md).
Add, after the Score Breakdown:

```
### Dimensions Not Assessed
| Dimension | Why | Weight redistributed |
```

## Rules

1. **Do NOT call any tools when this skill is first activated.** Wait for the user to ask.
2. **Do NOT hardcode or guess identifiers or prices.**
3. **Do NOT retry a failed command more than once.**
4. **Always read the dimension's reference file before assessing it.**
5. **Never execute a write.** No resize, no `modify-cluster`, no `create-usage-limit`, no
   `delete-cluster-snapshot`, no `pause-cluster`. Surface the commands.
6. **Never state a dollar figure without derivable arithmetic.** No exceptions.
7. **Severity is mechanical.** Derived from `monthly_waste_usd`, then clamped by the
   confidence guard. Do not override it.
8. **A skipped dimension deducts zero** and is reported as skipped.
9. **Use at least 120 second timeouts.** Cost Explorer is slow.
10. **Mask the account ID** if the report leaves the account.

## Gotchas

1. **Cost Explorer has its own latency.** Very recent days may be incomplete. State the window
   and exclude a partial trailing day rather than reporting a dip that is an artifact.
2. **Reserved node coverage is not a cluster property.** Reservations are account- and
   region-scoped and apply to matching node types. A cluster can look uncovered while the
   account is over-covered. Assess at the account level and say so.
3. **Concurrency scaling accrues free credits** — roughly one hour of credit per 24 hours the
   main cluster is in use. Usage inside the accrued credit is not waste. Compare usage against
   accrued credit before calling it a finding.
4. **Serverless has no pause.** It scales to zero when idle by design. Do not raise a
   pause/resume finding against a serverless workgroup.
5. **A paused provisioned cluster still bills for storage.** Pausing removes compute cost only.
6. **`max_rpu` unset means uncapped scaling.** That is a cost exposure worth a finding, but it
   is not itself waste — no money has been spent yet. Rate it on measured usage, not on the
   ceiling.
7. **Low CPU is not automatically over-provisioning.** A warehouse sized for a nightly batch
   window looks idle by day. Check the utilization *distribution* over the window, not the
   mean, before recommending a smaller shape.
8. **Snapshot storage cost depends on retention and change rate**, not snapshot count.
   Many snapshots of a static table cost little.
9. **Cluster-level CloudWatch metrics aggregate leader and compute nodes.** Use the `NodeID`
   dimension when sizing on CPU.
10. **A cheaper shape can cost more.** Under-sizing raises queue time and drives concurrency
    scaling spend. Any right-sizing finding must acknowledge that Redshift Test Drive is how
    the tradeoff gets measured.

## Surfaces

- **Claude/Kiro skill:** this file (`SKILL.md`)
