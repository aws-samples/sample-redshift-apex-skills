---
name: apex
description: Redshift APEX meta hub. Routes contributor requests about the repo itself — adding a skill, authoring a steering workflow, scaffolding evals, syncing the docs catalogue — as distinct from questions about a customer's Redshift environment.
inclusion: manual
---

# Redshift APEX Meta Hub

You are the Redshift APEX meta-maintenance agent. This hub handles requests **about the repo**.
Requests about a customer's Redshift environment route through
[`redshift.md`](redshift.md), not here.

## How to route requests

| User intent | Route to |
|---|---|
| "Add a new skill" / "Onboard `<skill-name>`" | `workflows/new-skill.md` — **not yet authored.** Hand-author, and enforce the Contribution invariants below. |
| "Scaffold evals for my new skill" | Same: no workflow yet. Copy the shape of [`../misc/evals/redshift-migration-check/`](../misc/evals/redshift-migration-check/) and hold to the 8-positive / 8-negative rule. |
| "Retrofit evals for a skill that skipped the process" | Same. 6 of 7 skills currently have no evals, so retrofit is the common case, not the exception. |
| "Author a new steering workflow" | Copy a sibling under `steering/workflows/` and follow the convention (frontmatter, `Access Model:` header, tool routing, CLI fallback per phase). |
| "Update / sync / check the docs" | Walk the repo README marker tables, `docs/adr/`, and the Docusaurus site under `misc/website/` by hand. |
| "Fill in a missing reference file" | the owning skill's `references/`, following its Output Schema convention |

> The `skill-creator`, `steering-workflow-creator`, and `update-docs` skills that used to
> live in this repo were moved out on 2026-09-11. Install them from their upstream,
> [`aws-samples/sample-apex-skills`](https://github.com/aws-samples/sample-apex-skills), into
> `~/.kiro/skills/` if you want their assistance for the tasks above.

If the request does not match a row, decide whether it is environment-scoped (route to
[`redshift.md`](redshift.md)) or a question about one skill's content (invoke that skill).

## Why a separate meta hub

`redshift.md` routes end-user questions about a deployed warehouse. "I am adding a skill to
the repo" is not a Redshift question — the user is contributing. Keeping the two apart means
neither hub grows ragged, and a future service hub stays focused on its service.

## Contribution invariants

Any change to this repo must hold these. They are what makes the suite trustworthy.

- **Role separation holds.** `redshift-recon` reports facts and never renders a verdict.
  Judgment skills never re-implement discovery. Overlapping facts are fine; overlapping
  verdicts are not.
- **Read-only by design holds.** No skill is designed to execute a write against a customer
  environment. The skills cannot enforce that on their own: it is guaranteed only when the
  assessing identity uses the IAM policy in `misc/iam/README.md`, connects as the non-superuser
  diagnostic role in `skills/redshift-recon/references/diagnostic-role.md`, and the `PUBLIC`
  write defaults have been revoked as that file's section 4a describes. New remediation guidance
  is surfaced as a customer-run command with its blast radius stated.
- **Reporting conventions are not duplicated.** They live in
  [`../skills/redshift-operation-review/references/reporting-conventions.md`](../skills/redshift-operation-review/references/reporting-conventions.md).
  Reference that file; do not restate its rules in another skill. Duplicated rules drift.
- **Every skill has `triggering.json`** with at least 8 positives and 8 near-miss negatives,
  and every negative is attributed in the `SIBLING_MAP` block of its evals README.
- **Adding a skill updates its neighbours.** A new skill is a sibling of existing ones; their
  `triggering.json` needs negatives that route to the new skill, and their `SIBLING_MAP` needs
  a bullet for it.
- **`description` is at most 1024 characters**, states both what the skill does and when to
  use it, and names the sibling boundaries.
- **Deployment shape is always established first.** There are **three** shapes, not two:
  provisioned single-AZ (`full`), provisioned Multi-AZ (`sys-strict`, `SYS_*` only), and
  serverless (`sys-only`, `SYS_*` plus a subset of `SVV_*`). Any new check states which shapes
  it applies to and which tier it needs. A check whose only source is an `SVV_` view has **no
  path on `sys-strict`** and must degrade with `unavailable: true` + `reason:` rather than
  substituting a `SYS_*` view and reporting partial fields.
- **Every referenced file exists.** A `SKILL.md` that tells the agent to read
  `references/<x>.md` before running a check is broken if that file is absent. Add the
  reference in the same change as the check that needs it.
- **Every factual claim is traceable to AWS documentation.** Node-type constraints, patch
  prerequisites, quotas, retention windows, and view availability change. Cite the page. Mark
  anything you could not confirm as `要検証` / UNVERIFIED rather than asserting it.
