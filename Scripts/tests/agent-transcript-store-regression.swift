import Foundation

// Regression test compiling the REAL MicroCode/Services/AgentTranscriptStore.swift,
// MicroCode/Services/AgentCore/AgentTurnTrace.swift, MicroCode/Services/AgentCore/AgentPrivacyGuard.swift,
// and Sources/MicroCodeAgentKit/AgentTimelineModels.swift.
// Verifies that updating timelineSegments, turnTelemetryLabel, harnessTrace, toolResults content (same count),
// mid-string content (same length/suffix), or attachmentHistoryContext invalidates messageDigest and persists to disk.

enum AgentSessionScope: String {
    case ide = "ide"
    case ai = "ai"
}

struct SentAttachmentItem: Codable, Equatable, Hashable {
    let id: String
    let name: String
}

struct PersistedToolResult: Codable, Equatable, Hashable {
    let toolCallId: String
    let toolName: String
    let stringParams: [String: String]?
    let success: Bool
    let output: String
    let error: String?
}

struct AgentMessageData: Codable, Identifiable, Equatable, Hashable {
    let id: String
    let role: String
    let content: String
    let timestamp: Date
    var toolResults: [PersistedToolResult]? = nil
    var attachmentHistoryContext: String? = nil
    var attachments: [SentAttachmentItem]? = nil
    var turnTelemetryLabel: String? = nil
    var harnessTrace: AgentTurnTrace? = nil
    var timelineSegments: [AgentTimelineSegment]? = nil
}

struct ChatSession {
    let id: String
    var messages: [AgentMessageData]
}

func assertTrue(_ cond: Bool, _ msg: String) {
    if !cond {
        fputs("FAIL: \(msg)\n", stderr)
        exit(1)
    }
}

@main
struct AgentTranscriptStoreRegression {
    static func main() {
        let fm = FileManager.default
        let tempBase = fm.temporaryDirectory.appendingPathComponent("microcode-transcript-regression-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempBase) }

        let store = AgentTranscriptStore(baseDirectory: tempBase)
        let chatID = "chat-digest-regression"
        let scope: AgentSessionScope = .ide
        let fixedTime = Date(timeIntervalSince1970: 1_760_000_000)

        let prefixA = String(repeating: "A", count: 128)
        let prefixB = String(repeating: "B", count: 128)
        let sharedSuffix = String(repeating: "Z", count: 300)

        let initialTool = PersistedToolResult(
            toolCallId: "tc-1",
            toolName: "shell",
            stringParams: ["command": "swift test"],
            success: false,
            output: "initial failure",
            error: "exit 1"
        )
        let initialTrace = AgentTurnTrace(provider: "anthropic", model: "claude-sonnet-4-6")

        var msg = AgentMessageData(
            id: "msg-1",
            role: "assistant",
            content: prefixA + sharedSuffix,
            timestamp: fixedTime,
            toolResults: [initialTool],
            attachmentHistoryContext: "ctx-1",
            attachments: [SentAttachmentItem(id: "att-1", name: "spec.md")],
            turnTelemetryLabel: "1.2s · 100 tok",
            harnessTrace: initialTrace,
            timelineSegments: [.thought(id: "t1", content: "Initial thought", durationSeconds: 1)]
        )

        // 1. Initial upsert persists to disk
        assertTrue(store.upsert([msg], chatID: chatID, scope: scope) == 1, "initial upsert count should be 1")
        let loaded1 = store.loadRecent(chatID: chatID, scope: scope, limit: 10)
        assertTrue(loaded1.count == 1, "loadRecent should return 1 message")
        assertTrue(loaded1[0].timelineSegments == msg.timelineSegments, "initial timelineSegments must match")

        // 2. Updating ONLY timelineSegments (same id, role, content, toolResults.count, attachments) MUST persist!
        let digestBeforeTimeline = store.messageDigest(msg)
        msg.timelineSegments = [
            .thought(id: "t1", content: "Initial thought", durationSeconds: 1),
            .prose(id: "p1", text: "Inspected AgentTranscriptStore.swift"),
            .toolGroup(id: "g1", toolCallIds: ["tc-1"])
        ]
        assertTrue(store.messageDigest(msg) != digestBeforeTimeline, "timelineSegments change must alter messageDigest")
        _ = store.upsert([msg], chatID: chatID, scope: scope)
        let loaded2 = store.loadRecent(chatID: chatID, scope: scope, limit: 10)
        assertTrue(loaded2.first?.timelineSegments == msg.timelineSegments, "updated timelineSegments MUST persist to disk")

        // 3. Updating ONLY turnTelemetryLabel MUST persist!
        let digestBeforeTelemetry = store.messageDigest(msg)
        msg.turnTelemetryLabel = "4.8s · 1420 tok"
        assertTrue(store.messageDigest(msg) != digestBeforeTelemetry, "turnTelemetryLabel change must alter messageDigest")
        _ = store.upsert([msg], chatID: chatID, scope: scope)
        let loaded3 = store.loadRecent(chatID: chatID, scope: scope, limit: 10)
        assertTrue(loaded3.first?.turnTelemetryLabel == "4.8s · 1420 tok", "updated turnTelemetryLabel MUST persist to disk")

        // 4. Updating ONLY harnessTrace MUST persist!
        let digestBeforeTrace = store.messageDigest(msg)
        var updatedTrace = initialTrace
        updatedTrace.iterations = 3
        updatedTrace.note("retry.timeout")
        updatedTrace.end("verified")
        msg.harnessTrace = updatedTrace
        assertTrue(store.messageDigest(msg) != digestBeforeTrace, "harnessTrace change must alter messageDigest")
        _ = store.upsert([msg], chatID: chatID, scope: scope)
        let loaded4 = store.loadRecent(chatID: chatID, scope: scope, limit: 10)
        assertTrue(loaded4.first?.harnessTrace == updatedTrace, "updated harnessTrace MUST persist to disk")

        // 5. Updating ONLY toolResults content while keeping toolResults.count identical MUST persist!
        let digestBeforeToolEdit = store.messageDigest(msg)
        msg.toolResults = [
            PersistedToolResult(
                toolCallId: "tc-1",
                toolName: "shell",
                stringParams: ["command": "swift test"],
                success: true,
                output: "15 tests passed",
                error: nil
            )
        ]
        assertTrue(store.messageDigest(msg) != digestBeforeToolEdit, "toolResults payload change with same count must alter messageDigest")
        _ = store.upsert([msg], chatID: chatID, scope: scope)
        let loaded5 = store.loadRecent(chatID: chatID, scope: scope, limit: 10)
        assertTrue(loaded5.first?.toolResults?.first?.success == true, "updated toolResults success MUST persist")
        assertTrue(loaded5.first?.toolResults?.first?.output == "15 tests passed", "updated toolResults output MUST persist")

        // 6. Updating ONLY prefix of long content (same length and identical last 300 chars) MUST persist!
        let digestBeforeContentEdit = store.messageDigest(msg)
        msg = AgentMessageData(
            id: msg.id,
            role: msg.role,
            content: prefixB + sharedSuffix,
            timestamp: msg.timestamp,
            toolResults: msg.toolResults,
            attachmentHistoryContext: msg.attachmentHistoryContext,
            attachments: msg.attachments,
            turnTelemetryLabel: msg.turnTelemetryLabel,
            harnessTrace: msg.harnessTrace,
            timelineSegments: msg.timelineSegments
        )
        assertTrue(store.messageDigest(msg) != digestBeforeContentEdit, "mid/prefix content change with same count+suffix must alter messageDigest")
        _ = store.upsert([msg], chatID: chatID, scope: scope)
        let loaded6 = store.loadRecent(chatID: chatID, scope: scope, limit: 10)
        assertTrue(loaded6.first?.content.hasPrefix(prefixB) == true, "updated content prefix MUST persist to disk")

        // 7. Updating ONLY attachmentHistoryContext MUST persist!
        let digestBeforeCtx = store.messageDigest(msg)
        msg.attachmentHistoryContext = "ctx-2-updated"
        assertTrue(store.messageDigest(msg) != digestBeforeCtx, "attachmentHistoryContext change must alter messageDigest")
        _ = store.upsert([msg], chatID: chatID, scope: scope)
        let loaded7 = store.loadRecent(chatID: chatID, scope: scope, limit: 10)
        assertTrue(loaded7.first?.attachmentHistoryContext == "ctx-2-updated", "updated attachmentHistoryContext MUST persist")

        // 8. Unchanged message produces identical digest
        assertTrue(store.messageDigest(msg) == store.messageDigest(msg), "identical message must produce deterministic digest")

        // 9. Stale "streaming" message with empty content & nil toolResults but non-empty timelineSegments persists cleanly
        let streamingMsg = AgentMessageData(
            id: "streaming",
            role: "assistant",
            content: "   ",
            timestamp: fixedTime.addingTimeInterval(5),
            toolResults: nil,
            timelineSegments: [.thought(id: "t-stream", content: "Still reasoning", durationSeconds: nil)]
        )
        _ = store.upsert([streamingMsg], chatID: chatID, scope: scope)
        let loaded8 = store.loadRecent(chatID: chatID, scope: scope, limit: 10)
        assertTrue(loaded8.count == 2, "streaming entry should be persisted alongside msg-1")
        let recoveredStreaming = loaded8.first(where: { $0.id == "streaming" })
        assertTrue(recoveredStreaming != nil, "streaming entry must load from disk")
        let shouldSkip = (recoveredStreaming?.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            && (recoveredStreaming?.toolResults?.isEmpty ?? true)
            && (recoveredStreaming?.timelineSegments?.isEmpty ?? true)
        assertTrue(!shouldSkip, "stale streaming entry with non-empty timelineSegments MUST NOT be dropped on recovery")

        // 10. remove(chatID:scope:) followed IMMEDIATELY by totalMessageCount / upsert (no intervening ioQueue.sync)
        // must NEVER resurrect pre-removal manifest entries (exact sequence used by /compact).
        let compactChatID = "chat-compact-race"
        let oldA = AgentMessageData(id: "old-a", role: "user", content: "turn 1", timestamp: fixedTime)
        let oldB = AgentMessageData(id: "old-b", role: "assistant", content: "turn 2", timestamp: fixedTime.addingTimeInterval(1))
        let keepC = AgentMessageData(id: "keep-c", role: "user", content: "recent turn", timestamp: fixedTime.addingTimeInterval(2))
        _ = store.upsert([oldA, oldB, keepC], chatID: compactChatID, scope: scope)
        assertTrue(store.loadRecent(chatID: compactChatID, scope: scope, limit: 10).count == 3, "pre-compact should persist 3 messages")

        // Immediate remove -> totalMessageCount must be 0 without poisoning cache from still-queued disk delete
        store.remove(chatID: compactChatID, scope: scope)
        assertTrue(store.totalMessageCount(chatID: compactChatID, scope: scope) == 0, "totalMessageCount right after remove MUST be 0")

        // Immediate upsert (compaction summary timestamp strictly before keepC)
        let summaryTimestamp = keepC.timestamp.addingTimeInterval(-0.001)
        let summaryMsg = AgentMessageData(id: "summary-1", role: "assistant", content: "Compacted summary", timestamp: summaryTimestamp)
        let totalAfterCompact = store.upsert([summaryMsg, keepC], chatID: compactChatID, scope: scope)
        assertTrue(totalAfterCompact == 2, "immediate upsert after remove MUST report 2 messages, not resurrect old entries (got \(totalAfterCompact))")
        let reloadedCompact = store.loadRecent(chatID: compactChatID, scope: scope, limit: 10)
        assertTrue(reloadedCompact.map(\.id) == ["summary-1", "keep-c"], "compacted transcript must preserve [summary, keep] order without ghost entries (got \(reloadedCompact.map(\.id)))")
        assertTrue(store.totalMessageCount(chatID: compactChatID, scope: scope) == 2, "totalMessageCount after compaction reload MUST remain 2")

        // 11. remove(chatID:scope:) clears disk and digest cache so re-upsert after drain writes back cleanly
        store.remove(chatID: chatID, scope: scope)
        assertTrue(store.loadRecent(chatID: chatID, scope: scope, limit: 10).isEmpty, "removed chat must load empty")
        _ = store.upsert([msg], chatID: chatID, scope: scope)
        let reloadedAfterRemove = store.loadRecent(chatID: chatID, scope: scope, limit: 10)
        assertTrue(reloadedAfterRemove.count == 1 && reloadedAfterRemove[0].id == "msg-1", "re-upsert after remove must rewrite message to disk")

        print("AGENT TRANSCRIPT STORE REGRESSION: PASS")
    }
}
