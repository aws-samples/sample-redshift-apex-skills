# Diagnostic role — least-privilege setup

**Run this yourself.** The skills surface it; they never execute it. Creating a role and
granting privileges are persistent writes and are outside the read-only contract every
Redshift APEX skill operates under.

## Why this role exists

The read-only contract lives in [`../../../rules/AGENTS.md`](../../../rules/AGENTS.md) and in
the skills themselves, but a rule in a document is a rule the agent can talk itself out of.
This role puts the guard **in the database**: even a caller that bypasses the skills cannot
write, because the database refuses. That holds only after section 4a: every user inherits
write privileges from `PUBLIC` by default, and the role alone does not remove them.

## What it gives the assessment

- `SYS_*` monitoring views across the whole warehouse (needs `sys:monitor`).
- `SVV_*` catalog views for table design, RBAC, datashares, external schemas.
- `SELECT` on user schemas, if you want table-level facts beyond the catalog.

## What it does NOT give

- Any DDL or DML. The role grants none, but the identity also holds whatever `PUBLIC` holds;
  section 4a removes the defaults.
- Superuser.
- The ability to read table data, unless you opt in at the bottom.

Replace `<ASSESSOR>` throughout. For an IAM identity the database name is the IAM principal
prefixed with `IAM:` or `IAMR:`, quoted, for example:

- `"IAM:redshift-apex-assessor"` — IAM user, if one already exists
- `"IAMR:redshift-apex-assessor"` — **IAM role, preferred**

---

## 1. The role

```sql
CREATE ROLE apex_diagnostic;

COMMENT ON ROLE apex_diagnostic IS
    'Read-only role for Redshift APEX assessments. No DDL, no DML, no superuser.';
```

## 2. `SYS:MONITOR` — the grant that decides whether the assessment is meaningful

Without this, `SYS_*` views return **only the caller's own queries**. Every workload finding
then describes one user rather than the warehouse, and the output looks complete — so the
error is invisible.

The skills detect the missing role and **STOP** rather than reporting a partial picture. This
is the single most important line in this file.

```sql
GRANT ROLE sys:monitor TO ROLE apex_diagnostic;
```

## 3. Catalog and metadata access

`SVV_` and `SYS_` views live in `pg_catalog`. `USAGE` is needed to reach them.

```sql
GRANT USAGE ON SCHEMA pg_catalog TO ROLE apex_diagnostic;

-- Lets the assessment enumerate schemas and objects it has been granted.
GRANT SELECT ON ALL TABLES IN SCHEMA pg_catalog TO ROLE apex_diagnostic;
```

`GRANT SHOW VIEW` is present on newer Redshift versions. If it errors, skip it — the `SVV_*`
views already cover metadata discovery.

```sql
-- GRANT SHOW VIEW ON ALL TABLES IN SCHEMA pg_catalog TO ROLE apex_diagnostic;
```

## 4. The identity

Preferred: an **IAM role**, so credentials are short-lived and nothing long-lived exists to
leak. Redshift auto-creates the database user on first federated connection, so no
`CREATE USER` is needed.

```sql
GRANT ROLE apex_diagnostic TO "IAMR:<ASSESSOR>";
```

If the assessment connects as an existing database user instead:

```sql
-- GRANT ROLE apex_diagnostic TO "<ASSESSOR>";
```

**Do NOT create an IAM user or a long-lived access key for this.** Use an IAM role with
short-lived credentials, IAM Identity Center, or Secrets Manager.

## 4a. `PUBLIC` defaults — revoke them, or the identity can still write

Every database user is a member of `PUBLIC`, and `"IAMR:<ASSESSOR>"` is no exception. By
default Redshift gives every user `CREATE` and `USAGE` on schema `public`, and `TEMP` on the
database, through `PUBLIC`
([GRANT](https://docs.aws.amazon.com/redshift/latest/dg/r_GRANT.html)). Sections 1-4 grant no
write, but until these defaults are revoked the assessor can still create tables in `public`,
and probe 5d fails.

Run in **every database the assessment connects to**. The privileges are per database.

```sql
REVOKE CREATE ON SCHEMA public FROM PUBLIC;

-- Optional: also stops temporary tables. Redshift Spectrum queries need TEMP.
-- REVOKE TEMP ON DATABASE <DATABASE> FROM PUBLIC;
```

**This changes every non-superuser, not only the assessor.** Users and applications that create
tables in `public` through the default lose that ability. Before revoking, grant
`CREATE ON SCHEMA public` explicitly to the users, groups or roles that need it. If revoking is
not acceptable in this database, the assessing identity can write, and the assessment there is
**not** read-only. Say so rather than presenting it as read-only.

Other administrators may also have granted privileges to `PUBLIC`. Those apply to the assessor
too. That includes `ALTER DEFAULT PRIVILEGES … GRANT … TO PUBLIC`, which hands write privileges
on tables created later to every user. All three queries must return no rows; revoke anything
they list, or treat the setup as not read-only.

```sql
SELECT namespace_name, privilege_type
FROM svv_schema_privileges
WHERE identity_type = 'public'
  AND privilege_type NOT IN ('USAGE');

-- Everything except SELECT: INSERT, UPDATE, DELETE, DROP, REFERENCES, and any other
-- privilege type the view reports, such as TRUNCATE or ALTER.
SELECT namespace_name, relation_name, privilege_type
FROM svv_relation_privileges
WHERE identity_type = 'public'
  AND privilege_type <> 'SELECT';

-- Default privileges that future objects will grant to PUBLIC.
SELECT schema_name, object_type, owner_name, privilege_type
FROM svv_default_privileges
WHERE grantee_type = 'public'
  AND privilege_type <> 'SELECT';
```

Run them as the administrator: a non-superuser sees only some identities in these views. On
Multi-AZ the `SVV_` views do not exist (see the note at the end), so probe 5d is the only check
there.

## 5. Optional — `SELECT` on user data

Most of the assessment needs **no** access to table contents. Table design, skew, sortedness,
statistics staleness, and workload facts all come from catalog and monitoring views.

Grant this only if you want checks that read actual rows, and prefer naming specific schemas
over `ALL SCHEMAS`. Anything granted here becomes readable by the assessment, and the report
is a document that gets shared.

```sql
-- GRANT USAGE ON SCHEMA <schema> TO ROLE apex_diagnostic;
-- GRANT SELECT ON ALL TABLES IN SCHEMA <schema> TO ROLE apex_diagnostic;
```

For schemas holding sensitive columns, prefer **column-level grants**:

```sql
-- GRANT SELECT (col_a, col_b) ON <schema>.<table> TO ROLE apex_diagnostic;
```

---

## Verification

Run these **as the assessing identity**, not as superuser.

**5a. The role is held, and `sys:monitor` came with it.**

```sql
SELECT role_name FROM svv_user_grants WHERE user_name = current_user;

SELECT role_name, granted_role_name FROM svv_role_grants
WHERE role_name = 'apex_diagnostic';
```

**5b. `SYS_*` is warehouse-scoped rather than caller-scoped.** If this returns a count close
to your own session's query count, `sys:monitor` is NOT active.

```sql
SELECT count(DISTINCT user_id) AS distinct_users_visible
FROM sys_query_history
WHERE start_time > dateadd(day, -7, getdate());
```

**5c. Catalog views are reachable.**

```sql
SELECT count(*) FROM svv_table_info;
```

**5d. Writes are refused.** EACH of these MUST fail with a permission error. If any succeeds,
the identity can write — stop and fix it before running an assessment. The usual causes:

- `CREATE TABLE` succeeds: `PUBLIC` still has its default `CREATE` on schema `public`
  (section 4a), or the identity, one of its roles, or `PUBLIC` was granted `CREATE` elsewhere.
- Any probe succeeds and `usesuper` is `true`: the connection is a superuser, such as the admin
  user. That path is unsupported.
- These probes do not write to existing tables. A write privilege such as `INSERT`, `UPDATE`,
  `DELETE`, `TRUNCATE` or `DROP` granted to `PUBLIC` on a table, directly or through default
  privileges, is caught by the second and third queries in section 4a, not here.

```sql
-- CREATE TABLE apex_write_probe (id INT);
-- DROP TABLE IF EXISTS apex_write_probe;
-- VACUUM;
-- ANALYZE;
-- GRANT SELECT ON svv_table_info TO PUBLIC;
```

---

## Teardown

Revoking the role does not remove the auto-created database user.

```sql
-- REVOKE ROLE apex_diagnostic FROM "IAMR:<ASSESSOR>";
-- DROP ROLE apex_diagnostic;

-- Only if section 4a was applied and you want the Redshift defaults back:
-- GRANT CREATE ON SCHEMA public TO PUBLIC;
-- GRANT TEMP ON DATABASE <DATABASE> TO PUBLIC;
```

---

## Note on Multi-AZ

On a provisioned Multi-AZ deployment, `SVV_` views do not exist — Multi-AZ supports `SYS_*`
monitoring views only. Section 3 and the `SVV_` verification queries will not work there, and
the skills report the affected areas as **UNKNOWN** by design. `sys:monitor` still matters,
and section 5b still works.

Source: [Multi-AZ deployment — Limitations](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html)
