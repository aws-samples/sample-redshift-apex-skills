# redshift-apex

Installer for [Redshift APEX Skills](../../README.md) — read-only Amazon Redshift assessment
skills that produce scored, evidence-backed reports.

Run it from a checkout of the repository, at the repository root:

```bash
node misc/installer/bin/cli.mjs kiro
node misc/installer/bin/cli.mjs claude-code
node misc/installer/bin/cli.mjs q
```

Node 18+. No dependencies.

## What it does

Copies `skills/` into the harness's skills directory, and `steering/redshift.md` +
`steering/apex.md` into its steering directory where one exists. For Claude Code it also links
the slash commands under `~/.claude/commands/apex`.

| Harness | Skills | Steering | Commands |
|---|---|---|---|
| `claude-code` | `~/.claude/skills` | — | `~/.claude/commands/apex` |
| `kiro` | `~/.kiro/skills` | `~/.kiro/steering` | — |
| `q` | `~/.aws/amazonq/skills` | — | — |

## Options

```
--skills <a,b>  Install only the named skills (default: all)
--list          List available skills and exit
--dry-run       Print the plan, write nothing
--force         Overwrite without backing up
```

Existing files are renamed to `<name>.bak-<timestamp>` rather than overwritten, unless `--force`.

## What it deliberately does not do

**`rules/AGENTS.md` is never installed.** It holds project-level guardrails — verification
habits, read-only boundaries, credential handling — that belong to your own workflow. Silently
injecting project-level agent rules is not the installer's call. Add its contents to
`CLAUDE.md`, `AGENTS.md`, or `.kiro/steering/project.md` yourself.

**It does not touch AWS.** No credentials are read, no API is called, nothing is configured. The
skills use your existing credential chain at run time.

**It does not grant anything in your database.** `SYS:MONITOR` and the diagnostic role are
persistent privilege changes, so they are surfaced for you to run — see
[`skills/redshift-recon/references/diagnostic-role.md`](../../skills/redshift-recon/references/diagnostic-role.md).

## After installing

1. **Grant `SYS:MONITOR`** to the identity the assessment will connect as. Without it, `SYS_*`
   views return only that identity's own queries, so every workload finding describes one user
   rather than the warehouse — and the output looks complete, which is what makes it dangerous.

   ```sql
   GRANT ROLE sys:monitor TO "IAMR:<your-role>";
   ```

2. **Verify placement** without touching an environment:

   > "How should I choose a distribution key for a fact table joining three dimensions?"

   `redshift-best-practices` should answer with decision rules and tradeoffs.

3. **Then assess something real:**

   > "Run an operational review on cluster `<id>`"

## License

MIT-0. See [LICENSE](LICENSE).
