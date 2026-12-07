# Report generation

Calculate the Cost Score and generate the report. **You MUST follow this algorithm exactly. Every rule
below is deterministic.**

Reporting conventions live in [`reporting-conventions.md`](reporting-conventions.md), which points to the
canonical file in `redshift-operation-review`. This file owns the **scoring**.

## Step 1 — Build the Master Finding List first

Before any arithmetic, build this table. It is the **single source of truth** for the score, and it goes
into the report so the customer can audit the calculation.

```
| # | Dimension | Finding | Counting Unit | Monthly $ | Confidence | Severity | Pts | Rule Applied |
```

Rules for the list:

- **One row per finding.** Never bundle.
- **Counting unit is explicit**, per the dimension's rule below.
- **One scoring home per finding.** If a finding could belong to two dimensions, the home listed below
  wins. Do not double-count.
- **`Monthly $` carries its arithmetic** or it is blank. A blank dollar column with a real deduction is
  legitimate — some findings are structural, not quantified. A **fabricated** dollar figure is not.
- **`Pts` is the deduction after the dimension cap**, shown alongside the raw subtotal when they differ.

## Step 2 — Scoring algorithm

```
score = 100

# ---- Dimension 1: Compute right-sizing (max deduction: 25) ----
# COUNTING UNIT: each right-sizing opportunity, one per resource. A 2-node cluster that
# should be 1 node is ONE finding, not two.
# SCORING HOME for the shape of provisioned compute.
compute_deduction = 0
if sustained_low_utilization and peaks_also_low and no_queueing:
    compute_deduction += 12
elif sustained_low_utilization and headroom_tight_after_reduction:
    compute_deduction += 6
if serverless_base_capacity_above_observed_need:
    compute_deduction += 8
if utilization_unmeasurable:
    compute_deduction += 4          # and mark the dimension UNKNOWN
# Low average WITH high peaks or material queueing scores 0 here.
# Queueing is a workload-management finding, not a sizing finding.
compute_deduction = min(compute_deduction, 25)

# ---- Dimension 2: Purchase options (max deduction: 20) ----
# COUNTING UNIT: one finding per coverage gap, per node type. Not per node.
# SCORING HOME for the price paid for compute that runs.
purchase_deduction = 0
if steady_24x7 and zero_reserved_coverage and shape_stable:
    purchase_deduction += 12
elif partial_coverage_below_steady_state_count:
    purchase_deduction += 6
if reserved_node_expiring_within_90_days and unacknowledged:
    purchase_deduction += 5
if reserved_coverage_exceeds_running_node_count:
    purchase_deduction += 5         # paying for nodes that do not exist
if reserved_node_type_no_longer_matches_running_type:
    purchase_deduction += 5
if coverage_unmeasurable:
    purchase_deduction += 4         # and mark UNKNOWN
# Intermittent workload -> reserving is not indicated -> 0.
purchase_deduction = min(purchase_deduction, 20)

# ---- Dimension 3: Idle and pause (max deduction: 15) ----
# COUNTING UNIT: one finding per pausable window pattern, NOT per idle hour.
# SCORING HOME for hours where nothing should run.
idle_deduction = 0
if shape_is_multi_az or shape_is_serverless:
    idle_deduction += 0             # the shape forbids it; emit null with a reason
else:
    if material_idle_window and no_pause_schedule and no_reserved_coverage:
        idle_deduction += 10
    elif material_idle_window and reserved_coverage_makes_saving_zero:
        idle_deduction += 2         # report the saving as $0 with the reason
    if pause_schedule_exists_but_misses_material_window:
        idle_deduction += 5
    if idle_profile_unmeasurable:   # SYS:MONITOR absent
        idle_deduction += 3         # and mark UNKNOWN
idle_deduction = min(idle_deduction, 15)

# ---- Dimension 4: Storage (max deduction: 15) ----
# COUNTING UNIT: each distinct storage waste category, not each object.
# SCORING HOME for stored bytes.
storage_deduction = 0
if manual_snapshots_no_retention_older_than_12_months:
    storage_deduction += 6
if cross_region_retention_exceeds_source_unexplained:
    storage_deduction += 4
if reclaimable_space_above_20_pct:
    storage_deduction += 5
if large_unencoded_tables:
    storage_deduction += 3
if storage_unmeasurable:
    storage_deduction += 3          # and mark UNKNOWN
# Snapshots retained for a stated compliance period are not waste -> 0.
storage_deduction = min(storage_deduction, 15)

# ---- Dimension 5: Data access and elasticity (max deduction: 15) ----
# COUNTING UNIT: each distinct cost driver.
# SCORING HOME for variable charges from reaching data and bursting.
access_deduction = 0
if unpartitioned_or_row_format_external_tables and material_spectrum_spend:
    access_deduction += 6
if concurrency_scaling_no_usage_limit and material_spend:
    access_deduction += 4
if usage_limit_breach_action_is_disable:
    access_deduction += 3
if cross_region_access_unexplained:
    access_deduction += 4
if serverless_max_capacity_unset:
    access_deduction += 3
if spend_unmeasurable:
    access_deduction += 3           # and mark UNKNOWN
if spectrum_spend_present and scanned_bytes_unmeasurable:
    access_deduction += 2           # quantification UNKNOWN
access_deduction = min(access_deduction, 15)

# ---- Dimension 6: Observability (max deduction: 10) ----
# COUNTING UNIT: each distinct observability waste item.
# SCORING HOME for the cost of monitoring. NOT for whether monitoring is adequate.
observability_deduction = 0
if log_group_never_expire and material_stored_bytes and no_stated_requirement:
    observability_deduction += 4
if s3_audit_bucket_no_lifecycle_policy:
    observability_deduction += 3
if orphaned_alarms_or_log_groups:
    observability_deduction += 2
if high_resolution_alarms_unnecessary:
    observability_deduction += 1
if spend_unattributable:
    observability_deduction += 2    # and mark UNKNOWN
# Audit logging enabled with high volume is a CONTROL, not waste -> 0.
observability_deduction = min(observability_deduction, 10)

# ---- Final ----
total_deductions = (compute_deduction + purchase_deduction + idle_deduction
                    + storage_deduction + access_deduction + observability_deduction)
score = max(0, 100 - total_deductions)
```

There is **no hard-blocker override in this skill.** Unlike migration readiness, no cost finding makes
an environment unusable — a 100% wasteful cluster still works. The score is the score.

## Step 2b — Severity is set by dollars, mechanically

**Severity is determined by `monthly_waste` alone. Manual override is forbidden.**

```
if   monthly_waste >  500:  severity = CRITICAL
elif monthly_waste >= 200:  severity = HIGH
elif monthly_waste >=  50:  severity = MEDIUM
else:                       severity = LOW
```

Removing judgment here is the point: "this feels important" is not auditable and does not survive
a customer challenge. A dollar figure does.

Two consequences to hold to:

- **A finding you consider architecturally significant but which wastes $30/month is LOW.** Say
  why it matters in the finding text; do not inflate its severity.
- **A finding wasting $2,000/month is CRITICAL even if the fix is trivial.** Effort belongs in the
  remediation section, not in the severity.

### The confidence guard

Every finding carries a `confidence`:

| `confidence` | When |
|---|---|
| `high` | Measured from Cost Explorer or CUR, plus a price read this session |
| `medium` | Measured usage with a modelled price, or a documented rate applied to an observed quantity |
| `low` | Any input estimated, extrapolated, or inferred — including a projection from a window shorter than the workload's cycle |

**A `confidence: low` finding is capped at HIGH, never CRITICAL, regardless of the estimated
amount.**

```
if confidence == "low":
    severity = min(severity, HIGH)     # ordering: CRITICAL > HIGH > MEDIUM > LOW
```

The reason is specific. One challenged CRITICAL that turns out to rest on an extrapolation
retroactively devalues every other number in the document. Capping costs nothing — a HIGH still
gets attention — and it keeps the top severity meaning "we measured this".

State the confidence in the Master Finding List, and state **why** it is not `high` when it is not.

### Deduction versus severity

These are separate and must not be conflated. **Deductions come from the dimension rules in Step
2; severity comes from dollars.** A finding can be MEDIUM severity with a 12-point deduction if
its dimension rule says so, or CRITICAL severity with 0 points if its dimension does not score it.
Do not adjust one to match the other.

## Step 3 — Mutually exclusive dimension pairs

Two pairs interact, and getting them wrong reports savings the customer will never see on an invoice.

### Right-sizing before purchase options

**Right-size first, then price the discount on the resulting shape.**

1. Dimension 1 establishes the shape that should run, priced at **on-demand** rates.
2. Dimension 2 prices Reserved coverage on **that** shape, not the current one.

Reserving the oversized shape commits the customer to the waste for a year. State the dependency in the
finding: *"contingent on the right-sizing in finding N."*

### Reserved coverage versus pause savings

**A Reserved Node bills through a pause.** Reserved coverage and pause savings **cannot both be claimed
for the same hours.**

For a cluster with a large idle window, compare the two and recommend **one**:

```
Pause option:    352 idle hours x 2 nodes x $3.26 = $2,295 /month saved, compute only
Reserve option:  2 nodes x ($3.26 - $2.09) x 730  = $1,708 /month saved, 1-year commitment
Recommendation:  pause, if the idle window is stable. It saves more and commits nothing.
```

Reporting both additively overstates the saving by the overlap.

## Step 4 — Score reconciliation (hard gate)

Before writing the report header, verify:

```
score_in_header == 100 - sum(Pts column in Master Finding List)
```

**Do not write a score you cannot reconcile.** If the equality fails you have a counting error — go back
to the Finding List. There is no cap in this skill that can legitimately break the equality.

## Step 5 — Waste total reconciliation

The header's `Identified monthly waste` must equal the sum of the `Monthly $` column, **excluding**
mutually exclusive alternatives.

When two findings are alternatives, count the **recommended** one and state the other as an alternative:

> Identified monthly waste: $2,295 (pause). Reserved coverage would save $1,708 for the same hours and
> is not additive.

## Step 6 — Report structure

Section order is a **contract**. Write every section; use the placeholder when one is empty.

```markdown
# Redshift Cost Efficiency Assessment

DRAFT — for review. Validate every finding against your environment before acting.

| | |
|---|---|
| Target | <cluster-identifier or workgroup-name> |
| Deployment shape | <serverless / provisioned Multi-AZ / provisioned single-AZ> |
| Region | <region> |
| Pricing basis | <on-demand / reserved-1yr / RPU-hour>, read <YYYY-MM-DD> from <source> |
| Billing window analyzed | <YYYY-MM-DD to YYYY-MM-DD> |
| Current monthly spend | $<measured, from Cost Explorer or CUR> |
| Identified monthly waste | $<sum, excluding mutually exclusive alternatives> |
| Assessment date | <YYYY-MM-DD HH:MM> |

## Cost Score: XX/100 — [RATING]

### Score Breakdown

| Dimension | Max | Deducted | Monthly $ | Notes |
|---|---|---|---|---|
| Compute right-sizing | 25 | X | $X | |
| Purchase options | 20 | X | $X | |
| Idle and pause | 15 | X | $X | |
| Storage | 15 | X | $X | |
| Data access and elasticity | 15 | X | $X | |
| Observability | 10 | X | $X | |
| **Total** | | **X** | **$X** | |

### Master Finding List

<the table from Step 1 — this is what makes the score auditable>

## Recommended Actions

<ordered by monthly saving, with the commitment each carries. Mutually exclusive
 alternatives grouped, with one recommended.>

## Findings by Dimension

<one subsection per dimension, including dimensions that scored 0 and why>

## Evidence

### Measured Spend
<verbatim Cost Explorer or CUR output>
### Utilization
### Configuration

## Gaps

<what could not be determined, and what would settle it>

## AWS Reference Links

<only URLs verified in this session>
```

`Current monthly spend` is **measured**, never modelled. If Cost Explorer and CUR are both unavailable,
that field is UNKNOWN and every downstream dollar figure is a model — say so in the header rather than
filling it with an estimate.

## Step 7 — What must not appear

- **A dollar figure without its arithmetic.** Forbidden: "roughly 30% cheaper", "significant savings",
  "about $500/month".
- **A hardcoded AWS price.** Read it at runtime; state Region, purchase model, source, and date.
- **A modelled figure presented as measured.** Label estimates **estimated**.
- **A recommendation the shape forbids.** Pausing a Multi-AZ cluster, Reserved Nodes on serverless,
  Manual WLM on serverless.
- **A saving that removes a control.** Reducing audit logging is a security change; `redshift-security`
  owns it.
- **Both sides of a mutually exclusive pair, summed.**
- **A verdict owned by a sibling skill.** Migration reachability is `redshift-migration-check`;
  operational health is `redshift-operation-review`; inventory is `redshift-recon`. Cite, do not re-rate.

## Step 8 — Hygiene

- Head the report with the DRAFT line above.
- Do not paste raw query text anywhere.
- Mask account IDs, cluster and workgroup names, and database, schema, and table names when the report
  will leave the account.
- Convert to HTML with the bundled script. **Do NOT generate HTML manually.**

```bash
python3 <repo>/misc/tools/report_to_html.py <report>.md
```
