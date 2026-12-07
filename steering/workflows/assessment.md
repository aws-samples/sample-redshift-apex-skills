---
name: redshift-assessment
description: Multi-phase Redshift engagement playbook with STOP gates. Use when a request spans more than one assessment skill, or when someone asks for a full review, a migration engagement, or a combined discovery-and-judgment pass rather than a single named assessment.
inclusion: auto
---

# Workflow: Redshift assessment engagement

> Access Model: **read-only (advisory)** throughout. No phase mutates a customer environment.
> Remediation is surfaced as customer-run commands. See [`../../rules/AGENTS.md`](../../rules/AGENTS.md).

This is the **how**, not the **what**. The skills carry the domain knowledge; this workflow
carries the order, the gates, and the handoffs. If a request maps to exactly one skill, that
skill triggers on its own description and you do not need this file.

Route through [`../redshift.md`](../redshift.md) first to establish the deployment shape and
clear pre-flight. This workflow assumes that is done.

---

## Phase 0 — Scope and consent

**Establish before reading anything.**

1. **What decision is this feeding?** A migration go/no-go, a FinOps review, an audit, or a
   health check. The answer determines which phases run — do not run all of them by default.
2. **Which target.** One cluster or workgroup, named. If several exist and none is named,
   **STOP** and ask.
3. **Will the report leave the account?** If yes, account IDs, cluster identifiers, workgroup
   names, database names, schema names, and table names are customer-identifying and must be
   masked or omitted.
4. **Who runs the remediation.** The answer is always the customer. Confirm they know that, so
   the report is not mistaken for a change record.

### STOP GATE 0

Do not proceed until the target is named and the deployment shape and view tier are established.
Report which item blocked you rather than assuming a default.

---

## Phase 1 — Discovery

**Run [`redshift-recon`](../../skills/redshift-recon/SKILL.md). Always first.**

Recon reports facts and renders no verdict. Its YAML output is the input to every judgment phase,
which is what keeps the judgment skills from each re-implementing discovery and disagreeing.

**Recon is live and read-only** across two surfaces — `SYS_*`/`SVV_*` SQL via MCP or the
Redshift Data API, and `Describe*`/`List*`/`Get*` control-plane APIs for the state SQL
cannot see. Both surfaces are needed for a complete recon; either running alone leaves
downstream areas UNKNOWN.

**Multi-workgroup / multi-namespace is one recon per endpoint.** A BI platform of N workgroups
is N recon passes; ingest each, keep them labelled, then produce the **cross-workgroup
synthesis** (shared namespaces, datashare producer→consumer topology, aggregate RPU baseline)
as a recon deliverable. Do not average or merge per-workgroup facts into a single blurred set.

**The SQL surface has ceilings.** Backup/DR, monitoring, networking, encryption, and IaC do
not live in `SYS_*`/`SVV_*` — they need the control-plane API pass (recon's
`backup`/`networking`/`monitoring`/`iac` modules). If that pass did not run, those areas
enter Phase 2 as **UNKNOWN**, not GREEN.

Carry forward from recon:

- deployment shape and **system-view tier** (`full` / `sys-only` / `sys-strict`)
- which modules came back `unavailable: true`, and why
- the observation window actually available, and its earliest timestamp
- whether `SYS:MONITOR` is held by the connecting identity

### STOP GATE 1

If recon reports modules `unavailable` because of missing privileges, decide explicitly:

- **Get the privilege.** Surface the grant, let the customer run it, re-run recon. Preferred.
- **Proceed narrowed.** Allowed, but every dependent finding downstream is UNKNOWN and the report
  says so in Gaps.

**Do not proceed pretending the gap is not there.** An area you could not read is UNKNOWN, never
GREEN, and never a passing score.

On a `sys-strict` (Multi-AZ) target, note now that table-design evidence is unavailable —
`SVV_TABLE_INFO` does not exist there. That constrains Phases 2, 3, and 5.

---

## Phase 2 — Judgment

Run only the assessments the Phase 0 decision needs.

| Decision being fed | Run | Notes |
|---|---|---|
| Health check / audit | [`redshift-operation-review`](../../skills/redshift-operation-review/SKILL.md) | Owns the canonical reporting conventions |
| FinOps review | [`redshift-cost-intelligence`](../../skills/redshift-cost-intelligence/SKILL.md) | Every dollar figure carries its arithmetic |
| Migration go/no-go | [`redshift-migration-check`](../../skills/redshift-migration-check/SKILL.md) | Hard-blocker override caps at 59 |
| Security or compliance posture | [`redshift-security`](../../skills/redshift-security/SKILL.md) | Compliance-framed asks route here, not to operation-review |

When operation-review runs, drive its findings from the quantified rubric in
[`../../skills/redshift-operation-review/references/signal-catalog.md`](../../skills/redshift-operation-review/references/signal-catalog.md):
each measured `Signal` maps to one of the 10 areas and carries a recommendation catalog
(text, effort, doc links). **Carry the aggregate quantified headline** for each area (total
disk spill, error rate, query count, stale-stats table count with % of blocks) — a number,
not an adjective. The area reference file still owns the GREEN/AMBER/RED cut; the signal
catalog owns the evidence. Diagnostics that fall outside the SQL surface (backup/DR,
monitoring, IaC) are the bridge to the UNKNOWN areas — resolve them from the API pass or
rate UNKNOWN.

**One verdict per finding.** When two skills could rate the same thing, the skill that owns that
verdict rates it and the other cites it. Overlapping facts are fine; overlapping ratings are a
defect. The ownership map is in [`../redshift.md`](../redshift.md) under Overlap handling.

### Sequencing when the request spans two

- **Migration + cost** — migration is primary, cost is secondary. Readiness **gates** the
  decision; cost **informs** it. A blocked migration is not cheaper.
- **Review + cost** — run both, then reconcile: a right-sizing recommendation and an availability
  recommendation can conflict. Name the conflict rather than picking silently.
- **Security + review** — security is primary when a regime is named. Review treats security as
  one of ten areas and must not re-rate a control security already rated.

### STOP GATE 2

Before writing any score or rating:

1. **Score reconciliation.** `score_in_header == 100 - sum(Pts)`. If a hard blocker capped the
   score, state **both** numbers. If the equality fails and no blocker applies, you have a
   counting error — go back to the Master Finding List.
2. **Every number is traceable** to a value read this session, with the arithmetic shown.
3. **Every UNKNOWN is listed** in Gaps with what would settle it.

---

## Phase 3 — Diagnosis (conditional)

Run [`redshift-query-tuning`](../../skills/redshift-query-tuning/SKILL.md) **only** when a
specific query is named or identifiable.

**Do not characterise a cluster from one query.** If Phase 2 surfaced a performance concern and
the customer then names a slow query, that is two findings, not one — the posture finding and the
query finding stand separately.

On `sys-strict`, the table-design half of the diagnosis is unavailable. Report the
redistribution, sort-key, and stale-statistics patterns as UNKNOWN rather than inferring them.

---

## Phase 4 — Report

Follow the section contract in
[`../../skills/redshift-operation-review/references/reporting-conventions.md`](../../skills/redshift-operation-review/references/reporting-conventions.md).
It is canonical; do not restate its rules and do not invent a different section order.

**Choose the layout by audience.** Internal/DBA deliverable → that analyst section order.
Customer-facing deliverable → the Part A–E layout in
[`../../skills/redshift-operation-review/references/customer-report.md`](../../skills/redshift-operation-review/references/customer-report.md)
(whole-picture scorecard → causal chain → one-finding-per-section → coverage/UNKNOWN → do-this →
re-measure). Same rules and same Finding List; only the arrangement differs.

**Build the evidence detail bundle (別紙) first**, so findings name concrete objects (which
tables, which `query_id`). Run the reference-file SQL read-only against the live target and
materialize the top-N tables and query IDs into `detail/` alongside the report. Show a top-N
per finding in the body and link the full lists in `detail/`. **No PPTX/slide output** —
HTML via the converter is the deliverable.

Non-negotiable:

- Head the report **`DRAFT — for review. Validate every finding against your environment before
  acting.`**
- **Blockers and actions precede Evidence.** The reader opens the report to answer "what do I
  need to do", not "what did the tool find".
- **Remediation is customer-run**, with the blast radius on each command. `VACUUM FULL` and
  `ALTER TABLE ... ALTER DISTKEY` take locks on production tables; a resize causes downtime.
- **No raw query text.** `SYS_QUERY_TEXT` and the `STL_` query views carry literal values from
  `INSERT`/`UPDATE`/`DELETE`. Normalize or truncate.
- **Reference links are only URLs verified this session.**
- Convert to HTML with the bundled script, never by hand:

  ```bash
  python3 <repo>/misc/tools/report_to_html.py <report>.md
  ```

### STOP GATE 3

The report is a **draft for human review**, not a deliverable and not a change record. Do not
describe any surfaced command as "applied", "fixed", or "done".

---

## Phase 5 — Validation, for migrations only

When the engagement feeds a migration decision, the plan **MUST** include a
[Redshift Test Drive](https://aws.amazon.com/blogs/big-data/find-the-best-amazon-redshift-configuration-for-your-workload-using-redshift-test-drive/)
step before the production move. Test Drive extracts the workload from logs and replays it against
candidate configurations — it is the only supported way to compare shapes with measurement rather
than assertion.

The plan must also state, per step:

- the exact AWS CLI command with the customer's identifiers filled in, marked customer-run
- the **rollback position** — what is still reversible, and where the point of no return sits
- the downtime shape for the chosen resize path

---

## What this workflow deliberately does not do

- **It does not execute anything.** Not a `VACUUM`, not a resize, not a `GRANT`.
- **It does not skip Phase 1.** Judgment without discovery produces findings that cannot be
  traced to evidence.
- **It does not fill gaps with inference.** UNKNOWN is a valid, useful outcome. A false GREEN is
  worse than an honest gap.
