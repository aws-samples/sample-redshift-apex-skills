# Module: security

## What this module reports

**The security-relevant configuration facts, as read.** Encryption at rest and in transit, audit
logging destinations, attached IAM roles, database roles and users, and whether row-level security
or dynamic data masking policies exist.

Facts only. This module does **not** rate posture, score compliance, or recommend hardening —
that is `redshift-security`. Overlapping facts with that skill is expected and fine; overlapping
**verdicts** is a defect.

Needs SQL: **partly** — control-plane facts need no SQL, RBAC and policy facts do.
Tier required: `full` or `sys-only` for the `SVV_` policy views; **`sys-strict` loses them**.

## Detection

### Step 1 — encryption and control-plane facts, provisioned

```
MCP:  the Redshift MCP server reports cluster configuration
CLI fallback:
  aws redshift describe-clusters --cluster-identifier <id> \
    --profile <p> --region <r> \
    --query 'Clusters[0].{Encrypted:Encrypted,KmsKeyId:KmsKeyId,
             HsmStatus:HsmStatus,IamRoles:IamRoles,
             DefaultIamRole:DefaultIamRoleArn,
             MasterUsername:MasterUsername,
             ManageMasterPassword:MasterPasswordSecretArn}'
```

- **`Encrypted`** plus **`KmsKeyId`** distinguish an AWS-managed key from a customer-managed key.
  Report the ARN; do not judge which is appropriate.
- **`MasterPasswordSecretArn`** present means the admin password is managed in Secrets Manager.
  Report presence only — **never output the ARN's secret value or attempt to read it.**
- **`IamRoles`** — enumerate the attached role ARNs and their `ApplyStatus`. A role in
  `adding` or `removing` state is not yet usable.

**A Multi-AZ deployment cannot be created unencrypted**, so `Encrypted: false` on a Multi-AZ
cluster is a contradiction worth flagging as a data-quality problem in your own read, not a
finding about the customer.

### Step 2 — encryption in transit

```
CLI:
  aws redshift describe-cluster-parameters --parameter-group-name <pg> \
    --profile <p> --region <r> \
    --query 'Parameters[?ParameterName==`require_ssl`].{Name:ParameterName,Value:ParameterValue,Source:Source}'
```

Report the value and the `Source`. `engine-default` means it was never set deliberately, which is
a different fact from an explicit `false`.

Serverless does not expose a parameter group. Report `require_ssl: null` with a reason rather than
inferring a value.

### Step 3 — audit logging destination

```
CLI (provisioned):
  aws redshift describe-logging-status --cluster-identifier <id> \
    --profile <p> --region <r>
CLI (serverless):
  aws redshift-serverless get-namespace --namespace-name <ns> \
    --profile <p> --region <r> --query 'namespace.logExports'
```

The available destinations differ by shape and this is a hard difference, not a preference:

| Shape | Destinations |
|---|---|
| Provisioned | Amazon S3 **or** CloudWatch Logs |
| Serverless | **CloudWatch Logs only** |

Serverless log types are `userlog`, `connectionlog`, and `useractivitylog`. Report which are
exported; an empty list means audit logging is off.

### Step 4 — database roles, users, and grants

```sql
-- Users explicitly granted roles
-- SVV_USER_GRANTS: user_id, user_name, role_id, role_name, admin_option
SELECT user_name, role_name, admin_option
FROM svv_user_grants
ORDER BY role_name, user_name;

-- Roles granted to other roles (nested grants)
-- SVV_ROLE_GRANTS: role_id, role_name, granted_role_id, granted_role_name
SELECT role_name, granted_role_name
FROM svv_role_grants
ORDER BY role_name;

-- Superusers
SELECT usename, usesuper, usecreatedb FROM pg_user WHERE usesuper = true;
```

**Visibility caveat, and it changes what a zero row count means.** `SVV_USER_GRANTS` and
`SVV_ROLE_GRANTS` are visible to superusers and to users holding `ACCESS SYSTEM TABLE`. Everyone
else **sees only the roles granted to themselves**, or only identities they own.

So zero rows is ambiguous unless you know the connected identity's privilege level. Read it first
and report accordingly:

```sql
SELECT current_user, usesuper FROM pg_user WHERE usename = current_user;
```

- superuser or `ACCESS SYSTEM TABLE` -> the row count is the warehouse's
- otherwise -> the row count is the caller's own grants; emit
  `reason: "connected identity is not a superuser; role enumeration is scoped to the caller"`

Column names above are from
[SVV_USER_GRANTS](https://docs.aws.amazon.com/redshift/latest/dg/r_SVV_USER_GRANTS.html) and
[SVV_ROLE_GRANTS](https://docs.aws.amazon.com/redshift/latest/dg/r_SVV_ROLE_GRANTS.html).

`SVV_ROLES` is not used here: the grant views above carry `role_name` directly, so listing roles
separately adds a call without adding a fact.

Report the **count** of superusers and their names. A superuser count is a fact;
"too many superusers" is a verdict.

### Step 5 — row-level security and dynamic data masking

```sql
SELECT * FROM svv_rls_policy;
SELECT * FROM svv_masking_policy;
```

These are `SVV_` views, so they are **unavailable on `sys-strict` (Multi-AZ)**. Emit the keys as
`unavailable` with the reason rather than `[]`, which reads as "no policies exist".

`SYS_APPLIED_MASKING_POLICY_LOG` is a `SYS_*` view and works on all tiers — it shows policies
actually applied during query execution, which is a different fact from policies defined. Report
both when available and label which is which.

## Output Schema

```yaml
security:
  unavailable: false
  encryption_at_rest:
    encrypted: true
    kms_key_id: arn:aws:kms:us-east-1:<account>:key/<key-id>
    hsm: null
  encryption_in_transit:
    require_ssl: true
    source: user                         # user | engine-default | null
  audit_logging:
    enabled: true
    destination: cloudwatch              # s3 | cloudwatch | null
    log_types: [userlog, connectionlog, useractivitylog]
    s3_destination_available: true       # false on serverless
  iam_roles:
    - arn: arn:aws:iam::<account>:role/<name>
      apply_status: in-sync
  default_iam_role: null
  admin_password_in_secrets_manager: true
  superusers:
    count: 2
    names: [awsuser, etl_admin]
  rbac:
    role_count: 6
    roles: [analyst, loader, sys:monitor]
  rls_policies:
    unavailable: true
    reason: "svv_rls_policy is unavailable on provisioned Multi-AZ; SYS_* views only"
  masking_policies:
    unavailable: true
    reason: "svv_masking_policy is unavailable on provisioned Multi-AZ; SYS_* views only"
```

## Degradation

| Situation | Emit |
|---|---|
| Tier is `sys-strict` | `rls_policies` and `masking_policies` as `unavailable: true` with the Multi-AZ reason |
| SQL unreachable entirely | `rbac`, `superusers`, `rls_policies`, `masking_policies` all `unavailable: true`; keep the control-plane keys |
| Non-superuser connection | Catalogue views may return a narrowed set. Set `reason: "connected identity is not a superuser; enumeration may be incomplete"` alongside the values |
| `describe-logging-status` denied | `audit_logging: {unavailable: true, reason: "..."}` — never `enabled: false` |

**`enabled: false` and "could not check" are different facts.** Conflating them creates a false
clean bill of health in the downstream security assessment, which is the worst outcome this
module can cause.

## Edge cases

- **Never output a secret.** Report that `MasterPasswordSecretArn` exists. Do not read it, do not
  print it, do not print a redacted form that could be mistaken for real.
- **`Encrypted: true` says nothing about key ownership.** Report the `KmsKeyId`; an AWS-managed
  key and a customer-managed key are both `true`.
- **`require_ssl` on serverless** has no parameter-group equivalent. `null` with a reason, not
  `false`.
- **`sys:monitor` is a role like any other** in `svv_roles`, and whether the assessing identity
  holds it is a pre-flight concern, not a security finding. Report it in the role list.
- **IAM role `ApplyStatus`.** A role listed but not `in-sync` cannot be assumed by the cluster.
  Report the status, not just the ARN.
- **Zero rows from a policy view is ambiguous** between no policies and no privilege. Say which
  you established.

## Reference links

- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — Multi-AZ cannot be unencrypted; `STL`/`STV`/`SVL`/`SVCS`/`SVV` all unavailable
- [Audit logging for Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-audit-logging.html) — CloudWatch Logs is the only serverless destination; `userlog`, `connectionlog`, `useractivitylog`
- [Use CloudWatch as a destination for Redshift audit logs](https://aws.amazon.com/blogs/big-data/using-aws-cloudwatch-as-destination-for-amazon-redshift-audit-logs/) — provisioned clusters can target S3 or CloudWatch; the three log file types
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_APPLIED_MASKING_POLICY_LOG` and `SYS_CONNECTION_LOG` availability on both shapes
- [System monitoring (provisioned only)](https://docs.aws.amazon.com/redshift/latest/dg/c_intro_system_views.html) — `STL`/`STV`/`SVCS`/`SVL` are provisioned-only
