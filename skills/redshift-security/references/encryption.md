# Layer: Encryption

## What this layer settles

**Whether data is unreadable to anyone who obtains the storage or intercepts the connection.**
Encryption at rest with its key ownership, and encryption in transit.

Needs SQL: **no** for at-rest, **partly** for in-transit verification. Tier required: **any**.

## Detection

### Step 1 — encryption at rest, provisioned

```
MCP:  the Redshift MCP server reports cluster configuration
CLI fallback:
  aws redshift describe-clusters --cluster-identifier <id> \
    --profile <p> --region <r> \
    --query 'Clusters[0].{Encrypted:Encrypted,KmsKeyId:KmsKeyId,
             HsmStatus:HsmStatus,MultiAZ:MultiAZ}'
```

`Encrypted: true` alone is not the finding. **Key ownership is the finding**, and it requires reading
`KmsKeyId`:

| `KmsKeyId` | Meaning |
|---|---|
| absent while `Encrypted: true` | AWS-owned or AWS-managed key; the customer cannot control rotation, revoke access, or audit key usage independently |
| an ARN under the customer's account | customer-managed key; the customer controls the policy, rotation, and can revoke |
| an ARN in another account | a shared key; the grant lives elsewhere |
| `HsmStatus` populated | CloudHSM-backed |

**A Multi-AZ deployment cannot be created unencrypted.** So `Encrypted: false` on a cluster reporting
`MultiAZ: true` is a contradiction in your own read, not a customer finding — re-read before
reporting it.

### Step 2 — the key policy, when the key is customer-managed

```
CLI:
  aws kms describe-key --key-id <key-arn> --profile <p> --region <r> \
    --query 'KeyMetadata.{Manager:KeyManager,State:KeyState,Rotation:KeyRotationEnabled? ,Origin:Origin}'
  aws kms get-key-rotation-status --key-id <key-arn> --profile <p> --region <r>
```

Report whether automatic rotation is enabled. Note the limit of what rotation achieves: rotating a
KMS key changes the key material used for new encryption, and existing data remains readable through
the key's history. It is not a remediation for a suspected key compromise on its own.

Do not attempt to read the key policy document into the report verbatim if it names principals — it
is customer-identifying topology.

### Step 3 — serverless encryption at rest

```
CLI:
  aws redshift-serverless get-namespace --namespace-name <ns> \
    --profile <p> --region <r> --query 'namespace.{KmsKeyId:kmsKeyId,Status:status}'
```

Serverless namespaces are encrypted. As with provisioned, the reportable fact is which key.

### Step 4 — encryption in transit

```
CLI:
  aws redshift describe-cluster-parameters --parameter-group-name <pg> \
    --profile <p> --region <r> \
    --query 'Parameters[?ParameterName==`require_ssl`].{Value:ParameterValue,Source:Source}'
```

**Report `Source`.** `engine-default` means nobody chose it. An explicit `false` set by a user is a
different finding from a default that was never reviewed, and the conversation with the customer
differs accordingly.

`require_ssl: false` does not mean connections are unencrypted — it means they are **permitted** to
be. Clients may still use TLS. The exposure is that a misconfigured client can connect in cleartext
and nothing prevents it.

To establish what is actually happening rather than what is permitted:

```sql
-- SYS_CONNECTION_LOG: event, record_time, remote_host, remote_port, session_id,
--   database_name, user_name, auth_method, duration, ssl_version, ssl_cipher, mtu,
--   ssl_compression, ssl_expansion, iam_auth_guid, application_name, driver_version,
--   os_version, plugin_name, protocol_version, global_session_id
SELECT ssl_version, ssl_cipher, count(*) AS connections
FROM sys_connection_log
WHERE record_time > dateadd(day, -7, getdate())
  AND event = 'initiating session'
GROUP BY 1, 2
ORDER BY connections DESC;
```

Three things to get right here, from
[SYS_CONNECTION_LOG](https://docs.aws.amazon.com/redshift/latest/dg/SYS_CONNECTION_LOG.html):

- The timestamp column is **`record_time`**, not `event_time`.
- **`ssl_version` is empty when SSL is disabled.** That is the signal for a cleartext connection —
  an empty string rather than a null or a missing row.
- Filter on `event = 'initiating session'`. The view logs authentication attempts, connections,
  **and disconnections**, so an unfiltered count double-counts every session.

`SYS_CONNECTION_LOG` is a `SYS_*` view and works on **all three tiers**, which makes it the reliable
way to verify in-transit encryption on Multi-AZ where `SVV_` is unavailable.

**It is visible only to superusers.** A non-superuser gets nothing, so an empty result from a
non-privileged identity is UNKNOWN, not "all connections encrypted".

Note that this query depends on connection logging being enabled — see
[`audit-logging.md`](audit-logging.md). Without it, the check is UNKNOWN.

**Serverless has no parameter group**, so `require_ssl` does not apply. Verify in transit from
`SYS_CONNECTION_LOG` and report the parameter as not applicable rather than as absent.

## Rating criteria

| Observation | Rating | Why |
|---|---|---|
| Encrypted with a customer-managed key, rotation enabled, `require_ssl: true` set by a user | GREEN | Data unreadable at rest and in transit, with the customer controlling the key |
| Encrypted with a customer-managed key, `require_ssl: true`, rotation not enabled | GREEN | Rotation is a defence-in-depth preference, not a gap |
| Encrypted with an AWS-managed key, `require_ssl: true` | AMBER | Encrypted, but the customer cannot revoke or independently audit key usage |
| `require_ssl` at `engine-default` | AMBER | Cleartext connections are permitted; nobody chose this |
| `require_ssl: false` set explicitly by a user | AMBER | A deliberate decision to permit cleartext; confirm the reason |
| `SYS_CONNECTION_LOG` shows connections with no TLS version | RED | Cleartext connections are occurring, not merely permitted |
| **Not encrypted at rest** | RED | Storage is readable to anyone who obtains it; also blocks Multi-AZ conversion |
| KMS key state is not `Enabled` | RED | The cluster may become unreadable |
| `describe-clusters` or `describe-cluster-parameters` denied | **UNKNOWN** | Not GREEN |
| Connection logging off, so in-transit cannot be verified | **UNKNOWN** for in-transit | Permitted is not the same as actual |
| Predicate on `SYS_CONNECTION_LOG` unvalidated | **UNKNOWN** | An empty result from a wrong column name is not evidence |

## Hardening

All customer-run. Every item is a persistent change.

**Encrypt an unencrypted cluster.** This is not a toggle — it requires a snapshot, a restore into a
new encrypted cluster, and an endpoint cutover. **Expect downtime and plan a window.** It is the
largest-effort item this layer produces, which is why it belongs in **30 days** despite the effort:
an unencrypted warehouse is the exposure everything else in this layer assumes away.

```bash
# Snapshot, then restore encrypted into a new cluster, then cut over.
aws redshift create-cluster-snapshot --cluster-identifier <id> \
  --snapshot-identifier pre-encryption --profile <p> --region <r>
aws redshift restore-from-cluster-snapshot --cluster-identifier <new-id> \
  --snapshot-identifier pre-encryption --encrypted --kms-key-id <key-arn> \
  --profile <p> --region <r>
```

**Require TLS.** Parameter group change; **may require a reboot**, and it will break any client
currently connecting without TLS. Establish from `SYS_CONNECTION_LOG` which clients those are
**before** applying it — this is the change most likely to cause an incident in this layer.

```bash
aws redshift modify-cluster-parameter-group --parameter-group-name <pg> \
  --parameters ParameterName=require_ssl,ParameterValue=true \
  --profile <p> --region <r>
```

**Move to a customer-managed key.** Same snapshot-and-restore path as encrypting, so combine the two
if both apply rather than doing it twice. **30 days** if unencrypted, **90 days** if the only issue
is key ownership.

**Enable key rotation.** Low risk, no downtime.

```bash
aws kms enable-key-rotation --key-id <key-arn> --profile <p> --region <r>
```

### Horizon placement

| Finding | Horizon |
|---|---|
| Not encrypted at rest | 30 days |
| Cleartext connections observed | 30 days |
| KMS key not `Enabled` | 30 days |
| `require_ssl` not enforced | 30 days |
| AWS-managed key where the customer needs independent control | 90 days |
| Rotation not enabled | 90 days |

## Edge cases

- **Never output a key ARN's key policy verbatim** if it names principals — that is customer
  topology. Report whether the policy is scoped, not its contents.
- **Cross-Region snapshot copy of an encrypted cluster** needs a snapshot copy grant in the
  destination Region. A copy configured without one fails, so a cross-Region DR position may not
  exist even though it appears configured. Cross-reference `redshift-operation-review`.
- **Encryption cannot be turned off** once enabled, and cannot be turned on in place. Both directions
  are snapshot-and-restore.
- **`require_ssl: true` does not verify the server certificate.** Client-side verification is a
  client configuration, outside Redshift. Say so rather than implying the cluster setting closes it.
- **Multi-AZ is always encrypted.** Do not raise an encryption finding against a Multi-AZ cluster
  without re-reading.
- **`sys-strict` (Multi-AZ)** loses `SVV_`, but `SYS_CONNECTION_LOG` is `SYS_*` and works — so this
  layer is fully assessable on Multi-AZ, unlike authorization.
- **This report is sensitive.** A finding stating that a cluster is unencrypted and publicly
  reachable is an attack target. See [`reporting-conventions.md`](reporting-conventions.md).

## Findings output

| # | Layer | Finding | Rating | Exposure | Remediation | Horizon |
|---|-------|---------|--------|----------|-------------|---------|
| 1 | Encryption | Encrypted at rest with an AWS-managed key; no customer-managed key | AMBER | The customer cannot revoke key access or independently audit key usage | Restore into a cluster encrypted with a customer-managed key | 90 days |
| 2 | Encryption | `require_ssl` at `engine-default`; cleartext connections are permitted | AMBER | Any client may connect without TLS; credentials and results traverse the network in cleartext | Set `require_ssl=true` after identifying non-TLS clients from `SYS_CONNECTION_LOG` | 30 days |
| 3 | Encryption | In-transit posture unverifiable: connection logging is disabled | UNKNOWN | Unknown | Enable connection logging, then re-check | 30 days |

## Reference links

- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — a Multi-AZ data warehouse cannot be created unencrypted; `SVV_` and the legacy families are unavailable, leaving `SYS_*` only
- [SYS monitoring views](https://docs.aws.amazon.com/redshift/latest/dg/serverless_views-monitoring.html) — `SYS_CONNECTION_LOG` availability on both provisioned clusters and serverless workgroups
- [DescribeClusters](https://docs.aws.amazon.com/redshift/latest/APIReference/API_DescribeClusters.html) — `Encrypted`, `KmsKeyId`, `HsmStatus` fields
- [RestoreFromClusterSnapshot](https://docs.aws.amazon.com/sdk-for-ruby/v3/api/Aws/Redshift/Types/RestoreFromClusterSnapshotMessage.html) — the `encrypted`, `kms_key_id`, and `master_password_secret_kms_key_id` parameters used by the encrypt-via-restore path
- [Amazon Redshift snapshots and backups](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-snapshots.html) — snapshot copy grants for cross-Region copy of encrypted snapshots
