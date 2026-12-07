# Report Generation

Calculate the readiness score and generate the report. **You MUST follow this algorithm
exactly. Do NOT interpret loosely. Every rule below is deterministic.**

## Step 1 — Build the Master Finding List first

Before any arithmetic, build this table. It is the **single source of truth** for the score,
and it goes into the report so the customer can audit the calculation.

```
| # | Category | Finding | Counting Unit | Severity | Pts | Rule Applied |
```

Rules for the list:

- **One row per finding.** Never bundle.
- **Counting unit is explicit.** "3 tables exceed the skew threshold" counted per-table is 3
  rows; counted per-finding-type is 1 row. State which, per the category's counting rule below.
- **One scoring home per finding.** A finding is scored in exactly one category. If it could
  belong to two, the category listed as its home below wins. Do not double-count.
- **Pts is the deduction after the category cap is applied**, shown alongside the raw subtotal
  when they differ.

## Step 2 — Scoring algorithm

```
score = 100

# ---- Category 1: Feature compatibility (max deduction: 25) ----
# COUNTING UNIT: each distinct capability the source uses that the target lacks or changes.
# Example: "monitoring depends on SVL_QUERY_SUMMARY" = 1 item regardless of how many
# dashboards read it.
# SCORING HOME for anything the target cannot do at all.
feature_deduction = 0
for each capability_gap:
    if gap_is_blocking:            feature_deduction += 10   # no equivalent, workload breaks
    elif gap_requires_rework:      feature_deduction += 4    # equivalent exists, work needed
    else:                          feature_deduction += 2    # behavioral difference to note
feature_deduction = min(feature_deduction, 25)

# ---- Category 2: Capacity sizing (max deduction: 20) ----
# COUNTING UNIT: each sizing dimension that is unresolved or out of range.
# Dimensions: storage headroom, compute shape, RPU range (serverless target only).
sizing_deduction = 0
if target_shape_not_determined:
    sizing_deduction += 10        # no target named and describe-node-configuration-options unread
if storage_would_exceed_target_capacity:
    sizing_deduction += 10        # ALSO hard blocker (see below)
if projected_disk_utilization_above_80_pct:
    sizing_deduction += 5         # tight but not blocking
if serverless_target and max_rpu_unset:
    sizing_deduction += 3         # uncapped scaling is a cost exposure, not a blocker
if no_validation_planned:
    sizing_deduction += 5         # Test Drive not in the plan
sizing_deduction = min(sizing_deduction, 20)

# ---- Category 3: Resize path (max deduction: 15) ----
# COUNTING UNIT: binary per path property. SCORING HOME for downtime-shape findings.
resize_deduction = 0
if elastic_resize_unavailable:
    resize_deduction += 8         # falls back to snapshot-restore or classic; longer downtime
if source_is_single_node:
    resize_deduction += 3         # elastic resize does not support single-node clusters,
                                  # so the only paths are classic resize or snapshot-restore
if continuous_writes and path_is_snapshot_restore:
    resize_deduction += 4         # post-snapshot data must be copied separately
if endpoint_pinned_by_dns and path_creates_new_cluster:
    resize_deduction += 3         # rename or cutover step required
resize_deduction = min(resize_deduction, 15)

# ---- Category 4: Data readiness (max deduction: 15) ----
# COUNTING UNIT: each distinct defect TYPE, not each affected table.
# Example: "12 tables have stale statistics" = 1 item, severity scaled by breadth.
data_deduction = 0
for each defect_type:
    if affects_over_25_pct_of_tables_by_size:  data_deduction += 5
    else:                                      data_deduction += 2
data_deduction = min(data_deduction, 15)

# ---- Category 5: Deprecated features (max deduction: 10) ----
# COUNTING UNIT: each distinct deprecated feature in use.
# SCORING HOME for anything with an announced end date, independent of this migration.
deprecated_deduction = 0
for each deprecated_feature_in_use:
    if end_date_within_12_months:  deprecated_deduction += 5
    else:                          deprecated_deduction += 2
deprecated_deduction = min(deprecated_deduction, 10)

# ---- Category 6: Workload fit (max deduction: 10) ----
# COUNTING UNIT: each fit concern. Price-performance risk, not a blocker.
workload_deduction = 0
if serverless_target and workload_is_steady_state_24x7:
    workload_deduction += 4       # serverless economics favor intermittent workloads
if provisioned_target and workload_is_highly_intermittent:
    workload_deduction += 4
if concurrency_profile_unmeasured:
    workload_deduction += 3
if serverless_target and manual_wlm_in_use:
    workload_deduction += 3       # SCORING HOME is Cat 1 if it blocks; here only if it is
                                  # a tuning-loss concern rather than a hard gap.
                                  # Pick ONE. Do not score in both.
workload_deduction = min(workload_deduction, 10)

# ---- Category 7: Operational prerequisites (max deduction: 5) ----
prereq_deduction = 0
if no_recent_snapshot:            prereq_deduction += 2
if not_managed_as_code:           prereq_deduction += 2
if no_rollback_plan:              prereq_deduction += 2
prereq_deduction = min(prereq_deduction, 5)

# ---- Final ----
total_deductions = (feature_deduction + sizing_deduction + resize_deduction
                    + data_deduction + deprecated_deduction + workload_deduction
                    + prereq_deduction)
score = max(0, 100 - total_deductions)

# ---- Hard Blocker Override (apply AFTER arithmetic) ----
# If ANY hard blocker is present, the migration cannot proceed safely.
# Cap at 59 (NOT READY) regardless of the arithmetic result.
#
# Hard blockers (exhaustive list):
#   1. Cluster status != available  (assessment STOPS in Step 0 Action 3; no score produced)
#   2. Target node type not orderable in the region
#   3. Storage would exceed the target configuration's capacity
#   4. A capability the workload depends on has NO equivalent on the target
#   5. Source patch version below the documented minimum for the target node size
#      (RA3 -> rg.xlarge/rg.4xlarge needs P201+; RA3 -> rg.large/rg.12xlarge needs P202+;
#       DC2 -> RG has no patch prerequisite)
#   6. No resize path available at all (elastic unavailable AND snapshot-restore infeasible)
#   7. Required IAM permissions missing, so a category could not be assessed
#      (assessment STOPS in Step 0 Action 4; no partial score)
has_hard_blocker = False
if target_node_type_not_orderable_in_region:      has_hard_blocker = True
if storage_exceeds_target_capacity:               has_hard_blocker = True
if any capability_gap_is_blocking:                has_hard_blocker = True
if source_patch_below_target_minimum:             has_hard_blocker = True
if no_resize_path_available:                      has_hard_blocker = True

if has_hard_blocker:
    score = min(score, 59)
```

### Not hard blockers — do not treat them as such

- **Elastic resize unavailable.** A longer-downtime path still exists. Scored, not capped.
- **vCPU or memory lower on the target.** RA3 separates compute from storage; a headline
  reduction is not a regression by itself. Do not score it as a gap and do not reassure that
  it is fine — Test Drive settles it.
- **`max_rpu` unset on a serverless target.** A cost exposure, not a migration blocker.
- **Deprecated features with a distant end date.** Real, scored, not blocking.

## Step 3 — Score reconciliation (hard gate)

Before writing the report header, verify:

```
score_in_header == 100 - sum(Pts column in Master Finding List)
```

If a hard blocker capped the score, the equality does not hold. In that case state **both**
numbers explicitly:

> Arithmetic score: 83. Hard blocker present (storage exceeds target capacity) → capped to 59.

**Do not write a score you cannot reconcile.** If the equality fails and no hard blocker
applies, you have a counting error — go back to the Finding List.

## Step 4 — Cross-check before writing counts

Before writing any count into the report, return to the raw data and enumerate the items by
name. Confirm the enumeration matches the count. **Do not write a count from memory.**

## Step 5 — No hallucinated numbers

Every quantitative claim needs derivable arithmetic, shown inline or in a comment:

- Allowed: "storage is 8.7 TB against a target capacity of 8.0 TB" — both values were read.
- Allowed: "12 of 240 tables by count, 31% by size" — show the size arithmetic.
- **Not allowed**: "roughly 40% faster", "about 30% cheaper", "should improve significantly".

If you cannot derive it, omit the number and describe the finding qualitatively. Direct the
customer to Redshift Test Drive for measured performance and price comparisons.

## Step 6 — Report structure

Section order is a **contract, not a suggestion**. Write every section; if one is empty, write
the placeholder rather than dropping the heading.

```markdown
# Redshift Migration Readiness Assessment

| | |
|---|---|
| Target | <cluster-identifier or workgroup-name> |
| Region | <region> |
| Account | <12-digit, masked if shared externally> |
| Migration | <DC2 -> RA3 | Provisioned -> Serverless> |
| Source shape | <node type x count, or RPU range> |
| Target shape | <node type x count, or RPU range> |
| Source status | <ClusterStatus> |
| Assessment date | <YYYY-MM-DD HH:MM> |

## Readiness Score: XX% — [RATING]

### Score Breakdown

| Category | Max | Deducted | Notes |
|---|---|---|---|
| Feature compatibility | 25 | X | |
| Capacity sizing | 20 | X | |
| Resize path | 15 | X | |
| Data readiness | 15 | X | |
| Deprecated features | 10 | X | |
| Workload fit | 10 | X | |
| Operational prerequisites | 5 | X | |
| **Total deducted** | | **X** | |

<state the hard-blocker cap here if it applied, with both numbers>

### Master Finding List

<the table from Step 1 — this is what makes the score auditable>

## Blockers

<hard blockers only. If none: "No blockers identified.">

## Critical Actions

<HIGH severity, non-blocking. If none: "None.">

## Recommended Actions

<MEDIUM severity. If none: "None.">

## Informational Findings

<LOW severity and observations. If none: "None.">

## Evidence

### Source Configuration
### Target Configuration Options
<verbatim from describe-node-configuration-options>
### Capability Comparison
### Table and Data Summary
### Workload Profile

## Migration Plan

<ordered steps with pre-filled AWS CLI commands, marked customer-run.
 MUST include a validation step naming Redshift Test Drive before the production move.
 MUST include the rollback position for each step.>

## Gaps

<what could not be determined, and what would settle it>

## AWS Reference Links

<only URLs verified in this session>
```

### Why this order

Blockers and actions precede Evidence because the reader opens the report to answer "what do
I need to do?", not "what did the tool find?". Evidence exists to support the actions, so it
sits behind them.

## Step 7 — Migration Plan requirements

The plan is the part the customer acts on. It **MUST**:

- Order steps so that prerequisites precede the move
- Give the exact AWS CLI command per step, with the customer's actual identifiers filled in
- State the **rollback position** at each step — what is still reversible, and where the point
  of no return sits
- Include a **Redshift Test Drive validation step** before the production move
- State the downtime shape for the chosen resize path
- Include a post-migration verification step (endpoint reachable, row counts, a workload smoke test)
- Be marked, in full, as **customer-run**. The agent executes none of it.

## Step 8 — Labels and hygiene

- Head the report: **`DRAFT — for review. Validate every finding against your environment
  before acting.`**
- Do not paste raw query text anywhere in the report. Normalize or omit.
- Do not include database, schema, or table names in a report intended to leave the account
  without saying they are customer-identifying.
- Convert to HTML with the bundled script. **Do NOT generate HTML manually.**

```bash
python3 <repo>/misc/tools/report_to_html.py <report>.md
```
