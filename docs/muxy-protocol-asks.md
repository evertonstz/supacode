# Draft: asking the Muxy maintainers about third-party server support

Not posted anywhere yet. This is a draft of what I'd send to the Muxy folks,
either as a GitHub Discussion on `muxy-app/muxy` or as an issue. Notes on how to
pitch it are at the bottom.

---

## Would you be open to other implementations of the remote server?

Hi — first off, thanks for actually documenting the remote protocol. The pages
under `docs/remote-server/` are genuinely good: the envelope rules, the error
code table in `setup.md`, per-method result shapes in `methods.md`. I've read a
lot of "protocols" that were really just a client and a server that happened to
agree, so having a written spec at all put me way ahead.

Here's where I'm coming from. I maintain a personal fork of Supacode (a macOS
terminal for running coding agents in git worktrees) that implements your remote
protocol server-side, so I can drive its terminals from the Muxy iOS app. It
works. Pairing, terminal streaming, VCS, pane ownership, the lot. The app
doesn't know or care that it isn't talking to Muxy.

What I've run into is that the protocol has no way for either side to say who it
is or what it can do, and that turns every change you ship into a silent break
for me. I want to ask about a few small, additive things that would fix that. I
don't think any of them require you to care about my fork specifically — the
first one is arguably a bug in your own setup too, which I'll explain.

### 1. Please answer every request, even if it's to say "I don't do that"

This is the one I care about most.

Right now `method` decodes straight into an enum, so a method the server doesn't
recognise fails to decode the whole envelope before `params` is even looked at.
The frame gets dropped, and no response goes back. From the phone's side the
request just never completes and eventually times out. The user sees a button
that does nothing — no error, no message, nothing in the UI to suggest what
happened. On my side the only trace is a line in the macOS log.

I hit this with the `files*` family. Those landed in mobile `ios-v2.5.0` back in
early August, my server has never implemented them, and the failure mode was a
file browser that just spun forever.

What I'd suggest, and I think it's a small change: decode `method` as a plain
string first, look it up, and if you don't recognise it, reply with an error
instead of dropping the frame. Something like `501` for "not implemented" —
your error table has a gap right there anyway. Then a rule in the spec that a
server must respond to every request (except `terminalInput`, which is already
documented as fire-and-forget), and a matching rule that a client seeing `501`
should hide or disable the feature rather than wait on it.

I want to be clear that I'm not asking you to loosen your decoding. I saw
`MuxyProtocolVariantTests` and the test asserting that unknown result and event
types reject — that's a deliberate choice and a good one. Keep all of it. This
is only about reading the method name before you decide the message is garbage,
so you have somewhere to send an error.

The reason I'd put this first even if you never care about third-party servers:
your own two clients already disagree with each other. The React Native app and
`ios-native` ship different method sets — `setClientTheme` only exists in the
native one, the `files*` family only in the RN one. So an older Muxy phone
against a newer Muxy desktop can land in exactly the same silent hang. Fixing it
once fixes it for everyone, retroactively, for every future change.

### 2. Let the server say what it supports

If you're open to it, I'd love a way for the server to advertise itself at
connect time. The natural place looks like the `pairing` result you already
return from `authenticateDevice` and `pairDevice`, since adding fields there is
backward compatible — both Swift's `Codable` and the TS client ignore keys they
don't know.

Something like:

```json
{
  "clientID": "...",
  "deviceName": "...",
  "protocolVersion": 2,
  "implementation": "supacode/0.10.8",
  "methods": ["listProjects", "getWorkspace", "..."],
  "capabilities": ["vcs.stage", "notifications"]
}
```

One thing I'd gently push on: a version number by itself won't actually describe
the situation. My server is behind you on some things and ahead on others. It
doesn't implement `files*`, but it does implement `listWorkspaces`,
`listProjectsByWorkspace` and `extensionRequest`, which neither of your clients
currently send. That's a partial overlap, not a point on a line, and if the only
thing I can report is an integer then I have to pick a number that's wrong in one
direction or the other.

A version for gross compatibility plus an explicit set for feature gating covers
both. And then the app can hide its Files tab against a server that doesn't do
files, instead of showing a button that leads nowhere.

### 3. Ship the protocol fixtures as golden files

You already generate these — `MuxyProtocolVariantTests` has `ProtocolSample`
corpora for params, results and events. If those were published as plain JSON,
any implementation could assert byte-level conformance in its own test suite.

Right now the best I can do is scrape your Swift enums and the mobile app's
TypeScript `MethodMap` with regexes and diff the names. It works, but it only
catches missing *names* — it can't tell me I've got a field spelled wrong or a
date encoded the wrong way. Golden files would turn that into a real conformance
check, and I don't think it costs you anything beyond writing them to disk.

### 4. A machine-readable schema, versioned per release

Related but bigger, so lower priority. You already ship
`docs/extensions/schema/manifest.schema.json`, so there's precedent in the repo.
The same treatment for the wire protocol — generated from `MuxyProtocol.swift`,
attached to releases — would make client and server codegen mechanical for
anyone building against it.

### 5. Some signal when the wire changes

Protocol changes are currently invisible in release notes, because they're app
releases and the protocol is an implementation detail inside them. I only found
the `files*` addition by diffing the mobile repo against my own server, four
weeks after it shipped.

A `docs/remote-server/CHANGELOG.md`, or even just a habit of calling it out in
release notes when a PR touches `MuxyShared/MuxyProtocol.swift`, would mean
implementers find out by being told instead of by noticing something broke.

### 6. Write down the forward-compatibility rules

I'd guess you already behave this way, but stating it makes it something I can
build on: unknown object fields are ignored rather than rejected, new fields are
additive and optional, and discriminator strings are never reused for a
different meaning. That last one especially — it's the assumption that makes
adding anything to this protocol safe.

### 7. Two small ones

Bonjour currently advertises `_muxy._tcp` with no metadata. A TXT record with
something like `v=2, impl=muxy/1.6.0` would let a client know what it's about to
talk to before it opens a socket.

And a namespace convention for non-official methods — a reserved `x-` prefix, or
vendor-dotted names like `supacode.archiveWorktree` — would stop anyone's local
additions from colliding with a method you add later. You've already solved the
adjacent problem for extensions, where the manifest declares `remoteMethods` and
Muxy proxies them so "the mobile app never needs to know which extensions are
installed". Same instinct, one level down.

---

Happy to send PRs for any of these rather than just filing requests, especially
1 and 3. And if the answer is that you'd rather keep the server side to
yourselves, that's completely fair — I'd still make the case for 1 on its own,
because I think it bites your own users.

---

## Notes to self on pitching this

Lead with 1 and 2 and let the rest ride as "if you're open to the direction". 1
is the only one that stands entirely on its own merits, because the RN vs
`ios-native` divergence means it's a live bug for their own users, not a favour
to me. Everything else is easier to say yes to once they've agreed the protocol
should be able to describe itself.

Ask the "are you open to third-party servers at all" question up front. If the
answer is no, that's worth knowing before investing in a long thread about
schema formats — and 1 survives a no.

Don't ask them to be more lenient in decoding. They have a test pinning strict
rejection of unknown result and event types (`unknownProtocolTypesFail`), so
that phrasing reads as "delete your test". Frame everything as additive.

Evidence worth having on hand if they push back:

- `files*` is 8 methods, documented in their own `methods.md`, shipped in
  `ios-v2.5.0` on 2026-08-02, and produces a silent hang against a server that
  doesn't implement it.
- Their two clients ship different method sets, which is what makes the silent
  hang reachable without any third party involved.
- `setup.md`'s error table has no code for "method not implemented".
- None of the seven `docs/remote-server/` pages mention version, capability,
  or unsupported-method behaviour. I checked; it's absent, not just undocumented.
