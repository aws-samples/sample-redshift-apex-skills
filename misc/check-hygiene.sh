#!/usr/bin/env bash
# Structural hygiene checks for Redshift APEX skills.
# Safe for a per-PR CI gate: read-only, no network, no AWS calls.
#
# Checks:
#   1. SKILL.md frontmatter uses only permitted top-level keys
#   2. description is present and within 1024 characters
#   3. no duplicate frontmatter keys, no YAML anchors
#   4. frontmatter values are parseable YAML, not just well-shaped
#   4a. allowed-tools pre-approves only file reads (Read, Grep, Glob); no Bash(...) rule
#   5. every referenced references/*.md exists (delegates to check-references.sh)
#   6. every skill has an evals directory
#   7. triggering.json has at least 8 positives and 8 negatives
#
# Exit 0 = clean, exit 1 = at least one check failed.

set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

fail=0
PERMITTED="name description license metadata allowed-tools"

echo "== frontmatter =="
for skill_dir in skills/*/; do
    skill=$(basename "$skill_dir")
    f="$skill_dir/SKILL.md"
    [ -f "$f" ] || { echo "  FAIL     $skill has no SKILL.md"; fail=1; continue; }

    # Strip CR so the checks work on files authored on Windows (CRLF line endings).
    if [ "$(head -1 "$f" | tr -d '\r')" != "---" ]; then
        echo "  FAIL     $skill: SKILL.md does not open with '---'"
        fail=1
        continue
    fi

    fm=$(tr -d '\r' < "$f" | awk 'NR>1{ if ($0=="---") exit; print }')

    # YAML anchors and aliases are rejected outright.
    if echo "$fm" | grep -qE '(^|[[:space:]])[&*][A-Za-z0-9_]'; then
        echo "  FAIL     $skill: frontmatter contains a YAML anchor or alias"
        fail=1
    fi

    keys=$(echo "$fm" | grep -oE '^[A-Za-z0-9_-]+:' | sed 's/:$//')

    # Duplicate keys.
    dupes=$(echo "$keys" | sort | uniq -d)
    if [ -n "$dupes" ]; then
        echo "  FAIL     $skill: duplicate frontmatter key(s): $(echo "$dupes" | tr '\n' ' ')"
        fail=1
    fi

    # Unpermitted keys.
    for k in $keys; do
        case " $PERMITTED " in
            *" $k "*) ;;
            *) echo "  FAIL     $skill: unpermitted frontmatter key '$k'"; fail=1 ;;
        esac
    done

    # name and description must exist.
    echo "$keys" | grep -qx name        || { echo "  FAIL     $skill: missing 'name'"; fail=1; }
    echo "$keys" | grep -qx description || { echo "  FAIL     $skill: missing 'description'"; fail=1; }

    # description length.
    desc=$(echo "$fm" | sed -n 's/^description:[[:space:]]*//p')
    len=${#desc}
    if [ "$len" -gt 1024 ]; then
        echo "  FAIL     $skill: description is $len chars, limit is 1024"
        fail=1
    elif [ "$len" -lt 120 ]; then
        echo "  WARN     $skill: description is only $len chars; it likely will not trigger reliably"
    else
        printf "  ok       %-28s description %s chars\n" "$skill" "$len"
    fi
done

echo
echo "== frontmatter parses as YAML =="
# The checks above validate the *shape* of the frontmatter with regex but never that the
# block is parseable YAML. An unquoted scalar containing ": " is read by every YAML parser
# as a nested mapping, so the loader rejects the file with "bad indentation of a mapping
# entry" and the skill silently does not exist.
#
# This is not hypothetical. Seven of eight Redshift skills shipped unloadable this way --
# "The discriminator: ", "JUDGMENT: ", "Read-only: " in the description -- while this script
# printed "ok  <skill>  description 976 chars" for every one of them. The only skill that
# loaded was the one that happened to write "Read-only." with a period.
#
# Dependency-free on purpose: no PyYAML, so CI and a local run agree. It checks the one
# failure class that regex shape-checking cannot see, plus " #", which truncates a plain
# scalar at the comment marker.
#
# devops-agent/ is in scope: it carries its own SKILL.md copies with the same defect class.
while IFS= read -r f; do
    label=$(dirname "$f")
    problems=$(tr -d '\r' < "$f" | awk '
        NR==1 { if ($0 != "---") exit; next }
        $0 == "---" { exit }
        /^[A-Za-z0-9_-]+:/ {
            key = $0; sub(/:.*/, "", key)
            val = $0; sub(/^[A-Za-z0-9_-]+:[ \t]*/, "", val)
            if (val == "") next
            first = substr(val, 1, 1)
            # Quoted, block, flow-sequence and flow-mapping scalars may contain anything.
            if (index("\"\047|>[{", first) > 0) next
            if (val ~ /: /) print key " unquoted value contains a colon followed by a space"
            if (val ~ / #/) print key " unquoted value contains a space followed by a hash"
        }
    ')
    if [ -n "$problems" ]; then
        while IFS= read -r line; do
            echo "  FAIL     $label: $line"
        done <<< "$problems"
        echo "           quote the value, or replace the separator with an em dash"
        fail=1
    else
        printf "  ok       %s\n" "$label"
    fi
done < <(find skills devops-agent -name SKILL.md -not -path '*/node_modules/*' 2>/dev/null | sort)

echo
echo "== allowed-tools are file reads only =="
# Claude Code runs every tool named in allowed-tools WITHOUT a permission prompt while the
# skill is active. These skills ingest untrusted system-view data (query text, user names), so
# a bare Bash, Write, Edit or WebFetch there lets prompt-injected content write files or send
# data out with nobody confirming. PCSR finding H-1.
#
# Allowed entries: Read, Grep, Glob. Nothing else, and in particular no Bash(...) rule at all.
# A read-only-looking rule such as Bash(aws redshift describe-clusters *) is NOT safe: the
# trailing * matches any arguments, so --endpoint-url, --no-sign-request and file:// parameter
# loading let a pre-approved describe call send a local file (e.g. ~/.aws/credentials, readable
# via Read) to any host with no prompt. Claude Code's docs call argument-constraining Bash
# patterns fragile, and SKILL.md frontmatter cannot carry deny rules. So every aws call goes
# through the normal permission prompt. Splitting the value on commas yields one entry each.
while IFS= read -r f; do
    label=$(dirname "$f")
    at=$(tr -d '\r' < "$f" | awk 'NR==1 { next } $0 == "---" { exit } /^allowed-tools:/ { sub(/^allowed-tools:[ \t]*/, ""); print }')
    if [ -z "$at" ]; then
        printf "  ok       %-40s no allowed-tools\n" "$label"
        continue
    fi
    bad=""
    while IFS= read -r t; do
        t=$(printf '%s' "$t" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
        [ -z "$t" ] && continue
        case "$t" in
            Read|Grep|Glob) continue ;;
            *) bad="$bad [$t]" ;;
        esac
    done < <(printf '%s\n' "$at" | tr ',' '\n')
    if [ -n "$bad" ]; then
        echo "  FAIL     $label: allowed-tools may list only Read, Grep, Glob; found:$bad"
        fail=1
    else
        printf "  ok       %s\n" "$label"
    fi
done < <(find skills devops-agent -name SKILL.md -not -path '*/node_modules/*' 2>/dev/null | sort)

echo
echo "== references =="
if bash misc/check-references.sh > /tmp/.apex_refs 2>&1; then
    echo "  ok       every referenced file exists"
else
    grep -E 'MISSING|BROKEN' /tmp/.apex_refs | sed 's/^/  /'
    n=$(grep -cE 'MISSING|BROKEN' /tmp/.apex_refs)
    echo "  FAIL     $n missing or broken"
    fail=1
fi
rm -f /tmp/.apex_refs

echo
echo "== evals coverage =="
for skill_dir in skills/*/; do
    skill=$(basename "$skill_dir")

    # Vendored skills carry upstream's own evals, if any. We do not author evals for a tree
    # we must not edit, and upstream already publishes its scores.
    # See THIRD_PARTY_NOTICES.md; misc/verify-vendor.sh covers these instead.
    if [ -f "$skill_dir/.vendor-sha" ]; then
        printf "  skip     %-28s vendored\n" "$skill"
        continue
    fi

    ev="misc/evals/$skill"
    if [ ! -d "$ev" ]; then
        echo "  FAIL     $skill has no evals directory at $ev"
        fail=1
        continue
    fi

    t="$ev/triggering.json"
    if [ ! -f "$t" ]; then
        echo "  FAIL     $skill has no triggering.json"
        fail=1
        continue
    fi

    pos=$(grep -o '"should_trigger"[[:space:]]*:[[:space:]]*true'  "$t" | wc -l | tr -d ' ')
    neg=$(grep -o '"should_trigger"[[:space:]]*:[[:space:]]*false' "$t" | wc -l | tr -d ' ')

    if [ "$pos" -lt 8 ] || [ "$neg" -lt 8 ]; then
        echo "  FAIL     $skill: $pos positives / $neg negatives (need at least 8 and 8)"
        fail=1
    else
        printf "  ok       %-28s %s positives / %s negatives\n" "$skill" "$pos" "$neg"
    fi

    if [ -f "$ev/README.md" ] && ! grep -q "SIBLING_MAP" "$ev/README.md"; then
        echo "  FAIL     $skill: evals README has no SIBLING_MAP block"
        fail=1
    fi
done

echo
if [ "$fail" -eq 0 ]; then
    echo "PASS: hygiene clean."
else
    echo "FAIL: fix the entries above before merging."
fi
exit "$fail"
