---
name: redshift-design
description: Generate Amazon Redshift design artifacts — architecture documents with Mermaid diagrams, Architecture Decision Records, and target-state designs. Use when someone asks for a design doc, an architecture diagram, an ADR, a target-state proposal, or a migration design, even phrased casually — "draw our warehouse architecture", "document the design we agreed", "write an ADR for choosing serverless", "write up the target state for the RA3 move". Produces documents; it does not assess, score, or diagnose a live environment. Route elsewhere for a JUDGMENT — operational ratings (redshift-operation-review), cost scoring (redshift-cost-intelligence), migration readiness (redshift-migration-check), security posture (redshift-security), one query's bottleneck (redshift-query-tuning), fact-only inventory (redshift-recon), or design rules with no document to produce (redshift-best-practices). The discriminator — this skill's output is a document the customer keeps, not a verdict.
allowed-tools: Read, Grep, Glob
---

# Redshift Design

Produce design artifacts for Amazon Redshift: architecture documents, Mermaid diagrams, and
Architecture Decision Records.

**This is the artifact role.** Every other Redshift APEX skill returns an assessment. This one
returns a document the customer keeps and edits.

> Access Model: **read-only against the customer environment; writes only into the workspace.**
> May read discovered facts to ground a design. Never modifies a cluster, workgroup, parameter
> group, or database. See [`../../rules/AGENTS.md`](../../rules/AGENTS.md).

## What this skill does and does not do

| Does | Does not |
|---|---|
| Write an architecture document for a target state | Rate the current state |
| Draw a Mermaid diagram of a warehouse and its integrations | Score anything 0-100 or GREEN/AMBER/RED |
| Write an ADR capturing a decision and its alternatives | Decide the decision for the customer without their input |
| Ground a design in facts from `redshift-recon` | Re-implement discovery |
| Produce a migration target design | Judge whether the migration is reachable — that is `redshift-migration-check` |

**If the request is "is this good?", it is the wrong skill.** Hand off by name.

## Step 0 — Establish what kind of artifact, and what it is grounded in

**STOP** until both are settled.

### Action 1 — which artifact

| The customer wants | Produce |
|---|---|
| "Document our architecture" / "draw our setup" | Architecture document + Mermaid diagram of current state |
| "Design the target state" / "what should we move to" | Target-state design with the decisions made explicit |
| "Write up why we chose X" / "we need an ADR" | ADR, one per decision |
| "Design doc for the RA3 migration" | Target-state design + a migration-shaped ADR |
| A diagram only | Mermaid, and say which document it belongs in |

Ask if it is genuinely ambiguous. Producing an ADR when they wanted a diagram wastes the whole
turn.

### Action 2 — grounded or greenfield

This determines whether any environment access happens at all.

- **Grounded in a real environment** — get the facts from `redshift-recon` first, or from output
  the customer supplies. **Do not re-discover them here.** Every fact in the document is
  attributed to where it came from.
- **Greenfield** — no environment exists. The document records **decisions and their rationale**,
  and every assumption is labelled as an assumption. Design rules come from
  `redshift-best-practices`; this skill turns them into a document.

**Never mix them silently.** A document containing both observed facts and assumed values, with
no marking, is the failure mode here — the customer cannot tell which parts are true.

### Action 3 — deployment shape, if grounded

Three shapes, and they belong in the document because they constrain what the design can assume:

| Shape | Consequence for the design |
|---|---|
| Provisioned, single-AZ | Every view family available |
| Provisioned, **Multi-AZ** | **`SYS_*` only.** Table design cannot be inspected. Cannot pause. Encryption mandatory. Needs 3+ AZ subnet group and 2+ nodes per AZ |
| Serverless | `SYS_*` plus a subset of `SVV_*`. No Reserved Nodes, no pause concept, no Manual WLM |

## Artifact 1 — Architecture document

Section order is a contract. Write every section; use a placeholder where one is empty.

```markdown
# <Warehouse name> — Architecture

DRAFT — for review.

| | |
|---|---|
| Scope | <current state / target state> |
| Grounded in | <recon output dated YYYY-MM-DD / greenfield assumptions> |
| Deployment shape | <serverless / provisioned Multi-AZ / provisioned single-AZ> |
| Author | <name> |
| Date | <YYYY-MM-DD> |

## 1. Purpose
<what this warehouse is for, in two sentences>

## 2. Context
<who uses it, what feeds it, what reads from it>

## 3. Architecture
<Mermaid diagram — see Diagram conventions>

## 4. Components
| Component | Choice | Why |
<compute shape, storage, network placement, ingest path, consumers>

## 5. Data flow
<how data arrives, is transformed, and is consumed>

## 6. Key decisions
<one row per decision, each linking to its ADR>

## 7. Assumptions
<every assumed value, labelled. Empty only if fully grounded.>

## 8. Constraints
<shape-imposed limits: Multi-AZ AZ count, serverless WLM absence, node ranges>

## 9. Open questions
<what is undecided, and who decides it>

## 10. References
<only URLs from ../redshift-operation-review/references/doc-urls.md>
```

## Artifact 2 — Mermaid diagram conventions

Diagrams go stale and get pasted into slides. Keep them readable and correct over pretty.

**Use `flowchart LR` for architecture, `sequenceDiagram` for an ingest or query path.**

```mermaid
flowchart LR
    subgraph vpc["VPC 10.0.0.0/16"]
        subgraph private["Private subnets (3 AZ)"]
            RS[("Redshift<br/>4 x ra3.4xlarge<br/>Multi-AZ")]
        end
        EP["S3 VPC endpoint"]
    end

    S3[("S3<br/>landing zone")] -->|COPY| RS
    RS -->|UNLOAD| S3E[("S3<br/>exports")]
    RS -.->|Spectrum| GLUE[("Glue Data Catalog")]
    BI["BI tools"] -->|5439 TLS| RS
    RS -->|datashare| CONS[("Consumer namespace")]

    RS --- EP
```

Rules:

- **Label every edge** with the mechanism: `COPY`, `UNLOAD`, `datashare`, `5439 TLS`, `zero-ETL`.
  An unlabelled arrow says nothing.
- **Show the trust boundary.** Put the VPC and subnets in `subgraph`s. If something is
  internet-reachable, that must be visible in the diagram, not only in prose.
- **Put the shape in the node label** — node type and count, or RPU range.
- **Dotted lines (`-.->`) for read-through**, solid for data movement.
- **No colour as the only signal.** Colour is not accessible; label it too.
- **Do not invent components.** If the diagram is grounded, every box traces to a discovered
  fact. If greenfield, the caption says so.
- **Mask identifiers** if the document leaves the account, and say which convention was used.

## Artifact 3 — Architecture Decision Record

One ADR per decision. Numbered, immutable once accepted, superseded rather than edited.

```markdown
# ADR-00N — <decision in a short noun phrase>

| | |
|---|---|
| Status | Proposed / Accepted / Superseded by ADR-00M |
| Date | YYYY-MM-DD |
| Deciders | <names> |

## Context
<the forces. What problem, what constraints, what is already fixed.>

## Decision
<what was chosen, in one sentence, active voice.>

## Alternatives considered
| Option | Why not |
<at least two real alternatives. "Do nothing" counts and is often the honest one.>

## Consequences
### Positive
### Negative
<every choice costs something. An ADR with no negative consequences is not finished.>

## Verification
<what would tell us this was right or wrong, and when we check.>

## References
<only URLs from the verified doc-urls map>
```

**Rules that make an ADR worth keeping:**

- **At least two genuine alternatives.** A single option with a rubber stamp is not a decision
  record.
- **Negative consequences are mandatory.** If none can be named, the analysis is incomplete.
- **Verification is mandatory.** "We will know this was wrong if p95 query time exceeds X" is
  what makes the ADR revisitable.
- **Never edit an accepted ADR.** Write a new one and mark the old superseded.

## Rules for this skill

1. **Attribute every fact.** Grounded values name their source and date. Assumed values are
   labelled assumptions. This is the rule that keeps the document trustworthy after the author
   leaves.
2. **No verdicts.** No GREEN/AMBER/RED, no score. If the design work surfaces a problem in the
   current state, note it in Open questions and name the skill that assesses it.
3. **No invented numbers.** No performance multiplier, no cost figure, no capacity claim without
   arithmetic or a cited source. Anything needing measurement points at Redshift Test Drive.
4. **Follow the wording rules.** The canonical file is `customer-wording.md` under
   `redshift-operation-review/references/`: no blame, no unscoped reassurance, Region names in
   full at first mention, no raw query text, identifiers masked when the document travels.
5. **URLs come from the verified map only** — `doc-urls.md` under
   `redshift-operation-review/references/`. No documentation search while writing.
6. **Write into the workspace, never into the environment.** This skill may use `Write`, but
   `allowed-tools` does not pre-approve it, so each write asks the user first. It must not
   issue a mutating AWS call or any DDL.
7. **Shape constraints go in the document.** A design that ignores the Multi-AZ 3-AZ subnet
   requirement, or assumes Manual WLM on serverless, is wrong on the page.

## Gotchas

1. **A grounded document with unmarked assumptions is worse than a greenfield one.** The reader
   trusts all of it and some of it is guessed.
2. **Multi-AZ cannot be paused**, needs 3+ AZs in the subnet group and 2+ nodes per AZ, and must
   be encrypted. Designs that assume a pause schedule for cost control are invalid on that shape.
3. **Serverless has no Manual WLM.** Ten configuration keys are unsupported. A queue design in a
   serverless architecture document does not survive review.
4. **Interleaved sort keys forfeit Concurrency Scaling** for those tables. If a design proposes
   them, the consequence belongs in the ADR's negative consequences.
5. **Diagrams outlive documents.** Someone will paste the Mermaid into a deck without the
   surrounding caveats. Anything load-bearing — a public endpoint, an assumed shape — must be
   legible inside the diagram itself.
6. **`SVV_TABLE_INFO` does not exist on Multi-AZ**, so a grounded table-design section is not
   possible there. Say so rather than leaving the section thin without explanation.
7. **An ADR without negative consequences reads as advocacy.** Reviewers discount the whole
   document.

## Surfaces

| Input | From |
|---|---|
| Discovered facts | `redshift-recon` output, or customer-supplied |
| Design decision rules | [`../redshift-best-practices/`](../redshift-best-practices/) |
| Wording rules | [`../redshift-operation-review/references/customer-wording.md`](../redshift-operation-review/references/customer-wording.md) |
| Verified URLs | [`../redshift-operation-review/references/doc-urls.md`](../redshift-operation-review/references/doc-urls.md) |
| Migration constraints | [`../redshift-migration-check/references/`](../redshift-migration-check/references/) |

Convert a finished document to HTML with the bundled script, never by hand:

```bash
python3 <repo>/misc/tools/report_to_html.py <document>.md
```
