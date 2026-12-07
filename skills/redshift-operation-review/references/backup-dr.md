# Area 1 — Backup and DR

**What this area rates:** whether the environment can be restored after data loss, and whether
anyone has ever proven it. Concretely: automated snapshot retention, manual snapshot hygiene,
snapshot schedules, cross-Region copy, and evidence that a restore has actually been exercised.

Area number **1** in the SKILL.md table. Finding IDs are `1.1`, `1.2`, ...

Needs SQL: **partly**. Configuration comes from the AWS API. SQL adds restore evidence only.

> This area outranks every other area. Priority order is data loss > availability > security >
> performance > cost, so a RED here goes at the top of Critical Actions regardless of what
> else the review found.

---

## Deployment branching

| Concept | Provisioned | Serverless |
|---|---|---|
| Automated backup | `AutomatedSnapshotRetentionPeriod`, 1 to 35 days, `0` disables | Recovery points, created automatically, retention is service-managed and not a customer knob |
| Point-in-time copy | Automated + manual snapshots | Recovery points + user snapshots |
| Scheduled backup | Snapshot schedule attached to the cluster | Scheduled action invoking `CreateSnapshot` |
| Cross-Region | `enable-snapshot-copy` on the cluster | Snapshot copy configuration on the namespace |
| KMS cross-Region | Snapshot copy grant required in the destination Region | Handled by the copy configuration |

**Serverless has no automated-snapshot-retention setting.** Do not rate a serverless workgroup
RED for "automated snapshot retention is 0" — the control does not exist. Rate the serverless
equivalents instead: recovery points present, at least one user snapshot or scheduled snapshot
action, and a snapshot copy configuration. Where a provisioned-only control has no serverless
equivalent at all, emit UNKNOWN with `reason: "no equivalent control on serverless"` rather
than inventing a rating.

---

## Detection

### Step 1 — Configuration (AWS API)

Prefer the Redshift MCP server for discovery. It resolves the cluster or workgroup identity
without guessing. The MCP server does not expose backup configuration, so read that from the
AWS API.

**Provisioned:**

```
aws redshift describe-clusters --cluster-identifier <id> --profile <p> --region <r>
aws redshift describe-cluster-snapshots --cluster-identifier <id> --profile <p> --region <r>
aws redshift describe-snapshot-schedules --profile <p> --region <r>
aws redshift describe-snapshot-copy-grants --profile <p> --region <r>
aws redshift describe-table-restore-status --cluster-identifier <id> --profile <p> --region <r>
```

Fields to extract from `describe-clusters`:

| Fact | Field |
|---|---|
| Automated retention (days) | `AutomatedSnapshotRetentionPeriod` |
| Default manual retention | `ManualSnapshotRetentionPeriod` |
| Cross-Region copy state | `ClusterSnapshotCopyStatus` (absent means disabled) |
| Copy destination | `ClusterSnapshotCopyStatus.DestinationRegion` |
| Copy retention | `ClusterSnapshotCopyStatus.RetentionPeriod` |
| Copy grant | `ClusterSnapshotCopyStatus.SnapshotCopyGrantName` |
| Attached schedule | `SnapshotScheduleIdentifier`, `SnapshotScheduleState` |
| Encryption | `Encrypted`, `KmsKeyId` |

**Serverless:**

```
aws redshift-serverless get-namespace --namespace-name <ns> --profile <p> --region <r>
aws redshift-serverless list-recovery-points --namespace-arn <arn> --profile <p> --region <r>
aws redshift-serverless list-snapshots --namespace-arn <arn> --profile <p> --region <r>
aws redshift-serverless list-snapshot-copy-configurations --profile <p> --region <r>
aws redshift-serverless list-scheduled-actions --profile <p> --region <r>
```

`list-snapshot-copy-configurations` accepts no namespace filter in every CLI version. If the
call rejects a filter argument, list all configurations and match on the namespace name
yourself rather than retrying with guessed flags.

### Step 2 — Restore evidence (SQL, optional)

There is no system view that records "a restore was rehearsed". Two indirect signals:

```sql
SELECT *
FROM sys_restore_state;
```

`SYS_RESTORE_STATE` reports table redistribution progress after a restore or a classic resize.
It is empty on a warehouse that has not restored recently, which is the normal case. **Empty is
not evidence that no restore ever happened** — rate the restore-rehearsal check UNKNOWN unless
you have positive evidence.

The column list in the AWS documentation includes a misspelling (`precentage_redistributed`).
Use `SELECT *` rather than naming that column, so the query does not break if the spelling is
corrected.

```sql
SELECT *
FROM sys_restore_log
ORDER BY 1
LIMIT 100;
```

`SYS_RESTORE_LOG` records restore-related table rewrite progress. Same caveat: absence proves
nothing.

For provisioned clusters, `aws redshift describe-table-restore-status` is the stronger signal —
a non-empty result means someone has restored a table from a snapshot on this cluster.

---

## Rating criteria

Emit one row per check, in table order. Check 1 is finding `1.1`, check 2 is `1.2`, and so on,
so IDs are stable across runs.

| # | Check | GREEN | AMBER | RED | UNKNOWN |
|---|---|---|---|---|---|
| 1.1 | Automated backup enabled (provisioned) | `AutomatedSnapshotRetentionPeriod` >= 7 | 1 to 6 days | `0` — automated snapshots disabled | Field not readable, or target is serverless (no equivalent control) |
| 1.2 | Recovery points present (serverless) | `list-recovery-points` returns at least one point within the last 24 hours | Recovery points exist but all older than 24 hours | No recovery points and the namespace is not new | Call denied, or target is provisioned |
| 1.3 | Manual snapshot hygiene | At least one manual snapshot with a finite retention, none stuck in `failed` | Manual snapshots exist with `ManualSnapshotRetentionPeriod` of `-1` (never expires) and no documented reason | A manual snapshot in `failed` state and no successful snapshot in the retention window | Snapshot list not readable |
| 1.4 | Snapshot schedule | A schedule is attached and `SnapshotScheduleState` is `active` | Schedule attached but `modifying` or `failed` | No schedule and automated retention is `0` | Schedule API denied |
| 1.5 | Cross-Region copy | `ClusterSnapshotCopyStatus` present with a destination Region and a finite retention, or a serverless snapshot copy configuration exists | Copy enabled but destination retention shorter than source retention | Copy not configured **and** the customer stated a cross-Region RPO requirement | Copy not configured and no stated requirement — UNKNOWN, ask |
| 1.6 | Snapshot encryption | `Encrypted: true` with a customer-managed `KmsKeyId` | `Encrypted: true` with the AWS-managed key | `Encrypted: false` | Field not readable |
| 1.7 | Cross-Region copy grant (KMS-encrypted, provisioned) | Copy enabled and `SnapshotCopyGrantName` set | Copy enabled, grant name absent, cluster encrypted with a customer-managed key — copy will fail for KMS snapshots | Not applicable as a RED on its own; roll into 1.5 | Cluster unencrypted, or grants API denied |
| 1.8 | Restore rehearsal | `describe-table-restore-status` non-empty, or the customer supplied a dated rehearsal record | Rehearsal evidence older than 12 months | Never rate RED from absence of evidence | Default. No observable signal means UNKNOWN |
| 1.9 | Documented RPO and RTO | Customer supplied both, and configuration satisfies them | Supplied, configuration does not satisfy them (this is the finding, restate the arithmetic) | Configuration cannot meet a stated RPO — for example RPO of 1 hour with automated snapshots disabled | Not supplied — UNKNOWN, and ask for them |

**1.5 deserves care.** Cross-Region copy is not universally required. Rating it RED without a
stated requirement invents a requirement on the customer's behalf. Absent a stated DR posture,
rate UNKNOWN and put the question in Gaps.

---

## Findings output

```
| ID | Area | Finding | Evidence | Rating |
|---|---|---|---|---|
| 1.1 | Backup and DR | Automated snapshot retention is 1 day | describe-clusters AutomatedSnapshotRetentionPeriod = 1 | AMBER |
| 1.5 | Backup and DR | Cross-Region snapshot copy is not configured | describe-clusters has no ClusterSnapshotCopyStatus; no DR requirement stated | UNKNOWN |
```

Evidence is the field or view that produced the value, plus the value. Never write a rating
without the field name that justifies it.

---

## Remediation (customer-run)

Every command below is for the customer to run. **Do not execute any of them.**

**1.1 RED — automated snapshots disabled (provisioned):**

```bash
# Customer runs this. Blast radius: no downtime, takes effect immediately.
# Cost: incremental snapshot storage beyond the free allowance equal to cluster size.
aws redshift modify-cluster \
  --cluster-identifier <id> \
  --automated-snapshot-retention-period 7 \
  --profile <p> --region <r>
```

**1.4 RED — no snapshot schedule:**

```bash
# Customer runs this. Blast radius: none to the running cluster. Creates a schedule object.
aws redshift create-snapshot-schedule \
  --schedule-identifier <name> \
  --schedule-definitions "rate(6 hours)" \
  --profile <p> --region <r>

# Customer runs this. Blast radius: none to query traffic. Snapshot creation is online.
aws redshift modify-cluster-snapshot-schedule \
  --cluster-identifier <id> \
  --schedule-identifier <name> \
  --profile <p> --region <r>
```

**1.5 RED — cross-Region copy required and absent:**

```bash
# Encrypted clusters first need a copy grant in the DESTINATION Region.
# Customer runs this. Blast radius: creates a KMS grant. Persistent authorization change.
aws redshift create-snapshot-copy-grant \
  --snapshot-copy-grant-name <grant> \
  --kms-key-id <destination-region-key> \
  --profile <p> --region <destination-region>

# Customer runs this. Blast radius: starts continuous cross-Region transfer.
# Cost: cross-Region data transfer plus snapshot storage in the destination Region.
aws redshift enable-snapshot-copy \
  --cluster-identifier <id> \
  --destination-region <destination-region> \
  --retention-period 7 \
  --snapshot-copy-grant-name <grant> \
  --profile <p> --region <r>
```

Serverless equivalent:

```bash
# Customer runs this. Blast radius: starts cross-Region snapshot copy for the namespace.
aws redshift-serverless create-snapshot-copy-configuration \
  --namespace-name <ns> \
  --destination-region <destination-region> \
  --snapshot-retention-period 7 \
  --profile <p> --region <r>
```

**1.6 RED — cluster not encrypted:** encryption cannot be toggled in place on every
configuration. Do not present `modify-cluster --encrypted` as a routine change. State that
enabling encryption on an existing provisioned cluster is a migration-shaped operation with a
maintenance window, and route the sizing of that window to the customer. **Requires
verification against the current documentation for the specific node type before you quote a
mechanism.**

**1.8 UNKNOWN — no rehearsal evidence:** the fix is a rehearsal, not a setting.

```bash
# Customer runs this, in a non-production account or with a throwaway identifier.
# Blast radius: creates a NEW cluster. Full compute cost until deleted. Does not touch
# the source cluster. Never restore over a production identifier.
aws redshift restore-from-cluster-snapshot \
  --cluster-identifier <dr-rehearsal-id> \
  --snapshot-identifier <snapshot> \
  --profile <p> --region <r>
```

Recommend recording the wall-clock time from restore start to first successful query. That
number is the customer's measured RTO, and it is usually the first time they have one.

---

## Edge cases and gotchas

1. **`AutomatedSnapshotRetentionPeriod` of `0` disables automated snapshots entirely.** This is
   the single highest-severity finding this skill can produce. It is also easy to miss because
   the field is present and numeric.
2. **A paused provisioned cluster still holds snapshots.** Pause does not delete backups. Do
   not report a paused cluster as unprotected without reading the snapshot list.
3. **Manual snapshots with `ManualSnapshotRetentionPeriod: -1` never expire.** That is a cost
   finding and a data-retention finding, not a backup gap. Route the cost angle to
   `redshift-cost-intelligence` rather than quantifying it here.
4. **Snapshot list pagination.** `describe-cluster-snapshots` pages. If you read one page,
   say so and do not present the count as complete.
5. **Cross-Region copy of a KMS-encrypted snapshot fails without a copy grant in the
   destination Region.** A configuration that looks enabled can be silently failing. Check for
   recent snapshots actually present in the destination before rating 1.5 GREEN; if you cannot
   check the destination Region, rate UNKNOWN.
6. **A brand-new warehouse legitimately has no snapshots yet.** Compare against
   `ClusterCreateTime` or the namespace creation date before rating.
7. **Serverless recovery-point retention is service-managed.** Its exact window **requires
   verification** against the current AWS documentation before you quote a number in a report.
   Report what `list-recovery-points` returned and the timestamps you saw, not a remembered
   retention figure.
8. **AWS Backup can also manage Redshift backups.** If the customer says they use AWS Backup,
   snapshots may be governed by a backup plan rather than cluster settings, and this area's
   API reads will understate protection. Coverage detection through AWS Backup **requires
   verification**; ask the customer instead of inferring.
9. **Zero rows from `SYS_RESTORE_STATE` and `SYS_RESTORE_LOG` mean nothing.** These views
   populate only during and shortly after a restore or classic resize, and `SYS_*` retention is
   bounded. State the window you queried.
