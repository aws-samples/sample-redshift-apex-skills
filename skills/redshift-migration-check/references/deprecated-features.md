# Area: Deprecated features

## What this area settles

**What the workload uses that has an announced end date, independent of this migration.** This
is the SCORING HOME for anything with a published deadline. The distinction matters: a
deprecated feature is a deadline the customer owns whether or not they migrate, so it belongs in
the report even when it does not block the move.

Deduction cap: 10 — deliberately small. These are real and they are almost never blocking.

Needs SQL: **yes** for usage detection. Tier required: `SYS_*` suffices for most checks.

## Detection

### Step 1 — Python UDFs

**Amazon Redshift will no longer support Python UDFs after June 30, 2026, with enforcement in
phases.** This notice appears as a banner across the Redshift Management Guide, so it is not
obscure — but it is easy to miss in an assessment that only looks at cluster configuration.

The language name is **`plpythonu`**. The
[CREATE FUNCTION syntax](https://docs.aws.amazon.com/redshift/latest/dg/r_CREATE_FUNCTION.html) is
explicit: `$$ LANGUAGE { plpythonu | sql }`. Those are the only two values a UDF can carry.

```sql
SELECT n.nspname AS schema_name,
       p.proname AS function_name,
       l.lanname AS language
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
JOIN pg_language  l ON l.oid = p.prolang
WHERE l.lanname = 'plpythonu'
  AND n.nspname NOT IN ('pg_catalog', 'information_schema');
```

**Match `plpythonu` exactly. Do not pattern-match on "python" or "pl".** Two adjacent languages are
**not** affected by this deadline, and catching either turns a clean assessment into a false blocker:

| `lanname` | What it is | Ends June 30, 2026? |
|---|---|---|
| `plpythonu` | Python UDF | **Yes** |
| `sql` | SQL UDF | No |
| `plpgsql` | Stored procedure language | **No** — unrelated to this deadline |

`plpgsql` is the one that gets swept up by a loose `ILIKE '%pl%'` predicate. A customer told their
stored procedures are being discontinued will lose confidence in the whole report.

Join `pg_language` rather than using a subquery on `oid`, so the output records which language was
matched. A finding that cannot show its evidence is not checkable.

This uses standard PostgreSQL catalog tables, so it works on **all three tiers** including
`sys-strict`. Zero rows here is a real zero, provided the schema filter did not exclude the
relevant schema.

A complementary signal, if `SYS_UDF_LOG` or `SYS_LUDF_DETAIL` is populated, is actual invocation
in the observation window. Absence of invocations is not absence of definitions — a quarterly
job will not show up in 30 days.

Scoring: the end date is inside 12 months as of this writing, so **5 points**. Enforcement in
phases means the practical impact may arrive before the date. Say so; do not soften it.

The migration itself does not remove Python UDFs, so this is not hard blocker #4 — the
capability exists on the target too, for now. Score it, do not cap.

### Step 2 — the source node family

DC2 and DS2 are the reason most of these assessments happen, so state their status plainly
rather than implying it.

- **Resize to legacy node types is blocked by AWS.** Attempting to resize from an RG or RA3
  cluster to DC2 produces a validation warning and the operation will not complete. The stated
  purpose is to prevent customers moving onto a node type that is deprecated or soon to be
  deprecated. That is `target-validity.md`'s call as hard blocker #2 — cite it here, do not
  re-score it.
- A DC2 or DS2 **source** is not itself a deduction in this area. It is the premise of the
  assessment. Scoring the source family here would double-count against the whole exercise.

**DC2 and DS2 have different documented statuses, and reporting them together loses the
distinction:**

| Family | Documented status | What to report |
|---|---|---|
| **DS2** | **No longer available.** The Node type details section states plainly that dense storage (DS2) node types are no longer available, and DS2 does not appear in the specification tables at all | An existing DS2 cluster is running on a family you can no longer provision. No replacement DS2 capacity is obtainable. **HIGH urgency**, and the customer may not know |
| **DC2** | **Still available.** `dc2.large` and `dc2.8xlarge` are both present in the current specification tables with full specs and node ranges | Available today. Report the direction of travel, not an expiry |

Source: [Amazon Redshift provisioned
clusters](https://docs.aws.amazon.com/redshift/latest/mgmt/working-with-clusters.html), Node type
details.

**No formal end-of-life *date* is published for either family.** "No longer available" is a
provisioning statement, not a shutdown date. So:

- **Do not assert a date for either.** Not for DS2, despite its unavailability, and not for DC2.
- **Do report the asymmetry.** DS2 unavailability is a concrete, citable constraint that belongs in
  the report; DC2 gets the direction of travel — AWS blocks resizes *to* legacy node types, and the
  RG upgrade guides target DC2 and RA3 sources.
- **Mark the date UNKNOWN** and say what would settle it: an AWS announcement, not an inference from
  the documentation.

The DS2 row also carries forward: because the family is no longer available, several DS2-specific
questions cannot be settled from documentation at all — see the DS2 notes in
[`resize-path.md`](resize-path.md) and [`target-validity.md`](target-validity.md), both of which
resolve to UNKNOWN and defer to `describe-node-configuration-options` against the live cluster.

### Step 3 — other announced deprecations

Check the current
[Amazon Redshift document history](https://docs.aws.amazon.com/redshift/latest/mgmt/document-history.html)
and the Management Guide banner at assessment time rather than trusting this file's list. This
area goes stale by construction: a deprecation announced after this file was written will not
be in it.

State in the report which sources you checked and on what date. An assessment that says "no
deprecated features in use" without naming what it looked for is not auditable.

## Scoring

**Counting unit: each distinct deprecated feature in use.** Not per object, not per query.
Twelve Python UDFs are one item. Deduction cap: 10.

| Condition | Deduction |
|---|---|
| End date within 12 months | 5 |
| End date beyond 12 months | 2 |
| Announced deprecation with no date published | 2, and say the date is unpublished |

**Deprecated features with a distant end date are not hard blockers.** They are real, they are
scored, they do not cap the score. This is stated explicitly in
[`report-generation.md`](report-generation.md) under "Not hard blockers".

## Edge cases

- **Usage detection returned zero rows and you could not validate the query.** UNKNOWN, not
  "none in use". This area is unusually prone to a false clean bill of health because the
  queries are catalogue introspection and a wrong predicate returns zero rows rather than an
  error.
- **Multi-AZ source.** `SVV_` is unavailable, and so is `STL_`/`STV_`/`SVL_`/`SVCS_`. Catalogue
  tables in `pg_catalog` remain reachable, but `pg_catalog` is incomplete on Redshift compared
  with PostgreSQL — verify any predicate you write against it.
- **The feature is deprecated on the source but the target does not support it at all.** Then it
  is a capability gap, and [`feature-compatibility.md`](feature-compatibility.md) is the scoring
  home. Pick one. Do not score in both.
- **Superuser visibility.** Some catalogue views show only objects the caller can see. A
  non-superuser assessment can undercount. Note the connected identity's privilege level in the
  Gaps section.

## Findings output

| # | Category | Finding | Counting Unit | Severity | Pts | Rule Applied |
|---|---|---|---|---|---|---|
| 1 | Deprecated features | Python UDFs in use; support ends 2026-06-30 with phased enforcement | feature | HIGH | 5 | `end_date_within_12_months` |
| 2 | Deprecated features | Source is DC2; resize *to* legacy node types is blocked by AWS, no published EOL date found | feature | LOW | 2 | announced, date unpublished |

## Reference links

- [Resizing a cluster](https://docs.aws.amazon.com/redshift/latest/mgmt/resizing-cluster.html) — carries the Python UDF end-of-support banner (June 30, 2026, enforced in phases); documents that resize to legacy node types is not supported, to prevent moves onto deprecated types
- [Considerations when using Amazon Redshift Serverless](https://docs.aws.amazon.com/redshift/latest/mgmt/serverless-usage-considerations.html) — same Python UDF banner, confirming it applies to serverless as well as provisioned
- [Upgrade Amazon Redshift DC2 clusters to the new Amazon Redshift RG](https://aws.amazon.com/blogs/big-data/upgrade-amazon-redshift-dc2-clusters-to-the-new-amazon-redshift-rg/) — DC2 to RG node mapping guidance, indicating the intended direction of travel off DC2
- [Modernize Amazon Redshift: RA3 to RG Migration best practices](https://aws.amazon.com/blogs/big-data/modernize-amazon-redshift-ra3-to-rg-migration-best-practices/) — RA3 to RG mapping and resize behaviour comparison
