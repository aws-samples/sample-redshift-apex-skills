#!/usr/bin/env bash
# Run every gate that .github/workflows/hygiene.yml runs, locally.
#
# Why this exists: CI only runs on push or pull request. There is no way to execute a GitHub
# Actions workflow from a checkout, so "the gates pass" was previously only verifiable by
# pushing. This mirrors the five jobs so the claim can be checked before the push.
#
# It is a MIRROR, not the workflow itself. Two consequences:
#
#   1. It can drift from hygiene.yml. The job list below is annotated with the workflow job
#      it corresponds to; if you add a job there, add it here.
#   2. Some steps cannot run identically. shellcheck may not be installed, and the installer
#      job writes to $HOME/.kiro. Those are reported as SKIP -- never as a pass.
#
# Exit codes:
#   0  every gate that ran passed
#   1  at least one gate FAILED
#   2  no gate failed, but at least one was SKIPPED and --strict was given
#
# A SKIP is not a pass. The summary says so, and --strict makes it non-zero for use in a
# pre-push hook.

set -uo pipefail   # not -e: a failing gate is data, and the remaining gates still run

STRICT="no"
INCLUDE_INSTALL="no"
INSTALL_CDK_DEPS="no"
ONLY=""

usage() {
    cat <<'EOF'
Usage: run-all-gates.sh [options]

Options:
  --strict            exit 2 if any gate was SKIPPED (for a pre-push hook)
  --include-install   run the real-install gate, which WRITES TO $HOME/.kiro
                      (omitted by default; --dry-run coverage still runs)
  --only <name>       run one gate: structure | vendoring | scripts | cdk | installer | regression
  --install-cdk-deps  let the cdk gate run `npm install` if node_modules is absent
                      (omitted by default -- it downloads aws-cdk-lib, which is large)
  -h, --help          this message

Mirrors the five jobs in .github/workflows/hygiene.yml. Read-only against AWS; no
credentials are used or required.
EOF
    exit 1
}

while [ $# -gt 0 ]; do
    case "$1" in
        --strict)           STRICT="yes"; shift ;;
        --include-install)  INCLUDE_INSTALL="yes"; shift ;;
        --install-cdk-deps) INSTALL_CDK_DEPS="yes"; shift ;;
        --only)             ONLY="${2:-}"; shift 2 ;;
        -h|--help)         usage ;;
        *) echo "Unknown argument: $1" >&2; usage ;;
    esac
done

# Run from the repo root regardless of where this was invoked from.
REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT" || exit 1

PASS=0
FAIL=0
SKIP=0
declare -a RESULTS=()

record() {
    # record <PASS|FAIL|SKIP> <gate> <note>
    local outcome="$1" gate="$2" note="${3:-}"
    case "$outcome" in
        PASS) PASS=$((PASS + 1)) ;;
        FAIL) FAIL=$((FAIL + 1)) ;;
        SKIP) SKIP=$((SKIP + 1)) ;;
    esac
    RESULTS+=("$(printf '%-4s %-34s %s' "$outcome" "$gate" "$note")")
}

want() {
    [ -z "$ONLY" ] || [ "$ONLY" = "$1" ]
}

CDK_DIR="examples/cdk-defect-lab/cdk"

hr() { printf '%s\n' "------------------------------------------------------------------"; }

echo "Redshift APEX -- local gate run"
echo "repo: $REPO_ROOT"
echo "mirrors: .github/workflows/hygiene.yml"
echo

# ---------------------------------------------------------------------------
# Job: structure  (references, frontmatter, evals coverage)
# ---------------------------------------------------------------------------
if want structure; then
    hr; echo "== structure: referenced files exist, no broken relative links =="
    if [ -f misc/check-references.sh ]; then
        if bash misc/check-references.sh; then
            record PASS "structure/check-references"
        else
            record FAIL "structure/check-references" "see output above"
        fi
    else
        record SKIP "structure/check-references" "misc/check-references.sh not found"
    fi

    hr; echo "== structure: frontmatter, description limits, evals coverage =="
    if [ -f misc/check-hygiene.sh ]; then
        if bash misc/check-hygiene.sh; then
            record PASS "structure/check-hygiene"
        else
            record FAIL "structure/check-hygiene" "see output above"
        fi
    else
        record SKIP "structure/check-hygiene" "misc/check-hygiene.sh not found"
    fi

    # ---------------------------------------------------------------------
    # Referenced aws CLI commands actually exist
    #
    # The hub and two SKILL.md files shipped a "list-clusters" operation on the redshift service
    # as the documented CLI fallback for discovering clusters. It does not exist -- the API is
    # DescribeClusters -- so the first step of every assessment hit "Invalid choice" and exit 252.
    # It survived review because an invented subcommand reads as plausible; the same file used the
    # correct form twenty lines later and nobody noticed the contradiction.
    #
    # Reading cannot catch this reliably. The CLI can: `aws <svc> <cmd> help` resolves the
    # subcommand through argparse without making an API call, so it is free and side-effect free
    # to verify every pair the docs mention.
    hr; echo "== structure: referenced aws CLI commands exist =="
    if [ ! -f misc/check-aws-cli-commands.sh ]; then
        record SKIP "structure/aws-cli-commands" "misc/check-aws-cli-commands.sh not found"
    elif ! command -v aws >/dev/null 2>&1; then
        echo "  aws CLI is not on PATH, so subcommand existence cannot be verified."
        echo "  This gate did NOT run. A documented command that does not exist would pass silently."
        # Wording note: these strings deliberately avoid the literal sequence
        # "aws <word> <word>", because check-aws-cli-commands.sh scans this file too and would
        # parse the prose as a command reference to verify.
        record SKIP "structure/aws-cli-commands" "CLI absent from PATH -- gate did not run"
    else
        if bash misc/check-aws-cli-commands.sh; then
            record PASS "structure/aws-cli-commands"
        else
            record FAIL "structure/aws-cli-commands" "a documented subcommand does not exist"
        fi
    fi
fi

# ---------------------------------------------------------------------------
# Job: vendoring  (vendored trees unmodified)
# ---------------------------------------------------------------------------
if want vendoring; then
    hr; echo "== vendoring: trees match .vendor-sha and are attributed =="
    if [ -f misc/verify-vendor.sh ]; then
        if bash misc/verify-vendor.sh; then
            record PASS "vendoring/verify-vendor"
        else
            record FAIL "vendoring/verify-vendor" "a vendored tree was edited locally"
        fi
    else
        record SKIP "vendoring/verify-vendor" "misc/verify-vendor.sh not found"
    fi
fi

# ---------------------------------------------------------------------------
# Job: scripts  (shell and JSON validity)
# ---------------------------------------------------------------------------
if want scripts; then
    hr; echo "== scripts: shell syntax (bash -n) =="
    # Same exclusions as CI: vendored trees are upstream's problem.
    sh_fail=0
    sh_count=0
    while IFS= read -r f; do
        sh_count=$((sh_count + 1))
        if bash -n "$f" 2>/dev/null; then
            echo "  ok   $f"
        else
            echo "  FAIL $f"
            bash -n "$f" 2>&1 | sed 's/^/       /'
            sh_fail=1
        fi
    done < <(find misc skills examples -name '*.sh' \
                -not -path '*/skill-creator/*' \
                -not -path '*/steering-workflow-creator/*' \
                -not -path '*/node_modules/*' \
                -not -path '*/cdk.out/*' 2>/dev/null | sort)

    if [ "$sh_count" -eq 0 ]; then
        record SKIP "scripts/bash -n" "no .sh files matched -- check the find paths"
    elif [ "$sh_fail" -eq 0 ]; then
        record PASS "scripts/bash -n" "$sh_count file(s)"
    else
        record FAIL "scripts/bash -n" "syntax error above"
    fi

    hr; echo "== scripts: shellcheck --severity=error =="
    if command -v shellcheck >/dev/null 2>&1; then
        # Pass find only the directories that exist. examples/ is not part of this
        # distribution, and find exits 1 on a missing start point; under pipefail that was
        # reported as a shellcheck FAIL even though shellcheck itself found nothing.
        # The file list is collected first so that zero matches is a SKIP, never a PASS.
        sc_dirs=()
        for d in misc skills examples; do
            if [ -d "$d" ]; then
                sc_dirs+=("$d")
            fi
        done
        sc_files=()
        if [ "${#sc_dirs[@]}" -gt 0 ]; then
            while IFS= read -r -d '' f; do
                sc_files+=("$f")
            done < <(find "${sc_dirs[@]}" -name '*.sh' \
                        -not -path '*/skill-creator/*' \
                        -not -path '*/steering-workflow-creator/*' \
                        -not -path '*/node_modules/*' \
                        -not -path '*/cdk.out/*' \
                        -print0)
        fi

        if [ "${#sc_files[@]}" -eq 0 ]; then
            record SKIP "scripts/shellcheck" "no .sh files matched -- check the find paths"
        elif shellcheck --severity=error "${sc_files[@]}"; then
            record PASS "scripts/shellcheck" "${#sc_files[@]} file(s)"
        else
            record FAIL "scripts/shellcheck" "see output above"
        fi
    else
        echo "  shellcheck is not installed."
        echo "  CI installs it via apt. Locally: apt-get install shellcheck, brew install shellcheck,"
        echo "  or on Windows use the WSL package. This gate did NOT run."
        record SKIP "scripts/shellcheck" "shellcheck not on PATH -- gate did not run"
    fi

    hr; echo "== scripts: JSON validity =="
    if command -v node >/dev/null 2>&1; then
        json_fail=0
        json_count=0
        while IFS= read -r f; do
            json_count=$((json_count + 1))
            if node -e "JSON.parse(require('fs').readFileSync(process.argv[1],'utf8'))" "$f" 2>/dev/null; then
                echo "  ok   $f"
            else
                echo "  FAIL $f"
                node -e "JSON.parse(require('fs').readFileSync(process.argv[1],'utf8'))" "$f" 2>&1 \
                    | sed 's/^/       /' | head -3
                json_fail=1
            fi
        done < <(find misc/evals misc/installer examples -name '*.json' \
                    -not -path '*/node_modules/*' -not -path '*/cdk.out/*' 2>/dev/null | sort)

        if [ "$json_count" -eq 0 ]; then
            record SKIP "scripts/json" "no .json files matched"
        elif [ "$json_fail" -eq 0 ]; then
            record PASS "scripts/json" "$json_count file(s)"
        else
            record FAIL "scripts/json" "invalid JSON above"
        fi
    else
        record SKIP "scripts/json" "node not on PATH -- gate did not run"
    fi

    # ---------------------------------------------------------------------
    # SQL splitter safety
    #
    # The labs submit .sql files through examples/lib/run-sql-file.sh, which joins each
    # statement's lines onto ONE line before submitting. Two things can silently corrupt a
    # statement in the process, and both have happened:
    #
    #   - a surviving `--` comment, which then swallows the rest of the statement. Redshift
    #     reports `syntax error at end of input` at a position unrelated to the cause.
    #   - unbalanced single quotes, meaning a `;` inside a string literal split a statement.
    #
    # Both are free to detect offline, and finding them here rather than mid-load matters:
    # a load runs against a cluster that is already billing.
    hr; echo "== scripts: SQL splitter safety =="
    if [ -f examples/lib/check-sql-split.sh ]; then
        if bash examples/lib/check-sql-split.sh; then
            record PASS "scripts/sql-split"
        else
            record FAIL "scripts/sql-split" "a statement would be corrupted on submission"
        fi
    else
        record SKIP "scripts/sql-split" "examples/lib/check-sql-split.sh not found"
    fi
fi

# ---------------------------------------------------------------------------
# Job: cdk  (the CDK lab typechecks)
#
# The CDK lab is the only TypeScript in the repo. Without this, a wrong L1 property name
# would only surface when someone tried to deploy -- after a bootstrap and a wait.
# ---------------------------------------------------------------------------
if want cdk; then
    hr; echo "== cdk: tsc --noEmit on the CDK defect lab =="
    if [ ! -d "$CDK_DIR" ]; then
        record SKIP "cdk/tsc" "$CDK_DIR not present"
    elif ! command -v npx >/dev/null 2>&1; then
        record SKIP "cdk/tsc" "npx not on PATH -- gate did not run"
    elif [ ! -d "$CDK_DIR/node_modules" ] && [ "$INSTALL_CDK_DEPS" != "yes" ]; then
        echo "  node_modules is absent and --install-cdk-deps was not given."
        echo "  Installing aws-cdk-lib is a large download, so this is opt-in locally."
        echo "  CI always installs. This gate did NOT run."
        record SKIP "cdk/tsc" "needs --install-cdk-deps (large npm install)"
    else
        if [ ! -d "$CDK_DIR/node_modules" ]; then
            echo "  installing dependencies (--install-cdk-deps given)"
            (cd "$CDK_DIR" && npm install --no-audit --no-fund --silent) \
                || { record FAIL "cdk/tsc" "npm install failed"; INSTALL_CDK_DEPS="failed"; }
        fi
        if [ "$INSTALL_CDK_DEPS" != "failed" ]; then
            # Run the tools as `node <entry.js>`. Not npx: it puts its cache directory ahead of
            # ./node_modules for subprocesses, and --no-install does not stop it -- which is how
            # a wrong ts-node/typescript pair got picked up and reported as an unrelated CDK
            # failure. Not node_modules/.bin either: those are symlinks with an execute bit, and
            # neither is reliable on a Windows drive mounted into WSL.
            if (cd "$CDK_DIR" && node node_modules/typescript/bin/tsc --noEmit); then
                record PASS "cdk/tsc"
            else
                record FAIL "cdk/tsc" "type errors above"
            fi

            hr; echo "== cdk: planted defects are still present =="
            echo "  Synthesises the stack and asserts every defect is in the template, and"
            echo "  that no safety invariant regressed. A lab whose defects were quietly"
            echo "  'fixed' stops testing anything, and nothing else would surface that."
            if (cd "$CDK_DIR" && node node_modules/ts-node/dist/bin.js test/assert-defects.ts); then
                record PASS "cdk/assert-defects"
            else
                record FAIL "cdk/assert-defects" "a defect went missing, or a safety invariant regressed"
            fi
        fi
    fi
fi

# ---------------------------------------------------------------------------
# Job: installer  (installer runs)
# ---------------------------------------------------------------------------
if want installer; then
    hr; echo "== installer: --help and --list =="
    if ! command -v node >/dev/null 2>&1; then
        record SKIP "installer/*" "node not on PATH -- gates did not run"
    elif [ ! -f misc/installer/bin/cli.mjs ]; then
        record SKIP "installer/*" "misc/installer/bin/cli.mjs not found"
    else
        if node misc/installer/bin/cli.mjs --help >/dev/null && \
           node misc/installer/bin/cli.mjs --list; then
            record PASS "installer/help+list"
        else
            record FAIL "installer/help+list" "see output above"
        fi

        hr; echo "== installer: --dry-run writes nothing =="
        # Same assertion as CI: count files under $HOME/.kiro before and after.
        before=$(find "$HOME" -path "$HOME/.kiro/*" 2>/dev/null | wc -l)
        node misc/installer/bin/cli.mjs kiro --dry-run >/dev/null 2>&1
        dry_rc=$?
        after=$(find "$HOME" -path "$HOME/.kiro/*" 2>/dev/null | wc -l)
        if [ "$dry_rc" -ne 0 ]; then
            record FAIL "installer/dry-run" "exited $dry_rc"
        elif [ "$before" -ne "$after" ]; then
            record FAIL "installer/dry-run" "created files ($before -> $after)"
        else
            record PASS "installer/dry-run" "wrote nothing ($before files unchanged)"
        fi

        hr; echo "== installer: real install =="
        if [ "$INCLUDE_INSTALL" = "yes" ]; then
            if node misc/installer/bin/cli.mjs kiro >/dev/null 2>&1; then
                ok=1
                [ -f "$HOME/.kiro/skills/redshift-recon/SKILL.md" ] || {
                    echo "  FAIL: skills not installed"; ok=0; }
                [ -f "$HOME/.kiro/steering/redshift.md" ] || {
                    echo "  FAIL: steering not installed"; ok=0; }
                # Project-level agent rules must never be injected into the user's config.
                if find "$HOME/.kiro" -name 'AGENTS.md' 2>/dev/null | grep -q .; then
                    echo "  FAIL: rules/AGENTS.md was installed; it must never be"
                    ok=0
                fi
                if [ "$ok" -eq 1 ]; then
                    record PASS "installer/real-install" "AGENTS.md correctly absent"
                else
                    record FAIL "installer/real-install" "see output above"
                fi
            else
                record FAIL "installer/real-install" "install command failed"
            fi
        else
            echo "  Not run. This gate WRITES TO \$HOME/.kiro, which is your live agent config."
            echo "  Pass --include-install to run it."
            record SKIP "installer/real-install" "needs --include-install (writes to \$HOME/.kiro)"
        fi
    fi
fi

# ---------------------------------------------------------------------------
# Job: regression  (baseline presence and eval-set hash freshness)
# ---------------------------------------------------------------------------
if want regression; then
    hr; echo "== regression: baselines present, eval-set hashes match =="
    if ! command -v node >/dev/null 2>&1; then
        record SKIP "regression/baselines" "node not on PATH -- gate did not run"
    elif ! command -v sha256sum >/dev/null 2>&1; then
        record SKIP "regression/baselines" "sha256sum not on PATH -- gate did not run"
    else
        reg_fail=0
        for d in skills/*/; do
            skill=$(basename "$d")
            # Vendored skills: upstream owns their evals.
            [ -f "$d/.vendor-sha" ] && { echo "  skip $skill (vendored)"; continue; }

            b="misc/evals/$skill/baselines/baseline.json"
            if [ ! -f "$b" ]; then
                echo "  MISSING baseline: $b"
                echo "    A skill with evals and no frozen baseline cannot be regression-tested."
                reg_fail=1
                continue
            fi

            for set in evals triggering; do
                f="misc/evals/$skill/$set.json"
                [ -f "$f" ] || continue
                key="${set}_set_hash"
                [ "$set" = "evals" ] && key="eval_set_hash"
                recorded=$(node -e "console.log(JSON.parse(require('fs').readFileSync('$b','utf8')).$key || '')" 2>/dev/null)
                current=$(sha256sum "$f" | cut -c1-64)
                if [ -n "$recorded" ] && [ "$recorded" != "$current" ]; then
                    echo "  STALE $skill $set.json changed since the baseline was frozen"
                    echo "    Comparison would be silently invalid. Re-freeze the baseline."
                    reg_fail=1
                fi
            done

            status=$(node -e "console.log(JSON.parse(require('fs').readFileSync('$b','utf8')).status || '')" 2>/dev/null)
            echo "  ok   $skill  status=$status"
        done

        if [ "$reg_fail" -eq 0 ]; then
            record PASS "regression/baselines"
        else
            record FAIL "regression/baselines" "see output above"
        fi
    fi

    hr; echo "== regression: scored eval run =="
    echo "  Not runnable here, and not runnable in CI either."
    echo "  The scored harness needs a model endpoint, and every baseline is status=NOT_MEASURED,"
    echo "  so there is nothing to compare against. The CI job is gated behind"
    echo "  vars.APEX_RUN_SCORED_EVALS and exits 1 on purpose, so enabling the flag cannot"
    echo "  read as green while the harness is absent."
    record SKIP "regression/scored-evals" "no harness and no measured baseline -- by design"
fi

# ---------------------------------------------------------------------------
# Summary
# ---------------------------------------------------------------------------
hr
echo "== Summary =="
echo

# Guard the array expansion: with `set -u`, expanding an empty array errors on older bash.
# This is reachable via --only with a name that matches no gate.
if [ "${#RESULTS[@]}" -eq 0 ]; then
    echo "  No gate ran."
    if [ -n "$ONLY" ]; then
        echo "  --only '$ONLY' matched nothing. Valid names:"
        echo "    structure | vendoring | scripts | cdk | installer | regression"
    fi
    echo
    echo "RESULT: FAIL -- nothing was verified, which is not the same as passing."
    exit 1
fi

for line in "${RESULTS[@]}"; do
    echo "  $line"
done
echo
printf '  %d passed, %d failed, %d skipped\n' "$PASS" "$FAIL" "$SKIP"
echo

if [ "$FAIL" -gt 0 ]; then
    echo "RESULT: FAIL -- $FAIL gate(s) failed. Fix them before pushing."
    exit 1
fi

if [ "$SKIP" -gt 0 ]; then
    cat <<'EOF'
RESULT: PASS, with skips.

A SKIP is not a pass. Every gate above marked SKIP did not execute, so this run is NOT
equivalent to a green CI run. The usual causes are shellcheck missing locally and the
real-install gate needing --include-install.

Run with --strict to make skips a non-zero exit, which is what you want in a pre-push hook.
EOF
    [ "$STRICT" = "yes" ] && exit 2
    exit 0
fi

echo "RESULT: PASS -- every gate ran and passed."
echo
echo "This still is not proof that CI is green. CI runs on ubuntu-latest with a clean"
echo "checkout; a local run sees your working tree, including untracked files. Push to"
echo "confirm."
exit 0
