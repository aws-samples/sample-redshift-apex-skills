# Layer: Authorization

## What this layer settles

**What each identity can actually reach once authenticated.** Superusers, RBAC structure, schema and
table grants, `PUBLIC` grants, column-level grants, row-level security, and dynamic data masking.

Needs SQL: **yes**, almost entirely. Tier required: `full` or `sys-only`.

## This layer degrades severely on `sys-strict`

Authorization facts live in `SVV_` views — `svv_roles`, `svv_user_grants`, `svv_role_grants`,
`svv_rls_policy`, `svv_masking_policy`, `svv_relation_privileges`. **None of them exists on a
provisioned Multi-AZ deployment**, which supports `SYS_*` monitoring views only.

On `sys-strict`, most of this layer is:

```
Rating: UNKNOWN
Reason: SVV_ authorization views are unavailable on provisioned Multi-AZ; SYS_* views only.
Settled by: a superuser supplying the view output, or running the assessment against a
            snapshot restored to a single-AZ cluster.
```

What still works on `sys-strict`: `pg_user` for superusers, and `SYS_APPLIED_MASKING_POLICY_LOG`,
which shows masking policies **actually applied during execution** — a different fact from policies
defined, and one that only appears if queries ran against masked columns.

An unearned GREEN on an authorization control is the worst output this skill can produce. Report the
UNKNOWN.

## Detection

### Step 1 — superusers

```sql
SELECT usename, usesuper, usecreatedb FROM pg_user WHERE usesuper = true;
```

A superuser bypasses **all** object permissions — every grant, every row-level policy, every masking
policy. Rate against whether each has a stated reason, not against an invented ceiling. Two
superusers with documented reasons is a better posture than one undocumented.

### Step 2 — RBAC structure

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

**Two things this makes assessable that a bare role list does not:**

- **`admin_option`** — a user who can grant a role onward can extend access without any further
  approval. That is an escalation path and belongs in the findings, not a footnote.
- **`granted_role_name`** — role-to-role grants nest. Walk the chain rather than reading one level;
  the effective privilege of a role is not what its direct grant suggests.

**Visibility.** Both views are visible to superusers and to users with `ACCESS SYSTEM TABLE`.
Everyone else sees only their own grants. A non-superuser reading few rows has observed nothing
about the warehouse — that is UNKNOWN, and on a security control an unearned GREEN is the worst
available outcome.

Per-user grants with no roles defined means permissions drift silently as people join and leave.
Nested role grants can also produce privilege the customer did not intend — walk the chain rather
than reading one level.

### Step 3 — `PUBLIC` grants

```sql
SELECT nspname AS schema_name, nspacl
FROM pg_namespace
WHERE nspacl IS NOT NULL;
```

A `CREATE` grant to `PUBLIC` on a schema lets any user create objects there. Redshift's `public`
schema carries this by default, and leaving it is common and rarely deliberate.

Worse is a `SELECT` grant to `PUBLIC` on a table holding sensitive data — that is every
authenticated identity, including ones created later.

### Step 4 — object-level grants on sensitive objects

```sql
SELECT namespace_name, relation_name, identity_name, identity_type, privilege_type
FROM svv_relation_privileges
ORDER BY namespace_name, relation_name;
```

Ask the customer which schemas hold sensitive data rather than inferring from names. `schema_pii` is
a signal; `schema_7` is not, and guessing wrong produces either a false alarm or a missed exposure.

### Step 5 — column-level grants, row-level security, and masking

```sql
SELECT * FROM svv_rls_policy;
SELECT * FROM svv_masking_policy;
SELECT * FROM svv_attached_masking_policy;
```

These are the controls that let one table serve users with different entitlements. Report which
exist, which are **attached**, and to what.

A defined policy that is not attached does nothing. That gap is the most common failure here: the
control was built and never applied.

`SYS_APPLIED_MASKING_POLICY_LOG` confirms application at runtime. Use it as corroboration, and note
that an empty result may mean no queries touched masked columns rather than that masking is broken.

### Step 6 — the `GetClusterCredentials` policy scope

An IAM policy granting `redshift:GetClusterCredentials` with `DbUser` wildcarded lets the holder
obtain credentials **as any database user, including a superuser**. That is an authorization
escalation path, and it is invisible from inside the database.

```
CLI:
  aws iam get-role-policy --role-name <role> --policy-name <policy> \
    --profile <p> --region <r>
  aws iam list-attached-role-policies --role-name <role> --profile <p> --region <r>
```

Report whether the resource ARNs are scoped to specific `dbuser` and `dbname` values. Do not paste
the policy document verbatim if it names principals.

## Rating criteria

| Observation | Rating | Why |
|---|---|---|
| Roles defined and used, few justified superusers, no `PUBLIC` grants beyond defaults, sensitive columns masked and policies attached | GREEN | Access is narrow and deliberate |
| Roles defined and used, `PUBLIC` `CREATE` revoked, superusers justified | GREEN | Sound posture |
| Per-user grants with no roles defined | AMBER | Drifts as people change; does not scale |
| `CREATE` granted to `PUBLIC` on a schema | AMBER | Any authenticated user can create objects there |
| Nested role grants producing unintended privilege | AMBER | The effective grant is not what the direct grant suggests |
| Masking or RLS policies defined but **not attached** | AMBER | The control exists and does nothing |
| Superusers with no stated reason each | AMBER | Each bypasses every other control in this layer |
| **`SELECT` granted to `PUBLIC` on a table holding sensitive data** | RED | Every authenticated identity can read it, including future ones |
| **`GetClusterCredentials` policy with `DbUser` wildcarded** | RED | The holder can obtain superuser credentials |
| Tier is `sys-strict` | **UNKNOWN** | `SVV_` authorization views unavailable on Multi-AZ |
| Non-superuser connection, enumeration incomplete | **UNKNOWN** | Cannot claim coverage |
| Zero rows from an unvalidated policy query | **UNKNOWN** | Ambiguous between no policies and no privilege |
| Sensitive schemas not identified by the customer | **UNKNOWN** for object grants | Guessing from names produces false results |

`redshift-operation-review` also rates access hygiene, as one of ten areas. **When the engagement is
security-framed, this layer owns the verdict and that skill cites it.**

## Hardening

All customer-run, and every one is a **persistent privilege change**. State **who loses access** on
each — a `REVOKE` that locks out an ETL service account at 2am is a worse outcome than the exposure it
closed. That is the single most important sentence in this section.

**Revoke `CREATE` on `public` from `PUBLIC`.** Confirm first that no tool creates temporary objects
there.

```sql
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
```

**Revoke `SELECT` from `PUBLIC`** on sensitive tables and grant to a role instead.

```sql
REVOKE SELECT ON <schema>.<table> FROM PUBLIC;
GRANT SELECT ON <schema>.<table> TO ROLE analyst;
```

**Introduce roles** to replace per-user grants.

```sql
CREATE ROLE analyst;
GRANT USAGE ON SCHEMA reporting TO ROLE analyst;
GRANT SELECT ON ALL TABLES IN SCHEMA reporting TO ROLE analyst;
GRANT ROLE analyst TO "IAM:jane.doe";
```

**Attach the masking policies that exist**, which is cheaper than designing new ones and closes a
real gap.

```sql
ATTACH MASKING POLICY <policy> ON <schema>.<table> (<column>) TO ROLE analyst;
```

**Scope the `GetClusterCredentials` policy** to specific `dbuser` and `dbname` ARNs. This is the
highest-value change in the layer, because it closes an escalation path that no in-database control
can see.

**Reduce superusers** by granting the specific privilege each one actually needs. Removing a superuser
who runs an unattended job breaks the job — establish what each does first.

### Horizon placement

| Finding | Horizon |
|---|---|
| `SELECT` to `PUBLIC` on sensitive data | 30 days |
| `GetClusterCredentials` with wildcarded `DbUser` | 30 days |
| Masking or RLS defined but not attached | 30 days |
| `CREATE` to `PUBLIC` on a schema | 60 days |
| Per-user grants replaced by roles | 60 days |
| Superuser reduction | 60 days |
| Column-level and row-level control design where none exists | 90 days |
| Multi-tenancy boundary redesign | 90 days |

## Edge cases

- **A superuser bypasses masking and RLS.** A report claiming a column is masked, on a cluster with
  five superusers, is misleading unless it says so.
- **A defined but unattached policy is not a control.** Check attachment, not existence.
- **Zero rows is ambiguous.** Say which of "no policies" and "no privilege" you established.
- **Datashare permissions are a separate grant surface** — see
  [`data-sharing.md`](data-sharing.md). A consumer's access is not visible in local grants.
- **Lake Formation-managed catalogues** apply permissions outside Redshift's grants entirely. Report
  that the catalogue is Lake Formation-managed; the effective permission set is not in these views.
- **`GRANT` and `REVOKE` are writes.** Surface them; never run them.
- **`pg_catalog` is incomplete on Redshift.** Verify predicates rather than porting PostgreSQL
  queries.

## Findings output

| # | Layer | Finding | Rating | Exposure | Remediation | Horizon |
|---|-------|---------|--------|----------|-------------|---------|
| 1 | Authorization | An IAM role's policy grants `redshift:GetClusterCredentials` with `DbUser` wildcarded | RED | The role holder can obtain credentials as any database user, including a superuser | Scope the resource ARNs to specific `dbuser` and `dbname` | 30 days |
| 2 | Authorization | 2 masking policies are defined and neither is attached | AMBER | Sensitive columns are unmasked despite the control existing | `ATTACH MASKING POLICY` to the intended tables and roles | 30 days |
| 3 | Authorization | Permissions granted directly to 14 users; no roles defined | AMBER | Entitlements drift as people join and leave; no reviewable structure | Introduce roles and migrate grants; state which users lose which grant | 60 days |
| 4 | Authorization | Authorization could not be assessed: Multi-AZ target, `SVV_` views unavailable | UNKNOWN | Unknown | Have a superuser supply the view output, or assess a single-AZ restore | 30 days |

## Reference links

- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `STL`, `SVCS`, `SVL`, `SVV`, `STV` are all unusable on Multi-AZ, which supports `SYS_*` views only
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_APPLIED_MASKING_POLICY_LOG` availability on both provisioned clusters and serverless workgroups
- [System tables and views reference](https://docs.aws.amazon.com/redshift/latest/dg/cm_chap_system-tables.html) — `SVV_` views reference transient `STV_` tables, which is why they follow `STV_` availability
- [redshift-guide skill](https://docs.aws.amazon.com/redshift/latest/dg/cm_chap_system-tables.html) — Redshift is not PostgreSQL: `pg_catalog` is incomplete, so PostgreSQL grant-introspection queries do not port directly
