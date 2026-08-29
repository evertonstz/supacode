---
name: muxy-remote-protocol
description: The Muxy remote WebSocket protocol spec, vendored into this repo, covering the request/response/event envelope, every RPC method and result shape, server-pushed events, pairing, and error codes. Use when reading, changing, or debugging anything under supacode/Infrastructure/Remote/, when you need a method's exact params or result discriminator, or when a remote request behaves unexpectedly. Includes a 7-day-gated refresh script that re-vendors the docs when muxy changes them.
---

# Muxy remote protocol reference

A vendored copy of muxy's own wire spec, plus a quick reference for the parts
that get looked up constantly. Use it whenever you're reading, changing, or
debugging anything under `supacode/Infrastructure/Remote/` — the fork implements
this protocol server-side so the Muxy phone app can drive Supacode's terminals.

The full spec is in `reference/`, copied verbatim from
[`muxy-app/muxy` `docs/remote-server/`](https://github.com/muxy-app/muxy/tree/main/docs/remote-server).
Read those files rather than guessing, and rather than re-fetching them over the
network — that's the point of having them here.

| File | What's in it |
| --- | --- |
| `reference/overview.md` | Endpoint, discovery, recommended client startup order |
| `reference/protocol.md` | The envelope: request / response / event |
| `reference/methods.md` | Every method, its params, and its result shape |
| `reference/events.md` | Server-pushed events and payloads |
| `reference/data-objects.md` | Project, Worktree, Workspace, Notification, cells, files |
| `reference/pairing.md` | authenticate / pair / register flow |
| `reference/setup.md` | Port, security model, **error code table** |

`upstream.json` records which upstream commit this copy came from.

## Update step (7-day gate)

```bash
.agents/skills/muxy-remote-protocol/scripts/refresh.sh
```

Run it when you start work on the remote layer. It is cheap and usually silent:
if it checked within the last 7 days it prints one line and exits without
touching the network. Past 7 days it makes a single API call to see whether any
commit has touched `docs/remote-server`, and only downloads when the answer is
yes.

```bash
refresh.sh            # honour the 7-day gate (what you normally want)
refresh.sh --force    # check right now, ignore the timer
refresh.sh --status   # freshness only; no network, writes nothing
```

Exit codes are the interface:

| Code | Meaning | What to do |
| --- | --- | --- |
| `0` | Fresh, or checked and unchanged | Carry on |
| `1` | **Docs changed and were re-vendored** | Re-read the listed files before trusting this SKILL.md, then commit `reference/` + `upstream.json` |
| `2` | Couldn't check (no `gh`, no network, bad auth) | Work from the vendored copy; note it may be stale |

On exit `1` the script names which of the seven files actually differ and by how
many lines, so you re-read those instead of all of them. A changed spec is also
the cue to run the drift check, since a documented change usually means a real
one: `.agents/skills/tracking-muxy-mobile-api-changes/scripts/muxy-drift.sh`.

### Why the state is split in two

`upstream.json` is committed — it says which upstream commit `reference/` was
taken from, so it changes only when the docs genuinely change and it diffs
cleanly. `.last-check` is a gitignored timestamp, because it is per-machine and
would otherwise dirty the tree on every routine check. Don't merge them.

Note the sha is of the *directory path*, not the files. Upstream can commit to
`docs/remote-server` without changing any of the seven docs (a rename, a file we
don't vendor), so the script compares content too and will tell you when a new
commit turned out to mean nothing.

## Quick reference

Details in `reference/`; these are the rules that bite.

**Envelope.** Every frame is `{"type": …, "payload": {…}}` with `type` one of
`request`, `response`, `event`.

```json
{"type":"request","payload":{"id":"req-1","method":"getWorkspace",
 "params":{"type":"getWorkspace","value":{"projectID":"…"}}}}
```

**`params.type` must equal `method`.** A mismatch is a `400`. Methods without
parameters send `params: null`.

**One response per request, except `terminalInput`,** which is fire-and-forget
and produces no response at all. Don't wait on it.

**Exactly one of `result` or `error`;** the unused key is omitted, not null.

**Event name and payload discriminator often differ.** `notificationReceived`
carries `data.type` `notification`, `projectsChanged` carries `projects`,
`themeChanged` carries `deviceTheme`. Never assume they match.

**Wire conventions.** JSON, UTF-8, ISO-8601 dates, UUIDs as strings, colours as
`0xRRGGBB` integers. Port `4865` (`4866` in dev builds), Bonjour `_muxy._tcp`.
Everything requires auth before any other RPC.

**Error codes** (full table in `reference/setup.md`):

| Code | Meaning |
| --- | --- |
| `400` | Invalid or mismatched params |
| `401` | Auth required, or unknown device |
| `403` | Pairing denied, wrong token, or **a file path outside the worktree root** |
| `404` | Not found |
| `500` | Internal error |
| `502`–`504` | Extension-only: threw / unavailable / timed out |

That `403` gloss is the documented answer to path safety for the `files*`
methods — worktree-rooted validation is the contract, not something to invent.

## What the spec does not cover

Verified absent across all seven pages, not merely undocumented:

- **No protocol version.** No field, anywhere, in any envelope.
- **No capability discovery.** A server can't say what it implements; a client
  can't ask.
- **No defined behaviour for an unimplemented method.** There's no `501` in the
  error table, and muxy's implementation drops the frame rather than replying,
  so the caller hangs until its own timeout.

Don't go looking for these — they aren't hidden, they're missing. The
consequences for this fork, and a drafted ask to the maintainers, are in
`docs/muxy-protocol-asks.md`.

## Related

- `.agents/skills/tracking-muxy-mobile-api-changes/` — detecting when the phone
  app can send something this server can't answer, and what to do about it.
- `.agents/skills/syncing-muxy-fork-with-upstream/` — rebasing the fork onto
  upstream Supacode, a separate concern from this protocol.

## Pitfalls

- Don't re-fetch these docs ad hoc when `reference/` is right here. Run
  `refresh.sh` instead, so the vendored copy and its recorded sha stay in step.
- Don't commit `.last-check`. It's gitignored for a reason.
- Don't treat exit `2` as failure. It means unknown, not stale — the vendored
  copy is still the best available answer.
- Don't assume a new upstream commit means new content; the script checks.
- Don't trust this SKILL.md's quick reference over `reference/` if they ever
  disagree. The vendored spec wins; fix the summary.
