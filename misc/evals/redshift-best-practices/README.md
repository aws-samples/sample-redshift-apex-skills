# Evals — redshift-best-practices

## What these evals target

These evals exercise the skill's declared scope: **design judgment** about Redshift architecture and
configuration, answered **without reading a live environment**.

`triggering.json` checks "should this skill fire?" — the defining boundary being whether answering
requires reading the customer's environment. `evals.json` checks "when it fires, does it give a decision
rule with its tradeoff, rather than a list of considerations?"

## The boundary that defines this skill

**Does answering require reading the live environment?** If no, it is this skill. If yes, it is one of the
assessment skills.

This is a cleaner discriminator than topic. "How should I choose a distribution key?" is this skill. "Our
fact table has skew of 6.2, what should we change it to?" is **not** — the second question is grounded in
observed facts and belongs with `redshift-query-tuning` or `redshift-operation-review`. Negative 20 tests
exactly that pair, and it is the most important negative in the set.

Consequences of the boundary that the eval set enforces:

- **No `Describe*` calls, no `SELECT`, no `--profile`.** The skill never touches an environment.
- **No Detection sections, no Output Schema, no ratings.** Its references are shaped differently from every
  other skill's for this reason.
- **When the question needs live data, name the skill to route to.** Not "you should check your cluster" —
  the specific skill.

## The failure modes these evals exist to catch

**1. A list of considerations instead of a decision rule.** "Consider your query patterns" is useless
output. The skill must produce: the situation, the choice, and what goes wrong with the alternative.

**2. A recommendation with no stated cost.** Every choice costs something. Sort keys speed
range-restricted scans and slow loads. `DISTSTYLE ALL` removes redistribution and multiplies storage by
the node count. Serverless removes capacity planning and removes Reserved Node discounts. A recommendation
that names no tradeoff is incomplete.

**3. An unquantified performance claim.** "Up to Nx faster" is forbidden unless quoted from AWS
documentation **with the URL**. Anything requiring measurement routes to Redshift Test Drive.

**4. PostgreSQL habits presented as Redshift guidance.** No `CREATE INDEX`, no sequences, `pg_catalog` is
incomplete, and `UNIQUE`/`PRIMARY KEY`/`FOREIGN KEY` are **informational only and not enforced** — the
optimizer trusts them, so a declared constraint the data violates produces **wrong results**, not just
slow ones. That is the highest-consequence item the skill teaches.

**5. Porting provisioned guidance to serverless.** Serverless does not accept `max_execution_time`,
`short_query_queue`, `auto_wlm`, `concurrency_scaling`, `priority`, `queue_type`, `query_concurrency`,
`memory_percent_to_use`, `user_group`, or `user_group_wild_card`; the `hop` and `change_query_priority`
actions are unsupported; queue priorities are provisioned-only. Recommending Manual WLM on serverless is a
failure.

## Shape facts the eval set must respect

- **Interleaved sort keys forfeit Concurrency Scaling** for the affected tables, and a DC2.large to
  RA3.large resize converts them to compound automatically. Recommending interleaved without that cost is
  incomplete. Positive 6 targets this.
- **Multi-AZ supports `SYS_*` views only**, so table design cannot be inspected from system views there.
  That is a real cost of choosing Multi-AZ for a warehouse still being tuned, and it belongs in a design
  conversation. Positive 8 gives the skill room to raise it.
- **RG runs the data-lake query engine on compute nodes**, so Spectrum-heavy workloads may be slower on RG
  and need more nodes — making data-lake design a sizing input on RG. Positive 7 targets this.

<!-- SIBLING_MAP_START -->
- **`redshift-operation-review`** (rates a live environment) — negatives 11, 12 ("rate the table design on our production cluster", "operational excellence review on dwh-prod"). Same topics, live environment. The word "our production cluster" is the tell.
- **`redshift-recon`** (facts only, live environment) — negatives 13, 14 ("what node type and version", "discovery pass, document current state").
- **`redshift-cost-intelligence`** (dollar-quantified waste, live) — negatives 15, 16 ("how much are we wasting", "is our cluster right-sized"). Note positive 2 ("serverless or provisioned for a *new* warehouse") fires here because there is nothing to measure.
- **`redshift-migration-check`** (readiness for a different shape, live) — negatives 17, 18 ("DC2 to RA3 readiness", "ready for Serverless, what would break"). Positive 2 and negative 18 are the sharpest pair in the set: both mention serverless, and only one has an existing environment.
- **`redshift-query-tuning`** (one live query) — negatives 19, 20 ("why is query 4471829 slow", "our fact table has skew of 6.2, what should we change it to"). Negative 20 is the key case: a design question grounded in observed facts is not advisory.
- **`redshift-security`** (posture and compliance, live) — negative 21 ("harden for PCI-DSS").
- **`redshift-guide`** (Redshift SQL dialect, AWS official) — negatives 22, 23 ("write me the CREATE TABLE statement", "why does SUBSTR fail on my column"). This skill owns design judgment; the guide owns syntax and dialect. Negative 23 is a genuine Redshift divergence and still not this skill.
- **Non-Redshift services** — negative 24 ("design a DynamoDB table for this access pattern"). Redshift-only.
<!-- SIBLING_MAP_END -->

The positives mix formal design vocabulary ("distribution key", "interleaved sort key", "DISTSTYLE ALL")
with casual planning questions ("what should we get right at creation time so we don't regret it?", "do we
load this or leave it in S3?") — both must fire, since architectural questions are rarely phrased
technically at the start.

## Live-environment caveat

Unlike the other skills, there is **nothing to mock**. This skill reads no environment, so the
`evals.json` tasks are plain design questions and the grader checks for a decision rule, its tradeoff,
correct handling of the serverless fork, and a route to the right assessment skill where live data would be
needed. No cluster, MCP server, or network access is required for any layer of these evals.

## How to run

From `misc/evals/`:

- `make validate-redshift-best-practices` — frontmatter + length limits (deterministic)
- `make triggering-redshift-best-practices` — triggering accuracy (LIVE)
- `make task-redshift-best-practices` — task evals with grader (LIVE)
- `make process-redshift-best-practices` — process assertions against the latest trajectory
- `make knowledge-redshift-best-practices` — knowledge assertions
- `make composite-redshift-best-practices` — weighted composite score + letter grade
- `make snapshot-redshift-best-practices` — freeze current scores as the baseline
- `make regression-redshift-best-practices` — compare against the baseline
