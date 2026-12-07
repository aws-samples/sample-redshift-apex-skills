# ADR 0004 — A diagnostic database role is the read-only guarantee

**Status:** Accepted (amended 2026-09-11 — the wrapper layer was retired; the role and IAM policy remain)
**Resolves:** 構想 ch.11, 設計判断 — "顧客の DB ユーザーに何を要求するか（診断専用ロールの推奨 DDL の内容）"

## Context

These skills may be pointed at a live customer warehouse. "Read-only" has to be enforced somewhere,
and there are two layers where it can hold:

1. **The prompt** — the skill says not to write.
2. **The database role and IAM policy** — the connecting identity cannot write.

## Decision

**Both, with the database role and IAM policy as the layer that actually holds:**

- [`skills/redshift-recon/references/diagnostic-role.md`](../../skills/redshift-recon/references/diagnostic-role.md)
  — the recommended DDL for a read-only diagnostic role, ready to copy and run.
- A read-only IAM policy, published in full in the repo README.

**The guarantee is conditional.** It holds only when the customer has created that role, the
assessing identity connects as it (a non-superuser), the default write privileges of `PUBLIC` have
been revoked, and the IAM policy is the documented one. The
skills cannot create or verify that setup on their own; the customer is responsible for it. An
identity with broader rights, such as a database superuser or the admin user's secret, can write
regardless of what the skills intend. The write probe below exists to detect that case.

## Why the prompt is not enough

A prompt is a request. It holds until the model is confused, the ticket text contains something that
reads like an instruction, or a reference file drifts. None of those are exotic. Load-bearing safety
should not sit in the most persuadable layer.

## Why a wrapper script does not fit

An earlier revision of this ADR included a SELECT-only bash wrapper (`run_query.sh`) as a middle
layer. It was retired. Two reasons:

- **AWS DevOps Agent rejects `scripts/` at upload.** The wrapper layer was already absent in the
  DevOps Agent ports by platform constraint.
- **The Redshift MCP server provides the same check at the submission boundary, when it is
  configured read-only.** The `awslabs.redshift-mcp-server` is read-only by default: it runs
  `execute_query` SQL inside a read-only transaction, so DDL or DML sent through it fails. That
  holds only for SQL that goes through that server, and only while it runs in its default
  read-only access mode. Its `ACCESS_MODE=read-write` setting lets the model modify data, as the
  [awslabs documentation](https://awslabs.github.io/mcp/servers/redshift-mcp-server) warns.
  The CLI fallback (`aws redshift-data execute-statement`) does not go through MCP, so nothing on
  that path rejects a write except the database role and the IAM policy.

The wrapper was maintaining a check that the MCP server's read-only mode now provides. Keeping it
would have added drift and one more thing to secure; retiring it centralises that burden on awslabs.
Neither the wrapper nor MCP was ever the guarantee: the database-side role is, because it holds
whatever path the caller took, the CLI fallback included.

## What the role has to satisfy

- `SELECT` on the system views the modules read, and `SYS:MONITOR` so workload figures are
  warehouse-scoped rather than caller-scoped.
- **No** `INSERT`, `UPDATE`, `DELETE`, `CREATE`, `ALTER`, `DROP`, `GRANT`.
- **No** write privilege inherited through `PUBLIC`. Redshift gives `PUBLIC` `CREATE` on schema
  `public` and `TEMP` on the database by default, so the role alone is not enough; the
  administrator revokes the `CREATE` default (diagnostic-role.md section 4a). Without that, the
  write probe below succeeds on a default database.
- Creatable by the customer in one statement set they can read and audit before running.

**It must not be an IAM user with an access key.** The repo creates no IAM users and no long-lived
credentials anywhere — including in the labs, which use an IAM **role** for the cluster and
`--manage-master-password` so the admin password lives in Secrets Manager and never appears in a
script, in shell history, or in query text.

## The write probe, and why the ports need it

The DevOps Agent ports run with no human present. So each port runs a **write probe** before any
module:

```sql
CREATE TABLE apex_write_probe_<random> (id INT);
```

| Result | Action |
|---|---|
| Fails with a permission error | Correct. Continue |
| **Succeeds** | **HARD STOP.** Drop nothing, change nothing, report it |

A successful probe means the read-only guarantee does not exist in this environment. Continuing anyway
would leave an autonomous agent one prompt-injection away from a production table. The probe leaves the
table in place deliberately: dropping it would itself be a write.

## Consequences

- Setup is a prerequisite rather than a step the skill can perform. A skill that could create its own
  diagnostic role would need the privileges the role exists to avoid.
- `SYS:MONITOR` absence is a documented, non-fatal degradation: workload figures become
  `scope: caller_only`, and are never reported as warehouse figures.
- On `sys-strict`, `svv_user_grants` does not exist, so the role check is *unverifiable* rather than
  negative. That is a third state — `scope: unverified` — and assuming either way is wrong.

## History

- **v1 (accepted):** three-layer approach — prompt + `run_query.sh` wrapper + database role.
- **2026-09-11 amendment:** `run_query.sh` retired. The wrapper's job is now handled by the Redshift
  MCP server's built-in READ ONLY mode; the database role and IAM policy remain the load-bearing
  guarantee.
