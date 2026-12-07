#!/usr/bin/env bash
# Verifies that every `aws <service> <subcommand>` appearing in the repo actually exists.
#
# WHY THIS EXISTS
# ---------------
# The hub and two SKILL.md files shipped a "list-clusters" operation on the redshift service as the
# CLI fallback for discovering clusters. No such operation exists -- the API is DescribeClusters, and
# the CLI exits 252 with "Invalid choice". It was written from memory and never executed. A reader
# following the documented fallback hit a hard stop on the very first step of every assessment,
# while the same file used the correct describe-clusters form twenty lines later.
#
# No amount of proofreading catches this class of defect reliably, because a plausible-looking
# subcommand reads as correct. Only the CLI knows. So ask it.
#
# HOW IT VERIFIES
# ---------------
# `aws <service> <subcommand> help` resolves the subcommand through argparse and then prints help.
# It makes NO API call and needs NO credentials, so it is safe to run against every pair found,
# including mutating ones -- nothing is executed. Exit 0 means the pair is real; a non-zero exit
# with "Invalid choice" means it is not.
#
# USAGE
#   bash misc/check-aws-cli-commands.sh [--tree <dir>] [--verbose]
#
# Exits non-zero when any referenced command does not exist.
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TREE="$REPO_ROOT"
VERBOSE=0

while [ $# -gt 0 ]; do
    case "$1" in
        --tree)    TREE="${2:?--tree needs a directory}"; shift 2 ;;
        --verbose) VERBOSE=1; shift ;;
        -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done

command -v aws >/dev/null 2>&1 || {
    echo "SKIP: aws CLI not on PATH. This gate needs it to verify subcommands exist." >&2
    exit 0
}

# A pager would block on `help`. Disable every mechanism the CLI might reach for.
export AWS_PAGER=""
export PAGER=cat
export MANPAGER=cat

echo "aws CLI command existence check"
echo "==============================="
echo "  aws:  $(aws --version 2>&1)"
echo "  tree: $TREE"
echo

# Pairs the docs name ON PURPOSE in order to say they do NOT exist.
#
# Correct documentation has to be able to name a command that is absent -- "there is no
# `aws redshift-serverless wait`, so poll instead" is the most useful sentence in that script, and
# the reason the polling loop below it is not gratuitous. A naive existence check flags exactly
# those sentences, which is how a gate teaches people to ignore it.
#
# This is NOT a plain suppression list. Each entry is an assertion that the pair is still absent,
# and the gate verifies it: if AWS ships the operation later, the entry stops matching reality and
# the gate reports that the prose is now WRONG. A suppression list would just go quiet.
#
# Format: "<service> <subcommand>|<why the docs mention it>"
KNOWN_ABSENT=(
  "redshift list-clusters|cited as the canonical invented-subcommand mistake; the API is DescribeClusters"
  "redshift-serverless wait|no waiters exist for this service, which is why deploy.sh polls get-workgroup"
)

is_known_absent() {
    local probe="$1 $2" entry
    for entry in "${KNOWN_ABSENT[@]}"; do
        [ "${entry%%|*}" = "$probe" ] && return 0
    done
    return 1
}

reason_known_absent() {
    local probe="$1 $2" entry
    for entry in "${KNOWN_ABSENT[@]}"; do
        if [ "${entry%%|*}" = "$probe" ]; then printf '%s' "${entry#*|}"; return 0; fi
    done
}

# Collect every candidate pair with the file and line it came from, so a failure is actionable.
# Excludes backups, node_modules, and .git. Handles `aws  redshift   describe-clusters` spacing.
OCCUR=$(mktemp)
# The subcommand pattern requires the token to END in an alphanumeric. That excludes prose
# wildcards -- `aws ecs describe-*` and `aws ecs list-*` are families of commands, not commands, and
# flagging them as nonexistent is noise that trains the reader to ignore this gate.
#
# This file is excluded from its own scan: its comments quote the very defect it detects, and
# "every referenced aws command exists" would otherwise be parsed as `aws command exists`.
grep -rnoE '\baws +[a-z][a-z0-9-]* +[a-z][a-z0-9-]*[a-z0-9]' "$TREE" \
        --include='*.md' --include='*.sh' --include='*.mjs' --include='*.ts' --include='*.py' \
        --exclude='*.bak-*' \
        --exclude="$(basename "$0")" \
        --exclude-dir=node_modules --exclude-dir=.git --exclude-dir=cdk.out \
        2>/dev/null \
    | sed -E 's/[[:space:]]+/ /g' \
    > "$OCCUR"

if [ ! -s "$OCCUR" ]; then
    echo "No 'aws <service> <subcommand>' references found. Nothing to verify."
    rm -f "$OCCUR"
    exit 0
fi

PAIRS=$(sed -E 's/^.*\baws ([a-z][a-z0-9-]*) ([a-z][a-z0-9-]*)$/\1 \2/' "$OCCUR" | sort -u)
TOTAL=$(printf '%s\n' "$PAIRS" | grep -c . || true)
echo "  distinct pairs to verify: $TOTAL"
echo

# Findings are split by which half of the pair failed, because only one half is reliably a defect.
#
#   service exists, subcommand does not  -> DEFECT. This is exactly the `aws redshift list-clusters`
#                                           shape: a real service with an invented operation. Fails
#                                           the gate.
#   service does not exist               -> NOTE. Overwhelmingly English prose that happens to
#                                           follow the word "aws" ("aws provider latest", "aws pin
#                                           found"), or a service newer than the installed CLI.
#                                           Reported, does not fail.
#
# Splitting this way needs no guess about whether a match sits in a code fence, which is the fragile
# alternative. Deciding by prose-context regex produced false negatives; deciding by which lookup
# failed does not.
DEFECTS=0
NOTES=0
CHECKED=0
IGNORED=0
NOTE_LINES=$(mktemp)

locations_for() {
    grep -E "\baws $1 $2\$" "$OCCUR" \
        | sed -E "s|^$TREE/||" \
        | awk -F: '{ printf "           at %s:%s\n", $1, $2 }' \
        | sort -u
}

STALE=0

# Subcommands are enumerated ONCE PER SERVICE, not once per pair.
#
# Verifying each pair with its own `aws <svc> <cmd> help` costs one CLI start-up per pair. At ~2s
# each that is minutes for a hundred pairs, long enough that the run kept being abandoned before it
# finished -- and a gate nobody waits for is a gate nobody runs. `aws <svc> help` lists every
# subcommand for that service in one call, so the cost is the number of distinct services (around
# fifteen) rather than the number of references.
#
# It also produces a better failure message: with the real list in hand, close names can be offered
# instead of just reporting the miss. That matters here specifically, because the defect this gate
# exists for was a plausible-looking name that a reader would not question.
CACHE_DIR=$(mktemp -d)

# Prints every subcommand of $1, one per line. Empty output means the service is unknown.
# `aws <svc> help` is roff-rendered, so it goes through col -b; subcommands appear as "o <name>".
subcommands_of() {
    local svc="$1" cache="$CACHE_DIR/${1//\//_}"
    if [ ! -f "$cache" ]; then
        # col -b strips the overstrike sequences roff emits for bold. Without it the names arrive as
        # d\bde\bes\bsc\bcr\bri\bib\bbe\be... and nothing matches. If col is missing, sed removes the
        # backspace pairs directly so the gate still works rather than silently finding no commands.
        if command -v col >/dev/null 2>&1; then
            aws "$svc" help 2>/dev/null | col -b 2>/dev/null
        else
            aws "$svc" help 2>/dev/null | sed 's/.\x08//g'
        fi \
            | grep -oE '^ *o +[a-z0-9][a-z0-9-]*$' \
            | sed -E 's/^ *o +//' \
            | sort -u > "$cache" 2>/dev/null
        # An unknown service yields an empty file, which is the signal service_known() reads.
        [ -f "$cache" ] || : > "$cache"
    fi
    cat "$cache"
}

has_subcommand() {
    subcommands_of "$1" | grep -qxF "$2"
}

service_known() {
    [ -s "$CACHE_DIR/${1//\//_}" ] || subcommands_of "$1" >/dev/null
    [ -s "$CACHE_DIR/${1//\//_}" ]
}

# Names from the real list that share a prefix or suffix with the miss. Advisory only.
did_you_mean() {
    local svc="$1" cmd="$2" head tail_
    head="${cmd%%-*}"
    tail_="${cmd##*-}"
    subcommands_of "$svc" \
        | grep -E "(^${head}-|-${tail_}\$|^${tail_}-)" \
        | head -6 \
        | paste -sd' ' -
}

while read -r svc cmd; do
    [ -n "${svc:-}" ] || continue
    CHECKED=$((CHECKED + 1))

    if is_known_absent "$svc" "$cmd"; then
        # Declared absent. Confirm that is still true, so the claim cannot rot unnoticed.
        if has_subcommand "$svc" "$cmd"; then
            printf '  STALE    aws %s %s\n' "$svc" "$cmd"
            printf '           declared absent, but this CLI HAS it. The prose saying it does not\n'
            printf '           exist is now wrong. Reason on file: %s\n' "$(reason_known_absent "$svc" "$cmd")"
            locations_for "$svc" "$cmd"
            STALE=$((STALE + 1))
        else
            [ "$VERBOSE" -eq 1 ] && printf '  absent   aws %s %s  (as documented)\n' "$svc" "$cmd"
            IGNORED=$((IGNORED + 1))
        fi
        continue
    fi

    if has_subcommand "$svc" "$cmd"; then
        [ "$VERBOSE" -eq 1 ] && printf '  ok       aws %s %s\n' "$svc" "$cmd"
        continue
    fi

    if service_known "$svc"; then
        printf '  DEFECT   aws %s %s\n' "$svc" "$cmd"
        printf "           '%s' is a real service but has no '%s' subcommand\n" "$svc" "$cmd"
        near=$(did_you_mean "$svc" "$cmd")
        [ -n "$near" ] && printf '           closest real names: %s\n' "$near"
        locations_for "$svc" "$cmd"
        DEFECTS=$((DEFECTS + 1))
    else
        {
            printf '  note     aws %s %s\n' "$svc" "$cmd"
            printf "           no service '%s' in this CLI -- prose, or newer than the CLI\n" "$svc"
            locations_for "$svc" "$cmd"
        } >> "$NOTE_LINES"
        NOTES=$((NOTES + 1))
    fi
done <<< "$PAIRS"

rm -rf "$CACHE_DIR"

if [ "$NOTES" -gt 0 ]; then
    echo
    echo "Notes (not failures) -- unrecognised service names:"
    cat "$NOTE_LINES"
fi

rm -f "$OCCUR" "$NOTE_LINES"

echo
printf '  verified: %d   documented-absent: %d   defects: %d   stale: %d   notes: %d\n' \
    "$CHECKED" "$IGNORED" "$DEFECTS" "$STALE" "$NOTES"

if [ "$DEFECTS" -ne 0 ] || [ "$STALE" -ne 0 ]; then
    echo
    [ "$DEFECTS" -ne 0 ] && {
        printf 'FAIL: %d referenced aws subcommand(s) do not exist on a real service.\n' "$DEFECTS"
        printf "      Do not guess a replacement. Run 'aws <service> help' and copy a name from it.\n"
        printf "      If the doc names it deliberately to say it is absent, add it to KNOWN_ABSENT\n"
        printf "      with the reason -- do not delete the sentence.\n"
    }
    [ "$STALE" -ne 0 ] && {
        printf 'FAIL: %d KNOWN_ABSENT entr(ies) are no longer absent.\n' "$STALE"
        printf '      AWS added the operation. Update the prose that claims it does not exist,\n'
        printf '      then remove the KNOWN_ABSENT entry.\n'
    }
    exit 1
fi
echo "PASS: every referenced aws subcommand exists, and every documented absence is still absent."
