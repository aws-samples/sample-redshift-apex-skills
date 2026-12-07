# ADR 0005 — Structural gates run in CI; baselines ship `NOT_MEASURED`

**Status:** Accepted
**Resolves:** 構想 ch.11, 運用 — "誰がメンテナンスするか（APEX は maintainer が eval をローカルで回してスコアを commit する運用。CI ゲートは無い）"

## Context

Upstream APEX ships `check_hygiene.py`, designed as a per-PR gate, and leaves it **unwired**.
Maintainers run evals locally and commit the resulting scores. So the repo's quality signal is a number
a human chose to commit.

Two questions follow: should the structural checks run automatically, and what should the eval baselines
say before a scored run has ever happened?

## Decision

**Two different answers, deliberately.**

1. **Structural gates run in CI**, on every pull request and push to `main`. This is where the repo
   diverges from upstream on purpose. Five jobs: `structure`, `vendoring`, `scripts`, `installer`,
   `regression`.
2. **Every eval baseline ships `status: NOT_MEASURED`.** No scored run has happened, so there is no
   score to record.

## Why the structural gates run

Because the failures they catch are silent.

A `SKILL.md` that tells the agent to read `references/x.md` **does not fail loudly** when the file is
absent — the agent proceeds and fills the gap with invention. At one point **48 referenced files were
missing** with nothing surfacing it. That is not a class of defect a human notices by reading a diff.

The same applies to the other jobs: a locally-edited vendored tree is silently lost at the next sync; a
`--dry-run` that writes files looks fine until someone trusts it; an eval set edited after its baseline
was frozen makes the comparison invalid without saying so.

## Why the baselines are not filled in

Because the alternative is fabrication.

A baseline with an invented score is worse than no baseline, because the regression gate would then
compare against a number nobody measured and report a "regression" or a "pass" that means nothing. The
scored harness needs a model endpoint, and this repo has none wired.

So the scored-eval CI job:

- is gated behind `vars.APEX_RUN_SCORED_EVALS`, and
- **exits 1 when enabled**, with a message saying the harness is absent.

That last part is the point. If the job passed trivially, enabling the flag would read as green and
someone would conclude the skills had been measured. Failing loudly is the honest state.

## What the `regression` job does check, without scores

- **Every non-vendored skill has a frozen baseline file.** A skill with evals and no baseline cannot be
  regression-tested at all.
- **The recorded `eval_set_hash` and `triggering_set_hash` match the current files.** If an eval set
  changed after the baseline was frozen, the comparison would be silently invalid — so it is reported
  as STALE rather than passing.

## Consequences

- The repo can honestly claim its **structure** is verified and cannot claim its **behavior** is. Both
  statements are in the READMEs.
- `misc/run-all-gates.sh` mirrors the five jobs so the structural claim is checkable from a checkout,
  because CI only runs on push. It reports SKIP distinctly from PASS — shellcheck may be absent
  locally, and the real-install gate writes to `$HOME/.kiro`, so it is opt-in.
- Vendored skills are excluded from the evals-coverage and baseline requirements. Upstream owns their
  evals; see ADR 0007.

## Revisit if

A scored harness is wired. At that point the baselines get measured values, `NOT_MEASURED` disappears,
and the regression job's 5-percentage-point rule starts doing real work.
