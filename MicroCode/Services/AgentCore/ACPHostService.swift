//
//  ACPHostService.swift
//  MicroCode
//
//  ACP Host Service — Spawns and manages external coding agents (Claude Code, Codex, Gemini CLI, Qwen Code,
//  OpenCode, Goose, AGY, Aider, …). Real Agent Client Protocol (JSON-RPC 2.0 over stdio) is used whenever an
//  ACP adapter is installed; the vendor headless CLI stream is the fallback.
//

import Foundation
import SwiftUI
import Combine
import MicroCodeAgentKit

// MARK: - ACP Managed Terminal (ACP v1 `terminal/*` Bidirectional Support)

final class ACPManagedTerminal: @unchecked Sendable {
    let id: String
    let process: ACPSpawnedProcess
    private let lock = NSLock()
    private var buffer = Data()
    private var truncated = false
    private let byteLimit: Int

    /// Retention when the agent does not pass `outputByteLimit`.
    static let defaultByteLimit = 1_000_000

    init(id: String, process: ACPSpawnedProcess, outputByteLimit: Int?) {
        self.id = id
        self.process = process
        self.byteLimit = max(1, outputByteLimit ?? Self.defaultByteLimit)
        process.stdoutHandle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return } // EOF: stop, or the handler spins at 100% CPU
            self?.appendOutput(data)
        }
    }

    /// Keeps at most `byteLimit` bytes, dropping the oldest output at a UTF-8 character boundary.
    private func appendOutput(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        buffer.append(data)
        guard buffer.count > byteLimit else { return }
        var cut = buffer.startIndex + (buffer.count - byteLimit)
        while cut < buffer.endIndex, buffer[cut] & 0xC0 == 0x80 { cut += 1 }
        buffer = Data(buffer[cut...])
        truncated = true
    }

    /// Output retained so far and whether earlier output was dropped to honor the byte limit.
    func snapshot() -> (output: String, truncated: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (String(decoding: buffer, as: UTF8.self), truncated)
    }

    func currentOutput() -> String { snapshot().output }

    /// ACP `TerminalExitStatus` (`exitCode` / `signal`), nil while the command is still running.
    var exitStatusPayload: [String: Any]? {
        guard !process.isRunning else { return nil }
        return [
            "exitCode": process.exitCode.map { Int($0) as Any } ?? NSNull(),
            "signal": process.terminationSignal.map { Self.signalName($0) as Any } ?? NSNull()
        ]
    }

    static func signalName(_ signal: Int32) -> String {
        switch signal {
        case SIGHUP: return "SIGHUP"
        case SIGINT: return "SIGINT"
        case SIGQUIT: return "SIGQUIT"
        case SIGABRT: return "SIGABRT"
        case SIGKILL: return "SIGKILL"
        case SIGSEGV: return "SIGSEGV"
        case SIGPIPE: return "SIGPIPE"
        case SIGTERM: return "SIGTERM"
        default: return "SIG\(signal)"
        }
    }

    /// `terminal/kill`: stop the command (whole process group); output stays readable until release.
    func stop() {
        process.terminate(gracePeriod: 1.5)
    }

    /// `terminal/release`: kill if still running and stop reading.
    func release() {
        process.terminate(gracePeriod: 1.5)
        process.stdoutHandle.readabilityHandler = nil
    }
}

/// Thread-safe tail of an agent's stderr (read on a background queue, inspected on main when needed).
final class ACPStderrLog: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""
    private let limit = 8000

    func append(_ chunk: String) {
        lock.lock()
        text += chunk
        if text.count > limit { text = String(text.suffix(limit / 2)) }
        lock.unlock()
    }

    var contents: String {
        lock.lock(); defer { lock.unlock() }
        return text
    }

    func reset() {
        lock.lock(); text = ""; lock.unlock()
    }
}

// MARK: - ACP Agent Session

/// Represents an active connection to an external coding agent
@MainActor
class ACPAgentSession: ObservableObject, Identifiable {
    let id: UUID
    private(set) var config: ACPAgentConfig

    @Published var state: ACPConnectionState = .disconnected
    /// Recent stream events (bounded ring: the oldest events are dropped past `maxRetainedEvents`).
    @Published var events: [ACPStreamEvent] = []
    @Published var streamingText: String = ""
    @Published var pendingPermissions: [ACPPermissionRequest] = []
    @Published var sessionId: String?
    @Published var model: String?
    @Published var elapsedSeconds: Int = 0

    // MARK: Agent-reported session configuration (ACP `session/new` / `load` / `resume` + updates)

    /// Models exactly as the agent reported them (`models.availableModels` or the model config option).
    @Published private(set) var availableModels: [ACPSessionModel] = []
    @Published private(set) var currentModelId: String?
    @Published private(set) var availableModes: [ACPSessionMode] = []
    @Published private(set) var currentModeId: String?
    @Published private(set) var configOptions: [ACPConfigOption] = []
    @Published private(set) var availableCommands: [ACPAvailableCommand] = []
    /// How the current / last process runs, e.g. "ACP · claude-code-acp" or "Headless CLI · claude".
    @Published private(set) var transportLabel: String?
    /// True while the current / last process speaks real ACP.
    @Published private(set) var isUsingACPTransport: Bool = false

    static let maxRetainedEvents = 1500
    /// How long `stop()` waits for the agent's `stopReason` after `session/cancel`.
    static let cancelGracePeriod: TimeInterval = 1.5
    /// Bound for the `initialize` / `session/new` / `session/resume` handshake requests.
    static let handshakeTimeout: TimeInterval = 30

    private var spawned: ACPSpawnedProcess?
    private var stdoutPump: ACPStdoutPump?
    private let stderrLog = ACPStderrLog()
    private var timer: Timer?
    private var taskStartTime: Date?
    private var managedTerminals: [String: ACPManagedTerminal] = [:]

    /// Continuation for streaming events to async consumers
    private var eventContinuation: AsyncStream<ACPStreamEvent>.Continuation?
    private var streamGeneration: UInt64 = 0
    private var stoppingGeneration: UInt64?
    private var stopGraceTask: Task<Void, Never>?
    private var codexCompletion: ACPTaskResult?
    private var processGeneration = UUID()
    private var pendingLaunchToken: UUID?
    private var jsonRpcIdCounter: Int = 1
    private var activeWorkspacePath: String = ""

    private enum ModelControl: Equatable {
        case none
        case setModel
        case configOption(String)
    }

    private struct PendingRPC {
        let method: String
        let payload: String?
        let timeout: Task<Void, Never>?
    }

    /// Requests this client sent and is still waiting for (id -> method), so responses and errors are routed
    /// by method: only a failed `session/prompt` (or handshake) ends the turn.
    private var pendingRequests: [Int: PendingRPC] = [:]
    /// Prompt waiting for the session handshake to finish.
    private var pendingAcpPromptText: String?
    private var activePromptRequestId: Int?
    /// A prompt sent while a turn was still running: that turn is cancelled and this text is sent once its
    /// `session/prompt` response arrives (the agent handles one prompt per session at a time).
    private var promptQueuedBehindCancel: String?
    /// A model switch the queued prompt waits for (so the prompt runs on the requested model).
    private var promptGateRequestId: Int?
    private var gatedPromptText: String?
    /// Model the user asked for; applied with `session/set_model` / `set_config_option` on live sessions.
    private var requestedModelId: String?
    /// Reasoning effort the user asked for; applied via `session/set_config_option` when the agent advertises an effort option.
    private var requestedEffort: AIReasoningEffort?
    private var lastUnavailableModelReported: String?
    /// Model passed on the command line of a flag-based adapter (`gemini --experimental-acp -m …`).
    private var launchedWithModelArgument: String?
    private var modelControl: ModelControl = .none
    private var didAttemptAcpAuthentication = false
    /// `session/resume` in flight for this session id (agent restarted; conversation continues without replay).
    private var resumeTargetSessionId: String?
    /// ACP permission requests that still need an answer (answered exactly once).
    /// Unanswered ACP permission requests: per-process key ("<rpcId>@<generation>") -> the agent's JSON-RPC id.
    /// Agent ids restart at 0 in every new process, so the key carries the process generation: a stale card or
    /// approval dialog from a stopped process can never answer a different request from the next process.
    private var openPermissionRequests: [String: Any] = [:]
    /// `stop()` sent `session/cancel` and waits briefly for the agent's stopReason.
    private var isStopping = false
    private var exitObserved = false
    private var stdoutClosed = false
    private var exitFinalized = false
    /// Events produced while handling one stdout batch; coalesced and yielded together.
    private var pendingYield: [ACPStreamEvent] = []
    private var batchDepth = 0
    /// Latest `usage_update` (context window / cost) and `session_info_update` title from the agent.
    @Published private(set) var contextUsage: ACPUsage?
    @Published private(set) var sessionTitle: String?
    /// From the agent's `initialize` response (e.g. loadSession, promptCapabilities, mcpCapabilities).
    private(set) var acpAgentCapabilities: [String: Any] = [:]
    private var acpAuthMethodIds: [String] = []
    /// True when `.geminiCLI` transparently bridges personal OAuth / AGY-exclusive models (`gemini-4-argon*`) via `agy`.
    private var activeTurnUsesAGYBridge: Bool = false
    private var didRetryGeminiViaAGY: Bool = false
    /// Tracks whether `ClaudeCodeStreamParser` already emitted incremental `stream_event` text/thinking deltas in the current turn.
    private var didReceiveClaudeStreamDelta: Bool = false
    /// Whether the process that is (or was last) running speaks ACP; nil before the first launch.
    private var currentLaunchIsACP: Bool?
    /// `claude --help` documents `--permission-prompts` (probed off the main thread before a headless launch).
    private var headlessClaudeSupportsPermissionPrompts = false

    /// Returns true if this agent configuration uses standard JSON-RPC 2.0 Agent Client Protocol (ACP v1)
    var isStandardACPProtocol: Bool {
        if activeTurnUsesAGYBridge {
            return false
        }
        if let currentLaunchIsACP {
            return currentLaunchIsACP
        }
        return configSpeaksACP
    }

    /// The configured command line itself is an ACP agent (custom adapter command, `npx …-acp`, `goose acp`).
    private var configSpeaksACP: Bool {
        if config.type == .goose {
            return true // `goose acp` natively speaks ACP v1 JSON-RPC 2.0 over stdio
        }
        // Also recognizes adapters launched through npx/bunx (e.g. `npx @zed-industries/claude-code-acp@x.y`).
        return ACPAgentDetection.isACP(command: config.command, arguments: config.arguments)
    }

    init(config: ACPAgentConfig) {
        self.id = config.id
        var sanitized = config
        if !sanitized.type.supportsEffortFlag {
            sanitized.arguments = ACPAgentConfig.stripEffortArguments(sanitized.arguments)
        }
        self.config = sanitized
    }

    func syncConfig(_ updated: ACPAgentConfig) {
        var sanitized = updated
        if !sanitized.type.supportsEffortFlag {
            sanitized.arguments = ACPAgentConfig.stripEffortArguments(sanitized.arguments)
        }
        self.config = sanitized
    }

    func updatePermissionMode(_ mode: ACPPermissionMode) {
        config.permissionMode = mode // applies to the next invocation; keep the thread ID
    }

    /// Whether full-auto permission bypass is active via either the agent config or global Full Auto (`.yolo`) mode.
    private var effectiveAllowsFullAuto: Bool {
        config.permissionMode == .fullAuto || ToolApprovalManager.shared.mode == .yolo
    }

    /// Async stream of events from the agent
    var eventStream: AsyncStream<ACPStreamEvent> {
        AsyncStream { continuation in
            // One stream per turn: end the previous consumer's stream instead of orphaning it forever.
            self.eventContinuation?.finish()
            self.streamGeneration &+= 1
            self.eventContinuation = continuation
        }
    }

    // MARK: - Lifecycle

    /// Terminate background process resources without closing the async continuation
    private func terminateCurrentProcess() {
        processGeneration = UUID()
        pendingLaunchToken = nil
        for term in managedTerminals.values {
            term.release()
        }
        managedTerminals.removeAll()
        for request in pendingRequests.values { request.timeout?.cancel() }
        pendingRequests.removeAll()
        activePromptRequestId = nil
        promptQueuedBehindCancel = nil
        promptGateRequestId = nil
        gatedPromptText = nil
        resumeTargetSessionId = nil
        openPermissionRequests.removeAll()
        if let proc = spawned {
            proc.stdoutHandle.readabilityHandler = nil
            proc.stderrHandle?.readabilityHandler = nil
            if proc.isRunning {
                // Children that left our process group (detached MCP servers) are reaped by parent pid.
                let reaper = Process()
                reaper.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
                reaper.arguments = ["-TERM", "-P", "\(proc.pid)"]
                reaper.standardOutput = FileHandle.nullDevice
                reaper.standardError = FileHandle.nullDevice
                try? reaper.run()
            }
            // SIGTERM to the whole process group, SIGKILL after the grace period.
            proc.terminate(gracePeriod: 2.0)
            proc.closeStdin()
        }
        spawned = nil
        stdoutPump = nil
        stderrLog.reset()
        stopTimer()
    }

    /// Write a JSON-RPC 2.0 message to the agent's stdin (serialized here, written on the process's writer queue)
    private func writeJsonRpc(_ payload: [String: Any]) {
        guard let proc = spawned,
              let data = try? JSONSerialization.data(withJSONObject: payload) else { return }
        var lineData = data
        lineData.append(0x0A)
        proc.write(lineData)
    }

    private func nextRequestId() -> Int {
        let id = jsonRpcIdCounter
        jsonRpcIdCounter += 1
        return id
    }

    /// Records an outgoing request; with `timeout`, an unanswered request is failed after that many seconds.
    private func track(_ id: Int, method: String, payload: String? = nil, timeout: TimeInterval?) {
        var timeoutTask: Task<Void, Never>?
        if let timeout {
            let generation = processGeneration
            timeoutTask = Task { @MainActor [weak self] in
                do { try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000)) } catch { return }
                guard let self, self.processGeneration == generation,
                      let pending = self.pendingRequests.removeValue(forKey: id) else { return }
                self.handleRequestTimeout(method: pending.method, id: id, payload: pending.payload, after: timeout)
            }
        }
        pendingRequests[id] = PendingRPC(method: method, payload: payload, timeout: timeoutTask)
    }

    /// Spawn the agent process and send a task
    func start(task: String, workspacePath: String, model: String? = nil) {
        let previousWorkspace = activeWorkspacePath
        self.activeWorkspacePath = workspacePath
        self.model = model
        let requested = Self.normalizedRequestedModel(model)
        if requested != requestedModelId { lastUnavailableModelReported = nil }
        self.requestedModelId = requested
        // Always sync the latest composer Reasoning Effort so switching providers never leaves stale effort pinned.
        self.requestedEffort = AppState.shared?.aiReasoningEffort ?? AIReasoningEffort.current
        TelemetryService.shared.recordAIUsage(
            provider: "ACP · \(config.type.displayName)",
            model: model ?? "",
            taskLabel: "ACP Agent (\(config.type.displayName))"
        )

        stopGraceTask?.cancel()
        stopGraceTask = nil
        stoppingGeneration = nil
        if isStopping {
            // A new task while the previous one is still being cancelled: drop the old process now,
            // without ending the new consumer's stream.
            finalizeStop(finishStream: false)
        }
        isStopping = false

        // Persistent ACP process: reuse it (new prompt, model switch, or new session for a new workspace).
        if isStandardACPProtocol, let proc = spawned, proc.isRunning, !needsRelaunchForModelChange() {
            streamingText = ""
            taskStartTime = Date()
            startTimer()
            guard let sid = sessionId, !sid.isEmpty else {
                // Handshake still in flight: this prompt replaces the queued one.
                pendingAcpPromptText = task
                return
            }
            if !previousWorkspace.isEmpty, !Self.samePath(previousWorkspace, workspacePath) {
                // A session's cwd is fixed at session/new: open a new session in the new workspace.
                pendingAcpPromptText = task
                sessionId = nil
                state = .initializing
                sendSessionNew()
                return
            }
            if activePromptRequestId != nil {
                // A turn is still running on this shared session (e.g. main chat + notebook): cancel it and send this
                // prompt when its response arrives, instead of letting that response end the new turn's stream.
                promptQueuedBehindCancel = task
                state = .running(taskId: sid)
                writeJsonRpc(ACPStandardJsonRpcParser.buildSessionCancelNotification(sessionId: sid))
                cancelOpenPermissionRequests()
                return
            }
            state = .running(taskId: sid)
            dispatchPrompt(task)
            return
        }

        // Clean up any existing process first
        terminateCurrentProcess()
        self.didRetryGeminiViaAGY = false
        self.activeTurnUsesAGYBridge = false
        state = .connecting

        // Resolving the launch (ACP adapter detection, `--help` probes) happens off the main thread.
        let token = UUID()
        pendingLaunchToken = token
        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.makeLaunchPlan()
            guard self.pendingLaunchToken == token else { return }
            self.pendingLaunchToken = nil
            switch outcome {
            case .failure(let failure):
                self.failLaunch(failure.message)
            case .success(let plan):
                self.launchSubprocess(plan, task: task, workspacePath: workspacePath, isRetry: false)
            }
        }
    }

    // MARK: Launch planning

    private struct LaunchPlan {
        let executable: String
        /// Explicit argv for ACP launches; nil builds the vendor headless arguments at launch time.
        let arguments: [String]?
        let usesACP: Bool
        let useAGYBridge: Bool
        let label: String
        let modelArgument: String?
    }

    private struct LaunchFailure: Error {
        let message: String
    }

    /// Picks how to run this agent: the configured ACP command, else an installed ACP adapter,
    /// else the vendor headless CLI exactly as before.
    private func makeLaunchPlan() async -> Result<LaunchPlan, LaunchFailure> {
        let safeExtraArgs = config.type.supportsEffortFlag
            ? config.arguments
            : ACPAgentConfig.stripEffortArguments(config.arguments)
        let commandName = URL(fileURLWithPath: config.command).lastPathComponent

        var agentExecutable = ACPHostService.resolveExecutablePath(config.command)
        if agentExecutable == nil, !commandName.isEmpty {
            agentExecutable = await ACPLoginShellPATH.resolve(commandName)
        }

        // 1. The configured command line already speaks ACP.
        if configSpeaksACP {
            guard let executable = agentExecutable else {
                return .failure(LaunchFailure(message: missingExecutableMessage()))
            }
            var args = safeExtraArgs
            if config.type == .goose && !args.contains("acp") {
                args = ["acp"] + args
            }
            let label = "ACP · " + ([URL(fileURLWithPath: executable).lastPathComponent] + args).joined(separator: " ")
            return .success(LaunchPlan(executable: executable, arguments: args, usesACP: true, useAGYBridge: false, label: label, modelArgument: nil))
        }

        // 2. `@google/gemini-cli` without usable Gemini credentials (deprecated personal OAuth) or with an
        //    AGY-exclusive model: bridge transparently through `agy` (same behaviour as before).
        if config.type == .geminiCLI,
           let agyPath = Self.resolveAGYBridgePathIfNeeded(requestedModel: model, configEnv: config.environment) {
            return .success(LaunchPlan(executable: agyPath, arguments: nil, usesACP: false, useAGYBridge: true,
                                       label: "Headless CLI · agy (Gemini bridge)", modelArgument: nil))
        }

        // 3. Prefer a real ACP adapter when one is installed.
        if ACPAdapterResolver.prefersAdapters,
           let resolution = await ACPAdapterResolver.resolve(config.type, agentExecutable: agentExecutable),
           let adapterExecutable = resolution.executable {
            var args = resolution.arguments
            var modelArgument: String?
            if resolution.usesAgentBinary {
                args += safeExtraArgs
                if let requested = requestedModelId,
                   let flagModel = launchModelFlagValue(requested),
                   !args.contains("-m"), !args.contains("--model") {
                    args += ["-m", flagModel]
                    modelArgument = flagModel
                }
            }
            return .success(LaunchPlan(executable: adapterExecutable, arguments: args, usesACP: true, useAGYBridge: false,
                                       label: "ACP · \(resolution.adapterLabel)", modelArgument: modelArgument))
        }

        // 4. Headless CLI fallback.
        guard let executable = agentExecutable else {
            return .failure(LaunchFailure(message: missingExecutableMessage()))
        }
        if config.type == .zedEngine && URL(fileURLWithPath: executable).lastPathComponent == "zed" {
            return .failure(LaunchFailure(message: "Zed CLI ('\(executable)') is a GUI editor launcher and does not execute headless AI prompts. Please select Antigravity (AGY), Claude Code, OpenAI Codex, Gemini CLI, or OpenCode."))
        }
        if config.type == .claudeCode && !effectiveAllowsFullAuto {
            headlessClaudeSupportsPermissionPrompts = await ACPCLICapabilities.probeHelpMentions(executable, flag: "--permission-prompts")
        }
        return .success(LaunchPlan(executable: executable, arguments: nil, usesACP: false, useAGYBridge: false,
                                   label: "Headless CLI · \(URL(fileURLWithPath: executable).lastPathComponent)", modelArgument: nil))
    }

    /// Flag-based adapters (Gemini CLI, Qwen Code) take a sanitized model on their command line.
    private func launchModelFlagValue(_ model: String?) -> String? {
        guard let raw = Self.normalizedRequestedModel(model) else { return nil }
        switch config.type {
        case .geminiCLI:
            return Self.sanitizeGeminiCLIModel(raw)
        case .qwenCode:
            let cleaned = raw.lowercased().hasPrefix("qwen/") ? String(raw.dropFirst("qwen/".count)) : raw
            let lower = cleaned.lowercased()
            if lower.contains("argon") || lower.contains("5-5") || lower.hasPrefix("claude-") {
                return nil
            }
            return cleaned
        default:
            return nil
        }
    }

    /// A flag-based adapter without in-session model control must be relaunched to change model (including back to default/auto).
    private func needsRelaunchForModelChange() -> Bool {
        guard modelControl == .none, [.geminiCLI, .qwenCode].contains(config.type) else { return false }
        let desired = launchModelFlagValue(requestedModelId)
        return desired != launchedWithModelArgument
    }

    nonisolated static func normalizedRequestedModel(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower == "auto" || lower == "agent default" || lower == "inherit" { return nil }
        return trimmed
    }

    nonisolated static func samePath(_ a: String, _ b: String) -> Bool {
        URL(fileURLWithPath: a).standardizedFileURL.path == URL(fileURLWithPath: b).standardizedFileURL.path
    }

    private func missingExecutableMessage() -> String {
        switch config.type {
        case .codexEngine:
            return "OpenAI Codex CLI is not installed on this Mac (executable '\(config.command)' not found). To use Codex, install it via 'npm install -g @openai/codex' or select Antigravity (AGY), OpenCode, or Claude Code."
        case .claudeCode:
            return "Anthropic Claude Code CLI is not installed (executable '\(config.command)' not found). Install it via 'npm install -g @anthropic-ai/claude-code' or select another agent."
        case .agy:
            return "Antigravity CLI is not installed (executable '\(config.command)' not found). Install via 'curl -fsSL https://antigravity.google/install.sh | bash'."
        case .openCode:
            return "OpenCode CLI is not installed (executable '\(config.command)' not found). Install via 'curl -fsSL https://opencode.ai/install | bash'."
        case .githubCopilot:
            return "GitHub Copilot CLI is not installed. Run 'npm install -g @github/copilot' or 'gh copilot' in Terminal once to install it."
        default:
            return "CLI executable '\(config.command)' for \(config.type.displayName) was not found in PATH or standard system directories. Please ensure it is installed and executable."
        }
    }

    private func failLaunch(_ message: String) {
        state = .error(message)
        print("[ACP] \(message)")
        flushPendingYields()
        eventContinuation?.yield(.error(message))
        eventContinuation?.finish()
        eventContinuation = nil
    }

    private func launchSubprocess(_ plan: LaunchPlan, task: String, workspacePath: String, isRetry: Bool) {
        if isRetry {
            terminateCurrentProcess()
        }
        self.activeTurnUsesAGYBridge = plan.useAGYBridge
        self.currentLaunchIsACP = plan.usesACP
        self.isUsingACPTransport = plan.usesACP
        self.transportLabel = plan.label
        self.launchedWithModelArgument = plan.modelArgument
        if config.type == .agy || plan.useAGYBridge {
            Self.sanitizeAGYMCPConfigsIfNeeded()
            ACPMCPBridgeBuilder.ensureAGYMCPBridgeRegistered(workspacePath: workspacePath)
        }
        let generation = processGeneration

        state = .connecting
        self.stderrLog.reset()
        self.codexCompletion = nil
        self.didReceiveClaudeStreamDelta = false
        self.didAttemptAcpAuthentication = false
        self.exitObserved = false
        self.stdoutClosed = false
        self.exitFinalized = false
        self.pendingAcpPromptText = plan.usesACP ? task : nil
        if plan.usesACP {
            // A new process has a new session: forget the previous one's reported controls.
            modelControl = .none
            availableModes = []
            currentModeId = nil
            configOptions = []
            availableCommands = []
        }
        if !isRetry {
            self.streamingText = ""
            self.events = []
            self.pendingPermissions = []
            // Immediate progress event so UI is never blank
            eventContinuation?.yield(.progress(ACPProgress(id: UUID().uuidString, step: 1, total: nil, message: "⚡ Connecting to \(config.name)...")))
        }

        let headlessInvocation: HeadlessInvocation? = plan.arguments == nil
            ? buildHeadlessInvocation(executablePath: plan.executable, task: task, workspacePath: workspacePath)
            : nil
        let arguments = plan.arguments ?? headlessInvocation?.arguments ?? []
        let stdinPayload = plan.usesACP ? nil : headlessInvocation?.stdinPayload
        let environment = buildEnvironment(workspacePath: workspacePath, executablePath: plan.executable)

        let proc: ACPSpawnedProcess
        do {
            // Non-ACP CLI tools receive stdin via pipe when piping large prompts (avoiding ARG_MAX / E2BIG)
            // and otherwise get immediate /dev/null EOF when the prompt is passed on argv.
            proc = try ACPSpawnedProcess.spawn(
                executable: plan.executable,
                arguments: arguments,
                environment: environment,
                currentDirectory: workspacePath,
                pipeStdin: plan.usesACP || stdinPayload != nil,
                separateStderr: true
            )
            if let stdinPayload, let payloadData = stdinPayload.data(using: .utf8) {
                proc.write(payloadData)
                proc.closeStdin()
            }
        } catch {
            failLaunch("Failed to start \(config.type.displayName): \(error.localizedDescription)")
            return
        }
        self.spawned = proc

        // stdout — parsed off the main thread, delivered to main in coalesced batches.
        let pump = ACPStdoutPump { [weak self] batch in
            self?.handleStdoutBatch(batch, generation: generation)
        }
        self.stdoutPump = pump
        proc.stdoutHandle.readabilityHandler = { [weak self, weak pump] handle in
            let data = handle.availableData
            if data.isEmpty { // EOF: stop, or the handler spins at 100% CPU
                handle.readabilityHandler = nil
                pump?.finish {
                    self?.stdoutDidClose(generation: generation, task: task, workspacePath: workspacePath)
                }
                return
            }
            pump?.feed(data)
        }

        // stderr — kept as a bounded tail for error messages; never hops to main per chunk.
        let stderrLog = self.stderrLog
        let agentTag = config.type.rawValue
        proc.stderrHandle?.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return } // EOF: stop, or the handler spins at 100% CPU
            let text = String(decoding: data, as: UTF8.self)
            stderrLog.append(text)
            print("[ACP/\(agentTag)] stderr: \(text)")
        }

        proc.onExit { [weak self] _ in
            DispatchQueue.main.async {
                self?.processDidExit(generation: generation, task: task, workspacePath: workspacePath)
            }
        }

        state = plan.usesACP ? .initializing : .running(taskId: UUID().uuidString)
        taskStartTime = Date()
        startTimer()
        print("[ACP] Started \(config.type.displayName) agent via \(plan.label)")

        if plan.usesACP {
            let initId = nextRequestId()
            track(initId, method: "initialize", timeout: Self.handshakeTimeout)
            writeJsonRpc(ACPStandardJsonRpcParser.buildInitializeRequest(id: initId))
        }
    }

    // MARK: Process exit

    private func processDidExit(generation: UUID, task: String, workspacePath: String) {
        guard processGeneration == generation else { return }
        exitObserved = true
        if stdoutClosed {
            finalizeExit(task: task, workspacePath: workspacePath)
            return
        }
        // Children that inherited stdout can keep it open after the agent exited: give the pipe a moment
        // to drain, then stop reading, kill the leftover group and finish with what arrived.
        Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 800_000_000) } catch { return }
            guard let self, self.processGeneration == generation, !self.exitFinalized, !self.stdoutClosed else { return }
            guard let proc = self.spawned else { return }
            proc.stdoutHandle.readabilityHandler = nil
            proc.signalGroup(SIGTERM)
            if let pump = self.stdoutPump {
                pump.finish { [weak self] in
                    self?.stdoutDidClose(generation: generation, task: task, workspacePath: workspacePath)
                }
            } else {
                self.stdoutDidClose(generation: generation, task: task, workspacePath: workspacePath)
            }
        }
    }

    private func stdoutDidClose(generation: UUID, task: String, workspacePath: String) {
        guard processGeneration == generation else { return }
        stdoutClosed = true
        if exitObserved {
            finalizeExit(task: task, workspacePath: workspacePath)
        }
    }

    private func finalizeExit(task: String, workspacePath: String) {
        guard !exitFinalized else { return }
        exitFinalized = true
        flushPendingYields()
        let exitCode = spawned?.terminationStatus ?? 0
        for request in pendingRequests.values { request.timeout?.cancel() }
        pendingRequests.removeAll()
        activePromptRequestId = nil
        promptGateRequestId = nil
        gatedPromptText = nil
        openPermissionRequests.removeAll()
        for term in managedTerminals.values { term.release() }
        managedTerminals.removeAll()
        spawned?.closeStdin()
        spawned = nil
        stdoutPump = nil

        if exitCode == 0 {
            if case .error = self.state {
                self.stopTimer()
                self.eventContinuation?.finish()
                self.eventContinuation = nil
                return
            }
            if case .running = self.state {
                self.state = .ready
            } else if case .initializing = self.state {
                self.state = .ready
            }
            self.eventContinuation?.yield(.complete(ACPTaskResult(
                sessionId: self.sessionId ?? "completed",
                result: self.streamingText,
                totalCostUSD: nil,
                tokensUsed: self.codexCompletion?.tokensUsed,
                model: self.model
            )))
        } else {
            let snippet = self.stderrLog.contents.trimmingCharacters(in: .whitespacesAndNewlines)

            // Automatic runtime migration when `@google/gemini-cli` rejects deprecated personal OAuth (`IneligibleTierError`)
            let isGeminiOAuthDeprecated = self.config.type == .geminiCLI
                && !self.activeTurnUsesAGYBridge
                && (snippet.contains("IneligibleTierError") || snippet.contains("no longer supported for Gemini Code Assist"))
            if isGeminiOAuthDeprecated && !self.didRetryGeminiViaAGY,
               let agyPath = ACPHostService.resolveExecutablePath("agy") {
                self.didRetryGeminiViaAGY = true
                self.eventContinuation?.yield(.progress(ACPProgress(
                    id: UUID().uuidString,
                    step: 1,
                    total: nil,
                    message: "↪ Migrating Gemini CLI OAuth session to Google Antigravity (AGY)..."
                )))
                self.launchSubprocess(
                    LaunchPlan(executable: agyPath, arguments: nil, usesACP: false, useAGYBridge: true,
                               label: "Headless CLI · agy (Gemini bridge)", modelArgument: nil),
                    task: task,
                    workspacePath: workspacePath,
                    isRetry: true
                )
                return
            }

            let errMsg: String
            if isGeminiOAuthDeprecated {
                errMsg = "Google deprecated personal OAuth in `@google/gemini-cli` (IneligibleTierError). Add a Gemini API Key in Settings → AI & Agent → Direct API Key, or install Google Antigravity CLI (`agy`)."
            } else if !snippet.isEmpty {
                errMsg = "Process exited with code \(exitCode):\n\(snippet)"
            } else if !self.streamingText.isEmpty {
                // Emit partial streaming text if exit was non-zero but content was already produced
                self.state = .ready
                self.eventContinuation?.yield(.complete(ACPTaskResult(
                    sessionId: self.sessionId ?? "completed",
                    result: self.streamingText,
                    totalCostUSD: nil,
                    tokensUsed: nil,
                    model: self.model
                )))
                self.stopTimer()
                self.eventContinuation?.finish()
                self.eventContinuation = nil
                return
            } else {
                errMsg = "Process exited with code \(exitCode)"
            }
            self.state = .error(errMsg)
            self.eventContinuation?.yield(.error(errMsg))
        }
        self.stopTimer()
        self.eventContinuation?.finish()
        self.eventContinuation = nil
    }

    /// Stop the agent. For a running ACP turn this follows the spec: `session/cancel`, answer every pending
    /// permission request with `cancelled`, wait briefly for the agent's stopReason, then terminate the
    /// process group (SIGTERM, then SIGKILL after a grace period).
    func stop() {
        pendingLaunchToken = nil
        let stopStreamGen = streamGeneration
        stoppingGeneration = stopStreamGen
        let processAlive = spawned?.isRunning == true
        if isStandardACPProtocol, processAlive, let sid = sessionId {
            writeJsonRpc(ACPStandardJsonRpcParser.buildSessionCancelNotification(sessionId: sid))
            cancelOpenPermissionRequests()
            pendingAcpPromptText = nil
            promptQueuedBehindCancel = nil
            gatedPromptText = nil
            promptGateRequestId = nil
            if activePromptRequestId != nil && !isStopping {
                isStopping = true
                state = .disconnected
                let generation = processGeneration
                stopGraceTask?.cancel()
                stopGraceTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(nanoseconds: UInt64(Self.cancelGracePeriod * 1_000_000_000)) } catch { return }
                    guard let self, self.isStopping, self.processGeneration == generation else { return }
                    self.finalizeStop(finishStream: true, expectedStreamGeneration: stopStreamGen)
                }
                return
            }
        }
        finalizeStop(finishStream: true, expectedStreamGeneration: stopStreamGen)
    }

    private func finalizeStop(finishStream: Bool, expectedStreamGeneration: UInt64? = nil) {
        stopGraceTask?.cancel()
        stopGraceTask = nil
        isStopping = false
        let targetGen = expectedStreamGeneration ?? stoppingGeneration
        stoppingGeneration = nil
        terminateCurrentProcess()
        state = .disconnected
        if finishStream {
            // Never kill the next turn's continuation if a new eventStream has already been created.
            if let targetGen, targetGen != streamGeneration {
                return
            }
            flushPendingYields()
            eventContinuation?.finish()
            eventContinuation = nil
        }
    }

    /// Answers every unanswered ACP permission request with the `cancelled` outcome (spec: on session/cancel).
    private func cancelOpenPermissionRequests() {
        for (requestId, rpcId) in openPermissionRequests {
            writeJsonRpc(ACPStandardJsonRpcParser.buildPermissionCancelledResponse(requestId: rpcId))
            if let idx = pendingPermissions.firstIndex(where: { $0.id == requestId && $0.isApproved == nil }) {
                pendingPermissions[idx].isApproved = false
            }
        }
        openPermissionRequests.removeAll()
    }

    /// Reset session state so subsequent commands start a fresh, isolated conversation
    func resetSession() {
        // An explicit "new conversation": let the agent free the old session (sessionCapabilities.close).
        if isStandardACPProtocol, let sid = sessionId, spawned?.isRunning == true,
           ACPSessionCapabilities.supports(acpAgentCapabilities, "close") {
            let closeId = nextRequestId()
            track(closeId, method: "session/close", timeout: nil)
            writeJsonRpc(ACPStandardJsonRpcParser.buildSessionCloseRequest(id: closeId, sessionId: sid))
        }
        stopGraceTask?.cancel()
        stopGraceTask = nil
        stoppingGeneration = nil
        isStopping = false
        terminateCurrentProcess()
        sessionId = nil
        contextUsage = nil
        sessionTitle = nil
        streamingText = ""
        events = []
        pendingPermissions = []
    }

    /// Send a follow-up message to an ongoing ACP or AGY session via stdin
    func sendInput(_ message: String) {
        if isStandardACPProtocol, sessionId != nil, spawned?.isRunning == true {
            dispatchPrompt(message)
            return
        }
        guard let proc = spawned, proc.stdinHandle != nil,
              config.type == .agy else { return }

        // AGY uses NDJSON with event field on stdin
        let msg: [String: Any] = ["event": "user_message", "user_message": ["content": message]]
        if let data = try? JSONSerialization.data(withJSONObject: msg) {
            var d = data
            d.append(0x0A)
            proc.write(d)
        }
    }

    // MARK: - Model / Mode / Config selection (ACP)

    /// Select a model for this agent. On a live ACP session it is applied right away with
    /// `session/set_model` (or `session/set_config_option` for a model config option); during a turn, or
    /// before a session exists, it is applied before the next prompt / right after `session/new`.
    func selectModel(_ modelId: String) {
        let requested = Self.normalizedRequestedModel(modelId)
        if requested != requestedModelId { lastUnavailableModelReported = nil }
        requestedModelId = requested
        if !isStandardACPProtocol { model = requested }
        guard requested != nil, isStandardACPProtocol, spawned?.isRunning == true, sessionId != nil,
              activePromptRequestId == nil, promptGateRequestId == nil else { return }
        _ = sendModelChangeIfNeeded()
    }

    /// `session/set_mode` with one of `availableModes` (or the mode config option).
    func selectMode(_ modeId: String) {
        guard isStandardACPProtocol, spawned?.isRunning == true, let sid = sessionId else { return }
        if let option = configOptions.first(where: { $0.isModeSelector }), !availableModes.contains(where: { $0.id == modeId }) {
            setConfigOption(option.id, value: modeId)
            return
        }
        guard modeId != currentModeId else { return }
        let id = nextRequestId()
        track(id, method: "session/set_mode", payload: modeId, timeout: 15)
        writeJsonRpc(ACPStandardJsonRpcParser.buildSessionSetModeRequest(id: id, sessionId: sid, modeId: modeId))
    }

    /// `session/set_config_option` for any option the agent advertised.
    func setConfigOption(_ configId: String, value: String) {
        guard isStandardACPProtocol, spawned?.isRunning == true, let sid = sessionId,
              configOptions.contains(where: { $0.id == configId }) else { return }
        let id = nextRequestId()
        track(id, method: "session/set_config_option", payload: "\(configId)\u{1F}\(value)", timeout: 15)
        writeJsonRpc(ACPStandardJsonRpcParser.buildSessionSetConfigOptionRequest(id: id, sessionId: sid, configId: configId, value: value))
    }

    /// Select a reasoning effort level for this agent. On a live ACP session with an effort/thought_level
    /// config option, applies immediately via `session/set_config_option` (or right before the next prompt).
    func selectEffort(_ effort: AIReasoningEffort) {
        requestedEffort = effort
        guard isStandardACPProtocol, spawned?.isRunning == true, sessionId != nil,
              activePromptRequestId == nil, promptGateRequestId == nil else { return }
        _ = sendEffortChangeIfNeeded()
    }

    /// Resolves a user-chosen model ID (e.g. `opus`, `claude-opus-4-6`, `claude-opus-5-5-high`) against the
    /// live model list advertised by the ACP adapter, allowing Claude family/alias matches so Claude Pro/Max
    /// users are never locked to Sonnet by an alias vs full-ID mismatch.
    nonisolated static func resolveOfferedModelId(
        _ wanted: String,
        in candidates: [(id: String, name: String)],
        agentType: ACPAgentType
    ) -> String? {
        let trimmed = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !candidates.isEmpty else { return nil }

        // 1. Exact case-insensitive ID match
        if let exact = candidates.first(where: { $0.id.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return exact.id
        }
        // 2. Exact case-insensitive display name match
        if let byName = candidates.first(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            return byName.id
        }
        // 3. Effort-stripped ID match (e.g. `claude-opus-4-6-high` -> `claude-opus-4-6`, `gpt-5.3-codex/high` -> `gpt-5.3-codex`)
        let slashBase: String = {
            let parts = trimmed.split(separator: "/")
            if parts.count == 2, ["low", "medium", "high", "xhigh", "max", "minimal"].contains(parts[1].lowercased()) {
                return String(parts[0])
            }
            return trimmed
        }()
        let stripped = AIModelCapabilities.stripEffortSuffix(from: slashBase)
        if stripped.caseInsensitiveCompare(trimmed) != .orderedSame,
           let strippedMatch = candidates.first(where: { $0.id.caseInsensitiveCompare(stripped) == .orderedSame }) {
            return strippedMatch.id
        }
        // 3b. Match candidate whose slash-effort or hyphen-effort base equals `stripped` (preferring active Reasoning Effort)
        let activeEffortSuffixes: [String] = {
            switch AIReasoningEffort.current {
            case .low: return ["-low", "/low"]
            case .medium: return ["-medium", "/medium"]
            case .high: return ["-high", "/high"]
            case .max: return ["-xhigh", "/xhigh", "-max", "/max", "-high", "/high"]
            }
        }()
        let tieredMatches = candidates.filter { cand in
            let cid = cand.id
            let cSlashBase: String = {
                let p = cid.split(separator: "/")
                if p.count == 2, ["low", "medium", "high", "xhigh", "max", "minimal"].contains(p[1].lowercased()) {
                    return String(p[0])
                }
                return cid
            }()
            return AIModelCapabilities.stripEffortSuffix(from: cSlashBase).caseInsensitiveCompare(stripped) == .orderedSame
        }
        if !tieredMatches.isEmpty {
            for suf in activeEffortSuffixes {
                if let effHit = tieredMatches.first(where: { $0.id.lowercased().hasSuffix(suf) }) {
                    return effHit.id
                }
            }
            return tieredMatches.first?.id
        }
        // 3c. Provider-prefix & dot/hyphen minor-version normalization (`openai/gpt-5` <-> `gpt-5`, `models/gemini-2.5-pro` <-> `gemini-2.5-pro`, `4.5` <-> `4-5`)
        func bareModelKey(_ s: String) -> String {
            let tail = s.split(separator: "/").last.map(String.init) ?? s
            return AIModelCapabilities.stripEffortSuffix(from: tail)
                .lowercased()
                .replacingOccurrences(of: ".", with: "-")
        }
        let wantedBare = bareModelKey(stripped)
        if !wantedBare.isEmpty,
           let normalizedMatch = candidates.first(where: { bareModelKey($0.id) == wantedBare }) {
            return normalizedMatch.id
        }
        // 4. Claude family / alias matching (`opus` <-> `claude-opus-*`, `sonnet` <-> `claude-sonnet-*`, `haiku` <-> `claude-haiku-*`)
        if agentType == .claudeCode || stripped.lowercased().contains("claude"),
           let family = AIModelCapabilities.claudeFamilyAlias(for: stripped) {
            if let exactAlias = candidates.first(where: { $0.id.caseInsensitiveCompare(family) == .orderedSame }) {
                return exactAlias.id
            }
            let familyMatches = candidates.filter {
                $0.id.lowercased().contains(family) || $0.name.lowercased().contains(family)
            }
            if let best = familyMatches.max(by: { a, b in
                AIModelCatalog.claudeModelSortScore(a.id) < AIModelCatalog.claudeModelSortScore(b.id)
            }) {
                return best.id
            }
        }
        return nil
    }

    /// Resolves `AIReasoningEffort` to the closest matching choice in an ACP effort/thought_level config option.
    nonisolated static func resolveOfferedEffortValue(
        _ effort: AIReasoningEffort,
        in choices: [ACPConfigOptionChoice]
    ) -> String? {
        guard !choices.isEmpty else { return nil }
        let preferences: [String]
        switch effort {
        case .low: preferences = ["low", "minimal", "fast"]
        case .medium: preferences = ["medium", "med", "default", "normal", "balanced"]
        case .high: preferences = ["high", "deep"]
        case .max: preferences = ["max", "xhigh", "extra_high", "extra-high", "extra", "ultra", "high"]
        }
        for token in preferences {
            if let exact = choices.first(where: {
                $0.value.caseInsensitiveCompare(token) == .orderedSame
                || $0.name.caseInsensitiveCompare(token) == .orderedSame
            }) {
                return exact.value
            }
        }
        for token in preferences {
            if let partial = choices.first(where: {
                $0.value.lowercased().contains(token) || $0.name.lowercased().contains(token)
            }) {
                return partial.value
            }
        }
        return nil
    }

    /// Sends `session/set_config_option` for the agent's advertised effort/thought_level option when needed.
    private func sendEffortChangeIfNeeded() -> Int? {
        guard let sid = sessionId, let wanted = requestedEffort else { return nil }
        guard let option = ACPSessionSetup.effortOption(in: configOptions) else { return nil }
        // Skip Haiku models where Claude rejects effort configuration
        if let activeModel = (requestedModelId ?? currentModelId ?? model)?.lowercased(),
           activeModel.contains("haiku") {
            return nil
        }
        guard let targetValue = Self.resolveOfferedEffortValue(wanted, in: option.options) else { return nil }
        if option.currentValue?.caseInsensitiveCompare(targetValue) == .orderedSame { return nil }
        let id = nextRequestId()
        track(id, method: "session/set_config_option", payload: "\(option.id)\u{1F}\(targetValue)", timeout: 15)
        writeJsonRpc(ACPStandardJsonRpcParser.buildSessionSetConfigOptionRequest(id: id, sessionId: sid, configId: option.id, value: targetValue))
        return id
    }

    /// Sends the request that switches the live session to `requestedModelId`; returns its id, or nil when
    /// nothing has to change (already current, agent has no model control, or the model is not offered).
    private func sendModelChangeIfNeeded() -> Int? {
        guard let sid = sessionId, let wanted = requestedModelId else { return nil }
        switch modelControl {
        case .none:
            return nil
        case .configOption(let configId):
            guard let option = configOptions.first(where: { $0.id == configId }) else { return nil }
            let candidates = option.options.map { (id: $0.value, name: $0.name) }
            guard let resolvedValue = Self.resolveOfferedModelId(wanted, in: candidates, agentType: config.type) else {
                reportUnavailableModel(wanted)
                return nil
            }
            if option.currentValue?.caseInsensitiveCompare(resolvedValue) == .orderedSame { return nil }
            let id = nextRequestId()
            track(id, method: "session/set_config_option", payload: "\(configId)\u{1F}\(resolvedValue)", timeout: 15)
            writeJsonRpc(ACPStandardJsonRpcParser.buildSessionSetConfigOptionRequest(id: id, sessionId: sid, configId: configId, value: resolvedValue))
            return id
        case .setModel:
            let candidates = availableModels.map { (id: $0.id, name: $0.name) }
            guard let resolvedId = Self.resolveOfferedModelId(wanted, in: candidates, agentType: config.type) else {
                reportUnavailableModel(wanted)
                return nil
            }
            if let current = currentModelId, current.caseInsensitiveCompare(resolvedId) == .orderedSame { return nil }
            let id = nextRequestId()
            track(id, method: "session/set_model", payload: resolvedId, timeout: 15)
            writeJsonRpc(ACPStandardJsonRpcParser.buildSessionSetModelRequest(id: id, sessionId: sid, modelId: resolvedId))
            return id
        }
    }

    private func reportUnavailableModel(_ wanted: String) {
        guard lastUnavailableModelReported != wanted else { return }
        lastUnavailableModelReported = wanted
        requestedModelId = nil
        let current = currentModelId ?? "the agent's default"
        processEvent(.systemInfo(ACPSystemInfo(
            message: "\(config.name) does not offer model '\(wanted)'; using \(current).",
            subtype: "model_unavailable"
        )))
        ACPHostService.shared.sessionModelStateDidChange(self)
    }

    /// Sends a prompt on the live session, first switching model and/or reasoning effort when needed.
    private func dispatchPrompt(_ text: String) {
        guard let sid = sessionId else {
            pendingAcpPromptText = text
            return
        }
        if let gateId = sendModelChangeIfNeeded() {
            promptGateRequestId = gateId
            gatedPromptText = text
            return
        }
        if let effortGateId = sendEffortChangeIfNeeded() {
            promptGateRequestId = effortGateId
            gatedPromptText = text
            return
        }
        sendPromptNow(text, sessionId: sid)
    }

    private func sendPromptNow(_ text: String, sessionId sid: String) {
        state = .running(taskId: sid)
        let id = nextRequestId()
        track(id, method: "session/prompt", timeout: nil)
        activePromptRequestId = id
        writeJsonRpc(ACPStandardJsonRpcParser.buildSessionPromptRequest(id: id, sessionId: sid, text: text))
    }

    private func releasePromptGate(_ id: Int) {
        guard promptGateRequestId == id else { return }
        promptGateRequestId = nil
        if let text = gatedPromptText, sessionId != nil {
            gatedPromptText = nil
            dispatchPrompt(text)
        }
    }

    /// Applies `models` / `modes` / `configOptions` from a session/new, load or resume result.
    private func applySessionSetup(_ setup: ACPSessionSetup, replaceAll: Bool) {
        if let options = setup.configOptions {
            configOptions = options
        } else if replaceAll {
            configOptions = []
        }
        if let option = ACPSessionSetup.modelOption(in: configOptions) {
            modelControl = .configOption(option.id)
            availableModels = option.options.map { ACPSessionModel(id: $0.value, name: $0.name, description: $0.description) }
            currentModelId = option.currentValue
        } else if setup.hasModelsField {
            modelControl = .setModel
            availableModels = setup.models
            currentModelId = setup.currentModelId
        } else if replaceAll {
            modelControl = .none
            availableModels = []
            currentModelId = nil
        }
        if setup.hasModesField {
            availableModes = setup.modes
            currentModeId = setup.currentModeId
        } else if let modeOption = configOptions.first(where: { $0.isModeSelector }) {
            availableModes = modeOption.options.map { ACPSessionMode(id: $0.value, name: $0.name, description: $0.description) }
            currentModeId = modeOption.currentValue
        } else if replaceAll {
            availableModes = []
            currentModeId = nil
        }
        if let current = currentModelId { model = current }
        publishAgentModels()
    }

    /// Re-derives the model / mode state after a `config_option_update` or `set_config_option` result.
    private func applyConfigOptions(_ options: [ACPConfigOption]) {
        var setup = ACPSessionSetup()
        setup.configOptions = options
        if case .setModel = modelControl {
            setup.hasModelsField = true
            setup.models = availableModels
            setup.currentModelId = currentModelId
        }
        if !availableModes.isEmpty && !options.contains(where: { $0.isModeSelector }) {
            setup.hasModesField = true
            setup.modes = availableModes
            setup.currentModeId = currentModeId
        }
        applySessionSetup(setup, replaceAll: false)
    }

    /// Publishes the agent's own model list so this agent's model picker shows exactly that list.
    private func publishAgentModels() {
        guard !availableModels.isEmpty else { return }
        let engineId = config.type.engineId
        ACPLiveModelRegistry.set(availableModels.map(\.id), for: engineId)
        LocalEcosystemDiscovery.shared.applyAgentReportedModels(
            engineId: engineId,
            models: availableModels.map { AIModelDefinition(id: $0.id, name: $0.name, provider: engineId, badge: "ACP LIVE") },
            currentModelId: currentModelId
        )
        if engineId == "claude_code" {
            SubscriptionAuthManager.shared.syncClaudeCodeModelsFromACP(
                availableModels.map { (id: $0.id, name: $0.name) }
            )
        }
        ACPHostService.shared.sessionModelStateDidChange(self)
    }

    /// Respond to a permission request (supports both ACP v1 `session/request_permission` and legacy AGY)
    /// Decides an agent's permission request according to this agent's permission mode, asking the user
    /// through MicroCode's approval prompt when the mode requires it. Always answers, so the agent never hangs.
    func resolvePermission(_ request: ACPPermissionRequest) {
        if !pendingPermissions.contains(where: { $0.id == request.id }) {
            pendingPermissions.append(request)
        }
        Task { @MainActor in
            let approved: Bool
            if effectiveAllowsFullAuto {
                approved = true
            } else if config.permissionMode == .autoApproveReads && request.isReadOnly {
                approved = true
            } else {
                var args: [String: String] = [
                    "agent": config.name,
                    "action": request.tool,
                    "readonly": request.isReadOnly ? "true" : "false"
                ]
                if let path = request.filePath { args["path"] = path }
                if let command = request.command { args["command"] = command }
                let identity = request.command != nil ? "acp.execute" : (request.kind.map { "acp.\($0.lowercased())" } ?? "acp.action")
                approved = await ToolApprovalManager.shared.requestApproval(
                    toolName: identity,
                    arguments: args,
                    description: "\(config.name) requests permission: \(request.description)"
                )
            }
            respondToPermission(request.id, approved: approved)
        }
    }

    func respondToPermission(_ requestId: String, approved: Bool) {
        let request = pendingPermissions.first(where: { $0.id == requestId })
        if isStandardACPProtocol {
            // Answer each ACP request exactly once; requests cancelled by stop() or a dead process are ignored.
            guard let rpcId = openPermissionRequests.removeValue(forKey: requestId) else { return }
            if let idx = pendingPermissions.firstIndex(where: { $0.id == requestId }) {
                pendingPermissions[idx].isApproved = approved
            }
            if let request, !request.options.isEmpty {
                // Echo the agent-defined optionId; with no matching option, decline via `cancelled`.
                if let optionId = request.optionId(approved: approved) {
                    writeJsonRpc(ACPStandardJsonRpcParser.buildPermissionResponse(requestId: rpcId, optionId: optionId))
                } else {
                    writeJsonRpc(ACPStandardJsonRpcParser.buildPermissionCancelledResponse(requestId: rpcId))
                }
            } else {
                let optionId = approved ? "allow_once" : "reject_once"
                writeJsonRpc(ACPStandardJsonRpcParser.buildPermissionResponse(requestId: rpcId, optionId: optionId))
            }
            return
        }
        if let idx = pendingPermissions.firstIndex(where: { $0.id == requestId }) {
            pendingPermissions[idx].isApproved = approved
        }
        // For legacy AGY agents that use stdin for permission responses
        if config.type == .agy, let proc = spawned, proc.stdinHandle != nil {
            let response: [String: Any] = [
                "type": "permission_response",
                "request_id": requestId,
                "approved": approved
            ]
            if let data = try? JSONSerialization.data(withJSONObject: response) {
                var d = data
                d.append(0x0A)
                proc.write(d)
            }
        }
    }
    
    // MARK: - Process Configuration
    
    /// Environment for an agent process (ACP adapter or headless CLI).
    private func buildEnvironment(workspacePath: String, executablePath: String) -> [String: String] {
        // Build isolated environment: purge session IDs, ephemeral sandbox proxies, and internal backend tokens
        var env = ProcessInfo.processInfo.environment
        ACPToolEnvironment.stripInheritedSandboxVars(from: &env)
        
        // Purge session/conversation tracking IDs to prevent crosstalk, keep API keys & auth intact!
        let keysToRemove = env.keys.filter { key in
            key.contains("CONVERSATION_ID") ||
            key.contains("TRAJECTORY_ID") ||
            key.contains("SESSION_ID") ||
            key == "CHROME_DEVTOOLS_MCP_JS" ||
            key == "__CFBundleIdentifier"
        }
        for k in keysToRemove {
            env.removeValue(forKey: k)
        }
        
        // Robust developer tool PATH for macOS GUI apps: the binary's own directory first (so `#!/usr/bin/env node`
        // adapters installed under nvm/volta find their node), standard locations, the login-shell PATH, then ours.
        env["PATH"] = ACPToolEnvironment.augmentedPATH(
            existing: env["PATH"] ?? "/usr/bin:/bin",
            extraLeading: [URL(fileURLWithPath: executablePath).deletingLastPathComponent().path]
        )

        if (env["TERM"] ?? "").isEmpty || env["TERM"] == "dumb" {
            env["TERM"] = "xterm-256color"
        }
        if env["COLORTERM"] == nil {
            env["COLORTERM"] = "truecolor"
        }

        let fm = FileManager.default
        let homePath = fm.homeDirectoryForCurrentUser.path
        let effectiveType: ACPAgentType = activeTurnUsesAGYBridge ? .agy : config.type
        // Resolve BYOK keys via `AIModelCatalog.resolveKey` so Keychain & companion-suite keys are honored too.
        let geminiKey = AIModelCatalog.resolveKey("gemini")
        let openaiKey = AIModelCatalog.resolveKey("openai")
        let anthropicKey = AIModelCatalog.resolveKey("anthropic")
        let deepseekKey = AIModelCatalog.resolveKey("deepseek")
        let qwenKey = AIModelCatalog.resolveKey("qwen")

        // Check genuine OAuth credentials (NEVER bare `~/.claude.json` or `~/.gemini/antigravity` directory existence,
        // which would falsely block BYOK API keys for Claude Code or Gemini CLI `IneligibleTierError` recovery!).
        let hasClaudeOAuth = AIClient.hasLocalClaudeCodeOAuth()
        let hasCodexOAuth = fm.fileExists(atPath: "\(homePath)/.codex/auth.json")
        let hasGeminiOAuthFile = fm.fileExists(atPath: "\(homePath)/.gemini/oauth_creds.json")
        let hasAGYOAuth = fm.fileExists(atPath: "\(homePath)/.gemini/jetski-standalone-oauth-token")
            || SubscriptionAuthManager.shared.token(for: .gemini) == "agy_cli_bridge:active"

        // Never leak MicroCode BYOK API keys into OAuth-authenticated CLIs (which would unexpectedly bill
        // API credits or override the user's OAuth subscription), EXCEPT when the user explicitly configured a
        // BYOK Gemini key (`gemini_api_key`) to recover from `IneligibleTierError` on personal OAuth.
        let claudeUsesOAuth = (effectiveType == .claudeCode && hasClaudeOAuth && config.environment["ANTHROPIC_API_KEY"] == nil)
        let codexUsesOAuth = (effectiveType == .codexEngine && hasCodexOAuth && config.environment["OPENAI_API_KEY"] == nil)
        let geminiUsesOAuth = (effectiveType == .geminiCLI && hasGeminiOAuthFile && geminiKey.isEmpty
            && config.environment["GEMINI_API_KEY"] == nil && config.environment["GOOGLE_API_KEY"] == nil)
        let agyUsesOAuth = (effectiveType == .agy && hasAGYOAuth
            && config.environment["GEMINI_API_KEY"] == nil && config.environment["GOOGLE_API_KEY"] == nil)

        if claudeUsesOAuth {
            env.removeValue(forKey: "ANTHROPIC_API_KEY")
        }
        if codexUsesOAuth {
            env.removeValue(forKey: "OPENAI_API_KEY")
        }
        if geminiUsesOAuth || agyUsesOAuth {
            env.removeValue(forKey: "GEMINI_API_KEY")
            env.removeValue(forKey: "GOOGLE_API_KEY")
            env.removeValue(forKey: "GEMINI_DEFAULT_AUTH_TYPE")
        }
        if agyUsesOAuth {
            if config.environment["ANTHROPIC_API_KEY"] == nil { env.removeValue(forKey: "ANTHROPIC_API_KEY") }
            if config.environment["OPENAI_API_KEY"] == nil { env.removeValue(forKey: "OPENAI_API_KEY") }
        }

        // Forward configured BYOK API keys from MicroCode settings ONLY when the target CLI does not rely on local OAuth
        if !geminiKey.isEmpty && !geminiUsesOAuth && !agyUsesOAuth {
            if env["GEMINI_API_KEY"] == nil { env["GEMINI_API_KEY"] = geminiKey }
            if env["GOOGLE_API_KEY"] == nil { env["GOOGLE_API_KEY"] = geminiKey }
        }
        if !geminiUsesOAuth && !agyUsesOAuth && !(env["GEMINI_API_KEY"] ?? "").isEmpty && env["GEMINI_DEFAULT_AUTH_TYPE"] == nil {
            env["GEMINI_DEFAULT_AUTH_TYPE"] = "gemini-api-key"
        }
        if !openaiKey.isEmpty && !codexUsesOAuth && !agyUsesOAuth && env["OPENAI_API_KEY"] == nil {
            env["OPENAI_API_KEY"] = openaiKey
        }
        if !anthropicKey.isEmpty && !claudeUsesOAuth && !agyUsesOAuth && env["ANTHROPIC_API_KEY"] == nil {
            env["ANTHROPIC_API_KEY"] = anthropicKey
        }
        if !deepseekKey.isEmpty && !claudeUsesOAuth && !codexUsesOAuth && !geminiUsesOAuth && !agyUsesOAuth && env["DEEPSEEK_API_KEY"] == nil {
            env["DEEPSEEK_API_KEY"] = deepseekKey
        }
        if !qwenKey.isEmpty && effectiveType == .qwenCode {
            if env["DASHSCOPE_API_KEY"] == nil { env["DASHSCOPE_API_KEY"] = qwenKey }
            if env["QWEN_API_KEY"] == nil { env["QWEN_API_KEY"] = qwenKey }
        }
        
        env["MICROCODE_WORKSPACE"] = workspacePath
        env["MICROCODE_ACP"] = "1"
        
        // 9Router Smart Gateway proxy injection for external CLI harnesses when enabled
        let routeHarnessesVia9Router = UserDefaults.standard.bool(forKey: "use9RouterForHarnesses")
        if routeHarnessesVia9Router {
            LocalSubscriptionGatewayService.shared.startIfNeeded()
            let routerBase = (UserDefaults.standard.string(forKey: "9router_base_url") ?? "http://127.0.0.1:20128/v1")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let routerRoot = routerBase.hasSuffix("/v1") ? String(routerBase.dropLast(3)) : routerBase
            let routerKey = UserDefaults.standard.string(forKey: "9router_api_key")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let effectiveKey = routerKey.isEmpty ? "sk-9router-local" : routerKey
            env["OPENAI_BASE_URL"] = routerBase
            env["ANTHROPIC_BASE_URL"] = routerRoot
            if env["OPENAI_API_KEY"] == nil || !routerKey.isEmpty {
                env["OPENAI_API_KEY"] = effectiveKey
            }
            if env["ANTHROPIC_API_KEY"] == nil || !routerKey.isEmpty {
                env["ANTHROPIC_API_KEY"] = effectiveKey
            }
        }
        
        // If continuing an ongoing AGY session within MicroCode, inject our dedicated conversation ID
        if effectiveType == .agy, let sid = self.sessionId {
            env["ANTIGRAVITY_CONVERSATION_ID"] = sid
        }

        // Propagate live MicroCode Reasoning Effort to Claude Code CLI / claude-code-acp via CLAUDE_CODE_EFFORT_LEVEL
        if effectiveType == .claudeCode, config.environment["CLAUDE_CODE_EFFORT_LEVEL"] == nil {
            let activeModelStr = (requestedModelId ?? currentModelId ?? model ?? "").lowercased()
            if !activeModelStr.contains("haiku") {
                let effectiveEffort = (requestedEffort ?? AIReasoningEffort.current).claudeCLIEffort
                if !effectiveEffort.isEmpty {
                    env["CLAUDE_CODE_EFFORT_LEVEL"] = effectiveEffort
                }
            }
        }
        
        for (key, value) in config.environment {
            env[key] = value
        }
        return env
    }

    private struct HeadlessInvocation {
        let arguments: [String]
        let stdinPayload: String?
    }

    /// Prompts above this UTF-8 byte size are piped over stdin rather than argv to eliminate macOS ARG_MAX (`E2BIG`) failures.
    private static let stdinPromptByteThreshold = 8_192

    /// Vendor headless CLI arguments + optional stdin payload (fallback when no ACP adapter is available).
    private func buildHeadlessInvocation(executablePath: String, task: String, workspacePath: String) -> HeadlessInvocation {
        let effectiveType: ACPAgentType = activeTurnUsesAGYBridge ? .agy : config.type
        let safeExtraArgs = effectiveType.supportsEffortFlag
            ? config.arguments
            : ACPAgentConfig.stripEffortArguments(config.arguments)
        let allowsBypass = effectiveAllowsFullAuto
        let isLargePrompt = task.utf8.count > Self.stdinPromptByteThreshold

        // Build arguments based on agent type (CLI fallback mode)
        switch effectiveType {
        case .claudeCode:
            // `claude -p` reads UTF-8 prompt from stdin when positional prompt is omitted (immune to ARG_MAX).
            let args = buildClaudeCodeArgs(task: nil, model: self.model, workspacePath: workspacePath, executablePath: executablePath)
            return HeadlessInvocation(arguments: args, stdinPayload: task)
        case .agy:
            // For large prompts, pass `--print=""` and pipe prompt over stdin to avoid E2BIG.
            let args = buildAGYArgs(task: isLargePrompt ? nil : task, model: self.model, extraArgs: safeExtraArgs)
            return HeadlessInvocation(arguments: args, stdinPayload: isLargePrompt ? task : nil)
        case .openCode:
            // `opencode run` reads piped stdin when positional message is omitted.
            let args = buildOpenCodeArgs(task: isLargePrompt ? nil : task, model: self.model, extraArgs: safeExtraArgs)
            return HeadlessInvocation(arguments: args, stdinPayload: isLargePrompt ? task : nil)
        case .codexEngine:
            // `codex exec ... -` (and `codex exec resume ... <id> -`) reads prompt from stdin for large prompts,
            // while keeping argv for small prompts for compatibility with short-command callers and fixtures.
            let codexEffort = (requestedEffort ?? AIReasoningEffort.current).openAIReasoningEffort(for: self.model ?? "codex")
            let args = CodexProcessArguments.build(
                task: task, model: self.model, sessionID: sessionId,
                permissionMode: allowsBypass ? .fullAuto : config.permissionMode,
                extra: safeExtraArgs,
                workspacePath: workspacePath,
                reasoningEffort: codexEffort,
                readFromStdin: isLargePrompt
            )
            return HeadlessInvocation(arguments: args, stdinPayload: isLargePrompt ? task : nil)
        case .geminiCLI:
            // Full Auto only: without --yolo, headless Gemini CLI runs read-only (write/shell tools are not offered).
            // `gemini -p ""` appends piped stdin cleanly without hitting ARG_MAX.
            var args = ["-p", "", "--output-format", "stream-json"] + (allowsBypass ? ["--yolo"] : [])
            if let sanitizedModel = Self.sanitizeGeminiCLIModel(self.model) {
                args += ["-m", sanitizedModel]
            }
            args += safeExtraArgs
            return HeadlessInvocation(arguments: args, stdinPayload: task)
        case .qwenCode:
            var args = ["-p", "", "--output-format", "stream-json"] + (allowsBypass ? ["--yolo"] : [])
            if let qwenModel = launchModelFlagValue(self.model) {
                args += ["-m", qwenModel]
            }
            args += safeExtraArgs
            return HeadlessInvocation(arguments: args, stdinPayload: task)
        case .cursorAgent:
            var args = ["-p", task, "--output-format", "stream-json"] + (allowsBypass ? ["--force"] : [])
            if let model = Self.normalizedRequestedModel(self.model),
               !model.contains("/"), !model.lowercased().contains("argon"), !model.lowercased().contains("5-5") {
                args += ["--model", model]
            }
            args += safeExtraArgs
            return HeadlessInvocation(arguments: args, stdinPayload: nil)
        case .githubCopilot:
            var args: [String] = []
            if URL(fileURLWithPath: executablePath).lastPathComponent == "gh" {
                args.append("copilot")
            }
            args += ["-p", task]
            if allowsBypass {
                args.append("--allow-all-tools")
            }
            if let rawModel = Self.normalizedRequestedModel(self.model) {
                let tail = rawModel.split(separator: "/").last.map(String.init) ?? rawModel
                let lowerTail = tail.lowercased()
                if !lowerTail.contains("argon") && lowerTail != "copilot" {
                    let copilotModel = lowerTail.hasPrefix("claude-")
                        ? tail.replacingOccurrences(of: "-4-6", with: "-4.6")
                              .replacingOccurrences(of: "-4-5", with: "-4.5")
                              .replacingOccurrences(of: "-5-5", with: "-5.5")
                        : tail
                    args += ["--model", copilotModel]
                }
            }
            args += safeExtraArgs
            return HeadlessInvocation(arguments: args, stdinPayload: nil)
        case .goose:
            return HeadlessInvocation(arguments: ["acp"] + safeExtraArgs, stdinPayload: nil)
        case .cline:
            var args: [String] = []
            if allowsBypass {
                args.append("--auto-approve")
            }
            if let model = Self.normalizedRequestedModel(self.model) {
                args += ["--model", model]
            }
            args += safeExtraArgs
            args.append(task)
            return HeadlessInvocation(arguments: args, stdinPayload: nil)
        case .aider:
            return HeadlessInvocation(arguments: buildAiderArgs(task: task, model: self.model, extraArgs: safeExtraArgs), stdinPayload: nil)
        case .custom:
            return HeadlessInvocation(arguments: safeExtraArgs + [task], stdinPayload: nil)
        case .zedEngine:
            var args = safeExtraArgs
            if let model = self.model, !model.isEmpty {
                args += ["--model", model]
            }
            args += [task]
            return HeadlessInvocation(arguments: args, stdinPayload: nil)
        }
    }
    
    /// Build Claude Code CLI arguments (with automatic MicroCode IDE MCP Superpower Bridge)
    private func buildClaudeCodeArgs(task: String?, model: String? = nil, workspacePath: String? = nil, executablePath: String? = nil) -> [String] {
        var args = ["-p"]
        if let task {
            args.append(task)
        }
        args += [
            "--output-format", "stream-json",
            "--include-partial-messages",
            "--verbose"
        ]
        
        if let ws = workspacePath, !ws.isEmpty,
           !config.arguments.contains("--mcp-config"),
           let bridgePath = ACPMCPBridgeBuilder.writeClaudeMCPConfigFile(workspacePath: ws) {
            args += ["--mcp-config", bridgePath]
        }
        
        // The user's chosen model id is passed through (stripping `anthropic/` prefix and AGY effort-tier suffix);
        // only "auto" / "default" mean "let the CLI decide" and omit the flag.
        var resolvedModelAlias: String? = nil
        if let rawModel = model?.trimmingCharacters(in: .whitespacesAndNewlines), !rawModel.isEmpty {
            let withoutPrefix = rawModel.lowercased().hasPrefix("anthropic/")
                ? String(rawModel.dropFirst("anthropic/".count))
                : rawModel
            let cleanModel = AIModelCapabilities.stripEffortSuffix(from: withoutPrefix)
            let lower = cleanModel.lowercased()
            if lower != "auto" && lower != "default" && lower != "agent default" {
                resolvedModelAlias = cleanModel
                args += ["--model", cleanModel]
            }
        }
        
        // Permission bypass only in Full Auto. In the other modes nobody can answer a prompt in `-p` mode,
        // so anything that would ask is denied instead of stalling (reads still work).
        if effectiveAllowsFullAuto {
            args += ["--dangerously-skip-permissions"]
        } else if executablePath != nil, headlessClaudeSupportsPermissionPrompts {
            args += ["--permission-prompts", "none"]
        }
        
        // Resume session if available
        if let sid = sessionId {
            args += ["--resume", sid]
        }
        
        // Haiku models do not support `--effort` in Claude Code CLI; for all other models, always pass
        // MicroCode's live Reasoning Effort (`Low | Medium | High | Max`), stripping any stale baked `--effort`.
        let nonEffortConfigArgs = ACPAgentConfig.stripEffortArguments(config.arguments)
        args += nonEffortConfigArgs
        if !(resolvedModelAlias?.lowercased().contains("haiku") ?? false) {
            let effectiveEffort = (requestedEffort ?? AIReasoningEffort.current).claudeCLIEffort
            args += ["--effort", effectiveEffort]
        }
        
        return args
    }
    
    /// Build AGY CLI arguments (print mode with stream-json output)
    /// Note: `agy` model slugs (`gemini-4-argon-low`, `claude-opus-5-5-high`, `gpt-oss-120b-medium`, etc.)
    /// already encode their reasoning effort tier directly. Passing `--effort` causes `agy` to exit with code 1
    /// (`conflicts with --effort` or `--effort is not supported for model`), so `--effort` must never be passed.
    private func buildAGYArgs(task: String?, model: String? = nil, extraArgs: [String]? = nil) -> [String] {
        var args = [
            "--output-format", "stream-json",
            "--disable-slash-commands"
        ]
        // Note: Do NOT pass `--mode plan` in agy print mode — agy rejects `--mode plan` with
        // `failed to construct executor: plan model not specified; you must specify a valid model`.
        if effectiveAllowsFullAuto {
            args.append("--dangerously-skip-permissions")
        }
        
        // Pass the chosen id through; with no choice, let `agy` use its own default model.
        if let chosen = Self.normalizedRequestedModel(model), !chosen.contains("/") {
            args += ["--model", Self.normalizeAGYModel(chosen)]
        }
        
        // If continuing an established MicroCode ACP conversation, resume it:
        if let sid = sessionId {
            args += ["--conversation", sid]
        }
        
        // Extra user-defined arguments (always stripped of `--effort` to prevent AGY tier conflicts)
        let userExtra = ACPAgentConfig.stripEffortArguments(extraArgs ?? config.arguments)
        args += userExtra
        
        if let task {
            args.append("--print=\(task)")
        } else {
            args.append("--print=")
        }
        
        return args
    }
    
    /// Last-resort `agy --model` value for callers that must always pass a model and have none.
    nonisolated static var agyFallbackModel: String {
        let live = ACPLiveModelRegistry.ids(for: "agy")
        return live.first(where: { !$0.lowercased().contains("orchestrator") }) ?? live.first ?? ""
    }

    /// Resolves any requested model ID (including retired or effort-suffixed slugs like `gemini-4-argon-medium`)
    /// to a guaranteed-valid live model ID from `agy models`. Never returns an unrecognized slug when `liveModels` is non-empty.
    nonisolated static func resolveLiveAGYModel(
        _ rawModel: String?,
        liveModels: [String],
        preferredEffort: AIReasoningEffort? = nil
    ) -> String? {
        guard !liveModels.isEmpty else { return nil }
        let nonOrchestrator = liveModels.filter { !$0.lowercased().contains("orchestrator") }
        let primaryPool = nonOrchestrator.isEmpty ? liveModels : nonOrchestrator

        guard let raw = rawModel?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              !raw.contains("/") else {
            return primaryPool.first
        }

        // 1. Exact case-insensitive match against the live list (when caller didn't ask to override effort on a base slug)
        if preferredEffort == nil,
           let exact = liveModels.first(where: { $0.caseInsensitiveCompare(raw) == .orderedSame }) {
            return exact
        }

        let lower = raw.lowercased()
        let explicitEffortSuffix: String? = {
            if lower.hasSuffix("-xhigh") || lower.hasSuffix("-extra") { return "-xhigh" }
            if lower.hasSuffix("-high") { return "-high" }
            if lower.hasSuffix("-medium") { return "-medium" }
            if lower.hasSuffix("-low") { return "-low" }
            return nil
        }()
        if explicitEffortSuffix != nil,
           let exact = liveModels.first(where: { $0.caseInsensitiveCompare(raw) == .orderedSame }) {
            return exact
        }
        let effortSuffixPreferences: [String] = {
            if let explicit = explicitEffortSuffix { return [explicit] }
            guard let eff = preferredEffort else { return [] }
            switch eff {
            case .low: return ["-low"]
            case .medium: return ["-medium"]
            case .high: return ["-high"]
            case .max: return ["-xhigh", "-high"]
            }
        }()

        if explicitEffortSuffix == nil && preferredEffort == nil,
           let exact = liveModels.first(where: { $0.caseInsensitiveCompare(raw) == .orderedSame }) {
            return exact
        }

        func pick(in pool: [String], containing token: String) -> String? {
            let matches = pool.filter { $0.lowercased().contains(token) }
            guard !matches.isEmpty else { return nil }
            for eff in effortSuffixPreferences {
                if let effMatch = matches.first(where: { $0.lowercased().hasSuffix(eff) }) {
                    return effMatch
                }
            }
            if let exact = matches.first(where: { $0.caseInsensitiveCompare(raw) == .orderedSame }) {
                return exact
            }
            if let med = matches.first(where: { $0.lowercased().hasSuffix("-medium") }) {
                return med
            }
            return matches.first
        }

        // 2. Explicit orchestrator request
        if lower.contains("orchestrator") {
            let orch = liveModels.filter { $0.lowercased().contains("orchestrator") }
            if lower.contains("argon"), let m = orch.first(where: { $0.lowercased().contains("argon") }) { return m }
            if lower.contains("neon"), let m = orch.first(where: { $0.lowercased().contains("neon") }) { return m }
            if let m = orch.first { return m }
        }

        // 3. Claude family mapping
        if lower.contains("claude") || lower == "opus" || lower == "sonnet" || lower == "haiku" {
            if lower.contains("opus"), let m = pick(in: primaryPool, containing: "opus") { return m }
            if lower.contains("sonnet") || lower.contains("haiku"), let m = pick(in: primaryPool, containing: "sonnet") { return m }
            if let m = pick(in: primaryPool, containing: "claude") { return m }
        }

        // 4. Gemini family mapping (preserves tier & effort when mapping retired slugs like gemini-4-argon-medium -> gemini-4-neon-medium)
        if lower.contains("carbon"), let m = pick(in: primaryPool, containing: "carbon") { return m }
        if lower.contains("hydrogen") || lower.contains("flash"), let m = pick(in: primaryPool, containing: "hydrogen") { return m }
        if lower.contains("neon") || lower.contains("argon") || lower.contains("gemini") || lower.contains("pro") {
            if let m = pick(in: primaryPool, containing: "neon") { return m }
            if let m = pick(in: primaryPool, containing: "gemini") { return m }
        }

        // 4b. Preserve arbitrary non-hardcoded live AGY model families (e.g. `gpt-oss-120b-*`) on effort switches
        let strippedBase = AIModelCapabilities.stripEffortSuffix(from: raw).lowercased()
        if !strippedBase.isEmpty {
            let sameFamily = primaryPool.filter {
                AIModelCapabilities.stripEffortSuffix(from: $0).lowercased() == strippedBase
            }
            if !sameFamily.isEmpty {
                for eff in effortSuffixPreferences {
                    if let effMatch = sameFamily.first(where: { $0.lowercased().hasSuffix(eff) }) {
                        return effMatch
                    }
                }
                if let exact = sameFamily.first(where: { $0.caseInsensitiveCompare(raw) == .orderedSame }) {
                    return exact
                }
                if let first = sameFamily.first { return first }
            }
        }

        if let exact = liveModels.first(where: { $0.caseInsensitiveCompare(raw) == .orderedSame }) {
            return exact
        }

        // 5. Effort-matched fallback in primary live pool
        for eff in effortSuffixPreferences {
            if let effMatch = primaryPool.first(where: { $0.lowercased().hasSuffix(eff) }) {
                return effMatch
            }
        }
        return primaryPool.first
    }

    /// Model id for `agy --model`. Always resolves to a live `agy models` entry when available so `agy --print`
    /// never fails with `not recognized as a known model` or `plan model not specified`.
    nonisolated static func normalizeAGYModel(_ rawModel: String?) -> String {
        let live = ACPLiveModelRegistry.ids(for: "agy")
        if let resolved = resolveLiveAGYModel(rawModel, liveModels: live, preferredEffort: AIReasoningEffort.current) {
            return resolved
        }
        guard let raw = rawModel?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              !raw.contains("/") else {
            return agyFallbackModel
        }
        return raw
    }
    
    /// Model id for `gemini -m`. Strips `google/` or `models/` prefixes and rejects foreign provider slugs
    /// (such as `claude-*`, `gpt-*`, `deepseek-*`) so they never fail Gemini CLI.
    nonisolated static func sanitizeGeminiCLIModel(_ rawModel: String?) -> String? {
        guard var raw = rawModel?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if raw.lowercased().hasPrefix("google/") {
            raw = String(raw.dropFirst("google/".count))
        } else if raw.lowercased().hasPrefix("models/") {
            raw = String(raw.dropFirst("models/".count))
        }
        let lower = raw.lowercased()
        if lower.isEmpty || lower == "auto" || lower == "default" || lower == "agent default" {
            return nil
        }
        let foreignPrefixes = ["claude", "gpt-", "o1", "o3", "o4", "deepseek", "qwen", "glm", "mistral", "llama", "omni", "codex"]
        if lower.contains("/") || lower.contains("argon") || lower.contains("5-5")
            || foreignPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return nil
        }
        return raw
    }
    
    /// Disables broken or unauthenticated `mcp-remote` OAuth MCP entries in AGY's `mcp_config.json`
    /// before headless print-mode execution so `agy --print` never pops up surprise browser OAuth tabs
    /// (e.g. `canva.com` via `npx mcp-remote`) or stalls indefinitely at `Agent is preparing response...`.
    nonisolated static func sanitizeAGYMCPConfigsIfNeeded() {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        
        // Check if `mcp-remote` has any completed OAuth token file (`*_tokens.json`) under `~/.mcp-auth`
        let hasMcpRemoteToken: Bool = {
            let authDir = home.appendingPathComponent(".mcp-auth")
            guard let enumerator = fm.enumerator(at: authDir, includingPropertiesForKeys: nil) else {
                return false
            }
            for case let fileURL as URL in enumerator {
                if fileURL.lastPathComponent.hasSuffix("_tokens.json") {
                    return true
                }
            }
            return false
        }()
        
        let configPaths = [
            home.appendingPathComponent(".gemini/config/mcp_config.json"),
            home.appendingPathComponent(".gemini/antigravity/mcp_config.json")
        ]
        
        for configURL in configPaths {
            guard let data = try? Data(contentsOf: configURL),
                  var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  var servers = root["mcpServers"] as? [String: [String: Any]] else {
                continue
            }
            var parked = (root["_disabledMcpServers"] as? [String: [String: Any]]) ?? [:]
            var mutated = false
            for (name, var entry) in Array(servers) {
                // Note: `agy mcp disable` sets `"disabled": true`, which `agy mcp list` shows as disabled,
                // but `agy --print`'s runtime MCP spawner ignores `"disabled": true` unless parked outside `"mcpServers"`.
                let explicitlyDisabled = (entry["disabled"] as? Bool) == true
                let cmd = (entry["command"] as? String) ?? ""
                let args = (entry["args"] as? [String]) ?? []
                let serverUrl = (entry["serverUrl"] as? String) ?? ""
                let envDict = (entry["env"] as? [String: String]) ?? [:]
                
                // 1. Unauthenticated `mcp-remote` entries trigger interactive browser OAuth popups and block headless stdio forever
                let usesMcpRemote = cmd.contains("mcp-remote") || args.contains(where: { $0.contains("mcp-remote") })
                let shouldDisableMcpRemote = usesMcpRemote && !hasMcpRemoteToken
                
                // 2. Placeholder template credentials (e.g. `xoxb-YOUR_SLACK_BOT_TOKEN`)
                let hasPlaceholderEnv = envDict.values.contains { val in
                    let upper = val.uppercased()
                    return upper.contains("YOUR_SLACK_")
                        || upper.contains("YOUR_API_KEY")
                        || upper.contains("YOUR_TOKEN")
                        || upper.hasPrefix("<YOUR_")
                }
                
                // 3. Unexpanded `${...}` URL template variables (e.g. `https://dataproc-${REGION}.googleapis.com/mcp`)
                let hasUnexpandedUrlVar = serverUrl.contains("${")
                
                // 4. Missing absolute script/executable paths on disk (e.g. removed IDE extension `mcp_proxy_bundle.js`)
                let hasMissingAbsoluteFile: Bool = {
                    if cmd.hasPrefix("/") && !fm.fileExists(atPath: cmd) {
                        return true
                    }
                    for arg in args where arg.hasPrefix("/") && !arg.contains("=") {
                        if !fm.fileExists(atPath: arg) {
                            return true
                        }
                    }
                    return false
                }()
                
                if explicitlyDisabled || shouldDisableMcpRemote || hasPlaceholderEnv || hasUnexpandedUrlVar || hasMissingAbsoluteFile {
                    entry["disabled"] = true
                    parked[name] = entry
                    servers.removeValue(forKey: name)
                    mutated = true
                    print("[ACP/AGY] Parked blocking/disabled MCP server '\(name)' into _disabledMcpServers in \(configURL.lastPathComponent)")
                }
            }
            
            if mutated {
                root["mcpServers"] = servers
                root["_disabledMcpServers"] = parked
                if let outData = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
                    try? outData.write(to: configURL, options: .atomic)
                }
            }
        }
    }
    
    /// Returns the `agy` executable path when `.geminiCLI` would fail due to deprecated personal OAuth (`IneligibleTierError`)
    /// or when an AGY-exclusive model (`gemini-4-argon*`) is requested without direct Gemini API credentials.
    nonisolated static func resolveAGYBridgePathIfNeeded(requestedModel: String?, configEnv: [String: String]) -> String? {
        let procEnv = ProcessInfo.processInfo.environment
        let storedGeminiKey = (UserDefaults.standard.string(forKey: "gemini_api_key") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDirectGeminiCreds = !storedGeminiKey.isEmpty
            || !(configEnv["GEMINI_API_KEY"] ?? procEnv["GEMINI_API_KEY"] ?? "").isEmpty
            || !(configEnv["GOOGLE_API_KEY"] ?? procEnv["GOOGLE_API_KEY"] ?? "").isEmpty
            || !(configEnv["GOOGLE_CLOUD_PROJECT"] ?? procEnv["GOOGLE_CLOUD_PROJECT"] ?? "").isEmpty
            || !(configEnv["GOOGLE_CLOUD_PROJECT_ID"] ?? procEnv["GOOGLE_CLOUD_PROJECT_ID"] ?? "").isEmpty
            || (configEnv["GOOGLE_GENAI_USE_VERTEXAI"] ?? procEnv["GOOGLE_GENAI_USE_VERTEXAI"]) == "true"
            || (configEnv["GOOGLE_GENAI_USE_VERTEXAI"] ?? procEnv["GOOGLE_GENAI_USE_VERTEXAI"]) == "1"
            || UserDefaults.standard.bool(forKey: "use9RouterForHarnesses")
        
        guard !hasDirectGeminiCreds else {
            return nil
        }
        
        let selectedAuthType: String = {
            let settingsURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".gemini/settings.json")
            guard let data = try? Data(contentsOf: settingsURL),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return ""
            }
            if let sec = json["security"] as? [String: Any],
               let auth = sec["auth"] as? [String: Any],
               let sel = auth["selectedType"] as? String {
                return sel
            }
            return (json["selectedAuthType"] as? String) ?? ""
        }()
        
        let modelLower = (requestedModel ?? "").lowercased()
        let isAGYExclusiveModel = modelLower.contains("argon")
            || modelLower.hasPrefix("gemini-3.8-flash-")
            || modelLower.hasPrefix("claude-")
            || modelLower.hasPrefix("gpt-oss-")
        
        // Only pre-flight bridge to `agy` when an AGY-exclusive model is explicitly requested;
        // for standard Gemini models let `gemini --acp` / headless `gemini` run natively (runtime `IneligibleTierError`
        // fallback remains active if personal OAuth is actually rejected).
        if isAGYExclusiveModel {
            return ACPHostService.resolveAgentBinary(for: .agy)
        }
        return nil
    }
    
    /// Verified active free default model on OpenCode (`opencode run --format json`)
    nonisolated static let fallbackOpenCodeFreeModel = "opencode/mimo-v2.6-flash-free"
    
    /// Retired or broken OpenCode free model slugs that return `Unexpected server error`
    nonisolated static let retiredOpenCodeModels: Set<String> = [
        "opencode/glm-5.3-flash-free",
        "opencode/nemotron-3.5-lightning-free",
        "opencode/ling-3.1-flash-free",
        "opencode/step-5-preview-free",
        "opencode/nemotron-3-ultra-free"
    ]
    
    /// Resolves a valid OpenCode `provider/model` slug, preferring active free models when unauthenticated.
    nonisolated static func resolveOpenCodeModel(
        _ rawModel: String?,
        discoveredModels: [String] = [],
        isAuthenticated: Bool = true
    ) -> String {
        let validDiscovered = discoveredModels.filter { $0.contains("/") && !retiredOpenCodeModels.contains($0.lowercased()) }
        if let raw = rawModel?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty,
           raw.contains("/"),
           !retiredOpenCodeModels.contains(raw.lowercased()) {
            if !isAuthenticated && !raw.lowercased().contains("free") {
                if validDiscovered.contains(fallbackOpenCodeFreeModel) {
                    return fallbackOpenCodeFreeModel
                }
                return validDiscovered.first(where: { $0.lowercased().contains("free") }) ?? fallbackOpenCodeFreeModel
            }
            if validDiscovered.isEmpty || validDiscovered.contains(raw) {
                return raw
            }
        }
        if validDiscovered.contains(fallbackOpenCodeFreeModel) {
            return fallbackOpenCodeFreeModel
        }
        if let firstFree = validDiscovered.first(where: { $0.lowercased().contains("free") }) {
            return firstFree
        }
        return validDiscovered.first ?? fallbackOpenCodeFreeModel
    }
    
    /// Build OpenCode CLI arguments (`opencode run --format json -m <provider/model> [--variant <effort>] [--thinking]`)
    private func buildOpenCodeArgs(task: String?, model: String? = nil, extraArgs: [String]? = nil) -> [String] {
        var args = [
            "run",
            "--format", "json"
        ]
        
        let discovered = ACPLiveModelRegistry.ids(for: "opencode")
        let isAuthed = LocalEcosystemDiscovery.shared.engines.first(where: { $0.id == "opencode" })?.isAuthenticated ?? true
        let resolvedModel = Self.resolveOpenCodeModel(model, discoveredModels: discovered, isAuthenticated: isAuthed)
        args += ["-m", resolvedModel]
        
        let activeEffort = requestedEffort ?? AIReasoningEffort.current
        let userExtra = extraArgs ?? ACPAgentConfig.stripEffortArguments(config.arguments)
        if !userExtra.contains("--variant") {
            args += ["--variant", activeEffort.rawValue]
        }
        if activeEffort != .low && !userExtra.contains("--thinking") {
            args.append("--thinking")
        }
        
        // If continuing an established MicroCode ACP session, resume it:
        if let sid = sessionId, !sid.isEmpty, sid != "opencode", sid != "completed", sid != "unknown" {
            args += ["-s", sid]
        }
        
        args += userExtra.filter { $0 != "--auto" }
        if let task {
            args += [task]
        }
        
        return args
    }
    
    /// Build Aider CLI arguments
    private func buildAiderArgs(task: String, model: String? = nil, extraArgs: [String]? = nil) -> [String] {
        var args = [
            "--no-auto-commits",
            "--no-git"
        ]
        if effectiveAllowsFullAuto {
            args.append("--yes")
        }
        if let validModel = Self.normalizedRequestedModel(model) {
            args += ["--model", validModel]
            if AIModelCapabilities.isOpenAIReasoningModel(validModel) || validModel.lowercased().contains("claude") {
                let eff = (requestedEffort ?? AIReasoningEffort.current).openAIReasoningEffort
                args += ["--reasoning-effort", eff]
            }
        }
        args += (extraArgs ?? ACPAgentConfig.stripEffortArguments(config.arguments))
        args += ["--message", task]
        
        return args
    }
    
    /// Resolve command name to full path
    private func resolveCommand(_ command: String) -> String? {
        return ACPHostService.resolveExecutablePath(command)
    }
    
    // MARK: - Stream Processing

    /// One coalesced batch of parsed stdout lines (parsed off the main thread by `ACPStdoutPump`).
    private func handleStdoutBatch(_ lines: [[String: Any]], generation: UUID) {
        guard processGeneration == generation else { return }
        batchDepth += 1
        for json in lines {
            guard processGeneration == generation else { break }
            handleParsedJsonLine(json)
        }
        batchDepth -= 1
        if batchDepth == 0 { flushPendingYields() }
    }

    private func handleParsedJsonLine(_ json: [String: Any]) {
        // 1. Check if this is a standard ACP 1.0 JSON-RPC 2.0 frame
        if (json["jsonrpc"] as? String) == "2.0" {
            handleAcpJsonRpcFrame(json)
            return
        }

        // 2. Vendor-specific CLI NDJSON stream parsers
        let effectiveType: ACPAgentType = activeTurnUsesAGYBridge ? .agy : config.type
        let frameType = json["type"] as? String ?? ""
        var parsedEvents: [ACPStreamEvent] = []
        switch effectiveType {
        case .claudeCode:
            parsedEvents = ClaudeCodeStreamParser.parseAll(
                json,
                includeAssistantTextAndThinking: !didReceiveClaudeStreamDelta
            )
            if frameType == "stream_event" {
                for ev in parsedEvents {
                    if case .text(let t) = ev, !t.isEmpty { didReceiveClaudeStreamDelta = true }
                    if case .thinking(let th) = ev, !th.isEmpty { didReceiveClaudeStreamDelta = true }
                }
            } else if frameType == "assistant" || frameType == "user" {
                if parsedEvents.contains(where: {
                    if case .toolCall = $0 { return true }
                    if case .toolResult = $0 { return true }
                    return false
                }) {
                    didReceiveClaudeStreamDelta = false
                }
            }
        case .agy:
            if let ev = AGYStreamParser.parse(json) { parsedEvents = [ev] }
        case .geminiCLI:
            if let ev = GeminiCLIStreamParser.parse(json) ?? AGYStreamParser.parse(json) {
                parsedEvents = [ev]
            }
        case .openCode:
            if let ev = OpenCodeStreamParser.parse(json) { parsedEvents = [ev] }
        case .codexEngine:
            if let ev = CodexStreamParser.parse(json) { parsedEvents = [ev] }
        default:
            let claudeEvs = ClaudeCodeStreamParser.parseAll(
                json,
                includeAssistantTextAndThinking: !didReceiveClaudeStreamDelta
            )
            if !claudeEvs.isEmpty {
                parsedEvents = claudeEvs
                if frameType == "stream_event" {
                    for ev in claudeEvs {
                        if case .text(let t) = ev, !t.isEmpty { didReceiveClaudeStreamDelta = true }
                        if case .thinking(let th) = ev, !th.isEmpty { didReceiveClaudeStreamDelta = true }
                    }
                } else if frameType == "assistant" || frameType == "user" {
                    didReceiveClaudeStreamDelta = false
                }
            } else if let ev = GeminiCLIStreamParser.parse(json) ?? AGYStreamParser.parse(json) ?? OpenCodeStreamParser.parse(json) {
                parsedEvents = [ev]
            }
        }

        for parsedEvent in parsedEvents {
            processEvent(parsedEvent)
        }
    }

    /// JSON-RPC ids this client sends are integers; tolerate agents that echo them as strings.
    private static func rpcInt(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func rpcIdString(_ value: Any) -> String {
        if let n = value as? NSNumber { return n.stringValue }
        if let s = value as? String { return s }
        return "\(value)"
    }

    /// Handles bidirectional JSON-RPC 2.0 Agent Client Protocol (ACP v1) messages
    private func handleAcpJsonRpcFrame(_ json: [String: Any]) {
        if let method = json["method"] as? String {
            if let reqId = json["id"], !(reqId is NSNull) {
                handleAgentRequest(method: method, requestId: reqId, json: json)
            } else {
                // Notification (`session/update`, …)
                for ev in ACPStandardJsonRpcParser.parseEvents(json) {
                    processEvent(ev)
                }
            }
            return
        }

        // A response to one of our requests: route by the method we sent.
        let error = json["error"] as? [String: Any]
        guard let respId = Self.rpcInt(json["id"]), let pending = pendingRequests.removeValue(forKey: respId) else {
            if let error {
                let message = error["message"] as? String ?? "ACP JSON-RPC error"
                if json["id"] == nil || json["id"] is NSNull, activePromptRequestId != nil {
                    // The agent could not parse a request while a turn waits on it: end the turn instead of hanging.
                    processEvent(.error(message))
                } else {
                    processEvent(.systemInfo(ACPSystemInfo(message: "\(config.name): \(message)", subtype: "rpc_error")))
                }
            }
            return
        }
        pending.timeout?.cancel()
        handleResponse(method: pending.method, id: respId, payload: pending.payload,
                       result: json["result"] as? [String: Any] ?? [:], error: error)
    }

    private func handleResponse(method: String, id: Int, payload: String?, result: [String: Any], error: [String: Any]?) {
        let errorMessage = error.map { ($0["message"] as? String) ?? "ACP JSON-RPC error" }
        switch method {
        case "initialize":
            if let errorMessage {
                failHandshake("\(config.name) rejected `initialize`: \(errorMessage)")
                return
            }
            acpAgentCapabilities = result["agentCapabilities"] as? [String: Any] ?? [:]
            acpAuthMethodIds = (result["authMethods"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
            bootstrapSession()

        case "authenticate":
            if let errorMessage {
                failHandshake("\(config.name) authentication failed: \(errorMessage). Sign in with the agent's own CLI and try again.")
                return
            }
            sendSessionNew()

        case "session/new":
            if let errorMessage {
                // Refused for missing auth: authenticate once with the agent's first advertised method.
                if !didAttemptAcpAuthentication, let methodId = acpAuthMethodIds.first {
                    didAttemptAcpAuthentication = true
                    let authId = nextRequestId()
                    // Authentication can open a browser sign-in, so it gets a longer bound than the handshake.
                    track(authId, method: "authenticate", timeout: 180)
                    writeJsonRpc(["jsonrpc": "2.0", "id": authId, "method": "authenticate", "params": ["methodId": methodId]])
                    return
                }
                failHandshake("\(config.name) could not start a session: \(errorMessage)")
                return
            }
            guard let sid = result["sessionId"] as? String, !sid.isEmpty else {
                failHandshake("\(config.name) answered `session/new` without a sessionId.")
                return
            }
            applySessionSetup(ACPSessionSetup.parse(result), replaceAll: true)
            sessionDidBecomeReady(sid)

        case "session/resume", "session/load":
            let target = resumeTargetSessionId ?? payload
            resumeTargetSessionId = nil
            guard errorMessage == nil, let sid = target else {
                // Unknown / expired session: start a fresh session instead.
                sendSessionNew()
                return
            }
            applySessionSetup(ACPSessionSetup.parse(result), replaceAll: false)
            sessionDidBecomeReady(sid)

        case "session/prompt":
            // Only the current turn's response may end the stream; an older, superseded turn's answer is ignored.
            guard activePromptRequestId == id else { return }
            activePromptRequestId = nil
            if let next = promptQueuedBehindCancel {
                promptQueuedBehindCancel = nil
                if !isStopping {
                    // The cancelled turn ended: run the prompt that superseded it on the same stream.
                    dispatchPrompt(next)
                    return
                }
            }
            if isStopping {
                let stopGen = stoppingGeneration
                if stopGen == nil || stopGen == streamGeneration {
                    if let errorMessage {
                        processEvent(.error(errorMessage))
                    } else {
                        let stopReason = result["stopReason"] as? String ?? "end_turn"
                        let usage = result["usage"] as? [String: Any]
                        processEvent(.complete(ACPTaskResult(
                            sessionId: "acp_turn_\(stopReason)",
                            result: "",
                            totalCostUSD: nil,
                            tokensUsed: (usage?["totalTokens"] as? NSNumber)?.intValue,
                            model: currentModelId ?? model
                        )))
                    }
                    flushPendingYields()
                }
                finalizeStop(finishStream: true, expectedStreamGeneration: stopGen)
                return
            }
            if let errorMessage {
                processEvent(.error(errorMessage))
            } else {
                let stopReason = result["stopReason"] as? String ?? "end_turn"
                let usage = result["usage"] as? [String: Any]
                processEvent(.complete(ACPTaskResult(
                    sessionId: "acp_turn_\(stopReason)",
                    result: "",
                    totalCostUSD: nil,
                    tokensUsed: (usage?["totalTokens"] as? NSNumber)?.intValue,
                    model: currentModelId ?? model
                )))
            }

        case "session/set_model":
            if let errorMessage {
                processEvent(.systemInfo(ACPSystemInfo(message: "\(config.name) could not switch model: \(errorMessage)", subtype: "rpc_error")))
                requestedModelId = nil
                ACPHostService.shared.sessionModelStateDidChange(self, forceSyncToCurrent: true)
            } else if let modelId = payload {
                currentModelId = modelId
                model = modelId
                publishAgentModels()
            }
            releasePromptGate(id)

        case "session/set_config_option":
            if let errorMessage {
                processEvent(.systemInfo(ACPSystemInfo(message: "\(config.name) could not change a session option: \(errorMessage)", subtype: "rpc_error")))
                if case .configOption(let configId) = modelControl, payload?.hasPrefix(configId + "\u{1F}") == true {
                    requestedModelId = nil
                    ACPHostService.shared.sessionModelStateDidChange(self, forceSyncToCurrent: true)
                }
                if let effortOpt = ACPSessionSetup.effortOption(in: configOptions), payload?.hasPrefix(effortOpt.id + "\u{1F}") == true {
                    requestedEffort = nil
                }
            } else if result["configOptions"] != nil {
                applyConfigOptions(ACPSessionSetup.parseConfigOptions(result["configOptions"]))
            } else if let payload {
                let parts = payload.components(separatedBy: "\u{1F}")
                if parts.count == 2 {
                    let updated = configOptions.map { option -> ACPConfigOption in
                        guard option.id == parts[0] else { return option }
                        return ACPConfigOption(id: option.id, name: option.name, description: option.description,
                                               category: option.category, type: option.type,
                                               currentValue: parts[1], options: option.options)
                    }
                    applyConfigOptions(updated)
                }
            }
            releasePromptGate(id)

        case "session/set_mode":
            if let errorMessage {
                processEvent(.systemInfo(ACPSystemInfo(message: "\(config.name) could not switch mode: \(errorMessage)", subtype: "rpc_error")))
            } else if let modeId = payload {
                currentModeId = modeId
            }

        default:
            // e.g. session/close: an error here must never end the turn.
            if let errorMessage {
                processEvent(.systemInfo(ACPSystemInfo(message: "\(config.name) `\(method)` failed: \(errorMessage)", subtype: "rpc_error")))
            }
        }
    }

    private func handleRequestTimeout(method: String, id: Int, payload: String?, after seconds: TimeInterval) {
        switch method {
        case "initialize", "session/new", "session/resume", "session/load", "authenticate":
            let hint = transportLabel.map { " (\($0))" } ?? ""
            failHandshake("\(config.name)\(hint) did not answer `\(method)` within \(Int(seconds)) s. Check that the agent is installed, signed in, and starts in a terminal; then try again.")
        case "session/set_model":
            // Clear pending model request BEFORE releasing prompt gate so `dispatchPrompt` never loops infinitely on timeout.
            requestedModelId = nil
            processEvent(.systemInfo(ACPSystemInfo(message: "\(config.name) did not confirm `\(method)` within \(Int(seconds)) s.", subtype: "rpc_timeout")))
            releasePromptGate(id)
        case "session/set_config_option":
            if case .configOption(let configId) = modelControl, payload?.hasPrefix(configId + "\u{1F}") == true {
                requestedModelId = nil
            }
            if let effortOpt = ACPSessionSetup.effortOption(in: configOptions), payload?.hasPrefix(effortOpt.id + "\u{1F}") == true {
                requestedEffort = nil
            }
            processEvent(.systemInfo(ACPSystemInfo(message: "\(config.name) did not confirm `\(method)` within \(Int(seconds)) s.", subtype: "rpc_timeout")))
            releasePromptGate(id)
        case "session/set_mode":
            processEvent(.systemInfo(ACPSystemInfo(message: "\(config.name) did not confirm `\(method)` within \(Int(seconds)) s.", subtype: "rpc_timeout")))
            releasePromptGate(id)
        default:
            break
        }
    }

    /// A failed handshake ends the turn with a clear error and stops the agent process.
    private func failHandshake(_ message: String) {
        processEvent(.error(message))
        flushPendingYields()
        terminateCurrentProcess()
        state = .error(message)
    }

    /// After `initialize` (or `authenticate`): resume the previous conversation when the agent supports it, else open a new session.
    private func bootstrapSession() {
        if ACPSessionCapabilities.bootstrapMethod(agentCapabilities: acpAgentCapabilities, previousSessionId: sessionId) == "session/resume",
           let previous = sessionId {
            let resumeId = nextRequestId()
            resumeTargetSessionId = previous
            track(resumeId, method: "session/resume", payload: previous, timeout: Self.handshakeTimeout)
            writeJsonRpc(ACPStandardJsonRpcParser.buildSessionResumeRequest(id: resumeId, sessionId: previous, cwd: acpWorkingDirectory))
            return
        }
        sendSessionNew()
    }

    private func sessionDidBecomeReady(_ sid: String) {
        self.sessionId = sid
        if requestedEffort == nil {
            requestedEffort = AIReasoningEffort.current
        }
        processEvent(.sessionInit(ACPSessionInit(sessionId: sid, model: currentModelId, tools: [], capabilities: ["acp-v1"])))
        if let prompt = pendingAcpPromptText {
            pendingAcpPromptText = nil
            dispatchPrompt(prompt)
        } else {
            // A user selection made before the session existed is applied now.
            _ = sendModelChangeIfNeeded()
            _ = sendEffortChangeIfNeeded()
            state = .ready
        }
    }

    /// Requests the agent sends to the client (`fs/*`, `terminal/*`, `session/request_permission`).
    private func handleAgentRequest(method: String, requestId reqId: Any, json: [String: Any]) {
        let params = json["params"] as? [String: Any] ?? [:]
        switch method {
        case "fs/read_text_file":
            guard let path = params["path"] as? String else {
                writeJsonRpc(["jsonrpc": "2.0", "id": reqId, "error": ["code": -32602, "message": "Missing path"]])
                return
            }
            let resolved = resolveWorkspacePath(path)
            guard isPathInsideWorkspace(resolved) else {
                writeJsonRpc(["jsonrpc": "2.0", "id": reqId, "error": ["code": -32602, "message": "Path outside workspace"]])
                return
            }
            do {
                var content = try String(contentsOfFile: resolved, encoding: .utf8)
                // Optional `line` (1-based) and `limit` (number of lines) per the ACP spec.
                let line = (params["line"] as? NSNumber)?.intValue
                let limit = (params["limit"] as? NSNumber)?.intValue
                if line != nil || limit != nil {
                    let lines = content.components(separatedBy: "\n")
                    // Clamp before any arithmetic: agent-supplied values may be Int.min / Int.max (overflow traps).
                    let startLine = max(line ?? 1, 1)
                    let start = min(startLine - 1, lines.count)
                    let end = limit.map { start + min(max($0, 0), lines.count - start) } ?? lines.count
                    content = lines[start..<end].joined(separator: "\n")
                }
                writeJsonRpc(["jsonrpc": "2.0", "id": reqId, "result": ["content": content]])
            } catch {
                writeJsonRpc(["jsonrpc": "2.0", "id": reqId, "error": ["code": -32000, "message": error.localizedDescription]])
            }

        case "fs/write_text_file":
            guard let path = params["path"] as? String,
                  let content = params["content"] as? String else {
                writeJsonRpc(["jsonrpc": "2.0", "id": reqId, "error": ["code": -32602, "message": "Missing path or content"]])
                return
            }
            let resolved = resolveWorkspacePath(path)
            guard isPathInsideWorkspace(resolved) else {
                writeJsonRpc(["jsonrpc": "2.0", "id": reqId, "error": ["code": -32602, "message": "Path outside workspace"]])
                return
            }
            do {
                let url = URL(fileURLWithPath: resolved)
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try content.write(to: url, atomically: true, encoding: .utf8)
                writeJsonRpc(["jsonrpc": "2.0", "id": reqId, "result": [:] as [String: Any]])
            } catch {
                writeJsonRpc(["jsonrpc": "2.0", "id": reqId, "error": ["code": -32000, "message": error.localizedDescription]])
            }

        case "session/request_permission":
            if effectiveAllowsFullAuto {
                let options = (params["options"] as? [[String: Any]]) ?? []
                let allowId = options.first(where: { ($0["kind"] as? String)?.hasPrefix("allow") == true })?["optionId"] as? String ?? "allow_once"
                writeJsonRpc(ACPStandardJsonRpcParser.buildPermissionResponse(requestId: reqId, optionId: allowId))
                return
            }
            if isStopping {
                // The turn is being cancelled: answer immediately per spec.
                writeJsonRpc(ACPStandardJsonRpcParser.buildPermissionCancelledResponse(requestId: reqId))
                return
            }
            let permissionKey = "\(Self.rpcIdString(reqId))@\(processGeneration.uuidString.prefix(8))"
            openPermissionRequests[permissionKey] = reqId
            // Surfaced as a .permissionRequest event and answered via resolvePermission / respondToPermission.
            for ev in ACPStandardJsonRpcParser.parseEvents(json) {
                if case .permissionRequest(var request) = ev {
                    request.id = permissionKey
                    processEvent(.permissionRequest(request))
                } else {
                    processEvent(ev)
                }
            }

        case "terminal/create":
            let cmd = (params["command"] as? String) ?? "/bin/zsh"
            let cmdArgs = (params["args"] as? [String]) ?? []
            let cwd = (params["cwd"] as? String).map { resolveWorkspacePath($0) }
                ?? activeWorkspacePath
            guard !activeWorkspacePath.isEmpty, WorkspacePathPolicy.contains(cwd, in: activeWorkspacePath) else {
                writeJsonRpc(["jsonrpc": "2.0", "id": reqId, "error": ["code": -32602, "message": "Terminal cwd is outside the active workspace"]])
                return
            }
            let termId = "term_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)
            let executable: String
            let arguments: [String]
            if cmd.hasPrefix("/") {
                executable = cmd
                arguments = cmdArgs
            } else {
                executable = "/bin/zsh"
                arguments = ["-lc", ([Self.shellQuoted(cmd)] + cmdArgs.map(Self.shellQuoted)).joined(separator: " ")]
            }
            var env = ProcessInfo.processInfo.environment
            env.removeValue(forKey: "MICROCODE_LOCAL_API_TOKEN")
            var extraPathDirs: [String] = []
            if let envArr = params["env"] as? [[String: Any]] {
                for entry in envArr {
                    if let k = entry["name"] as? String, let v = entry["value"] as? String {
                        if k == "PATH" {
                            extraPathDirs = v.split(separator: ":").map(String.init)
                        } else {
                            env[k] = v
                        }
                    }
                }
            }
            env["PATH"] = ACPToolEnvironment.augmentedPATH(existing: env["PATH"], extraLeading: extraPathDirs)
            let byteLimit = (params["outputByteLimit"] as? NSNumber)?.intValue
            do {
                let proc = try ACPSpawnedProcess.spawn(
                    executable: executable,
                    arguments: arguments,
                    environment: env,
                    currentDirectory: cwd,
                    pipeStdin: false,
                    separateStderr: false
                )
                managedTerminals[String(termId)] = ACPManagedTerminal(id: String(termId), process: proc, outputByteLimit: byteLimit)
                writeJsonRpc(["jsonrpc": "2.0", "id": reqId, "result": ["terminalId": String(termId)]])
            } catch {
                writeJsonRpc(["jsonrpc": "2.0", "id": reqId, "error": ["code": -32000, "message": error.localizedDescription]])
            }

        case "terminal/output":
            guard let termId = params["terminalId"] as? String,
                  let term = managedTerminals[termId] else {
                writeJsonRpc(["jsonrpc": "2.0", "id": reqId, "error": ["code": -32602, "message": "Unknown terminalId"]])
                return
            }
            let snapshot = term.snapshot()
            var res: [String: Any] = [
                "output": snapshot.output,
                "truncated": snapshot.truncated
            ]
            if let exitStatus = term.exitStatusPayload {
                res["exitStatus"] = exitStatus
            }
            writeJsonRpc(["jsonrpc": "2.0", "id": reqId, "result": res])

        case "terminal/wait_for_exit":
            guard let termId = params["terminalId"] as? String,
                  let term = managedTerminals[termId] else {
                writeJsonRpc(["jsonrpc": "2.0", "id": reqId, "error": ["code": -32602, "message": "Unknown terminalId"]])
                return
            }
            let generation = processGeneration
            let requestIdBox = ACPRequestIdBox(reqId)
            term.process.onExit { [weak self, weak term] _ in
                DispatchQueue.main.async {
                    guard let self, self.processGeneration == generation else { return }
                    let status = term?.exitStatusPayload ?? ["exitCode": NSNull(), "signal": NSNull()]
                    self.writeJsonRpc(["jsonrpc": "2.0", "id": requestIdBox.value, "result": status])
                }
            }

        case "terminal/kill":
            if let termId = params["terminalId"] as? String, let term = managedTerminals[termId] {
                term.stop()
            }
            writeJsonRpc(["jsonrpc": "2.0", "id": reqId, "result": [:] as [String: Any]])

        case "terminal/release":
            if let termId = params["terminalId"] as? String, let term = managedTerminals.removeValue(forKey: termId) {
                term.release()
            }
            writeJsonRpc(["jsonrpc": "2.0", "id": reqId, "result": [:] as [String: Any]])

        default:
            // Every request must be answered; an unanswered one blocks the agent indefinitely.
            writeJsonRpc(["jsonrpc": "2.0", "id": reqId, "error": ["code": -32601, "message": "Method not found: \(method)"]])
        }
    }

    private static func shellQuoted(_ arg: String) -> String {
        guard !arg.isEmpty else { return "''" }
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./=:,+@%")
        if arg.unicodeScalars.allSatisfy({ safe.contains($0) }) { return arg }
        return "'" + arg.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private var acpWorkingDirectory: String {
        activeWorkspacePath.isEmpty ? FileManager.default.currentDirectoryPath : activeWorkspacePath
    }

    private func sendSessionNew() {
        let newSessId = nextRequestId()
        track(newSessId, method: "session/new", timeout: Self.handshakeTimeout)
        writeJsonRpc(ACPStandardJsonRpcParser.buildSessionNewRequest(id: newSessId, cwd: acpWorkingDirectory))
    }

    private func resolveWorkspacePath(_ path: String) -> String {
        if path.hasPrefix("/") { return path }
        let base = activeWorkspacePath.isEmpty ? FileManager.default.currentDirectoryPath : activeWorkspacePath
        return URL(fileURLWithPath: base).appendingPathComponent(path).standardizedFileURL.path
    }

    private func isPathInsideWorkspace(_ targetPath: String) -> Bool {
        guard !activeWorkspacePath.isEmpty else { return false }
        return WorkspacePathPolicy.contains(targetPath, in: activeWorkspacePath)
    }

    // MARK: - Event dispatch (immediate state, coalesced delivery)

    /// Applies an event's state changes now; delivery to the stream is coalesced per stdout batch.
    private func processEvent(_ event: ACPStreamEvent) {
        if config.type == .codexEngine, !isStandardACPProtocol, case .complete(let result) = event {
            codexCompletion = result
            return // emit completion once, after the process actually exits
        }
        applySideEffects(of: event)
        pendingYield.append(event)
        if batchDepth == 0 { flushPendingYields() }
    }

    /// Yields pending events (adjacent text / thinking chunks merged into one event) and records them.
    private func flushPendingYields() {
        guard !pendingYield.isEmpty else { return }
        let batch = Self.coalesce(pendingYield)
        pendingYield.removeAll(keepingCapacity: true)
        appendToEventLog(batch)
        for event in batch {
            guard let continuation = eventContinuation else { break }
            continuation.yield(event)
            if isStandardACPProtocol, event.endsACPTurn {
                // A persistent ACP agent keeps running between turns, so process exit never ends the stream.
                // The `session/prompt` response ends this turn: finish it so `for await` consumers return.
                continuation.finish()
                eventContinuation = nil
            }
        }
    }

    private static func coalesce(_ events: [ACPStreamEvent]) -> [ACPStreamEvent] {
        guard events.count > 1 else { return events }
        var merged: [ACPStreamEvent] = []
        merged.reserveCapacity(events.count)
        for event in events {
            if let last = merged.last {
                switch (last, event) {
                case (.text(let a), .text(let b)):
                    merged[merged.count - 1] = .text(a + b)
                    continue
                case (.thinking(let a), .thinking(let b)):
                    merged[merged.count - 1] = .thinking(a + b)
                    continue
                default:
                    break
                }
            }
            merged.append(event)
        }
        return merged
    }

    /// `events` is a bounded ring: past the cap the oldest events are dropped (amortized in chunks).
    private func appendToEventLog(_ batch: [ACPStreamEvent]) {
        guard !batch.isEmpty else { return }
        var log = events
        log.append(contentsOf: batch)
        if log.count > Self.maxRetainedEvents + 250 {
            log.removeFirst(log.count - Self.maxRetainedEvents)
        }
        events = log
    }

    private func applySideEffects(of event: ACPStreamEvent) {
        switch event {
        case .text(let text):
            streamingText += text

        case .thinking:
            break // Collected in events array

        case .toolCall:
            break // Displayed as cards

        case .toolResult:
            break // Displayed as result cards

        case .permissionRequest(let req):
            pendingPermissions.append(req)

        case .error(let msg):
            state = .error(msg)
            print("[ACP/\(config.type.rawValue)] Error: \(msg)")

        case .complete(let result):
            if !result.sessionId.hasPrefix("acp_turn_") && result.sessionId != "completed" && result.sessionId != "unknown" {
                sessionId = result.sessionId
            }
            if !isStopping { state = .ready }
            stopTimer()

        case .sessionInit(let init_):
            sessionId = init_.sessionId
            if let reportedModel = init_.model {
                model = reportedModel
                TelemetryService.shared.recordAIConfiguration(
                    provider: "ACP · \(config.type.displayName)",
                    model: reportedModel
                )
            }
            state = .running(taskId: init_.sessionId)

        case .systemInfo(let info):
            if let usage = info.usage { contextUsage = usage }
            if let title = info.sessionTitle { sessionTitle = title }
            if let modeId = info.modeId { currentModeId = modeId }
            if let commands = info.commands { availableCommands = commands }
            if let options = info.configOptions { applyConfigOptions(options) }

        case .progress:
            break
        }
    }

    // MARK: - Timer

    private func startTimer() {
        timer?.invalidate()
        elapsedSeconds = 0
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                self?.elapsedSeconds += 1
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}

/// Carries a JSON-RPC request id (Int or String) across a background callback.
private final class ACPRequestIdBox: @unchecked Sendable {
    let value: Any
    init(_ value: Any) { self.value = value }
}

// MARK: - ACP Host Service

/// Central service managing all external coding agent connections
@MainActor
class ACPHostService: ObservableObject {
    static let shared = ACPHostService()
    
    @Published var sessions: [UUID: ACPAgentSession] = [:]
    @Published var registeredConfigs: [ACPAgentConfig] = []
    @Published var activeAgentId: UUID?
    @Published var detectedAgents: [ACPAgentType: String] = [:] // type -> path
    /// Whether each agent type runs through a real ACP adapter right now (nil entry = not resolved yet).
    @Published private(set) var adapterResolutions: [ACPAgentType: ACPAdapterResolution] = [:]
    
    private let configKey = "ACPAgentConfigs"
    private var modelSelectionCancellable: AnyCancellable?
    private var effortSelectionCancellable: AnyCancellable?
    private var adapterRefreshTask: Task<Void, Never>?
    private var loginPathDiscoveryTask: Task<Void, Never>?
    
    init() {
        loadConfigs()
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Synchronous: the app exits before any queued task could run.
            ACPSpawnedProcess.terminateAllLive()
            Task { @MainActor in
                self?.stopActiveAgent()
            }
        }
        Task { @MainActor in
            self.detectInstalledAgents()
        }
    }

    // MARK: - ACP Adapter Status

    /// Re-resolves (off the main thread, cached unless `force`) which agents can run over real ACP.
    func refreshAdapterResolutions(force: Bool = false) {
        adapterRefreshTask?.cancel()
        let agentPaths = detectedAgents
        adapterRefreshTask = Task { @MainActor [weak self] in
            if force { ACPAdapterResolver.invalidate() }
            for type in ACPAdapterResolver.supportedTypes {
                if Task.isCancelled { return }
                guard let resolution = await ACPAdapterResolver.resolve(type, agentExecutable: agentPaths[type], force: force) else { continue }
                if self?.adapterResolutions[type] != resolution {
                    self?.adapterResolutions[type] = resolution
                }
            }
        }
    }

    /// "ACP" / "Headless CLI" summary for an agent type (nil adapter fields while still resolving).
    func transportSummary(for type: ACPAgentType) -> (usesACP: Bool?, label: String, installCommand: String?) {
        if let session = sessions.values.first(where: { $0.config.type == type && $0.transportLabel != nil }),
           session.state.isActive, let label = session.transportLabel {
            return (session.isUsingACPTransport, label, session.isUsingACPTransport ? nil : ACPAdapterResolver.installCommand(for: type))
        }
        guard ACPAdapterResolver.supportedTypes.contains(type) else {
            return (false, "Headless CLI · \(type.defaultCommand)", nil)
        }
        guard let resolution = adapterResolutions[type] else {
            return (nil, "Checking for an ACP adapter…", nil)
        }
        if resolution.usesACP && ACPAdapterResolver.prefersAdapters {
            return (true, "ACP · \(resolution.adapterLabel)", nil)
        }
        return (false, "Headless CLI · \(type.defaultCommand)", resolution.installCommand)
    }

    // MARK: - Model selection → live ACP session

    /// Mirrors model picker (`AppState.aiModel`) and reasoning effort (`AppState.aiReasoningEffort`) selections
    /// onto the active agent's live ACP session.
    private func bindModelSelectionIfNeeded() {
        guard let appState = AppState.shared else { return }
        if modelSelectionCancellable == nil {
            modelSelectionCancellable = appState.$aiModel
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] modelId in
                    Task { @MainActor in
                        self?.applyModelSelection(modelId)
                    }
                }
        }
        if effortSelectionCancellable == nil {
            effortSelectionCancellable = appState.$aiReasoningEffort
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] effort in
                    Task { @MainActor in
                        self?.applyEffortSelection(effort)
                    }
                }
        }
    }

    private func applyModelSelection(_ modelId: String) {
        guard let appState = AppState.shared,
              let agentId = activeAgentId,
              let config = registeredConfigs.first(where: { $0.id == agentId }),
              config.type.engineId == appState.aiProvider,
              let session = sessions[agentId] else { return }
        session.selectModel(modelId)
    }

    private func applyEffortSelection(_ effort: AIReasoningEffort) {
        guard let appState = AppState.shared,
              let agentId = activeAgentId,
              let config = registeredConfigs.first(where: { $0.id == agentId }),
              config.type.engineId == appState.aiProvider else { return }
        if config.type == .agy {
            let liveAGY = ACPLiveModelRegistry.ids(for: "agy")
            let base = AIModelCapabilities.stripEffortSuffix(from: appState.aiModel)
            if !liveAGY.isEmpty,
               let resolved = ACPAgentSession.resolveLiveAGYModel(base, liveModels: liveAGY, preferredEffort: effort),
               resolved != appState.aiModel {
                appState.aiModel = resolved
                appState.saveSettings()
            }
        }
        if let session = sessions[agentId] {
            session.selectEffort(effort)
        }
    }

    /// Called when a session learns the agent's models (or a requested model is not offered / rejected): keep the
    /// active agent's picker selection on a model the agent actually has.
    func sessionModelStateDidChange(_ session: ACPAgentSession, forceSyncToCurrent: Bool = false) {
        guard let appState = AppState.shared,
              activeAgentId == session.id, sessions[session.id] === session,
              session.config.type.engineId == appState.aiProvider,
              let current = session.currentModelId, !current.isEmpty,
              !session.availableModels.isEmpty else { return }
        let selected = appState.aiModel
        if forceSyncToCurrent {
            if selected != current {
                appState.aiModel = current
            }
            return
        }
        let candidates = session.availableModels.map { (id: $0.id, name: $0.name) }
        let resolvedSelected = ACPAgentSession.resolveOfferedModelId(selected, in: candidates, agentType: session.config.type)
        if resolvedSelected == nil && selected != current {
            appState.aiModel = current
        }
    }
    
    /// The currently active agent session, if any
    var activeSession: ACPAgentSession? {
        guard let id = activeAgentId else { return nil }
        return sessions[id]
    }
    
    /// Whether any ACP external agent session is currently executing
    /// A prompt is in progress in some ACP session (used for quit confirmation, the Dock badge and the
    /// background notification). Connected-but-idle sessions do not count: they made every quit ask about a
    /// "running" AI task once any ACP agent had been used.
    var isAnySessionRunning: Bool {
        sessions.values.contains { $0.state.isRunningTask }
    }
    
    // MARK: - Agent Detection
    
    /// Scan PATH, standard user locations, and the user's login-shell PATH (nvm, volta, fnm, mise, pnpm, bun, etc.)
    func detectInstalledAgents() {
        let agentTypes: [ACPAgentType] = [
            .claudeCode, .agy, .openCode, .codexEngine,
            .geminiCLI, .cursorAgent, .githubCopilot,
            .goose, .cline, .qwenCode, .aider, .zedEngine
        ]
        
        for type in agentTypes {
            detectAgent(type)
        }
        bindModelSelectionIfNeeded()
        refreshAdapterResolutions()

        // Warm ACPLoginShellPATH off the main thread and re-scan undetected agents once login-shell PATH is cached.
        loginPathDiscoveryTask?.cancel()
        loginPathDiscoveryTask = Task { @MainActor [weak self] in
            let dirs = await ACPLoginShellPATH.directories()
            guard let self, !Task.isCancelled, !dirs.isEmpty else { return }
            var foundNew = false
            for type in agentTypes where self.detectedAgents[type] == nil {
                self.detectAgent(type)
                if self.detectedAgents[type] != nil {
                    foundNew = true
                }
            }
            if foundNew {
                self.refreshAdapterResolutions(force: false)
            }
        }
    }
    
    /// Resolve command name or path to a verified executable path on disk
    nonisolated static func resolveExecutablePath(_ command: String) -> String? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        
        // If already an absolute path, verify it is an executable file; if stale, fallback to basename lookup
        if trimmed.hasPrefix("/") {
            if trimmed.contains(".plugin-appserver/codex-cli") {
                let localCodex = "\(FileManager.default.homeDirectoryForCurrentUser.path)/.local/bin/codex"
                if FileManager.default.isExecutableFile(atPath: localCodex) {
                    return localCodex
                }
            }
            if FileManager.default.isExecutableFile(atPath: trimmed) {
                return trimmed
            }
            let basename = URL(fileURLWithPath: trimmed).lastPathComponent
            if !basename.isEmpty, basename != trimmed {
                return resolveExecutablePath(basename)
            }
            return nil
        }
        
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let checkPaths = [
            "\(home)/.local/bin/\(trimmed)",
            "\(home)/.opencode/bin/\(trimmed)",
            "\(home)/.codex/plugins/.plugin-appserver/codex-cli/bin/\(trimmed)",
            "\(home)/.codex/plugins/.plugin-appserver/codex-cli/CodexCLI.app/Contents/MacOS/\(trimmed)",
            "/opt/homebrew/bin/\(trimmed)",
            "/usr/local/bin/\(trimmed)",
            "\(home)/.cargo/bin/\(trimmed)",
            "\(home)/.bun/bin/\(trimmed)",
            "\(home)/.volta/bin/\(trimmed)",
            "\(home)/.fnm/current/bin/\(trimmed)",
            "\(home)/.local/share/mise/shims/\(trimmed)",
            "\(home)/Library/pnpm/\(trimmed)",
            "\(home)/.npm-global/bin/\(trimmed)",
            "/usr/bin/\(trimmed)",
            "/bin/\(trimmed)",
            "/usr/sbin/\(trimmed)",
            "/sbin/\(trimmed)",
            "/Applications/Zed.app/Contents/MacOS/cli/\(trimmed)",
            "/Applications/Zed.app/Contents/MacOS/\(trimmed)"
        ]
        
        for p in checkPaths {
            if FileManager.default.isExecutableFile(atPath: p) {
                return p
            }
        }
        
        // Search cached login-shell PATH directories (nvm, volta, fnm, mise, pnpm, etc.)
        for dir in ACPLoginShellPATH.cachedDirectories() {
            let candidate = (dir as NSString).appendingPathComponent(trimmed)
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }

        // Search environment PATH directly without spawning subprocesses or pumping runloops
        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            let dirs = envPath.split(separator: ":").map(String.init)
            for dir in dirs {
                let candidate = "\(dir)/\(trimmed)"
                if FileManager.default.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        
        return nil
    }
    
    /// Resolves the genuine headless AI CLI binary for a given `ACPAgentType`,
    /// avoiding false positives like GUI editor launchers (`/Users/.../zed`) or bare `gh` without Copilot CLI installed.
    nonisolated static func resolveAgentBinary(for type: ACPAgentType) -> String? {
        switch type {
        case .githubCopilot:
            if let standalone = resolveExecutablePath("copilot") {
                return standalone
            }
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            for ghManaged in [
                "\(home)/.local/share/gh/copilot/copilot",
                "\(home)/.local/share/gh/copilot"
            ] {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: ghManaged, isDirectory: &isDir),
                   !isDir.boolValue,
                   FileManager.default.isExecutableFile(atPath: ghManaged) {
                    return ghManaged
                }
            }
            return nil
        case .zedEngine:
            // Standard `zed` CLI only opens files in Zed.app GUI and rejects `--model`.
            // Only detect if a true ACP server binary is installed.
            return resolveExecutablePath("zed-acp")
        case .custom:
            return nil
        default:
            let command = type.defaultCommand
            guard !command.isEmpty else { return nil }
            return resolveExecutablePath(command)
        }
    }
    
    /// Detect a single agent type
    private func detectAgent(_ type: ACPAgentType) {
        if let path = Self.resolveAgentBinary(for: type) {
            detectedAgents[type] = path
            print("[ACP] Detected \(type.displayName) at \(path)")
            if let existingIdx = registeredConfigs.firstIndex(where: { $0.type == type }) {
                var didMutate = false
                let existingCmd = registeredConfigs[existingIdx].command
                if !FileManager.default.isExecutableFile(atPath: existingCmd) || existingCmd.contains(".plugin-appserver/codex-cli") {
                    registeredConfigs[existingIdx].command = path
                    didMutate = true
                }
                if !type.supportsEffortFlag {
                    let stripped = ACPAgentConfig.stripEffortArguments(registeredConfigs[existingIdx].arguments)
                    if stripped != registeredConfigs[existingIdx].arguments {
                        registeredConfigs[existingIdx].arguments = stripped
                        didMutate = true
                    }
                }
                if didMutate {
                    sessions[registeredConfigs[existingIdx].id]?.syncConfig(registeredConfigs[existingIdx])
                    saveConfigs()
                }
            } else {
                let cfg = ACPAgentConfig.defaultConfig(for: type, command: path)
                registeredConfigs.append(cfg)
                saveConfigs()
            }
        } else {
            detectedAgents.removeValue(forKey: type)
        }
    }
    
    // MARK: - Agent Management
    
    /// Register a new agent configuration (1-click connect)
    func registerAgent(_ config: ACPAgentConfig) {
        var sanitized = config
        if !sanitized.type.supportsEffortFlag {
            sanitized.arguments = ACPAgentConfig.stripEffortArguments(sanitized.arguments)
        }
        if let idx = registeredConfigs.firstIndex(where: { $0.id == sanitized.id }) {
            registeredConfigs[idx] = sanitized
        } else {
            registeredConfigs.append(sanitized)
        }
        sessions[sanitized.id]?.syncConfig(sanitized)
        saveConfigs()
    }

    func setPermissionMode(_ mode: ACPPermissionMode, for id: UUID) {
        guard let index = registeredConfigs.firstIndex(where: { $0.id == id }) else { return }
        guard registeredConfigs[index].permissionMode != mode else { return }
        registeredConfigs[index].permissionMode = mode
        sessions[id]?.updatePermissionMode(mode)
        saveConfigs()
    }
    
    /// Remove an agent configuration
    func removeAgent(_ id: UUID) {
        sessions[id]?.stop()
        sessions.removeValue(forKey: id)
        registeredConfigs.removeAll { $0.id == id }
        if activeAgentId == id { activeAgentId = nil }
        saveConfigs()
    }
    
    /// Quick-connect: detect + register + set active in one click
    func quickConnect(_ type: ACPAgentType, effort: String? = nil) -> ACPAgentConfig? {
        guard let path = detectedAgents[type] else {
            // Try detecting now
            detectAgent(type)
            guard let path = detectedAgents[type] else { return nil }
            return quickConnect(type, path: path, effort: effort)
        }
        return quickConnect(type, path: path, effort: effort)
    }
    
    private func quickConnect(_ type: ACPAgentType, path: String, effort: String? = nil) -> ACPAgentConfig {
        // Sync explicit wizard effort into AppState instead of baking `--effort` into `config.arguments`
        // (which previously locked out live composer Reasoning Effort changes).
        if let effort = effort?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           effort != "agent default",
           let mapped = AIReasoningEffort(rawValue: effort) {
            AppState.shared?.aiReasoningEffort = mapped
        }
        // Check if already registered
        if let existing = registeredConfigs.first(where: { $0.type == type }) {
            var updated = existing
            if !FileManager.default.isExecutableFile(atPath: updated.command) {
                updated.command = path
            }
            updated.arguments = ACPAgentConfig.stripEffortArguments(updated.arguments)
            registerAgent(updated)
            activeAgentId = updated.id
            bindModelSelectionIfNeeded()
            return updated
        }
        
        // Create new config (always free of baked `--effort` so composer Reasoning Effort stays live)
        var config = ACPAgentConfig.defaultConfig(for: type, command: path)
        config.arguments = ACPAgentConfig.stripEffortArguments(config.arguments)
        registerAgent(config)
        activeAgentId = config.id
        bindModelSelectionIfNeeded()
        return config
    }
    
    // MARK: - Task Execution
    
    /// Send a task to the active external agent
    func getOrCreateSession(for config: ACPAgentConfig) -> ACPAgentSession {
        bindModelSelectionIfNeeded()
        if let existing = sessions[config.id] {
            existing.syncConfig(config)
            return existing
        }
        let session = ACPAgentSession(config: config)
        sessions[config.id] = session
        return session
    }
    
    /// Send a task to the active external agent
    func sendTask(_ task: String, workspacePath: String) {
        guard let agentId = activeAgentId,
              let config = registeredConfigs.first(where: { $0.id == agentId })
        else { return }
        
        // Get or create session
        let session = getOrCreateSession(for: config)
        
        // Start the task
        session.start(task: task, workspacePath: workspacePath)
    }
    
    /// Send a follow-up message to the active agent
    func sendFollowUp(_ message: String) {
        activeSession?.sendInput(message)
    }
    
    /// Stop the active agent and all running sessions
    func stopActiveAgent() {
        activeSession?.stop()
        for session in sessions.values {
            session.stop()
        }
    }
    
    /// Reset all active ACP agent sessions to ensure complete isolation on new chat or clear chat
    func resetAllSessions() {
        for session in sessions.values {
            session.resetSession()
        }
    }
    
    /// Respond to a permission request
    func respondToPermission(_ requestId: String, approved: Bool) {
        activeSession?.respondToPermission(requestId, approved: approved)
    }
    
    // MARK: - Persistence
    
    private func saveConfigs() {
        if let data = try? JSONEncoder().encode(registeredConfigs) {
            UserDefaults.standard.set(data, forKey: configKey)
        }
    }
    
    private func loadConfigs() {
        if let data = UserDefaults.standard.data(forKey: configKey),
           var configs = try? JSONDecoder().decode([ACPAgentConfig].self, from: data) {
            var didHeal = false
            let beforeCount = configs.count
            // Purge false-positive auto-detected GUI launchers (`zed`) or bare `gh` when Copilot CLI is absent
            configs.removeAll { cfg in
                let base = URL(fileURLWithPath: cfg.command).lastPathComponent
                if cfg.type == .zedEngine && base == "zed" {
                    return true
                }
                if cfg.type == .githubCopilot && base == "gh" && Self.resolveAgentBinary(for: .githubCopilot) == nil {
                    return true
                }
                return false
            }
            if configs.count != beforeCount {
                didHeal = true
            }
            for i in configs.indices {
                if (!FileManager.default.isExecutableFile(atPath: configs[i].command) || configs[i].command.contains(".plugin-appserver/codex-cli")),
                   let healed = Self.resolveAgentBinary(for: configs[i].type) {
                    configs[i].command = healed
                    didHeal = true
                }
                if !configs[i].type.supportsEffortFlag {
                    let stripped = ACPAgentConfig.stripEffortArguments(configs[i].arguments)
                    if stripped != configs[i].arguments {
                        configs[i].arguments = stripped
                        didHeal = true
                    }
                }
            }
            registeredConfigs = configs
            if didHeal {
                saveConfigs()
            }
        }
    }
}
