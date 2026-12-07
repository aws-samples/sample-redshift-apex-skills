# Third-Party Notices

This repository currently contains **no third-party (vendored) components**.

The vendoring convention below is preserved for future use — if a third-party skill is
brought in later, follow it.

## Not vendored, and why

- **2026-08-20 to 2026-09-11** — Three meta / authoring skills were vendored:
  `skill-creator` (Anthropic, Apache-2.0), `steering-workflow-creator` (Amazon, MIT-0), and
  `update-docs` (Amazon, MIT-0). They were reached via
  [`aws-samples/sample-apex-skills`](https://github.com/aws-samples/sample-apex-skills).
- **2026-09-11** — All three were removed from this repo to keep the Redshift runtime tree
  focused. See
  [`docs/adr/0007-vendored-meta-skills.md`](docs/adr/0007-vendored-meta-skills.md) for the
  original vendoring decision and its supersession.

---

## How vendoring works here

These conventions stay in force if third-party content returns.

> **If you fork or redistribute this repo**, you are responsible for complying with each
> third-party component's license terms. Keep LICENSE files intact, provide attribution, and
> mark any modifications you make. We sync from upstream and do not modify third-party
> content. Apache 2.0 §4(b) requires prominent notices for any modifications.

| Rule | Why |
|---|---|
| First-party skills carry **no `license:` frontmatter key** | The repo LICENSE (MIT-0) governs them. A `license:` key is therefore the marker that a skill is vendored |
| Vendored skills keep their own `LICENSE` file where upstream ships one | Required by the upstream license |
| Every vendored skill has a `.vendor-sha` | Records the content hash of the upstream tree it was synced from, so drift is detectable |
| **Do not edit files under a vendored skill** | The next sync overwrites them. Change belongs upstream, or in a first-party skill that wraps it |
| Each vendored skill has a `misc/sync-<name>.sh` | Upstream is the source of truth; the script is the only sanctioned way to update |

Verify no vendored tree has been edited locally:

```bash
bash misc/verify-vendor.sh
```

With no vendored trees present, this reports zero skills to check.
