//
//  MCPServer.swift
//  MicroCode
//
//  MicroCode MCP (Model Context Protocol) Server
//  JSON-RPC 2.0 compliant, secure, workspace-sandboxed
//
//  Supports: read_file, write_file, edit_file, search_files,
//            list_files, run_terminal, git_status, get_diagnostics
//
//  Copyright © 2025 Dotmini Company Limited
//

import Foundation
import Combine
import Network
import AppKit
import Security

// MARK: - MCP Protocol Types

struct MCPRequest: Codable {
    let jsonrpc: String
    let id: MCPRequestID?   // JSON-RPC ids may be strings or numbers
    let method: String
    let params: MCPParams?
}

struct MCPParams: Codable {
    // For tools/call
    let name: String?
    let arguments: [String: MCPAnyCodable]?
    
    // For resources/read
    let uri: String?
    
    // For initialize
    let protocolVersion: String?
    let capabilities: MCPClientCapabilities?
    let clientInfo: MCPClientInfo?

    // Request metadata (2026-07-28 carries protocol version / client capabilities here)
    let _meta: [String: MCPAnyCodable]?
}

struct MCPClientCapabilities: Codable {
    let roots: MCPRootsCapability?
    let sampling: [String: MCPAnyCodable]?
}

struct MCPRootsCapability: Codable {
    let listChanged: Bool?
}

struct MCPClientInfo: Codable {
    let name: String?
    let version: String?
}

struct MCPResponse: Encodable {
    let jsonrpc: String
    let id: MCPRequestID?
    let result: MCPAnyCodable?
    let error: MCPError?
    
    init(id: MCPRequestID?, result: Any?) {
        self.jsonrpc = "2.0"
        self.id = id
        self.result = result != nil ? MCPAnyCodable(result!) : nil
        self.error = nil
    }
    
    init(id: MCPRequestID?, error: MCPError) {
        self.jsonrpc = "2.0"
        self.id = id
        self.result = nil
        self.error = error
    }
}

struct MCPError: Codable, Error {
    let code: Int
    let message: String
    let data: MCPAnyCodable?
    
    static let parseError = MCPError(code: -32700, message: "Parse error", data: nil)
    static let invalidRequest = MCPError(code: -32600, message: "Invalid Request", data: nil)
    static let methodNotFound = MCPError(code: -32601, message: "Method not found", data: nil)
    static let invalidParams = MCPError(code: -32602, message: "Invalid params", data: nil)
    static let internalError = MCPError(code: -32603, message: "Internal error", data: nil)
    static func custom(_ msg: String) -> MCPError { MCPError(code: -32000, message: msg, data: nil) }
}

// MARK: - AnyCodable Helper

struct MCPAnyCodable: Codable {
    let value: Any
    
    init(_ value: Any) { self.value = value }
    
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { value = NSNull() }
        else if let b = try? container.decode(Bool.self) { value = b }
        else if let i = try? container.decode(Int.self) { value = i }
        else if let d = try? container.decode(Double.self) { value = d }
        else if let s = try? container.decode(String.self) { value = s }
        else if let a = try? container.decode([MCPAnyCodable].self) { value = a.map { $0.value } }
        else if let o = try? container.decode([String: MCPAnyCodable].self) { value = o.mapValues { $0.value } }
        else { value = NSNull() }
    }
    
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
        case is NSNull: try container.encodeNil()
        case let b as Bool: try container.encode(b)
        case let i as Int: try container.encode(i)
        case let d as Double: try container.encode(d)
        case let s as String: try container.encode(s)
        case let a as [Any]: try container.encode(a.map { MCPAnyCodable($0) })
        case let o as [String: Any]: try container.encode(o.mapValues { MCPAnyCodable($0) })
        default: try container.encodeNil()
        }
    }
}

// MARK: - MCP Security Sandbox

class MCPSecuritySandbox {
    let workspacePath: String
    
    // Allowed file extensions for write
    private let allowedExtensions = Set([
        "swift", "rs", "py", "js", "ts", "jsx", "tsx", "java", "kt",
        "go", "c", "cpp", "h", "hpp", "cs", "rb", "php", "html", "css",
        "json", "yaml", "yml", "toml", "xml", "md", "txt", "sh", "bash",
        "sql", "graphql", "proto", "dockerfile", "makefile", "gitignore",
        "env", "cfg", "ini", "conf", "lock", "svg"
    ])
    
    init(workspace: String) {
        self.workspacePath = URL(fileURLWithPath: workspace)
            .standardizedFileURL
            .resolvingSymlinksInPath()
            .path
    }
    
    /// Validate path is within workspace
    func validatePath(_ path: String) -> Result<String, MCPError> {
        let expanded = (path as NSString).expandingTildeInPath
        let candidate = expanded.hasPrefix("/")
            ? URL(fileURLWithPath: expanded)
            : URL(fileURLWithPath: workspacePath).appendingPathComponent(expanded)
        let canonical = candidate.standardizedFileURL.resolvingSymlinksInPath().path
        let workspaceCanonical = workspacePath

        // Do not use a plain prefix test: `/workspace-evil` is not inside
        // `/workspace`. Existing symlinks are resolved before testing.
        guard canonical == workspaceCanonical || canonical.hasPrefix(workspaceCanonical + "/") else {
            return .failure(.custom("Access denied: path '\(path)' is outside workspace"))
        }
        return .success(canonical)
    }
    
    enum CommandAuthorization {
        case autoApproved
        case requiresUserApproval(reason: String)
    }

    /// Production two-tier workspace security policy for MCP terminal requests:
    /// 1. Hard-blocks destructive commands, privilege escalation, remote script piping, and workspace escapes.
    /// 2. Auto-approves non-destructive read/search/build/test commands scoped to the active workspace.
    /// 3. Routes mutating or arbitrary shell commands through `ToolApprovalManager` according to user policy.
    func validateCommand(_ command: String) -> Result<CommandAuthorization, MCPError> {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.invalidParams) }
        
        do {
            try ShellCommandTool.validateSafety(trimmed)
        } catch {
            return .failure(.custom(error.localizedDescription))
        }
        
        let lower = trimmed.lowercased()
        let hardBlockedPatterns = [
            #"^\s*sudo\b"#,
            #"[;&|]\s*sudo\b"#,
            #"^\s*su\b"#,
            #"\bcsrutil\b"#,
            #"\blaunchctl\s+(unload|bootout|remove)\b"#,
            #"\b(curl|wget)\b.*\|\s*(sh|bash|zsh|python|python3)\b"#,
            #":\(\)\s*\{\s*:\|:&\s*\}\s*;:"#
        ]
        for pattern in hardBlockedPatterns {
            if let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               rx.firstMatch(in: trimmed, options: [], range: NSRange(location: 0, length: trimmed.utf16.count)) != nil {
                return .failure(.custom("Privilege escalation and remote pipe-to-shell commands are blocked in MCP"))
            }
        }
        
        if trimmed.contains("../") || trimmed.hasSuffix("/..") || trimmed == ".." {
            return .failure(.custom("Parent directory traversal ('..') outside workspace is blocked in MCP"))
        }
        
        let hasShellRedirectionOrSubshell = [">", "<", "`", "$(", "\n", "\r"].contains(where: { trimmed.contains($0) && !(trimmed.contains("2>&1") && $0 == ">") })
        if hasShellRedirectionOrSubshell {
            return .success(.requiresUserApproval(reason: "Shell redirection or command substitution"))
        }
        
        // Split pipeline / chained segments (`|`, `&&`) and verify whether every segment is read/build/test safe
        let normalized = trimmed.replacingOccurrences(of: "2>&1", with: "")
        if normalized.contains(";") {
            return .success(.requiresUserApproval(reason: "Multi-statement shell execution"))
        }
        let segments = normalized
            .components(separatedBy: "&&")
            .flatMap { $0.components(separatedBy: "|") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !segments.isEmpty else { return .failure(.invalidParams) }
        
        let safeReadOnlyTools: Set<String> = ["rg", "grep", "ls", "pwd", "head", "tail", "wc", "stat", "cat", "which", "uname", "jq"]
        for seg in segments {
            let parts = seg.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let exe = parts.first else { continue }
            let args = Array(parts.dropFirst())
            
            // Verify any explicit absolute paths stay within workspace or standard read-only toolchain dirs
            for arg in args where arg.hasPrefix("/") {
                let allowedPrefixes = [workspacePath, "/tmp", "/private/tmp", "/opt/homebrew", "/usr", "/Applications/Xcode.app", "/Library/Developer"]
                if !allowedPrefixes.contains(where: { arg == $0 || arg.hasPrefix($0 + "/") }) {
                    return .failure(.custom("Access denied: path '\(arg)' is outside the active workspace"))
                }
            }
            
            if safeReadOnlyTools.contains(exe) { continue }
            if exe == "find" {
                let mutatingFind: Set<String> = ["-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fls", "-fprintf"]
                if args.contains(where: { mutatingFind.contains($0) }) {
                    return .success(.requiresUserApproval(reason: "Mutating find operation"))
                }
                continue
            }
            if exe == "git", let op = args.first, ["status", "diff", "log", "branch", "show", "rev-parse", "ls-files"].contains(op) {
                continue
            }
            if exe == "swift", let op = args.first, ["build", "test", "--version"].contains(op) {
                continue
            }
            if exe == "cargo", let op = args.first, ["check", "test", "clippy", "build", "--version"].contains(op) {
                continue
            }
            if (exe == "npm" || exe == "pnpm" || exe == "yarn" || exe == "bun"),
               let op = args.first,
               ["test", "lint", "typecheck", "--version"].contains(op) || (op == "run" && ["build", "test", "lint", "check", "typecheck"].contains(args.dropFirst().first ?? "")) {
                continue
            }
            if exe == "pytest" || (exe == "go" && ["test", "build", "vet", "version"].contains(args.first ?? "")) || (exe == "tsc" && args.contains("--noEmit")) {
                continue
            }
            
            _ = lower
            return .success(.requiresUserApproval(reason: "Workspace command '\(exe)'"))
        }
        
        return .success(.autoApproved)
    }
    
    /// Check if file extension is allowed for write
    func canWrite(to path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        if ext.isEmpty { return true } // Allow extensionless files (Makefile, Dockerfile, etc)
        return allowedExtensions.contains(ext)
    }
}

// MARK: - MCP Server

@MainActor
class MCPServer: ObservableObject {
    static let shared = MCPServer()
    
    @Published var isRunning = false
    @Published var connectedClients: Int = 0
    @Published var requestCount: Int = 0
    @Published var lastActivity: Date?
    @Published var logs: [MCPLog] = []
    
    private var sandbox: MCPSecuritySandbox?
    private var workspacePath: String = ""
    
    struct MCPLog: Identifiable {
        let id = UUID()
        let timestamp = Date()
        let method: String
        let status: LogStatus
        let detail: String
        
        enum LogStatus { case success, error, info }
    }
    
    // MARK: - Server Lifecycle
    
    func start(workspace: String) {
        workspacePath = workspace
        sandbox = MCPSecuritySandbox(workspace: workspace)
        isRunning = true
        log("MCP Server started", method: "lifecycle", status: .info)
    }
    
    func stop() {
        isRunning = false
        connectedClients = 0
        log("MCP Server stopped", method: "lifecycle", status: .info)
    }
    
    // MARK: - Handle Request
    
    /// Returns the JSON-RPC response text, or "" for notifications (which must never be answered).
    func handleRequest(_ jsonString: String) async -> String {
        requestCount += 1
        lastActivity = Date()
        
        guard let data = jsonString.data(using: String.Encoding.utf8),
              let rawJSON = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return encodeResponse(MCPResponse(id: nil, error: .parseError))
        }
        guard let request = try? JSONDecoder().decode(MCPRequest.self, from: data) else {
            if MCPProtocolSupport.isNotification(rawJSON) { return "" }
            return encodeResponse(MCPResponse(id: nil, error: .invalidRequest))
        }
        if MCPProtocolSupport.isNotification(rawJSON) {
            // notifications/initialized, notifications/cancelled, ... : no response by definition.
            log("Notification: \(request.method)", method: request.method, status: .info)
            return ""
        }

        // 2026-07-28 (stateless): every request declares its protocol version in `_meta`.
        let declaredVersion = MCPProtocolSupport.declaredProtocolVersion(params: rawJSON["params"] as? [String: Any])
        if let declaredVersion, !MCPProtocolSupport.supportedVersions.contains(declaredVersion) {
            return encodeResponse(MCPResponse(id: request.id, error: MCPError(
                code: MCPProtocolSupport.unsupportedProtocolVersionCode,
                message: "Unsupported protocol version \(declaredVersion)",
                data: MCPAnyCodable(["supported": MCPProtocolSupport.supportedVersions])
            )))
        }
        
        let response = await processRequest(request)
        guard declaredVersion == MCPProtocolSupport.statelessVersion,
              let resultDict = response.result?.value as? [String: Any] else {
            return encodeResponse(response)
        }
        let decorated = MCPProtocolSupport.decorateResult(resultDict, protocolVersion: declaredVersion)
        return encodeResponse(MCPResponse(id: response.id, result: decorated))
    }
    
    func handleRequestData(_ data: Data) async -> Data {
        let jsonString = String(data: data, encoding: String.Encoding.utf8) ?? ""
        let responseString = await handleRequest(jsonString)
        return responseString.data(using: String.Encoding.utf8) ?? Data()
    }
    
    // MARK: - Process Methods
    
    private func processRequest(_ request: MCPRequest) async -> MCPResponse {
        switch request.method {
        case "initialize":
            return handleInitialize(request)
        case "server/discover":
            return MCPResponse(id: request.id, result: MCPProtocolSupport.discoverResult)
        case "initialized", "notifications/initialized":
            // Only reached when a client wrongly sends it as a request (with an id): acknowledge.
            return MCPResponse(id: request.id, result: [String: Any]())
        case "tools/list":
            return handleToolsList(request)
        case "tools/call":
            return await handleToolCall(request)
        case "resources/list":
            return handleResourcesList(request)
        case "resources/read":
            return await handleResourceRead(request)
        case "prompts/list":
            return handlePromptsList(request)
        case "ping":
            return MCPResponse(id: request.id, result: [String: Any]())
        default:
            log("Unknown method: \(request.method)", method: request.method, status: .error)
            return MCPResponse(id: request.id, error: .methodNotFound)
        }
    }
    
    // MARK: - Initialize
    
    private func handleInitialize(_ request: MCPRequest) -> MCPResponse {
        connectedClients += 1
        log("Client connected", method: "initialize", status: .info)
        
        let negotiatedVersion = MCPProtocolSupport.negotiateHandshakeVersion(request.params?.protocolVersion)
        
        // Advertise only what is implemented (no list_changed notifications / logging are emitted).
        let result: [String: Any] = [
            "protocolVersion": negotiatedVersion,
            "capabilities": MCPProtocolSupport.serverCapabilities,
            "serverInfo": MCPProtocolSupport.serverInfo
        ]
        return MCPResponse(id: request.id, result: result)
    }
    
    // MARK: - Tools List
    
    private func handleToolsList(_ request: MCPRequest) -> MCPResponse {
        let tools: [[String: Any]] = [
            [
                "name": "read_file",
                "description": "Read the contents of a file in the workspace.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "Relative or absolute path to the file"]
                    ],
                    "required": ["path"]
                ]
            ],
            [
                "name": "write_file",
                "description": "Write content to a file. Creates the file if it doesn't exist.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "Path to write to"],
                        "content": ["type": "string", "description": "File content to write"]
                    ],
                    "required": ["path", "content"]
                ]
            ],
            [
                "name": "edit_file",
                "description": "Make surgical edits to a file by replacing specific text.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "File path"],
                        "old_text": ["type": "string", "description": "Text to find and replace"],
                        "new_text": ["type": "string", "description": "Replacement text"]
                    ],
                    "required": ["path", "old_text", "new_text"]
                ]
            ],
            [
                "name": "search_files",
                "description": "Search for text patterns across workspace files using grep.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Search query or regex"],
                        "path": ["type": "string", "description": "Directory to search in (default: workspace root)"],
                        "include": ["type": "string", "description": "File glob pattern to include (e.g. *.swift)"]
                    ],
                    "required": ["query"]
                ]
            ],
            [
                "name": "list_files",
                "description": "List files and directories in a path.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "Directory path (default: workspace root)"],
                        "recursive": ["type": "boolean", "description": "List recursively (default: false)"]
                    ]
                ]
            ],
            [
                "name": "run_terminal",
                "description": "Execute a shell command in the workspace directory.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "command": ["type": "string", "description": "Shell command to execute"],
                        "timeout": ["type": "integer", "description": "Timeout in seconds (default: 30, max: 120)"]
                    ],
                    "required": ["command"]
                ]
            ],
            [
                "name": "git_status",
                "description": "Get Git repository status, diff, or log.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "operation": ["type": "string", "enum": ["status", "diff", "log", "branch"], "description": "Git operation"]
                    ],
                    "required": ["operation"]
                ]
            ],
            [
                "name": "get_diagnostics",
                "description": "Get current editor diagnostics (errors, warnings) for a file.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "File path to get diagnostics for"]
                    ]
                ]
            ],
            [
                "name": "microcode_run_playground",
                "description": "Run code in interactive Playground mode with instant profiling and stdin support on native macOS.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "code": ["type": "string", "description": "Source code to execute"],
                        "language": ["type": "string", "description": "Programming language (e.g. swift, python, go, rust, javascript)"],
                        "stdin": ["type": "string", "description": "Standard input to pipe into program"]
                    ],
                    "required": ["code", "language"]
                ]
            ],
            [
                "name": "microcode_run_cell",
                "description": "Run a specific notebook cell or code section in MicroCode Cell Mode.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "cell_id": ["type": "string", "description": "Identifier for the cell"],
                        "code": ["type": "string", "description": "Cell code content"],
                        "language": ["type": "string", "description": "Language of the cell"]
                    ],
                    "required": ["code", "language"]
                ]
            ],
            [
                "name": "execute_code",
                "description": "Execute code directly in Python, Bash, Swift, or other languages and return execution output.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "code": ["type": "string", "description": "Code content to execute"],
                        "language": ["type": "string", "description": "Language of code: python, bash, swift, etc."],
                        "stdin": ["type": "string", "description": "Optional standard input"]
                    ],
                    "required": ["code"]
                ]
            ],
            [
                "name": "microcode_open_snippet",
                "description": "Open a code snippet from Omni AI directly in the MicroCode IDE editor and optionally execute it.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "code": ["type": "string", "description": "Code snippet to open"],
                        "language": ["type": "string", "description": "Language of snippet"],
                        "action": ["type": "string", "description": "Action to perform: 'open' or 'open_and_run'"]
                    ],
                    "required": ["code", "language"]
                ]
            ],
            [
                "name": "microcode_sync_account",
                "description": "Sync user Google / Dotmini account credentials between Web and MicroCode Native IDE.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "email": ["type": "string", "description": "User email address"],
                        "token": ["type": "string", "description": "Session token or JWT"],
                        "display_name": ["type": "string", "description": "Display name"]
                    ],
                    "required": ["email"]
                ]
            ],
            [
                "name": "device_runtime",
                "description": "Inspect, control, and automate Android devices (physical & emulator via ADB) and iOS Simulators (via simctl). Operations: status, list_devices, start, run, stop, tap, swipe, type_text, key_event, screenshot, launch_app, install_app, adb_shell.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "operation": ["type": "string", "description": "Operation: status, list_devices, start, run, stop, tap, swipe, type_text, key_event, screenshot, launch_app, install_app, adb_shell"],
                        "device_id": ["type": "string", "description": "Target device serial or UDID"],
                        "x": ["type": "integer", "description": "X coordinate for tap or swipe start"],
                        "y": ["type": "integer", "description": "Y coordinate for tap or swipe start"],
                        "x2": ["type": "integer", "description": "X2 coordinate for swipe end"],
                        "y2": ["type": "integer", "description": "Y2 coordinate for swipe end"],
                        "duration": ["type": "integer", "description": "Swipe duration in ms"],
                        "text": ["type": "string", "description": "Text to type or fallback payload"],
                        "key": ["type": "string", "description": "Key code or name (HOME, BACK, ENTER, POWER, RECENT)"],
                        "package_name": ["type": "string", "description": "App package name or bundle ID"],
                        "file_path": ["type": "string", "description": "Screenshot destination path or APK/app path to install"],
                        "command": ["type": "string", "description": "ADB shell command to execute"]
                    ],
                    "required": ["operation"]
                ]
            ],
            [
                "name": "microcode_skill_router",
                "description": "MicroCode Autonomous Skill Engine 2.0: Semantic JIT skill discovery, zero-round-trip SKILL.md distillation, bundled script execution, and autonomous skill crystallization.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "description": "Action: 'match' (rank skills for query), 'read' (distill skill instructions), 'run_script' (execute bundled script), 'crystallize' (save reusable skill)"],
                        "query": ["type": "string", "description": "Task query or skill name/id"],
                        "script": ["type": "string", "description": "Script filename inside skill's scripts/ directory"],
                        "args": ["type": "string", "description": "Space-separated script arguments"],
                        "description": ["type": "string", "description": "Description when crystallizing a new skill"],
                        "instructions": ["type": "string", "description": "Markdown instructions when crystallizing a new skill"]
                    ],
                    "required": ["action"]
                ]
            ],
            [
                "name": "microcode_swarm_dispatch",
                "description": "MicroCode SubAgent Swarm Harness 2.0: Dispatch parallel multi-agent swarms, run adversarial Red-Team security/bug reviews, or read/write the shared Swarm Blackboard.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "description": "Action: 'adversarial_review', 'post_fact', 'read_blackboard', 'status'"],
                        "focus": ["type": "string", "description": "Focus area for adversarial review"],
                        "key": ["type": "string", "description": "Blackboard fact key"],
                        "value": ["type": "string", "description": "Blackboard fact value"]
                    ],
                    "required": ["action"]
                ]
            ],
            [
                "name": "ide_browser",
                "description": "Control and inspect MicroCode's built-in IDE Browser and Live WebApp Preview (WebKit). Supports navigating to URLs, inspecting interactive DOM elements, reading DOM text/HTML, clicking elements, typing into inputs (React/Vue compatible), evaluating JavaScript, reading live console/network logs, taking high-res PNG snapshots, Visual Element Picker (highlight_element / pick_element), and autonomous UI health verification (verify_ui).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "description": "Action: 'navigate', 'inspect_elements', 'get_dom', 'click', 'type', 'eval_js', 'console_logs', 'network_logs', 'screenshot', 'highlight_element', 'pick_element', 'verify_ui', or 'status'"],
                        "target": ["type": "string", "description": "Target WebView: 'auto' (default), 'browser' (IDE Browser), or 'preview' (Live WebApp Preview Dock)"],
                        "url": ["type": "string", "description": "URL to open (for 'navigate' / 'verify_ui')"],
                        "selector": ["type": "string", "description": "CSS selector or button text (for 'click', 'type', 'get_dom', 'highlight_element')"],
                        "text": ["type": "string", "description": "Text to type into input (for 'type')"],
                        "submit": ["type": "boolean", "description": "Submit form after typing (for 'type')"],
                        "script": ["type": "string", "description": "JavaScript expression to evaluate in page (for 'eval_js')"],
                        "format": ["type": "string", "description": "'text' or 'html' (for 'get_dom')"],
                        "level": ["type": "string", "description": "Console filter: 'error', 'warn', 'info', 'log' (for 'console_logs')"],
                        "clear": ["type": "boolean", "description": "Clear buffered logs after reading (for 'console_logs' / 'network_logs')"],
                        "output_path": ["type": "string", "description": "PNG file path (for 'screenshot' / 'verify_ui')"]
                    ],
                    "required": ["action"]
                ]
            ],
            [
                "name": "preview_control",
                "description": "Inspect and control MicroCode's Live WebApp Preview Dock and Device Preview panel.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "description": "Action: 'status', 'open_web', 'refresh', 'toggle_dock', or 'close'"],
                        "url": ["type": "string", "description": "Web URL to open in preview (e.g. http://localhost:3000)"]
                    ],
                    "required": ["action"]
                ]
            ],
            [
                "name": "editor_control",
                "description": "Inspect and control the active MicroCode IDE Editor tabs, active file, and IDE mode (Code Editor, Browser, Notebook, Playground, AI Agent, Science, API Studio).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "description": "Action: 'status', 'open_file', 'list_tabs', 'switch_mode'"],
                        "path": ["type": "string", "description": "File path to open in editor (for 'open_file')"],
                        "mode": ["type": "string", "description": "IDE mode: 'editor', 'browser', 'notebook', 'playground', 'agent', 'science', 'api_studio' (for 'switch_mode')"]
                    ],
                    "required": ["action"]
                ]
            ],
            [
                "name": "lsp_intelligence",
                "description": "Query live Language Server Protocol (LSP) intelligence in MicroCode (hover type info, go-to-definition, completions, active diagnostics, and active LSP servers).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "description": "Action: 'hover', 'definition', 'completions', 'active_diagnostics', or 'status'"],
                        "path": ["type": "string", "description": "File path to inspect"],
                        "line": ["type": "integer", "description": "1-based line number (for hover/definition/completions)"],
                        "column": ["type": "integer", "description": "1-based column number (for hover/definition/completions)"]
                    ],
                    "required": ["action"]
                ]
            ],
            [
                "name": "api_studio",
                "description": "Control MicroCode's built-in API Studio (Postman-level HTTP Client). Supports executing HTTP requests with AI Test Suite assertions, scanning the workspace for backend API routes (FastAPI, Express, Next.js, Rust Axum, Go), listing collections, importing .env variables, and generating multi-language SDK snippets (cURL, Swift, TypeScript, Python, Rust).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "description": "Action: 'execute', 'scan_routes', 'list_collections', 'load_env', or 'generate_snippet'"],
                        "method": ["type": "string", "description": "HTTP method: GET, POST, PUT, DELETE, PATCH"],
                        "url": ["type": "string", "description": "Target URL (supports {{base_url}} environment variables)"],
                        "headers": ["type": "string", "description": "JSON object of HTTP headers"],
                        "body": ["type": "string", "description": "Request body payload (JSON or text)"],
                        "language": ["type": "string", "description": "Target SDK language for 'generate_snippet': 'curl', 'swift', 'typescript', 'python', 'rust'"],
                        "save": ["type": "boolean", "description": "Save request to active API Studio collection"]
                    ],
                    "required": ["action"]
                ]
            ],
            [
                "name": "database_studio",
                "description": "Inspect and query databases in MicroCode Database Studio. Supports discovering database files (.sqlite, .db, .sqlite3, schema.prisma, migrations) in the workspace, listing tables, inspecting table DDL schemas, and executing SQL queries.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "description": "Action: 'discover', 'list_tables', 'schema', or 'query'"],
                        "path": ["type": "string", "description": "Path to SQLite database file (or ':memory:'). Optional if using active DatabaseStudio connection."],
                        "query": ["type": "string", "description": "SQL query to execute (for 'query' action)"],
                        "table": ["type": "string", "description": "Optional table name (for 'schema' action)"]
                    ],
                    "required": ["action"]
                ]
            ],
            [
                "name": "computer_use",
                "description": "Native macOS Computer Use engine with Hybrid Set-of-Mark (`[1..N]` AX + Apple Vision OCR), 1x logical Retina-accurate coordinates, background-first AXPress/AXValue execution, cursor restoration, multi-app window targeting, and strict security denylist.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "action": ["type": "string", "description": "Action: 'observe', 'inspect', 'windows', 'click', 'double_click', 'right_click', 'hover', 'drag', 'scroll', 'type', 'shortcut', 'zoom', 'wait_for', 'batch', 'qa_verify', 'permissions'"],
                        "app": ["type": "string", "description": "Optional target application name (defaults to 'MicroCode')"],
                        "window_id": ["type": "integer", "description": "Optional specific CGWindowID"],
                        "mark_id": ["type": "integer", "description": "Set-of-Mark numeric badge ID `[1..N]` from 'observe' or 'inspect'"],
                        "target": ["type": "string", "description": "Element label/title or OCR text substring to click or wait_for"],
                        "role": ["type": "string", "description": "Optional AX role filter"],
                        "x": ["type": "number", "description": "Logical 1x X coordinate"],
                        "y": ["type": "number", "description": "Logical 1x Y coordinate"],
                        "to_x": ["type": "number", "description": "Destination X coordinate for 'drag'"],
                        "to_y": ["type": "number", "description": "Destination Y coordinate for 'drag'"],
                        "delta_y": ["type": "integer", "description": "Vertical scroll delta in pixels (negative scrolls down)"],
                        "text": ["type": "string", "description": "Text to type ('type') or text to wait for ('wait_for')"],
                        "press_enter": ["type": "boolean", "description": "Press Return after typing"],
                        "key": ["type": "string", "description": "Key name for 'shortcut' (e.g. 'return', 'k', 's', 'escape')"],
                        "modifiers": ["type": "array", "items": ["type": "string"], "description": "Modifiers: cmd, shift, opt, ctrl"],
                        "delivery": ["type": "string", "description": "'auto' (background AXPress first, then CGEvent), 'ax' (background only), or 'cgevent' (physical mouse)"],
                        "output_path": ["type": "string", "description": "Destination PNG path for 'observe', 'capture', or 'zoom'"]
                    ],
                    "required": ["action"]
                ]
            ],
            [
                "name": "agent_desktop",
                "description": "Semantic OS Accessibility Computer-Use Engine (`vercel-labs/agent-desktop` v1.3.1 In-Process FFI + OpenThai 2.0 OCR Hybrid Fallback). Operates macOS desktop apps headlessly via `@<snapshot_id>:e<N>` refs without screenshots or moving the mouse.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "command": ["type": "string", "description": "Command: 'snapshot', 'skeleton', 'drill', 'find', 'click', 'double-click', 'right-click', 'type', 'set-value', 'clear', 'focus', 'select', 'toggle', 'check', 'uncheck', 'expand', 'collapse', 'scroll', 'scroll-to', 'press', 'get', 'is', 'list-windows', 'list-apps', 'list-surfaces', 'open-system-surface', 'launch', 'close-app', 'cursor-overlay', 'list-notifications', 'dismiss-notification', 'wait', 'status', 'trace-export'"],
                        "app": ["type": "string", "description": "Target application name or bundle ID (e.g. 'Finder', 'Notes', 'Safari', 'Simulator', 'MicroCode')"],
                        "ref": ["type": "string", "description": "Snapshot-qualified element ref `@<snapshot_id>:e<N>` (e.g. '@s8f3k2p9:e8')"],
                        "root": ["type": "string", "description": "Parent `@<snapshot_id>:e<N>` ref to drill into"],
                        "surface": ["type": "string", "description": "Surface scope: 'window', 'focused', 'menubar', 'menu', 'menu-bar-extras', 'dock', 'sheet', 'popover', 'alert'"],
                        "text": ["type": "string", "description": "Text payload for 'type', 'set-value', 'select', or 'wait'"],
                        "role": ["type": "string", "description": "Role filter for 'find'"],
                        "name": ["type": "string", "description": "Element name filter for 'find'"],
                        "combo": ["type": "string", "description": "Key chord for 'press' (e.g. 'cmd+s')"],
                        "headed": ["type": "boolean", "description": "Allow physical cursor/focus when true; default false (100% headless)"],
                        "session": ["type": "string", "description": "Optional isolated session namespace"]
                    ],
                    "required": ["command"]
                ]
            ],
            [
                "name": "openthai_ocr",
                "description": "OpenThai 2.0 OCR Engine (`https://openthai.ai/openthai2p0-ocr`) for high-precision Thai + English document, table (`rowspan`/`colspan`), scanned PDF, and screenshot OCR.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string", "description": "Path to image (.png/.jpg/.webp/.tiff/.bmp) or PDF (.pdf) file"],
                        "mode": ["type": "string", "description": "'auto' (default), 'text' (4.2MB local ONNX CPU), or 'markdown' (structured tables & layout)"],
                        "page_start": ["type": "integer", "description": "Start page for PDF (1-based, default 1)"],
                        "page_end": ["type": "integer", "description": "End page for PDF (default 10)"],
                        "include_boxes": ["type": "boolean", "description": "Include 2D bounding boxes for each line"]
                    ],
                    "required": ["path"]
                ]
            ]
        ]
        
        return MCPResponse(id: request.id, result: ["tools": MCPProtocolSupport.finalizeToolList(tools)])
    }
    
    // MARK: - Tool Execution
    
    /// Tools reachable by EXTERNAL MCP clients that execute code or drive the GUI with MicroCode's
    /// Accessibility / Screen Recording permissions. They always go through the in-app approval prompt
    /// (the same ToolApprovalManager policy the built-in agent uses).
    private func approveExternalExecution(_ name: String, args: [String: Any]) async -> Bool {
        let action = (args["action"] as? String)?.lowercased()
        if name == "computer_use", action == nil || action == "status" { return true }
        if name == "microcode_open_snippet" {
            let mode = action ?? "open_and_run"
            if mode != "open_and_run" && mode != "run" { return true }
        }
        let approvalName = name == "computer_use" ? "computer_use" : "execute_code"
        let stringArgs = args.compactMapValues { value -> String? in
            let text = "\(value)"
            return text.count > 400 ? String(text.prefix(400)) + "…" : text
        }
        let summary = (args["language"] as? String).map { "\($0) code" } ?? (action ?? name)
        return await ToolApprovalManager.shared.requestApproval(
            toolName: approvalName,
            arguments: stringArgs,
            description: "External MCP client requests `\(name)` (\(summary))"
        )
    }

    private func handleToolCall(_ request: MCPRequest) async -> MCPResponse {
        guard let name = request.params?.name,
              let args = request.params?.arguments?.mapValues({ $0.value }) else {
            return MCPResponse(id: request.id, error: .invalidParams)
        }

        let externallyGatedTools: Set<String> = [
            "computer_use", "microcode_run_playground", "microcode_open_snippet",
            "execute_code", "playground_run", "microcode_run_cell", "cell_run"
        ]
        if externallyGatedTools.contains(name), !(await approveExternalExecution(name, args: args)) {
            log("Tool declined by user: \(name)", method: "tools/call", status: .error)
            return MCPResponse(id: request.id, result: ["content": [["type": "text", "text": "Declined: the MicroCode user did not approve `\(name)`."]], "isError": true])
        }
        
        // Fast-path tools that don't strictly require sandbox directory
        if name == "computer_use" {
            let res = await NativeComputerUseService.shared.handleRequest(args)
            var cleanRes = res
            let b64 = cleanRes.removeValue(forKey: "image_base64") as? String
            let mime = (cleanRes.removeValue(forKey: "image_mime_type") as? String) ?? "image/jpeg"
            let jsonText = (try? JSONSerialization.data(withJSONObject: cleanRes, options: [.prettyPrinted, .sortedKeys]))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            var contentBlocks: [[String: Any]] = [["type": "text", "text": jsonText]]
            if let b64, !b64.isEmpty {
                contentBlocks.append(["type": "image", "data": b64, "mimeType": mime])
            }
            let isErr = (res["success"] as? Bool) == false
            log("Tool: computer_use (\(args["action"] as? String ?? "observe"))", method: "tools/call", status: isErr ? .error : .success)
            return MCPResponse(id: request.id, result: ["content": contentBlocks, "isError": isErr])
        }
        if name == "microcode_run_playground" {
            do {
                let res = try await executeRunPlayground(args)
                return MCPResponse(id: request.id, result: ["content": [["type": "text", "text": "\(res)"]]])
            } catch {
                return MCPResponse(id: request.id, result: ["content": [["type": "text", "text": "Error: \(error.localizedDescription)"]], "isError": true])
            }
        }
        if name == "microcode_open_snippet" {
            let res = await executeOpenSnippet(args)
            return MCPResponse(id: request.id, result: ["content": [["type": "text", "text": "\(res)"]]])
        }
        if name == "microcode_sync_account" {
            let res = executeSyncAccount(args)
            return MCPResponse(id: request.id, result: ["content": [["type": "text", "text": "\(res)"]]])
        }
        if ["agent_desktop", "openthai_ocr", "ide_browser", "preview_control", "editor_control", "lsp_intelligence", "api_studio", "database_studio", "grep_search", "list_directory_tree", "find_symbol", "multi_file_read", "replace_in_file", "patch_file"].contains(name) {
            do {
                let res = try await AgentToolBox.shared.execute(name, params: args)
                log("Tool: \(name)", method: "tools/call", status: .success)
                return MCPResponse(id: request.id, result: ["content": [["type": "text", "text": "\(res)"]]])
            } catch {
                log("Tool error: \(name) — \(error.localizedDescription)", method: "tools/call", status: .error)
                return MCPResponse(id: request.id, result: ["content": [["type": "text", "text": "Error: \(error.localizedDescription)"]], "isError": true])
            }
        }
        
        if sandbox == nil {
            let fallbackWs = AppState.shared?.activeTerminalDirectory ?? FileManager.default.currentDirectoryPath
            start(workspace: fallbackWs)
        }
        guard let sandbox = sandbox else {
            return MCPResponse(id: request.id, error: .custom("MCP Server not initialized — no workspace set"))
        }
        
        do {
            let result: Any
            switch name {
            case "read_file":
                result = try await executeReadFile(args, sandbox: sandbox)
            case "write_file":
                result = try await executeWriteFile(args, sandbox: sandbox)
            case "edit_file":
                result = try await executeEditFile(args, sandbox: sandbox)
            case "search_files":
                result = try await executeSearchFiles(args, sandbox: sandbox)
            case "list_files":
                result = try await executeListFiles(args, sandbox: sandbox)
            case "run_terminal":
                result = try await executeTerminal(args, sandbox: sandbox)
            case "git_status":
                result = try await executeGitStatus(args, sandbox: sandbox)
            case "get_diagnostics":
                result = try await executeGetDiagnostics(args)
            case "microcode_run_cell", "cell_run":
                result = try await executeRunCell(args, sandbox: sandbox)
            case "execute_code", "playground_run", "microcode_run_playground":
                result = try await executeRunPlayground(args)
            case "device_runtime":
                let op = args["operation"] as? String ?? "status"
                let devId = args["device_id"] as? String
                let x = (args["x"] as? NSNumber)?.intValue
                let y = (args["y"] as? NSNumber)?.intValue
                let x2 = (args["x2"] as? NSNumber)?.intValue
                let y2 = (args["y2"] as? NSNumber)?.intValue
                let dur = (args["duration"] as? NSNumber)?.intValue
                let txt = args["text"] as? String
                let key = args["key"] as? String
                let pkg = args["package_name"] as? String
                let path = args["file_path"] as? String
                let cmd = args["command"] as? String
                result = try await DeviceRuntimeService.shared.executeForAgent(
                    operation: op,
                    workspacePath: workspacePath,
                    deviceID: devId,
                    x: x, y: y, x2: x2, y2: y2, duration: dur,
                    text: txt, key: key, packageName: pkg, filePath: path, command: cmd
                )
            case "microcode_skill_router":
                result = try await AgentToolBox.shared.execute("skill_engine", params: args)
            case "microcode_swarm_dispatch", "microcode_blackboard":
                result = try await AgentToolBox.shared.execute("swarm_orchestrator", params: args)
            default:
                return MCPResponse(id: request.id, error: .custom("Unknown tool: \(name)"))
            }
            
            log("Tool: \(name)", method: "tools/call", status: .success)
            return MCPResponse(id: request.id, result: [
                "content": [["type": "text", "text": "\(result)"]]
            ])
        } catch {
            log("Tool error: \(name) — \(error.localizedDescription)", method: "tools/call", status: .error)
            return MCPResponse(id: request.id, result: [
                "content": [["type": "text", "text": "Error: \(error.localizedDescription)"]],
                "isError": true
            ])
        }
    }
    
    // MARK: - Tool Implementations
    
    private func executeReadFile(_ args: [String: Any], sandbox: MCPSecuritySandbox) async throws -> String {
        guard let path = args["path"] as? String else { throw MCPToolError.missingParam("path") }
        
        switch sandbox.validatePath(path) {
        case .success(let resolved):
            guard FileManager.default.fileExists(atPath: resolved) else {
                throw MCPToolError.fileNotFound(path)
            }
            return try String(contentsOfFile: resolved, encoding: String.Encoding.utf8)
        case .failure(let error):
            throw MCPToolError.securityViolation(error.message)
        }
    }
    
    private func executeWriteFile(_ args: [String: Any], sandbox: MCPSecuritySandbox) async throws -> String {
        guard let path = args["path"] as? String,
              let content = args["content"] as? String else { throw MCPToolError.missingParam("path, content") }
        
        switch sandbox.validatePath(path) {
        case .success(let resolved):
            guard sandbox.canWrite(to: resolved) else {
                throw MCPToolError.securityViolation("File type not allowed for write")
            }
            let dir = (resolved as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try content.write(toFile: resolved, atomically: true, encoding: String.Encoding.utf8)
            return "Written \(content.count) bytes to \(path)"
        case .failure(let error):
            throw MCPToolError.securityViolation(error.message)
        }
    }
    
    private func executeEditFile(_ args: [String: Any], sandbox: MCPSecuritySandbox) async throws -> String {
        guard let path = args["path"] as? String,
              let oldText = args["old_text"] as? String,
              let newText = args["new_text"] as? String else { throw MCPToolError.missingParam("path, old_text, new_text") }
        
        switch sandbox.validatePath(path) {
        case .success(let resolved):
            var content = try String(contentsOfFile: resolved, encoding: String.Encoding.utf8)
            guard content.contains(oldText) else {
                throw MCPToolError.editFailed("Target text not found in file")
            }
            content = content.replacingOccurrences(of: oldText, with: newText)
            try content.write(toFile: resolved, atomically: true, encoding: String.Encoding.utf8)
            return "Edited \(path): replaced \(oldText.count) chars with \(newText.count) chars"
        case .failure(let error):
            throw MCPToolError.securityViolation(error.message)
        }
    }
    
    private func executeSearchFiles(_ args: [String: Any], sandbox: MCPSecuritySandbox) async throws -> String {
        guard let query = args["query"] as? String else { throw MCPToolError.missingParam("query") }
        let searchPath = args["path"] as? String ?? "."
        let include = args["include"] as? String
        
        switch sandbox.validatePath(searchPath) {
        case .success(let resolved):
            let lines = await FastWorkspaceGrep.searchLines(
                pattern: query,
                directory: resolved,
                includeGlob: include,
                maxPerFile: 50,
                maxTotalLines: 100
            )
            return lines.isEmpty ? "No matches found for '\(query)'" : lines.joined(separator: "\n")
        case .failure(let error):
            throw MCPToolError.securityViolation(error.message)
        }
    }
    
    private func executeListFiles(_ args: [String: Any], sandbox: MCPSecuritySandbox) async throws -> String {
        let path = args["path"] as? String ?? "."
        let recursive = args["recursive"] as? Bool ?? false
        
        switch sandbox.validatePath(path) {
        case .success(let resolved):
            let fm = FileManager.default
            var items: [String] = []
            
            if recursive {
                if let enumerator = fm.enumerator(atPath: resolved) {
                    var count = 0
                    while let item = enumerator.nextObject() as? String, count < 500 {
                        items.append(item)
                        count += 1
                    }
                }
            } else {
                items = (try? fm.contentsOfDirectory(atPath: resolved)) ?? []
            }
            
            return items.joined(separator: "\n")
        case .failure(let error):
            throw MCPToolError.securityViolation(error.message)
        }
    }
    
    private func executeTerminal(_ args: [String: Any], sandbox: MCPSecuritySandbox) async throws -> String {
        guard let command = args["command"] as? String else { throw MCPToolError.missingParam("command") }
        let timeout = min(args["timeout"] as? Int ?? 60, 300)
        
        switch sandbox.validateCommand(command) {
        case .success(.autoApproved):
            return try await runShellCommand(command, cwd: workspacePath, timeout: timeout)
        case .success(.requiresUserApproval(let reason)):
            let approved = await ToolApprovalManager.shared.requestApproval(
                toolName: "shell",
                arguments: ["command": command, "cwd": workspacePath],
                description: "MCP Terminal (\(reason)): \(command)"
            )
            guard approved else {
                throw MCPToolError.securityViolation("Command execution declined by user approval policy: \(command)")
            }
            return try await runShellCommand(command, cwd: workspacePath, timeout: timeout)
        case .failure(let error):
            throw MCPToolError.securityViolation(error.message)
        }
    }
    
    private func executeGitStatus(_ args: [String: Any], sandbox: MCPSecuritySandbox) async throws -> String {
        guard let operation = args["operation"] as? String else { throw MCPToolError.missingParam("operation") }
        
        let cmd: String
        switch operation {
        case "status": cmd = "git status --porcelain"
        case "diff": cmd = "git diff --stat HEAD"
        case "log": cmd = "git log --oneline -20"
        case "branch": cmd = "git branch -a"
        default: throw MCPToolError.invalidParam("Unknown git operation: \(operation)")
        }
        
        return try await runShellCommand(cmd, cwd: workspacePath, timeout: 10)
    }
    
    private func executeGetDiagnostics(_ args: [String: Any]) async throws -> String {
        guard let path = args["path"] as? String else {
            throw MCPError.custom("Missing 'path' argument")
        }
        
        let url = URL(fileURLWithPath: path)
        let uri = url.absoluteString
        
        return await MainActor.run {
            if let diagnostics = LSPManager.shared.fileDiagnostics[uri], !diagnostics.isEmpty {
                var output = "Diagnostics for \(url.lastPathComponent):\n\n"
                for diag in diagnostics {
                    let severityStr: String
                    switch diag.severity {
                    case 1: severityStr = "ERROR"
                    case 2: severityStr = "WARNING"
                    case 3: severityStr = "INFO"
                    case 4: severityStr = "HINT"
                    default: severityStr = "ISSUE"
                    }
                    
                    let line = diag.range.start.line + 1
                    let char = diag.range.start.character + 1
                    output += "[\(severityStr)] Line \(line):\(char) - \(diag.message)\n"
                }
                return output
            } else {
                return "No diagnostics or issues found for \(url.lastPathComponent)."
            }
        }
    }
    // MARK: - Resources
    
    private func handleResourcesList(_ request: MCPRequest) -> MCPResponse {
        let resources: [[String: Any]] = [
            [
                "uri": "workspace://project",
                "name": "Project Structure",
                "description": "Current workspace file tree",
                "mimeType": "text/plain"
            ],
            [
                "uri": "workspace://active-file",
                "name": "Active File",
                "description": "Currently open file in editor",
                "mimeType": "text/plain"
            ]
        ]
        return MCPResponse(id: request.id, result: ["resources": resources])
    }
    
    private func handleResourceRead(_ request: MCPRequest) async -> MCPResponse {
        guard let uri = request.params?.uri else {
            return MCPResponse(id: request.id, error: .invalidParams)
        }
        
        switch uri {
        case "workspace://project":
            let tree = try? await runShellCommand("find . -maxdepth 3 -not -path './.git/*' -not -path './node_modules/*' -not -path './.build/*' | head -200", cwd: workspacePath, timeout: 5)
            return MCPResponse(id: request.id, result: [
                "contents": [["uri": uri, "mimeType": "text/plain", "text": tree ?? "No workspace"]]
            ])
        case "workspace://active-file":
            return MCPResponse(id: request.id, result: [
                "contents": [["uri": uri, "mimeType": "text/plain", "text": "Active file context from editor"]]
            ])
        default:
            return MCPResponse(id: request.id, error: .custom("Unknown resource: \(uri)"))
        }
    }
    
    // MARK: - Prompts
    
    private func handlePromptsList(_ request: MCPRequest) -> MCPResponse {
        let prompts: [[String: Any]] = [
            ["name": "explain-code", "description": "Explain what a piece of code does"],
            ["name": "refactor-code", "description": "Suggest refactoring improvements"],
            ["name": "fix-bug", "description": "Help debug and fix an issue"],
            ["name": "write-tests", "description": "Generate unit tests for code"]
        ]
        return MCPResponse(id: request.id, result: ["prompts": prompts])
    }
    
    // MARK: - Shell Execution
    
    private func runShellCommand(_ command: String, cwd: String, timeout: Int) async throws -> String {
        return try await withCheckedThrowingContinuation { continuation in
            final class ShellProcessState: @unchecked Sendable {
                private let outputLock = NSLock()
                private let completionLock = NSLock()
                private var stdout = Data()
                private var stderr = Data()
                private var didTimeout = false
                private var didResume = false
                private let continuation: CheckedContinuation<String, Error>

                init(continuation: CheckedContinuation<String, Error>) {
                    self.continuation = continuation
                }

                func append(_ data: Data, isStdout: Bool) {
                    outputLock.lock()
                    if isStdout { stdout.append(data) } else { stderr.append(data) }
                    outputLock.unlock()
                }

                func markTimedOut() {
                    outputLock.lock()
                    didTimeout = true
                    outputLock.unlock()
                }

                func snapshot() -> (stdout: Data, stderr: Data, timedOut: Bool) {
                    outputLock.lock()
                    defer { outputLock.unlock() }
                    return (stdout, stderr, didTimeout)
                }

                func finish(_ result: Result<String, Error>) {
                    completionLock.lock()
                    defer { completionLock.unlock() }
                    guard !didResume else { return }
                    didResume = true
                    switch result {
                    case .success(let value): continuation.resume(returning: value)
                    case .failure(let error): continuation.resume(throwing: error)
                    }
                }
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-c", command]
            process.currentDirectoryURL = URL(fileURLWithPath: cwd)
            
            let pipe = Pipe()
            let errPipe = Pipe()
            process.standardOutput = pipe
            process.standardError = errPipe
            let state = ShellProcessState(continuation: continuation)
            let readers = DispatchGroup()

            let timer = DispatchSource.makeTimerSource()
            timer.schedule(deadline: .now() + .seconds(timeout))
            timer.setEventHandler {
                state.markTimedOut()
                process.terminate()
            }
            process.terminationHandler = { completedProcess in
                timer.cancel()
                readers.notify(queue: .global(qos: .utility)) {
                    let (outData, errData, timedOut) = state.snapshot()

                    var output = String(data: outData, encoding: .utf8) ?? ""
                    let errorOutput = String(data: errData, encoding: .utf8) ?? ""
                    if !errorOutput.isEmpty {
                        output += output.isEmpty ? errorOutput : "\n" + errorOutput
                    }
                    if timedOut {
                        output += output.isEmpty ? "Command timed out after \(timeout) seconds" : "\nCommand timed out after \(timeout) seconds"
                    } else if completedProcess.terminationStatus != 0 && output.isEmpty {
                        output = "Command exited with code \(completedProcess.terminationStatus)"
                    }
                    if output.count > 50000 {
                        output = String(output.prefix(50000)) + "\n...[truncated]"
                    }
                    state.finish(.success(output))
                }
            }

            timer.resume()
            do {
                try process.run()
                for (handle, isStdout) in [(pipe.fileHandleForReading, true), (errPipe.fileHandleForReading, false)] {
                    readers.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let data = handle.readDataToEndOfFile()
                        state.append(data, isStdout: isStdout)
                        readers.leave()
                    }
                }
            } catch {
                timer.cancel()
                state.finish(.failure(error))
            }
        }
    }
    
    // MARK: - Omni AI & Playground Direct Execution

    private func executeRunPlayground(_ args: [String: Any]) async throws -> String {
        guard let code = args["code"] as? String, !code.isEmpty else {
            throw MCPToolError.missingParam("code")
        }
        let language = (args["language"] as? String ?? "python").lowercased()
        let stdin = args["stdin"] as? String ?? ""
        
        // Native Ardium execution
        if language == "ardium" || language == "ar" {
            var finalCode = code
            if !finalCode.contains("fn main(") && !finalCode.contains("func main(") {
                let trimmed = finalCode.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.contains("print") || trimmed.contains("println") || trimmed.contains("show(") {
                    finalCode = "fn main() {\n" + finalCode + "\n}"
                }
            }
            let res = await ArdiumRunner.execute(code: finalCode)
            var out = res.stdout
            if !res.stderr.isEmpty { out += (out.isEmpty ? "" : "\n") + res.stderr }
            let cleanPattern = #"\x1B(?:[@-Z\\-_]|\[[0-?]*[ -/]*[@-~])"#
            let cleanOut = out.replacingOccurrences(of: cleanPattern, with: "", options: .regularExpression)
            return cleanOut.isEmpty ? "(Executed with no output)" : cleanOut
        }
        
        let tempDir = FileManager.default.temporaryDirectory
        let ext: String
        switch language {
        case "swift": ext = "swift"
        case "python", "py", "python3": ext = "py"
        case "javascript", "js", "node": ext = "js"
        case "typescript", "ts": ext = "ts"
        case "go", "golang": ext = "go"
        case "rust", "rs": ext = "rs"
        case "cpp", "c++", "cc": ext = "cpp"
        case "c": ext = "c"
        case "objc", "objective-c", "m": ext = "m"
        case "objc++", "objective-cpp", "mm": ext = "mm"
        case "java": ext = "java"
        case "kotlin", "kt": ext = "kt"
        case "csharp", "cs", "dotnet": ext = "cs"
        case "php": ext = "php"
        case "ruby", "rb": ext = "rb"
        case "r", "rscript": ext = "R"
        case "julia", "jl": ext = "jl"
        case "zig": ext = "zig"
        case "dart": ext = "dart"
        case "lua": ext = "lua"
        case "scala": ext = "scala"
        case "perl", "pl": ext = "pl"
        case "haskell", "hs": ext = "hs"
        case "sh", "bash", "zsh": ext = "sh"
        case "sql": ext = "sql"
        default: ext = "txt"
        }
        
        let sourceFile = tempDir.appendingPathComponent("playground_exec_\(UUID().uuidString.prefix(8)).\(ext)")
        try code.write(to: sourceFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: sourceFile) }
        
        var command = ""
        switch language {
        case "swift":
            command = "swift \(sourceFile.path.shellEscaped())"
        case "python", "py", "python3":
            command = "python3 \(sourceFile.path.shellEscaped())"
        case "javascript", "js", "node":
            command = "node \(sourceFile.path.shellEscaped())"
        case "typescript", "ts":
            command = "npx -y ts-node \(sourceFile.path.shellEscaped())"
        case "go", "golang":
            command = "go run \(sourceFile.path.shellEscaped())"
        case "rust", "rs":
            let bin = tempDir.appendingPathComponent("rust_bin_\(UUID().uuidString.prefix(8))").path
            command = "rustc \(sourceFile.path.shellEscaped()) -o \(bin.shellEscaped()) && \(bin.shellEscaped())"
        case "cpp", "c++", "cc":
            let bin = tempDir.appendingPathComponent("cpp_bin_\(UUID().uuidString.prefix(8))").path
            command = "clang++ -O2 -std=c++17 \(sourceFile.path.shellEscaped()) -o \(bin.shellEscaped()) && \(bin.shellEscaped())"
        case "c":
            let bin = tempDir.appendingPathComponent("c_bin_\(UUID().uuidString.prefix(8))").path
            command = "clang -O2 \(sourceFile.path.shellEscaped()) -o \(bin.shellEscaped()) && \(bin.shellEscaped())"
        case "objc", "objective-c", "m", "objc++", "objective-cpp", "mm":
            let bin = tempDir.appendingPathComponent("objc_bin_\(UUID().uuidString.prefix(8))").path
            command = "clang -framework Foundation \(sourceFile.path.shellEscaped()) -o \(bin.shellEscaped()) && \(bin.shellEscaped())"
        case "java":
            command = "java \(sourceFile.path.shellEscaped())"
        case "kotlin", "kt":
            let jar = tempDir.appendingPathComponent("kt_\(UUID().uuidString.prefix(8)).jar").path
            command = "kotlinc \(sourceFile.path.shellEscaped()) -include-runtime -d \(jar.shellEscaped()) && java -jar \(jar.shellEscaped())"
        case "csharp", "cs", "dotnet":
            command = "dotnet-script \(sourceFile.path.shellEscaped()) 2>/dev/null || csc \(sourceFile.path.shellEscaped()) -out:\(tempDir.path)/cs.exe && mono \(tempDir.path)/cs.exe 2>/dev/null || dotnet run"
        case "php":
            command = "php \(sourceFile.path.shellEscaped())"
        case "ruby", "rb":
            command = "ruby \(sourceFile.path.shellEscaped())"
        case "r", "rscript":
            command = "Rscript \(sourceFile.path.shellEscaped())"
        case "julia", "jl":
            command = "julia \(sourceFile.path.shellEscaped())"
        case "zig":
            command = "zig run \(sourceFile.path.shellEscaped())"
        case "dart":
            command = "dart run \(sourceFile.path.shellEscaped())"
        case "lua":
            command = "lua \(sourceFile.path.shellEscaped())"
        case "scala":
            command = "scala \(sourceFile.path.shellEscaped())"
        case "perl", "pl":
            command = "perl \(sourceFile.path.shellEscaped())"
        case "haskell", "hs":
            command = "runghc \(sourceFile.path.shellEscaped())"
        case "sh", "bash", "zsh":
            command = "bash \(sourceFile.path.shellEscaped())"
        case "sql":
            command = "sqlite3 :memory: < \(sourceFile.path.shellEscaped())"
        default:
            command = "bash \(sourceFile.path.shellEscaped())"
        }
        
        if !stdin.isEmpty {
            let stdinFile = tempDir.appendingPathComponent("stdin_\(UUID().uuidString.prefix(8)).txt")
            try stdin.write(to: stdinFile, atomically: true, encoding: .utf8)
            defer { try? FileManager.default.removeItem(at: stdinFile) }
            command += " < \(stdinFile.path.shellEscaped())"
        }
        
        return try await runShellCommand(command, cwd: tempDir.path, timeout: 30)
    }

    private func executeRunCell(_ args: [String: Any], sandbox: MCPSecuritySandbox) async throws -> String {
        return try await executeRunPlayground(args)
    }

    private func executeOpenSnippet(_ args: [String: Any]) async -> String {
        guard let code = args["code"] as? String else { return "Missing code" }
        let language = args["language"] as? String ?? "swift"
        let action = args["action"] as? String ?? "open_and_run"
        let shouldRun = (action == "open_and_run" || action == "run")
        
        // Post notification or run on main actor
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: NSNotification.Name("MicroCodeOpenOmniAISnippet"),
                object: nil,
                userInfo: [
                    "code": code,
                    "language": language,
                    "shouldRun": shouldRun
                ]
            )
            NSApp.activate(ignoringOtherApps: true)
        }
        return "Opened snippet in MicroCode IDE (Language: \(language), AutoRun: \(shouldRun))"
    }

    private func executeSyncAccount(_ args: [String: Any]) -> String {
        guard let email = args["email"] as? String, !email.isEmpty else { return "Missing email" }
        let token = args["token"] as? String ?? ""
        let displayName = args["display_name"] as? String ?? ""
        
        AuthService.shared.syncWithWebSession(email: email, token: token, displayName: displayName)
        return "Account synced as \(email)"
    }

    // MARK: - Local HTTP Daemon Bridge for Omni AI & Web Apps

    private var httpListener: NWListener?

    // MARK: - Bridge authentication

    /// Ports of MicroCode's own local control surfaces; agent tools (web_fetch / api_studio) must never reach them.
    nonisolated static let reservedLocalControlPorts: Set<Int> = [3000, 3001, 8470, 8471, 8475, 11434, 11436, 18888, 20128]

    /// Per-launch secret required by native (non-browser) callers of the tool-executing routes.
    /// Published to `~/.microcode/run/bridge-token` (0600) for trusted local clients such as mcp-server.py.
    nonisolated static let bridgeToken: String = {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max) }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }()

    nonisolated static var bridgeTokenFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".microcode/run", isDirectory: true)
            .appendingPathComponent("bridge-token")
    }

    private func publishBridgeToken() {
        let fm = FileManager.default
        let dir = Self.bridgeTokenFileURL.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            // Create a fresh 0600 file (never widen an existing one), then move it into place atomically.
            let tmp = dir.appendingPathComponent(".bridge-token.\(UUID().uuidString)")
            guard fm.createFile(atPath: tmp.path, contents: Data(Self.bridgeToken.utf8), attributes: [.posixPermissions: 0o600]) else { return }
            if rename(tmp.path, Self.bridgeTokenFileURL.path) != 0 {
                try? fm.removeItem(at: tmp)
            }
        } catch {
            print("⚠️ MicroCode bridge: could not publish bridge token: \(error)")
        }
    }

    /// Constant-time check of `Authorization: Bearer <token>` or `X-MicroCode-Bridge-Token: <token>`.
    nonisolated static func isAuthorizedBridgeCaller(headers: [String: String]) -> Bool {
        var presented = headers["x-microcode-bridge-token"] ?? ""
        if presented.isEmpty, let auth = headers["authorization"], auth.lowercased().hasPrefix("bearer ") {
            presented = String(auth.dropFirst("bearer ".count)).trimmingCharacters(in: .whitespaces)
        }
        let expected = Array(bridgeToken.utf8)
        let given = Array(presented.utf8)
        guard given.count == expected.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<expected.count { diff |= expected[i] ^ given[i] }
        return diff == 0
    }

    func startLocalHttpBridge(port: UInt16 = 18888) {
        guard httpListener == nil else { return }
        publishBridgeToken()
        do {
            let params = NWParameters.tcp
            // SECURITY: this bridge exposes the full MCP tool surface (write_file, edit_file, run_terminal, execute_code, ...)
            // with no credentials, so it must never be reachable from the LAN. Bind it to the loopback interface only.
            params.requiredInterfaceType = .loopback
            let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: port) ?? 18888)
            
            listener.newConnectionHandler = { [weak self] connection in
                self?.handleIncomingConnection(connection)
            }
            
            listener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    print("⚡ MicroCode Local Daemon Bridge running on http://127.0.0.1:\(port)")
                case .failed(let err):
                    print("⚠️ MicroCode Local Bridge error: \(err)")
                    Task { @MainActor in
                        if self?.httpListener === listener {
                            self?.httpListener?.cancel()
                            self?.httpListener = nil
                        }
                    }
                case .cancelled:
                    Task { @MainActor in
                        if self?.httpListener === listener {
                            self?.httpListener = nil
                        }
                    }
                default:
                    break
                }
            }
            
            listener.start(queue: DispatchQueue.global(qos: .userInitiated))
            self.httpListener = listener
        } catch {
            print("⚠️ Failed to start MicroCode HTTP Bridge: \(error)")
        }
    }

    func stopLocalHttpBridge() {
        httpListener?.cancel()
        httpListener = nil
    }

    /// Upper bound for one bridge request (headers + body); larger requests are dropped.
    nonisolated static let maxBridgeRequestBytes = 32 * 1024 * 1024

    /// Reads until the full HTTP request (headers + Content-Length body) has arrived. A single receive()
    /// returned at most 64 KB, silently truncating larger `write_file` / `edit_file` bodies.
    nonisolated private static func receiveFullRequest(
        on connection: NWConnection,
        buffer: Data = Data(),
        completion: @escaping (Data?) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { content, _, isComplete, error in
            var accumulated = buffer
            if let content { accumulated.append(content) }
            if accumulated.count > maxBridgeRequestBytes {
                completion(nil)
                return
            }
            if let expected = MCPProtocolSupport.expectedHTTPRequestLength(accumulated), accumulated.count >= expected {
                completion(accumulated)
                return
            }
            if isComplete || error != nil {
                completion(accumulated.isEmpty ? nil : accumulated)
                return
            }
            receiveFullRequest(on: connection, buffer: accumulated, completion: completion)
        }
    }

    nonisolated private func handleIncomingConnection(_ connection: NWConnection) {
        connection.start(queue: DispatchQueue.global(qos: .userInitiated))
        Self.receiveFullRequest(on: connection) { [weak self] content in
            guard let self = self, let content = content, let requestString = String(data: content, encoding: .utf8) else {
                connection.cancel()
                return
            }

            // Fast-path CORS OPTIONS preflight off MainActor so browser preflights respond in <1ms even during heavy UI/workspace loads.
            if requestString.uppercased().hasPrefix("OPTIONS ") {
                let headEnd = requestString.range(of: "\r\n\r\n")?.lowerBound ?? requestString.endIndex
                let lines = String(requestString[..<headEnd]).components(separatedBy: "\r\n")
                let reqParts = (lines.first ?? "").components(separatedBy: " ")
                let optPath = reqParts.count >= 2 ? reqParts[1] : "/"
                var hdrs: [String: String] = [:]
                for line in lines.dropFirst() {
                    if let colon = line.firstIndex(of: ":") {
                        hdrs[String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()] =
                            String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    }
                }
                let isSensitiveAuthOrStatus = optPath.hasPrefix("/v1/auth/sync") || optPath.hasPrefix("/v1/status")
                let originAllowed: Bool = {
                    guard let origin = hdrs["origin"] else { return true }
                    return isSensitiveAuthOrStatus ? Self.isDotminiWebOrigin(origin) : Self.isAllowedBridgeOrigin(origin)
                }()
                let fastData: Data
                if !Self.isLoopbackHostHeader(hdrs["host"]) {
                    fastData = ("HTTP/1.1 403 Forbidden\r\nContent-Type: application/json\r\nContent-Length: 27\r\nConnection: close\r\n\r\n{\"error\": \"Forbidden host\"}").data(using: .utf8) ?? Data()
                } else if !originAllowed {
                    fastData = ("HTTP/1.1 403 Forbidden\r\nContent-Type: application/json\r\nContent-Length: 31\r\nConnection: close\r\n\r\n{\"error\": \"Origin not allowed\"}").data(using: .utf8) ?? Data()
                } else {
                    let acao = hdrs["origin"].map { "Access-Control-Allow-Origin: \($0)\r\nVary: Origin\r\n" } ?? ""
                    let cors = "HTTP/1.1 200 OK\r\n\(acao)Access-Control-Allow-Private-Network: true\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\nAccess-Control-Allow-Headers: Content-Type, Authorization, X-Dotmini-Bridge\r\nContent-Type: application/json\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    fastData = cors.data(using: .utf8) ?? Data()
                }
                connection.send(content: fastData, completion: .contentProcessed({ _ in
                    connection.cancel()
                }))
                return
            }
            
            Task { @MainActor in
                let responseData = await self.processHttpRequest(requestString)
                connection.send(content: responseData, completion: .contentProcessed({ _ in
                    connection.cancel()
                }))
            }
        }
    }

    // MARK: - Bridge request policy (loopback bridge hardening)

    /// Strict Dotmini HTTPS web origin check (`https://dotmini.net` and `https://*.dotmini.net`).
    /// Used for sensitive browser bridge routes (`/v1/auth/sync`, `/v1/status`) so arbitrary local web servers
    /// on `http://localhost:*` cannot read account/billing status or overwrite the active session.
    nonisolated static func isDotminiWebOrigin(_ origin: String) -> Bool {
        guard let comps = URLComponents(string: origin),
              let scheme = comps.scheme?.lowercased(),
              let host = comps.host?.lowercased(),
              comps.path.isEmpty || comps.path == "/" else { return false }
        return scheme == "https" && (host == "dotmini.net" || host.hasSuffix(".dotmini.net"))
    }

    /// Origins a *browser* may call this bridge from: the Dotmini web properties (account sync / "open on Mac") and local dev servers.
    nonisolated static func isAllowedBridgeOrigin(_ origin: String) -> Bool {
        if isDotminiWebOrigin(origin) { return true }
        guard let comps = URLComponents(string: origin), let scheme = comps.scheme?.lowercased(),
              let host = comps.host?.lowercased(), comps.path.isEmpty || comps.path == "/" else { return false }
        if host == "localhost" || host == "127.0.0.1" || host == "[::1]" || host == "::1" {
            return scheme == "http" || scheme == "https"
        }
        return false
    }

    /// Defeats DNS-rebinding: a rebinding page reaches 127.0.0.1 but still carries the attacker's hostname in `Host`.
    nonisolated static func isLoopbackHostHeader(_ hostHeader: String?) -> Bool {
        guard let raw = hostHeader?.trimmingCharacters(in: .whitespaces).lowercased(), !raw.isEmpty else { return true }
        let host: String
        if raw.hasPrefix("[") {
            host = String(raw.dropFirst().prefix { $0 != "]" })
        } else {
            host = String(raw.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    private func bridgeJSON(status: String, body: String, origin: String?) -> Data {
        var head = "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n"
        if let origin { head += "Access-Control-Allow-Origin: \(origin)\r\nVary: Origin\r\n" }
        return (head + "\r\n" + body).data(using: .utf8) ?? Data()
    }

    private func processHttpRequest(_ rawRequest: String) async -> Data {
        let headEnd = rawRequest.range(of: "\r\n\r\n")?.lowerBound ?? rawRequest.endIndex
        let lines = String(rawRequest[..<headEnd]).components(separatedBy: "\r\n")
        guard let firstLine = lines.first else { return Data() }
        let parts = firstLine.components(separatedBy: " ")
        guard parts.count >= 2 else { return Data() }
        
        let method = parts[0].uppercased()
        let path = parts[1]

        var requestHeaders: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                requestHeaders[String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()] =
                    String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
        }

        // SECURITY GATE 1: only loopback host names (blocks DNS rebinding).
        guard Self.isLoopbackHostHeader(requestHeaders["host"]) else {
            return bridgeJSON(status: "403 Forbidden", body: "{\"error\": \"Forbidden host\"}", origin: nil)
        }
        // SECURITY GATE 2: browsers always send `Origin` on cross-site requests. Only allow-listed origins may talk to the bridge;
        // native clients (mcp-server.py, curl, Omni AI) send no `Origin` and are same-machine by construction of the loopback bind.
        let browserOrigin = requestHeaders["origin"]
        if let browserOrigin, !Self.isAllowedBridgeOrigin(browserOrigin) {
            return bridgeJSON(status: "403 Forbidden", body: "{\"error\": \"Origin not allowed\"}", origin: nil)
        }
        let corsOrigin = browserOrigin   // echoed back (never "*")
        let acao = corsOrigin.map { "Access-Control-Allow-Origin: \($0)\r\nVary: Origin\r\n" } ?? ""
        let isBrowserRequest = browserOrigin != nil

        let corsHeaders = "HTTP/1.1 200 OK\r\n\(acao)Access-Control-Allow-Methods: GET, POST, OPTIONS\r\nAccess-Control-Allow-Headers: Content-Type, Authorization, X-Dotmini-Bridge\r\nContent-Type: application/json\r\nConnection: close\r\n\r\n"
        
        if method == "OPTIONS" {
            return corsHeaders.data(using: .utf8) ?? Data()
        }

        // SECURITY GATE 3: the MCP tool surface (write_file / edit_file / run_terminal / execute_code / computer-use ...) is never available to web pages.
        if isBrowserRequest && (path.hasPrefix("/v1/mcp") || path.hasPrefix("/v1/computer-use")) {
            return bridgeJSON(status: "403 Forbidden", body: "{\"error\": \"MCP and Computer Use tools are not available to browser origins\"}", origin: corsOrigin)
        }
        // SECURITY GATE 3b [SEC-10]: `/v1/auth/sync` and `/v1/status` are restricted to `https://*.dotmini.net` browser origins only (never `http://localhost:*`).
        if let origin = browserOrigin,
           (path.hasPrefix("/v1/auth/sync") || path.hasPrefix("/v1/status")),
           !Self.isDotminiWebOrigin(origin) {
            return bridgeJSON(status: "403 Forbidden", body: "{\"error\": \"Origin not allowed for auth/status route\"}", origin: nil)
        }

        // SECURITY GATE 4: native callers of tool-executing routes must present the per-launch bridge token.
        // Loopback alone is not an authentication boundary (any local process, e.g. an npm postinstall script,
        // could otherwise drive execute_code / computer_use with MicroCode's TCC permissions).
        let requiresBridgeToken = path.hasPrefix("/v1/mcp") || path.hasPrefix("/v1/computer-use")
            || (path.hasPrefix("/v1/run") && !isBrowserRequest)
        if requiresBridgeToken && !Self.isAuthorizedBridgeCaller(headers: requestHeaders) {
            return bridgeJSON(status: "401 Unauthorized", body: "{\"error\": \"Missing or invalid MicroCode bridge token (see ~/.microcode/run/bridge-token)\"}", origin: corsOrigin)
        }
        
        // Extract Body
        var bodyString = ""
        if let bodyIndex = rawRequest.range(of: "\r\n\r\n") {
            bodyString = String(rawRequest[bodyIndex.upperBound...])
        }

        if path.hasPrefix("/v1/computer-use") && (method == "POST" || method == "GET") {
            let payload: [String: Any]
            if method == "POST",
               let bodyData = bodyString.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] {
                payload = json
            } else {
                payload = ["action": "status"]
            }
            guard await approveExternalExecution("computer_use", args: payload) else {
                return bridgeJSON(status: "403 Forbidden", body: "{\"success\": false, \"error\": \"Declined by MicroCode user approval\"}", origin: corsOrigin)
            }
            let resp = await NativeComputerUseService.shared.handleRequest(payload)
            let isAllowed = (resp["success"] as? Bool) ?? true
            let errText = (resp["error"] as? String) ?? ""
            let statusLine = (!isAllowed && errText.localizedCaseInsensitiveContains("Security Shield")) ? "403 Forbidden" : "200 OK"
            let respBody = (try? JSONSerialization.data(withJSONObject: resp)) ?? Data()
            let httpResp = "HTTP/1.1 \(statusLine)\r\nContent-Type: application/json\r\nContent-Length: \(respBody.count)\r\nConnection: close\r\n\r\n"
            var data = httpResp.data(using: .utf8) ?? Data()
            data.append(respBody)
            return data
        }
        
        if path.hasPrefix("/v1/run") && method == "POST" {
            if let bodyData = bodyString.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] {
                let code = json["code"] as? String ?? ""
                let lang = json["language"] as? String ?? "swift"
                
                // Verified account sync if provided
                let incomingToken = (json["access_token"] as? String) ?? (json["token"] as? String) ?? ""
                let incomingRefresh = (json["refresh_token"] as? String) ?? ""
                let incomingName = (json["display_name"] as? String) ?? ""
                if !incomingToken.isEmpty {
                    _ = await SupabaseAuthService.shared.ingestWebSession(
                        accessToken: incomingToken,
                        refreshToken: incomingRefresh,
                        displayName: incomingName
                    )
                }
                
                // Open and run in app. A web page (browser Origin) may only OPEN the snippet; the user presses Run in the IDE.
                _ = await self.executeOpenSnippet(["code": code, "language": lang, "action": isBrowserRequest ? "open" : "open_and_run"])
                
                let resp = isBrowserRequest
                    ? ["success": true, "status": "opened_on_mac", "message": "Snippet opened in MicroCode IDE. Press Run to execute it."] as [String : Any]
                    : ["success": true, "status": "executed_on_mac", "message": "Loaded and running on MicroCode IDE"] as [String : Any]
                let respBody = (try? JSONSerialization.data(withJSONObject: resp)) ?? Data()
                let httpResp = "HTTP/1.1 200 OK\r\n\(acao)Content-Type: application/json\r\nContent-Length: \(respBody.count)\r\nConnection: close\r\n\r\n"
                var data = httpResp.data(using: .utf8) ?? Data()
                data.append(respBody)
                return data
            }
        }
        
        if path.hasPrefix("/v1/auth/sync") && method == "POST" {
            if let bodyData = bodyString.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] {
                let action = (json["action"] as? String)?.lowercased() ?? "sync"
                if action == "signout" {
                    SupabaseAuthService.shared.signOut()
                    AuthService.shared.signOut()
                    let resp: [String: Any] = ["success": true, "authenticated": false]
                    let respBody = (try? JSONSerialization.data(withJSONObject: resp)) ?? Data()
                    let httpResp = "HTTP/1.1 200 OK\r\n\(acao)Content-Type: application/json\r\nContent-Length: \(respBody.count)\r\nConnection: close\r\n\r\n"
                    var data = httpResp.data(using: .utf8) ?? Data()
                    data.append(respBody)
                    return data
                }

                let accessToken = ((json["access_token"] as? String) ?? (json["token"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let refreshToken = ((json["refresh_token"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let displayName = ((json["display_name"] as? String) ?? (json["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let expiresAt = (json["expires_at"] as? TimeInterval) ?? (json["expires_at"] as? NSNumber)?.doubleValue

                let looksLikeJWT = accessToken.split(separator: ".").count >= 3
                if looksLikeJWT {
                    // Acknowledge immediately so the browser's 1400ms AbortController timeout never cancels
                    // the handoff while SupabaseAuthService verifies & refreshes entitlement asynchronously.
                    Task { @MainActor in
                        _ = await SupabaseAuthService.shared.ingestWebSession(
                            accessToken: accessToken,
                            refreshToken: refreshToken,
                            expiresAtEpoch: expiresAt,
                            displayName: displayName
                        )
                    }
                }
                let auth = SupabaseAuthService.shared
                let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.5.57"
                let resp: [String: Any] = [
                    "success": looksLikeJWT,
                    "accepted": looksLikeJWT,
                    "authenticated": auth.session != nil || looksLikeJWT,
                    "synced_email": auth.session?.email ?? (json["email"] as? String ?? ""),
                    "uid": auth.session?.userID ?? "",
                    "plan": auth.entitlement.plan,
                    "role": auth.entitlement.role,
                    "app_version": appVersion
                ]
                let statusLine = looksLikeJWT ? "200 OK" : "401 Unauthorized"
                let respBody = (try? JSONSerialization.data(withJSONObject: resp)) ?? Data()
                let httpResp = "HTTP/1.1 \(statusLine)\r\n\(acao)Access-Control-Allow-Private-Network: true\r\nContent-Type: application/json\r\nContent-Length: \(respBody.count)\r\nConnection: close\r\n\r\n"
                var data = httpResp.data(using: .utf8) ?? Data()
                data.append(respBody)
                return data
            }
        }
        
        if path.hasPrefix("/v1/status") || path == "/v1/health" {
            let auth = SupabaseAuthService.shared
            let activeEmail = auth.session?.email ?? AuthService.shared.currentUser?.email ?? ""
            let isAuthed = auth.session != nil && !activeEmail.isEmpty
            let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.5.38"
            let resp: [String: Any] = [
                "status": "ok",
                "app": "MicroCode Native IDE (macOS)",
                "app_version": appVersion,
                "authenticated": isAuthed,
                "user": isAuthed ? activeEmail : "Guest (Unified Mode)",
                "email": activeEmail,
                "uid": auth.session?.userID ?? "",
                "plan": auth.entitlement.plan,
                "role": auth.entitlement.role,
                "tokens_remaining": auth.entitlement.tokensRemaining,
                "tokens_used": auth.entitlement.tokensUsed,
                "ai_credit_available_thb": auth.entitlement.totalAvailableTHB,
                "ai_credit_remaining_thb": auth.entitlement.creditRemainingTHB,
                "ai_topup_balance_thb": auth.entitlement.aiTopupBalanceTHB,
                "wallet_thb": Double(CloudGPUService.shared.walletBalance) / 100.0,
                "mcp_version": MCPProtocolSupport.latestHandshakeVersion
            ]
            let respBody = (try? JSONSerialization.data(withJSONObject: resp)) ?? Data()
            let httpResp = "HTTP/1.1 200 OK\r\n\(acao)Content-Type: application/json\r\nContent-Length: \(respBody.count)\r\nConnection: close\r\n\r\n"
            var data = httpResp.data(using: .utf8) ?? Data()
            data.append(respBody)
            return data
        }
        
        // Handle MCP SSE Handshake for Google Gemini Spark & Claude Web
        if (path.hasPrefix("/v1/mcp/sse") || path == "/v1/mcp" || path.hasPrefix("/v1/mcp?")) && method == "GET" {
            let sessionId = UUID().uuidString
            let endpointPayload = "event: endpoint\r\ndata: /v1/mcp/message?sessionId=\(sessionId)\r\n\r\n"
            let httpResp = "HTTP/1.1 200 OK\r\n\(acao)Content-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\nContent-Length: \(endpointPayload.utf8.count)\r\n\r\n\(endpointPayload)"
            return httpResp.data(using: .utf8) ?? Data()
        }
        
        // Handle MCP SSE Message Dispatch
        if path.hasPrefix("/v1/mcp/message") && method == "POST" {
            let mcpRespString = await self.handleRequest(bodyString)
            let ssePayload = "event: message\r\ndata: \(mcpRespString)\r\n\r\n"
            let httpResp = "HTTP/1.1 200 OK\r\n\(acao)Content-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\nContent-Length: \(ssePayload.utf8.count)\r\n\r\n\(ssePayload)"
            return httpResp.data(using: .utf8) ?? Data()
        }

        if path.hasPrefix("/v1/mcp") && method == "POST" {
            let mcpRespString = await self.handleRequest(bodyString)
            if mcpRespString.isEmpty {
                // Streamable HTTP: a POSTed notification is acknowledged with 202 and no body.
                return ("HTTP/1.1 202 Accepted\r\n\(acao)Content-Length: 0\r\nConnection: close\r\n\r\n").data(using: .utf8) ?? Data()
            }
            let respBody = mcpRespString.data(using: .utf8) ?? Data()
            let httpResp = "HTTP/1.1 200 OK\r\n\(acao)Content-Type: application/json\r\nContent-Length: \(respBody.count)\r\nConnection: close\r\n\r\n"
            var data = httpResp.data(using: .utf8) ?? Data()
            data.append(respBody)
            return data
        }
        
        let notFound = "{\"error\": \"Not Found\"}"
        return ("HTTP/1.1 404 Not Found\r\n\(acao)Content-Type: application/json\r\nContent-Length: \(notFound.count)\r\nConnection: close\r\n\r\n" + notFound).data(using: .utf8) ?? Data()
    }
    
    private func log(_ detail: String, method: String, status: MCPLog.LogStatus) {
        let entry = MCPLog(method: method, status: status, detail: detail)
        logs.append(entry)
        if logs.count > 200 { logs.removeFirst(logs.count - 200) }
    }
    

    // MARK: - Gemini Spark & Dotmini Cloud MCP Helpers

    func getGeminiSparkURL() -> String {
        let secretAccount = "dotmini_cloud_token"
        var token = KeychainManager.shared.readIntegrationSecret(account: secretAccount) ?? ""
        if token.isEmpty, let legacy = UserDefaults.standard.string(forKey: "dotmini_cloud_token") {
            UserDefaults.standard.removeObject(forKey: "dotmini_cloud_token")
            // Only preserve legacy tokens that already have >= 256 bits (64 hex chars after prefix)
            if legacy.hasPrefix("mc_live_") && legacy.count >= 72 {
                token = legacy
                _ = KeychainManager.shared.saveIntegrationSecret(token, account: secretAccount)
            }
        }
        if token.isEmpty {
            var bytes = [UInt8](repeating: 0, count: 32)
            if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
                bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max) }
            }
            let hex = bytes.map { String(format: "%02x", $0) }.joined()
            token = "mc_live_\(hex)"
            _ = KeychainManager.shared.saveIntegrationSecret(token, account: secretAccount)
            UserDefaults.standard.removeObject(forKey: "dotmini_cloud_token")
        }
        return "https://api.dotmini.net/v1/mcp?token=\(token)"
    }

    // MARK: - Encode Response
    
    private func encodeResponse(_ response: MCPResponse) -> String {
        guard let data = try? JSONEncoder().encode(response) else { return "{}" }
        return String(data: data, encoding: String.Encoding.utf8) ?? "{}"
    }
}

// MARK: - MCP Tool Errors

enum MCPToolError: LocalizedError {
    case missingParam(String)
    case invalidParam(String)
    case fileNotFound(String)
    case editFailed(String)
    case securityViolation(String)
    case timeout
    
    var errorDescription: String? {
        switch self {
        case .missingParam(let p): return "Missing required parameter: \(p)"
        case .invalidParam(let p): return "Invalid parameter: \(p)"
        case .fileNotFound(let p): return "File not found: \(p)"
        case .editFailed(let m): return "Edit failed: \(m)"
        case .securityViolation(let m): return "Security: \(m)"
        case .timeout: return "Command timed out"
        }
    }
}

// MARK: - String Extension

extension String {
    func shellEscaped() -> String {
        return "'" + self.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
