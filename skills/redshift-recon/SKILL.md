---
name: redshift-recon
description: Amazon Redshift environment reconnaissance — reports the raw FACTS of a provisioned cluster or serverless workgroup. Covers inventory (node type, RPU, version, track), networking (VPC, public access), security facts (encryption, audit logging, IAM roles, RBAC, RLS/masking), configuration (parameter group, WLM), storage (table design, skew, unsorted, stats), backup (snapshots, retention, cross-region copy), workload (query volume, queue time, loads), integrations (datashares, external schemas, materialized views), and CloudWatch utilization. Use to discover or document current state — "what am I running", "tell me about our setup", inventory before a migration or review. Reports facts only; it does not score, rate, plan, or recommend, and overlapping facts with other skills is fine. Route elsewhere for a JUDGMENT — GREEN/AMBER/RED audits (redshift-operation-review), 0-100 cost scoring (redshift-cost-intelligence), migration readiness (redshift-migration-check), one query's bottleneck (redshift-query-tuning).
allowed-tools: Read, Grep, Glob
---

# Redshift Reconnaissance

## Overview

Discover and document the current state of an Amazon Redshift environment. This skill
answers **what is there**, in a structured form the judgment skills consume as input.

It renders no verdict. No scores, no ratings, no recommendations. If a fact looks bad, report
the fact and let a judgment skill call it.

> Access Model: **read-only**. `Describe*`/`List*`/`Get*` AWS APIs and `SELECT` against
> system views. See [`../../rules/AGENTS.md`](../../rules/AGENTS.md).

## Access path

This skill reads facts live from the target, read-only, across two AWS surfaces:

- **SQL** — `SYS_*` / `SVV_*` system views via the Redshift MCP `execute_query` (preferred)
  or the AWS CLI `aws redshift-data execute-statement` fallback.
- **Control plane** — `Describe*` / `List*` / `Get*` AWS APIs for anything the system views
  cannot see (snapshots, CloudWatch metrics, VPC/SG, KMS, parameter groups, IaC state).

Both surfaces are required for a complete recon. The SQL side reads table design, workload,
and integrations; the API side reads backup, monitoring, networking, encryption, sizing, and
maintenance state. A module with only one surface available emits `unavailable: true` +
`reason:` for the missing side rather than reporting a partial fact.

## When to use

- "What are we running?" / "Tell me about our Redshift setup"
- "Document the current state before we migrate"
- "I just inherited this warehouse — what's in it?"
- Inventory input for an operational review, cost assessment, or migration check

**Do NOT use for:**

- Scoring, rating, or auditing — that is `redshift-operation-review` (GREEN/AMBER/RED),
  `redshift-cost-intelligence` (0-100 Cost Score), or `redshift-migration-check`
  (readiness + hard blockers). Recon discovers *what version and node type you are on*; it
  does NOT assess whether you *should* change them.
- Diagnosing one slow query — that is `redshift-query-tuning`.
- Design advice with no live environment — that is `redshift-best-practices`.
- Creating or modifying anything. This skill is read-only.

## Step 0 — Pre-flight

**Action 1 — Establish the deployment type.**

**STOP.** Provisioned and serverless differ in API surface and available system views. Do not
proceed until this is settled.

```
MCP:  the Redshift MCP server discovers clusters and workgroups and reports which is which
CLI fallback:
  # DescribeClusters. The redshift service has no "list-clusters" operation; asking for one exits
  # 252 with "Invalid choice". Omit --cluster-identifier to get every cluster in the Region.
  aws redshift describe-clusters --profile <p> --region <r> \
    --query 'Clusters[].{Id:ClusterIdentifier,Status:ClusterStatus,Node:NodeType,Nodes:NumberOfNodes,Version:ClusterVersion}'
  # Serverless does use list-*; the two services do not share a naming convention.
  aws redshift-serverless list-workgroups --profile <p> --region <r> \
    --query 'workgroups[].{Name:workgroupName,Status:status,Base:baseCapacity,Max:maxCapacity}'
```

- Both empty → **STOP.** Report that no Redshift resources were found in this
  account/region and ask for the correct profile and region.
- Multiple found and the request named none → **STOP.** List them and ask which to assess.
  Do NOT pick the first, newest, or largest.
- One found → proceed, stating explicitly which one you are documenting.

**Action 2 — Confirm the target is in a readable state.**

For a provisioned cluster, check `ClusterStatus`. If it is not `available`, say so and note
that some checks may be unavailable. Recon does not require `available` the way a migration
does — report what you can and mark the rest `unavailable`.

**Action 3 — Determine the system-view tier.**

This gates every SQL check downstream.

| Target | Tier | Available |
|---|---|---|
| Provisioned, Multi-AZ | `sys-strict` | `SYS_*` **only** — `STL_/STV_/SVL_/SVCS_/SVV_` are all **disabled** |
| Serverless workgroup | `sys-only` | `SYS_*` + a subset of `SVV_*` |
| Provisioned, single-AZ | `full` | `SYS_*`, all `SVV_*`, plus `STL_/STV_/SVL_/SVCS_` |

Three tiers, not two. **Multi-AZ is stricter than serverless**, and conflating them is the
error that matters: a Multi-AZ deployment supports `SYS_*` monitoring views only, so `SVV_`
is gone as well. Any module whose only source is an `SVV_` view has **no path** on
`sys-strict` and must emit `unavailable: true` + `reason:` rather than substituting a
`SYS_*` view and reporting partial fields.

Detect Multi-AZ from the cluster description (`AvailabilityZoneRelocationStatus` /
`MultiAZ` fields) before assuming the `full` tier. **When in doubt, use the stricter tier** —
`SYS_*` works everywhere, and a failed `SVV_`/`STL_` query is a wasted round trip.

Source: [Setting up Multi-AZ deployment — Limitations](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html).

**Action 4 — Confirm SQL reachability, and degrade cleanly if absent.**

Some modules need SQL; others need only the AWS API. Attempt one cheap SQL call
(`SELECT current_database();`). If it fails:

- Report the reason (no Data API permission, no credentials, network path, missing DB role).
- **Continue with the API-only modules.** Emit the SQL-dependent modules with
  `unavailable: true` and a `reason:` — never omit the key, and never report `null` or
  `count: 0` as though the fact were absent rather than unmeasured.

**Action 5 — Note the visibility ceiling.**

By default a regular database user sees only their own rows in user-visible system views.
Viewing other users' queries requires the `SYS:MONITOR` role. If query-history counts look
implausibly low, this is the likely cause — record it as a caveat on the `workload` module
rather than reporting a low number as fact.

Granting `SYS:MONITOR` is a persistent write. **Surface the command; do not run it:**

```sql
-- run by the customer, out of band
GRANT ROLE sys:monitor TO "IAM:<role-or-user-name>";
```

When the assessing identity has no read-only role yet, point the customer at
[diagnostic-role.md](references/diagnostic-role.md) — the least-privilege setup for the
diagnostic role, this grant included, with the queries that verify writes are refused.

**Action 6 — Calibrate the observation window.** Before running any workload-derived module,
probe the visibility ceiling and the actual data range with one cheap query:

```sql
SELECT COUNT(DISTINCT user_id) AS distinct_users,
       MIN(start_time)         AS earliest,
       MAX(start_time)         AS latest,
       COUNT(*)                AS queries_in_window
FROM   sys_query_history
WHERE  start_time >= DATEADD(day, -30, GETDATE());
```

- `distinct_users = 1` while the environment is clearly multi-user ⇒ `SYS:MONITOR` did not
  take effect for the connecting identity, and every workload-derived fact is scoped to that
  one user. Record it as a caveat on the `workload` module — do not report the low count as
  fact.
- `earliest` later than `now − 30d` ⇒ the effective window is shorter than requested (`SYS_*`
  retention or a young cluster). State the real window on every time-bounded finding.

## Modules

Ten modules. Each has a reference file with the exact MCP calls, CLI fallbacks, edge cases,
and an Output Schema.

**Loading the reference file is mandatory, not advisory.** Read the row's file before running
its checks. The verified API calls, SQL, and edge cases live there — a check run from memory
is how a command that does not exist reaches a customer report.

| Module | Answers | Needs SQL | Reference |
|---|---|---|---|
| `inventory` | What compute, what version, what track | no | [inventory.md](references/inventory.md) |
| `networking` | Where it sits, who can reach it | no | [networking.md](references/networking.md) |
| `security` | Encryption, logging, identity, authorization | partly | [security.md](references/security.md) |
| `configuration` | Parameter group, WLM shape | no | [configuration.md](references/configuration.md) |
| `storage` | Table design, skew, sort health, stats | yes | [storage.md](references/storage.md) |
| `backup` | Snapshots, retention, cross-region copy | no | [backup.md](references/backup.md) |
| `workload` | Query volume, queue time, loads | yes | [workload.md](references/workload.md) |
| `integration` | Datashares, external schemas, MVs, zero-ETL | yes | [integration.md](references/integration.md) |
| `utilization` | CPU, storage, connections, RPU consumption | no | [utilization.md](references/utilization.md) |
| `iac` | Whether it is managed as code | no | [iac.md](references/iac.md) |

### Execution mode

| Scenario | Mode | Why |
|---|---|---|
| Full recon (3+ modules) | **subagents, spawned in a single message** | context isolation and true parallelism |
| One targeted module | inline | spending a whole turn on a one-line answer is waste |
| No Agent tool available | inline, in module order | subagents unsupported |

Each subagent gets: the target identifier, the deployment type, the system-view tier, and
the instruction to read `agents/<module>-recon.md` plus `references/<module>.md` and return
YAML only.

### Aggregation rules

- The shared `target:` block appears in every module's output. **De-duplicate it into one.**
  If two modules disagree on a shared fact, do NOT silently pick one — emit both and flag
  the disagreement.
- Module output is **verbatim** per the Output Schema in its reference file. Do not reshape,
  rename, reorder, or drop fields.
- A failed module emits `unavailable: true` + `reason:`. It never omits keys.

## Output

Two artifacts in the workspace:

- `redshift-recon-<target>-<YYYY-MM-DD>-<HHMM>.md` — the human-readable report
- `redshift-recon-<target>-<YYYY-MM-DD>-<HHMM>.yaml` — the machine-readable inventory that
  judgment skills consume

`allowed-tools` pre-approves only file reads (`Read`, `Grep`, `Glob`). Every `aws` call,
including the `aws redshift-data execute-statement` SQL fallback, and writing these files ask
the user first. That prompt is intended.

Report structure is fixed. See [report-format.md](references/report-format.md).

## Rules

1. **Do NOT call any tools when this skill is first activated.** Wait for the user to ask.
2. **Do NOT hardcode or guess identifiers.** Always discover by listing first.
3. **Do NOT retry a failed command more than once.** Report the failure and move on.
4. **Always read the module's reference file before running its checks.**
5. **Never render a verdict.** No "this is misconfigured", no severity, no recommendation.
   Report `publicly_accessible: true` as a fact; let `redshift-security` judge it.
6. **Never execute a write.** No DDL, no DML, no mutating AWS API.
7. **Use at least 120 second timeouts** for SQL and CloudWatch calls.
8. **Normalize or omit query text.** Never paste raw SQL from `SYS_QUERY_TEXT` into output.

## Gotchas

1. **`STL_/STV_/SVL_/SVCS_` are provisioned single-AZ only** — disabled on Multi-AZ and
   absent on serverless. Check the tier in Step 0 Action 3 before reaching for them.
   **`SVV_` is also disabled on Multi-AZ**, which is easy to miss because it *is* available
   on serverless. Multi-AZ is `SYS_*` only.
2. **`SVV_ALTER_TABLE_RECOMMENDATIONS` is superuser-only.** A non-superuser gets zero rows,
   not an error. Report `unavailable` with the reason rather than "no recommendations".
3. **Row visibility is per-user by default.** Without `SYS:MONITOR`, query-history counts
   reflect only the connected user. A low number is not evidence of a quiet cluster.
4. **`SYS_*` retention is bounded.** A time window older than the retention period returns
   zero rows with no error. State the window you queried in the report.
5. **Recommendations disappear once applied.** `SVV_ALTER_TABLE_RECOMMENDATIONS` drops a row
   after Redshift or an admin applies it, so an empty result can mean "healthy" or "already
   handled" — it is not evidence that the table was never flagged.
6. **Serverless has no node count.** Report `base_capacity` / `max_capacity` in RPU and
   leave node fields `null`. Do not synthesize an equivalent node count.
7. **`SVV_TABLE_INFO` only shows tables visible in the current session's database.** A
   multi-database warehouse needs one pass per database.
8. **Cluster-level CloudWatch metrics aggregate leader and compute nodes.** Interpret
   `CPUUtilization` at the `ClusterIdentifier` dimension with that in mind; use `NodeID`
   for per-node truth.

## Surfaces

- **Claude/Kiro skill:** this file (`SKILL.md`)
