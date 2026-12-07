#!/usr/bin/env node
/**
 * redshift-apex — installer for Redshift APEX skills.
 *
 * Copies skills and steering into the target harness's directories.
 *
 * Deliberate constraints:
 *   - Node.js standard library only. No dependencies, so running it from a checkout needs
 *     nothing beyond Node 18.
 *   - rules/AGENTS.md is NEVER installed automatically. It belongs to the user's own
 *     workflow, and silently injecting project-level agent rules is not ours to do.
 *   - Existing files are backed up rather than clobbered, unless --force is passed.
 *   - --dry-run prints the plan and writes nothing.
 */

import {
  existsSync,
  mkdirSync,
  readdirSync,
  statSync,
  copyFileSync,
  renameSync,
  readFileSync,
} from "node:fs";
import { homedir, userInfo } from "node:os";
import { join, dirname, resolve, relative } from "node:path";
import { fileURLToPath } from "node:url";

const HERE = dirname(fileURLToPath(import.meta.url));
// bin/ -> installer/ -> misc/ -> repo root
const REPO_ROOT = resolve(HERE, "..", "..", "..");

// Destinations derive from a base directory rather than being baked in at module load, so --home can
// redirect them. Under WSL, homedir() is the Linux home, which the Windows Kiro and Claude Code
// desktop apps do not read -- see wslWindowsHome() below.
function harnessesFor(home) {
  return {
    "claude-code": {
      label: "Claude Code",
      skills: join(home, ".claude", "skills"),
      steering: null, // Claude Code uses commands/, not steering
      commands: join(home, ".claude", "commands", "apex"),
    },
    kiro: {
      label: "Kiro CLI",
      skills: join(home, ".kiro", "skills"),
      steering: join(home, ".kiro", "steering"),
      commands: null,
    },
    q: {
      label: "Amazon Q Developer CLI",
      skills: join(home, ".aws", "amazonq", "skills"),
      steering: null,
      commands: null,
    },
  };
}

// True when this Node process is running inside WSL.
function isWsl() {
  try {
    return readFileSync("/proc/version", "utf8").toLowerCase().includes("microsoft");
  } catch {
    return false; // No /proc/version means not Linux, so not WSL.
  }
}

// The Windows user profile as seen from WSL, or null.
//
// This exists because installing from WSL is a silent-failure trap: homedir() is /home/<user>, the
// files land there, the installer reports success, and the Windows IDE -- which reads
// C:\Users\<user>\.kiro -- sees none of it. The only symptom is that no skill ever fires.
//
// USERPROFILE is preferred when WSLENV forwarded it. Otherwise the Linux user name is tried, since
// it usually matches. Anything returned is confirmed to exist on disk.
function wslWindowsHome() {
  if (!isWsl()) return null;

  const candidates = [];
  if (process.env.USERPROFILE) {
    // C:\Users\name -> /mnt/c/Users/name
    const m = /^([A-Za-z]):[\\/](.*)$/.exec(process.env.USERPROFILE);
    if (m) candidates.push(`/mnt/${m[1].toLowerCase()}/${m[2].replace(/\\/g, "/")}`);
  }
  for (const name of [userInfo().username, process.env.USER, process.env.LOGNAME]) {
    if (name) candidates.push(`/mnt/c/Users/${name}`);
  }

  for (const c of candidates) {
    try {
      if (existsSync(c) && statSync(c).isDirectory()) return c;
    } catch {
      // Unreadable candidate; try the next.
    }
  }
  return null;
}

// Paths are relative to steering/ and may contain a subdirectory. An explicit allow-list rather
// than a glob: steering/workflows/ also holds repo-maintenance playbooks (new-skill.md) that must
// NOT land in a user's harness, because they describe contributing to this repo rather than
// assessing a warehouse.
const STEERING_FILES = ["redshift.md", "apex.md", join("workflows", "assessment.md")];

function usage(code = 0) {
  process.stdout.write(`
redshift-apex — install Redshift APEX skills

USAGE (from the repository root)
  node misc/installer/bin/cli.mjs <harness> [options]

HARNESS
  claude-code     ~/.claude/skills  + ~/.claude/commands/apex
  kiro            ~/.kiro/skills    + ~/.kiro/steering
  q               ~/.aws/amazonq/skills

OPTIONS
  --skills <a,b>  Install only the named skills (default: all)
  --home <dir>    Base directory for the install (default: your home directory).
                  Needed when running from WSL for a Windows desktop harness:
                    --home /mnt/c/Users/<you>
  --list          List available skills and exit
  --dry-run       Print the plan, write nothing
  --force         Overwrite without backing up
  -h, --help      This message

WSL
  Node under WSL reports the Linux home, so an install for the Windows Kiro IDE or
  Claude Code desktop app lands where those apps do not read. The installer warns
  when it detects this. Pass --home to target the Windows profile.

NOTES
  rules/AGENTS.md is NOT installed. It holds project-level guardrails that belong to your
  own workflow — add its contents to CLAUDE.md, AGENTS.md, or .kiro/steering/project.md
  yourself. See the repo README.

  The skills are designed to be read-only. That holds only when you assess with the IAM
  policy in misc/iam/README.md, connect as a non-superuser diagnostic database role, and
  have applied the PUBLIC CREATE revoke in section 4a of
  skills/redshift-recon/references/diagnostic-role.md in every database you assess;
  setting those up is your responsibility. Before assessing, grant SYS:MONITOR to the identity
  you will connect as, or workload findings will describe one user rather than the
  warehouse. See skills/redshift-recon/references/diagnostic-role.md

EXAMPLES
  node misc/installer/bin/cli.mjs kiro
  node misc/installer/bin/cli.mjs claude-code --skills redshift-recon,redshift-migration-check
  node misc/installer/bin/cli.mjs kiro --dry-run
`);
  process.exit(code);
}

function fail(msg) {
  process.stderr.write(`ERROR: ${msg}\n`);
  process.exit(1);
}

function listSkills() {
  const dir = join(REPO_ROOT, "skills");
  if (!existsSync(dir)) fail(`skills/ not found at ${dir}. Run from a repo checkout.`);
  return readdirSync(dir)
    .filter((n) => existsSync(join(dir, n, "SKILL.md")))
    .sort();
}

function copyTree(src, dest, plan, opts) {
  for (const entry of readdirSync(src)) {
    const s = join(src, entry);
    const d = join(dest, entry);
    if (statSync(s).isDirectory()) {
      plan.dirs.add(d);
      if (!opts.dryRun) mkdirSync(d, { recursive: true });
      copyTree(s, d, plan, opts);
    } else {
      if (existsSync(d) && !opts.force) {
        const backup = `${d}.bak-${Date.now()}`;
        plan.backups.push([d, backup]);
        if (!opts.dryRun) renameSync(d, backup);
      }
      plan.files.push(d);
      if (!opts.dryRun) copyFileSync(s, d);
    }
  }
}

function main() {
  const argv = process.argv.slice(2);
  if (argv.length === 0 || argv.includes("-h") || argv.includes("--help")) usage();

  if (argv.includes("--list")) {
    const skills = listSkills();
    process.stdout.write(`Available skills (${skills.length}):\n`);
    for (const s of skills) process.stdout.write(`  ${s}\n`);
    process.exit(0);
  }

  // --home takes a value, so its argument must not be mistaken for the harness name.
  const homeIdx = argv.indexOf("--home");
  let home = homedir();
  if (homeIdx !== -1) {
    const raw = argv[homeIdx + 1];
    if (!raw || raw.startsWith("-")) fail("--home needs a directory path.");
    if (!existsSync(raw)) fail(`--home path does not exist: ${raw}`);
    home = resolve(raw);
  }

  const HARNESSES = harnessesFor(home);
  // The value after --home is positionally a bare word, so it has to be excluded explicitly.
  // Guard on homeIdx !== -1: without it, homeIdx + 1 === 0 would drop argv[0], the harness name.
  const skipIdx = homeIdx === -1 ? -1 : homeIdx + 1;
  const positional = argv.filter((a, i) => !a.startsWith("-") && i !== skipIdx);
  const harnessKey = positional[0];
  if (!harnessKey) fail("a harness is required. See --help.");
  const harness = HARNESSES[harnessKey];
  if (!harness) {
    fail(`unknown harness '${harnessKey}'. Expected one of: ${Object.keys(HARNESSES).join(", ")}`);
  }

  const opts = {
    dryRun: argv.includes("--dry-run"),
    force: argv.includes("--force"),
  };

  // Installing from WSL into the Linux home is correct for a CLI harness running inside WSL, and
  // wrong for the Windows desktop app. The two cannot be told apart from here, so warn and let the
  // operator decide rather than silently redirecting.
  if (homeIdx === -1) {
    const winHome = wslWindowsHome();
    if (winHome) {
      const winTarget = harnessesFor(winHome)[harnessKey].skills;
      process.stderr.write(`
WARNING: running under WSL. Files will go to the LINUX home:
    ${harness.skills}

  A Windows user profile also exists:
    ${winHome}

  If your harness is the Windows desktop app (Kiro IDE, Claude Code on Windows), it reads
  ${winTarget} and will NOT see anything written above. Nothing will error --
  the skills simply never fire.

  For the Windows app, re-run with:
    node misc/installer/bin/cli.mjs ${harnessKey} --home "${winHome}"

  For a CLI harness running inside WSL, the path above is correct and this warning is expected.

`);
    }
  }

  const available = listSkills();
  let selected = available;
  const idx = argv.indexOf("--skills");
  if (idx !== -1) {
    const raw = argv[idx + 1];
    if (!raw) fail("--skills needs a comma-separated list.");
    selected = raw.split(",").map((s) => s.trim()).filter(Boolean);
    const unknown = selected.filter((s) => !available.includes(s));
    if (unknown.length) {
      fail(`unknown skill(s): ${unknown.join(", ")}\nRun with --list to see what is available.`);
    }
  }

  process.stdout.write(`\nRedshift APEX -> ${harness.label}\n`);
  if (opts.dryRun) process.stdout.write("DRY RUN — nothing will be written.\n");
  process.stdout.write("\n");

  const plan = { dirs: new Set(), files: [], backups: [] };

  // Skills
  if (!opts.dryRun) mkdirSync(harness.skills, { recursive: true });
  for (const name of selected) {
    const src = join(REPO_ROOT, "skills", name);
    const dest = join(harness.skills, name);
    plan.dirs.add(dest);
    if (!opts.dryRun) mkdirSync(dest, { recursive: true });
    copyTree(src, dest, plan, opts);
  }

  // Steering, where the harness has a place for it
  if (harness.steering) {
    if (!opts.dryRun) mkdirSync(harness.steering, { recursive: true });
    for (const f of STEERING_FILES) {
      const src = join(REPO_ROOT, "steering", f);
      if (!existsSync(src)) continue;
      const d = join(harness.steering, f);
      // f may carry a subdirectory (workflows/assessment.md); the parent has to exist first.
      if (!opts.dryRun) mkdirSync(dirname(d), { recursive: true });
      if (existsSync(d) && !opts.force) {
        const backup = `${d}.bak-${Date.now()}`;
        plan.backups.push([d, backup]);
        if (!opts.dryRun) renameSync(d, backup);
      }
      plan.files.push(d);
      if (!opts.dryRun) copyFileSync(src, d);
    }
  }

  // Slash commands, where the harness has them
  if (harness.commands) {
    const src = join(REPO_ROOT, "steering", "commands", "apex");
    if (existsSync(src)) {
      if (!opts.dryRun) mkdirSync(harness.commands, { recursive: true });
      plan.dirs.add(harness.commands);
      copyTree(src, harness.commands, plan, opts);
    }
  }

  // Destinations are printed, not just counts. A count alone cannot reveal that the files went to a
  // home the harness does not read, which is the WSL trap above.
  process.stdout.write(`  skills installed:  ${selected.length}\n`);
  process.stdout.write(`  files written:     ${plan.files.length}\n`);
  process.stdout.write(`  skills ->          ${harness.skills}\n`);
  if (harness.steering) process.stdout.write(`  steering ->        ${harness.steering}\n`);
  if (harness.commands) process.stdout.write(`  commands ->        ${harness.commands}\n`);
  if (plan.backups.length) {
    process.stdout.write(`  existing files backed up: ${plan.backups.length}\n`);
    for (const [orig, bak] of plan.backups.slice(0, 5)) {
      // Relative to the resolved base, not homedir(): with --home they differ, and homedir() would
      // render every path as ../../mnt/c/...
      process.stdout.write(`    ${relative(home, orig)} -> ${relative(home, bak)}\n`);
    }
    if (plan.backups.length > 5) {
      process.stdout.write(`    ... and ${plan.backups.length - 5} more\n`);
    }
  }

  process.stdout.write(`
Next:

  1. Grant SYS:MONITOR to the identity the assessment will connect as. Without it,
     SYS_* views return only that identity's own queries and every workload finding
     describes one user rather than the warehouse:

       GRANT ROLE sys:monitor TO "IAMR:<your-role>";

     A least-privilege diagnostic role is in
     skills/redshift-recon/references/diagnostic-role.md

  2. Verify placement without touching any environment:

       "How should I choose a distribution key for a fact table joining three dimensions?"

     redshift-best-practices should answer with decision rules and tradeoffs.

  3. Then point it at something real:

       "Run an operational review on cluster <id>"

  Optional: add rules/AGENTS.md to your project instructions. It is not installed
  automatically by design.
`);

  if (opts.dryRun) process.stdout.write("DRY RUN — nothing was written.\n");
}

main();
