//
//  AgentHarnessKit.swift
//  MicroCode
//
//  Shared building blocks for the secondary agent loops (Chat mode, Cmd-K inline edit, sub-agents,
//  notebook cell agent) so they run through MicroCode's own harness instead of forwarding a prompt:
//  - StreamPublishThrottle: coalesces streamed text publishes (~45 ms, adaptive for long text)
//  - AgentStreamTurn: one streaming model turn (native tool calls, idle watchdog, per-stream cancel key)
//  - ToolCallConcurrency: runs non-conflicting tool calls of one batch concurrently, results in call order
//  - AgentStallGuard: repeated-failure / repeated-batch / A<->B oscillation detection
//  - ReadOnlyToolCatalog + ReadOnlyAgentHarness: grounded read-only tool loop (files, search, web, MCP reads,
//    skills catalog + skill_engine match/read). Enforced by a locked PlanModeGate inside AgentToolBox.
//

import Foundation

// MARK: - Stream publish throttle

/// Coalesces high-frequency streamed text into at most one publish per interval. The latest text always wins,
/// and `flush()` publishes whatever is pending immediately (call it when the turn ends).
@MainActor
final class StreamPublishThrottle {
    private let baseInterval: TimeInterval
    private let publish: (String) -> Void
    private var lastPublishUptime: TimeInterval = 0
    private var pendingText: String?
    private var flushTask: Task<Void, Never>?

    init(baseInterval: TimeInterval = 0.045, publish: @escaping (String) -> Void) {
        self.baseInterval = baseInterval
        self.publish = publish
    }

    /// Longer texts cost more to lay out (Markdown), so they are published less often.
    private func interval(forUTF8Length length: Int) -> TimeInterval {
        if length > 16_384 { return max(baseInterval, 0.15) }
        if length > 4_096 { return max(baseInterval, 0.09) }
        return baseInterval
    }

    func submit(_ text: String) {
        pendingText = text
        let now = ProcessInfo.processInfo.systemUptime
        let wait = interval(forUTF8Length: text.utf8.count) - (now - lastPublishUptime)
        if wait <= 0 {
            flush()
            return
        }
        guard flushTask == nil else { return }
        let delayNs = UInt64(wait * 1_000_000_000)
        flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard let self, !Task.isCancelled else { return }
            self.flushTask = nil
            self.flush()
        }
    }

    func flush() {
        flushTask?.cancel()
        flushTask = nil
        guard let text = pendingText else { return }
        pendingText = nil
        lastPublishUptime = ProcessInfo.processInfo.systemUptime
        publish(text)
    }

    func cancel() {
        flushTask?.cancel()
        flushTask = nil
        pendingText = nil
    }
}

// MARK: - Streaming model turn

struct AgentStreamTurnOutcome: @unchecked Sendable {
    var text: String
    var toolCalls: [AIToolCall]
    var stopReason: AIStopReason?
    var error: String?
}

/// Mutable per-turn state shared by the AIClient callbacks and the watchdog (all touched on the main actor).
private final class AgentStreamTurnState: @unchecked Sendable {
    var text = ""
    var toolCalls: [AIToolCall] = []
    var stopReason: AIStopReason?
    let isCancelled: () -> Bool
    init(isCancelled: @escaping () -> Bool) { self.isCancelled = isCancelled }
}

private final class AgentStreamTurnGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<AgentStreamTurnOutcome, Never>?
    private var lastActivity = ProcessInfo.processInfo.systemUptime
    private var receivedFirstChunk = false

    init(_ continuation: CheckedContinuation<AgentStreamTurnOutcome, Never>) {
        self.continuation = continuation
    }

    func touch() {
        lock.lock()
        lastActivity = ProcessInfo.processInfo.systemUptime
        receivedFirstChunk = true
        lock.unlock()
    }

    func idleState() -> (pending: Bool, idleSeconds: TimeInterval, started: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (continuation != nil, ProcessInfo.processInfo.systemUptime - lastActivity, receivedFirstChunk)
    }

    @discardableResult
    func resume(_ outcome: AgentStreamTurnOutcome) -> Bool {
        lock.lock()
        guard let cont = continuation else { lock.unlock(); return false }
        continuation = nil
        lock.unlock()
        cont.resume(returning: outcome)
        return true
    }
}

@MainActor
enum AgentStreamTurn {
    /// Streams one model turn through `AIClient.sendMessage` (the same transport the main agent uses), with native
    /// tool calls and structured tool turns in `history`. `streamKey` scopes `AIClient.cancelStream(forChatId:)`
    /// to this stream only. `onToken` receives (delta, accumulated text) on the main actor.
    static func run(
        prompt: String,
        attachments: [AIAttachment] = [],
        systemPrompt: String?,
        history: [(role: String, content: String)],
        provider: StreamableAIProvider,
        model: String,
        apiKey: String,
        tools: [[String: Any]]?,
        streamKey: String,
        preFirstTokenTimeout: TimeInterval = 180,
        idleTimeout: TimeInterval = 90,
        isCancelled: @escaping () -> Bool = { false },
        onToken: @escaping (_ delta: String, _ fullText: String) -> Void
    ) async -> AgentStreamTurnOutcome {
        let state = AgentStreamTurnState(isCancelled: isCancelled)
        let key = streamKey
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<AgentStreamTurnOutcome, Never>) in
                let gate = AgentStreamTurnGate(continuation)
                let watchdog = Task { @MainActor in
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        if Task.isCancelled { break }
                        let idle = gate.idleState()
                        guard idle.pending else { break }
                        if state.isCancelled() {
                            AIClient.shared.cancelStream(forChatId: key)
                            gate.resume(AgentStreamTurnOutcome(text: state.text, toolCalls: state.toolCalls, stopReason: state.stopReason, error: "Generation stopped by user."))
                            break
                        }
                        let limit = idle.started ? idleTimeout : preFirstTokenTimeout
                        if idle.idleSeconds > limit {
                            AIClient.shared.cancelStream(forChatId: key)
                            gate.resume(AgentStreamTurnOutcome(
                                text: state.text, toolCalls: state.toolCalls, stopReason: state.stopReason,
                                error: "Stream connection timed out (no data received for \(Int(idle.idleSeconds))s)."
                            ))
                            break
                        }
                    }
                }
                AgentExecutionContext.$chatId.withValue(key) {
                    AIClient.shared.sendMessage(
                        prompt: prompt,
                        attachments: attachments,
                        systemPrompt: systemPrompt,
                        conversationHistory: history,
                        provider: provider,
                        model: model,
                        apiKey: apiKey,
                        tools: tools,
                        onToken: { token in
                            gate.touch()
                            guard !token.isEmpty else { return }
                            state.text += token
                            onToken(token, state.text)
                        },
                        onToolCall: { call in
                            gate.touch()
                            state.toolCalls.append(call)
                        },
                        onStopReason: { reason in
                            state.stopReason = reason
                        },
                        onComplete: { fullText in
                            watchdog.cancel()
                            let resolved = state.text.isEmpty ? fullText : state.text
                            gate.resume(AgentStreamTurnOutcome(text: resolved, toolCalls: state.toolCalls, stopReason: state.stopReason, error: nil))
                        },
                        onError: { error in
                            watchdog.cancel()
                            gate.resume(AgentStreamTurnOutcome(text: state.text, toolCalls: state.toolCalls, stopReason: state.stopReason, error: error))
                        }
                    )
                }
            }
        } onCancel: {
            Task { @MainActor in AIClient.shared.cancelStream(forChatId: key) }
        }
    }

    /// Canonical tool names/arguments (same normalization the main agent applies).
    static func normalized(_ calls: [AIToolCall]) -> [AIToolCall] {
        calls.map { tc in
            AIToolCall(
                id: tc.id,
                name: AgentToolBox.normalizeToolName(tc.name),
                arguments: AgentToolBox.normalizeToolParams(tc.arguments),
                thoughtSignature: tc.thoughtSignature
            )
        }
    }

    /// `<tool_call>{"name": …, "arguments": {…}}</tool_call>` emitted as text by models/bridges without native
    /// function calling. Side-effect free (unlike the swarm parser, it never posts contracts or messages).
    static func parseTextToolCalls(_ text: String) -> [AIToolCall] {
        guard text.contains("<tool_call"),
              let regex = try? NSRegularExpression(pattern: #"<tool_call>\s*(\{[\s\S]*?\})\s*</tool_call>"#, options: [.caseInsensitive]) else {
            return []
        }
        let ns = text as NSString
        var calls: [AIToolCall] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let json = ns.substring(with: match.range(at: 1))
            guard let data = json.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let name = obj["name"] as? String else { continue }
            let args = (obj["arguments"] as? [String: Any]) ?? (obj["params"] as? [String: Any]) ?? [:]
            calls.append(AIToolCall(id: "tc_\(UUID().uuidString.prefix(8))", name: name, arguments: args))
        }
        return normalized(calls)
    }

    /// History budget for iterative compaction (local KV windows are small).
    static func historyBudget(for provider: StreamableAIProvider) -> Int {
        provider == .local ? 18_000 : 120_000
    }
}

// MARK: - Tool call concurrency

struct ToolExecutionRecord: @unchecked Sendable {
    let index: Int
    let call: AIToolCall
    let output: String
    let success: Bool
    let durationMs: Int
}

private final class ToolExecutorBox: @unchecked Sendable {
    let run: @MainActor (AIToolCall) async -> (output: String, success: Bool)
    init(_ run: @escaping @MainActor (AIToolCall) async -> (output: String, success: Bool)) { self.run = run }
}

enum ToolCallConcurrency {
    enum Access {
        /// `paths == nil` reads the whole workspace (search/list); an empty array touches no workspace file.
        case read(paths: [String]?)
        case write(paths: [String])
        case exclusive
    }

    private static let metaTools: Set<String> = ["create_plan", "agent_plan", "send_message", "manage_subagents"]
    private static let extraReadOnlyTools: Set<String> = ["cell_list", "cell_read"]
    private static let pathKeys = ["path", "file_path", "directory", "old_path", "new_path", "source_path", "output_path", "TargetFile", "AbsolutePath"]

    static func isReadOnly(_ rawName: String) -> Bool {
        let name = AgentExecutionEvidence.normalize(rawName)
        return (PlanModePolicy.readOnlyTools.contains(name) && !metaTools.contains(name)) || extraReadOnlyTools.contains(name)
    }

    private static func paths(in args: [String: Any], workspaceRoot: String?) -> [String] {
        var raw: [String] = []
        for key in pathKeys {
            if let value = args[key] as? String, !value.isEmpty { raw.append(value) }
        }
        if let list = args["paths"] as? String {
            raw.append(contentsOf: list.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        } else if let list = args["paths"] as? [String] {
            raw.append(contentsOf: list)
        }
        return raw.map { path in
            let expanded = NSString(string: path).expandingTildeInPath
            if expanded.hasPrefix("/") { return conflictKey(URL(fileURLWithPath: expanded)) }
            // Unresolvable relative path: a key no other call can share would hide a real conflict, so use the bare
            // name lowercased (same file via another spelling still collides).
            guard let root = workspaceRoot, !root.isEmpty else { return expanded.lowercased() }
            return conflictKey(URL(fileURLWithPath: root).appendingPathComponent(expanded))
        }
    }

    /// Same file -> same key: resolves symlinks and folds case (APFS is case-insensitive by default). A false
    /// conflict only costs concurrency; a missed one loses a write.
    static func conflictKey(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
    }

    static func access(for call: AIToolCall, workspaceRoot: String?) -> Access {
        let name = AgentExecutionEvidence.normalize(call.name)
        let args = call.arguments
        if isReadOnly(name) {
            let p = paths(in: args, workspaceRoot: workspaceRoot)
            return .read(paths: p.isEmpty ? nil : p)
        }
        if name == "skill_engine" {
            let action = (args["action"] as? String ?? "match").lowercased()
            return ["match", "read", "search", "list"].contains(action) ? .read(paths: []) : .exclusive
        }
        if name == "shell" {
            let command = args["command"] as? String ?? ""
            return AgentToolBox.isReadOnlyShellCommand(command) ? .read(paths: nil) : .exclusive
        }
        if name.hasPrefix("mcp__") {
            let readStyle = PlanModePolicy.isAllowedWhileLocked(toolName: name, arguments: args, isReadOnlyShell: { _ in false })
            return readStyle ? .read(paths: []) : .exclusive
        }
        // File edits on known paths may run beside edits/reads of other files; notebook-cell and every other
        // mutating or unknown tool runs alone (shared notebook/process/UI state).
        if ["file_write", "replace_in_file", "multi_replace_in_file", "patch_file"].contains(name) {
            let p = paths(in: args, workspaceRoot: workspaceRoot)
            return p.isEmpty ? .exclusive : .write(paths: p)
        }
        return .exclusive
    }

    private static func overlaps(_ a: [String], _ b: [String]) -> Bool {
        for x in a {
            for y in b where x == y || x.hasPrefix(y + "/") || y.hasPrefix(x + "/") {
                return true
            }
        }
        return false
    }

    static func conflicts(_ a: Access, _ b: Access) -> Bool {
        switch (a, b) {
        case (.exclusive, _), (_, .exclusive):
            return true
        case (.read, .read):
            return false
        case (.read(let r), .write(let w)), (.write(let w), .read(let r)):
            guard let r else { return true }
            return overlaps(r, w)
        case (.write(let x), .write(let y)):
            return overlaps(x, y)
        }
    }

    /// Ordered waves: a call joins the current wave only if it conflicts with nothing in it, so conflicting calls
    /// keep their relative order. Exclusive calls run alone.
    static func waves(for calls: [AIToolCall], workspaceRoot: String?) -> [[Int]] {
        var result: [[Int]] = []
        var current: [Int] = []
        var currentAccess: [Access] = []
        for (index, call) in calls.enumerated() {
            let access = access(for: call, workspaceRoot: workspaceRoot)
            if currentAccess.contains(where: { conflicts($0, access) }) {
                result.append(current)
                current = []
                currentAccess = []
            }
            current.append(index)
            currentAccess.append(access)
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// Executes `calls` wave by wave; calls inside a wave run concurrently (at most `maxConcurrency` at a time).
    /// Records come back in the original call order. `onFinish` fires on the main actor as each call completes.
    @MainActor
    static func execute(
        _ calls: [AIToolCall],
        workspaceRoot: String?,
        maxConcurrency: Int = 6,
        isCancelled: () -> Bool = { false },
        onStart: ((Int, AIToolCall) -> Void)? = nil,
        onFinish: ((ToolExecutionRecord) -> Void)? = nil,
        run: @escaping @MainActor (AIToolCall) async -> (output: String, success: Bool)
    ) async -> [ToolExecutionRecord] {
        let box = ToolExecutorBox(run)
        var records: [ToolExecutionRecord] = []
        records.reserveCapacity(calls.count)
        for wave in waves(for: calls, workspaceRoot: workspaceRoot) {
            if isCancelled() || Task.isCancelled { break }
            var start = 0
            while start < wave.count {
                let slice = Array(wave[start..<min(wave.count, start + max(1, maxConcurrency))])
                start += slice.count
                for index in slice { onStart?(index, calls[index]) }
                if slice.count == 1, let index = slice.first {
                    let began = Date()
                    let result = await box.run(calls[index])
                    let record = ToolExecutionRecord(index: index, call: calls[index], output: result.output, success: result.success,
                                                     durationMs: max(1, Int(Date().timeIntervalSince(began) * 1000)))
                    records.append(record)
                    onFinish?(record)
                    continue
                }
                await withTaskGroup(of: ToolExecutionRecord.self) { group in
                    for index in slice {
                        let call = calls[index]
                        group.addTask { @MainActor in
                            let began = Date()
                            let result = await box.run(call)
                            return ToolExecutionRecord(index: index, call: call, output: result.output, success: result.success,
                                                       durationMs: max(1, Int(Date().timeIntervalSince(began) * 1000)))
                        }
                    }
                    for await record in group {
                        records.append(record)
                        onFinish?(record)
                    }
                }
            }
        }
        return records.sorted { $0.index < $1.index }
    }
}

// MARK: - Stall guard

/// Same circuit breakers as the main agent loop: identical failure repeated (warn at 3, stop at 5), identical
/// batch repeated 4 times, or an A<->B oscillation across 6 batches.
struct AgentStallGuard {
    enum Verdict: Equatable {
        case ok
        case warn(String)
        case stop(String)
    }

    private var lastFailureSignature: String?
    private var identicalFailureCount = 0
    private var recentBatches: [String] = []

    static func signature(of call: AIToolCall) -> String {
        let args: String = {
            guard JSONSerialization.isValidJSONObject(call.arguments),
                  let data = try? JSONSerialization.data(withJSONObject: call.arguments, options: [.sortedKeys]) else {
                return "\(call.arguments.keys.sorted())"
            }
            return String(data: data, encoding: .utf8) ?? ""
        }()
        return "\(call.name)|\(args)"
    }

    private static func failureSignature(name: String, output: String) -> String {
        let head = String(output.lowercased().prefix(200))
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: head.unicodeScalars.filter { !CharacterSet.decimalDigits.contains($0) })
        return name + "|" + String(scalars)
    }

    mutating func record(calls: [AIToolCall], results: [(name: String, output: String, success: Bool)]) -> Verdict {
        var verdict: Verdict = .ok
        if let failure = results.first(where: { !$0.success }) {
            let sig = Self.failureSignature(name: failure.name, output: failure.output)
            if sig == lastFailureSignature {
                identicalFailureCount += 1
            } else {
                lastFailureSignature = sig
                identicalFailureCount = 1
            }
            if identicalFailureCount >= 5 {
                return .stop("Stall guard: `\(failure.name)` failed with the same error \(identicalFailureCount) times in a row.")
            }
            if identicalFailureCount >= 3 {
                verdict = .warn("STALL GUARD WARNING: `\(failure.name)` failed with the exact same error \(identicalFailureCount) times in a row. Stop repeating it; diagnose the root cause or change strategy.")
            }
        } else {
            lastFailureSignature = nil
            identicalFailureCount = 0
        }

        let fingerprint = calls.map(Self.signature(of:)).joined(separator: "||")
        recentBatches.append(fingerprint)
        if recentBatches.count > 12 { recentBatches.removeFirst(recentBatches.count - 12) }
        if recentBatches.count >= 4, Set(recentBatches.suffix(4)).count == 1 {
            return .stop("Stall guard: the identical tool batch was repeated 4 times without progress.")
        }
        if recentBatches.count >= 6 {
            let t = Array(recentBatches.suffix(6))
            if t[0] == t[2], t[2] == t[4], t[1] == t[3], t[3] == t[5], t[0] != t[1] {
                return .stop("Stall guard: detected an A <-> B oscillating tool cycle across 6 steps with no progress.")
            }
        }
        return verdict
    }
}

// MARK: - Read-only tool catalog

@MainActor
enum ReadOnlyToolCatalog {
    private static let excludedMetaTools: Set<String> = ["create_plan", "agent_plan", "send_message", "manage_subagents"]
    static let skillReadActions: Set<String> = ["match", "read"]
    /// Tools that reach the network: never offered where there is no approval prompt.
    static let silentModeExcludedTools: Set<String> = ["web_fetch", "web_search"]

    /// Mirrors `ToolApprovalManager.requestApproval`: true when the tool runs without showing an approval prompt.
    static func runsWithoutApprovalPrompt(_ name: String) -> Bool {
        let manager = ToolApprovalManager.shared
        if manager.mode == .yolo { return true }
        let risk = manager.classifyRisk(toolName: name, arguments: [:])
        return manager.mode != .safe && risk != .critical && (manager.alwaysAllowedTools.contains(name) || (manager.mode == .smart && risk == .safe))
    }

    /// Read-only schemas from the live tool registry: file read/search/list, LSP/diagnostics/git reads, web
    /// lookup, read-style MCP tools routed for this prompt, and `skill_engine` limited to match/read.
    /// `silentApprovalOnly` keeps only tools that never raise an approval prompt (for UI without the prompt).
    static func schemas(forPrompt prompt: String, silentApprovalOnly: Bool, maxExternalMCPTools: Int = 8) -> [[String: Any]] {
        let eagerExternal = ExternalMCPManager.shared.eagerExternalToolNames(forPrompt: prompt, maxExternalTools: maxExternalMCPTools)
            .union(ExternalMCPManager.shared.explicitlyMountedTools)
        return AgentToolBox.shared.toolSchemas().compactMap { schema -> [String: Any]? in
            guard let name = schema["name"] as? String, !excludedMetaTools.contains(name) else { return nil }
            let allowed: Bool
            if name == "skill_engine" || PlanModePolicy.readOnlyTools.contains(name) {
                allowed = true
            } else if name.hasPrefix("mcp__") {
                let routed = name.hasPrefix("mcp__local__") || eagerExternal.contains(name)
                allowed = routed && PlanModePolicy.isAllowedWhileLocked(toolName: name, arguments: [:], isReadOnlyShell: { _ in false })
            } else {
                allowed = false
            }
            guard allowed else { return nil }
            if silentApprovalOnly {
                // No approval UI here (Cmd-K), so file text steering the model could otherwise read a secret and send
                // it out unprompted: no network tools and no external MCP tools at all, only local read tools.
                if silentModeExcludedTools.contains(name) { return nil }
                if name.hasPrefix("mcp__") && !name.hasPrefix("mcp__local__") { return nil }
                if !runsWithoutApprovalPrompt(name) { return nil }
            }
            return name == "skill_engine" ? restrictedSkillEngineSchema(schema) : schema
        }
    }

    private static func restrictedSkillEngineSchema(_ schema: [String: Any]) -> [String: Any] {
        var copy = schema
        copy["description"] = "Agent Skills: rank installed skills for a need ('match') or load a skill's full instructions by exact id ('read'). Read-only in this mode."
        copy["parameters"] = [
            "type": "object",
            "properties": [
                "action": [
                    "type": "string",
                    "description": "'match' or 'read'",
                    "enum": Array(skillReadActions).sorted()
                ] as [String: Any],
                "query": [
                    "type": "string",
                    "description": "For 'match': what the task needs. For 'read': the exact skill id from <available_skills> or match results."
                ] as [String: Any]
            ] as [String: Any],
            "required": ["action"]
        ] as [String: Any]
        return copy
    }

    /// Nil when the call may run in read-only mode; otherwise the message returned to the model.
    static func rejectionReason(for call: AIToolCall, permittedNames: Set<String>) -> String? {
        guard permittedNames.contains(call.name) else {
            return "`\(call.name)` is not available here: this mode is read-only (no file edits, no commands). Use the provided read/search tools, or ask the user to switch to Agent mode for changes."
        }
        if call.name == "skill_engine" {
            let action = (call.arguments["action"] as? String ?? "match").lowercased()
            guard skillReadActions.contains(action) else {
                return "skill_engine `\(action)` is not available in read-only mode. Use action 'match' or 'read'."
            }
        }
        if !PlanModePolicy.isAllowedWhileLocked(toolName: call.name, arguments: call.arguments, isReadOnlyShell: AgentToolBox.isReadOnlyShellCommand) {
            return PlanModePolicy.lockedMessage(toolName: call.name)
        }
        return nil
    }

    /// Arguments as the tool expects them (skill_engine defaults to 'match', which the tool itself also does).
    static func preparedArguments(for call: AIToolCall) -> [String: Any] {
        var args = call.arguments
        if call.name == "skill_engine", (args["action"] as? String ?? "").isEmpty {
            args["action"] = "match"
        }
        return args
    }
}

// MARK: - Read-only agent harness

struct ReadOnlyHarnessRequest {
    var systemPrompt: String?
    var history: [(role: String, content: String)]
    var prompt: String
    var attachments: [AIAttachment] = []
    var provider: StreamableAIProvider
    var model: String
    var apiKey: String
    var toolsEnabled: Bool = true
    var silentApprovalOnly: Bool = false
    /// Text used to route MCP tools (usually the user's request).
    var routingQuery: String
    var workspaceRoot: String?
    /// Scopes AIClient stream cancellation (chat id for Chat mode so Stop cancels it).
    var streamKey: String
    var maxSteps: Int = 24
    var toolOutputBudget: Int = 12_000
}

struct ReadOnlyHarnessResult {
    var text: String
    var toolResults: [ToolResultModel]
    var error: String?
    var cancelled: Bool
    var steps: Int
}

@MainActor
enum ReadOnlyAgentHarness {
    /// Grounded answer loop: streams the model, runs read-only tool calls (concurrently) through AgentToolBox with
    /// a locked PlanModeGate (so nothing can write or execute even if a tool is mis-classified), feeds results
    /// back as native structured tool turns, compacts history by token budget, and stops on stall or step budget.
    static func run(
        _ request: ReadOnlyHarnessRequest,
        isCancelled: @escaping () -> Bool,
        onText: @escaping (String) -> Void,
        onToolActivity: @escaping (_ results: [ToolResultModel], _ running: String?) -> Void = { _, _ in }
    ) async -> ReadOnlyHarnessResult {
        let optimizer = TokenOptimizer.shared
        let tools = request.toolsEnabled
            ? ReadOnlyToolCatalog.schemas(forPrompt: request.routingQuery, silentApprovalOnly: request.silentApprovalOnly)
            : []
        let permitted = Set(tools.compactMap { $0["name"] as? String })
        let budget = AgentStreamTurn.historyBudget(for: request.provider)
        let readOnlyGate = PlanModeGate() // locked: AgentToolBox refuses every non-read tool
        // Text attachments are inlined into the first request only; later tool-result turns keep the media
        // (so the model never goes blind) without re-sending the text payload every step.
        let followUpAttachments: [AIAttachment] = request.attachments.map { item in
            var copy = item
            copy.includeInlineTextInProviderPayload = false
            return copy
        }
        let workspace = request.workspaceRoot

        var transcript = optimizer.compressHistory(request.history, budget: budget)
        transcript.append((role: "user", content: request.prompt))

        var toolResults: [ToolResultModel] = []
        var stallGuard = AgentStallGuard()
        var cache: [String: (output: String, success: Bool)] = [:]
        var lastVisible = ""
        var carried = "" // text from max-token continuations
        var continuations = 0
        var forceFinal = false
        var step = 0

        let throttle = StreamPublishThrottle { text in onText(text) }
        defer { throttle.cancel() }

        func result(_ text: String, error: String? = nil, cancelled: Bool = false) -> ReadOnlyHarnessResult {
            ReadOnlyHarnessResult(text: text, toolResults: toolResults, error: error, cancelled: cancelled, steps: step)
        }

        while true {
            if isCancelled() || Task.isCancelled { return result(carried + lastVisible, cancelled: true) }
            step += 1
            if step > 1 {
                transcript = optimizer.compressIterativeToolHistory(transcript, budget: budget, pinnedObjective: request.routingQuery)
            }
            let nextPrompt = transcript.last?.content ?? request.prompt
            let prior = transcript.count > 1 ? Array(transcript.dropLast()) : []
            let prefix = carried

            let outcome = await AgentStreamTurn.run(
                prompt: nextPrompt,
                attachments: step == 1 ? request.attachments : followUpAttachments,
                systemPrompt: request.systemPrompt,
                history: prior,
                provider: request.provider,
                model: request.model,
                apiKey: request.apiKey,
                tools: tools.isEmpty ? nil : tools,
                streamKey: request.streamKey,
                isCancelled: isCancelled,
                onToken: { _, full in
                    throttle.submit(prefix + AIStructuredTurnCodec.stripToolCallArtifacts(full))
                }
            )
            throttle.cancel()

            if isCancelled() || Task.isCancelled {
                let partial = AIStructuredTurnCodec.stripToolCallArtifacts(outcome.text).trimmingCharacters(in: .whitespacesAndNewlines)
                return result(carried + (partial.isEmpty ? lastVisible : partial), cancelled: true)
            }

            var calls = AgentStreamTurn.normalized(outcome.toolCalls)
            if calls.isEmpty && !tools.isEmpty {
                calls = AgentStreamTurn.parseTextToolCalls(outcome.text)
            }
            let visible = AIStructuredTurnCodec.stripToolCallArtifacts(outcome.text).trimmingCharacters(in: .whitespacesAndNewlines)

            if let error = outcome.error {
                let text = carried + (visible.isEmpty ? lastVisible : visible)
                onText(text)
                return result(text, error: error)
            }

            if calls.isEmpty || forceFinal {
                if calls.isEmpty, outcome.stopReason == .maxTokens, continuations < 2, !visible.isEmpty {
                    // Output limit hit mid-answer: ask the model to continue instead of returning a cut answer.
                    continuations += 1
                    carried += visible
                    transcript.append((role: "assistant", content: visible))
                    transcript.append((role: "user", content: "Continue exactly where you left off. Do not repeat earlier text."))
                    onText(carried)
                    continue
                }
                var final = carried + (visible.isEmpty ? lastVisible : visible)
                if final.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && forceFinal {
                    final = "I gathered context with \(toolResults.count) read-only tool call(s) but stopped before a final answer (step budget or stall guard). Please narrow the question or continue."
                }
                onText(final)
                return result(final)
            }

            if !visible.isEmpty {
                lastVisible = visible
                onText(carried + visible)
            }
            transcript.append((role: "assistant", content: AIStructuredTurnCodec.encodeAssistantTurn(text: visible, toolCalls: calls)))

            var running: Set<String> = []
            let records = await ToolCallConcurrency.execute(
                calls,
                workspaceRoot: workspace,
                isCancelled: isCancelled,
                onStart: { _, call in
                    running.insert(call.name)
                    onToolActivity(toolResults, call.name)
                },
                onFinish: { record in
                    running.remove(record.call.name)
                    toolResults.append(ToolResultModel(
                        toolCallId: record.call.id,
                        toolName: record.call.name,
                        toolParams: record.call.arguments,
                        success: record.success,
                        output: record.output,
                        error: record.success ? nil : record.output
                    ))
                    onToolActivity(toolResults, running.first)
                },
                run: { call in
                    if let reason = ReadOnlyToolCatalog.rejectionReason(for: call, permittedNames: permitted) {
                        return (reason, false)
                    }
                    let signature = AgentStallGuard.signature(of: call)
                    if let hit = cache[signature] { return hit }
                    let args = ReadOnlyToolCatalog.preparedArguments(for: call)
                    let hook = await MultiPlatformRulesEngine.shared.executeHooks(
                        stage: .preTool,
                        toolName: call.name,
                        filePath: (args["path"] as? String) ?? (args["file_path"] as? String),
                        workspaceRoot: workspace ?? ""
                    )
                    guard hook.allowed else {
                        return (hook.feedback.isEmpty ? "Blocked by pre_tool hook" : hook.feedback, false)
                    }
                    do {
                        let raw = try await AgentExecutionContext.$workspaceRoot.withValue(workspace) {
                            try await AgentExecutionContext.$planModeGate.withValue(readOnlyGate) {
                                try await AgentToolBox.shared.execute(call.name, params: args)
                            }
                        }
                        let output = optimizer.compressToolOutput(raw, toolName: call.name, budget: request.toolOutputBudget)
                        cache[signature] = (output, true)
                        return (output, true)
                    } catch {
                        return (error.localizedDescription, false)
                    }
                }
            )
            onToolActivity(toolResults, nil)
            if isCancelled() || Task.isCancelled { return result(carried + lastVisible, cancelled: true) }

            var directives: [String] = []
            switch stallGuard.record(calls: calls, results: records.map { (name: $0.call.name, output: $0.output, success: $0.success) }) {
            case .ok:
                break
            case .warn(let message):
                directives.append(message)
            case .stop(let message):
                directives.append(message + " Do not call more tools: answer now with what you have.")
                forceFinal = true
            }
            if step >= request.maxSteps && !forceFinal {
                directives.append("Step budget reached (\(step) steps). Do not call more tools: answer now using the information gathered.")
                forceFinal = true
            }
            let structured = records.map {
                AIStructuredToolResult(toolCallId: $0.call.id, name: $0.call.name, output: $0.output, success: $0.success)
            }
            transcript.append((role: "user", content: AIStructuredTurnCodec.encodeToolResultsTurn(
                results: structured,
                directive: directives.joined(separator: "\n")
            )))
        }
    }
}
