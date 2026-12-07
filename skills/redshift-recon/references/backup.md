# Module: backup

## What this module reports

**What recovery positions exist.** Automated snapshot retention, manual snapshots and their ages,
cross-Region copy configuration, snapshot schedules, and — for serverless — recovery points.

Facts only. Whether the retention period is adequate is `redshift-operation-review`'s call under
its backup and DR area. This module reports the number.

Needs SQL: **no**. Tier required: any — entirely control-plane.

## Detection

### Step 1 — automated retention and cluster-level settings

```
MCP:  the Redshift MCP server reports cluster configuration
CLI fallback:
  aws redshift describe-clusters --cluster-identifier <id> \
    --profile <p> --region <r> \
    --query 'Clusters[0].{Automated:AutomatedSnapshotRetentionPeriod,
             Manual:ManualSnapshotRetentionPeriod,
             SnapshotSchedule:SnapshotScheduleIdentifier,
             ScheduleState:SnapshotScheduleState,
             Window:PreferredMaintenanceWindow}'
```

**`AutomatedSnapshotRetentionPeriod: 0` means automated snapshots are disabled.** Report the zero
plainly — it is the single most consequential fact this module produces, and it also slows an
elastic resize, because elastic resize takes a snapshot first and the backup step takes longer
without a recent one.

### Step 2 — enumerate snapshots and their ages

```
CLI (provisioned):
  aws redshift describe-cluster-snapshots --cluster-identifier <id> \
    --profile <p> --region <r> \
    --query 'reverse(sort_by(Snapshots,&SnapshotCreateTime))[:20].{
             Id:SnapshotIdentifier,Type:SnapshotType,Created:SnapshotCreateTime,
             Status:Status,SizeMB:TotalBackupSizeInMegaBytes,
             Retention:ManualSnapshotRetentionPeriod,Encrypted:Encrypted}'
```

Compute and report the age of the newest **manual** snapshot in hours, not as an adjective. Two
different downstream thresholds depend on it:

- any recent `available` snapshot is a rollback position
- **classic resize to an RG or RA3 target requires a manual snapshot under 10 hours old**, and
  that snapshot must not be used for another purpose during the resize

Report `status` for each. **A snapshot that is not `available` is not a recovery position** —
`creating` and `failed` are not usable, and existence alone is misleading.

### Step 3 — cross-Region copy

```
CLI:
  aws redshift describe-clusters --cluster-identifier <id> \
    --profile <p> --region <r> \
    --query 'Clusters[0].ClusterSnapshotCopyStatus'
```

A `null` result means cross-Region copy is not configured. When present, report the destination
Region, the retention period there, and the grant name if the source is encrypted.

### Step 4 — snapshot schedule detail

```
CLI:
  aws redshift describe-snapshot-schedules \
    --schedule-identifier <id> --profile <p> --region <r> \
    --query 'SnapshotSchedules[0].{Definitions:ScheduleDefinitions,
             NextTimes:NextInvocations,State:ScheduleState}'
```

Report the cron or rate definitions verbatim. Do not translate them into prose — a
misinterpretation of a cron expression is a silent error.

### Step 5 — serverless recovery points and snapshots

Serverless has **two distinct concepts**, and conflating them is the recurring mistake here.

```
CLI:
  aws redshift-serverless list-recovery-points --namespace-name <ns> \
    --profile <p> --region <r>
  aws redshift-serverless list-snapshots --namespace-name <ns> \
    --profile <p> --region <r>
```

- **Recovery points** are created automatically **every 30 minutes and kept for 24 hours**, then
  deleted. To retain one beyond 24 hours it must be **converted to a snapshot**. Restoring a recovery
  point to a namespace **replaces all of that namespace's databases**. They are the automatic safety
  net, and nothing more.
- **Snapshots** are explicit and retained per their configured period. They are the deliberate
  recovery position.

The 30-minute interval and 24-hour retention are stated identically in the
[RecoveryPoint API reference](https://docs.aws.amazon.com/redshift-serverless/latest/APIReference/API_RecoveryPoint.html)
and the
[AWS::RedshiftServerless::RecoveryPoint CloudFormation reference](https://docs.aws.amazon.com/AWSCloudFormation/latest/TemplateReference/aws-resource-redshiftserverless-recoverypoint.html).

**A serverless namespace with recovery points and no snapshots has a 24-hour recovery horizon.**
Report it as that, not as "backups are configured". It is the single most consequential fact this
module produces for a serverless target, because the customer usually believes the automatic
mechanism is a backup strategy.

**Still read the actual values from the API rather than asserting the documented ones.** Report the
oldest and newest recovery point timestamps you observed and derive the horizon from them — a gap
wider than 30 minutes is itself a fact, and the documented interval is what *should* be happening,
not what did.

Provisioned clusters work differently and the two must not be described with the same vocabulary:
automated snapshots there are driven by data change **or** elapsed time, with a configurable
retention period, and a retention of `0` disables them entirely. Read
`AutomatedSnapshotRetentionPeriod` and any `SnapshotSchedule` rather than assuming a cadence.

## Output Schema

```yaml
backup:
  unavailable: false
  automated_retention_days: 1
  automated_snapshots_enabled: true      # false when retention is 0
  manual_retention_days: null
  snapshot_schedule:
    identifier: my-schedule
    state: ACTIVE
    definitions: ["rate(12 hours)"]
  newest_manual_snapshot:
    identifier: pre-migration-2026-08-19
    created: "2026-08-19T02:14:00Z"
    age_hours: 6.2
    status: available
    size_mb: 412000
  snapshot_count:
    manual: 3
    automated: 7
  cross_region_copy:
    enabled: false
    destination_region: null
    retention_days: null
  serverless:                            # null on provisioned
    recovery_point_count: null
    newest_recovery_point: null
    snapshot_count: null
```

Keys that do not apply to the shape are present with `null`, never absent.

## Degradation

| Situation | Emit |
|---|---|
| `describe-cluster-snapshots` denied | `snapshot_count: {unavailable: true, reason: "redshift:DescribeClusterSnapshots denied"}`, keep retention from `describe-clusters` |
| `describe-clusters` denied | whole module `unavailable: true` with the reason |
| No snapshots returned, call succeeded | `snapshot_count: {manual: 0, automated: 0}` and `newest_manual_snapshot: null`. This is a real zero and may be recorded as such. |
| Serverless calls denied | `serverless: {unavailable: true, reason: "..."}` |

The distinction in row three matters: **a confirmed zero is reportable, an unread value is not.**
Only emit `0` when the call succeeded and returned an empty list.

## Edge cases

- **`AutomatedSnapshotRetentionPeriod: 0`** is a deliberate configuration on clusters treated as
  rebuildable, not necessarily a mistake. Report the zero; the review skill decides.
- **Manual snapshots outlive the cluster.** A deleted cluster's manual snapshots remain. When
  enumerating by `--cluster-identifier`, snapshots from a prior cluster of the same name can
  appear. Report `SnapshotCreateTime` so the reader can tell.
- **Encrypted snapshots and cross-Region copy** need a snapshot copy grant in the destination
  Region. Report whether the grant name is present; a copy configured without one will fail.
- **Multi-AZ cannot be paused or resumed**, which removes the "paused, so no recent snapshot"
  explanation from consideration for that shape.
- **`BACKUP NO` relations.** Objects created with `BACKUP NO` are excluded from snapshots. For RG
  and RA3 they are included; for DC2 no-backup tables are supported and excluded. Enumerating them
  is the `storage` module's job — cross-reference rather than duplicating.
- **Size is the backup size, not the cluster size.** `TotalBackupSizeInMegaBytes` is incremental
  for automated snapshots. Do not present it as the data volume.

## Reference links

- [Amazon Redshift snapshots and backups](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-snapshots.html) — automated and manual snapshot behaviour, retention, schedules, cross-Region copy and copy grants
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — elastic resize takes a snapshot first and is slower without a recent one; the 10-hour manual snapshot prerequisite for classic resize to RG or RA3 and the restriction on reusing it; `BACKUP NO` retention differences by target node type
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — Multi-AZ cannot be paused or resumed
- [DescribeClusterSnapshots](https://docs.aws.amazon.com/redshift/latest/APIReference/API_DescribeClusterSnapshots.html) — the field list this module reads
