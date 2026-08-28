---
name: syncing-muxy-fork-with-upstream
description: Sync this personal Supacode fork (the muxy remote-interface branch) with upstream supabitapp/supacode — fast-forward main, push it to the fork, rebase the feature branch, then port the remote layer back onto whatever upstream refactored and verify it with the gateway tests and an ocr review loop. Use whenever the user asks to sync/update/rebase this branch with upstream, says they're "behind upstream" or "out of date", wants the latest upstream commits here, or asks for a local Release DMG of this fork. Also use when a rebase onto upstream has left the build broken with missing WorktreeTerminalManager / Ghostty symbols.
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
make build-app
```

If preflight blocks the build, run `./scripts/doctor.sh` and read what it wants.
`mise install` is always safe — it fetches pinned project tooling (`tuist` and
friends), not a system change. Anything that installs software on the user's
machine (`brew install …`) needs their say-so first; `SUPACODE_SKIP_PREFLIGHT=1`
is the escape hatch to keep working in the meantime. `fish` and `tuist` are
already installed, so preflight should pass as-is.

Build, read the errors, fix, repeat. Errors arrive in waves — a clean Swift
compile can still be hiding link-time symbol errors behind it.

### Where the breakage always is

The remote layer talks to the terminal through **`RemoteTerminalGateway`**
(`Infrastructure/Remote/Terminal/`), which names operations after what a paired
phone asks for. `WorktreeTerminalManager+RemoteGateway.swift` is the only
adapter, so an upstream terminal refactor should break *that file and no other*.
When it does, re-implement the conformance; don't widen the protocol. A new
requirement on the protocol means the remote layer just grew a fresh dependency
on terminal internals, which is exactly the drift the seam prevents.

The rest of the blast radius is small and stable. Everything under
`supacode/Infrastructure/Remote/` above the gateway is additive; the conflicts
and the port live in the few files upstream also owns:

| File | Why the fork touches it |
|---|---|
| `App/supacodeApp.swift` | starts the server in `applicationDidFinishLaunching` |
| `Features/Terminal/BusinessLogic/WorktreeTerminalManager.swift` | gateway conformance lives here (via the adapter file) |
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

**Don't let "is it live?" answer "where does it belong?"** Remote clients
enumerate hibernated tabs, so anything that merely *addresses* a surface —
closing it, routing a layout action, waking it — must resolve by identity
(`isKnownSurface`, the layout's `tab(containingContent:)`) and keep working with
no renderer present. Reserve live-view lookups (`liveSurface`) for the operations
that truly need a view: streaming, input, theming. Collapsing the two is an easy
port mistake that compiles cleanly and then makes close a silent no-op and the
wake path unreachable for exactly the dormant tabs it exists to serve.

**When upstream moves state, a compiling read is the dangerous case.** The
nastiest port bugs are not deleted symbols — those stop the build. They are
fields that still exist and still typecheck but no longer *mean* what they meant.
Upstream #826 moved a terminal's live title off the layout onto the content's
observable chrome (`TabChrome.reportedTitle`), committing it back to the layout
only at teardown; `TabItem.title` quietly became "the tab's creation-time name".
The gateway's `tab.customTitle ?? tab.title` compiled untouched and shipped stale
titles to the phone.

The tell is a new resolver appearing upstream next to the field you read: when
something like `TabTitle.resolved(for:runtime:)` shows up and the Mac's own views
switch to it, **the raw field is now an input to a decision, not the answer.**
Call the resolver the views call. So after a rebase, grep the fields the remote
layer reads against upstream's diff and ask what each one means *now*, rather
than only fixing what the compiler flagged.

**Reading the right source is also what keeps the phone updating.** The
delegate's broadcast is a `withObservationTracking` over `workspaceTabs`, so the
snapshot's reads *are* the subscription. Reading a plain layout field instead of
the `@Observable` chrome broke the value and the push in one stroke: nothing
observable changed on a rename, so no re-broadcast ever fired. When a snapshot
method stops updating clients, suspect that it stopped reading observable state
before suspecting the socket.

**Consider refactoring, not just patching.** If the port has you writing the same
awkward adaptation in several places, or the gateway conformance starts reaching
through three layers to answer one question, that is upstream telling you the
seam is in the wrong place. Moving it is usually cheaper than carrying the
adaptation through every future sync. Say so explicitly and let the user decide
rather than quietly accumulating scar tissue.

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

## Step 5: verify

A green build proves almost nothing here — it only means no symbol went missing.
The things that actually break during a port compile fine: an inverted split
direction, a fabricated tab id, a cold worktree treated as live, a re-attached
overlay that never renders. Run the real checks.

```bash
make lint
make test
```

`RemoteTerminalGatewayContractTests` is the regression net for the port. It runs
without a Ghostty runtime and pins the translation that drifts: wire tabs are
surfaces, a refused creation is nil rather than a fabricated tab, a cold worktree
yields an empty area and no notifications, hibernated tabs stay closeable and
wakeable, and muxy's horizontal/vertical don't invert. **If you change what a
gateway method means, update these tests in the same commit.**

Know what the fake can and cannot prove. Asserting that a fake recorded the call
you just made is close to circular — it pins the delegate's *intent*, not the
lookup underneath. The hibernation bug slipped through precisely there: the fake
didn't model dormant surfaces, so eleven green tests said nothing about a
resolution path that silently dropped every hibernated tab. When a behavior
depends on real model state, test the real value type too;
`layoutResolvesSurfacesByIdentityNotByRenderer` drives an actual `PaneLayout`,
which needs no runtime because it is a plain value. **When you fix a port bug,
first ask why the existing tests missed it, and close that gap rather than only
the bug.**

`FileExplorerFeatureTests` has two failures that come from upstream and are
unrelated to this fork (it never touches `FileExplorer`). Confirm any failure is
pre-existing before spending time on it, and don't claim a clean run when it
isn't.

Then loop `ocr` until it comes back clean **for your changes**. Review the
commit range you created, not the working tree:

```bash
# <base> = the branch tip you rebased, i.e. the commit before your first new one
ocr review --from <base> --to HEAD \
  --exclude 'ThirdParty/**,supacode.json' --audience agent \
  --background "Personal fork carrying a muxy remote interface (WebSocket server
letting a paired phone drive terminals). These commits rebase onto upstream and
port the remote layer onto upstream's new terminal model. Focus on whether the
port preserves the original remote behavior: tab/surface identity on the wire,
cold-vs-live worktree handling, split direction mapping, hibernated tabs, and the
re-attached remote-ownership pane overlay."
```

Three things this line gets right, each learned by getting it wrong:

**Use `--from/--to`, not a bare `ocr review`.** The bare form reviews only
uncommitted working-tree changes. If you have already committed the port — and
you should, it is its own commit — it reviews *nothing you just did*. A bare run
that came back "0 findings" and a ranged run over the same work that found a
high-severity bug is the difference between these two invocations.

**Don't use `--from main`.** That re-reviews the fork's whole ~4000-line history
every sync. Scope to the commits this sync produced.

**Always pass `--background`.** Without the #786 port context the reviewer reads
the diff as ordinary refactoring and stays quiet; with it, it knows to ask
whether behavior survived the port, which is the only question that matters here.

The exclusions matter too: the patched submodule and the local `supacode.json`
are not your change and will otherwise soak up review budget (`ThirdParty/ghostty`
also warns as a directory). Note `ocr` skips `supacodeTests/` by default, so it
will never review your new tests — that is what `make test` is for.

Fix what it reports, re-run the same range, repeat until zero findings. Use
`ocr session show <id>` to confirm a clean result is real —
`N selected = N completed + 0 failed` — rather than files having been skipped.

Expect the first pass to find something. On the sync that produced this skill it
reported one high-severity bug — a real behavioral regression that had already
survived a green build, a green lint, eleven green tests, and a working DMG. That
is the whole argument for the loop: this port's failure mode is code that
compiles and runs while quietly doing the wrong thing, and review is the only
step in this list positioned to notice.

A clean first pass is not automatically suspicious, but it only *means* anything
if something else did the catching. The next sync came back with zero findings
because the title-drift bug had already been found by reading upstream's diff for
the touched files and fixed before the review ran. Treat `ocr` as the net, not
the detector: if you reach it without having read what upstream changed in the
files the fork owns, a clean pass is telling you about your reading, not your
code.

### Confirm the rebase dropped nothing

Conflict resolution can silently lose a fork hunk, and neither the compiler nor
the tests will say so. The fork's contribution to each upstream-owned file should
be the *same size* before and after the rebase, which is one command per file:

```bash
# <old-tip>/<old-base> = the branch tip and the main it sat on, before the rebase
for f in $(git diff --name-only main..HEAD | grep -v '^supacode/Infrastructure/Remote/'); do
  echo -n "$f  before="; git diff <old-base>..<old-tip> -- "$f" | grep -c '^+[^+]'
  echo -n "   after=";   git diff main..HEAD      -- "$f" | grep -c '^+[^+]'
done
```

Every count should match. A drop means a hunk was lost in a conflict; an increase
should be one you can name (an intentional tweak, e.g. adding `.appFont(.body)`
to a new label to match its siblings). Grab the old tip's SHA from the reflog
(`git reflog show <branch>`) before you start, or read it off `ORIG_HEAD`.

## Step 6: commit

Commit the port as its own commit, separate from the rebase. Explain *why* each
non-obvious mapping is what it is — that commit message is what makes the next
sync tractable. Stage explicit paths; never `git add .` (the dirty
`supacode.json` and the patched submodule must stay out).

Be honest about what was **not** verified. The gateway tests cover translation,
not the adapter's real behavior against the live terminal stack, and no remote
path is exercised without an actual paired phone. Say that plainly instead of
implying a green suite means a working remote interface.

## Step 7 (only when asked): local DMG

Only after steps 5 and 6 are green. This is a **Release archive**, a full
from-scratch optimized build of both architectures — it takes far longer than
`make build-app` and shares nothing with it, so a DMG cannot rescue a port that
does not compile.

```bash
make build-local-dmg
```

Writes `build/Supacode.dmg` (~38 MB) plus `build/supacode-local.xcarchive`.

### Don't trust the tail of the log

The archive ends in a wall of warnings that are all benign and all pre-existing:
`no 'async' operations occur within 'await' expression`, `ld: ignoring duplicate
libraries: '-lc++'`, and a `dSYM` pass that "could not find symbol
`_ImFontConfig_ImFontConfig` / `_ImGuiStyle_ImGuiStyle`" in `libghostty.a` for
both slices. None of these mean the DMG is broken; they scroll past on every
run. Judge the build on the exit code and on `Archive Succeeded` followed by
`build-local-dmg: wrote …`, not on the absence of warnings.

### Verify the artifact before handing it over

The `make` target can print `wrote …` for a DMG that is missing a slice or was
never actually signed, and the user only finds out at launch. Four cheap checks:

```bash
# Version/build actually archived — confirms you shipped the tree you just built
/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" -c "Print :CFBundleVersion" \
  build/supacode-local.xcarchive/Products/Applications/supacode.app/Contents/Info.plist

# Expect: flags=0x2(adhoc), Signature=adhoc, TeamIdentifier=not set
codesign -dv build/supacode-local.xcarchive/Products/Applications/supacode.app 2>&1 \
  | grep -E 'Signature|Identifier|flags'

# Expect both slices: x86_64 arm64
lipo -archs build/supacode-local.xcarchive/Products/Applications/supacode.app/Contents/MacOS/supacode

# Mounts, holds supacode.app and the /Applications symlink, unmounts cleanly
MP=$(hdiutil attach build/Supacode.dmg -nobrowse -readonly | grep -o '/Volumes/.*' | head -1)
ls -la "$MP" && hdiutil detach "$MP" -quiet
```

Quote `$MP`: the volume mounts as `/Volumes/Supacode 1` when a previous copy is
still attached, and an unquoted path silently splits on the space.

### Tell the user how to open it

Ad-hoc signed means **not notarized**, so Gatekeeper blocks a normal
double-click. Drag to Applications, then either right-click → Open once, or:

```bash
xattr -dr com.apple.quarantine /Applications/supacode.app
```

Say this every time. It is not obvious, and the failure looks like a corrupt
download ("supacode is damaged and can't be opened") rather than a policy
refusal. Also warn that this build **replaces** any App Store / released copy at
the same path and that Sparkle may offer to "update" it back to an official
build, which would silently drop the remote interface.

## Pitfalls

- Don't `git add .` — the patched submodule and local `supacode.json` are not
  part of your change.
- Don't resurrect a file upstream deleted just to make the rebase quiet. Port its
  contribution onto the replacement type instead.
- Don't trust a clean `ThirdParty/ghostty` — clean means *unpatched*, which is
  the broken state.
- Don't report success off a partial build. Check the exit code and grep the full
  log for `error:` / `❌`; xcodebuild output is long and failures scroll past.
- Don't grep test logs for `failed` alone — many test *names* contain the word
  (`failedCloneShowsFooter…`). Match `Test case '.*' failed on` instead, or you
  will invent failures that don't exist.
- Don't treat a compiling port as a verified one. The compiler cannot see an
  inverted split direction or an overlay that stopped rendering.
- Don't promise a DMG before the port compiles. Say so early instead of
  discovering it 20 minutes into a Release archive.
- Don't read the Release archive's trailing warnings as failure — the `await`,
  duplicate `-lc++`, and dSYM `ImGui`/`ImFontConfig` symbol warnings are
  pre-existing noise on every run.
- Don't hand over a DMG without saying it is ad-hoc signed and needs
  right-click → Open (or `xattr -dr`). Gatekeeper reports the refusal as
  "damaged", which reads like a broken build rather than a policy block.
- Don't assume a field that still compiles still means the same thing. When
  upstream adds a resolver next to it, the raw field became an input, not the
  answer.
