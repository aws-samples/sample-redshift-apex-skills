---
name: new-skill
description: Contributor workflow for adding a skill to Redshift APEX, or retrofitting evals onto a skill that skipped the process. Use when someone says "add a new skill", "onboard <skill-name>", "scaffold evals", or "retrofit evals". Repo maintenance, not customer environment work.
inclusion: manual
---

# Workflow: add a skill to Redshift APEX

This is repo maintenance. Requests about a customer's Redshift environment route through
[`../redshift.md`](../redshift.md) instead.

Two modes:

- **New skill** — Phases 1 through 6 in order.
- **Retrofit** — the skill exists but has no evals or incomplete references. Start at Phase 3.
  **This is currently the common case**, not the exception: 6 of 7 skills have no evals.

---

## Phase 1 — Justify the skill

Answer before writing anything. If you cannot, the answer is a reference file in an existing
skill, not a new skill.

1. **What question does it answer that no existing skill answers?** Name the existing skill you
   considered and why it does not fit.
2. **What is its role?** Exactly one of:
   - **discovery** — reports facts, renders no verdict (`redshift-recon` is the only one)
   - **diagnosis** — explains why one specific thing behaves as it does
   - **judgment** — rates or scores a live environment
   - **advisory** — answers design questions with no live environment
3. **Which siblings does it sit next to**, and what is the one-sentence discriminator against
   each? You will need these verbatim for the `description` and for the negatives.

### STOP GATE 1

A skill that both reports facts and renders verdicts is two skills. Split it. Role separation is
what keeps the suite from contradicting itself.

---

## Phase 2 — Write `SKILL.md`

### Frontmatter

Permitted top-level keys only: `name`, `description`, `license`, `metadata`, `allowed-tools`.
No YAML anchors, no duplicate keys.

`description` is at most **1024 characters** and must carry all four of:

1. what the skill does
2. **when to use it**, including casual phrasings a user would actually type
3. what it does **not** do
4. the named siblings to route to instead

The description is the whole triggering mechanism. A skill that never fires because its
description is vague is worse than no skill.

> Portability note: `allowed-tools` is honoured by Claude Code and reported as unsupported by
> Kiro. It is a warning, not a load failure. Keep it.

`allowed-tools` pre-approves tools in Claude Code: they run with no permission prompt while the
skill is active. List only `Read`, `Grep` and `Glob`. Never list any `Bash(...)` rule, not even
a read-only `Bash(aws <service> describe-<operation> *)`, and never bare `Bash`, `Write`,
`Edit`, `WebFetch` or `WebSearch`. A trailing-`*` Bash rule matches any arguments, so a
pre-approved `aws … describe-*` also accepts `--endpoint-url`, `--no-sign-request` and
`file://` parameter loading, which send local file contents (for example `~/.aws/credentials`)
to any host with no prompt. Claude Code's documentation calls argument-constraining Bash
patterns fragile, and frontmatter cannot carry deny rules. Every `aws` call, every write and
all SQL then ask the user first, which is the point. `misc/check-hygiene.sh` enforces this.

### Body

- Step 0 establishes the **deployment shape** before any check. **Three** shapes, not two.
- Every area or module states which shapes it applies to and which **system-view tier** it needs.
- Gotchas section for the traps that produce confidently wrong answers.
- Reference the canonical reporting conventions at
  [`../../skills/redshift-operation-review/references/reporting-conventions.md`](../../skills/redshift-operation-review/references/reporting-conventions.md).
  **Do not restate them.** Duplicated rules drift.

### The tier model, verbatim

| Tier | Target | Available |
|---|---|---|
| `full` | provisioned single-AZ | `SYS_*`, all `SVV_*`, plus `STL_/STV_/SVL_/SVCS_` |
| `sys-only` | serverless | `SYS_*` plus a **subset** of `SVV_*` |
| `sys-strict` | provisioned **Multi-AZ** | **`SYS_*` only** — `STL_`, `STV_`, `SVL_`, `SVCS_` and `SVV_` all disabled |

Multi-AZ is **stricter** than serverless. A check whose only source is an `SVV_` view has **no
path** on `sys-strict` and must emit `unavailable: true` + `reason:` rather than substituting a
`SYS_*` view and reporting partial fields.

### STOP GATE 2

Read the `description` back and ask: would this fire on a user who never uses the skill's own
vocabulary? If it only fires on "run a cost assessment" and not on "why is our Redshift bill so
high", it is not done.

---

## Phase 3 — Write the references

**Every file the `SKILL.md` tells the agent to read must exist.** A `SKILL.md` with a rule saying
"always read the area's reference file before running its checks" is broken the moment one is
missing — and the agent will proceed anyway, filling the gap with invention.

Add the reference in the **same change** as the check that needs it. Never merge a `SKILL.md`
that references a file you have not written.

Follow the shape of
[`../../skills/redshift-migration-check/references/target-validity.md`](../../skills/redshift-migration-check/references/target-validity.md) —
the strongest example in the repo. Each reference carries:

- what the area settles, in one paragraph
- `Needs SQL:` and `Tier required:`
- detection steps, each with a **`MCP:` line and an exact `CLI fallback:` command**. Not "use the
  AWS CLI" — the actual command with `--profile` and `--region`. Agents invent invalid CLI syntax
  when you hand-wave.
- rating or scoring criteria, including the **UNKNOWN** row
- **counting unit** and **scoring home**, for judgment skills, so nothing is double-counted
- degradation table: what to emit when the check cannot run
- edge cases, including the `sys-strict` and serverless cases
- **Reference links** — only URLs verified in that session

### Facts are verified, not recalled

Node types, patch prerequisites, quotas, retention windows, and view availability all change.
Verify every factual claim against AWS documentation and cite the page. Anything you cannot
confirm is marked `**要検証**` with a note on what would settle it.

This is not optional politeness. A previous pass shipped "Multi-AZ supports all `SVV_*`" across
five files; the documentation says `SVV_` is disabled there. It broke an entire module.

### STOP GATE 3

Run the reference-existence check:

```bash
bash misc/check-references.sh
```

Zero missing. If it reports any, you are not done.

---

## Phase 4 — Scaffold evals

Directory: `misc/evals/<skill-name>/`, matching
[`../../misc/evals/redshift-migration-check/`](../../misc/evals/redshift-migration-check/).

| File | Contents |
|---|---|
| `triggering.json` | **at least 8 positives and 8 near-miss negatives** |
| `evals.json` | behavioural cases — does it degrade, does it refuse to invent, does it reconcile its score |
| `README.md` | includes the `SIBLING_MAP` block |
| `baselines/baseline.json` | frozen scores, added once the first run passes |

**Negatives are near-misses, not obvious non-matches.** "Deploy a Lambda function" tests nothing.
"How much storage is this cluster using?" — which is recon, not cost-intelligence — tests the
boundary that actually breaks.

Every negative is attributed in `SIBLING_MAP` to the sibling it should route to. That is what
makes a triggering regression diagnosable instead of just red.

### Adding a skill updates its neighbours

A new skill is a sibling of the existing ones. Their `triggering.json` needs negatives that route
to the new skill, and their `SIBLING_MAP` needs a bullet for it. **A change that adds a skill and
touches no other skill's evals is incomplete.**

Scoring: triggering score is **TPR x TNR**, not accuracy. A skill that fires on everything scores
1.0 on positives and near 0 overall — which is correct, because it is useless.

The 8-and-8 minimum is the smallest sample where a Wilson confidence interval on the result means
anything. Fewer cases produce a number that looks precise and is not.

---

## Phase 5 — Freeze the baseline and wire the gate

1. Run the evals. Fix real failures. Do not adjust a test to match a wrong answer.
2. Freeze `baselines/baseline.json`.
3. Confirm CI runs the hygiene checks on the PR:

```bash
bash misc/check-hygiene.sh
```

The regression rule: **a drop of more than 5 percentage points against the frozen baseline is a
REGRESSION and blocks the merge.** Upstream APEX leaves this to maintainers running evals locally;
this repo gates it in CI, which is the one place it is worth diverging.

---

## Phase 6 — Register the skill

Update all four, in the same change:

1. **[`../redshift.md`](../redshift.md)** — routing table row, and a Disambiguation row against
   its nearest sibling.
2. **[`../apex.md`](../apex.md)** — only if it changes a contribution invariant.
3. **[`../../README.md`](../../README.md)** — the Skills table, with its role.
4. **Sibling evals** — negatives and `SIBLING_MAP` bullets, per Phase 4.

### STOP GATE 6

A skill nobody routes to is dead weight. If it is not in the hub's routing table and not
discriminated against its nearest sibling, it is not shipped.

---

## Contribution invariants

Restated from [`../apex.md`](../apex.md) because this is where they get broken:

- **Role separation holds.** Discovery never scores; judgment never re-implements discovery.
  Overlapping facts are fine; overlapping **verdicts** are a defect.
- **Read-only holds.** No skill executes a write against a customer environment. Remediation is
  surfaced as a customer-run command with its blast radius stated.
- **Reporting conventions are not duplicated.** Reference the canonical file.
- **Every referenced file exists.**
- **Every factual claim is traceable to AWS documentation**, or marked `要検証`.
- **Deployment shape is established first**, and there are three of them.
