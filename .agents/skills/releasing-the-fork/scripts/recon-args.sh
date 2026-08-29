#!/usr/bin/env bash
# Build the args JSON for the recon workflow, with files upstream did not touch
# filtered out.
#
#   ./recon-args.sh <base> [head]        # head defaults to origin/main
#
# Why this exists: a scan agent handed an unchanged file still runs a full
# investigation to discover there is nothing there. In the first drill,
# PaneLayout.swift burned 96k tokens over 20 turns to conclude `git diff` was
# empty. Filtering deterministically here deletes those agents outright, which
# beats making them cheaper and works at any model tier.
#
# The file lists are read out of recon.js so it stays the single source of
# truth; this script must never carry its own copy.
set -uo pipefail

BASE="${1:-}"
HEAD_REF="${2:-origin/main}"
[ -n "$BASE" ] || { echo "usage: recon-args.sh <base> [head]" >&2; exit 2; }

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO="$(cd "$SKILL_DIR/../../.." && pwd)"
RECON="$SKILL_DIR/workflows/recon.js"
[ -f "$RECON" ] || { echo "recon-args: cannot find $RECON" >&2; exit 2; }

git -C "$REPO" rev-parse --verify -q "$BASE" >/dev/null \
  || { echo "recon-args: base '$BASE' does not resolve" >&2; exit 2; }
git -C "$REPO" rev-parse --verify -q "$HEAD_REF" >/dev/null \
  || { echo "recon-args: head '$HEAD_REF' does not resolve" >&2; exit 2; }

# Pull a JS array literal out of recon.js.
extract() {
  sed -n "/^const $1 = \[/,/^\];/p" "$RECON" | grep -oE '"[^"]+"' | tr -d '"'
}

# One `git diff --name-only` over the whole range, then membership-test each
# candidate against it. Cheaper and far fewer processes than diffing per file.
changed=$(git -C "$REPO" diff --name-only "$BASE..$HEAD_REF")

kept_owned=(); kept_dep=(); skipped=()

# `<<<` keeps the loop in the CURRENT shell. Process substitution would run it
# in a subshell, where the `skipped` appends are silently discarded and the
# diagnostic below always reports zero skips.
sort_into() { # <list-name> <kept-array-name>
  local f
  while IFS= read -r f; do
    [ -z "$f" ] && continue
    if printf '%s\n' "$changed" | grep -qxF "$f"; then
      eval "$2+=(\"\$f\")"
    else
      skipped+=("$f")
    fi
  done <<< "$(extract "$1")"
}
sort_into OWNED_FILES kept_owned
sort_into DEPENDENCY_FILES kept_dep

# Bash 3.2 (the macOS system shell) treats "${arr[@]}" on an empty array as an
# unbound variable under `set -u`, so every expansion below is count-guarded.
json_array() {
  local first=1 out="[" f
  for f in "$@"; do
    [ $first -eq 0 ] && out="$out,"
    out="$out\"$f\""
    first=0
  done
  printf '%s]' "$out"
}
owned_json="[]";  [ ${#kept_owned[@]} -gt 0 ] && owned_json=$(json_array "${kept_owned[@]}")
dep_json="[]";    [ ${#kept_dep[@]}   -gt 0 ] && dep_json=$(json_array "${kept_dep[@]}")

# Diagnostics on stderr so stdout stays pipeable straight into the args field.
{
  echo "recon-args: $BASE..$HEAD_REF"
  echo "  owned      : ${#kept_owned[@]} scanned"
  echo "  dependency : ${#kept_dep[@]} scanned"
  if [ ${#skipped[@]} -gt 0 ]; then
    echo "  skipped    : ${#skipped[@]} file(s) upstream did not touch"
    printf '               %s\n' "${skipped[@]}"
  fi
  total=$(( ${#kept_owned[@]} + ${#kept_dep[@]} ))
  echo "  agents     : $total scans + 1 synthesis"
  [ "$total" = 0 ] && echo "  NOTE: upstream touched none of these files; recon has nothing to do."
} >&2

printf '{"base":"%s","head":"%s","ownedFiles":%s,"dependencyFiles":%s}\n' \
  "$BASE" "$HEAD_REF" "$owned_json" "$dep_json"
