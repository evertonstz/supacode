---
name: releasing-the-fork
description: Umbrella entrypoint for bringing this Supacode fork up to date on both fronts at once — sync and port onto upstream Supacode, check wire drift against the muxy mobile app, verify, and produce an installable local DMG. Use when asked to "update everything", "do a full release", "get me a current build with both updates", or when both an upstream sync and a muxy protocol check are wanted in one pass. Delegates the detail to the sync, drift, and protocol skills and enforces the stop-gates between them.
---

# Releasing the fork

One entrypoint for the two updates this fork tracks — **upstream Supacode** and
**the muxy mobile protocol** — converging on a tested, installable DMG.

This skill is a spine, not a reimplementation. Each step hands off to the skill
that owns it. What lives here is the *order*, the *gates*, and the honest
accounting of what "tested" can and cannot mean.

| Owns | Skill |
| --- | --- |
| Rebase, port, build, review, DMG | `syncing-muxy-fork-with-upstream` |
| Wire drift vs the phone app | `tracking-muxy-mobile-api-changes` |
| Protocol spec + 7-day refresh | `muxy-remote-protocol` |

## Why this is a skill and not one big workflow

The critical path is single-writer and sequential: rebase, port, build, test,
archive all mutate one working tree and each waits on the last. Fanning agents
across that spine risks concurrent writers for no speedup, and the port is the
step where judgment concentrates — it is the *worst* candidate for delegation.

One phase is genuinely parallel and read-only, and it is the phase that catches
the bugs a green build can't: reading upstream's diff for every fork-owned file
looking for semantic drift. That phase, and only that phase, is a workflow.

## Step 0: preflight (always)

```bash
.agents/skills/releasing-the-fork/scripts/preflight.sh
```

Cheap and read-only. Checks git state, refreshes the vendored protocol docs
behind their 7-day gate, and compares wire drift against recorded triage
decisions.

| Exit | Meaning |
| --- | --- |
| `0` | Clear to proceed; queued work is listed |
| `1` | **Stop.** A decision or fix is needed from the repo owner |
| `2` | Environment problem (no `gh`, wrong directory) |

**A blocked preflight ends the run.** Report what it said and stop. Do not
rebase, do not build, and above all do not produce a DMG — a build that looks
finished is exactly how an unresolved decision gets shipped.

### The drift gate

`drift-decisions.json` records what has been triaged. Any method the phone can
send that is *neither implemented nor listed there* blocks, because untriaged
means nobody has decided. To clear it, decide per method — implement / answer
with an explicit error / ignore — record the reason, then re-run.

Note `pending-user-decision` is a real disposition and it is honest: the
`files*` write half is a trust-boundary question about giving paired devices
arbitrary filesystem mutation over the LAN. It is recorded, not resolved. Never
implement out of that bucket without asking.

## Step 1: recon (parallel, read-only)

Before touching the tree, find the semantic drift. Capture the pre-sync base
first — it is unrecoverable once the rebase starts:

```bash
git rev-parse HEAD          # the fork tip, for the ocr range later
git rev-parse main          # the base for recon
```

Then build the args, which filters out files upstream never touched:

```bash
.agents/skills/releasing-the-fork/scripts/recon-args.sh <pre-sync main sha> origin/main
```

It prints the args JSON on stdout and a summary on stderr. Read
`.agents/skills/releasing-the-fork/workflows/recon.js` and pass it to the
`workflow` tool as `script`, with that JSON as `args`.

The filter is not cosmetic: an agent handed an unchanged file still runs a full
investigation to find nothing. In the first drill `PaneLayout.swift` spent 96k
tokens over 20 turns discovering its diff was empty. Deleting the agent beats
making it cheaper, and it works at any model tier.

If it reports `0 scans`, upstream touched none of the fork's files and recon
has nothing to do — the workflow returns `nothing-to-scan` without spending a
synthesis agent to summarize an empty ledger. Fetch upstream first so
`origin/main` is current.

It scans on **two axes**, which is the whole point:

- **owned** — upstream files the fork also edits. Conflict and re-application
  risk. These show up in the rebase.
- **dependency** — upstream files the fork only *reads*. These never conflict
  and never appear in the port's compiler errors, so a meaning change here lands
  completely silently.

The second axis exists because the title regression originated in
`TabChrome.swift`, a file the fork has never modified. A "files I own" scan
cannot reach it by construction, so it would have been missed twice.

It returns an ordered port plan plus `silentBreakCandidates` and — importantly —
`unscannedFiles`, which are missing coverage to read by hand, not clean files.

**Treat the plan as a lead, not a verdict.** It is read-only advice from agents
that saw one file each. You still own the port. In the drill, one scan agent
reached a confidently wrong conclusion and the synthesis overturned it by
cross-referencing three other files — so verify anything you act on, and be
especially suspicious of a lone scan's second-order claims.

### Cost

The 13 scans run on a cheaper model than the session's; only the synthesis
inherits the session model, because it does the cross-file reasoning that caught
that error. Override per run with `scanModel`.

Don't push the scans to the cheapest tier without re-running the drill
(`test/release-drill`, which has known ground truth). They are not
transcription: one of them found the ungated-toolbar bug that a green build,
green lint, green tests, and a clean `ocr` review all missed. Note an explicit
model the registry lacks **throws** rather than falling back.

## Step 2: sync and port

Hand off to `syncing-muxy-fork-with-upstream` and follow it. In short: sync
`main`, push the fork, rebase the feature branch, re-apply the ghostty patch,
then port until `make build-app` is green — using the recon plan to know where
to look first.

The gateway seam means an upstream terminal refactor should break
`WorktreeTerminalManager+RemoteGateway.swift` and nothing else. If it breaks
more, say so; that is the seam telling you it is in the wrong place.

## Step 3: implement cleared drift (only if any)

If preflight listed drift triaged as *implement*, do it now — after the port, so
you are building on the final tree. `tracking-muxy-mobile-api-changes` has the
edit sites; there are eight and missing one fails at a different layer than
you're looking at.

Skip entirely when everything is `deferred` or `pending-user-decision`. That is
the normal case and is not a failure.

## Step 4: verify

```bash
make lint
make test
```

Two `FileExplorerFeatureTests` failures come from upstream and are unrelated;
confirm any failure is pre-existing before chasing it, and don't claim a clean
run when it isn't. Grep for `Test case '.*' failed on`, never bare `failed` —
test *names* contain the word.

Then loop `ocr` over the commits **this run created** (`--from <pre-sync fork
tip> --to HEAD`), with the `--background` context from the sync skill, until it
returns zero findings.

## Step 5: DMG

Only with steps 2–4 green and preflight clear.

```bash
make build-local-dmg
```

Verify the artifact rather than trusting the log — version, ad-hoc signature,
both slices, a mount round-trip. The sync skill's Step 7 has the commands and
the list of benign Release-archive warnings.

## Step 6: report honestly

State plainly, every time:

- Upstream commits synced, and what the port had to change.
- Drift status: implemented / deferred / **still pending a decision**.
- That the gateway tests cover translation, **not** the adapter against a live
  terminal stack.
- That **no remote path is exercised without a real paired phone**, so "tested"
  means the Mac side builds and its unit tests pass — not that the phone works.

That last point is why this skill exists as a gate rather than an autopilot. The
DMG is installable; it is not proof the remote interface works.

## Pitfalls

- Don't drive to a DMG on a blocked preflight. The gate is the feature.
- Don't run recon after the rebase — its `base` is gone. Capture the shas first.
- Don't trim `DEPENDENCY_FILES` because "the fork doesn't touch those." That is
  precisely why they're listed.
- Don't let the recon plan replace reading the diff yourself on anything it
  flags `high`.
- Don't parallelize steps 2–5. One writer, one tree.
- Don't implement anything out of `pending-user-decision` without asking.
- Don't report "both projects updated" when the muxy half was deferred. Say
  which half moved.
