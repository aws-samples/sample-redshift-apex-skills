# Area 1: target-validity

## What this area settles

Whether the requested target **can legally exist** in this account and region, and whether the
**source is eligible** to become it. Nothing about size, cost, or performance — only
reachability.

Three questions, all binary:

1. Is the target node type orderable in this region?
2. Is the account allowed to run that many nodes of it?
3. Does the source meet the documented prerequisite for that target node size?

## Mapping to report-generation.md

**This area has no deduction bucket.** It is the only assessment area that contributes
**zero points** to the arithmetic. Do not invent a deduction for it.

What it contributes instead:

| Contribution | Where it lands in `report-generation.md` |
|---|---|
| Target node type not orderable in the region | Hard blocker **#2** |
| Source patch version below the target minimum | Hard blocker **#5** |
| No target named and `describe-node-configuration-options` unread | Sets `target_shape_not_determined` for **Category 2 (Capacity sizing), +10**. Scored there, not here. |

If you find yourself writing a `Pts` value greater than 0 with `Category = Target validity`,
you have made an error. Re-home the finding.

Needs SQL: **no**. AWS API only.

---

## Branch by migration type

### DC2 / DS2 → RA3 or RG

All three questions apply.

### RA3 → RG

Question 3 is the one that bites. See the patch-version table below.

### Provisioned → Serverless

Questions 1 and 3 do not apply — there is no node type to order and no patch prerequisite.
Question 2 becomes: is Redshift Serverless available in the region, and does the account have
namespace and workgroup quota headroom?

Serverless availability is regional. Confirm it rather than assuming, and confirm it with an
API call rather than from memory.

---

## Detection

### Step 1 — Is the target node type orderable here?

```
MCP:  the Redshift MCP server does not expose orderable options. Use the CLI.
CLI fallback:
  aws redshift describe-orderable-cluster-options \
    --node-type <target-node-type> --profile <p> --region <r>
```

- Non-empty `OrderableClusterOptions` → orderable. Record the returned
  `AvailabilityZones` and `ClusterVersion` verbatim as evidence.
- **Empty result → hard blocker #2.** The node type is not orderable in this region. Do not
  soften this into a recommendation.
- `AccessDenied` → **STOP** per Step 0 Action 4. Name the missing action
  (`redshift:DescribeOrderableClusterOptions`). An unread check is not a passing check.

Run it without `--node-type` first when the customer has not fixed on a target — it enumerates
what the region offers, which is a better answer than a guess.

### Step 2 — Does the account have node quota headroom?

```
CLI fallback:
  aws redshift describe-account-attributes --profile <p> --region <r>
  aws service-quotas list-service-quotas --service-code redshift --profile <p> --region <r>
```

Find the quota by **name** in the Service Quotas output (for example the per-cluster node quota
for the target family). **Do not guess a quota code.** If the quota you need is not in the
returned list, say so and treat it as a Gap.

Compare the node count from `describe-node-configuration-options` (Area 3 reads it; carry the
value in) against the quota value.

- Target node count exceeds an adjustable quota → **not** a hard blocker. It is a
  prerequisite step in the Migration Plan: request a quota increase, which is reversible and
  has no data impact. Record it as a MEDIUM finding with `Pts = 0`.
- Target node count exceeds a **non-adjustable** quota → the configuration is unreachable.
  Treat it exactly as hard blocker #2 and say which quota is non-adjustable.

### Step 3 — Source prerequisite for the target node size

Only for an **RA3 source moving to RG**.

| Source family | Target node size | Minimum source patch |
|---|---|---|
| RA3 | `rg.xlarge`, `rg.4xlarge` | `P201` or later |
| RA3 | `rg.large`, `rg.12xlarge` | `P202` or later |
| DC2 | any RG node size | **No patch prerequisite** |
| DS2 | any RG node size | **UNKNOWN — verify.** The published prerequisite covers RA3 and DC2 sources only. See the DS2 note below |

```
CLI fallback:
  aws redshift describe-clusters --cluster-identifier <id> --profile <p> --region <r> \
    --query 'Clusters[0].{Version:ClusterVersion,Revision:ClusterRevisionNumber,Track:MaintenanceTrackName}'
  aws redshift describe-cluster-versions --profile <p> --region <r>
```

**The hard part is the mapping, and you must not fake it.** `describe-clusters` returns
`ClusterVersion` and `ClusterRevisionNumber`. Translating a revision number into a patch
number (`P201`, `P202`) requires the Amazon Redshift patch release notes linked from
[Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html).

Three outcomes, and only three:

| Outcome | Verdict |
|---|---|
| Mapping established and the source is at or above the minimum | Pass. Record the revision number as evidence. |
| Mapping established and the source is below the minimum | **Hard blocker #5.** |
| Mapping could not be established | **UNKNOWN.** Not a pass, not a hard blocker. Record it as a **Gap** and as a HIGH-severity prerequisite step in the Migration Plan with `Pts = 0`. |

The third row is the one that gets abused. An unverified patch version is not a green light,
and it is also not grounds for firing a hard blocker you cannot evidence. It is a gap that the
customer settles before the move, and the report must say so in the Migration Plan.

**On a DS2 source specifically.** The patch-prerequisite table in the documentation names RA3 and DC2
sources. DS2 is absent, and the reason is visible elsewhere: the Node type details section of
[Amazon Redshift provisioned
clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-clusters.html) states that
dense storage (DS2) node types are **no longer available**, and DS2 has no specification row there.

Two readings are possible — that no prerequisite applies, or that the DS2-to-RG path simply was not
documented — and **this file does not choose between them.** Report the DS2 source as **UNKNOWN** on
this check and settle it with `describe-node-configuration-options` against the live cluster, which
returns what Redshift considers reachable today.

The same root cause produces the DS2 uncertainty in
[`resize-path.md`](resize-path.md). One withdrawn node family, two checks that cannot be closed from
documentation. Both resolve to UNKNOWN with a live-API remedy rather than to a guess in either
direction.

### Step 4 — Serverless availability (Provisioned → Serverless only)

```
CLI fallback:
  aws redshift-serverless list-namespaces --profile <p> --region <r>
  aws redshift-serverless list-workgroups --profile <p> --region <r>
  aws service-quotas list-service-quotas --service-code redshift-serverless --profile <p> --region <r>
```

A successful call in the target region establishes availability. An endpoint-resolution
failure or an `UnrecognizedClientException` for the region is evidence of unavailability —
report it as hard blocker #2 by analogy and state which call failed.

---

## Decision table

| Observation | Hard blocker | Pts | Severity | Notes |
|---|---|---|---|---|
| `describe-orderable-cluster-options` returns empty for the target node type | **Yes (#2)** | 0 | HIGH | Score cap to 59 applies. Offer the orderable list as the alternative. |
| Target exceeds a **non-adjustable** quota | **Yes (#2)** | 0 | HIGH | Name the quota. |
| Target exceeds an **adjustable** quota | No | 0 | MEDIUM | Quota-increase step in the plan, before the move. |
| RA3 source below `P201` for `rg.xlarge` / `rg.4xlarge` | **Yes (#5)** | 0 | HIGH | Remediation is to let the maintenance track land the patch, then re-assess. |
| RA3 source below `P202` for `rg.large` / `rg.12xlarge` | **Yes (#5)** | 0 | HIGH | Same. |
| DC2 source → any RG size, patch version unknown | No | 0 | LOW | DC2 has no patch prerequisite. Do not raise it. |
| Patch mapping not establishable | No | 0 | HIGH | UNKNOWN. Gap + plan prerequisite. Never a silent pass. |
| No target named by the user | No | 0 | — | Do **not** score here. Sets `target_shape_not_determined` for Category 2. |
| Target node type is a legacy family (`dc2.*`, `ds2.*`) from an RA3 or RG source | **Yes (#2)** | 0 | HIGH | Resize to legacy node types is not supported and the operation will not complete. |
| Serverless not available in the region | **Yes (#2)** | 0 | HIGH | State the failing call. |

**Do not deduct points in this area under any circumstance.** Every row above is `Pts = 0`.

---

## Edge cases

- **Target orderable but not in the source cluster's Availability Zone.** For a single-AZ
  cluster this matters for AZ-pinned architectures. Record the AZ list; it is a plan detail,
  not a blocker.
- **Customer names a node type that does not exist.** A typo (`ra3.4large`) returns empty, which
  looks identical to "not orderable in this region". Distinguish them: run
  `describe-orderable-cluster-options` with no `--node-type` and check whether the string
  appears anywhere in the output. Reporting a typo as a regional-availability blocker is a
  wrong finding, which Rule 14 rates HIGH.
- **`describe-orderable-cluster-options` is region-scoped, not account-scoped.** A node type
  available in another region tells you nothing. Always pass `--region`.
- **Cluster not `available`.** Step 0 Action 3 already stopped the assessment. Do not reach
  this area.
- **Deferred maintenance active on an RA3 source bound for RG.** The patch that would satisfy
  `P201`/`P202` may be deferred rather than absent. Read `DeferredMaintenanceWindows` and say
  so — the remediation is different (end the deferral) from an unpatched cluster.
- **Existing serverless target already in place.** A namespace with no workgroup is a valid
  data-sharing configuration, not a broken target. Do not report it as a defect.
- **Multiple target candidates.** If the customer is choosing between node types, run the
  orderable check for each and report a matrix. Do not pick one for them.

---

## Findings output

Rows for the Master Finding List. Columns are fixed by `report-generation.md` Step 1.

```
| # | Category | Finding | Counting Unit | Severity | Pts | Rule Applied |
```

| # | Category | Finding | Counting Unit | Severity | Pts | Rule Applied |
|---|---|---|---|---|---|---|
| target.1 | Target validity | `ra3.xlplus` returns no orderable options in `eu-west-1` | per node type | HIGH | 0 | `target.not_orderable` → hard blocker #2 |
| target.2 | Target validity | Source RA3 cluster at revision `<n>`; `rg.4xlarge` requires patch `P201` or later and the revision could not be mapped to a patch number | per prerequisite | HIGH | 0 | `target.patch_unknown` → UNKNOWN, Gap + plan prerequisite |
| target.3 | Target validity | Target node count 12 exceeds the account quota of 8 for the family; quota is adjustable | per quota | MEDIUM | 0 | `target.quota_adjustable` → plan prerequisite |

Every row carries `Pts = 0`. When a row sets `has_hard_blocker = True`, say which numbered
hard blocker it is so the reader can trace the cap.

Also emit, for the report's **Evidence → Target Configuration Options** section, the verbatim
`describe-orderable-cluster-options` and `describe-clusters` fragments the findings rest on.

---

## Reference links

Verified this session:

- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) — RG patch prerequisites, Spectrum, cursor, and Concurrency Scaling considerations
- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — including that resize to legacy node types is not supported
- [Quotas and limits in Amazon Redshift](https://docs.aws.amazon.com/redshift/latest/mgmt/amazon-redshift-limits.html)
- [DescribeNodeConfigurationOptions API](https://docs.aws.amazon.com/redshift/latest/APIReference/API_DescribeNodeConfigurationOptions.html)
