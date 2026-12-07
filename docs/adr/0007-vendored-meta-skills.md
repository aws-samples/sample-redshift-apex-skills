# ADR 0007 — Three meta skills are vendored from upstream, not authored

**Status:** Superseded 2026-09-11 — the three skills were moved out of this repo. See History
section below.
**Not in 構想 ch.11** — this arose while filling the `meta` role in the skill taxonomy.

## Context

The taxonomy needs three capabilities that are about **maintaining the repo** rather than assessing
Redshift: creating and iterating on skills, authoring steering workflows, and keeping generated
catalogues in sync with frontmatter.

Upstream already has all three — `skill-creator` (Anthropic, Apache-2.0, reached via
`aws-samples/sample-apex-skills`), `steering-workflow-creator` and `update-docs` (both MIT-0,
Amazon). A local copy of `sample-apex-skills-main` was already in the workspace.

Two options: author Redshift-flavoured equivalents, or vendor.

## Decision

**Vendor all three, unmodified**, with a sync script each and a recorded content hash.

- First-party skills carry **no `license:` frontmatter key** — the repo LICENSE (MIT-0) governs them.
  A `license:` key is therefore the marker that a skill is vendored.
- `.vendor-sha` records the sha256 of the upstream tree **excluding the marker file itself**, so
  `verify-vendor.sh` and `sync-vendored-skill.sh` compute it identically.
- `misc/verify-vendor.sh` fails CI if any vendored tree was edited locally.
- Attribution and license terms are in [`../../THIRD_PARTY_NOTICES.md`](../../THIRD_PARTY_NOTICES.md).

## Why vendor rather than author

None of the three has anything to do with Redshift. A re-authored `skill-creator` would be the same
skill with a different author and no upstream to inherit fixes from. Upstream is the source of truth,
and the licenses permit it.

The alternative — depending on upstream at runtime — is not available; skills are files, not packages.
So vendoring with a recorded hash is the closest thing to a pinned dependency.

## Why "do not edit" is enforced rather than requested

A local edit to a vendored tree is **silently lost at the next sync**. The person who made the edit is
usually not the person who runs the sync, and the loss surfaces as behavior quietly reverting. So
`verify-vendor.sh` compares each tree against `.vendor-sha` and fails the build, which turns a silent
loss into a loud one.

Apache-2.0 §4(b) also requires prominent notices of modification, so an unrecorded local edit is a
license problem as well as an engineering one. `THIRD_PARTY_NOTICES.md` states **Modifications: none**
for all three, and that statement has to stay true.

## Recording a known weakness rather than hiding it

Upstream reports `steering-workflow-creator`'s own eval grade as **D (64.9)** — the lowest in that
repository. That is written into `THIRD_PARTY_NOTICES.md` alongside the attribution.

Vendoring a weak skill deliberately is defensible; vendoring it and letting a user assume it is strong
is not. The note tells the reader to treat its output as a draft and check it against
`steering/workflows/new-skill.md`.

## Consequences

- Vendored skills are **excluded** from the hygiene checks that apply to first-party skills: the
  10-positive/14-negative triggering requirement, the evals-coverage requirement, and the baseline
  requirement. Upstream owns their evals, and holding them to this repo's conventions would mean
  editing them.
- Two checker bugs came from this exclusion being incomplete: `check-references.sh` flagged vendored
  trees' upstream placeholder links (`../<hub>.md`) as broken until it learned to prune directories
  containing `.vendor-sha`, and `check-hygiene.sh` demanded evals for vendored skills until they were
  skipped.
- CI also excludes vendored trees from `shellcheck` and `bash -n`. Their shell is upstream's problem.
- Syncing is a deliberate act with a script, not a background update. Upstream changes do not arrive
  until someone runs `misc/sync-<name>.sh`.

## Revisit if

Upstream abandons one of these, or a Redshift-specific need appears that cannot be met by wrapping the
vendored skill in a first-party one. Forking would then be the move — and it would require adding the
modification notices Apache-2.0 §4(b) demands.

## History — 2026-09-11 supersession

The three vendored skills (`skill-creator`, `steering-workflow-creator`, `update-docs`) were
moved out of this repo, along with their 4 sync scripts. Rationale:

- **Signal-to-noise for the runtime tree.** The Redshift APEX repo is consumed as "the 8
  first-party skills a customer runs against their environment". The vendored meta skills
  answered a different question (how to author *more* skills) and their presence under
  `skills/` was routinely mistaken for runtime content.
- **The vendoring convention held**, but the *decision to vendor these three specifically*
  did not need to live inside this repo. Authoring tools belong with the person authoring
  — they can be symlinked back into `~/.kiro/skills/` on demand.
- **The mechanism is preserved.** `verify-vendor.sh`, `sync-vendored-skill.sh` (moved with
  the vendored trees), the `.vendor-sha` marker file convention, and this ADR's rules for
  future vendoring all still apply. If a third-party skill is brought back into this repo
  later, follow this ADR as originally written.

`THIRD_PARTY_NOTICES.md` in the repo root now records the historical vendoring and its
supersession, so attribution history stays on file.
