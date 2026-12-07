---
name: redshift
description: Redshift APEX hub. Detects what you want to do with a Redshift environment and routes to the right skill or workflow.
# This file is a Claude Code slash command, installed to ~/.claude/commands/apex/. Claude Code
# ignores `inclusion`; it is declared because a Kiro steering file with no `inclusion` key defaults
# to `always`. Without this line, bulk-copying steering/ into a .kiro/steering/ tree would load this
# alongside steering/redshift.md and inject the routing table twice.
inclusion: manual
---

# /apex:redshift

Route a Redshift request to the skill or workflow that owns it.

Execution context: @steering/redshift.md

## What this does

1. Establishes whether the target is a **provisioned cluster** or a **serverless workgroup**
   — this gates everything downstream.
2. Detects intent and names the route with its rationale.
3. Hands off, stating what the route needs as input.

## Available routes

| Ask | Route |
|---|---|
| "What are we running?" | `redshift-recon` |
| "Why is this query slow?" | `redshift-query-tuning` |
| "Audit our setup" | `redshift-operation-review` |
| "How much are we wasting?" | `redshift-cost-intelligence` |
| "Can we move to RA3 / Serverless?" | `redshift-migration-check` |
| "Harden this for an audit" | `redshift-security` |
| "How should I design this?" | `redshift-best-practices` |

## Access model

**Read-only by design.** Every route is designed to read the environment and report, not to
change it. That is guaranteed only when the assessing identity uses the IAM policy in
`misc/iam/README.md`, connects as the non-superuser diagnostic role in
`skills/redshift-recon/references/diagnostic-role.md`, and the `PUBLIC` write defaults have been
revoked as that file's section 4a describes. With broader credentials, such as a database
superuser, nothing stops a write. Remediation is surfaced as commands for you to run, with the
blast radius stated.
