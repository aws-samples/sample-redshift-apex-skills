# Redshift APEX Skills

**English** | [日本語](README.ja.md)

**Agent skills that give an AI agent the checklist and judgment criteria a senior SA uses when assessing Amazon Redshift.**

Ask "can we move this cluster to RA3?", "why is this slow?", or "where can we cut cost?" and get back a **scored report with its evidence attached**. The skills are designed not to write to the environment; the guarantee depends on how you set up access (see below).

> **Scope and status.** This is sample code for non-production use. The skills are
> read-only by design: they call describe/get/list APIs and run `SELECT` against system views.
> That read-only behaviour is **guaranteed only when** the assessing identity uses the IAM
> policy in [`misc/iam/README.md`](misc/iam/README.md) and connects as the non-superuser
> diagnostic database role in
> [`diagnostic-role.md`](skills/redshift-recon/references/diagnostic-role.md), with the write
> privileges Redshift gives `PUBLIC` by default revoked as that file's section 4a describes.
> With broader credentials, such as a database superuser or the admin user's secret, nothing
> stops a write.
> Setting up and verifying those permissions, and deciding which environments to assess, is
> your responsibility.
>
> Their output is advisory, not authoritative. **No skill has been scored**: every eval
> baseline ships `status: NOT_MEASURED`. Validate findings, figures, and any remediation
> command against your own standards before acting on them. Work with your security and
> legal teams to meet your organizational security, regulatory, and compliance
> requirements.

---

## The problem this solves

Assessing a Redshift environment tends to depend on who is doing it.

| A situation you have probably seen | What is actually going wrong |
|---|---|
| "We had it reviewed, but different people flag different things" | The checklist lives in someone's head and is not standardised |
| "We know it is slow but cannot pin down why" | You cannot trace it without knowing which system views isolate what |
| "I asked if we could move to RA3 and got 'probably fine'" | Migration prerequisites — patch version, storage ceilings, feature gaps — were not enumerated |
| "We were told to cut cost but do not know where to start" | Nothing is denominated in dollars, so nothing can be prioritised |
| "I cannot tell where the numbers in this report came from" | The arithmetic was not preserved |

Redshift is unusually hard to assess for one specific reason: **the deployment shape changes which system views exist.** Provisioned single-AZ, provisioned Multi-AZ, and Serverless expose different view families. Query the wrong one and it fails; skip the check and conclude "no error, so no problem" and you reach a wrong answer confidently.

These skills make that judgment explicit.

## Who uses it, and how

Two usage patterns:

**1. The customer runs it themselves** — install with the bundled installer (`node misc/installer/bin/cli.mjs kiro`), run a read-only assessment under their own AWS profile, and get the report locally.

**2. The customer runs it while an SA or TAM advises over screen share** — the customer runs the skills on their own machine, with their own credentials and their own agent, and the SA or TAM only advises. The SA or TAM does not connect: they never connect to the customer's environment from their own machine, credentials or agent. The customer runs it. When access is set up as described above (the IAM policy, the non-superuser diagnostic role, and the revoke of `PUBLIC`'s write privileges), the checks only read, so the customer and the SA or TAM can watch the evidence accumulate live. Whether to run it against a production cluster is the customer's decision.

## What you can do with it

There are eight skills. **Ask in plain language and the request is routed based on its content.**

> Routing accuracy has not been measured yet. `triggering.json` and `evals.json` exist for all 8 skills, but every baseline reads `status: NOT_MEASURED` — the TPR×TNR measurement and published scorecard are not done, because no scored eval harness is wired. Correct automatic routing cannot be guaranteed at this point — if the wrong skill fires, name it directly, for example `/apex:redshift-recon`.

| Ask this | Skill that fires | What comes back |
|---|---|---|
| "What is running on this cluster? I just inherited it" | `redshift-recon` | **Facts** on configuration, table design, workload, integrations. No verdict |
| "Query 4471829 suddenly takes 6 minutes" | `redshift-query-tuning` | Time breakdown (planning / compile / queue / execution), the bottleneck, remediation |
| "Run an operational review on our production cluster" | `redshift-operation-review` | 10 areas rated GREEN/AMBER/RED, prioritized fixes |
| "Where are we wasting money on Redshift?" | `redshift-cost-intelligence` | 6-dimension cost assessment, findings **with dollar figures and arithmetic**, 0-100 score |
| "Can we move this DC2 cluster to RA3?" | `redshift-migration-check` | Readiness 0-100, **capped at 59 if a blocker exists**, migration plan |
| "We have a PCI-DSS audit and need to harden this" | `redshift-security` | 7-layer posture assessment, 30/60/90 hardening roadmap |
| "How should I pick a distribution key for a new warehouse?" | `redshift-best-practices` | Decision rules and tradeoffs. **No live environment needed** |
| "Draw our warehouse architecture" / "write an ADR for choosing serverless" | `redshift-design` | An architecture document, Mermaid diagram, or ADR — **a document you keep and edit**, not a verdict |

**`redshift-design` is the odd one out and that is deliberate.** Every other skill returns an assessment; this one returns an artifact. The discriminator is whether the output is a document the customer keeps or a judgment about their environment. "Is this good?" is never this skill.

### Why this is worth using

**1. Every number carries its arithmetic**

"About 30% cheaper" is never produced. This is:

```
2 x ra3.4xlarge at $3.26/node/hour (us-east-1 on-demand, Pricing API, read 2026-08-19)
  = 2 x $3.26 x 730 = $4,759/month
Reserved 1-year no-upfront at $2.09/node/hour
  = 2 x $2.09 x 730 = $3,051/month
Delta $1,708/month (1-year commitment, non-refundable)
```

A figure that cannot be derived is **omitted, marked UNKNOWN, and paired with what would settle it.**

**2. "Could not check" and "no problem" stay separate**

A check blocked by permissions or a missing view becomes `UNKNOWN` — **never GREEN** — and is excluded from the denominator. That structurally prevents the most dangerous error: reading "no error" as "passed".

**3. It does not break anything**

The skills do not execute write operations. The database also refuses one, but only when access is set up as documented: the IAM policy, the non-superuser diagnostic role, and the revoke of the write privileges every user inherits from `PUBLIC` ([`diagnostic-role.md`](skills/redshift-recon/references/diagnostic-role.md) section 4a). Setting that up is the customer's responsibility, and the write probe in section 5d is the check. When `VACUUM FULL` or `ALTER DISTKEY` is the fix, you get the command and its blast radius (takes a table lock, causes downtime). The decision stays with you.

**4. The score is auditable**

Score is `100 - total deductions`, with the per-finding breakdown printed as a Master Finding List. You can re-derive why it said 72.

---

## Setup

About 15 minutes.

### Step 1: Check prerequisites

| Needed | Verify with |
|---|---|
| AWS CLI v2 | `aws --version` |
| Credentials for the target account (SSO or AssumeRole) | `aws sts get-caller-identity --profile <p>` |
| A compatible harness | Claude Code, Kiro CLI, or Amazon Q Developer CLI |
| Node 18+ (to run the installer) | `node --version` |
| Python 3.10+ (for the MCP server, optional) | `python3 --version` |

On Windows, `node` and `aws` are often on `PATH` in WSL but not in PowerShell. Run the installer
from the shell where `node --version` actually answers.

**No long-lived access keys.** The skills use your existing credential chain.

### Step 2: Grant IAM permissions

Only **read-only** permissions are required. Attach this to the role you assess with, after replacing the placeholders (`111122223333`, `us-east-1`, `CLUSTER_ID`, `DATABASE`, `WORKGROUP_ID`) with your target. [`misc/iam/README.md`](misc/iam/README.md) renders the policy and creates the role.

<details>
<summary><b>Read-only IAM policy (click to expand)</b></summary>

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "RedshiftProvisionedRead",
      "Effect": "Allow",
      "Action": [
        "redshift:DescribeClusters",
        "redshift:DescribeClusterParameters",
        "redshift:DescribeClusterParameterGroups",
        "redshift:DescribeClusterSnapshots",
        "redshift:DescribeClusterSubnetGroups",
        "redshift:DescribeClusterVersions",
        "redshift:DescribeLoggingStatus",
        "redshift:DescribeNodeConfigurationOptions",
        "redshift:DescribeOrderableClusterOptions",
        "redshift:DescribeReservedNodes",
        "redshift:DescribeReservedNodeOfferings",
        "redshift:DescribeUsageLimits",
        "redshift:DescribeScheduledActions",
        "redshift:DescribeSnapshotSchedules",
        "redshift:DescribeSnapshotCopyGrants",
        "redshift:DescribeEventSubscriptions",
        "redshift:DescribeInboundIntegrations",
        "redshift:DescribeEndpointAccess",
        "redshift:DescribeAccountAttributes",
        "redshift:DescribeTags"
      ],
      "Resource": "*"
    },
    {
      "Sid": "RedshiftServerlessRead",
      "Effect": "Allow",
      "Action": [
        "redshift-serverless:GetWorkgroup",
        "redshift-serverless:GetNamespace",
        "redshift-serverless:ListWorkgroups",
        "redshift-serverless:ListNamespaces",
        "redshift-serverless:ListSnapshots",
        "redshift-serverless:ListRecoveryPoints",
        "redshift-serverless:ListUsageLimits",
        "redshift-serverless:ListScheduledActions",
        "redshift-serverless:ListSnapshotCopyConfigurations",
        "redshift-serverless:ListTagsForResource"
      ],
      "Resource": "*"
    },
    {
      "Sid": "DataApiOnTargetOnly",
      "Effect": "Allow",
      "Action": [
        "redshift-data:ExecuteStatement",
        "redshift-data:ListDatabases",
        "redshift-data:ListSchemas",
        "redshift-data:ListTables",
        "redshift-data:DescribeTable"
      ],
      "Resource": [
        "arn:aws:redshift:us-east-1:111122223333:cluster:CLUSTER_ID",
        "arn:aws:redshift-serverless:us-east-1:111122223333:workgroup/WORKGROUP_ID"
      ]
    },
    {
      "Sid": "DataApiOwnStatementsOnly",
      "Effect": "Allow",
      "Action": [
        "redshift-data:DescribeStatement",
        "redshift-data:GetStatementResult",
        "redshift-data:ListStatements"
      ],
      "Resource": "*",
      "Condition": {
        "StringEquals": {
          "redshift-data:statement-owner-iam-userid": "${aws:userid}"
        }
      }
    },
    {
      "Sid": "ProvisionedDbAuthAsOwnIamIdentity",
      "Effect": "Allow",
      "Action": "redshift:GetClusterCredentialsWithIAM",
      "Resource": "arn:aws:redshift:us-east-1:111122223333:dbname:CLUSTER_ID/DATABASE"
    },
    {
      "Sid": "ServerlessDbAuthAsOwnIamIdentity",
      "Effect": "Allow",
      "Action": "redshift-serverless:GetCredentials",
      "Resource": "arn:aws:redshift-serverless:us-east-1:111122223333:workgroup/WORKGROUP_ID"
    },
    {
      "Sid": "SupportingReadOnly",
      "Effect": "Allow",
      "Action": [
        "cloudwatch:GetMetricStatistics",
        "cloudwatch:ListMetrics",
        "cloudwatch:DescribeAlarms",
        "cloudwatch:DescribeAlarmsForMetric",
        "logs:DescribeLogGroups",
        "ce:GetCostAndUsage",
        "cloudformation:DescribeStackResources",
        "cloudformation:DescribeStackResourceDrifts",
        "cloudtrail:DescribeTrails",
        "ec2:DescribeVpcs",
        "ec2:DescribeSubnets",
        "ec2:DescribeSecurityGroups",
        "ec2:DescribeVpcEndpoints",
        "kms:DescribeKey",
        "kms:GetKeyRotationStatus",
        "iam:GetRole",
        "iam:GetRolePolicy",
        "iam:ListAttachedRolePolicies",
        "iam:ListAccessKeys",
        "s3:GetBucketVersioning",
        "s3:GetBucketPolicy",
        "s3:GetEncryptionConfiguration",
        "s3:GetLifecycleConfiguration",
        "s3:GetBucketObjectLockConfiguration",
        "servicequotas:ListServiceQuotas",
        "sts:GetCallerIdentity"
      ],
      "Resource": "*"
    }
  ]
}
```

</details>

**Notes:**

- `redshift-data:ExecuteStatement` carries any SQL, including writes, and IAM cannot restrict SQL. **Database writes are blocked only when the role connects as its own non-superuser database identity** (`IAMR:<role-name>`) holding only the diagnostic role in [`diagnostic-role.md`](skills/redshift-recon/references/diagnostic-role.md), **and** `PUBLIC`'s default `CREATE` on schema `public` has been revoked (section 4a there). Redshift grants that default to every user, so without the revoke the assessor can still create tables. The section 5d write probe confirms the result. The skills' own rules ([`rules/AGENTS.md`](rules/AGENTS.md)) and the Redshift MCP server's READ ONLY mode are additional layers on top of that, not a replacement for it.
- The policy grants no `secretsmanager:GetSecretValue` and no `redshift:GetClusterCredentials`. Database authentication is `GetClusterCredentialsWithIAM` (provisioned) or `redshift-serverless:GetCredentials`, both mapping to the role's own identity. **Connecting as the admin (master) user is unsupported**: a superuser can write.
- Data API statement status and results are readable only by the role that submitted them (`redshift-data:statement-owner-iam-userid`).
- `ce:GetCostAndUsage` is only needed for cost assessment. Drop it otherwise.
- When a permission is missing, the skill marks that area `UNKNOWN` and **stops or degrades**. It never quietly emits a partial result.

### Step 3: Grant `SYS:MONITOR` (important)

**Skip this and your results will be wrong.**

By default a database identity **sees only its own queries** in the `SYS_*` monitoring views. Analysing a workload in that state measures one connecting user rather than the warehouse — and the output looks complete, so the mistake is invisible.

```sql
-- Grant to the non-superuser identity the assessment connects as
GRANT ROLE sys:monitor TO "IAMR:<role-name>";

-- Confirm it took
SELECT user_name, role_name
FROM svv_user_grants
WHERE role_name = 'sys:monitor';
```

Skills detect the missing role and **stop**. The grant is a persistent privilege change, so they never run it themselves.

For the database to refuse writes, the administrator also revokes the `CREATE` on schema `public` that every user inherits from `PUBLIC`. That change affects every non-superuser in the database, so read the warning in [`diagnostic-role.md`](skills/redshift-recon/references/diagnostic-role.md) section 4a before running it, then confirm with the section 5d write probe.

> On a Multi-AZ cluster `svv_user_grants` is also unavailable (see below). The skills then treat the check as unverifiable.

### Step 4: Set up an access path

**Recommended: the Amazon Redshift MCP server**

It runs SQL in **READ ONLY mode**, discovers both provisioned clusters and serverless workgroups, and collapses the Data API submit → poll → fetch sequence into one call.

```bash
# Install uv (once)
curl -LsSf https://astral.sh/uv/install.sh | sh          # macOS/Linux
# powershell -c "irm https://astral.sh/uv/install.ps1 | iex"   # Windows

uv python install 3.10
```

Add it to your MCP config:

- Kiro: `~/.kiro/settings/mcp.json`
- Amazon Q Developer CLI: `~/.aws/amazonq/mcp.json`
- Claude Code: the equivalent config file

```json
{
  "mcpServers": {
    "awslabs.redshift-mcp-server": {
      "command": "uvx",
      "args": ["awslabs.redshift-mcp-server@latest"],
      "env": {
        "AWS_PROFILE": "your-profile",
        "AWS_REGION": "us-east-1",
        "FASTMCP_LOG_LEVEL": "ERROR"
      },
      "disabled": false,
      "autoApprove": []
    }
  }
}
```

**It works without the MCP server too**, falling back to the AWS CLI and Redshift Data API directly. All that needs configuring is a profile and a region.

### Step 5: Install the skills

The installer needs Node 18+ and has no dependencies.

Run the bundled installer from a checkout:

```bash
git clone <this-repo> && cd redshift-apex-skills

node misc/installer/bin/cli.mjs kiro --dry-run   # print the plan, write nothing
node misc/installer/bin/cli.mjs kiro             # ~/.kiro/skills + ~/.kiro/steering
node misc/installer/bin/cli.mjs claude-code      # ~/.claude/skills + ~/.claude/commands/apex
node misc/installer/bin/cli.mjs q                # ~/.aws/amazonq/skills

node misc/installer/bin/cli.mjs kiro --skills redshift-recon,redshift-migration-check
```

Existing files are renamed to `<name>.bak-<timestamp>` rather than overwritten (`--force` disables this).

By hand:

```bash
git clone <this-repo> && cd redshift-apex-skills

# Kiro CLI
mkdir -p ~/.kiro/skills ~/.kiro/steering/workflows
cp -r skills/* ~/.kiro/skills/
cp steering/redshift.md steering/apex.md ~/.kiro/steering/
cp steering/workflows/assessment.md ~/.kiro/steering/workflows/

# Claude Code
mkdir -p ~/.claude/skills ~/.claude/commands
cp -r skills/* ~/.claude/skills/
ln -sfn "$(pwd)/steering/commands/apex" ~/.claude/commands/apex
```

**Copy the named steering files, not the whole `steering/` tree.** `steering/workflows/new-skill.md`
is repo maintenance and does not belong in a user's harness, and `steering/commands/` is the Claude
Code slash command — landing it in `.kiro/steering/` would inject the routing table a second time
alongside `redshift.md`.

### Windows and WSL: check where the files actually went

Node running under WSL reports the **Linux** home, so `node misc/installer/bin/cli.mjs kiro` from a
WSL shell writes to `/home/<you>/.kiro/`. The **Windows Kiro IDE reads `C:\Users\<you>\.kiro\`** and
sees none of it. Nothing errors — the install reports success and no skill ever fires.

The installer detects WSL and warns, then prints its destination paths. Read them.

```bash
# Windows Kiro IDE, or Claude Code desktop, driven from a WSL shell:
node misc/installer/bin/cli.mjs kiro --home /mnt/c/Users/<you>

# Kiro CLI running inside WSL: the default Linux home is correct.
node misc/installer/bin/cli.mjs kiro
```

Confirm afterwards against the path the harness actually reads:

```bash
ls ~/.kiro/skills                        # WSL harness
ls /mnt/c/Users/<you>/.kiro/skills       # Windows harness, from WSL
```

### Placement scope, for Kiro specifically

Kiro reads skills and steering from both a global and a workspace location, and merges them. A
same-named skill in the workspace wins over the global one.

| Location | Applies to | Use for |
|---|---|---|
| `~/.kiro/skills`, `~/.kiro/steering` | every workspace | normal use; this is what the installer writes |
| `<workspace>/.kiro/skills`, `<workspace>/.kiro/steering` | that project only | pinning a version, or isolating a trial |

A workspace copy is inert until that folder is opened as the workspace. To test one in isolation
from an existing global install, move the global tree aside rather than deleting it:

```bash
mv ~/.kiro/skills ~/.kiro/skills.bak
```

**The installer never places `rules/AGENTS.md`.** Project-level guardrails belong to your own workflow, so injecting them silently is not its call. See Step 7.

> Portability note: skills carry an `allowed-tools` frontmatter key. Claude Code honors it; Kiro reports it as unsupported. **It is a warning only — the skill still loads.**
>
> In Claude Code, `allowed-tools` lists the tools that run without a permission prompt while the skill is active. Every skill lists only `Read`, `Grep` and `Glob`. Every `aws` call (describe/get/list included), the `redshift-data` SQL fallback, writing a report, and running the HTML converter all ask you first.
>
> `aws` commands are deliberately not pre-approved. A rule such as `Bash(aws redshift describe-clusters *)` matches any arguments after the prefix, including the AWS CLI's `--endpoint-url`, `--no-sign-request` and `file://` parameter loading. Together those can send the contents of a local file, such as `~/.aws/credentials`, to any host with no prompt. Claude Code's documentation warns that Bash patterns that try to constrain arguments are fragile, and `SKILL.md` frontmatter cannot carry deny rules. Approve each `aws` call when it is asked for, and check its arguments before you do.

### Step 6: Verify the install

Check placement first, without touching any environment.

```
Ask something answerable with no live cluster:
  "How should I choose a distribution key for a fact table joining three dimensions?"
```

If `redshift-best-practices` fires and returns decision rules with tradeoffs, placement is correct.

Then check environment access.

```
  "List our Redshift clusters"
```

If clusters are enumerated, IAM is working too. If it errors, the message names the missing permission.

---

## Your first run: an operational review

```
"Run an operational review on our production Redshift cluster dwh-prod"
```

**What the agent does first (pre-flight)**

It does not start checking. It confirms four things and stops if any is missing.

1. Deployment shape (Serverless / Provisioned Multi-AZ / Provisioned single-AZ) and which system views that allows
2. The target cluster, identified by listing — if several exist and none was named, **it asks**. It does not guess
3. Cluster status is `available` — mid-resize or mid-restore returns unstable facts
4. `SYS:MONITOR` is held

**What the report looks like (excerpt)**

```markdown
# Redshift Operational Review — dwh-prod

DRAFT — for review. Validate every finding against your environment before acting.

| | |
|---|---|
| Deployment shape | Provisioned, single-AZ |
| System view tier | full |
| Observation window | 2026-07-20 to 2026-08-19 (30 days) |

## Blockers
None identified.

## Critical Actions

| # | Area | Finding | Rating | Recommendation |
|---|---|---|---|---|
| 1 | Availability | Single-AZ with relocation disabled; newest manual snapshot 9 days old against 1-day automated retention | RED | Take a manual snapshot now, then raise automated retention to 7 days |
| 2 | Table design | `stats_off` above 10% on 12 tables holding 31% of blocks by size | RED | `ANALYZE` the 12 named tables (see Evidence) |
| 3 | Monitoring | Audit logging enabled, but `enable_user_activity_logging` is off | AMBER | Enable the parameter; a reboot may be required |

## Gaps
- Query performance: UNKNOWN because `SYS:MONITOR` is not held. Grant it and re-run to settle.
```

**What to notice:**

- Finding 2 is weighted by **share of blocks**, not "12 of 240 tables". Breadth is measured by size
- Finding 3 does not stop at "audit logging is on" — it flags that **the query record is not actually being captured**. That is the most common false sense of coverage, because the console shows logging as enabled
- Query performance is **UNKNOWN**, not GREEN. What could not be measured is not passed

---

## Deployment shape changes what you can read

This is why every skill establishes the shape first.

| Shape | System views available | Credentials API |
|---|---|---|
| Provisioned, single-AZ | `SYS_*`, all `SVV_*`, plus `STL_*` `STV_*` `SVL_*` `SVCS_*` | `redshift:GetClusterCredentialsWithIAM` |
| Provisioned, **Multi-AZ** | **`SYS_*` only** — `STL_/STV_/SVL_/SVCS_/SVV_` are all disabled | `redshift:GetClusterCredentialsWithIAM` |
| Serverless | `SYS_*` plus a **subset** of `SVV_*` | `redshift-serverless:GetCredentials` |

**Multi-AZ is stricter than serverless**, which is counter-intuitive. `SVV_` is gone as well.
([Multi-AZ limitations](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html))

**"A subset" on the serverless row is not a hedge we are comfortable with.** AWS does not enumerate which `SVV_` views survive there, and no list is published here in its place — the gap is a documented limit of the service, not something settled. What the skills do about it: a view that is not there is reported `UNKNOWN` with the reason, never silently swapped for a different view.

What that means in practice:

- **Table design cannot be assessed on Multi-AZ.** `SVV_TABLE_INFO` does not exist there and no `SYS_*` view carries diststyle, sortkey, skew, unsorted, and stats staleness together. The skills return `UNKNOWN` rather than substituting a view and reporting partial fields
- **Customer tooling that queries `STL_`/`SVL_`/`SVV_` breaks on a move to Serverless or Multi-AZ**, and the error appears *after* the migration. `redshift-migration-check` detects this from query history and treats it as a feature-compatibility finding

---

## The skills

| Skill | Role | When to use it |
|-------|------|---------------|
| [`redshift-recon`](skills/redshift-recon/) | discovery | Right after inheriting an environment, or before a migration or review. Reports **facts** on configuration, table design, workload, integrations. **Never scores or recommends** |
| [`redshift-query-tuning`](skills/redshift-query-tuning/) | diagnosis | One query is slow. Maps the time breakdown and plan to named bottleneck patterns |
| [`redshift-operation-review`](skills/redshift-operation-review/) | judgment | Periodic review, or before going to production. 10 areas rated GREEN/AMBER/RED. **Owns the canonical reporting conventions** |
| [`redshift-cost-intelligence`](skills/redshift-cost-intelligence/) | judgment | FinOps review, or the starting point for cost reduction. 6 dimensions, dollar-quantified, 0-100 |
| [`redshift-migration-check`](skills/redshift-migration-check/) | judgment | Go/no-go on DC2/DS2 → RA3/RG or Provisioned → Serverless. 0-100 with a hard-blocker override |
| [`redshift-security`](skills/redshift-security/) | advisory | Audit prep, hardening. 7-layer assessment and a 30/60/90 roadmap |
| [`redshift-best-practices`](skills/redshift-best-practices/) | advisory | Design phase. Answers **without a live environment** |
| [`redshift-design`](skills/redshift-design/) | artifact | You need a deliverable. Architecture documents, Mermaid diagrams, ADRs. **Produces documents; never rates or scores** |

### Why the role split is load-bearing

`redshift-recon` reports facts and never renders a verdict. The judgment skills never re-implement discovery.

The moment recon also answers "is that good", every other skill has to either duplicate its judgment or contradict it. **Facts are cheap to share between skills; verdicts are not.** One finding gets one verdict, from the skill that owns it. The others cite it.

### When a request spans two skills

"Migrate to save money" has a defined order.

| Request spans | Sequence |
|---|---|
| Discovery + judgment | Run `recon` first, hand its YAML to `operation-review`. **Do not let recon score** |
| Migration + cost | Primary `migration-check` (*can* we?), secondary `cost-intelligence` (*should* we?). **A blocked migration is not cheaper** |
| Posture + one query | Primary `operation-review`, then `query-tuning`. **Do not characterise a cluster from one query** |
| Cost + performance | These trade off. Name the tradeoff rather than silently optimising one |
| Migration + a design document | Primary `migration-check` (is the move reachable?), then `redshift-design` for the target-state document. **Do not produce a design for a move that is blocked** |
| Design rules + a deliverable | `redshift-best-practices` supplies the rules, `redshift-design` writes the document. Rules without a document to produce is best-practices alone |

Full detail in [`steering/workflows/assessment.md`](steering/workflows/assessment.md) — 5 phases, 4 STOP gates.

---

## Relationship to other Redshift skills

Redshift APEX composes with the AWS-official Redshift skills rather than replacing them.

| Skill | Owns | APEX defers to it for |
|---|---|---|
| `redshift-guide` (AWS official) | SQL dialect, DDL, `COPY`/`UNLOAD`, metadata discovery, Data API mechanics | "How do I write this query", "why does `SUBSTR` fail", "COPY error", PostgreSQL-vs-Redshift divergences |
| `querying-aws-redshift` (AWS official) | Publishing `SYS_*` logs to S3 Tables / Iceberg and querying them off-cluster | Historical system-table analysis beyond the retention window |
| `migrating-to-amazon-redshift` (AWS official) | Migrations *into* Redshift from another platform (Teradata and similar) | Source-platform schema and SQL conversion |
| **Redshift APEX** (this repo) | Environment assessment, scoring, readiness for moves **between Redshift shapes**, cost efficiency, reports | — |

APEX assesses an environment; `redshift-guide` writes correct Redshift SQL.

---

## Access model (safety)

Every skill is **designed to be read-only against the customer environment**. The right-hand column lists what the skills do not do. AWS and the database refuse those actions only when access is set up as the scope note at the top describes: the IAM policy, the non-superuser diagnostic role, and the `PUBLIC` revoke in section 4a of [`diagnostic-role.md`](skills/redshift-recon/references/diagnostic-role.md). With broader credentials, nothing stops a write.

| The skills do | The skills do not |
|---|---|
| Read-only AWS API calls (`Describe*`, `List*`, `Get*`) | Modify clusters, workgroups, parameter groups, or snapshots |
| `SELECT` against system views and catalog | Any DDL or DML — including `VACUUM`, `ANALYZE`, `ALTER TABLE` |
| CloudWatch metric and alarm reads | Create or modify IAM roles, DB users, or DB roles |
| Generate reports in the workspace | Write outside the workspace |

Remediation requiring a write — `ALTER TABLE ... ALTER DISTKEY`, `VACUUM FULL`, `GRANT`, a resize — is **surfaced as a command for you to run, with its blast radius stated**. `ALTER DISTKEY` and `VACUUM FULL` take locks on production tables and a resize causes downtime. That decision is yours.

**No IAM users or long-lived access keys are ever proposed.** IAM roles with short-lived credentials, IAM Identity Center, or Secrets Manager.

**Query text is never printed.** `SYS_QUERY_TEXT` and `STL_QUERY` carry literal values from `INSERT`/`UPDATE`/`DELETE`. Reports identify queries by `query_id` and normalize the shape when it matters.

---

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| The skill does not fire | Confirm `SKILL.md` is under `~/.kiro/skills/` or `~/.claude/skills/`. Some harnesses need a restart |
| Kiro warns about `allowed-tools` | Expected. Warning only; the skill loads |
| It asks "which cluster?" | By design. It does not guess. Name the cluster identifier |
| Most areas come back UNKNOWN | Missing IAM permissions, or `SYS:MONITOR` not granted. The report's Gaps section names what is missing |
| Table design stays UNKNOWN | `SVV_TABLE_INFO` does not exist on Multi-AZ. Expected. Assess a single-AZ restore, or have a superuser supply the view output |
| All cost figures are UNKNOWN | Cost Explorer / CUR is unreachable. Check `ce:GetCostAndUsage`, and note that Cost Explorer is a **global endpoint — use `us-east-1`** |
| Workload numbers look wrong | Likely one user's queries only, from a missing `SYS:MONITOR`. If the output says `scope: caller_only`, that is it |

---

## For contributors

### Structural gates

Run on every PR via [`.github/workflows/hygiene.yml`](.github/workflows/hygiene.yml), and locally:

```bash
bash misc/run-all-gates.sh      # every CI gate, locally
```

Or individually:

```bash
bash misc/check-references.sh   # every referenced file exists; no broken relative links
bash misc/check-hygiene.sh      # frontmatter, description limits, evals coverage
bash misc/verify-vendor.sh      # vendored trees match .vendor-sha and are attributed
```

`check-references.sh` exists because of a real failure: a `SKILL.md` that tells the agent to read `references/<x>.md` does **not** fail loudly when the file is absent — the agent proceeds and fills the gap with invention. 48 references were missing at one point without anything surfacing it.

`check-hygiene.sh` enforces the permitted frontmatter keys, the 1024-character `description` limit, and the 8-positive / 8-negative minimum per skill.

`verify-vendor.sh` guards third-party content. There is none here — [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) records that nothing is vendored, so the gate reports zero skills to check. It stays wired so that the day a vendored tree arrives, a local edit to it cannot pass unnoticed.

`run-all-gates.sh` mirrors the CI jobs so the claim "the gates pass" is checkable before pushing — CI itself only runs on push or pull request. **A SKIP is reported distinctly from a PASS.** Several gates do not run locally by default: shellcheck may not be installed, the AWS CLI subcommand check needs `aws` on `PATH`, the real-install gate writes to `$HOME/.kiro` (`--include-install`), and the scored eval run has no harness to call. Each prints SKIP with its reason rather than a pass. Use `--strict` in a pre-push hook to make skips non-zero.

**Gating evals in CI is a deliberate divergence from upstream APEX**, which ships its hygiene checker designed for a per-PR gate but leaves it unwired. See [ADR 0005](docs/adr/0005-ci-gates-and-unmeasured-baselines.md) for why the structural gates run automatically while the eval baselines ship `NOT_MEASURED`.

### Repo layout

| Directory | Purpose | Status |
|-----------|---------|--------|
| `skills/` | **What** the agent knows | 8 first-party skills, 61 reference files |
| `steering/` | **How** the agent runs an engagement | done |
| `rules/` | **How** the agent behaves | done |
| `docs/adr/` | Decisions, with the rejected alternative recorded | 7 ADRs |
| `misc/evals/` | 5-layer evaluation framework | `triggering.json` and `evals.json` for all 8 first-party skills; every baseline `status: NOT_MEASURED` |
| `misc/tools/` | Report conversion (`report_to_html.py`) | done |
| `misc/check-*.sh`, `misc/run-all-gates.sh` | Structural gates | done |

The table states what actually exists, so remaining gaps are visible rather than implied. **No skill has been scored** — there is no eval harness wired, which is why every baseline reads `NOT_MEASURED` rather than carrying a number nobody measured.

### Decisions

[`docs/adr/`](docs/adr/) records the judgments that would otherwise have to be reverse-engineered from the repo's shape — why query tuning is its own skill scoped to one query, why there are three system-view tiers rather than two, why the read-only guarantee sits in the database role. Each ADR names the rejected alternative.

### Steering

| File | Purpose |
|------|---------|
| [`steering/redshift.md`](steering/redshift.md) | Service hub — shape detection, pre-flight gates, routing, overlap sequencing |
| [`steering/apex.md`](steering/apex.md) | Meta hub — contributor actions |
| [`steering/workflows/assessment.md`](steering/workflows/assessment.md) | Engagement playbook — 5 phases, 4 STOP gates |
| [`steering/workflows/new-skill.md`](steering/workflows/new-skill.md) | Adding a skill, retrofitting evals |
| [`steering/commands/apex/`](steering/commands/apex/) | Slash-command entry points |

**The key test:** remove all steering and the agent still knows the right answers — skills carry the knowledge. But it would not know how to run the engagement.

**Workflow vs skill:** if you would tell a colleague *"read this when it's relevant"*, it is skill knowledge. If you would tell them *"when I say go, follow these steps"*, it is a workflow.

### Adding a skill

[`steering/workflows/new-skill.md`](steering/workflows/new-skill.md) has the 6-phase process. The invariants:

- **Role separation holds** — discovery never scores; judgment never re-implements discovery
- **Read-only holds** — writes are surfaced as customer-run commands
- **Every referenced file exists** — add the reference in the same change as the check that needs it
- **Every factual claim is verified against AWS documentation** — anything unconfirmed is marked `要検証` / UNVERIFIED

---

## Disclaimer

Sample code for educational and demonstration purposes. Not intended for direct production use without review, testing, and validation. Assessment output is a **draft for human review** — validate every recommendation against your own environment before acting on it.

## Security

See [CONTRIBUTING](CONTRIBUTING.md#security-issue-notifications) for more information.

## License

MIT-0.
