# Area: Monitoring

## What this area settles

**Whether an operator would find out that something is wrong before a user reports it.** Audit
logging, CloudWatch alarms, log retention, and whether the monitoring queries the customer relies
on will keep working.

Needs SQL: **no**. Tier required: **any** — control-plane and CloudWatch only.

## Detection

### Step 1 — audit logging

```
CLI (provisioned):
  aws redshift describe-logging-status --cluster-identifier <id> \
    --profile <p> --region <r>
CLI (serverless):
  aws redshift-serverless get-namespace --namespace-name <ns> \
    --profile <p> --region <r> --query 'namespace.logExports'
```

Destinations differ by shape, and this is a hard difference rather than a preference:

| Shape | Destinations |
|---|---|
| Provisioned | Amazon S3 **or** CloudWatch Logs |
| Serverless | **CloudWatch Logs only** |

Three log types exist: connection log, user log, and user-activity log. The user-activity log is
the one that records the queries users and the system run, and on provisioned it requires
`enable_user_activity_logging` in the parameter group as well as logging being enabled — check
both. Logging enabled without that parameter yields connection and user logs only.

When Redshift Serverless creates a CloudWatch log group it uses a default retention of **Never
Expire**. That is a cost consideration rather than a monitoring gap — cite
`redshift-cost-intelligence` rather than rating it here.

### Step 2 — CloudWatch alarms actually pointed at this target

```
CLI:
  aws cloudwatch describe-alarms-for-metric \
    --namespace AWS/Redshift --metric-name CPUUtilization \
    --dimensions Name=ClusterIdentifier,Value=<id> \
    --profile <p> --region <r>
```

Enumerate alarms for the metrics that matter operationally: CPU utilization, percentage disk space
used, database connections, health status, and — on serverless — RPU consumption.

Two checks that are easy to skip and produce a false GREEN:

- **Does the alarm have an action?** An alarm with an empty `AlarmActions` fires into nothing. It
  looks like monitoring and is not.
- **Is `TreatMissingData` sensible?** `notBreaching` on a health metric means a cluster that stops
  reporting looks healthy.

Also confirm the metric names exist before concluding an alarm is missing:

```
aws cloudwatch list-metrics --namespace AWS/Redshift \
  --dimensions Name=ClusterIdentifier,Value=<id> --profile <p> --region <r>
```

**The two namespaces do not have equivalent metrics, so the alarm baseline differs by shape.** Rating
a serverless workgroup RED for a missing `PercentageDiskSpaceUsed` alarm is wrong — that metric does
not exist there.

| Shape | Namespace | Alarm on |
|---|---|---|
| Provisioned | `AWS/Redshift`, dimension `ClusterIdentifier` | `CPUUtilization`, `PercentageDiskSpaceUsed`, `HealthStatus`, `DatabaseConnections` |
| Serverless | `AWS/Redshift-Serverless`, dimension `Workgroup` | `ComputeCapacity`, `ComputeSeconds`, `QueriesFailed`, `DatabaseConnections`, and `UsageLimitConsumed` where a usage limit exists |
| Serverless storage | `AWS/Redshift-Serverless`, dimension **`Namespace`** | `DataStorage` |

Serverless metric names and dimension sets are verified against
[Audit logging for Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-audit-logging.html);
the full table is in
[`../../redshift-recon/references/utilization.md`](../../redshift-recon/references/utilization.md),
which owns it.

**Compute metrics carry `Workgroup`, data and storage metrics carry `Namespace`.** An alarm
configured on `DataStorage` with a `Workgroup` dimension never fires. That is a worse finding than a
missing alarm, because it looks present — check the dimension on every serverless alarm, not just
its existence.

Still run `list-metrics` first and rate against what the target actually publishes. **Do not report
an alarm as missing for a metric that does not exist on that shape.**

### Step 3 — event subscriptions

```
CLI:
  aws redshift describe-event-subscriptions --profile <p> --region <r>
```

Event subscriptions cover cluster lifecycle events that CloudWatch metrics do not — resize
started and completed, snapshot failures, node failures, maintenance events. A cluster with metric
alarms and no event subscription misses the operational events entirely.

### Step 4 — whether the customer's own monitoring will survive

This is the check most reviews omit, and it is the one with a deadline attached.

Establish which system view families the customer's dashboards and jobs query:

```sql
SELECT count(*) AS legacy_view_hits
FROM sys_query_history
WHERE start_time > dateadd(day, -30, getdate())
  AND (query_text ILIKE '%stl\_%' OR query_text ILIKE '%svl\_%'
       OR query_text ILIKE '%stv\_%' OR query_text ILIKE '%svcs\_%');
```

Do not paste the matched `query_text` into the report — it can carry literal customer values.
Report the count and, if identifiable, the querying user.

Why it matters: `STL_`, `STV_`, `SVL_`, and `SVCS_` exist only on **provisioned single-AZ**. A move
to serverless or Multi-AZ silently breaks any dashboard built on them, and `SVV_` breaks on Multi-AZ
too. `SYS_*` works everywhere and is the portable choice. If the customer has any plan to change
shape, legacy-view dependence in monitoring is an AMBER now and a RED later.

This requires `SYS:MONITOR`, or the count reflects only the caller's own queries.

## Rating criteria

| Observation | Rating | Why |
|---|---|---|
| Audit logging on with an appropriate destination, alarms on CPU / disk / connections with actions attached, event subscription present | GREEN | An operator finds out before a user does |
| Audit logging on, alarms present with actions, no event subscription | AMBER | Lifecycle and snapshot failures go unnoticed |
| Alarms exist but `AlarmActions` is empty | AMBER | Fires into nothing; the appearance of monitoring |
| `TreatMissingData: notBreaching` on a health or disk metric | AMBER | A silent cluster reads as healthy |
| Audit logging enabled but `enable_user_activity_logging` off | AMBER | No record of what was run |
| Audit logging off entirely | RED | No forensic record; also a security finding — `redshift-security` owns that verdict, cite it |
| No CloudWatch alarms on any operational metric | RED | Failures are discovered by users |
| Monitoring queries depend on `STL_`/`SVL_`/`STV_`/`SVCS_` and a shape change is planned | AMBER | Dashboards will break silently on the move |
| `describe-logging-status` or `describe-alarms` denied | **UNKNOWN** | Not GREEN |
| `SYS:MONITOR` absent, so legacy-view dependence is unmeasurable | **UNKNOWN** for that check | The count describes one user |
| `list-metrics` denied, so what the target publishes is unknown | **UNKNOWN** for the affected alarms | Cannot claim an alarm is missing without knowing the metric exists |
| Metric does not exist on this shape — for example `PercentageDiskSpaceUsed` on serverless | **Excluded from the baseline**, not UNKNOWN | There is nothing to alarm on. Do not count it against the target |
| Serverless alarm exists but carries the wrong dimension set | **RED** | An alarm that never fires is worse than an absent one, because it reads as coverage |

## Recommendations for RED and AMBER

All customer-run.

**Enable audit logging to CloudWatch** — the portable choice, and the only one on serverless.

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

**Enable user-activity logging** in the parameter group. This requires a parameter group change and
may need a cluster reboot to take effect — state that.

**Create an alarm with an action attached.** An alarm without `--alarm-actions` is not monitoring.

```bash
aws cloudwatch put-metric-alarm --alarm-name redshift-<id>-disk-high \
  --namespace AWS/Redshift --metric-name PercentageDiskSpaceUsed \
  --dimensions Name=ClusterIdentifier,Value=<id> \
  --statistic Average --period 300 --evaluation-periods 2 \
  --threshold 85 --comparison-operator GreaterThanThreshold \
  --treat-missing-data breaching \
  --alarm-actions <sns-topic-arn> \
  --profile <p> --region <r>
```

**Migrate monitoring queries to `SYS_*`.** This is the recommendation with a deadline: it must
happen **before** any move to serverless or Multi-AZ, not after. Position it accordingly in the
report.

Enabling logging writes to an S3 bucket or creates a CloudWatch log group and incurs cost. Say so.

## Edge cases

- **Audit logging off is both an operational and a security finding.** `redshift-security` owns the
  security verdict. Rate the operational consequence here and cite the other skill rather than
  producing two ratings on one control.
- **CloudWatch is regional.** An alarm in the wrong Region will not be found. Confirm the Region
  matches the target's before rating alarms absent.
- **Serverless has no parameter group**, so `enable_user_activity_logging` does not apply. Use
  `logExports` and do not report a missing parameter.
- **A log group with Never Expire retention** is a cost matter, not a monitoring gap.
- **`SVV_` looks portable and is not.** It survives a move to serverless and does **not** survive a
  move to Multi-AZ. Reviews that check only for `STL_` dependence miss this.
- **This area works on all three tiers** for its control-plane checks. Only the legacy-view
  dependence check needs SQL, and on `sys-strict` that check is itself constrained — report it
  UNKNOWN there rather than concluding no dependence.

## Findings output

| # | Area | Finding | Rating | Recommendation |
|---|------|---------|--------|----------------|
| 1 | Monitoring | Audit logging enabled to S3, but `enable_user_activity_logging` is off | AMBER | Enable the parameter; a reboot may be required |
| 2 | Monitoring | CPU alarm exists with an empty `AlarmActions` list | AMBER | Attach an SNS topic; an alarm with no action is not monitoring |
| 3 | Monitoring | No event subscription; resize and snapshot failures are unnotified | AMBER | Create an event subscription for cluster and snapshot event categories |
| 4 | Monitoring | 1,204 queries in 30 days read `SVL_` views; a serverless move is planned | AMBER | Migrate those queries to `SYS_*` before the move |

## Reference links

- [Audit logging for Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-audit-logging.html) — CloudWatch Logs is the only serverless destination; `userlog`, `connectionlog`, `useractivitylog`; log group created with Never Expire retention
- [Use CloudWatch as a destination for Redshift audit logs](https://aws.amazon.com/blogs/big-data/using-aws-cloudwatch-as-destination-for-amazon-redshift-audit-logs/) — provisioned clusters can target S3 or CloudWatch; the three log types; system tables retain two to five days
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `STL`, `SVCS`, `SVL`, `SVV`, `STV` all unusable on Multi-AZ; migrate monitoring queries to `SYS_*`
- [System monitoring (provisioned only)](https://docs.aws.amazon.com/redshift/latest/dg/c_intro_system_views.html) — `STL`/`STV`/`SVCS`/`SVL` are provisioned-only
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_*` works on clusters and serverless workgroups, making it the portable surface
- [How do I turn on audit logging in Amazon Redshift and Amazon Redshift Serverless](https://repost.aws/knowledge-center/redshift-audit-logging) — the `update-namespace --log-exports` path
