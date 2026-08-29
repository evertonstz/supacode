export const meta = {
  name: "fork_release_recon",
  description:
    "Read-only reconnaissance before porting the muxy fork onto upstream Supacode: one agent per fork-owned file reads upstream's diff for semantic drift, then a synthesis produces a prioritized port plan",
  phases: [{ title: "Scan" }, { title: "Synthesize" }],
};

// The files upstream owns that the fork also modifies. Everything under
// supacode/Infrastructure/Remote/ is additive and never conflicts, so it is
// deliberately absent. Override via args.files when the blast radius changes.
const DEFAULT_FILES = [
  "supacode/App/supacodeApp.swift",
  "supacode/Features/Terminal/BusinessLogic/WorktreeTerminalManager.swift",
  "supacode/Features/Terminal/BusinessLogic/WorktreeContentHost.swift",
  "supacode/Features/Terminal/Views/LayoutContentView.swift",
  "supacode/Features/Terminal/Reducer/LayoutFeature.swift",
  "supacode/Infrastructure/Ghostty/GhosttySurfaceView.swift",
  "supacode/Infrastructure/Ghostty/GhosttyRuntime.swift",
  "supacode/Features/Settings/Views/SettingsView.swift",
  "SupacodeSettingsFeature/Views/SettingsSection.swift",
];

const base = args && typeof args.base === "string" ? args.base : null;
const head = args && typeof args.head === "string" ? args.head : "main";
const requested =
  args && Array.isArray(args.files) && args.files.length > 0 ? args.files : DEFAULT_FILES;
// Bound the fan-out; this is a review aid, not an exhaustive audit.
const files = requested.slice(0, 16).map(String);

if (!base) {
  return {
    status: "incomplete",
    reason:
      "args.base is required: the upstream commit the fork last sat on (git merge-base or the pre-sync main sha).",
    files: [],
  };
}

const SHARED = [
  "You are doing READ-ONLY reconnaissance in the supacode repo at " + cwd + ".",
  "Do not edit, stage, commit, build, or run tests. Inspect only.",
  "",
  "Context: this is a personal fork carrying a muxy remote interface (a WebSocket",
  "server letting a paired phone drive terminals). It is about to be rebased onto",
  "upstream, and the remote layer must be ported onto whatever upstream changed.",
  "",
  "The dangerous change is NOT a deleted symbol -- the compiler catches those.",
  "It is a field or method that still exists and still typechecks but no longer",
  "MEANS what it meant. A real example from a previous sync: upstream moved a",
  "terminal's live title off the layout onto the content's observable chrome, so",
  "`TabItem.title` silently became 'the tab's creation-time name'. The fork kept",
  "reading it, compiled clean, and shipped stale titles to the phone.",
  "",
  "Tells worth hunting for:",
  "  - a new resolver/helper appearing beside a field, with upstream's own call",
  "    sites switching to it (the raw field is now an input, not the answer)",
  "  - state moving from a reducer/value type onto an @Observable object, which",
  "    also breaks anything relying on observation tracking to re-fire",
  "  - a stored property renamed, where the guard logic around it moved too",
  "  - an entry point deleted and replaced by a differently-shaped one",
].join("\n");

phase("Scan");
const scans = await parallel(
  files.map((file, index) => () =>
    agent(
      [
        SHARED,
        "",
        "Your single file: " + file,
        "",
        "Steps:",
        "  1. `git diff " + base + ".." + head + " -- " + file + "` for upstream's changes.",
        "  2. `git diff " + head + "..HEAD -- " + file + "` for what the fork adds here.",
        "  3. Decide whether upstream's changes alter the meaning of anything the",
        "     fork's additions depend on.",
        "",
        "Report only what is true for THIS file. If upstream did not touch it, or",
        "touched it harmlessly, say so plainly -- a clean file is a useful result,",
        "and inventing a risk is worse than reporting none.",
      ].join("\n"),
      {
        label: "scan:" + index + ":" + file,
        schema: {
          type: "object",
          properties: {
            file: { type: "string" },
            upstreamChanged: { type: "boolean" },
            risk: { type: "string", enum: ["none", "low", "high"] },
            findings: {
              type: "array",
              items: {
                type: "object",
                properties: {
                  symbol: { type: "string" },
                  whatChanged: { type: "string" },
                  whyItMatters: { type: "string" },
                  suggestedAction: { type: "string" },
                },
                required: ["symbol", "whatChanged", "whyItMatters", "suggestedAction"],
              },
            },
          },
          required: ["file", "upstreamChanged", "risk", "findings"],
        },
      },
    ),
  ),
);

// Every requested file keeps its identity, including the ones that failed.
const ledger = files.map((file, index) => ({
  file,
  status: scans[index] === null ? "failed" : "scanned",
  result: scans[index],
}));
const failed = ledger.filter((e) => e.status === "failed").map((e) => e.file);
log(
  "Scanned " + (files.length - failed.length) + "/" + files.length + " files" +
    (failed.length > 0 ? "; no coverage for: " + failed.join(", ") : ""),
);

phase("Synthesize");
const plan = await agent(
  [
    "Below is the complete per-file reconnaissance ledger for a fork port.",
    "Entries with status 'failed' are MISSING COVERAGE, not clean files: list",
    "them under unscannedFiles so a human knows to read them by hand. Never",
    "infer a finding for a file that was not scanned.",
    "",
    "Produce a port plan ordered by risk. Put anything that would compile",
    "cleanly while changing behavior at the top -- that class of bug survives",
    "a green build, a green lint, and a green test suite, so it is the only",
    "thing this recon exists to catch.",
    "",
    JSON.stringify(ledger),
  ].join("\n"),
  {
    label: "synthesize-port-plan",
    schema: {
      type: "object",
      properties: {
        summary: { type: "string" },
        orderedActions: {
          type: "array",
          items: {
            type: "object",
            properties: {
              file: { type: "string" },
              risk: { type: "string", enum: ["none", "low", "high"] },
              action: { type: "string" },
            },
            required: ["file", "risk", "action"],
          },
        },
        silentBreakCandidates: { type: "array", items: { type: "string" } },
        unscannedFiles: { type: "array", items: { type: "string" } },
      },
      required: ["summary", "orderedActions", "silentBreakCandidates", "unscannedFiles"],
    },
  },
);

return { base, head, scannedCount: files.length - failed.length, failed, ledger, plan };
