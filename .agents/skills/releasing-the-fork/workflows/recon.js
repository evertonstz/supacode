export const meta = {
  name: "fork_release_recon",
  description:
    "Read-only reconnaissance before porting the muxy fork onto upstream Supacode: one agent per fork-owned file reads upstream's diff for semantic drift, then a synthesis produces a prioritized port plan",
  phases: [{ title: "Scan" }, { title: "Synthesize" }],
};

// Two axes, because scanning only what the fork edits has a structural blind
// spot. The title regression that motivated this workflow originated in
// TabChrome.swift -- a file the fork has never modified and never will. A
// "files I own" scan cannot reach it by construction.
//
// OWNED: upstream files the fork also edits. Conflict and re-application risk.
// Everything under supacode/Infrastructure/Remote/ is additive and never
// conflicts, so it is deliberately absent here.
const OWNED_FILES = [
  "supacode/App/supacodeApp.swift",
  "supacode/Features/Terminal/BusinessLogic/WorktreeTerminalManager.swift",
  "supacode/Features/Terminal/Views/LayoutContentView.swift",
  "supacode/Infrastructure/Ghostty/GhosttySurfaceView.swift",
  "supacode/Infrastructure/Ghostty/GhosttyRuntime.swift",
  "supacode/Features/Settings/Views/SettingsView.swift",
  "SupacodeSettingsFeature/Views/SettingsSection.swift",
];

// DEPENDENCY: upstream files the fork only READS. It never edits these, so they
// never conflict and never appear in a rebase -- which is exactly why a meaning
// change here lands silently. This is where the expensive bugs come from.
const DEPENDENCY_FILES = [
  "supacode/Features/Terminal/Content/TabChrome.swift",
  "supacode/Features/Terminal/Content/TabContent.swift",
  "supacode/Features/Terminal/Models/PaneLayout.swift",
  "supacode/Features/Terminal/Models/SplitTree.swift",
  "supacode/Features/Terminal/BusinessLogic/WorktreeContentHost.swift",
  "supacode/Features/Terminal/Reducer/LayoutFeature.swift",
];

const base = args && typeof args.base === "string" ? args.base : null;
const head = args && typeof args.head === "string" ? args.head : "main";

// Scan agents read one diff each and answer a narrow question, so they do not
// need the session's top model -- 13 of the 14 agents here are scans, and they
// dominate the bill. Synthesis is left untagged (it inherits the session model)
// because it does the cross-file reasoning: in the drill it caught a scan
// agent's wrong conclusion by comparing four files, which is the single most
// valuable step in the run.
//
// Do NOT drop this to the cheapest tier without re-running the drill. The scans
// are not pure transcription -- one of them found the ungated-toolbar bug that
// a green build, green lint, green tests, and a clean ocr review all missed.
//
// Environment-specific by nature. Override per run with args.scanModel. An
// explicit model the registry lacks THROWS rather than falling back, so change
// this to a provider/id that exists in your session. To centralize routing
// instead, define ~/.pi/workflows/model-tiers.json and swap this for
// { tier: "small" } -- but note that file also redirects the implicit `medium`
// route every untagged agent in every workflow uses.
const SCAN_MODEL =
  args && typeof args.scanModel === "string" ? args.scanModel : "anthropic/claude-sonnet-4-5";
function bounded(list, limit) {
  return list.slice(0, limit).map(String);
}
// Presence, not length, decides. scripts/recon-args.sh pre-filters these to the
// files upstream actually touched, and an empty result means "scan nothing" --
// treating [] as "unset" would fall back to the defaults and scan everything,
// which is precisely backwards.
const owned = bounded(
  args && Array.isArray(args.ownedFiles) ? args.ownedFiles : OWNED_FILES,
  12,
);
const dependencies = bounded(
  args && Array.isArray(args.dependencyFiles) ? args.dependencyFiles : DEPENDENCY_FILES,
  12,
);
// One flat bounded work list; both axes are independent and fan out together.
const units = owned
  .map((file) => ({ file: file, kind: "owned" }))
  .concat(dependencies.map((file) => ({ file: file, kind: "dependency" })));

if (!base) {
  return {
    status: "incomplete",
    reason:
      "args.base is required: the upstream commit the fork last sat on (git merge-base or the pre-sync main sha).",
    ledger: [],
  };
}

if (units.length === 0) {
  // Upstream touched none of the fork's files. Spending a synthesis agent to
  // summarize an empty ledger would only invent reassurance.
  return {
    status: "nothing-to-scan",
    base: base,
    head: head,
    reason:
      "Upstream changed none of the fork's owned or dependency files in this range, so there is no port surface to review.",
    ledger: [],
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

const OWNED_STEPS = [
  "The fork EDITS this file, so its additions must survive upstream's changes.",
  "",
  "Steps:",
  "  1. `git diff BASE..HEAD_REF -- FILE` for upstream's changes.",
  "  2. `git diff HEAD_REF..HEAD -- FILE` for what the fork adds here.",
  "  3. Decide whether upstream's changes break, duplicate, or silently neutralize",
  "     the fork's additions.",
].join("\n");

const DEPENDENCY_STEPS = [
  "The fork NEVER edits this file -- it only reads the types defined here from",
  "supacode/Infrastructure/Remote/. So this file will never conflict during a",
  "rebase and will never show up in the port's compiler errors. That is exactly",
  "why a change here is dangerous: it lands completely silently.",
  "",
  "Steps:",
  "  1. `git diff BASE..HEAD_REF -- FILE` for upstream's changes.",
  "  2. `grep -rn '<changed type or member>' supacode/Infrastructure/Remote/` to",
  "     see whether the remote layer actually reads what changed.",
  "  3. Decide whether a value the remote layer reads still MEANS the same thing.",
  "     A field that kept its name and type but changed meaning is the finding.",
].join("\n");

phase("Scan");
const scans = await parallel(
  units.map((unit, index) => () =>
    agent(
      [
        SHARED,
        "",
        "Your single file: " + unit.file,
        "Relationship: the fork " + (unit.kind === "owned" ? "EDITS" : "only READS") + " it.",
        "",
        (unit.kind === "owned" ? OWNED_STEPS : DEPENDENCY_STEPS)
          .split("BASE").join(base)
          .split("HEAD_REF").join(head)
          .split("FILE").join(unit.file),
        "",
        "Report only what is true for THIS file. If upstream did not touch it, or",
        "touched it harmlessly, say so plainly -- a clean file is a useful result,",
        "and inventing a risk is worse than reporting none.",
      ].join("\n"),
      {
        label: "scan:" + index + ":" + unit.kind + ":" + unit.file,
        model: SCAN_MODEL,
        schema: {
          type: "object",
          properties: {
            file: { type: "string" },
            kind: { type: "string", enum: ["owned", "dependency"] },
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
          required: ["file", "kind", "upstreamChanged", "risk", "findings"],
        },
      },
    ),
  ),
);

// Every requested unit keeps its identity, including the ones that failed.
const ledger = units.map((unit, index) => ({
  file: unit.file,
  kind: unit.kind,
  status: scans[index] === null ? "failed" : "scanned",
  result: scans[index],
}));
const failed = ledger.filter((e) => e.status === "failed").map((e) => e.file);
log(
  "Scanned " + (units.length - failed.length) + "/" + units.length + " files (" +
    owned.length + " owned, " + dependencies.length + " dependency)" +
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
    "Weight kind='dependency' findings heavily. Those files never conflict and",
    "never appear in the port's compiler errors, so nothing downstream will",
    "catch them if you do not flag them here.",
    "",
    "Cross-reference the two axes: a dependency file whose meaning changed is",
    "only a real problem if some owned file or the remote layer reads it. Say",
    "which reader is affected, or say the change looks unused.",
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

return {
  base,
  head,
  scanModel: SCAN_MODEL,
  scannedCount: units.length - failed.length,
  ownedCount: owned.length,
  dependencyCount: dependencies.length,
  failed,
  ledger,
  plan,
};
