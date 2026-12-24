#!/usr/bin/env bash
# Builds the iOS app for the simulator, unsigned, for the CodeQL scan of its Swift (codeql.yml).
# Run it from mobile/, after flutter build ios --config-only. It is run twice with the same settings,
# so that the second time only what was deleted in between is compiled.
#
# The last three settings are the ones CodeQL's own build tool uses: with them on, Xcode compiles
# Swift inside its own process or takes it from a cache, and CodeQL sees no compiler to trace.
set -euo pipefail

# Xcode doesn't build the Pods-Runner framework Runner links on its own here, so its scheme is first.
for scheme in Pods-Runner Runner; do
  xcodebuild build -workspace ios/Runner.xcworkspace -scheme "$scheme" -configuration Debug -quiet \
    -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$PWD/build/codeql" \
    ARCHS="$(uname -m)" ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO \
    COMPILATION_CACHE_ENABLE_CACHING=NO SWIFT_ENABLE_COMPILE_CACHE=NO SWIFT_USE_INTEGRATED_DRIVER=NO
done
