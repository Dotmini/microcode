#!/bin/bash
# Tool approval regression (real ToolApprovalModels.swift): read-only tools, read-only shell,
# shell-injection rejection, command-prefix allowlists, and removal of 60s timeout.
set -euo pipefail
cd "$(dirname "$0")/../.."
for d in /Volumes/MAC/CodeTunerBuild /Volumes/MicroCodeBuild; do [ -d "$d" ] && export TMPDIR="$d/tmp" && break; done
mkdir -p "${TMPDIR:-/tmp}"
out_dir=$(mktemp -d "${TMPDIR:-/tmp}/microcode-toolapproval.XXXXXX")
trap 'rm -rf "$out_dir"' EXIT
swiftc -parse-as-library \
  MicroCode/Models/ToolApprovalModels.swift \
  Scripts/tests/tool-approval-regression.swift \
  -o "$out_dir/tool-approval"
"$out_dir/tool-approval"
