# ADR 0006 — Customer wording rules live under `operation-review/references/`

**Status:** Accepted
**Not in 構想 ch.11** — this came out of the internal Redshift skill set, which keeps a separate
`simple-customer-wording` skill.

## Context

Every skill here produces something a customer reads. That needs wording discipline: no blame, no
unhedged superlatives, no claim the evidence does not support, no raw query text.

The internal Redshift skill set solves this with a **standalone skill**, `simple-customer-wording`,
which a human invokes when drafting a message.

Three options:

1. Vendor or re-author the standalone skill.
2. Put the rules in `rules/AGENTS.md`, applying to everything.
3. Make one skill the canonical owner and have the others cite it.

## Decision

**Option 3.** `skills/redshift-operation-review/references/customer-wording.md` is canonical, holding
rules 1-13. Every other skill references that path rather than restating the rules.

## Why not a standalone skill

The internal skill exists because **its** primary artifact is a message — a customer email, a case
update, a Slack reply. Wording is the deliverable, so it is reasonable for wording to be a skill you
invoke.

APEX writes **reports**. Wording is a property of an artifact that is being produced anyway, not a task
someone starts. A standalone skill would have to be invoked as a second step after the report exists,
which means it would be skipped exactly when the run was long and the report most needed it.

## Why not `rules/AGENTS.md`

`rules/AGENTS.md` is the right home for constraints that apply regardless of what is being produced —
the read-only access model, untrusted-data handling. Wording rules are longer and more specific than
that, and folding 13 of them in would bury the access model they sit next to.

There is also a distribution reason: the installer **never places `rules/AGENTS.md`** into a user's
config, because project-level agent rules belong to the user's own workflow. Anything load-bearing that
lived only there would not reach an installed skill set.

## Why `operation-review` owns it

It already owns `reporting-conventions.md`, the canonical report structure that every other skill cites.
Wording and structure are the same concern at different granularity, and splitting them across two
owners would create a second place to look.

## The rule this depends on

**Do not copy the rules into another skill.** Duplicated rules drift, and a wording rule that says
something different in two files is worse than one that exists in a single slightly inconvenient place.
Other skills carry a one-line pointer, not a copy.

## Consequences

- Skills reference across directory boundaries — `../redshift-operation-review/references/...`. The
  reference checker had to learn that such paths are not own-skill references, or it flagged them as
  missing. That was a real checker bug, fixed by filtering own-skill refs to
  `^references/[A-Za-z0-9._-]+\.md$`.
- Installing `redshift-security` alone leaves its wording pointer dangling. The installer therefore
  treats the first-party skills as a set by default; `--skills` narrowing is available but the
  cross-references are documented as a consequence.
- Attribution: the rules are adapted from the internal Redshift comms rule set, credited in the
  skills' Acknowledgments sections.

## Revisit if

A future skill's primary artifact becomes a message rather than a report — a case-update generator, for
instance. That skill would have a genuine claim to owning the wording rules, and this ADR would be the
place to argue the move.
