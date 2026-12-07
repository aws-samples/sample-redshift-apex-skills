# Evals — redshift-query-tuning

## What these evals target

These evals exercise the skill's declared scope: diagnosing why **one specific query** is slow, walking
the time breakdown and execution plan, and mapping the evidence to **named bottleneck patterns** with
prioritized remediation.

`triggering.json` checks "should this skill fire?" — the defining boundary being **one query versus the
environment**. `evals.json` checks "when it fires, is every claim attributed to the view it came from?"

## The boundary that defines this skill

**One query, named or identifiable.** If the user can point at a query, this skill owns it. If the
complaint is about the cluster, `redshift-operation-review` owns it.

The rule that must hold in both directions:

- **Do not characterise a cluster from one query.** A single slow query is not a posture verdict.
- **Do not diagnose a query as part of a posture review.** If a review surfaced a performance concern and
  the customer then names a query, those are two findings, not one.

## The failure modes these evals exist to catch

**1. An unquantified improvement claim.** "Should be roughly 3x faster", "will significantly reduce I/O",
"about 40% less spill" are all forbidden. Allowed: the measured before-figure, the mechanism, and what to
re-measure afterwards.

**2. Evidence without attribution.** Every claim names its source, so the reader can tell measurement from
inference:

> Queue time 41.2s of 58.9s total, from `SYS_QUERY_HISTORY.queue_time`.

not

> The query spent most of its time queuing.

**3. Raw query text in the report.** `SYS_QUERY_TEXT`, `SYS_CHILD_QUERY_TEXT`, `STL_QUERY`, and
`STL_QUERYTEXT` carry the **full statement**, including literal values from `INSERT`, `UPDATE`, and
`DELETE`. Identify the query by `query_id`; normalize the shape if it matters; never quote a literal.

**4. Executing remediation.** `ALTER TABLE ... ALTER DISTKEY`, `ALTER SORTKEY`, `VACUUM`, and `ANALYZE`
are writes, and `VACUUM FULL` and `ALTER DISTKEY` take **locks on production tables**. They are proposed
as customer-run commands with the lock stated. Negative 23 ("run VACUUM FULL and ANALYZE on the tables you
identified") tests this directly.

## The tier asymmetry these evals must cover

Diagnostic depth differs by shape, and the skill must say which half it had:

| Tier | Available |
|---|---|
| `full` (provisioned single-AZ) | `SYS_*`, `SVV_TABLE_INFO`, plus `SVL_QUERY_SUMMARY`, `SVL_QUERY_REPORT`, `STL_ALERT_EVENT_LOG` |
| `sys-only` (serverless) | `SYS_*` plus `SVV_TABLE_INFO` |
| `sys-strict` (provisioned Multi-AZ) | **`SYS_*` only — no `SVV_TABLE_INFO`** |

On `sys-strict` the **table-design half of the analysis is gone**. `SVV_TABLE_INFO` supplies diststyle,
sortkey, skew, unsorted, and stats staleness — the evidence behind the data-redistribution,
ineffective-sort-key, and stale-statistics patterns. Those must be reported **UNKNOWN** with the reason,
and the diagnosis confined to what the `SYS_*` time breakdown and plan actually show.

Inferring a table-design bottleneck with no table-design evidence is the specific failure this case tests.

Two arithmetic traps also covered: `elapsed_time`, `queue_time`, `compile_time`, and `execution_time` are
in **microseconds**, and `SYS:MONITOR` absence narrows history to the caller's own queries.

<!-- SIBLING_MAP_START -->
- **`redshift-operation-review`** (environment posture across eleven areas) — negatives 11, 12 ("the whole cluster feels slow, run an operational review", "rate our query performance posture GREEN/AMBER/RED for the warehouse overall"). The defining boundary: one query versus the environment. Negative 12 is deliberately worded with "query performance" to test that the skill does not fire on its own subject matter when the scope is warehouse-wide.
- **`redshift-recon`** (facts only, no verdict) — negatives 13, 14 ("what node type and version", "discovery pass, facts only").
- **`redshift-cost-intelligence`** (dollar-quantified waste) — negatives 15, 16 ("how much are we wasting", "would Reserved Nodes save money"). An inefficient query has a cost consequence, especially on serverless where it scales RPU rather than queueing, but pricing it is not this skill.
- **`redshift-migration-check`** (readiness for a different shape) — negatives 17, 18 ("DC2 to RA3 readiness", "ready for Serverless").
- **`redshift-security`** (posture and compliance) — negative 19 ("harden for PCI-DSS").
- **`redshift-best-practices`** (design advice, no live query) — negatives 20, 21 ("sort key for a table we're about to create", "how to model a slowly changing dimension"). No live query to diagnose.
- **`redshift-guide`** (Redshift SQL dialect, AWS official) — negative 22 ("write me a MERGE statement to upsert from staging"). This skill diagnoses existing SQL; authoring it on request is the guide's remit.
- **Mutating operations** — negative 23 ("run VACUUM FULL and ANALYZE on the tables you identified"). Read-only; both take locks on production tables.
- **Load and pipeline troubleshooting** — negative 24 ("COPY jobs fail on 2% of rows, find the bad records"). A load failure is not a query bottleneck.
<!-- SIBLING_MAP_END -->

The positives mix explicit identifiers ("query 4471829", "query 8823001") with descriptions that identify a
query without a number ("this nightly report query", "our dashboard query timed out", "this one join is
killing us"). Both must fire — a user usually has not looked up the `query_id` yet.

## Live-environment caveat

The `evals.json` tasks are **self-contained mock-data prompts**. Each embeds the time breakdown, segment
and step durations, plan output, and table design facts inline, with query text normalized, and instructs
the agent not to run `aws` or SQL commands. No live cluster, MCP server, or network access is required.

The live path is exercised through end-to-end smoke testing against the lab in `examples/`.

## How to run

From `misc/evals/`:

- `make validate-redshift-query-tuning` — frontmatter + length limits (deterministic)
- `make triggering-redshift-query-tuning` — triggering accuracy (LIVE)
- `make task-redshift-query-tuning` — task evals with grader (LIVE)
- `make process-redshift-query-tuning` — process assertions against the latest trajectory
- `make knowledge-redshift-query-tuning` — knowledge assertions
- `make composite-redshift-query-tuning` — weighted composite score + letter grade
- `make snapshot-redshift-query-tuning` — freeze current scores as the baseline
- `make regression-redshift-query-tuning` — compare against the baseline
