---
name: redshift-best-practices
description: Advisory guidance for Amazon Redshift architecture and configuration decisions — provisioned versus serverless, node type and sizing strategy, distribution and sort key selection, compression, workload management, materialized views, COPY and loading patterns, data sharing and multi-warehouse topology, Spectrum and external tables, zero-ETL. Answers design judgment calls without reading a live environment. Use for any Redshift planning or architectural question, even phrased casually — "how should I choose a distribution key", "serverless or provisioned for a new warehouse", "how do I model this fact table", "the right way to load 500 GB a day", "datashares or one big cluster". Do NOT use to assess, score, or audit a live environment — that is redshift-operation-review, redshift-cost-intelligence, redshift-migration-check, redshift-recon, or redshift-query-tuning. The discriminator — if answering requires reading the customer's environment, it is not this skill.
allowed-tools: Read, Grep, Glob
---

# Redshift Best Practices

## Overview

The advisory track. Decision frameworks and design guidance for Redshift, answered from
knowledge rather than from a live environment.

This skill is where a customer's "how should we..." question lands. It carries the decision
frameworks a senior SA would walk through, so the answer is consistent regardless of who asks.

> Access Model: **advisory**. No environment reads, no AWS API calls, no SQL execution.
> If answering well requires the customer's actual configuration, say so and hand off.

## When to use

- "How should I choose a distribution key for this table?"
- "Serverless or provisioned for a new warehouse?"
- "What's the right way to load 500 GB a day?"
- "Should we use datashares or one large cluster?"
- "Do we need materialized views here?"
- "How should we think about WLM for a mixed ETL and BI workload?"
- "Is Spectrum the right choice for this data, or should we load it?"

**Do NOT use for:**

- Anything requiring the live environment. The discriminator is whether answering needs the
  customer's actual configuration:
  - "How do I optimize Redshift costs?" → **this skill** (design question)
  - "How much is *my cluster* wasting?" → `redshift-cost-intelligence`
  - "How should I choose a sort key?" → **this skill**
  - "Why is *this query* slow?" → `redshift-query-tuning`
  - "What's the right node type?" → **this skill**
  - "Can *we* move to RA3?" → `redshift-migration-check`
  - "What are best practices for monitoring?" → **this skill**
  - "Is *our* monitoring adequate?" → `redshift-operation-review`
- Writing production SQL or DDL for the customer. Give the pattern and the reasoning; the
  customer's schema is theirs.
- Non-Redshift services. Athena, EMR, OpenSearch, Aurora, RDS, and DynamoDB questions belong
  elsewhere. S3 and Glue **are** in scope when the subject is Redshift COPY, UNLOAD, or
  external tables on S3.

## Step 0 — Establish the shape of the question

**Two things to settle before answering.**

**① Provisioned or serverless.** Capabilities, sizing units, and system views differ. If the
question is deployment-agnostic, say so and answer for both. If it is not, ask rather than
assuming — a distribution-key answer is the same either way, but a WLM answer is not.

**② Greenfield or existing.** A greenfield design has no migration cost; an existing warehouse
does. "Use a different distribution key" is cheap advice for a table that does not exist yet
and an outage-window decision for one holding 4 TB. State which case you are answering for.

## Topics

| Topic | Covers | Reference |
|---|---|---|
| Deployment model | Provisioned vs serverless, node families, sizing approach, multi-warehouse | [deployment-model.md](references/deployment-model.md) |
| Table design | Distribution styles and key selection, sort keys, compression, `AUTO` | [table-design.md](references/table-design.md) |
| Workload management | Auto vs manual WLM, queue design, concurrency scaling, QMR, priorities | [workload-management.md](references/workload-management.md) |
| Data loading | COPY patterns, file sizing and splitting, MERGE, staging, streaming ingestion | [data-loading.md](references/data-loading.md) |
| Query patterns | Materialized views, result caching, predicate shape, join strategy | [query-patterns.md](references/query-patterns.md) |
| Data sharing | Datashares, producer and consumer topology, cross-account and cross-region | [data-sharing.md](references/data-sharing.md) |
| Lake integration | Spectrum, external schemas, when to load versus query in place, zero-ETL | [lake-integration.md](references/lake-integration.md) |
| Operations by design | Monitoring, maintenance, backup strategy, IaC | [operations-by-design.md](references/operations-by-design.md) |

## How to answer

1. **Name the tradeoff, not just the recommendation.** Every Redshift design choice trades
   something. A distribution key that accelerates one join penalizes another. Say what the
   customer gives up.
2. **State the assumptions you are making.** Data volume, query patterns, concurrency, growth
   rate. If an assumption changes the answer, name it as a question the customer should settle.
3. **Prefer the option that Redshift can manage automatically**, and say why. `AUTO` diststyle
   and sortkey, Auto WLM, and automatic table optimization exist because a static hand-tuned
   choice degrades as the workload shifts. Recommend pinning only when the workload is known
   and stable, and say that pinning opts out of the automation.
4. **Verify version-specific and quantitative claims** rather than answering from habit.
   Node-type specifics, quotas, and feature availability move. State uncertainty explicitly
   where you have it.
5. **Do not invent numbers.** No "this will be 3x faster", no "RA3 costs 40% less". Direct the
   customer to **Redshift Test Drive** for measured price-performance comparison of candidate
   configurations — that is the tool that turns a design opinion into evidence.
6. **Hand off when the question turns live.** "That depends on your current skew — run
   `redshift-recon` and then `redshift-operation-review`" is a better answer than a guess.

## Rules

1. **Never read the customer environment.** No AWS API calls, no SQL. That is what makes this
   skill safe to use in a design conversation with no credentials in the room.
2. **Never state a quantitative outcome you cannot source.** Name Test Drive instead.
3. **Always name the tradeoff.**
4. **Always state whether the advice assumes greenfield or an existing warehouse.**
5. **Redshift is not PostgreSQL.** Verify rather than answering from PostgreSQL habit — no
   `CREATE INDEX`, no sequences, `pg_catalog` is incomplete, `SUBSTR()` is leader-node-only,
   and `UNIQUE`/`PRIMARY KEY`/`FOREIGN KEY` are informational and unenforced.
6. **Recommend `SYS_*` views** for any monitoring guidance. They work on both deployment types.
   Mention `STL_/STV_/SVL_/SVCS_` only with the caveat that they are provisioned single-AZ only.
7. **Flag deprecations with dates.** Python UDF support ends June 30, 2026, with enforcement in
   phases — relevant to any advice touching UDFs.
8. **Do not use non-ASCII characters** in resource names or identifiers you propose.

## Gotchas to carry into answers

1. **`AUTO` is a real answer.** For a new table with an unknown query pattern, `DISTSTYLE AUTO`
   and `SORTKEY AUTO` outperform a guess, and Redshift refines them as the workload appears.
   Recommending a specific key on day one requires knowing the join and filter pattern.
2. **A sort key only helps the predicates it matches** — and only its leading column
   restricts. A compound key whose leading column is never filtered on is close to useless.
3. **`DISTSTYLE ALL` costs storage on every node** and slows writes. Small, slow-changing
   dimensions only.
4. **Constraints are not enforced.** Deduplication belongs in the load process — `MERGE`, or
   `MERGE ... REMOVE DUPLICATES` when source and target schemas match — not in a `UNIQUE`
   declaration.
5. **Serverless has no manual WLM.** Advice about queue design does not transfer. Serverless
   uses RPU range and query monitoring rules instead.
6. **Concurrency scaling accrues free credits** — roughly one hour per 24 hours of main-cluster
   use. Advise setting a usage limit with an action (alert, log, or disable) rather than
   leaving it uncapped.
7. **`require_ssl` on the server and `sslmode=verify-full` on the client are both needed.**
   Setting only the parameter does not make the client verify the certificate.
8. **UNLOAD writes outside Redshift's encryption.** Advice to UNLOAD must include
   `ENCRYPTED KMS_KEY_ID`.
9. **Scope the COPY IAM role to the bucket and prefix**, and condition its trust policy on
   both `aws:SourceArn` and `aws:SourceAccount`. `SourceArn` alone still lets another resource
   in the account assume it.
10. **Datashares support writes**, not just reads, once the producer grants write privileges.
    A "permission denied" on a datashare write is a missing grant, not an unsupported
    operation.

## Surfaces

- **Claude/Kiro skill:** this file (`SKILL.md`)
