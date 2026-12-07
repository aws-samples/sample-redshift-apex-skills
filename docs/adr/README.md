# Architecture decision records

Chapter 11 of the design document (`Redshift-APEX-構想.md`, 要検証事項) listed the judgments that
were deliberately left open. They were all resolved during the build, and most were resolved
implicitly — the code took a position without anything recording that a choice had been made.

That is the gap these files close. Each ADR names the alternative that was rejected and why, so the
decision can be re-litigated on its merits rather than rediscovered by someone puzzled at the shape
of the repo.

| # | Decision | 構想 ch.11 item | Status |
|---|---|---|---|
| [0001](0001-query-tuning-scope.md) | Split query tuning out of `operation-review`, scoped to a single query | 設計判断 — `redshift-performance` の分離 | Accepted |
| [0002](0002-migration-check-single-skill.md) | One migration-check skill that branches by migration type | 設計判断 — 移行種別ごとに 1 スキルか | Accepted |
| [0003](0003-three-tier-system-view-model.md) | SQL is optional; three tiers of system-view availability | 設計判断 — SQL 接続を必須にするか | Accepted |
| [0004](0004-diagnostic-role-read-only.md) | A diagnostic database role is the read-only guarantee | 設計判断 — 顧客の DB ユーザーに何を要求するか | Accepted |
| [0005](0005-ci-gates-and-unmeasured-baselines.md) | Structural gates run in CI; baselines ship `NOT_MEASURED` | 運用 — 誰がメンテナンスするか | Accepted |
| [0006](0006-customer-wording-canonical-home.md) | Customer wording rules live under `operation-review/references/` | not in ch.11 | Accepted |
| [0007](0007-vendored-meta-skills.md) | Three meta skills are vendored from upstream, not authored | not in ch.11 | Superseded 2026-09-11 |

## What is still not decided

Recorded here rather than left implicit:

- **Publication target and license.** Ch.11 asked whether this ships under `aws-samples` with MIT-0
  or in some other form. MIT-0 is what the repo declares; **where** it gets published is not settled.
- **The scored eval harness.** See ADR 0005. Every baseline is `NOT_MEASURED` because there is no
  harness, not because the skills scored badly.
- **Three `要検証` markers remain in the reference set**, and all three trace to facts AWS does not
  publish: the `ClusterRevisionNumber`-to-`P201`/`P202` patch-label mapping, and two DS2 questions
  that follow from DS2 being withdrawn. All three resolve to UNKNOWN with a live-API remedy rather
  than to a guess. They are not open tasks; they are recorded limits.

## What was decided by measurement rather than by argument

ADR 0003's tier model describes serverless as "`SYS_*` plus a **subset** of `SVV_*`", and *subset*
was never enumerated — AWS does not publish which views survive there. The decision was therefore
to measure it per tier rather than to argue it, and to publish no expected table: writing a
prediction and then confirming it is the failure mode that approach exists to catch. The `examples/`
labs that carried out the measurement are not part of this distribution.

## Format

Short, and only for decisions where a competent reader would otherwise ask "why is it like this?".
Not a log of every change.
