# Report Format

Defines the shared `target:` block every module emits, and the structure of the two output
artifacts.

## The shared `target:` block

Every module emits this block. The main agent de-duplicates it into one.

```yaml
target:
  deployment_type: provisioned | serverless
  identifier: <cluster-identifier | workgroup-name>
  region: <region>
  account_id: <12-digit>          # customer-identifying; mask if shared outside the account
  status: <status string>
  system_view_tier: full | sys-only | sys-strict
  sql_reachable: <bool>
  visibility_unrestricted: <bool> # true when SYS:MONITOR or equivalent is in effect
```

**If two modules disagree on a shared fact, do NOT silently pick one.** Emit both values and
flag the disagreement:

```yaml
target:
  status:
    conflict: true
    values:
      - value: available
        reported_by: inventory
      - value: modifying
        reported_by: backup
```

A disagreement usually means the environment changed mid-recon. That is worth surfacing.

## Degradation contract

Three distinct situations, three distinct encodings. Never collapse them.

| Situation | Encoding |
|---|---|
| The fact was read and is absent | the real value: `null`, `[]`, or `0` |
| The fact does not apply to this deployment type | `null` |
| The fact could not be read | `unavailable: true` + `reason:` at the module or field level |

```yaml
storage:
  unavailable: true
  reason: "SQL not reachable: no Data API permission for this identity"
```

**Never emit `count: 0` for something you could not measure.** Zero is a finding; unmeasured
is not. A judgment skill consuming this file will treat a zero as evidence.

## Artifact 1 — the YAML inventory

`redshift-recon-<target>-<YYYY-MM-DD>-<HHMM>.yaml`

Machine-readable, consumed by the judgment skills. Top-level keys:

```yaml
meta:
  generated_at: <ISO8601>
  generated_by: redshift-recon
  observation_window: <e.g. "30 days" for the workload/utilization modules>
  modules_run: [<module name>, ...]
  modules_unavailable:
    - module: <name>
      reason: <string>

target: {...}

inventory: {...}
networking: {...}
security: {...}
configuration: {...}
storage: {...}
backup: {...}
workload: {...}
integration: {...}
utilization: {...}
iac: {...}
```

Module blocks are **verbatim** per each module's Output Schema. Do not reshape, rename,
reorder, or drop fields to make the file tidier — downstream skills key off these names.

## Artifact 2 — the markdown report

`redshift-recon-<target>-<YYYY-MM-DD>-<HHMM>.md`

Human-readable. Section order is fixed:

```markdown
# Redshift Environment Reconnaissance

| | |
|---|---|
| Target | <identifier> |
| Deployment | provisioned cluster | serverless workgroup |
| Region | <region> |
| Account | <12-digit, masked if shared externally> |
| Status | <status> |
| System view tier | <full \| sys-only \| sys-strict> |
| Observation window | <window> |
| Discovered | <YYYY-MM-DD HH:MM> |

> This is a factual inventory. It contains no ratings, scores, or recommendations.
> For a verdict, run redshift-operation-review, redshift-cost-intelligence,
> or redshift-migration-check against this output.

## Coverage

| Module | Status | Note |
|---|---|---|
| inventory | complete | |
| storage | complete | |
| workload | partial | visibility limited to the connected user |
| integration | unavailable | SQL not reachable |

## At a glance
   # single target: the defining facts as a short list
   # 2+ targets: the Fleet inventory table (one row per target)

## Compute
## Networking
## Security Configuration
## Cluster Configuration
## Storage and Table Design
## Backup and Snapshots
## Workload
## Integrations
## Utilization
## Infrastructure as Code

## Facts Not Established

| Fact | Why | What would establish it |
```

### The Coverage table is mandatory

It goes **first**, before any findings. A reader must be able to see how much of the recon
actually ran before they read what it found. A report that looks complete but silently skipped
three modules is worse than one that says so.

Values: `complete`, `partial` (with what was limited), `unavailable` (with the reason).

### "At a glance" is the reader's entry point

Directly after Coverage, before the per-module sections, give the reader the **shape of the
environment in one screen**. It is facts only — counts, sizes, versions, windows — with **no
adjectives, no severity, no verdict** (the facts-only rule below still governs). It restates
values that also appear in the module sections; that duplication is deliberate and fine.

For a **single target**, a short list of the defining facts:

```markdown
## At a glance

- **Deployment:** serverless workgroup `analytics-wg` · region `ap-northeast-1`
- **Compute:** base 64 RPU → max 256 RPU (observed)
- **Storage used:** 7.3 TB
- **Tables:** 125 (1 database)
- **Observation window:** 2026-08-05–08-13 (~7 days)
```

### Fleet inventory (2+ targets) is mandatory

When the recon covers **more than one workgroup or cluster**, the "At a glance" section is a
**Fleet inventory table — one row per target** — instead of the single-target list. It replaces
repeating the same facts inside every per-module section, and it is what lets a reader hold a
five-workgroup environment in their head. Columns are facts that exist for every target; adapt
them to the deployment shape (RPU for serverless, node type/count for provisioned):

```markdown
## At a glance — fleet inventory

| Target | Role | base→max RPU / nodes | Storage used | Tables | Workload headline (window) |
|--------|------|----------------------|-------------:|-------:|----------------------------|
| wg-a   | ingest batch | 128→256 | 130 TB | ~130 | medium max ~61 min |
| wg-b   | BI serving   | 168→657 | 15 TB  | 0 (datashare+Spectrum) | large 826 q |
| wg-c   | extract      | 64→64   | 0.3 TB | ~130 | small 45,865 q |
```

Still facts only: report `0 tables (datashare + Spectrum only)`, not "under-used". The
per-module sections that follow keep their fixed order and carry the detail; the fleet table is
the index into them. A shared fact that differs across targets is a per-row value here, not a
single blended number.

### The disclaimer is mandatory

The blockquote under the metadata table stays. `redshift-recon` renders no verdict, and a
reader who mistakes an inventory for an assessment will draw conclusions the data does not
support.

### "Facts Not Established" is mandatory

Close every report with it, even when empty ("All attempted facts were established."). It is
where a downstream reader learns the limits of the input they are about to score.

## Rules for the markdown body

- **State facts, not judgments.** `unsorted: 62%` is a fact. "needs VACUUM" is a verdict that
  belongs to another skill. This holds even when the fact is alarming — report
  `publicly_accessible: true` plainly and let `redshift-security` rate it.
- **No severity, no color, no ordering by badness.** Sections run in the fixed order above.
- **Every fact carries its evidence** — the AWS API field or the system view and column it came
  from. A downstream skill that cannot trace a fact cannot use it.
- **Never paste raw query text.** Normalize: collapse whitespace, replace literals with `?`,
  truncate. This applies to any workload examples in the report.
- **State the observation window** wherever a time-bounded fact appears. A 30-day query count
  and a 7-day query count are different facts.
- **Cap long lists** at a stated limit and set `truncated: true` with the total. Never silently
  truncate.
- **Mask the account ID** if the report will be shared outside the account, and say that you
  masked it.

## HTML conversion

Recon output is usually consumed as markdown and YAML. If the customer wants HTML:

```bash
python3 <repo>/misc/tools/report_to_html.py <report>.md
```

**Do NOT generate HTML manually.**
