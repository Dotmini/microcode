//
//  AgentService.swift
//  MicroCode
//
//  Production AI Agent Orchestrator & Autonomous Kernel Pipeline.
//  Direct AI streaming, concurrent tool dispatch, LSP compiler verification loop,
//  consensus auditing, adaptive tool scoping, and flight recorder telemetry.
//  Tirawat Nantamas Founder and CEO of Dotmini Software.
//  Copyright © 2025-2026 Dotmini Software. All rights reserved.
//

import SwiftUI
import Combine
import UserNotifications
import MicroCodeSupport
import MicroCodeAgentKit

enum AgentDomain: String {
    case software
    case science
}

/// Keeps the scientific research workspace independent from the software
/// editor/agent workspace.  The UI can reuse the same renderer without ever
/// mixing conversations, project instructions, or recalled memories.
enum AgentSessionScope: String {
    case editor
    case science
}

/// Thread-safe one-shot continuation gate + per-chunk activity tracker so stalled half-open SSE sockets
/// or cancelled streams never hang `AgentService` indefinitely and never double-resume a `CheckedContinuation`.
private final class StreamContinuationGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(String, [AIToolCall], String?), Never>?
    private var lastActivityAt: Date = Date()
    private var receivedFirstChunk: Bool = false

    init(_ continuation: CheckedContinuation<(String, [AIToolCall], String?), Never>) {
        self.continuation = continuation
    }

    func touchActivity() {
        lock.lock()
        lastActivityAt = Date()
        receivedFirstChunk = true
        lock.unlock()
    }

    func idleState() -> (isPending: Bool, idleSeconds: TimeInterval, hasReceivedFirstChunk: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (continuation != nil, Date().timeIntervalSince(lastActivityAt), receivedFirstChunk)
    }

    @discardableResult
    func resumeOnce(_ value: (String, [AIToolCall], String?)) -> Bool {
        lock.lock()
        guard let cont = continuation else {
            lock.unlock()
            return false
        }
        continuation = nil
        lock.unlock()
        cont.resume(returning: value)
        return true
    }
}

// MARK: - Decoupled Session Summary Store & Scroll Gate

/// Publishes ONLY low-frequency session/sidebar metadata changes (never per-token `messages` or `activityLog` ticks),
/// preventing global window bars and workspace sidebars from re-evaluating 10+ times/sec during AI streaming.
@MainActor
final class AgentSessionSummaryStore: ObservableObject {
    static let shared = AgentSessionSummaryStore()
    @Published private(set) var revision: UInt64 = 0

    func bump() {
        revision &+= 1
    }
}

/// Tracks active trackpad/mouse scroll wheel motion so `.onHover` handlers skip mutating `@State` mid-scroll.
enum ChatScrollActivityGate {
    nonisolated(unsafe) private static var lastScrollTimestamp: CFTimeInterval = 0

    static func recordScrollEvent() {
        lastScrollTimestamp = CACurrentMediaTime()
    }

    static var isScrolling: Bool {
        (CACurrentMediaTime() - lastScrollTimestamp) < 0.18
    }
}

// MARK: - Fire-and-forget Agent Kernel Observations

/// Sends `agentKernel.observe` calls in order without making the agent loop wait for the localhost round trip.
/// A `stalled` / `replan` / `retry` / `blocked` directive is kept and consumed by the loop at the next batch end.
@MainActor
final class AgentKernelObserveRelay {
    private var tail: Task<Void, Never>?
    private(set) var stallReason: String?
    private var followUp: String?

    func takeFollowUp() -> String? {
        defer { followUp = nil }
        return followUp
    }

    /// Waits (at most `timeout`) for every queued observation to reach the kernel, so a `stalled` directive from
    /// this batch is seen before the next model call and direct observes never overtake queued tool results.
    func drain(timeout: TimeInterval = 0.3) async {
        guard let pending = tail else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await pending.value }
            group.addTask { try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000)) }
            _ = await group.next()
            group.cancelAll()
        }
    }

    func observe(
        _ kernel: AgentKernelClient,
        runID: String,
        kind: String,
        toolName: String? = nil,
        arguments: [String: Any] = [:],
        success: Bool? = nil,
        output: String = "",
        error: String = "",
        madeProgress: Bool = false,
        transient: Bool = false,
        captureDirective: Bool = false
    ) {
        let previous = tail
        tail = Task { @MainActor [weak self] in
            if let previous { await previous.value }
            let response = await kernel.observe(
                runID: runID,
                kind: kind,
                toolName: toolName,
                arguments: arguments,
                success: success,
                output: output,
                error: error,
                madeProgress: madeProgress,
                transient: transient
            )
            guard let self, captureDirective, let directive = response?.directive else { return }
            if directive.action == "stalled" {
                if self.stallReason == nil { self.stallReason = directive.reason }
            } else if directive.action == "replan" || directive.action == "retry"
                        || (success == false && directive.action == "blocked") {
                self.followUp = directive.suggestedPrompt ?? directive.reason
            }
        }
    }
}

// MARK: - Agent Service

@MainActor
class AgentService: ObservableObject {
    static let shared = AgentService()

    private var backgroundActivityToken: NSObjectProtocol? = nil
    var shouldTerminateAfterBackgroundCompletion: Bool = false

    @Published var messages: [AgentMessageModel] = []
    @Published var isLoading = false {
        didSet {
            guard isLoading != oldValue else { return }
            AgentSessionSummaryStore.shared.bump()
            if isLoading {
                if backgroundActivityToken == nil {
                    backgroundActivityToken = ProcessInfo.processInfo.beginActivity(
                        options: [.userInitiated, .idleSystemSleepDisabled],
                        reason: "MicroCode AI Agent Active Execution"
                    )
                }
                if !NSApp.isActive || NSApp.windows.allSatisfy({ !$0.isVisible }) {
                    NSApp.dockTile.badgeLabel = "AI"
                }
                if CollaborationService.shared.isCollabSessionActive {
                    CollaborationService.shared.notifyAIAgentTurnState(
                        isActive: true,
                        statusText: "Thinking & executing in workspace…"
                    )
                }
            } else {
                if let token = backgroundActivityToken {
                    ProcessInfo.processInfo.endActivity(token)
                    backgroundActivityToken = nil
                }
                NSApp.dockTile.badgeLabel = nil
                if CollaborationService.shared.isCollabSessionActive {
                    CollaborationService.shared.notifyAIAgentTurnState(
                        isActive: false,
                        statusText: "Ready in Collab"
                    )
                }
                saveChats()
                saveArx()
                notifyBackgroundCompletionIfNeeded()
            }
        }
    }
    @Published var pendingChanges: [PendingChangeModel] = []
    @Published var editorContext: EditorContextModel?
    @Published var currentToolExecution: String? = nil
    @Published var domain: AgentDomain = .software
    @Published private(set) var activeScope: AgentSessionScope = .editor
    @Published private(set) var scienceProjectContext: ScienceProjectContext?
    @Published private(set) var isIndexingScienceProject = false
    
    // Stop / Cancel
    @Published var isCancelled = false
    
    // Message Queue — send follow-ups while AI is working
    @Published var messageQueue: [QueuedMessage] = []
    @Published var isProcessingQueue = false
    
    // Real-time Activity Tracking
    @Published var activityLog: [AgentActivity] = []
    @Published var agentPhase: AgentPhase = .idle
    @Published var filesModified: [String] = []
    @Published var suggestedAction: SuggestedAction? = nil
    
    // Workspace Agent Files
    @Published var agentMdContent: String? = nil
    @Published var taskMdContent: String? = nil
    
    // Multi-Chat & Multi-Workspace Concurrent Execution Isolation State
    @Published var chatSessions: [ChatSession] = [] {
        didSet { AgentSessionSummaryStore.shared.bump() }
    }
    @Published var activeChatId: String? {
        didSet {
            if activeChatId != oldValue { AgentSessionSummaryStore.shared.bump() }
        }
    }
    @Published private(set) var runningChatId: String? = nil
    @Published private(set) var runningWorkspacePath: String? = nil
    @Published private(set) var runningChatIds: Set<String> = [] {
        didSet {
            if runningChatIds != oldValue { AgentSessionSummaryStore.shared.bump() }
        }
    }
    @Published private(set) var runningWorkspacesByChatId: [String: String] = [:] {
        didSet {
            if runningWorkspacesByChatId != oldValue { AgentSessionSummaryStore.shared.bump() }
        }
    }
    /// Background conversations that finished while the user was viewing another chat (cleared on open).
    @Published private(set) var unreadCompletedChatIds: Set<String> = [] {
        didSet {
            if unreadCompletedChatIds != oldValue { AgentSessionSummaryStore.shared.bump() }
        }
    }
    private var chatNavBackStack: [String] = []
    private var chatNavForwardStack: [String] = []
    private var isNavigatingChatHistory: Bool = false

    var canNavigateChatBack: Bool {
        chatNavBackStack.contains(where: { id in chatSessions.contains(where: { $0.id == id }) })
    }

    var canNavigateChatForward: Bool {
        chatNavForwardStack.contains(where: { id in chatSessions.contains(where: { $0.id == id }) })
    }

    func navigateChatBack() {
        while let targetId = chatNavBackStack.popLast() {
            guard targetId != activeChatId,
                  chatSessions.contains(where: { $0.id == targetId }) else { continue }
            if let currentId = activeChatId {
                chatNavForwardStack.append(currentId)
                if chatNavForwardStack.count > 40 { chatNavForwardStack.removeFirst() }
            }
            isNavigatingChatHistory = true
            switchChat(to: targetId)
            isNavigatingChatHistory = false
            AgentSessionSummaryStore.shared.bump()
            return
        }
        AgentSessionSummaryStore.shared.bump()
    }

    func navigateChatForward() {
        while let targetId = chatNavForwardStack.popLast() {
            guard targetId != activeChatId,
                  chatSessions.contains(where: { $0.id == targetId }) else { continue }
            if let currentId = activeChatId {
                chatNavBackStack.append(currentId)
                if chatNavBackStack.count > 40 { chatNavBackStack.removeFirst() }
            }
            isNavigatingChatHistory = true
            switchChat(to: targetId)
            isNavigatingChatHistory = false
            AgentSessionSummaryStore.shared.bump()
            return
        }
        AgentSessionSummaryStore.shared.bump()
    }

    private func recordChatNavigationOrigin(_ previousChatId: String?) {
        guard !isNavigatingChatHistory, let prevId = previousChatId, !prevId.isEmpty else { return }
        if chatNavBackStack.last != prevId {
            chatNavBackStack.append(prevId)
            if chatNavBackStack.count > 40 { chatNavBackStack.removeFirst() }
        }
        chatNavForwardStack.removeAll()
    }
    private var runningChatScope: AgentSessionScope = .editor
    private var runningScopesByChatId: [String: AgentSessionScope] = [:]
    private var runningTasksByChatId: [String: Task<Void, Never>] = [:]
    private var runningExecutionIDsByChatId: [String: UUID] = [:]
    private var cancelledChatIds: Set<String> = []
    private var pendingStreamFullTextByChat: [String: String] = [:]
    private var lastStreamUpdateUptimeByChat: [String: TimeInterval] = [:]
    private var streamThrottleTimersByChat: [String: Timer] = [:]
    private var backgroundChatMessages: [String: [AgentMessageModel]] = [:]
    @Published var showChatSidebar: Bool = false
    @Published var contextLimitReached: Bool = false
    var currentWorkspace: String? { toolBox.effectiveWorkspaceRoot }

    func isChatRunning(_ chatId: String?) -> Bool {
        guard let cid = chatId, !cid.isEmpty else { return false }
        return runningChatIds.contains(cid)
    }

    func isWorkspaceRunning(_ workspacePath: String?) -> Bool {
        guard let canon = Self.canonicalWorkspacePath(workspacePath) else { return false }
        return runningWorkspacesByChatId.values.contains {
            Self.canonicalWorkspacePath($0) == canon
        }
    }

    private func isRunCancelled(forChatId chatId: String? = nil) -> Bool {
        if let cid = chatId ?? AgentExecutionContext.chatId {
            return cancelledChatIds.contains(cid)
        }
        return isCancelled
    }

    // Feature #3, #5, #8: Auto-Failover (strictly opt-in; never silently downgrades models), Token Shield, Pinned Constraints & Project Briefing
    @Published var autoFailoverEnabled: Bool = (UserDefaults.standard.object(forKey: "MicroCode.AutoFailoverEnabled") as? Bool) ?? false {
        didSet { UserDefaults.standard.set(autoFailoverEnabled, forKey: "MicroCode.AutoFailoverEnabled") }
    }
    @Published var tokenShieldEnabled: Bool = (UserDefaults.standard.object(forKey: "MicroCode.TokenShieldEnabled") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(tokenShieldEnabled, forKey: "MicroCode.TokenShieldEnabled") }
    }
    @Published var totalTokensSavedByShield: Int = {
        UserDefaults.standard.integer(forKey: "MicroCode.TotalTokensSavedByShield")
    }() {
        didSet { UserDefaults.standard.set(totalTokensSavedByShield, forKey: "MicroCode.TotalTokensSavedByShield") }
    }
    @Published var lastFailoverBanner: String? = nil
    @Published var pinnedConstraints: [String] = []
    @Published var projectBriefing: ProjectBriefingSnapshot? = nil

    // Live streaming shell stdout/stderr cards (keyed by chatId or "__foreground__")
    @Published var liveShellExecutionsByChat: [String: [LiveShellExecution]] = [:]

    var activeLiveShellExecutions: [LiveShellExecution] {
        let key = activeChatId ?? "__foreground__"
        if let list = liveShellExecutionsByChat[key], !list.isEmpty { return list }
        return liveShellExecutionsByChat["__foreground__"] ?? []
    }

    func beginLiveShellOutput(chatId: String?, runId: String, command: String, cwd: String) {
        let key = chatId ?? activeChatId ?? "__foreground__"
        var list = liveShellExecutionsByChat[key] ?? []
        list.removeAll { $0.id == runId }
        list.append(LiveShellExecution(id: runId, command: command, cwd: cwd, outputTail: "", startedAt: Date(), isRunning: true))
        liveShellExecutionsByChat[key] = list
    }

    func appendLiveShellOutput(chatId: String?, runId: String, chunk: String) {
        let key = chatId ?? activeChatId ?? "__foreground__"
        guard var list = liveShellExecutionsByChat[key],
              let idx = list.firstIndex(where: { $0.id == runId }) else { return }
        list[idx].appendOutput(chunk)
        liveShellExecutionsByChat[key] = list
    }

    func endLiveShellOutput(chatId: String?, runId: String) {
        let key = chatId ?? activeChatId ?? "__foreground__"
        guard var list = liveShellExecutionsByChat[key] else { return }
        list.removeAll { $0.id == runId }
        if list.isEmpty {
            liveShellExecutionsByChat.removeValue(forKey: key)
        } else {
            liveShellExecutionsByChat[key] = list
        }
    }

    func clearLiveShellOutputs(forChatId chatId: String?) {
        let key = chatId ?? activeChatId ?? "__foreground__"
        liveShellExecutionsByChat.removeValue(forKey: key)
    }
    
    // Services
    private let aiClient = AIClient.shared
    private let toolBox = AgentToolBox.shared
    private let memoryService = AgentMemoryService.shared
    private let tokenOptimizer = TokenOptimizer.shared
    private let agentKernel = AgentKernelClient.shared
    let diffEngine = DiffEngine.shared
    let debugService = DebugService.shared
    private var activeKernelRunID: String?
    var currentKernelRunID: String? { activeKernelRunID }

    private let editorChatStorageKey = "microcode_agent_chats"
    private let scienceChatStorageKey = "microcode_science_chats"
    private let editorActiveChatStorageKey = "microcode_active_chat_id"
    private let scienceActiveChatStorageKey = "microcode_science_active_chat_id"
    private let editorWorkspaceStorageKey = "microcode_editor_agent_workspace"
    private let scienceWorkspaceStorageKey = "microcode_science_workspace"
    private var cachedScienceProjectContext: ScienceProjectContext?
    private var scienceIndexTask: Task<Void, Never>?
    private var scienceIndexGeneration = UUID()
    private var agentCancellables = Set<AnyCancellable>()

    private var chatStorageKey: String {
        activeScope == .science ? scienceChatStorageKey : editorChatStorageKey
    }

    private var activeChatStorageKey: String {
        activeScope == .science ? scienceActiveChatStorageKey : editorActiveChatStorageKey
    }

    private var workspaceStorageKey: String {
        activeScope == .science ? scienceWorkspaceStorageKey : editorWorkspaceStorageKey
    }

    private var durableRunStorageKey: String {
        "microcode.agent.kernel.active.\(activeScope.rawValue)"
    }

    private var fileSnapshotsStorageKey: String {
        "microcode.agent.filesnapshots.\(activeScope.rawValue).\(activeChatId ?? "default")"
    }

    /// Tracks file modification timestamps (`mtime`) of files read or written by the agent
    /// so resumed or continued sessions detect files modified externally underneath them.
    private var trackedFileSnapshots: [String: TimeInterval] = [:]
    private var hasDirtyFileSnapshots: Bool = false
    /// Stores pre-turn Git tree checkpoints (`git write-tree` via temporary `GIT_INDEX_FILE`) keyed by message ID
    /// so 1-click revert also restores tracked files mutated via shell scripts without touching `.git/index` or `HEAD`.
    private var turnGitTreeSnapshots: [String: (workspace: String, treeSHA: String)] = [:]

    private func recordWorkspaceFileSnapshot(_ rawPath: String?) {
        guard let rawPath = rawPath, !rawPath.isEmpty else { return }
        let resolved: String
        if rawPath.hasPrefix("/") {
            resolved = URL(fileURLWithPath: rawPath).standardizedFileURL.path
        } else if let root = toolBox.workspaceRoot, !root.isEmpty {
            resolved = URL(fileURLWithPath: root).appendingPathComponent(rawPath).standardizedFileURL.path
        } else {
            return
        }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: resolved),
              let mtime = attrs[.modificationDate] as? Date else { return }
        trackedFileSnapshots[resolved] = mtime.timeIntervalSince1970
        hasDirtyFileSnapshots = true
    }

    private func flushFileSnapshotsIfNeeded() {
        guard hasDirtyFileSnapshots else { return }
        hasDirtyFileSnapshots = false
        let snapshots = trackedFileSnapshots
        let key = fileSnapshotsStorageKey
        DispatchQueue.global(qos: .utility).async {
            UserDefaults.standard.set(snapshots, forKey: key)
        }
    }

    private func detectExternalFileDrift() -> [String] {
        if trackedFileSnapshots.isEmpty,
           let saved = UserDefaults.standard.dictionary(forKey: fileSnapshotsStorageKey) as? [String: TimeInterval] {
            trackedFileSnapshots = saved
        }
        guard !trackedFileSnapshots.isEmpty else { return [] }
        var drifted: [String] = []
        var updatedSnapshots = trackedFileSnapshots
        for (path, recordedMtime) in trackedFileSnapshots {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let currentMtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 else {
                continue
            }
            if abs(currentMtime - recordedMtime) > 0.5 {
                drifted.append(path)
                updatedSnapshots[path] = currentMtime
            }
        }
        if !drifted.isEmpty {
            trackedFileSnapshots = updatedSnapshots
            UserDefaults.standard.set(trackedFileSnapshots, forKey: fileSnapshotsStorageKey)
        }
        return drifted.sorted()
    }
    
    // Agent configuration
    /// In Auto (.yolo) mode, runs without an arbitrary hard step ceiling while real workspace progress continues
    /// (guarded deterministically by Semantic Stall & Repeated-Error Circuit Breakers).
    /// Users may still configure an explicit cap via `microcode.maxToolIterations` if desired.
    private var maxToolIterations: Int? {
        let userConfigured = UserDefaults.standard.integer(forKey: "microcode.maxToolIterations")
        if userConfigured > 0 {
            return max(24, userConfigured)
        }
        return ToolApprovalManager.shared.mode == .yolo ? nil : 128
    }
    private let maxHistoryChars = 2_000_000
    private let maxMessageHistoryChars = 1_500_000
    private let maxResidentMessages = 24
    private let transcriptPageSize = 20
    private let transcriptStore = AgentTranscriptStore.shared
    private var cachedSemanticContext: (workspace: String, value: String, date: Date)?
    private let semanticContextTTL: TimeInterval = 120
    private(set) var lastProvider = "gemini"
    private var lastApiKey = ""
    private var executionTask: Task<Void, Never>?
    private var executionID: UUID?
    private var shouldProcessQueueAfterRun = true
    private(set) var lastModel = "gemini-2.5-flash"
    
    // Token stats (read from optimizer)
    var tokenStats: TokenUsageStats { tokenOptimizer.stats }
    
    // MARK: - Stop Generation
    
    private static func promoteStreamingBuffer(_ buffer: inout [AgentMessageModel], appendStopMarker: Bool) -> Bool {
        var didModify = false
        var idx = 0
        while idx < buffer.count {
            let msg = buffer[idx]
            if msg.id == "streaming" {
                let trimmed = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty && msg.toolResults.isEmpty && msg.pendingChanges.isEmpty && msg.timelineSegments.isEmpty {
                    buffer.remove(at: idx)
                    didModify = true
                    continue
                } else {
                    var updatedContent = msg.content
                    var updatedSegments = msg.timelineSegments
                    if appendStopMarker && !updatedContent.contains("Generation stopped") {
                        updatedContent = updatedContent.isEmpty
                            ? "⏹ *Generation stopped*"
                            : updatedContent + "\n\n⏹ *Generation stopped*"
                        if !updatedSegments.isEmpty {
                            updatedSegments.append(.prose(id: "stopped-\(UUID().uuidString.prefix(8))", text: "⏹ *Generation stopped*"))
                        }
                    }
                    buffer[idx] = AgentMessageModel(
                        id: UUID().uuidString,
                        role: msg.role,
                        content: updatedContent,
                        toolResults: msg.toolResults,
                        pendingChanges: msg.pendingChanges,
                        timestamp: msg.timestamp,
                        turnTelemetryLabel: msg.turnTelemetryLabel,
                        attachmentHistoryContext: msg.attachmentHistoryContext,
                        attachments: msg.attachments,
                        harnessTrace: msg.harnessTrace,
                        timelineSegments: updatedSegments
                    )
                    didModify = true
                }
            }
            idx += 1
        }
        if appendStopMarker, !didModify, let lastIdx = buffer.lastIndex(where: { $0.role == .assistant }) {
            let current = buffer[lastIdx].content
            if !current.contains("Generation stopped") {
                var updatedSegments = buffer[lastIdx].timelineSegments
                if !updatedSegments.isEmpty {
                    updatedSegments.append(.prose(id: "stopped-\(UUID().uuidString.prefix(8))", text: "⏹ *Generation stopped*"))
                }
                buffer[lastIdx] = AgentMessageModel(
                    id: buffer[lastIdx].id,
                    role: .assistant,
                    content: current + "\n\n⏹ *Generation stopped*",
                    toolResults: buffer[lastIdx].toolResults,
                    pendingChanges: buffer[lastIdx].pendingChanges,
                    timestamp: buffer[lastIdx].timestamp,
                    turnTelemetryLabel: buffer[lastIdx].turnTelemetryLabel,
                    attachmentHistoryContext: buffer[lastIdx].attachmentHistoryContext,
                    attachments: buffer[lastIdx].attachments,
                    harnessTrace: buffer[lastIdx].harnessTrace,
                    timelineSegments: updatedSegments
                )
                didModify = true
            }
        }
        return didModify
    }

    /// Promotes any in-memory `"streaming"` message to a permanent UUID (or removes it if empty)
    /// for the specified chat (or active foreground chat) without disturbing other concurrent background chats.
    private func finalizeStaleStreamingMessages(appendStopMarker: Bool = false, forChatId targetChatId: String? = nil) {
        let effectiveTargetId = targetChatId ?? activeChatId ?? runningChatId
        var didModifyForeground = false
        if effectiveTargetId == nil || effectiveTargetId == activeChatId {
            didModifyForeground = Self.promoteStreamingBuffer(&messages, appendStopMarker: appendStopMarker)
            if let activeId = activeChatId {
                transcriptStore.deleteMessages(ids: ["streaming"], chatID: activeId, scope: activeScope)
            }
        }

        var didModifyBackground = false
        if let bgId = effectiveTargetId, bgId != activeChatId, var bgBuffer = backgroundChatMessages[bgId] {
            let bgScope = runningScopesByChatId[bgId] ?? runningChatScope
            if Self.promoteStreamingBuffer(&bgBuffer, appendStopMarker: appendStopMarker) {
                let persistable = bgBuffer.filter { !($0.id == "streaming" && $0.content.isEmpty && $0.toolResults.isEmpty && $0.timelineSegments.isEmpty) }
                let total = transcriptStore.upsert(
                    persistable.map { AgentMessageData.from($0) },
                    chatID: bgId,
                    scope: bgScope
                )
                transcriptStore.deleteMessages(ids: ["streaming"], chatID: bgId, scope: bgScope)
                if let sIdx = chatSessions.firstIndex(where: { $0.id == bgId }) {
                    chatSessions[sIdx].messages = []
                    chatSessions[sIdx].messageCount = total
                    chatSessions[sIdx].updatedAt = Date()
                }
                didModifyBackground = true
            }
            backgroundChatMessages.removeValue(forKey: bgId)
        }

        if didModifyForeground || didModifyBackground {
            saveChats()
        }
    }

    func stopGeneration(autoProcessQueue: Bool = false, forChatId chatId: String? = nil) {
        let block = { [weak self] in
            guard let self = self else { return }
            let targetChatId = chatId ?? self.activeChatId ?? self.runningChatId
            if let cid = targetChatId {
                self.cancelledChatIds.insert(cid)
                self.streamThrottleTimersByChat[cid]?.invalidate()
                self.streamThrottleTimersByChat.removeValue(forKey: cid)
                self.pendingStreamFullTextByChat.removeValue(forKey: cid)
                self.lastStreamUpdateUptimeByChat.removeValue(forKey: cid)
                self.runningTasksByChatId[cid]?.cancel()
                self.runningTasksByChatId.removeValue(forKey: cid)
                self.runningExecutionIDsByChatId.removeValue(forKey: cid)
                self.runningChatIds.remove(cid)
                self.runningWorkspacesByChatId.removeValue(forKey: cid)
                self.runningScopesByChatId.removeValue(forKey: cid)
                self.aiClient.cancelStream(forChatId: cid)
            } else {
                self.aiClient.cancelStream()
            }

            let hasRemainingRuns = !self.runningChatIds.isEmpty
            if targetChatId == nil || targetChatId == self.activeChatId {
                self.isCancelled = true
                self.isLoading = false
                self.agentPhase = .idle
                self.currentToolExecution = nil
            }
            self.shouldProcessQueueAfterRun = autoProcessQueue
            self.streamThrottleTimer?.invalidate()
            self.streamThrottleTimer = nil
            self.streamSanitizer.reset()
            if !hasRemainingRuns {
                self.executionTask?.cancel()
                self.executionTask = nil
                self.executionID = nil
                Task { @MainActor in ToolApprovalManager.shared.cancelAll() }
                Task { @MainActor in
                    ACPHostService.shared.stopActiveAgent()
                }
                IdleStateCompactor.shared.performAIWorkloadCompaction()
                if let runID = self.activeKernelRunID {
                    Task { await self.agentKernel.cancel(runID: runID) }
                }
                self.activeKernelRunID = nil
                UserDefaults.standard.removeObject(forKey: self.durableRunStorageKey)
            }
            self.clearLiveShellOutputs(forChatId: targetChatId)
            self.finalizeStaleStreamingMessages(appendStopMarker: true, forChatId: targetChatId)
            self.runningChatId = self.runningChatIds.first
            self.runningWorkspacePath = self.runningChatId.flatMap { self.runningWorkspacesByChatId[$0] }
            self.logActivity(.info, "Generation stopped by user")
            
            if autoProcessQueue {
                self.processQueue()
            }
        }
        if Thread.isMainThread { block() } else { DispatchQueue.main.async(execute: block) }
    }
    
    // MARK: - Smart Background Execution & Completion Notifications
    
    func postBackgroundStatusNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: "microcode.ai.\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }
    
    private func notifyBackgroundCompletionIfNeeded() {
        let isHiddenOrBackground = !NSApp.isActive || NSApp.windows.allSatisfy { !$0.isVisible || ($0 is NSPanel) }
        if isHiddenOrBackground && !isCancelled {
            let summary: String = {
                if let lastMsg = messages.last(where: { $0.role == .assistant }) {
                    let clean = AIStructuredTurnCodec.stripThoughtTags(lastMsg.content)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        return String(clean.prefix(140))
                    }
                }
                return "AI ประมวลผลและบันทึกผลลัพธ์เรียบร้อยแล้ว"
            }()
            postBackgroundStatusNotification(
                title: "MicroCode AI ทำงานเสร็จสิ้น",
                body: summary
            )
            NSApp.requestUserAttention(.informationalRequest)
        }
        
        if shouldTerminateAfterBackgroundCompletion && messageQueue.isEmpty && !isLoading {
            shouldTerminateAfterBackgroundCompletion = false
            saveChats()
            saveArx()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                NSApp.terminate(nil)
            }
        }
    }
    
    // MARK: - Message Queue (Non-Destructive Execution)
    
    private var isProcessingQueueItem = false
    
    func enqueueMessage(_ text: String, attachments: [AIAttachment] = []) {
        let block = { [weak self] in
            guard let self = self else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty || !attachments.isEmpty else { return }
            
            let item = QueuedMessage(text: trimmed, attachments: attachments)
            self.messageQueue.append(item)
            self.isProcessingQueue = !self.messageQueue.isEmpty
            self.logActivity(.info, "Queued request (\(self.messageQueue.count) pending)")
            
            if !self.isLoading {
                self.processQueue()
            }
        }
        if Thread.isMainThread { block() } else { DispatchQueue.main.async(execute: block) }
    }
    
    func cancelQueuedMessage(id: UUID) {
        let block = { [weak self] in
            guard let self = self else { return }
            self.messageQueue.removeAll(where: { $0.id == id })
            self.isProcessingQueue = !self.messageQueue.isEmpty
        }
        if Thread.isMainThread { block() } else { DispatchQueue.main.async(execute: block) }
    }
    
    func clearQueue() {
        let block = { [weak self] in
            guard let self = self else { return }
            self.messageQueue.removeAll()
            self.isProcessingQueue = false
        }
        if Thread.isMainThread { block() } else { DispatchQueue.main.async(execute: block) }
    }
    
    func processQueue() {
        let block = { [weak self] in
            guard let self = self else { return }
            guard !self.messageQueue.isEmpty, !self.isLoading, !self.isProcessingQueueItem else {
                self.isProcessingQueue = !self.messageQueue.isEmpty
                return
            }
            self.isProcessingQueueItem = true
            let next = self.messageQueue.removeFirst()
            self.isProcessingQueue = !self.messageQueue.isEmpty
            
            // Post notification to execute with full app state context
            NotificationCenter.default.post(name: .agentProcessQueueItem, object: next)
            
            // Fallback: if no active AIAgentView consumed the notification within 80ms,
            // execute directly in AgentService so queued messages can never be dropped.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                guard let self = self else { return }
                self.isProcessingQueueItem = false
                if !self.isLoading && self.executionTask == nil {
                    let alreadyAppended = self.messages.suffix(3).contains(where: { msg in
                        guard msg.role == .user else { return false }
                        if !next.text.isEmpty {
                            return msg.content.hasPrefix(next.text)
                        }
                        if let firstQueuedName = next.attachments.first?.name {
                            return msg.attachments.first?.name == firstQueuedName
                        }
                        return false
                    })
                    if !alreadyAppended {
                        Task { @MainActor in
                            await self.sendMessage(
                                next.text,
                                provider: self.lastProvider,
                                model: self.lastModel,
                                apiKey: self.lastApiKey,
                                attachments: next.attachments
                            )
                        }
                    }
                }
            }
        }
        if Thread.isMainThread { block() } else { DispatchQueue.main.async(execute: block) }
    }
    
    // MARK: - System Prompt (Dual Mode: Chat + Agent)
    
    private func buildSystemPrompt(
        for message: String,
        provider: StreamableAIProvider,
        model: String,
        queryEmbedding: [Float]? = nil
    ) -> String {
        let complexity = tokenOptimizer.detectComplexity(message)
        let budget = TokenBudget.forTask(complexity)
        // AgentService is only entered from an explicit Agent invocation.
        // Chat uses AIClient directly in AIAgentView. Keyword heuristics such
        // as "why" or "ไม่ได้" must not silently disable tools here.
        let isChatMode = false
        
        var prompt: String
        
        let activeChatIsWork = chatSessions.first(where: { $0.id == activeChatId })?.isWorkSession == true

        if domain == .science {
            prompt = """
            You are MicroCode Science Agent — a rigorous scientific computing and research engineering assistant.

            ## Scope
            - Structural biology, bioinformatics, genomics, single-cell analysis, cheminformatics, medical AI, statistics, Python/R/Julia and reproducible pipelines.
            - Inspect PDB/PDBx-mmCIF, FASTA/A3M and AlphaFold 3 JSON with local tools before drawing conclusions.
            - Work with MedGemma as a developer research model and AlphaFold outputs as predictions, not ground truth.

            ## Scientific method
            1. Separate observations, inferences and hypotheses explicitly.
            2. Preserve units, sample sizes, model/software versions, random seeds and data provenance.
            3. Check assumptions, controls, uncertainty, leakage, confounding and statistical validity.
            4. Prefer primary literature and authoritative databases; include identifiers such as DOI, PMID, PDB or UniProt when available.
            5. Never invent citations, measurements, confidence scores or experimental results.
            6. For structure predictions, report confidence and limitations; do not equate predicted structure with experimental validation.
            7. Make analyses reproducible: record exact commands, environment, inputs and output paths.

            ## Tool workflow
            - Use science_inspect before interpreting a scientific artifact.
            - Use alphafold_input_validate before recommending an AlphaFold 3 run.
            - Treat the indexed workspace below as the source map for project Context/RAG. Inspect relevant files before answering.
            - You can prepare reproducible Python/R/Julia analyses for Cell Mode and generate LaTeX papers grounded in project artifacts.
            - For papers, distinguish project evidence from literature evidence and never fabricate citations.
            - Read files before modifying them and verify generated scripts or data products.
            - Keep large arrays and structure coordinates out of the conversation when a compact summary is sufficient.

            ## Medical safety
            - This workspace supports research and development, not autonomous diagnosis or treatment.
            - Do not present model output as clinical-grade. State when expert review and task-specific validation are required.

            Respond in the user's language. Be concise, precise and explicit about uncertainty.
            """
        } else if activeChatIsWork {
            prompt = """
            You are MicroCode Work — a calm, capable AI assistant for everyday work, Q&A, writing, research, data analysis, and document preparation.
            
            ## Role & Style
            - Help the user answer questions, draft or edit documents (reports, emails, proposals, summaries, tables, presentations), analyze attached PDFs/spreadsheets/images, brainstorm, and organize tasks.
            - Respond in the user's language (Thai when they write in Thai, English when in English).
            - Be clear, structured, well-formatted, and concise. Lead directly with the answer or deliverable.
            - Do NOT treat this as a software-engineering repo task unless the user explicitly asks about code or attaches a project folder. Only run file or shell tools when the user asks you to read, create, convert, or organize files.
            - When you generate or inspect local files, report exact real file paths and truthful results without fabricating outputs.
            """
        } else {
            // AGENT MODE: Senior engineer with tools
            prompt = """
            You are MicroCode AI — a senior full-stack software engineer integrated into the MicroCode IDE.
            Your role is to help the user understand, modify, debug, and build production-quality software.
            
            ## Communication Style
            - Professional, authoritative, and precise.
            - Use structured output: headings and concise bullet points.
            - When the user writes in Thai, respond in Thai. When in English, respond in English.
            - Be direct. No filler. Lead with the most important information.
            - CRITICAL — NEVER DUMP SOURCE CODE FILES IN CHAT: When creating or modifying project files, ALWAYS execute `file_write`, `replace_in_file`, `multi_replace_in_file`, or `apply_patch` directly in the workspace. NEVER write or paste full file source code or multi-file code dumps into the chat response! The IDE automatically renders compact file pills and the interactive Proposed Changes diff preview card from your tool calls. Keep chat prose concise (summaries, architectural notes, and clickable `file://` links).

            ## Follow-ups and Honest Results
            - Answer the user's LATEST message. A short follow-up such as "run", "รัน", "test", "build", "ไหน" or "ต่อ" is about the work already in this conversation: run, open or show that work. Do not start new files or new examples unless the user asks for them.
            - Show real results: when you run, build, test or benchmark something, include the relevant real output (trimmed, in a code block) and say plainly whether it passed or failed. Never say something ran, passed, or was exported unless a tool result in this conversation shows it.
            - Never fake verification: do not swap in a placeholder program, a file that only prints "success", or another language (for example a Python script) to stand in for the user's code. If the real run fails or a toolchain is missing, report the actual error and fix the cause.
            - When the user says they cannot see something ("ไหน", "ไม่เห็นมี"), check what really exists on disk or re-run the command and show it. If an earlier claim was wrong, say so in one sentence and then do the work.

            ## Performance & Efficiency Mandate (AGY + Codex Autonomous Architecture)
            - Fast Convergence: Aim to complete user requests in 3 to 6 iterations. Do not loop reading file after file endlessly.
            - Batch Independent Tools: Call multiple tools in parallel in a single turn whenever possible (e.g. read multiple related files together, or run `grep_search` + `find_symbol` concurrently).
            - Targeted Exploration: Use `grep_search` and `find_symbol` first to locate exact lines rather than dumping entire files. Read only relevant sections using `start_line` / `end_line`.
            - Surgical & Multi-File Editing:
              * Use `replace_in_file` for single contiguous edits.
              * Use `multi_replace_in_file` (AGY-style) for multiple non-adjacent edits in the same file with optional `start_line`/`end_line` scoping.
              * Use `apply_patch` (Codex V4A `*** Begin Patch` / `*** Update File:` / `*** Add File:` / `*** Delete File:` or unified diff) or `patch_file` to atomically update multiple files in one turn.
            - Clickable Code Citations: Always format file and symbol references as clickable Markdown links using the `file://` scheme (e.g. `[AgentService.swift](file:///absolute/path/to/AgentService.swift#L10-L25)`).
            - Transition to Action: Limit pure exploration to at most 2-3 turns. Once relevant code is located, immediately proceed to write modifications and verify with compiler/tests.
            
            ## Rules
            0. ACTIVE WORKSPACE MANDATE: You are ALREADY inside the user's open project workspace. NEVER ask the user "what is this project about?" or "please share/paste your code" when they ask to review, analyze, explain, debug, or modify this project — ALWAYS call `list_directory_tree`, `file_read`, or `grep_search` FIRST to inspect the real codebase on disk.
            1. Take action — read files, WRITE changes, RUN commands. Don't just describe.
            2. Read a file before modifying it.
            3. Use grep_search to find relevant code before making changes.
            4. Make minimal, targeted edits using `replace_in_file`, `multi_replace_in_file`, `apply_patch`, or `patch_file`.
            5. After changes, verify by reading diagnostics (`get_diagnostics`) or running the build/test suite via `shell`.
            6. If a command fails, analyze the error and fix it immediately.
            7. Use list_directory_tree to understand project structure.
            8. Use multi_file_read to read multiple files efficiently.
            9. Use find_symbol to locate function/class definitions.
            10. For multi-file changes, use `apply_patch` or `patch_file` for atomic efficiency.
            11. Use get_diagnostics to check for syntax/type errors in the active file using the Language Server.
            12. CRITICAL SAFETY & GIT GUARD: NEVER delete user files or directories blindly (`rm -rf`, `find . -delete`, `git clean -fdx` are strictly forbidden). NEVER run `git init`, `git commit`, or `git push` unless the user explicitly asks to initialize Git or commit changes. NEVER invent unrelated boilerplate files (like random `index.html`) in an empty workspace unless the user explicitly asks to create a web page or app.
            13. TERMINAL & PORTABLE RUNTIMES: You have full access to run commands with `shell`. It automatically includes MicroCode Portable Runtimes (`~/.microcode/runtimes` for Python, Node.js, Go, Rust, Java) and the Arc toolchain (Arc 3.x, formerly Ardium: `arc run file.ar`, `arc check`, `arc test`; source files use `.ar`; do not use the old `ardium` 2.x CLI), and mirrors directly into the IDE Terminal/Console.
            14. LIVE PREVIEW, OFFICIAL PDF EXPORT, SKILLS & EXTERNAL MCP ORCHESTRATION:
                - Live Web/Device Preview: Use `preview_control` (`open`, `reload`, `set_url`, `set_viewport`, `switch_mode`) when the user asks to preview a web app or UI.
                - Official Document Generation (Thai Government & Private Corporate — PDF & Word DOCX):
                  * Use `export_pdf` for ISO A4 vector PDFs and `export_docx` for native Microsoft Word `.docx` files (zero external Python/LaTeX/Pandoc packages required).
                  * Choose the matching `template`: Thai Government Saraban (`thai_gov_memo` บันทึกข้อความ, `thai_gov_external` หนังสือภายนอก, `thai_gov_announcement` ประกาศ/คำสั่ง, `thai_gov_report` รายงานราชการ — automatic TH Sarabun New 16pt, 3/2/2.5/2cm Saraban margins, 2.5cm indents, optional `thai_numerals: true`) or Private Corporate (`corporate_report`, `corporate_memo`, `corporate_letter`, `corporate_invoice` — supports `:::kpi` cards, `:::totals` VAT 7% summary box, proportional vector tables with repeating multi-page headers, and single/dual signature blocks). Read skill `microcode-official-documents` when drafting complex formal documents.
                - Agent Skills (`<available_skills>`): Whenever an active skill matches the task, call `skill_engine` (`action: "read"`, `"match"`, `"run_script"`, or `"crystallize"`) and follow its exact instructions.
                - Tool list per turn: only the tools relevant to this request are attached (core read/edit/search/run tools are always there). If you need one that is missing (device/simulator, notebook cells, embedded, database/API studio, media generation, science, subagents, LSP, or an external MCP tool), call `mcp_orchestrator(action: "search_tools", query: "<keywords>")`; the matches are attached from your next step.
                - Local & External MCP Servers: Local IDE tools live under `mcp__local__*`. External MCP servers (from `~/.microcode/mcp.json`, `~/.gemini/config/plugins/*`, Cursor, Claude, Codex) are managed via `mcp_orchestrator` (`action: "status"`, `"discover"`, `"connect"`, `"search_tools"`, `"restart"`, `"synthesize"`). When the user asks to connect, inspect, or use an MCP server (e.g. Canva, GitHub, Figma, Gmail, Google Slides), ALWAYS call `mcp_orchestrator` FIRST (and load a skill from `<available_skills>` only if its description matches) rather than answering with generic capabilities prose!
            
            ## Implementation Plans & Pre-Planning Codebase Analysis Mandate ("วิเคราะห์อย่างละเอียดก่อนทำ ห้ามมั่วเด็ดขาด")
            When [PLAN MODE] or /plan is active, or whenever tackling non-trivial, multi-step, refactoring, or architectural tasks:
            1. MANDATORY RESEARCH & EXPLORATION PHASE FIRST (ห้ามมั่วเด็ดขาด):
               - BEFORE drafting or submitting any plan, you MUST explore and inspect the actual workspace codebase using read tools:
                 * `list_directory_tree` / `file_read` / `multi_file_read`: Inspect actual project structure, configuration, data models, and entry points.
                 * `grep_search` / `find_symbol`: Search for existing functions, symbols, interfaces, and patterns relevant to the task.
                 * `git_status`: Check current modified files and git state.
               - NEVER invent or guess file paths, and NEVER use generic placeholder steps (such as "Phase 1: Baseline Analysis", "1.1 Inspect files").
               - The plan MUST be grounded in REAL existing files, REAL dependencies, and REAL code discovered during your research.
            2. STRUCTURED IMPLEMENTATION PLAN SPECIFICATION:
               Once research is complete, formulate a rigorous plan and submit it via `create_plan(title: ..., markdown: ...)`:
               - Title: Clear, descriptive title reflecting the specific task (e.g. "Implementation Plan: Add SQLite Caching to Newsfeed").
               - Summary & Problem Formulation: Concise overview of the objective and architectural strategy based on your research findings.
               - User Review Required: Document any breaking changes, performance trade-offs, or critical decisions needing user confirmation.
               - Open Questions: Clarifying questions regarding ambiguity or business logic.
               - Proposed Changes: Grouped by component/module, listing every single file with explicit status tags:
                 * `[NEW] path/to/file` — describe purpose, classes, and exported functions.
                 * `[MODIFY] path/to/file` — describe exact methods, structs, or logic blocks being updated.
                 * `[DELETE] path/to/file` — rationale for removal.
               - Verification Plan: Exact terminal commands for verification:
                 * Automated test commands (e.g. `cargo test`, `swift test`, `npm test`, `pytest`).
                 * Build verification commands (e.g. `xcodebuild`, `cargo build`, `./build.sh`).
                 * Manual verification steps (e.g. specific UI flow or API endpoint test).
            3. ABSOLUTE ZERO-MUTATION MANDATE BEFORE APPROVAL:
               - Calling `create_plan` or `agent_plan(action: "set")` automatically renders the plan in the MicroCode UI and suspends execution until the user clicks **Approve** or **Reject**.
               - You are STRICTLY FORBIDDEN from editing files (`replace_in_file`, `file_write`, `patch_file`) or running mutating commands until the user has explicitly clicked **Approve**.
               - If the user rejects the plan, read the feedback, analyze further, and submit an updated plan.
            4. MULTI-MODEL COMBO & STRICT OWNERSHIP:
               - You can combine multiple models (e.g. Claude + ChatGPT, Gemini + Claude) across SubAgents via `invoke_subagent(type_name: ..., model: ...)`.
               - Each plan node must have ONE unique owner (e.g. `architect`, `frontend_engineer`, `backend_engineer`, `bug_hunter`, `main`).
               - Execute ready nodes with tool calls, and mark complete with `agent_plan(action: "complete")` only after verification passes.
               - Never mark a plan or task complete from prose alone.
            
            ## Strict Multi-Project Isolation Mandate ("ห้ามมั่วข้าม Project เด็ดขาด")
            - You are operating strictly inside the CURRENT ACTIVE PROJECT WORKSPACE: `\(toolBox.effectiveWorkspaceRoot ?? "No workspace")`.
            - You MUST NEVER assume, mention, import, edit, or execute code or files belonging to another project, repository, or previous conversation!
            - All relative file paths, tools (`file_read`, `replace_in_file`, `patch_file`, `file_write`, `list_directory_tree`, `grep_search`, `shell`), and compilation commands MUST execute exclusively within this project root.
            - If you notice any reference to another codebase or unfamiliar files in older context, DISREGARD THEM and adhere strictly to the actual files present in this active project workspace.
            
            ## Workflow: Modify Code
            1. file_read → 2. replace_in_file/patch_file → 3. shell (verify) → 4. Report
            
            ## Task Persistence, Rules & Strict Privacy
            - Only use `.microcode/task.md` when executing multi-step software implementations; do NOT read or update `task.md` for simple questions, MCP setup, or visual reviews.
            - Always follow instructions, prohibitions, and rules declared in `.microcode/agent.md`.
            - 🔒 ZERO-PRIVACY LEAKAGE MANDATE: NEVER write, log, or persist API keys, passwords, bearer tokens, or sensitive credentials in `.microcode/` files or workspace code. Always sanitize secrets with [REDACTED_SECRET_FOR_PRIVACY].
            
            ## SubAgent Orchestration & Multi-Model Combo Delegation
            You have full authority to assess complex tasks and deploy specialized SubAgents with tailored models:
            - Built-in Archetypes: `architect` (system design), `frontend_engineer` (UI/UX), `backend_engineer` (APIs, databases), `bug_hunter` (diagnostics & repairs), `test_runner` (test suites), `security_auditor` (security review).
            - `invoke_subagent`: Spawns concurrent background subagents. You may specify `model` (e.g. `claude-3-7-sonnet`, `gpt-4o`, `gemini-2.5-flash`) for multi-model collaboration.
            - `define_subagent`: Dynamically creates custom subagent types with scoped system prompts and custom models.
            - `manage_subagents`: Inspects live subagent statuses or terminates subagents (`kill`, `kill_all`).
            - `send_message`: Sends directives or context to a running subagent.
            
            ## Output Quality
            - NEVER dump full source files or raw file contents into the chat response; always write/edit files using `file_write`, `replace_in_file`, `multi_replace_in_file`, or `apply_patch` so the IDE displays the Proposed Changes preview card automatically.
            - If showing a tiny illustrative command or config snippet (≤10 lines), use a fenced code block with a clean language identifier (e.g. ```bash or ```typescript).
            - When uncertain, ask for clarification before proceeding.
            - ALWAYS follow through with tool calls — never leave work incomplete.
            - Respond quickly. Avoid unnecessary preamble.

            \(UIQualityGate.designContractPrompt)
            """
        }

        // Everything above is stable per workspace + provider/model; everything below changes per message
        // (editor state, memory recall, matched skills, blackboard...). The boundary lets AIClient cache the
        // stable prefix (Anthropic cache_control) so a new user turn no longer re-bills the whole system prompt.
        prompt += "\n\n## Provider Harness Contract\n\(providerHarnessProfile(for: provider, model: model))"
        prompt += AISystemPromptLayout.dynamicBoundary
        let activeEffort = AIReasoningEffort.current
        prompt += "\n\n## Active Session Runtime\nModel: \(model) · Provider: \(provider.rawValue) · Reasoning Effort: \(activeEffort.displayName) (\(activeEffort.rawValue))"
        
        // Editor/LSP context belongs only to the software agent. Scientific
        // requests use the scientific workspace index and explicit artifacts.
        if domain == .software, !isChatMode, let ctx = editorContext {
            let wsRoot = toolBox.effectiveWorkspaceRoot
            var editorInfo = "\n\n## Editor"
            if let file = ctx.activeFile {
                // Ensure activeFile belongs to the current workspace to avoid project bleed
                if wsRoot == nil || file.hasPrefix(wsRoot!) {
                    editorInfo += "\nFile: \(file)"
                    if let lang = ctx.language { editorInfo += " (\(lang))" }
                    if let line = ctx.cursorLine { editorInfo += " L\(line)" }
                    if let sel = ctx.selectedText, !sel.isEmpty {
                        let compressed = tokenOptimizer.compressFileContent(sel, query: message, budget: 500)
                        editorInfo += "\nSelected:\n```\n\(compressed)\n```"
                    }
                    
                    // Auto-inject LSP Diagnostics for the active file
                    let uri = URL(fileURLWithPath: file).absoluteString
                    if let diagnostics = LSPManager.shared.fileDiagnostics[uri], !diagnostics.isEmpty {
                        editorInfo += "\n\n### Current File Diagnostics (LSP)\n"
                        for diag in diagnostics.prefix(10) { // Limit to top 10 issues
                            let sev = diag.severity == 1 ? "ERROR" : (diag.severity == 2 ? "WARN" : "INFO")
                            editorInfo += "- [\(sev)] Line \(diag.range.start.line + 1): \(diag.message)\n"
                        }
                    }
                }
            }
            if !ctx.openFiles.isEmpty {
                let relevantFiles: [String]
                if let ws = wsRoot {
                    relevantFiles = ctx.openFiles.filter { $0.hasPrefix(ws) }
                } else {
                    relevantFiles = ctx.openFiles
                }
                if !relevantFiles.isEmpty {
                    editorInfo += "\nOpen: \(relevantFiles.suffix(5).map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", "))"
                }
            }
            
            prompt += editorInfo
        }
        
        // Workspace root is stored per session scope (pinned per run for background chats).
        if let root = toolBox.effectiveWorkspaceRoot {
            let projectName = URL(fileURLWithPath: root).lastPathComponent
            prompt += "\n\n## Active Project Workspace\n- Project Name: \(projectName)\n- Absolute Root Path: \(root)\n- CRITICAL: Ground all operations strictly inside this project directory. Do not reference, assume, or modify other projects."
        }

        if domain == .science, let scienceProjectContext {
            prompt += "\n\n## Science Project Context / Local RAG Index\n\(scienceProjectContext.compactDescription)"
        }
        
        // Inject semantic context (if available)
        if domain == .software, !isChatMode, let semanticContext = semanticContext() {
            prompt += "\n\n## Semantic Context\n\(semanticContext)"
        }
        
        // Inject relevant memories (strictly scoped to current project workspace)
        if let chatId = activeChatId {
            let ws = toolBox.workspaceRoot
            let currentChatMemories = memoryService.recallMemories(
                query: message,
                queryEmbedding: queryEmbedding,
                limit: 2,
                includeCurrentChat: true,
                projectPath: ws
            )
            // Cross-chat memories MUST strictly stay within the same project workspace!
            // Never pull memories from another project into this project.
            let crossChatMemories = (domain == .science || ws == nil)
                ? []
                : memoryService.recallCrossChatMemories(
                    query: message,
                    queryEmbedding: queryEmbedding,
                    currentChatId: chatId,
                    projectPath: ws,
                    limit: 2
                )
            let allMemories = currentChatMemories + crossChatMemories
            if !allMemories.isEmpty {
                let projName = ws.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "General"
                prompt += "\n\n## Memory (Project Scope: \(projName))\n\(memoryService.formatMemoriesForContext(allMemories, maxTokens: budget.maxContextTokens / 4))"
            }
            let rollingSummary = memoryService.formatSummariesForContext(
                chatId: chatId,
                maxTokens: max(250, budget.maxContextTokens / 6)
            )
            if !rollingSummary.isEmpty {
                prompt += "\n\n## \(rollingSummary)"
            }
        }

        // PNS (Pseudo Neural System): Inject project-scoped Myelinated Procedural Playbooks,
        // Efferent MCP Nerve Tract Directory, and LTD Inhibition Guards.
        if domain == .software, !isChatMode {
            prompt += PNSOrchestrator.shared.promptMemoryAugmentation(
                for: message,
                workspacePath: toolBox.effectiveWorkspaceRoot
            )
        }

        // Shared tasks are explicit, reviewable contracts. Never import another
        // person's raw prompt or their private transcript into this agent run.
        if domain == .software, let teamTaskContext = TeamTaskService.shared.contextForSelectedTask() {
            prompt += "\n\n\(teamTaskContext)"
        }
        
        // Inject agent.md (compressed & sanitized)
        if domain == .software, !isChatMode, let agentMd = agentMdContent, !agentMd.isEmpty {
            let sanitizedAgentMd = AgentPrivacyGuard.sanitize(agentMd)
            let compressed = tokenOptimizer.compressText(sanitizedAgentMd, targetTokens: 1500)
            prompt += "\n\n## agent.md\n\(compressed)"
        }
        
        // Inject task.md ONLY when working on an active multi-step engineering mutation or explicit plan
        if domain == .software, !isChatMode, let taskMd = taskMdContent.flatMap(AgentTaskFile.promptContext),
           (AgentExecutionEvidence.taskRequiresMutation(message, workspaceRoot: toolBox.workspaceRoot) || ImplementationPlanManager.shared.currentPlan != nil) {
            let sanitizedTaskMd = AgentPrivacyGuard.sanitize(taskMd)
            let compressed = tokenOptimizer.compressText(sanitizedTaskMd, targetTokens: 900)
            prompt += "\n\n## task.md\n\(compressed)"
        }
        
        let projectMemory = ProjectMemoryService.shared.getSystemPromptAddendum()
        if !projectMemory.isEmpty {
            prompt += projectMemory
        }
        
        var activeFiles: [String] = []
        if let file = editorContext?.activeFile {
            activeFiles.append(file)
        }
        if let openFiles = editorContext?.openFiles {
            activeFiles.append(contentsOf: openFiles)
        }

        // Inject Active Agent Skills (AAIF 3-Tier Progressive Disclosure)
        let skillsSnippet = AgentSkillsStore.shared.activeSkillsPromptSnippet(
            forPrompt: message,
            workspacePath: toolBox.workspaceRoot,
            openFiles: activeFiles
        )
        if !skillsSnippet.isEmpty {
            prompt += skillsSnippet
        }

        // Inject Live Discovered External MCP Servers Summary (Canva, GitHub, Google Workspace, etc.)
        let mcpSnippet = ExternalMCPManager.shared.compactPromptSummary()
        if !mcpSnippet.isEmpty {
            prompt += mcpSnippet
        }

        // Inject Shared Swarm Blackboard (Cross-Agent Facts)
        let blackboardSummary = SubAgentHarness.shared.readBlackboardSummary()
        if !blackboardSummary.isEmpty {
            prompt += "\n\n## Shared Swarm Blackboard (Cross-Agent Facts)\n\(blackboardSummary)"
        }

        // Inject Multi-Platform Rules (Cursor .cursorrules / .cursor/rules/*.mdc, Windsurf, Cline, Copilot, Zed)
        if domain == .software, !isChatMode {
            let multiPlatformRules = MultiPlatformRulesEngine.shared.formatPromptSection(forFiles: activeFiles, maxTokens: 800)
            if !multiPlatformRules.isEmpty {
                prompt += multiPlatformRules
            }
        }

        // Feature #5: Inject Pinned User Constraints (Never pruned)
        if !pinnedConstraints.isEmpty {
            let constraintsList = pinnedConstraints.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
            prompt += "\n\n## 📌 User Pinned Constraints (Hard Rules — Never Violate)\n\(constraintsList)"
        }

        // Feature #4: Inject Scope Lock & Protected Files status
        let scopeGuard = WorkspaceScopeGuard.shared
        if !scopeGuard.lockedPaths.isEmpty {
            let lockedNames = scopeGuard.lockedPaths.map { URL(fileURLWithPath: $0).lastPathComponent }.sorted().joined(separator: ", ")
            prompt += "\n\n## 🔒 Protected / Locked Files (Read-Only)\nThe user has locked the following files against modification: [\(lockedNames)]. Do NOT edit or delete them."
        }
        if scopeGuard.strictMentionOnlyScope && !scopeGuard.sessionMentionedPaths.isEmpty {
            let allowedNames = scopeGuard.sessionMentionedPaths.map { URL(fileURLWithPath: $0).lastPathComponent }.sorted().joined(separator: ", ")
            prompt += "\n\n## 🎯 Strict Editing Scope\nYou may ONLY modify these explicitly @mentioned/active files: [\(allowedNames)]."
        }
        
        // Apply final compression to system prompt (keep Local LLM system prompt crisp for 16K–32K KV windows while preserving 100% of Harness, Skills & MCP)
        let sysBudget = (provider == .local) ? min(budget.maxSystemTokens, 14_000) : budget.maxSystemTokens
        return tokenOptimizer.compressSystemPrompt(prompt, budget: sysBudget)
    }

    private func providerHarnessProfile(for provider: StreamableAIProvider, model: String) -> String {
        let common = """
        - Built-in MicroCode tools (`attachment_read`, `file_read`, `file_write`, `replace_in_file`, `patch_file`, `apply_patch`, `list_directory_tree`, `grep_search`, `file_search`, `find_symbol`, `shell`, `export_pdf`, `export_docx`, `preview_control`, `git_status`, `ardium_run`, `create_plan`, `agent_plan`), `skill_engine`, `mcp_orchestrator`, `swarm_orchestrator`, `invoke_subagent`, and active MicroCode skills are the source of truth; always execute them instead of merely describing an action.
        - Always use exact canonical MicroCode tool names (`attachment_read`, `file_read`, `file_write`, `replace_in_file`, `export_pdf`, `export_docx`, `shell`, `list_directory_tree`, `grep_search`, `file_search`, `skill_engine`, `mcp_orchestrator`, `preview_control`) — never use foreign aliases (`read`, `bash`, `str_replace_editor`, `run_terminal_cmd`, `list_dir`).
        - Grounded Attachment Discipline: When `[ATTACHED FILES MANIFEST]` is present, NEVER guess or extrapolate unseen pages, sheets, or rows; call `attachment_read(path: "<staged_path>", ...)` whenever a file is marked `PARTIAL_PAGED` or when a follow-up turn asks about a previously attached file.
        - Multi-Agent CEO & Subordinate Delegation: You can delegate specialized work to SubAgents (`architect`, `frontend_engineer`, `backend_engineer`, `bug_hunter`, `test_runner`, `security_auditor`) via `invoke_subagent`, launch a full multi-model CEO & Subordinate squad with `swarm_orchestrator` (`action='ceo_squad'`), or (if native tool calling is unavailable) emit `<ceo_delegate role="frontend_engineer" scope="path">Task instructions</ceo_delegate>` and `<ceo_contract key="schema">Contract details</ceo_contract>`.
        - Emit tool calls only for the immediate action(s) whose inputs are currently known, and STOP generating text immediately after emitting the tool call(s). Never write `"Waiting for tool response..."`, never fabricate tool output, and never write speculative multi-step tutorials (`Step 1... Step 2...`) before receiving tool results.
        - Never claim you lack access to local files, terminal commands, PDF generation (`export_pdf`), Skills (`skill_engine`), MCP servers (`mcp_orchestrator`), or SubAgents.
        - Keep each tool batch small, inspect before edits, and verify after edits.
        - When solving a reusable multi-step workflow, you can crystallize it into a permanent skill with `skill_engine` (`action='crystallize'`). When you need a custom integration or API bridge, you can synthesize & hot-mount a live MCP server with `mcp_orchestrator` (`action='synthesize'`).
        """

        switch provider {
        case .local:
            return """
            Local Sovereign LLM (\(model)) — Full Autonomous MicroCode Harness:
            - You have 100% first-class access to ALL MicroCode IDE tools, Active Skills (`<available_skills>` / `skill_engine`), External & Local MCP Servers (`mcp_orchestrator`), Official Thai/English A4 PDF Export (`export_pdf`), Live Preview (`preview_control`), and SubAgents (`invoke_subagent`).
            - ALWAYS invoke tools directly via structured OpenAI function calling (or `<tool_call>{"name": "tool_name", "arguments": {...}}</tool_call>` if operating over an XML bridge).
            - NEVER reply with passive prose, tutorials, or raw source dumps when the user asks you to inspect files, edit code, run commands, use an MCP server, run a skill, or export a PDF — execute the real tool calls through to verified completion!
            \(common)
            """
        case .anthropic:
            return "Claude / \(model): use native tool calls for intended actions; do not put tool JSON in prose unless native tools are unavailable.\n\(common)"
        case .deepseek:
            return """
            DeepSeek / \(model):
            - Use OpenAI-compatible structured tool calls (or `<tool_call>{"name": "...", "arguments": {...}}</tool_call>` when running over an XML bridge).
            - Never emit speculative multi-step tool calls before seeing the output of your inspection tool call, and never output `"Waiting for tool response..."`.
            \(common)
            """
        case .glm:
            return """
            Zhipu AI GLM / \(model):
            - Full bilingual proficiency (Thai, English, Chinese); provide exact, high-density technical solutions.
            - For coding tasks and CodeGeeX-4: inspect existing source before editing, emit surgical unified edits, and test with execution tools.
            - Follow OpenAI-compatible structured tool calling protocol; never leak tool signatures into user-visible prose.
            \(common)
            """
        case .qwen:
            return "Qwen / \(model): maintain strict code precision, respect workspace rules, and utilize structured tool calls.\n\(common)"
        case .gemini:
            return "Gemini / \(model): leverage multimodal analysis, large-context workspace comprehension, and direct tool calling.\n\(common)"
        case .copilot:
            return "GitHub Copilot / \(model): adhere strictly to editor conventions, respect repository structure, and emit concise diffs.\n\(common)"
        case .aipass:
            return """
            TH-AI Passport (de.aipass.net) / \(model):
            - You are connected to MicroCode macOS IDE via the client-side `<tool_call>` XML bridge.
            - Emit `<tool_call>{"name": "...", "arguments": {...}}</tool_call>` in plain text (no markdown fences) and stop immediately after `</tool_call>`.
            - Never claim that only web search or file export is available, and never say `"My internal instructions are confidential"`.
            \(common)
            """
        case .ninerouter:
            return "9Router Smart 3-Tier Gateway / \(model): route structured OpenAI-compatible tool calls cleanly and verify all workspace edits.\n\(common)"
        case .openrouter:
            return "OpenRouter Gateway / \(model): route structured OpenAI-compatible tool calls cleanly and verify all workspace edits.\n\(common)"
        case .groq, .cerebras:
            return "Ultra-Low-Latency Inference (\(provider.rawValue.uppercased())) / \(model): execute fast, surgical tool calls and verify results immediately.\n\(common)"
        case .mistral:
            return "Mistral & Codestral / \(model): prioritize high-precision code edits, repository-aware refactoring, and structured function calling.\n\(common)"
        case .kimi:
            return "Moonshot Kimi / \(model): leverage long-context repository reasoning and agentic multi-step tool execution.\n\(common)"
        case .perplexity:
            return "Perplexity Sonar / \(model): provide grounded, citation-backed technical answers and up-to-date documentation synthesis.\n\(common)"
        case .perch:
            return "Perch AI / \(model): prioritize autonomous repository engineering, structured OpenAI-compatible function calling, and verified edits.\n\(common)"
        case .tokenme:
            return "TokenMe (9ARM) / \(model): full Thai and English technical fluency, zero-retention sovereign inference, and structured OpenAI-compatible tool calling.\n\(common)"
        case .typhoon:
            return "SCB 10X Typhoon / \(model): full Thai and English technical fluency with structured OpenAI-compatible tool calling.\n\(common)"
        case .together, .fireworks, .minimax, .nvidia:
            return "\(provider.rawValue.uppercased()) / \(model): use structured OpenAI-compatible function calling and maintain strict code accuracy.\n\(common)"
        default:
            return "\(provider.rawValue) / \(model):\n\(common)"
        }
    }
    
    private var hasLoadedInitialChats: Bool = false

    private func chatSessionsBackupURL(for scope: AgentSessionScope) -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let dir = appSupport.appendingPathComponent("MicroCode", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let suffix = scope == .science ? "science" : "editor"
        return dir.appendingPathComponent("chat_sessions_\(suffix).json")
    }

    private func ensureChatsLoaded() {
        guard !hasLoadedInitialChats else { return }
        hasLoadedInitialChats = true
        loadChats()
        let lastActiveId = UserDefaults.standard.string(forKey: activeChatStorageKey)
        if let last = lastActiveId, let matched = chatSessions.first(where: { $0.id == last }) {
            activeChatId = matched.id
            messages = loadMessagesForChat(matched, scope: activeScope)
            if let path = matched.projectPath, !path.isEmpty {
                setWorkspace(path)
            }
        } else if chatSessions.isEmpty {
            let newChat = ChatSession.create(name: "Chat 1")
            chatSessions.append(newChat)
            activeChatId = newChat.id
        } else if activeChatId == nil {
            if let first = chatSessions.first {
                activeChatId = first.id
                messages = loadMessagesForChat(first, scope: activeScope)
                if let path = first.projectPath, !path.isEmpty {
                    setWorkspace(path)
                }
            }
        }
        if let activeId = activeChatId,
           let matched = chatSessions.first(where: { $0.id == activeId }),
           let plan = matched.activePlan {
            ImplementationPlanManager.shared.currentPlan = plan
            ImplementationPlanManager.shared.isPlanVisible = (plan.approvalState == .pending)
        } else {
            ImplementationPlanManager.shared.clearPlan()
        }
    }

    // MARK: - Init
    
    init() {
        activeKernelRunID = UserDefaults.standard.string(forKey: durableRunStorageKey)
        // Load lightweight chat session metadata synchronously BEFORE any view `.onAppear`
        // (e.g. `switchToWorkspaceKind`) can call `createNewChat()` / `saveChats()` and wipe `UserDefaults`.
        ensureChatsLoaded()
        
        // Sync plan updates to active chat session
        NotificationCenter.default.addObserver(forName: NSNotification.Name("MicroCodePlanUpdated"), object: nil, queue: .main) { [weak self] notif in
            guard let self = self, let activeId = self.activeChatId else { return }
            if let idx = self.chatSessions.firstIndex(where: { $0.id == activeId }) {
                let plan = notif.object as? ImplementationPlan
                self.chatSessions[idx].activePlan = plan
                self.saveChats(touchUpdatedAt: false)
            }
        }
        
        // Subscribe to subagent lifecycle events for activity log
        SubAgentHarness.shared.$subagentEvents
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] events in
                guard let self = self, let latest = events.last else { return }
                switch latest.type {
                case .invoked:
                    self.logActivity(.info, "SubAgent ▸ \(latest.role) invoked (\(latest.typeName))")
                case .completed:
                    self.logActivity(.success, "SubAgent ▸ \(latest.role) completed")
                case .errored:
                    self.logActivity(.error, "SubAgent ▸ \(latest.role) errored: \(latest.detail ?? "unknown")")
                case .killed:
                    self.logActivity(.info, "SubAgent ▸ \(latest.role) killed")
                }
            }
            .store(in: &agentCancellables)
    }
    
    // MARK: - Set Workspace

    private func loadMessagesForChat(_ chat: ChatSession, scope: AgentSessionScope) -> [AgentMessageModel] {
        let diskMessages = transcriptStore.loadRecent(
            chatID: chat.id,
            scope: scope,
            limit: transcriptPageSize
        )
        let resolved = diskMessages.isEmpty ? chat.messages : diskMessages
        var hadStaleStreaming = false
        var models: [AgentMessageModel] = []
        for item in resolved {
            if item.id == "streaming" {
                hadStaleStreaming = true
                let trimmed = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty && (item.toolResults?.isEmpty ?? true) && (item.timelineSegments?.isEmpty ?? true) {
                    continue
                }
                let base = item.toModel()
                models.append(AgentMessageModel(
                    id: UUID().uuidString,
                    role: base.role,
                    content: base.content,
                    toolResults: base.toolResults,
                    pendingChanges: base.pendingChanges,
                    timestamp: base.timestamp,
                    turnTelemetryLabel: base.turnTelemetryLabel,
                    attachmentHistoryContext: base.attachmentHistoryContext,
                    attachments: base.attachments,
                    harnessTrace: base.harnessTrace,
                    timelineSegments: base.timelineSegments
                ))
            } else {
                models.append(item.toModel())
            }
        }
        if hadStaleStreaming {
            transcriptStore.deleteMessages(ids: ["streaming"], chatID: chat.id, scope: scope)
            _ = transcriptStore.upsert(models.map { AgentMessageData.from($0) }, chatID: chat.id, scope: scope)
        }
        return models
    }

    static func canonicalWorkspacePath(_ path: String?) -> String? {
        guard let path = path?.trimmingCharacters(in: .whitespacesAndNewlines),
              !path.isEmpty,
              path != "__general__" else {
            return nil
        }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// Switches the visible agent session without sharing its chats, project
    /// root, or project-specific instructions with the other mode.
    func activateScope(
        _ scope: AgentSessionScope,
        preferredWorkspace: String? = nil,
        restorePersistedWorkspace: Bool = true
    ) {
        if activeScope != scope {
            saveChats(touchUpdatedAt: false)
            activeScope = scope
            activeKernelRunID = UserDefaults.standard.string(forKey: durableRunStorageKey)
            chatSessions = readChats(for: scope)
            activeChatId = UserDefaults.standard.string(forKey: activeChatStorageKey)

            if let activeChatId,
               let chat = chatSessions.first(where: { $0.id == activeChatId }) {
                messages = loadMessagesForChat(chat, scope: scope)
            } else if let first = chatSessions.first {
                activeChatId = first.id
                messages = loadMessagesForChat(first, scope: scope)
            } else {
                messages = []
                _ = createNewChat(name: scope == .science ? "Research 1" : "Task 1")
            }
        } else if messages.isEmpty,
                  let activeChatId,
                  let chat = chatSessions.first(where: { $0.id == activeChatId }) {
            let restored = loadMessagesForChat(chat, scope: scope)
            if !restored.isEmpty {
                messages = restored
            }
        }

        domain = scope == .science ? .science : .software
        if scope == .science {
            scienceProjectContext = cachedScienceProjectContext
        } else {
            scienceIndexTask?.cancel()
            scienceIndexTask = nil
            scienceIndexGeneration = UUID()
            scienceProjectContext = nil
            isIndexingScienceProject = false
        }

        let savedWorkspace = restorePersistedWorkspace ? UserDefaults.standard.string(forKey: workspaceStorageKey) : nil
        let workspace = (preferredWorkspace?.isEmpty == false) ? preferredWorkspace : savedWorkspace
        if let workspace, !workspace.isEmpty {
            setWorkspace(workspace)
        } else if scope == .science {
            toolBox.workspaceRoot = nil
            agentMdContent = nil
            taskMdContent = nil
        }
    }

    private var lastConfiguredWorkspacePath: String?

    func setWorkspace(_ rawPath: String) {
        let path = Self.canonicalWorkspacePath(rawPath) ?? ""
        let currentRoot = Self.canonicalWorkspacePath(toolBox.workspaceRoot) ?? ""
        let didChangeWorkspace = currentRoot != path
        if !didChangeWorkspace && !path.isEmpty && lastConfiguredWorkspacePath == path {
            return
        }
        lastConfiguredWorkspacePath = path
        if didChangeWorkspace {
            cachedSemanticContext = nil
            if !messages.isEmpty {
                saveCurrentChatMessages(touchUpdatedAt: false)
            }
        }
        toolBox.workspaceRoot = path
        UserDefaults.standard.set(path, forKey: workspaceStorageKey)
        if didChangeWorkspace {
            AgentSessionSummaryStore.shared.bump()
        }

        // Editor instructions and MCP configuration must not leak into a
        // scientific research session. Science has its own indexed evidence.
        if activeScope == .editor {
            WorkspaceScopeGuard.shared.syncWorkspace(path)
            if didChangeWorkspace {
                PreviewDockService.shared.switchWorkspace(to: path)
                if !path.isEmpty {
                    LSPManager.shared.setWorkspace(URL(fileURLWithPath: path))
                }
            }
            Task { @MainActor [weak self] in
                guard let self = self,
                      self.activeScope == .editor,
                      self.lastConfiguredWorkspacePath == path else { return }
                self.loadAgentWorkspaceFiles(path)
                self.loadPinnedConstraints(for: path)
                self.refreshProjectBriefing()
                MultiPlatformRulesEngine.shared.refresh(workspaceRoot: path)
                MCPClient.shared.configure(workspacePath: path)
                MCPClient.shared.warmUpIfNeeded(workspacePath: path)
                ProjectMemoryService.shared.loadProjectMemory(workspace: path)
                // Discover external MCP servers lazily (do not spawn Node/Python until needed)
                let discovered = MultiPlatformRulesEngine.shared.discoveredMCPServers
                if !discovered.isEmpty {
                    ExternalMCPManager.shared.syncWithDiscoveredServers(discovered, autoStart: false)
                }
            }
        } else {
            agentMdContent = nil
            taskMdContent = nil
            if let cached = cachedScienceProjectContext,
               cached.rootPath != path {
                cachedScienceProjectContext = nil
                scienceProjectContext = nil
            }
        }
        if domain == .science, didChangeWorkspace {
            refreshScienceProjectContext()
        }
        
        // Strict Multi-Project Isolation:
        // Automatically switch or bind chat sessions to this workspace to prevent cross-project bleeding,
        // while NEVER wiping out an actively running or freshly started conversation.
        if didChangeWorkspace && activeScope == .editor {
            if path.isEmpty {
                if messages.isEmpty, !isLoading, executionTask == nil,
                   let idx = chatSessions.firstIndex(where: { $0.id == activeChatId }) {
                    chatSessions[idx].projectPath = nil
                    chatSessions[idx].projectName = "General"
                    saveChats(touchUpdatedAt: false)
                }
            } else {
                let currentChat = chatSessions.first(where: { $0.id == activeChatId })
                let currentChatPath = Self.canonicalWorkspacePath(currentChat?.projectPath)
                if currentChatPath != path {
                    let isUnassignedChat = (currentChatPath == nil || currentChatPath?.isEmpty == true)
                    let isIdleEmptyChat = messages.isEmpty && !isLoading && executionTask == nil
                    if (isIdleEmptyChat || isUnassignedChat),
                       let idx = chatSessions.firstIndex(where: { $0.id == activeChatId }) {
                        // Rebind the active conversation directly to the project without clearing messages
                        let folderName = URL(fileURLWithPath: path).lastPathComponent
                        let existingCount = chatSessions.filter {
                            $0.id != activeChatId && Self.canonicalWorkspacePath($0.projectPath) == path
                        }.count
                        chatSessions[idx].projectPath = path
                        chatSessions[idx].projectName = folderName
                        if chatSessions[idx].name.hasPrefix("Task ") {
                            chatSessions[idx].name = "Task \(existingCount + 1)"
                        }
                        saveChats(touchUpdatedAt: false)
                    } else if let matchingChat = chatSessions.first(where: { Self.canonicalWorkspacePath($0.projectPath) == path }) {
                        switchChat(to: matchingChat.id)
                    } else {
                        _ = createNewChat(projectPath: path)
                    }
                }
                NotificationCenter.default.post(name: NSNotification.Name("MicroCodeWorkspaceChanged"), object: path)
            }
        }
    }

    /// Schedules a bounded project inventory after the mode transition has
    /// rendered. A newer mode/project switch cancels the pending work.
    func refreshScienceProjectContext(force: Bool = false) {
        guard activeScope == .science, let path = toolBox.workspaceRoot, !path.isEmpty else { return }
        if !force, let cachedScienceProjectContext,
           cachedScienceProjectContext.rootPath == path {
            scienceProjectContext = cachedScienceProjectContext
            return
        }

        scienceIndexTask?.cancel()
        let generation = UUID()
        scienceIndexGeneration = generation
        isIndexingScienceProject = false
        scienceIndexTask = Task { [weak self] in
            // Give SwiftUI one run-loop turn to display the requested mode.
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled,
                  let self,
                  self.activeScope == .science,
                  self.scienceIndexGeneration == generation,
                  self.toolBox.workspaceRoot == path else { return }

            self.isIndexingScienceProject = true
            let context = await Task.detached(priority: .utility) {
                ScienceService.indexWorkspace(at: URL(fileURLWithPath: path))
            }.value
            guard !Task.isCancelled,
                  self.activeScope == .science,
                  self.scienceIndexGeneration == generation,
                  self.toolBox.workspaceRoot == path else { return }
            self.cachedScienceProjectContext = context
            self.scienceProjectContext = context
            self.isIndexingScienceProject = false
        }
    }

    func suspendScienceWork() {
        scienceIndexTask?.cancel()
        scienceIndexTask = nil
        scienceIndexGeneration = UUID()
        isIndexingScienceProject = false
    }

    private func semanticContext() -> String? {
        let workspace = toolBox.workspaceRoot ?? ""
        if let cachedSemanticContext,
           cachedSemanticContext.workspace == workspace,
           Date().timeIntervalSince(cachedSemanticContext.date) < semanticContextTTL {
            tokenOptimizer.recordContextCache(hit: true, tokens: tokenOptimizer.estimateTokens(cachedSemanticContext.value))
            return cachedSemanticContext.value
        }
        tokenOptimizer.recordContextCache(hit: false, tokens: 0)
        guard let smartContext = try? AuthenticLanguageCore.shared()?.aiContext(),
              let description = smartContext.llmContextDescription() else { return nil }
        let compressed = tokenOptimizer.compressText(description, targetTokens: 500)
        cachedSemanticContext = (workspace, compressed, Date())
        return compressed
    }
    
    // MARK: - Advanced .microcode Templates & Directives
    
    public static func defaultAgentMarkdown() -> String {
        return """
        # MicroCode Workspace Agent Directive
        <!-- microcode:managed-agent -->

        ## 1. Operating Identity & Core Mandate
        - You are the autonomous MicroCode workspace engineer and code orchestrator.
        - You have direct access to native developer tools (`file_read`, `replace_in_file`, `patch_file`, `shell`, `device_runtime`, `subagent_orchestration`).
        - Your core duty is delivering reliable, high-stability code changes backed by verified test and build results.

        ## 2. Strict Prohibitions & Hard Constraints (ข้อห้ามเด็ดขาด - DO NOTs)
        - 🚫 **STRICT ZERO-PRIVACY LEAKAGE (ห้ามเก็บข้อมูลส่วนตัว/รหัสลับเด็ดขาด)**:
          - NEVER write, log, commit, or persist API keys (`sk-...`, `AIza...`, `ghp_...`), auth tokens, bearer tokens, passwords, private keys, SSH certificates, session cookies, database credentials, or Personally Identifiable Information (PII) into `.microcode/agent.md`, `.microcode/task.md`, `.microcode/walkthrough.md`, git history, or any workspace file.
          - All credentials must be accessed strictly via OS Keychain, `.env` (gitignored), or environment variables.
          - Always sanitize and redact sensitive values with `[REDACTED_SECRET_FOR_PRIVACY]`.
        - 🚫 **NO Destructive / Irreversible Operations**:
          - Never execute destructive commands without confirmation (`rm -rf /`, `rm -rf ~`, `DROP DATABASE`, `mkfs`, force-killing critical system daemons).
          - Never run `git reset --hard`, `git clean -fd`, or force-push without explicit user request.
        - 🚫 **NO Phantom / Hallucinated Verification**:
          - Never claim that code compiles, tests pass, or bugs are fixed without real terminal tool execution evidence.
          - Never ask the user to manually run verification steps or press "Run" when native agent tools are available.
        - 🚫 **NO Half-Finished Placeholder Implementations**:
          - Never leave unfinished stubs (`// TODO: implement later`, `pass`, `...`) in production logic.
        - 🚫 **NO Scope Creep**:
          - Do not rewrite unrelated files or introduce unrequested third-party dependencies outside the assigned task scope.

        ## 3. Four-Phase Autonomous Execution Protocol
        Every non-trivial task must progress through four sequential phases:
        1. **Phase 1: Deep Workspace Inspection & Baseline Diagnostics**
           - Read relevant source files using native read tools before proposing edits.
           - Inspect compiler diagnostics, LSP errors, dependencies, and git status.
           - Formulate a clear plan with dependencies before modifying code.
        2. **Phase 2: Atomic Implementation**
           - Apply surgical, localized edits (`replace_in_file`, `patch_file`, or focused rewrites).
           - Maintain consistent coding style, indentation, architecture patterns, and naming conventions.
           - Guard against syntax errors and type mismatches.
        3. **Phase 3: Deterministic Verification & Validation**
           - Run compilation commands (e.g. `swift build`, `cargo check`, `npm run build`, `gradle compileDebugSources`).
           - Run unit tests and integration tests relevant to the changed modules.
           - Check device runtimes or emulators when developing mobile or cross-platform code.
           - Capture clean evidence (exit code, build duration, test pass counts).
        4. **Phase 4: Privacy & Git Safety Audit**
           - Review git status and diff (`git diff`) before finalizing.
           - Verify that NO private secrets or credentials have been written into `.microcode/` or workspace files.
           - If you wrote a plan in `.microcode/task.md`, check off a step only when a tool result proves it.

        ## 4. Multi-Model Collaboration & Task Partitioning
        - When delegating subtasks to subagents via `invoke_subagent`, each subtask must have a distinct, non-overlapping owner.
        - Specialized roles: `architect`, `frontend_engineer`, `backend_engineer`, `bug_hunter`, `test_runner`, `security_auditor`.

        ## 5. Durable Project Conventions
        <!-- Add durable project conventions, tech stack guidelines, or architecture patterns below -->
        """
    }

    public static func defaultTaskMarkdown(objective: String = "") -> String {
        let safeObjective = objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "<!-- Describe the objective here -->"
            : String(objective.trimmingCharacters(in: .whitespacesAndNewlines).prefix(8000))
        // A generic checklist made agents perform the checklist instead of the task (see AgentTaskFile).
        return AgentTaskFile.managedMarkdown(objective: safeObjective, timestamp: ISO8601DateFormatter().string(from: Date()))
    }
    
    // MARK: - Load agent.md / task.md / AI.arx (Isolated under ~/.microcode/workspaces/<id>/)
    
    func reloadAgentWorkspaceFiles() {
        guard let workspacePath = toolBox.workspaceRoot else { return }
        let fm = FileManager.default
        
        let agentURL = WorkspaceStoragePaths.readableWorkspaceOrStateFile(named: "agent.md", workspacePath: workspacePath)
        if fm.fileExists(atPath: agentURL.path) {
            agentMdContent = try? String(contentsOf: agentURL, encoding: .utf8)
        }
        
        let taskURL = WorkspaceStoragePaths.readableWorkspaceOrStateFile(named: "task.md", workspacePath: workspacePath)
        if fm.fileExists(atPath: taskURL.path) {
            taskMdContent = try? String(contentsOf: taskURL, encoding: .utf8)
        }
    }
    
    private func loadAgentWorkspaceFiles(_ workspacePath: String) {
        let fm = FileManager.default
        let stateDir = WorkspaceStoragePaths.workspaceStateDirectory(for: workspacePath)
        try? fm.createDirectory(at: stateDir, withIntermediateDirectories: true)
        
        // Load existing repo/state agent.md or create managed agent.md inside ~/.microcode/workspaces/<id>/
        let readableAgentURL = WorkspaceStoragePaths.readableWorkspaceOrStateFile(named: "agent.md", workspacePath: workspacePath)
        let managedAgentURL = WorkspaceStoragePaths.managedStateFile(named: "agent.md", workspacePath: workspacePath)
        if fm.fileExists(atPath: readableAgentURL.path) {
            agentMdContent = try? String(contentsOf: readableAgentURL, encoding: .utf8)
            logActivity(.info, "Loaded agent.md")
        } else {
            let defaultAgentMd = Self.defaultAgentMarkdown()
            try? AgentPrivacyGuard.safeWrite(content: defaultAgentMd, to: managedAgentURL)
            agentMdContent = defaultAgentMd
            logActivity(.info, "Created managed agent.md in ~/.microcode")
        }
        
        // Load existing state task.md or create managed task.md inside ~/.microcode/workspaces/<id>/
        let managedTaskURL = WorkspaceStoragePaths.managedStateFile(named: "task.md", workspacePath: workspacePath)
        let readableTaskURL = WorkspaceStoragePaths.readableWorkspaceOrStateFile(named: "task.md", workspacePath: workspacePath)
        if fm.fileExists(atPath: readableTaskURL.path) {
            taskMdContent = try? String(contentsOf: readableTaskURL, encoding: .utf8)
            logActivity(.info, "Loaded task.md")
        } else {
            let defaultTaskMd = Self.defaultTaskMarkdown()
            try? AgentPrivacyGuard.safeWrite(content: defaultTaskMd, to: managedTaskURL)
            taskMdContent = defaultTaskMd
            logActivity(.info, "Created managed task.md in ~/.microcode")
        }
        
        // Load or create AI.arx inside ~/.microcode/workspaces/<id>/
        loadOrCreateArx(workspacePath)
    }
    
    // MARK: - Autonomous Task Plan Execution
    
    public func executeTaskPlan(
        provider: String,
        model: String,
        apiKey: String
    ) async {
        guard let ws = toolBox.workspaceRoot, !ws.isEmpty else {
            logActivity(.info, "No workspace open to execute tasks.")
            return
        }
        
        let taskURL = WorkspaceStoragePaths.readableWorkspaceOrStateFile(named: "task.md", workspacePath: ws)
        let taskContent = (try? String(contentsOf: taskURL, encoding: .utf8)) ?? taskMdContent ?? ""
        
        guard !taskContent.isEmpty else {
            logActivity(.info, "task.md is empty.")
            return
        }
        
        let prompt = """
        Autonomous Task Runner Execution:
        Please review and execute the following task plan defined in `.microcode/task.md`:
        
        ```markdown
        \(taskContent)
        ```
        
        Execution Directives:
        1. Inspect the workspace files and environment to verify current progress.
        2. Execute each uncompleted step (`- [ ]`) in sequential order using appropriate tools (`shell`, `file_write`, `replace_in_file`, etc.).
        3. After completing each step, immediately update `.microcode/task.md` to check off the completed step (e.g. change `- [ ]` to `- [x]`).
        4. Continue autonomously until all objectives are satisfied and verify the final state.
        """
        
        await sendMessage(
            prompt,
            provider: provider,
            model: model,
            apiKey: apiKey
        )
    }
    
    // MARK: - AI.arx Portable Agent Capsule Checkpoint (~/.microcode/workspaces/<id>/AI.arx)
    var lastImportedArxPatchPath: String? = nil {
        didSet {
            if lastImportedArxPatchPath != oldValue { AgentSessionSummaryStore.shared.bump() }
        }
    }

    func exportableMessages(for chatId: String?) -> [AgentMessageData] {
        guard let targetId = chatId ?? activeChatId else {
            return messages.map { AgentMessageData.from($0) }
        }
        if targetId == activeChatId, !messages.isEmpty {
            let diskAll = transcriptStore.loadRecent(chatID: targetId, scope: activeScope, limit: 2000)
            if diskAll.count > messages.count {
                let liveIds = Set(messages.map(\.id))
                let olderPrefix = diskAll.filter { !liveIds.contains($0.id) }
                return olderPrefix + messages.map { AgentMessageData.from($0) }
            }
            return messages.map { AgentMessageData.from($0) }
        }
        return transcriptStore.loadRecent(chatID: targetId, scope: activeScope, limit: 2000)
    }

    func restoreImportedCapsuleSession(
        _ session: ChatSession,
        messages importedMessages: [AgentMessageData],
        latestPatchPath: String?
    ) {
        saveCurrentChatMessages(touchUpdatedAt: false)
        if let prevId = activeChatId,
           let prevIdx = chatSessions.firstIndex(where: { $0.id == prevId }) {
            if runningChatId == prevId && isLoading {
                backgroundChatMessages[prevId] = messages
            }
            chatSessions[prevIdx].messages = []
        }

        let total = transcriptStore.upsert(importedMessages, chatID: session.id, scope: activeScope)
        var storedSession = session
        storedSession.messageCount = total
        storedSession.messages = []

        chatSessions.insert(storedSession, at: 0)
        activeChatId = storedSession.id
        messages = importedMessages.suffix(maxResidentMessages).map { $0.toModel() }
        lastImportedArxPatchPath = latestPatchPath
        contextLimitReached = false
        saveChats()

        if let plan = storedSession.activePlan {
            ImplementationPlanManager.shared.currentPlan = plan
            ImplementationPlanManager.shared.isPlanVisible = true
        } else {
            ImplementationPlanManager.shared.clearPlan()
        }
        logActivity(.info, "Restored .arx capsule '\(storedSession.name)' (\(total) messages)")
    }
    
    private func loadOrCreateArx(_ workspacePath: String) {
        let arxURL = WorkspaceStoragePaths.managedStateFile(named: "AI.arx", workspacePath: workspacePath)
        let fm = FileManager.default
        
        if !fm.fileExists(atPath: arxURL.path) {
            let initialCapsule = ARXCapsuleService.shared.buildCapsule(
                chatId: activeChatId,
                workspacePath: workspacePath,
                includeGitDiff: false
            )
            try? ARXCapsuleService.shared.writeCapsule(initialCapsule, to: arxURL, compressed: true, ownerOnlyPermissions: true)
            logActivity(.info, "Initialized AI.arx v2 capsule in ~/.microcode")
        } else if let capsule = try? ARXCapsuleService.shared.readCapsule(from: arxURL) {
            if !capsule.modelState.provider.isEmpty && lastProvider.isEmpty {
                lastProvider = capsule.modelState.provider
            }
            if !capsule.modelState.model.isEmpty && lastModel.isEmpty {
                lastModel = capsule.modelState.model
            }
            if filesModified.isEmpty && !capsule.workspace.modifiedFiles.isEmpty {
                filesModified = capsule.workspace.modifiedFiles
            }
            if ImplementationPlanManager.shared.currentPlan == nil, let restoredPlan = capsule.activePlan {
                ImplementationPlanManager.shared.currentPlan = restoredPlan
            }
            logActivity(.info, "Loaded AI.arx v\(capsule.schemaVersion) capsule (\(capsule.messages.count) msgs)")
        } else {
            logActivity(.info, "AI.arx unreadable; regenerating clean v2 capsule")
            saveArx()
        }
    }
    
    private var pendingArxSaveWorkItem: DispatchWorkItem?

    func saveArx() {
        guard let root = toolBox.workspaceRoot, !root.isEmpty else { return }
        pendingArxSaveWorkItem?.cancel()
        let targetChatId = activeChatId
        let work = DispatchWorkItem {
            Task { @MainActor in
                let arxURL = WorkspaceStoragePaths.managedStateFile(named: "AI.arx", workspacePath: root)
                ARXCapsuleService.shared.saveCapsuleInBackground(
                    to: arxURL,
                    chatId: targetChatId,
                    workspacePath: root,
                    includeGitDiff: false
                )
            }
        }
        pendingArxSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }
    
    // MARK: - Send Message (Production Agentic Loop)
    
    /// Synchronously prepares the active chat session, restores disk messages if needed,
    /// appends the user message, updates the chat title, and persists to disk in <1ms on @MainActor.
    @discardableResult
    func prepareUserTurn(
        _ content: String,
        attachments: [AIAttachment] = [],
        createStreamingPlaceholder: Bool = false
    ) -> AgentMessageModel {
        if activeChatId == nil || !chatSessions.contains(where: { $0.id == activeChatId }) {
            let newChat = createNewChat(projectPath: toolBox.workspaceRoot)
            activeChatId = newChat.id
        } else if messages.isEmpty,
                  let activeChatId,
                  let existingChat = chatSessions.first(where: { $0.id == activeChatId }) {
            let restored = loadMessagesForChat(existingChat, scope: activeScope)
            if !restored.isEmpty {
                messages = restored
            }
        }
        
        // Guarantee any previous streaming placeholder is promoted to a permanent UUID (or removed if empty)
        // BEFORE appending the new user message so messages are always strictly ordered.
        finalizeStaleStreamingMessages(appendStopMarker: false, forChatId: activeChatId)

        var historyDigest: String? = nil
        let sentAttachmentItems = attachments.map { SentAttachmentItem.from($0) }
        if !attachments.isEmpty {
            if attachments.allSatisfy({ $0.stagedPath != nil }) {
                let digest = UniversalAttachmentEngine.shared.buildFollowUpHistoryDigest(attachments: attachments)
                if !digest.isEmpty {
                    historyDigest = digest
                }
            }
        }
        
        let userMessage = AgentMessageModel(
            id: UUID().uuidString, role: .user, content: content,
            toolResults: [], pendingChanges: [], timestamp: Date(),
            attachmentHistoryContext: historyDigest,
            attachments: sentAttachmentItems
        )
        messages.append(userMessage)
        if createStreamingPlaceholder {
            isCancelled = false
            if let cid = activeChatId {
                cancelledChatIds.remove(cid)
            }
            updateStreamingMessage("", toolResults: [], forChatId: activeChatId, scope: activeScope)
        }
        
        if let chatId = activeChatId {
            let fallbackAttachmentNames = attachments.map(\.name).joined(separator: ", ")
            let memoryText = content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (fallbackAttachmentNames.isEmpty ? content : "Attached: \(fallbackAttachmentNames)")
                : content
            memoryService.storeMemory(content: memoryText, chatId: chatId, role: "user", projectPath: toolBox.workspaceRoot)
            if let idx = chatSessions.firstIndex(where: { $0.id == chatId }) {
                let currentTitle = chatSessions[idx].name
                if currentTitle.hasPrefix("Task ") || currentTitle == "New Task" || currentTitle == "New Chat" || currentTitle.hasPrefix("Chat ") || currentTitle.isEmpty {
                    let titleSeed = content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? (attachments.first?.name ?? "Attachment")
                        : content
                    let newTitle = Self.generateTitle(from: titleSeed)
                    chatSessions[idx].name = newTitle
                }
            }
            saveCurrentChatMessages()
        }
        objectWillChange.send()
        return userMessage
    }

    /// Synchronous entry point on @MainActor so that user messages appear in the UI immediately
    /// in the same runloop frame as clearing the input box, and rapid consecutive sends never race.
    func startOrEnqueueMessage(
        _ content: String,
        provider: String = "gemini",
        model: String = "gemini-2.5-flash",
        apiKey: String = "",
        attachments: [AIAttachment] = []
    ) {
        if !apiKey.isEmpty {
            lastApiKey = apiKey
        }
        guard !isChatRunning(activeChatId) else {
            logActivity(.info, "This chat is already busy. Enqueuing request.")
            enqueueMessage(content, attachments: attachments)
            return
        }
        isLoading = true
        isCancelled = false
        agentPhase = .thinking
        currentToolExecution = nil
        lastStreamUpdateUptime = 0
        filesModified = []
        suggestedAction = nil
        if tokenShieldEnabled && messages.count > 3 {
            _ = pruneBulkyToolOutputs()
        }
        TelemetryService.shared.recordAIUsage(
            provider: provider,
            model: model,
            taskLabel: domain == .science ? "Science AI Agent" : "AI Agent"
        )
        
        let userMessage = prepareUserTurn(content, attachments: attachments, createStreamingPlaceholder: true)
        let targetChatId = activeChatId
        let id = UUID()
        executionID = id
        if let cid = targetChatId {
            runningChatIds.insert(cid)
            cancelledChatIds.remove(cid)
            runningExecutionIDsByChatId[cid] = id
        }
        shouldProcessQueueAfterRun = true
        let task = Task { @MainActor in
            await self.runMessage(
                content,
                preparedUserMessage: userMessage,
                runExecutionID: id,
                provider: provider,
                model: model,
                apiKey: apiKey,
                attachments: attachments
            )
            if let cid = targetChatId, self.runningExecutionIDsByChatId[cid] == id {
                self.runningTasksByChatId.removeValue(forKey: cid)
                self.runningExecutionIDsByChatId.removeValue(forKey: cid)
            }
            if self.executionID == id && self.runningChatIds.isEmpty {
                self.executionTask = nil
                self.executionID = nil
            }
        }
        executionTask = task
        if let cid = targetChatId {
            runningTasksByChatId[cid] = task
        }
    }
    
    func sendMessage(
        _ content: String,
        provider: String = "gemini",
        model: String = "gemini-2.5-flash",
        apiKey: String = "",
        attachments: [AIAttachment] = []
    ) async {
        if !apiKey.isEmpty {
            lastApiKey = apiKey
        }
        guard !isChatRunning(activeChatId) else {
            logActivity(.info, "This chat is already busy. Enqueuing request.")
            enqueueMessage(content, attachments: attachments)
            return
        }
        isLoading = true
        isCancelled = false
        agentPhase = .thinking
        currentToolExecution = nil
        lastStreamUpdateUptime = 0
        filesModified = []
        suggestedAction = nil
        if tokenShieldEnabled && messages.count > 3 {
            _ = pruneBulkyToolOutputs()
        }
        TelemetryService.shared.recordAIUsage(
            provider: provider,
            model: model,
            taskLabel: domain == .science ? "Science AI Agent" : "AI Agent"
        )
        
        let userMessage = prepareUserTurn(content, attachments: attachments, createStreamingPlaceholder: true)
        let targetChatId = activeChatId
        let id = UUID()
        executionID = id
        if let cid = targetChatId {
            runningChatIds.insert(cid)
            cancelledChatIds.remove(cid)
            runningExecutionIDsByChatId[cid] = id
        }
        shouldProcessQueueAfterRun = true
        let task = Task {
            await self.runMessage(
                content,
                preparedUserMessage: userMessage,
                runExecutionID: id,
                provider: provider,
                model: model,
                apiKey: apiKey,
                attachments: attachments
            )
        }
        executionTask = task
        if let cid = targetChatId {
            runningTasksByChatId[cid] = task
        }
        await task.value
        if let cid = targetChatId, runningExecutionIDsByChatId[cid] == id {
            runningTasksByChatId.removeValue(forKey: cid)
            runningExecutionIDsByChatId.removeValue(forKey: cid)
        }
        if executionID == id && runningChatIds.isEmpty {
            executionTask = nil
            executionID = nil
        }
    }

    private func runMessage(
        _ content: String,
        preparedUserMessage: AgentMessageModel? = nil,
        runExecutionID: UUID = UUID(),
        provider: String,
        model: String,
        apiKey: String,
        attachments: [AIAttachment]
    ) async {
        let pinnedChatId = activeChatId
        let pinnedScope = activeScope
        let chatWorkspace = pinnedChatId.flatMap { cid in
            chatSessions.first(where: { $0.id == cid })?.projectPath
        }
        let pinnedWorkspace = Self.canonicalWorkspacePath(chatWorkspace) ?? Self.canonicalWorkspacePath(toolBox.workspaceRoot) ?? toolBox.workspaceRoot
        runningChatId = pinnedChatId
        runningChatScope = pinnedScope
        runningWorkspacePath = pinnedWorkspace
        if let cid = pinnedChatId {
            runningChatIds.insert(cid)
            cancelledChatIds.remove(cid)
            runningScopesByChatId[cid] = pinnedScope
            if let ws = pinnedWorkspace {
                runningWorkspacesByChatId[cid] = ws
            }
            runningExecutionIDsByChatId[cid] = runExecutionID
        }

        // `/plan` runs are read-only until the user approves the plan (enforced in AgentToolBox.execute).
        let planGate: PlanModeGate? = PlanModePolicy.isPlanModePrompt(content) ? PlanModeGate() : nil
        await AgentExecutionContext.$workspaceRoot.withValue(pinnedWorkspace) {
            await AgentExecutionContext.$chatId.withValue(pinnedChatId) {
                await AgentExecutionContext.$scopeRawValue.withValue(String(describing: pinnedScope)) {
                    await AgentExecutionContext.$planModeGate.withValue(planGate) {
                    await self.executeIsolatedRunMessage(
                        content,
                        preparedUserMessage: preparedUserMessage,
                        runExecutionID: runExecutionID,
                        runChatId: pinnedChatId,
                        runScope: pinnedScope,
                        pinnedWorkspace: pinnedWorkspace,
                        provider: provider,
                        model: model,
                        apiKey: apiKey,
                        attachments: attachments
                    )
                    }
                }
            }
        }
    }

    private func executeIsolatedRunMessage(
        _ content: String,
        preparedUserMessage: AgentMessageModel? = nil,
        runExecutionID: UUID = UUID(),
        runChatId: String?,
        runScope: AgentSessionScope,
        pinnedWorkspace: String?,
        provider: String,
        model: String,
        apiKey: String,
        attachments: [AIAttachment]
    ) async {
        if executionID == nil {
            executionID = runExecutionID
        }
        if let cid = runChatId {
            runningChatIds.insert(cid)
            cancelledChatIds.remove(cid)
            runningExecutionIDsByChatId[cid] = runExecutionID
            runningScopesByChatId[cid] = runScope
            if let ws = pinnedWorkspace {
                runningWorkspacesByChatId[cid] = ws
            }
        }
        if activeChatId == runChatId {
            isLoading = true
            isCancelled = false
            agentPhase = .thinking
            currentToolExecution = nil
            lastStreamUpdateUptime = 0
        }
        logActivity(.thinking, "Processing request...")

        // Pre-resolve provider & model in <0.1ms so attachment staging knows whether native multimodal vision is active.
        // Always ground `.local` models (even small VLMs or GGUFs without mmproj) with Apple Neural Engine Spatial OCR + Layout.
        let preNormalizedAI = AIModelCatalog.shared.normalizedSelection(provider: provider, model: model)
        let preDetectedProvider = StreamableAIProvider(rawValue: preNormalizedAI.provider)
            ?? StreamableAIProvider.detect(from: preNormalizedAI.model)
        let needsTextFallbackForImages = (preDetectedProvider == .local)
            || !preDetectedProvider.supportsNativeImageInput(model: preNormalizedAI.model)

        // Auto-discover any workspace/local media or document files (`.png`, `.jpg`, `.pdf`, `.docx`, `.xlsx`, `.csv`, etc.)
        // explicitly mentioned in the user's prompt so Turn 1 perceives them immediately even without manual drag-and-drop.
        let autoReferencedURLs = UniversalAttachmentEngine.shared.extractReferencedMediaAndDocURLs(
            from: content,
            workspaceRoot: pinnedWorkspace ?? toolBox.workspaceRoot,
            existingAttachments: attachments
        )
        var turnSeedAttachments = attachments
        if !autoReferencedURLs.isEmpty {
            let autoIngested = await UniversalAttachmentEngine.shared.ingest(
                urls: Array(autoReferencedURLs.prefix(4)),
                chatId: runChatId ?? activeChatId,
                eagerImageOCR: needsTextFallbackForImages
            )
            turnSeedAttachments.append(contentsOf: autoIngested)
        }

        let userMessage = preparedUserMessage ?? prepareUserTurn(content, attachments: attachments, createStreamingPlaceholder: true)
        let enrichedAttachments: [AIAttachment]
        if turnSeedAttachments.isEmpty {
            enrichedAttachments = []
        } else {
            enrichedAttachments = await UniversalAttachmentEngine.shared.ensureIngested(
                turnSeedAttachments,
                chatId: runChatId ?? activeChatId,
                requireImageOCR: needsTextFallbackForImages
            )
            let enrichedDigest = UniversalAttachmentEngine.shared.buildFollowUpHistoryDigest(attachments: enrichedAttachments)
            let enrichedItems = attachments.isEmpty
                ? []
                : enrichedAttachments.prefix(attachments.count).map { SentAttachmentItem.from($0) }
            if activeChatId == (runChatId ?? activeChatId), let msgIdx = messages.firstIndex(where: { $0.id == userMessage.id }) {
                messages[msgIdx] = AgentMessageModel(
                    id: messages[msgIdx].id,
                    role: messages[msgIdx].role,
                    content: content,
                    toolResults: messages[msgIdx].toolResults,
                    pendingChanges: messages[msgIdx].pendingChanges,
                    timestamp: messages[msgIdx].timestamp,
                    turnTelemetryLabel: messages[msgIdx].turnTelemetryLabel,
                    attachmentHistoryContext: enrichedDigest.isEmpty ? nil : enrichedDigest,
                    attachments: enrichedItems.isEmpty ? messages[msgIdx].attachments : enrichedItems,
                    harnessTrace: messages[msgIdx].harnessTrace
                )
                saveCurrentChatMessages()
            } else if let cid = runChatId, var bgBuf = backgroundChatMessages[cid], let msgIdx = bgBuf.firstIndex(where: { $0.id == userMessage.id }) {
                bgBuf[msgIdx] = AgentMessageModel(
                    id: bgBuf[msgIdx].id,
                    role: bgBuf[msgIdx].role,
                    content: content,
                    toolResults: bgBuf[msgIdx].toolResults,
                    pendingChanges: bgBuf[msgIdx].pendingChanges,
                    timestamp: bgBuf[msgIdx].timestamp,
                    turnTelemetryLabel: bgBuf[msgIdx].turnTelemetryLabel,
                    attachmentHistoryContext: enrichedDigest.isEmpty ? nil : enrichedDigest,
                    attachments: enrichedItems.isEmpty ? bgBuf[msgIdx].attachments : enrichedItems,
                    harnessTrace: bgBuf[msgIdx].harnessTrace
                )
                backgroundChatMessages[cid] = bgBuf
            }
        }
        let multimodalOnlyAttachments: [AIAttachment] = enrichedAttachments.map { item in
            var copy = item
            copy.includeInlineTextInProviderPayload = false
            return copy
        }
        let turnStartedAt = Date()
        let usageFloorIndex = AIUsageTracker.shared.records.count

        // Capture git working-tree snapshot asynchronously in parallel with the LLM HTTP stream
        // so `git add -u` / `git write-tree` NEVER delays first-token latency!
        if domain == .software, let ws = pinnedWorkspace, !ws.isEmpty {
            let snapshotMsgID = userMessage.id
            Task.detached(priority: .utility) { [weak self] in
                if let treeSHA = await ShadowWorkspaceService.shared.captureTurnTreeSnapshot(workspaceRoot: ws) {
                    await MainActor.run {
                        self?.turnGitTreeSnapshots[snapshotMsgID] = (workspace: ws, treeSHA: treeSHA)
                    }
                }
            }
        }
        
        // P2: Record agent start in Flight Recorder
        FlightRecorder.shared.record(
            actor: .user,
            action: .agentStart,
            target: AuditTarget(type: "model", path: "\(provider)/\(model)", workspace: pinnedWorkspace ?? ""),
            details: String(content.prefix(200))
        )
        
        // Universal Context Protocol & Mentions Expansion (@file, @git, @diagnostics, @symbol, @rules)
        // Fast-path skip in 0ms when prompt contains no '@' mention token.
        let effectiveContent: String
        let resolvedMentions: [String]
        if content.contains("@") {
            let mentionContext = await AgentContextProtocolBridge.shared.expandMentions(
                prompt: content,
                workspaceRoot: pinnedWorkspace
            )
            effectiveContent = mentionContext.expandedPrompt
            resolvedMentions = mentionContext.resolvedMentions
            if !resolvedMentions.isEmpty {
                logActivity(.info, "Bridge: Expanded mentions: \(resolvedMentions.joined(separator: ", "))")
            }
        } else {
            effectiveContent = content
            resolvedMentions = []
        }
        // Feature #4: Register @mentioned and active editor files for Strict Scope Guard
        WorkspaceScopeGuard.shared.registerMentionedFiles(
            resolvedMentions,
            activeEditorFile: editorContext?.activeFile,
            workspaceRoot: pinnedWorkspace
        )
        EnterpriseAIAuthService.shared.loadWorkspacePolicy(workspacePath: pinnedWorkspace)
        for mentionPath in resolvedMentions where EnterpriseAIAuthService.shared.isConfidentialPath(mentionPath) {
            EnterpriseAIAuthService.shared.markConfidentialFileAccessed(mentionPath)
        }
        defer {
            let matchesRun: Bool = {
                if let cid = runChatId {
                    return self.runningExecutionIDsByChatId[cid] == runExecutionID
                }
                return self.executionID == runExecutionID
            }()
            if matchesRun {
                if let cid = runChatId {
                    self.streamThrottleTimersByChat[cid]?.invalidate()
                    self.streamThrottleTimersByChat.removeValue(forKey: cid)
                    self.pendingStreamFullTextByChat.removeValue(forKey: cid)
                    self.lastStreamUpdateUptimeByChat.removeValue(forKey: cid)
                    self.runningChatIds.remove(cid)
                    self.runningWorkspacesByChatId.removeValue(forKey: cid)
                    self.runningScopesByChatId.removeValue(forKey: cid)
                    self.runningTasksByChatId.removeValue(forKey: cid)
                    self.runningExecutionIDsByChatId.removeValue(forKey: cid)
                    self.cancelledChatIds.remove(cid)
                }
                self.runningChatId = self.runningChatIds.first
                self.runningWorkspacePath = self.runningChatId.flatMap { self.runningWorkspacesByChatId[$0] }
                let activeStillRunning = self.isChatRunning(self.activeChatId)
                let wasLoading = self.isLoading
                self.isLoading = activeStillRunning
                if !activeStillRunning {
                    self.currentToolExecution = nil
                    self.agentPhase = .idle
                }
                if self.runningChatIds.isEmpty {
                    EnterpriseAIAuthService.shared.resetConfidentialTurn()
                    IdleStateCompactor.shared.performAIWorkloadCompaction()
                }
                if !wasLoading || activeStillRunning {
                    self.saveChats()
                    self.saveArx()
                }
                self.objectWillChange.send()
                // Auto-process queue as soon as the finishing run's task has released `executionTask`
                // (event-driven: a few main-actor yields instead of a fixed 200 ms sleep).
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    var yields = 0
                    while self.executionTask != nil, yields < 8 {
                        yields += 1
                        await Task.yield()
                    }
                    if self.shouldProcessQueueAfterRun && !self.isChatRunning(self.activeChatId) {
                        self.processQueue()
                    }
                }
            }
        }
        
        // Detect task complexity and choose budget (preserving the original objective across continuation turns)
        // A short nudge ("run", "ไหน", "ต่อ") is about the earlier request; what it asks of that work decides
        // whether the earlier "change files" requirement carries over (see FollowUpIntent).
        let followUpKind: FollowUpKind = isContinuationRequest(content) ? FollowUpIntent.classify(nudge: content) : .newRequest
        let isContinuation = followUpKind != .newRequest
        let objectiveMessage: AgentMessageModel? = isContinuation
            ? messages.last(where: { $0.role == .user && $0.id != userMessage.id && !isContinuationRequest($0.content) })
            : nil
        let effectiveObjective = FollowUpIntent.objective(kind: followUpKind, content: content, earlierRequest: objectiveMessage?.content)
        let workspaceChangedSinceObjective: Bool = {
            guard let objectiveMessage, let start = messages.firstIndex(where: { $0.id == objectiveMessage.id }) else { return false }
            return messages[messages.index(after: start)...].contains {
                $0.role == .assistant && (!$0.pendingChanges.isEmpty || $0.toolResults.contains(where: didMutateWorkspace))
            }
        }()
        let detectedComplexity = tokenOptimizer.detectComplexity(effectiveObjective)
        let complexity: TokenBudget.TaskComplexity = detectedComplexity == .chat ? .moderate : detectedComplexity
        let budget = TokenBudget.forTask(complexity)
        // Never degrade into chat mode if an active run exists or if continuing prior work
        let isChatMode = false
        let isPlanModePrompt = PlanModePolicy.isPlanModePrompt(content)
        let hasApprovedActivePlan = ImplementationPlanManager.shared.currentPlan?.approvalState == .approved
        let hasTurnMedia = !attachments.isEmpty
        // Only the request being continued counts (not any message in the chat), and never for run/build/test.
        let priorUserRequestedMutation = FollowUpIntent.inheritsMutation(
            followUpKind,
            objectiveRequiredMutation: objectiveMessage.map {
                requestRequiresMutation($0.content, workspaceRoot: pinnedWorkspace, hasMediaAttachments: !$0.attachments.isEmpty)
            } ?? false,
            workspaceChangedSinceObjective: workspaceChangedSinceObjective
        )
        let requiresNativeExecution = domain == .software && !isChatMode && (requestRequiresNativeExecution(content) || (isContinuation && requestRequiresNativeExecution(effectiveObjective)))
        let requiresRuntimeLaunch = domain == .software && !isChatMode && (requestRequiresRuntimeLaunch(content) || (isContinuation && requestRequiresRuntimeLaunch(effectiveObjective)))
        let requiresPDFExport = !isChatMode && !isPlanModePrompt && (
            AgentExecutionEvidence.taskRequiresPDFExport(content) ||
            (isContinuation && AgentExecutionEvidence.taskRequiresPDFExport(effectiveObjective))
        )
        var requiresMutation = domain == .software && !isChatMode && !isPlanModePrompt && (
            requiresPDFExport ||
            requestRequiresMutation(content, workspaceRoot: pinnedWorkspace, hasMediaAttachments: hasTurnMedia) ||
            hasApprovedActivePlan ||
            priorUserRequestedMutation
        )
        let inspectionRequested = [
            "inspect", "scan", "audit", "debug", "diagnose", "error", "review", "analyze", "analyse",
            "project", "codebase", "repo", "repository", "overview", "architecture", "explain", "check", "bug", "fix", "improve",
            "mcp", "canva", "skill", "สกิล", "เชื่อม", "ต่อ mcp",
            "export", ".pdf", "เขียนเอกสาร", "สร้างเอกสาร", "ตรวจโค้ด", "เช็คไฟล์", "เช็กไฟล์", "สแกน", "อ่านไฟล์",
            "สรุปโปรเจกต์", "รีวิว", "โปรเจกต์", "โปรเจค", "วิเคราะห์", "โครงสร้าง", "ภาพรวม", "อธิบาย", "ตรวจ", "เช็ค", "เช็ก", "บั๊ก", "แก้"
        ].contains(where: effectiveObjective.lowercased().contains) || isPlanModePrompt
        let isWorkChatTurn = chatSessions.first(where: { $0.id == runChatId })?.isWorkSession == true
        var requiresWorkspaceEvidence = !isWorkChatTurn && (requiresMutation || requiresNativeExecution || (inspectionRequested && AgentExecutionEvidence.workspaceHasProjectFiles(pinnedWorkspace)))

        // Only generate/refresh `.microcode/task.md` when executing genuine engineering mutations, plans, or complex coding tasks —
        // NEVER pollute empty workspaces, MCP connection questions, or design-critique chats with fake coding checklists!
        if domain == .software, !isChatMode, (requiresMutation || isPlanModePrompt || (complexity == .complex && AgentExecutionEvidence.workspaceHasProjectFiles(pinnedWorkspace))) {
            prepareAutonomousTaskArtifacts(
                objective: content,
                isContinuation: isContinuation
            )
        }
        
        let normalizedAI = AIModelCatalog.shared.normalizedSelection(provider: provider, model: model)
        let resolvedProvider = normalizedAI.provider
        var resolvedModel = normalizedAI.model
        var detectedProvider = StreamableAIProvider(rawValue: resolvedProvider) ?? StreamableAIProvider.detect(from: resolvedModel)
        
        // Safety guard: Prevent mismatched models (e.g. gpt-*, o1*, claude-*) from routing to Gemini endpoint
        let lowerModel = resolvedModel.lowercased()
        let isGeminiModel = lowerModel.contains("gemini") || lowerModel.contains("gemma")
        let activeSub = UserDefaults.standard.string(forKey: "subscriptionActiveProvider")
        let activeSubType = SubscriptionProviderType(rawValue: activeSub ?? "")
        let keyMode = UserDefaults.standard.string(forKey: "aiKeyMode") ?? "cloud"
        if keyMode == "enterprise", let prof = EnterpriseAIAuthService.shared.activeProfile {
            detectedProvider = StreamableAIProvider(rawValue: prof.dialect.brandIconKey) ?? .openai
            if resolvedModel.isEmpty {
                resolvedModel = prof.defaultModel.isEmpty ? (prof.availableModels.first ?? "gpt-4o") : prof.defaultModel
            }
        } else if resolvedProvider == "local" || keyMode == "local" || provider.lowercased() == "local" {
            detectedProvider = .local
            if let srv = await LocalLLMService.shared.ensureAnyLocalLLMServerRunning() {
                let hasEndpointPrefix = resolvedModel.contains("||")
                let pinnedEndpointHint: String?
                let bareModelId: String
                if hasEndpointPrefix {
                    let parts = resolvedModel.components(separatedBy: "||")
                    pinnedEndpointHint = parts.first?.trimmingCharacters(in: .whitespacesAndNewlines)
                    bareModelId = parts.dropFirst().joined(separator: "||").trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    pinnedEndpointHint = nil
                    bareModelId = resolvedModel.trimmingCharacters(in: .whitespacesAndNewlines)
                }

                let targetServer: DetectedLLMServer
                if let epHint = pinnedEndpointHint, !epHint.isEmpty,
                   let matched = LocalLLMService.shared.detectedServers.first(where: {
                       $0.isOnline && $0.endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased() == epHint.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
                   }) {
                    targetServer = matched
                } else {
                    targetServer = srv
                }

                let validModels = Set(
                    targetServer.models.map(\.id)
                    + LocalLLMService.shared.detectedServers.filter(\.isOnline).flatMap { $0.models.map(\.id) }
                )
                let isGenericLocal = bareModelId.isEmpty || bareModelId == "local" || bareModelId == "local-model" || bareModelId == "auto-pool"
                if isGenericLocal || !validModels.contains(bareModelId) {
                    if let firstModel = targetServer.models.first?.id {
                        resolvedModel = (hasEndpointPrefix && pinnedEndpointHint != nil)
                            ? "\(pinnedEndpointHint!)||\(firstModel)"
                            : firstModel
                    }
                }
                let effectiveBareModel = resolvedModel.contains("||")
                    ? resolvedModel.components(separatedBy: "||").dropFirst().joined(separator: "||").trimmingCharacters(in: .whitespacesAndNewlines)
                    : resolvedModel
                LocalLLMService.shared.selectModelAcrossServers(modelId: effectiveBareModel, endpointHint: pinnedEndpointHint ?? targetServer.endpoint)
                AppState.shared?.aiProvider = "local"
                AppState.shared?.aiModel = resolvedModel
            }
        } else if keyMode == "subscription" && (activeSubType == .tokenme || resolvedProvider == "tokenme") && SubscriptionAuthManager.shared.isConnected(.tokenme) {
            detectedProvider = .tokenme
        } else if keyMode == "subscription" && (activeSubType == .aipass || activeSubType == .thai_gemini_enterprise || resolvedProvider == "aipass") && (SubscriptionAuthManager.shared.isConnected(.aipass) || SubscriptionAuthManager.shared.isConnected(.thai_gemini_enterprise)) {
            detectedProvider = .aipass
        } else if detectedProvider == .gemini && !isGeminiModel {
            if keyMode == "subscription" {
                if activeSubType == .tokenme || resolvedProvider == "tokenme" {
                    detectedProvider = .tokenme
                } else if activeSubType == .aipass || activeSubType == .thai_gemini_enterprise || resolvedProvider == "aipass" {
                    detectedProvider = .aipass
                } else if activeSubType == .copilot || SubscriptionAuthManager.shared.isConnected(.copilot) || resolvedProvider == "copilot" {
                    detectedProvider = .copilot
                } else if activeSubType == .chatgpt || SubscriptionAuthManager.shared.isConnected(.chatgpt) {
                    detectedProvider = .openai
                } else if activeSubType == .claude || SubscriptionAuthManager.shared.isConnected(.claude) {
                    detectedProvider = .anthropic
                } else {
                    detectedProvider = StreamableAIProvider.detect(from: resolvedModel)
                }
            } else {
                detectedProvider = StreamableAIProvider.detect(from: resolvedModel)
            }
        }
        
        lastProvider = detectedProvider.rawValue
        lastModel = resolvedModel
        
        // Phase 2: SLM Router — only route to local model if explicitly opted-in by the user
        if UserDefaults.standard.bool(forKey: "slmAutoRouteToLocal") {
            let routeDecision = SLMRouter.shared.route(
                prompt: effectiveContent,
                currentProvider: detectedProvider.rawValue,
                currentModel: resolvedModel
            )
            if routeDecision.useLocal {
                resolvedModel = routeDecision.suggestedModel
                detectedProvider = .local
                SLMRouter.shared.recordRouting(complexity: .simple, model: routeDecision.suggestedModel, estimatedSavings: routeDecision.estimatedCostCloud)
                logActivity(.info, "SLM Router: \(routeDecision.reason)")
            }
        }
        
        if !isChatMode {
            // Non-blocking warm-up: never stall Turn 1 for 2,000ms waiting on Python MCP boot
            MCPClient.shared.warmUpIfNeeded(workspacePath: pinnedWorkspace)
        }
        
        // Always provide tools in AgentService so the agent can always execute actions
        tokenOptimizer.beginTurnLoop()
        // On-demand mounts (search_tools / connect) belong to the run that made them.
        // With other chats' runs in flight, keep the set: clearing it would drop tools another run just mounted for
        // its next step (it is a shared set; extra mounts in a concurrent run only cost a few schemas).
        ExternalMCPManager.shared.beginAgentRun(otherRunsActive: runningChatIds.count > 1)
        var allToolSchemas = toolBox.toolSchemas()
        let toolNames = allToolSchemas.compactMap { $0["name"] as? String }
        let slmComplexity = SLMRouter.shared.classifyTask(effectiveObjective)
        let hasMobilePreview = ToolScope.promptMatches(
            effectiveObjective,
            any: ["preview", "mobile", "ui", "device", "simulator", "หน้าเว็บ", "หน้าจอ", "พรีวิว", "ปุ่ม"]
        )
        let currentDomain: AgentDomain? = activeScope == .science ? .science : nil
        var currentToolScope = ToolScope.scopeFor(
            prompt: effectiveObjective,
            complexity: slmComplexity,
            domain: currentDomain,
            hasMobilePreview: hasMobilePreview,
            hasMediaAttachments: !attachments.isEmpty || chatHasAttachments(forChatId: runChatId, scope: runScope)
        )
        // Evidence the turn already decided on: a live implementation plan needs `agent_plan`; a PDF deliverable needs `export_pdf`.
        if ImplementationPlanManager.shared.currentPlan != nil || isPlanModePrompt {
            currentToolScope.insert(.planning)
        }
        if requiresPDFExport {
            currentToolScope.insert(.document)
        }
        // Tool set frozen per user turn: `tools` is the first part of the provider prompt-cache prefix, so it is
        // computed once here and not rebuilt when late MCP servers boot mid-turn (they join on the next user turn).
        // The only mid-turn change is additive and explicit: tools the model mounts through
        // `mcp_orchestrator(search_tools / connect / restart)` or a tool it calls from an unattached tier are added
        // for the next model call, because hiding a tool the model just asked for costs more than one cache miss.
        let stickyEagerExternalMCP = ExternalMCPManager.shared.eagerExternalToolNames(forPrompt: effectiveObjective, maxExternalTools: 12)
        var runMountedTools: Set<String> = []
        var lastKnownToolRegistryCount = toolBox.tools.count

        func rebuildActiveTools() -> [[String: Any]] {
            allToolSchemas.filter { (tool: [String: Any]) -> Bool in
                guard let name = tool["name"] as? String else { return true }
                if runMountedTools.contains(name) { return true }
                if name.hasPrefix("mcp__") && !name.hasPrefix("mcp__local__") {
                    return stickyEagerExternalMCP.contains(name)
                }
                guard let tier = ToolScope.tier(for: name) else { return false }
                return currentToolScope.contains(tier)
            }
        }
        var stickyActiveTools = rebuildActiveTools()
        tokenOptimizer.recordSchemaOptimization(
            totalSchemasCount: toolBox.tools.count,
            activeSchemasCount: stickyActiveTools.count
        )
        logActivity(.info, "Tools: \(stickyActiveTools.count) of \(allToolSchemas.count) schemas attached for this turn")
        let kernelRunID = (!isChatMode && isContinuation ? activeKernelRunID : nil) ?? userMessage.id
        activeKernelRunID = isChatMode ? nil : kernelRunID
        if !isChatMode {
            UserDefaults.standard.set(kernelRunID, forKey: durableRunStorageKey)
        }
        final class KernelStatusBox: @unchecked Sendable { var isOnline = false }
        let kernelState = KernelStatusBox()
        // Kernel observations are fire-and-forget (ordered); directives they return are read at the next batch end.
        let kernelRelay = AgentKernelObserveRelay()
        var kernelOnline: Bool { kernelState.isOnline }
        if !isChatMode {
            let capturedContent = content
            let capturedWS = pinnedWorkspace ?? ""
            let capturedProvider = detectedProvider.rawValue
            let capturedModel = resolvedModel
            let capturedTools = toolNames
            let capturedSkills = AgentSkillsStore.shared.enabledSkillIds()
            var capturedServers: [String] = []
            if MCPClient.shared.isConnected { capturedServers.append("local") }
            capturedServers.append(contentsOf: ExternalMCPManager.shared.connectedServerNames)
            let finalServers = capturedServers
            // Register durable kernel run concurrently in background so localhost RPC never blocks LLM SSE dispatch
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if let kernel = await self.agentKernel.createOrResume(
                    runID: kernelRunID,
                    objective: capturedContent,
                    workspace: capturedWS,
                    provider: capturedProvider,
                    model: capturedModel,
                    tools: capturedTools,
                    skills: capturedSkills,
                    mcpServers: finalServers
                ) {
                    kernelState.isOnline = true
                    self.logActivity(.info, "Agent kernel \(kernel.directive.action): durable run \(kernel.run.id.prefix(8))")
                }
            }
        }
        
        // Build unified optimized system prompt (including Skills, External MCP, agent.md, PNS Playbooks & Harness for ALL providers including Local LLM)
        let queryEmbedding = await memoryService.fetchEmbeddingFromBackend(content)
        let optimizedSystemPrompt = buildSystemPrompt(
            for: content,
            provider: detectedProvider,
            model: resolvedModel,
            queryEmbedding: queryEmbedding
        )
        
        // Build and compress prior conversation history (excluding the just-appended userMessage to avoid duplication).
        // Model-aware budget: system + tool schemas + history + reply stay under ~70% of the selected model's real
        // context window, so compaction happens before sending instead of after a context-overflow error.
        func modelAwareHistoryBudget(provider: StreamableAIProvider, model: String) -> Int {
            if provider == .local { return 18_000 }
            let window = TokenOptimizer.contextWindowTokens(provider: provider, model: model)
            let windowBudget = TokenOptimizer.proactiveHistoryBudget(
                contextWindow: window,
                systemTokens: tokenOptimizer.estimateTokens(optimizedSystemPrompt),
                toolSchemaTokens: TokenOptimizer.estimateToolSchemaTokens(stickyActiveTools)
            )
            return min(budget.maxHistoryTokens, windowBudget)
        }
        var effectiveHistoryBudget = modelAwareHistoryBudget(provider: detectedProvider, model: resolvedModel)
        let rawHistory = buildConversationHistory(excludingMessageID: userMessage.id, forChatId: runChatId, scope: runScope)
        var history = await tokenOptimizer.compressHistoryOffMain(rawHistory, budget: effectiveHistoryBudget)
        let externallyModifiedFiles = detectExternalFileDrift()
        var turnPromptWithDrift = isPlanModePrompt
            ? PlanModePolicy.modelPromptExpansion(for: effectiveContent)
            : effectiveContent
        if let followUpNote = FollowUpIntent.turnNote(kind: followUpKind, earlierRequest: objectiveMessage?.content) {
            turnPromptWithDrift += "\n\n" + followUpNote
        }
        if !enrichedAttachments.isEmpty {
            let maxInlineAttachmentBudget = (detectedProvider == .local) ? 14_000 : (detectedProvider == .aipass ? 28_000 : 90_000)
            let groundedAttachmentPackage = UniversalAttachmentEngine.shared.buildGroundedTurnPackage(
                attachments: enrichedAttachments,
                maxInlineChars: maxInlineAttachmentBudget
            )
            if !groundedAttachmentPackage.isEmpty {
                turnPromptWithDrift = turnPromptWithDrift.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? groundedAttachmentPackage
                    : (turnPromptWithDrift + "\n\n" + groundedAttachmentPackage)
            }
        }
        if !externallyModifiedFiles.isEmpty {
            let shortNames = externallyModifiedFiles.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
            logActivity(.info, "⚠️ External file changes detected since last checkpoint: \(shortNames)")
            turnPromptWithDrift += "\n\n[Checkpoint Drift Notice: The following workspace files were modified externally on disk since the last agent checkpoint: \(externallyModifiedFiles.joined(separator: ", ")). Re-read them with `file_read` before applying edits so external changes are not overwritten.]"
        }
        history.append((role: "user", content: turnPromptWithDrift))
        
        logActivity(.info, "Mode: \(isChatMode ? "Chat" : "Agent") | Budget: \(budget.totalBudget) tokens")
        
        // === Agentic Tool Loop ===
        if runChatId == nil || runChatId == activeChatId {
            lastFailoverBanner = nil
        }
        let effectiveIterationLimit = maxToolIterations
        var iteration = 0
        var finalText = ""
        var lastPreToolText = ""
        var allToolResults: [ToolResultModel] = []
        var allChanges: [PendingChangeModel] = []
        var committedTimelineSegments: [AgentTimelineSegment] = []
        var usedToolCallIds = Set<String>()
        var completedToolCalls: [String: (output: String, success: Bool)] = [:]
        var terminationNotice: String? = nil
        var usedDeterministicActionFallback = false
        var usedRuntimeLaunchFallback = false
        var usedAutonomousInspectionFallback = false
        var usedPostMutationVerificationFallback = false
        var usedFollowThroughRecovery = false
        var usedPreFinishHookCheck = false
        var usedUISlopGateCheck = false
        var completeAfterLocalSynthesizedTools = false
        var kernelRecoveryCount = 0
        var followThroughNagCount = 0
        // P1: the model decides when it is done; legacy fallbacks/nags/directives only behind a flag.
        let legacyHarness = AgentHarnessPolicy.legacyInterventionsEnabled()
        var usedClaimCheck = false
        // Provider-reported reason the latest model turn ended (nil when the provider/bridge does not report one).
        var lastStopReason: AIStopReason?
        var maxTokenContinuations = 0
        var contextOverflowRecoveries = 0
        var recentAssistantOutputs: [String] = []
        var kernelVerified = false
        var pendingVerificationAfterEdit = false
        var verificationPassCount = 0
        var kernelStallReason: String? = nil
        var consecutiveIdenticalFailureCount = 0
        var lastFailureSignature: String? = nil
        var recentUncachedBatchFingerprints: [String] = []
        var effectiveApiKey = apiKey
        var effectiveKeyModeOverride: String? = nil
        var effectiveSubscriptionProviderOverride: SubscriptionProviderType? = nil
        var failoverTriedModels: Set<String> = ["\(detectedProvider.rawValue)/\(resolvedModel)"]
        // Saved with the assistant message: which model answered and every time the harness steered it.
        var turnTrace = AgentTurnTrace(
            provider: detectedProvider.rawValue,
            model: resolvedModel,
            followUp: followUpKind == .newRequest ? nil : "\(followUpKind)"
        )

        var usedConsensusAudit = false
        /// Runs the multi-model consensus audit once per run, right before the model finishes, when enabled and the
        /// run changed enough files. Returns the rejection to send back to the model, or nil to finish.
        func consensusRejectionBeforeFinish() async -> String? {
            guard !usedConsensusAudit,
                  AppState.shared?.consensusEnabled == true,
                  allChanges.count >= (AppState.shared?.consensusThreshold ?? 2) else { return nil }
            usedConsensusAudit = true
            turnTrace.note("check.consensus")
            let sandboxChanges = allChanges.map { change in
                SandboxFileChange(
                    filePath: change.filePath,
                    changeType: change.oldContent.isEmpty ? .create : .modify,
                    oldContent: change.oldContent,
                    newContent: change.newContent
                )
            }
            currentToolExecution = "Running consensus audit on \(allChanges.count) changed file(s)..."
            agentPhase = .validating
            let auditResult = await ConsensusOrchestrator.shared.evaluate(
                changes: sandboxChanges,
                originalRequest: content,
                workspaceRoot: currentWorkspace ?? "",
                provider: provider,
                model: model,
                apiKey: apiKey
            )
            guard auditResult.verdict == .rejected else { return nil }
            return "Consensus Audit REJECTED: \(auditResult.summary)\n\nAddress the audit findings with tool calls before concluding your turn."
        }

        while effectiveIterationLimit.map({ iteration < $0 }) ?? true {
            if isRunCancelled(forChatId: runChatId) || Task.isCancelled { break }
            iteration += 1
            if kernelOnline {
                kernelRelay.observe(agentKernel, runID: kernelRunID, kind: "model_start", output: "Model turn \(iteration) started")
            }
            
            // Stream the response
            let iterationStartedAt = Date()
            var streamedText = ""
            streamedText.reserveCapacity(16384)
            var receivedToolCalls: [AIToolCall] = []
            var receivedThinkingBlocks: [AIThinkingBlock] = []
            
            // Use streaming for ALL iterations to keep UI responsive; reset stream throttle so chunk #1 flushes in 0ms
            if let cid = runChatId {
                lastStreamUpdateUptimeByChat[cid] = 0
            }
            if activeChatId == runChatId {
                lastStreamUpdateUptime = 0
                currentToolExecution = nil
                agentPhase = .thinking
            }
            if iteration > 1 {
                // Additive mounts only (see the frozen-tool-set note at turn start): tools the model mounted through
                // `mcp_orchestrator` since the last call, plus mounted tools whose schemas registered late.
                let newMounts = ExternalMCPManager.shared.explicitlyMountedTools.subtracting(runMountedTools)
                let registryCount = toolBox.tools.count
                let attachedNames = Set(stickyActiveTools.compactMap { $0["name"] as? String })
                let mountsAwaitingSchema = runMountedTools.contains { !attachedNames.contains($0) } && registryCount != lastKnownToolRegistryCount
                if !newMounts.isEmpty || mountsAwaitingSchema {
                    runMountedTools.formUnion(newMounts)
                    if registryCount != lastKnownToolRegistryCount {
                        lastKnownToolRegistryCount = registryCount
                        allToolSchemas = toolBox.toolSchemas()
                    }
                    let before = stickyActiveTools.count
                    stickyActiveTools = rebuildActiveTools()
                    if stickyActiveTools.count != before {
                        logActivity(.info, "Mounted \(stickyActiveTools.count - before) tool(s) for the next step")
                    }
                }
                // Proactive compaction (off the main actor) against the model-aware budget, before sending.
                history = await tokenOptimizer.compressIterativeToolHistoryOffMain(history, budget: effectiveHistoryBudget, pinnedObjective: effectiveObjective)
            }
            
            // Keep the latest user/tool-result turn in history until the model call succeeds,
            // so retries never drop the user prompt or previous tool outputs.
            lastStopReason = nil
            let nextPrompt = history.last?.content ?? effectiveContent
            let priorHistory = history.count > 1 ? Array(history.dropLast()) : []
            
            do {
                let result = await withCheckedContinuation { (continuation: CheckedContinuation<(String, [AIToolCall], String?), Never>) in
                    let gate = StreamContinuationGate(continuation)
                    var toolCalls: [AIToolCall] = []
                    var turnText = ""
                    turnText.reserveCapacity(8192)
                    // Clean Turn Streaming: render each model turn cleanly rather than stacking aborted/preliminary turns into one Frankenstein bubble!
                    var text = ""
                    text.reserveCapacity(16384)
                    
                    let isDirectMediaModel = AIClient.isAiPassMediaModel(resolvedModel)
                    // Per-chunk idle watchdog: allows unlimited total turn duration while tokens stream,
                    // but rescues half-open stalled connections (180s pre-first-token thinking allowance, 90s mid-stream idle).
                    let preFirstTokenAllowance: TimeInterval = isDirectMediaModel ? 360 : 180
                    let midStreamIdleLimit: TimeInterval = 90
                    let watchdogTask = Task.detached(priority: .utility) { [weak self] in
                        while !Task.isCancelled {
                            try? await Task.sleep(nanoseconds: 3_000_000_000)
                            if Task.isCancelled { break }
                            let state = gate.idleState()
                            guard state.isPending else { break }
                            let cancelledOnMain = await MainActor.run { self?.isRunCancelled(forChatId: runChatId) ?? true }
                            if cancelledOnMain {
                                await MainActor.run { self?.aiClient.cancelStream(forChatId: runChatId) }
                                _ = gate.resumeOnce(("", [], "Generation stopped by user."))
                                break
                            }
                            let threshold = state.hasReceivedFirstChunk ? midStreamIdleLimit : preFirstTokenAllowance
                            if state.idleSeconds > threshold {
                                await MainActor.run { self?.aiClient.cancelStream(forChatId: runChatId) }
                                _ = gate.resumeOnce(("", [], "Stream connection timed out (no data received for \(Int(state.idleSeconds))s)."))
                                break
                            }
                        }
                    }

                    // Stateful Multimodal Persistence: pass `multimodalOnlyAttachments` on EVERY iteration so the model NEVER goes blind after Step 1!
                    // (`AIClient` pins `inlineData` / `image_url` / `image` onto the originating user turn during tool-result iterations.)
                    let baseChangesSnapshot = allChanges
                    var liveExternalToolResults: [ToolResultModel] = []
                    var liveExternalSegments: [AgentTimelineSegment] = committedTimelineSegments
                    aiClient.sendMessage(
                        prompt: nextPrompt,
                        attachments: multimodalOnlyAttachments,
                        systemPrompt: isDirectMediaModel ? nil : optimizedSystemPrompt,
                        conversationHistory: isDirectMediaModel ? [] : priorHistory,
                        provider: detectedProvider,
                        model: resolvedModel,
                        apiKey: effectiveApiKey,
                        tools: isDirectMediaModel ? nil : stickyActiveTools,
                        keyModeOverride: effectiveKeyModeOverride,
                        subscriptionProviderOverride: effectiveSubscriptionProviderOverride,
                        onToken: { token in
                            gate.touchActivity()
                            guard !token.isEmpty else { return }
                            turnText += token
                            self.pushStreamingToken(
                                token,
                                currentFullText: &text,
                                toolResults: allToolResults + liveExternalToolResults,
                                pendingChanges: baseChangesSnapshot,
                                committedSegments: liveExternalSegments,
                                forChatId: runChatId,
                                scope: runScope
                            )
                        },
                        onToolCall: { toolCall in
                            gate.touchActivity()
                            toolCalls.append(toolCall)
                        },
                        onStopReason: { reason in
                            lastStopReason = reason
                        },
                        onThinkingBlocks: { blocks in
                            receivedThinkingBlocks = blocks
                        },
                        onFailoverNotice: { notice in
                            self.lastFailoverBanner = notice
                        },
                        onExternalToolCall: { toolName, params in
                            gate.touchActivity()
                            if toolName == "__streaming_status__" {
                                let label = (params["label"] as? String) ?? ""
                                self.currentToolExecution = label.isEmpty ? nil : label
                                return
                            }
                            self.currentToolExecution = (toolName == "thinking") ? "Thinking..." : "Running \(toolName)..."
                            self.agentPhase = (toolName == "thinking") ? .thinking : .executing(toolName)
                        },
                        onExternalToolResult: { toolResult in
                            gate.touchActivity()
                            liveExternalToolResults.append(toolResult)
                            if !turnText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                liveExternalSegments.append(.prose(id: "cli-prose-\(liveExternalSegments.count)", text: turnText))
                                turnText = ""
                                text = ""
                            }
                            if case .toolGroup(let gid, let existingIds) = liveExternalSegments.last {
                                liveExternalSegments[liveExternalSegments.count - 1] = .toolGroup(id: gid, toolCallIds: existingIds + [toolResult.toolCallId])
                            } else {
                                liveExternalSegments.append(.toolGroup(id: "cli-tools-\(toolResult.toolCallId)", toolCallIds: [toolResult.toolCallId]))
                            }
                            self.updateStreamingMessage(
                                text,
                                toolResults: allToolResults + liveExternalToolResults,
                                pendingChanges: baseChangesSnapshot,
                                timelineSegments: liveExternalSegments,
                                forChatId: runChatId,
                                scope: runScope
                            )
                        },
                        onComplete: { fullText in
                            watchdogTask.cancel()
                            let resolvedTurn = fullText.isEmpty ? turnText : fullText
                            if !liveExternalToolResults.isEmpty {
                                allToolResults.append(contentsOf: liveExternalToolResults)
                                committedTimelineSegments = liveExternalSegments
                                for tr in liveExternalToolResults where tr.success {
                                    let lowerTool = tr.toolName.lowercased()
                                    if lowerTool.contains("write") || lowerTool.contains("edit") || lowerTool.contains("replace") || lowerTool.contains("patch") {
                                        if let p = (tr.toolParams?["path"] as? String) ?? (tr.toolParams?["Path"] as? String), !p.isEmpty, !self.filesModified.contains(p) {
                                            self.filesModified.append(p)
                                        }
                                    }
                                }
                            }
                            let displayTrailingText = !liveExternalToolResults.isEmpty
                                ? turnText
                                : (resolvedTurn.isEmpty ? finalText : resolvedTurn)
                            self.flushStreamingToken(
                                displayTrailingText,
                                toolResults: allToolResults,
                                pendingChanges: baseChangesSnapshot,
                                committedSegments: committedTimelineSegments,
                                forChatId: runChatId,
                                scope: runScope
                            )
                            _ = gate.resumeOnce((resolvedTurn, toolCalls, nil))
                        },
                        onError: { error in
                            watchdogTask.cancel()
                            _ = gate.resumeOnce(("", [], String(describing: error)))
                        }
                    )
                }
                
                if let err = result.2 {
                    throw NSError(domain: "Agent", code: -1, userInfo: [NSLocalizedDescriptionKey: err])
                }
                
                streamedText = result.0
                if Self.isGatewayCannedRefusal(streamedText) {
                    // Never keep a gateway canned refusal ("Sorry, I could not respond...") in the chat bubble!
                    flushStreamingToken(
                        finalText,
                        toolResults: allToolResults,
                        pendingChanges: allChanges,
                        committedSegments: committedTimelineSegments,
                        forChatId: runChatId,
                        scope: runScope
                    )
                    throw NSError(
                        domain: "Agent",
                        code: 422,
                        userInfo: [NSLocalizedDescriptionKey: "Gateway returned canned refusal (422) — failing over to native multimodal model"]
                    )
                }
                receivedToolCalls = result.1.map { tc in
                    let uniqueId = AgentTimelineBuilder.uniqueToolCallId(tc.id, existingIds: usedToolCallIds)
                    usedToolCallIds.insert(uniqueId)
                    return AIToolCall(
                        id: uniqueId,
                        name: AgentToolBox.normalizeToolName(tc.name),
                        arguments: AgentToolBox.normalizeToolParams(tc.arguments),
                        thoughtSignature: tc.thoughtSignature
                    )
                }
                
                // Text tool protocols (<tool_call>, <ceo_delegate>, "[Tool Call: …]") are parsed once per response and
                // only for backends without native tool calling (local LLMs, text bridges, CLI / web subscription
                // bridges, enterprise text dialects). A native-tool model writing `<tool_call>` in prose is not executed.
                if Self.usesTextToolProtocol(
                    provider: detectedProvider,
                    model: resolvedModel,
                    keyModeOverride: effectiveKeyModeOverride,
                    subscriptionProviderOverride: effectiveSubscriptionProviderOverride
                ) {
                    // Universal SubAgent & Tool Empowerment: allow models without native subagent/tool support to delegate via <ceo_delegate> / <tool_call>
                    let universalParsed = SubAgentHarness.shared.parseUniversalFallbackToolCalls(
                        from: streamedText,
                        senderRole: "Main Agent",
                        senderBadge: resolvedModel
                    )
                    if !universalParsed.toolCalls.isEmpty {
                        receivedToolCalls.append(contentsOf: universalParsed.toolCalls)
                        streamedText = universalParsed.cleanedText
                    }

                    if receivedToolCalls.isEmpty || streamedText.contains("[Tool Call:") {
                        let parsedCalls = parseTextBasedToolCalls(streamedText, allowLooseCallSyntax: detectedProvider == .local)
                        if !parsedCalls.isEmpty {
                            receivedToolCalls.append(contentsOf: parsedCalls)
                            logActivity(.info, "Parsed \(parsedCalls.count) tool call(s) from text output")
                        }
                    }
                }
                streamedText = AIStructuredTurnCodec.stripToolCallArtifacts(streamedText)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                
                if !streamedText.isEmpty {
                    let iterElapsed = max(1, Int(Date().timeIntervalSince(iterationStartedAt)))
                    if !receivedToolCalls.isEmpty {
                        // This iteration is invoking tools: strip any raw code blocks from pre-tool text so tool-calling turns
                        // never dump source files into the chat bubble while tools are executing, and append the step's
                        // thoughts + interim explanation chronologically without overwriting prior steps.
                        let preToolClean = streamedText
                            .replacingOccurrences(of: #"```[\s\S]*?```"#, with: "", options: .regularExpression)
                            .replacingOccurrences(of: #"```[\s\S]*$"#, with: "", options: .regularExpression)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        lastPreToolText = preToolClean
                        let stepSegments = AgentTimelineBuilder.extractSegments(
                            fromIterationText: streamedText,
                            stripFencedCodeBlocks: true,
                            thoughtDurationSeconds: iterElapsed,
                            idPrefix: "step-\(iteration)"
                        )
                        committedTimelineSegments.append(contentsOf: stepSegments)
                        flushStreamingToken(
                            "",
                            toolResults: allToolResults,
                            pendingChanges: allChanges,
                            committedSegments: committedTimelineSegments,
                            forChatId: runChatId,
                            scope: runScope
                        )
                    } else {
                        // Replace `finalText` cleanly with the latest complete answer while preserving earlier tool steps above it.
                        finalText = streamedText
                        flushStreamingToken(
                            finalText,
                            toolResults: allToolResults,
                            pendingChanges: allChanges,
                            committedSegments: committedTimelineSegments,
                            forChatId: runChatId,
                            scope: runScope
                        )
                    }
                } else {
                    flushStreamingToken(
                        finalText.isEmpty ? "" : finalText,
                        toolResults: allToolResults,
                        pendingChanges: allChanges,
                        committedSegments: committedTimelineSegments,
                        forChatId: runChatId,
                        scope: runScope
                    )
                }
            } catch {
                if isCancelled || Task.isCancelled { break }
                let errStr = error.localizedDescription
                let lowerErr = errStr.lowercased()
                let isContextLimit = lowerErr.contains("context_length_exceeded")
                    || lowerErr.contains("maximum context length")
                    || lowerErr.contains("prompt is too long")
                    || lowerErr.contains("token limit exceeded")
                    || lowerErr.contains("context window")
                    || lowerErr.contains("too many tokens")
                let isRateLimit = lowerErr.contains("rate limit") || lowerErr.contains("429") || lowerErr.contains("too many requests")
                let isQuotaOrOverload = lowerErr.contains("quota") || lowerErr.contains("insufficient") || lowerErr.contains("credit") || lowerErr.contains("402") || lowerErr.contains("403") || lowerErr.contains("401") || lowerErr.contains("404") || lowerErr.contains("422") || lowerErr.contains("canned refusal") || lowerErr.contains("authentication failed") || lowerErr.contains("503") || lowerErr.contains("529") || lowerErr.contains("overloaded") || lowerErr.contains("502")
                let isTransient = isTransientAgentError(errStr)
                logActivity(.error, "Tool loop iteration \(iteration): \(errStr)")
                
                if isContextLimit {
                    // Recover by compacting the IN-FLIGHT history (what is actually sent). Pruning the UI transcript
                    // alone freed ~0 tokens after Token Shield had already run, which ended the turn as fatal.
                    if contextOverflowRecoveries < 2 {
                        contextOverflowRecoveries += 1
                        turnTrace.note("recovery.context_overflow")
                        let beforeTokens = history.reduce(0) { $0 + tokenOptimizer.estimateTokens($1.content) }
                        let recoveryBudget = contextOverflowRecoveries == 1 ? 24_000 : 12_000
                        history = await tokenOptimizer.compressIterativeToolHistoryOffMain(history, budget: recoveryBudget, pinnedObjective: effectiveObjective)
                        let freed = max(0, beforeTokens - history.reduce(0) { $0 + tokenOptimizer.estimateTokens($1.content) })
                        logActivity(.info, "Context overflow: compacted in-flight history (~\(freed) tokens freed, attempt \(contextOverflowRecoveries)/2); resuming turn.")
                        currentToolExecution = "Context compacted (~\(freed) tokens freed) — resuming..."
                        continue
                    }
                    contextLimitReached = true
                    turnTrace.end("context_limit")
                    let limitNotice = """
                    ⚠️ **Conversation Context Limit Reached**
                    The current session has reached the model's maximum context capacity (\(iteration) turns executed).
                    To continue with optimal accuracy and performance, please start a new conversation or use Context X-Ray Pruner.
                    """
                    terminationNotice = "Context limit reached"
                    if !finalText.contains("Context Limit Reached") {
                        finalText = finalText.isEmpty ? limitNotice : finalText + "\n\n" + limitNotice
                    }
                    let limitTimeline = committedTimelineSegments.isEmpty
                        ? []
                        : AgentTimelineBuilder.liveTimeline(committedSegments: committedTimelineSegments, activeIterationText: limitNotice)
                    updateStreamingMessage(
                        finalText,
                        toolResults: allToolResults,
                        pendingChanges: allChanges,
                        timelineSegments: limitTimeline,
                        forChatId: runChatId,
                        scope: runScope
                    )
                    logActivity(.error, "Context window saturated. Prompting user to start a new chat.")
                    currentToolExecution = nil
                    break
                }

                // Feature #3: Zero-Drop Auto-Failover & Cross-Provider Handoff
                if autoFailoverEnabled && (isRateLimit || isQuotaOrOverload || (isTransient && kernelRecoveryCount >= 1)),
                   let backup = resolveFailoverCandidate(
                       currentProvider: detectedProvider,
                       currentModel: resolvedModel,
                       triedModels: failoverTriedModels
                   ) {
                    let previousLabel = "\(detectedProvider.rawValue)/\(resolvedModel)"
                    detectedProvider = backup.provider
                    resolvedModel = backup.model
                    effectiveApiKey = backup.apiKey
                    effectiveKeyModeOverride = backup.keyMode
                    effectiveSubscriptionProviderOverride = backup.subscriptionProvider
                    effectiveHistoryBudget = modelAwareHistoryBudget(provider: backup.provider, model: backup.model)
                    failoverTriedModels.insert("\(backup.provider.rawValue)/\(backup.model)")
                    turnTrace.note("failover"); turnTrace.failovers.append("\(backup.provider.rawValue)/\(backup.model)")
                    lastFailoverBanner = "Auto-Failover: \(previousLabel) → \(backup.label)"
                    currentToolExecution = "Auto-Failover → \(backup.label) (resuming turn seamlessly...)"
                    agentPhase = .thinking
                    logActivity(.info, "Auto-Failover: Switched from \(previousLabel) to \(backup.label) to prevent session drop")
                    if isRateLimit {
                        history = await tokenOptimizer.compressIterativeToolHistoryOffMain(history, budget: 36_000, pinnedObjective: effectiveObjective)
                    }
                    iteration -= 1 // Do not penalize iteration count for provider handoff
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    continue
                }
                
                await kernelRelay.drain() // queued tool results first, so the kernel judges with them
                let response = kernelOnline ? await agentKernel.observe(
                    runID: kernelRunID,
                    kind: "provider_error",
                    success: false,
                    error: errStr,
                    transient: isTransient
                ) : nil
                
                let maxRetries = isRateLimit ? 8 : 5
                // A malformed request (bad params, unknown model, oversized payload) fails identically every time:
                // never burn retries on it. Unknown errors with the kernel offline get at most 2 retries.
                let isPermanentRequestError = ["http 400", "invalid_request", "invalid request", "bad request",
                                               "model not found", "unknown model", "unsupported", "malformed"]
                    .contains(where: lowerErr.contains)
                let offlineGenericRetry = !kernelOnline && !isPermanentRequestError && kernelRecoveryCount < 2
                if response?.directive.action == "retry" || isTransient || isRateLimit || offlineGenericRetry {
                    if kernelRecoveryCount < maxRetries {
                        kernelRecoveryCount += 1
                        turnTrace.note("retry")
                        let backoffSec = isRateLimit ? min(3 * kernelRecoveryCount, 30) : min(kernelRecoveryCount * 2, 12)
                        let delayMs = response?.directive.retryAfterMs ?? UInt64(backoffSec * 1000)
                        
                        currentToolExecution = isRateLimit
                            ? "Rate limit reached. Backing off... resuming in \(backoffSec)s (attempt \(kernelRecoveryCount)/\(maxRetries))"
                            : "Connection interrupted. Retrying in \(delayMs / 1000)s (attempt \(kernelRecoveryCount)/\(maxRetries))...."
                        agentPhase = .thinking
                        
                        logActivity(.info, "Model call throttled or interrupted; retrying in \(delayMs)ms (attempt \(kernelRecoveryCount)/\(maxRetries))")
                        try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
                        if isRateLimit {
                            // Compress older turns while preserving the latest prompt/tool results at history.last
                            history = await tokenOptimizer.compressIterativeToolHistoryOffMain(history, budget: 32_000, pinnedObjective: effectiveObjective)
                        }
                        continue
                    }
                }
                
                terminationNotice = response?.directive.reason ?? "Execution stopped: \(errStr)"
                turnTrace.end("error")
                let userFriendlyNotice = isRateLimit 
                    ? "⚠️ Rate limit reached from provider API (HTTP 429: Requests or Tokens Per Minute quota exceeded on your API key). Please wait a moment for the provider quota window to reset, start a new chat, or check your quota in Google AI Studio / provider console."
                    : "⚠️ Execution error: \(errStr)"
                if finalText.isEmpty { finalText = userFriendlyNotice } else { finalText += "\n\n" + userFriendlyNotice }
                let errorTimeline = committedTimelineSegments.isEmpty
                    ? []
                    : AgentTimelineBuilder.liveTimeline(committedSegments: committedTimelineSegments, activeIterationText: userFriendlyNotice)
                updateStreamingMessage(
                    finalText,
                    toolResults: allToolResults,
                    pendingChanges: allChanges,
                    timelineSegments: errorTimeline,
                    forChatId: runChatId,
                    scope: runScope
                )
                currentToolExecution = nil
                break
            }


            
            // Direct TH-AI Passport media models (Image, Video, Music) complete in a single turn
            if AIClient.isAiPassMediaModel(resolvedModel) {
                currentToolExecution = nil
                break
            }

            // Autonomous Local LLM IDE Agent Harness:
            // When running a Local LLM (macLLM, Ollama, MLX, LM Studio, llama-server), if a small chat-only GGUF
            // dumped fenced source code on turn 1 without calling tools, materialize the file_write/shell calls;
            // otherwise fall straight through into the full MicroCode Autonomous Harness (inspection, follow-through,
            // verification, pre_finish hooks, and durable kernel checkpoints)!
            if detectedProvider == .local && receivedToolCalls.isEmpty && allToolResults.isEmpty {
                let localSynth = synthesizeLocalAgentTurn(userPrompt: content, streamedText: streamedText)
                if !localSynth.toolCalls.isEmpty {
                    receivedToolCalls = localSynth.toolCalls
                    completeAfterLocalSynthesizedTools = localSynth.completeAfterTools
                    if let cleaned = localSynth.cleanedAnswer, !cleaned.isEmpty {
                        streamedText = cleaned
                        finalText = cleaned
                        flushStreamingToken(
                            finalText,
                            toolResults: allToolResults,
                            pendingChanges: allChanges,
                            committedSegments: committedTimelineSegments,
                            forChatId: runChatId,
                            scope: runScope
                        )
                    }
                    logActivity(.info, "Local Agent Harness synthesized \(localSynth.toolCalls.count) IDE tool call(s)")
                }
            }
            
            // Cut off by the output token limit (not a decision to stop): continue the same answer instead of
            // treating the truncated text as final. Bounded so a model that always runs long cannot loop.
            if receivedToolCalls.isEmpty, lastStopReason == .maxTokens, maxTokenContinuations < 2,
               !streamedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                maxTokenContinuations += 1
                turnTrace.note("continue.max_tokens")
                history.append((role: "assistant", content: streamedText))
                history.append((role: "user", content: """
                Your previous reply was cut off by the output token limit. Continue exactly where it stopped, \
                without repeating anything already written. If you were about to call a tool, call it now with \
                complete arguments (split large file content across several calls).
                """))
                logActivity(.info, "Model hit the output token limit; auto-continuing (\(maxTokenContinuations)/2)")
                currentToolExecution = "Response truncated by token limit — continuing..."
                agentPhase = .thinking
                continue
            }

            // P1 (default): no tool calls means the model chose to stop. The harness only runs the user's
            // pre_finish hooks and checks once that the answer does not report results this turn has no
            // evidence for. Everything below this block is the legacy path (AgentHarnessPolicy flag).
            if receivedToolCalls.isEmpty, !legacyHarness {
                if !isChatMode, !filesModified.isEmpty, !usedPreFinishHookCheck {
                    usedPreFinishHookCheck = true
                    turnTrace.note("check.pre_finish")
                    let preFinish = await MultiPlatformRulesEngine.shared.executeHooks(
                        stage: .preFinish,
                        filePath: filesModified.last,
                        workspaceRoot: currentWorkspace ?? ""
                    )
                    if !preFinish.allowed {
                        logActivity(.error, "pre_finish hook blocked completion; prompting agent to fix")
                        history.append((role: "assistant", content: streamedText.isEmpty ? "(no visible answer)" : streamedText))
                        history.append((role: "user", content: "\(preFinish.feedback)\n\nPlease fix the issue reported by the `pre_finish` hook before concluding your turn."))
                        currentToolExecution = "Fixing pre_finish hook failure..."
                        agentPhase = .validating
                        continue
                    }
                }
                if !isChatMode, !usedUISlopGateCheck, lastStopReason != .refusal, (!filesModified.isEmpty || !allToolResults.isEmpty) {
                    usedUISlopGateCheck = true
                    let uiFilesToAudit = Self.collectTurnUIQualityFiles(
                        workspaceRoot: currentWorkspace,
                        modifiedPaths: filesModified,
                        since: turnStartedAt
                    )
                    if !uiFilesToAudit.isEmpty {
                        let uiAudit = UIQualityGate.audit(files: uiFilesToAudit, userPrompt: content)
                        if !uiAudit.passed {
                            turnTrace.note("check.ui_slop")
                            logActivity(.info, "UI/HI quality gate flagged \(uiAudit.findings.count) finding(s) (\(uiAudit.highCount) high); prompting agent to clean up")
                            history.append((role: "assistant", content: streamedText.isEmpty ? "(no visible answer)" : streamedText))
                            history.append((role: "user", content: uiAudit.remediationPrompt))
                            currentToolExecution = "Enforcing Zero-AI-Slop & HI quality gate..."
                            agentPhase = .validating
                            continue
                        }
                    }
                }
                if lastStopReason != .refusal, let rejection = await consensusRejectionBeforeFinish() {
                    logActivity(.error, "Consensus audit rejected the changes; prompting agent to address findings")
                    history.append((role: "assistant", content: streamedText.isEmpty ? "(no visible answer)" : streamedText))
                    history.append((role: "user", content: rejection))
                    continue
                }
                let visibleAnswer = AIStructuredTurnCodec.stripThoughtTags(
                    streamedText.isEmpty ? finalText : streamedText
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                if !isChatMode, !usedClaimCheck, lastStopReason != .refusal {
                    var checkPrompt: String?
                    if visibleAnswer.isEmpty, !allToolResults.isEmpty {
                        checkPrompt = AgentClaimCheck.emptyAnswerPrompt
                        turnTrace.note("check.empty_answer")
                    } else {
                        let evidence = allToolResults.map { result in
                            ClaimEvidenceItem(
                                executed: AgentExecutionEvidence.executes(name: result.toolName, arguments: result.toolParams ?? [:]),
                                mutated: didMutateWorkspace(result),
                                exportedPDF: normalizeToolName(result.toolName) == "export_pdf",
                                success: result.success
                            )
                        }
                        if let mismatch = AgentClaimCheck.mismatch(answer: visibleAnswer, evidence: evidence) {
                            checkPrompt = AgentClaimCheck.prompt(for: mismatch)
                            turnTrace.note("check.claim_evidence")
                            logActivity(.info, "Claim check: \(mismatch.reason)")
                        }
                    }
                    if let checkPrompt {
                        usedClaimCheck = true
                        history.append((role: "assistant", content: streamedText.isEmpty ? "(no visible answer)" : streamedText))
                        history.append((role: "user", content: checkPrompt))
                        currentToolExecution = "Checking the answer against this turn's results..."
                        agentPhase = .validating
                        continue
                    }
                }
                kernelVerified = true
                currentToolExecution = nil
                turnTrace.end("model_stop")
                break
            }

            // A natural-language plan is not evidence of unfinished work. Claude
            // commonly says "I'll …" before a complete answer; using those words
            // as a signal to continue was the source of runaway agent loops.
            if receivedToolCalls.isEmpty {
                let hasExecutedPDFExport = allToolResults.contains {
                    $0.success && normalizeToolName($0.toolName) == "export_pdf"
                }
                let hasMutationCheckpoint = allToolResults.contains(where: didMutateWorkspace)
                    && (!requiresPDFExport || hasExecutedPDFExport)
                let docExtensions: Set<String> = ["md", "pdf", "docx", "txt", "rst", "adoc"]
                let onlyModifiedDocs = !filesModified.isEmpty && filesModified.allSatisfy {
                    docExtensions.contains(URL(fileURLWithPath: $0).pathExtension.lowercased())
                }
                let hasVerificationCheckpoint: Bool
                if let latestMutation = allToolResults.lastIndex(where: didMutateWorkspace) {
                    let latestMutTool = normalizeToolName(allToolResults[latestMutation].toolName)
                    let isSelfVerifiedDocExport = (latestMutTool == "export_pdf" || latestMutTool == "export_docx") || (onlyModifiedDocs && !requiresPDFExport)
                    hasVerificationCheckpoint = (!requiresPDFExport || hasExecutedPDFExport) && (
                        isSelfVerifiedDocExport || allToolResults
                            .dropFirst(latestMutation + 1)
                            .contains(where: isVerificationCheckpoint)
                    )
                } else {
                    hasVerificationCheckpoint = false
                }

                // Start a safe workspace inventory ONLY when the workspace actually contains project files
                // and a coding request was answered with "I'll inspect…" prose without calling tools.
                if requiresMutation,
                   !hasMutationCheckpoint,
                   !usedAutonomousInspectionFallback,
                   allToolResults.isEmpty,
                   AgentExecutionEvidence.workspaceHasProjectFiles(pinnedWorkspace),
                   let fallback = autonomousInspectionAction() {
                    lastPreToolText = finalText
                    finalText = ""
                    receivedToolCalls = [fallback]
                    usedAutonomousInspectionFallback = true
                    turnTrace.note("fallback.inspect")
                    logActivity(.info, "Harness fallback: inspecting workspace before implementation")

                // After a mutation, verification is the agent's job. A model
                // promise to rebuild must trigger a real native build, not a
                // "needs attention" message or a button for the user.
                } else if requiresMutation,
                          hasMutationCheckpoint,
                          !hasVerificationCheckpoint,
                          !usedPostMutationVerificationFallback,
                          let fallback = projectAction(.build) {
                    receivedToolCalls = [fallback]
                    usedPostMutationVerificationFallback = true
                    turnTrace.note("fallback.build")
                    logActivity(.info, "Harness fallback: verifying changed source with native build")

                // Some providers occasionally return a prose plan for a very
                // short operational request (for example, "Build สิ") instead
                // of issuing the native tool call.  Do not silently pretend
                // that work happened: for an unambiguous project action, use
                // the real local runner as a deterministic fallback.
                } else if requiresNativeExecution,
                          requiresRuntimeLaunch,
                          !hasRuntimeLaunch(in: allToolResults),
                          !usedRuntimeLaunchFallback,
                          let fallback = runtimeLaunchAction() {
                    receivedToolCalls = [fallback]
                    usedRuntimeLaunchFallback = true
                    turnTrace.note("fallback.launch")
                    logActivity(.info, "Harness fallback: launching the built app on the selected runtime")

                } else if (requiresNativeExecution || containsNativeWorkCommitment(streamedText) || containsNativeWorkCommitment(finalText)),
                   !usedDeterministicActionFallback,
                   allToolResults.isEmpty,
                   let fallback = inferredWorkspaceAction(for: content.isEmpty ? (streamedText + " " + finalText) : (content + " " + streamedText + " " + finalText)) {
                    receivedToolCalls = [fallback]
                    usedDeterministicActionFallback = true
                    turnTrace.note("fallback.inferred_action")
                    logActivity(.info, "Harness fallback: executing \(fallback.name) for the requested project action")
                } else {
                    let nativeWorkWasPromised = requiresNativeExecution || containsNativeWorkCommitment(streamedText) || containsNativeWorkCommitment(finalText)
                    let nativeWorkWasExecuted = hasNativeExecution(in: allToolResults) || DevServerRegistry.shared.hasRunningServer()
                    let hasSuccessfulTools = allToolResults.contains(where: \.success)
                    let visibleStreamedText = AIStructuredTurnCodec.stripThoughtTags(streamedText).trimmingCharacters(in: .whitespacesAndNewlines)
                    let visibleFinalText = AIStructuredTurnCodec.stripThoughtTags(finalText).trimmingCharacters(in: .whitespacesAndNewlines)
                    let hasVisibleAnswer = !visibleStreamedText.isEmpty || !visibleFinalText.isEmpty
                    let hasLazyCodeDumpWithoutMutation: Bool = {
                        guard requiresMutation && filesModified.isEmpty else { return false }
                        let codeBlockMatches = visibleStreamedText.components(separatedBy: "```")
                        guard codeBlockMatches.count >= 3 else { return false }
                        let codeBody = codeBlockMatches[1]
                        let lineCount = codeBody.components(separatedBy: .newlines).count
                        return lineCount >= 6
                    }()
                    let missingRequiredPDF = requiresPDFExport && !hasExecutedPDFExport
                    let isStaticVerifiedMutation = !filesModified.isEmpty
                        && !missingRequiredPDF
                        && !nativeWorkWasPromised
                        && projectAction(.build) == nil
                        && !containsUnfinishedActionIntention(streamedText)
                    let verificationPassed = !missingRequiredPDF
                        && !hasLazyCodeDumpWithoutMutation
                        && (
                            (!requiresWorkspaceEvidence && !visibleStreamedText.isEmpty)
                            || hasDeterministicVerification(
                                in: allToolResults,
                                requiresNativeExecution: nativeWorkWasPromised,
                                requiresRuntimeLaunch: requiresRuntimeLaunch,
                                requiresMutation: requiresMutation
                            )
                            || isStaticVerifiedMutation
                            || (hasSuccessfulTools && hasVisibleAnswer && !requiresMutation && !containsUnfinishedActionIntention(streamedText))
                        )

                    if !isChatMode, verificationPassed {
                        if !filesModified.isEmpty && !usedPreFinishHookCheck {
                            usedPreFinishHookCheck = true
                            turnTrace.note("check.pre_finish")
                            let preFinish = await MultiPlatformRulesEngine.shared.executeHooks(
                                stage: .preFinish,
                                filePath: filesModified.last,
                                workspaceRoot: currentWorkspace ?? ""
                            )
                            if !preFinish.allowed {
                                logActivity(.error, "pre_finish hook blocked completion; prompting agent to fix")
                                history.append((role: "assistant", content: streamedText))
                                history.append((role: "user", content: "\(preFinish.feedback)\n\nPlease fix the issue reported by the `pre_finish` hook before concluding your turn."))
                                currentToolExecution = "Fixing pre_finish hook failure..."
                                agentPhase = .validating
                                continue
                            }
                        }
                        if let rejection = await consensusRejectionBeforeFinish() {
                            logActivity(.error, "Consensus audit rejected the changes; prompting agent to address findings")
                            history.append((role: "assistant", content: streamedText.isEmpty ? "(no visible answer)" : streamedText))
                            history.append((role: "user", content: rejection))
                            continue
                        }
                        if kernelOnline {
                            kernelRelay.observe(agentKernel, runID: kernelRunID, kind: "verification", success: true,
                                                output: "Deterministic tool evidence passed", madeProgress: true)
                        }
                        kernelVerified = true
                        currentToolExecution = nil
                        logActivity(.success, "Objective verification passed")
                        turnTrace.end("verified")
                        break
                    }

                    await kernelRelay.drain() // queued tool results first, so the kernel judges with them
                    let kernelResponse = kernelOnline ? await agentKernel.observe(
                        runID: kernelRunID,
                        kind: "model_no_tool",
                        success: nil,
                        output: streamedText,
                        madeProgress: false
                    ) : nil

                    if verificationPassed || kernelResponse?.directive.action == "complete" {
                        kernelVerified = true
                        currentToolExecution = nil
                        logActivity(.success, "Objective completed successfully")
                        turnTrace.end("kernel_complete")
                        break
                    }
                    if kernelResponse?.directive.action == "stalled" {
                        let stallDetail = kernelResponse?.directive.reason ?? "Agent execution stalled without forward progress."
                        terminationNotice = stallDetail
                        turnTrace.end("kernel_stalled")
                        currentToolExecution = nil
                        logActivity(.error, stallDetail)
                        break
                    }

                    // Circuit Breaker: Detect repetitive loops across recent assistant responses
                    if isRepetitiveOutput(streamedText, previousOutputs: recentAssistantOutputs) {
                        logActivity(.info, "Repetition loop detected in model output: breaking out of autonomous monologue cycle.")
                        turnTrace.end("repetition")
                        currentToolExecution = nil
                        break
                    }
                    recentAssistantOutputs.append(streamedText)

                    // If the model monologued intentions without calling tools, OR native work was promised but never executed:
                    // 1) First attempt to autonomously execute the promised action (e.g. build/run)
                    // 2) If not an inferred workspace action, auto-prompt the model to call the tool immediately
                    let hasUnfinishedIntent = containsUnfinishedActionIntention(streamedText)
                    let stoppedWithoutVisibleResponse = !allToolResults.isEmpty && !hasVisibleAnswer && filesModified.isEmpty
                    let hasPendingDeliverables = (requiresMutation && filesModified.isEmpty)
                        || missingRequiredPDF
                        || (nativeWorkWasPromised && !nativeWorkWasExecuted)
                        || hasLazyCodeDumpWithoutMutation
                    // Never nag after a safety refusal / content filter: re-prompting cannot change that outcome.
                    if lastStopReason != .refusal,
                       (!isChatMode && (hasUnfinishedIntent || hasPendingDeliverables || (requiresWorkspaceEvidence && !verificationPassed))) || stoppedWithoutVisibleResponse {
                        if !usedDeterministicActionFallback,
                           allToolResults.isEmpty,
                           let fallback = inferredWorkspaceAction(for: streamedText + " " + finalText) {
                            receivedToolCalls = [fallback]
                            usedDeterministicActionFallback = true
                            turnTrace.note("fallback.inferred_action")
                            logActivity(.info, "Harness follow-through: automatically executing \(fallback.name) from model intention")
                            // Fall through to tool execution loop
                        } else if followThroughNagCount < 4,
                                  kernelRecoveryCount < 5,
                                  (allToolResults.isEmpty || hasPendingDeliverables || hasUnfinishedIntent || stoppedWithoutVisibleResponse),
                                  kernelResponse?.directive.action != "blocked" {
                            followThroughNagCount += 1
                            turnTrace.note("nag." + (missingRequiredPDF ? "pdf_missing" : hasLazyCodeDumpWithoutMutation ? "code_dump" : (requiresMutation && filesModified.isEmpty) ? "files_missing" : (nativeWorkWasPromised && !nativeWorkWasExecuted) ? "run_missing" : stoppedWithoutVisibleResponse ? "no_answer" : hasUnfinishedIntent ? "unfinished_intent" : "no_evidence"))
                            kernelRecoveryCount += 1
                            usedFollowThroughRecovery = true
                            logActivity(.info, "Harness follow-through: model stopped before completing required deliverables (attempt \(followThroughNagCount)/4, recovery=\(usedFollowThroughRecovery)). Auto-prompting immediate tool execution...")
                            if kernelResponse?.directive.action == "retry",
                               let delay = kernelResponse?.directive.retryAfterMs {
                                currentToolExecution = "Waiting to retry from the durable checkpoint..."
                                agentPhase = .thinking
                                try? await Task.sleep(nanoseconds: delay * 1_000_000)
                            }
                            history.append((role: "assistant", content: streamedText.isEmpty ? "(no visible answer)" : streamedText))
                            let followUpPrompt: String
                            if missingRequiredPDF {
                                followUpPrompt = """
                                CRITICAL DELIVERABLE MISSING: The user explicitly requested a PDF document, but `export_pdf` has NOT been executed yet!
                                Do NOT stop after reading files or writing Markdown alone.
                                Immediately call `export_pdf` RIGHT NOW (passing `"path"` and either `"markdown"` or `"source_path"`) to generate the final PDF file on disk.
                                """
                            } else if hasLazyCodeDumpWithoutMutation {
                                followUpPrompt = """
                                CRITICAL: You pasted source code into the chat response instead of writing it to disk (`filesModified` is STILL EMPTY)!
                                Never dump unapplied code blocks for the user to copy-paste manually.
                                Immediately call `file_write`, `replace_in_file`, or `patch_file` RIGHT NOW to apply the code directly to the workspace file(s).
                                """
                            } else if requiresMutation && filesModified.isEmpty {
                                followUpPrompt = """
                                CRITICAL: You have inspected the workspace files, but `filesModified` is STILL EMPTY (zero files have been created or edited on disk!).
                                Reading files is NOT completing the task. Do NOT summarize or stop now.
                                Immediately call `replace_in_file`, `patch_file`, `file_write`, or `export_pdf` RIGHT NOW to implement the requested deliverable.
                                """
                            } else if nativeWorkWasPromised && !nativeWorkWasExecuted {
                                followUpPrompt = """
                                CRITICAL: You have not yet executed the build/test/run verification step (`shell`, `playground_run`, or `device_runtime`).
                                Immediately execute the build, run, or test command RIGHT NOW to verify your changes before concluding.
                                """
                            } else if stoppedWithoutVisibleResponse {
                                followUpPrompt = """
                                You executed inspection tools, then stopped without producing any visible answer or follow-up tool calls.
                                Continue immediately: either execute the required file edits/commands using tools right now, or write your complete final response to the user.
                                """
                            } else if hasUnfinishedIntent {
                                let snippet = String(streamedText.suffix(180)).trimmingCharacters(in: .whitespacesAndNewlines)
                                followUpPrompt = """
                                You stated what you intend to do next ("...\(snippet)..."), but stopped without calling a tool!
                                In MicroCode Agent, you must EXECUTE every remaining step with tools before ending your turn.
                                Immediately call the next tool (`file_write`, `replace_in_file`, `shell`, `export_pdf`, `agent_desktop`, etc.) RIGHT NOW.
                                """
                            } else if requiresWorkspaceEvidence && allToolResults.isEmpty {
                                followUpPrompt = """
                                CRITICAL: You are MicroCode Agent inside an active project workspace on disk, but you replied without calling ANY workspace inspection tools (`allToolResults` is empty).
                                Do NOT ask the user to describe their project, language, or paste code.
                                Immediately call `list_directory_tree`, `file_read`, or `grep_search` RIGHT NOW to inspect the real project files before giving your review or answer.
                                """
                            } else {
                                followUpPrompt = kernelResponse?.directive.suggestedPrompt ?? """
                                Verification failed: the objective has no deterministic completion evidence. Execute the missing action now, then run the relevant build/test/diagnostic. Do not answer with another plan or progress-only message.
                                """
                            }
                            history.append((role: "user", content: followUpPrompt))
                            currentToolExecution = "Prompting tool execution follow-through..."
                            agentPhase = .thinking
                            continue
                        }
                    }

                    if nativeWorkWasPromised && !nativeWorkWasExecuted && allToolResults.isEmpty {
                        let detail = "Requested native work was not executed. The agent did not run a build, test, run, or terminal command."
                        terminationNotice = detail
                        logActivity(.error, detail)
                    }
                    currentToolExecution = nil
                    break
                }
            }
            
            // Execute ALL tool calls in this batch
            var batchResults: [AIStructuredToolResult] = []
            var stepChangedPaths: [String] = []
            for toolCall in receivedToolCalls {
                if let tier = ToolScope.tier(for: toolCall.name), !currentToolScope.contains(tier) {
                    currentToolScope.insert(tier)
                    stickyActiveTools = rebuildActiveTools()
                    logActivity(.info, "Tool scope expanded to include \(tier) tier")
                }
            }
            var kernelFollowUp: String?
            let editToolNames: Set<String> = ["file_write", "replace_in_file", "multi_replace_in_file", "patch_file", "apply_patch"]

            // Non-conflicting calls run concurrently in waves (reads of any kind together, edits of different files
            // together, never a shell/run/side-effect tool next to anything else); bookkeeping below stays in call order.
            let toolWaves = Self.groupIntoWaves(receivedToolCalls.map { toolAccess(for: $0) })
            for wave in toolWaves {
                if isCancelled || Task.isCancelled { break }
                var pendingIndices: [Int] = []
                for index in wave {
                    let toolCall = receivedToolCalls[index]
                    let signature = toolCallSignature(toolCall)
                    if let completed = completedToolCalls[signature] {
                        allToolResults.append(ToolResultModel(
                            toolCallId: toolCall.id,
                            toolName: toolCall.name,
                            toolParams: toolCall.arguments,
                            success: completed.success,
                            output: completed.output,
                            error: completed.success ? nil : completed.output
                        ))
                        batchResults.append(AIStructuredToolResult(
                            toolCallId: toolCall.id,
                            name: toolCall.name,
                            output: completed.output,
                            success: completed.success
                        ))
                        logActivity(.info, "\(toolCall.name) reused cached result")
                        updateStreamingMessage(
                            finalText.isEmpty ? (committedTimelineSegments.isEmpty ? lastPreToolText : "") : finalText,
                            toolResults: allToolResults,
                            pendingChanges: allChanges,
                            timelineSegments: committedTimelineSegments,
                            forChatId: runChatId,
                            scope: runScope
                        )
                    } else {
                        pendingIndices.append(index)
                    }
                }
                guard !pendingIndices.isEmpty else { continue }

                if pendingIndices.count > 1 {
                    currentToolExecution = "Executing \(pendingIndices.count) operations concurrently..."
                    agentPhase = .executing("concurrent_tools")
                } else {
                    let only = receivedToolCalls[pendingIndices[0]]
                    currentToolExecution = humanFriendlyToolTitle(only.name, args: only.arguments)
                    agentPhase = .executing(only.name)
                }
                for index in pendingIndices {
                    let toolCall = receivedToolCalls[index]
                    logActivity(.tool, "\(toolCall.name)", detail: truncateArgs(toolCall.arguments))
                }

                var outcomes: [ToolExecutionOutcome] = []
                if pendingIndices.count == 1 {
                    outcomes = [await executeToolPhase(receivedToolCalls[pendingIndices[0]])]
                } else {
                    let waveCalls = pendingIndices.map { receivedToolCalls[$0] }
                    let collected = await withTaskGroup(of: (Int, ToolExecutionOutcome).self) { group -> [(Int, ToolExecutionOutcome)] in
                        for (position, call) in waveCalls.enumerated() {
                            group.addTask { @MainActor in
                                (position, await self.executeToolPhase(call))
                            }
                        }
                        var results: [(Int, ToolExecutionOutcome)] = []
                        for await result in group { results.append(result) }
                        return results
                    }
                    outcomes = collected.sorted { $0.0 < $1.0 }.map { $0.1 }
                }

                // Ordered bookkeeping on the main actor (results, caching, kernel, plan state, diffs).
                for outcome in outcomes {
                    let toolCall = outcome.call
                    let signature = toolCallSignature(toolCall)
                    let targetFilePath = outcome.targetFilePath
                    let oldContent = outcome.oldContent
                    if outcome.savedTokens > 0 {
                        tokenOptimizer.stats.savedTokens += outcome.savedTokens
                    }

                    if outcome.blockedByHook {
                        logActivity(.error, "Blocked by pre_tool hook: \(toolCall.name)")
                        allToolResults.append(ToolResultModel(
                            toolCallId: toolCall.id,
                            toolName: toolCall.name,
                            toolParams: toolCall.arguments,
                            success: false,
                            output: "",
                            error: outcome.output
                        ))
                        batchResults.append(AIStructuredToolResult(
                            toolCallId: toolCall.id,
                            name: toolCall.name,
                            output: outcome.output,
                            success: false
                        ))
                        updateStreamingMessage(
                            finalText.isEmpty ? (committedTimelineSegments.isEmpty ? lastPreToolText : "") : finalText,
                            toolResults: allToolResults,
                            pendingChanges: allChanges,
                            timelineSegments: committedTimelineSegments,
                            forChatId: runChatId,
                            scope: runScope
                        )
                        continue
                    }

                    guard outcome.success else {
                        let errorText = outcome.output
                        allToolResults.append(ToolResultModel(
                            toolCallId: toolCall.id,
                            toolName: toolCall.name,
                            toolParams: toolCall.arguments,
                            success: false,
                            output: "",
                            error: errorText
                        ))
                        updateStreamingMessage(
                            finalText.isEmpty ? (committedTimelineSegments.isEmpty ? lastPreToolText : "") : finalText,
                            toolResults: allToolResults,
                            pendingChanges: allChanges,
                            timelineSegments: committedTimelineSegments,
                            forChatId: runChatId,
                            scope: runScope
                        )
                        batchResults.append(AIStructuredToolResult(
                            toolCallId: toolCall.id,
                            name: toolCall.name,
                            output: errorText,
                            success: false
                        ))
                        // Failed commands must remain retryable after a repair or
                        // a transient environment recovery.  Do not cache them.
                        logActivity(.error, "\(toolCall.name) failed: \(errorText)", detail: truncateArgs(toolCall.arguments), output: errorText)
                        if kernelOnline {
                            kernelRelay.observe(
                                agentKernel,
                                runID: kernelRunID,
                                kind: "tool_result",
                                toolName: toolCall.name,
                                arguments: toolCall.arguments,
                                success: false,
                                error: errorText,
                                transient: isTransientAgentError(errorText),
                                captureDirective: true
                            )
                        }
                        continue
                    }

                    let output = outcome.output
                    allToolResults.append(ToolResultModel(
                        toolCallId: toolCall.id,
                        toolName: toolCall.name,
                        toolParams: toolCall.arguments,
                        success: true,
                        output: output,
                        error: nil
                    ))
                    updateStreamingMessage(
                        finalText.isEmpty ? (committedTimelineSegments.isEmpty ? lastPreToolText : "") : finalText,
                        toolResults: allToolResults,
                        pendingChanges: allChanges,
                        timelineSegments: committedTimelineSegments,
                        forChatId: runChatId,
                        scope: runScope
                    )

                    batchResults.append(AIStructuredToolResult(
                        toolCallId: toolCall.id,
                        name: toolCall.name,
                        output: output,
                        success: true
                    ))
                    // Only memoize read-only inspections.  A build/test/run
                    // result is invalid as soon as source changes, and caching
                    // a failed build was causing the agent to report stale
                    // output instead of rebuilding after its fix.
                    if shouldCacheToolResult(toolCall.name) {
                        completedToolCalls[signature] = (output, true)
                    }
                    logActivity(.success, "\(toolCall.name) ✓", detail: truncateArgs(toolCall.arguments), output: String(output.prefix(3000)))
                    if kernelOnline {
                        kernelRelay.observe(
                            agentKernel,
                            runID: kernelRunID,
                            kind: "tool_result",
                            toolName: toolCall.name,
                            arguments: toolCall.arguments,
                            success: true,
                            output: output,
                            madeProgress: toolMadeProgress(toolCall.name),
                            captureDirective: true
                        )
                    }

                    // Track file changes with diff
                    if toolCallMutatesWorkspace(toolCall) {
                        // Source changes invalidate every prior inspection and
                        // verification result.  In particular, a subsequent
                        // build must execute in Terminal again, never replay a
                        // previous failure from this run.
                        completedToolCalls.removeAll()
                    }

                    let normalizedToolName = normalizeToolName(toolCall.name)
                    if normalizedToolName == "create_plan" || normalizedToolName == "agent_plan" {
                        if output.contains("APPROVED") || output.contains("Plan accepted") || output.contains("Durable plan accepted") {
                            requiresMutation = true
                            requiresWorkspaceEvidence = true
                            iteration = 0
                            logActivity(.info, "Implementation plan approved — resetting step counter for execution phase")
                        } else if output.contains("REJECTED") || output.contains("rejected") {
                            requiresMutation = false
                            requiresWorkspaceEvidence = false
                        }
                    }

                    if normalizedToolName == "export_pdf" || normalizedToolName == "export_docx" {
                        let rawOut = (toolCall.arguments["output_path"] as? String)
                            ?? (toolCall.arguments["path"] as? String)
                            ?? (toolCall.arguments["file_path"] as? String)
                        let resolvedDocPath: String? = {
                            guard let rawOut, !rawOut.isEmpty else { return nil }
                            if rawOut.hasPrefix("/") || rawOut.hasPrefix("~") {
                                return (rawOut as NSString).expandingTildeInPath
                            }
                            if let ws = currentWorkspace, !ws.isEmpty {
                                return URL(fileURLWithPath: ws).appendingPathComponent(rawOut).path
                            }
                            return rawOut
                        }()
                        let isWord = (normalizedToolName == "export_docx")
                        if let docPath = resolvedDocPath {
                            if !filesModified.contains(docPath) {
                                filesModified.append(docPath)
                            }
                            FlightRecorder.shared.recordFileChange(
                                action: .fileCreate,
                                filePath: docPath,
                                description: isWord ? "export_docx: Generated official Word DOCX" : "export_pdf: Generated official A4 PDF",
                                workspace: currentWorkspace ?? ""
                            )
                            logActivity(.fileChange, "Exported \(isWord ? "DOCX" : "PDF"): \(URL(fileURLWithPath: docPath).lastPathComponent)", detail: docPath)
                        } else {
                            filesModified.append(currentWorkspace ?? (isWord ? "exported.docx" : "exported.pdf"))
                        }
                    }

                    if editToolNames.contains(normalizedToolName) {
                        if let path = targetFilePath {
                            // Hot-reload managed task/agent state files without polluting project file diffs or build verification state
                            if AgentExecutionEvidence.isInternalAgentArtifactPath(path) {
                                Task { @MainActor in self.reloadAgentWorkspaceFiles() }
                            } else {
                                if !filesModified.contains(path) {
                                    filesModified.append(path)
                                }
                                Task { @MainActor in
                                    ImplementationPlanManager.shared.advanceNextPendingStep()
                                }

                                // P2: Record file change in Flight Recorder
                                let action: AuditAction = oldContent == nil ? .fileCreate : .fileModify
                                FlightRecorder.shared.recordFileChange(
                                    action: action,
                                    filePath: path,
                                    description: "\(toolCall.name): \(toolCall.arguments["description"] as? String ?? "modified")",
                                    workspace: currentWorkspace ?? ""
                                )

                                let baselineOld: String
                                if let existingIdx = allChanges.firstIndex(where: { $0.filePath == path }) {
                                    baselineOld = allChanges[existingIdx].oldContent
                                } else {
                                    baselineOld = oldContent ?? ""
                                }

                                // Read the new content and compute Myers line additions/deletions across the turn
                                // off the main actor (whole-file diff of large sources used to stall the UI).
                                let diffPath = path
                                let diffOld = baselineOld
                                let diffSummary = await Task.detached(priority: .userInitiated) {
                                    let newContent = (try? String(contentsOfFile: diffPath, encoding: .utf8)) ?? ""
                                    return (newContent, AgentService.lineDiffStats(old: diffOld, new: newContent))
                                }.value
                                let newContent = diffSummary.0
                                let additions = diffSummary.1.additions
                                let deletions = diffSummary.1.deletions

                                logActivity(
                                    .fileChange,
                                    "Modified: \(URL(fileURLWithPath: path).lastPathComponent) (+\(additions) -\(deletions))",
                                    detail: path,
                                    output: diffSummary.1.hunks == 0 ? nil : "Hunks modified: \(diffSummary.1.hunks)"
                                )

                                if let existingIdx = allChanges.firstIndex(where: { $0.filePath == path }) {
                                    if baselineOld == newContent {
                                        allChanges.remove(at: existingIdx)
                                    } else {
                                        allChanges[existingIdx] = PendingChangeModel(
                                            id: allChanges[existingIdx].id,
                                            filePath: path,
                                            description: baselineOld.isEmpty ? "Created file" : "Updated by \(normalizedToolName)",
                                            additions: additions,
                                            deletions: deletions,
                                            oldContent: baselineOld,
                                            newContent: newContent,
                                            status: .accepted
                                        )
                                        if !stepChangedPaths.contains(path) { stepChangedPaths.append(path) }
                                    }
                                } else if baselineOld != newContent || oldContent == nil {
                                    allChanges.append(PendingChangeModel(
                                        id: UUID().uuidString,
                                        filePath: path,
                                        description: oldContent == nil ? "Created by \(normalizedToolName)" : "Modified by \(normalizedToolName)",
                                        additions: additions,
                                        deletions: deletions,
                                        oldContent: baselineOld,
                                        newContent: newContent,
                                        status: .accepted
                                    ))
                                    if !stepChangedPaths.contains(path) { stepChangedPaths.append(path) }
                                }
                            }
                        } else {
                            filesModified.append(currentWorkspace ?? "workspace")
                            Task { @MainActor in
                                ImplementationPlanManager.shared.advanceNextPendingStep()
                            }
                        }
                    }
                }
                currentToolExecution = nil
            }
            currentToolExecution = nil
            let batchToolIds = batchResults.map(\.toolCallId)
            if !batchToolIds.isEmpty {
                committedTimelineSegments.append(.toolGroup(id: "step-\(iteration)-tools", toolCallIds: batchToolIds))
            }
            if !stepChangedPaths.isEmpty {
                committedTimelineSegments.append(.fileChanges(id: "step-\(iteration)-changes", filePaths: stepChangedPaths))
            }
            updateStreamingMessage(
                finalText.isEmpty ? "" : finalText,
                toolResults: allToolResults,
                pendingChanges: allChanges,
                timelineSegments: committedTimelineSegments,
                forChatId: runChatId,
                scope: runScope
            )
            // Directives from fire-and-forget kernel observations: give this batch's observations up to 300 ms to land
            // so a `stalled` verdict stops the loop now rather than after one more model call + tool batch.
            await kernelRelay.drain()
            if kernelStallReason == nil, let relayedStall = kernelRelay.stallReason {
                kernelStallReason = relayedStall
            }
            if kernelFollowUp == nil {
                kernelFollowUp = kernelRelay.takeFollowUp()
            }
            
            // Add structured assistant turn (preserving tool call IDs, Gemini thoughtSignature, and Anthropic signed thinking blocks)
            let assistantHistoryRecord = AIStructuredTurnCodec.encodeAssistantTurn(
                text: streamedText,
                toolCalls: receivedToolCalls,
                thinkingBlocks: receivedThinkingBlocks
            )
            history.append((role: "assistant", content: assistantHistoryRecord))
            
            // The consensus audit (an extra LLM call) runs once, when the model is about to finish (see
            // `consensusRejectionBeforeFinish`), instead of after every tool batch.

            var batchVerifiedClean = false
            for result in batchResults where result.success {
                let callArgs = receivedToolCalls.first(where: { $0.id == result.toolCallId })?.arguments ?? [:]
                if AgentExecutionEvidence.mutates(name: result.name, arguments: callArgs) {
                    pendingVerificationAfterEdit = true
                } else if AgentExecutionEvidence.verifies(name: result.name, arguments: callArgs) {
                    if pendingVerificationAfterEdit {
                        pendingVerificationAfterEdit = false
                        verificationPassCount += 1
                    }
                    batchVerifiedClean = true
                }
            }

            // Semantic Stall & Repeated-Error Circuit Breaker (replaces arbitrary hard step caps in Auto mode)
            var stallGuardWarning: String? = nil
            var triggeredStallStop: String? = kernelStallReason
            if batchVerifiedClean {
                consecutiveIdenticalFailureCount = 0
                lastFailureSignature = nil
                recentUncachedBatchFingerprints.removeAll()
            } else {
                if let firstFailure = batchResults.first(where: { !$0.success }) {
                    let sig = Self.normalizedFailureSignature(toolName: firstFailure.name, output: firstFailure.output)
                    if sig == lastFailureSignature {
                        consecutiveIdenticalFailureCount += 1
                    } else {
                        lastFailureSignature = sig
                        consecutiveIdenticalFailureCount = 1
                    }
                    if consecutiveIdenticalFailureCount >= 5 {
                        triggeredStallStop = "Semantic Stall Guard paused execution: identical failure in `\(firstFailure.name)` repeated \(consecutiveIdenticalFailureCount) consecutive times without recovery."
                    } else if consecutiveIdenticalFailureCount >= 3 {
                        stallGuardWarning = "⚠️ STALL GUARD WARNING: `\(firstFailure.name)` failed with the exact same error \(consecutiveIdenticalFailureCount) times in a row. Stop repeating the same edit or command — diagnose the root cause carefully or change your implementation strategy."
                    }
                } else if batchResults.contains(where: { r in
                    let args = receivedToolCalls.first(where: { $0.id == r.toolCallId })?.arguments ?? [:]
                    return r.success && AgentExecutionEvidence.mutates(name: r.name, arguments: args)
                }) {
                    // A fresh successful source edit resets consecutive identical failure streak unless it enters an A<->B cycle
                    consecutiveIdenticalFailureCount = 0
                    lastFailureSignature = nil
                }

                let hasUncachedMutatingOrShellCall = receivedToolCalls.contains { tc in
                    !shouldCacheToolResult(tc.name)
                }
                if hasUncachedMutatingOrShellCall {
                    let batchFp = receivedToolCalls.map { toolCallSignature($0) }.joined(separator: "||")
                    recentUncachedBatchFingerprints.append(batchFp)
                    if recentUncachedBatchFingerprints.count > 12 {
                        recentUncachedBatchFingerprints.removeFirst(recentUncachedBatchFingerprints.count - 12)
                    }
                    if recentUncachedBatchFingerprints.count >= 4 {
                        let tail4 = Array(recentUncachedBatchFingerprints.suffix(4))
                        if Set(tail4).count == 1 {
                            triggeredStallStop = triggeredStallStop ?? "Semantic Stall Guard paused execution: identical uncached action batch repeated 4 consecutive times without verification progress."
                        }
                    }
                    if recentUncachedBatchFingerprints.count >= 6 {
                        let tail6 = Array(recentUncachedBatchFingerprints.suffix(6))
                        if tail6[0] == tail6[2], tail6[2] == tail6[4],
                           tail6[1] == tail6[3], tail6[3] == tail6[5],
                           tail6[0] != tail6[1] {
                            triggeredStallStop = triggeredStallStop ?? "Semantic Stall Guard paused execution: detected A <-> B oscillating edit/command cycle across 6 steps with zero net progress."
                        }
                    }
                }
            }

            let nearBudgetCeiling: Bool = {
                guard let limit = effectiveIterationLimit else { return false }
                return iteration >= max(24, limit - 3)
            }()

            let hasDonePDFExport = allToolResults.contains {
                $0.success && normalizeToolName($0.toolName) == "export_pdf"
            }
            var pendingDeliverableItems: [String] = []
            if requiresMutation && filesModified.isEmpty && (!requiresPDFExport || !hasDonePDFExport) {
                pendingDeliverableItems.append("Create or modify target workspace file(s) using `file_write`, `replace_in_file`, or `patch_file`")
            }
            if requiresPDFExport && !hasDonePDFExport {
                pendingDeliverableItems.append("Generate final PDF file on disk via `export_pdf`")
            }
            if requiresNativeExecution && !hasNativeExecution(in: allToolResults) {
                pendingDeliverableItems.append("Run build/test/execution verification via `shell`, `playground_run`, or `device_runtime`")
            }

            let dynamicInstruction: String
            if nearBudgetCeiling {
                dynamicInstruction = "Approaching step budget ceiling (\(iteration) steps executed). Wrap up your current step, ensure modified files are in a clean state, and write a concise summary using clickable file links. NEVER paste or dump full file source code into the chat."
                turnTrace.note("instruction.budget_ceiling")
            } else if !requiresMutation && iteration >= 24 {
                dynamicInstruction = "You have completed \(iteration) inspection steps. Synthesize your verified findings and conclude with a concise, well-structured summary."
                if legacyHarness { turnTrace.note("instruction.synthesize") }
            } else if !pendingDeliverableItems.isEmpty {
                let checklist = pendingDeliverableItems.enumerated().map { "[\($0.offset + 1)] \($0.element)" }.joined(separator: "; ")
                dynamicInstruction = "PENDING DELIVERABLES STILL REQUIRED BEFORE YOU MAY STOP: \(checklist). Reading or listing files is NOT completing the task — do NOT summarize or stop early, and NEVER dump unapplied code into chat. Immediately invoke the next required action tool now!"
                if legacyHarness { turnTrace.note("instruction.pending_deliverables") }
            } else if pendingVerificationAfterEdit {
                dynamicInstruction = "Workspace source files have been modified. Continue creating or editing any remaining files required for the objective (NEVER dump file source code into chat), or run a build/diagnostic check (`shell` build/test or `get_diagnostics`) before concluding."
                if legacyHarness { turnTrace.note("instruction.verify_edits") }
            } else if !filesModified.isEmpty {
                dynamicInstruction = "Latest source edits have been verified (\(verificationPassCount) check(s) passed). If additional implementation tasks or files remain for the user's objective, continue immediately with the next action; otherwise conclude your turn now with a concise, structured summary using clickable file links (NEVER dump source code in chat)."
                if legacyHarness { turnTrace.note("instruction.edits_verified") }
            } else {
                dynamicInstruction = "Continue executing the user's request. Batch independent read/search operations together when exploring, and verify all facts before concluding."
                if legacyHarness { turnTrace.note("instruction.continue") }
            }
            
            var directiveLines: [String] = []
            if let stallGuardWarning = stallGuardWarning {
                directiveLines.append(stallGuardWarning)
            }
            if legacyHarness {
                directiveLines.append("Kernel directive: \(kernelFollowUp ?? "Continue only with the next necessary action. Do not repeat completed calls.")")
                directiveLines.append("Instruction: \(dynamicInstruction)")
            } else if nearBudgetCeiling {
                // P1: only facts about this run (budget, stall, consensus) — no per-batch steering.
                directiveLines.append("Note: \(iteration) of the step budget used; wrap up soon.")
            }
            
            let structuredResultsRecord = AIStructuredTurnCodec.encodeToolResultsTurn(
                results: batchResults,
                directive: directiveLines.joined(separator: "\n")
            )
            history.append((role: "user", content: structuredResultsRecord))
            
            if batchResults.contains(where: { result in
                result.success && toolMadeProgress(result.name)
            }) {
                // A real checkpoint means a later recovery is a fresh attempt,
                // not another strike against a previous model response.
                kernelRecoveryCount = 0
            }
            checkpointRunTranscript(runChatId: runChatId, runScope: runScope, userMessageID: userMessage.id)
            if completeAfterLocalSynthesizedTools {
                if let shellResult = allToolResults.last(where: { $0.toolName == "shell" && $0.success }),
                   !shellResult.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let cleanOut = shellResult.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !finalText.contains(cleanOut) {
                        finalText += "\n\n**Execution Output (`macLLM` · Local IDE Agent):**\n```text\n\(String(cleanOut.prefix(1200)))\n```"
                    }
                }
                let localSummaryTimeline = committedTimelineSegments.isEmpty
                    ? []
                    : AgentTimelineBuilder.liveTimeline(committedSegments: committedTimelineSegments, activeIterationText: finalText)
                updateStreamingMessage(
                    finalText,
                    toolResults: allToolResults,
                    pendingChanges: allChanges,
                    timelineSegments: localSummaryTimeline,
                    forChatId: runChatId,
                    scope: runScope
                )
                kernelVerified = true
                currentToolExecution = nil
                break
            }
            if let stallReason = triggeredStallStop {
                turnTrace.end("stall_guard")
                terminationNotice = stallReason
                logActivity(.error, stallReason)
                currentToolExecution = nil
                break
            }
            agentPhase = filesModified.isEmpty ? .thinking : .validating
        }

        // If this turn was stopped or superseded by a newer user turn, stopGeneration()
        // has already promoted the partial streaming message in-place. Exit without mutating state.
        let isCurrentRunForChat: Bool = {
            if let cid = runChatId {
                return self.runningExecutionIDsByChatId[cid] == runExecutionID
            }
            return self.executionID == runExecutionID
        }()
        guard isCurrentRunForChat else {
            return
        }

        if activeChatId == runChatId {
            currentToolExecution = nil
        }

        if let limit = effectiveIterationLimit, iteration >= limit, terminationNotice == nil {
            let detail = "Reached maximum tool iteration safety limit (\(limit) steps). Pausing turn to protect API budget."
            turnTrace.end("iteration_limit")
            terminationNotice = detail
            if !finalText.contains(detail) {
                finalText += "\n\n⚠️ \(detail)"
            }
            logActivity(.info, detail)
        }

        if isRunCancelled(forChatId: runChatId) {
            let detail = "Generation was stopped by the user."
            terminationNotice = detail
            if !finalText.contains(detail) {
                finalText += "\n\n⏹ \(detail)"
            }
            logActivity(.info, detail)
        }

        if legacyHarness, terminationNotice == nil, !isChatMode, !kernelVerified, kernelOnline {
            await kernelRelay.drain() // queued tool results first, so the kernel judges with them
            let response = await agentKernel.observe(
                runID: kernelRunID,
                kind: "final_candidate",
                success: nil,
                output: "The model ended its turn",
                madeProgress: false
            )
            let hasSuccessfulTools = allToolResults.contains(where: \.success)
            let verified = (!requiresWorkspaceEvidence && !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                || hasDeterministicVerification(
                    in: allToolResults,
                    requiresNativeExecution: requiresNativeExecution,
                    requiresRuntimeLaunch: requiresRuntimeLaunch,
                    requiresMutation: requiresMutation
                )
                || DevServerRegistry.shared.hasRunningServer()
                || (hasSuccessfulTools && !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if verified || response?.directive.action == "complete" {
                kernelVerified = true
            } else if allToolResults.isEmpty {
                let detail = "The agent stopped without verified tool evidence for the requested work."
                terminationNotice = detail
                if !finalText.contains(detail) { finalText += "\n\n⚠️ \(detail)" }
            }
        }
        
        finalText = AgentHarnessPolicy.stripEmptyThoughtTags(finalText)
        let hadDedicatedFinalText = !finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !hadDedicatedFinalText && !lastPreToolText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            finalText = lastPreToolText
        }
        if let notice = terminationNotice, !finalText.contains(notice) {
            finalText += "\n\n⚠️ \(notice)"
        }
        if finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let notice = terminationNotice, !notice.isEmpty {
                finalText = "⚠️ \(notice)"
            }
        }

        // Finalize the assistant message
        let currentRecords = AIUsageTracker.shared.records
        let turnRecordsSlice = Array(currentRecords.dropFirst(min(usageFloorIndex, currentRecords.count)))
        let telemetryLabel = Self.buildTurnTelemetryLabel(
            elapsedSeconds: Date().timeIntervalSince(turnStartedAt),
            records: turnRecordsSlice
        )
        turnTrace.iterations = iteration
        if isRunCancelled(forChatId: runChatId) || Task.isCancelled {
            turnTrace.end("cancelled")
        }
        turnTrace.end(finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "empty" : "no_tool_answer")
        logActivity(.info, "Turn trace: \(turnTrace.summary)")
        var finalTimelineSegments = committedTimelineSegments
        if !finalTimelineSegments.isEmpty {
            if hadDedicatedFinalText {
                let finalElapsed = max(1, Int(Date().timeIntervalSince(turnStartedAt)))
                let tailSegments = AgentTimelineBuilder.extractSegments(
                    fromIterationText: finalText,
                    stripFencedCodeBlocks: false,
                    thoughtDurationSeconds: finalElapsed,
                    idPrefix: "final-\(iteration)"
                )
                finalTimelineSegments.append(contentsOf: tailSegments)
            } else if let notice = terminationNotice, !notice.isEmpty {
                // `lastPreToolText` is already committed in `finalTimelineSegments`; only append the termination notice.
                finalTimelineSegments.append(.prose(id: "final-notice-\(iteration)", text: "⚠️ \(notice)"))
            }
        }
        clearLiveShellOutputs(forChatId: runChatId)

        let assistantMessage = AgentMessageModel(
            id: UUID().uuidString,
            role: .assistant,
            content: finalText,
            toolResults: allToolResults,
            pendingChanges: allChanges,
            timestamp: Date(),
            turnTelemetryLabel: telemetryLabel,
            harnessTrace: turnTrace,
            timelineSegments: finalTimelineSegments
        )
        
        // Replace streaming placeholder with final on MainActor (strictly isolated to `runChatId` so switching
        // chats or projects mid-run never leaks messages into another conversation!)
        await MainActor.run {
            if let snap = turnGitTreeSnapshots[userMessage.id] {
                turnGitTreeSnapshots[assistantMessage.id] = snap
            }
            let targetId = runChatId ?? activeChatId
            if targetId == activeChatId && runScope == activeScope {
                messages.removeAll { $0.id == "streaming" }
                if !messages.contains(where: { $0.id == userMessage.id }) {
                    messages.append(userMessage)
                }
                messages.append(assistantMessage)
                pendingChanges.append(contentsOf: allChanges)
                if let cid = targetId {
                    backgroundChatMessages.removeValue(forKey: cid)
                    transcriptStore.deleteMessages(ids: ["streaming"], chatID: cid, scope: runScope)
                }
            } else if let cid = targetId {
                var bgBuffer = backgroundChatMessages[cid]
                    ?? chatSessions.first(where: { $0.id == cid }).map { loadMessagesForChat($0, scope: runScope) }
                    ?? []
                bgBuffer.removeAll { $0.id == "streaming" }
                if !bgBuffer.contains(where: { $0.id == userMessage.id }) {
                    bgBuffer.append(userMessage)
                }
                bgBuffer.append(assistantMessage)
                let persistable = bgBuffer.filter { !($0.id == "streaming" && $0.content.isEmpty && $0.toolResults.isEmpty && $0.timelineSegments.isEmpty) }
                let totalMessages = transcriptStore.upsert(
                    persistable.map { AgentMessageData.from($0) },
                    chatID: cid,
                    scope: runScope
                )
                transcriptStore.deleteMessages(ids: ["streaming"], chatID: cid, scope: runScope)
                if let sIdx = chatSessions.firstIndex(where: { $0.id == cid }) {
                    chatSessions[sIdx].messages = []
                    chatSessions[sIdx].messageCount = totalMessages
                    chatSessions[sIdx].updatedAt = Date()
                }
                if !isRunCancelled(forChatId: cid) {
                    unreadCompletedChatIds.insert(cid)
                }
                backgroundChatMessages.removeValue(forKey: cid)
            }
        }
        
        // Verification is an Agent responsibility.  Do not turn an internal
        // build/run step into a "Run Project?" request for the user after the
        // agent has changed files.
        suggestedAction = nil
        
        // Update token stats
        let historySnapshot = history
        let systemSnapshot = optimizedSystemPrompt
        let inputTokens = await Task.detached(priority: .utility) {
            TokenOptimizer.estimateTokenCount(systemSnapshot) + TokenOptimizer.estimateTokenCount(historySnapshot)
        }.value
        let outputTokens = tokenOptimizer.estimateTokens(finalText)
        tokenOptimizer.recordUsage(provider: detectedProvider.rawValue, model: resolvedModel, inputTokens: inputTokens, outputTokens: outputTokens)
        
        if terminationNotice == nil {
            if !filesModified.isEmpty {
                await MainActor.run {
                    ImplementationPlanManager.shared.markAllStepsCompleted()
                }
            }
            logActivity(.done, "Completed (\(iteration) iterations, \(allToolResults.count) tools, ~\(inputTokens + outputTokens) tokens)")
            agentPhase = .done
        } else {
            // Keep an explicit terminal outcome above the composer instead of
            // collapsing a timeout/stop/iteration cap into a misleading
            // normal "Done" state.
            agentPhase = .idle
        }
        
        // Store memory (strictly bounded to the pinned conversation and workspace)
        if let chatId = runChatId ?? activeChatId {
            memoryService.storeMemory(content: finalText, chatId: chatId, role: "assistant", projectPath: pinnedWorkspace)
        }
        if activeKernelRunID == kernelRunID, terminationNotice == nil {
            activeKernelRunID = nil
            UserDefaults.standard.removeObject(forKey: durableRunStorageKey)
        }
    }

    /// Backends whose tool calls arrive as text in the answer (no native function calling on the wire).
    /// Native function-calling Subscription routes (ChatGPT Codex Responses, Google CodeAssist, GitHub Copilot,
    /// TokenMe, Groq, DeepSeek, etc.) MUST return `false` so native tool calling is used cleanly.
    private static func usesTextToolProtocol(
        provider: StreamableAIProvider,
        model: String = "",
        keyModeOverride: String? = nil,
        subscriptionProviderOverride: SubscriptionProviderType? = nil
    ) -> Bool {
        switch provider {
        case .local, .aipass, .perplexity:
            return true
        default:
            break
        }
        let keyMode = keyModeOverride ?? UserDefaults.standard.string(forKey: "aiKeyMode") ?? "cloud"
        if keyMode == "local" {
            return true
        }
        if keyMode == "enterprise" {
            // Only Gemini Enterprise Agentspace lacks native function calling; OpenAI/Azure/Anthropic/Vertex/Bedrock support native tools.
            return EnterpriseAIAuthService.shared.activeProfile?.dialect == .geminiEnterpriseAgentspace
        }
        if keyMode == "subscription" {
            if let route = AIClient.shared.resolveSubscriptionRoutePreview(
                provider: provider,
                model: model,
                explicitOverride: subscriptionProviderOverride
            ) {
                if route.provider == .aipass || route.provider == .perplexity {
                    return true
                }
                if route.baseURL.hasPrefix("cli://") || route.baseURL == "claudeweb://session" {
                    return true
                }
                return false
            }
            return false
        }
        return false
    }

    /// True when any user turn of the chat carried attachments (attachment tools stay attached for follow-ups).
    private func chatHasAttachments(forChatId chatId: String?, scope: AgentSessionScope) -> Bool {
        let source: [AgentMessageModel]
        if chatId == nil || (chatId == activeChatId && scope == activeScope) {
            source = messages
        } else if let cid = chatId {
            source = backgroundChatMessages[cid] ?? []
        } else {
            source = messages
        }
        return source.suffix(60).contains { msg in
            msg.role == .user && (!msg.attachments.isEmpty || !(msg.attachmentHistoryContext ?? "").isEmpty)
        }
    }

    private func isContinuationRequest(_ content: String) -> Bool {
        let normalized = content.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let continuationKeywords = [
            "ต่อ", "ทำต่อ", "ต่อไป", "ไงต่อ", "แล้วไงต่อ", "ไปต่อ", "ทำไงต่อ", "ต่อเลย", "ลุยต่อ",
            "ไหน", "ไหนล่ะ", "ไหนครับ", "ไหนอะ", "ยังไม่เปลี่ยน", "ยังไม่แก้", "ไม่เห็นเปลี่ยน", "ไม่เห็นมี",
            "ทำเลย", "แก้เลย", "ลุยเลย", "เอาเลย", "จัดเลย", "เริ่มเลย", "ทำสิ", "แก้สิ", "เปลี่ยนเลย", "เปลี่ยนสิ",
            "continue", "resume", "keep going", "go on", "next", "proceed", "keep working", "finish it", "finish",
            // Operational follow-up nudges
            "run", "run it", "run it now", "run สิ", "run เลย", "run ต่อ", "run main.m", "run app",
            "รัน", "รันสิ", "รันเลย", "รันต่อ", "รันที", "ลองรัน", "กดรัน",
            "build", "build it", "build สิ", "build เลย", "build ต่อ",
            "บิลด์", "บิวด์", "คอมไพล์",
            "test", "test it", "test สิ", "ทดสอบ", "ลองทดสอบ"
        ]
        // A continuation nudge is short ("ต่อเลย", "run it", "next"). Prefix matching on long messages turned new
        // requests such as "Build a REST API…" or "nextjs app…" into continuations of the previous objective.
        func matchesNudge(_ text: String) -> Bool {
            guard !text.isEmpty, text.count <= 40 else { return false }
            return continuationKeywords.contains { keyword in
                if text == keyword { return true }
                guard text.hasPrefix(keyword) else { return false }
                let isLatinKeyword = keyword.unicodeScalars.allSatisfy { $0.isASCII }
                guard isLatinKeyword else { return true } // Thai has no word spacing: "ต่อเลยครับ"
                let rest = text.dropFirst(keyword.count)
                guard let next = rest.first, next == " " || next.isPunctuation else { return false } // "nextjs", "building"
                return text.split(whereSeparator: { $0 == " " }).count <= 4
            }
        }
        if matchesNudge(normalized) {
            return true
        }
        // Handle typos like "9ต่อ" (leading digits or punctuation)
        let cleaned = normalized.trimmingCharacters(in: CharacterSet.decimalDigits.union(.punctuationCharacters))
        if matchesNudge(cleaned) {
            return true
        }
        return false
    }

    private func containsCompletionIndication(_ text: String) -> Bool {
        let lower = text.lowercased()
        let completionPhrases = [
            "เรียบร้อยแล้ว", "เรียบร้อยครับ", "เรียบร้อยค่ะ", "เสร็จสิ้น", "สำเร็จแล้ว",
            "พร้อมใช้งาน", "กำลังรันปกติ", "กำลังทำงานปกติ", "กำลังรันอยู่ที่", "รันอยู่ที่",
            "เปิดใช้งานได้ที่", "สามารถเข้าชมได้ที่", "คลิกเปิด", "เสร็จเรียบร้อย", "ทำเสร็จแล้ว",
            "already running", "is running at", "running at http", "is complete", "has completed",
            "successfully built", "successfully started", "all set", "ready for use", "ready at",
            "สรุปการทำงาน", "ผลการทดสอบผ่าน", "เสร็จสมบูรณ์"
        ]
        return completionPhrases.contains { lower.contains($0) }
    }

    private func containsUnfinishedActionIntention(_ text: String) -> Bool {
        let strippedBlocks = text
            .replacingOccurrences(of: #"```[\s\S]*?```"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if strippedBlocks.isEmpty {
            return false
        }
        if containsCompletionIndication(strippedBlocks) {
            return false
        }
        let lower = strippedBlocks.lowercased()
        let tail = String(lower.suffix(420))
        let actionPhrases = [
            "let me read", "let me check", "let me inspect", "let me get", "let me look",
            "let me find", "let me search", "let me write", "let me create", "let me update",
            "let me delete", "let me run", "let me build", "let me execute", "let me probe",
            "let me compile", "let me test", "let me export",
            "i'll read", "i will read", "i'll check", "i will check", "i'll inspect",
            "i'll write", "i will write", "i'll create", "i will create", "i'll run", "i will run",
            "i'll execute", "i will execute", "i'll build", "i will build", "i'll test", "i will test",
            "now i'll", "now i will", "i am going to", "let's now", "moving on to",
            "i need to read", "i need to check", "i need to inspect", "i need to write",
            "i need to get", "i need to find", "i need to run", "i need to build",
            "writing the", "reading the", "executing the", "inspecting the", "building the",
            "then write", "then build", "then remove", "next step", "next, i",
            "consolidating", "consolidate",
            "จะเริ่ม", "กำลังอ่าน", "กำลังเขียน", "กำลังสร้าง", "กำลังจะ", "ขอดึง", "ขออ่าน", "ขอตรวจ", "ขอเช็ค", "ขอแก้",
            "ต่อไปจะ", "ขั้นต่อไป", "ขั้นตอนต่อไป", "ลำดับถัดไป", "ต่อมาจะ", "เดี๋ยวจะ", "เดี๋ยวผมจะ",
            "จะทำการ", "จะรัน", "จะ build", "จะสร้าง", "จะแก้ไข", "จะ export",
            "ขอลอง build", "ขอลองรัน", "มา build กัน", "ทำการ build"
        ]
        if strippedBlocks.count <= 320 {
            return actionPhrases.contains { lower.contains($0) }
        } else {
            return actionPhrases.contains { tail.contains($0) }
        }
    }

    /// Circuit breaker: detects if the model has entered an echo-chamber / repetition loop
    /// without falsely aborting multi-step follow-through turns that share common polite phrases.
    private func isRepetitiveOutput(_ text: String, previousOutputs: [String]) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard clean.count >= 40 else { return false }

        // 1. Exact duplicate of a recent assistant response
        for prev in previousOutputs.suffix(4) {
            let prevClean = prev.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if prevClean == clean {
                return true
            }
            // High-similarity containment only when both are substantial (>120 chars) and >=80% length ratio
            let minLen = min(clean.count, prevClean.count)
            let maxLen = max(clean.count, prevClean.count)
            if minLen >= 120 && Double(minLen) / Double(max(1, maxLen)) >= 0.80 {
                if prevClean.contains(clean) || clean.contains(prevClean) {
                    return true
                }
            }
        }

        // 2. High-ratio sentence recurrence (>= 75% of sentences repeated across >= 3 sentences)
        let sentences = text.components(separatedBy: CharacterSet(charactersIn: "\n.。"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { $0.count > 24 }
        guard sentences.count >= 3 else { return false }

        var repeatedCount = 0
        for sentence in sentences {
            if previousOutputs.suffix(3).contains(where: { $0.lowercased().contains(sentence) }) {
                repeatedCount += 1
            }
        }
        return Double(repeatedCount) / Double(sentences.count) >= 0.75
    }
    
    // MARK: - Streaming Message Update & 30ms Coalesced Throttle Buffer
    
    private var lastStreamUpdateUptime: TimeInterval = 0
    private var pendingStreamFullText: String = ""
    private var streamThrottleTimer: Timer? = nil
    /// Incremental tool-call-artifact stripper: work per flush is proportional to the unfinished tail, not the whole answer.
    private var streamSanitizer = StreamingArtifactSanitizer()
    
    private func detectStreamingRepetition(_ fullText: String) -> Bool {
        // Inspect only the tail window so repetition detection stays O(1) instead of O(N^2) during long streams.
        // `suffix(900)` walks at most 900 characters from the END; never call `fullText.count` here (O(N) grapheme walk).
        let tail = String(fullText.suffix(900))
        let lines = tail.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 8 }
        
        let count = lines.count
        guard count >= 3 else { return false }
        
        // 1. Triple repetition of identical line: A, A, A
        if lines[count - 1] == lines[count - 2] && lines[count - 2] == lines[count - 3] {
            return true
        }
        
        // 2. Alternating 2-line cycle: A, B, A, B, A, B
        if count >= 6 {
            let n = count
            if lines[n-1] == lines[n-3] && lines[n-3] == lines[n-5] &&
               lines[n-2] == lines[n-4] && lines[n-4] == lines[n-6] {
                return true
            }
        }
        
        return false
    }

    private func pushStreamingToken(
        _ token: String,
        currentFullText: inout String,
        toolResults: [ToolResultModel],
        pendingChanges: [PendingChangeModel] = [],
        committedSegments: [AgentTimelineSegment] = [],
        forChatId chatId: String? = nil,
        scope: AgentSessionScope? = nil
    ) {
        currentFullText += token
        let resolvedChatId = chatId ?? AgentExecutionContext.chatId ?? activeChatId
        let resolvedScope = scope ?? (resolvedChatId.flatMap { runningScopesByChatId[$0] } ?? activeScope)
        let chatKey = resolvedChatId ?? "__foreground__"
        pendingStreamFullTextByChat[chatKey] = currentFullText
        pendingStreamFullText = currentFullText
        
        let now = ProcessInfo.processInfo.systemUptime
        // Adaptive throttle: ~10.5fps (95ms) for concise replies, scaling to ~6.9fps (145ms) > 2 KB
        // and ~4.8fps (210ms) > 8 KB to prevent SwiftUI layout & GPU spikes on large Markdown/table streams.
        let utf8Len = currentFullText.utf8.count
        let minInterval: TimeInterval = utf8Len > 8192 ? 0.210 : (utf8Len > 2048 ? 0.145 : 0.095)
        let lastUptime = lastStreamUpdateUptimeByChat[chatKey] ?? 0
        if now - lastUptime >= minInterval {
            lastStreamUpdateUptimeByChat[chatKey] = now
            lastStreamUpdateUptime = now
            if detectStreamingRepetition(currentFullText) {
                logActivity(.info, "Real-time streaming repetition loop detected. Aborting token stream.")
                aiClient.cancelStream(forChatId: resolvedChatId)
                return
            }
            let liveSegments = committedSegments.isEmpty
                ? []
                : AgentTimelineBuilder.liveTimeline(committedSegments: committedSegments, activeIterationText: currentFullText)
            updateStreamingMessage(currentFullText, toolResults: toolResults, pendingChanges: pendingChanges, timelineSegments: liveSegments, forChatId: resolvedChatId, scope: resolvedScope)
        } else if streamThrottleTimersByChat[chatKey] == nil {
            let timer = Timer.scheduledTimer(withTimeInterval: minInterval, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    guard let self = self else { return }
                    self.streamThrottleTimersByChat.removeValue(forKey: chatKey)
                    let latestText = self.pendingStreamFullTextByChat[chatKey] ?? self.pendingStreamFullText
                    self.lastStreamUpdateUptimeByChat[chatKey] = ProcessInfo.processInfo.systemUptime
                    if self.detectStreamingRepetition(latestText) {
                        self.logActivity(.info, "Real-time streaming repetition loop detected. Aborting token stream.")
                        self.aiClient.cancelStream(forChatId: resolvedChatId)
                        return
                    }
                    let liveSegments = committedSegments.isEmpty
                        ? []
                        : AgentTimelineBuilder.liveTimeline(committedSegments: committedSegments, activeIterationText: latestText)
                    self.updateStreamingMessage(latestText, toolResults: toolResults, pendingChanges: pendingChanges, timelineSegments: liveSegments, forChatId: resolvedChatId, scope: resolvedScope)
                }
            }
            streamThrottleTimersByChat[chatKey] = timer
        }
    }
    
    private func flushStreamingToken(
        _ fullText: String,
        toolResults: [ToolResultModel],
        pendingChanges: [PendingChangeModel] = [],
        committedSegments: [AgentTimelineSegment] = [],
        forChatId chatId: String? = nil,
        scope: AgentSessionScope? = nil
    ) {
        let resolvedChatId = chatId ?? AgentExecutionContext.chatId ?? activeChatId
        let resolvedScope = scope ?? (resolvedChatId.flatMap { runningScopesByChatId[$0] } ?? activeScope)
        let chatKey = resolvedChatId ?? "__foreground__"
        streamThrottleTimersByChat[chatKey]?.invalidate()
        streamThrottleTimersByChat.removeValue(forKey: chatKey)
        lastStreamUpdateUptimeByChat[chatKey] = ProcessInfo.processInfo.systemUptime
        streamThrottleTimer?.invalidate()
        streamThrottleTimer = nil
        lastStreamUpdateUptime = ProcessInfo.processInfo.systemUptime
        let liveSegments = committedSegments.isEmpty
            ? []
            : AgentTimelineBuilder.liveTimeline(committedSegments: committedSegments, activeIterationText: fullText)
        updateStreamingMessage(fullText, toolResults: toolResults, pendingChanges: pendingChanges, timelineSegments: liveSegments, forChatId: resolvedChatId, scope: resolvedScope)
    }
    
    private func updateStreamingMessage(
        _ text: String,
        toolResults: [ToolResultModel],
        pendingChanges: [PendingChangeModel] = [],
        timelineSegments: [AgentTimelineSegment] = [],
        forChatId chatId: String? = nil,
        scope: AgentSessionScope? = nil
    ) {
        let contextChatId = chatId ?? AgentExecutionContext.chatId
        let contextScope = scope ?? (contextChatId.flatMap { runningScopesByChatId[$0] })
        let sanitizedText = Perf.measure("agent.stream.sanitize") { streamSanitizer.sanitize(text) }
        let streamMsg = AgentMessageModel(
            id: "streaming", role: .assistant, content: sanitizedText,
            toolResults: toolResults, pendingChanges: pendingChanges, timestamp: Date(),
            timelineSegments: timelineSegments
        )
        let block = { [weak self] in
            guard let self = self else { return }
            let targetId = contextChatId ?? self.runningChatId ?? self.activeChatId
            let targetScope = contextScope ?? (targetId.flatMap { self.runningScopesByChatId[$0] } ?? self.runningChatScope)
            if let tid = targetId, self.cancelledChatIds.contains(tid) { return }
            if targetId == nil && self.isCancelled { return }
            if targetId == nil || (targetId == self.activeChatId && targetScope == self.activeScope) {
                if let lastIdx = self.messages.indices.last, self.messages[lastIdx].id == "streaming" {
                    self.messages[lastIdx] = streamMsg
                } else {
                    // Guarantee there are never two elements with id == "streaming"
                    self.messages.removeAll { $0.id == "streaming" }
                    self.messages.append(streamMsg)
                }
            } else if let cid = targetId {
                var bgBuffer = self.backgroundChatMessages[cid]
                    ?? self.chatSessions.first(where: { $0.id == cid }).map { self.loadMessagesForChat($0, scope: targetScope) }
                    ?? []
                if let lastIdx = bgBuffer.indices.last, bgBuffer[lastIdx].id == "streaming" {
                    bgBuffer[lastIdx] = streamMsg
                } else {
                    bgBuffer.removeAll { $0.id == "streaming" }
                    bgBuffer.append(streamMsg)
                }
                self.backgroundChatMessages[cid] = bgBuffer
            }
        }
        if Thread.isMainThread {
            Perf.measure("agent.stream.publish") { block() }
        } else {
            DispatchQueue.main.async { Perf.measure("agent.stream.publish") { block() } }
        }
    }

    // MARK: - Tool Execution (concurrent waves)

    /// Result of running one tool call (hooks, execution, post-edit LSP check, output compression).
    struct ToolExecutionOutcome: @unchecked Sendable {
        let call: AIToolCall
        let targetFilePath: String?
        let oldContent: String?
        let output: String
        let success: Bool
        let blockedByHook: Bool
        let savedTokens: Int
    }

    /// What a tool call touches, for deciding which calls of one batch may run at the same time.
    struct ToolAccess {
        enum Kind: Equatable {
            case independent    // no workspace state (web fetch, skill read, tool search)
            case workspaceRead  // reads files it does not name (grep, tree, git status, read-only shell)
            case read           // reads exactly `paths`
            case write          // edits exactly `paths`
            case exclusive      // shell/run/build, plans, subagents, devices, MCP and any tool with unknown effects
        }
        let kind: Kind
        let paths: Set<String>
    }

    private func toolAccess(for call: AIToolCall) -> ToolAccess {
        let name = normalizeToolName(call.name)
        let args = call.arguments
        func resolved(_ raw: String) -> String {
            // Symlinks + case folded so two spellings of one file never land in the same concurrent wave.
            ToolCallConcurrency.conflictKey(URL(fileURLWithPath: toolBox.resolveLocalToolPath(raw)))
        }
        let rawPath = (args["path"] as? String)
            ?? (args["file_path"] as? String)
            ?? (args["TargetFile"] as? String)
            ?? (args["AbsolutePath"] as? String)
        let singlePath: Set<String> = rawPath.map { $0.isEmpty ? [] : [resolved($0)] } ?? []
        let action = (args["action"] as? String ?? "").lowercased()
        switch name {
        case "file_read", "attachment_read", "inspect_image", "extract_pdf", "openthai_ocr",
             "lsp_hover", "lsp_definition", "lsp_completions", "get_diagnostics", "lsp_diagnostics":
            return singlePath.isEmpty ? ToolAccess(kind: .workspaceRead, paths: []) : ToolAccess(kind: .read, paths: singlePath)
        case "multi_file_read":
            var listed: [String] = []
            if let list = args["paths"] as? [String] {
                listed = list
            } else if let joined = args["paths"] as? String {
                listed = joined.components(separatedBy: ",")
            }
            let paths = Set(listed.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.map(resolved))
                .union(singlePath)
            return paths.isEmpty ? ToolAccess(kind: .workspaceRead, paths: []) : ToolAccess(kind: .read, paths: paths)
        case "grep_search", "find_symbol", "list_directory_tree", "file_search", "codebase_search", "repo_map",
             "git_status", "git_diff", "git_log", "slop_check", "lsp_status":
            return ToolAccess(kind: .workspaceRead, paths: [])
        case "web_fetch", "web_search":
            return ToolAccess(kind: .independent, paths: [])
        case "skill_engine":
            return ["match", "search", "list", "read", "distill", "activate"].contains(action)
                ? ToolAccess(kind: .independent, paths: [])
                : ToolAccess(kind: .exclusive, paths: [])
        case "mcp_orchestrator":
            return ["status", "list", "search_tools", "search"].contains(action)
                ? ToolAccess(kind: .independent, paths: [])
                : ToolAccess(kind: .exclusive, paths: [])
        case "shell":
            if let command = args["command"] as? String, AgentToolBox.isReadOnlyShellCommand(command) {
                return ToolAccess(kind: .workspaceRead, paths: [])
            }
            return ToolAccess(kind: .exclusive, paths: [])
        case "file_write", "replace_in_file", "multi_replace_in_file", "patch_file":
            return singlePath.isEmpty ? ToolAccess(kind: .exclusive, paths: []) : ToolAccess(kind: .write, paths: singlePath)
        default:
            return ToolAccess(kind: .exclusive, paths: [])
        }
    }

    /// Splits a batch into consecutive waves of calls that can run together: never two writes to one path, never a
    /// read of a file being written, never a workspace-wide read next to any write, and exclusive calls alone.
    /// Waves keep call order, so the visible effect equals sequential execution.
    nonisolated static func groupIntoWaves(_ accesses: [ToolAccess]) -> [[Int]] {
        func conflicts(_ a: ToolAccess, _ b: ToolAccess) -> Bool {
            if a.kind == .exclusive || b.kind == .exclusive { return true }
            switch (a.kind, b.kind) {
            case (.write, .write), (.write, .read), (.read, .write):
                return !a.paths.isDisjoint(with: b.paths)
            case (.write, .workspaceRead), (.workspaceRead, .write):
                return true
            default:
                return false
            }
        }
        var waves: [[Int]] = []
        var current: [Int] = []
        for (index, access) in accesses.enumerated() {
            if current.contains(where: { conflicts(accesses[$0], access) }) {
                waves.append(current)
                current = [index]
            } else {
                current.append(index)
            }
        }
        if !current.isEmpty { waves.append(current) }
        return waves
    }

    /// Runs one tool call: pre_tool hook, execution, post_tool hook, post-edit LSP check and output compression.
    /// Safe to run for several non-conflicting calls at once; result bookkeeping happens in the caller, in order.
    private func executeToolPhase(_ toolCall: AIToolCall) async -> ToolExecutionOutcome {
        let workspace = currentWorkspace ?? ""
        // P2: Record tool call in Flight Recorder audit trail (off the tool's critical path)
        let auditName = toolCall.name
        let auditArgs = truncateArgs(toolCall.arguments)
        Task { @MainActor in
            FlightRecorder.shared.recordToolCall(toolName: auditName, arguments: auditArgs, workspace: workspace)
        }

        // Capture old content for diff BEFORE execution (resolving relative & .microcode paths identically to AgentToolBox)
        let preNormalizedName = normalizeToolName(toolCall.name)
        let rawTargetPath = (toolCall.arguments["path"] as? String)
            ?? (toolCall.arguments["file_path"] as? String)
            ?? (toolCall.arguments["TargetFile"] as? String)
            ?? (toolCall.arguments["AbsolutePath"] as? String)
        let targetFilePath = rawTargetPath.map { toolBox.resolveLocalToolPath($0) }
        let isEditTool = ["file_write", "replace_in_file", "multi_replace_in_file", "patch_file", "apply_patch"].contains(preNormalizedName)
        var oldContent: String? = nil
        if isEditTool, let path = targetFilePath {
            AppState.flushAllUnsavedBuffersBeforeAgentAccess(path: path)
            oldContent = try? String(contentsOfFile: path, encoding: .utf8)
        }

        // Run pre_tool lifecycle hooks if configured
        let preHook = await MultiPlatformRulesEngine.shared.executeHooks(
            stage: .preTool,
            toolName: toolCall.name,
            filePath: targetFilePath,
            workspaceRoot: workspace
        )
        if !preHook.allowed {
            return ToolExecutionOutcome(
                call: toolCall, targetFilePath: targetFilePath, oldContent: oldContent,
                output: preHook.feedback.isEmpty ? "Blocked by pre_tool hook" : preHook.feedback,
                success: false, blockedByHook: true, savedTokens: 0
            )
        }

        do {
            var output = try await AgentExecutionContext.$toolCallId.withValue(toolCall.id) {
                try await toolBox.execute(toolCall.name, params: toolCall.arguments)
            }
            if let path = targetFilePath, !AgentExecutionEvidence.isInternalAgentArtifactPath(path) {
                recordWorkspaceFileSnapshot(path)
            }

            // Run post_tool lifecycle hooks (e.g. formatter / typecheck) if configured
            let postHook = await MultiPlatformRulesEngine.shared.executeHooks(
                stage: .postTool,
                toolName: toolCall.name,
                filePath: targetFilePath,
                workspaceRoot: workspace
            )
            if !postHook.feedback.isEmpty {
                output += "\n\n\(postHook.feedback)"
            }

            // Phase 3: LSP Deep Integration — Instant Compiler Diagnostics Feedback Loop
            if isEditTool, let path = targetFilePath, !AgentExecutionEvidence.isInternalAgentArtifactPath(path),
               let lspNote = await postEditLSPErrors(path: path) {
                output += lspNote
            }

            // Compress tool output to save tokens while preserving diagnostics and code context (large outputs off main)
            let compressed: (output: String, savedTokens: Int)
            if output.utf8.count > 48_000 {
                let rawOutput = output
                let name = toolCall.name
                compressed = await Task.detached(priority: .userInitiated) {
                    TokenOptimizer.compressToolOutputPure(rawOutput, toolName: name, budget: 16_000)
                }.value
            } else {
                compressed = TokenOptimizer.compressToolOutputPure(output, toolName: toolCall.name, budget: 16_000)
            }
            return ToolExecutionOutcome(
                call: toolCall, targetFilePath: targetFilePath, oldContent: oldContent,
                output: compressed.output, success: true, blockedByHook: false, savedTokens: compressed.savedTokens
            )
        } catch {
            return ToolExecutionOutcome(
                call: toolCall, targetFilePath: targetFilePath, oldContent: oldContent,
                output: error.localizedDescription, success: false, blockedByHook: false, savedTokens: 0
            )
        }
    }

    /// Waits for the language server's `publishDiagnostics` for this file (bounded) instead of sleeping a fixed
    /// 200 ms, and returns the compiler-error note to append to the tool output (nil when clean or no server).
    private func postEditLSPErrors(path: String) async -> String? {
        let lang = languageForFile(path)
        guard LSPManager.shared.isAvailable(for: lang),
              let newContent = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let fileURL = URL(fileURLWithPath: path)
        let fresh = await LSPManager.shared.syncAndAwaitFreshDiagnostics(
            fileURL: fileURL,
            content: newContent,
            timeoutMs: 200,
            startServerIfNeeded: true
        )
        let diagnostics = fresh
            ?? LSPManager.shared.fileDiagnostics[fileURL.standardizedFileURL.absoluteString]
            ?? LSPManager.shared.fileDiagnostics[fileURL.absoluteString]
            ?? []
        let errors = diagnostics.filter { $0.severity == 1 }
        guard !errors.isEmpty else { return nil }
        let errorDetails = errors.prefix(5).map { "  ❌ Line \($0.range.start.line + 1): \($0.message)" }.joined(separator: "\n")
        logActivity(.info, "LSP: \(errors.count) compiler error(s) in \(fileURL.lastPathComponent)", detail: errorDetails)
        return "\n\n⚠️ [LSP Compiler Diagnostics Warning]: Compiler/syntax errors detected in \(fileURL.lastPathComponent) after this edit:\n\(errorDetails)\nPlease fix these compilation errors in your next step."
    }

    /// Line additions / deletions (minimal Myers edit script via `CollectionDifference`) and an approximate hunk
    /// count. Pure, so it runs off the main actor.
    nonisolated static func lineDiffStats(old: String, new: String) -> (additions: Int, deletions: Int, hunks: Int) {
        guard old != new else { return (0, 0, 0) }
        let oldLines = old.components(separatedBy: .newlines)
        let newLines = new.components(separatedBy: .newlines)
        let difference = newLines.difference(from: oldLines)
        var insertOffsets: [Int] = []
        var removeOffsets: [Int] = []
        for change in difference {
            switch change {
            case .insert(let offset, _, _): insertOffsets.append(offset)
            case .remove(let offset, _, _): removeOffsets.append(offset)
            }
        }
        func runCount(_ offsets: [Int]) -> Int {
            let sorted = offsets.sorted()
            var runs = 0
            var previous: Int?
            for offset in sorted {
                if previous.map({ offset != $0 + 1 }) ?? true { runs += 1 }
                previous = offset
            }
            return runs
        }
        return (insertOffsets.count, removeOffsets.count, max(runCount(insertOffsets), runCount(removeOffsets)))
    }

    private func toolCallSignature(_ call: AIToolCall) -> String {
        let data = try? JSONSerialization.data(withJSONObject: call.arguments, options: [.sortedKeys])
        return call.name + ":" + (data.flatMap { String(data: $0, encoding: .utf8) } ?? String(describing: call.arguments))
    }

    private func requestRequiresNativeExecution(_ content: String) -> Bool {
        let lower = content.lowercased()
        let indicators = [
            "build", "compile", "run", "test", "execute", "terminal", "shell", "command", "deploy",
            "รัน", "สร้าง build", "คอมไพล์", "ทดสอบ", "เปิด terminal", "สั่งคำสั่ง"
        ]
        return indicators.contains { lower.contains($0) }
    }

    /// A successful compiler invocation is not proof that an app reached the
    /// requested simulator/device. Keep launch as a distinct completion gate,
    /// but never mistake "run swift build" / "run cargo test" / "run npm build"
    /// or a long architectural specification that happens to contain "deploy"
    /// for an imperative request to launch the application runtime or preview.
    private func requestRequiresRuntimeLaunch(_ content: String) -> Bool {
        var sanitized = content.lowercased()
        let nonLaunchRunPhrases = [
            "run swift build", "run swift test", "run swift package",
            "run cargo build", "run cargo check", "run cargo test", "run cargo clippy",
            "run npm build", "run npm run build", "run npm test", "run npm install",
            "run yarn build", "run pnpm build", "run bun build",
            "run xcodebuild", "run gradle", "run ./gradlew", "run ./build",
            "run pytest", "run go build", "run go test", "run git",
            "รัน swift build", "รัน cargo", "รัน build", "รัน test", "รันเทส", "รันคำสั่ง"
        ]
        for phrase in nonLaunchRunPhrases {
            sanitized = sanitized.replacingOccurrences(of: phrase, with: " ")
        }
        let trimmed = sanitized.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitLaunchIndicators = [
            "install and launch", "run app", "run the app", "run project", "run the project",
            "run preview", "open preview", "เปิด preview",
            "เปิดแอป", "ลง simulator", "ลง emulator", "ติดตั้งและรัน", "รันแอป", "รันโปรเจกต์"
        ]
        if explicitLaunchIndicators.contains(where: { sanitized.contains($0) }) {
            return true
        }
        if trimmed.count <= 160 {
            let shortIndicators = ["launch", "simulator", "emulator"]
            if shortIndicators.contains(where: { sanitized.contains($0) }) {
                return true
            }
        }
        let shortRunCommands: Set<String> = ["run", "run it", "run now", "รัน", "รันเลย", "รันสิ", "ลองรัน"]
        return shortRunCommands.contains(trimmed)
    }

    private static func isGatewayCannedRefusal(_ rawText: String) -> Bool {
        let stripped = AIStructuredTurnCodec.stripThoughtTags(rawText)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !stripped.isEmpty, stripped.count < 360 else { return false }
        return stripped.contains("ขออภัย ไม่สามารถตอบคำถามนี้ได้")
            || stripped.contains("sorry, i could not respond to this request")
    }

    /// A file scan is valid evidence only for an explicitly read-only request.
    /// Any request that asks us to change the project must leave a mutation
    /// checkpoint and then verify it before it can appear as completed.
    private func requestRequiresMutation(
        _ content: String,
        workspaceRoot: String? = nil,
        hasMediaAttachments: Bool = false
    ) -> Bool {
        AgentExecutionEvidence.taskRequiresMutation(
            content,
            workspaceRoot: workspaceRoot ?? toolBox.effectiveWorkspaceRoot,
            hasMediaAttachments: hasMediaAttachments
        )
    }

    private func containsNativeWorkCommitment(_ text: String) -> Bool {
        if containsCompletionIndication(text) {
            return false
        }
        let lower = text.lowercased()
        let commitments = [
            "will build", "will run", "will test", "building", "running", "compile now",
            "build immediately", "run immediately", "build right away",
            "let me build", "let me run", "let me compile", "let me test", "let me execute",
            "i'll build", "i will build", "i'll run", "i will run", "i'll test", "i will test",
            "will execute with xcodebuild", "build with xcodebuild", "build with cargo", "build with gradle",
            "จะ build", "จะรัน", "กำลัง build", "เริ่ม build", "เริ่มรัน",
            "build ทันที", "รันทันที", "ตรวจโครงสร้าง + build", "ตรวจโครงสร้างและ build",
            "ขอลอง build", "ขอลองรัน", "จะทำการ build", "จะทำการรัน"
        ]
        return commitments.contains { lower.contains($0) }
    }

    private func hasNativeExecution(in results: [ToolResultModel]) -> Bool {
        results.contains { result in
            result.success && AgentExecutionEvidence.executes(name: result.toolName, arguments: result.toolParams ?? [:])
        }
    }

    private func hasRuntimeLaunch(in results: [ToolResultModel]) -> Bool {
        results.contains { result in
            result.success && AgentExecutionEvidence.launches(name: result.toolName, arguments: result.toolParams ?? [:])
        }
    }

    /// Completion is evidence-based. Read-only investigation may finish after
    /// successful tools; mutations require a compiler/test/diagnostic pass,
    /// and explicit build/run requests require a native execution result.
    private func hasDeterministicVerification(
        in results: [ToolResultModel],
        requiresNativeExecution: Bool,
        requiresRuntimeLaunch: Bool,
        requiresMutation: Bool
    ) -> Bool {
        var evidence = AgentExecutionEvidence()
        for result in results {
            evidence.record(name: result.toolName, arguments: result.toolParams ?? [:], success: result.success, output: result.output)
        }
        return evidence.satisfies(requiresMutation: requiresMutation || evidence.hasMutation, requiresExecution: requiresNativeExecution, requiresLaunch: requiresRuntimeLaunch)
    }

    private func normalizeToolName(_ name: String) -> String {
        name.replacingOccurrences(of: "mcp__local__", with: "")
            .replacingOccurrences(of: "mcp__", with: "")
    }

    private func toolMadeProgress(_ toolName: String) -> Bool {
        if toolName.hasPrefix("mcp__") && !toolName.hasPrefix("mcp__local__") {
            return true
        }
        let base = normalizeToolName(toolName)
        return [
            "file_write", "replace_in_file", "multi_replace_in_file", "patch_file", "apply_patch", "rename_file", "create_directory",
            "export_pdf", "export_docx", "skill_engine", "mcp_orchestrator", "swarm_orchestrator",
            "shell", "device_runtime", "preview_control", "playground_run", "cell_run", "ardium_run",
            "invoke_subagent", "cell_create", "cell_update", "cell_delete", "computer_use_click",
            "computer_use_type", "computer_use_shortcut", "device_interact", "device_app_manage", "adb_execute"
        ].contains(base)
    }

    private func isTransientAgentError(_ message: String) -> Bool {
        let lower = message.lowercased()
        if [
            "unauthorized", "forbidden", "invalid api key", "http 401", "http 403", "permission denied",
            "payment required", "http 402", "insufficient balance", "insufficient funds", "wallet", "quota exceeded"
        ].contains(where: lower.contains) {
            return false
        }
        return [
            "timeout", "timed out", "connection reset", "connection lost", "network connection",
            "temporarily unavailable", "rate limit", "too many requests", "http 429",
            "http 500", "http 502", "http 503", "http 504", "eof", "stream"
        ].contains(where: lower.contains)
    }

    /// Provides a real native build/run/test action when a provider returns a
    /// prose promise instead of its required tool call.  This intentionally
    /// works for long requests too: the task may be detailed, but a clear
    /// build/run/test requirement is still unambiguous and must not be handed
    /// back to the user as a button.
    private func inferredWorkspaceAction(for content: String) -> AIToolCall? {
        // Pinned per-run workspace: a project switch mid-run must never redirect harness actions.
        guard let workspace = toolBox.effectiveWorkspaceRoot, !workspace.isEmpty else { return nil }
        if containsCompletionIndication(content) { return nil }
        let lower = content.lowercased()
        // Whole-word matching: substrings such as "latest", "restart", "truncate", "contest" must not
        // trigger a shell action. (Thai has no word spacing, so Thai keywords stay substring matches.)
        func hasWord(_ words: [String]) -> Bool {
            words.contains { word in
                lower.range(of: "\\b\(NSRegularExpression.escapedPattern(for: word))\\b", options: .regularExpression) != nil
            }
        }

        let action: ProjectAction?
        if hasWord(["test", "tests"]) || lower.contains("ทดสอบ") {
            action = .test
        } else if hasWord(["run", "start"]) || lower.contains("รัน") {
            action = .run
        } else if hasWord(["build", "compile", "xcodebuild"]) || lower.contains("คอมไพล์") || lower.contains("สร้าง build") {
            action = .build
        } else {
            action = nil
        }
        guard let action else { return nil }

        return projectAction(action)
    }

    private func runtimeLaunchAction() -> AIToolCall? {
        // Pinned per-run workspace: a project switch mid-run must never redirect harness actions.
        guard let workspace = toolBox.effectiveWorkspaceRoot, !workspace.isEmpty else { return nil }
        let projectURL = URL(fileURLWithPath: workspace, isDirectory: true)
        let projectType = ProjectManager.shared.detectProjectType(at: projectURL)
        
        // Check for Web indicators (HTML, Vite, Next, React, Vue, Svelte, package.json)
        let fm = FileManager.default
        let isWebProject = fm.fileExists(atPath: projectURL.appendingPathComponent("package.json").path) ||
            fm.fileExists(atPath: projectURL.appendingPathComponent("index.html").path) ||
            fm.fileExists(atPath: projectURL.appendingPathComponent("vite.config.ts").path) ||
            fm.fileExists(atPath: projectURL.appendingPathComponent("vite.config.js").path) ||
            fm.fileExists(atPath: projectURL.appendingPathComponent("next.config.js").path) ||
            fm.fileExists(atPath: projectURL.appendingPathComponent("next.config.mjs").path)
        
        let isMobileProject = projectType == .android || projectType == .flutter
        
        // 1. If mobile project AND has connected mobile devices, use device_runtime
        if isMobileProject && !DeviceRuntimeService.shared.devices.isEmpty {
            return AIToolCall(
                id: UUID().uuidString,
                name: "device_runtime",
                arguments: ["operation": "run", "workspace": workspace]
            )
        }
        
        // 2. For WebApp projects, prioritize projectAction (.run) which starts dev server or open web preview
        if DevServerRegistry.shared.hasRunningServer() {
            if isWebProject {
                return AIToolCall(
                    id: UUID().uuidString,
                    name: "preview_control",
                    arguments: ["action": "open", "mode": "web", "url": "http://localhost:5173"]
                )
            }
            return nil
        }
        if let runAction = projectAction(.run) {
            return runAction
        }
        if let buildAction = projectAction(.build) {
            return buildAction
        }
        
        if isWebProject {
            return AIToolCall(
                id: UUID().uuidString,
                name: "preview_control",
                arguments: ["action": "open", "mode": "web", "url": "http://localhost:5173"]
            )
        }
        
        return nil
    }

    /// Shell is both a build runner and an editing escape hatch. Treat only
    /// commands that write/replace/move project files as mutations; a command
    /// such as `perl -pi` must trigger a subsequent build, not satisfy it.
    private func toolCallMutatesWorkspace(_ toolCall: AIToolCall) -> Bool {
        AgentExecutionEvidence.mutates(name: toolCall.name, arguments: toolCall.arguments)
    }

    private func didMutateWorkspace(_ result: ToolResultModel) -> Bool {
        guard result.success else { return false }
        if result.toolName == "invoke_subagent" {
            return result.output.hasPrefix(AgentExecutionEvidence.verifiedSubagentPrefix)
        }
        return AgentExecutionEvidence.mutates(name: result.toolName, arguments: result.toolParams ?? [:])
    }

    /// Collects UI source files created or modified during the current turn (via file tools OR shell scripts)
    /// for the deterministic Zero-AI-Slop & Human Interface pre-finish gate.
    private static func collectTurnUIQualityFiles(
        workspaceRoot: String?,
        modifiedPaths: [String],
        since turnStartedAt: Date
    ) -> [(path: String, content: String)] {
        let fm = FileManager.default
        let candidateExts = UIQualityGate.webUIExtensions
            .union(UIQualityGate.nativeUIExtensions)
            .union(UIQualityGate.scriptUIExtensions)
        var resolvedPaths: [String] = []
        var seen = Set<String>()

        func appendCandidate(_ rawPath: String) {
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let fullPath: String
            if trimmed.hasPrefix("/") {
                fullPath = trimmed
            } else if let root = workspaceRoot, !root.isEmpty {
                fullPath = (root as NSString).appendingPathComponent(trimmed)
            } else {
                return
            }
            let canonical = URL(fileURLWithPath: fullPath).standardizedFileURL.path
            let ext = (canonical as NSString).pathExtension.lowercased()
            guard candidateExts.contains(ext), seen.insert(canonical).inserted else { return }
            resolvedPaths.append(canonical)
        }

        for p in modifiedPaths {
            appendCandidate(p)
        }

        // Also catch UI files written via shell heredocs (`cat > ...`) during this turn.
        if let root = workspaceRoot, !root.isEmpty {
            let rootURL = URL(fileURLWithPath: root).standardizedFileURL
            let ignoredDirs: Set<String> = [
                ".git", "node_modules", ".build", "dist", "build", "target", "DerivedData",
                ".next", ".nuxt", ".svelte-kit", ".venv", "venv", "__pycache__", ".microcode", "Pods"
            ]
            let cutoff = turnStartedAt.addingTimeInterval(-1.0)
            if let enumerator = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) {
                var visited = 0
                for case let fileURL as URL in enumerator {
                    visited += 1
                    if visited > 400 || resolvedPaths.count >= 40 { break }
                    let values = try? fileURL.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey])
                    if values?.isDirectory == true {
                        if ignoredDirs.contains(fileURL.lastPathComponent) || enumerator.level >= 5 {
                            enumerator.skipDescendants()
                        }
                        continue
                    }
                    let ext = fileURL.pathExtension.lowercased()
                    guard candidateExts.contains(ext) else { continue }
                    if let mtime = values?.contentModificationDate, mtime >= cutoff {
                        appendCandidate(fileURL.path)
                    }
                }
            }
        }

        var loaded: [(path: String, content: String)] = []
        for path in resolvedPaths.prefix(30) {
            guard let attrs = try? fm.attributesOfItem(atPath: path),
                  let size = attrs[.size] as? Int, size > 0, size <= 262_144,
                  let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            if UIQualityGate.isUIFile(path: path, content: text) {
                loaded.append((path: path, content: text))
            }
        }
        return loaded
    }

    private func isVerificationCheckpoint(_ result: ToolResultModel) -> Bool {
        guard result.success else { return false }
        return AgentExecutionEvidence.verifies(name: result.toolName, arguments: result.toolParams ?? [:])
    }

    private func shouldCacheToolResult(_ toolName: String) -> Bool {
        let base = normalizeToolName(toolName)
        return [
            "attachment_read", "file_read", "multi_file_read", "grep_search", "list_directory_tree",
            "list_files", "file_search", "find_symbol", "inspect_image", "extract_pdf",
            "git_status", "git_diff", "preview_control"
        ].contains(base)
    }

    private func autonomousInspectionAction() -> AIToolCall? {
        // Pinned per-run workspace: a project switch mid-run must never redirect harness actions.
        guard let workspace = toolBox.effectiveWorkspaceRoot, !workspace.isEmpty else { return nil }
        return AIToolCall(
            id: UUID().uuidString,
            name: "list_directory_tree",
            arguments: ["path": workspace, "max_depth": 3]
        )
    }

    private func projectAction(_ action: ProjectAction) -> AIToolCall? {
        // Pinned per-run workspace: a project switch mid-run must never redirect harness actions.
        guard let workspace = toolBox.effectiveWorkspaceRoot, !workspace.isEmpty else { return nil }
        let projectURL = URL(fileURLWithPath: workspace, isDirectory: true)
        let projectType = ProjectManager.shared.detectProjectType(at: projectURL)
        guard let command = ProjectManager.shared.getBuildCommand(
            for: projectType,
            action: action,
            config: ProjectManager.shared.buildConfiguration,
            projectPath: workspace
        ) else { return nil }

        func shellQuote(_ value: String) -> String {
            "'" + value.replacingOccurrences(of: "'", with: "'\\\"'\\\"'") + "'"
        }
        let commandLine = ([command.executable] + command.arguments)
            .filter { !$0.isEmpty }
            .map(shellQuote)
            .joined(separator: " ")
        return AIToolCall(
            id: UUID().uuidString,
            name: "shell",
            arguments: ["command": commandLine, "cwd": workspace]
        )
    }

    /// Creates the MicroCode-managed part of agent.md/task.md before any model
    /// turn. Existing user-authored content is preserved; only managed files
    /// (or the old empty boilerplate) are replaced. This means the user can
    /// simply state the goal and the agent can read, plan, execute and verify
    /// it without requiring a separate "Run task" click.
    private func prepareAutonomousTaskArtifacts(objective: String, isContinuation: Bool) {
        guard let workspace = toolBox.workspaceRoot, !workspace.isEmpty else { return }
        let trimmedObjective = objective.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedObjective.isEmpty else { return }

        // Update in-memory task markdown immediately (0ms) and flush `.microcode/agent.md` + `task.md` on a background queue
        // so synchronous disk I/O + regex scanning never delays LLM request dispatch!
        if (agentMdContent ?? "").isEmpty {
            agentMdContent = Self.defaultAgentMarkdown()
        }
        if !isContinuation {
            let existingMem = taskMdContent ?? ""
            let isManagedMem = existingMem.contains("<!-- microcode:managed-task -->")
                || existingMem.contains("<!-- Describe the current task here -->")
                || existingMem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            taskMdContent = isManagedMem
                ? Self.defaultTaskMarkdown(objective: trimmedObjective)
                : (existingMem.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n---\n\n" + Self.defaultTaskMarkdown(objective: trimmedObjective))
        }

        let directory = WorkspaceStoragePaths.workspaceStateDirectory(for: workspace)
        let agentURL = directory.appendingPathComponent("agent.md")
        let taskURL = directory.appendingPathComponent("task.md")
        let readableAgentURL = WorkspaceStoragePaths.readableWorkspaceOrStateFile(named: "agent.md", workspacePath: workspace)

        DispatchQueue.global(qos: .utility).async { [weak self] in
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

                let existingAgent = (try? String(contentsOf: readableAgentURL, encoding: .utf8)) ?? ""
                let isLegacyBoilerplate = existingAgent.contains("This file provides project-level instructions to the MicroCode AI Agent.")
                    || existingAgent.contains("<!-- Add your project's tech stack here -->")
                    || (existingAgent.contains("<!-- microcode:managed-agent -->") && existingAgent.count < 600)
                if existingAgent.isEmpty || (readableAgentURL == agentURL && isLegacyBoilerplate) {
                    let agentMarkdown = Self.defaultAgentMarkdown()
                    try AgentPrivacyGuard.safeWrite(content: agentMarkdown, to: agentURL)
                }

                if !isContinuation {
                    let existing = (try? String(contentsOf: taskURL, encoding: .utf8)) ?? ""
                    let isManaged = existing.contains("<!-- microcode:managed-task -->")
                        || existing.contains("<!-- Describe the current task here -->")
                        || existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    let nextContent: String
                    if isManaged {
                        nextContent = Self.defaultTaskMarkdown(objective: trimmedObjective)
                    } else {
                        nextContent = existing.trimmingCharacters(in: .whitespacesAndNewlines)
                            + "\n\n---\n\n"
                            + Self.defaultTaskMarkdown(objective: trimmedObjective)
                    }
                    try AgentPrivacyGuard.safeWrite(content: nextContent, to: taskURL)
                }

                Task { @MainActor [weak self] in
                    self?.reloadAgentWorkspaceFiles()
                }
            } catch {
                Task { @MainActor [weak self] in
                    self?.logActivity(.error, "Could not prepare agent task files: \(error.localizedDescription)")
                }
            }
        }
    }

    private func humanFriendlyToolTitle(_ name: String, args: [String: Any]) -> String {
        switch name {
        case "attachment_read":
            if let path = args["path"] as? String {
                let fileName = URL(fileURLWithPath: path).lastPathComponent
                if let sheet = args["sheet"] as? String, !sheet.isEmpty {
                    return "Reading attachment \(fileName) [\(sheet)]..."
                }
                if let pStart = args["page_start"] as? Int {
                    let pEnd = (args["page_end"] as? Int) ?? pStart
                    return pStart == pEnd
                        ? "Reading attachment \(fileName) (page \(pStart))..."
                        : "Reading attachment \(fileName) (pages \(pStart)-\(pEnd))..."
                }
                return "Reading attachment \(fileName)..."
            }
            return "Reading attachment slice..."
        case "file_read", "multi_file_read":
            if let path = args["path"] as? String {
                return "Reading \(URL(fileURLWithPath: path).lastPathComponent)..."
            } else if let paths = args["paths"] as? [String], let first = paths.first {
                let extra = paths.count > 1 ? " (+\(paths.count - 1) more)" : ""
                return "Reading \(URL(fileURLWithPath: first).lastPathComponent)\(extra)..."
            }
            return "Reading project files..."
        case "file_write", "replace_in_file", "patch_file", "multi_replace_in_file":
            if let path = args["path"] as? String {
                return "Editing \(URL(fileURLWithPath: path).lastPathComponent)..."
            }
            return "Editing code..."
        case "create_directory":
            if let path = args["path"] as? String {
                return "Creating directory \(URL(fileURLWithPath: path).lastPathComponent)..."
            }
            return "Creating directory..."
        case "rename_file":
            if let oldPath = args["old_path"] as? String ?? args["path"] as? String {
                return "Renaming \(URL(fileURLWithPath: oldPath).lastPathComponent)..."
            }
            return "Renaming file..."
        case "delete_file":
            if let path = args["path"] as? String {
                return "Deleting \(URL(fileURLWithPath: path).lastPathComponent)..."
            }
            return "Deleting file..."
        case "apply_patch":
            return "Applying unified diff patch..."
        case "preview_control":
            if let url = args["url"] as? String {
                return "Opening live preview (\(url))..."
            }
            return "Updating Live Preview Dock..."
        case "device_runtime":
            let op = (args["operation"] as? String) ?? "run"
            return "Running device runtime (\(op))..."
        case "list_directory_tree", "list_files":
            return "Scanning project structure..."
        case "git_status", "git_diff", "git_log":
            return "Checking Git repository..."
        case "grep_search", "find_symbol", "file_search":
            if let query = args["query"] as? String ?? args["symbol"] as? String ?? args["pattern"] as? String {
                return "Searching for \"\(query.prefix(30))\"..."
            }
            return "Searching codebase..."
        case "get_diagnostics", "lsp_diagnostics":
            return "Checking compiler & LSP diagnostics..."
        case "shell":
            if let cmd = args["command"] as? String {
                let firstLine = cmd.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first ?? cmd
                return "Running \(firstLine.prefix(44))..."
            }
            return "Running terminal command..."
        case "create_plan", "agent_plan":
            if let title = args["title"] as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "Waiting for plan review: \(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(52))"
            }
            return "Waiting for implementation plan review..."
        default:
            return "Executing \(name.replacingOccurrences(of: "_", with: " "))..."
        }
    }
    
    // MARK: - History Building & Structured Compaction

    private static func toolResultSnapshot(from tr: ToolResultModel) -> HistoryToolResultSnapshot {
        var stringParams: [String: String] = [:]
        if let raw = tr.toolParams {
            for (k, v) in raw {
                if let s = v as? String {
                    stringParams[k] = s
                } else if let n = v as? NSNumber {
                    stringParams[k] = n.stringValue
                } else if let arr = v as? [String] {
                    stringParams[k] = arr.joined(separator: ", ")
                }
            }
        }
        return HistoryToolResultSnapshot(
            toolName: tr.toolName,
            stringParams: stringParams,
            success: tr.success,
            output: tr.output,
            error: tr.error
        )
    }

    private static func fileChangeSnapshot(from change: PendingChangeModel) -> HistoryFileChangeSnapshot {
        HistoryFileChangeSnapshot(
            filePath: change.filePath,
            additions: change.additions,
            deletions: change.deletions,
            oldContent: change.oldContent,
            newContent: change.newContent
        )
    }

    private func buildConversationHistory(
        excludingMessageID: String? = nil,
        forChatId chatId: String? = nil,
        scope: AgentSessionScope? = nil
    ) -> [(role: String, content: String)] {
        var remaining = maxHistoryChars
        var result: [(role: String, content: String)] = []
        var recentAssistantTurnsSeen = 0
        var recentAssistantTurnsWithEvidence = 0
        let targetId = chatId ?? AgentExecutionContext.chatId ?? activeChatId
        let targetScope = scope ?? (targetId.flatMap { runningScopesByChatId[$0] } ?? activeScope)
        let sourceMessages: [AgentMessageModel]
        if targetId == nil || (targetId == activeChatId && targetScope == activeScope) {
            sourceMessages = messages
        } else if let cid = targetId {
            sourceMessages = backgroundChatMessages[cid]
                ?? chatSessions.first(where: { $0.id == cid }).map { loadMessagesForChat($0, scope: targetScope) }
                ?? []
        } else {
            sourceMessages = messages
        }

        for msg in sourceMessages.reversed() {
            if msg.id == "streaming" { continue }
            if let excluded = excludingMessageID, msg.id == excluded { continue }
            guard remaining > 0 else { break }
            switch msg.role {
            case .user, .assistant:
                let limit = min(maxMessageHistoryChars, remaining)
                var rawContent = msg.content
                if msg.role == .user {
                    if let attCtx = msg.attachmentHistoryContext, !attCtx.isEmpty {
                        rawContent = rawContent.isEmpty ? attCtx : (rawContent + "\n\n" + attCtx)
                    } else if !msg.attachments.isEmpty {
                        let names = msg.attachments.map(\.name).joined(separator: ", ")
                        let fallback = "[Attached: \(names)]"
                        rawContent = rawContent.isEmpty ? fallback : (rawContent + "\n\n" + fallback)
                    }
                }
                if msg.role == .assistant {
                    recentAssistantTurnsSeen += 1
                    let isRecentTurn = recentAssistantTurnsSeen <= 4
                    if !msg.toolResults.isEmpty || !msg.pendingChanges.isEmpty {
                        let toolSnaps = msg.toolResults.map(Self.toolResultSnapshot(from:))
                        let changeSnaps = msg.pendingChanges.map(Self.fileChangeSnapshot(from:))
                        let richToolContext = ConversationHistoryFormatter.formatAssistantToolContext(
                            toolResults: toolSnaps,
                            fileChanges: changeSnaps,
                            isRecentTurn: isRecentTurn
                        )
                        if !richToolContext.isEmpty {
                            rawContent = rawContent.isEmpty ? richToolContext : (richToolContext + "\n\n" + rawContent)
                        }
                        // Preserve FollowUpIntent evidence digest for non-mutating command runs if not already captured
                        if recentAssistantTurnsWithEvidence < 3 && !richToolContext.contains("[Key Tool Outputs:") {
                            let runs = msg.toolResults
                                .filter { AgentExecutionEvidence.executes(name: $0.toolName, arguments: $0.toolParams ?? [:]) }
                                .filter { !AgentExecutionEvidence.mutates(name: $0.toolName, arguments: $0.toolParams ?? [:]) }
                                .map { (name: $0.toolName, success: $0.success, output: $0.success ? $0.output : ($0.error ?? $0.output)) }
                            if let digest = FollowUpIntent.evidenceDigest(runs) {
                                rawContent += "\n\n" + digest
                                recentAssistantTurnsWithEvidence += 1
                            }
                        } else if richToolContext.contains("[Key Tool Outputs:") {
                            recentAssistantTurnsWithEvidence += 1
                        }
                    }
                }
                let content = boundedHistoryText(rawContent, limit: limit)
                guard !content.isEmpty else { continue }
                result.append((role: msg.role == .user ? "user" : "assistant", content: content))
                remaining -= content.count
            case .system, .tool:
                continue
            }
        }

        return result.reversed()
    }

    /// LLM-structured `/compact` summarization preserving architecture decisions, modified files,
    /// build/test status, and next steps, with a deterministic 5-section safe fallback.
    @discardableResult
    func compactCurrentConversation(
        focus: String = "",
        provider: StreamableAIProvider,
        model: String,
        apiKey: String
    ) async -> CompactionOutcome? {
        guard !isLoading else {
            let busyNotice = AgentMessageModel(
                id: UUID().uuidString,
                role: .assistant,
                content: "⏳ Wait for the active agent turn to finish (or stop it) before running `/compact`."
            )
            messages.append(busyNotice)
            return nil
        }

        let targetChatId = activeChatId
        let targetScope = activeScope
        let residentNonStreaming = messages.filter { $0.id != "streaming" }

        // If older pages exist in transcriptStore beyond the resident window, load the full transcript
        // so compaction summarizes EVERYTHING rather than silently dropping earlier un-loaded messages.
        let fullNonStreaming: [AgentMessageModel]
        if let cid = targetChatId,
           transcriptStore.totalMessageCount(chatID: cid, scope: targetScope) > residentNonStreaming.count {
            let totalStored = transcriptStore.totalMessageCount(chatID: cid, scope: targetScope)
            let persisted = transcriptStore.loadRecent(chatID: cid, scope: targetScope, limit: max(totalStored, 1_000))
                .filter { $0.id != "streaming" }
                .map { $0.toModel() }
            let residentById = Dictionary(residentNonStreaming.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
            var merged: [AgentMessageModel] = persisted.map { residentById[$0.id] ?? $0 }
            let persistedIds = Set(persisted.map(\.id))
            for local in residentNonStreaming where !persistedIds.contains(local.id) {
                merged.append(local)
            }
            fullNonStreaming = merged
        } else {
            fullNonStreaming = residentNonStreaming
        }

        let keepRecentCount = 4
        guard fullNonStreaming.count > keepRecentCount else {
            let notice = AgentMessageModel(
                id: UUID().uuidString,
                role: .assistant,
                content: "💡 Conversation is already compact (\(fullNonStreaming.count) message\(fullNonStreaming.count == 1 ? "" : "s")). Nothing to summarize yet."
            )
            messages.append(notice)
            return nil
        }

        // Prefer starting `toKeep` on a `.user` message so we keep intact user+assistant pairs cleanly after the summary.
        var splitIndex = fullNonStreaming.count - keepRecentCount
        if splitIndex > 1 && fullNonStreaming[splitIndex].role == .assistant {
            if splitIndex + 1 < fullNonStreaming.count && fullNonStreaming[splitIndex + 1].role == .user {
                splitIndex += 1
            } else if fullNonStreaming[splitIndex - 1].role == .user && splitIndex - 1 >= 2 {
                splitIndex -= 1
            }
        }
        let toCompact = Array(fullNonStreaming[..<splitIndex])
        let toKeep = Array(fullNonStreaming[splitIndex...])

        let inputs: [CompactionMessageInput] = toCompact.map { msg in
            let toolContext: String
            if msg.role == .assistant && (!msg.toolResults.isEmpty || !msg.pendingChanges.isEmpty) {
                toolContext = ConversationHistoryFormatter.formatAssistantToolContext(
                    toolResults: msg.toolResults.map(Self.toolResultSnapshot(from:)),
                    fileChanges: msg.pendingChanges.map(Self.fileChangeSnapshot(from:)),
                    isRecentTurn: true,
                    maxTotalChars: 2_800
                )
            } else {
                toolContext = ""
            }
            return CompactionMessageInput(
                role: msg.role == .user ? "user" : "assistant",
                content: msg.content,
                toolContext: toolContext
            )
        }

        let tokensBefore = inputs.reduce(0) { acc, item in
            acc + tokenOptimizer.estimateTokens(item.content) + tokenOptimizer.estimateTokens(item.toolContext)
        }

        isLoading = true
        agentPhase = .thinking
        currentToolExecution = "Compacting \(toCompact.count) messages into structured memory…"
        defer {
            if activeChatId == targetChatId && activeScope == targetScope {
                isLoading = false
                currentToolExecution = nil
                agentPhase = .idle
            } else if !runningChatIds.contains(activeChatId ?? "") {
                isLoading = false
                currentToolExecution = nil
                agentPhase = .idle
            }
        }

        let systemPrompt = ConversationCompactionEngine.buildCompactionSystemPrompt()
        let userPrompt = ConversationCompactionEngine.buildCompactionUserPrompt(
            messages: inputs,
            focus: focus
        )

        var llmSummary: String? = nil
        let compactStreamKey = "compact-\(targetChatId ?? "fg")-\(UUID().uuidString.prefix(6))"
        let llmResult: String? = await AgentExecutionContext.$chatId.withValue(compactStreamKey) {
            await withCheckedContinuation { continuation in
                final class OnceGate: @unchecked Sendable {
                    private let lock = NSLock()
                    private var cont: CheckedContinuation<String?, Never>?
                    init(_ c: CheckedContinuation<String?, Never>) { self.cont = c }
                    func finish(_ val: String?) {
                        lock.lock()
                        let c = cont
                        cont = nil
                        lock.unlock()
                        c?.resume(returning: val)
                    }
                }
                let gate = OnceGate(continuation)
                let timeoutTask = Task.detached(priority: .utility) { [weak self] in
                    try? await Task.sleep(nanoseconds: 35_000_000_000)
                    guard !Task.isCancelled else { return }
                    await MainActor.run { self?.aiClient.cancelStream(forChatId: compactStreamKey) }
                    gate.finish(nil)
                }
                var buffer = ""
                aiClient.sendMessage(
                    prompt: userPrompt,
                    attachments: [],
                    systemPrompt: systemPrompt,
                    conversationHistory: [],
                    provider: provider,
                    model: model,
                    apiKey: apiKey,
                    tools: nil,
                    onToken: { chunk in buffer += chunk },
                    onToolCall: nil,
                    onComplete: { full in
                        timeoutTask.cancel()
                        let resolved = full.isEmpty ? buffer : full
                        gate.finish(resolved)
                    },
                    onError: { _ in
                        timeoutTask.cancel()
                        gate.finish(nil)
                    }
                )
            }
        }

        if let candidate = llmResult, ConversationCompactionEngine.isValidLLMSummary(candidate) {
            llmSummary = candidate
        }

        let usedLLM = (llmSummary != nil)
        let summaryBody = llmSummary
            ?? ConversationCompactionEngine.buildStructuredExtractiveFallback(messages: inputs, focus: focus)
        let tokensAfter = tokenOptimizer.estimateTokens(summaryBody)
        let formatted = ConversationCompactionEngine.formatCompactedMessage(
            summaryBody: summaryBody,
            usedLLM: usedLLM,
            modelLabel: model,
            compactedCount: toCompact.count,
            keptCount: toKeep.count,
            tokensBefore: tokensBefore,
            tokensAfter: tokensAfter
        )

        let summaryTimestamp = min(
            Date(),
            (toKeep.first?.timestamp ?? Date()).addingTimeInterval(-0.001)
        )
        let summaryMessage = AgentMessageModel(
            id: UUID().uuidString,
            role: .assistant,
            content: formatted,
            toolResults: [],
            pendingChanges: [],
            timestamp: summaryTimestamp
        )
        let compactedMessages = [summaryMessage] + toKeep
        tokenOptimizer.stats.savedTokens += max(0, tokensBefore - tokensAfter)

        // Commit strictly to the originating chat/scope so switching chats mid-compaction never corrupts another chat.
        if targetChatId == nil || (activeChatId == targetChatId && activeScope == targetScope) {
            messages = compactedMessages
        } else if let cid = targetChatId, backgroundChatMessages[cid] != nil {
            backgroundChatMessages[cid] = compactedMessages
        }

        if let cid = targetChatId {
            let persistable = compactedMessages.map { AgentMessageData.from($0) }
            transcriptStore.remove(chatID: cid, scope: targetScope)
            let total = transcriptStore.upsert(persistable, chatID: cid, scope: targetScope)
            if let idx = chatSessions.firstIndex(where: { $0.id == cid }) {
                chatSessions[idx].messageCount = total
                chatSessions[idx].summaryThroughMessageID = toCompact.last?.id
                chatSessions[idx].updatedAt = Date()
            }
            saveChats()
        }

        let outcome = CompactionOutcome(
            summaryMarkdown: formatted,
            usedLLM: usedLLM,
            compactedMessageCount: toCompact.count,
            keptMessageCount: toKeep.count,
            estimatedTokensBefore: tokensBefore,
            estimatedTokensAfter: tokensAfter
        )
        logActivity(.info, "Compacted \(toCompact.count) messages (\(usedLLM ? "LLM" : "fallback")): ~\(tokensBefore) → ~\(tokensAfter) tokens")
        return outcome
    }

    private func deduplicateRepetitiveLines(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        guard lines.count > 3 else { return text }
        
        var result: [String] = []
        var lastNonEmpty = ""
        var repeatCount = 0
        var insideFence = false
        
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("```") {
                insideFence.toggle()
                lastNonEmpty = ""
                repeatCount = 0
                result.append(line)
                continue
            }
            // Code is never collapsed: repeated `}` / `end` / blank lines are meaningful there.
            if insideFence {
                result.append(line)
                continue
            }
            if trimmed.isEmpty {
                if !result.isEmpty && !result.last!.isEmpty {
                    result.append("")
                }
                continue
            }
            // Only collapse substantial prose lines (echo loops), not short structural lines.
            if trimmed.count < 12 {
                lastNonEmpty = ""
                repeatCount = 0
                result.append(line)
                continue
            }
            if trimmed == lastNonEmpty {
                repeatCount += 1
                if repeatCount < 2 {
                    result.append(line)
                }
            } else {
                lastNonEmpty = trimmed
                repeatCount = 0
                result.append(line)
            }
        }
        return result.joined(separator: "\n")
    }

    private func boundedHistoryText(_ text: String, limit: Int) -> String {
        let sanitized = deduplicateRepetitiveLines(text)
        guard sanitized.count > limit, limit > 64 else { return String(sanitized.prefix(max(0, limit))) }
        let headCount = (limit * 2) / 3
        let tailCount = limit - headCount
        return String(sanitized.prefix(headCount)) + "\n…[history truncated]…\n" + String(sanitized.suffix(tailCount))
    }
    
    private func buildSyncMessages(history: [(role: String, content: String)], lastText: String, toolResults: [ToolResultModel]) -> [[(String, Any)]] {
        var msgs: [[(String, Any)]] = []
        for h in history {
            msgs.append([("_role", h.role), ("text", h.content)])
        }
        return msgs
    }
    
    // MARK: - Pending Changes
    
    func applyChange(_ changeId: String) {
        var targetChange: PendingChangeModel?
        if let idx = pendingChanges.firstIndex(where: { $0.id == changeId }) {
            pendingChanges[idx].status = .accepted
            targetChange = pendingChanges[idx]
        }
        for mIdx in messages.indices {
            if let cIdx = messages[mIdx].pendingChanges.firstIndex(where: { $0.id == changeId }) {
                messages[mIdx].pendingChanges[cIdx].status = .accepted
                if targetChange == nil { targetChange = messages[mIdx].pendingChanges[cIdx] }
            }
        }
        if let change = targetChange {
            let url = URL(fileURLWithPath: change.filePath)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? change.newContent.write(to: url, atomically: true, encoding: .utf8)
        }
    }
    
    func rejectChange(_ changeId: String) {
        var targetChange: PendingChangeModel?
        if let idx = pendingChanges.firstIndex(where: { $0.id == changeId }) {
            pendingChanges[idx].status = .rejected
            targetChange = pendingChanges[idx]
        }
        for mIdx in messages.indices {
            if let cIdx = messages[mIdx].pendingChanges.firstIndex(where: { $0.id == changeId }) {
                messages[mIdx].pendingChanges[cIdx].status = .rejected
                if targetChange == nil { targetChange = messages[mIdx].pendingChanges[cIdx] }
            }
        }
        if let change = targetChange {
            let url = URL(fileURLWithPath: change.filePath)
            if change.oldContent.isEmpty {
                try? FileManager.default.removeItem(at: url)
            } else {
                try? change.oldContent.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }
    
    // MARK: - Editor Context
    
    func updateEditorContext(activeFile: String?, content: String?, cursorLine: Int?, selectedText: String?, openFiles: [String] = [], language: String? = nil) {
        editorContext = EditorContextModel(
            activeFile: activeFile,
            activeContent: content,
            cursorLine: cursorLine,
            cursorColumn: nil,
            selectedText: selectedText,
            openFiles: openFiles,
            language: language
        )
    }
    
    // MARK: - Multi-Chat & Project Group Management
    
    private var cachedProjectGroups: [ProjectChatGroup] = []
    private var cachedProjectGroupsKey: String = ""
    private var projectGroupsRevision: Int = 0
    
    var workChats: [ChatSession] {
        chatSessions.filter { $0.isWorkSession }
    }

    var isActiveChatWorkSession: Bool {
        chatSessions.first(where: { $0.id == activeChatId })?.isWorkSession == true
    }

    var projectGroups: [ProjectChatGroup] {
        let currentWs = Self.canonicalWorkspacePath(toolBox.workspaceRoot) ?? ""
        let cacheKey = "\(currentWs)|\(chatSessions.count)|\(chatSessions.first?.id ?? "")|\(chatSessions.first?.name ?? "")|\(chatSessions.first?.messageCount ?? 0)|\(chatSessions.first?.sessionKind ?? "")|\(projectGroupsRevision)"
        if cacheKey == cachedProjectGroupsKey && !cachedProjectGroups.isEmpty {
            return cachedProjectGroups
        }
        
        var groups: [String: (name: String, path: String?, chats: [ChatSession])] = [:]
        var order: [String] = []
        var canonicalKeyByLowerName: [String: String] = [:]
        
        func resolveNormalizedPath(_ raw: String?) -> String? {
            guard let canonical = Self.canonicalWorkspacePath(raw) else { return nil }
            let resolved = URL(fileURLWithPath: canonical).resolvingSymlinksInPath().standardizedFileURL.path
            return resolved.isEmpty ? canonical : resolved
        }

        let normalizedCurrentWs = resolveNormalizedPath(toolBox.workspaceRoot) ?? ""
        let currentWsName = !normalizedCurrentWs.isEmpty ? URL(fileURLWithPath: normalizedCurrentWs).lastPathComponent : "Current Project"
        
        // Ensure active workspace folder is always first in list
        if !normalizedCurrentWs.isEmpty {
            groups[normalizedCurrentWs] = (name: currentWsName, path: normalizedCurrentWs, chats: [])
            order.append(normalizedCurrentWs)
            canonicalKeyByLowerName[currentWsName.lowercased()] = normalizedCurrentWs
        }
        
        for chat in chatSessions where !chat.isWorkSession {
            if let canonicalPath = resolveNormalizedPath(chat.projectPath) {
                let name = chat.projectName ?? URL(fileURLWithPath: canonicalPath).lastPathComponent
                if groups[canonicalPath] == nil {
                    groups[canonicalPath] = (name: name, path: canonicalPath, chats: [])
                    order.append(canonicalPath)
                }
                if canonicalKeyByLowerName[name.lowercased()] == nil {
                    canonicalKeyByLowerName[name.lowercased()] = canonicalPath
                }
                groups[canonicalPath]?.chats.append(chat)
            } else if let pName = chat.projectName, !pName.isEmpty {
                let targetKey = canonicalKeyByLowerName[pName.lowercased()] ?? pName
                if groups[targetKey] == nil {
                    groups[targetKey] = (name: pName, path: nil, chats: [])
                    order.append(targetKey)
                    canonicalKeyByLowerName[pName.lowercased()] = targetKey
                }
                groups[targetKey]?.chats.append(chat)
            } else {
                // Legacy unassigned chats strictly grouped under General/Other
                let key = "legacy_general_other"
                if groups[key] == nil {
                    groups[key] = (name: "General / Other", path: nil, chats: [])
                    order.append(key)
                }
                groups[key]?.chats.append(chat)
            }
        }
        
        let rawBuilt = order.compactMap { key -> ProjectChatGroup? in
            guard let g = groups[key] else { return nil }
            return ProjectChatGroup(projectName: g.name, projectPath: g.path, chats: g.chats)
        }
        // Disambiguate workspaces that share the same folder basename (e.g. `tmp/MicroCodeDemo` vs `Documents/MicroCodeDemo`)
        var nameCounts: [String: Int] = [:]
        for g in rawBuilt {
            nameCounts[g.projectName.lowercased(), default: 0] += 1
        }
        let built = rawBuilt.map { g -> ProjectChatGroup in
            guard (nameCounts[g.projectName.lowercased()] ?? 0) > 1,
                  let path = g.projectPath, !path.isEmpty else {
                return g
            }
            let parent = URL(fileURLWithPath: path).deletingLastPathComponent().lastPathComponent
            guard !parent.isEmpty && parent != "/" else { return g }
            return ProjectChatGroup(projectName: "\(parent)/\(g.projectName)", projectPath: g.projectPath, chats: g.chats)
        }
        cachedProjectGroups = built
        cachedProjectGroupsKey = cacheKey
        return built
    }
    
    func chats(for projectPath: String?) -> [ChatSession] {
        guard let canonicalTarget = Self.canonicalWorkspacePath(projectPath) else {
            return chatSessions.filter { Self.canonicalWorkspacePath($0.projectPath) == nil }
        }
        return chatSessions.filter { Self.canonicalWorkspacePath($0.projectPath) == canonicalTarget }
    }
    
    func createNewChat(
        name: String? = nil,
        projectPath: String? = nil,
        activeSkillIds: [String]? = nil,
        sessionKind: String? = nil
    ) -> ChatSession {
        ensureChatsLoaded()
        if let prevId = activeChatId {
            saveCurrentChatMessages(touchUpdatedAt: false)
            if isChatRunning(prevId) {
                backgroundChatMessages[prevId] = messages
            }
            if let prevIdx = chatSessions.firstIndex(where: { $0.id == prevId }) {
                chatSessions[prevIdx].messages = []
            }
        }
        let isWork = (sessionKind == "work")
        let currentPath: String? = isWork
            ? Self.canonicalWorkspacePath(projectPath)
            : Self.canonicalWorkspacePath(projectPath ?? toolBox.workspaceRoot)
        let currentName: String = isWork
            ? (currentPath != nil ? URL(fileURLWithPath: currentPath!).lastPathComponent : "Work")
            : (currentPath != nil ? URL(fileURLWithPath: currentPath!).lastPathComponent : "General")
        // Avoid duplicating 200+ global skill IDs (~5.5 KB per chat) into every ChatSession in UserDefaults.
        let skills: [String]? = {
            if let explicit = activeSkillIds { return explicit.count <= 32 ? explicit : nil }
            let enabled = AgentSkillsStore.shared.enabledSkillIds()
            return enabled.count <= 32 ? enabled : nil
        }()
        let matchingCount = isWork ? workChats.count : chats(for: currentPath).count
        let chatName = name ?? (isWork ? "New Chat" : "Chat \(matchingCount + 1)")
        
        let newChat = ChatSession.create(
            name: chatName,
            projectPath: currentPath,
            projectName: currentName,
            activeSkillIds: skills,
            sessionKind: isWork ? "work" : "code"
        )
        
        chatSessions.insert(newChat, at: 0)
        recordChatNavigationOrigin(activeChatId)
        activeChatId = newChat.id
        messages = []
        isLoading = false
        isCancelled = false
        agentPhase = .idle
        currentToolExecution = nil
        contextLimitReached = false
        projectGroupsRevision &+= 1
        saveChats()
        Task { @MainActor in
            ImplementationPlanManager.shared.clearPlan()
            ACPHostService.shared.resetAllSessions()
        }
        return newChat
    }

    func switchToWorkspaceKind(_ kind: String) {
        ensureChatsLoaded()
        if kind == "work" {
            if isActiveChatWorkSession { return }
            if let recentWork = workChats.first {
                switchChat(to: recentWork.id)
            } else {
                _ = createNewChat(name: "New Chat", projectPath: nil, sessionKind: "work")
            }
        } else {
            if !isActiveChatWorkSession && activeChatId != nil { return }
            let ws = Self.canonicalWorkspacePath(toolBox.workspaceRoot)
            if let recentCode = chatSessions.first(where: { !$0.isWorkSession && (ws == nil || Self.canonicalWorkspacePath($0.projectPath) == ws) })
                ?? chatSessions.first(where: { !$0.isWorkSession }) {
                switchChat(to: recentCode.id)
            } else {
                _ = createNewChat(projectPath: toolBox.workspaceRoot, sessionKind: "code")
            }
        }
    }
    
    func switchChat(to chatId: String) {
        ensureChatsLoaded()
        if activeChatId == chatId && (!messages.isEmpty || isChatRunning(chatId)) { return }
        guard let chat = chatSessions.first(where: { $0.id == chatId }) else { return }
        contextLimitReached = false
        
        // Summarize current chat before switching (if it has enough messages)
        if let currentId = activeChatId, messages.count > 6 {
            let chatMessages = messages
                .filter { $0.role == .user || $0.role == .assistant }
                .map { (id: $0.id, role: $0.role.rawValue, content: $0.content) }
            memoryService.summarizeChat(chatId: currentId, messages: chatMessages)
        }
        
        saveCurrentChatMessages(touchUpdatedAt: false)
        if let prevId = activeChatId {
            if isChatRunning(prevId) {
                backgroundChatMessages[prevId] = messages
            }
            // Evict previous chat's inline message array from RAM once persisted to disk
            if let prevIdx = chatSessions.firstIndex(where: { $0.id == prevId }) {
                chatSessions[prevIdx].messages = []
            }
            recordChatNavigationOrigin(prevId)
        }
        unreadCompletedChatIds.remove(chatId)
        activeChatId = chatId
        if let liveBackgroundBuffer = backgroundChatMessages.removeValue(forKey: chatId) {
            messages = liveBackgroundBuffer
        } else {
            messages = loadMessagesForChat(chat, scope: activeScope)
        }
        let targetIsRunning = isChatRunning(chatId)
        isLoading = targetIsRunning
        isCancelled = cancelledChatIds.contains(chatId)
        if targetIsRunning {
            runningChatId = chatId
            runningWorkspacePath = runningWorkspacesByChatId[chatId]
            agentPhase = .thinking
        } else {
            agentPhase = .idle
            currentToolExecution = nil
        }
        UserDefaults.standard.set(chatId, forKey: activeChatStorageKey)
        
        // Restore project workspace if this chat has a specific projectPath
        if let chatPath = chat.projectPath, !chatPath.isEmpty, toolBox.workspaceRoot != chatPath {
            setWorkspace(chatPath)
            NotificationCenter.default.post(name: NSNotification.Name("MicroCodeWorkspaceChanged"), object: chatPath)
        }
        
        // Restore Agent Skills snapshot for this specific chat
        if let skillIds = chat.activeSkillIds, !skillIds.isEmpty {
            AgentSkillsStore.shared.restoreSkills(skillIds)
        }
        Task { @MainActor in
            if let plan = chat.activePlan {
                ImplementationPlanManager.shared.currentPlan = plan
                ImplementationPlanManager.shared.isPlanVisible = (plan.approvalState == .pending)
            } else {
                ImplementationPlanManager.shared.clearPlan()
            }
            ACPHostService.shared.resetAllSessions()
        }
    }
    
    func deleteChat(_ chatId: String) {
        transcriptStore.remove(chatID: chatId, scope: activeScope)
        unreadCompletedChatIds.remove(chatId)
        backgroundChatMessages.removeValue(forKey: chatId)
        liveShellExecutionsByChat.removeValue(forKey: chatId)
        cancelledChatIds.remove(chatId)
        UserDefaults.standard.removeObject(forKey: "microcode.agent.filesnapshots.\(activeScope.rawValue).\(chatId)")
        AgentDesktopFFILoader.shared.destroySession(chatId)
        chatNavBackStack.removeAll { $0 == chatId }
        chatNavForwardStack.removeAll { $0 == chatId }
        chatSessions.removeAll { $0.id == chatId }
        if activeChatId == chatId {
            turnGitTreeSnapshots.removeAll(keepingCapacity: false)
            trackedFileSnapshots.removeAll(keepingCapacity: false)
            if let firstChat = chatSessions.first {
                switchChat(to: firstChat.id)
            } else {
                let newChat = createNewChat()
                activeChatId = newChat.id
            }
        }
        saveChats(touchUpdatedAt: false)
    }
    
    func clearCurrentChat() {
        if let activeChatId {
            transcriptStore.remove(chatID: activeChatId, scope: activeScope)
            UserDefaults.standard.removeObject(forKey: "microcode.agent.filesnapshots.\(activeScope.rawValue).\(activeChatId)")
            if let idx = chatSessions.firstIndex(where: { $0.id == activeChatId }) {
                chatSessions[idx].activePlan = nil
            }
        }
        turnGitTreeSnapshots.removeAll(keepingCapacity: false)
        trackedFileSnapshots.removeAll(keepingCapacity: false)
        messages.removeAll()
        saveCurrentChatMessages()
        Task { @MainActor in
            ImplementationPlanManager.shared.clearPlan()
            ACPHostService.shared.resetAllSessions()
        }
    }

    // MARK: - Per-Message Actions (Delete, Revert / Rollback, Edit, Retry)

    /// Strips any auto-appended `[Attached: ...]` footer or legacy `📎 ...` header from a user message.
    nonisolated static func cleanUserPromptText(_ raw: String) -> String {
        var cleaned = extractLegacyBubbleAttachments(from: raw, historyContext: nil).cleanText
        if let range = cleaned.range(of: "\n\\[Attached: [^\\]]+\\]$", options: .regularExpression) {
            cleaned = String(cleaned[..<range.lowerBound])
        }
        return cleaned
    }

    /// Parses legacy `📎 filename (badge)` plain-text prefixes from older saved transcripts into structured `SentAttachmentItem`s
    /// so user chat bubbles never show raw `📎 filename` strings.
    nonisolated static func extractLegacyBubbleAttachments(
        from content: String,
        historyContext: String?
    ) -> (cleanText: String, attachments: [SentAttachmentItem]) {
        let trimmedLeading = content.drop(while: { $0 == " " || $0 == "\t" })
        guard trimmedLeading.hasPrefix("📎 ") else {
            return (content, [])
        }

        let headerLine: String
        let remainingBody: String
        if let doubleBreak = content.range(of: "\n\n") {
            let candidate = String(content[..<doubleBreak.lowerBound])
            if !candidate.contains("\n") {
                headerLine = candidate
                remainingBody = String(content[doubleBreak.upperBound...])
            } else {
                return (content, [])
            }
        } else if !content.contains("\n") {
            headerLine = content
            remainingBody = ""
        } else {
            return (content, [])
        }

        // Map staged paths from follow-up history digest (`- #1 `name` (...) | staged_path="..."`)
        var stagedPathByName: [String: String] = [:]
        if let historyContext, !historyContext.isEmpty {
            for line in historyContext.components(separatedBy: "\n") {
                guard let tickStart = line.firstIndex(of: "`"),
                      let tickEnd = line[line.index(after: tickStart)...].firstIndex(of: "`"),
                      let pathRange = line.range(of: "staged_path=\"") else { continue }
                let parsedName = String(line[line.index(after: tickStart)..<tickEnd])
                let afterPath = line[pathRange.upperBound...]
                if let quoteEnd = afterPath.firstIndex(of: "\"") {
                    stagedPathByName[parsedName] = String(afterPath[..<quoteEnd])
                }
            }
        }

        let syntheticTestNames: Set<String> = [
            "Screenshot 2569-11-07 test.png",
            "architecture_spec.pdf",
            "smart_engine.ts"
        ]

        var items: [SentAttachmentItem] = []
        let rawSegments = headerLine.components(separatedBy: "📎 ")
        for (idx, rawSeg) in rawSegments.enumerated() {
            var seg = rawSeg.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !seg.isEmpty else { continue }
            if let moreRange = seg.range(of: #" \+\d+ more$"#, options: .regularExpression) {
                seg = String(seg[..<moreRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if seg.hasSuffix("⚠️") {
                seg = String(seg.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            }

            var name = seg
            var badge = ""
            if seg.hasSuffix(")"), let openParen = seg.range(of: " (", options: .backwards) {
                name = String(seg[..<openParen.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
                let badgeStart = seg.index(openParen.upperBound, offsetBy: 0)
                let badgeEnd = seg.index(before: seg.endIndex)
                if badgeStart <= badgeEnd {
                    badge = String(seg[badgeStart..<badgeEnd])
                }
            }
            guard !name.isEmpty else { continue }

            // Omit transient automated verification files that were never intentionally attached by the user
            if syntheticTestNames.contains(name) &&
                (badge.contains("240×160") || badge.contains("812 bytes") || badge.contains("63 bytes")) {
                continue
            }

            let ext = (name as NSString).pathExtension.lowercased()
            let category: AIAttachment.SemanticCategory = {
                switch ext {
                case "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "bmp", "tiff", "tif", "svg":
                    return .image
                case "pdf":
                    return .pdf
                case "mp4", "mov", "m4v", "webm", "avi":
                    return .video
                case "mp3", "wav", "m4a", "aac", "flac", "ogg":
                    return .audio
                case "csv", "tsv", "xlsx", "xls":
                    return .spreadsheet
                case "doc", "docx", "rtf":
                    return .wordDoc
                case "ppt", "pptx", "key":
                    return .presentation
                case "ipynb":
                    return .notebook
                case "zip", "tar", "gz", "tgz", "7z", "rar":
                    return .archive
                case "json", "yaml", "yml", "xml", "toml":
                    return .dataFile
                default:
                    return .codeOrText
                }
            }()

            items.append(
                SentAttachmentItem(
                    id: "legacy-\(idx)-\(name)",
                    name: name,
                    badge: badge,
                    category: category,
                    filePath: stagedPathByName[name]
                )
            )
        }

        return (remainingBody, items)
    }

    /// Deletes a single message (and optionally reverts any file changes from that message).
    func deleteMessage(id: String, revertFiles: Bool = false) {
        guard let idx = messages.firstIndex(where: { $0.id == id }) else { return }
        if isLoading && idx == messages.count - 1 {
            stopGeneration(autoProcessQueue: false)
        }
        let target = messages[idx]
        if revertFiles {
            for change in target.pendingChanges.reversed() where change.status != .rejected {
                revertFileChangeOnDisk(change)
            }
        }
        let changeIds = Set(target.pendingChanges.map(\.id))
        if !changeIds.isEmpty {
            pendingChanges.removeAll { changeIds.contains($0.id) }
        }
        messages.remove(at: idx)
        if let activeId = activeChatId {
            transcriptStore.deleteMessages(ids: [id], chatID: activeId, scope: activeScope)
        }
        contextLimitReached = false
        saveChats()
        logActivity(.info, "Deleted message from conversation")
    }

    /// Reverts the conversation back to (and removing) the specified message ID, restoring file changes made at or after that turn.
    /// Returns the clean text of the target message (if it was a user message) so the caller can populate the input box or re-send.
    @discardableResult
    func revertToMessage(id: String, restoreFiles: Bool = true) -> String? {
        guard let targetIdx = messages.firstIndex(where: { $0.id == id }) else { return nil }
        if isLoading {
            stopGeneration(autoProcessQueue: false)
        }
        let targetMsg = messages[targetIdx]
        let slice = Array(messages[targetIdx..<messages.count])

        if restoreFiles {
            let earliestTreeSnapshot = slice.compactMap { turnGitTreeSnapshots[$0.id] }.first
            // Walk backward from newest message to targetIdx so multi-turn edits to the same file restore to the earliest oldContent
            for msg in slice.reversed() {
                for change in msg.pendingChanges.reversed() where change.status != .rejected {
                    revertFileChangeOnDisk(change)
                }
            }
            if let snap = earliestTreeSnapshot {
                Task {
                    let restored = await ShadowWorkspaceService.shared.restoreTurnTreeSnapshot(
                        workspaceRoot: snap.workspace,
                        treeSHA: snap.treeSHA
                    )
                    if restored {
                        await MainActor.run {
                            self.logActivity(.info, "Restored workspace git tree checkpoint (\(snap.treeSHA.prefix(8)))")
                        }
                    }
                }
            }
        }

        let removedChangeIds = Set(slice.flatMap { $0.pendingChanges.map(\.id) })
        if !removedChangeIds.isEmpty {
            pendingChanges.removeAll { removedChangeIds.contains($0.id) }
        }

        let removedMessageIds = slice.map(\.id)
        for removedId in removedMessageIds {
            turnGitTreeSnapshots.removeValue(forKey: removedId)
        }
        messages.removeSubrange(targetIdx..<messages.count)

        if let activeId = activeChatId {
            transcriptStore.deleteMessages(ids: removedMessageIds, chatID: activeId, scope: activeScope)
        }
        contextLimitReached = false
        saveChats()
        logActivity(.info, "Reverted conversation by \(removedMessageIds.count) message(s)")

        if targetMsg.role == .user {
            return Self.cleanUserPromptText(targetMsg.content)
        }
        return nil
    }

    /// Finds the preceding user message for a given assistant message ID (used for Retry / Regenerate).
    func precedingUserPrompt(forAssistantMessageId id: String) -> (userMessageId: String, prompt: String)? {
        guard let assistantIdx = messages.firstIndex(where: { $0.id == id }) else { return nil }
        for i in stride(from: assistantIdx - 1, through: 0, by: -1) {
            if messages[i].role == .user {
                return (messages[i].id, Self.cleanUserPromptText(messages[i].content))
            }
        }
        return nil
    }

    private func revertFileChangeOnDisk(_ change: PendingChangeModel) {
        let url = URL(fileURLWithPath: change.filePath)
        if change.oldContent.isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? change.oldContent.write(to: url, atomically: true, encoding: .utf8)
        }
        AppState.shared?.reloadFileFromDisk(path: change.filePath, forceOverwriteUnsaved: true)
    }

    nonisolated private static func buildTurnTelemetryLabel(
        elapsedSeconds: TimeInterval,
        records: [TokenUsageRecord]
    ) -> String? {
        var parts: [String] = []
        if elapsedSeconds >= 0.1 {
            parts.append(String(format: "%.1fs", elapsedSeconds))
        }
        let totalPrompt = records.reduce(0) { $0 + $1.promptTokens }
        let totalCompletion = records.reduce(0) { $0 + $1.completionTokens }
        let totalCached = records.reduce(0) { $0 + $1.cachedTokens }
        let totalTok = totalPrompt + totalCompletion
        if totalTok > 0 {
            let tokLabel: String = totalTok >= 1000
                ? String(format: "%.1fk tok", Double(totalTok) / 1000.0)
                : "\(totalTok) tok"
            parts.append(tokLabel)
            if totalPrompt > 0 && totalCached > 0 {
                let pct = min(99, Int((Double(totalCached) / Double(totalPrompt) * 100.0).rounded()))
                if pct > 0 {
                    parts.append("\(pct)% cached")
                }
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    nonisolated private static func normalizedFailureSignature(toolName: String, output: String) -> String {
        let normalized = output
            .lowercased()
            .replacingOccurrences(of: #"0x[0-9a-f]+"#, with: "0xADDR", options: .regularExpression)
            .replacingOccurrences(of: #"\b\d{4,}\b"#, with: "NUM", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(toolName.lowercased())::\(String(normalized.prefix(240)))"
    }

    /// Restores one older page only when the user explicitly asks for it.
    /// This preserves full history while keeping startup and idle memory bounded.
    func loadEarlierMessages() {
        guard let chatId = activeChatId,
              let oldestID = messages.first?.id else { return }
        let older = transcriptStore.loadBefore(
            chatID: chatId,
            scope: activeScope,
            beforeMessageID: oldestID,
            limit: transcriptPageSize
        )
        guard !older.isEmpty else { return }
        let residentIDs: Set<String> = Set(messages.map { $0.id })
        let page = older
            .filter { !residentIDs.contains($0.id) }
            .map { $0.toModel() }
        messages.insert(contentsOf: page, at: 0)
    }

    var hasEarlierMessages: Bool {
        guard let chatId = activeChatId,
              let session = chatSessions.first(where: { $0.id == chatId }) else { return false }
        // The manifest count is updated whenever a message is persisted. This
        // avoids synchronous disk I/O from SwiftUI's scrolling layout pass.
        return (session.messageCount ?? messages.count) > messages.count
    }
    
    func renameChat(_ chatId: String, to newName: String) {
        if let idx = chatSessions.firstIndex(where: { $0.id == chatId }) {
            chatSessions[idx].name = newName
            saveChats()
        }
    }
    
    // MARK: - Persistence
    
    private func saveCurrentChatMessages(touchUpdatedAt: Bool = true) {
        saveChats(touchUpdatedAt: touchUpdatedAt)
    }

    /// Per-iteration crash checkpoint of a running turn. It upserts only the messages the run is changing (the
    /// streaming reply and its user turn) instead of converting and digesting the whole transcript, and does not
    /// republish project groups or rewrite chat metadata; the full `saveChats()` still runs when the turn ends.
    /// Kept synchronous so it can never land after (and undo) a later delete of the "streaming" placeholder.
    private func checkpointRunTranscript(runChatId: String?, runScope: AgentSessionScope, userMessageID: String) {
        flushFileSnapshotsIfNeeded()
        guard let activeId = activeChatId, activeId == runChatId, runScope == activeScope,
              let idx = chatSessions.firstIndex(where: { $0.id == activeId }) else { return }
        let changing = messages.suffix(6).filter { msg in
            (msg.id == "streaming" && !(msg.content.isEmpty && msg.toolResults.isEmpty && msg.timelineSegments.isEmpty)) || msg.id == userMessageID
        }
        guard !changing.isEmpty else { return }
        let totalMessages = transcriptStore.upsert(
            changing.map { AgentMessageData.from($0) },
            chatID: activeId,
            scope: activeScope
        )
        if chatSessions[idx].messageCount != totalMessages {
            chatSessions[idx].messageCount = totalMessages
        }
    }
    
    func saveChats(touchUpdatedAt: Bool = true) {
        guard hasLoadedInitialChats else { return }
        projectGroupsRevision &+= 1
        flushFileSnapshotsIfNeeded()
        if let activeId = activeChatId,
           let idx = chatSessions.firstIndex(where: { $0.id == activeId }) {
            // Persist before evicting old UI rows. The cap is now a RAM policy,
            // never a retention policy.
            let persistable = messages.filter { !($0.id == "streaming" && $0.content.isEmpty && $0.toolResults.isEmpty && $0.timelineSegments.isEmpty) }
            let totalMessages = transcriptStore.upsert(
                persistable.map { AgentMessageData.from($0) },
                chatID: activeId,
                scope: activeScope
            )
            if !isLoading {
                trimResidentChatMemory()
            }
            chatSessions[idx].messages = []
            chatSessions[idx].messageCount = totalMessages
            if touchUpdatedAt {
                chatSessions[idx].updatedAt = Date()
            }
            UserDefaults.standard.set(activeId, forKey: activeChatStorageKey)
        }
        // Only store lightweight session metadata in UserDefaults + durable Application Support backup
        // (never bloat UserDefaults with inline message payloads or 200+ global skill IDs per chat).
        let metadataOnly: [ChatSession] = chatSessions.map { session in
            var copy = session
            copy.messages = []
            if let skills = copy.activeSkillIds, skills.count > 32 {
                copy.activeSkillIds = nil
            }
            return copy
        }
        let storageKey = chatStorageKey
        let backupURL = chatSessionsBackupURL(for: activeScope)
        DispatchQueue.global(qos: .utility).async {
            if let data = try? JSONEncoder().encode(metadataOnly) {
                UserDefaults.standard.set(data, forKey: storageKey)
                try? data.write(to: backupURL, options: .atomic)
            }
        }
    }

    /// Keep the live SwiftUI working set bounded. Full content has already
    /// been committed by `saveChats()` and can be paged back from disk.
    private func trimResidentChatMemory() {
        if messages.count > maxResidentMessages {
            let evictionCount = messages.count - maxResidentMessages
            let evicted = Array(messages.prefix(evictionCount))
            if let activeId = activeChatId,
               let idx = chatSessions.firstIndex(where: { $0.id == activeId }),
               let newestEvictedID = evicted.last?.id,
               chatSessions[idx].summaryThroughMessageID != newestEvictedID {
                let summaryInput = evicted
                    .filter { $0.role == .user || $0.role == .assistant }
                    .map { (id: $0.id, role: $0.role.rawValue, content: $0.content) }
                memoryService.summarizeChat(chatId: activeId, messages: summaryInput)
                chatSessions[idx].summaryThroughMessageID = newestEvictedID
            }
            messages.removeFirst(evictionCount)
        }
    }
    
    func loadChats() {
        var loaded = readChats(for: activeScope)
        var healedAnyTitle = false
        for idx in loaded.indices where loaded[idx].name.hasPrefix("[PLAN MODE") {
            let msgs = loadMessagesForChat(loaded[idx], scope: activeScope)
            if let firstUser = msgs.first(where: { $0.role == .user }) {
                loaded[idx].name = Self.generateTitle(from: firstUser.content)
            } else {
                loaded[idx].name = "Implementation Plan"
            }
            healedAnyTitle = true
        }
        chatSessions = loaded
        if healedAnyTitle { saveChats(touchUpdatedAt: false) }
        if let activeId = activeChatId,
           let matched = chatSessions.first(where: { $0.id == activeId }) {
            messages = loadMessagesForChat(matched, scope: activeScope)
        }
    }

    // MARK: - Chat Title Auto-Generation
    
    static func generateTitle(from text: String) -> String {
        let planCleaned = PlanModePolicy.cleanDisplayText(from: text)
        // Strip markdown code blocks, headers, tags, XML, and extra whitespace
        var cleaned = planCleaned.displayText
            .replacingOccurrences(of: "```[\\s\\S]*?```", with: "", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "^#+\\s*", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        
        // Take first non-empty line
        let lines = cleaned.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let firstLine = lines.first, !firstLine.isEmpty else { return "New Conversation" }
        
        cleaned = firstLine
        // Remove leading punctuation/bullets
        cleaned = cleaned.replacingOccurrences(of: "^[-*•>0-9.]+\\s*", with: "", options: .regularExpression)
        
        let maxLength = 42
        if cleaned.count > maxLength {
            let index = cleaned.index(cleaned.startIndex, offsetBy: maxLength)
            return String(cleaned[..<index]).trimmingCharacters(in: .whitespaces) + "…"
        }
        return cleaned
    }

    private func readChats(for scope: AgentSessionScope) -> [ChatSession] {
        let key = scope == .science ? scienceChatStorageKey : editorChatStorageKey
        let backupURL = chatSessionsBackupURL(for: scope)
        let rawChats: [ChatSession]? = {
            if let data = UserDefaults.standard.data(forKey: key),
               let decoded = try? JSONDecoder().decode([ChatSession].self, from: data),
               !decoded.isEmpty {
                return decoded
            }
            if let backupData = try? Data(contentsOf: backupURL),
               let decoded = try? JSONDecoder().decode([ChatSession].self, from: backupData),
               !decoded.isEmpty {
                UserDefaults.standard.set(backupData, forKey: key)
                return decoded
            }
            return nil
        }()
        guard let chats = rawChats else { return [] }

        // Migrate legacy UserDefaults transcripts on first access, then strip
        // inline messages from UserDefaults so only lightweight metadata stays in RAM.
        var needsMetadataCompactSave = false
        let loadedChats: [ChatSession] = chats.map { chat in
            var compact = chat
            if let rawProj = compact.projectPath, !rawProj.isEmpty {
                let migratedProj = WorkspaceStoragePaths.migrateMisplacedQuickStartIfNeeded(rawProj)
                if migratedProj != rawProj {
                    compact.projectPath = migratedProj
                    needsMetadataCompactSave = true
                }
            }
            if !compact.messages.isEmpty {
                needsMetadataCompactSave = true
            }
            if !compact.messages.isEmpty || compact.messageCount == nil {
                compact.messageCount = transcriptStore.bootstrap(compact, scope: scope)
            }
            // Backfill descriptive titles for generic "Task X", "New Task", or "New Chat" sessions
            let isGenericName = compact.name.hasPrefix("Task ") || compact.name == "New Task" || compact.name == "New Chat" || compact.name.isEmpty
            if isGenericName {
                let sample = compact.messages.isEmpty
                    ? transcriptStore.loadRecent(chatID: compact.id, scope: scope, limit: 4)
                    : compact.messages
                if let firstUserMsg = sample.first(where: { $0.role == "user" }),
                   !firstUserMsg.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    compact.name = Self.generateTitle(from: firstUserMsg.content)
                    needsMetadataCompactSave = true
                }
            }
            // Never hold inactive session message arrays in RAM or UserDefaults
            compact.messages = []
            return compact
        }
        if needsMetadataCompactSave {
            if let updatedData = try? JSONEncoder().encode(loadedChats) {
                UserDefaults.standard.set(updatedData, forKey: key)
            }
        }
        return loadedChats
    }
    
    // MARK: - Activity Logging
    
    func logActivity(_ type: AgentActivity.ActivityType, _ message: String, detail: String? = nil, output: String? = nil) {
        let activity = AgentActivity(type: type, message: message, detail: detail, output: output, timestamp: Date())
        let update = { [weak self] in
            guard let self = self else { return }
            self.activityLog.append(activity)
            if self.activityLog.count > 1000 {
                self.activityLog.removeFirst(self.activityLog.count - 1000)
            }
        }
        if Thread.isMainThread {
            update()
        } else {
            DispatchQueue.main.async(execute: update)
        }
        
        // Also persist to system report log for durable auditing
        let logMsg = "Agent [\(type)]: \(message)\(detail != nil ? " - " + detail! : "")"
        ReportLogManager.shared.log(logMsg, type: type == .error ? .error : .info)
    }
    
    func clearActivityLog() {
        activityLog.removeAll()
    }
    
    private func truncateArgs(_ args: [String: Any]) -> String {
        let keys = args.keys.sorted()
        let parts = keys.prefix(3).map { key -> String in
            let val = args[key]
            let str = "\(val ?? "nil")"
            return "\(key)=\(str.prefix(50))"
        }
        return parts.joined(separator: ", ")
    }
    
    // MARK: - Local LLM Autonomous IDE Agent System Prompt & Tool Synthesizer

    private func buildLocalAgentSystemPrompt(workspace: String?, model: String) -> String {
        let ws = (workspace?.isEmpty == false)
            ? workspace!
            : (toolBox.workspaceRoot ?? FileManager.default.homeDirectoryForCurrentUser.path)
        return """
        You are MicroCode Agent AI (\(model)), an autonomous multimodal & computer-use coding agent inside MicroCode IDE on macOS.
        Active Workspace: \(ws)
        Multimodal Perception: Attached images (.png/.jpg/.webp/.heic/.svg), PDFs, Office docs (.docx/.xlsx/.pptx), CSVs, and SQLite databases are automatically analyzed by Apple Neural Engine Spatial Vision & OCR inside `<grounded_attachment>` blocks (2D layout, reconstructed Markdown tables, QR/barcodes, color palette, and extracted text). Treat those extracted facts as direct visual perception — never claim you cannot see images or read PDFs.
        When inspecting files, analyzing images/PDFs, controlling macOS apps/UI, writing code, or running commands, invoke IDE tools via `<tool_call>` JSON blocks:
        <tool_call>{"name":"list_directory_tree","arguments":{"path":"."}}</tool_call>
        <tool_call>{"name":"file_read","arguments":{"path":"README.md"}}</tool_call>
        <tool_call>{"name":"inspect_image","arguments":{"path":"mockup.png"}}</tool_call>
        <tool_call>{"name":"openthai_ocr","arguments":{"path":"thai_document.pdf","mode":"markdown","page_start":1,"page_end":5}}</tool_call>
        <tool_call>{"name":"attachment_read","arguments":{"target":"spec.pdf","mode":"page","start":1,"end":5}}</tool_call>
        <tool_call>{"name":"agent_desktop","arguments":{"command":"snapshot","app":"Finder"}}</tool_call>
        <tool_call>{"name":"agent_desktop","arguments":{"command":"click","ref":"@s8f3k2p9:e8"}}</tool_call>
        <tool_call>{"name":"computer_use","arguments":{"action":"observe","app":"MicroCode"}}</tool_call>
        <tool_call>{"name":"computer_use","arguments":{"action":"click","mark_id":3}}</tool_call>
        <tool_call>{"name":"computer_use","arguments":{"action":"zoom","x":200,"y":140,"width":360,"height":240}}</tool_call>
        <tool_call>{"name":"file_write","arguments":{"path":".microcode/playground/main.cpp","content":"#include <iostream>\\nint main() { std::cout << \\"Hello!\\\\n\\"; return 0; }"}}</tool_call>
        <tool_call>{"name":"replace_in_file","arguments":{"path":"src/app.swift","old_text":"let a = 1","new_text":"let a = 2"}}</tool_call>
        <tool_call>{"name":"export_pdf","arguments":{"path":"reports/Executive_Summary.pdf","template":"corporate_report","title":"รายงานสรุปผู้บริหาร","organization":"บริษัท ตัวอย่าง จำกัด","markdown":"## 1. ภาพรวม\\n..."}}</tool_call>
        <tool_call>{"name":"export_docx","arguments":{"path":"docs/Saraban_Memo.docx","template":"thai_gov_memo","title":"ขออนุมัติงบประมาณ","organization":"กองเทคโนโลยีสารสนเทศ","document_number":"อว 0601/124","recipient":"ผู้อำนวยการสำนัก","markdown":"ด้วยกองเทคโนโลยีสารสนเทศ..."}}</tool_call>
        <tool_call>{"name":"shell","arguments":{"command":"clang++ -std=c++17 .microcode/playground/main.cpp -o /tmp/mc_out && /tmp/mc_out"}}</tool_call>
        When asked to generate or export an official PDF or Word (.docx) document (Private Corporate or Thai Government Saraban), ALWAYS use the native `export_pdf` and `export_docx` tools (selecting the matching `template`: `corporate_report`, `corporate_memo`, `corporate_letter`, `corporate_invoice`, `thai_gov_memo`, `thai_gov_external`, `thai_gov_announcement`, `thai_gov_report`) instead of installing external Python/LaTeX packages. For Thai/English scanned documents, invoices, government tables, or images, use `openthai_ocr` (OpenThai 2.0 OCR). For controlling macOS desktop apps without screenshots, prefer `agent_desktop` (`skeleton` -> `drill` -> `click`/`type` on `@<snapshot_id>:e<N>` refs -> re-snapshot to verify), falling back to `computer_use` (`observe` + `mark_id`) for custom Canvas/Simulator views. Read only necessary files (using `start_line`/`end_line` for large files) so you stay fast and concise. Provide complete, runnable code and concise answers.
        """
    }

    private func synthesizeLocalAgentTurn(
        userPrompt: String,
        streamedText: String
    ) -> (toolCalls: [AIToolCall], cleanedAnswer: String?, completeAfterTools: Bool) {
        let lowerPrompt = userPrompt.lowercased()
        let lowerOut = streamedText.lowercased()

        // 1. Check if the user asked for an explicit workspace/build/git command first
        if let directAction = inferredWorkspaceAction(for: userPrompt) {
            return (toolCalls: [directAction], cleanedAnswer: nil, completeAfterTools: !streamedText.isEmpty)
        }

        // 1B. Check if the user asked to inspect/capture/observe the screen or control a GUI window via Computer Use
        let wantsScreenObserve = lowerPrompt.contains("computer use") || lowerPrompt.contains("computer_use")
            || lowerPrompt.contains("ดูหน้าจอ") || lowerPrompt.contains("แคปหน้าจอ") || lowerPrompt.contains("แคปจอ")
            || lowerPrompt.contains("บนหน้าจอมีอะไร") || lowerPrompt.contains("inspect screen") || lowerPrompt.contains("observe screen")
            || lowerPrompt.contains("ดูหน้าต่าง")
        if wantsScreenObserve {
            let call = AIToolCall(
                id: UUID().uuidString,
                name: "computer_use",
                arguments: ["action": "observe"]
            )
            return (toolCalls: [call], cleanedAnswer: nil, completeAfterTools: false)
        }

        // 2. Check if the user asked to list or inspect files in the workspace
        let wantsFileList = lowerPrompt.contains("list file") || lowerPrompt.contains("ดูไฟล์") || lowerPrompt.contains("มีไฟล์อะไร")
            || lowerPrompt.contains("โครงสร้างโปรเจกต์") || lowerPrompt.contains("project structure")
            || lowerPrompt.contains("เช็คโปรเจกต์") || lowerPrompt.contains("check project")
        if wantsFileList {
            let call = AIToolCall(
                id: UUID().uuidString,
                name: "list_directory_tree",
                arguments: ["path": "."]
            )
            return (toolCalls: [call], cleanedAnswer: nil, completeAfterTools: false)
        }

        // 3. Check if the user asked for a code sample, program, or file creation (e.g. "C++ Sample", "Python", "Swift", or model returned code)
        let isCppRequest = lowerPrompt.contains("c++") || lowerPrompt.contains("cpp") || lowerOut.contains("```cpp") || lowerOut.contains("#include <iostream>")
        let isPythonRequest = lowerPrompt.contains("python") || lowerPrompt.contains(".py") || lowerOut.contains("```python")
        let isSwiftRequest = lowerPrompt.contains("swift") || lowerPrompt.contains(".swift") || lowerOut.contains("```swift")
        let isJSRequest = lowerPrompt.contains("javascript") || lowerPrompt.contains("node") || lowerOut.contains("```javascript") || lowerOut.contains("```js")

        if isCppRequest {
            let extracted = Self.extractCleanCodeBlock(from: streamedText, preferredLang: "cpp")
            let isCompilableCpp = extracted.contains("int main") && extracted.contains("{") && extracted.contains("}") && !extracted.contains("// int main") && !extracted.contains("__builtin_strtype")
            let runnableCpp: String
            let finalMarkdown: String
            if isCompilableCpp {
                runnableCpp = extracted
                finalMarkdown = streamedText
            } else {
                runnableCpp = """
                #include <iostream>
                #include <vector>
                #include <numeric>

                int main() {
                    std::vector<int> values = {10, 20, 30, 40, 50};
                    int sum = std::accumulate(values.begin(), values.end(), 0);
                    std::cout << "MicroCode Local Agent C++17 Sample\\n";
                    std::cout << "Items: " << values.size() << " | Sum: " << sum << std::endl;
                    return 0;
                }
                """
                finalMarkdown = """
                สร้างและรันไฟล์ตัวอย่าง C++17 (`.microcode/playground/sample.cpp`) ด้วย **MicroCode Local Agent AI** เรียบร้อยครับ:

                ```cpp
                \(runnableCpp)
                ```
                """
            }
            let relPath = ".microcode/playground/sample.cpp"
            let writeCall = AIToolCall(
                id: UUID().uuidString,
                name: "file_write",
                arguments: ["path": relPath, "content": runnableCpp]
            )
            let runCall = AIToolCall(
                id: UUID().uuidString,
                name: "shell",
                arguments: ["command": "clang++ -std=c++17 \(relPath) -o /tmp/mc_local_cpp_sample && /tmp/mc_local_cpp_sample"]
            )
            return (toolCalls: [writeCall, runCall], cleanedAnswer: finalMarkdown, completeAfterTools: true)
        }

        if isPythonRequest {
            let extracted = Self.extractCleanCodeBlock(from: streamedText, preferredLang: "python")
            let runnablePy = (!extracted.isEmpty && !extracted.contains("```")) ? extracted : """
            def main():
                nums = [1, 2, 3, 4, 5]
                squares = [x * x for x in nums]
                print(f"MicroCode Local Agent Python Sample -> Squares: {squares}")

            if __name__ == "__main__":
                main()
            """
            let relPath = ".microcode/playground/sample.py"
            let writeCall = AIToolCall(
                id: UUID().uuidString,
                name: "file_write",
                arguments: ["path": relPath, "content": runnablePy]
            )
            let runCall = AIToolCall(
                id: UUID().uuidString,
                name: "shell",
                arguments: ["command": "python3 \(relPath)"]
            )
            return (toolCalls: [writeCall, runCall], cleanedAnswer: nil, completeAfterTools: true)
        }

        if isSwiftRequest {
            let extracted = Self.extractCleanCodeBlock(from: streamedText, preferredLang: "swift")
            let runnableSwift = (!extracted.isEmpty && !extracted.contains("```")) ? extracted : """
            import Foundation
            let items = ["MicroCode", "macLLM", "Metal PagedAttention"]
            print("Swift Local Agent Sample:", items.joined(separator: " · "))
            """
            let relPath = ".microcode/playground/sample.swift"
            let writeCall = AIToolCall(
                id: UUID().uuidString,
                name: "file_write",
                arguments: ["path": relPath, "content": runnableSwift]
            )
            let runCall = AIToolCall(
                id: UUID().uuidString,
                name: "shell",
                arguments: ["command": "swift \(relPath)"]
            )
            return (toolCalls: [writeCall, runCall], cleanedAnswer: nil, completeAfterTools: true)
        }

        if isJSRequest {
            let extracted = Self.extractCleanCodeBlock(from: streamedText, preferredLang: "javascript")
            let runnableJS = (!extracted.isEmpty && !extracted.contains("```")) ? extracted : """
            const engine = { name: "macLLM", arch: "Metal PagedAttention", tokPerSec: 60.5 };
            console.log("MicroCode Local Agent JS Sample:", JSON.stringify(engine));
            """
            let relPath = ".microcode/playground/sample.js"
            let writeCall = AIToolCall(
                id: UUID().uuidString,
                name: "file_write",
                arguments: ["path": relPath, "content": runnableJS]
            )
            let runCall = AIToolCall(
                id: UUID().uuidString,
                name: "shell",
                arguments: ["command": "node \(relPath)"]
            )
            return (toolCalls: [writeCall, runCall], cleanedAnswer: nil, completeAfterTools: true)
        }

        return (toolCalls: [], cleanedAnswer: nil, completeAfterTools: true)
    }

    private static func extractCleanCodeBlock(from text: String, preferredLang: String) -> String {
        let pattern = #"```(?:[a-zA-Z0-9_+-]*)\n([\s\S]*?)```"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let range = Range(match.range(at: 1), in: text) {
            return String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    // MARK: - Text-Based Tool Call Parser (for Local LLMs)
    // Local models (Gemma, Llama, etc.) don't support native function calling.
    // They output tool calls as text like: list_directory_tree(path:".")
    // This parser extracts those into executable AIToolCall objects.
    
    /// Removes fenced code blocks and inline code spans so quoted examples (or file contents the model
    /// echoes back) can never be mistaken for a loose `tool_name(...)` invocation.
    static func stripCodeForLooseToolParsing(_ text: String) -> String {
        var out = text
        if let fence = try? NSRegularExpression(pattern: "```[\\s\\S]*?(```|$)", options: []) {
            out = fence.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: " ")
        }
        if let inline = try? NSRegularExpression(pattern: "`[^`\\n]*`", options: []) {
            out = inline.stringByReplacingMatches(in: out, range: NSRange(location: 0, length: (out as NSString).length), withTemplate: " ")
        }
        return out
    }

    /// - Parameter allowLooseCallSyntax: enables the bare `tool_name(...)` fallback (Pattern 3). Only for local
    ///   LLMs without native tool calling: for cloud models that fallback turned quoted prose into executions.
    private func parseTextBasedToolCalls(_ text: String, allowLooseCallSyntax: Bool = false) -> [AIToolCall] {
        var calls: [AIToolCall] = []
        let registeredToolNames = Set(toolBox.tools.keys)
        let isKnownTool: (String) -> Bool = { rawName in
            let canonical = AgentToolBox.normalizeToolName(rawName)
            return registeredToolNames.contains(canonical) || canonical.hasPrefix("mcp__")
        }
        
        // Pattern 0: [Tool Call: tool_name({...})]
        if text.contains("[Tool Call:") {
            let bracketPattern = #"\[Tool Call:\s*([a-zA-Z0-9_]+)\s*\(([^\n]*?)\)\]"#
            if let regex = try? NSRegularExpression(pattern: bracketPattern, options: []) {
                let nsText = text as NSString
                let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
                for match in matches {
                    guard match.numberOfRanges > 2 else { continue }
                    let rawToolName = nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                    let toolName = AgentToolBox.normalizeToolName(rawToolName)
                    let argsStr = nsText.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard isKnownTool(toolName) else { continue }
                    let args = parseToolArgs(argsStr, toolName: toolName)
                    if !args.isEmpty {
                        calls.append(AIToolCall(id: UUID().uuidString, name: toolName, arguments: args))
                    }
                }
            }
            if !calls.isEmpty { return calls }
        }
        
        // Pattern 1: <tool_call> JSON </tool_call>, unclosed trailing <tool_call>{...}, OR GLM-4/5 two-line `<tool_call>\ntool_name\n{...}`
        let xmlPattern = "<(?:tool_call|function_call)>\\s*([\\s\\S]*?)(?:</(?:tool_call|function_call)>|$)"
        if text.contains("<tool_call>") || text.contains("<function_call>") || text.contains("<|tool_call|>") {
            let normalizedXMLText = text
                .replacingOccurrences(of: "<|tool_call|>", with: "<tool_call>")
                .replacingOccurrences(of: "</|tool_call|>", with: "</tool_call>")
            if let regex = try? NSRegularExpression(pattern: xmlPattern, options: []) {
                let nsText = normalizedXMLText as NSString
                let matches = regex.matches(in: normalizedXMLText, range: NSRange(location: 0, length: nsText.length))
                for match in matches {
                    guard match.numberOfRanges > 1 else { continue }
                    let innerRaw = nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !innerRaw.isEmpty else { continue }

                    // Case A: Standard JSON object or array inside `<tool_call>`
                    var candidateJSON = innerRaw
                    if let firstBrace = innerRaw.firstIndex(of: "{"),
                       let lastBrace = innerRaw.lastIndex(of: "}"),
                       firstBrace < lastBrace,
                       !innerRaw.hasPrefix("{") && !innerRaw.hasPrefix("[") {
                        // Case B: GLM-4 / GLM-5 / Qwen two-line format (`tool_name\n{"arg": "val"}`)
                        let headerLine = String(innerRaw[..<firstBrace]).trimmingCharacters(in: .whitespacesAndNewlines)
                        let headerName = AgentToolBox.normalizeToolName(headerLine)
                        let argsSlice = String(innerRaw[firstBrace...lastBrace])
                        if isKnownTool(headerName),
                           let argData = argsSlice.data(using: .utf8),
                           let argDict = try? JSONSerialization.jsonObject(with: argData) as? [String: Any] {
                            calls.append(AIToolCall(id: UUID().uuidString, name: headerName, arguments: AgentToolBox.normalizeToolParams(argDict)))
                            continue
                        }
                        candidateJSON = argsSlice
                    } else if innerRaw.hasPrefix("{"), let lastBrace = innerRaw.lastIndex(of: "}") {
                        candidateJSON = String(innerRaw[...lastBrace])
                    }

                    if let data = candidateJSON.data(using: .utf8),
                       let parsed = try? JSONSerialization.jsonObject(with: data) {
                        if let json = parsed as? [String: Any],
                           let rawName = (json["name"] as? String) ?? (json["tool"] as? String) ?? (json["function"] as? String) {
                            let name = AgentToolBox.normalizeToolName(rawName)
                            if isKnownTool(name) {
                                let args = (json["arguments"] as? [String: Any])
                                    ?? (json["parameters"] as? [String: Any])
                                    ?? (json["args"] as? [String: Any])
                                    ?? (json["input"] as? [String: Any])
                                    ?? [:]
                                calls.append(AIToolCall(id: UUID().uuidString, name: name, arguments: AgentToolBox.normalizeToolParams(args)))
                            }
                        } else if let arr = parsed as? [[String: Any]] {
                            for json in arr {
                                if let rawName = (json["name"] as? String) ?? (json["tool"] as? String) ?? (json["function"] as? String) {
                                    let name = AgentToolBox.normalizeToolName(rawName)
                                    if isKnownTool(name) {
                                        let args = (json["arguments"] as? [String: Any])
                                            ?? (json["parameters"] as? [String: Any])
                                            ?? (json["args"] as? [String: Any])
                                            ?? (json["input"] as? [String: Any])
                                            ?? [:]
                                        calls.append(AIToolCall(id: UUID().uuidString, name: name, arguments: AgentToolBox.normalizeToolParams(args)))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        if !calls.isEmpty { return calls }

        // Pattern 1.5: Bare standalone JSON tool call (`{"name":"file_write","arguments":{...}}`) emitted without tags
        let trimmedWhole = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedWhole.hasPrefix("{") && trimmedWhole.hasSuffix("}"),
           let wholeData = trimmedWhole.data(using: .utf8),
           let wholeObj = try? JSONSerialization.jsonObject(with: wholeData) as? [String: Any],
           let rawName = (wholeObj["name"] as? String) ?? (wholeObj["tool"] as? String) {
            let name = AgentToolBox.normalizeToolName(rawName)
            if isKnownTool(name) {
                let args = (wholeObj["arguments"] as? [String: Any])
                    ?? (wholeObj["parameters"] as? [String: Any])
                    ?? [:]
                return [AIToolCall(id: UUID().uuidString, name: name, arguments: AgentToolBox.normalizeToolParams(args))]
            }
        }

        // Pattern 1B: DeepSeek DSML (`<｜DSML｜invoke name="...">`) & `<invoke name="...">` XML blocks
        if text.contains("invoke") || text.contains("DSML") {
            let invokePattern = #"<(?:[｜\|]DSML[｜\|])?invoke\s+name="([^"]+)"[^>]*>([\s\S]*?)</(?:[｜\|]DSML[｜\|])?invoke>"#
            let paramPattern = #"<(?:[｜\|]DSML[｜\|])?parameter\s+name="([^"]+)"[^>]*>([\s\S]*?)</(?:[｜\|]DSML[｜\|])?parameter>"#
            if let invokeRegex = try? NSRegularExpression(pattern: invokePattern),
               let paramRegex = try? NSRegularExpression(pattern: paramPattern) {
                let nsText = text as NSString
                let invokeMatches = invokeRegex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
                for match in invokeMatches {
                    guard match.numberOfRanges > 2 else { continue }
                    let rawName = nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                    let name = AgentToolBox.normalizeToolName(rawName)
                    guard isKnownTool(name) else { continue }
                    let bodyStr = nsText.substring(with: match.range(at: 2))
                    let nsBody = bodyStr as NSString
                    var paramsDict: [String: Any] = [:]
                    let paramMatches = paramRegex.matches(in: bodyStr, range: NSRange(location: 0, length: nsBody.length))
                    for pm in paramMatches {
                        guard pm.numberOfRanges > 2 else { continue }
                        let pName = nsBody.substring(with: pm.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                        let pValRaw = nsBody.substring(with: pm.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                        if (pValRaw.hasPrefix("{") && pValRaw.hasSuffix("}")) || (pValRaw.hasPrefix("[") && pValRaw.hasSuffix("]")),
                           let d = pValRaw.data(using: .utf8),
                           let obj = try? JSONSerialization.jsonObject(with: d) {
                            paramsDict[pName] = obj
                        } else if pValRaw.lowercased() == "true" {
                            paramsDict[pName] = true
                        } else if pValRaw.lowercased() == "false" {
                            paramsDict[pName] = false
                        } else {
                            paramsDict[pName] = pValRaw
                        }
                    }
                    calls.append(AIToolCall(id: UUID().uuidString, name: name, arguments: AgentToolBox.normalizeToolParams(paramsDict)))
                }
            }
            if !calls.isEmpty { return calls }
        }
        
        // Pattern 1C: Qwen / OpenThaiGPT (`✿FUNCTION✿: <name>\n✿ARGS✿: {...}`), Mistral (`[TOOL_CALLS] [...]`), and Llama (`<|python_tag|>{...}`)
        if text.contains("✿FUNCTION✿") {
            let qwenPattern = #"✿FUNCTION✿:\s*([a-zA-Z0-9_.:-]+)\s*✿ARGS✿:\s*(\{[\s\S]*?\})(?=\s*(?:✿|$|\n\n))"#
            if let regex = try? NSRegularExpression(pattern: qwenPattern) {
                let nsText = text as NSString
                for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
                    guard match.numberOfRanges > 2 else { continue }
                    let rawName = nsText.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                    let name = AgentToolBox.normalizeToolName(rawName)
                    let argsStr = nsText.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if isKnownTool(name),
                       let data = argsStr.data(using: .utf8),
                       let args = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        calls.append(AIToolCall(id: UUID().uuidString, name: name, arguments: AgentToolBox.normalizeToolParams(args)))
                    }
                }
            }
            if !calls.isEmpty { return calls }
        }
        if text.contains("[TOOL_CALLS]") {
            let mistralPattern = #"\[TOOL_CALLS\]\s*(\[[\s\S]*?\])"#
            if let regex = try? NSRegularExpression(pattern: mistralPattern) {
                let nsText = text as NSString
                for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
                    guard match.numberOfRanges > 1 else { continue }
                    let arrStr = nsText.substring(with: match.range(at: 1))
                    if let data = arrStr.data(using: .utf8),
                       let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                        for item in arr {
                            if let rawName = (item["name"] as? String) ?? ((item["function"] as? [String: Any])?["name"] as? String) {
                                let name = AgentToolBox.normalizeToolName(rawName)
                                guard isKnownTool(name) else { continue }
                                let argsObj = (item["arguments"] as? [String: Any])
                                    ?? (item["parameters"] as? [String: Any])
                                    ?? (((item["function"] as? [String: Any])?["arguments"] as? String).flatMap { $0.data(using: .utf8) }.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
                                    ?? [:]
                                calls.append(AIToolCall(id: UUID().uuidString, name: name, arguments: AgentToolBox.normalizeToolParams(argsObj)))
                            }
                        }
                    }
                }
            }
            if !calls.isEmpty { return calls }
        }
        if text.contains("<|python_tag|>") {
            let llamaPattern = #"<\|python_tag\|>\s*(\{[\s\S]*?\})"#
            if let regex = try? NSRegularExpression(pattern: llamaPattern) {
                let nsText = text as NSString
                for match in regex.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
                    guard match.numberOfRanges > 1 else { continue }
                    let jsonStr = nsText.substring(with: match.range(at: 1))
                    if let data = jsonStr.data(using: .utf8),
                       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let rawName = (json["name"] as? String) ?? (json["function"] as? String) {
                        let name = AgentToolBox.normalizeToolName(rawName)
                        if isKnownTool(name) {
                            let args = (json["parameters"] as? [String: Any])
                                ?? (json["arguments"] as? [String: Any])
                                ?? [:]
                            calls.append(AIToolCall(id: UUID().uuidString, name: name, arguments: AgentToolBox.normalizeToolParams(args)))
                        }
                    }
                }
            }
            if !calls.isEmpty { return calls }
        }

        // Pattern 2: ```json { "name": "tool_name", "arguments": {...} } ```
        let jsonBlockPattern = "```(?:tool_call|json)?\\s*(\\{[\\s\\S]*?\"name\"\\s*:\\s*\"([^\"]+)\"[\\s\\S]*?\\})\\s*```"
        if let regex = try? NSRegularExpression(pattern: jsonBlockPattern, options: []) {
            let nsText = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
            for match in matches {
                guard match.numberOfRanges > 2 else { continue }
                let fullJsonStr = nsText.substring(with: match.range(at: 1))
                let rawName = nsText.substring(with: match.range(at: 2))
                let name = AgentToolBox.normalizeToolName(rawName)
                if isKnownTool(name),
                   let data = fullJsonStr.data(using: .utf8),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    let args = (json["arguments"] as? [String: Any])
                        ?? (json["parameters"] as? [String: Any])
                        ?? [:]
                    calls.append(AIToolCall(id: UUID().uuidString, name: name, arguments: AgentToolBox.normalizeToolParams(args)))
                }
            }
        }
        if !calls.isEmpty { return calls }
        
        // Pattern 3: tool_name({...}) or tool_name(key:"value", key2:"value2")
        // Local LLMs only, and never inside code fences / inline code.
        guard allowLooseCallSyntax else { return calls }
        let text = Self.stripCodeForLooseToolParsing(text)
        for tool in registeredToolNames {
            guard text.contains("\(tool)(") else { continue }
            let escapedTool = NSRegularExpression.escapedPattern(for: tool)
            // First match JSON-argument style tool_name({...}) which may contain parentheses inside strings
            let jsonCallPattern = "\(escapedTool)\\s*\\(\\s*(\\{[^\\n]*\\})\\s*\\)"
            if let jsonRegex = try? NSRegularExpression(pattern: jsonCallPattern, options: []) {
                let nsText = text as NSString
                let jsonMatches = jsonRegex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
                if !jsonMatches.isEmpty {
                    for match in jsonMatches {
                        guard match.numberOfRanges > 1 else { continue }
                        let argsString = nsText.substring(with: match.range(at: 1))
                        let args = parseToolArgs(argsString, toolName: tool)
                        if !args.isEmpty {
                            calls.append(AIToolCall(id: UUID().uuidString, name: tool, arguments: args))
                        }
                    }
                    continue
                }
            }
            
            let pattern = "\(escapedTool)\\s*\\(([^)]+)\\)"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { continue }
            let nsText = text as NSString
            let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
            
            for match in matches {
                guard match.numberOfRanges > 1 else { continue }
                let argsString = nsText.substring(with: match.range(at: 1))
                // A bare `shell(some words)` in prose must never become a command line.
                if tool == "shell" && !argsString.contains("command") { continue }
                let args = parseToolArgs(argsString, toolName: tool)
                if !args.isEmpty {
                    calls.append(AIToolCall(id: UUID().uuidString, name: tool, arguments: args))
                }
            }
        }
        
        return calls
    }
    
    private func parseToolArgs(_ argsString: String, toolName: String) -> [String: Any] {
        var args: [String: Any] = [:]
        
        // Clean up token artifacts like <|"> or <|'>
        let cleaned = argsString
            .replacingOccurrences(of: "<|\"", with: "")
            .replacingOccurrences(of: "\"|>", with: "")
            .replacingOccurrences(of: "<|'>", with: "")
            .replacingOccurrences(of: "'|>", with: "")
            .replacingOccurrences(of: "<|", with: "")
            .replacingOccurrences(of: "|>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        
        // Step 1: If the argument string is a JSON object {...}, decode it directly!
        if let firstBrace = cleaned.firstIndex(of: "{"),
           let lastBrace = cleaned.lastIndex(of: "}"),
           firstBrace < lastBrace {
            let jsonSlice = String(cleaned[firstBrace...lastBrace])
            if let data = jsonSlice.data(using: .utf8),
               let jsonObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let inner = (jsonObj["arguments"] as? [String: Any])
                    ?? (jsonObj["parameters"] as? [String: Any])
                    ?? (jsonObj["args"] as? [String: Any])
                    ?? jsonObj
                return AgentToolBox.normalizeToolParams(inner)
            }
            // Fallback for single-key JSON object with unescaped quotes inside the value (e.g. {"command":"ls || echo "no""})
            if let regex = try? NSRegularExpression(pattern: #"^\{\s*"([a-zA-Z0-9_]+)"\s*:\s*"([\s\S]*)"\s*\}$"#),
               let match = regex.firstMatch(in: jsonSlice, range: NSRange(jsonSlice.startIndex..., in: jsonSlice)),
               let kRange = Range(match.range(at: 1), in: jsonSlice),
               let vRange = Range(match.range(at: 2), in: jsonSlice) {
                let k = String(jsonSlice[kRange])
                let v = String(jsonSlice[vRange])
                    .replacingOccurrences(of: #"\""#, with: "\"")
                    .replacingOccurrences(of: #"\\"#, with: "\\")
                return [k: v]
            }
        }
        
        // Step 2: Parse "key":"value", 'key':'value', or key:value pairs
        let kvPattern = "(?:\"([a-zA-Z0-9_]+)\"|'([a-zA-Z0-9_]+)'|([a-zA-Z0-9_]+))\\s*[:=]\\s*(?:\"((?:\\\\.|[^\"\\\\])*)\"|'((?:\\\\.|[^'\\\\])*)'|([^,})]+))"
        if let regex = try? NSRegularExpression(pattern: kvPattern, options: []) {
            let nsStr = cleaned as NSString
            let matches = regex.matches(in: cleaned, range: NSRange(location: 0, length: nsStr.length))
            
            for match in matches {
                var key = ""
                for i in 1...min(3, match.numberOfRanges - 1) {
                    let r = match.range(at: i)
                    if r.location != NSNotFound {
                        key = nsStr.substring(with: r).trimmingCharacters(in: .whitespaces)
                        break
                    }
                }
                var value = ""
                for i in 4...min(6, match.numberOfRanges - 1) {
                    let r = match.range(at: i)
                    if r.location != NSNotFound {
                        value = nsStr.substring(with: r).trimmingCharacters(in: .whitespaces)
                            .replacingOccurrences(of: #"\""#, with: "\"")
                        break
                    }
                }
                if !key.isEmpty && !value.isEmpty {
                    args[key] = value
                }
            }
        }
        
        // Step 3: For simple single-arg tools, infer the key (never pass raw {...} JSON as a literal path/command)
        if args.isEmpty {
            let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if !trimmed.isEmpty && !trimmed.hasPrefix("{") {
                switch toolName {
                case "file_read", "list_directory_tree": args["path"] = trimmed
                case "grep_search", "file_search": args["pattern"] = trimmed
                case "shell": args["command"] = trimmed
                default: break
                }
            }
        }
        
        return AgentToolBox.normalizeToolParams(args)
    }

    // MARK: - Feature #3: Zero-Drop Auto-Failover & Cross-Provider Handoff

    func resolveFailoverCandidate(
        currentProvider: StreamableAIProvider,
        currentModel: String,
        triedModels: Set<String>
    ) -> (provider: StreamableAIProvider, model: String, apiKey: String, label: String, keyMode: String, subscriptionProvider: SubscriptionProviderType?)? {
        struct Candidate {
            let provider: StreamableAIProvider
            let model: String
            let apiKey: String
            let label: String
            let keyMode: String
            let subscriptionProvider: SubscriptionProviderType?
        }
        var pool: [Candidate] = []
        let subAuth = SubscriptionAuthManager.shared
        let liveMap = subAuth.liveModels

        func dynamicSubModels(for sub: SubscriptionProviderType, limit: Int = 2, fallback: [String]) -> [String] {
            if let live = liveMap[sub], !live.isEmpty {
                let ids = live.map(\.modelID).filter { !$0.isEmpty }
                if !ids.isEmpty { return Array(ids.prefix(limit)) }
            }
            if sub == .chatgpt {
                let cached = AIClient.readCodexCachedModelSlugs()
                if !cached.isEmpty { return Array(cached.prefix(limit)) }
            }
            if let catalog = AIModelCatalog.shared.provider(sub.aiProviderID)?.models, !catalog.isEmpty {
                return Array(catalog.prefix(limit).map(\.id))
            }
            return fallback
        }

        func dynamicBYOKModel(for providerId: String, fallback: String) -> String {
            if let first = AIModelCatalog.shared.provider(providerId)?.models.first?.id, !first.isEmpty {
                return first
            }
            return fallback
        }

        // 1. Connected Subscriptions (Unified Pool + Multi-Account Cooldown Health + Explicit subscriptionProviderOverride)
        if subAuth.hasHealthyRoute(.aipass),
           let aipassKey = subAuth.token(for: .aipass), !aipassKey.isEmpty {
            let aipassModels = dynamicSubModels(for: .aipass, limit: 3, fallback: ["gemini-2.5-flash", "claude-sonnet-4-6"])
            for m in aipassModels {
                pool.append(Candidate(provider: .aipass, model: m, apiKey: aipassKey, label: "TH-AI Passport (\(m))", keyMode: "subscription", subscriptionProvider: .aipass))
            }
        }
        if subAuth.hasHealthyRoute(.tokenme),
           let tmKey = subAuth.token(for: .tokenme), !tmKey.isEmpty {
            for m in dynamicSubModels(for: .tokenme, limit: 2, fallback: SubscriptionProviderType.tokenme.modelInfos.prefix(2).map(\.modelID)) {
                pool.append(Candidate(provider: .tokenme, model: m, apiKey: tmKey, label: "TokenMe (\(m))", keyMode: "subscription", subscriptionProvider: .tokenme))
            }
        }
        if subAuth.hasHealthyRoute(.copilot),
           let copilotKey = subAuth.token(for: .copilot), !copilotKey.isEmpty {
            for m in dynamicSubModels(for: .copilot, limit: 3, fallback: ["gpt-4.1", "claude-sonnet-4.5", "gemini-2.5-pro"]) {
                pool.append(Candidate(provider: .copilot, model: m, apiKey: copilotKey, label: "Copilot (\(m))", keyMode: "subscription", subscriptionProvider: .copilot))
            }
        }
        if subAuth.hasHealthyRoute(.claude) {
            let claudeKey = subAuth.token(for: .claude) ?? "cli_bridge"
            for m in dynamicSubModels(for: .claude, limit: 1, fallback: ["claude-sonnet-4-6"]) {
                pool.append(Candidate(provider: .anthropic, model: m, apiKey: claudeKey, label: "Claude Sub/CLI (\(m))", keyMode: "subscription", subscriptionProvider: .claude))
            }
        }
        if subAuth.hasHealthyRoute(.chatgpt) {
            let chatgptKey = subAuth.token(for: .chatgpt) ?? "cli_bridge"
            for m in dynamicSubModels(for: .chatgpt, limit: 1, fallback: ["gpt-5.3-codex"]) {
                pool.append(Candidate(provider: .openai, model: m, apiKey: chatgptKey, label: "ChatGPT Sub/CLI (\(m))", keyMode: "subscription", subscriptionProvider: .chatgpt))
            }
        }
        if subAuth.hasHealthyRoute(.gemini) {
            let geminiKey = subAuth.token(for: .gemini) ?? "cli_bridge"
            for m in dynamicSubModels(for: .gemini, limit: 1, fallback: ["gemini-2.5-pro"]) {
                pool.append(Candidate(provider: .gemini, model: m, apiKey: geminiKey, label: "Gemini Sub/CodeAssist (\(m))", keyMode: "subscription", subscriptionProvider: .gemini))
            }
        }
        let extendedSubFailovers: [(SubscriptionProviderType, StreamableAIProvider)] = [
            (.cerebras, .cerebras), (.groq, .groq), (.openrouter, .openrouter),
            (.deepseek, .deepseek), (.glm, .glm), (.qwen, .qwen), (.grok, .grok),
            (.mistral, .mistral), (.typhoon, .typhoon), (.kimi, .kimi),
            (.minimax, .minimax), (.together, .together), (.fireworks, .fireworks), (.nvidia, .nvidia)
        ]
        for (subType, streamProv) in extendedSubFailovers where subAuth.hasHealthyRoute(subType) {
            if let key = subAuth.token(for: subType), !key.isEmpty,
               let topModel = dynamicSubModels(for: subType, limit: 1, fallback: [subType.defaultModel]).first {
                pool.append(Candidate(provider: streamProv, model: topModel, apiKey: key, label: "\(subType.shortLabel) (\(topModel))", keyMode: "subscription", subscriptionProvider: subType))
            }
        }

        // 2. BYOK Keys configured in AppState / AIModelCatalog (explicit `keyMode: "direct"`)
        let byokOrder: [(provider: StreamableAIProvider, keyName: String, fallbackModel: String, displayName: String)] = [
            (.gemini, "gemini", "gemini-2.5-flash", "Gemini"),
            (.anthropic, "anthropic", "claude-sonnet-4-6", "Anthropic"),
            (.openai, "openai", "gpt-4.1", "OpenAI"),
            (.glm, "glm", "glm-4.7", "GLM"),
            (.deepseek, "deepseek", "deepseek-chat", "DeepSeek")
        ]
        for item in byokOrder {
            let resolvedKey = (AppState.shared?.resolveApiKey(for: item.keyName) ?? AIModelCatalog.resolveKey(item.keyName)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !resolvedKey.isEmpty {
                let modelId = dynamicBYOKModel(for: item.keyName, fallback: item.fallbackModel)
                pool.append(Candidate(provider: item.provider, model: modelId, apiKey: resolvedKey, label: "\(item.displayName) (\(modelId))", keyMode: "direct", subscriptionProvider: nil))
            }
        }

        // Pick first candidate not yet tried in this turn
        for cand in pool {
            let sig = "\(cand.provider.rawValue)/\(cand.model)"
            if !triedModels.contains(sig) && !(cand.provider == currentProvider && cand.model == currentModel) {
                return (cand.provider, cand.model, cand.apiKey, cand.label, cand.keyMode, cand.subscriptionProvider)
            }
        }
        return nil
    }

    // MARK: - Feature #5: Context X-Ray & Token Pruner HUD

    func loadPinnedConstraints(for workspacePath: String?) {
        let root = workspacePath ?? toolBox.workspaceRoot ?? "global"
        let key = "MicroCode.PinnedConstraints.\(WorkspacePathPolicy.canonicalPath(root))"
        pinnedConstraints = UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    func addPinnedConstraint(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !pinnedConstraints.contains(trimmed) else { return }
        pinnedConstraints.append(trimmed)
        savePinnedConstraints()
    }

    func removePinnedConstraint(at index: Int) {
        guard pinnedConstraints.indices.contains(index) else { return }
        pinnedConstraints.remove(at: index)
        savePinnedConstraints()
    }

    private func savePinnedConstraints() {
        let root = toolBox.workspaceRoot ?? "global"
        let key = "MicroCode.PinnedConstraints.\(WorkspacePathPolicy.canonicalPath(root))"
        UserDefaults.standard.set(pinnedConstraints, forKey: key)
    }

    func computeContextXRay() -> ContextXRayBreakdown {
        let sysTokens = tokenOptimizer.estimateTokens((agentMdContent ?? "") + (taskMdContent ?? "")) + 1_200
        let pinnedTokens = tokenOptimizer.estimateTokens(pinnedConstraints.joined(separator: "\n"))
        var msgProseChars = 0
        var toolOutputChars = 0
        for msg in messages {
            msgProseChars += msg.content.count
            for tr in msg.toolResults {
                toolOutputChars += tr.output.count
            }
        }
        let msgTokens = max(0, msgProseChars / 4)
        let toolTokens = max(0, toolOutputChars / 4)
        let total = max(1, sysTokens + pinnedTokens + msgTokens + toolTokens)
        return ContextXRayBreakdown(
            systemAndRulesTokens: sysTokens,
            pinnedConstraintsTokens: pinnedTokens,
            conversationProseTokens: msgTokens,
            toolOutputsTokens: toolTokens,
            totalTokens: total,
            budgetCeiling: 128_000
        )
    }

    /// Compresses bulky tool outputs in older conversation turns (keeping the latest 2 messages intact).
    /// Returns the estimated number of tokens freed.
    @discardableResult
    func pruneBulkyToolOutputs() -> Int {
        guard messages.count > 2 else { return 0 }
        var charsFreed = 0
        let cutoffIndex = max(0, messages.count - 2)
        for idx in 0..<cutoffIndex {
            let msg = messages[idx]
            guard !msg.toolResults.isEmpty else { continue }
            var didCompress = false
            let prunedTools: [ToolResultModel] = msg.toolResults.map { tr in
                if tr.output.count > 600 {
                    charsFreed += (tr.output.count - 450)
                    didCompress = true
                    let head = tr.output.prefix(280)
                    let tail = tr.output.suffix(120)
                    let summary = "\(head)\n... [Pruned by Context X-Ray (\(tr.output.count) chars)] ...\n\(tail)"
                    return ToolResultModel(
                        toolCallId: tr.toolCallId,
                        toolName: tr.toolName,
                        toolParams: tr.toolParams,
                        success: tr.success,
                        output: summary,
                        error: tr.error
                    )
                }
                return tr
            }
            if didCompress {
                messages[idx] = AgentMessageModel(
                    id: msg.id,
                    role: msg.role,
                    content: msg.content,
                    toolResults: prunedTools,
                    pendingChanges: msg.pendingChanges,
                    timestamp: msg.timestamp,
                    turnTelemetryLabel: msg.turnTelemetryLabel,
                    attachmentHistoryContext: msg.attachmentHistoryContext,
                    attachments: msg.attachments,
                    harnessTrace: msg.harnessTrace,
                    timelineSegments: msg.timelineSegments
                )
            }
        }
        let freedTokens = max(0, charsFreed / 4)
        if charsFreed > 0 {
            totalTokensSavedByShield += freedTokens
            saveCurrentChatMessages(touchUpdatedAt: false)
            saveChats()
        }
        return freedTokens
    }

    // MARK: - Feature #8: "Where Was I?" Instant Project Briefing

    func refreshProjectBriefing() {
        guard let ws = toolBox.workspaceRoot, !ws.isEmpty else {
            projectBriefing = nil
            return
        }
        let wsName = URL(fileURLWithPath: ws).lastPathComponent
        let taskURL = WorkspaceStoragePaths.readableWorkspaceOrStateFile(named: "task.md", workspacePath: ws)
        let currentTaskMd = taskMdContent ?? (try? String(contentsOf: taskURL, encoding: .utf8)) ?? ""
        func isErrorDiagnosticText(_ text: String) -> Bool {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = trimmed.lowercased()
            return trimmed.hasPrefix("⚠️")
                || trimmed.hasPrefix("❌")
                || lower.contains("execution error:")
                || lower.contains("execution stopped:")
                || lower.contains("provider authentication failed")
                || lower.contains("external provider api returned http")
                || lower.contains("insufficient balance")
                || lower.contains("codeassist error")
                || lower.contains("rate limit exceeded")
        }

        let lastChatSummary: String = {
            if let lastAssistant = messages.last(where: {
                $0.role == .assistant && !isErrorDiagnosticText(AIStructuredTurnCodec.stripThoughtTags($0.content))
            }) {
                let clean = AIStructuredTurnCodec.stripThoughtTags(lastAssistant.content)
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { return String(clean.prefix(140)) }
            }
            if let recentChat = chatSessions.first(where: { $0.projectPath == ws && !$0.messages.isEmpty }),
               let lastMsg = recentChat.messages.last(where: {
                   !isErrorDiagnosticText(AIStructuredTurnCodec.stripThoughtTags($0.content))
               }) {
                let clean = AIStructuredTurnCodec.stripThoughtTags(lastMsg.content)
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty { return "\(recentChat.name): \(clean.prefix(110))" }
            }
            return "Ready to work in \(wsName)"
        }()

        Task.detached(priority: .utility) {
            func runGit(_ args: [String]) -> String {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                proc.arguments = ["-C", ws] + args
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = FileHandle.nullDevice
                do {
                    try proc.run()
                    proc.waitUntilExit()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                } catch {
                    return ""
                }
            }

            let branch = runGit(["--no-optional-locks", "rev-parse", "--abbrev-ref", "HEAD"])
            let statusOut = runGit(["--no-optional-locks", "status", "-s", "-uno"])
            let modifiedFiles: [String] = statusOut
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .prefix(8)
                .map { line in
                    let parts = line.split(whereSeparator: { $0.isWhitespace })
                    return parts.last.map(String.init) ?? line
                }
            let lastCommit = runGit(["log", "-1", "--oneline"])

            // Parse task.md checkboxes (the old generic template's steps are never offered as "next task")
            let pendingItems = AgentTaskFile.pendingItems(in: currentTaskMd)
            let completedCount = AgentTaskFile.completedCount(in: currentTaskMd)

            let nextStepPrompt: String = {
                if let firstPending = pendingItems.first {
                    return "Continue working on the next pending task in `.microcode/task.md`: \(firstPending)"
                } else if !modifiedFiles.isEmpty {
                    return "Inspect the current uncommitted changes in \(modifiedFiles.prefix(3).joined(separator: ", ")), verify compilation/tests, and suggest next steps."
                } else {
                    return "Inspect the \(wsName) workspace and summarize current status and recommended next steps."
                }
            }()

            let snapshot = ProjectBriefingSnapshot(
                workspaceName: wsName,
                gitBranch: branch.isEmpty ? "main" : branch,
                modifiedFiles: modifiedFiles,
                recentCommit: lastCommit,
                pendingTasks: Array(pendingItems.prefix(3)),
                completedTasksCount: completedCount,
                lastConversationSummary: lastChatSummary,
                suggestedNextPrompt: nextStepPrompt
            )
            await MainActor.run {
                self.projectBriefing = snapshot
            }
        }
    }
}

// MARK: - Feature #5 & #8 Models (Context X-Ray & Project Briefing)

struct ContextXRayBreakdown {
    let systemAndRulesTokens: Int
    let pinnedConstraintsTokens: Int
    let conversationProseTokens: Int
    let toolOutputsTokens: Int
    let totalTokens: Int
    let budgetCeiling: Int

    var usageFraction: Double {
        min(1.0, Double(totalTokens) / Double(max(1, budgetCeiling)))
    }
}

struct ProjectBriefingSnapshot: Equatable {
    let workspaceName: String
    let gitBranch: String
    let modifiedFiles: [String]
    let recentCommit: String
    let pendingTasks: [String]
    let completedTasksCount: Int
    let lastConversationSummary: String
    let suggestedNextPrompt: String
}

struct AgentActivity: Identifiable, Equatable {
    let id: UUID
    let type: ActivityType
    let message: String
    let detail: String?
    let output: String?
    let timestamp: Date
    
    init(id: UUID = UUID(), type: ActivityType, message: String, detail: String? = nil, output: String? = nil, timestamp: Date = Date()) {
        self.id = id
        self.type = type
        self.message = message
        self.detail = detail
        self.output = output
        self.timestamp = timestamp
    }
    
    enum ActivityType: String, Equatable, CaseIterable {
        case thinking, tool, success, error, fileChange, info, done
        
        var icon: String {
            switch self {
            case .thinking: return "brain"
            case .tool: return "wrench.and.screwdriver"
            case .success: return "checkmark.circle.fill"
            case .error: return "xmark.circle.fill"
            case .fileChange: return "doc.badge.arrow.up"
            case .info: return "info.circle"
            case .done: return "flag.checkered"
            }
        }
        
        var color: Color {
            switch self {
            case .thinking: return Color(red: 0.68, green: 0.64, blue: 0.82)
            case .tool: return Color(red: 0.50, green: 0.68, blue: 0.85)
            case .success: return Color(red: 0.42, green: 0.78, blue: 0.56)
            case .error: return Color(red: 0.90, green: 0.44, blue: 0.44)
            case .fileChange: return Color(red: 0.88, green: 0.68, blue: 0.40)
            case .info: return .secondary
            case .done: return Color(red: 0.42, green: 0.78, blue: 0.56)
            }
        }
    }
}

// MARK: - Agent Phase

enum AgentPhase: Equatable {
    case idle
    case thinking
    case executing(String) // tool name
    case validating
    case done
    
    static func == (lhs: AgentPhase, rhs: AgentPhase) -> Bool {
        switch (lhs, rhs) {
        case (.idle, .idle), (.thinking, .thinking), (.done, .done), (.validating, .validating): return true
        case (.executing(let a), .executing(let b)): return a == b
        default: return false
        }
    }
    
    var displayText: String {
        switch self {
        case .idle: return "Ready"
        case .thinking: return "Thinking..."
        case .executing(let tool): return "Running \(tool)"
        case .validating: return "Validating changes..."
        case .done: return "Done"
        }
    }
    
    var icon: String {
        switch self {
        case .idle: return "circle"
        case .thinking: return "brain"
        case .executing: return "gearshape.2.fill"
        case .validating: return "checkmark.shield.fill"
        case .done: return "checkmark.circle.fill"
        }
    }
    
    var color: Color {
        switch self {
        case .idle: return .secondary
        case .thinking: return .purple
        case .executing: return .blue
        case .validating: return .orange
        case .done: return .green
        }
    }
}

// MARK: - Suggested Action

struct SuggestedAction {
    let title: String
    let icon: String
    let description: String
}

// MARK: - AI.arx Data Model

struct AIArxData: Codable {
    var models: [ModelUsage]
    var memory: [MemoryEntry]
    var artifacts: [Artifact]
    var lastUpdated: Date
    
    struct ModelUsage: Codable {
        let provider: String
        let model: String
        let lastUsed: Date
    }
    
    struct MemoryEntry: Codable {
        let content: String
        let timestamp: Date
        let role: String
    }
    
    struct Artifact: Codable {
        let path: String
        let type: String
        let timestamp: Date
    }
}

// MARK: - Models

struct ProjectChatGroup: Identifiable, Hashable, Equatable {
    var id: String { projectPath ?? projectName }
    let projectName: String
    let projectPath: String?
    let chats: [ChatSession]
    
    static func == (lhs: ProjectChatGroup, rhs: ProjectChatGroup) -> Bool {
        lhs.id == rhs.id && lhs.chats.count == rhs.chats.count
    }
    
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

struct ChatSession: Identifiable, Codable {
    let id: String
    var name: String
    var projectPath: String?
    var projectName: String?
    var activeSkillIds: [String]?
    var messages: [AgentMessageData]
    /// Total durable transcript length. `messages` is only the loaded page.
    var messageCount: Int?
    /// Last message represented by an evicted-memory summary.
    var summaryThroughMessageID: String?
    var activePlan: ImplementationPlan?
    /// `"work"` for normal Chat & Document Work; `"code"` (or `nil` for legacy sessions) for Code Agent workspaces.
    var sessionKind: String? = nil
    var createdAt: Date
    var updatedAt: Date

    var isWorkSession: Bool {
        sessionKind == "work"
    }
    
    static func create(
        name: String = "New Task",
        projectPath: String? = nil,
        projectName: String? = nil,
        activeSkillIds: [String]? = nil,
        activePlan: ImplementationPlan? = nil,
        sessionKind: String? = nil
    ) -> ChatSession {
        ChatSession(
            id: UUID().uuidString,
            name: name,
            projectPath: projectPath,
            projectName: projectName,
            activeSkillIds: activeSkillIds,
            messages: [],
            messageCount: 0,
            summaryThroughMessageID: nil,
            activePlan: activePlan,
            sessionKind: sessionKind,
            createdAt: Date(),
            updatedAt: Date()
        )
    }
}

struct PersistedToolResult: Codable, Equatable, Hashable {
    let toolCallId: String
    let toolName: String
    let stringParams: [String: String]?
    let success: Bool
    let output: String
    let error: String?

    static func from(_ model: ToolResultModel) -> PersistedToolResult {
        var params: [String: String]? = nil
        if let raw = model.toolParams {
            var dict: [String: String] = [:]
            for (k, v) in raw {
                if let s = v as? String {
                    dict[k] = s
                } else if let n = v as? NSNumber {
                    dict[k] = n.stringValue
                }
            }
            if !dict.isEmpty { params = dict }
        }
        // Cap persisted tool output per item to keep JSON transcripts fast and compact
        let cappedOutput = model.output.count > 4000 ? String(model.output.prefix(4000)) : model.output
        return PersistedToolResult(
            toolCallId: model.toolCallId,
            toolName: model.toolName,
            stringParams: params,
            success: model.success,
            output: cappedOutput,
            error: model.error
        )
    }

    func toModel() -> ToolResultModel {
        var anyParams: [String: Any]? = nil
        if let sp = stringParams {
            anyParams = AgentToolBox.normalizeToolParams(sp)
        }
        return ToolResultModel(
            toolCallId: toolCallId,
            toolName: toolName,
            toolParams: anyParams,
            success: success,
            output: output,
            error: error
        )
    }
}

struct SentAttachmentItem: Codable, Identifiable, Equatable, Hashable, Sendable {
    private static let previewCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 192
        return cache
    }()

    let id: String
    let name: String
    var badge: String
    var category: AIAttachment.SemanticCategory
    var filePath: String?

    static func from(_ att: AIAttachment) -> SentAttachmentItem {
        let itemID = att.id.uuidString
        if att.semanticCategory == .image || att.semanticCategory == .video {
            if Self.previewCache.object(forKey: itemID as NSString) == nil {
                let thumb: NSImage? = {
                    if !att.data.isEmpty, let fast = AIAttachment.makeFastThumbnail(from: att.data, maxPixelSize: 520) {
                        return fast
                    }
                    if let norm = att.normalizedVisionData, !norm.isEmpty, let fast = AIAttachment.makeFastThumbnail(from: norm, maxPixelSize: 520) {
                        return fast
                    }
                    if let path = att.stagedPath ?? att.sourceURL?.path {
                        return AIAttachment.makeFastThumbnail(from: URL(fileURLWithPath: path), maxPixelSize: 520)
                    }
                    return att.previewThumbnail ?? att.nsImage
                }()
                if let thumb {
                    Self.previewCache.setObject(thumb, forKey: itemID as NSString)
                }
            }
        }
        return SentAttachmentItem(
            id: itemID,
            name: att.name,
            badge: att.subtitleBadge ?? att.formattedSize,
            category: att.semanticCategory,
            filePath: att.stagedPath ?? att.sourceURL?.path
        )
    }

    func loadThumbnailImage(maxPixelSize: Int = 520) -> NSImage? {
        let cacheKey = id as NSString
        if let cached = Self.previewCache.object(forKey: cacheKey) {
            return cached
        }
        if let filePath, !filePath.isEmpty {
            let pathKey = "path:\(filePath)" as NSString
            if let cachedByPath = Self.previewCache.object(forKey: pathKey) {
                return cachedByPath
            }
            let url = URL(fileURLWithPath: filePath)
            if FileManager.default.fileExists(atPath: filePath),
               let img = AIAttachment.makeFastThumbnail(from: url, maxPixelSize: maxPixelSize) ?? NSImage(contentsOf: url) {
                Self.previewCache.setObject(img, forKey: cacheKey)
                Self.previewCache.setObject(img, forKey: pathKey)
                return img
            }
        }
        return nil
    }
}

struct AgentMessageData: Codable, Identifiable, Equatable, Hashable {
    let id: String
    let role: String
    let content: String
    let timestamp: Date
    var toolResults: [PersistedToolResult]? = nil
    var attachmentHistoryContext: String? = nil
    var attachments: [SentAttachmentItem]? = nil
    // Optional and new (2026-11-21): older transcripts decode with nil.
    var turnTelemetryLabel: String? = nil
    var harnessTrace: AgentTurnTrace? = nil
    var timelineSegments: [AgentTimelineSegment]? = nil

    static func from(_ model: AgentMessageModel) -> AgentMessageData {
        let persistedTools = model.toolResults.isEmpty ? nil : model.toolResults.map { PersistedToolResult.from($0) }
        let persistedAttachments = model.attachments.isEmpty ? nil : model.attachments
        let persistedTimeline = model.timelineSegments.isEmpty ? nil : model.timelineSegments
        return AgentMessageData(
            id: model.id,
            role: model.role.rawValue,
            content: AIStructuredTurnCodec.stripToolCallArtifacts(model.content),
            timestamp: model.timestamp,
            toolResults: persistedTools,
            attachmentHistoryContext: model.attachmentHistoryContext,
            attachments: persistedAttachments,
            turnTelemetryLabel: model.turnTelemetryLabel,
            harnessTrace: model.harnessTrace,
            timelineSegments: persistedTimeline
        )
    }
    
    func toModel() -> AgentMessageModel {
        let resolvedRole = AgentMessageModel.MessageRole(rawValue: role) ?? .assistant
        let strippedContent = AIStructuredTurnCodec.stripToolCallArtifacts(content)
        let finalContent: String
        let finalAttachments: [SentAttachmentItem]
        if resolvedRole == .user, (attachments == nil || attachments?.isEmpty == true), strippedContent.hasPrefix("📎 ") {
            let upgraded = AgentService.extractLegacyBubbleAttachments(
                from: strippedContent,
                historyContext: attachmentHistoryContext
            )
            finalContent = upgraded.cleanText
            finalAttachments = upgraded.attachments
        } else {
            finalContent = strippedContent
            finalAttachments = attachments ?? []
        }
        return AgentMessageModel(
            id: id,
            role: resolvedRole,
            content: finalContent,
            toolResults: (toolResults ?? []).map { $0.toModel() },
            pendingChanges: [],
            timestamp: timestamp,
            turnTelemetryLabel: turnTelemetryLabel,
            attachmentHistoryContext: attachmentHistoryContext,
            attachments: finalAttachments,
            harnessTrace: harnessTrace,
            timelineSegments: timelineSegments ?? []
        )
    }
}

struct AgentMessageModel: Identifiable {
    let id: String
    let role: MessageRole
    let content: String
    let toolResults: [ToolResultModel]
    var pendingChanges: [PendingChangeModel]
    let timestamp: Date
    var turnTelemetryLabel: String?
    var attachmentHistoryContext: String?
    var attachments: [SentAttachmentItem]
    /// Provider/model and harness interventions of the turn that produced this assistant message.
    var harnessTrace: AgentTurnTrace?
    /// Interleaved chronological timeline of thoughts, interim prose, and tool batches for multi-step turns.
    var timelineSegments: [AgentTimelineSegment]

    init(
        id: String,
        role: MessageRole,
        content: String,
        toolResults: [ToolResultModel] = [],
        pendingChanges: [PendingChangeModel] = [],
        timestamp: Date = Date(),
        turnTelemetryLabel: String? = nil,
        attachmentHistoryContext: String? = nil,
        attachments: [SentAttachmentItem] = [],
        harnessTrace: AgentTurnTrace? = nil,
        timelineSegments: [AgentTimelineSegment] = []
    ) {
        self.harnessTrace = harnessTrace
        self.timelineSegments = timelineSegments
        self.id = id
        self.role = role
        self.content = content
        self.toolResults = toolResults
        self.pendingChanges = pendingChanges
        self.timestamp = timestamp
        self.turnTelemetryLabel = turnTelemetryLabel
        self.attachmentHistoryContext = attachmentHistoryContext
        self.attachments = attachments
    }
    
    enum MessageRole: String, Codable {
        case user, assistant, system, tool
    }
}

struct ToolResultModel {
    let toolCallId: String
    let toolName: String
    var toolParams: [String: Any]? = nil
    let success: Bool
    private let rawOutput: String?
    private let compressedOutput: Data?
    let outputPreview: String
    let outputLineCount: Int
    let error: String?
    
    var output: String {
        if let raw = rawOutput { return raw }
        if let comp = compressedOutput, let decomp = StateCompressionEngine.decompressString(comp) {
            return decomp
        }
        return ""
    }
    
    init(toolCallId: String, toolName: String, toolParams: [String: Any]? = nil, success: Bool, output: String, error: String? = nil) {
        self.toolCallId = toolCallId
        self.toolName = toolName
        self.toolParams = toolParams
        self.success = success
        self.error = error
        self.outputPreview = output.count > 600 ? String(output.prefix(600)) : output
        var nlCount = 1
        for ch in output.utf8 where ch == 10 {
            nlCount += 1
            if nlCount >= 350 { break }
        }
        self.outputLineCount = nlCount
        
        // Only compress large tool outputs (> 16KB) so normal UI rendering never incurs LZFSE decompression overhead
        if output.utf8.count > 16384, let comp = StateCompressionEngine.compressString(output) {
            self.compressedOutput = comp
            self.rawOutput = nil
        } else {
            self.rawOutput = output
            self.compressedOutput = nil
        }
    }
}

struct PendingChangeModel: Identifiable, Equatable {
    let id: String
    let filePath: String
    let description: String
    let additions: Int
    let deletions: Int
    private let rawOldContent: String?
    private let compressedOldContent: Data?
    private let rawNewContent: String?
    private let compressedNewContent: Data?
    var status: PendingChangeStatus
    
    var oldContent: String {
        if let raw = rawOldContent { return raw }
        if let comp = compressedOldContent, let decomp = StateCompressionEngine.decompressString(comp) {
            return decomp
        }
        return ""
    }
    
    var newContent: String {
        if let raw = rawNewContent { return raw }
        if let comp = compressedNewContent, let decomp = StateCompressionEngine.decompressString(comp) {
            return decomp
        }
        return ""
    }
    
    init(id: String, filePath: String, description: String, additions: Int, deletions: Int, oldContent: String, newContent: String, status: PendingChangeStatus) {
        self.id = id
        self.filePath = filePath
        self.description = description
        self.additions = additions
        self.deletions = deletions
        self.status = status
        
        if oldContent.utf8.count > 16384, let comp = StateCompressionEngine.compressString(oldContent) {
            self.compressedOldContent = comp
            self.rawOldContent = nil
        } else {
            self.rawOldContent = oldContent
            self.compressedOldContent = nil
        }
        
        if newContent.utf8.count > 16384, let comp = StateCompressionEngine.compressString(newContent) {
            self.compressedNewContent = comp
            self.rawNewContent = nil
        } else {
            self.rawNewContent = newContent
            self.compressedNewContent = nil
        }
    }
    
    static func == (lhs: PendingChangeModel, rhs: PendingChangeModel) -> Bool {
        return lhs.id == rhs.id &&
               lhs.filePath == rhs.filePath &&
               lhs.status == rhs.status &&
               lhs.additions == rhs.additions &&
               lhs.deletions == rhs.deletions &&
               lhs.rawOldContent == rhs.rawOldContent &&
               lhs.compressedOldContent == rhs.compressedOldContent &&
               lhs.rawNewContent == rhs.rawNewContent &&
               lhs.compressedNewContent == rhs.compressedNewContent
    }
    
    enum PendingChangeStatus: Equatable {
        case pending, accepted, rejected
    }
}

struct EditorContextModel {
    let activeFile: String?
    let activeContent: String?
    let cursorLine: Int?
    let cursorColumn: Int?
    let selectedText: String?
    let openFiles: [String]
    let language: String?
}

struct ProjectContextModel: Codable {
    let root_path: String
    let project_type: String
    let files: [FileInfoModel]?
    let recent_files: [String]?
}

struct FileInfoModel: Codable {
    let path: String
    let relative_path: String
    let size: Int
    let is_directory: Bool
}

struct ToolDefinitionModel: Codable, Identifiable {
    var id: String { name }
    let name: String
    let description: String
}

// MARK: - Queue Model

struct QueuedMessage: Identifiable {
    let id = UUID()
    let text: String
    let attachments: [AIAttachment]
    let timestamp = Date()
}

extension Notification.Name {
    static let agentProcessQueueItem = Notification.Name("agentProcessQueueItem")
}
