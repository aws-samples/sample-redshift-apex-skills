---
name: redshift-migration-check
description: Assess whether an Amazon Redshift environment is ready for a migration that is hard to reverse — DC2/DS2 to RA3 or RG node types, or provisioned to Redshift Serverless. Runs checks across 8 areas (target validity, resize path, capacity sizing, feature compatibility, deprecated features, data readiness, workload fit, operational prerequisites), calculates a 0-100 readiness score with a hard-blocker override, and produces a report with a prioritized plan and pre-filled AWS CLI commands. Use whenever someone asks "can we move this cluster to RA3?", "are we ready for serverless?", "what is blocking our migration?", "should we get off DC2?", or "is our target sizing right?" — even if they never say "readiness" or "score". Read-only — never resizes, restores, or modifies anything. Not for cost quantification (redshift-cost-intelligence), operational audits (redshift-operation-review), inventory (redshift-recon), or single-query diagnosis (redshift-query-tuning).
allowed-tools: Read, Grep, Glob
---

# Redshift Migration Readiness

## Overview

Redshift has no customer-driven version upgrade — patches land automatically in the
maintenance window. The migrations that *do* need a readiness decision are the ones that are
expensive or impossible to reverse:

| Migration | Why it needs a gate |
|---|---|
| **DC2 / DS2 → RA3 or RG** | Node-family change. The resize path depends on slice and node arithmetic, and sizing is not a 1:1 mapping. |
| **Provisioned → Serverless** | Capability differences. Some things that work on a provisioned cluster have no serverless equivalent. |

This skill scores readiness for one named migration and names what blocks it.

> Access Model: **read-only**.
> CAN — read-only AWS APIs, `SELECT` against system views, generate a report.
> CANNOT — resize, restore, snapshot, modify, or create anything. Every remediation and the
> migration itself are surfaced as commands for the customer to run.

## When to use

- "Can we move `analytics-prod` from DC2 to RA3?"
- "Are we ready for Serverless?"
- "What's blocking our RA3 migration?"
- "Is our target sizing right?"
- "Give me a go/no-go on this migration"

**Do NOT use for:**

- Quantifying waste in the current shape — `redshift-cost-intelligence`. Cost scores what you
  are wasting today; this skill scores whether a different shape is reachable. Both can name
  RA3; only this one gates the move.
- Operational posture across 10 areas — `redshift-operation-review`
- Inventory with no verdict — `redshift-recon`
- One slow query — `redshift-query-tuning`
- **Executing** the migration. This skill produces a plan; the customer runs it.

## Step 0 — Pre-flight

**Action 1 — Discover, and do not guess the target.**

```
CLI fallback:
  # DescribeClusters. The redshift service has no "list-clusters" operation; asking for one exits
  # 252 with "Invalid choice". Omit --cluster-identifier to get every cluster in the Region.
  aws redshift describe-clusters --profile <p> --region <r> \
    --query 'Clusters[].{Id:ClusterIdentifier,Status:ClusterStatus,Node:NodeType,Nodes:NumberOfNodes}'
  # Serverless does use list-*; the two services differ here.
  aws redshift-serverless list-workgroups --profile <p> --region <r>
```

- Zero found → **STOP.** Wrong profile or region.
- Multiple found, none named in the request → **STOP.** List them and ask. Do not select the
  first, newest, or largest.

**Action 2 — Establish the migration type.**

**STOP** if it is ambiguous. "Should we modernize?" does not name a migration. Ask:

> "Which move are you assessing — DC2/DS2 to RA3 or RG, or provisioned to Serverless?"

Do not assess both in one pass and do not pick one. The scoring categories differ.

**Action 3 — Validate cluster state.**

Read `ClusterStatus`. If it is not `available`:

- `creating` / `modifying` / `resizing` / `deleting` → **STOP.** The API will reject a resize.
  Report the status and say to re-run once it settles.
- `paused` → **STOP.** A paused cluster cannot be assessed for capacity or workload fit.
- Anything failed → **STOP.** Recovery precedes migration.

This is **hard blocker #1** and it stops the assessment rather than merely scoring it,
because a partial assessment of a cluster mid-transition is misleading.

**Action 4 — Validate permissions.**

Attempt, in order, and report exactly which IAM action is missing on failure:

```
aws redshift describe-clusters --cluster-identifier <id>
aws redshift describe-node-configuration-options --cluster-identifier <id> --action-type resize-cluster
aws redshift describe-orderable-cluster-options
```

On `AccessDenied`, **STOP and name the missing action**. Do not produce a partial score —
an unread category is not the same as a passing one.

**Action 5 — Establish the target shape.**

If the user named a target node type or RPU, use it. If not, **do not invent one.** Ask, and
offer the authoritative source rather than a guess:

```
aws redshift describe-node-configuration-options \
  --cluster-identifier <id> --action-type resize-cluster \
  --profile <p> --region <r>
```

This returns the node configurations Redshift itself considers valid for this cluster,
including node count and estimated disk utilization. It is the source of truth for what is
reachable — prefer it over any sizing table.

**Action 6 — Confirm the target node type exists in this region.**

```
aws redshift describe-orderable-cluster-options --node-type <target> --profile <p> --region <r>
```

Empty result → **hard blocker.** The node type is not orderable in this region.

## Assessment areas

**Loading the reference file is mandatory, not advisory.** Read the row's file before running
its checks. The verified API calls, SQL, and edge cases live there — a check run from memory is
how a command that does not exist reaches a customer report.

| # | Area | Reference |
|---|---|---|
| 1 | Target validity — node type orderable, region, quota | [target-validity.md](references/target-validity.md) |
| 2 | Resize path — elastic vs snapshot-restore vs classic | [resize-path.md](references/resize-path.md) |
| 3 | Capacity sizing — storage, compute, RPU | [capacity-sizing.md](references/capacity-sizing.md) |
| 4 | Feature compatibility — what has no equivalent on the target | [feature-compatibility.md](references/feature-compatibility.md) |
| 5 | Deprecated features — things ending regardless of the migration | [deprecated-features.md](references/deprecated-features.md) |
| 6 | Table and data readiness — design, skew, unsupported constructs | [data-readiness.md](references/data-readiness.md) |
| 7 | Workload fit — concurrency, WLM, elasticity profile | [workload-fit.md](references/workload-fit.md) |
| 8 | Operational prerequisites — snapshots, IaC, endpoints, validation plan | [operational-prereqs.md](references/operational-prereqs.md) |

## Readiness score

100 points, with per-category deduction caps, then a hard-blocker override.

| Category | Max deduction | Rationale |
|---|---|---|
| Feature compatibility | 25 | A missing capability breaks the workload after a one-way move |
| Capacity sizing | 20 | Wrong sizing means a second migration |
| Resize path | 15 | Determines downtime and whether the easy path is even available |
| Data readiness | 15 | Fixable before the move, but must be fixed |
| Deprecated features | 10 | Real deadline, independent of this migration |
| Workload fit | 10 | Price-performance risk rather than a blocker |
| Operational prerequisites | 5 | Process gaps, cheap to close |

**Hard blocker override applies after the arithmetic**: `score = min(score, 59)`.

| Score | Rating | Meaning |
|---|---|---|
| 90-100 | READY | Proceed with the standard plan |
| 80-89 | GOOD | Minor items, proceed with care |
| 70-79 | FAIR | Several items to close first |
| 60-69 | RISKY | Not recommended yet |
| 0-59 | NOT READY | Blockers must be resolved |

The full deterministic algorithm, the exhaustive hard-blocker list, and the report template
are in [references/report-generation.md](references/report-generation.md). **Read it before
producing any score.** `allowed-tools` pre-approves only file reads (`Read`, `Grep`, `Glob`),
so every `aws` call and writing the report ask the user first. That prompt is intended.

## Validation is part of the plan, not an afterthought

Every readiness report **MUST** recommend validating the target configuration in a
non-production environment before the production move, and **MUST** name **Redshift Test
Drive** as the tool for it. It replays a workload against candidate target configurations so
the price-performance comparison is measured rather than assumed.

A report that scores READY without a validation step is incomplete. Sizing guidance narrows
the candidates; only a replay confirms the choice.

## Rules

1. **Do NOT call any tools when this skill is first activated.** Wait for the user to ask.
2. **Do NOT hardcode or guess identifiers, target node types, or RPU values.** Discover or ask.
3. **Do NOT retry a failed command more than once.**
4. **Always read the area's reference file before running its checks.**
5. **Read `references/report-generation.md` before calculating a score.** The algorithm is
   deterministic; do not interpret it loosely.
6. **Never execute the migration or any part of it.** No `resize-cluster`,
   `restore-from-cluster-snapshot`, `modify-cluster`, `create-cluster-snapshot`.
7. **Never invent a sizing recommendation.** Use `describe-node-configuration-options`, or
   state that sizing is unresolved and name it as a gap.
8. **Never state a performance or cost delta you cannot derive** from a value read this
   session. Direct the customer to Test Drive for measured numbers.
9. **Use at least 120 second timeouts.**
10. **Mask the account ID** if the report leaves the account.

## Gotchas

1. **Elastic resize is not always available.** A mismatch between slice count and node count
   makes it unavailable, and the fallback is snapshot-restore or classic resize — a
   materially different downtime profile. Determine the available path from
   `describe-node-configuration-options`; do not assume elastic.
2. **RA3 → RG has a patch-version prerequisite; DC2 → RG does not.** Migrating an existing RA3
   cluster to `rg.xlarge` or `rg.4xlarge` requires source patch `P201` or later, and to
   `rg.large` or `rg.12xlarge` requires `P202` or later. DC2 clusters can migrate to RG
   regardless of patch version. Check the source family before applying the check.
3. **vCPU and memory can go down while performance goes up.** RA3 separates compute from
   storage, so a headline reduction in vCPU or RAM against DC2 is not by itself a regression.
   Do not score it as one, and do not reassure that it is fine either — that is what Test
   Drive settles.
4. **Elastic resize changes the endpoint story.** The cluster endpoint is preserved on elastic
   resize; a snapshot-restore path creates a new cluster, so keeping the endpoint requires
   renaming. Applications pinned to a DNS name need a cutover step in the plan.
5. **Snapshot-restore is not a point-in-time move.** Data written after the snapshot must be
   copied over separately. If the workload writes continuously, the plan needs a freeze or a
   catch-up step.
6. **`STL_/STV_/SVL_/SVCS_` disappear on the target if it is serverless or Multi-AZ, and
   `SVV_` disappears too on Multi-AZ.** A Multi-AZ deployment supports `SYS_*` views only. Any
   monitoring query, dashboard, or runbook the customer depends on that reads those views
   will break. This is a feature-compatibility finding, not a footnote.
7. **Python UDFs end June 30, 2026**, with enforcement in phases. If the workload uses them,
   that is a deadline independent of the migration — surface it under deprecated features
   even when it does not block the move.
8. **Serverless audit logging only goes to CloudWatch.** A provisioned cluster shipping audit
   logs to S3 has no serverless equivalent for that destination.
9. **A single-node source has no elastic resize path.** Elastic resize does not support
   single-node clusters, so the move falls back to classic resize or snapshot-restore. Classic
   resize handles switching *to or from* a single-node cluster in either direction — do not
   claim it can only produce a multi-node target. Note the missing elastic path when the
   source is single-node.
10. **A namespace can exist without a workgroup.** When assessing an existing serverless
    target, do not treat a workgroup-less namespace as broken; it is a valid data-sharing
    configuration.

## Surfaces

- **Claude/Kiro skill:** this file (`SKILL.md`)
