//
//  ACPProtocol.swift
//  MicroCode
//
//  Agent Client Protocol — Core definitions for external coding agent integration.
//  Supports Claude Code CLI, AGY CLI, Aider, and custom agents.
//

import Foundation

// MARK: - Agent Type

/// Supported external coding agent types
enum ACPAgentType: String, Codable, CaseIterable, Identifiable {
    case claudeCode     // Anthropic Claude Code CLI
    case agy            // Google Antigravity CLI
    case openCode       // OpenCode CLI & ACP Server
    case codexEngine    // OpenAI Codex CLI
    case geminiCLI      // Google Gemini CLI (@google/gemini-cli)
    case cursorAgent    // Cursor Background / CLI Agent
    case githubCopilot  // GitHub Copilot CLI (@github/copilot-cli)
    case goose          // Block Goose ACP Agent (goose acp)
    case cline          // Cline CLI Agent
    case qwenCode       // Alibaba Qwen Code CLI (@qwen-code/qwen-code)
    case aider          // Aider CLI
    case zedEngine      // Zed / ZCode Assistant
    case custom         // Custom agent binary
    
    var id: String { rawValue }
    
    var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .agy: return "Antigravity (AGY)"
        case .openCode: return "OpenCode"
        case .codexEngine: return "OpenAI Codex"
        case .geminiCLI: return "Google Gemini CLI"
        case .cursorAgent: return "Cursor Agent"
        case .githubCopilot: return "GitHub Copilot CLI"
        case .goose: return "Block Goose"
        case .cline: return "Cline CLI"
        case .qwenCode: return "Qwen Code"
        case .aider: return "Aider"
        case .zedEngine: return "Zed / ZCode"
        case .custom: return "Custom Agent"
        }
    }
    
    /// Canonical engine ID used in LocalEcosystemDiscovery and AIModelCatalog
    var engineId: String {
        switch self {
        case .claudeCode: return "claude_code"
        case .agy: return "agy"
        case .openCode: return "opencode"
        case .codexEngine: return "codex"
        case .geminiCLI: return "gemini_cli"
        case .cursorAgent: return "cursor"
        case .githubCopilot: return "copilot"
        case .goose: return "goose"
        case .cline: return "cline"
        case .qwenCode: return "qwen"
        case .aider: return "aider"
        case .zedEngine: return "zed"
        case .custom: return "custom"
        }
    }
    
    /// Key for AIProviderBrandIcon (100% official brand logo)
    var brandIconKey: String {
        return engineId
    }
    
    var iconName: String {
        switch self {
        case .claudeCode: return "brain.head.profile"
        case .agy: return "sparkles"
        case .openCode: return "laptopcomputer"
        case .codexEngine: return "cpu"
        case .geminiCLI: return "terminal.fill"
        case .cursorAgent: return "cube.fill"
        case .githubCopilot: return "chevron.left.forwardslash.chevron.right"
        case .goose: return "bird.fill"
        case .cline: return "bolt.horizontal.fill"
        case .qwenCode: return "sparkles.rectangle.stack"
        case .aider: return "terminal"
        case .zedEngine: return "chevron.left.forwardslash.chevron.right"
        case .custom: return "plus.circle"
        }
    }
    
    var defaultCommand: String {
        switch self {
        case .claudeCode: return "claude"
        case .agy: return "agy"
        case .openCode: return "opencode"
        case .codexEngine: return "codex"
        case .geminiCLI: return "gemini"
        case .cursorAgent: return "cursor-agent"
        case .githubCopilot: return "copilot"
        case .goose: return "goose"
        case .cline: return "cline"
        case .qwenCode: return "qwen"
        case .aider: return "aider"
        case .zedEngine: return "zed"
        case .custom: return ""
        }
    }
    
    var brandColor: String {
        switch self {
        case .claudeCode: return "#D97757"
        case .agy: return "#4285F4"
        case .openCode: return "#E05A47"
        case .codexEngine: return "#10A37F"
        case .geminiCLI: return "#4796E3"
        case .cursorAgent: return "#F5F5F7"
        case .githubCopilot: return "#6E40C9"
        case .goose: return "#FF6B00"
        case .cline: return "#9B72CB"
        case .qwenCode: return "#615CED"
        case .aider: return "#00D084"
        case .zedEngine: return "#007ACC"
        case .custom: return "#8E8E93"
        }
    }
    
    /// Only Claude Code (`claude --effort`) accepts `--effort <level>` without model-slug tier conflicts.
    /// Antigravity (`agy`) encodes reasoning effort directly in tiered model slugs (`-low`, `-medium`, `-high`)
    /// and exits with code 1 when `--effort` conflicts or is unsupported by the chosen model.
    var supportsEffortFlag: Bool {
        switch self {
        case .claudeCode:
            return true
        default:
            return false
        }
    }
}

// MARK: - Connection State

/// Agent connection lifecycle state
enum ACPConnectionState: Equatable {
    case disconnected
    case connecting
    case initializing
    case ready
    case running(taskId: String)
    case error(String)
    
    /// Connected (idle or working): drives the session's "connected" styling in the UI.
    var isActive: Bool {
        switch self {
        case .ready, .running: return true
        default: return false
        }
    }

    /// A prompt is in progress. An idle, connected agent (`.ready`) is not working.
    var isRunningTask: Bool {
        if case .running = self { return true }
        return false
    }
    
    var statusLabel: String {
        switch self {
        case .disconnected: return "Disconnected"
        case .connecting: return "Connecting…"
        case .initializing: return "Initializing…"
        case .ready: return "Ready"
        case .running: return "Running"
        case .error(let msg): return "Error: \(msg)"
        }
    }
}

// MARK: - Stream Events (Unified across all agents)

/// Unified stream events from any external agent
enum ACPStreamEvent: Identifiable {
    case text(String)
    case thinking(String)
    case toolCall(ACPToolCall)
    case toolResult(ACPToolResult)
    case permissionRequest(ACPPermissionRequest)
    case systemInfo(ACPSystemInfo)
    case progress(ACPProgress)
    case error(String)
    case complete(ACPTaskResult)
    case sessionInit(ACPSessionInit)
    
    var id: String {
        switch self {
        case .text(let t): return "text_\(t.hashValue)"
        case .thinking(let t): return "think_\(t.hashValue)"
        case .toolCall(let tc): return "tc_\(tc.id)"
        case .toolResult(let tr): return "tr_\(tr.toolCallId)"
        case .permissionRequest(let pr): return "perm_\(pr.id)"
        case .systemInfo(let si): return "sys_\(si.message.hashValue)"
        case .progress(let p): return "prog_\(p.id)"
        case .error(let e): return "err_\(e.hashValue)"
        case .complete(let r): return "done_\(r.sessionId)"
        case .sessionInit(let s): return "init_\(s.sessionId)"
        }
    }
}

/// Tool call event from external agent
struct ACPToolCall: Identifiable {
    let id: String
    let name: String               // "Read", "Edit", "Bash", "Write", etc.
    let input: [String: Any]       // Tool arguments
    /// ACP tool kind (read, edit, delete, move, search, execute, think, fetch, other) when reported.
    var kind: String? = nil
    /// File diffs carried in the ACP tool-call `content` (`{"type":"diff", path, oldText, newText}`).
    var diffs: [ACPToolDiff] = []
    var displaySummary: String {    // Human-readable summary
        switch name.lowercased() {
        case "read", "read_file":
            return "Reading \(input["file_path"] as? String ?? input["path"] as? String ?? "file")"
        case "edit", "edit_file":
            return "Editing \(input["file_path"] as? String ?? input["path"] as? String ?? "file")"
        case "write", "write_file":
            return "Writing \(input["file_path"] as? String ?? input["path"] as? String ?? "file")"
        case "bash":
            let cmd = input["command"] as? String ?? ""
            let short = cmd.count > 60 ? String(cmd.prefix(57)) + "..." : cmd
            return "Running: \(short)"
        default:
            return "\(name)"
        }
    }
}

/// Tool result from external agent
struct ACPToolResult {
    let toolCallId: String
    let content: String
    let isError: Bool
    var toolName: String? = nil
    /// File diffs reported in an ACP `tool_call_update` (`content[].type == "diff"`).
    var diffs: [ACPToolDiff] = []
}

/// Permission request from agent needing user approval
/// One choice offered by an ACP agent in `session/request_permission` (`optionId` is agent-defined).
struct ACPPermissionOption: Hashable {
    let optionId: String
    let name: String
    let kind: String               // allow_once | allow_always | reject_once | reject_always
}

struct ACPPermissionRequest: Identifiable {
    var id: String
    let tool: String               // "Edit", "Bash", "Write"
    let filePath: String?
    let oldContent: String?        // For diff display
    let newContent: String?        // For diff display
    let command: String?           // For bash commands
    let description: String
    var isApproved: Bool? = nil    // nil = pending, true = approved, false = rejected
    /// ACP tool kind (read, edit, delete, move, search, execute, think, fetch, other) when provided.
    var kind: String? = nil
    /// Options exactly as the agent offered them; the reply must echo one of these `optionId`s.
    var options: [ACPPermissionOption] = []

    var isReadOnly: Bool {
        guard let kind = kind?.lowercased() else { return false }
        return ["read", "search", "think", "fetch"].contains(kind)
    }

    /// Picks the agent-defined optionId for the user's decision (never a hard-coded guess when options exist).
    func optionId(approved: Bool) -> String? {
        let preferredKinds = approved ? ["allow_once", "allow_always"] : ["reject_once", "reject_always"]
        for kind in preferredKinds {
            if let match = options.first(where: { $0.kind == kind }) { return match.optionId }
        }
        let prefix = approved ? "allow" : "reject"
        return options.first(where: { $0.kind.hasPrefix(prefix) })?.optionId
    }
}

/// System info event (metadata, retry, status)
struct ACPSystemInfo {
    let message: String
    let subtype: String?           // "init", "api_retry", "plugin_install", "usage_update", "session_info_update"
    /// Context window / cumulative cost reported by the agent (`usage_update`).
    var usage: ACPUsage? = nil
    /// Session title reported by the agent (`session_info_update`).
    var sessionTitle: String? = nil
    /// New current mode id (`current_mode_update`).
    var modeId: String? = nil
    /// Slash commands the agent offers (`available_commands_update`).
    var commands: [ACPAvailableCommand]? = nil
    /// Full, updated session config options (`config_option_update`).
    var configOptions: [ACPConfigOption]? = nil
}

/// ACP `usage_update`: tokens currently in context, context window size, optional cumulative cost.
struct ACPUsage: Equatable {
    let used: Int
    let size: Int
    let costAmount: Double?
    let costCurrency: String?

    var fractionUsed: Double { size > 0 ? Double(used) / Double(size) : 0 }

    var summary: String {
        var text = "Context \(used.formatted()) / \(size.formatted()) tokens (\(Int((fractionUsed * 100).rounded()))%)"
        if let costAmount, let costCurrency {
            text += String(format: " · %@ %.4f", costCurrency, costAmount)
        }
        return text
    }
}

/// Reads ACP session capabilities from an agent's `initialize` result (`agentCapabilities`).
enum ACPSessionCapabilities {
    /// `sessionCapabilities.<name>` is supported when present as an object (omitted / null = unsupported).
    static func supports(_ agentCapabilities: [String: Any], _ name: String) -> Bool {
        (agentCapabilities["sessionCapabilities"] as? [String: Any])?[name] is [String: Any]
    }

    static func supportsLoad(_ agentCapabilities: [String: Any]) -> Bool {
        agentCapabilities["loadSession"] as? Bool == true
    }

    /// After `initialize` on a (re)started agent: continue the previous conversation with `session/resume`
    /// when the agent supports it, otherwise open a new session. (`session/load` would replay history the
    /// client already shows, so a client that keeps its own transcript prefers resume.)
    static func bootstrapMethod(agentCapabilities: [String: Any], previousSessionId: String?) -> String {
        guard let previous = previousSessionId, !previous.isEmpty, supports(agentCapabilities, "resume") else {
            return "session/new"
        }
        return "session/resume"
    }
}

/// Progress tracking for long-running tasks
struct ACPProgress: Identifiable {
    let id: String
    let step: Int
    let total: Int?
    let message: String
}

/// Task completion result
struct ACPTaskResult {
    let sessionId: String
    let result: String
    let totalCostUSD: Double?
    let tokensUsed: Int?
    let model: String?
}

/// Session initialization metadata
struct ACPSessionInit {
    let sessionId: String
    let model: String?
    let tools: [String]
    let capabilities: [String]
}

// MARK: - Agent Configuration

/// Persistent agent configuration (saved to UserDefaults)
struct ACPAgentConfig: Codable, Identifiable, Hashable {
    let id: UUID
    var name: String
    var type: ACPAgentType
    var command: String            // Binary path or name
    var arguments: [String]        // Extra CLI arguments
    var environment: [String: String]  // Env vars
    var permissionMode: ACPPermissionMode
    var isEnabled: Bool
    var autoDetected: Bool         // Found via `which`
    var lastConnected: Date?
    
    static func defaultConfig(for type: ACPAgentType, command: String) -> ACPAgentConfig {
        ACPAgentConfig(
            id: UUID(),
            name: type.displayName,
            type: type,
            command: command,
            arguments: [],
            environment: [:],
            permissionMode: .autoApproveReads,
            isEnabled: true,
            autoDetected: true,
            lastConnected: nil
        )
    }
    
    /// Safely strips `--effort <value>` and `--effort=<value>` tokens from an argument array by index.
    static func stripEffortArguments(_ args: [String]) -> [String] {
        var cleaned: [String] = []
        var i = 0
        while i < args.count {
            let token = args[i]
            if token == "--effort" {
                if i + 1 < args.count && !args[i + 1].hasPrefix("-") {
                    i += 2
                } else {
                    i += 1
                }
                continue
            }
            if token.hasPrefix("--effort=") {
                i += 1
                continue
            }
            cleaned.append(token)
            i += 1
        }
        return cleaned
    }
}

/// Permission mode for external agent actions
enum ACPPermissionMode: String, Codable, CaseIterable {
    case reviewEach        // Show approval UI for each write/bash action
    case autoApproveReads  // Auto-approve reads, ask for writes/bash
    case fullAuto          // Auto-approve everything (--dangerously-skip-permissions)
    
    var displayName: String {
        switch self {
        case .reviewEach: return "Review Each Action"
        case .autoApproveReads: return "Auto-Approve Reads"
        case .fullAuto: return "Full Auto (Trusted)"
        }
    }
    
    /// Headless CLI agents (`claude -p`, `gemini -p`, `agy --print`, …) have no channel to ask the user,
    /// so permission-bypass flags are passed ONLY in Full Auto. In the other modes the CLI denies anything
    /// that would need approval (it can still read and answer).
    var allowsCLIBypass: Bool { self == .fullAuto }

    /// What this mode means for a headless CLI agent (shown in the autonomy menu tooltip).
    var cliBehaviorSummary: String {
        switch self {
        case .reviewEach, .autoApproveReads:
            return "CLI agents run read-only (edits and commands are denied; ACP agents ask you). Switch to Full Auto to let them edit and run commands."
        case .fullAuto:
            return "CLI agents run with their permission checks bypassed (edits and commands without asking)."
        }
    }
    
    var claudeAllowedTools: [String] {
        switch self {
        case .reviewEach: return ["Read", "Grep", "Glob", "LS", "Edit", "Write", "Bash"]
        case .autoApproveReads: return ["Read", "Grep", "Glob", "LS", "Edit", "Write", "Bash"]
        case .fullAuto: return ["Read", "Grep", "Glob", "LS", "Edit", "Write", "Bash"]
        }
    }
}

extension ACPStreamEvent {
    /// For persistent ACP agents a turn ends with the `session/prompt` response (stopReason) or an error.
    var endsACPTurn: Bool {
        switch self {
        case .complete, .error: return true
        default: return false
        }
    }
}

/// Decides whether an agent command line speaks the Agent Client Protocol (JSON-RPC over stdio)
/// rather than a vendor headless CLI stream.
enum ACPAgentDetection {
    private static let acpFlags: Set<String> = ["acp", "--acp", "--acp-server", "--experimental-acp"]

    static func isACP(command: String, arguments: [String]) -> Bool {
        let tokens = ([command] + arguments).map { $0.lowercased() }
        return tokens.contains { token in
            if acpFlags.contains(token) { return true }
            // Package / binary names: claude-code-acp, @zed-industries/codex-acp@0.3.1, /usr/local/bin/claude-agent-acp
            let base = token.split(separator: "/").last.map(String.init) ?? token
            let unversioned = base.split(separator: "@").first.map(String.init) ?? base
            return unversioned.hasSuffix("-acp") || unversioned == "acp"
        }
    }
}

/// Feature detection for headless agent CLIs (flags differ between installed versions).
/// Probes run OFF the main thread (bounded, fully drained, process-group killed on timeout) and are cached
/// per binary path, so older CLI versions never receive a flag they would reject.
enum ACPCLICapabilities {
    private final class HelpCache: @unchecked Sendable {
        let lock = NSLock()
        var helpText: [String: String] = [:]
        var inFlight: Set<String> = []
    }
    private static let cache = HelpCache()

    static func cachedHelpText(_ executable: String) -> String? {
        cache.lock.lock(); defer { cache.lock.unlock() }
        return cache.helpText[executable]
    }

    /// `<executable> --help` (stdout + stderr). Bounded to 8 s; a failed probe yields "" (= nothing supported).
    static func helpText(_ executable: String) async -> String {
        if let cached = cachedHelpText(executable) { return cached }
        let result = await ACPProcessRunner.run(
            executable: executable,
            arguments: ["--help"],
            environment: ACPToolEnvironment.environment(forExecutable: executable),
            timeout: 8
        )
        let text = result.timedOut ? "" : result.stdout + "\n" + result.stderr
        store(text, for: executable)
        return text
    }

    private static func store(_ text: String, for executable: String) {
        cache.lock.lock()
        cache.helpText[executable] = text
        cache.inFlight.remove(executable)
        cache.lock.unlock()
    }

    /// Async probe: true when `<executable> --help` documents `flag`.
    static func probeHelpMentions(_ executable: String, flag: String) async -> Bool {
        await helpText(executable).contains(flag)
    }

    /// Synchronous variant kept for existing callers. It NEVER blocks: it answers from the cache, and an
    /// unprobed binary counts as "unsupported" while a background probe fills the cache for the next call.
    static func helpMentions(_ executable: String, flag: String) -> Bool {
        cache.lock.lock()
        let cached = cache.helpText[executable]
        let shouldProbe = cached == nil && !cache.inFlight.contains(executable)
        if shouldProbe { cache.inFlight.insert(executable) }
        cache.lock.unlock()
        if let cached { return cached.contains(flag) }
        if shouldProbe {
            Task.detached(priority: .utility) { _ = await helpText(executable) }
        }
        return false
    }

    /// Forget cached probes (e.g. after the user installed or upgraded a CLI).
    static func invalidate() {
        cache.lock.lock()
        cache.helpText.removeAll()
        cache.lock.unlock()
    }
}

// MARK: - NDJSON Parser (Byte-Level UTF-8 Safe)

/// High-performance NDJSON line parser for agent stdio streams.
/// Buffers raw bytes and splits on 0x0A ('\n') BEFORE decoding UTF-8 so multibyte
/// characters (Thai, CJK, Emoji) split across OS pipe chunks are never dropped.
struct ACPNDJSONParser {
    private var rawBuffer = Data()
    
    /// Feed raw data from stdout pipe and return complete JSON lines
    mutating func feed(_ data: Data) -> [[String: Any]] {
        rawBuffer.append(data)
        
        var results: [[String: Any]] = []
        while let newlineIdx = rawBuffer.firstIndex(of: 0x0A) {
            let lineData = rawBuffer.subdata(in: 0..<newlineIdx)
            rawBuffer.removeSubrange(0...newlineIdx)
            
            let line = String(decoding: lineData, as: UTF8.self)
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            
            if let jsonData = trimmed.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] {
                results.append(json)
            } else {
                // Plain-text line fallback so stdout from non-JSON CLI agents (or errors) is never dropped
                results.append(["type": "text", "text": trimmed + "\n", "_raw": true])
            }
        }
        return results
    }
    
    /// Flush any remaining buffered bytes on EOF
    mutating func flushRemaining() -> [[String: Any]] {
        guard !rawBuffer.isEmpty else { return [] }
        let line = String(decoding: rawBuffer, as: UTF8.self)
        rawBuffer.removeAll(keepingCapacity: false)
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if let jsonData = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] {
            return [json]
        } else {
            return [["type": "text", "text": trimmed + "\n", "_raw": true]]
        }
    }
    
    /// Reset the buffer
    mutating func reset() {
        rawBuffer.removeAll(keepingCapacity: false)
    }
}

// MARK: - Standard ACP 1.0 JSON-RPC 2.0 Codec (https://agentclientprotocol.com)

/// Implements the official Agent Client Protocol (ACP v1) JSON-RPC 2.0 framing,
/// methods (`initialize`, `session/new`, `session/prompt`, `session/cancel`),
/// notifications (`session/update`), and bidirectional client capabilities
/// (`session/request_permission`, `fs/read_text_file`, `fs/write_text_file`).
struct ACPStandardJsonRpcParser {
    static let protocolVersion: Int = 1
    
    static func buildInitializeRequest(id: Int) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "id": id,
            "method": "initialize",
            "params": [
                "protocolVersion": protocolVersion,
                "clientInfo": [
                    "name": "MicroCode",
                    "title": "MicroCode Native AI IDE",
                    "version": "2.3.1"
                ],
                "clientCapabilities": [
                    "fs": [
                        "readTextFile": true,
                        "writeTextFile": true
                    ],
                    "terminal": true
                ]
            ]
        ]
    }
    
    static func buildSessionNewRequest(id: Int, cwd: String, mcpServers: [[String: Any]]? = nil) -> [String: Any] {
        let resolvedServers = mcpServers ?? ACPMCPBridgeBuilder.acpSessionNewServers(workspacePath: cwd)
        return [
            "jsonrpc": "2.0",
            "id": id,
            "method": "session/new",
            "params": [
                "cwd": cwd,
                "mcpServers": resolvedServers
            ]
        ]
    }
    
    static func buildSessionPromptRequest(id: Int, sessionId: String, text: String) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "id": id,
            "method": "session/prompt",
            "params": [
                "sessionId": sessionId,
                "prompt": [
                    [
                        "type": "text",
                        "text": text
                    ]
                ]
            ]
        ]
    }
    
    static func buildSessionCancelNotification(sessionId: String) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "method": "session/cancel",
            "params": [
                "sessionId": sessionId
            ]
        ]
    }
    
    /// `session/resume` (sessionCapabilities.resume): restore a session without replaying history.
    static func buildSessionResumeRequest(id: Int, sessionId: String, cwd: String, mcpServers: [[String: Any]]? = nil) -> [String: Any] {
        let resolvedServers = mcpServers ?? ACPMCPBridgeBuilder.acpSessionNewServers(workspacePath: cwd)
        return [
            "jsonrpc": "2.0",
            "id": id,
            "method": "session/resume",
            "params": ["sessionId": sessionId, "cwd": cwd, "mcpServers": resolvedServers]
        ]
    }

    /// `session/close` (sessionCapabilities.close): cancel any work and free the agent's session resources.
    static func buildSessionCloseRequest(id: Int, sessionId: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "method": "session/close", "params": ["sessionId": sessionId]]
    }

    /// `session/set_model` (unstable `models` capability): switch the live session's model.
    static func buildSessionSetModelRequest(id: Int, sessionId: String, modelId: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "method": "session/set_model", "params": ["sessionId": sessionId, "modelId": modelId]]
    }

    /// `session/set_mode`: switch the live session's mode (one of `modes.availableModes`).
    static func buildSessionSetModeRequest(id: Int, sessionId: String, modeId: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "method": "session/set_mode", "params": ["sessionId": sessionId, "modeId": modeId]]
    }

    /// `session/set_config_option`: set one session config option (e.g. the option with category "model").
    static func buildSessionSetConfigOptionRequest(id: Int, sessionId: String, configId: String, value: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "method": "session/set_config_option",
         "params": ["sessionId": sessionId, "configId": configId, "value": value]]
    }

    /// Text and diffs from an ACP tool-call `content` array (`content`, `diff`, `terminal` items).
    static func parseToolCallContent(_ value: Any?) -> (text: String, diffs: [ACPToolDiff]) {
        guard let items = value as? [[String: Any]] else { return ("", []) }
        var text = ""
        var diffs: [ACPToolDiff] = []
        for item in items {
            let type = item["type"] as? String ?? ""
            if type == "diff", let path = item["path"] as? String {
                diffs.append(ACPToolDiff(path: path, oldText: item["oldText"] as? String, newText: item["newText"] as? String ?? ""))
            } else if let inner = item["content"] as? [String: Any], let t = inner["text"] as? String {
                text += t
            } else if let t = item["text"] as? String {
                text += t
            }
        }
        return (text, diffs)
    }

    /// `session/request_permission` reply when no option can be selected (or the turn was cancelled).
    static func buildPermissionCancelledResponse(requestId: Any) -> [String: Any] {
        ["jsonrpc": "2.0", "id": requestId, "result": ["outcome": ["outcome": "cancelled"]]]
    }

    static func buildPermissionResponse(requestId: Any, optionId: String) -> [String: Any] {
        [
            "jsonrpc": "2.0",
            "id": requestId,
            "result": [
                "outcome": [
                    "outcome": "selected",
                    "optionId": optionId
                ]
            ]
        ]
    }
    
    /// Parse an incoming JSON-RPC 2.0 ACP message into zero or more unified `ACPStreamEvent`s
    static func parseEvents(_ json: [String: Any]) -> [ACPStreamEvent] {
        guard (json["jsonrpc"] as? String) == "2.0" else { return [] }
        
        if let method = json["method"] as? String {
            let params = json["params"] as? [String: Any] ?? [:]
            switch method {
            case "session/update":
                guard let update = params["update"] as? [String: Any] else { return [] }
                let sessionUpdate = update["sessionUpdate"] as? String ?? ""
                switch sessionUpdate {
                case "agent_message_chunk":
                    if let content = update["content"] as? [String: Any],
                       let text = content["text"] as? String, !text.isEmpty {
                        return [.text(text)]
                    }
                    if let text = update["text"] as? String, !text.isEmpty {
                        return [.text(text)]
                    }
                case "agent_thought_chunk":
                    if let content = update["content"] as? [String: Any],
                       let text = content["text"] as? String, !text.isEmpty {
                        return [.thinking(text)]
                    }
                    if let text = update["text"] as? String, !text.isEmpty {
                        return [.thinking(text)]
                    }
                case "tool_call":
                    let tcId = update["toolCallId"] as? String ?? update["id"] as? String ?? UUID().uuidString
                    let title = update["title"] as? String ?? update["name"] as? String ?? "tool"
                    let rawInput = update["rawInput"] as? [String: Any] ?? update["input"] as? [String: Any] ?? [:]
                    let content = parseToolCallContent(update["content"])
                    return [.toolCall(ACPToolCall(id: tcId, name: title, input: rawInput,
                                                  kind: update["kind"] as? String, diffs: content.diffs))]
                case "tool_call_update":
                    let tcId = update["toolCallId"] as? String ?? update["id"] as? String ?? UUID().uuidString
                    let status = update["status"] as? String ?? ""
                    let isError = (status == "failed" || status == "error")
                    var textOut = ""
                    var diffs: [ACPToolDiff] = []
                    if update["content"] is [[String: Any]] {
                        let parsed = parseToolCallContent(update["content"])
                        textOut = parsed.text
                        diffs = parsed.diffs
                    } else if let rawOutput = update["rawOutput"] as? String {
                        textOut = rawOutput
                    }
                    if textOut.isEmpty, !diffs.isEmpty {
                        textOut = diffs.map(\.summary).joined(separator: "\n")
                    }
                    if !textOut.isEmpty || !diffs.isEmpty || status == "completed" || isError {
                        return [.toolResult(ACPToolResult(
                            toolCallId: tcId,
                            content: textOut.isEmpty ? status : textOut,
                            isError: isError,
                            toolName: update["title"] as? String,
                            diffs: diffs
                        ))]
                    }
                case "usage_update":
                    // Agents only send this with a real context size; ignore malformed payloads.
                    if let used = (update["used"] as? NSNumber)?.intValue,
                       let size = (update["size"] as? NSNumber)?.intValue, size > 0 {
                        let cost = update["cost"] as? [String: Any]
                        let usage = ACPUsage(
                            used: used,
                            size: size,
                            costAmount: (cost?["amount"] as? NSNumber)?.doubleValue,
                            costCurrency: cost?["currency"] as? String
                        )
                        return [.systemInfo(ACPSystemInfo(message: usage.summary, subtype: "usage_update", usage: usage))]
                    }
                case "session_info_update":
                    if let title = update["title"] as? String, !title.isEmpty {
                        return [.systemInfo(ACPSystemInfo(message: "Session: \(title)", subtype: "session_info_update", sessionTitle: title))]
                    }
                case "user_message_chunk":
                    // Replayed user turns (session/load). Never surface them as agent output.
                    if let content = update["content"] as? [String: Any], let text = content["text"] as? String, !text.isEmpty {
                        return [.systemInfo(ACPSystemInfo(message: text, subtype: "user_message_chunk"))]
                    }
                case "current_mode_update":
                    if let modeId = update["currentModeId"] as? String ?? update["modeId"] as? String {
                        return [.systemInfo(ACPSystemInfo(message: "Mode: \(modeId)", subtype: "current_mode_update", modeId: modeId))]
                    }
                case "available_commands_update":
                    let commands = ACPSessionSetup.parseCommands(update["availableCommands"])
                    return [.systemInfo(ACPSystemInfo(message: "\(commands.count) agent commands available", subtype: "available_commands_update", commands: commands))]
                case "config_option_update":
                    let options = ACPSessionSetup.parseConfigOptions(update["configOptions"])
                    return [.systemInfo(ACPSystemInfo(message: "Session options updated", subtype: "config_option_update", configOptions: options))]
                case "plan":
                    if let entries = update["entries"] as? [[String: Any]], !entries.isEmpty {
                        let summary = entries.compactMap { $0["content"] as? String }.joined(separator: " → ")
                        return [.progress(ACPProgress(id: UUID().uuidString, step: 1, total: entries.count, message: summary))]
                    }
                default:
                    break
                }
            case "session/request_permission":
                let reqIdStr: String
                if let intId = json["id"] as? Int {
                    reqIdStr = String(intId)
                } else if let strId = json["id"] as? String {
                    reqIdStr = strId
                } else {
                    reqIdStr = UUID().uuidString
                }
                let toolCall = params["toolCall"] as? [String: Any] ?? [:]
                let title = toolCall["title"] as? String ?? toolCall["kind"] as? String ?? "Tool Execution"
                let rawInput = toolCall["rawInput"] as? [String: Any] ?? [:]
                let path = (toolCall["locations"] as? [[String: Any]])?.first?["path"] as? String
                    ?? rawInput["path"] as? String
                    ?? rawInput["file_path"] as? String
                let cmd = rawInput["command"] as? String
                let permissionDiff = parseToolCallContent(toolCall["content"]).diffs.first
                let offered = (params["options"] as? [[String: Any]] ?? []).compactMap { opt -> ACPPermissionOption? in
                    guard let optionId = opt["optionId"] as? String else { return nil }
                    return ACPPermissionOption(
                        optionId: optionId,
                        name: opt["name"] as? String ?? optionId,
                        kind: (opt["kind"] as? String ?? "").lowercased()
                    )
                }
                return [.permissionRequest(ACPPermissionRequest(
                    id: reqIdStr,
                    tool: title,
                    filePath: path ?? permissionDiff?.path,
                    oldContent: rawInput["old_string"] as? String ?? permissionDiff?.oldText,
                    newContent: rawInput["new_string"] as? String ?? rawInput["content"] as? String ?? permissionDiff?.newText,
                    command: cmd,
                    description: title,
                    kind: toolCall["kind"] as? String,
                    options: offered
                ))]
            default:
                break
            }
            return []
        }
        
        if let error = json["error"] as? [String: Any] {
            let msg = error["message"] as? String ?? "ACP JSON-RPC error"
            return [.error(msg)]
        }
        
        if let result = json["result"] as? [String: Any] {
            if let sessionId = result["sessionId"] as? String {
                return [.sessionInit(ACPSessionInit(sessionId: sessionId, model: nil, tools: [], capabilities: ["acp-v1"]))]
            }
            if let stopReason = result["stopReason"] as? String {
                return [.complete(ACPTaskResult(
                    sessionId: "acp_turn_\(stopReason)",
                    result: "",
                    totalCostUSD: nil,
                    tokensUsed: nil,
                    model: nil
                ))]
            }
        }
        return []
    }
}

// MARK: - Claude Code Stream Event Parser

/// Parses Claude Code `--output-format stream-json` NDJSON events into ACPStreamEvents
struct ClaudeCodeStreamParser {
    
    static func parse(_ json: [String: Any]) -> ACPStreamEvent? {
        return parseAll(json).first
    }
    
    /// Parses all events contained in a single Claude Code stream-json line
    /// (e.g. an assistant message containing both text and tool_use blocks).
    /// When `includeAssistantTextAndThinking` is false (because `--include-partial-messages` already
    /// streamed `text_delta` / `thinking_delta` via `stream_event`), `assistant` frames only emit `tool_use`.
    static func parseAll(_ json: [String: Any], includeAssistantTextAndThinking: Bool = true) -> [ACPStreamEvent] {
        let type = json["type"] as? String ?? ""
        
        switch type {
        case "system":
            if let ev = parseSystemEvent(json) { return [ev] }
            return []
            
        case "assistant":
            return parseAssistantMessages(json, includeTextAndThinking: includeAssistantTextAndThinking)
            
        case "user":
            // Tool results from Claude's own tool execution (supports both top-level and nested message.content)
            let content: [[String: Any]]? = {
                if let c = json["content"] as? [[String: Any]] { return c }
                if let msg = json["message"] as? [String: Any], let c = msg["content"] as? [[String: Any]] { return c }
                return nil
            }()
            if let content = content {
                var results: [ACPStreamEvent] = []
                for block in content {
                    if block["type"] as? String == "tool_result" {
                        let toolCallId = block["tool_use_id"] as? String ?? UUID().uuidString
                        let resultContent = extractTextContent(block["content"])
                        let isError = block["is_error"] as? Bool ?? false
                        results.append(.toolResult(ACPToolResult(
                            toolCallId: toolCallId,
                            content: resultContent,
                            isError: isError
                        )))
                    }
                }
                return results
            }
            return []
            
        case "stream_event":
            if let ev = parseStreamDelta(json) { return [ev] }
            return []
            
        case "result":
            let sessionId = json["session_id"] as? String ?? "unknown"
            let result = json["result"] as? String ?? ""
            let cost = json["total_cost_usd"] as? Double
            return [.complete(ACPTaskResult(
                sessionId: sessionId,
                result: result,
                totalCostUSD: cost,
                tokensUsed: nil,
                model: nil
            ))]
            
        case "text":
            let text = json["text"] as? String ?? ""
            return text.isEmpty ? [] : [.text(text)]
            
        default:
            return []
        }
    }
    
    private static func parseSystemEvent(_ json: [String: Any]) -> ACPStreamEvent? {
        let subtype = json["subtype"] as? String ?? ""
        
        switch subtype {
        case "init":
            let sessionId = json["session_id"] as? String ?? UUID().uuidString
            let model = json["model"] as? String
            let tools = json["tools"] as? [String] ?? []
            let capabilities = json["capabilities"] as? [String] ?? []
            return .sessionInit(ACPSessionInit(
                sessionId: sessionId,
                model: model,
                tools: tools,
                capabilities: capabilities
            ))
            
        case "api_retry":
            let attempt = json["attempt"] as? Int ?? 0
            let error = json["error"] as? String ?? "unknown"
            let delay = json["retry_delay_ms"] as? Int ?? 0
            return .systemInfo(ACPSystemInfo(
                message: "API retry attempt \(attempt) (\(error)), waiting \(delay)ms",
                subtype: "api_retry"
            ))
            
        default:
            return .systemInfo(ACPSystemInfo(
                message: json["message"] as? String ?? subtype,
                subtype: subtype
            ))
        }
    }
    
    private static func parseAssistantMessages(_ json: [String: Any], includeTextAndThinking: Bool = true) -> [ACPStreamEvent] {
        let content: [[String: Any]]? = {
            if let c = json["content"] as? [[String: Any]] { return c }
            if let msg = json["message"] as? [String: Any], let c = msg["content"] as? [[String: Any]] { return c }
            return nil
        }()
        guard let content = content else { return [] }
        
        var events: [ACPStreamEvent] = []
        for block in content {
            let blockType = block["type"] as? String ?? ""
            
            switch blockType {
            case "text":
                guard includeTextAndThinking else { continue }
                let text = block["text"] as? String ?? ""
                if !text.isEmpty { events.append(.text(text)) }
                
            case "thinking":
                guard includeTextAndThinking else { continue }
                let thinking = block["thinking"] as? String ?? ""
                if !thinking.isEmpty { events.append(.thinking(thinking)) }
                
            case "tool_use":
                let toolId = block["id"] as? String ?? UUID().uuidString
                let toolName = block["name"] as? String ?? "unknown"
                let input = block["input"] as? [String: Any] ?? [:]
                events.append(.toolCall(ACPToolCall(
                    id: toolId,
                    name: toolName,
                    input: input
                )))
                
            default:
                continue
            }
        }
        return events
    }
    
    private static func parseStreamDelta(_ json: [String: Any]) -> ACPStreamEvent? {
        guard let event = json["event"] as? [String: Any],
              let delta = event["delta"] as? [String: Any] else { return nil }
        
        let deltaType = delta["type"] as? String ?? ""
        
        switch deltaType {
        case "text_delta":
            let text = delta["text"] as? String ?? ""
            return .text(text)
            
        case "thinking_delta":
            let thinking = delta["thinking"] as? String ?? ""
            return .thinking(thinking)
            
        case "input_json_delta":
            // Partial tool input — can be accumulated for display
            return nil
            
        default:
            return nil
        }
    }
    
    private static func extractTextContent(_ content: Any?) -> String {
        if let text = content as? String { return text }
        if let blocks = content as? [[String: Any]] {
            return blocks.compactMap { $0["text"] as? String }.joined(separator: "\n")
        }
        return ""
    }
}

// MARK: - AGY Stream Event Parser

/// Parses AGY `--output-format stream-json` NDJSON events
struct AGYStreamParser {
    
    static func parse(_ json: [String: Any]) -> ACPStreamEvent? {
        let eventName = json["event"] as? String ?? json["type"] as? String ?? ""
        
        switch eventName {
        case "init":
            let initData = json["init"] as? [String: Any] ?? [:]
            let sessionId = (json["conversation_id"] as? String)
                ?? (initData["conversation_id"] as? String)
                ?? UUID().uuidString
            let model = (initData["model"] as? String) ?? (json["model"] as? String)
            let tools = (initData["tools"] as? [String]) ?? (json["tools"] as? [String]) ?? []
            return .sessionInit(ACPSessionInit(sessionId: sessionId, model: model, tools: tools, capabilities: []))
            
        case "step_update":
            let step = json["step_update"] as? [String: Any] ?? [:]
            let stepType = step["step_type"] as? String ?? ""
            
            if stepType == "agent_response" {
                if let delta = step["text_delta"] as? String, !delta.isEmpty {
                    return .text(delta)
                }
                if let text = step["text"] as? String, !text.isEmpty {
                    return .text(text)
                }
                if let content = step["content"] as? String, !content.isEmpty {
                    return .text(content)
                }
            } else if stepType == "thought" || stepType == "thinking" || stepType == "reasoning" {
                let thinking = step["thinking_delta"] as? String
                    ?? step["thought_delta"] as? String
                    ?? step["thinking"] as? String
                    ?? step["thought"] as? String
                    ?? step["text_delta"] as? String
                    ?? step["text"] as? String
                    ?? ""
                if !thinking.isEmpty {
                    return .thinking(thinking)
                }
            } else if stepType == "tool" {
                let state = (step["state"] as? String ?? "").uppercased()
                let stepIndex = (step["step_index"] as? Int) ?? (step["step_index"] as? NSNumber)?.intValue
                let toolInfo = step["tool_info"] as? [String: Any] ?? [:]
                let id = (toolInfo["id"] as? String)
                    ?? (step["tool_call_id"] as? String)
                    ?? (stepIndex.map { "agy_step_\($0)" } ?? UUID().uuidString)
                let name = (step["tool_name"] as? String)
                    ?? (toolInfo["name"] as? String)
                    ?? "tool"
                var params = (toolInfo["parameters"] as? [String: Any])
                    ?? (toolInfo["input"] as? [String: Any])
                    ?? (toolInfo["arguments"] as? [String: Any])
                    ?? [:]
                if params["path"] == nil, let p = params["Path"] as? String { params["path"] = p }
                if params["command"] == nil, let c = params["CommandLine"] as? String { params["command"] = c }
                if params["query"] == nil, let q = params["Query"] as? String { params["query"] = q }
                if state == "DONE" || state == "COMPLETED" || state == "ERROR" || state == "FAILED" {
                    let output = (toolInfo["output"] as? String)
                        ?? (toolInfo["result"] as? String)
                        ?? (toolInfo["error"] as? String)
                        ?? (step["output"] as? String)
                        ?? ""
                    let isError = (state == "ERROR" || state == "FAILED" || (toolInfo["is_error"] as? Bool == true) || (toolInfo["error"] as? String != nil))
                    return .toolResult(ACPToolResult(toolCallId: id, content: output, isError: isError))
                } else {
                    return .toolCall(ACPToolCall(id: id, name: name, input: params))
                }
            } else if stepType == "tool_call" {
                let toolData = step["tool_call"] as? [String: Any] ?? [:]
                let id = toolData["id"] as? String ?? UUID().uuidString
                let name = toolData["name"] as? String ?? toolData["tool"] as? String ?? "tool"
                let input = toolData["input"] as? [String: Any] ?? toolData["arguments"] as? [String: Any] ?? [:]
                return .toolCall(ACPToolCall(id: id, name: name, input: input))
            } else if stepType == "tool_result" {
                let resData = step["tool_result"] as? [String: Any] ?? [:]
                let id = resData["tool_call_id"] as? String ?? resData["id"] as? String ?? ""
                let content = resData["content"] as? String ?? resData["output"] as? String ?? ""
                let isError = resData["is_error"] as? Bool ?? false
                return .toolResult(ACPToolResult(toolCallId: id, content: content, isError: isError))
            }
            
            // Check if step contains thinking delta even if step_type is generic
            if let thinking = step["thinking_delta"] as? String ?? step["thought_delta"] as? String, !thinking.isEmpty {
                return .thinking(thinking)
            }
            
            // Also check top-level text_delta in step_update
            if let delta = step["text_delta"] as? String, !delta.isEmpty {
                return .text(delta)
            }
            return nil
            
        case "result", "complete", "done":
            let res = json["result"] as? [String: Any] ?? [:]
            let sessionId = res["conversation_id"] as? String ?? json["conversation_id"] as? String ?? "unknown"
            let responseText = res["response"] as? String ?? res["output"] as? String ?? json["result"] as? String ?? ""
            let usage = res["usage"] as? [String: Any] ?? [:]
            let tokens = usage["total_tokens"] as? Int
            return .complete(ACPTaskResult(
                sessionId: sessionId,
                result: responseText,
                totalCostUSD: nil,
                tokensUsed: tokens,
                model: json["model"] as? String
            ))
            
        case "text", "content":
            let text = json["text"] as? String ?? json["content"] as? String ?? ""
            return .text(text)
            
        case "thinking", "thought", "reasoning":
            let thinking = json["text"] as? String
                ?? json["thinking"] as? String
                ?? json["thought"] as? String
                ?? json["delta"] as? String
                ?? json["content"] as? String
                ?? ""
            if !thinking.isEmpty {
                return .thinking(thinking)
            }
            return nil
            
        case "tool_call", "tool_use":
            let id = json["id"] as? String ?? UUID().uuidString
            let name = json["name"] as? String ?? json["tool"] as? String ?? "unknown"
            let input = json["input"] as? [String: Any] ?? json["arguments"] as? [String: Any] ?? [:]
            return .toolCall(ACPToolCall(id: id, name: name, input: input))
            
        case "tool_result":
            let id = json["tool_call_id"] as? String ?? json["id"] as? String ?? ""
            let content = json["content"] as? String ?? json["result"] as? String ?? ""
            let isError = json["is_error"] as? Bool ?? false
            return .toolResult(ACPToolResult(toolCallId: id, content: content, isError: isError))
            
        case "error":
            let res = json["result"] as? [String: Any]
            let msg = res?["error"] as? String ?? json["message"] as? String ?? json["error"] as? String ?? "Unknown error"
            return .error(msg)
            
        case "system", "info":
            let msg = json["message"] as? String ?? json["text"] as? String ?? ""
            return .systemInfo(ACPSystemInfo(message: msg, subtype: json["subtype"] as? String))
            
        default:
            if let text = json["text"] as? String, !text.isEmpty {
                if (json["_raw"] as? Bool) == true && text.trimmingCharacters(in: .whitespaces).hasPrefix("[agy]") {
                    return .systemInfo(ACPSystemInfo(message: text, subtype: "agy_log"))
                }
                return .text(text)
            }
            return nil
        }
    }
}

// MARK: - OpenCode Stream Event Parser

/// Parses `codex exec --json` JSONL. Codex uses thread/turn/item events,
/// which the Claude/AGY parsers cannot interpret.
struct CodexStreamParser {
    static func parse(_ json: [String: Any]) -> ACPStreamEvent? {
        let type = json["type"] as? String ?? ""
        let item = json["item"] as? [String: Any] ?? [:]
        let id = item["id"] as? String ?? UUID().uuidString
        let itemType = item["type"] as? String ?? ""

        switch type {
        case "thread.started":
            let threadID = json["thread_id"] as? String ?? UUID().uuidString
            return .sessionInit(ACPSessionInit(sessionId: threadID, model: nil, tools: [], capabilities: []))
        case "item.started":
            if itemType == "command_execution" {
                return .toolCall(ACPToolCall(id: id, name: "Bash", input: ["command": item["command"] as? String ?? ""]))
            }
            if itemType == "file_change" {
                return .toolCall(ACPToolCall(id: id, name: "Edit", input: ["path": item["path"] as? String ?? "workspace"]))
            }
            return nil
        case "item.completed":
            if itemType == "agent_message", let text = item["text"] as? String, !text.isEmpty {
                return .text(text)
            }
            if itemType == "command_execution" || itemType == "file_change" {
                let output = item["aggregated_output"] as? String
                    ?? item["output"] as? String
                    ?? item["status"] as? String
                    ?? "Completed"
                let failed = (item["exit_code"] as? Int).map { $0 != 0 } ?? (item["status"] as? String == "failed")
                return .toolResult(ACPToolResult(toolCallId: id, content: output, isError: failed, toolName: itemType == "command_execution" ? "Bash" : "Edit"))
            }
            return nil
        case "turn.failed", "error":
            let error = json["error"] as? [String: Any]
            return .error(error?["message"] as? String ?? json["message"] as? String ?? "Codex turn failed")
        case "turn.completed":
            let usage = json["usage"] as? [String: Any] ?? [:]
            let input = usage["input_tokens"] as? Int ?? 0
            let output = usage["output_tokens"] as? Int ?? 0
            return .complete(ACPTaskResult(sessionId: "completed", result: "", totalCostUSD: nil, tokensUsed: input + output, model: nil))
        default:
            return nil
        }
    }
}

struct CodexProcessArguments {
    static func sanitizeModel(_ rawModel: String?) -> String? {
        guard var trimmed = rawModel?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        if trimmed.lowercased().hasPrefix("openai/") {
            trimmed = String(trimmed.dropFirst("openai/".count))
        }
        let lower = trimmed.lowercased()
        let incompatiblePrefixes = [
            "claude", "gemini", "gemma", "deepseek", "qwen", "glm", "llama", "mistral", "omni"
        ]
        if lower.isEmpty
            || lower == "auto"
            || lower == "default"
            || lower == "agent default"
            || lower.contains("/")
            || lower.contains("argon")
            || lower == "sonnet"
            || lower == "opus"
            || lower == "haiku"
            || incompatiblePrefixes.contains(where: { lower.hasPrefix($0) }) {
            return nil
        }
        return trimmed
    }

    static func build(task: String, model: String?, sessionID: String?,
                      permissionMode: ACPPermissionMode, extra: [String],
                      workspacePath: String? = nil,
                      reasoningEffort: String? = nil,
                      readFromStdin: Bool = false) -> [String] {
        var args = ["exec"]
        if sessionID != nil { args.append("resume") }
        args.append("--json")
        args.append("--skip-git-repo-check")
        if permissionMode == .fullAuto {
            args.append("--dangerously-bypass-approvals-and-sandbox")
        } else if sessionID == nil {
            args += ["--sandbox", "workspace-write"]
        }
        if let validModel = sanitizeModel(model) { args += ["--model", validModel] }
        if let effort = reasoningEffort?.trimmingCharacters(in: .whitespacesAndNewlines),
           !effort.isEmpty,
           !extra.contains(where: { $0.contains("model_reasoning_effort") }) {
            args += ["-c", "model_reasoning_effort=\"\(effort)\""]
        }
        if let ws = workspacePath, !ws.isEmpty {
            args += ACPMCPBridgeBuilder.codexConfigOverrides(workspacePath: ws)
        }
        args += extra
        if let sessionID { args.append(sessionID) }
        args.append(readFromStdin ? "-" : task)
        return args
    }
}

// MARK: - MCP-over-ACP IDE Superpower Bridge

/// Injects MicroCode's native `mcp-server.py` (Live WebApp Preview Dock, IDE Browser DOM/Console,
/// `.mic` Notebook Cells, iOS/Android Simulators, API/DB Studio, LSP Diagnostics) into external ACP CLIs.
enum ACPMCPBridgeBuilder {
    static func resolvePythonAndScript(workspacePath: String) -> (python: String, script: String)? {
        let fm = FileManager.default
        let pythonCandidates = ["/usr/bin/python3", "/opt/homebrew/bin/python3", "/usr/local/bin/python3"]
        guard let python = pythonCandidates.first(where: { fm.isExecutableFile(atPath: $0) }) else {
            return nil
        }
        let bundleScript = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/mcp-server.py").path
        let wsScript = (workspacePath as NSString).appendingPathComponent("mcp-server.py")
        let cwdScript = fm.currentDirectoryPath + "/mcp-server.py"
        let scriptCandidates = [bundleScript, wsScript, cwdScript]
        guard let script = scriptCandidates.first(where: { fm.fileExists(atPath: $0) }) else {
            return nil
        }
        return (python, script)
    }

    /// Formats MCP server descriptors for ACP v1 `session/new` (`params.mcpServers`)
    static func acpSessionNewServers(workspacePath: String) -> [[String: Any]] {
        guard let pair = resolvePythonAndScript(workspacePath: workspacePath) else {
            return []
        }
        return [[
            "name": "microcode_ide",
            "command": pair.python,
            "args": [pair.script],
            "env": [
                ["name": "MICROCODE_WORKSPACE", "value": workspacePath]
            ]
        ]]
    }

    /// Writes an atomic `--mcp-config` JSON file for Claude Code (`claude -p --mcp-config <path>`)
    static func writeClaudeMCPConfigFile(workspacePath: String) -> String? {
        guard let pair = resolvePythonAndScript(workspacePath: workspacePath) else {
            return nil
        }
        let fm = FileManager.default
        let dir = fm.homeDirectoryForCurrentUser.appendingPathComponent(".microcode/acp", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let configURL = dir.appendingPathComponent("mcp_bridge_config.json")
        let payload: [String: Any] = [
            "mcpServers": [
                "microcode_ide": [
                    "command": pair.python,
                    "args": [pair.script],
                    "env": [
                        "MICROCODE_WORKSPACE": workspacePath
                    ]
                ]
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        try? data.write(to: configURL, options: .atomic)
        return configURL.path
    }

    /// Non-destructive `-c` config overrides so `codex exec` mounts `microcode_ide` for this session only
    static func codexConfigOverrides(workspacePath: String) -> [String] {
        guard let pair = resolvePythonAndScript(workspacePath: workspacePath) else {
            return []
        }
        let escapedPy = pair.python.replacingOccurrences(of: "\"", with: "\\\"")
        let escapedScript = pair.script.replacingOccurrences(of: "\"", with: "\\\"")
        return [
            "-c", "mcp_servers.microcode_ide.command=\"\(escapedPy)\"",
            "-c", "mcp_servers.microcode_ide.args=[\"\(escapedScript)\"]"
        ]
    }

    /// Ensures `microcode_ide` is registered in AGY's `mcp_config.json` when AGY runs inside MicroCode
    static func ensureAGYMCPBridgeRegistered(workspacePath: String) {
        guard let pair = resolvePythonAndScript(workspacePath: workspacePath) else { return }
        let fm = FileManager.default
        let configURL = fm.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/antigravity/mcp_config.json")
        guard fm.fileExists(atPath: configURL.path),
              let data = try? Data(contentsOf: configURL),
              var root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return
        }
        var servers = (root["mcpServers"] as? [String: [String: Any]]) ?? [:]
        let desired: [String: Any] = [
            "command": pair.python,
            "args": [pair.script],
            "env": ["MICROCODE_WORKSPACE": workspacePath]
        ]
        let existing = servers["microcode_ide"]
        let existingArgs = existing?["args"] as? [String]
        let existingEnv = existing?["env"] as? [String: String]
        if existingArgs != [pair.script] || existingEnv?["MICROCODE_WORKSPACE"] != workspacePath {
            servers["microcode_ide"] = desired
            root["mcpServers"] = servers
            if let out = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) {
                try? out.write(to: configURL, options: .atomic)
            }
        }
    }
}

/// Parses OpenCode `run --format json` NDJSON events
struct OpenCodeStreamParser {
    static func parse(_ json: [String: Any]) -> ACPStreamEvent? {
        let type = json["type"] as? String ?? json["event"] as? String ?? ""
        let part = json["part"] as? [String: Any] ?? [:]
        
        switch type {
        case "text", "message", "delta":
            let text = part["text"] as? String ?? json["text"] as? String ?? json["delta"] as? String ?? json["content"] as? String ?? ""
            if !text.isEmpty { return .text(text) }
            return nil
            
        case "thought", "thinking":
            let thought = part["text"] as? String ?? json["thought"] as? String ?? json["thinking"] as? String ?? ""
            if !thought.isEmpty { return .thinking(thought) }
            return nil
            
        case "tool_use", "call", "tool_call":
            let id = part["callID"] as? String ?? json["id"] as? String ?? UUID().uuidString
            let name = part["tool"] as? String ?? json["name"] as? String ?? json["tool"] as? String ?? "tool"
            let state = part["state"] as? [String: Any] ?? [:]
            let input = state["input"] as? [String: Any] ?? part["input"] as? [String: Any] ?? json["input"] as? [String: Any] ?? [:]
            
            // If output is already available in completed state, emit toolResult
            if let output = state["output"] as? String, !output.isEmpty {
                return .toolResult(ACPToolResult(toolCallId: id, content: output, isError: state["status"] as? String == "error"))
            }
            return .toolCall(ACPToolCall(id: id, name: name, input: input))
            
        case "step_finish":
            let reason = part["reason"] as? String ?? ""
            let sid = json["sessionID"] as? String ?? "opencode"
            let tokens = part["tokens"] as? [String: Any] ?? [:]
            let totalTokens = tokens["total"] as? Int ?? 0
            let cost = part["cost"] as? Double
            
            if reason == "stop" {
                return .complete(ACPTaskResult(sessionId: sid, result: "", totalCostUSD: cost, tokensUsed: totalTokens, model: nil))
            } else if reason == "unknown" && totalTokens == 0 {
                return .error("Model provider error or unauthenticated provider. Please verify credentials or switch to a free model.")
            }
            return nil
            
        case "complete", "finish", "done":
            let sid = json["sessionID"] as? String ?? json["session_id"] as? String ?? "unknown"
            let res = part["text"] as? String ?? json["result"] as? String ?? json["text"] as? String ?? ""
            return .complete(ACPTaskResult(sessionId: sid, result: res, totalCostUSD: nil, tokensUsed: nil, model: nil))
            
        case "error":
            if let errDict = json["error"] as? [String: Any] {
                let dataDict = errDict["data"] as? [String: Any]
                let msg = dataDict?["message"] as? String
                    ?? errDict["message"] as? String
                    ?? errDict["name"] as? String
                    ?? "OpenCode error"
                return .error(msg)
            }
            let err = json["error"] as? String ?? part["error"] as? String ?? json["message"] as? String ?? "OpenCode error"
            return .error(err)
            
        default:
            if let text = part["text"] as? String ?? json["text"] as? String, !text.isEmpty {
                return .text(text)
            }
            return nil
        }
    }
}

// MARK: - Google Gemini CLI Stream Event Parser

/// Parses `@google/gemini-cli` (`gemini -p ... --output-format stream-json`) NDJSON events
struct GeminiCLIStreamParser {
    static func parse(_ json: [String: Any]) -> ACPStreamEvent? {
        // Plain-text fallback lines emitted by ACPNDJSONParser carry `_raw == true`
        if (json["_raw"] as? Bool) == true, let rawText = json["text"] as? String {
            return rawText.isEmpty ? nil : .text(rawText)
        }
        
        let type = json["type"] as? String ?? ""
        switch type {
        case "init":
            let sid = json["session_id"] as? String ?? UUID().uuidString
            let model = json["model"] as? String
            return .sessionInit(ACPSessionInit(
                sessionId: sid,
                model: model,
                tools: [],
                capabilities: ["gemini-cli"]
            ))
            
        case "message":
            // `@google/gemini-cli` emits `{"type":"message","role":"user","content":...}` for the input prompt;
            // ignore `role == "user"` so the prompt is never echoed into the assistant stream.
            let role = (json["role"] as? String ?? "assistant").lowercased()
            if role == "user" {
                return nil
            }
            if let thought = json["thought"] as? String ?? json["thinking"] as? String, !thought.isEmpty {
                return .thinking(thought)
            }
            if let content = json["content"] as? String, !content.isEmpty {
                return .text(content)
            }
            if let text = json["text"] as? String, !text.isEmpty {
                return .text(text)
            }
            return nil
            
        case "thought", "thinking":
            let thought = json["content"] as? String
                ?? json["thought"] as? String
                ?? json["thinking"] as? String
                ?? json["text"] as? String
                ?? ""
            return thought.isEmpty ? nil : .thinking(thought)
            
        case "tool_use", "tool_call":
            let toolId = json["tool_id"] as? String ?? json["id"] as? String ?? UUID().uuidString
            let toolName = json["tool_name"] as? String ?? json["name"] as? String ?? "tool"
            let params = json["parameters"] as? [String: Any]
                ?? json["input"] as? [String: Any]
                ?? json["args"] as? [String: Any]
                ?? [:]
            return .toolCall(ACPToolCall(id: toolId, name: toolName, input: params))
            
        case "tool_result":
            let toolId = json["tool_id"] as? String ?? json["tool_call_id"] as? String ?? json["id"] as? String ?? ""
            let status = (json["status"] as? String ?? "").lowercased()
            let errObj = json["error"] as? [String: Any]
            let errMsg = errObj?["message"] as? String ?? (json["error"] as? String)
            let isError = (status == "error" || status == "failed" || errMsg != nil || (json["is_error"] as? Bool == true))
            let output = (json["output"] as? String)
                ?? (json["content"] as? String)
                ?? errMsg
                ?? (status.isEmpty ? "Completed" : status)
            return .toolResult(ACPToolResult(
                toolCallId: toolId,
                content: output,
                isError: isError,
                toolName: json["tool_name"] as? String
            ))
            
        case "error":
            let severity = (json["severity"] as? String ?? "error").lowercased()
            let msg: String
            if let errDict = json["error"] as? [String: Any], let m = errDict["message"] as? String {
                msg = m
            } else {
                msg = json["message"] as? String ?? (json["error"] as? String) ?? "Gemini CLI error"
            }
            if severity == "warning" {
                return .systemInfo(ACPSystemInfo(message: msg, subtype: "warning"))
            }
            return .error(msg)
            
        case "result":
            let sid = json["session_id"] as? String ?? "completed"
            let response = json["response"] as? String ?? (json["result"] as? String) ?? ""
            let stats = json["stats"] as? [String: Any]
            let totalTokens = stats?["total_tokens"] as? Int
            if let errDict = json["error"] as? [String: Any], let errMsg = errDict["message"] as? String, !errMsg.isEmpty {
                return .error(errMsg)
            }
            return .complete(ACPTaskResult(
                sessionId: sid,
                result: response,
                totalCostUSD: nil,
                tokensUsed: totalTokens,
                model: json["model"] as? String
            ))
            
        default:
            return nil
        }
    }
}

// MARK: - ACP Session Configuration (models / modes / configOptions / commands)

/// A file diff in ACP tool-call content (`{"type":"diff","path","oldText","newText"}`).
struct ACPToolDiff: Hashable {
    let path: String
    let oldText: String?
    let newText: String

    var summary: String {
        let newLines = newText.isEmpty ? 0 : newText.components(separatedBy: "\n").count
        guard let oldText else { return "Created \(path) (\(newLines) lines)" }
        let oldLines = oldText.isEmpty ? 0 : oldText.components(separatedBy: "\n").count
        return "Edited \(path) (\(oldLines) → \(newLines) lines)"
    }
}

/// One entry of `models.availableModels` (or of a model-category config option).
struct ACPSessionModel: Identifiable, Hashable {
    let id: String
    let name: String
    let description: String?
}

/// One entry of `modes.availableModes`.
struct ACPSessionMode: Identifiable, Hashable {
    let id: String
    let name: String
    let description: String?
}

/// One selectable value of a session config option.
struct ACPConfigOptionChoice: Hashable {
    let value: String
    let name: String
    let description: String?
    let group: String?
}

/// A session config option (`configOptions[]`): e.g. category "model", "mode", "thought_level".
struct ACPConfigOption: Identifiable, Hashable {
    let id: String
    let name: String
    let description: String?
    let category: String?
    let type: String
    let currentValue: String?
    let options: [ACPConfigOptionChoice]

    var isModelSelector: Bool { category?.lowercased() == "model" || (category == nil && id.lowercased() == "model") }
    var isModeSelector: Bool { category?.lowercased() == "mode" }
    var isEffortSelector: Bool {
        let cat = category?.lowercased() ?? ""
        if ["thought_level", "reasoning_effort", "effort", "thinking", "thinking_level"].contains(cat) {
            return true
        }
        let lowerId = id.lowercased()
        return lowerId == "effort"
            || lowerId == "thought_level"
            || lowerId == "reasoning_effort"
            || lowerId == "thinking_level"
            || lowerId.contains("effort")
            || lowerId.contains("thought_level")
    }
}

/// A slash command from `available_commands_update`.
struct ACPAvailableCommand: Hashable {
    let name: String
    let description: String
    let inputHint: String?
}

/// Session state an agent returns from `session/new`, `session/load` and `session/resume`.
/// Tolerates both the (unstable) `models` field and `configOptions` with category "model".
struct ACPSessionSetup {
    var models: [ACPSessionModel] = []
    var currentModelId: String?
    var hasModelsField = false
    var modes: [ACPSessionMode] = []
    var currentModeId: String?
    var hasModesField = false
    /// nil when the agent did not send `configOptions` at all.
    var configOptions: [ACPConfigOption]?

    static func parse(_ result: [String: Any]) -> ACPSessionSetup {
        var setup = ACPSessionSetup()
        if let models = result["models"] as? [String: Any] {
            setup.hasModelsField = true
            setup.currentModelId = models["currentModelId"] as? String
            setup.models = (models["availableModels"] as? [[String: Any]] ?? []).compactMap { entry in
                guard let id = entry["modelId"] as? String ?? entry["id"] as? String, !id.isEmpty else { return nil }
                return ACPSessionModel(id: id, name: entry["name"] as? String ?? id, description: entry["description"] as? String)
            }
        }
        if let modes = result["modes"] as? [String: Any] {
            setup.hasModesField = true
            setup.currentModeId = modes["currentModeId"] as? String
            setup.modes = (modes["availableModes"] as? [[String: Any]] ?? []).compactMap { entry in
                guard let id = entry["id"] as? String ?? entry["modeId"] as? String, !id.isEmpty else { return nil }
                return ACPSessionMode(id: id, name: entry["name"] as? String ?? id, description: entry["description"] as? String)
            }
        }
        if result["configOptions"] != nil {
            setup.configOptions = parseConfigOptions(result["configOptions"])
        }
        return setup
    }

    static func parseConfigOptions(_ value: Any?) -> [ACPConfigOption] {
        (value as? [[String: Any]] ?? []).compactMap { entry in
            guard let id = entry["id"] as? String, !id.isEmpty else { return nil }
            let current: String? = {
                if let s = entry["currentValue"] as? String { return s }
                if let b = entry["currentValue"] as? Bool { return b ? "true" : "false" }
                if let n = entry["currentValue"] as? NSNumber { return n.stringValue }
                return nil
            }()
            var choices: [ACPConfigOptionChoice] = []
            for option in entry["options"] as? [[String: Any]] ?? [] {
                if let grouped = option["options"] as? [[String: Any]] {
                    let group = option["name"] as? String ?? option["group"] as? String
                    choices += grouped.compactMap { choice(from: $0, group: group) }
                } else if let single = choice(from: option, group: nil) {
                    choices.append(single)
                }
            }
            return ACPConfigOption(
                id: id,
                name: entry["name"] as? String ?? id,
                description: entry["description"] as? String,
                category: entry["category"] as? String,
                type: entry["type"] as? String ?? "select",
                currentValue: current,
                options: choices
            )
        }
    }

    private static func choice(from entry: [String: Any], group: String?) -> ACPConfigOptionChoice? {
        guard let value = entry["value"] as? String ?? entry["id"] as? String, !value.isEmpty else { return nil }
        return ACPConfigOptionChoice(value: value, name: entry["name"] as? String ?? value,
                                     description: entry["description"] as? String, group: group)
    }

    static func parseCommands(_ value: Any?) -> [ACPAvailableCommand] {
        (value as? [[String: Any]] ?? []).compactMap { entry in
            guard let name = entry["name"] as? String, !name.isEmpty else { return nil }
            let input = entry["input"] as? [String: Any]
            return ACPAvailableCommand(name: name, description: entry["description"] as? String ?? "", inputHint: input?["hint"] as? String)
        }
    }

    static func modelOption(in options: [ACPConfigOption]) -> ACPConfigOption? {
        options.first(where: { $0.isModelSelector })
    }

    static func effortOption(in options: [ACPConfigOption]) -> ACPConfigOption? {
        options.first(where: { $0.isEffortSelector })
    }
}

// MARK: - Tool Environment (PATH for agent CLIs and adapters)

/// PATH handling shared by agent launches and helper probes. GUI apps inherit a minimal PATH, so the
/// standard developer locations, the user's login-shell PATH (nvm, asdf, volta, …) and the binary's own
/// directory (so `#!/usr/bin/env node` shims find node) are added.
enum ACPToolEnvironment {
    static func standardDirectories() -> [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "\(home)/.local/bin",
            "\(home)/.opencode/bin",
            "\(home)/.codex/plugins/.plugin-appserver/codex-cli/bin",
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.cargo/bin",
            "\(home)/.bun/bin",
            "\(home)/.volta/bin",
            "\(home)/.fnm/current/bin",
            "\(home)/.local/share/mise/shims",
            "\(home)/Library/pnpm",
            "\(home)/.npm-global/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin"
        ]
    }

    /// PATH with `extraLeading` first, then standard dirs, the cached login-shell PATH, then `existing`.
    static func augmentedPATH(existing: String?, extraLeading: [String] = []) -> String {
        var ordered: [String] = []
        var seen = Set<String>()
        func add(_ dir: String) {
            let trimmed = dir.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return }
            ordered.append(trimmed)
        }
        extraLeading.forEach(add)
        standardDirectories().forEach(add)
        ACPLoginShellPATH.cachedDirectories().forEach(add)
        (existing ?? "").split(separator: ":").map(String.init).forEach(add)
        return ordered.joined(separator: ":")
    }

    /// Strips ephemeral IDE/sandbox session and temporary proxy/cert env vars so child CLIs (`agy`, `claude`, `codex`, `opencode`)
    /// always connect directly using the user's real network & credentials even when MicroCode was launched from an agent terminal.
    static func stripInheritedSandboxVars(from env: inout [String: String]) {
        let hadAntigravityHost = env.keys.contains { $0.hasPrefix("ANTIGRAVITY_") || $0.hasPrefix("AGY_") }
        let certKeys = [
            "GRPC_DEFAULT_SSL_ROOTS_FILE_PATH",
            "CURL_CA_BUNDLE",
            "NODE_EXTRA_CA_CERTS",
            "GIT_SSL_CAINFO",
            "PIP_CERT",
            "AWS_CA_BUNDLE",
            "SSL_CERT_FILE"
        ]
        var hadTempProxyCert = false
        for key in certKeys {
            if let val = env[key], val.contains("proxy_cert_") {
                hadTempProxyCert = true
                env.removeValue(forKey: key)
            }
        }
        if hadAntigravityHost || hadTempProxyCert {
            for proxyKey in ["HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy", "ALL_PROXY", "all_proxy"] {
                if let val = env[proxyKey], val.contains("127.0.0.1") || val.contains("localhost") {
                    env.removeValue(forKey: proxyKey)
                }
            }
        }
        env.removeValue(forKey: "MICROCODE_LOCAL_API_TOKEN")
        env.removeValue(forKey: "CLAUDECODE")
        env.removeValue(forKey: "CLAUDE_CODE_ENTRYPOINT")
        for key in Array(env.keys) {
            if key.hasPrefix("ANTIGRAVITY_") || key.hasPrefix("AGY_") {
                env.removeValue(forKey: key)
            }
        }
    }

    /// Environment for a short helper run (`--help`, `models`): augmented PATH, no colors, no app tokens.
    static func environment(forExecutable executable: String?) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        stripInheritedSandboxVars(from: &env)
        let leading = executable.map { [URL(fileURLWithPath: $0).deletingLastPathComponent().path] } ?? []
        env["PATH"] = augmentedPATH(existing: env["PATH"], extraLeading: leading)
        env["NO_COLOR"] = "1"
        return env
    }
}

/// The user's login-shell PATH, resolved once off the main thread (bounded) and cached.
enum ACPLoginShellPATH {
    private final class Store: @unchecked Sendable {
        let lock = NSLock()
        var directories: [String]?
    }
    private static let store = Store()

    static func cachedDirectories() -> [String] {
        store.lock.lock(); defer { store.lock.unlock() }
        return store.directories ?? []
    }

    private static func cachedValue() -> [String]? {
        store.lock.lock(); defer { store.lock.unlock() }
        return store.directories
    }

    private static func save(_ dirs: [String]) {
        store.lock.lock()
        store.directories = dirs
        store.lock.unlock()
    }

    static func directories() async -> [String] {
        if let cached = cachedValue() { return cached }
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? "/bin/zsh"
        let result = await ACPProcessRunner.run(
            executable: shell,
            arguments: ["-ilc", "printf '__MC_PATH__%s__MC_END__' \"$PATH\""],
            timeout: 6
        )
        var dirs: [String] = []
        if let start = result.stdout.range(of: "__MC_PATH__"),
           let end = result.stdout.range(of: "__MC_END__", range: start.upperBound..<result.stdout.endIndex) {
            dirs = result.stdout[start.upperBound..<end.lowerBound].split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        }
        // A slow rc file can time the login shell out: don't pin an empty PATH for the app's lifetime, retry next time.
        if !dirs.isEmpty { save(dirs) }
        return dirs
    }

    /// Resolves `name` the way the app resolves CLIs (`ACPHostService.resolveExecutablePath`), then via the login-shell PATH.
    static func resolve(_ name: String) async -> String? {
        if let direct = ACPHostService.resolveExecutablePath(name) { return direct }
        for dir in await directories() {
            let candidate = (dir as NSString).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }
}

// MARK: - ACP Adapter Resolution (prefer real ACP, fall back to headless CLI)

/// How an agent type would run right now: through a real ACP adapter, or through its headless CLI.
struct ACPAdapterResolution: Equatable {
    let type: ACPAgentType
    /// Executable that speaks ACP over stdio; nil when no adapter is available (headless CLI fallback).
    let executable: String?
    /// Arguments that put `executable` into ACP mode.
    let arguments: [String]
    /// Human-readable adapter, e.g. "claude-code-acp" or "gemini --experimental-acp".
    let adapterLabel: String
    /// Exact install / upgrade command to show when the adapter is missing (text only, never run automatically).
    let installCommand: String?
    /// True when ACP mode is a flag / subcommand of the agent's own CLI (so the user's extra CLI args apply).
    let usesAgentBinary: Bool

    var usesACP: Bool { executable != nil }
}

enum ACPAdapterResolver {
    private enum Spec {
        /// A separate adapter binary (e.g. `claude-code-acp`).
        case dedicated(binaries: [String], install: String)
        /// The agent CLI's own flag, detected from `--help` (e.g. `gemini --acp`).
        case flag(candidates: [String], install: String)
        /// The agent CLI's own subcommand, detected from `--help` (e.g. `agy acp --stdio`, `opencode acp`).
        case subcommand(String, extraArgs: [String] = [], install: String)
        /// Always ACP (the CLI has no headless prompt mode MicroCode uses), e.g. `goose acp`.
        case always([String], install: String)
    }

    private static func spec(for type: ACPAgentType) -> Spec? {
        switch type {
        case .claudeCode:
            return .dedicated(binaries: ["claude-code-acp", "claude-agent-acp"], install: "npm install -g @zed-industries/claude-code-acp")
        case .agy:
            return .subcommand("acp", extraArgs: ["--stdio"], install: "curl -fsSL https://antigravity.google/install.sh | bash")
        case .codexEngine:
            return .dedicated(binaries: ["codex-acp"], install: "npm install -g @zed-industries/codex-acp")
        case .geminiCLI:
            return .flag(candidates: ["--acp", "--experimental-acp"], install: "npm install -g @google/gemini-cli@latest")
        case .qwenCode:
            return .flag(candidates: ["--acp", "--experimental-acp"], install: "npm install -g @qwen-code/qwen-code@latest")
        case .openCode:
            return .subcommand("acp", install: "npm install -g opencode-ai@latest")
        case .goose:
            return .always(["acp"], install: "brew install block-goose-cli")
        default:
            return nil
        }
    }

    /// Agent types that have an ACP adapter MicroCode knows how to launch.
    static let supportedTypes: [ACPAgentType] = [.claudeCode, .agy, .codexEngine, .geminiCLI, .qwenCode, .openCode, .goose]

    static func installCommand(for type: ACPAgentType) -> String? {
        switch spec(for: type) {
        case .dedicated(_, let install), .flag(_, let install), .subcommand(_, _, let install), .always(_, let install):
            return install
        case .none:
            return nil
        }
    }

    /// Users can opt out (`defaults write … acpPreferNativeAdapters -bool NO`) to force the headless CLIs.
    static var prefersAdapters: Bool {
        UserDefaults.standard.object(forKey: "acpPreferNativeAdapters") as? Bool ?? true
    }

    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var entries: [String: (resolution: ACPAdapterResolution, date: Date)] = [:]
    }
    private static let cache = Cache()
    private static let ttl: TimeInterval = 600

    private static func cacheKey(_ type: ACPAgentType, _ agentExecutable: String?) -> String {
        "\(type.rawValue)|\(agentExecutable ?? "")"
    }

    /// Last resolution for `type` (any agent path), without probing. Never blocks.
    static func cached(_ type: ACPAgentType) -> ACPAdapterResolution? {
        cache.lock.lock(); defer { cache.lock.unlock() }
        return cache.entries.filter { $0.key.hasPrefix(type.rawValue + "|") }.max(by: { $0.value.date < $1.value.date })?.value.resolution
    }

    static func invalidate() {
        cache.lock.lock()
        cache.entries.removeAll()
        cache.lock.unlock()
        ACPCLICapabilities.invalidate()
    }

    /// Resolves (off the main thread, cached) whether `type` can run through ACP.
    /// `agentExecutable` is the agent CLI's resolved path (used for flag / subcommand adapters).
    /// Returns nil for agent types without a known ACP adapter.
    static func resolve(_ type: ACPAgentType, agentExecutable: String?, force: Bool = false) async -> ACPAdapterResolution? {
        guard let spec = spec(for: type) else { return nil }
        let key = cacheKey(type, agentExecutable)
        if !force, let hit = entry(for: key), Date().timeIntervalSince(hit.date) < ttl {
            return hit.resolution
        }
        let resolution: ACPAdapterResolution
        switch spec {
        case .dedicated(let binaries, let install):
            var found: String?
            for name in binaries {
                if let path = await ACPLoginShellPATH.resolve(name) { found = path; break }
            }
            resolution = ACPAdapterResolution(
                type: type, executable: found, arguments: [],
                adapterLabel: found.map { URL(fileURLWithPath: $0).lastPathComponent } ?? binaries[0],
                installCommand: install, usesAgentBinary: false
            )
        case .flag(let candidates, let install):
            var exe = agentExecutable
            if exe == nil { exe = await ACPLoginShellPATH.resolve(type.defaultCommand) }
            var matched: String?
            if let exe {
                let help = await ACPCLICapabilities.helpText(exe)
                matched = candidates.first(where: { help.contains($0) })
            }
            let base = exe.map { URL(fileURLWithPath: $0).lastPathComponent } ?? type.defaultCommand
            resolution = ACPAdapterResolution(
                type: type, executable: matched == nil ? nil : exe, arguments: matched.map { [$0] } ?? [],
                adapterLabel: "\(base) \(matched ?? candidates[0])",
                installCommand: install, usesAgentBinary: true
            )
        case .subcommand(let name, let extraArgs, let install):
            var exe = agentExecutable
            if exe == nil { exe = await ACPLoginShellPATH.resolve(type.defaultCommand) }
            var supported = false
            if let exe {
                let help = await ACPCLICapabilities.helpText(exe)
                supported = help.range(of: "(^|\\s)\(name)(\\s|$)", options: .regularExpression) != nil
            }
            let base = exe.map { URL(fileURLWithPath: $0).lastPathComponent } ?? type.defaultCommand
            let labelTokens = [base, name] + extraArgs
            resolution = ACPAdapterResolution(
                type: type, executable: supported ? exe : nil, arguments: supported ? ([name] + extraArgs) : [],
                adapterLabel: labelTokens.joined(separator: " "), installCommand: install, usesAgentBinary: true
            )
        case .always(let args, let install):
            var exe = agentExecutable
            if exe == nil { exe = await ACPLoginShellPATH.resolve(type.defaultCommand) }
            let base = exe.map { URL(fileURLWithPath: $0).lastPathComponent } ?? type.defaultCommand
            resolution = ACPAdapterResolution(
                type: type, executable: exe, arguments: args,
                adapterLabel: ([base] + args).joined(separator: " "), installCommand: install, usesAgentBinary: true
            )
        }
        store(resolution, for: key)
        return resolution
    }

    private static func entry(for key: String) -> (resolution: ACPAdapterResolution, date: Date)? {
        cache.lock.lock(); defer { cache.lock.unlock() }
        return cache.entries[key]
    }

    private static func store(_ resolution: ACPAdapterResolution, for key: String) {
        cache.lock.lock()
        cache.entries[key] = (resolution, Date())
        cache.lock.unlock()
    }
}

// MARK: - Live Model Registry (thread-safe snapshot for nonisolated helpers)

/// Latest model ids each engine reported live (`agy models`, ACP `session/new`, …), readable from any thread.
enum ACPLiveModelRegistry {
    private final class Store: @unchecked Sendable {
        let lock = NSLock()
        var models: [String: [String]] = [:]
    }
    private static let store = Store()

    static func set(_ ids: [String], for engineId: String) {
        store.lock.lock()
        store.models[engineId] = ids
        store.lock.unlock()
    }

    static func ids(for engineId: String) -> [String] {
        store.lock.lock(); defer { store.lock.unlock() }
        return store.models[engineId] ?? []
    }
}

// MARK: - Process Infrastructure (process groups, bounded runs)

/// A child process spawned with `posix_spawn` in its OWN process group (`POSIX_SPAWN_SETPGROUP`), so the
/// whole tree it starts (node shims, MCP servers, language servers) can be signalled with `kill(-pgid)`.
/// Foundation's `Process` cannot do this, which made `kill(-pid)` a no-op for every agent before.
final class ACPSpawnedProcess: @unchecked Sendable {
    let pid: pid_t
    /// Parent's write end of the child's stdin (nil when stdin is /dev/null).
    let stdinHandle: FileHandle?
    /// Parent's read end of the child's stdout.
    let stdoutHandle: FileHandle
    /// Parent's read end of the child's stderr (nil when stderr is merged into stdout).
    let stderrHandle: FileHandle?

    private let lock = NSLock()
    private var rawWaitStatus: Int32?
    private var exitHandlers: [(ACPSpawnedProcess) -> Void] = []

    private init(pid: pid_t, stdinHandle: FileHandle?, stdoutHandle: FileHandle, stderrHandle: FileHandle?) {
        self.pid = pid
        self.stdinHandle = stdinHandle
        self.stdoutHandle = stdoutHandle
        self.stderrHandle = stderrHandle
    }

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return rawWaitStatus == nil
    }

    /// Exit code when the process exited normally, nil while running or when killed by a signal.
    var exitCode: Int32? {
        lock.lock(); defer { lock.unlock() }
        guard let status = rawWaitStatus, status & 0x7f == 0 else { return nil }
        return (status >> 8) & 0xff
    }

    /// Terminating signal number, nil while running or when the process exited normally.
    var terminationSignal: Int32? {
        lock.lock(); defer { lock.unlock() }
        guard let status = rawWaitStatus else { return nil }
        let sig = status & 0x7f
        return (sig != 0 && sig != 0x7f) ? sig : nil
    }

    /// Foundation-compatible status: the exit code, or the signal number when killed by a signal.
    var terminationStatus: Int32 {
        exitCode ?? terminationSignal ?? 0
    }

    /// Runs `handler` (on a background thread) once the process has exited; immediately if it already has.
    func onExit(_ handler: @escaping (ACPSpawnedProcess) -> Void) {
        lock.lock()
        if rawWaitStatus != nil {
            lock.unlock()
            handler(self)
            return
        }
        exitHandlers.append(handler)
        lock.unlock()
    }

    /// Sends `signal` to the whole process group (and to the leader directly as a fallback).
    func signalGroup(_ signal: Int32) {
        guard pid > 0 else { return }
        if kill(-pid, signal) != 0 {
            _ = kill(pid, signal)
        }
    }

    /// SIGTERM to the process group, then SIGKILL to the group after `gracePeriod` if anything is left.
    func terminate(gracePeriod: TimeInterval = 2.0) {
        signalGroup(SIGTERM)
        let pid = self.pid
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0, gracePeriod)) { [weak self] in
            // Group members can outlive the leader (grandchildren holding pipes): kill the group regardless,
            // but only while the group still exists.
            if kill(-pid, 0) == 0 {
                _ = kill(-pid, SIGKILL)
            } else if self?.isRunning == true {
                _ = kill(pid, SIGKILL)
            }
        }
    }

    /// Writes without blocking the caller's thread on a full pipe; ordering is preserved per process.
    private let writeQueue = DispatchQueue(label: "microcode.acp.stdin", qos: .userInitiated)

    func write(_ data: Data) {
        guard let handle = stdinHandle else { return }
        writeQueue.async {
            try? handle.write(contentsOf: data)
        }
    }

    func closeStdin() {
        guard let handle = stdinHandle else { return }
        writeQueue.async {
            try? handle.close()
        }
    }

    private final class LiveRegistry: @unchecked Sendable {
        let lock = NSLock()
        var groups: Set<pid_t> = []
    }
    private static let live = LiveRegistry()

    /// SIGTERMs every still-running process group this app spawned (synchronous; for app termination).
    static func terminateAllLive() {
        live.lock.lock()
        let groups = live.groups
        live.lock.unlock()
        for pgid in groups { _ = kill(-pgid, SIGTERM) }
    }

    private func recordExit(_ status: Int32) {
        Self.live.lock.lock()
        Self.live.groups.remove(pid)
        Self.live.lock.unlock()
        lock.lock()
        guard rawWaitStatus == nil else { lock.unlock(); return }
        rawWaitStatus = status
        let handlers = exitHandlers
        exitHandlers.removeAll()
        lock.unlock()
        for handler in handlers { handler(self) }
    }

    private static func setCloseOnExec(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFD)
        if flags >= 0 { _ = fcntl(fd, F_SETFD, flags | FD_CLOEXEC) }
    }

    /// Spawns `executable` (absolute path) in a new process group.
    static func spawn(
        executable: String,
        arguments: [String],
        environment: [String: String],
        currentDirectory: String?,
        pipeStdin: Bool,
        separateStderr: Bool = true
    ) throws -> ACPSpawnedProcess {
        let stdinPipe: Pipe? = pipeStdin ? Pipe() : nil
        let stdoutPipe = Pipe()
        let stderrPipe: Pipe? = separateStderr ? Pipe() : nil

        var allFDs: [Int32] = [stdoutPipe.fileHandleForReading.fileDescriptor, stdoutPipe.fileHandleForWriting.fileDescriptor]
        if let stdinPipe { allFDs += [stdinPipe.fileHandleForReading.fileDescriptor, stdinPipe.fileHandleForWriting.fileDescriptor] }
        if let stderrPipe { allFDs += [stderrPipe.fileHandleForReading.fileDescriptor, stderrPipe.fileHandleForWriting.fileDescriptor] }
        allFDs.forEach(setCloseOnExec)
        if let stdinPipe {
            // Writing after the agent died must fail with EPIPE instead of raising SIGPIPE.
            _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        }

        var fileActions: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        if let stdinPipe {
            posix_spawn_file_actions_adddup2(&fileActions, stdinPipe.fileHandleForReading.fileDescriptor, STDIN_FILENO)
        } else {
            posix_spawn_file_actions_addopen(&fileActions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        }
        posix_spawn_file_actions_adddup2(&fileActions, stdoutPipe.fileHandleForWriting.fileDescriptor, STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&fileActions, (stderrPipe ?? stdoutPipe).fileHandleForWriting.fileDescriptor, STDERR_FILENO)
        if let cwd = currentDirectory, !cwd.isEmpty {
            posix_spawn_file_actions_addchdir_np(&fileActions, cwd)
        }

        var attributes: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setpgroup(&attributes, 0)
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        var defaultSignals = sigset_t()
        sigfillset(&defaultSignals)
        sigdelset(&defaultSignals, SIGKILL)
        sigdelset(&defaultSignals, SIGSTOP)
        posix_spawnattr_setsigdefault(&attributes, &defaultSignals)
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT
        posix_spawnattr_setflags(&attributes, Int16(flags))

        let argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { envp.forEach { free($0) } }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable, &fileActions, &attributes, argv, envp)

        // The child owns its ends now; close the parent's copies so EOF propagates.
        try? stdoutPipe.fileHandleForWriting.close()
        try? stderrPipe?.fileHandleForWriting.close()
        try? stdinPipe?.fileHandleForReading.close()

        guard rc == 0 else {
            try? stdoutPipe.fileHandleForReading.close()
            try? stderrPipe?.fileHandleForReading.close()
            try? stdinPipe?.fileHandleForWriting.close()
            let reason = String(cString: strerror(rc))
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(rc), userInfo: [
                NSLocalizedDescriptionKey: "Could not launch \(executable): \(reason)"
            ])
        }

        let spawned = ACPSpawnedProcess(
            pid: pid,
            stdinHandle: stdinPipe?.fileHandleForWriting,
            stdoutHandle: stdoutPipe.fileHandleForReading,
            stderrHandle: stderrPipe?.fileHandleForReading
        )
        live.lock.lock()
        live.groups.insert(pid)
        live.lock.unlock()
        // A dedicated thread blocks in waitpid for exactly this pid (no SIGCHLD races, no polling).
        let waiter = Thread { [spawned] in
            var status: Int32 = 0
            var result: pid_t
            repeat {
                result = waitpid(pid, &status, 0)
            } while result == -1 && errno == EINTR
            spawned.recordExit(result == pid ? status : 0)
        }
        waiter.name = "microcode.acp.wait.\(pid)"
        waiter.start()
        return spawned
    }
}

/// Result of a bounded, fully drained command run.
struct ACPProcessRunResult {
    let stdout: String
    let stderr: String
    let exitCode: Int32?
    let timedOut: Bool
}

/// Runs short helper commands (`--help` probes, `agy models`, `opencode models`) off the main thread:
/// drains stdout AND stderr, enforces the timeout even when grandchildren keep the pipes open,
/// and SIGKILLs the whole process group on timeout.
enum ACPProcessRunner {
    private final class RunState: @unchecked Sendable {
        let lock = NSLock()
        var stdout = Data()
        var stderr = Data()
        var stdoutClosed = false
        var stderrClosed = false
        var exited = false
        var finished = false
        var timedOut = false
        let maxBytes = 4 * 1024 * 1024

        func append(_ data: Data, toStdout: Bool) {
            lock.lock(); defer { lock.unlock() }
            if toStdout {
                if stdout.count < maxBytes { stdout.append(data) }
            } else if stderr.count < maxBytes {
                stderr.append(data)
            }
        }
    }

    static func run(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        currentDirectory: String? = nil,
        timeout: TimeInterval
    ) async -> ACPProcessRunResult {
        await withCheckedContinuation { (continuation: CheckedContinuation<ACPProcessRunResult, Never>) in
            let env = environment ?? ProcessInfo.processInfo.environment
            let process: ACPSpawnedProcess
            do {
                process = try ACPSpawnedProcess.spawn(
                    executable: executable,
                    arguments: arguments,
                    environment: env,
                    currentDirectory: currentDirectory,
                    pipeStdin: false,
                    separateStderr: true
                )
            } catch {
                continuation.resume(returning: ACPProcessRunResult(stdout: "", stderr: error.localizedDescription, exitCode: nil, timedOut: false))
                return
            }
            let state = RunState()

            @Sendable func finish() {
                state.lock.lock()
                guard !state.finished else { state.lock.unlock(); return }
                state.finished = true
                let out = String(decoding: state.stdout, as: UTF8.self)
                let err = String(decoding: state.stderr, as: UTF8.self)
                let timedOut = state.timedOut
                state.lock.unlock()
                process.stdoutHandle.readabilityHandler = nil
                process.stderrHandle?.readabilityHandler = nil
                // Clearing a readabilityHandler does not wait for one already inside `availableData`; closing the fd
                // under it raises NSFileHandleOperationException. Close once any in-flight handler has returned.
                let stdoutHandle = process.stdoutHandle
                let stderrHandle = process.stderrHandle
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.0) {
                    try? stdoutHandle.close()
                    try? stderrHandle?.close()
                }
                continuation.resume(returning: ACPProcessRunResult(
                    stdout: out,
                    stderr: err,
                    exitCode: timedOut ? nil : process.exitCode,
                    timedOut: timedOut
                ))
            }

            @Sendable func finishIfDrained() {
                state.lock.lock()
                let ready = state.exited && state.stdoutClosed && state.stderrClosed
                state.lock.unlock()
                if ready { finish() }
            }

            process.stdoutHandle.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    state.lock.lock(); state.stdoutClosed = true; state.lock.unlock()
                    finishIfDrained()
                    return
                }
                state.append(data, toStdout: true)
            }
            process.stderrHandle?.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    state.lock.lock(); state.stderrClosed = true; state.lock.unlock()
                    finishIfDrained()
                    return
                }
                state.append(data, toStdout: false)
            }

            process.onExit { exited in
                state.lock.lock(); state.exited = true; state.lock.unlock()
                finishIfDrained()
                // Grandchildren that inherited the pipes can keep them open forever: give them a short
                // grace period to flush, then kill the group and return what was collected.
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                    state.lock.lock()
                    let done = state.finished
                    state.lock.unlock()
                    guard !done else { return }
                    exited.signalGroup(SIGKILL)
                    finish()
                }
            }

            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0.1, timeout)) {
                state.lock.lock()
                let done = state.finished
                if !done { state.timedOut = true }
                state.lock.unlock()
                guard !done else { return }
                process.signalGroup(SIGKILL)
                finish()
            }
        }
    }
}

/// Stdout NDJSON pump: parses agent output on a private serial queue and delivers parsed lines to the
/// main thread in coalesced batches (at most one hop per `interval`), so a fast stream never floods main.
final class ACPStdoutPump: @unchecked Sendable {
    private let queue = DispatchQueue(label: "microcode.acp.stdout", qos: .userInitiated)
    private var buffer = Data()
    private var pending: [[String: Any]] = []
    private var flushScheduled = false
    private var lastFlush = DispatchTime(uptimeNanoseconds: 0)
    private let intervalNanos: UInt64
    private let deliver: @MainActor ([[String: Any]]) -> Void

    /// `deliver` is always invoked on the main thread, in stream order.
    init(intervalMilliseconds: Int = 24, deliver: @escaping @MainActor ([[String: Any]]) -> Void) {
        self.intervalNanos = UInt64(max(1, intervalMilliseconds)) * 1_000_000
        self.deliver = deliver
    }

    func feed(_ data: Data) {
        queue.async { [self] in
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let lineData = buffer.subdata(in: buffer.startIndex..<newline)
                buffer.removeSubrange(buffer.startIndex...newline)
                if let json = Self.decodeLine(lineData) { pending.append(json) }
            }
            scheduleFlush()
        }
    }

    /// Flushes everything (including a trailing line without newline), then calls `completion` on main.
    func finish(completion: @escaping @MainActor () -> Void) {
        queue.async { [self] in
            if !buffer.isEmpty {
                if let json = Self.decodeLine(buffer) { pending.append(json) }
                buffer.removeAll()
            }
            let batch = pending
            pending.removeAll()
            let deliver = self.deliver
            DispatchQueue.main.async {
                if !batch.isEmpty { deliver(batch) }
                completion()
            }
        }
    }

    private func scheduleFlush() {
        guard !pending.isEmpty, !flushScheduled else { return }
        let now = DispatchTime.now()
        let elapsed = now.uptimeNanoseconds &- lastFlush.uptimeNanoseconds
        if elapsed >= intervalNanos {
            flushNow()
        } else {
            flushScheduled = true
            queue.asyncAfter(deadline: .now() + .nanoseconds(Int(intervalNanos - elapsed))) { [self] in
                flushScheduled = false
                flushNow()
            }
        }
    }

    private func flushNow() {
        guard !pending.isEmpty else { return }
        lastFlush = .now()
        let batch = pending
        pending.removeAll(keepingCapacity: true)
        let deliver = self.deliver
        DispatchQueue.main.async { deliver(batch) }
    }

    private static func decodeLine(_ lineData: Data) -> [String: Any]? {
        let trimmed = String(decoding: lineData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return json
        }
        // Plain-text fallback so non-JSON CLI output (or errors) is never dropped (same as ACPNDJSONParser).
        return ["type": "text", "text": trimmed + "\n", "_raw": true]
    }
}

