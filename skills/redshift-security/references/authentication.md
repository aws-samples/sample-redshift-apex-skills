# Layer: Authentication

## What this layer settles

**How identities prove who they are, and whether any long-lived secret is involved.** Federation,
temporary credentials, Secrets Manager-held passwords, static database passwords, and IAM credential
hygiene.

Needs SQL: **partly**. Tier required: **any** for control-plane; `SYS_CONNECTION_LOG` is `SYS_*` and
works on all tiers.

## The preference order

Best first. Rate against this, not against an absolute.

| Method | Why it ranks here |
|---|---|
| **IAM Identity Center federation** | No database credential exists; identity comes from the IdP with its MFA and lifecycle |
| **`GetClusterCredentials` / `GetCredentials`** | Temporary credentials issued per session; nothing long-lived to steal |
| **Secrets Manager-held password** | A password exists but is centrally stored, rotatable, and auditable |
| **Static database password** | A long-lived secret held by whoever needs it, rotated by hand |
| **IAM user with a long-lived access key** | Rejected outright — see below |

## Detection

### Step 1 — how the admin identity is held

```
MCP:  the Redshift MCP server reports cluster configuration
CLI fallback:
  aws redshift describe-clusters --cluster-identifier <id> \
    --profile <p> --region <r> \
    --query 'Clusters[0].{MasterUsername:MasterUsername,
             SecretArn:MasterPasswordSecretArn,
             SecretKms:MasterPasswordSecretKmsKeyId}'
```

`MasterPasswordSecretArn` present means the admin password is managed in Secrets Manager, which is
the preferred posture for a password-based identity.

**Report presence only.** Never read the secret, never print its value, and never print a redacted
form that could be mistaken for real. If the identity you are assessing as has permission to read it,
that permission is itself worth reporting — but do not exercise it.

For serverless, read the namespace:

```
CLI:
  aws redshift-serverless get-namespace --namespace-name <ns> \
    --profile <p> --region <r> \
    --query 'namespace.{AdminUsername:adminUsername,SecretArn:adminPasswordSecretArn}'
```

### Step 2 — is federation in use

```
CLI:
  aws redshift describe-clusters --cluster-identifier <id> \
    --profile <p> --region <r> --query 'Clusters[0].IamRoles'
  aws sso-admin list-instances --profile <p> --region <r>
```

Federation is not a single flag on the cluster, so it must be inferred from the connecting identities:

```sql
-- SYS_CONNECTION_LOG: event, record_time, remote_host, remote_port, session_id,
--   database_name, user_name, auth_method, duration, ssl_version, ssl_cipher,
--   iam_auth_guid, application_name, plugin_name, ...
SELECT auth_method, user_name, plugin_name,
       count(*)                                    AS connections,
       count(iam_auth_guid)                        AS with_iam_auth_id
FROM sys_connection_log
WHERE record_time > dateadd(day, -30, getdate())
  AND event = 'initiating session'
GROUP BY 1, 2, 3
ORDER BY connections DESC;
```

Column names from
[SYS_CONNECTION_LOG](https://docs.aws.amazon.com/redshift/latest/dg/SYS_CONNECTION_LOG.html). Note:

- The columns are **`auth_method`** and **`user_name`**, and the timestamp is **`record_time`**.
- Filter on `event = 'initiating session'`; the view also logs authentication attempts and
  disconnections, so an unfiltered count is inflated.
- **`iam_auth_guid`** is the IAM authentication ID for the CloudTrail request. Its presence is the
  strongest available signal that a connection came through a federated or temporary-credential
  path rather than a database-native password.
- **`plugin_name`** names the connection plugin, which distinguishes IdP-federated clients.

**Visible only to superusers.** A non-superuser gets nothing, so an empty result is UNKNOWN rather
than a conclusion about authentication methods.

`IAM:` and `IAMR:` username prefixes indicate temporary-credential paths. Plain usernames indicate
database-native authentication.

**This check depends on connection logging being enabled** — see
[`audit-logging.md`](audit-logging.md). Without it, authentication method distribution is UNKNOWN, and
the layer can only rate the admin identity's storage.

### Step 3 — enumerate database users and find the long-lived ones

```sql
SELECT usename, usesuper, valuntil
FROM pg_user
ORDER BY usesuper DESC, usename;
```

`valuntil` is the password expiry. A `NULL` or far-future value on a password-based user means the
password never expires.

Users that never connect are a separate exposure: a credential exists for an identity nobody
monitors. Compare `pg_user` against the connection log's `dbusername` values over a meaningful
window, and report users with no connections.

### Step 4 — IAM credential hygiene

**Never propose creating an IAM user or a long-lived access key.** Not as a fix, not as a workaround,
not in an example. Use IAM roles with short-lived credentials, IAM Identity Center, or Secrets
Manager.

If the customer reaches Redshift through an IAM user with an access key, that is a **RED** and the
remediation is migration to a role. Key rotation is a mitigation on the way there, never the end
state.

```
CLI:
  aws iam list-access-keys --user-name <user> --profile <p> --region <r> \
    --query 'AccessKeyMetadata[].{Id:AccessKeyId,Status:Status,Created:CreateDate}'
```

Report the key's age and status. Do not print the key ID in full if the report leaves the account —
it is an identifier.

### Step 5 — where credentials might be sitting in the open

Two places worth checking, because a credential in either is worse than any configuration finding in
this layer:

- **Parameter groups.** Values are readable to anyone with `DescribeClusterParameters`.
- **Query text.** A `CREATE USER ... PASSWORD 'literal'` statement is recorded in
  `SYS_QUERY_TEXT` and in the user-activity log.

If a credential is found, the finding is **that it exists and where** — never the value. Treat it as
the highest-priority item in the report regardless of the layer's usual ordering.

## Rating criteria

| Observation | Rating | Why |
|---|---|---|
| IAM Identity Center federation, or temporary credentials only, with the admin password in Secrets Manager | GREEN | No long-lived database secret to steal |
| Admin password in Secrets Manager; connections use `IAM:` temporary credentials | GREEN | Sound posture |
| Admin password in Secrets Manager; some connections use static database passwords | AMBER | Long-lived secrets exist for non-admin identities |
| Static admin password with no Secrets Manager and no federation | AMBER | A long-lived credential rotated by hand |
| Database users with `valuntil` null or far-future | AMBER | Passwords that never expire |
| Database users with credentials and no connections in the window | AMBER | Unused credentials nobody monitors |
| **IAM user with a long-lived access key reaching Redshift** | RED | A long-lived credential outside any session boundary |
| **A credential found in a parameter value or query text** | RED | Readable to anyone with describe or log access |
| Connection logging off, so method distribution is unknown | **UNKNOWN** for method | Cannot claim what is in use |
| `describe-clusters` denied | **UNKNOWN** | Not GREEN |
| `SYS_CONNECTION_LOG` predicate unvalidated | **UNKNOWN** | An empty result from a wrong column is not evidence |

## Hardening

All customer-run. Every item is a persistent change, and this layer's changes are the most likely in
the whole skill to **lock someone out**. State who loses access on each.

**Move the admin password into Secrets Manager.** Rotates the password as part of the change — any
client using the old one breaks. Identify them first.

```bash
aws redshift modify-cluster --cluster-identifier <id> \
  --manage-master-password --profile <p> --region <r>
```

**Adopt temporary credentials** for applications, replacing stored passwords.

```bash
aws redshift get-cluster-credentials --cluster-identifier <id> \
  --db-user <user> --db-name <db> --duration-seconds 3600 \
  --profile <p> --region <r>
```

**Replace an IAM user with a role.** Confirm every consumer of the key has been migrated **before**
deactivating it — deactivating first is how an ETL pipeline dies at 2am.

**Set password expiry** on database users that have none.

```sql
ALTER USER <name> VALID UNTIL '2027-01-01';
```

**Drop unused database users** after confirming with the customer that nothing uses them. This is
irreversible in effect; the grants go with the user.

**Rotate any credential that was found in the open**, and remove it from wherever it was found. The
rotation is the smaller half — the credential is already exposed in query history and log files that
may be retained indefinitely, so those need attention too.

### Horizon placement

| Finding | Horizon |
|---|---|
| Credential found in a parameter or query text | 30 days |
| IAM user with a long-lived access key | 30 days |
| Static admin password with no Secrets Manager | 30 days |
| Passwords that never expire | 60 days |
| Unused database users | 60 days |
| Federation adoption | 90 days |

## Edge cases

- **Never output a secret**, and never read `MasterPasswordSecretArn`'s value. Presence is the fact.
- **`GetClusterCredentials` requires an IAM policy** scoped to a `dbuser` and `dbname`. An over-broad
  policy granting it for any user is an **authorization** finding — see
  [`authorization.md`](authorization.md) — not an authentication one. Pick one layer.
- **Serverless uses `GetCredentials`**, not `GetClusterCredentials`, and there is no cluster-level
  master username. Do not report a missing field as a finding.
- **A superuser's authentication method matters more than a regular user's.** Weight the finding by
  the privilege behind the credential.
- **This layer is fully assessable on `sys-strict`**, because `SYS_CONNECTION_LOG` and `pg_user` are
  both reachable on Multi-AZ.
- **`pg_catalog` is incomplete on Redshift** compared with PostgreSQL. Verify any predicate against it
  rather than porting a PostgreSQL query.

## Findings output

| # | Layer | Finding | Rating | Exposure | Remediation | Horizon |
|---|-------|---------|--------|----------|-------------|---------|
| 1 | Authentication | Admin password is static; `MasterPasswordSecretArn` absent | AMBER | A long-lived credential held outside any managed store, rotated manually | Enable `--manage-master-password`; identify clients using the current password first | 30 days |
| 2 | Authentication | 6 database users have `valuntil` null | AMBER | Passwords that never expire; a leaked one stays valid indefinitely | Set `VALID UNTIL` on each, or migrate them to temporary credentials | 60 days |
| 3 | Authentication | Authentication method distribution unknown: connection logging disabled | UNKNOWN | Unknown | Enable connection logging, then re-check | 30 days |

## Reference links

- [DescribeClusters](https://docs.aws.amazon.com/redshift/latest/APIReference/API_DescribeClusters.html) — `MasterUsername`, `MasterPasswordSecretArn`, `IamRoles`
- [RestoreFromClusterSnapshot](https://docs.aws.amazon.com/sdk-for-ruby/v3/api/Aws/Redshift/Types/RestoreFromClusterSnapshotMessage.html) — `manage_master_password` and `master_password_secret_kms_key_id` parameters
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_CONNECTION_LOG` and `SYS_USERLOG` availability on both provisioned clusters and serverless workgroups
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — `SYS_*` views only on Multi-AZ, which is why this layer relies on `SYS_CONNECTION_LOG`
- [Audit logging for Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-audit-logging.html) — connection log export, required for method distribution
