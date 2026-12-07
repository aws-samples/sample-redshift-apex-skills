# ADR 0001 — Split query tuning out of `operation-review`, scoped to a single query

**Status:** Accepted
**Resolves:** 構想 ch.11, 設計判断 — "`redshift-performance` を `redshift-operation-review` から分離するか（APEX は EKS で分離せず、ECS では `ecs-observability` を分離していた）"

> The `devops-agent/` tree this ADR refers to is not part of this distribution.

## Context

Chapter 11 left open whether performance work should be its own skill. The upstream APEX precedent
cuts both ways: the EKS skill set did **not** split performance out of its operation review, while the
ECS set **did** split `ecs-observability`.

Three shapes were possible:

1. **No split.** Performance stays as one of `redshift-operation-review`'s 10 areas.
2. **`redshift-performance`** — a broad skill covering both slow queries and table-design tuning.
3. **`redshift-query-tuning`** — narrow, entered with a `query_id`.

## Decision

**Option 3.** A separate skill, scoped to diagnosing **one named query**. Table design stays inside
`operation-review` as area 3.

## Why not option 1

The primary source material for this work is `Data/Sources/query-tuning.md`, and its entry point is a
`query_id`. Diagnosing one query means breaking its elapsed time into planning, compilation, queue
wait, and execution, then attributing the dominant component. That is a different activity from rating
whether an environment is configured to support good performance, and it produces a different artifact:
a time breakdown for one query rather than a GREEN/AMBER/RED verdict on an area.

Folding it into area 4 would have meant one of two bad outcomes — either the area balloons until the
review is mostly about one query, or the single-query workflow is not supported at all and "query
4471829 suddenly takes 6 minutes" has no home.

## Why not option 2

This is the important half of the decision, and it was nearly the other way.

**A broad `redshift-performance` would collide with `operation-review`'s table-design verdict.** Both
skills would then be entitled to rate distribution keys, sort keys, and skew. That breaks the
one-verdict-per-finding rule the whole suite depends on — the rule that makes two reports on the same
cluster reconcilable. Two correct-but-independent ratings of the same DISTKEY is a defect even when
both ratings agree, because the reader cannot tell which one is authoritative.

The alternative would have been to move table design *out* of `operation-review` and into
`redshift-performance`. That was rejected because table design is genuinely an operational-health
property: a cluster with pervasive skew is unhealthy whether or not anyone has complained about a
specific query. Removing it would leave the operational review unable to answer "is this warehouse in
good shape?".

**The name `performance` would also poison triggering.** "The cluster is slow" is the single most
common way a customer opens a Redshift conversation, and it is an `operation-review` request — it names
no query and asks for no time breakdown. A skill called `redshift-performance` would absorb it,
because the word matches. `redshift-query-tuning` does not, and its description requires a query
identifier. The narrow name is doing routing work, not just labelling.

## Consequences

- `redshift-query-tuning` needs an entry condition: a `query_id`, or enough detail to find one. Absent
  that, it routes to `operation-review` rather than guessing which query mattered.
- It is **not ported to AWS DevOps Agent.** The port needs a human to name the query, and an
  autonomous run has nobody to ask. This is recorded in `devops-agent/README.md`.
- `operation-review` area 4 (query performance) rates *environmental* support for performance — spill,
  queue time, scan efficiency, alert events — and cites `redshift-query-tuning` for per-query
  diagnosis rather than attempting it.
- The suite has 8 first-party skills rather than 7, and the boundary between areas 3/4 and
  `query-tuning` has to be restated in both skills' "Do NOT use for" sections. Duplication of the
  *boundary statement* is accepted; duplication of the *rules* is not.

## Revisit if

A pattern emerges of customers asking for table-design deep dives that `operation-review`'s area 3
cannot serve at the depth wanted. That would argue for a third skill focused on physical design, not
for widening `query-tuning`.
