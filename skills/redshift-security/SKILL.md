---
name: redshift-security
description: Assess and harden Amazon Redshift security and compliance posture across a 7-layer stack — network boundary, encryption at rest and in transit, authentication, authorization (RBAC, column-level, row-level security, dynamic data masking), data sharing boundaries (datashares, Spectrum, Lake Formation), audit logging, and compliance accelerators. Produces a rated posture report and a 30/60/90 hardening roadmap. Use whenever someone needs security or compliance guidance for Redshift — "harden our cluster", "PCI-DSS / HIPAA / SOC 2 / FedRAMP / GDPR on Redshift", "audit prep", "who can see this data", "is our cluster publicly accessible", "review our grants" — even if compliance is never said. Read-only — every grant, policy, and config change is surfaced as a command for the customer to run. Not for operational excellence broadly (redshift-operation-review), cost (redshift-cost-intelligence), inventory (redshift-recon), or query performance (redshift-query-tuning).
allowed-tools: Read, Grep, Glob
---

# Redshift Security and Compliance

## Overview

Walk a Redshift environment's security posture layer by layer, rate each control, and produce
a phased hardening roadmap.

Discovery-driven: read what is configured before saying what should be. A hardening
recommendation that ignores the customer's existing controls wastes their time.

> Access Model: **read-only**.
> CAN — read-only AWS APIs, `SELECT` against catalog and system views, generate a report.
> CANNOT — `GRANT`/`REVOKE`, create roles or users, modify parameter groups, change security
> groups, alter encryption, enable logging, or touch IAM. **Every** change is surfaced as a
> command for the customer to run.
>
> Reporting follows
> [`../redshift-operation-review/references/reporting-conventions.md`](../redshift-operation-review/references/reporting-conventions.md).

## When to use

- "Harden our Redshift cluster"
- "Are we PCI-DSS / HIPAA / SOC 2 / FedRAMP / GDPR compliant on Redshift?"
- "Prepare for an audit"
- "Who can see the PII in this schema?"
- "Is our cluster publicly accessible?"
- "Review our grants and RBAC"

**Do NOT use for:**

- Operational excellence broadly — `redshift-operation-review`. Security is one of its 10
  areas, rated operationally. When the ask is compliance-framed or hardening-framed, it
  belongs here.
- Cost — `redshift-cost-intelligence`
- Inventory with no verdict — `redshift-recon`
- Query performance — `redshift-query-tuning`
- Account-level security with no Redshift dimension
- **Applying** any hardening. This skill produces a roadmap; the customer executes it.

## Step 0 — Pre-flight

**Action 1 — Discover the target.** Multiple candidates, none named → **STOP** and ask.

**Action 2 — Establish deployment type.** Controls and their surfaces differ. **STOP** until
settled.

**Action 3 — Establish the compliance scope.** Ask if not stated:

> "Is there a specific regime in scope — PCI-DSS, HIPAA, SOC 2, FedRAMP, GDPR — or is this
> general hardening?"

Scope changes which controls are mandatory versus advisable. **Do not assume a regime**, and
do not apply the strictest one by default — over-scoped findings get dismissed wholesale.

**Action 4 — Establish the read ceiling.** Grants and policy inspection need appropriate
database privileges. If they are unavailable, the authorization layer degrades to UNKNOWN.
Say which layers you could read.

## The 7 layers

Assess in order. Each layer's reference file has the exact checks, the AWS-canonical baseline,
and what each regime expects.

**Loading the reference file is mandatory, not advisory.** Read the row's file before assessing
the layer. The verified API calls, SQL, and edge cases live there — a check run from memory is
how a command that does not exist reaches a customer report.

| # | Layer | Assesses | Reference |
|---|---|---|---|
| 1 | Network boundary | Public accessibility, VPC placement, security group rules, enhanced VPC routing, VPC endpoints | [network-boundary.md](references/network-boundary.md) |
| 2 | Encryption | At rest (KMS vs AWS-managed vs none), in transit (`require_ssl`, `sslmode`), UNLOAD destination encryption | [encryption.md](references/encryption.md) |
| 3 | Authentication | IAM Identity Center, IAM roles, Secrets Manager, temporary credentials, local DB users, password policy | [authentication.md](references/authentication.md) |
| 4 | Authorization | Superuser count, RBAC adoption, grant sprawl, column-level grants, row-level security, dynamic data masking | [authorization.md](references/authorization.md) |
| 5 | Data sharing boundary | Datashare grants and consumers, external schemas, Lake Formation, cross-account sharing | [data-sharing.md](references/data-sharing.md) |
| 6 | Audit logging | Connection log, user log, user activity log, destination and its encryption, CloudTrail coverage | [audit-logging.md](references/audit-logging.md) |
| 7 | Compliance accelerators | Config rules, Security Hub, GuardDuty, regime-specific evidence collection | [compliance-accelerators.md](references/compliance-accelerators.md) |

Ratings are GREEN / AMBER / RED / UNKNOWN, per the canonical conventions. **A control you could
not read is UNKNOWN, never GREEN.**

## The AWS-canonical baseline

Ship this as the reference posture, and rate against it before layering a regime on top.

| Control | Baseline |
|---|---|
| Public accessibility | `PubliclyAccessible = false`; reach the warehouse over a VPC endpoint |
| Inbound rules | Scoped to specific CIDRs or a referencing security group. **Never** `0.0.0.0/0` or `::/0` on the Redshift port |
| Encryption at rest | Enabled. Customer-managed KMS key when the regime or policy requires key control |
| Encryption in transit | `require_ssl` parameter set; clients connect with `sslmode=verify-full` so the server certificate is actually checked |
| UNLOAD | `ENCRYPTED KMS_KEY_ID '<arn>'` — UNLOAD writes results to S3, outside Redshift's own encryption |
| Credentials | IAM Identity Center or Secrets Manager (`SecretArn`). `DbUser` is acceptable because it issues temporary credentials. **Never** a password in code, environment variables, or SQL text |
| IAM role scope | Least privilege to the specific bucket and prefix, not `s3:*`. Trust policy conditioned on **both** `aws:SourceArn` and `aws:SourceAccount` |
| Grants | Per-object privileges through roles. **Never** `GRANT ALL ON ALL` |
| Audit logging | Connection, user, and user activity logs enabled, with the destination encrypted |

**On the IAM trust policy condition:** `aws:SourceArn` alone is insufficient — another
resource in the same account could still assume the role. Both conditions are needed. This is
a finding worth raising specifically, because it is a common and quiet gap.

## Output

`redshift-security-<target>-<YYYY-MM-DD>-<HHMM>.md`, converted with `misc/tools/report_to_html.py` from the repo checkout.
`allowed-tools` pre-approves only file reads (`Read`, `Grep`, `Glob`), so every `aws` call,
writing the report, and running the converter ask the user first. That prompt is intended.

Canonical section order, plus these two after the posture summary:

```
### Compliance Scope View
| Control | Baseline | This environment | <regime> expectation | Rating |

### Hardening Roadmap
| Phase | Finding IDs | Action | Blast radius | Reversible |
|-------|-------------|--------|--------------|------------|
| 0-30 days  | ... | ... | ... | ... |
| 31-60 days | ... | ... | ... | ... |
| 61-90 days | ... | ... | ... | ... |
```

Roadmap ordering follows blast radius: an open network path or missing encryption outranks
grant hygiene.

## Rules

1. **Do NOT call any tools when this skill is first activated.** Wait for the user to ask.
2. **Show every SQL statement to the user before executing it.**
3. **Do NOT hardcode or guess identifiers.**
4. **Do NOT retry a failed command more than once.**
5. **Always read the layer's reference file before assessing it.**
6. **Never execute a security change.** No `GRANT`, `REVOKE`, `CREATE ROLE`, `ALTER USER`, no
   security-group modification, no `enable-logging`, no IAM write. These are persistent
   authorization changes; surface them.
7. **Never output a secret, credential, connection string, or password** — not in the report,
   not in a response, not as an example with a real-looking value.
8. **Never enumerate actual PII.** When assessing whether a column is protected, report the
   column's *name and protection state*. Do not `SELECT` its contents to check.
9. **Do not assume a compliance regime.** Ask. An over-scoped finding gets the whole report
   dismissed.
10. **A control you could not read is UNKNOWN.** Name the missing privilege.
11. **Use at least 120 second timeouts.**
12. **Mask the account ID** if the report leaves the account.

## Gotchas

1. **Serverless audit logging goes only to CloudWatch.** There is no S3 destination. Do not
   rate a serverless workgroup RED for "not logging to S3".
2. **Audit logging to S3 supports only S3-managed keys, not KMS.** Do not raise a finding
   demanding KMS on the audit-log bucket. Do raise it for the CloudWatch Logs group
   (`aws logs associate-kms-key`) and the CloudTrail trail (SSE-KMS).
3. **CloudTrail records `redshift-data:*` API calls but not the SQL executed.** Only Redshift
   audit logging captures statement text and user activity. A customer who believes CloudTrail
   covers query auditing has a gap they do not know about — this is a high-value finding.
4. **`SYSLOG ACCESS UNRESTRICTED` is a privacy decision, not just a convenience.** It lets a
   regular user see rows generated by other users, and the query views contain full statement
   text including literals. Granting it broadly is a finding.
5. **Metadata views do not honor `SYSLOG ACCESS UNRESTRICTED`.** Do not expect it to unlock
   them, and do not recommend it as the fix for a metadata visibility gap.
6. **`SYS:MONITOR` and `SYSLOG ACCESS UNRESTRICTED` are different mechanisms** with different
   scopes. Name the one you mean.
7. **`UNIQUE`, `PRIMARY KEY`, and `FOREIGN KEY` are not enforced** on Redshift. Do not treat a
   declared constraint as a data-integrity control. `NOT NULL` **is** enforced.
8. **Data API results persist for 24 hours.** Statement IDs are sensitive, and results are
   retrievable by anyone who can call the API with that ID.
9. **`sys_load_error_detail` can echo fragments of rejected rows.** It is a data-exposure
   surface, not just a debugging view.
10. **A customer-managed KMS key is not automatically better** — it is better when the regime
    or policy requires key control and the customer has key rotation and access governance in
    place. Rate against the requirement, not against the option.
11. **Python UDFs end June 30, 2026.** If in use, that is a supportability finding worth
    surfacing alongside security work, since replacing them touches the same code.

## Surfaces

- **Claude/Kiro skill:** this file (`SKILL.md`)
