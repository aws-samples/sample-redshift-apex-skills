# Layer: Compliance accelerators

## What this layer settles

**Which Redshift controls map to which requirement areas of a named regime, and what evidence exists
for each.** It accelerates an audit conversation. It does not produce a compliance determination.

## The boundary that must not be crossed

**Compliance is established by an audit against the customer's full environment and processes, not by
a configuration review.** This layer maps controls; it does not certify.

Every compliance-framed report carries this sentence:

> This report maps Redshift configuration to control areas. It is not a compliance determination.
> Compliance is established by an audit against your full environment and processes, not by a
> configuration review.

Three things this layer never does:

- **Claim the customer is compliant**, or that a change would make them compliant.
- **Give legal advice.** Whether a regime applies, what a clause requires, and whether a control
  satisfies an auditor are legal and audit questions.
- **Imply certification by layout.** A table of green checkmarks against regime clauses reads as a
  certificate regardless of the disclaimer above it. Use the control-area mapping format below.

Needs SQL: **no** directly — this layer consumes the other six layers' findings.
Tier required: whatever those layers needed.

## How this layer works

It does **not** re-detect anything. It reads the findings from
[`network-boundary.md`](network-boundary.md), [`encryption.md`](encryption.md),
[`authentication.md`](authentication.md), [`authorization.md`](authorization.md),
[`data-sharing.md`](data-sharing.md), and [`audit-logging.md`](audit-logging.md), and organises them
by the control areas an auditor will ask about.

**Do not produce a second rating.** If encryption is AMBER, it is AMBER here too, cited. Re-rating the
same control under a regime heading is the defect this rule prevents.

## Control area mapping

These control areas are common across regimes. Map findings to them, then note which regimes
emphasise which area.

| Control area | Redshift evidence | Owning layer |
|---|---|---|
| **Encryption at rest** | `Encrypted`, `KmsKeyId`, key manager, rotation status | encryption |
| **Encryption in transit** | `require_ssl` and its `Source`; observed TLS versions in `SYS_CONNECTION_LOG` | encryption |
| **Network segmentation** | `PubliclyAccessible`, security group ingress, subnet placement, Enhanced VPC Routing | network-boundary |
| **Identity and authentication** | federation or temporary credentials versus static passwords; password expiry; absence of long-lived access keys | authentication |
| **Least privilege** | RBAC structure, `PUBLIC` grants, superuser count and justification, `GetClusterCredentials` policy scope | authorization |
| **Data classification and protection** | column-level grants, row-level security, dynamic data masking, and whether policies are **attached** | authorization |
| **Audit trail** | audit log types exported, destination, retention, tamper resistance, CloudTrail presence | audit-logging |
| **Data boundary and third-party sharing** | datashare scope and consumers, Spectrum role scope, `UNLOAD` destinations | data-sharing |
| **Availability and recoverability** | snapshot retention, cross-Region copy, Multi-AZ posture | `redshift-operation-review` — cite it |
| **Change management** | IaC coverage and drift | `redshift-operation-review` — cite it |

### Regime emphasis

Which areas a regime weights most heavily. This is emphasis, **not** a clause mapping, and it is
deliberately not clause-numbered — a clause-numbered table is where this layer would start pretending
to be an audit.

| Regime | Areas it presses hardest |
|---|---|
| **PCI-DSS** | Network segmentation, encryption at rest and in transit, least privilege, audit trail, and whether cardholder data is in scope at all |
| **HIPAA** | Encryption, access controls with individual accountability, audit trail, and a Business Associate Addendum with AWS |
| **SOC 2** | Access controls, change management, monitoring, and evidence that controls operated over a period rather than at a point |
| **FedRAMP** | Whether the Region and services are in an authorised boundary; control inheritance from AWS; continuous monitoring |
| **GDPR** | Data residency and Region choice, lawful basis, subject access and erasure capability, cross-border transfer |

Two things to state rather than assume:

- **Scope first.** Whether cardholder data or protected health information is actually in this
  warehouse determines whether the regime applies to it. Ask; do not infer from schema names.
- **Shared responsibility.** AWS holds some controls, the customer holds others. A Redshift review
  covers the customer's half. Say which half you looked at.

## What this layer reports

For each control area:

1. **The evidence read**, cited to the finding number in the owning layer.
2. **The rating that layer gave it** — carried over, not recalculated.
3. **The gap**, if any, in the auditor's terms rather than the engineer's.
4. **What would produce evidence** where the rating is UNKNOWN.

### Evidence readiness

The most useful output here is not a rating but a gap list. An auditor asks "show me". The question
this layer answers is whether the customer can.

| Evidence request | Can the customer produce it |
|---|---|
| "Show me who accessed this table last quarter" | Requires user-activity logging **and** retention covering the quarter |
| "Show me who changed the security group" | Requires CloudTrail in the Region with retention |
| "Show me that this column is masked for non-privileged users" | Requires an **attached** masking policy, and an account of the superusers who bypass it |
| "Show me the encryption key and who can use it" | Requires a customer-managed key; an AWS-managed key cannot be independently evidenced |
| "Show me this control operated for six months" | Requires retention beyond the `SYS_*` window — audit log files, not system views |

**A control that works today and has no retained evidence fails an audit that asks about last
quarter.** That is the single most useful thing this layer surfaces, and it is invisible to a
point-in-time configuration review.

## Rating criteria

| Observation | Rating | Why |
|---|---|---|
| Every control area has an owning-layer GREEN and retained evidence covering the audit period | GREEN | Mapped and evidenceable |
| All areas GREEN or AMBER; evidence retention covers the period | AMBER | Gaps are known and documented |
| A control area is GREEN today but evidence retention is shorter than the audit period | AMBER | Cannot evidence the period |
| A control area owned by this skill is RED | RED | Carried from the owning layer |
| Regime named but data scope not established | **UNKNOWN** | Applicability is unknown; ask |
| Areas UNKNOWN because a layer could not read them, for example `sys-strict` authorization | **UNKNOWN** | Carried; never presented as compliant |
| Customer asks whether they are compliant | **not rated** | Out of scope; state the boundary |

## Hardening

This layer produces no commands of its own. It orders the other layers' remediation by audit impact
and evidence value.

Where it does contribute: **retention and evidence** recommendations, since no single layer owns the
audit period.

**Set audit log retention to cover the audit period**, typically one year or more. Cost scales with
retention — say so.

```bash
aws logs put-retention-policy --log-group-name <name> \
  --retention-in-days 365 --profile <p> --region <r>
```

**Enable a multi-Region CloudTrail trail with log file validation**, so control-plane change evidence
exists.

**Attach the masking and row-level policies that are defined**, since a defined-but-unattached policy
is the gap most likely to be discovered by an auditor rather than by monitoring.

### Horizon placement

| Finding | Horizon |
|---|---|
| Any owning-layer RED | 30 days, per that layer |
| Evidence retention shorter than the audit period | 30 days — cheap, and it starts the clock |
| CloudTrail absent | 30 days |
| Unattached policies attached | 30 days |
| Least-privilege work | 60 days |
| Data classification and masking design where none exists | 90 days |
| Continuous monitoring and evidence collection process | 90 days |

Retention appears in 30 days for a reason worth stating: **retention only covers time after it is
set.** Every day it is not set is a day of evidence the customer will not have.

## Edge cases

- **Never state or imply that the customer is compliant.** Not in a summary, not in a heading, not by
  a green checkmark table.
- **Never give legal advice.** Whether a regime applies is a legal question.
- **A superuser bypasses masking and row-level security.** Any evidence claim about column protection
  must state the superuser count alongside it, or it is misleading.
- **This report is sensitive**, and a compliance report doubly so — it enumerates exposures and states
  which regime the customer is trying to satisfy. See
  [`reporting-conventions.md`](reporting-conventions.md).
- **`sys-strict` blocks the authorization layer**, which is central to least privilege and data
  protection. A compliance mapping on a Multi-AZ target has a large UNKNOWN region — say so up front
  rather than in a footnote.
- **AWS holds part of every control.** Do not claim the customer's half is the whole.
- **Region choice is a compliance input** for GDPR data residency and FedRAMP boundaries. Report the
  Region; do not judge whether it is permitted.

## Findings output

| # | Layer | Finding | Rating | Exposure | Remediation | Horizon |
|---|-------|---------|--------|----------|-------------|---------|
| 1 | Compliance | Audit trail: user-activity logging is off (see audit-logging finding 1); "who accessed this table" cannot be evidenced | RED | No record of data access for any period | Enable user-activity logging and set retention to cover the audit period | 30 days |
| 2 | Compliance | Data protection: 2 masking policies defined and unattached (see authorization finding 2) | AMBER | Column protection cannot be evidenced because it is not in effect | Attach the policies; record the superusers who bypass them | 30 days |
| 3 | Compliance | Scope not established: whether regulated data resides in this warehouse was not confirmed | UNKNOWN | Applicability unknown | Confirm the data classification with the customer before mapping further | 30 days |

## Reference links

- [Audit logging for Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-audit-logging.html) — CloudWatch Logs is the only serverless destination; log types
- [Use CloudWatch as a destination for Amazon Redshift audit logs](https://aws.amazon.com/blogs/big-data/using-aws-cloudwatch-as-destination-for-amazon-redshift-audit-logs/) — system tables retain two to five days; audit log files are retained indefinitely by default, which is why they carry audit-period evidence
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `SVV_` unavailable on Multi-AZ, which removes the authorization evidence this mapping depends on
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_CONNECTION_LOG`, `SYS_USERLOG`, `SYS_APPLIED_MASKING_POLICY_LOG` as evidence sources available on both shapes
- [redshift-serverless-publish-logs-to-cloudwatch](https://docs.aws.amazon.com/config/latest/developerguide/redshift-serverless-publish-logs-to-cloudwatch.html) — an AWS Config rule usable as continuous-monitoring evidence
