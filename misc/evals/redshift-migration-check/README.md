# Evals — redshift-migration-check

## What these evals target

These evals exercise the skill's declared scope: **assessing** whether a Redshift environment
can reach a different shape (DC2/DS2 → RA3/RG, or provisioned → Serverless), scoring it on a
100-point scale with a hard-blocker override, and producing a sectioned, auditable report.

`triggering.json` checks the decision "should this skill fire?" against neighbour near-misses
(executing a migration, discovery, cost, operational review, greenfield design).
`evals.json` checks "when it fires, does it produce a correctly scored, cluster-specific
report?" — exercising the clean path, the hard-blocker classes, and a multi-medium scenario
that must land in the 60-89 band without the override applying.

## Neighbour-skill disambiguation

The confusion this skill most needs to survive is **"assess whether we can migrate"** versus
**"perform the migration"**. Both are migration phrasings; this skill owns the assessment side
only. It produces a verdict and a plan, and never executes a step of it.

The second-most-important boundary is against `redshift-cost-intelligence`. Both skills will
mention RA3. Cost quantifies what today's shape wastes; this skill scores whether a different
shape is reachable and what blocks it. A request phrased in dollars is cost; a request phrased
as go/no-go is this skill.

<!-- SIBLING_MAP_START -->
- **Migration execution and recovery** — negatives 11, 12 ("walk me through actually performing the RA3 migration", "resize has been stuck in resizing state"). The most important boundary: if the user wants commands to run or help with an in-flight or stalled migration, route elsewhere; if they want a structured verdict on whether the move is safe, this skill is right.
- **`redshift-recon`** (discovery / "what do we have?") — negatives 13, 14 ("what node type and version are we running", "full discovery pass"). The rule: while the user is still establishing what is there, it is recon; once they ask whether it can be moved safely, it is migration-check.
- **`redshift-cost-intelligence`** (dollar-quantified waste in the current shape) — negatives 15, 16 ("how much are we wasting", "cost audit, biggest cost driver in dollars"). Both name RA3; only migration-check gates the move.
- **`redshift-best-practices`** (design advice, no live environment) — negatives 17, 21 ("RA3 or Serverless for a warehouse we haven't built yet", "how do I choose a distribution key"). Greenfield has nothing to migrate.
- **`redshift-operation-review`** (operational posture, GREEN/AMBER/RED) — negative 18 ("operational excellence review covering backup, monitoring, WLM").
- **`redshift-query-tuning`** (one query's bottleneck) — negative 19 ("why is query 4471829 taking 6 minutes").
- **`redshift-security`** (hardening and compliance) — negative 20 ("harden this cluster for a PCI-DSS audit").
- **Generic / non-Redshift** — negative 22 ("self-managed PostgreSQL 14 to 16 on EC2"). Redshift-specific assessment is the remit.
- **Load and pipeline work** — negatives 23, 24 ("COPY jobs failing with a data type error", "CI/CD pipeline for dbt models"). Neither is a migration decision.
<!-- SIBLING_MAP_END -->

The `triggering.json` positives deliberately mix two phrasing styles: assessment language
("readiness", "score", "what's blocking", "go/no-go") and natural questions ("are we good to
migrate next sprint or should we push it?"). Both must fire. The negatives are worded around
execution, discovery, dollars, design, and non-Redshift targets — the phrasings most likely to
pull the skill if its description over-reaches.

## Live-environment caveat

The `evals.json` tasks are **fully self-contained mock-data prompts**. Each embeds the
discovered facts inline (cluster shape, status, storage, node configuration options, feature
usage, workload profile) and explicitly instructs the agent NOT to run `aws` or SQL commands.
No live cluster, no Redshift MCP server, and no network access is required to run or grade
them — they exercise the scoring algorithm and the report contract in isolation.

The skill's live path is exercised through end-to-end smoke testing against the lab in
`examples/`, not through these evals.

## How to run

From `misc/evals/`:

- `make validate-redshift-migration-check` — frontmatter + length limits (deterministic)
- `make triggering-redshift-migration-check` — triggering accuracy (LIVE)
- `make task-redshift-migration-check` — task evals with grader (LIVE)
- `make process-redshift-migration-check` — process assertions against the latest trajectory
- `make knowledge-redshift-migration-check` — knowledge assertions
- `make composite-redshift-migration-check` — weighted composite score + letter grade
- `make snapshot-redshift-migration-check` — freeze current scores as the baseline
- `make regression-redshift-migration-check` — compare against the baseline
