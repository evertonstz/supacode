---
name: syncing-muxy-fork-with-upstream
description: Sync this personal Supacode fork (the muxy remote-interface branch) with upstream supabitapp/supacode — fast-forward main, push it to the fork, rebase the feature branch, then port the remote layer back onto whatever upstream refactored. Use whenever the user asks to sync/update/rebase this branch with upstream, says they're "behind upstream" or "out of date", wants the latest upstream commits here, or asks for a local Release DMG of this fork. Also use when a rebase onto upstream has left the build broken with missing WorktreeTerminalManager / Ghostty symbols.
---

# Syncing the muxy fork with upstream

This repo is a personal fork carrying a **muxy remote interface**: a WebSocket
server that lets a paired phone drive Supacode's terminals. Upstream
(`supabitapp/supacode`) moves fast and periodically refactors the terminal layer
out from under it.

The git half of a sync is easy and takes minutes. The real work is the **port**:
upstream deletes or reshapes the handful of types the remote layer reaches into,
and the branch stops compiling. Plan for the port to be most of the job, and
don't promise the user a build or a DMG until it's done.

## Remote naming (check, don't assume)

The remotes are named counter-intuitively and it's worth one `git remote -v`
before touching anything:

- `origin` → `supabitapp/supacode` — **upstream**
- `fork` → the user's own fork — **"my main" lives here**

So "sync my main with upstream" means `origin/main` → local `main` → `fork/main`.
Local `main` tracks `origin/main`, so it fast-forwards cleanly and should never
need a merge.

## Step 1: sync main

Stash anything dirty first (`supacode.json` is often modified — it's the local
app config, not part of any change you're making) and restore it at the end.

```bash
git fetch --all --prune
git fetch origin main:main    # ff local main without checking it out
git push fork main:main
```

Updating `main` via refspec avoids a checkout, so the feature branch stays in the
working tree and the stash/pop dance stays minimal.

## Step 2: rebase the feature branch

Rebase rather than merge. The branch is personal and usually unpushed, so
rewriting is safe, and a linear history makes the *next* sync's conflicts far
easier to read.

```bash
git switch <feature-branch>
git rebase main
```

**Resolve conflicts mechanically and defer the port.** When upstream has deleted
a file the branch modified, accept the deletion (`git rm`) rather than
resurrecting it — the branch's addition to that file gets re-applied later,
against the type that replaced it. When both sides added lines at the same spot
(very common in `GhosttySurfaceView`, where the branch inserts
`if isRemotelyOwned { return }` early-return guards), keep both, with the
remote-ownership guard first: remote-owned means ignore the event entirely, so it
should short-circuit before any upstream side effects.

Keep a running note of everything you deferred — deleted files and what the
branch had added to them. The compiler will catch most of it, but not view-layer
behavior that silently vanished with a deleted view.

Expect only a couple of conflict rounds. The branch's ~45 files under
`supacode/Infrastructure/Remote/` are additive and never conflict.

## Step 3: re-apply the Ghostty patch

`patches/ghostty-remote-terminal.patch` adds C API the remote layer needs
(`ghostty_surface_read_cells`, `ghostty_surface_send_input_raw`,
`ghostty_surface_set_data_callback`, `ghostty_cells_s`). It lives in the
`ThirdParty/ghostty` submodule as **uncommitted working-tree state**, so any
`git submodule update` silently wipes it. The failure mode is a confusing
"cannot find X in scope" wall much later in the build.

Check and re-apply before building:

```bash
cd ThirdParty/ghostty
grep -q 'ghostty_surface_read_cells' include/ghostty.h \
  || git apply ../../patches/ghostty-remote-terminal.patch
cd ../..
make build-ghostty-xcframework   # only needed if you just applied it
```

The xcframework rebuild is slow. Skip it when the patch was already present.

## Step 4: build and port

```bash
SUPACODE_SKIP_PREFLIGHT=1 make build-app
```

`SUPACODE_SKIP_PREFLIGHT=1` is deliberate: upstream's `scripts/doctor.sh` hard-
requires `fish` (for remote-shell quoting tests) and will otherwise block the
build. Don't install software on the user's machine to get past it without
asking. Run `mise install` if `tuist` is missing — that's just fetching pinned
project tooling, not a system change.

Build, read the errors, fix, repeat. Errors arrive in waves — a clean Swift
compile can still be hiding link-time symbol errors behind it.

### Where the breakage always is

The fork's blast radius is small and stable. Everything under
`supacode/Infrastructure/Remote/` is additive; the conflicts and the port live in
the few files upstream also owns:

| File | Why the fork touches it |
|---|---|
| `App/supacodeApp.swift` | starts the server in `applicationDidFinishLaunching` |
| `Features/Terminal/BusinessLogic/WorktreeTerminalManager.swift` | surface/tab lookup + mutation entry points |
| `Features/Terminal/Views/LayoutContentView.swift` | remote-owned pane placeholder overlay |
| `Infrastructure/Ghostty/GhosttySurfaceView.swift` | `isRemotelyOwned` input/resize guards |
| `Infrastructure/Ghostty/GhosttyRuntime.swift` | patched C API surface |
| `Features/Settings/Views/SettingsView.swift`, `SettingsSection.swift` | Mobile settings pane |

When you need to find the current equivalent of something upstream deleted,
**read how the CLI does it**. `WorktreeTerminalManager.handleCommand` implements
create-tab / select-tab / split / close against whatever the current model is,
and the remote delegate should mirror it rather than invent a second path. That
is the single highest-leverage habit for this port.

### Porting principles

Prefer routing through existing internal entry points (`handleCommand`,
`sendLayout`) over reaching into state the way the old code did — that's what
made the branch fragile across refactors in the first place.

Add new manager API only when the remote layer genuinely can't use an existing
path, and say why in a comment. The real example: the delegate must answer
`createTab` with the new tab's wire id *synchronously*, but `.createTab` defers
through a `Task`. That justified `createTabForRemote`, which mints the id up
front. Whenever you add such a method, prefer a small one next to its upstream
neighbors over a large restructuring — it keeps the next rebase's diff readable.

Watch for **silent renames**. Upstream renaming a stored property (e.g.
`lastBackingSize` → `lastAppliedBackingSize`) surfaces as a "cannot find in
scope" error far from the real change. Read the surrounding upstream code to
understand the new semantics before swapping the name in — sometimes the guard
logic moved too.

And re-apply what you deferred in step 2. A deleted view's overlay produces **no
compiler error** — it just quietly stops rendering. When re-attaching per-leaf UI
that reads an `@Observable` store, put it in its own small leaf view so an update
doesn't invalidate the enclosing pane's tab strip (see the repo's sidebar
invalidation rule in `AGENTS.md`).

## Step 5: verify and commit

```bash
SUPACODE_SKIP_PREFLIGHT=1 make lint
git stash pop            # restore supacode.json if you stashed it
```

Commit the port as its own commit, separate from the rebase. Explain *why* each
non-obvious mapping is what it is — that commit message is what makes the next
sync tractable. Stage explicit paths; never `git add .` (the dirty
`supacode.json` and the patched submodule must stay out).

Be honest in the summary about what was **not** verified: `make test` needs
`fish`, and none of the remote paths get exercised without an actual paired
phone. A green build is not a working remote interface.

## Step 6 (only when asked): local DMG

```bash
SUPACODE_SKIP_PREFLIGHT=1 make build-local-dmg
```

Writes `build/Supacode.dmg`, ad-hoc signed and **not** notarized. Tell the user
it needs right-click → Open on first launch, or:

```bash
xattr -dr com.apple.quarantine /Applications/supacode.app
```

## Pitfalls

- Don't `git add .` — the patched submodule and local `supacode.json` are not
  part of your change.
- Don't resurrect a file upstream deleted just to make the rebase quiet. Port its
  contribution onto the replacement type instead.
- Don't trust a clean `ThirdParty/ghostty` — clean means *unpatched*, which is
  the broken state.
- Don't report success off a partial build. Check the exit code and grep the full
  log for `error:` / `❌`; xcodebuild output is long and failures scroll past.
- Don't promise a DMG before the port compiles. Say so early instead of
  discovering it 20 minutes into a Release archive.
