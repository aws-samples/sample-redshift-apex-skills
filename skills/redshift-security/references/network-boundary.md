# Layer 1: network-boundary

## What this layer settles

Whether an unauthenticated party on the internet can **reach the warehouse endpoint at all**.
Nothing about who can then log in (layer 3) or what they could read (layer 4) — only reachability.

Five questions:

1. Is the warehouse flagged publicly accessible?
2. Do the attached security groups permit ingress on the Redshift port from an unrestricted origin?
3. Is enhanced VPC routing on, so COPY/UNLOAD traffic stays inside the VPC?
4. Is there a Redshift-managed VPC endpoint, so clients reach the warehouse privately?
5. Is the port inside the supported ranges, and is it the default?

This layer outranks every other layer in the roadmap. An open network path makes the grant
hygiene downstream of it academic.

Needs SQL: **no**. AWS API only.
Tier required: **none** — `full`, `sys-only`, and `sys-strict` all assess this layer identically,
because nothing here is read from a system view.

---

## Detection

### Step 1 — Public accessibility and network placement

```
MCP:  the Redshift MCP server exposes cluster metadata; prefer it when available.
CLI fallback (provisioned):
  aws redshift describe-clusters --cluster-identifier <cluster-id> \
    --profile <profile> --region <region> \
    --query 'Clusters[0].{Public:PubliclyAccessible,VpcId:VpcId,SubnetGroup:ClusterSubnetGroupName,SGs:VpcSecurityGroups,EnhancedVpcRouting:EnhancedVpcRouting,Port:Endpoint.Port}'

CLI fallback (serverless):
  aws redshift-serverless get-workgroup --workgroup-name <workgroup> \
    --profile <profile> --region <region> \
    --query 'workgroup.{Public:publiclyAccessible,SubnetIds:subnetIds,SGs:securityGroupIds,EnhancedVpcRouting:enhancedVpcRouting,Port:endpoint.port}'
```

`AccessDenied` on either call → the whole layer is **UNKNOWN**. Name the missing action
(`redshift:DescribeClusters` or `redshift-serverless:GetWorkgroup`). Do not infer public
accessibility from the endpoint hostname.

### Step 2 — Security group ingress

```
CLI fallback:
  aws ec2 describe-security-groups --group-ids <sg-id> [<sg-id> ...] \
    --profile <profile> --region <region> \
    --query 'SecurityGroups[].{Id:GroupId,Ingress:IpPermissions}'
```

For each rule whose port range covers the warehouse port, classify the source:

| Source | Classification |
|---|---|
| `0.0.0.0/0` or `::/0` | Unrestricted |
| A `/0`–`/15` CIDR | Effectively unrestricted; treat as unrestricted and say why |
| A specific CIDR the customer confirms | Scoped |
| A referencing security group (`UserIdGroupPairs`) | Scoped, and the better pattern |
| A prefix list | Scoped; record the prefix list ID as evidence |

Also read the network ACLs on the subnets when a security group is unrestricted — an ACL can
still be blocking. If you did not read the ACLs, do not claim reachability, only permissiveness.

### Step 3 — Enhanced VPC routing

Read `EnhancedVpcRouting` from Step 1. When on, Redshift forces COPY and UNLOAD traffic through
the VPC, which makes VPC endpoint policies, network ACLs, and VPC flow logs apply to that
traffic. When off, that traffic routes over the internet, including to other AWS services.

Enhanced VPC routing **cannot be used with Redshift Spectrum**. If layer 5 finds Spectrum
external schemas in use, that is a design constraint to state, not a contradiction to resolve.

### Step 4 — Private connectivity

```
CLI fallback:
  aws redshift describe-endpoint-access --profile <profile> --region <region>
  aws ec2 describe-vpc-endpoints --profile <profile> --region <region> \
    --query 'VpcEndpoints[?contains(ServiceName, `redshift`) || contains(ServiceName, `s3`)].{Id:VpcEndpointId,Service:ServiceName,Type:VpcEndpointType}'
```

A Redshift-managed VPC endpoint is not reachable from the internet — it is reachable only from
its own VPC or a peered VPC as the route tables and security groups permit. Its presence is the
evidence that clients have a private path.

Prerequisites worth checking before recommending one: the provisioned cluster must be an RG or
RA3 node type with cluster relocation or Multi-AZ enabled, and the port must be inside
5431-5455 or 8191-8215.

---

## Rating criteria

| Observation | Rating | Severity | Note |
|---|---|---|---|
| Not publicly accessible, ingress scoped to specific CIDRs or referencing SGs, enhanced VPC routing on, private endpoint present | GREEN | — | The baseline. |
| Not publicly accessible, ingress scoped, enhanced VPC routing **off** | AMBER | MEDIUM | COPY/UNLOAD leaves the VPC. Maps to Config `redshift-enhanced-vpc-routing-enabled` and Security Hub `Redshift.7`. |
| Not publicly accessible, but a security group permits the warehouse port from an unrestricted origin | AMBER | MEDIUM | Not internet-reachable today, but one `PubliclyAccessible` flip away. Security Hub `Redshift.15`. |
| Publicly accessible **and** ingress on the warehouse port from an unrestricted origin | RED | HIGH | Reachable from the internet. Ranks first in the roadmap. Security Hub `Redshift.1`, severity Critical. |
| Publicly accessible with ingress scoped to specific CIDRs | AMBER | MEDIUM | Intentional-looking. Ask whether it is intended before escalating. |
| `describe-clusters` / `get-workgroup` denied or failed | **UNKNOWN** | — | Name the missing action. Never GREEN. |
| Security groups not readable (`ec2:DescribeSecurityGroups` denied) | **UNKNOWN** for questions 2 and 5 | — | Rate question 1 separately if it was readable. Partial reads produce partial ratings. |
| Publicly accessible flag read, ACLs not read | Rate the flag; mark reachability **UNKNOWN** | — | Permissive is not the same as reachable. Say which you established. |

A missing read is UNKNOWN even when the surrounding evidence looks reassuring. "No unrestricted
rule found in the two security groups I could read" is not "ingress is scoped" if a third group
was attached and unreadable.

---

## Hardening

Every command below is **for the customer to run**. This skill never executes one. A security
group change is a persistent change to the network boundary and takes effect immediately.

| Change | Customer-run command | Blast radius | Roadmap phase |
|---|---|---|---|
| Remove public accessibility | `aws redshift modify-cluster --cluster-identifier <id> --no-publicly-accessible` | **Immediately breaks every client connecting over the public endpoint.** Establish the private path first. Provisioned clusters may need a brief reboot to apply. | 0-30 |
| Same, serverless | `aws redshift-serverless update-workgroup --workgroup-name <wg> --no-publicly-accessible` | Same. The workgroup is briefly unavailable while it updates. | 0-30 |
| Revoke an unrestricted ingress rule | `aws ec2 revoke-security-group-ingress --group-id <sg-id> --protocol tcp --port <port> --cidr 0.0.0.0/0` | Cuts off any client currently relying on that rule, including ones nobody remembers. Enumerate connection sources from the connection log (layer 6) before revoking. Reversible by re-adding the rule. | 0-30 |
| Add a scoped ingress rule | `aws ec2 authorize-security-group-ingress --group-id <sg-id> --protocol tcp --port <port> --source-group <client-sg-id>` | Additive; widens access by exactly one source. Do this before the revoke, not after. | 0-30 |
| Turn on enhanced VPC routing | `aws redshift modify-cluster --cluster-identifier <id> --enhanced-vpc-routing` | **COPY and UNLOAD will fail** unless a VPC path to S3 exists (S3 gateway endpoint, or NAT for cross-Region buckets). Verify the path first. Requires a cluster reboot. Incompatible with Spectrum. | 31-60 |
| Create a Redshift-managed VPC endpoint | `aws redshift create-endpoint-access --cluster-identifier <id> --endpoint-name <name> --subnet-group-name <subnet-group> --vpc-security-group-ids <sg-id>` | Additive, no downtime. Needs `ec2:CreateVpcEndpoint`. Consumes VPC endpoint quota. | 0-30 |
| Move off the default port | `aws redshift modify-cluster --cluster-identifier <id> --port <port-in-5431-5455-or-8191-8215>` | Requires reboot and a client reconfiguration. **Obscurity, not a control** — do not present it as a substitute for scoping ingress. | 61-90 |

Sequence matters and getting it wrong causes an outage: add the private path, confirm clients
use it, then remove the public path. A report that lists the revoke without that ordering will
be executed in the wrong order.

---

## Edge cases

- **Publicly accessible but sitting behind a restrictive security group.** Reachability is
  blocked at the SG, not at the endpoint. Rate it AMBER and state both facts. Calling it RED
  overstates the exposure and gets the finding argued away.
- **Multi-AZ deployments cannot run outside ports 5431-5455 and 8191-8215.** A port
  recommendation that lands outside those ranges is not applicable to a Multi-AZ warehouse.
- **Multi-AZ deployments cannot have an Elastic IP attached**, and a cluster with an Elastic IP
  cannot be converted from Single-AZ to Multi-AZ. If you recommend Multi-AZ for availability
  alongside this layer, check for the Elastic IP first.
- **An RG or RA3 cluster on a port inside the supported ranges already has a Redshift-created
  VPC endpoint** with a private IP. If the cluster is publicly accessible, Redshift also
  attaches an Elastic IP to it. Do not report "no VPC endpoint" for such a cluster without
  reading `describe-endpoint-access`.
- **Spectrum in use plus a recommendation to enable enhanced VPC routing.** These conflict.
  Report the conflict and let the customer choose; do not silently drop either.
- **Cross-account access via a Redshift-managed VPC endpoint.** Legitimate architecture, not a
  defect. Record the consumer VPC and hand the authorization question to layer 5.
- **Single-subnet RG or RA3 cluster.** Valid, but it forfeits disaster-recovery features unless
  cluster relocation is enabled. That is an availability note, not a network finding.
- **Serverless workgroup with no `publiclyAccessible` field returned.** Treat a missing field as
  unread, not as `false`. UNKNOWN.
- **A security group shared with non-Redshift resources.** Revoking a rule affects everything
  using that group. Say so — the blast radius is wider than the warehouse.

---

## Findings output

Rows for the Finding List, per canonical Rule 5. Columns are
`| ID | Area | Finding | Evidence | Rating/Severity |`.

| ID | Area | Finding | Evidence | Rating/Severity |
|---|---|---|---|---|
| net.1 | Network boundary | Warehouse is publicly accessible and a security group permits TCP on the warehouse port from an unrestricted origin | `PubliclyAccessible: true`; SG `<sg-id>` ingress rule with CIDR `0.0.0.0/0` | RED / HIGH |
| net.2 | Network boundary | Enhanced VPC routing is off, so COPY and UNLOAD traffic is not confined to the VPC | `EnhancedVpcRouting: false` | AMBER / MEDIUM |
| net.3 | Network boundary | Security group membership could not be read, so ingress scope is not established | `AccessDenied` on `ec2:DescribeSecurityGroups` | UNKNOWN |

**Write the exposure and the fix, not the route in.** "Publicly accessible with unrestricted
ingress on the warehouse port" is the finding. The endpoint hostname, the port, and the admin
user name together are a working target description — do not assemble them into one line.

Because this layer can name internet-reachable endpoints, a report containing a RED here is
itself a sensitive artifact. Flag that in the report header and follow the handling rules in
[reporting-conventions.md](reporting-conventions.md).

---

## Reference links

Verified this session:

- [Controlling network traffic with Redshift enhanced VPC routing](https://docs.aws.amazon.com/redshift/latest/mgmt/enhanced-vpc-routing.html) — including that enhanced VPC routing cannot be used with Redshift Spectrum
- [Turning on enhanced VPC routing](https://docs.aws.amazon.com/redshift/latest/mgmt/enhanced-vpc-enabling-cluster.html)
- [Redshift-managed VPC endpoints](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-cross-vpc.html) — prerequisites and the fact that these endpoints are not internet-accessible
- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) — provisioned-cluster VPC endpoint behavior and port ranges
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — port range and Elastic IP limitations
- [Security in Amazon Redshift](https://docs.aws.amazon.com/redshift/latest/mgmt/iam-redshift-user-mgmt.html) — the four access-control levels
- [Security Hub CSPM controls for Amazon Redshift](https://docs.aws.amazon.com/securityhub/latest/userguide/redshift-controls.html) — `Redshift.1`, `Redshift.7`, `Redshift.15`
- [AWS Config rule `redshift-cluster-public-access-check`](https://docs.aws.amazon.com/config/latest/developerguide/redshift-cluster-public-access-check.html)
- [AWS Config rule `redshift-enhanced-vpc-routing-enabled`](https://docs.aws.amazon.com/config/latest/developerguide/redshift-enhanced-vpc-routing-enabled.html)
