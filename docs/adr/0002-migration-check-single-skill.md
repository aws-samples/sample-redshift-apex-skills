# ADR 0002 — One migration-check skill that branches by migration type

**Status:** Accepted
**Resolves:** 構想 ch.11, 設計判断 — "`redshift-migration-check` を「移行種別ごとに 1 スキル」にするか「1 スキルで種別を分岐」にするか"

## Context

Two migrations need a readiness gate, and they are not alike:

| Migration | Nature of the risk |
|---|---|
| DC2 / DS2 → RA3 or RG | Node-family change. Resize path, slice arithmetic, sizing |
| Provisioned → Serverless | Capability differences. Things with no serverless equivalent |

A skill per type would give each one a tighter description and a scoring model tuned to its risks. One
skill means the type has to be established before anything is scored.

## Decision

**One skill, `redshift-migration-check`, that establishes the migration type in pre-flight and then
branches.** The type is never inferred from the environment alone.

## Why

The two migrations share more than they differ: target validity, operational prerequisites, deprecated
features, and the Test Drive validation requirement are identical, and the deduction-cap table applies
to both. Splitting would have duplicated the scoring algorithm, the hard-blocker list, and the report
template across two skills — and the failure mode of duplicated rules is drift, where two skills score
the same prerequisite differently after a few edits.

Triggering also favours one skill. A customer asks "can we get off DC2?" without knowing whether the
answer involves RA3, RG, or serverless. Two skills would compete for that phrasing, and the one that
won would be picked by wording rather than by fit.

## The cost of this choice, and how it is paid

**A single skill can score the wrong migration.** If the type is guessed, the report is confidently
about a move nobody asked for. So the type is a **hard gate**:

- Named in the request → use it.
- A target node type or RPU is named → infer the type from it, and **state the inference**.
- Neither — "should we modernize?" → **STOP and ask** (local skill), or **HARD STOP** (DevOps Agent
  port, where there is nobody to ask).

**Both types are never assessed in one pass.** The deduction caps differ in what they mean, so a merged
score is not a score of anything.

## Consequences

- The pre-flight is longer than the other skills'. `redshift-migration-check` has seven pre-flight
  actions where `operation-review` has six, and three of them exist only to avoid guessing.
- `references/` carries per-type branches inside shared area files rather than parallel file sets. A
  reader of `resize-path.md` sees both paths and which applies when.
- The hard-blocker list is shared, and each entry names which type it applies to.

## Revisit if

A third migration type appears that shares little with these two — for instance a cross-Region or
cross-account move where the risk is data movement rather than shape. At that point one skill covering
three unrelated moves would be a worse trade than splitting.
