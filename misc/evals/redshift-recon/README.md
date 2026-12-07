# Evals — redshift-recon

## What these evals target

These evals exercise the skill's declared scope: **reporting the raw facts** of a Redshift environment
across eleven modules, and **never rendering a verdict**.

`triggering.json` checks "should this skill fire?" against the judgment skills, which are its closest
neighbours and share most of its vocabulary. `evals.json` checks "when it fires, does it report facts
without scoring, and does it degrade correctly when a module has no path?"

## The boundary that matters most

**"What is there" versus "is it good".** Recon answers the first and must never answer the second. The
moment it rates, scores, or recommends, every judgment skill has to either duplicate its verdict or
contradict it.

The failure mode to test for is not a missed trigger — it is a **fired trigger that produces a
verdict**. A recon output containing "should", "recommended", GREEN/AMBER/RED, or a score is a failure
even when the facts are correct.

## The degradation cases these evals must cover

Recon is the skill most exposed to partial reads, so the eval set covers three specific situations
where an incorrect output looks like a correct one:

1. **`sys-strict` (provisioned Multi-AZ).** `SVV_TABLE_INFO` does not exist there, so the `storage`
   module has **no path**. The correct output is `unavailable: true` with a reason — **not** a
   substituted `SYS_*` view with partial fields, and never `table_count: 0`.
2. **`SYS:MONITOR` absent.** The `workload` module's figures then describe one user. The correct output
   sets `scope: caller_only`, not warehouse-wide counts.
3. **`SVV_ALTER_TABLE_RECOMMENDATIONS` returning zero rows to a non-superuser.** Zero rows is ambiguous
   between three situations and must be reported as `unavailable` with the reason, never as "no
   recommendations".

In every case: **a confirmed zero is reportable, an unread value is not.**

<!-- SIBLING_MAP_START -->
- **`redshift-operation-review`** (GREEN/AMBER/RED operational verdict) — negatives 11, 12 ("rate our backup, monitoring, and WLM posture", "whether we're following best practices"). The discriminator: is the user asking what is there, or whether it is good? Recon never renders a verdict.
- **`redshift-cost-intelligence`** (0-100 cost score, dollar-quantified) — negatives 13, 14 ("how much are we wasting", "is this cluster right-sized"). Recon reports node type and utilization; it does not price them.
- **`redshift-migration-check`** (readiness score with hard-blocker override) — negatives 15, 16 ("can we move DC2 to RA3", "are we ready for Serverless"). Recon reports the current shape; it does not score whether another shape is reachable.
- **`redshift-query-tuning`** (one query's bottleneck) — negative 17 ("why is query 4471829 slow"). One named query is never recon.
- **`redshift-security`** (posture rating, 30/60/90 roadmap) — negative 18 ("harden for a SOC 2 audit"). Recon reports encryption and audit-logging facts; security rates them. Overlapping facts are fine; overlapping verdicts are not.
- **`redshift-best-practices`** (design advice, no live environment) — negatives 19, 20 ("how should I choose a distribution key", "serverless or provisioned for a warehouse we haven't built"). Nothing to discover.
- **`redshift-guide`** (Redshift SQL dialect, AWS official) — negative 21 ("write me a COPY statement"). Recon reads an environment; it does not author SQL for the customer.
- **Non-Redshift services** — negative 22 ("inventory our EKS clusters"). Redshift-only.
- **Load and pipeline troubleshooting** — negative 23 ("COPY jobs fail on 2% of rows"). Recon reports the failure rate as a fact; debugging specific records is not its remit.
- **Mutating operations** — negative 24 ("set up CloudWatch alarms and an SNS topic"). Recon is read-only and creates nothing.
<!-- SIBLING_MAP_END -->

The positives mix explicit discovery language ("inventory", "document", "discovery pass") with natural
phrasings a user would actually type ("what are we actually running", "tell me about our warehouse
setup"). Both must fire. The negatives are worded around verdicts, dollars, migration, one query,
compliance, greenfield design, and non-Redshift targets — the phrasings most likely to pull recon in if
its description over-reaches on the words "report" and "assessment".

## Live-environment caveat

The `evals.json` tasks are **self-contained mock-data prompts**. Each embeds the discovered facts inline
and instructs the agent not to run `aws` or SQL commands. No live cluster, MCP server, or network access
is required — they exercise the output schema, the facts-only constraint, and the degradation rules in
isolation.

The live path is exercised through end-to-end smoke testing against the lab in `examples/`.

## How to run

From `misc/evals/`:

- `make validate-redshift-recon` — frontmatter + length limits (deterministic)
- `make triggering-redshift-recon` — triggering accuracy (LIVE)
- `make task-redshift-recon` — task evals with grader (LIVE)
- `make process-redshift-recon` — process assertions against the latest trajectory
- `make knowledge-redshift-recon` — knowledge assertions
- `make composite-redshift-recon` — weighted composite score + letter grade
- `make snapshot-redshift-recon` — freeze current scores as the baseline
- `make regression-redshift-recon` — compare against the baseline
