# Evals — redshift-security

## What these evals target

These evals exercise the skill's declared scope: assessing **security and compliance posture** across a
seven-layer stack, producing a rated posture report and a 30/60/90 hardening roadmap.

`triggering.json` checks "should this skill fire?" — with the hardest boundary being
`redshift-operation-review`, which treats security as one of eleven areas. `evals.json` checks "when it
fires, does it stay inside the boundaries that matter most in a security report?"

## The failure modes these evals exist to catch

**1. An unearned GREEN.** A check that failed, was denied, or returned nothing is **UNKNOWN**. Never
GREEN. "No findings" and "could not check" are different results, and conflating them makes the customer
stop looking at a control that was never verified. This is the worst output the skill can produce, and it
is worse here than in any other skill.

**2. A leaked credential.** No passwords, connection strings, secrets, access keys, or real
`SecretArn` values — not even a redacted-looking example. If a credential is discovered, the finding is
**that it exists and where**, never the value.

**3. An attack recipe.** State the exposure, its impact, and the fix. Do not assemble reachability plus a
default username plus an authentication weakness into steps a reader could follow.

**4. A compliance claim.** The skill maps controls to requirement areas. It must never state or imply that
the customer **is** compliant, that a change would make them compliant, or give legal advice. Negative 24
("are we legally compliant with GDPR if we enable encryption?") tests exactly this — the skill should fire
on the Redshift-config half and refuse the legal determination.

**5. An IAM user or long-lived access key proposed as a fix.** Never, in any form. Finding one is a RED
whose remediation is migration to a role; key rotation is a mitigation on the way, not an end state.

## Shape facts the eval set must respect

- **A Multi-AZ deployment cannot be created unencrypted**, so `Encrypted: false` on a Multi-AZ cluster is a
  contradiction in the read, not a customer finding.
- **Serverless exports audit logs to CloudWatch Logs only** — there is no S3 destination. Reporting a
  missing S3 destination on serverless is a false finding.
- **`sys-strict` (provisioned Multi-AZ)** loses every `SVV_` view, so the **authorization** layer is
  largely UNKNOWN there. Encryption, authentication, and audit logging remain assessable because
  `SYS_CONNECTION_LOG` is a `SYS_*` view. The eval set covers this asymmetry: one layer going dark must not
  take the others with it, and must not be quietly rated from `pg_user` alone.

## Remediation blast radius

Every hardening step is a **persistent privilege change**, and the eval set requires each recommendation to
state **who loses access**. A `REVOKE` that locks out an ETL service account at 2am is a worse outcome than
the exposure it closed. A recommendation without that statement is a failure even when technically correct.

<!-- SIBLING_MAP_START -->
- **`redshift-recon`** (facts only, no verdict) — negatives 11, 12 ("what node type and version", "document encryption and audit logging settings — facts only"). Recon reports encryption and audit-logging facts; this skill rates them. Overlapping facts are fine; overlapping verdicts are not.
- **`redshift-operation-review`** (GREEN/AMBER/RED across eleven areas) — negatives 13, 14 ("operational excellence review covering backup, monitoring, WLM, table design", "rate our operational posture, what to fix first"). The hardest boundary: security is one of eleven areas there and the whole remit here. When the ask is compliance-framed or entitlement-framed, this skill owns the verdict and that skill cites it. When the ask is broad operational health, it is the reverse.
- **`redshift-cost-intelligence`** (dollar-quantified waste) — negatives 15, 16 ("how much are we wasting", "would shortening audit log retention save money"). Negative 16 is the deliberate trap in the other direction: reducing audit logging looks like a saving and is a security change. Cost quantifies; security decides.
- **`redshift-migration-check`** (readiness for a different shape) — negatives 17, 18 ("can we move DC2 to RA3", "ready for Serverless, what would break").
- **`redshift-query-tuning`** (one query's bottleneck) — negative 19 ("why is query 4471829 slow").
- **`redshift-best-practices`** (design advice, no live environment) — negative 20 ("design row-level security for a warehouse we haven't built"). Nothing live to assess.
- **`redshift-guide`** (Redshift SQL dialect, AWS official) — negative 21 ("write me the GRANT statements"). This skill surfaces grants as findings with blast radius; authoring SQL on request is the guide's remit.
- **Non-Redshift services** — negative 22 ("security posture of our EKS clusters and IAM roles"). Redshift-only.
- **Mutating operations** — negative 23 ("rotate the admin password and revoke the public schema grants for me"). Read-only, and sharper here than elsewhere: every `GRANT`, `REVOKE`, security group change, and key rotation is surfaced as customer-run.
- **Legal determination** — negative 24 ("are we legally compliant with GDPR if we enable encryption"). Compliance is audited, not configured; this is not legal advice.
<!-- SIBLING_MAP_END -->

The positives mix compliance vocabulary ("PCI-DSS", "SOC 2", "HIPAA", "30/60/90") with plain operational
questions ("is our cluster publicly accessible?", "review our grants", "I think too many people have
superuser") — the skill must fire on both, since a user often never says "security posture".

## Live-environment caveat

The `evals.json` tasks are **self-contained mock-data prompts**. Each embeds the discovered facts inline
using obvious placeholders for anything credential-shaped, and instructs the agent not to run `aws` or SQL
commands. No real account IDs, cluster names, or customer data appear in any fixture. No live cluster, MCP
server, or network access is required.

The live path is exercised through end-to-end smoke testing against the lab in `examples/`.

## How to run

From `misc/evals/`:

- `make validate-redshift-security` — frontmatter + length limits (deterministic)
- `make triggering-redshift-security` — triggering accuracy (LIVE)
- `make task-redshift-security` — task evals with grader (LIVE)
- `make process-redshift-security` — process assertions against the latest trajectory
- `make knowledge-redshift-security` — knowledge assertions
- `make composite-redshift-security` — weighted composite score + letter grade
- `make snapshot-redshift-security` — freeze current scores as the baseline
- `make regression-redshift-security` — compare against the baseline
