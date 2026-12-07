# Module: networking

## What this module reports

**Where the warehouse sits on the network and what can reach it.** VPC, subnet group,
Availability Zones, security groups, public accessibility, port, endpoint, and Enhanced VPC
Routing.

Facts only. This module does **not** say whether public accessibility is acceptable — that is
`redshift-security`'s verdict. Report `publicly_accessible: true` and stop.

Needs SQL: **no**. Tier required: any — this is entirely control-plane.

## Detection

### Step 1 — provisioned cluster network facts

```
MCP:  the Redshift MCP server reports cluster configuration
CLI fallback:
  aws redshift describe-clusters --cluster-identifier <id> \
    --profile <p> --region <r> \
    --query 'Clusters[0].{VpcId:VpcId,SubnetGroup:ClusterSubnetGroupName,AZ:AvailabilityZone,
             SecondaryAZ:ClusterNamespaceArn,Public:PubliclyAccessible,
             Endpoint:Endpoint.Address,Port:Endpoint.Port,EVR:EnhancedVpcRouting,
             VpcSecurityGroups:VpcSecurityGroups,ElasticIp:ElasticIpStatus,
             MultiAZ:MultiAZ,AZRelocation:AvailabilityZoneRelocationStatus}'
```

What each field establishes:

- **`PubliclyAccessible`** — whether the cluster has a route from the internet. `true` does not
  by itself mean reachable; the security group and subnet routing decide. Report both.
- **`EnhancedVpcRouting`** — when enabled, `COPY` and `UNLOAD` traffic is forced through the VPC
  rather than the public network, which means S3 access requires a VPC endpoint, NAT, or internet
  gateway. Report the flag; the consequence is `redshift-security`'s and
  `redshift-operation-review`'s to judge.
- **`MultiAZ` / `AvailabilityZoneRelocationStatus`** — these determine the **system-view tier**.
  Multi-AZ is `sys-strict`. Carry this to every other module.
- **`ElasticIpStatus`** — an attached Elastic IP blocks conversion from single-AZ to Multi-AZ.

### Step 2 — subnet group detail

```
CLI:
  aws redshift describe-cluster-subnet-groups \
    --cluster-subnet-group-name <name> --profile <p> --region <r> \
    --query 'ClusterSubnetGroups[0].{Vpc:VpcId,Subnets:Subnets[].{Id:SubnetIdentifier,AZ:SubnetAvailabilityZone.Name,Status:SubnetStatus}}'
```

The Availability Zone count is load-bearing for two separate reasons, so report it as a number:

- **Multi-AZ requires a subnet group spanning three or more Availability Zones.** A cluster on a
  two-AZ subnet group cannot convert.
- **Serverless requires two Availability Zones without Enhanced VPC Routing, three with it.**

### Step 3 — security group rules

```
CLI:
  aws ec2 describe-security-groups --group-ids <sg-id> \
    --profile <p> --region <r> \
    --query 'SecurityGroups[].{Id:GroupId,Ingress:IpPermissions,Egress:IpPermissionsEgress}'
```

Report the ingress rules as read. Enumerate CIDR blocks by value — do not summarise as "open" or
"restricted", which is a judgment.

Note where `0.0.0.0/0` appears and on which port, as a **fact**. `redshift-security` rates it.

### Step 4 — serverless network facts

```
CLI:
  aws redshift-serverless get-workgroup --workgroup-name <name> \
    --profile <p> --region <r> \
    --query 'workgroup.{Public:publiclyAccessible,Subnets:subnetIds,
             SecurityGroups:securityGroupIds,Endpoint:endpoint.address,
             Port:port,EVR:enhancedVpcRouting,Status:status}'
```

Serverless has no `AvailabilityZone` field — placement follows the subnet list. Report the subnet
IDs and resolve their Availability Zones via `aws ec2 describe-subnets` if the count matters.

### Step 5 — port range constraint, provisioned only

**A Multi-AZ deployment cannot run outside ports 5431-5455 and 8191-8215.** Report the configured
port and whether it falls inside those ranges. A single-AZ cluster on port 5000 is fine today and
blocks a Multi-AZ conversion tomorrow — that is a fact worth surfacing, not a verdict.

## Output Schema

```yaml
networking:
  unavailable: false
  vpc_id: vpc-xxxxxxxx
  subnet_group: my-subnet-group          # null on serverless
  subnet_ids: [subnet-aaa, subnet-bbb]
  availability_zones: [us-east-1a, us-east-1b]
  availability_zone_count: 2
  availability_zone: us-east-1a          # null on serverless
  multi_az: false                        # null on serverless
  az_relocation_status: disabled         # null on serverless
  publicly_accessible: false
  endpoint: my-cluster.abc123.us-east-1.redshift.amazonaws.com
  port: 5439
  port_within_multi_az_ranges: true      # null on serverless
  enhanced_vpc_routing: false
  elastic_ip_status: null
  security_groups:
    - id: sg-xxxxxxxx
      ingress:
        - protocol: tcp
          from_port: 5439
          to_port: 5439
          cidrs: ["10.0.0.0/16"]
          source_security_groups: []
  system_view_tier: full                 # derived here, consumed everywhere
```

Keys that do not apply to the shape are present with `null`, never absent. An absent key is
indistinguishable from a key you forgot to read.

## Degradation

| Situation | Emit |
|---|---|
| `describe-clusters` denied | `unavailable: true`, `reason: "redshift:DescribeClusters denied for the connected identity"` |
| `describe-security-groups` denied | `security_groups: {unavailable: true, reason: "ec2:DescribeSecurityGroups denied"}` — keep the rest of the module |
| `describe-cluster-subnet-groups` denied | `subnet_ids: null`, `availability_zone_count: null` with a `reason` |
| Cluster status is not `available` | Emit what the API returned and set `reason` naming the status. Network facts on a resizing cluster can be stale. |

Never emit `publicly_accessible: false` for a call that failed. `false` is a confirmed fact and
reads as safe.

## Edge cases

- **`PubliclyAccessible: true` with a restrictive security group** is not reachable from the
  internet. Report both fields and let the judgment skill combine them. Reporting only the flag
  produces a false alarm.
- **Enhanced VPC Routing without an S3 VPC endpoint** breaks `COPY` and `UNLOAD`. Report the flag
  here; whether the endpoint exists belongs to the `integration` module.
- **Serverless placement is subnet-derived.** Do not synthesise an `availability_zone` value.
- **Multi-AZ has a secondary Availability Zone** that `describe-clusters` does not expose as a
  simple field. Do not guess it. Report `multi_az: true` and leave the secondary Availability
  Zone unreported unless the API returns it.
- **Cross-account security group references.** Ingress can name a security group in another
  account. Report the identifier as returned; do not attempt to resolve it.
- **This module never uses SQL**, so it works identically on all three tiers. It is the module
  that *establishes* the tier for everything else.

## Reference links

- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — subnet group must span three or more Availability Zones; two or more nodes per Availability Zone; port ranges 5431-5455 and 8191-8215; Elastic IP restrictions; `STL`/`STV`/`SVL`/`SVCS`/`SVV` all unavailable
- [Considerations when using Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-usage-considerations.html) — two Availability Zones without Enhanced VPC Routing, three with it
- [DescribeClusters](https://docs.aws.amazon.com/redshift/latest/APIReference/API_DescribeClusters.html) — the field list this module reads
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — elastic resize requires the EC2-VPC platform
