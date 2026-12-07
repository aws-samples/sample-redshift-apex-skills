# Reporting conventions — security

**The canonical rules live in
[`../../redshift-operation-review/references/reporting-conventions.md`](../../redshift-operation-review/references/reporting-conventions.md).**
Read that file. Do not restate its rules here; duplicated rules drift.

This file adds only what is specific to a security report.

## The report is itself a sensitive artifact

A security assessment enumerates exposures. That makes the finished document more dangerous than
the environment it describes, and it is the one report in this suite that must say so about
itself.

Head every security report with both lines:

```
DRAFT — for review. Validate every finding against your environment before acting.
SENSITIVE — this report enumerates security exposures. Handle it as confidential.
```

## Write the exposure, not the exploit

State what is wrong, its impact, and the fix. Stop there.

- **Do** write: "The cluster is publicly accessible and its security group allows 0.0.0.0/0 on
  the database port. Any host on the internet can reach the endpoint."
- **Do not** write a sequence a reader could follow to reach data — reachability plus a default
  username plus an authentication weakness, assembled into steps.

The difference is not squeamishness. A finding is actionable by the owner with the exposure
alone; the marginal detail only helps an attacker.

## Never output a credential

No passwords, no connection strings, no secrets, no access keys, no `SecretArn` values with real
identifiers. Do not include a redacted-looking example that could be mistaken for a real value.
Use obvious placeholders: `<password>`, `<secret-arn>`, `AKIAEXAMPLE`.

If a credential is discovered in a parameter, a script, or query text, the finding is **that it
exists and where** — never the value.

## Identifiers are customer-identifying

Account IDs, cluster identifiers, workgroup and namespace names, database, schema, and table
names, IAM role ARNs, security group IDs, VPC and subnet IDs, and KMS key ARNs all identify the
customer and their topology. When the report will leave the account, mask or omit them and say
which convention you used.

## UNKNOWN is mandatory, and it matters more here

A check that failed, was denied, or returned nothing is **UNKNOWN**. Never GREEN.

An unearned GREEN on a security control is the worst output this skill can produce: the customer
stops looking at a control that was never verified. Where other skills lose accuracy, this one
loses the customer's ability to trust the whole document.

"No findings" and "could not check" are different results. Keep them apart in the text, not just
in the rating.

## Compliance is audited, not configured

For PCI-DSS, HIPAA, SOC 2, FedRAMP, and GDPR, map Redshift controls to the requirement area and
stop. Do not claim, imply, or let the layout suggest that a configuration makes the customer
compliant.

Required sentence in any compliance-framed report:

> This report maps Redshift configuration to control areas. It is not a compliance
> determination. Compliance is established by an audit against your full environment and
> processes, not by a configuration review.

This skill gives technical guidance, not legal advice.

## Every hardening step is a persistent write

`GRANT`, `REVOKE`, `CREATE ROLE`, security group changes, parameter group changes, IAM policy
attachment, and key rotation all change state persistently. Surface each as a customer-run
command with:

- the exact statement or CLI call
- **who loses access** — the blast radius that actually causes incidents. A `REVOKE` that locks
  out an ETL service account at 2am is a worse outcome than the exposure it closed.
- whether it is reversible, and how

Never execute one.

## Never propose an IAM user or a long-lived access key

Not as a fix, not as a workaround, not in an example. Use IAM roles with short-lived
credentials, IAM Identity Center, or Secrets Manager.

Finding an IAM user with an access key **is** a finding. Its remediation is migration to a role.
Key rotation is a mitigation on the way there, not the end state.

## The 30/60/90 roadmap

Every security report ends with a roadmap. Placement is by **exposure reduction per unit of
risk**, not by effort.

| Horizon | Contains |
|---|---|
| **30 days** | Anything internet-reachable, anything unencrypted, any credential in plaintext, any missing audit log. Cheap and high-impact. |
| **60 days** | Least-privilege work: over-broad grants, missing RBAC structure, column and row-level controls where data sensitivity requires them. |
| **90 days** | Structural work: multi-tenancy boundaries, datashare and Lake Formation scoping, key management redesign, compliance evidence collection. |

Rules for the roadmap:

- Every RED appears in **30 days** unless a dependency forces it later — and then name the
  dependency.
- Each item carries its finding number, so the roadmap and the findings reconcile.
- Nothing appears in the roadmap that is not in the findings. No new advice at the end.
- An UNKNOWN produces a **verification** item, not a hardening item. "Confirm whether audit
  logging is enabled" is 30-day work.

## Findings table

```markdown
| # | Layer | Finding | Rating | Exposure | Remediation | Horizon |
|---|-------|---------|--------|----------|-------------|---------|
```

`Exposure` states who or what can reach the data as a result. That column is what makes a
security finding prioritizable, and it is the one most often left vague.
