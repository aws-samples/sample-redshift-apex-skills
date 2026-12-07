# Layer: Audit logging

## What this layer settles

**Whether there is a record of who connected and what they ran.** Without one, an incident cannot be
investigated and a compliance control cannot be evidenced. This layer is unusual in that its absence
is invisible until the moment it is needed.

Needs SQL: **no** for configuration. Tier required: **any**.

## The two log surfaces, which are not interchangeable

| Surface | Retention | Reachable how |
|---|---|---|
| **System views** (`SYS_*`, and `STL_` on `full`) | short — a few days, bounded by disk and usage | requires database access and consumes cluster compute |
| **Audit log files** (S3 or CloudWatch Logs) | indefinite by default | no database access needed; no cluster compute |

A cluster with rich `SYS_*` history and no audit log files has **no durable record**. When the
cluster is deleted, or when the retention window closes, the evidence is gone. Rating the system
views as an audit control is the recurring error in this layer.

## Detection

### Step 1 — logging status

```
CLI (provisioned):
  aws redshift describe-logging-status --cluster-identifier <id> \
    --profile <p> --region <r>
CLI (serverless):
  aws redshift-serverless get-namespace --namespace-name <ns> \
    --profile <p> --region <r> --query 'namespace.logExports'
```

Destinations differ by shape, and this is a hard constraint rather than a preference:

| Shape | Destinations |
|---|---|
| Provisioned | Amazon S3 **or** CloudWatch Logs |
| **Serverless** | **CloudWatch Logs only** — there is no S3 destination |

That asymmetry matters beyond configuration: a provisioned cluster shipping audit logs to S3, with a
compliance pipeline reading that bucket, **has no serverless equivalent for that destination.** If a
serverless migration is planned, the pipeline needs rework. Cross-reference
`redshift-migration-check`.

### Step 2 — which log types are actually on

Three log types exist:

- **connection log** — who connected, from where, with what authentication
- **user log** — changes to user and role definitions
- **user-activity log** — the queries users and the system ran

The user-activity log is the one an investigation needs, and on **provisioned** it requires
`enable_user_activity_logging` in the parameter group **in addition to** logging being enabled:

```
CLI:
  aws redshift describe-cluster-parameters --parameter-group-name <pg> \
    --profile <p> --region <r> \
    --query 'Parameters[?ParameterName==`enable_user_activity_logging`].{Value:ParameterValue,Source:Source}'
```

Logging enabled without that parameter yields connection and user logs only. **This is the most
common false GREEN in the layer** — the console shows logging enabled and the query record does not
exist.

On serverless, `useractivitylog` is simply one of the `logExports` values; there is no separate
parameter.

### Step 3 — retention and protection of the destination

**For CloudWatch Logs:**

```
CLI:
  aws logs describe-log-groups --log-group-name-prefix /aws/redshift \
    --profile <p> --region <r> \
    --query 'logGroups[].{Name:logGroupName,RetentionDays:retentionInDays,Kms:kmsKeyId}'
```

When Redshift Serverless creates the log group it uses a default retention of **Never Expire**. From
a security standpoint that is fine; it is a cost matter for `redshift-cost-intelligence`.

`retentionInDays` shorter than the customer's stated evidence-retention requirement is a genuine
finding.

**For S3:**

```
CLI:
  aws s3api get-bucket-versioning --bucket <bucket> --profile <p> --region <r>
  aws s3api get-bucket-encryption --bucket <bucket> --profile <p> --region <r>
  aws s3api get-bucket-policy --bucket <bucket> --profile <p> --region <r>
  aws s3api get-object-lock-configuration --bucket <bucket> --profile <p> --region <r>
```

An audit log an administrator can silently delete is weak evidence. Versioning, Object Lock, and a
bucket policy denying deletes are what make it tamper-resistant. Report which are present.

Do not paste the bucket policy document verbatim if it names principals — that is customer topology.

### Step 4 — whether the record is actually being written

Configuration says logging is on. Verify something arrived:

```sql
SELECT count(*) AS events, min(event_time) AS earliest, max(event_time) AS latest
FROM sys_connection_log
WHERE event_time > dateadd(day, -7, getdate());
```

`SYS_CONNECTION_LOG` is a `SYS_*` view and works on **all three tiers**, including Multi-AZ.

An empty result with logging enabled means either nobody connected or the pipeline is broken.
Distinguish them, and if you cannot, report UNKNOWN.

### Step 5 — CloudTrail covers the control plane

Redshift audit logs cover the **data plane** — connections and queries. API calls such as
`ModifyCluster`, `AuthorizeClusterSecurityGroupIngress`, and `RestoreFromClusterSnapshot` are
**CloudTrail** events. A customer with Redshift audit logging on and no CloudTrail trail in the
Region has no record of who changed the cluster's configuration.

```
CLI:
  aws cloudtrail describe-trails --profile <p> --region <r> \
    --query 'trailList[].{Name:Name,Multi:IsMultiRegionTrail,Bucket:S3BucketName,LogFileValidation:LogFileValidationEnabled}'
```

Report presence and whether log file validation is enabled.

## Rating criteria

| Observation | Rating | Why |
|---|---|---|
| All three log types exported, `enable_user_activity_logging` on, retention meets the stated requirement, destination tamper-resistant, CloudTrail present | GREEN | An incident can be investigated |
| All three exported to CloudWatch with adequate retention, CloudTrail present | GREEN | Durable and complete |
| Logging on, `enable_user_activity_logging` **off** | AMBER | No record of what was run — the most common false GREEN |
| Only connection and user logs exported | AMBER | Access is recorded; activity is not |
| Retention shorter than the customer's stated evidence requirement | AMBER | Evidence expires before it is needed |
| S3 destination with no versioning or Object Lock | AMBER | An administrator can delete the evidence |
| No CloudTrail trail in the Region | AMBER | No record of control-plane changes |
| **Audit logging off entirely** | RED | No durable record; no investigation is possible after the fact |
| Logging enabled but `SYS_CONNECTION_LOG` empty over a period with known activity | RED | The pipeline is broken; the appearance of logging |
| `describe-logging-status` denied | **UNKNOWN** | Not GREEN — never report logging as absent from a denied call |
| Empty result and activity unknown | **UNKNOWN** | Cannot distinguish quiet from broken |

`redshift-operation-review` also rates audit logging, as one of ten operational areas. **When the
engagement is security-framed, this layer owns the verdict and that skill cites it.** Do not produce
two ratings on the same control.

## Hardening

All customer-run.

**Enable audit logging to CloudWatch Logs** — the portable choice, and the only one on serverless.

```bash
aws redshift enable-logging --cluster-identifier <id> \
  --log-destination-type cloudwatch \
  --log-exports connectionlog userlog useractivitylog \
  --profile <p> --region <r>
```

```bash
aws redshift-serverless update-namespace --namespace-name <ns> \
  --log-exports userlog connectionlog useractivitylog \
  --profile <p> --region <r>
```

**Enable user-activity logging** on provisioned. Parameter group change; **may require a reboot** to
take effect. Note that the user-activity log contains query text, which contains customer data — the
log itself becomes a sensitive artifact, and its destination needs the same protection as the data.

**Set an explicit retention** on the log group to match the evidence requirement.

```bash
aws logs put-retention-policy --log-group-name <name> \
  --retention-in-days 365 --profile <p> --region <r>
```

**Protect an S3 destination** with versioning and Object Lock, and deny `s3:DeleteObject` to
everyone except a break-glass role. Object Lock in compliance mode **cannot be removed**, including
by the account root — say so before recommending it.

**Enable a multi-Region CloudTrail trail with log file validation.**

Enabling logging incurs storage and ingestion cost. Say so; the customer is choosing to spend.

### Horizon placement

| Finding | Horizon |
|---|---|
| Audit logging off entirely | 30 days |
| Logging pipeline broken | 30 days |
| `enable_user_activity_logging` off | 30 days |
| No CloudTrail trail | 30 days |
| Retention below requirement | 60 days |
| Destination not tamper-resistant | 60 days |
| Object Lock and break-glass policy design | 90 days |

## Edge cases

- **Never report logging as off from a denied call.** UNKNOWN.
- **The user-activity log contains query text**, which contains literal customer values. Recommending
  it creates a sensitive artifact — pair the recommendation with protection of the destination.
- **Never paste log contents into the report.** Report counts, event types, and time ranges.
- **Serverless has no S3 destination and no parameter group.** Do not report either as missing.
- **`SYS_*` history is not an audit control.** It is short-lived, requires cluster access, and dies
  with the cluster.
- **This layer is fully assessable on `sys-strict`**, because `SYS_CONNECTION_LOG` is a `SYS_*` view
  and the rest is control-plane. That makes it one of the few layers Multi-AZ does not degrade.
- **A cluster that has never been connected to** legitimately has an empty connection log. Establish
  activity before rating RED.

## Findings output

| # | Layer | Finding | Rating | Exposure | Remediation | Horizon |
|---|-------|---------|--------|----------|-------------|---------|
| 1 | Audit logging | Logging enabled to S3, but `enable_user_activity_logging` is off | AMBER | No record of queries run; an incident involving data access cannot be reconstructed | Enable the parameter; a reboot may be required. Protect the destination, as the log will contain query text | 30 days |
| 2 | Audit logging | S3 destination has no versioning and no Object Lock | AMBER | An administrator with bucket write access can delete the evidence | Enable versioning and Object Lock; deny `s3:DeleteObject` except to a break-glass role | 60 days |
| 3 | Audit logging | No CloudTrail trail in the Region | AMBER | No record of who modified cluster configuration or security groups | Create a multi-Region trail with log file validation | 30 days |

## Reference links

- [Audit logging for Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-audit-logging.html) — CloudWatch Logs is the only serverless destination; `userlog`, `connectionlog`, `useractivitylog`; the log group is created with Never Expire retention
- [Use CloudWatch as a destination for Amazon Redshift audit logs](https://aws.amazon.com/blogs/big-data/using-aws-cloudwatch-as-destination-for-amazon-redshift-audit-logs/) — provisioned clusters can target S3 or CloudWatch; system tables retain two to five days; the three log file types; audit log files are stored indefinitely by default
- [How do I turn on audit logging in Amazon Redshift and Amazon Redshift Serverless](https://repost.aws/knowledge-center/redshift-audit-logging) — the `update-namespace --log-exports` path
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_CONNECTION_LOG`, `SYS_USERLOG`, `SYS_QUERY_HISTORY` availability on both shapes
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `SYS_*` views only on Multi-AZ
- [redshift-serverless-publish-logs-to-cloudwatch](https://docs.aws.amazon.com/config/latest/developerguide/redshift-serverless-publish-logs-to-cloudwatch.html) — the AWS Config rule checking that a serverless namespace publishes logs to CloudWatch
