---
name: tracking-muxy-mobile-api-changes
description: Detect and close drift between the Muxy mobile app's wire protocol and this fork's remote server, which implements it. Use when asked to check whether the muxy phone app has changed or drifted, after a muxy-app/mobile release lands, when a paired phone has a feature that hangs or does nothing against Supacode, when the RemoteServer log shows "Failed to decode message", or when deciding whether to implement a new muxy RPC method such as the files* family.
---

# Tracking muxy mobile API changes

This fork's remote layer is a **server implementation of someone else's client
protocol**. The phone app ([`muxy-app/mobile`](https://github.com/muxy-app/mobile))
ships on its own schedule, and when it learns to send something new, Supacode
finds out by failing.

Use this when asked to check whether the muxy app has drifted, after a mobile
release lands, or when a paired phone has a feature that does nothing / spins
forever against Supacode.

## The one fact that shapes everything

**There is no protocol version anywhere.** The envelope is
`{type, payload:{id, method, params}}` and carries no version, no capability
list, no handshake. `authenticateDevice` returns pairing info, not a feature set.
Neither side can ask the other what it speaks.

So drift cannot be *negotiated*, only *detected* — by diffing the two codebases,
which is what this skill automates. Don't go looking for a version field to bump;
it isn't there, and adding one unilaterally would just be a field the phone
ignores.

## The failure mode is silence

`MuxyRequest.method` is a non-optional `MuxyMethod` enum, so an unknown method
string fails to decode **the entire envelope** before params are even reached.
`ClientConnection.handleData` catches it, logs, and returns:

```swift
} catch {
  logger.error("Failed to decode message: \(error)")
}
```

No response is sent. Not `404`, not "unsupported" — nothing. The phone's request
just never completes and dies on its own timeout. That means:

- **The user sees a hang or a dead button, never an error message.**
- **The Mac's log is the only signal.** Watch it while reproducing:

```bash
log stream --predicate 'subsystem == "app.supabit.supacode" AND category == "RemoteServer"' --level info
```

A burst of `Failed to decode message: … Unknown param type: X` or
`dataCorrupted … MuxyMethod` is drift, not corruption.

An unknown *param* or *result* discriminator fails the same way, via the
`default:` arms in `MuxyParams`/`MuxyResult`'s `init(from:)`.

## Step 1: detect

```bash
.agents/skills/tracking-muxy-mobile-api-changes/scripts/muxy-drift.sh            # latest main
.agents/skills/tracking-muxy-mobile-api-changes/scripts/muxy-drift.sh ios-v2.5.1 # a release tag
```

Exits non-zero when the phone can send something Supacode cannot answer. It
reports three things separately, because they break differently: missing
**methods** (request dropped), missing **result** discriminators (the phone
can't decode our reply), and missing **events** (a push it waits for forever).

Needs `gh` authenticated; both muxy repos are public.

### Check both clients, always

`muxy-app/mobile` contains **two** clients and they do not send the same set:

| Client | Wire vocabulary lives in |
|---|---|
| React Native (shipped) | `src/transport/protocol.ts` — the typed `MethodMap` |
| Native iOS (newer) | `ios-native/Muxy/Networking/Protocol/Methods.swift` — `enum Method` |

The script unions them, and it matters in both directions: `setClientTheme`
exists only in the native client, the whole `files*` family only in the RN one.
Checking one repo path would have missed real drift each way.

`MethodMap` is the best artifact in the *mobile* repo — it types every method's
params and result discriminator together. But muxy's own
`docs/remote-server/methods.md` outranks it: use `MethodMap` to learn what the
phone actually sends, and the docs to learn what the shape should be.

### Release cadence

```bash
gh release list --repo muxy-app/mobile --limit 15
```

Tags are `ios-v*`, `android-v*`, and bare `v*` (the RN app). Bisect when a
feature appeared by walking tags:

```bash
for t in ios-v2.5.1 ios-v2.5.0 ios-v2.4.0; do
  echo -n "$t: "; gh api "repos/muxy-app/mobile/contents/src/transport/protocol.ts?ref=$t" \
    --jq '.content' | base64 -d | grep -c 'filesList'
done
```

## Step 2: read the spec, then the local implementation

**muxy documents this protocol properly** — start there, not in source:
[`docs/remote-server/`](https://github.com/muxy-app/muxy/tree/main/docs/remote-server)
(`overview`, `protocol`, `methods`, `events`, `data-objects`, `pairing`,
`setup`). `methods.md` is authoritative for every method's params and result
shape, and `setup.md` carries the error-code table. It is more current than the
RN client's `MethodMap` and covers methods no client sends yet.

What the docs do **not** cover, as of 2026-08: any notion of protocol version,
capability discovery, or what a server should do with a method it doesn't
implement. Those are genuinely absent, not just undocumented.

Then read the local implementation in this order — each answers a different question:

1. `Protocol/MuxyProtocol.swift` — the vocabulary: `MuxyMethod`, `MuxyParams`,
   `MuxyResult`, `MuxyEventKind`, and their hand-written tagged-union codecs.
2. `Protocol/ProtocolParams.swift` + the `*DTO.swift` files — the payload shapes.
3. `Server/MuxyRemoteServer.swift` — the `MuxyRemoteServerDelegate` protocol and
   the giant `switch request.method` that dispatches into it.
4. `Delegate/SupacodeRemoteServerDelegate+*.swift` — where each call is answered
   against Supacode's real state.

Find the nearest existing method to whatever is new and copy its path end to end.
`markNotificationRead` is the smallest complete example (params in, `.ok` out);
`getProjectLogo` is the smallest one returning a typed result with a `notFound`.

## Step 3: triage before proposing

**Not every new method deserves an implementation.** Decide per method and say
which you chose:

- **Implement** — Supacode already owns the underlying capability, so this is
  wiring, not a feature.
- **Answer explicitly** — return a real `MuxyError` instead of dropping. Even
  `.notFound` turns a mystery hang into a message the phone can render. This is
  almost always worth doing *first*, cheaply, for the whole family.
- **Ignore** — the feature is meaningless in Supacode. Record why, so the next
  check doesn't re-litigate it.

The surplus runs the other way too: Supacode implements methods no client sends
(`listWorkspaces`, `listProjectsByWorkspace`, `extensionRequest`, …). **Don't
delete them.** They cost nothing and the RN and native clients are still
converging; the script lists them separately for exactly this reason.

## Step 4: propose the changes

Adding one method touches these, in order. Miss one and it fails at a different
layer than you're looking at:

| # | File | Edit |
|---|---|---|
| 1 | `MuxyProtocol.swift` | `case` in `MuxyMethod` |
| 2 | `ProtocolParams.swift` | the `…Params` struct |
| 3 | `MuxyProtocol.swift` | `MuxyParams`: enum case **+ decode arm + encode arm** |
| 4 | `MuxyProtocol.swift` / new DTO | `MuxyResult`: case **+ decode + encode**, and the result DTO |
| 5 | `MuxyRemoteServer.swift` | requirement on `MuxyRemoteServerDelegate` |
| 6 | `MuxyRemoteServer.swift` | `case .x:` arm in the dispatch switch |
| 7 | `SupacodeRemoteServerDelegate+*.swift` | the actual implementation |
| 8 | `MuxyProtocolCodecTests.swift` | a wire-shape test |

Steps 3 and 4 are three edits each because the codec is hand-written in both
directions. The encode arm is the one people forget: it only breaks when the
Mac *replies*, which is a different symptom than the request failing.

**Match the phone's spelling exactly.** These are string discriminators, not
Swift identifiers — `vcsCreatePR`, not `vcsCreatePr`. A casing slip compiles
perfectly and fails only on the wire.

**Don't widen `RemoteTerminalGateway` for non-terminal features.** That seam
exists to absorb *upstream Supacode* terminal refactors (see the
`syncing-muxy-fork-with-upstream` skill). A file or VCS method has no business
there; give it its own delegate extension and service, like
`RemoteVCSService` did.

**Pin the shape in a codec test.** `MuxyProtocolCodecTests` asserts literal JSON,
which is the only thing that can catch a discriminator typo — the Swift types
will happily agree with themselves.

## Step 5: verify

`make test` proves the codec round-trips. It does **not** prove compatibility;
nothing in this repo talks to a real phone. Be explicit that the end-to-end check
is a paired device, and confirm with the log stream from the top of this file
that decode errors actually stopped.

## Current state (last checked: mobile @ HEAD, 2026-08-28)

Supacode implements 45 methods; the two clients between them send 48.

**Known gap — the `files*` family (8 methods), unimplemented.** Landed in mobile
`ios-v2.5.0` (2026-08-02) in the RN client only, and fully specified in muxy's
`docs/remote-server/methods.md` — so this is Supacode being behind, not an
undocumented client-side experiment:

```
filesList  filesRead  filesWrite  filesStat  filesMkdir  filesMove  filesRename  filesDelete
   → result discriminators: files, fileContent, fileStat, filePaths
```

This is a file-browser/editor feature on the phone. Supacode has a
`FileExplorerFeature` that could plausibly back the read-only half. Note muxy
already faced the same boundary question and answered it: its error table maps
`403` to "a file path outside the worktree root", so worktree-rooted path
validation is the documented contract to copy.

**Treat the write half as a security decision, not a porting task.**
`filesWrite`, `filesDelete`, `filesMove`, `filesRename` would give any paired
device arbitrary filesystem mutation over the LAN, scoped only by whatever path
validation gets written. The existing server is deliberately conservative here (a
4 MiB frame cap, explicit device approval), so don't quietly extend that trust
boundary — surface it and let the user decide. Read-only `filesList`/`filesRead`
rooted at the worktree is a much smaller ask and can ship alone.

When this section changes, update the date and the counts.

## Pitfalls

- Don't look for a protocol version to compare. There isn't one; diff the
  vocabularies.
- Don't check only `src/transport/protocol.ts`. The native client is a separate
  vocabulary and drifts independently.
- Don't read a silent phone as a network bug. Check the `RemoteServer` log
  category first — a decode error there is drift, and it looks like nothing else.
- Don't add a `MuxyParams`/`MuxyResult` case without **both** codec arms.
- Don't delete Supacode methods no client sends. Surplus is free; the clients are
  still converging.
- Don't implement a whole method family just because the diff lists it. Triage,
  and prefer returning an explicit error over silence as the cheap first move.
- Don't claim compatibility off a green `make test`. Only a paired phone proves
  it.
