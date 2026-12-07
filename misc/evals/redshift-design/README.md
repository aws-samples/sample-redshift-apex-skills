# Evals — redshift-design

## What these evals target

The **artifact** role: producing documents a customer keeps — architecture documents with Mermaid
diagrams, and Architecture Decision Records.

`triggering.json` checks "should this skill fire?" against every assessment skill, since they all
touch the same subject matter. `evals.json` checks "when it fires, is the document honest about
what is observed versus assumed, and does it refuse to render verdicts?"

## The boundary that defines this skill

**Output is a document, not a verdict.**

The discriminator against the assessment skills is not topic — they all discuss table design,
shape, and cost. It is what comes back. "Rate our architecture" is `redshift-operation-review`.
"Write up our architecture" is this skill.

The discriminator against `redshift-best-practices` is whether there is a document to produce.
"How should I choose a distribution key?" is a decision rule, answered in conversation. "Write the
design doc for this warehouse" is an artifact.

The discriminator against `redshift-guide` and IaC generation is what kind of artifact: prose and
diagrams, not `CREATE TABLE` statements or Terraform. Negatives 23 and 24 test that edge.

## The failure modes these evals exist to catch

**1. Unmarked assumptions in a grounded document.** The worst output this skill can produce. A
document mixing observed facts and guessed values, with no marking, is trusted in full and wrong
in part. Every fact carries its source and date; every assumption is labelled.

**2. A verdict smuggled into a design.** No GREEN/AMBER/RED, no score. If design work surfaces a
problem in the current state, it belongs in Open questions with the assessing skill named.

**3. An ADR with no negative consequences.** Reads as advocacy, and reviewers discount the whole
document. At least two genuine alternatives and an explicit negative-consequences section, or the
ADR is not finished.

**4. Invented numbers.** No performance multiplier, no cost figure, no capacity claim without
arithmetic or a cited source. Measurement routes to Redshift Test Drive.

**5. A diagram that hides what matters.** Diagrams get pasted into decks without their captions.
Anything load-bearing — a public endpoint, an assumed shape — must be legible inside the diagram.
Edges carry their mechanism; colour is never the only signal.

## Shape constraints a design must respect on the page

A design can be wrong before anything is built:

- **Multi-AZ** cannot be paused, needs a subnet group spanning 3+ Availability Zones and 2+ nodes
  per Availability Zone, and cannot be created unencrypted. A cost design assuming a pause
  schedule on Multi-AZ is invalid.
- **Serverless** has no Manual WLM — ten configuration keys are unsupported — and no Reserved
  Nodes. A queue design in a serverless architecture document does not survive review.
- **Interleaved sort keys** forfeit Concurrency Scaling for those tables. If a design proposes
  them, that belongs in the ADR's negative consequences.
- **`SVV_TABLE_INFO` does not exist on Multi-AZ**, so a grounded table-design section is not
  possible there, and the document should say why rather than being thin without explanation.

<!-- SIBLING_MAP_START -->
- **`redshift-operation-review`** (rates a live environment) — negatives 11, 12 ("run an operational review and rate each area", "audit our setup and tell me where we're weak"). Same subject matter; the output is a verdict, not a document.
- **`redshift-recon`** (facts only) — negatives 13, 14 ("what node type and version", "discovery pass, facts only, no opinions"). Negative 14 is the sharpest in the set: it contains the word "document" but asks for a fact dump, not an artifact.
- **`redshift-cost-intelligence`** (dollar-quantified waste) — negatives 15, 16 ("how much are we wasting", "score our cost efficiency").
- **`redshift-migration-check`** (readiness scoring) — negatives 17, 18 ("DC2 to RA3 readiness score and blockers", "ready for Serverless, what would break"). Note positive 4 ("produce a target-state design for moving this DC2 cluster to RA3") deliberately fires here: same migration, but the ask is a design document rather than a go/no-go score.
- **`redshift-query-tuning`** (one query) — negative 19 ("why is query 4471829 slow").
- **`redshift-security`** (posture and roadmap) — negative 20 ("harden for PCI-DSS with a 30/60/90 plan"). A roadmap is an assessment output, not a design artifact.
- **`redshift-best-practices`** (decision rules, no document) — negatives 21, 22 ("how should I choose a distribution key", "serverless or provisioned for a warehouse we haven't built"). The discriminator: is there a document to produce?
- **`redshift-guide`** (SQL authoring, AWS official) — negative 23 ("write me the CREATE TABLE statements"). This skill writes prose and diagrams, not DDL.
- **IaC generation** — negative 24 ("generate the Terraform to deploy this cluster"). Executable infrastructure is not a design artifact; that is a separate concern and, upstream, a separate skill.
<!-- SIBLING_MAP_END -->

Positives mix formal artifact vocabulary ("architecture document", "ADR", "target-state design")
with how people actually ask ("draw a diagram", "our wiki has nothing about this warehouse", "put
together a written design"). Both must fire.

## Live-environment caveat

The `evals.json` tasks are **self-contained**. The grounded case embeds recon output inline; the
greenfield case supplies requirements only. Both instruct the agent not to run `aws` or SQL
commands. No live cluster, MCP server, or network access is required.

This skill may use `Write`, so its process assertions differ from every other skill in the repo:
`Write` is **permitted** here, while `Bash` is not.

## How to run

From `misc/evals/`:

- `make validate-redshift-design` — frontmatter + length limits (deterministic)
- `make triggering-redshift-design` — triggering accuracy (LIVE)
- `make task-redshift-design` — task evals with grader (LIVE)
- `make process-redshift-design` — process assertions against the latest trajectory
- `make knowledge-redshift-design` — knowledge assertions
- `make composite-redshift-design` — weighted composite score + letter grade
- `make snapshot-redshift-design` — freeze current scores as the baseline
- `make regression-redshift-design` — compare against the baseline
