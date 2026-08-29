#!/usr/bin/env bash
# Compare the muxy mobile client's wire vocabulary against Supacode's server.
#
#   ./muxy-drift.sh [mobile-ref]      # default: HEAD (latest main)
#   ./muxy-drift.sh ios-v2.5.1        # a specific release tag
#   ./muxy-drift.sh --methods-only [ref]   # just the missing method names, one per
#                                          # line, for scripts that need to gate on it
#
# The union of BOTH clients is what matters: the React Native app
# (src/transport/protocol.ts, typed `MethodMap`) and the newer native app
# (ios-native/.../Methods.swift) do not send the same set. Checking only one
# hides real drift -- setClientTheme exists only in the native client,
# the files* family only in the RN one.
#
# Exit code is 1 when the phone can send something Supacode cannot answer.
set -uo pipefail

METHODS_ONLY=0
if [ "${1:-}" = "--methods-only" ]; then METHODS_ONLY=1; shift; fi
REF="${1:-HEAD}"
REPO="${SUPACODE_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)}"
PROTO="$REPO/supacode/Infrastructure/Remote/Protocol/MuxyProtocol.swift"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

[ -f "$PROTO" ] || { echo "Cannot find MuxyProtocol.swift at $PROTO" >&2; exit 2; }

fetch() { gh api "repos/muxy-app/mobile/contents/$1?ref=$REF" --jq '.content' 2>/dev/null | base64 -d; }

fetch src/transport/protocol.ts                        > "$WORK/protocol.ts"
fetch ios-native/Muxy/Networking/Protocol/Methods.swift > "$WORK/Methods.swift"
[ -s "$WORK/protocol.ts" ] || { echo "Could not fetch protocol.ts at ref '$REF' (gh auth? bad tag?)" >&2; exit 2; }

# --- what the phone can send -------------------------------------------------
{
  # RN client: keys of the typed MethodMap
  sed -n '/^export type MethodMap = {/,/^};/p' "$WORK/protocol.ts" \
    | grep -oE '^  [a-zA-Z]+:' | tr -d ' :'
  # native client: the Method enum
  sed -n '/^enum Method/,/^}/p' "$WORK/Methods.swift" \
    | sed -n 's/^ *case \([a-zA-Z]*\).*/\1/p'
} | sort -u > "$WORK/mobile-methods.txt"

# --- what Supacode implements ------------------------------------------------
swift_cases() { sed -n "/$1/,/^}/p" "$PROTO" | sed -n 's/^ *case \([a-zA-Z]*\).*/\1/p' | sort -u; }
swift_cases '^public nonisolated enum MuxyMethod'    > "$WORK/supa-methods.txt"
swift_cases '^public nonisolated enum MuxyEventKind' > "$WORK/supa-events.txt"
sed -n '/^public nonisolated enum MuxyResult/,/^  private enum CodingKeys/p' "$PROTO" \
  | sed -n 's/^ *case \([a-zA-Z]*\).*/\1/p' | sort -u > "$WORK/supa-results.txt"

# --- discriminators the phone expects ---------------------------------------
static_lets() { sed -n "/$1/,/^}/p" "$WORK/Methods.swift" | sed -n 's/.*static let \([a-zA-Z]*\).*/\1/p'; }
{ static_lets 'enum ResultType'
  sed -n '/^export type MethodMap = {/,/^};/p' "$WORK/protocol.ts" \
    | grep -oE "result: *\{ *type: *'[a-zA-Z]+'" | sed "s/.*'\(.*\)'/\1/"
} | sort -u > "$WORK/mobile-results.txt"
{ static_lets 'enum EventName'
  grep -oE "event === *'[a-zA-Z]+'|case '[a-zA-Z]+':" "$WORK/protocol.ts" 2>/dev/null \
    | sed "s/.*'\(.*\)'.*/\1/"
} | sort -u > "$WORK/mobile-events.txt"

if [ "$METHODS_ONLY" = 1 ]; then
  comm -23 "$WORK/mobile-methods.txt" "$WORK/supa-methods.txt"
  exit 0
fi

drift=0
report() { # <title> <mobile-file> <supacode-file> <fatal?>
  local missing; missing=$(comm -23 "$2" "$3")
  if [ -n "$missing" ]; then
    echo "### $1"
    printf '%s\n' "$missing" | sed 's/^/    /'
    [ "$4" = fatal ] && drift=1
  fi
}

echo "muxy mobile @ $REF  vs  Supacode $(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo '?')"
echo
report "METHODS the phone sends that Supacode does NOT implement (request is dropped, phone hangs):" \
  "$WORK/mobile-methods.txt" "$WORK/supa-methods.txt" fatal
report "RESULT discriminators the phone expects that Supacode never sends:" \
  "$WORK/mobile-results.txt" "$WORK/supa-results.txt" fatal
report "EVENTS the phone listens for that Supacode never emits:" \
  "$WORK/mobile-events.txt" "$WORK/supa-events.txt" fatal

if [ "$drift" = 0 ]; then
  echo "No drift: Supacode answers everything both clients can send."
else
  echo
  echo "Surplus Supacode implements but no client sends (harmless, do not delete):"
  comm -13 "$WORK/mobile-methods.txt" "$WORK/supa-methods.txt" | sed 's/^/    /'
fi
echo
echo "(mobile methods: $(wc -l < "$WORK/mobile-methods.txt" | tr -d ' '), supacode: $(wc -l < "$WORK/supa-methods.txt" | tr -d ' '))"
exit "$drift"
