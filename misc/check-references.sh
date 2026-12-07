#!/usr/bin/env bash
# Verify that every references/<file>.md a SKILL.md points at actually exists,
# and that relative markdown links in steering, rules, and README resolve.
#
# Exit 0 = clean, exit 1 = something is missing.
#
# A SKILL.md that tells the agent to read a file which is absent does not fail
# loudly at runtime -- the agent proceeds and fills the gap with invention.
# That is the failure this check exists to prevent.

set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

fail=0

echo "== referenced files under skills/*/references/ =="
for skill_dir in skills/*/; do
    skill=$(basename "$skill_dir")
    [ -f "$skill_dir/SKILL.md" ] || continue

    # Collect every references/<name>.md mentioned anywhere in the skill.
    #
    # Capture any leading path so that a cross-skill link such as
    # ../redshift-operation-review/references/doc-urls.md is NOT mistaken for a
    # reference this skill is expected to own. Only bare references/<name>.md counts;
    # cross-skill links are validated by the relative-link pass further down.
    referenced=$(grep -rohE "[A-Za-z0-9._/-]*references/[A-Za-z0-9._-]+\.md" "$skill_dir" 2>/dev/null \
        | grep -E "^references/[A-Za-z0-9._-]+\.md$" \
        | sort -u)

    missing=0
    for ref in $referenced; do
        if [ ! -f "$skill_dir/$ref" ]; then
            echo "  MISSING  $skill/$ref"
            missing=$((missing + 1))
            fail=1
        fi
    done

    have=$(find "$skill_dir/references" -name '*.md' 2>/dev/null | wc -l | tr -d ' ')
    want=$(echo "$referenced" | grep -c . || true)

    # The reverse direction: a reference nothing points at is dead weight the agent will
    # never read. Warn rather than fail — a file can legitimately be reached only through
    # another reference, or be cited from a sibling skill by relative path.
    orphans=0
    if [ -d "$skill_dir/references" ]; then
        while IFS= read -r refpath; do
            refname=$(basename "$refpath")
            # Searched repo-wide, because sibling skills cite shared references by relative path.
            if ! grep -rqF "$refname" --include='*.md' skills steering rules 2>/dev/null; then
                echo "  ORPHAN   $skill/references/$refname — nothing references it"
                orphans=$((orphans + 1))
            fi
        done < <(find "$skill_dir/references" -name '*.md' 2>/dev/null)
    fi

    if [ "$missing" -eq 0 ]; then
        if [ "$orphans" -eq 0 ]; then
            printf "  ok       %-28s %s referenced, %s present\n" "$skill" "$want" "$have"
        else
            printf "  warn     %-28s %s referenced, %s present, %s orphaned\n" "$skill" "$want" "$have" "$orphans"
        fi
    fi
done

echo
echo "== relative markdown links across the repo =="
rm -f /tmp/.apex_link_fail

# Vendored skills are excluded: their content is upstream's and must not be edited here
# (see THIRD_PARTY_NOTICES.md). Their links often point at upstream-only files or contain
# placeholders like ../<hub>.md. misc/verify-vendor.sh checks those trees instead.
VENDORED_PRUNE=()
for vd in skills/*/; do
    [ -f "$vd/.vendor-sha" ] && VENDORED_PRUNE+=(-not -path "./${vd}*")
done

# Check every remaining markdown file. Anchors, mailto, and absolute URLs are skipped.
#
# node_modules and cdk.out are excluded, and this is not optional. The CDK lab under
# examples/cdk-defect-lab/ installs aws-cdk-lib locally, which brings thousands of markdown
# files with relative links that resolve inside their own packages. Without this exclusion the
# check goes from slow to unusable and reports BROKEN links that are not ours to fix.
find . -name '*.md' \
    -not -path './.git/*' \
    -not -path '*/node_modules/*' \
    -not -path '*/cdk.out/*' \
    "${VENDORED_PRUNE[@]}" 2>/dev/null | sort | while IFS= read -r f; do
    dir=$(dirname "$f")
    grep -oh '](\([^)]*\))' "$f" 2>/dev/null \
        | sed 's/^](//; s/)$//' \
        | grep -v '^http' \
        | grep -v '^#' \
        | grep -v '^mailto:' \
        | sed 's/#.*$//' \
        | grep -v '^$' \
        | sort -u \
        | while IFS= read -r target; do
            if [ ! -e "$dir/$target" ]; then
                echo "  BROKEN   $f -> $target"
                touch /tmp/.apex_link_fail
            fi
        done
done

if [ -f /tmp/.apex_link_fail ]; then
    rm -f /tmp/.apex_link_fail
    fail=1
else
    echo "  ok       no broken relative links"
fi

echo
if [ "$fail" -eq 0 ]; then
    echo "PASS: every referenced file exists and every relative link resolves."
else
    echo "FAIL: fix the entries above. A SKILL.md must not reference a file that does not exist."
fi
exit "$fail"
