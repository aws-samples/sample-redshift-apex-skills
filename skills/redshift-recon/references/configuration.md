# Module: configuration

## What this module reports

**The knobs that are set, and whether they were set deliberately.** Parameter group values, WLM
configuration, maintenance track and window, and version. For serverless, the workgroup config
parameters and the base and max RPU.

Facts only. Whether a WLM configuration suits the workload is `redshift-operation-review`'s call.

Needs SQL: **no** for the control-plane path. Tier required: any.

## Detection

### Step 1 — version, track, and maintenance window

```
MCP:  the Redshift MCP server reports cluster configuration
CLI fallback:
  aws redshift describe-clusters --cluster-identifier <id> \
    --profile <p> --region <r> \
    --query 'Clusters[0].{Version:ClusterVersion,Revision:ClusterRevisionNumber,
             Track:MaintenanceTrackName,Window:PreferredMaintenanceWindow,
             AllowVersionUpgrade:AllowVersionUpgrade,
             PendingActions:PendingActions,
             PendingModified:PendingModifiedValues}'
```

`ClusterRevisionNumber` is the patch level. It matters beyond curiosity: **RA3 to RG migration has
a minimum patch prerequisite** — P201 for `rg.xlarge` and `rg.4xlarge`, P202 for `rg.large` and
`rg.12xlarge`, and DC2 clusters can migrate regardless of patch version.

> **要検証** — no documented mapping from `ClusterRevisionNumber` to the `P201`/`P202` patch
> labels was located. Report the raw revision number and do **not** derive a patch label from it.
> `redshift-migration-check` treats the prerequisite as UNKNOWN rather than asserting it, which is
> the correct handling.

`PendingModifiedValues` and `PendingActions` reveal changes that will land at the next maintenance
window. A non-empty value means the current configuration is not the future configuration — report
it.

### Step 2 — parameter group values, and their source

```
CLI:
  aws redshift describe-cluster-parameters --parameter-group-name <pg> \
    --profile <p> --region <r> \
    --query 'Parameters[].{Name:ParameterName,Value:ParameterValue,
             Source:Source,ApplyType:ApplyType,ResetRequired:IsModifiable}'
```

**Report `Source` for every parameter.** `engine-default` means nobody chose it; `user` means
someone did. That distinction is the whole value of this module — a default that happens to be
wrong is a different finding from a deliberate choice that is wrong.

Parameters worth reporting explicitly, whatever their value:

| Parameter | Why it is reported |
|---|---|
| `require_ssl` | encryption in transit; also read by the `security` module |
| `wlm_json_configuration` | the full WLM definition |
| `enable_user_activity_logging` | whether user-activity logging is on |
| `statement_timeout` | a global ceiling on statement duration |
| `datestyle`, `search_path` | affect query behaviour and surprise migrations |
| `auto_analyze` | whether Redshift maintains statistics itself |
| `enable_case_sensitive_identifier` | changes identifier resolution; breaks tooling if flipped |

### Step 3 — WLM configuration

Extract `wlm_json_configuration` and report it **verbatim** as returned, plus a parsed summary:
queue count, whether Auto WLM or Manual WLM is in effect, concurrency and memory per queue, query
monitoring rules, and Concurrency Scaling per queue.

Do not paraphrase the JSON. A misread queue definition is a silent error, and the raw value lets
the reader check.

For a serverless target there is no parameter group. Read the workgroup instead:

```
CLI:
  aws redshift-serverless get-workgroup --workgroup-name <name> \
    --profile <p> --region <r> \
    --query 'workgroup.{Base:baseCapacity,Max:maxCapacity,
             ConfigParameters:configParameters,Track:trackName,
             Status:status,Port:port}'
```

Serverless does **not** accept these WLM configuration keys: `max_execution_time`,
`short_query_queue`, `auto_wlm`, `concurrency_scaling`, `priority`, `queue_type`,
`query_concurrency`, `memory_percent_to_use`, `user_group`, `user_group_wild_card`. The `hop` and
`change_query_priority` actions are also unsupported, and queue priorities are provisioned-only.
Report `wlm: null` with that reason rather than an empty object.

### Step 4 — usage limits

```
CLI (provisioned):
  aws redshift describe-usage-limits --cluster-identifier <id> \
    --profile <p> --region <r>
CLI (serverless):
  aws redshift-serverless list-usage-limits \
    --resource-arn <workgroup-arn> --profile <p> --region <r>
```

Report the feature type, limit type, amount, period, and breach action. A limit with
`breach-action: log` behaves very differently from `disable` — report the action, not just the
number.

## Output Schema

```yaml
configuration:
  unavailable: false
  version: "1.0"
  revision_number: "78305"
  patch_label: null                      # never derived; see 要検証 above
  maintenance_track: current
  maintenance_window: "sun:06:00-sun:06:30"
  allow_version_upgrade: true
  pending_modified_values: {}
  parameter_group: my-pg                 # null on serverless
  parameters:
    - name: require_ssl
      value: "true"
      source: user
    - name: auto_analyze
      value: "true"
      source: engine-default
  wlm:
    mode: auto                           # auto | manual | null
    queue_count: 2
    concurrency_scaling: auto
    query_monitoring_rules: 3
    raw: "<verbatim wlm_json_configuration>"
  serverless:                            # null on provisioned
    base_capacity_rpu: null
    max_capacity_rpu: null
    config_parameters: null
  usage_limits: []
```

## Degradation

| Situation | Emit |
|---|---|
| `describe-cluster-parameters` denied | `parameters: {unavailable: true, reason: "..."}`, `wlm: {unavailable: true, reason: "..."}` — keep version and track |
| Serverless target | `parameter_group: null`, `wlm: {mode: null, reason: "serverless manages scaling; the provisioned WLM keys are unsupported"}` |
| `wlm_json_configuration` unparseable | `wlm: {raw: "<value>", mode: null, reason: "value present but did not parse"}` — never drop the raw value |
| `describe-usage-limits` denied | `usage_limits: {unavailable: true, reason: "..."}`, never `[]` |

An empty `usage_limits: []` from a successful call is a real zero and reportable. From a denied
call it is a fabrication.

## Edge cases

- **`engine-default` is not a value the customer chose.** Report the source alongside every value
  or the downstream review cannot tell a decision from an accident.
- **Multi-AZ port constraint.** Ports outside 5431-5455 and 8191-8215 are unavailable on Multi-AZ.
  A single-AZ cluster on another port is fine now and blocks conversion later. Report the port; the
  `networking` module owns the range check.
- **`PendingModifiedValues` non-empty** means a read of current state is already stale. Say so.
- **Serverless `maxCapacity` unset** means scaling is uncapped. Report `null`, which is the fact —
  it is a cost exposure for `redshift-cost-intelligence` to quantify, not a defect here.
- **Custom parameter group not attached.** A cluster can use `default.redshift-1.0` while a custom
  group exists unattached. Report the attached one.
- **This module needs no SQL**, so it works identically on all three tiers, including
  `sys-strict`.

## Reference links

- [Considerations for using Amazon Redshift provisioned clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/managing-cluster-considerations.html) — RA3 to RG minimum patch versions P201 and P202 by node size; DC2 migrates regardless of patch
- [Setting query queues (serverless)](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-workgroup-query-queues.html) — the ten WLM keys unsupported on serverless, unsupported `hop` and `change_query_priority` actions, provisioned-only queue priorities
- [Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html) — supported port ranges
- [Considerations when using Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-usage-considerations.html) — online patching lands within 14 days during idle periods; track behaviour
- [DescribeClusterParameters](https://docs.aws.amazon.com/redshift/latest/APIReference/API_DescribeClusterParameters.html) — the `Source` field distinguishing `user` from `engine-default`
