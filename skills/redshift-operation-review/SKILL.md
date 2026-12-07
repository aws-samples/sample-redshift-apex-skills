---
name: redshift-operation-review
description: Run a structured operational excellence assessment against a live Amazon Redshift environment. Covers 10 areas — backup and DR, availability, table design, query performance, workload management, monitoring, maintenance, access and authorization, data integration, and infrastructure as code — and rates each finding GREEN, AMBER, RED, or UNKNOWN with prioritized recommendations. Activate for any request to audit, review, health-check, or score a cluster or serverless workgroup's operational posture, including reviews scoped to one area. Read-only — remediation is surfaced as commands for the customer to run. Owns the canonical reporting conventions the other Redshift APEX skills reference. Not for migration readiness (redshift-migration-check), cost quantification (redshift-cost-intelligence), fact-only inventory (redshift-recon), single-query diagnosis (redshift-query-tuning), or compliance-framed hardening (redshift-security).
allowed-tools: Read, Grep, Glob
---

# Redshift Operational Review

## Overview

Assess whether a Redshift environment is operationally healthy, across 10 areas, and hand the
customer a rated report with prioritized fixes.

Ratings are deliberately **not** a 0-100 score. Operational health is a set of independent
properties, and collapsing them into one number hides which one is broken. Four values:

| Rating | Meaning |
|---|---|
| **GREEN** | Implemented and consistent |
| **AMBER** | Partially implemented, or inconsistent across objects |
| **RED** | Not implemented, or a material gap |
| **UNKNOWN** | Could not be determined |

> Access Model: **read-only**. See [`../../rules/AGENTS.md`](../../rules/AGENTS.md).

**This skill owns the canonical reporting conventions** in
[references/reporting-conventions.md](references/reporting-conventions.md). The other Redshift
APEX skills reference that file rather than restating it. Do not copy those rules into another
skill — duplicated rules drift.

## When to use

- "Audit our Redshift setup"
- "Run a health check on `analytics-prod`"
- "Are we following operational best practices?"
- "Review our backup and monitoring posture"
- A review scoped to one area ("just look at our WLM configuration")

**Do NOT use for:**

- "Can we move to RA3 or Serverless?" — `redshift-migration-check`
- "How much are we wasting?" — `redshift-cost-intelligence`
- "What are we running?" with no verdict — `redshift-recon`
- "Why is query 123456 slow?" — `redshift-query-tuning`. This skill judges whether the
  *environment* supports good performance; that skill diagnoses one query.
- "Are we PCI compliant?" / "Harden for an audit" — `redshift-security`. Security is one of
  the 10 areas here, assessed operationally. When the ask is compliance-framed, route there.

## Step 0 — Pre-flight

**Action 1 — Discover the target.** Do not guess. Multiple candidates and no name in the
request → **STOP** and ask.

**Action 2 — Establish deployment type and system-view tier.** **STOP** until settled.
Three tiers: provisioned Multi-AZ is `sys-strict` (`SYS_*` only — **`SVV_` is disabled too**),
serverless is `sys-only` (`SYS_*` plus a subset of `SVV_*`), and only single-AZ provisioned is
`full` with `STL_/STV_/SVL_/SVCS_`. On `sys-strict` the **table design** area loses its only
source (`SVV_TABLE_INFO`) and must be rated **UNKNOWN**, not GREEN.

**Action 3 — Establish what you can actually read.** Attempt one AWS API call and one SQL
call. Record which succeeded. **Every area you cannot read is UNKNOWN, not GREEN.**

**Action 4 — Note the visibility ceiling.** Without the `SYS:MONITOR` role, query history
shows only the connected user's rows. If it applies, every workload-derived rating carries
that caveat. Surface the grant; do not run it.

**Action 5 — Confirm scope.** Full review or a named subset of the 10 areas. A scoped review
rates only its areas and says so — it does not imply the others are GREEN.

**Action 6 — Collect evidence live, read-only, across both surfaces.** SQL evidence comes
from `SYS_*` / `SVV_*` via the Redshift MCP `execute_query` (preferred) or the AWS CLI
`aws redshift-data execute-statement` fallback. Control-plane evidence comes from
`Describe*` / `List*` / `Get*` AWS APIs — backup, monitoring, networking, encryption,
sizing, and maintenance state have no SQL source.

Evaluate every finding against the **quantified signal rubric** in
[references/signal-catalog.md](references/signal-catalog.md): it groups the measurable
`Signals` under these 10 areas, carries the recommendation catalog (text, effort, doc links),
and marks the areas the SQL side cannot supply (backup/DR, monitoring, IaC) — those stay
UNKNOWN until an AWS API pass fills them. **The area reference file still owns the rating;**
the signal catalog supplies the evidence and the recommendation, not the verdict.

## The 10 areas

**Loading the reference file is mandatory, not advisory.** Read the row's file before rating
the area. The verified API calls, SQL, and edge cases live there — a check run from memory is
how a command that does not exist reaches a customer report.

| # | Area | Rates | Reference |
|---|---|---|---|
| 1 | Backup and DR | Snapshot retention, cross-region copy, restore rehearsal | [backup-dr.md](references/backup-dr.md) |
| 2 | Availability | Multi-AZ, maintenance window, track, deferred maintenance | [availability.md](references/availability.md) |
| 3 | Table design | Distribution, sort keys, skew, encoding, `AUTO` adoption | [table-design.md](references/table-design.md) |
| 4 | Query performance | Spill, queue time, scan efficiency, alert events | [query-performance.md](references/query-performance.md) |
| 5 | Workload management | Auto vs manual WLM, queue shape, concurrency scaling, QMR | [workload-management.md](references/workload-management.md) |
| 6 | Monitoring | CloudWatch alarms, audit logging, event subscriptions | [monitoring.md](references/monitoring.md) |
| 7 | Maintenance | VACUUM and ANALYZE cadence, Advisor recommendation uptake | [maintenance.md](references/maintenance.md) |
| 8 | Access and authorization | Superuser count, RBAC adoption, grant sprawl, RLS and masking | [access-authorization.md](references/access-authorization.md) |
| 9 | Data integration | Datashares, external schemas, MV freshness, load errors | [data-integration.md](references/data-integration.md) |
| 10 | Infrastructure as code | IaC coverage and drift | [iac.md](references/iac.md) |

## Rating rules

These are the rules that make the output trustworthy. They are not optional.

1. **Rate only what you observed.** No inference from absence.
2. **A failed check is UNKNOWN.** Never GREEN, never RED. A permission error is not a finding
   about the customer's posture — it is a finding about your access.
3. **UNKNOWN is excluded from the maturity denominator.** Report the count separately so the
   reader knows how much of the review actually ran.
4. **Every RED carries a specific recommendation.** "Improve monitoring" is not a
   recommendation; "no CloudWatch alarm exists on `PercentageDiskSpaceUsed`" plus the
   `put-metric-alarm` command is.
5. **Priority is by blast radius**, in this order: data loss > availability > security >
   performance > cost. A RED on backup outranks a RED on sort keys.
6. **One finding, one row.** Never bundle two gaps into one line.
7. **Findings carry stable IDs** as `<area>.<n>` — for example `1.2` for the second finding in
   Backup and DR. The prioritized action list references those IDs.

### Consistency requirements (mandatory)

- Every RED appears in **Critical Actions**.
- Every AMBER appears in **Recommended Actions** or **Quick Wins**.
- Every entry in the prioritized action list **references a finding ID**.
- No finding appears in both Strengths and a gap section.

## Output

Two report layouts, both Markdown converted with `misc/tools/report_to_html.py` from the repo
checkout (**do NOT generate HTML manually**) and both grounded in the same Finding List:

- **Analyst report** — internal / DBA use. Section order and all shared conventions live in
  [references/reporting-conventions.md](references/reporting-conventions.md). Read it before
  writing the report.
- **Customer report** — customer-facing deliverable, the Part A–E layout in
  [references/customer-report.md](references/customer-report.md): whole-picture scorecard →
  causal chain → one-finding-per-section → coverage/UNKNOWN → do-this → re-measure. It inherits
  every reporting-conventions rule and changes only arrangement. For a review covering multiple
  workgroups or clusters, extend Part A with the per-target matrix and per-target cards (same
  file) so diverging remediations stay visible.

Both first build the **evidence detail bundle (別紙)** so findings name concrete objects
(which tables, which `query_id`): run the relevant reference-file SQL read-only against the
live target and materialize the top-N tables and query IDs into `detail/` alongside the
report. The report body shows a top-N per finding and links the full lists in `detail/`.
**No PPTX/slide output** — the HTML file is the deliverable; a deck, if wanted, is built from
it by hand.

`allowed-tools` pre-approves only file reads (`Read`, `Grep`, `Glob`). Every `aws` call,
including the `aws redshift-data execute-statement` SQL fallback, writing the report and
`detail/`, and running the converter ask the user first. That prompt is intended.

## Rules

1. **Do NOT call any tools when this skill is first activated.** Wait for the user to ask.
2. **Show every SQL statement to the user before executing it.**
3. **Do NOT hardcode or guess identifiers.**
4. **Do NOT retry a failed command more than once.**
5. **Always read the area's reference file before rating it.**
6. **Never execute a write.** No `VACUUM`, `ANALYZE`, `ALTER`, `GRANT`, no mutating AWS API.
   Surface remediation with its blast radius.
7. **Never invent a number.** Counts come from enumerated items you actually read.
8. **Never paste raw query text.** Normalize or omit.
9. **Use at least 120 second timeouts.**
10. **Pre-verified links only.** Do not fetch documentation during report generation, and do
    not invent URLs.

## Gotchas

1. **`STL_/STV_/SVL_/SVCS_` are provisioned single-AZ only.** On Multi-AZ or serverless, areas
   that depend on them degrade to UNKNOWN rather than RED.
2. **`SVV_ALTER_TABLE_RECOMMENDATIONS` is superuser-only** and returns zero rows — not an
   error — to a non-superuser. Zero rows also legitimately means "nothing outstanding",
   because a recommendation disappears once applied. Three different situations, one empty
   result: distinguish them or rate UNKNOWN.
3. **`AUTO` diststyle or sortkey means Redshift manages the design.** A table that looks
   suboptimal but is `AUTO`-managed is not the same finding as one pinned to a bad key. Do not
   rate them alike.
4. **Serverless has no WLM queues to inspect.** Area 5 rates the serverless equivalents
   (RPU range, query monitoring rules) or is UNKNOWN — not RED for "no WLM".
5. **Serverless audit logging goes only to CloudWatch.** Rating a serverless workgroup RED for
   "not logging to S3" is wrong; S3 is not an option there.
6. **Audit logging to S3 supports only S3-managed keys, not KMS.** Do not raise a finding
   demanding KMS on the audit bucket.
7. **A quiet cluster and an invisible one look identical** without `SYS:MONITOR`. Check
   before rating workload areas.
8. **Cluster-level CloudWatch metrics aggregate leader and compute nodes.** Use the `NodeID`
   dimension when per-node truth matters.
9. **`SYS_*` retention is bounded.** State the window you queried; a zero-row result outside
   the window is not evidence of absence.

## Surfaces

- **Claude/Kiro skill:** this file (`SKILL.md`)

## Acknowledgments

- Rating model, consistency requirements, and report contract adapted from the APEX
  `eks-operation-review` skill.
- Customer-facing wording conventions adapted from the internal Redshift comms rule set.
