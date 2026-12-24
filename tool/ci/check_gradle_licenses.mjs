// Checks that the licence of every Android library Klavidor ships with can be combined with the
// AGPL-3.0-only (LICENSE), as check_licenses.mjs does for the Dart packages.
//
//   ./gradlew -q :app:dependencies --configuration releaseRuntimeClasspath > deps.txt   # in mobile/android
//   node tool/ci/check_gradle_licenses.mjs deps.txt
//
// It reads the release build's resolved libraries from Gradle's own report, then each one's licences
// from its POM in Gradle's cache ($GRADLE_USER_HOME or ~/.gradle), or from the parent POM that states
// them. No plugin is added to the build. A library with no licence it can tell, or one outside the
// list, fails the check.
//
// Google's ML Kit and Play services are not free software. The store build ships them on purpose
// (the free build holds none: mobile/tool/release/check_free.dart), so their terms pass for their own
// groups only, and are printed every run.

import { existsSync, readdirSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

const ALLOWED = [
  /apache[^]*2(\.0)?|apache\.org\/licenses\/LICENSE-2\.0/i,
  /\bMIT\b|opensource\.org\/licenses\/mit/i,
  /\bBSD[- ](2|3)\b|opensource\.org\/licenses\/BSD-(2|3)/i,
];

const GOOGLE_TERMS = /Android Software Development Kit License|ML Kit Terms of Service/i;
const GOOGLE_CLOSED_GROUPS = new Set(["com.google.android.gms", "com.google.android.odml", "com.google.mlkit"]);

/** Groups whose POMs state no licence, and the one they are under. */
const UNSTATED = { "io.flutter": "BSD-3-Clause (the Flutter engine and embedding)" };

/** The libraries of a `gradlew dependencies` report, as `group:artifact:version`, and the lines it couldn't resolve. */
function libraries(report) {
  const found = new Set();
  const failed = [];
  for (const line of report.split(/\r?\n/)) {
    const entry = /(?:\+---|\\---) (.+)$/.exec(line)?.[1];
    if (!entry) continue;
    if (/ FAILED$/.test(entry)) {
      failed.push(entry);
      continue;
    }
    // (c) is a constraint on a version and (n) is not resolved: neither is a library of the build
    if (/ \((c|n)\)$/.test(entry) || entry.startsWith("project ")) continue;
    const [asked, resolved] = entry.replace(/ \(\*\)$/, "").split(" -> ");
    if (resolved?.startsWith("project ")) continue;
    const parts = resolved?.includes(":") ? resolved.split(":") : [...asked.split(":").slice(0, 2), resolved ?? asked.split(":")[2]];
    if (parts.length === 3 && parts.every(Boolean)) found.add(parts.join(":"));
    else failed.push(entry);
  }
  return { libraries: [...found].sort(), failed };
}

const cache = join(process.env.GRADLE_USER_HOME ?? join(homedir(), ".gradle"), "caches", "modules-2", "files-2.1");

function pom(group, artifact, version) {
  const dir = join(cache, group, artifact, version);
  if (!existsSync(dir)) return null;
  for (const hash of readdirSync(dir)) {
    const file = join(dir, hash, `${artifact}-${version}.pom`);
    if (existsSync(file)) return readFileSync(file, "utf8").replace(/<!--[^]*?-->/g, "");
  }
  return null;
}

const tag = (xml, name) => new RegExp(`<${name}>\\s*([^<]*?)\\s*</${name}>`).exec(xml)?.[1];

/** The licences a POM or its parents state, each as "name url"; null when a POM isn't in the cache. */
function licences(group, artifact, version, depth = 0) {
  const xml = pom(group, artifact, version);
  if (xml === null) return null;
  const stated = [...xml.matchAll(/<license>([^]*?)<\/license>/g)].map(([, l]) => `${tag(l, "name") ?? ""} ${tag(l, "url") ?? ""}`.trim());
  if (stated.length > 0) return stated;
  const parent = /<parent>([^]*?)<\/parent>/.exec(xml)?.[1];
  if (!parent || depth > 5) return [];
  return licences(tag(parent, "groupId"), tag(parent, "artifactId"), tag(parent, "version"), depth + 1);
}

function main(argv) {
  if (argv.length !== 1) {
    console.error("usage: node tool/ci/check_gradle_licenses.mjs <gradlew dependencies report>");
    return 2;
  }
  const { libraries: found, failed } = libraries(readFileSync(argv[0], "utf8"));
  if (found.length === 0) {
    console.error(`no library read from ${argv[0]}: is it the report of the dependencies task?`);
    return 2;
  }
  const problems = failed.map((entry) => `not resolved: ${entry}`);
  const closed = [];
  for (const library of found) {
    const [group, artifact, version] = library.split(":");
    const stated = licences(group, artifact, version);
    if (stated === null) {
      problems.push(`${library}: its POM isn't in ${cache}`);
    } else if (stated.length === 0) {
      if (!UNSTATED[group]) problems.push(`${library}: states no licence`);
    } else {
      for (const licence of stated) {
        if (ALLOWED.some((pattern) => pattern.test(licence))) continue;
        if (GOOGLE_TERMS.test(licence) && GOOGLE_CLOSED_GROUPS.has(group)) closed.push(`${library}: ${licence}`);
        else problems.push(`${library}: ${licence} is not a licence AGPL-3.0-only can take`);
      }
    }
  }
  console.log(`${found.length} libraries read.`);
  for (const line of closed) console.log(`closed, the store build's: ${line}`);
  if (problems.length === 0) {
    console.log("Every other licence is one an AGPL-3.0-only program may carry.");
    return 0;
  }
  for (const problem of problems) console.log(process.env.GITHUB_ACTIONS ? `::error::${problem}` : `error: ${problem}`);
  return 1;
}

process.exitCode = main(process.argv.slice(2));
