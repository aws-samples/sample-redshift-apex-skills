# ADR 0003 — SQL is optional, and system-view availability has three tiers

**Status:** Accepted
**Resolves:** 構想 ch.11, 設計判断 — "SQL 接続を必須にするか、AWS API のみで成立するスキルを別に切るか"

> The `examples/` labs this ADR refers to are not part of this distribution.

## Context

Some checks can only be answered by querying a system view. Others come entirely from
`Describe*`/`List*`/`Get*` and CloudWatch. Chapter 11 asked whether to require a SQL connection, or to
carve out API-only skills.

Requiring SQL would make every skill fail for a customer who can grant an IAM read-only role in
minutes but needs a change ticket for a database grant. Carving out API-only skills would mean two
skills covering the same subject at different depths, competing for the same request.

## Decision

**Neither.** SQL is **optional per module**. Every skill runs whatever it can read and marks the rest
`unavailable` / UNKNOWN with a reason.

Availability is modelled in **three tiers**, established in pre-flight and carried to every module:

| Tier | Deployment | Available |
|---|---|---|
| `full` | Provisioned, single-AZ | `SYS_*`, `SVV_`, `STL_`, `STV_`, `SVL_`, `SVCS_` |
| `sys-only` | Serverless | `SYS_*` plus a subset of `SVV_*` |
| `sys-strict` | Provisioned **Multi-AZ** | **`SYS_*` only** — `SVV_` is disabled along with the legacy families |

## Why three and not two

This was originally a two-tier model — provisioned versus serverless — and **it was wrong**. The
correction is the single most load-bearing fix in the repo.

The Limitations section of
[Setting up Multi-AZ deployment](https://docs.aws.amazon.com/redshift/latest/mgmt/overview-multi-az.html)
lists `STL`, `SVCS`, `SVL`, **`SVV`**, and `STV` together as unusable, directing monitoring queries to
`SYS_*`. `SVV` in that list is the detail that gets missed: it is the family that **survives** on
serverless. So Multi-AZ is *stricter* than serverless, which is the opposite of the intuition that
serverless is the more constrained deployment.

A two-tier model treats "not `full`" as one degraded case and therefore gets Multi-AZ wrong in the
direction that matters — it assumes an `SVV_` view is available when it is not, and the resulting
failure looks like a permission problem rather than a design error.

## The rule that makes optional SQL safe

Degradation is only trustworthy if it is loud. Three rules enforce that:

1. **A module that cannot run emits `unavailable: true` with a reason** — never a zero, never an
   omitted key.
2. **UNKNOWN is excluded from the denominator**, and the count is reported separately, so the reader
   knows how much of the assessment actually ran.
3. **No substituting a different view and emitting partial fields.** On `sys-strict` no `SYS_*` view
   carries `diststyle`, `sortkey1`, `skew_rows`, `unsorted`, and `stats_off` together, so table design
   has **no path** — a partial answer presented as complete is the exact failure this rule prevents.

## Consequences

- Pre-flight in every skill establishes the tier before any module runs, and `describe-clusters` being
  denied is a **hard stop**: the tier gates every SQL-backed check, so proceeding without it means
  guessing which views exist.
- Zero rows must be distinguished from "no access". `SVV_USER_GRANTS`, `SVV_DATASHARES`,
  `SVV_ALTER_TABLE_RECOMMENDATIONS`, `SYS_CONNECTION_LOG`, and `SYS_SERVERLESS_USAGE` all narrow or
  empty for a non-superuser **without erroring**.
- The `sys-strict` path is the largest correctness risk in the suite and needed its own lab:
  `examples/multi-az-sys-strict/`. The DC2 lab cannot exercise it, because DC2 does not support
  Multi-AZ.
- **`sys-only` is the tier this ADR specifies least precisely.** "A subset of `SVV_*`" is not a list,
  and a skill that reads *subset* as *none* over-degrades while one that reads it as *all* queries a
  view that may not exist. `examples/serverless-sys-only/` measures the actual set, and its probe
  output is the authority — not this ADR.
- No API-only variant skills exist, so there is nothing competing for the same request at a shallower
  depth.

## Revisit if

AWS extends `SYS_*` to carry the table-design columns, which would give `sys-strict` a path for the one
module that currently has none.
