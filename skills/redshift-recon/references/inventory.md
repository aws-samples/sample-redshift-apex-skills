# Module: inventory

What compute is running, on what version, on what maintenance track.

Needs SQL: **no**. AWS API only.

## Detection order

1. Deployment type (already settled in Step 0 — carry it in)
2. Compute shape
3. Version and track
4. Maintenance window and pending changes
5. Reserved capacity (provisioned only)

## Provisioned cluster

```
MCP:  the Redshift MCP server reports cluster identity and shape from discovery
CLI fallback:
  aws redshift describe-clusters --cluster-identifier <id> --profile <p> --region <r>
```

Fields to extract:

| Fact | Source field |
|---|---|
| Status | `ClusterStatus` |
| Node type | `NodeType` |
| Node count | `NumberOfNodes` |
| Cluster type | `ClusterType` (`single-node` / `multi-node`) |
| Engine version | `ClusterVersion` |
| Maintenance track | `MaintenanceTrackName` (`current` / `trailing` / a fixed version) |
| Maintenance window | `PreferredMaintenanceWindow` |
| Pending changes | `PendingModifiedValues` |
| Multi-AZ | `MultiAZ` and/or `AvailabilityZoneRelocationStatus` |
| Created | `ClusterCreateTime` |
| Availability zone | `AvailabilityZone` |
| Enhanced VPC routing | `EnhancedVpcRouting` |
| Deferred maintenance | `DeferredMaintenanceWindows` |

**Node-type family matters downstream.** Classify it, because the migration and cost skills
branch on it:

- `dc2.*` — previous-generation, local storage. **Still available** — `dc2.large` and
  `dc2.8xlarge` both carry current specification rows. A migration candidate, not an expiring one.
- `ds2.*` — **no longer available.** The Node type details section of
  [Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-clusters.html)
  states that dense storage (DS2) node types are no longer available, and DS2 has no specification
  row there. Record the fact; a DS2 cluster is running on a family that cannot be provisioned any
  more. **Do not attach an end-of-life date** — none is published, and "no longer available" is a
  provisioning statement rather than a shutdown date.
- `ra3.*` — current generation, managed storage, compute separate from storage.
- `rg.*` — current generation. Note that migrating an existing RA3 cluster to `rg.xlarge`
  or `rg.4xlarge` requires source patch `P201` or later, and to `rg.large` or `rg.12xlarge`
  requires `P202` or later. DC2 clusters can migrate to RG regardless of patch version.

Record the family verbatim alongside the raw `NodeType`. Do not infer a "recommended"
target — that is `redshift-migration-check`.

### Reserved nodes

```
aws redshift describe-reserved-nodes --profile <p> --region <r>
```

Record count, node type, term, and expiry per reservation. `redshift-cost-intelligence`
consumes this to compute coverage. Do not compute coverage here.

## Serverless workgroup

```
CLI fallback:
  aws redshift-serverless get-workgroup --workgroup-name <name> --profile <p> --region <r>
  aws redshift-serverless get-namespace --namespace-name <ns> --profile <p> --region <r>
```

Fields to extract:

| Fact | Source |
|---|---|
| Workgroup status | `workgroup.status` |
| Base capacity (RPU) | `workgroup.baseCapacity` |
| Max capacity (RPU) | `workgroup.maxCapacity` |
| Enhanced VPC routing | `workgroup.enhancedVpcRouting` |
| Publicly accessible | `workgroup.publiclyAccessible` |
| Port | `workgroup.port` |
| Config parameters | `workgroup.configParameters` |
| Namespace | `workgroup.namespaceName` |
| Namespace status | `namespace.status` |
| KMS key | `namespace.kmsKeyId` |
| Admin username | `namespace.adminUsername` |
| Log exports | `namespace.logExports` |
| Attached IAM roles | `namespace.iamRoles`, `namespace.defaultIamRoleArn` |

**Leave node fields `null`.** Serverless has no node type or node count. Do not synthesize
an equivalent — the cost and migration skills handle RPU and node shapes separately.

`maxCapacity` unset means no ceiling on scaling. Report it as `null`, which is a different
fact from a high ceiling.

## Edge cases

- **Cluster not `available`** — report the status verbatim and set
  `checks_limited_by_status: true`. Do not stop; API-level facts are still readable.
- **`PendingModifiedValues` non-empty** — a change is queued. Record it; it changes what a
  later re-run will see.
- **Deferred maintenance active** — record the window. It means patches are not landing on
  the normal schedule.
- **Namespace with no workgroup** — legal (used for data sharing only). Report the namespace
  with `workgroup: null` rather than treating it as an error.
- **Paused provisioned cluster** — status reflects the pause. SQL modules will be
  unavailable; that is expected, not a failure to report as an error.

## Output Schema

```yaml
target:
  deployment_type: provisioned | serverless
  identifier: <cluster-identifier | workgroup-name>
  region: <region>
  account_id: <12-digit>          # mask before sharing outside the account
  status: <status string>
  system_view_tier: full | sys-only | sys-strict

inventory:
  unavailable: false
  reason: null
  # provisioned
  node_type: <string | null>
  node_type_family: dc2 | ds2 | ra3 | rg | null
  node_count: <int | null>
  cluster_type: single-node | multi-node | null
  multi_az: <bool | null>
  availability_zone: <string | null>
  engine_version: <string | null>
  maintenance_track: <string | null>
  maintenance_window: <string | null>
  deferred_maintenance: <list | null>
  pending_modified_values: <map | null>
  enhanced_vpc_routing: <bool | null>
  created_at: <ISO8601 | null>
  reserved_nodes:
    - node_type: <string>
      count: <int>
      term_years: <number>
      expires_at: <ISO8601>
  # serverless
  base_capacity_rpu: <int | null>
  max_capacity_rpu: <int | null>
  namespace_name: <string | null>
  namespace_status: <string | null>
  log_exports: <list | null>
  iam_roles: <list | null>
```

Emit every key. Use `null` for facts that do not apply to this deployment type; use
`unavailable: true` + `reason:` only when a fact that *should* have been readable was not.
