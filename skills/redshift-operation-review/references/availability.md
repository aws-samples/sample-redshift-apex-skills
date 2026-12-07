# Area: Availability

## What this area settles

**Whether the warehouse survives the loss of a component, and how long recovery takes.** Multi-AZ
posture, relocation capability, snapshot-based recovery position, maintenance window discipline,
and — where it applies — Concurrency Scaling as burst headroom.

This area does **not** cover backup mechanics; that is
[`backup-dr.md`](backup-dr.md), which owns snapshot retention and cross-Region copy. Availability
consumes those facts and rates the resulting recovery posture. **Do not re-rate a snapshot finding
here.**

Priority: this is the **highest blast radius** area in the skill. An availability RED outranks a
performance RED and a cost RED.

Needs SQL: **no**. Tier required: **any** — entirely control-plane and CloudWatch.

## Detection

### Step 1 — deployment shape and Multi-AZ posture

```
MCP:  the Redshift MCP server reports cluster configuration
CLI fallback:
  aws redshift describe-clusters --cluster-identifier <id> \
    --profile <p> --region <r> \
    --query 'Clusters[0].{MultiAZ:MultiAZ,
             AZRelocation:AvailabilityZoneRelocationStatus,
             AZ:AvailabilityZone,NodeType:NodeType,
             Nodes:NumberOfNodes,ClusterStatus:ClusterStatus,
             SubnetGroup:ClusterSubnetGroupName,
             ElasticIp:ElasticIpStatus,Encrypted:Encrypted}'
```

Three distinct postures, and they are not a spectrum:

- **Multi-AZ** — Redshift maintains compute in a second Availability Zone and fails over
  automatically.
- **Single-AZ with Availability Zone relocation enabled** — no standby compute, but Redshift can
  move the cluster to another Availability Zone on failure. Recovery is not instant.
- **Single-AZ with relocation disabled** — recovery means restoring a snapshot, by hand.

### Step 2 — establish whether Multi-AZ is even reachable

Rating a single-AZ cluster RED is only fair if Multi-AZ is achievable. Check the blockers before
recommending it:

| Blocker | Consequence |
|---|---|
| Subnet group spans fewer than three Availability Zones | cannot convert; the subnet group must be changed first |
| Cluster is unencrypted | cannot convert; **Multi-AZ cannot be created unencrypted** |
| Single-node cluster on RG or RA3 | cannot convert; Multi-AZ needs two or more nodes **per Availability Zone** |
| An Elastic IP is attached | cannot convert from single-AZ to Multi-AZ |
| Port outside 5431-5455 or 8191-8215 | cannot convert at that port |
| Region does not offer Multi-AZ | cannot convert |

When a blocker exists, the finding is the blocker, and the recommendation addresses the blocker
first. "Enable Multi-AZ" against a two-AZ subnet group is advice the customer cannot act on.

### Step 3 — recovery position

Read the facts from [`backup-dr.md`](backup-dr.md) rather than re-querying: newest usable snapshot
age and status, automated retention, and whether cross-Region copy is configured. Rate the
**recovery posture** those facts imply.

### Step 4 — maintenance window and version discipline

```
CLI:
  aws redshift describe-clusters --cluster-identifier <id> \
    --profile <p> --region <r> \
    --query 'Clusters[0].{Window:PreferredMaintenanceWindow,
             Track:MaintenanceTrackName,
             AllowVersionUpgrade:AllowVersionUpgrade,
             PendingActions:PendingActions}'
```

A maintenance window overlapping the workload's peak is a self-inflicted outage. Compare the
window against the busiest hours from the `workload` recon module rather than judging the window
in isolation.

**Serverless has no maintenance window.** It uses online patching: updates land within 14 days
during an idle period, typically taking up to 15 minutes, and **if no 15-minute idle window occurs
within 14 days the endpoint may become briefly unavailable.** For a 24x7 serverless workload that
is a real availability characteristic — rate it, do not omit it because there is no window to
inspect.

### Step 5 — burst headroom

Concurrency Scaling absorbs concurrency spikes on provisioned clusters. Read whether it is enabled
per WLM queue from the `configuration` recon module.

One trap: **a cluster above 32 nodes that classic-resizes to `rg.12xlarge` loses Concurrency
Scaling**, and freshly created `rg.12xlarge` clusters above 32 nodes do not support it. If the
customer is planning that move, the burst headroom disappears with it — note it and cross-reference
`redshift-migration-check`.

## Rating criteria

| Observation | Rating | Why |
|---|---|---|
| Multi-AZ enabled, subnet group spans 3+ Availability Zones, encrypted | GREEN | Automatic failover with no standing blocker |
| Single-AZ, relocation enabled, recent usable snapshot, cross-Region copy on | GREEN | Relocation plus a tested recovery position is a defensible posture |
| Single-AZ, relocation enabled, no cross-Region copy | AMBER | Survives an Availability Zone event; a Region event has no position |
| Single-AZ, relocation disabled, recent usable snapshot | AMBER | Recovery is manual and measured in hours |
| Single-AZ, relocation disabled, newest snapshot older than automated retention or not `available` | RED | No usable recovery position |
| `AutomatedSnapshotRetentionPeriod: 0` and no recent manual snapshot | RED | No recovery position at all |
| Maintenance window overlaps the busiest hours observed | AMBER | Scheduled disruption during peak |
| Serverless, 24x7 workload with no 15-minute idle window in the observation period | AMBER | Online patching may cause brief unavailability |
| Multi-AZ desirable but blocked by subnet, encryption, node count, Elastic IP, or port | AMBER | Named blocker; the blocker is the finding |
| `describe-clusters` denied, or shape not established | **UNKNOWN** | Not GREEN. Excluded from the denominator. |
| Cluster status is not `available` | **UNKNOWN** | State is in flux; facts are unreliable |

## Recommendations for RED and AMBER

All customer-run. State the blast radius on each.

**Convert to Multi-AZ** — requires encryption, two or more nodes per Availability Zone, and a
subnet group spanning three or more Availability Zones. Causes a cluster restart.

```bash
aws redshift modify-cluster --cluster-identifier <id> --multi-az \
  --profile <p> --region <r>
```

**Enable Availability Zone relocation** — cheaper than Multi-AZ, and the right first step when
Multi-AZ is blocked. Relocation is not available on Multi-AZ, where Redshift determines it.

```bash
aws redshift modify-cluster --cluster-identifier <id> \
  --availability-zone-relocation --profile <p> --region <r>
```

**Restore automated snapshots** — the cheapest fix for a RED recovery position.

```bash
aws redshift modify-cluster --cluster-identifier <id> \
  --automated-snapshot-retention-period 7 --profile <p> --region <r>
```

**Move the maintenance window** off the observed peak.

```bash
aws redshift modify-cluster --cluster-identifier <id> \
  --preferred-maintenance-window sun:07:00-sun:07:30 --profile <p> --region <r>
```

**Take a manual snapshot now** when the recovery position is RED. This is the one recommendation
worth putting first in the report regardless of ordering, because it closes the gap immediately.

Every command above modifies a cluster. Several cause a restart or brief unavailability. None of
them is this skill's to run.

## Edge cases

- **Multi-AZ cannot be paused or resumed**, and cannot be manually relocated. If the customer uses
  pause for cost control, Multi-AZ removes that option — name the tradeoff rather than
  recommending Multi-AZ unconditionally.
- **Relocation and Multi-AZ are alternatives, not a ladder.** Do not recommend enabling relocation
  on a Multi-AZ cluster.
- **Single-node clusters** have no intra-cluster redundancy at all. Multi-AZ is unavailable for
  single-node RG and RA3. The honest rating is RED with the node count as the blocker.
- **Serverless availability is not configurable.** Rate the online patching characteristic and the
  recovery point posture; do not invent a Multi-AZ recommendation for a workgroup.
- **A cluster mid-resize or mid-restore** returns inconsistent facts. Pre-flight should have
  stopped the assessment. If it did not, this area is UNKNOWN.
- **Cross-Region snapshot copy on an encrypted cluster** needs a snapshot copy grant in the
  destination Region. A copy configured without one fails silently from the source's perspective —
  check the grant before rating cross-Region copy GREEN.

## Findings output

| # | Area | Finding | Rating | Recommendation |
|---|------|---------|--------|----------------|
| 1 | Availability | Single-AZ with relocation disabled; newest manual snapshot 9 days old against 1-day automated retention | RED | Take a manual snapshot now, then raise automated retention to 7 days |
| 2 | Availability | Multi-AZ is blocked: subnet group spans 2 Availability Zones, 3 required | AMBER | Extend the subnet group to a third Availability Zone before converting |
| 3 | Availability | Maintenance window sun:03:00 overlaps the observed weekly batch peak | AMBER | Move the window to sun:07:00-sun:07:30 |
| 4 | Availability | Concurrency Scaling enabled on the default queue | GREEN | — |

## Reference links

- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — Multi-AZ limitations: encryption mandatory, two or more nodes per Availability Zone, subnet group needs three or more Availability Zones, no pause or resume, no manual relocation, port ranges, Elastic IP restrictions, Region availability, `SYS_*` views only
- [Converting a Single-AZ data warehouse to a Multi-AZ data warehouse](https://docs.aws.amazon.com/redshift/latest/mgmt/convert-saz-to-maz.html) — the `modify-cluster --multi-az` path and its system-view consequence
- [Considerations when using Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-usage-considerations.html) — online patching within 14 days during idle periods, up to 15 minutes, and the brief-unavailability case when no idle window occurs
- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) — Concurrency Scaling eligibility above 32 nodes on `rg.12xlarge` and its dependence on the resize path
- [Amazon Redshift snapshots and backups](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-snapshots.html) — retention, cross-Region copy, and copy grants
