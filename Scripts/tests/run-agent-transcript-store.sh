#!/bin/bash
# AgentTranscriptStore regression (real AgentTranscriptStore.swift + AgentTurnTrace.swift + AgentPrivacyGuard.swift + AgentTimelineModels.swift):
# Verifies messageDigest invalidates and persists updates to timelineSegments, turnTelemetryLabel, harnessTrace,
# toolResults payload changes (same count), prefix/mid-string content edits, attachmentHistoryContext, and remove+re-upsert.
set -euo pipefail
cd "$(dirname "$0")/../.."
for d in /Volumes/MAC/CodeTunerBuild /Volumes/MicroCodeBuild; do [ -d "$d" ] && export TMPDIR="$d/tmp" && break; done
mkdir -p "${TMPDIR:-/tmp}"
out_dir=$(mktemp -d "${TMPDIR:-/tmp}/microcode-transcript.XXXXXX")
trap 'rm -rf "$out_dir"' EXIT
swiftc -parse-as-library \
  Sources/MicroCodeAgentKit/AgentTimelineModels.swift \
  MicroCode/Services/AgentCore/AgentTurnTrace.swift \
  MicroCode/Services/AgentCore/AgentPrivacyGuard.swift \
  MicroCode/Services/AgentTranscriptStore.swift \
  Scripts/tests/agent-transcript-store-regression.swift \
  -o "$out_dir/agent-transcript-store"
"$out_dir/agent-transcript-store"
