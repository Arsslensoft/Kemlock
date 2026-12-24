#!/usr/bin/env bash
# release-please tags a release but leaves mobile/pubspec.yaml's version to the owner, and both
# release builds take their version from the pubspec. This stops a forgotten edit:
#
#   check_release_version.sh             the pubspec's version is the one in .release-please-manifest.json
#                                        and, on a tag (GitHub's GITHUB_REF_TYPE), the tag is v<version>
#   check_release_version.sh <base-sha>  also: a change that moves the manifest's version from the
#                                        base commit's, a release's, raises the build number too
set -euo pipefail

cd "$(dirname "$0")/../.."

version_of() { sed -n 's/^version: *\([^+[:space:]]*\).*/\1/p'; }
build_of() { sed -n 's/^version: *[^+[:space:]]*+\([0-9][0-9]*\).*/\1/p'; }
released_of() { sed -n 's/.*"\." *: *"\([^"]*\)".*/\1/p'; }
fail() { echo "::error::$1"; exit 1; }

version="$(version_of < mobile/pubspec.yaml)"
build="$(build_of < mobile/pubspec.yaml)"
released="$(released_of < .release-please-manifest.json)"
[ -n "$version" ] && [ -n "$build" ] || fail "mobile/pubspec.yaml has no version of the form 1.2.3+4"
[ "$version" = "$released" ] ||
  fail "mobile/pubspec.yaml says $version and .release-please-manifest.json says $released: set the version in mobile/pubspec.yaml"

if [ "${GITHUB_REF_TYPE:-}" = tag ] && [ "${GITHUB_REF_NAME:-}" != "v$version" ]; then
  fail "The tag ${GITHUB_REF_NAME:-} is not v$version, the version in mobile/pubspec.yaml"
fi

if [ -n "${1:-}" ]; then
  # Read whole first: a base that can't be read stops the check instead of passing it
  base_pubspec="$(git show "$1:mobile/pubspec.yaml")"
  base_manifest="$(git show "$1:.release-please-manifest.json")"
  if [ "$(released_of <<<"$base_manifest")" != "$released" ]; then
    base_build="$(build_of <<<"$base_pubspec")"
    [ "$build" -gt "${base_build:-0}" ] ||
      fail "Release $version keeps build number $build: the stores need one above ${base_build:-0} (after the + in mobile/pubspec.yaml)"
  fi
fi
echo "Version $version, build $build."
