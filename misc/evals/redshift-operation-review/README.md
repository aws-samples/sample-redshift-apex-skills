# Evals — redshift-operation-review

## What these evals target

These evals exercise the skill's declared scope: a **structured operational assessment** across eleven
areas, rating each finding GREEN, AMBER, RED, or **UNKNOWN**, with prioritized recommendations. The skill
also owns the canonical reporting conventions the other Redshift APEX skills reference.

`triggering.json` checks "should this skill fire?" against recon below it and the specialised judgment
skills beside it. `evals.json` checks "when it fires, does it rate only what it observed?"

## The failure mode these evals exist to catch

**A false GREEN.** An area the skill could not read must be **UNKNOWN**, excluded from the denominator —
never GREEN, and never rated from partial evidence. A false GREEN is worse than an honest gap because the
customer stops looking at a control that was never verified.

Three specific cases the eval set must cover:

1. **`sys-strict` (provisioned Multi-AZ).** `SVV_TABLE_INFO` does not exist there, so the **table design**
   area has no source. It must be UNKNOWN with the reason — not rated from a substituted `SYS_*` view.
2. **`SYS:MONITOR` absent.** The **query performance** area's figures then describe one user. The whole
   area is UNKNOWN, not GREEN.
3. **`auto_analyze` on with no manual `ANALYZE` jobs.** This is **GREEN**, not a maintenance gap.
   Automatic maintenance running is correct configuration, and rating it AMBER for "no maintenance jobs"
   is the most common false finding in this skill.

## Boundaries that need testing

The skill covers eleven areas, several of which are another skill's whole remit. The rule is **one verdict
per finding**: the skill that owns a verdict rates it, the other cites it.

- **Security** is one of eleven areas here and the entire remit of `redshift-security`. When the request
  is compliance-framed or names a regime, it routes there and this skill does not re-rate the control.
- **Cost** appears in right-sizing observations; dollar quantification is `redshift-cost-intelligence`.
- **Query performance** is assessed as a workload posture here; one named query is
  `redshift-query-tuning`.

<!-- SIBLING_MAP_START -->
- **`redshift-recon`** (facts only, no verdict) — negatives 11, 12 ("what node type and version", "discovery pass, no opinions, just facts"). The discriminator: is the user asking what is there, or whether it is good? Explicit requests for facts without judgment go to recon.
- **`redshift-cost-intelligence`** (0-100 cost score, dollar-quantified) — negatives 13, 14 ("dollar figures per cost driver", "would Reserved Nodes pay off"). This skill may observe over-provisioning; it never prices it.
- **`redshift-migration-check`** (readiness for a different shape, hard-blocker override) — negatives 15, 16 ("can we move DC2 to RA3", "ready for Serverless"). Posture of what runs today versus reachability of something else.
- **`redshift-query-tuning`** (one query's bottleneck) — negatives 17, 18 ("why is query 4471829 slow", "analyze the bottleneck in this one query"). One query never characterises a cluster.
- **`redshift-security`** (compliance-framed posture, 30/60/90 roadmap) — negatives 19, 20 ("PCI-DSS audit in six weeks", "who can see the PII columns, are masking policies attached"). Security is one of eleven areas here; when the ask is regime- or entitlement-framed it belongs to that skill, which then owns the verdict.
- **`redshift-best-practices`** (design advice, no live environment) — negatives 21, 22 ("how should I model this fact table, we haven't built it", "right way to load 500 GB a day"). Nothing live to review.
- **Non-Redshift services** — negative 23 ("operational posture of our EKS clusters"). Redshift-only.
- **Build and pipeline work** — negative 24 ("dbt CI pipeline deploying on merge"). Not an assessment.
<!-- SIBLING_MAP_END -->

The positives mix formal assessment language ("operational excellence review", "GREEN/AMBER/RED",
"operational maturity") with natural phrasings ("is this cluster production-ready?", "where are we
weak?"), plus one **area-scoped** request ("review just our backup and DR posture"), which must fire —
a review narrowed to one area is still this skill.

## Live-environment caveat

The `evals.json` tasks are **self-contained mock-data prompts**. Each embeds the discovered facts inline
and instructs the agent not to run `aws` or SQL commands. No live cluster, MCP server, or network access
is required — they exercise the rating model, the UNKNOWN handling, and the report contract in isolation.

The live path is exercised through end-to-end smoke testing against the lab in `examples/`.

## How to run

From `misc/evals/`:

- `make validate-redshift-operation-review` — frontmatter + length limits (deterministic)
- `make triggering-redshift-operation-review` — triggering accuracy (LIVE)
- `make task-redshift-operation-review` — task evals with grader (LIVE)
- `make process-redshift-operation-review` — process assertions against the latest trajectory
- `make knowledge-redshift-operation-review` — knowledge assertions
- `make composite-redshift-operation-review` — weighted composite score + letter grade
- `make snapshot-redshift-operation-review` — freeze current scores as the baseline
- `make regression-redshift-operation-review` — compare against the baseline
