#!/usr/bin/env bash
# Refresh the vendored copy of muxy's remote-server protocol docs.
#
#   ./refresh.sh            # no-op unless the last check was 7+ days ago
#   ./refresh.sh --force    # check now regardless of the timer
#   ./refresh.sh --status   # print freshness, no network, never writes
#
# Exit codes:
#   0  nothing to do (still fresh, or checked and upstream is unchanged)
#   1  docs changed and were re-vendored -- re-read reference/ before relying on it
#   2  could not check (no gh, no network, bad auth)
#
# Two pieces of state, deliberately split:
#   upstream.json  committed. Which upstream commit reference/ was taken from.
#                  Changes only when the docs actually change, so it diffs cleanly.
#   .last-check    gitignored. When this machine last asked. Per-machine and
#                  noisy, so it must never land in a commit.
set -uo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REF_DIR="$SKILL_DIR/reference"
STATE="$SKILL_DIR/upstream.json"
STAMP="$SKILL_DIR/.last-check"
MAX_AGE_DAYS=7
DOCS=(overview protocol methods events data-objects pairing setup)
UPSTREAM_PATH="docs/remote-server"
REPO="muxy-app/muxy"

now=$(date +%s)
last=0
[ -f "$STAMP" ] && last=$(cat "$STAMP" 2>/dev/null || echo 0)
age_days=$(( (now - last) / 86400 ))
recorded_sha=$(sed -n 's/.*"sha": *"\([a-f0-9]*\)".*/\1/p' "$STATE" 2>/dev/null | head -1)

case "${1:-}" in
  --status)
    echo "vendored from : ${recorded_sha:-<none>}"
    if [ "$last" = 0 ]; then echo "last checked  : never"
    else echo "last checked  : $(date -r "$last" '+%Y-%m-%d %H:%M') (${age_days}d ago)"; fi
    if [ "$age_days" -ge "$MAX_AGE_DAYS" ] || [ "$last" = 0 ]; then
      echo "due           : yes (>= ${MAX_AGE_DAYS}d)"
    else
      echo "due           : no, in $(( MAX_AGE_DAYS - age_days ))d"
    fi
    exit 0 ;;
  --force) ;;
  "") if [ "$last" != 0 ] && [ "$age_days" -lt "$MAX_AGE_DAYS" ]; then
        echo "muxy protocol docs: checked ${age_days}d ago, still fresh (gate is ${MAX_AGE_DAYS}d). Skipping."
        exit 0
      fi ;;
  *) echo "usage: refresh.sh [--force|--status]" >&2; exit 2 ;;
esac

command -v gh >/dev/null || { echo "refresh: gh not installed" >&2; exit 2; }

latest=$(gh api "repos/$REPO/commits?path=$UPSTREAM_PATH&per_page=1" --jq '.[0].sha' 2>/dev/null)
[ -n "$latest" ] || { echo "refresh: could not reach GitHub (auth? network?)" >&2; exit 2; }

# Only the timer advances when nothing moved; the vendored record is untouched.
if [ "$latest" = "$recorded_sha" ]; then
  echo "$now" > "$STAMP"
  echo "muxy protocol docs: unchanged upstream (${latest:0:8}). Timer reset."
  exit 0
fi

echo "muxy protocol docs CHANGED upstream:"
prev_short="${recorded_sha:0:8}"
echo "  vendored ${prev_short:-<none>}  ->  upstream ${latest:0:8}"
echo

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
changed=()
for f in "${DOCS[@]}"; do
  gh api "repos/$REPO/contents/$UPSTREAM_PATH/$f.md?ref=$latest" --jq '.content' 2>/dev/null \
    | base64 -d > "$tmp/$f.md"
  if [ ! -s "$tmp/$f.md" ]; then
    echo "  !! $f.md came back empty; aborting without touching reference/" >&2
    exit 2
  fi
  if ! cmp -s "$tmp/$f.md" "$REF_DIR/$f.md"; then
    changed+=("$f.md")
    added=$(diff "$REF_DIR/$f.md" "$tmp/$f.md" | grep -c '^>' || true)
    removed=$(diff "$REF_DIR/$f.md" "$tmp/$f.md" | grep -c '^<' || true)
    printf '  %-18s +%s -%s\n' "$f.md" "$added" "$removed"
  fi
done

if [ ${#changed[@]} -eq 0 ]; then
  # The path had a commit (a typo fix elsewhere, a rename) but our files are identical.
  echo "  (commit touched $UPSTREAM_PATH but none of the 7 docs differ)"
  cp "$tmp"/*.md "$REF_DIR"/ 2>/dev/null
else
  cp "$tmp"/*.md "$REF_DIR"/
fi

date_iso=$(gh api "repos/$REPO/commits/$latest" --jq '.commit.committer.date' 2>/dev/null)
cat > "$STATE" <<JSON
{
  "repo": "$REPO",
  "path": "$UPSTREAM_PATH",
  "sha": "$latest",
  "committedAt": "$date_iso",
  "vendoredAt": "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
}
JSON
echo "$now" > "$STAMP"

if [ ${#changed[@]} -eq 0 ]; then
  echo
  echo "Nothing to re-read. Commit upstream.json to record the new sha."
  exit 0
fi

echo
echo "Re-read these before trusting anything in SKILL.md: ${changed[*]}"
echo "Then check whether Supacode's server needs to follow:"
echo "  .agents/skills/tracking-muxy-mobile-api-changes/scripts/muxy-drift.sh"
echo "Commit reference/ and upstream.json together."
exit 1
