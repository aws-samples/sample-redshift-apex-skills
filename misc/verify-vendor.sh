#!/usr/bin/env bash
# Verify vendored skills have not been edited locally, and that the vendoring
# conventions hold.
#
# Checks:
#   1. Every skill with a .vendor-sha has an entry in THIRD_PARTY_NOTICES.md
#   2. Every skill listed in THIRD_PARTY_NOTICES.md has a .vendor-sha
#   3. The recorded .vendor-sha matches the current content of the tree
#      -> a mismatch means the tree was edited locally, which the next sync will
#         silently overwrite
#   4. First-party skills carry NO `license:` frontmatter key
#      -> the repo LICENSE governs them; a license: key is the vendored marker
#
# Exit 0 clean, 1 otherwise. Safe for a per-PR CI gate.

set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

fail=0
NOTICES="THIRD_PARTY_NOTICES.md"

# Content hash of a skill tree, excluding the marker itself.
tree_sha() {
    ( cd "$1" && find . -type f ! -name '.vendor-sha' -exec sha256sum {} \; \
        | sed 's|\./||' | sort ) | sha256sum | cut -c1-64
}

echo "== vendored skills =="
VENDORED=()
for d in skills/*/; do
    name=$(basename "$d")
    [ -f "$d/.vendor-sha" ] || continue
    VENDORED+=("$name")

    recorded=$(tr -d '[:space:]' < "$d/.vendor-sha")
    current=$(tree_sha "$d")

    if [ -z "$recorded" ]; then
        echo "  FAIL     $name: .vendor-sha is empty"
        fail=1
    elif [ "$recorded" != "$current" ]; then
        echo "  FAIL     $name: tree does not match .vendor-sha — edited locally?"
        echo "           recorded $recorded"
        echo "           current  $current"
        echo "           Vendored trees must not be edited. Change upstream, or wrap it in a first-party skill."
        fail=1
    else
        printf "  ok       %-28s matches .vendor-sha\n" "$name"
    fi

    if [ ! -f "$NOTICES" ]; then
        echo "  FAIL     $NOTICES is missing"
        fail=1
    elif ! grep -q "^## $name\$" "$NOTICES"; then
        echo "  FAIL     $name has no '## $name' section in $NOTICES"
        fail=1
    fi
done

if [ "${#VENDORED[@]}" -eq 0 ]; then
    echo "  (none)"
fi

echo
echo "== notices without a vendored tree =="
if [ -f "$NOTICES" ]; then
    while IFS= read -r name; do
        case " ${VENDORED[*]:-} " in
            *" $name "*) ;;
            *)
                # Sections that are prose rather than a vendored component.
                case "$name" in
                    "How vendoring works here"|"Not vendored, and why") ;;
                    *)
                        echo "  FAIL     $NOTICES lists '$name' but skills/$name has no .vendor-sha"
                        fail=1 ;;
                esac ;;
        esac
    done < <(grep '^## ' "$NOTICES" | sed 's/^## //')
    [ "$fail" -eq 0 ] && echo "  ok       none"
fi

echo
echo "== first-party skills must not carry a license: key =="
for d in skills/*/; do
    name=$(basename "$d")
    [ -f "$d/SKILL.md" ] || continue
    [ -f "$d/.vendor-sha" ] && continue   # vendored, may legitimately carry one

    if tr -d '\r' < "$d/SKILL.md" | awk 'NR>1{ if ($0=="---") exit; print }' | grep -q '^license:'; then
        echo "  FAIL     $name is first-party but carries a 'license:' frontmatter key"
        echo "           The repo LICENSE governs first-party skills. license: is the vendored marker."
        fail=1
    else
        printf "  ok       %-28s no license: key\n" "$name"
    fi
done

echo
if [ "$fail" -eq 0 ]; then
    echo "PASS: vendoring conventions hold."
else
    echo "FAIL: fix the entries above."
fi
exit "$fail"
