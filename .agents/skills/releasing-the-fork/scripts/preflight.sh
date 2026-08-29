#!/usr/bin/env bash
# Deterministic gate for a fork release. Answers one question: is it safe to
# start, and is anything waiting on a human?
#
# Runs no builds and mutates no source. It refreshes the vendored protocol docs
# (7-day gated), checks wire drift against the recorded triage decisions, and
# reads git state. Everything here is cheap and read-only except the docs
# refresh, which only writes under .agents/skills/muxy-remote-protocol/.
#
# Exit codes:
#   0  clear to proceed
#   1  a decision is needed from the repo owner -- do NOT drive to a DMG
#   2  environment problem (missing tool, no network, wrong place)
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
SKILLS="$REPO/.agents/skills"
DECISIONS="$SKILLS/releasing-the-fork/drift-decisions.json"
REFRESH="$SKILLS/muxy-remote-protocol/scripts/refresh.sh"
DRIFT="$SKILLS/tracking-muxy-mobile-api-changes/scripts/muxy-drift.sh"

blocked=0
notes=()
say() { printf '%s\n' "$*"; }
rule() { printf '%s\n' "────────────────────────────────────────────────────"; }

[ -f "$REPO/AGENTS.md" ] || { echo "preflight: $REPO does not look like the supacode repo" >&2; exit 2; }
command -v gh >/dev/null || { echo "preflight: gh not installed" >&2; exit 2; }

rule; say "1. Git state"; rule
branch=$(git -C "$REPO" rev-parse --abbrev-ref HEAD)
say "  branch            : $branch"
if [ "$branch" = "main" ]; then
  say "  !! on main; the fork's work belongs on a feature branch"
  notes+=("on main instead of a feature branch")
  blocked=1
fi

# Only source counts as dirty. supacode.json and the patched submodule are
# expected to be dirty in this repo and are not a reason to stop.
dirty=$(git -C "$REPO" status --porcelain -- 'supacode/**' 'SupacodeSettingsFeature/**' | wc -l | tr -d ' ')
say "  uncommitted source: $dirty file(s)"
if [ "$dirty" != 0 ]; then
  say "  !! commit or stash source changes before a sync/rebase"
  notes+=("$dirty uncommitted source file(s)")
  blocked=1
fi

if git -C "$REPO" rev-parse --verify -q origin/main >/dev/null; then
  git -C "$REPO" fetch origin main --quiet 2>/dev/null
  behind=$(git -C "$REPO" rev-list --count HEAD..origin/main 2>/dev/null || echo '?')
  say "  behind origin/main: $behind commit(s)"
  [ "$behind" != 0 ] && notes+=("$behind upstream commit(s) to sync")
fi

# The patch lives as uncommitted submodule state; clean means UNpatched.
if [ -f "$REPO/ThirdParty/ghostty/include/ghostty.h" ]; then
  if grep -q 'ghostty_surface_read_cells' "$REPO/ThirdParty/ghostty/include/ghostty.h"; then
    say "  ghostty patch     : present"
  else
    say "  ghostty patch     : MISSING (re-apply patches/ghostty-remote-terminal.patch)"
    notes+=("ghostty patch missing")
    blocked=1
  fi
fi

rule; say "2. Muxy protocol docs (7-day gate)"; rule
if [ -x "$REFRESH" ]; then
  "$REFRESH" | sed 's/^/  /'
  case ${PIPESTATUS[0]} in
    1) notes+=("protocol docs changed upstream; re-read them") ;;
    2) say "  (could not check; working from the vendored copy)" ;;
  esac
else
  say "  !! $REFRESH not executable"; exit 2
fi

rule; say "3. Wire drift vs the muxy mobile app"; rule
missing=$("$DRIFT" --methods-only 2>/dev/null)
if [ -z "$missing" ]; then
  say "  no drift: every method both clients send is implemented"
else
  # A method is "triaged" only if it appears in drift-decisions.json.
  untriaged=()
  while IFS= read -r m; do
    [ -z "$m" ] && continue
    if grep -q "\"$m\"" "$DECISIONS" 2>/dev/null; then
      say "  triaged  $m"
    else
      say "  NEW      $m"
      untriaged+=("$m")
    fi
  done <<< "$missing"
  if [ ${#untriaged[@]} -gt 0 ]; then
    say ""
    say "  !! ${#untriaged[@]} method(s) the phone can send have never been triaged."
    say "     Decide implement / answer-with-error / ignore, record it in"
    say "     drift-decisions.json, then re-run. Do not ship a DMG that silently"
    say "     hangs on these."
    notes+=("${#untriaged[@]} untriaged drift method(s): ${untriaged[*]}")
    blocked=1
  fi
fi

rule
if [ "$blocked" = 0 ]; then
  say "PREFLIGHT: clear to proceed."
  [ ${#notes[@]} -gt 0 ] && { say "Work queued:"; printf '  - %s\n' "${notes[@]}"; }
  exit 0
fi
say "PREFLIGHT: BLOCKED — a human decision or a fix is needed first."
printf '  - %s\n' "${notes[@]}"
say ""
say "Resolve these before starting. Do not proceed to build/DMG on a blocked preflight."
exit 1
