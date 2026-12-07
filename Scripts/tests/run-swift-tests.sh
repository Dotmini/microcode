#!/usr/bin/env bash
set -euo pipefail

# Runs the MicroCodeTests SwiftPM test target cleanly without pulling in the main executable's
# external Rust static-library linker flags (which are managed by build_dev.sh).
cd "$(dirname "$0")/../.."

SCRATCH_ARGS=()
if [ -n "${CODETUNER_BUILD_ROOT:-}" ]; then
    SCRATCH_ARGS=(--scratch-path "${CODETUNER_BUILD_ROOT}/swiftpm/$(basename "$PWD")")
elif [ -d "/Volumes/MAC/CodeTunerBuild" ]; then
    SCRATCH_ARGS=(--scratch-path "/Volumes/MAC/CodeTunerBuild/swiftpm/$(basename "$PWD")")
fi

# Build the implicit MicroCodePackageTests product so both SwiftPM native (Xcode 16 / Swift 6.0-6.2)
# and swiftbuild (Swift 6.4+) link the .xctest bundle without building the main MicroCode executable.
swift build ${SCRATCH_ARGS[@]+"${SCRATCH_ARGS[@]}"} --product MicroCodePackageTests
swift test ${SCRATCH_ARGS[@]+"${SCRATCH_ARGS[@]}"} --skip-build
