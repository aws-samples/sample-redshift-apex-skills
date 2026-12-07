# Dimension: Observability costs

## What this dimension measures

**What the monitoring around Redshift costs.** CloudWatch Logs ingestion and retention, audit log
storage in S3, CloudWatch custom metrics and alarms, and log export volume.

The smallest dimension, with the **smallest deduction cap** for a deliberate reason: the failure mode
here is not overspending, it is **recommending a cut that removes a control**. Audit logs are a security
and compliance control. Log retention is audit evidence. This dimension exists to find genuinely wasted
observability spend, not to trim monitoring.

## The rule that governs this dimension

**Never recommend reducing observability without naming what is lost.**

Before proposing any reduction, check:

- Does `redshift-security` rate audit logging as a control here?
- Does the customer have a stated evidence-retention requirement?
- Is the log group the destination for the **user-activity log**, which is the only record of what was
  queried?

If any answer is yes, the finding is a **question for the customer**, not a recommendation. An
observability saving that fails an audit next quarter is a net loss.

## Data collection

### Step 1 — measured observability spend

```
CLI:
  aws ce get-cost-and-usage --time-period Start=<YYYY-MM-DD>,End=<YYYY-MM-DD> \
    --granularity MONTHLY --metrics UnblendedCost \
    --filter '{"Dimensions":{"Key":"SERVICE","Values":["AmazonCloudWatch","Amazon Simple Storage Service"]}}' \
    --group-by Type=DIMENSION,Key=USAGE_TYPE \
    --profile <p> --region us-east-1
```

Cost Explorer is a **global** endpoint — use `us-east-1`.

This spend is **not attributable to Redshift alone.** CloudWatch and S3 costs cover the whole account.
Attribute only what is traceable to Redshift log groups and audit buckets, and **say that the
attribution is partial.** Presenting an account-wide CloudWatch bill as a Redshift cost is
misattribution, and it is the easiest error to make in this dimension.

### Step 2 — CloudWatch log groups and their retention

```
CLI:
  aws logs describe-log-groups --log-group-name-prefix /aws/redshift \
    --profile <p> --region <r> \
    --query 'logGroups[].{Name:logGroupName,RetentionDays:retentionInDays,
             StoredBytes:storedBytes,Kms:kmsKeyId}'
```

`retentionInDays` absent means **Never Expire**. When Redshift Serverless creates a log group it uses
that default, so it is common rather than exceptional.

`storedBytes` against retention gives the ingestion trend. A log group growing steadily with Never
Expire retention is where real waste accumulates — and it is also where audit evidence accumulates, so
the finding is a **retention decision**, not a deletion.

### Step 3 — which logs are being exported

```
CLI (provisioned):
  aws redshift describe-logging-status --cluster-identifier <id> \
    --profile <p> --region <r>
CLI (serverless):
  aws redshift-serverless get-namespace --namespace-name <ns> \
    --profile <p> --region <r> --query 'namespace.logExports'
```

The **user-activity log** is by far the largest of the three, because it records query text. It is also
the one an investigation needs. Volume is not a reason to disable it.

Note the shape constraint that affects cost options: provisioned can export to **S3 or CloudWatch
Logs**; serverless supports **CloudWatch Logs only**. So the S3-versus-CloudWatch cost comparison
applies to provisioned targets only — for serverless there is no alternative destination to compare.

### Step 4 — S3 audit log buckets

```
CLI:
  aws s3api get-bucket-lifecycle-configuration --bucket <bucket> \
    --profile <p> --region <r>
  aws cloudwatch get-metric-statistics --namespace AWS/S3 \
    --metric-name BucketSizeBytes \
    --dimensions Name=BucketName,Value=<bucket> Name=StorageType,Value=StandardStorage \
    --start-time <ISO8601> --end-time <ISO8601> --period 86400 --statistics Average \
    --profile <p> --region <r>
```

An audit bucket with **no lifecycle policy** grows indefinitely on Standard storage. Transitioning old
logs to a cheaper class keeps the evidence and reduces the cost — which is the ideal shape of a finding
in this dimension, because nothing is lost.

Check whether Object Lock is configured before proposing any lifecycle change: **Object Lock in
compliance mode prevents deletion and cannot be removed, including by the account root.** A lifecycle
rule attempting expiration on locked objects will not do what the customer expects.

### Step 5 — alarms and custom metrics

```
CLI:
  aws cloudwatch describe-alarms --profile <p> --region <r> \
    --query 'MetricAlarms[?Namespace==`AWS/Redshift`].{Name:AlarmName,
             Metric:MetricName,Actions:AlarmActions,State:StateValue}'
```

Standard-resolution alarms on published metrics are inexpensive. Two things worth reporting:

- **Alarms on clusters that no longer exist** — pure waste, nothing lost by deleting them.
- **Alarms with an empty `AlarmActions` list** — these are not a cost finding, they are a **monitoring
  gap**. `redshift-operation-review` owns that verdict. Cite it; do not recommend deleting them as a
  saving, which would remove the intent along with the cost.

## Waste calculation

```
Log group:  /aws/redshift/cluster/<id>/useractivitylog
            retentionInDays: absent (Never Expire)
            storedBytes: 1.42 TB, growing ~48 GB/month

CloudWatch Logs storage: $0.03 /GB/month, us-east-1, Pricing API, read 2026-08-19
  1,454 GB x $0.03 = $44 /month, rising

Question, not a recommendation:
  What is the evidence-retention requirement? If 365 days, then setting retention to
  365 days keeps compliance evidence and stops unbounded growth.
  At the current rate, 365 days of retention holds roughly 576 GB = $17 /month.
  Saving: $27 /month, and no control is lost.

Orphaned alarms: 4 alarms reference cluster <old-id>, deleted 2026-03-11.
  Pure waste. Delete.
```

**Prices are illustrative placeholders.** Read real values at runtime with Region and date, per
[`reporting-conventions.md`](reporting-conventions.md).

That first finding is the model for this dimension: a retention **decision** framed as a question, with
the saving quantified for each answer, and an explicit statement that no control is lost.

## Scoring

**Counting unit: each distinct observability waste item.** Deduction cap: **10** — the smallest in the
skill.

**Scoring home:** this dimension owns **the cost of monitoring**. It does not own:

- **whether monitoring is adequate** — `redshift-operation-review`
- **whether audit logging meets a control requirement** — `redshift-security`

| Condition | Deduction |
|---|---|
| Log group with Never Expire retention and material stored bytes, no stated requirement | 4 |
| S3 audit bucket with no lifecycle policy | 3 |
| Orphaned alarms or log groups for deleted clusters | 2 |
| High-resolution alarms where standard resolution suffices | 1 |
| Spend unattributable (Cost Explorer denied) | 2, and mark UNKNOWN |
| Retention set deliberately to meet a stated requirement | **0** — not waste |
| Audit logging enabled and volume is high | **0** — not a finding. It is a control. |

That last row is the point of the dimension. Volume from a control is not waste.

## Remediation

All customer-run.

**Set an explicit log group retention** matching the stated requirement. **This deletes log data older
than the new retention, immediately and irreversibly.** Confirm the requirement first — this is the one
command in this dimension that can destroy audit evidence.

```bash
aws logs put-retention-policy --log-group-name <name> \
  --retention-in-days 365 --profile <p> --region <r>
```

**Add an S3 lifecycle policy** transitioning old audit logs to a cheaper storage class. Preferred over
expiration, because the evidence is kept.

```bash
aws s3api put-bucket-lifecycle-configuration --bucket <bucket> \
  --lifecycle-configuration file://lifecycle.json --profile <p> --region <r>
```

**Delete orphaned alarms and log groups** for clusters that no longer exist. Confirm the cluster is
genuinely gone, not paused or renamed.

**Never recommend disabling audit logging as a cost measure.** If the cost is genuinely a problem, the
options are shorter retention or a cheaper storage class — not less evidence.

## Edge cases

- **Audit logging is a control.** Reducing it is a security and compliance change, and `redshift-security`
  owns that decision.
- **Retention only covers time after it is set.** Shortening it destroys past evidence.
- **Object Lock in compliance mode cannot be removed**, including by the account root. Lifecycle
  expiration will not apply to locked objects.
- **The user-activity log contains query text**, which contains customer data. Its destination needs
  protection proportional to that, which is a reason it may legitimately cost more.
- **CloudWatch and S3 spend is account-wide.** Attribute only the traceable part and say the attribution
  is partial.
- **Serverless log groups default to Never Expire.** Common, not a defect in itself.
- **Serverless has no S3 destination**, so no destination cost comparison exists for that shape.
- **Cost Explorer needs `us-east-1`.** Wrong Region reads as zero spend.
- **Alarms with no actions are a monitoring gap, not a saving.** Do not recommend deleting them.

## Reference links

- [Audit logging for Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-audit-logging.html) — CloudWatch Logs is the only serverless destination; the log group is created with a default retention of Never Expire
- [Use CloudWatch as a destination for Amazon Redshift audit logs](https://aws.amazon.com/blogs/big-data/using-aws-cloudwatch-as-destination-for-amazon-redshift-audit-logs/) — provisioned clusters can target S3 or CloudWatch; audit log files are stored indefinitely by default; system tables retain two to five days
- [How do I turn on audit logging in Amazon Redshift and Amazon Redshift Serverless](https://repost.aws/knowledge-center/redshift-audit-logging) — enabling log exports on both shapes
- [Monitoring Amazon Redshift using CloudWatch metrics](https://docs.aws.amazon.com/redshift/latest/mgmt/metrics-listing.html) — the published metrics alarms are built on
- [redshift-serverless-publish-logs-to-cloudwatch](https://docs.aws.amazon.com/config/latest/developerguide/redshift-serverless-publish-logs-to-cloudwatch.html) — the AWS Config rule expecting serverless namespaces to publish logs, evidence that publishing is an expected control
