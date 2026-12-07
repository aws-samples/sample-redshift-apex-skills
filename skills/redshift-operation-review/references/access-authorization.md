# Area: Access and authorization

## What this area settles

**Whether access is granted deliberately and narrowly.** Authentication method, superuser count,
RBAC structure, public schema grants, and IAM role attachment.

## Boundary with `redshift-security`

This is the area most likely to duplicate a sibling's verdict, so the split is explicit.

- **`redshift-security`** owns the compliance-framed verdict, the 7-layer posture, the 30/60/90
  roadmap, and anything phrased as hardening or audit prep.
- **This area** rates access hygiene as one of ten operational concerns.

**When the engagement is security-framed, do not rate this area at all** — cite
`redshift-security` and move on. Two ratings on one control is a defect. When the engagement is a
general health check, rate it here at the operational level and route depth to that skill.

Needs SQL: **yes** for RBAC and grants. Tier required: `full` or `sys-only` for the `SVV_` role
views; **`sys-strict` loses them.**

## Detection

### Step 1 — how identities authenticate

```
CLI:
  aws redshift describe-clusters --cluster-identifier <id> \
    --profile <p> --region <r> \
    --query 'Clusters[0].{MasterUsername:MasterUsername,
             SecretArn:MasterPasswordSecretArn,
             IamRoles:IamRoles,DefaultIamRole:DefaultIamRoleArn}'
```

`MasterPasswordSecretArn` present means the admin password is managed in Secrets Manager, which is
the preferred posture. Report **presence only** — never read the secret, never print the value, and
never print a redacted form that could be mistaken for real.

Preference order, best first: IAM Identity Center federation, `GetClusterCredentials` or
`GetCredentials` temporary credentials, Secrets Manager-held passwords, then static database
passwords.

**Never recommend creating an IAM user or a long-lived access key.** Not as a fix, not as a
workaround. If one is found, that is a finding whose remediation is migration to a role.

### Step 2 — superuser count

```sql
SELECT usename, usesuper, usecreatedb FROM pg_user WHERE usesuper = true;
```

A superuser bypasses all object permissions. Report the count and the names. The count is the
finding; the appropriate number depends on the organisation, so state the count and rate against
whether each has a stated reason rather than against an invented ceiling.

### Step 3 — RBAC structure

```sql
SELECT role_name FROM svv_roles ORDER BY role_name;
SELECT role_name, user_name FROM svv_user_grants ORDER BY role_name;
SELECT role_name, granted_role_name FROM svv_role_grants ORDER BY role_name;
```

Confirmed columns —
[SVV_USER_GRANTS](https://docs.aws.amazon.com/redshift/latest/dg/r_SVV_USER_GRANTS.html):
`user_id`, `user_name`, `role_id`, `role_name`, `admin_option`.
[SVV_ROLE_GRANTS](https://docs.aws.amazon.com/redshift/latest/dg/r_SVV_ROLE_GRANTS.html):
`role_id`, `role_name`, `granted_role_id`, `granted_role_name`.

**Visibility changes what zero rows means.** Both views are visible to superusers and to users with
`ACCESS SYSTEM TABLE`; everyone else sees **only their own grants**. Establish the connected
identity's privilege level before rating, and mark the area UNKNOWN when it cannot be established —
a non-superuser reading few rows has not observed that few grants exist.

`admin_option` is worth reporting: a user who can grant a role onward is an escalation path that a
plain grant is not.

Direct user grants with no roles defined means permissions are managed per user, which does not
scale and drifts. Roles present and used is the GREEN posture.

`sys:monitor` appears here like any other role. Whether the **assessing** identity holds it is a
pre-flight concern, not a finding about the customer.

### Step 4 — public schema and PUBLIC group grants

```sql
SELECT nspname AS schema_name, nspacl
FROM pg_namespace
WHERE nspacl IS NOT NULL;
```

A `CREATE` grant to `PUBLIC` on a schema lets any user create objects there. On Redshift the
`public` schema carries this by default, and leaving it is common and rarely deliberate.

### Step 5 — IAM roles attached to the cluster

Enumerate `IamRoles` with their `ApplyStatus`. A role listed but not `in-sync` cannot be assumed by
the cluster, so a `COPY` depending on it will fail — report the status, not just the ARN.

Whether a role's policy is over-broad is `redshift-security`'s judgment. Report attachment and
status here.

### Step 6 — row-level security and masking policies

```sql
SELECT * FROM svv_rls_policy;
SELECT * FROM svv_masking_policy;
```

These are `SVV_` views and are **unavailable on `sys-strict` (Multi-AZ)**. Emit UNKNOWN with the
reason rather than an empty result, which reads as "no policies exist".

`SYS_APPLIED_MASKING_POLICY_LOG` is a `SYS_*` view and works on all tiers — it shows policies
actually applied during execution, which is a different fact from policies defined. Label which
you read.

## Rating criteria

| Observation | Rating | Why |
|---|---|---|
| IAM Identity Center or temporary credentials, admin password in Secrets Manager, roles defined and used, few justified superusers | GREEN | Access is deliberate and narrow |
| Roles defined and used, admin password in Secrets Manager | GREEN | Sound operational posture |
| Permissions granted directly to users with no roles defined | AMBER | Does not scale; drifts silently |
| `CREATE` granted to `PUBLIC` on a schema | AMBER | Any user can create objects there |
| Static database passwords in use with no Secrets Manager or federation | AMBER | Credentials to rotate by hand |
| Superusers present with no stated reason for each | AMBER | Each one bypasses all object permissions |
| An IAM **user** with a long-lived access key used to reach Redshift | RED | Long-lived credentials; migrate to a role |
| IAM role attached but `ApplyStatus` not `in-sync` | AMBER | `COPY` and `UNLOAD` depending on it will fail |
| Tier is `sys-strict`, so RBAC and policy views are unreadable | **UNKNOWN** | `SVV_` unavailable on Multi-AZ |
| Non-superuser connection, enumeration incomplete | **UNKNOWN** | Cannot claim coverage |
| Engagement is security-framed | **not rated here** | `redshift-security` owns the verdict |

## Recommendations for RED and AMBER

All customer-run, and **every one is a persistent privilege change**. State who loses access — a
`REVOKE` that locks out an ETL service account at 2am is a worse outcome than the exposure it
closed.

**Move the admin password into Secrets Manager.**

```bash
aws redshift modify-cluster --cluster-identifier <id> \
  --manage-master-password --profile <p> --region <r>
```

**Introduce roles** instead of per-user grants.

```sql
CREATE ROLE analyst;
GRANT USAGE ON SCHEMA reporting TO ROLE analyst;
GRANT SELECT ON ALL TABLES IN SCHEMA reporting TO ROLE analyst;
GRANT ROLE analyst TO "IAM:jane.doe";
```

**Revoke `CREATE` on `public` from `PUBLIC`.** Confirm nothing relies on it first — some tools
create temporary objects there.

```sql
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
```

**Replace an IAM user with a role.** Key rotation is a mitigation on the way there, not the end
state.

Creating a role, granting `sys:monitor`, and attaching an IAM policy are all writes. Surface them;
never run them.

## Edge cases

- **Never output a secret.** Report that `MasterPasswordSecretArn` exists; do not read it.
- **`sys:monitor` on the assessing identity** is pre-flight, not a customer finding.
- **Zero rows from a policy or role view is ambiguous** between no policies and no privilege. Say
  which you established.
- **Serverless has no `MasterUsername` in the cluster sense.** Read the namespace's admin username
  and secret configuration instead, and do not report a missing field as a finding.
- **`sys-strict` is unusually limiting here**, because RBAC is exactly what `SVV_` carries. Rate the
  control-plane facts and mark the database-level authorization UNKNOWN.
- **Superuser count alone is not a rating.** Two superusers with documented reasons is better than
  one undocumented. Rate the justification, not the number.

## Findings output

| # | Area | Finding | Rating | Recommendation |
|---|------|---------|--------|----------------|
| 1 | Access and authorization | Permissions granted directly to 14 users; no database roles defined | AMBER | Introduce roles and migrate grants |
| 2 | Access and authorization | `CREATE` is granted to `PUBLIC` on schema `public` | AMBER | `REVOKE CREATE ON SCHEMA public FROM PUBLIC` after confirming nothing relies on it |
| 3 | Access and authorization | Admin password managed in Secrets Manager | GREEN | — |
| 4 | Access and authorization | RBAC could not be assessed: Multi-AZ target, `SVV_` role views unavailable | UNKNOWN | Re-run against a single-AZ restore, or have a superuser supply the output |

## Reference links

- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `STL`, `SVCS`, `SVL`, `SVV`, `STV` all unusable on Multi-AZ; `SYS_*` only
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_APPLIED_MASKING_POLICY_LOG`, `SYS_CONNECTION_LOG`, `SYS_USERLOG` availability on both shapes
- [DescribeClusters](https://docs.aws.amazon.com/redshift/latest/APIReference/API_DescribeClusters.html) — `MasterPasswordSecretArn`, `IamRoles` and their `ApplyStatus`, `DefaultIamRoleArn`
- [RestoreFromClusterSnapshot](https://docs.aws.amazon.com/sdk-for-ruby/v3/api/Aws/Redshift/Types/RestoreFromClusterSnapshotMessage.html) — `manage_master_password` and `master_password_secret_kms_key_id` parameters
