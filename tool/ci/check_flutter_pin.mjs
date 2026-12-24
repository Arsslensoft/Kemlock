// Checks the Flutter version this repository pins: every place that names it names the same one, and each
// download of it is checked against the SHA-256 Flutter publishes for that version. The pull request checks
// don't build the containers that download it, so a wrong checksum would show only at a release.
//
//   node tool/ci/check_flutter_pin.mjs
//
// Renovate moves all of these together and merges by itself (.github/renovate.json5): keep the places it
// looks in step with PLACES.

import { readFileSync } from "node:fs";

import { annotate } from "./commits.mjs";

const RELEASES = "https://storage.googleapis.com/flutter_infra_release/releases/releases_linux.json";

// Each file that names the version, and how many times
const PLACES = {
  ".github/actions/setup-flutter/action.yml": 5,
  "CONTRIBUTING.md": 1,
  "docs/reproducible-builds.md": 1,
  "mobile/README.md": 1,
  "mobile/tool/docker/Containerfile": 2,
  "mobile/tool/docker/flutter.sh": 1,
  "mobile/tool/fdroid/com.arsslensoft.klavidor.yml": 3,
  "mobile/tool/release/Containerfile": 2,
};
const DOWNLOADS = ["mobile/tool/docker/Containerfile", "mobile/tool/release/Containerfile"];

const VERSION =
  /(?:flutter-|Flutter |Flutter SDK, version |--branch |kemlock-flutter:|flutter_linux_|flutter@)(\d+\.\d+\.\d+)/g;
const DOWNLOAD = /flutter_linux_(\d+\.\d+\.\d+)-stable\.tar\.xz[^"]*"([0-9a-f]{64}) {2}\/tmp\/flutter\.tar\.xz"/g;

const problems = [];
const versions = new Map();
for (const [file, count] of Object.entries(PLACES)) {
  const found = [...readFileSync(file, "utf8").matchAll(VERSION)].map((match) => match[1]);
  if (found.length !== count) problems.push(`${file} names a Flutter version ${found.length} times, not ${count}`);
  for (const version of found) versions.set(version, [...(versions.get(version) ?? []), file]);
}
if (versions.size !== 1) {
  const named = [...versions].map(([version, files]) => `${version} in ${[...new Set(files)].join(", ")}`);
  problems.push(`different Flutter versions are named: ${named.join("; ")}`);
}

const response = await fetch(RELEASES, { signal: AbortSignal.timeout(30_000) });
if (!response.ok) throw new Error(`${RELEASES} answered ${response.status}`);
const { releases } = await response.json();
for (const file of DOWNLOADS) {
  const downloads = [...readFileSync(file, "utf8").matchAll(DOWNLOAD)];
  if (downloads.length !== 1) problems.push(`${file} has ${downloads.length} checked downloads of Flutter, not 1`);
  for (const [, version, sha256] of downloads) {
    const release = releases.find((r) => r.channel === "stable" && r.version === version);
    if (!release) problems.push(`${file} downloads Flutter ${version}, which is not a stable release`);
    else if (release.sha256 !== sha256) {
      problems.push(`${file} expects ${sha256} for Flutter ${version}, and Flutter publishes ${release.sha256}`);
    }
  }
}

for (const problem of problems) annotate("error", problem);
if (problems.length === 0) console.log(`Flutter ${[...versions.keys()][0]} is named everywhere, with the published checksum.`);
process.exitCode = problems.length === 0 ? 0 : 1;
