# Customer Report Format (Part A–E)

A **customer-facing** layout for the operational review, as an alternative to the analyst
report in [reporting-conventions.md](reporting-conventions.md). Same analysis, same evidence,
same discipline — reordered to the customer's reading order and written so a manager and an
operator can both act on it.

Output is **Markdown → HTML** via the bundled converter (Rule 16 of
[reporting-conventions.md](reporting-conventions.md)):

```bash
python3 <repo>/misc/tools/report_to_html.py <report>.md
```

**No slide/PPTX output from the skill.** The HTML file is the customer deliverable. If someone
wants a slide deck, they build it from this report by hand — it is not the skill's job.

---

## When to use which layout

| Layout | Reader | Order |
|---|---|---|
| Analyst report ([reporting-conventions.md](reporting-conventions.md)) | Internal / DBA doing the remediation | Finding List → actions → evidence |
| **Customer report (this file)** | The customer: manager (3 min) + operator (15 min) | Whole-picture → why → coverage → do-this → re-measure |

Produce the customer report when the deliverable leaves for the customer. It **inherits every
rule** of reporting-conventions.md — DRAFT header, no invented numbers (Rule 3), UNKNOWN over
inference (Rule 2), cross-checked counts (Rule 4), no raw query text (Rule 10), remediation as
customer-run with blast radius (Rule 9), priority by blast radius (Rule 7), pre-verified links
(Rule 12), untrusted input (Rule 15). This file only changes **arrangement and presentation**,
never the rules.

---

## The evidence layer (別紙) — build it first

The customer report is only trustworthy if "which tables / which queries" is concrete. Produce
the detail bundle **before** writing the report, and make every number on the report trace to
it.

Run the relevant reference-file SQL read-only against the live target (Redshift MCP
`execute_query` preferred, `aws redshift-data execute-statement` fallback) and materialize the
results as per-topic CSVs under `detail/`. The set the report body typically refers to includes
`stale_stats.csv`, `deletion.csv`, `skew.csv`, `staging_tables.csv`, `small_insert.csv`,
`top_spill_queries.csv`, `datashare_errors.csv`, `spectrum.csv`, and `spill_totals.csv`. See
[signal-catalog.md](signal-catalog.md) for which measured signal maps to which of the 10
areas.

The report body shows a **top-N** per finding and points at the CSV for the full list. The full
lists are the 別紙; do not paste 50 rows onto a page.

**The area reference file still owns the rating** (per [signal-catalog.md](signal-catalog.md)).
The detail bundle supplies evidence and counts, not the GREEN/AMBER/RED verdict.

---

## Section structure (Part A–E)

Head the report with the DRAFT banner, then a metadata table (target, deployment shape,
data window + freshness, review date). Then:

### Part A — Whole picture

**A1. Health scorecard** — one table, all 10 areas. `report_to_html.py` auto-colors the rating
words, so a rating column *is* the heatmap. Keep one headline number per area.

```
| # | Area | Rating | Headline | Bucket |
|---|------|--------|----------|--------|
| 1 | Backup & DR | UNKNOWN | not in export | not assessed |
| 3 | Table design | AMBER | stats_off=100 on 22 tables | needs work |
| 4 | Query performance | AMBER | ~550 TB spill in window | needs work |
```

Follow the table with a one-line rating tally (`AMBER n / UNKNOWN n / GREEN n / RED n`) and the
**UNKNOWN-is-excluded** note (`assessed n of 10`). State plainly: **"no RED" is not "healthy"
when the RED-deciding facts are UNKNOWN.**

**A2. Executive summary** — three sentences of current state, then "top 3 actions now" with
their expected effect. This is the manager's stopping point.

### Part B — Why (the operator's section)

**B1. Causal chain.** `report_to_html.py` does **not** render mermaid, so express the chain as
an arrow line and/or a small table — not a diagram fence.

```
Stale statistics (22 tables) → mis-planned joins (broadcast/NLJoin) → disk spill
(~550 TB in window) → long-running queries (max 164 min) → BI latency + RPU waste
```

End with the **cut point**: the one upstream fix that breaks the chain. This single line is
often the most useful sentence in the report.

**B2. Top findings, one finding per subsection**, in blast-radius order (Rule 7). Fixed
template so every finding reads the same way:

```
#### Finding <area>.<n> — <title>   [RED|AMBER]

**Symptom:** one sentence.

<evidence table: top 5 rows from the matching detail CSV — real object names and values>

- **Cause:** why it happens.
- **Impact (quantified):** latency / RPU-hours / storage / risk — numbers only, traceable.
- **Fix:** the specific, runnable remediation. Full target list is in `detail/<file>.csv`.
- **Effort / benefit / priority**, and the blast radius of the fix (Rule 9).
```

Keep the evidence table to ~5 rows and to columns that fit one line (long free-text columns
like a spilled-query's table list belong in the CSV, not on the page — a wrapped column makes
the report look broken).

### Part C — Coverage

**C1. 10-area summary** — the scorecard table may be repeated here with the finding counts, or
folded into A1. The point is that all ten areas are visibly accounted for.

**C2. Could-not-determine (UNKNOWN).** A table: area | missing fact | how to obtain it next
time. This is the APEX differentiator — do not drop it. It tells the customer exactly where the
assessment is thin and how to close it.

```
| Area | Missing fact | How to obtain |
|------|--------------|---------------|
| Backup & DR | recovery points, cross-Region copy | list-recovery-points / list-snapshots |
| Monitoring | CloudWatch alarms, audit logging | CloudWatch / get-resource-policy |
```

### Part D — Do this

**D1. Priority × effort.** A 4-row table (or four short lists) — do-now (low effort / high
impact), plan (high effort / high impact), investigate, and needs-current-data-first — each
referencing finding IDs. Lets the operator sequence the work.

**D2. "Do first" commands.** Fenced code blocks the operator can copy, with the customer's real
targets filled in from the detail bundle: `ANALYZE <db>.<schema>.<table>;` for the stale tables,
the `get-workgroup` / `describe-*` read to confirm a setting, the spilling `query_id` list to
hand to `redshift-query-tuning`, the error-triage SQL. Each block notes lock/impact (Rule 9).
Never paste raw query text (Rule 10).

### Part E — How to proceed

**E1. Re-measure cycle** — implement → run 1–2 months → re-assess and compare. State that the
UNKNOWN areas will be collected next round to move to a full 10-area rating.

Close with the standard Gaps content (Rule 13): what could not be determined and what would
settle it. (Part C2 already carries most of this; do not contradict it.)

---

## Multi-target (fleet) layout — when one review covers 2+ targets

Use this when the engagement spans **more than one workgroup or cluster** under a single review
— a Serverless namespace with several workgroups, or a fleet of clusters — and the customer
wants one report, not N. It is an **extension of Part A**, not a replacement: keep Parts A–E and
add a per-target axis so the differences between targets are visible. This matters because
remediations often diverge across targets — raise base RPU on one, lower it on another, leave a
third alone — and a single blended narrative hides that. A review that flattens five workgroups
into one set of findings is the failure this layout exists to prevent.

When building the detail CSVs, tag every row with its target (workgroup name or cluster
identifier) so the fleet views below are built by **grouping the same detail bundle by
target** — no new data, no second pass.

### A0 — Per-target matrix (goes before A1)

One table: **rows = targets, columns = the dimensions that differ across the fleet.** Choose
columns from what the detail bundle shows actually varies (e.g. stats freshness, disk spill,
small-write pattern, Spectrum layout, datashare consumption, RPU/sizing). Cells are the
**rating word** (`report_to_html.py` auto-colors it) with a one-token measured headline.

```
| Target | base→max RPU / nodes | Stats | Spill | Small writes | Spectrum | Datashare |
|--------|----------------------|-------|-------|--------------|----------|-----------|
| wg-a   | 32→32                | GREEN | GREEN | GREEN        | GREEN    | GREEN     |
| wg-b   | 64→64                | GREEN | GREEN | RED 43,826/1-row | RED 93k micro-files | GREEN |
| wg-c   | 128→256              | RED 13 tbl 100% | RED ~290 TB | AMBER | AMBER | — |
```

Close the matrix with **one line per target naming its dominant issue** — the sentence that
tells the operator where to look first on that target.

**Rules for the matrix:**
- It is a **reading aid, not a new verdict.** Each cell's rating is the same
  GREEN/AMBER/RED/UNKNOWN owned by the area reference file, read off the detail bundle's rows
  for that target. Do **not** invent a per-target composite score or overall badge — that is the
  same "one number hides which property is broken" mistake the 0-100 ban exists to prevent.
- **Only columns that differ** belong here. A dimension identical across every target is prose
  in A2, not a column of repeated identical cells.
- Every cell traces to a value in the detail bundle (Rules 3/4). `—` means the dimension does
  not apply to that target (e.g. a pure consumer has no producer datashare) — distinct from
  UNKNOWN, which means it could not be read.

### A1 stays the fleet-wide 10-area scorecard

Part A1 is still the 10-area backbone, now read **across the fleet**: rate each area at the
worst state observed on any target, and name the driving target in the Headline column
(`RED — batch: 13 tables stats_off=100`). A0 shows the spread across targets; A1 shows the
10-area coverage. Keep both — they answer different questions ("which target?" vs "which
area?").

### Per-target cards (between Part A and Part B)

After the fleet scorecard, one compact card per target, ordered worst-first:

```
#### <target> — <one-line role / dominant read>

| metric | value |     ← the 2–4 numbers that define this target
|--------|-------|        (RPU base→max, storage, query volume, spill, error rate) — from the detail bundle

**Dominant symptom:** one or two sentences.

<top-N evidence table: ≤5 rows from the detail CSV filtered to this target —
 real object names, query_id, counts>
```

The card's evidence is the **top-N**; the full list stays in `detail/<file>.csv`. A finding
that spans targets is still **one finding** (Rule 6) — its evidence table carries a target
column rather than being split into per-target duplicates. The cards localize *where*; the
Finding List in Part B still owns the *what* and its ID.

### What does not change

- Parts B–E are unchanged. B2 findings still carry `<area>.<n>` IDs in blast-radius order; the
  per-target cards reference those IDs, they do not restate the verdict.
- UNKNOWN honesty (Part C2) is fleet-wide: a fact missing for the whole environment (backup,
  monitoring, encryption) is **one** UNKNOWN row, not repeated per target.
- Deployment-shape neutral: "target" is a cluster or a workgroup; the matrix columns adapt
  (nodes for provisioned, RPU for serverless).

---

## Rendering notes (what `report_to_html.py` supports)

- **Rating words are auto-colored** (`GREEN`/`AMBER`/`RED`/`UNKNOWN`, and `HIGH`/`MEDIUM`/`LOW`)
  outside code spans. Write the literal word in a table cell to get the color; do not hand-write
  HTML or color spans.
- **Tables, lists, fenced code, blockquotes, links** render. A `>` line containing `DRAFT`
  becomes the draft banner.
- **No diagram rendering** (no mermaid/graphviz). A fenced diagram shows as raw text — use the
  arrow-line / table form for the causal chain.
- Keep table columns narrow enough to avoid wrapping in a ~62rem page; push wide free-text to
  the 別紙 CSV.

## Discipline reminders specific to this layout

1. **UNKNOWN is a first-class tile in the scorecard**, never omitted to make the picture look
   greener. "No RED" ≠ healthy (Rule 2).
2. **Top-N on the page, full list in 別紙.** Every count on the page is cross-checked against
   the CSV it came from (Rule 4).
3. **Deployment-shape neutral.** The template is the same for provisioned and serverless; the
   *ratings* differ (e.g. serverless has no WLM queues, so area 5 is not RED for "no WLM" — see
   [workload-management.md](workload-management.md)). The scorecard's 10 areas are fixed.
4. **Customer-facing wording** follows [customer-wording.md](customer-wording.md).
5. **Identifiers**: this report is for the customer's own use; if it will be shared outside the
   account, mask per Rule 11 and say so.
6. **Fleet matrix ≠ per-target score.** For 2+ targets the per-target matrix is a per-dimension
   heatmap; never collapse a target's dimensions into one badge, and never rank targets by a
   composite (see Multi-target layout). One verdict per finding still holds — the area reference
   owns it; the matrix and cards only relocate the evidence by target.

## Output

```
redshift-operation-review-<target>-<YYYY-MM-DD>-<HHMM>-customer.md    # this layout
redshift-operation-review-<target>-<YYYY-MM-DD>-<HHMM>-customer.html  # via report_to_html.py
detail/                                                               # the 別紙 (CSV + summary)
```

The analyst report (reporting-conventions.md order) may be produced alongside for internal use;
both are generated from the same Finding List and detail bundle.
