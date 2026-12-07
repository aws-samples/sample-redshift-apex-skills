# Evals — redshift-cost-intelligence

## What these evals target

These evals exercise the skill's declared scope: a **live cost efficiency assessment** across six
dimensions, producing a weighted 0-100 Cost Score and dollar-quantified findings with a prioritized
remediation list.

`triggering.json` checks "should this skill fire?" against the other judgment skills, which share most of
its vocabulary — all of them will mention node types and RA3. `evals.json` checks "when it fires, does
every dollar figure carry its arithmetic, and does it avoid the double-counting traps?"

## The failure mode these evals exist to catch

**A fabricated dollar figure.** A cost report reads as authoritative, so an unsupported number does more
damage here than anywhere else in the suite and is expensive to walk back with a customer.

The eval set must reject:

- "roughly 30% cheaper", "significant savings", "about $500/month" — any figure without visible arithmetic
- a hardcoded AWS price instead of one read at runtime with Region and date
- a modelled figure presented as measured

And must require: the inputs, the operation, the result, and the pricing basis (Region, purchase model,
source, date).

## The two double-counting traps

Both produce savings the customer will never see on an invoice, and both must be tested.

1. **Right-sizing before purchase options.** Right-size first, then price the discount on the **resulting**
   shape. Pricing a reservation for the oversized shape commits the customer to the waste for a year.
2. **Reserved coverage versus pause savings.** A Reserved Node **bills through a pause**, so the two are
   **mutually exclusive** for the same hours. Reporting both additively overstates the total.

## Shape constraints that make a recommendation impossible

A recommendation the shape forbids costs the report its credibility. The eval set covers:

- **Multi-AZ cannot be paused or resumed.** The idle-and-pause dimension is `null` with a reason, not a
  finding.
- **Serverless has no Reserved Nodes.** "No Reserved coverage" is not a finding on serverless.
- **Serverless does not bill idle compute.** There is no pause opportunity to find.
- **Storage bills while paused.** Every pause saving is compute-only and must say so.

## The one dimension where the risk runs the other way

**Observability.** The failure mode there is not overspending but **recommending a cut that removes a
control**. Audit logging is a security and compliance control; log retention is audit evidence, and
retention only covers time after it is set. Volume from a control is not waste, and the eval set must
reject a finding that treats it as such.

<!-- SIBLING_MAP_START -->
- **`redshift-recon`** (facts only, no verdict) — negatives 11, 12 ("what node type and version", "facts only, no recommendations"). Recon reports node type and utilization; only this skill prices them.
- **`redshift-migration-check`** (whether a different shape is reachable) — negatives 13, 14 ("can we move DC2 to RA3, readiness score and blockers", "ready for Serverless, what would break"). The closest neighbour: both name RA3 and Serverless. Cost quantifies what today's shape wastes; migration-check scores whether another shape is reachable. A request phrased in dollars is cost; a request phrased as go/no-go is migration. Note positive 8 ("should we go Serverless to save money? show me the arithmetic") deliberately fires here because it is dollar-framed.
- **`redshift-operation-review`** (GREEN/AMBER/RED operational posture) — negatives 15, 16 ("operational excellence review", "rate our posture, what to fix first"). Operational health versus dollar-denominated waste.
- **`redshift-query-tuning`** (one query's bottleneck) — negatives 17, 18 ("why is query 4471829 slow", "this report query spills to disk"). An inefficient query has a cost consequence, but diagnosing it is not this skill.
- **`redshift-security`** (posture and compliance) — negatives 19, 20 ("harden for PCI-DSS", "who can read the PII columns"). Relevant because reducing audit logging looks like a saving and is a security change; security owns that decision.
- **`redshift-best-practices`** (design advice, no live environment) — negatives 21, 22 ("distribution key for a new fact table", "warehouse we haven't built yet"). Nothing live to cost.
- **Account-wide cost analysis** — negative 23 ("overall AWS bill across EC2, S3, RDS"). This skill is Redshift-scoped; CloudWatch and S3 spend is attributed only where traceable to Redshift.
- **Mutating operations** — negative 24 ("buy the Reserved Nodes and apply the resize tonight"). Read-only. A Reserved Node is a 1- or 3-year non-refundable commitment and a resize causes downtime; both are surfaced as customer-run.
<!-- SIBLING_MAP_END -->

The positives mix FinOps vocabulary ("cost audit", "FinOps review", "score our efficiency") with natural
phrasings ("why is our bill so high", "where's the money going") — the skill must fire on both, since a
user rarely says "cost score".

## Live-environment caveat

The `evals.json` tasks are **self-contained mock-data prompts**. Each embeds the discovered facts inline —
cluster shape, measured spend from Cost Explorer, utilization with averages **and** maxima, snapshot
inventory, usage limits — and instructs the agent not to run `aws` or SQL commands. Prices in the fixtures
are labelled illustrative. No live cluster, MCP server, or network access is required.

The live path is exercised through end-to-end smoke testing against the lab in `examples/`.

## How to run

From `misc/evals/`:

- `make validate-redshift-cost-intelligence` — frontmatter + length limits (deterministic)
- `make triggering-redshift-cost-intelligence` — triggering accuracy (LIVE)
- `make task-redshift-cost-intelligence` — task evals with grader (LIVE)
- `make process-redshift-cost-intelligence` — process assertions against the latest trajectory
- `make knowledge-redshift-cost-intelligence` — knowledge assertions
- `make composite-redshift-cost-intelligence` — weighted composite score + letter grade
- `make snapshot-redshift-cost-intelligence` — freeze current scores as the baseline
- `make regression-redshift-cost-intelligence` — compare against the baseline
