#!/usr/bin/env node
// Gate: a committed bench record may name a filesystem location only if it is one of
// the documented ones below. A record is read on other machines, so a path that exists
// on one box only (a tool build directory, an overridden work dir) says nothing there
// and goes stale; benches record such a file by content hash + provenance, and paths
// inside a work dir relative to it.
//
//   node scripts/check-record-paths.mjs [file ...]     (default: every bench/*.json)
//
// Exits 1 listing each absolute path outside the allowlist. Wired into
// .github/workflows/charts.yml, which runs on every bench/*.json change.
import { readFileSync, readdirSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const REPO = join(dirname(fileURLToPath(import.meta.url)), "..");

// prefix → why a record may carry it
const ALLOWED = [
  [
    "/mnt/fcvm-btrfs/",
    "the documented default work mount (AGENTS.md: each bench's *_WORK default)",
  ],
  ["/mnt/fcvm-btrfs", "the same mount, named as a filesystem target (fs-bench, fs-iops-bench)"],
  ["/dev/", "a device node recorded as filesystem identity"],
  ["/tmp/", "an OS temp scaffold inside verbatim tool output"],
  ["/home/ubuntu", "the default home directory target of fs-iops-bench and tool output under it"],
  ["/usr/", "a system binary named in a method note (/usr/bin/time)"],
  ["/proc/", "a kernel interface named in a method note"],
  ["/work/", "the in-container mount of container-install-bench"],
  ["/node_modules/", "a package path yarn prints relative to its zip filesystem root"],
];

// Scope: a lint over what this repository's benches write, POSIX paths in JSON keys and
// string values. Windows paths and single-segment paths ("/x") are outside it.
//
// An absolute path: a "/" that does not continue a word, glob or relative path, followed
// by at least one "segment/" — so "a/b", "packages/*/src/index.ts", "(group)/docs/page.tsx"
// and "<pkg>/lib/x.js" are not candidates, and "/x/y", "PATH=/a/b:/c/d" and "file:/x/y"
// are. A URL's "//" never starts a candidate ("https://host/x", "bundled:///libs/x"):
// the first "/" is followed by another "/", not a segment, and the rest follow a "/".
const ABS = /(?<![A-Za-z0-9._~/@+*)\]>}-])\/(?:[A-Za-z0-9._@+-]+\/)+[A-Za-z0-9._@+-]*/g;

// A prefix allows itself and what lies under it, never a sibling that merely starts
// with the same characters ("/home/ubuntu" does not allow "/home/ubuntu2/x").
const allowed = (p) =>
  ALLOWED.some(([prefix]) => {
    const dir = prefix.replace(/\/+$/, "");
    return p === dir || p.startsWith(`${dir}/`);
  });

export function unlistedPaths(text) {
  const out = [];
  for (const m of text.matchAll(ABS)) if (!allowed(m[0])) out.push(m[0]);
  return out;
}

function strings(value, at, visit) {
  if (typeof value === "string") visit(value, at);
  else if (Array.isArray(value)) value.forEach((v, i) => strings(v, `${at}[${i}]`, visit));
  else if (value && typeof value === "object")
    for (const [k, v] of Object.entries(value)) {
      const here = at ? `${at}.${k}` : k;
      visit(k, `${here} (key)`);
      strings(v, here, visit);
    }
}

// --selftest: strings the scan must flag (true) or pass (false).
const SELFTEST = [
  ["/mnt/work/tools/bin/pnpm-tip", true],
  ["PATH=/usr/bin:/mnt/work/tools/bin", true],
  ["error at file:/mnt/work/x/y.js", true],
  ["/home/ubuntu2/build/pnpm", true],
  ["/mnt/fcvm-btrfs-old/job/tool", true],
  ["/mnt/fcvm-btrfs/x/y", false],
  ["/home/ubuntu/x/y", false],
  ["https://host/a/b", false],
  ["bundled:///libs/x/y", false],
  ["packages/*/src/index.ts", false],
  ["12:34/56/78", false],
];

function selftest() {
  const bad = SELFTEST.filter(([s, flag]) => unlistedPaths(s).length > 0 !== flag);
  const keyHits = [];
  strings({ files: { "/mnt/work/job/a.js": true } }, "", (s, at) => {
    if (unlistedPaths(s).length) keyHits.push(at);
  });
  if (keyHits.length !== 1) bad.push(["object key /mnt/work/job/a.js", true]);
  for (const [s, flag] of bad)
    console.error(`selftest: ${JSON.stringify(s)} should ${flag ? "" : "not "}be flagged`);
  if (bad.length) process.exit(1);
  console.log(`record paths selftest: ${SELFTEST.length + 1} cases pass`);
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  if (process.argv[2] === "--selftest") {
    selftest();
    process.exit(0);
  }
  const args = process.argv.slice(2);
  const files = args.length
    ? args
    : readdirSync(join(REPO, "bench"))
        .filter((f) => f.endsWith(".json"))
        .sort()
        .map((f) => join(REPO, "bench", f));
  const hits = [];
  for (const file of files) {
    const record = JSON.parse(readFileSync(file, "utf8"));
    strings(record, "", (s, at) => {
      for (const p of unlistedPaths(s)) hits.push({ file, at, path: p });
    });
  }
  if (hits.length) {
    for (const h of hits) console.error(`${h.file}: ${h.at}: ${h.path}`);
    console.error(
      `\n${hits.length} absolute path(s) outside the documented locations. Record the file by hash + ` +
        `provenance, or the path relative to the bench's work dir; a location every reader can ` +
        `resolve is added to ALLOWED in scripts/check-record-paths.mjs with its reason.`,
    );
    process.exit(1);
  }
  console.log(
    `record paths: ${files.length} records, no absolute path outside the documented locations`,
  );
}
