# Amazon Redshift Guidance

## Access path

- Prefer the **Amazon Redshift MCP server** (`awslabs.redshift-mcp-server`) for
  Redshift interactions — it runs SQL in READ ONLY mode with built-in safety
  protections, discovers provisioned clusters and serverless workgroups
  transparently, and executes through the Redshift Data API in a single call
  instead of the three-call submit/poll/fetch sequence.
- If the Redshift MCP server is unavailable, fall back to the AWS CLI. Name the
  exact command — do not hand-wave "use the AWS CLI":
  - Provisioned: `aws redshift-data execute-statement --cluster-identifier <id>
    --database <db> --sql "<sql>"`, then `aws redshift-data describe-statement
    --id <id>` to poll, then `aws redshift-data get-statement-result --id <id>`.
  - Serverless: same, with `--workgroup-name <name>` instead of
    `--cluster-identifier`.
  - Data API calls are async by default. Use long polling
    (`--wait-time-seconds`, 1-30) rather than blind sleeps, and keep a bounded
    loop for work that can exceed 30s.
- Prefer the **AWS MCP server** for non-Redshift AWS interactions — it provides
  scoped IAM access and CloudTrail-compatible audit logging. If unavailable, use
  the AWS CLI.
- Before starting a Redshift task, check whether a relevant Redshift APEX skill
  is available. Skills are installed at `~/.claude/skills/` (Claude Code) or
  `~/.kiro/skills/` (Kiro). Prefer skill guidance over general knowledge.
- For Redshift **SQL dialect** questions — syntax, DDL, `COPY`/`UNLOAD`,
  metadata discovery, PostgreSQL divergences — defer to the `redshift-guide`
  skill. APEX skills assess environments; they do not own the SQL reference.

## Establish the deployment type first

APIs, system views, and capabilities differ between provisioned and serverless.
Take it from the question when it says which one; **ask** when it does not.
`SELECT version()` does not identify it.

- **Serverless** — identified by a *workgroup* (and namespace).
- **Provisioned** — identified by a *cluster*.

| Target | System views available |
|---|---|
| Provisioned, single-AZ | `SYS_*`, all `SVV_*`, plus `STL_*`, `STV_*`, `SVL_*`, `SVCS_*` |
| Provisioned, Multi-AZ | `SYS_*` **only** — `STL_/STV_/SVL_/SVCS_/SVV_` are all **disabled** |
| Serverless | `SYS_*` and a subset of `SVV_*` only |

`SYS_*` views work everywhere and are the preferred choice. Reach for
`STL_/STV_/SVL_/SVCS_` only when you have confirmed the target is a
single-AZ provisioned cluster and the extra detail is actually needed.

## Redshift is not PostgreSQL

Redshift speaks PostgreSQL's wire protocol and shares much of its surface
syntax, but diverges in system tables, DDL, functions, types, and comparison
semantics. Assume divergence and verify rather than answering from PostgreSQL
habit. Notably: no `CREATE INDEX`, no sequences, `pg_catalog` is incomplete,
`SUBSTR()` is leader-node-only (use `SUBSTRING()` on columns), and
`UNIQUE`/`PRIMARY KEY`/`FOREIGN KEY` are informational only and not enforced.
`SHOW` commands are the primary metadata interface.

## Verification

- When uncertain about specific Redshift details (system-view column names,
  API parameters, node-type constraints, retention windows, quotas), verify
  against the AWS documentation rather than guessing. State uncertainty
  explicitly if you cannot confirm.
- Do not invent numbers. Every quantitative claim in an assessment — a cost
  figure, a percentage, a row count — must be traceable to a value you actually
  read in this session. If you cannot show the arithmetic, omit the number and
  describe the finding qualitatively.
- Do not invent documentation URLs. Use only links you have verified.

## Read-only boundary

- Never execute DDL or DML against a customer environment. This includes
  `VACUUM`, `ANALYZE`, `ALTER TABLE`, `CREATE`, `GRANT`, `DROP`, `INSERT`,
  `UPDATE`, `DELETE`, and `TRUNCATE`.
- Never execute a mutating AWS API call — no `ModifyCluster`, `ResizeCluster`,
  `RestoreFromClusterSnapshot`, `DeleteCluster`, `CreateUsageLimit`,
  `ModifyClusterParameterGroup`, or IAM writes.
- Remediation that requires a write is **surfaced as a command for the customer
  to run**, with its blast radius stated. `ALTER TABLE ... ALTER DISTKEY` and
  `VACUUM FULL` take locks on production tables; a resize causes downtime.
  Those decisions belong to the customer, out of band.
- Creating a database role, granting `SYS:MONITOR`, or attaching an IAM policy
  are persistent writes. Surface the commands; do not run them.

## Credentials

- Use the customer's existing credential chain. Always pass `--profile`
  explicitly; never export AWS environment variables that could clobber the
  user's session.
- Never create IAM users or long-lived access keys, and never propose code that
  does. Use IAM roles with short-lived credentials, IAM Identity Center, or
  Secrets Manager.
- Connect to the database as the caller's own IAM identity: pass
  `--cluster-identifier` (or `--workgroup-name`) and `--database` only, with no
  `--db-user` and no `--secret-arn`. That maps to a non-superuser database user
  (`IAMR:<role>`) holding the diagnostic role, so the database itself refuses
  writes. Never connect as the admin (master) user, through its secret or a
  superuser `DbUser`; a superuser can write, and the read-only guarantee is
  lost. See `misc/iam/README.md`. Never place database passwords in code,
  environment variables, or SQL text.
- Never output secrets, credentials, connection strings, or database passwords
  in a response or a report.

## Query safety

- End every statement with a semicolon. A missing semicolon can leave the
  statement hanging rather than erroring.
- Always add a `LIMIT` when the user has not specified one.
- Use `LIMIT 0` to discover columns — it returns headers without scanning data.
- Filter system views by a time range. Unbounded scans of query history are slow
  and can be expensive on a large workload.
- Show the full SQL to the user before executing it.
- Use at least a 120-second timeout. Data API calls are asynchronous; poll with
  `--wait-time-seconds` rather than blind sleeps, and keep the loop bounded.
- Do not retry a failed command more than once. Report the failure and what it
  implies.
- Watch for checks that return **zero rows instead of an error** when the caller
  lacks a privilege — `SVV_ALTER_TABLE_RECOMMENDATIONS` is superuser-only and
  behaves this way. Zero rows is ambiguous; report `unavailable` with the reason
  rather than "none found".

## Infrastructure

- When proposing infrastructure changes, prefer infrastructure-as-code
  (CloudFormation, CDK, Terraform) over one-off CLI commands.

## Sensitive data

- **Query text can contain customer data.** `SYS_QUERY_TEXT`, `STL_QUERY`, and
  `STL_QUERY_TEXT` carry the full text of statements, including literal values
  in `INSERT`/`UPDATE`/`DELETE`. `sys_load_error_detail` can echo fragments of
  rejected rows. Treat all of it as sensitive: do not paste raw query text into
  a report — normalize or truncate it, and never quote a literal value.
- Data API results persist for 24 hours. Treat statement IDs as sensitive.
- AWS account IDs, cluster identifiers, workgroup names, database names, schema
  names, and table names are customer-identifying. If a report will be shared
  outside the account, mask or omit them.
- Never include real account IDs, cluster names, or customer data in skill
  files, examples, or eval fixtures. Use placeholders.

## Reporting

- Assessment output is a **draft for human review**, never a finished
  deliverable. Say so in the report.
- Report only what you observed. A check that failed or returned no data is
  `UNKNOWN`, not a pass and not a fail.
- Follow AWS Well-Architected Framework principles when making
  recommendations.
- Avoid non-ASCII characters (including em dashes) in AWS resource names and
  identifiers you propose. Use hyphens.
