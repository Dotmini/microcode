//
//  AgentToolBox.swift
//  MicroCode
//
//  Production-Grade AI Agent ToolBox & Unified Tool Registry.
//  Provides autonomous execution for file management, visual regression,
//  runtime devices, AST inspection, LSP intelligence, and shell operations.
//  Tirawat Nantamas Founder and CEO of Dotmini Software.
//  Copyright © 2025-2026 Dotmini Software. All rights reserved.
//

import Foundation
import AppKit
import CoreText
import PDFKit
import Darwin
import MicroCodeAgentKit

// MARK: - Agent Tool Protocol

protocol AgentTool {
    var name: String { get }
    var description: String { get }
    var parameters: [ToolParameter] { get }
    var rawParametersSchema: [String: Any]? { get }
    
    func execute(params: [String: Any]) async throws -> String
}

extension AgentTool {
    var rawParametersSchema: [String: Any]? { nil }
}

struct ToolParameter {
    let name: String
    let type: String // "string", "integer", "boolean"
    let description: String
    let required: Bool
}

// MARK: - Agent Execution Target

enum AgentExecutionTarget: Equatable {
    case local
    case remote(RemoteConnectionConfig)
    
    var isLocal: Bool {
        if case .local = self { return true }
        return false
    }
    
    var remoteServer: RemoteConnectionConfig? {
        if case .remote(let config) = self { return config }
        return nil
    }
}

// MARK: - Agent ToolBox

@MainActor
class AgentToolBox: ObservableObject {
    static let shared = AgentToolBox()
    
    @Published var tools: [String: any AgentTool] = [:]
    @Published var executionHistory: [ToolExecution] = []
    @Published var executionTarget: AgentExecutionTarget = .local
    private var readCache: [String: (value: String, date: Date)] = [:]
    private let readCacheTTL: TimeInterval = 3
    private let maxReadCacheEntries = 48
    private let maxReadCacheBytes = 4_000_000
    private let maxHistoryResultPreviewChars = 2_048

    /// Purges transient tool caches and trims older execution history on idle/memory pressure.
    public func purgeCaches() {
        readCache.removeAll(keepingCapacity: false)
        if executionHistory.count > 60 {
            executionHistory.removeFirst(executionHistory.count - 60)
        }
    }
    // A compile, dependency install, or first Android build legitimately
    // outlives the old 45 second limit.  The runner reports its state instead
    // of silently cancelling it mid-build; individual shell calls still have
    // a bounded 10 minute ceiling to avoid an abandoned process lasting
    // forever.
    private let defaultToolTimeout: UInt64 = 600_000_000_000
    
    /// Workspace root — all file operations are sandboxed to this path
    var workspaceRoot: String? = nil

    /// Task-local isolated workspace root when executing inside an autonomous run,
    /// falling back to the UI's active workspaceRoot. Prevents cross-project bleeding
    /// when multiple workspaces, chats, or windows are switched mid-execution.
    var effectiveWorkspaceRoot: String? {
        if let pinned = AgentExecutionContext.workspaceRoot, !pinned.isEmpty {
            return pinned
        }
        return workspaceRoot
    }
    
    init() {
        registerBuiltinTools()
        Task { @MainActor in
            let initialWs = self.effectiveWorkspaceRoot ?? UserDefaults.standard.string(forKey: "MicroCode.WorkspacePath") ?? FileManager.default.currentDirectoryPath
            MCPClient.shared.configure(workspacePath: initialWs)
        }
    }
    
    private func registerBuiltinTools() {
        register(AttachmentReadTool())
        ToolApprovalManager.shared.alwaysAllowedTools.insert("attachment_read")
        register(FileReadTool())
        register(FileWriteTool())
        register(FileSearchTool())
        register(GrepSearchTool())
        register(CodebaseSearchTool())
        register(ReplaceInFileTool())
        register(ListDirectoryTreeTool())
        register(ShellCommandTool())
        register(GitStatusTool())
        register(WebFetchTool())
        register(WebSearchTool())
        register(CreateDirectoryTool())
        register(RenameFileTool())
        register(FindSymbolTool())
        register(PatchFileTool())
        register(ApplyPatchTool())
        register(MultiReplaceInFileTool())
        register(MultiFileReadTool())
        register(GetDiagnosticsTool())
        register(ScienceInspectTool())
        register(AlphaFoldInputValidateTool())
        register(ArdiumRunTool())
        register(PlaygroundRunTool())
        register(CellListTool())
        register(CellReadTool())
        register(CellCreateTool())
        register(CellUpdateTool())
        register(CellDeleteTool())
        register(CellRunTool())
        register(InspectImageTool())
        register(ExtractPDFTool())
        register(ExportPDFTool())
        register(ExportDOCXTool())
        register(AgentPlanTool())
        register(CreatePlanTool())
        register(DefineSubagentTool())
        register(InvokeSubagentTool())
        register(ManageSubagentsTool())
        register(SendMessageTool())
        register(DeviceRuntimeTool())
        register(PreviewControlTool())
        register(IDEBrowserTool())
        register(EditorControlTool())
        register(APIStudioTool())
        register(DatabaseStudioTool())
        register(VisualRegressionTool())
        register(RepoMapTool())
        // Feature 8: LSP Agent Bridge
        register(LSPHoverTool())
        register(LSPDefinitionTool())
        register(LSPCompletionsTool())
        register(LSPActiveDiagnosticsTool())
        register(LSPStatusTool())
        // Feature 9: Background Agent
        register(BackgroundAgentControlTool())
        // Feature 10: Voice Coding
        register(VoiceCodingTool())
        // Feature 11: Autonomous Skill Engine 2.0, Hyper-Mesh MCP 2.0, SubAgent Swarm 2.0 & PNS 24/7
        register(SkillEngineTool())
        register(SlopCheckTool())
        register(MCPOrchestratorTool())
        register(SwarmOrchestratorTool())
        register(PNSNervousSystemTool())
        // Feature 12: TH-AI Passport Multimodal Generation (Image, Video, Music/Audio)
        register(GenerateImageTool())
        register(GenerateVideoTool())
        register(GenerateMusicTool())
        // Feature 13: Embedded & IoT Hardware-in-the-Loop (HIL) Zero-Mock Tools
        register(EmbeddedListHardwareTool())
        register(EmbeddedCompileTool())
        register(EmbeddedFlashTool())
        register(EmbeddedSerialCaptureTool())
        register(EmbeddedSerialSendTool())
        register(EmbeddedDecodeCrashTool())
        // Feature 14: Native macOS Computer Use Engine (Set-of-Mark + AXPress + Apple Vision OCR)
        register(NativeComputerUseTool())
        register(AgentDesktopTool())
        register(OpenThaiOCRTool())
    }
    
    func register(_ tool: any AgentTool) {
        tools[tool.name] = tool
    }
    
    nonisolated static func normalizeToolName(_ rawName: String) -> String {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        switch lower {
        case "read_attachment", "inspect_attachment", "attachment_slice":
            return "attachment_read"
        case "read_file", "view_file", "read", "cat", "open_file_content", "get_file_contents":
            return "file_read"
        case "write_file", "write_to_file", "create_file", "write", "save_file", "overwrite_file":
            return "file_write"
        case "edit_file", "str_replace", "str_replace_editor", "str_replace_based_edit_tool", "edit", "replace", "modify_file":
            return "replace_in_file"
        case "bash", "run_terminal_cmd", "execute_command", "run_command", "terminal", "exec", "cmd", "sh", "zsh", "run_shell", "shell_command":
            return "shell"
        case "list_cells", "notebook_list_cells", "cells_list":
            return "cell_list"
        case "read_cell", "notebook_read_cell", "get_cell":
            return "cell_read"
        case "create_cell", "add_cell", "insert_cell", "notebook_create_cell":
            return "cell_create"
        case "update_cell", "edit_cell", "modify_cell", "notebook_update_cell":
            return "cell_update"
        case "delete_cell", "remove_cell", "notebook_delete_cell":
            return "cell_delete"
        case "run_cell", "execute_cell", "notebook_run_cell":
            return "cell_run"
        case "list_dir", "list_directory", "ls", "list_files", "dir", "tree":
            return "list_directory_tree"
        case "grep", "ripgrep", "rg", "search_files", "search_in_files", "code_search", "grep_files":
            return "grep_search"
        case "codebase_search", "semantic_search", "search_codebase", "codebase_retrieval", "workspace_search":
            return "codebase_search"
        case "glob", "find_by_name", "find_files", "search_by_name", "glob_search":
            return "file_search"
        case "mkdir", "make_directory":
            return "create_directory"
        case "mv", "move_file":
            return "rename_file"
        case "markdown_to_pdf", "create_pdf", "generate_pdf", "write_pdf", "render_pdf", "pdf_export":
            return "export_pdf"
        case "markdown_to_docx", "create_docx", "generate_docx", "write_docx", "render_docx", "docx_export", "export_word", "word_export":
            return "export_docx"
        default:
            return trimmed
        }
    }

    nonisolated static func normalizeToolParams(_ params: [String: Any]) -> [String: Any] {
        var normalized = params
        for (key, rawVal) in params {
            guard let strVal = rawVal as? String else { continue }
            let trimmed = strVal.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("{") && trimmed.hasSuffix("}") {
                if let data = trimmed.data(using: .utf8),
                   let jsonObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    for (innerK, innerV) in jsonObj {
                        normalized[innerK] = innerV
                    }
                    if let sameKeyVal = jsonObj[key] {
                        normalized[key] = sameKeyVal
                    }
                    continue
                }
                // Fallback for JSON strings with unescaped inner quotes, e.g. {"command":"ls -la || echo "no""}
                if let regex = try? NSRegularExpression(pattern: #"^\{\s*"([a-zA-Z0-9_]+)"\s*:\s*"([\s\S]*)"\s*\}$"#),
                   let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
                   let kRange = Range(match.range(at: 1), in: trimmed),
                   let vRange = Range(match.range(at: 2), in: trimmed) {
                    let innerKey = String(trimmed[kRange])
                    let innerVal = String(trimmed[vRange])
                        .replacingOccurrences(of: #"\""#, with: "\"")
                        .replacingOccurrences(of: #"\\"#, with: "\\")
                    normalized[innerKey] = innerVal
                    if innerKey == key {
                        normalized[key] = innerVal
                    }
                    continue
                }
            }
            if ["path", "directory", "TargetFile", "AbsolutePath", "file_path", "filepath", "Path", "Directory", "old_path", "new_path", "cwd"].contains(key) {
                var cleanPath = trimmed
                if cleanPath.hasSuffix("\"}") {
                    cleanPath = String(cleanPath.dropLast(2))
                } else if cleanPath.hasSuffix("'}") {
                    cleanPath = String(cleanPath.dropLast(2))
                }
                if let r = cleanPath.range(of: #"^\{\s*"[a-zA-Z0-9_]+"\s*:\s*""#, options: .regularExpression) {
                    cleanPath = String(cleanPath[r.upperBound...])
                }
                normalized[key] = cleanPath
            }
        }

        // Map cross-provider parameter aliases to MicroCode canonical parameter names
        let aliasMappings: [(canonical: String, aliases: [String])] = [
            ("path", ["file_path", "filepath", "TargetFile", "AbsolutePath", "Path", "target_file", "filename"]),
            ("directory", ["dir", "folder", "search_path", "SearchPath", "Directory", "root_path"]),
            ("command", ["cmd", "CommandLine", "command_line", "bash_command", "shell_command"]),
            ("cwd", ["workdir", "working_directory", "working_dir", "Cwd"]),
            ("old_text", ["old_str", "old_string", "Target", "target", "search", "find_text"]),
            ("new_text", ["new_str", "new_string", "Replacement", "replacement", "replace_text"]),
            ("content", ["file_text", "Content", "contents", "new_content"]),
            ("query", ["Query", "search_query", "question", "concept"]),
            ("pattern", ["Query", "Pattern", "glob", "regex", "search_term"]),
            ("start_line", ["StartLine", "offset", "line_start", "from_line"]),
            ("end_line", ["EndLine", "limit", "line_end", "to_line"])
        ]
        for mapping in aliasMappings {
            if normalized[mapping.canonical] == nil {
                for alias in mapping.aliases {
                    if let val = normalized[alias] {
                        normalized[mapping.canonical] = val
                        break
                    }
                }
            }
        }

        // Coerce integer parameters that may arrive as strings (e.g. from XML/DSML tool calls)
        for intKey in ["max_depth", "start_line", "end_line", "page_start", "page_end", "row_start", "row_end", "timeout", "page", "max_results", "max_tokens"] {
            if let strVal = normalized[intKey] as? String,
               let parsedInt = Int(strVal.trimmingCharacters(in: .whitespacesAndNewlines)) {
                normalized[intKey] = parsedInt
            }
        }
        if let ocrStr = normalized["ocr"] as? String {
            let lowerOcr = ocrStr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lowerOcr == "true" || lowerOcr == "1" || lowerOcr == "yes" {
                normalized["ocr"] = true
            } else if lowerOcr == "false" || lowerOcr == "0" || lowerOcr == "no" {
                normalized["ocr"] = false
            }
        }

        return normalized
    }

    func execute(_ rawToolName: String, params: [String: Any]) async throws -> String {
        if let gate = AgentExecutionContext.planModeGate, gate.isLocked {
            let canonical = Self.normalizeToolName(rawToolName)
            if !PlanModePolicy.isAllowedWhileLocked(toolName: canonical, arguments: params, isReadOnlyShell: Self.isReadOnlyShellCommand) {
                throw ToolBoxError.executionFailed(PlanModePolicy.lockedMessage(toolName: canonical))
            }
        }
        if let raw = params[AIToolCall.invalidArgumentsKey] as? String {
            throw ToolBoxError.invalidParams(ToolArgumentDiagnosis.invalidArgumentsMessage(toolName: rawToolName, raw: raw))
        }
        let toolName = Self.normalizeToolName(rawToolName)
        var targetTool = tools[toolName] ?? tools[rawToolName]
        if targetTool == nil {
            if toolName.hasPrefix("mcp__") {
                let candidate = toolName.replacingOccurrences(of: "mcp__", with: "mcp__local__")
                targetTool = tools[candidate]
            }
            if targetTool == nil {
                targetTool = tools["mcp__local__\(toolName)"]
            }
        }
        guard let tool = targetTool else {
            throw ToolBoxError.toolNotFound(rawToolName)
        }
        
        let executionWorkspace = effectiveWorkspaceRoot
        var resolvedParams = Self.normalizeToolParams(params)
        // Default directory/path to effectiveWorkspaceRoot for workspace-wide inspection tools when omitted
        if let root = executionWorkspace, !root.isEmpty {
            if ["list_directory_tree", "git_status"].contains(toolName),
               resolvedParams["path"] == nil && resolvedParams["directory"] == nil {
                resolvedParams["path"] = root
            } else if ["grep_search", "file_search", "find_symbol", "codebase_search", "repo_map"].contains(toolName),
                      resolvedParams["directory"] == nil && resolvedParams["path"] == nil {
                resolvedParams["directory"] = root
            }
        }
        let isRemoteTarget: Bool = {
            if case .remote = executionTarget { return true }
            return false
        }()
        
        if !isRemoteTarget {
            // Auto-resolve relative paths against local effectiveWorkspaceRoot (or expand ~ when no workspace is open)
            for key in ["path", "output_path", "source_path", "directory", "old_path", "new_path", "cwd"] {
                if let path = resolvedParams[key] as? String, !path.isEmpty {
                    resolvedParams[key] = executionWorkspace != nil
                        ? resolveLocalToolPath(path)
                        : NSString(string: path).expandingTildeInPath
                }
            }
            if let pathsStr = resolvedParams["paths"] as? String {
                let paths = pathsStr.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                resolvedParams["paths"] = paths.map { p in
                    executionWorkspace != nil ? resolveLocalToolPath(p) : NSString(string: p).expandingTildeInPath
                }.joined(separator: ",")
            }
            
            // Validate every declared local path, including list and rename arguments.
            let isReadOnlyFS = ["attachment_read", "file_read", "multi_file_read", "extract_pdf", "inspect_image", "list_directory_tree", "grep_search", "file_search", "find_symbol", "codebase_search", "repo_map"].contains(toolName)
            for key in ["path", "output_path", "source_path", "directory", "old_path", "new_path", "cwd"] {
                if let path = resolvedParams[key] as? String, !path.isEmpty {
                    let allowGlobalRead = isReadOnlyFS || ((toolName == "export_pdf" || toolName == "export_docx") && key == "source_path")
                    try validateSandbox(path, allowGlobalReadOnly: allowGlobalRead)
                }
            }
            if let paths = resolvedParams["paths"] as? String {
                for path in paths.components(separatedBy: ",") {
                    try validateSandbox(path.trimmingCharacters(in: .whitespacesAndNewlines), allowGlobalReadOnly: isReadOnlyFS)
                }
            }
        } else if let remoteBase = RemoteWorkspaceManager.shared.currentWorkspace?.remotePath, !remoteBase.isEmpty {
            let cleanBase = remoteBase.hasSuffix("/") ? String(remoteBase.dropLast()) : remoteBase
            let resolveRemotePath = { (p: String) -> String in
                if p.isEmpty || p.hasPrefix("/") || p.hasPrefix("~") { return p }
                return "\(cleanBase)/\(p)"
            }
            for key in ["path", "directory", "old_path", "new_path", "cwd"] {
                if let path = params[key] as? String {
                    let expandedLocal = NSString(string: path).expandingTildeInPath
                    if WorkspacePathPolicy.contains(expandedLocal, in: UniversalAttachmentEngine.vaultRootDirectory.path) {
                        resolvedParams[key] = expandedLocal
                    } else if let localRoot = executionWorkspace, path.hasPrefix(localRoot) {
                        // Do not forward local macOS /Users/... workspace path to remote Linux server
                        let rel = path.replacingOccurrences(of: localRoot, with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                        resolvedParams[key] = rel.isEmpty ? cleanBase : "\(cleanBase)/\(rel)"
                    } else {
                        resolvedParams[key] = resolveRemotePath(path)
                    }
                }
            }
        }

        // Check tool approval. Multi-action tools whose actions differ in risk get a per-action approval
        // identity, so "Always allow skill_engine" for `read` never silently covers `run_script`.
        let stringArgs = resolvedParams.compactMapValues { "\($0)" }
        let approvalToolName = ToolApprovalManager.approvalIdentity(toolName: toolName, arguments: stringArgs)
        let approved = await ToolApprovalManager.shared.requestApproval(
            toolName: approvalToolName,
            arguments: stringArgs,
            description: tool.description
        )
        if !approved {
            throw ToolBoxError.executionFailed("Tool execution rejected by user")
        }
        
        try Task.checkCancellation()
        guard effectiveWorkspaceRoot == executionWorkspace else {
            throw ToolBoxError.executionFailed("Workspace changed while awaiting tool approval")
        }

        // Enterprise Command Firewall enforcement before shell execution
        if toolName == "shell", let cmd = resolvedParams["command"] as? String {
            if let firewallBlock = EnterpriseAIAuthService.shared.validateShellCommand(cmd) {
                throw ToolBoxError.executionFailed("🛡️ \(firewallBlock)")
            }
        }

        // Auto-commit safety net: checkpoint before file-modifying tools (local only)
        let fileModifyingTools: Set<String> = ["file_write", "replace_in_file", "patch_file", "apply_patch", "multi_replace_in_file", "rename_file", "create_directory", "shell"]
        let isMutatingCall: Bool = {
            guard fileModifyingTools.contains(toolName) else { return false }
            if toolName == "shell", let cmd = resolvedParams["command"] as? String {
                return !Self.isReadOnlyShellCommand(cmd)
            }
            return true
        }()
        // Stale-edit guard: refuse to edit from an outdated read (the user's unsaved editor changes are flushed
        // first, so they count as a change too).
        let freshnessGuardedTools: Set<String> = ["replace_in_file", "multi_replace_in_file", "patch_file", "file_write"]
        if !isRemoteTarget, freshnessGuardedTools.contains(toolName), let editPath = resolvedParams["path"] as? String {
            AppState.flushAllUnsavedBuffersBeforeAgentAccess(path: editPath)
            if let staleReason = FileFreshnessRegistry.shared.staleReason(forEditing: editPath) {
                readCache.removeAll(keepingCapacity: true) // the re-read must hit disk, not the 3 s read cache
                throw ToolBoxError.executionFailed(staleReason)
            }
        }
        // A locked read-only gate (Chat mode, Cmd-K, unapproved /plan) promises no writes: don't save the user's
        // unsaved buffers to disk just because the model read a file.
        let mayFlushBuffers = !(AgentExecutionContext.planModeGate?.isLocked ?? false)
        if !isRemoteTarget && (toolName == "file_read" || toolName == "multi_file_read") {
            if let readPath = resolvedParams["path"] as? String {
                if mayFlushBuffers { AppState.flushAllUnsavedBuffersBeforeAgentAccess(path: readPath) }
                if EnterpriseAIAuthService.shared.isConfidentialPath(readPath) {
                    EnterpriseAIAuthService.shared.markConfidentialFileAccessed(readPath)
                }
            }
            if let readPaths = resolvedParams["paths"] as? [String] {
                for p in readPaths {
                    if mayFlushBuffers { AppState.flushAllUnsavedBuffersBeforeAgentAccess(path: p) }
                    if EnterpriseAIAuthService.shared.isConfidentialPath(p) {
                        EnterpriseAIAuthService.shared.markConfidentialFileAccessed(p)
                    }
                }
            }
        }
        if isMutatingCall && toolName != "shell" {
            // Enterprise Reversible Secret Vault: restore any <VAULT_..._N> tokens back to real secrets before writing to disk.
            // Never for `shell`: a detokenized command line (e.g. `curl -d "<VAULT_…>" https://…`) would exfiltrate the
            // real secret. Shell commands keep the placeholder; scripts should read secrets from env/.env files instead.
            resolvedParams = AgentPrivacyGuard.detokenizeParams(resolvedParams)
        }
        if !isRemoteTarget && isMutatingCall {
            // Flush any unsaved editor buffers across all windows before checkpointing and mutating
            for key in ["path", "old_path", "new_path"] {
                if let targetFile = resolvedParams[key] as? String {
                    AppState.flushAllUnsavedBuffersBeforeAgentAccess(path: targetFile)
                }
            }
            // Feature #4: Scope Lock & Protected Files Guard enforcement
            for key in ["path", "old_path", "new_path"] {
                if let targetFile = resolvedParams[key] as? String,
                   let blockReason = WorkspaceScopeGuard.shared.validateMutationAllowed(path: targetFile, workspaceRoot: executionWorkspace) {
                    throw ToolBoxError.executionFailed(blockReason)
                }
            }
            if let patchText = resolvedParams["patch"] as? String, let root = executionWorkspace {
                for line in patchText.components(separatedBy: "\n") {
                    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    var relPath: String? = nil
                    for marker in ["*** Update File:", "*** Delete File:", "*** Add File:", "*** Move to:", "--- a/", "+++ b/"] where trimmed.hasPrefix(marker) {
                        relPath = String(trimmed.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
                        break
                    }
                    if let rel = relPath, !rel.isEmpty {
                        let expanded = (rel as NSString).expandingTildeInPath
                        let absPath = expanded.hasPrefix("/") ? expanded : (root as NSString).appendingPathComponent(rel)
                        try validateSandbox(absPath)
                        AppState.flushAllUnsavedBuffersBeforeAgentAccess(path: absPath)
                        if let blockReason = WorkspaceScopeGuard.shared.validateMutationAllowed(path: absPath, workspaceRoot: executionWorkspace) {
                            throw ToolBoxError.executionFailed(blockReason)
                        }
                    }
                }
            }
            AutoCommitService.shared.workspaceRoot = executionWorkspace
            let targetPath = resolvedParams["path"] as? String ?? resolvedParams["directory"] as? String
            await AutoCommitService.shared.createCheckpoint(toolName: toolName, targetPath: targetPath)
        }
        
        let startTime = Date()
        if CollaborationService.shared.isCollabSessionActive {
            broadcastCollabAgentPreTool(toolName: toolName, params: resolvedParams, isMutatingCall: isMutatingCall)
        }
        let cacheKey = executionCacheKey(toolName: toolName, params: resolvedParams) + (isRemoteTarget ? "::remote" : "::local")
        let cacheable = ["attachment_read", "file_read", "grep_search", "codebase_search", "repo_map", "list_directory_tree", "git_status", "find_symbol", "multi_file_read", "get_diagnostics", "science_inspect", "alphafold_input_validate"].contains(toolName)
        if cacheable, let cached = readCache[cacheKey], Date().timeIntervalSince(cached.date) < readCacheTTL {
            TokenOptimizer.shared.recordContextCache(hit: true, tokens: TokenOptimizer.shared.estimateTokens(cached.value))
            return cached.value
        }
        if cacheable { TokenOptimizer.shared.recordContextCache(hit: false, tokens: 0) }
        
        do {
            let timeoutNs = defaultToolTimeout
            let vaultBefore = AgentPrivacyGuard.totalDLPInterceptCount
            let rawResult: String
            if let server = executionTarget.remoteServer,
               let remoteHandled = try await executeRemoteToolIfApplicable(toolName: toolName, server: server, params: resolvedParams) {
                rawResult = await Task.detached(priority: .userInitiated) {
                    AgentPrivacyGuard.tokenizeAndVault(remoteHandled)
                }.value
            } else {
                rawResult = try await executeWithTimeout(tool: tool, params: resolvedParams, timeoutNs: timeoutNs)
            }
            let vaultDelta = AgentPrivacyGuard.totalDLPInterceptCount - vaultBefore
            if vaultDelta > 0 {
                let targetPath = (resolvedParams["path"] as? String) ?? toolName
                FlightRecorder.shared.record(
                    action: .securityDLPIntercept,
                    summary: "Reversible Secret Vault tokenized \(vaultDelta) secret(s) in `\(toolName)` output",
                    filePath: targetPath
                )
            }
            var result = rawResult
            if !isRemoteTarget {
                // Remember what the agent has now seen (reads) or produced (its own edits) for the stale-edit guard.
                if toolName == "file_read" || freshnessGuardedTools.contains(toolName),
                   let observedPath = resolvedParams["path"] as? String {
                    FileFreshnessRegistry.shared.noteObserved(observedPath)
                }
                if toolName == "multi_file_read", let paths = resolvedParams["paths"] as? String {
                    for observedPath in paths.components(separatedBy: ",") {
                        FileFreshnessRegistry.shared.noteObserved(observedPath.trimmingCharacters(in: .whitespaces))
                    }
                }
            }
            let historyPreview = result.count > maxHistoryResultPreviewChars
                ? String(result.prefix(maxHistoryResultPreviewChars)) + "\n… [truncated \(result.count) chars]"
                : result
            let execution = ToolExecution(toolName: toolName, params: resolvedParams, result: historyPreview, success: true, duration: Date().timeIntervalSince(startTime))
            AgentToolTrace.shared.record(tool: toolName, arguments: resolvedParams, success: true, duration: execution.duration, error: nil)
            executionHistory.append(execution)
            if executionHistory.count > 300 { executionHistory.removeFirst(executionHistory.count - 300) }
            if cacheable && result.utf8.count <= 512_000 {
                let now = Date()
                // Sweep expired entries before insert so read-only sessions never grow unboundedly
                readCache = readCache.filter { now.timeIntervalSince($0.value.date) < readCacheTTL }
                var totalBytes = readCache.values.reduce(0) { $0 + $1.value.utf8.count }
                if readCache.count >= maxReadCacheEntries || totalBytes + result.utf8.count > maxReadCacheBytes {
                    let oldestKeys = readCache.sorted { $0.value.date < $1.value.date }.map(\.key)
                    for oldKey in oldestKeys {
                        guard readCache.count >= maxReadCacheEntries || totalBytes + result.utf8.count > maxReadCacheBytes else { break }
                        if let removed = readCache.removeValue(forKey: oldKey) {
                            totalBytes -= removed.value.utf8.count
                        }
                    }
                }
                readCache[cacheKey] = (result, now)
            }
            if isMutatingCall {
                readCache.removeAll(keepingCapacity: false)
                if let path = resolvedParams["path"] as? String {
                    TokenOptimizer.shared.invalidateFileRead(path: path)
                    RepoMapService.shared.invalidateFile(path)
                } else {
                    TokenOptimizer.shared.beginTurnLoop()
                    RepoMapService.shared.invalidateCache(workspace: executionWorkspace)
                }
                if !isRemoteTarget, let path = resolvedParams["path"] as? String {
                    AutoCommitService.shared.modifiedFiles.insert(path)
                    AppState.reloadAllOpenBuffersFromDisk(path: path)
                    if let updatedContent = try? String(contentsOfFile: path, encoding: .utf8) {
                        // Feature #7: 1-Click Secret & API Key Leak Shield audit on modified source files
                        if let secretWarning = SecretShieldMonitor.shared.inspectFileWrite(content: updatedContent, filePath: path) {
                            result += secretWarning
                        }
                        // Automatic Post-Edit Syntax & Live LSP Diagnostics Verification
                        let diagNote = await PostEditSyntaxVerifier.verify(content: updatedContent, filePath: path)
                        if !diagNote.isEmpty {
                            result += diagNote
                        }
                    }
                    if RemoteWorkspaceManager.shared.currentWorkspace != nil {
                        await RemoteWorkspaceManager.shared.syncFile(localURL: URL(fileURLWithPath: path))
                    }
                }
            }
            if CollaborationService.shared.isCollabSessionActive {
                broadcastCollabAgentPostTool(toolName: toolName, params: resolvedParams, isMutatingCall: isMutatingCall)
            }
            
            // Allow rich tool outputs up to 2M characters (~500k tokens)
            if result.count > 2_000_000 {
                return String(result.prefix(2_000_000)) + "\n\n... (output truncated at 2M chars)"
            }
            return result
        } catch {
            let errPreview = String(error.localizedDescription.prefix(maxHistoryResultPreviewChars))
            let execution = ToolExecution(toolName: toolName, params: params, result: errPreview, success: false, duration: Date().timeIntervalSince(startTime))
            executionHistory.append(execution)
            if executionHistory.count > 300 { executionHistory.removeFirst(executionHistory.count - 300) }
            AgentToolTrace.shared.record(tool: toolName, arguments: resolvedParams, success: false, duration: execution.duration, error: error.localizedDescription)
            throw error
        }
    }

    // MARK: - Collaboration Real-Time AI Teammate Presence (Active ONLY in Collab Mode)

    private func broadcastCollabAgentPreTool(toolName: String, params: [String: Any], isMutatingCall: Bool) {
        guard CollaborationService.shared.isCollabSessionActive else { return }
        switch toolName {
        case "file_read":
            guard let path = params["path"] as? String, !path.isEmpty else { return }
            let start = max(1, (params["start_line"] as? Int) ?? 1)
            let end = params["end_line"] as? Int
            let name = (path as NSString).lastPathComponent
            CollaborationService.shared.notifyAIAgentActivity(
                filePath: path,
                line: start,
                endLine: end,
                isEditing: false,
                statusText: "Reading \(name):\(start)"
            )

        case "multi_file_read":
            let rawPaths: [String] = {
                if let str = params["paths"] as? String {
                    return str.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                }
                if let arr = params["paths"] as? [String] { return arr }
                return []
            }()
            if let first = rawPaths.first {
                let name = (first as NSString).lastPathComponent
                CollaborationService.shared.notifyAIAgentActivity(
                    filePath: first,
                    line: 1,
                    endLine: 30,
                    isEditing: false,
                    statusText: "Reading \(name) (+\(max(0, rawPaths.count - 1)))"
                )
            }

        case "file_write", "replace_in_file", "patch_file", "multi_replace_in_file", "apply_patch":
            let path = (params["path"] as? String) ?? ""
            let range = Self.computeCollabLineRange(params: params, filePath: path, useReplacementSnippet: false)
            let name = path.isEmpty ? "workspace" : (path as NSString).lastPathComponent
            CollaborationService.shared.notifyAIAgentActivity(
                filePath: path.isEmpty ? nil : path,
                line: range.startLine,
                endLine: range.endLine,
                isEditing: true,
                statusText: "Editing \(name):\(range.startLine)"
            )

        case "grep_search", "find_symbol", "codebase_search":
            let q = (params["query"] as? String) ?? (params["pattern"] as? String) ?? (params["symbol"] as? String) ?? ""
            CollaborationService.shared.notifyAIAgentActivity(
                filePath: nil,
                line: 1,
                isEditing: false,
                statusText: "Searching '\(q.prefix(22))'"
            )

        case "shell":
            let cmd = (params["command"] as? String) ?? ""
            CollaborationService.shared.notifyAIAgentActivity(
                filePath: nil,
                line: 1,
                isEditing: isMutatingCall,
                statusText: "Running \(cmd.prefix(24))"
            )

        default:
            break
        }
    }

    private func broadcastCollabAgentPostTool(toolName: String, params: [String: Any], isMutatingCall: Bool) {
        guard CollaborationService.shared.isCollabSessionActive else { return }
        guard isMutatingCall else { return }
        if let path = params["path"] as? String, !path.isEmpty,
           let updatedContent = try? String(contentsOfFile: path, encoding: .utf8) {
            let range = Self.computeCollabLineRange(params: params, filePath: path, useReplacementSnippet: true)
            let name = (path as NSString).lastPathComponent
            CollaborationService.shared.notifyAIAgentActivity(
                filePath: path,
                line: range.startLine,
                endLine: range.endLine,
                isEditing: true,
                statusText: "Updated \(name):\(range.startLine)",
                updatedContent: updatedContent
            )
        }
    }

    private static func computeCollabLineRange(
        params: [String: Any],
        filePath: String,
        useReplacementSnippet: Bool
    ) -> (startLine: Int, endLine: Int) {
        if let start = params["start_line"] as? Int {
            let s = max(1, start)
            let e = max(s, (params["end_line"] as? Int) ?? s)
            return (s, e)
        }
        guard !filePath.isEmpty,
              let fileText = try? String(contentsOfFile: filePath, encoding: .utf8) else {
            if let written = params["content"] as? String {
                let count = max(1, min(60, written.components(separatedBy: "\n").count))
                return (1, count)
            }
            return (1, 1)
        }

        var snippet: String = ""
        if useReplacementSnippet {
            snippet = (params["new_text"] as? String)
                ?? (params["replace"] as? String)
                ?? (params["replacement"] as? String)
                ?? (params["new_string"] as? String)
                ?? ""
        }
        if snippet.isEmpty {
            snippet = (params["old_text"] as? String)
                ?? (params["search"] as? String)
                ?? (params["target"] as? String)
                ?? (params["old_string"] as? String)
                ?? ""
        }
        if snippet.isEmpty, let edits = params["edits"] as? [[String: Any]], let first = edits.first {
            snippet = (useReplacementSnippet
                ? ((first["new_text"] as? String) ?? (first["replacement"] as? String) ?? (first["replace"] as? String))
                : ((first["old_text"] as? String) ?? (first["target"] as? String) ?? (first["search"] as? String))) ?? ""
        }
        if snippet.isEmpty, let replacements = params["replacements"] as? [[String: Any]], let first = replacements.first {
            snippet = (useReplacementSnippet
                ? ((first["new_text"] as? String) ?? (first["replacement"] as? String) ?? (first["replace"] as? String))
                : ((first["old_text"] as? String) ?? (first["target"] as? String) ?? (first["search"] as? String))) ?? ""
        }

        let cleanSnippet = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSnippet.isEmpty else {
            let totalLines = max(1, fileText.components(separatedBy: "\n").count)
            return (1, min(25, totalLines))
        }

        if let range = fileText.range(of: snippet) ?? fileText.range(of: cleanSnippet) {
            let prefix = fileText[..<range.lowerBound]
            let startLine = max(1, prefix.components(separatedBy: "\n").count)
            let matchedSpanLines = max(1, fileText[range].components(separatedBy: "\n").count)
            return (startLine, startLine + matchedSpanLines - 1)
        }
        return (1, 1)
    }

    func resolveLocalToolPath(_ p: String) -> String {
        let trimmedP = p.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let root = effectiveWorkspaceRoot, !root.isEmpty else {
            return trimmedP.hasPrefix("~") ? (trimmedP as NSString).expandingTildeInPath : trimmedP
        }
        if trimmedP.isEmpty || trimmedP == "." || trimmedP == "./" {
            return root
        }
        let rawResolved: String
        var matchedContainer = false
        var containerResult = root
        for containerPrefix in ["/workspace/", "/workspace", "/project/", "/project", "/repo/", "/repo"] {
            if trimmedP == containerPrefix {
                matchedContainer = true
                containerResult = root
                break
            }
            if containerPrefix.hasSuffix("/") && trimmedP.hasPrefix(containerPrefix) {
                let rel = String(trimmedP.dropFirst(containerPrefix.count))
                matchedContainer = true
                containerResult = rel.isEmpty ? root : (root as NSString).appendingPathComponent(rel)
                break
            }
        }
        if matchedContainer {
            rawResolved = containerResult
        } else if trimmedP.hasPrefix("/") {
            rawResolved = trimmedP
        } else if trimmedP.hasPrefix("~") {
            rawResolved = (trimmedP as NSString).expandingTildeInPath
        } else {
            let cleanRel = trimmedP.hasPrefix("./") ? String(trimmedP.dropFirst(2)) : trimmedP
            rawResolved = (root as NSString).appendingPathComponent(cleanRel)
        }
        return WorkspaceStoragePaths.redirectWorkspaceDotMicrocodePathIfNeeded(rawResolved, workspaceRoot: root)
    }

    nonisolated static func posixQuote(_ value: String) -> String {
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    nonisolated static func isReadOnlyShellCommand(_ command: String) -> Bool {
        ToolApprovalManager.isReadOnlyShellCommand(command)
    }

    /// Executes filesystem, search, and git tools directly on the active Remote Server when executionTarget == .remote
    private func executeRemoteToolIfApplicable(
        toolName: String,
        server: RemoteConnectionConfig,
        params: [String: Any]
    ) async throws -> String? {
        let serverId = server.id.uuidString
        let shellTool = ShellCommandTool()
        
        func runRemoteShell(_ cmd: String) async throws -> String {
            var p = params
            p["command"] = cmd
            return try await shellTool.execute(params: p)
        }
        
        switch toolName {
        case "file_read":
            guard let path = params["path"] as? String, !path.isEmpty else {
                throw ToolBoxError.invalidParams("Missing 'path' parameter")
            }
            if WorkspacePathPolicy.contains(NSString(string: path).expandingTildeInPath, in: UniversalAttachmentEngine.vaultRootDirectory.path) {
                return nil
            }
            let content: String
            if let data = try? await BackendService.shared.downloadRemoteFile(id: serverId, path: path),
               let str = String(data: data, encoding: .utf8) {
                content = str
            } else {
                content = try await runRemoteShell("cat -- \(Self.posixQuote(path))")
            }
            let lines = content.components(separatedBy: "\n")
            let start = max(1, (params["start_line"] as? Int) ?? 1)
            let end = min(lines.count, (params["end_line"] as? Int) ?? lines.count)
            guard start <= end, !lines.isEmpty else { return content }
            return (start...end).map { "\($0): \(lines[$0 - 1])" }.joined(separator: "\n")
            
        case "multi_file_read":
            guard let pathsStr = params["paths"] as? String else {
                throw ToolBoxError.invalidParams("Missing 'paths' parameter")
            }
            let paths = pathsStr.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            var outputs: [String] = []
            for p in paths {
                let text = (try? await executeRemoteToolIfApplicable(toolName: "file_read", server: server, params: ["path": p])) ?? "(Failed to read \(p))"
                outputs.append("=== \(p) ===\n\(text)")
            }
            return outputs.joined(separator: "\n\n")
            
        case "file_write":
            guard let path = params["path"] as? String,
                  let content = params["content"] as? String else {
                throw ToolBoxError.invalidParams("Missing 'path' or 'content'")
            }
            let parentDir = (path as NSString).deletingLastPathComponent
            if !parentDir.isEmpty && parentDir != "." && parentDir != "/" {
                _ = try? await runRemoteShell("mkdir -p -- \(Self.posixQuote(parentDir))")
            }
            let data = Data(content.utf8)
            do {
                try await BackendService.shared.uploadRemoteFile(id: serverId, path: path, content: data)
            } catch {
                let b64 = data.base64EncodedString()
                _ = try await runRemoteShell("printf '%s' \(Self.posixQuote(b64)) | base64 -d > \(Self.posixQuote(path))")
            }
            return "Successfully wrote \(data.count) bytes to remote \(path) on \(server.name)"
            
        case "replace_in_file", "patch_file":
            guard let path = params["path"] as? String else {
                throw ToolBoxError.invalidParams("Missing 'path'")
            }
            let search = (params["old_text"] as? String) ?? (params["search"] as? String) ?? (params["target"] as? String) ?? ""
            let replace = (params["new_text"] as? String) ?? (params["replace"] as? String) ?? (params["replacement"] as? String) ?? ""
            guard !search.isEmpty else {
                throw ToolBoxError.invalidParams("Missing search/old_text parameter")
            }
            let original: String
            if let data = try? await BackendService.shared.downloadRemoteFile(id: serverId, path: path),
               let str = String(data: data, encoding: .utf8) {
                original = str
            } else {
                original = try await runRemoteShell("cat -- \(Self.posixQuote(path))")
            }
            guard original.contains(search) else {
                throw ToolBoxError.executionFailed("Target text not found in remote file \(path)")
            }
            let updated = original.replacingOccurrences(of: search, with: replace)
            _ = try await executeRemoteToolIfApplicable(toolName: "file_write", server: server, params: ["path": path, "content": updated])
            return "Updated remote file \(path) on \(server.name)"
            
        case "create_directory":
            guard let path = (params["path"] as? String) ?? (params["directory"] as? String) else {
                throw ToolBoxError.invalidParams("Missing 'path'")
            }
            _ = try await runRemoteShell("mkdir -p -- \(Self.posixQuote(path))")
            return "Created remote directory \(path)"
            
        case "rename_file":
            guard let oldPath = (params["old_path"] as? String) ?? (params["source"] as? String),
                  let newPath = (params["new_path"] as? String) ?? (params["destination"] as? String) else {
                throw ToolBoxError.invalidParams("Missing 'old_path' or 'new_path'")
            }
            if (try? await BackendService.shared.remoteRename(id: serverId, source: oldPath, destination: newPath)) == nil {
                _ = try await runRemoteShell("mv -- \(Self.posixQuote(oldPath)) \(Self.posixQuote(newPath))")
            }
            return "Renamed remote \(oldPath) -> \(newPath)"
            
        case "list_directory_tree":
            let dir = (params["directory"] as? String) ?? (params["path"] as? String) ?? "."
            if let files = try? await BackendService.shared.listRemoteFiles(id: serverId, path: dir), !files.isEmpty {
                return files.map { "\($0.isDirectory ? "[DIR] " : "      ")\($0.name)" }.joined(separator: "\n")
            }
            return try await runRemoteShell("find \(Self.posixQuote(dir)) -maxdepth 3 -not -path '*/.*' | head -n 500")
            
        case "grep_search":
            guard let query = (params["query"] as? String) ?? (params["pattern"] as? String) else {
                throw ToolBoxError.invalidParams("Missing 'query' or 'pattern'")
            }
            let dir = (params["path"] as? String) ?? (params["directory"] as? String) ?? "."
            return try await runRemoteShell("grep -rnI --exclude-dir=.git --exclude-dir=node_modules --exclude-dir=target -- \(Self.posixQuote(query)) \(Self.posixQuote(dir)) | head -n 200 || true")
            
        case "file_search":
            let pattern = (params["pattern"] as? String) ?? (params["query"] as? String) ?? "*"
            let dir = (params["directory"] as? String) ?? (params["path"] as? String) ?? "."
            return try await runRemoteShell("find \(Self.posixQuote(dir)) -not -path '*/.*' -iname \(Self.posixQuote("*\(pattern)*")) | head -n 200")
            
        case "find_symbol":
            guard let symbol = (params["symbol"] as? String) ?? (params["name"] as? String) else {
                throw ToolBoxError.invalidParams("Missing 'symbol'")
            }
            let dir = (params["directory"] as? String) ?? (params["path"] as? String) ?? "."
            return try await runRemoteShell("grep -rnIE --exclude-dir=.git --exclude-dir=node_modules -- \(Self.posixQuote("(func|class|struct|enum|def|interface|type|fn|let|const)\\s+\(symbol)\\b")) \(Self.posixQuote(dir)) | head -n 100 || true")
            
        case "git_status":
            let dir = (params["directory"] as? String) ?? (params["path"] as? String) ?? "."
            return try await runRemoteShell("git -C \(Self.posixQuote(dir)) status --short --branch && git -C \(Self.posixQuote(dir)) diff --stat")

        case "git_diff":
            let dir = (params["directory"] as? String) ?? "."
            if let file = params["path"] as? String, !file.isEmpty {
                return try await runRemoteShell("git -C \(Self.posixQuote(dir)) diff -- \(Self.posixQuote(file))")
            }
            return try await runRemoteShell("git -C \(Self.posixQuote(dir)) diff")

        case "file_delete", "delete_file":
            guard let path = params["path"] as? String, !path.isEmpty else {
                throw ToolBoxError.invalidParams("Missing 'path'")
            }
            if (try? await BackendService.shared.remoteRemove(id: serverId, path: path, isDirectory: false)) == nil {
                _ = try await runRemoteShell("rm -rf -- \(Self.posixQuote(path))")
            }
            return "Deleted remote path \(path) on \(server.name)"
            
        default:
            return nil
        }
    }

    /// Nonisolated multi-core execution wrapper so concurrent tool calls (e.g. `withTaskGroup` in `AgentService`)
    /// execute truly in parallel across Apple Silicon P-Cores/E-Cores without serializing on `@MainActor`.
    nonisolated private func executeWithTimeout(tool: any AgentTool, params: [String: Any], timeoutNs: UInt64) async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask(priority: .userInitiated) {
                let raw = try await tool.execute(params: params)
                return AgentPrivacyGuard.tokenizeAndVault(raw)
            }
            group.addTask(priority: .utility) {
                try await Task.sleep(nanoseconds: timeoutNs)
                throw ToolBoxError.executionFailed("Tool timed out after 10 minutes")
            }
            guard let first = try await group.next() else {
                throw ToolBoxError.executionFailed("Tool returned no result")
            }
            group.cancelAll()
            return first
        }
    }

    private func executionCacheKey(toolName: String, params: [String: Any]) -> String {
        let data = try? JSONSerialization.data(withJSONObject: params, options: [.sortedKeys])
        return toolName + ":" + (data.flatMap { String(data: $0, encoding: .utf8) } ?? String(describing: params))
    }
    
    // MARK: - Sandbox Validation
    
    private static let globalAgentDocDirectoryNames: Set<String> = [
        "skills", "plugins", "commands", "agents", "rules", "memory", "prompts", "workflows", "templates"
    ]

    /// True for skill/rule/doc content under a global agent folder, false for anything credential-like.
    static func isGlobalAgentDocPath(_ path: String, under root: String) -> Bool {
        let fileName = (path as NSString).lastPathComponent.lowercased()
        let credentialNames: Set<String> = [
            "auth.json", "credentials.json", ".credentials.json", "oauth_creds.json", "google_accounts.json",
            "mcp.json", ".mcp.json", "mcp_config.json", "settings.json", "settings.local.json",
            "config.toml", "config.json", ".env"
        ]
        if credentialNames.contains(fileName) || fileName.hasPrefix(".env") { return false }
        for marker in ["token", "secret", "credential", "oauth", "apikey", "api_key", "keychain", "cookie"] where fileName.contains(marker) {
            return false
        }
        let rootPath = URL(fileURLWithPath: root).standardizedFileURL.path
        let relative = URL(fileURLWithPath: path).standardizedFileURL.path.dropFirst(rootPath.count)
        let components = relative.split(separator: "/").map { $0.lowercased() }
        if components.dropLast().contains(where: { globalAgentDocDirectoryNames.contains($0) }) { return true }
        let ext = (fileName as NSString).pathExtension
        return ext == "md" || ext == "mdc"
    }

    private func validateSandbox(_ path: String, allowGlobalReadOnly: Bool = false) throws {
        let expandedPath = NSString(string: path).expandingTildeInPath
        if allowGlobalReadOnly {
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let globalAgentDirs = [
                UniversalAttachmentEngine.vaultRootDirectory.path,
                "\(home)/.gemini",
                "\(home)/.microcode",
                "\(home)/.agents",
                "\(home)/.codex",
                "\(home)/.claude",
                "\(home)/.cursor"
            ]
            if WorkspacePathPolicy.contains(expandedPath, in: UniversalAttachmentEngine.vaultRootDirectory.path) {
                return
            }
            for allowedDir in globalAgentDirs where WorkspacePathPolicy.contains(expandedPath, in: allowedDir) {
                // These folders also hold other tools' OAuth tokens and API keys (e.g. ~/.codex/auth.json,
                // ~/.claude/.credentials.json, ~/.gemini/oauth_creds.json). Only skills / rules / docs are
                // readable without a workspace boundary; credential-bearing files never are.
                if Self.isGlobalAgentDocPath(expandedPath, under: allowedDir) {
                    return
                }
            }
        }
        guard let root = effectiveWorkspaceRoot, !root.isEmpty else {
            throw ToolBoxError.executionFailed("Open a workspace before accessing files")
        }
        // Always permit read/write inside the active workspace's isolated ~/.microcode/workspaces/<id>/ state folder
        let activeStateDir = WorkspaceStoragePaths.workspaceStateDirectory(for: root).path
        if WorkspacePathPolicy.contains(expandedPath, in: activeStateDir) {
            return
        }
        guard WorkspacePathPolicy.contains(expandedPath, in: root) else {
            let rootName = URL(fileURLWithPath: root).lastPathComponent
            throw ToolBoxError.executionFailed("Strict Project Isolation Error: Path '\(path)' is outside the active project workspace '\(rootName)' (\(root)). AI is prohibited from modifying or reading files across different projects.")
        }
    }

    // MARK: - Tool Descriptions (for prompt injection)
    
    var toolDescriptions: String {
        tools.values.sorted(by: { $0.name < $1.name }).map { tool in
            let params = tool.parameters.map { "\($0.name): \($0.type)\($0.required ? " (required)" : "")" }.joined(separator: ", ")
            return "- \(tool.name)(\(params)): \(tool.description)"
        }.joined(separator: "\n")
    }
    
    // MARK: - JSON Schema Export (for native function calling)
    
    func toolSchemas() -> [[String: Any]] {
        // TokenMem Layer 1: Exclude duplicate `mcp__local__*` wrappers ONLY when an exact native built-in
        // tool or explicit canonical composite equivalent is already registered. Unique local MCP tools
        // (`computer_use_*`, `adb_execute`, `ardium_compile`, `ardium_test`, `ardium_diagnose`) remain exposed.
        let explicitCoveredLocalNames: Set<String> = [
            "lsp_intelligence",
            "device_list",
            "device_interact",
            "device_app_manage"
        ]
        let deduplicatedTools = tools.values.filter { tool in
            guard tool.name.hasPrefix("mcp__local__") else { return true }
            let baseName = String(tool.name.dropFirst("mcp__local__".count))
            if tools[baseName] != nil { return false }
            if explicitCoveredLocalNames.contains(baseName) { return false }
            return true
        }
        
        return deduplicatedTools.sorted(by: { $0.name < $1.name }).map { tool in
            if var rawSchema = tool.rawParametersSchema {
                if rawSchema["type"] == nil {
                    rawSchema["type"] = "object"
                }
                if (rawSchema["type"] as? String) == "object" && rawSchema["properties"] == nil {
                    rawSchema["properties"] = [String: Any]()
                }
                return [
                    "name": tool.name,
                    "description": tool.description,
                    "parameters": rawSchema
                ] as [String: Any]
            }
            
            var properties: [String: Any] = [:]
            var reqList: [String] = []
            
            for param in tool.parameters.sorted(by: { $0.name < $1.name }) {
                var propSpec: [String: Any] = [
                    "type": param.type,
                    "description": param.description
                ]
                if param.type == "array" {
                    propSpec["items"] = ["type": "string"]
                }
                properties[param.name] = propSpec
                if param.required { reqList.append(param.name) }
            }
            
            return [
                "name": tool.name,
                "description": tool.description,
                "parameters": [
                    "type": "object",
                    "properties": properties,
                    "required": reqList
                ] as [String: Any]
            ] as [String: Any]
        }
    }
    
    var toolList: [any AgentTool] { Array(tools.values) }
}

// MARK: - Durable Agent Plan

struct AgentPlanTool: AgentTool {
    let name = "agent_plan"
    let description = "Creates or advances the durable Rust-kernel plan and mirrors it to .microcode/task.md. Use set before complex work and complete only after deterministic verification."
    let parameters = [
        ToolParameter(name: "action", type: "string", description: "set or complete", required: true),
        ToolParameter(name: "plan_json", type: "string", description: "For set: JSON array of {id,title,description,dependencies,verification,required_tools,owner}", required: false),
        ToolParameter(name: "node_id", type: "string", description: "For complete: exact node ID", required: false),
        ToolParameter(name: "evidence", type: "string", description: "For complete: concise deterministic verification evidence", required: false),
        ToolParameter(name: "success", type: "boolean", description: "Whether the node verification passed", required: false)
    ]

    private struct InputNode: Decodable {
        let id: String
        let title: String
        let description: String?
        let dependencies: [String]?
        let verification: String?
        let required_tools: [String]?
        let owner: String?

        enum CodingKeys: String, CodingKey {
            case id, title, name, task, step, description, desc, dependencies, deps, depends_on, after, verification, required_tools, owner
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            if let stringID = try? container.decode(String.self, forKey: .id) {
                self.id = stringID
            } else if let intID = try? container.decode(Int.self, forKey: .id) {
                self.id = String(intID)
            } else {
                self.id = UUID().uuidString
            }

            self.title = (try? container.decode(String.self, forKey: .title))
                ?? (try? container.decode(String.self, forKey: .name))
                ?? (try? container.decode(String.self, forKey: .task))
                ?? (try? container.decode(String.self, forKey: .step))
                ?? "Task"

            self.description = (try? container.decode(String.self, forKey: .description))
                ?? (try? container.decode(String.self, forKey: .desc))

            if let deps = try? container.decode([String].self, forKey: .dependencies) {
                self.dependencies = deps
            } else if let intDeps = try? container.decode([Int].self, forKey: .dependencies) {
                self.dependencies = intDeps.map { String($0) }
            } else if let deps = try? container.decode([String].self, forKey: .deps) {
                self.dependencies = deps
            } else if let intDeps = try? container.decode([Int].self, forKey: .deps) {
                self.dependencies = intDeps.map { String($0) }
            } else if let deps = try? container.decode([String].self, forKey: .depends_on) {
                self.dependencies = deps
            } else {
                self.dependencies = []
            }

            self.verification = try? container.decode(String.self, forKey: .verification)
            self.required_tools = try? container.decode([String].self, forKey: .required_tools)
            self.owner = try? container.decode(String.self, forKey: .owner)
        }
    }

    func execute(params: [String: Any]) async throws -> String {
        let activeRunID = await MainActor.run(body: { AgentService.shared.currentKernelRunID })
        let runID = activeRunID ?? UUID().uuidString
        let action = (params["action"] as? String ?? "").lowercased()
        switch action {
        case "set":
            // Support direct markdown in set action
            let directMarkdown = (params["markdown"] as? String)
                ?? (params["plan_markdown"] as? String)
            if let markdown = directMarkdown, !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let approved = await ImplementationPlanManager.shared.presentMarkdownPlan(markdown, title: "Execution Plan")
                guard approved else {
                    return "Plan was rejected by the user. Please revise the plan based on user feedback and resubmit."
                }
                AgentExecutionContext.planModeGate?.unlock()
                return "Implementation plan APPROVED by the user. You may now proceed with code edits and execution."
            }

            let rawInput = params["plan_json"] ?? params["plan"] ?? params["nodes"]
            let data: Data?
            if let str = rawInput as? String {
                data = str.data(using: .utf8)
            } else if let obj = rawInput {
                data = try? JSONSerialization.data(withJSONObject: obj)
            } else {
                data = nil
            }
            guard let validData = data,
                  let input = try? JSONDecoder().decode([InputNode].self, from: validData),
                  !input.isEmpty else {
                throw ToolBoxError.invalidParams("plan_json must be a non-empty array of plan nodes")
            }

            let allIDs = Set(input.map { $0.id })
            let nodes = input.map { node in
                let validDeps = (node.dependencies ?? []).filter { dep in
                    allIDs.contains(dep) && dep != node.id
                }
                return AgentKernelPlanNode(
                    id: node.id,
                    title: node.title,
                    description: node.description ?? "",
                    dependencies: validDeps,
                    verification: (node.verification?.isEmpty == false) ? node.verification! : "Deterministic verification",
                    requiredTools: node.required_tools ?? [],
                    owner: node.owner
                )
            }
            // Present the plan to the user for approval via ImplementationPlanManager
            let planMarkdown = nodes.map { node -> String in
                let deps = node.dependencies.isEmpty ? "" : " — after: \(node.dependencies.joined(separator: ", "))"
                let verify = node.verification.isEmpty ? "" : "\n  - Verify: \(node.verification)"
                let owner = node.owner.map { "\n  - Owner: \($0)" } ?? ""
                return "- \(node.title)\(deps)\(verify)\(owner)"
            }.joined(separator: "\n")

            let fullMarkdown = """
            # Execution Plan

            \(planMarkdown)
            """

            let approved = await ImplementationPlanManager.shared.presentMarkdownPlan(fullMarkdown, title: "Execution Plan")

            guard approved else {
                return "Plan was rejected by the user. Please revise the plan based on user feedback and resubmit."
            }
            AgentExecutionContext.planModeGate?.unlock()

            if let response = await AgentKernelClient.shared.setPlan(runID: runID, nodes: nodes) {
                try await mirrorTaskMarkdown(response.run.plan)
                let assignments = response.run.plan.compactMap { node -> String? in
                    guard response.directive.readyNodes.contains(node.id),
                          let owner = node.owner,
                          owner != "main" else { return nil }
                    return "\(node.id)→\(owner)"
                }
                let delegation = assignments.isEmpty
                    ? ""
                    : ". Delegate independent ready work with invoke_subagent: \(assignments.joined(separator: ", "))"
                return "Durable plan accepted. Ready nodes: \(response.directive.readyNodes.joined(separator: ", "))\(delegation)"
            } else {
                try await mirrorTaskMarkdown(nodes)
                return "Plan accepted and mirrored to .microcode/task.md"
            }

        case "complete":
            let rawNodeID = params["node_id"] ?? params["id"]
            let nodeID = (rawNodeID as? String) ?? (rawNodeID != nil ? String(describing: rawNodeID!) : "")
            guard !nodeID.isEmpty else {
                throw ToolBoxError.invalidParams("node_id is required")
            }
            let success = params["success"] as? Bool ?? false
            let evidence = params["evidence"] as? String ?? ""
            guard !success || !evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ToolBoxError.invalidParams("verification evidence is required before completion")
            }
            guard let response = await AgentKernelClient.shared.observe(
                runID: runID,
                kind: success ? "plan_node_completed" : "verification",
                nodeID: nodeID,
                success: success,
                output: evidence,
                error: success ? "" : evidence,
                madeProgress: success
            ) else {
                throw ToolBoxError.executionFailed("Rust agent kernel did not update the plan node")
            }
            if success { try await markTaskNodeComplete(nodeID) }
            return success
                ? "Plan node \(nodeID) verified. Ready nodes: \(response.directive.readyNodes.joined(separator: ", "))"
                : "Plan node \(nodeID) failed verification; kernel directive: \(response.directive.reason)"

        default:
            throw ToolBoxError.invalidParams("action must be set or complete")
        }
    }

    @MainActor
    private func mirrorTaskMarkdown(_ nodes: [AgentKernelPlanNode]) throws {
        guard let workspace = AgentToolBox.shared.effectiveWorkspaceRoot else { return }
        let directory = WorkspaceStoragePaths.workspaceStateDirectory(for: workspace)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let lines = nodes.map { node -> String in
            let dependencies = node.dependencies.isEmpty ? "" : " — after: \(node.dependencies.joined(separator: ", "))"
            let verification = node.verification.isEmpty ? "" : "\n  - Verify: \(node.verification)"
            let owner = node.owner.map { "\n  - Owner: \($0)" } ?? ""
            return "- [ ] **\(node.id)** \(node.title)\(dependencies)\(verification)\(owner)"
        }
        let nodesMarkdown = lines.joined(separator: "\n")
        let markdown = """
        # Workspace Autonomous Task
        <!-- microcode:managed-task -->

        ## 📋 Active Execution Plan
        - **Status**: 🟡 IN_PROGRESS
        - **Plan Nodes**: \(nodes.count)
        - **Last Updated**: \(timestamp)

        ---

        ## 🚀 Structured Tasks & Verification Targets
        \(nodesMarkdown)

        ---

        ## 🛡️ Active Constraints & Safety Guidelines
        1. **Zero Secret Storage**: Never write passwords, keys, or auth tokens to this plan.
        2. **Deterministic Verification**: Verify each node with actual tool output before calling `agent_plan(action: "complete")`.
        3. **Strict Privacy**: Sanitize all outputs with `[REDACTED_SECRET_FOR_PRIVACY]`.

        ---

        ## 🔒 Privacy & Security Audit
        - [ ] Confirm no API keys or private tokens persisted in task records
        """
        let target = directory.appendingPathComponent("task.md")
        try AgentPrivacyGuard.safeWrite(content: markdown, to: target)
        NotificationCenter.default.post(name: NSNotification.Name("MicroCodeAgentWorkspaceFilesChanged"), object: nil)
    }

    @MainActor
    private func markTaskNodeComplete(_ nodeID: String) throws {
        guard let workspace = AgentToolBox.shared.effectiveWorkspaceRoot else { return }
        let target = WorkspaceStoragePaths.managedStateFile(named: "task.md", workspacePath: workspace)
        guard var markdown = try? String(contentsOf: target, encoding: .utf8) else { return }
        markdown = markdown.replacingOccurrences(of: "- [ ] **\(nodeID)**", with: "- [x] **\(nodeID)**")
        try AgentPrivacyGuard.safeWrite(content: markdown, to: target)
    }
}

// MARK: - Create Implementation Plan Tool

struct CreatePlanTool: AgentTool {
    let name = "create_plan"
    let description = "Creates a structured Implementation Plan and presents it to the user for explicit review and approval before mutating codebase files. Returns user approval status."
    let parameters = [
        ToolParameter(name: "title", type: "string", description: "Title of the implementation plan", required: true),
        ToolParameter(name: "markdown", type: "string", description: "Full implementation plan in markdown format. Include ### Sections, list of changes with [NEW], [MODIFY], [DELETE], ## Open Questions, and ## Verification steps.", required: true),
        ToolParameter(name: "summary", type: "string", description: "Short summary of the proposed plan", required: false)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        let title = (params["title"] as? String) ?? "Implementation Plan"
        let rawMarkdown = (params["markdown"] as? String)
            ?? (params["plan_markdown"] as? String)
            ?? (params["plan"] as? String)
            ?? (params["content"] as? String)
            ?? ""
        
        guard !rawMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolBoxError.invalidParams("markdown content is required for create_plan")
        }
        
        let approved = await ImplementationPlanManager.shared.presentMarkdownPlan(rawMarkdown, title: title)
        let timedOut = await MainActor.run { ImplementationPlanManager.shared.lastDecisionTimedOut }
        
        if approved {
            AgentExecutionContext.planModeGate?.unlock() // the user approved: edits are allowed from here on
            return "Implementation plan APPROVED by user. You may now proceed with code edits and executing the proposed changes."
        } else if timedOut {
            return "Implementation plan is still pending review (review window timed out without an explicit Approve or Reject click). Do NOT modify any files and do NOT claim the user rejected it — briefly note that the plan is ready in the Plan panel and wait for the user's decision."
        } else {
            return "Implementation plan REJECTED by user. Do NOT modify any files. Ask the user for feedback or propose a revised approach."
        }
    }
}

struct DeviceRuntimeTool: AgentTool {
    let name = "device_runtime"
    let description = "Full control and inspection for Android Emulators, iOS Simulators, and Physical Devices (via ADB/simctl). Supports: status, list_devices, start, run, stop, tap (x, y), swipe (x, y, x2, y2, duration), type_text (text), key_event (key), screenshot (file_path), launch_app (package_name), install_app (file_path), adb_shell (command)."
    let parameters = [
        ToolParameter(name: "operation", type: "string", description: "One of: status, list_devices, start, run, stop, tap, swipe, type_text, key_event, screenshot, launch_app, install_app, adb_shell", required: true),
        ToolParameter(name: "device_id", type: "string", description: "Optional device ID/serial (e.g. emulator-5554, avd:Pixel_9, iOS UDID, or physical device serial). Also accepts a device name from list_devices (e.g. 'My iPhone'). Always pass it when the user names a device; otherwise a single ready physical iPhone/iPad is preferred, then the selected device.", required: false),
        ToolParameter(name: "x", type: "integer", description: "X pixel coordinate for tap or swipe start", required: false),
        ToolParameter(name: "y", type: "integer", description: "Y pixel coordinate for tap or swipe start", required: false),
        ToolParameter(name: "x2", type: "integer", description: "X2 pixel coordinate for swipe end", required: false),
        ToolParameter(name: "y2", type: "integer", description: "Y2 pixel coordinate for swipe end", required: false),
        ToolParameter(name: "duration", type: "integer", description: "Swipe duration in milliseconds (default: 200ms)", required: false),
        ToolParameter(name: "text", type: "string", description: "Text to type into focused input or fallback command", required: false),
        ToolParameter(name: "key", type: "string", description: "Key event code or name (e.g. KEYCODE_HOME, BACK, ENTER, POWER, 3, 4)", required: false),
        ToolParameter(name: "package_name", type: "string", description: "Android package name (e.g. com.example.app) or iOS bundle identifier", required: false),
        ToolParameter(name: "file_path", type: "string", description: "Path for screenshot output or app package to install (.apk / .app)", required: false),
        ToolParameter(name: "command", type: "string", description: "ADB shell command string to execute on target device", required: false),
        ToolParameter(name: "workspace", type: "string", description: "Optional workspace path; defaults to the current workspace", required: false)
    ]

    func execute(params: [String: Any]) async throws -> String {
        guard let operation = params["operation"] as? String else {
            throw ToolBoxError.invalidParams("operation is required")
        }
        let defaultWorkspace = await MainActor.run { AgentToolBox.shared.effectiveWorkspaceRoot }
        let workspace = params["workspace"] as? String ?? defaultWorkspace
        
        let x = params["x"] as? Int ?? (params["x"] as? Double).map { Int($0) }
        let y = params["y"] as? Int ?? (params["y"] as? Double).map { Int($0) }
        let x2 = params["x2"] as? Int ?? (params["x2"] as? Double).map { Int($0) }
        let y2 = params["y2"] as? Int ?? (params["y2"] as? Double).map { Int($0) }
        let duration = params["duration"] as? Int ?? (params["duration"] as? Double).map { Int($0) }
        let text = params["text"] as? String
        let key = params["key"] as? String
        let packageName = params["package_name"] as? String
        let filePath = params["file_path"] as? String
        let command = params["command"] as? String
        
        return try await DeviceRuntimeService.shared.executeForAgent(
            operation: operation,
            workspacePath: workspace,
            deviceID: params["device_id"] as? String,
            x: x,
            y: y,
            x2: x2,
            y2: y2,
            duration: duration,
            text: text,
            key: key,
            packageName: packageName,
            filePath: filePath,
            command: command
        )
    }
}

// MARK: - Visual Regression Testing Tool

struct VisualRegressionTool: AgentTool {
    let name = "visual_regression"
    let description = "Autonomous visual regression testing and UI snapshot comparison for WebApp preview, iOS Simulators, and Android Devices. Supports: 'compare' (compare current screen against stored baseline), 'save_baseline' (record new golden master baseline), 'list_baselines', and 'compare_images'."
    let parameters = [
        ToolParameter(name: "action", type: "string", description: "One of: 'compare', 'save_baseline', 'list_baselines', 'compare_images'", required: true),
        ToolParameter(name: "name", type: "string", description: "Name of the baseline or screen (e.g. 'HomeScreen', 'LoginModal', 'Dashboard')", required: false),
        ToolParameter(name: "image_path", type: "string", description: "Optional path to the image to test or save. If omitted for compare/save_baseline, automatically captures screenshot from active simulator/device.", required: false),
        ToolParameter(name: "expected_path", type: "string", description: "Path to baseline/expected image for 'compare_images'", required: false),
        ToolParameter(name: "actual_path", type: "string", description: "Path to actual/current image for 'compare_images'", required: false),
        ToolParameter(name: "threshold", type: "number", description: "Acceptable mismatch percentage threshold (default: 0.5%)", required: false),
        ToolParameter(name: "device_type", type: "string", description: "Device descriptor (e.g. 'ios_simulator', 'android_emulator', 'webapp')", required: false)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        guard let action = (params["action"] as? String)?.lowercased() else {
            throw ToolBoxError.invalidParams("action is required ('compare', 'save_baseline', 'list_baselines', 'compare_images')")
        }
        
        switch action {
        case "list_baselines":
            let baselines = await MainActor.run { VisualRegressionService.shared.baselines }
            if baselines.isEmpty {
                return "No visual regression baselines recorded yet. Use action: 'save_baseline' with a screen name to create one."
            }
            var output = "Stored Visual Regression Baselines (\(baselines.count)):\n"
            for b in baselines {
                output += "• [\(b.name)] Screen: '\(b.screenName)' | Device: \(b.deviceName) (\(b.deviceType)) | Path: \(b.baselineImagePath)\n"
            }
            return output
            
        case "save_baseline":
            guard let name = params["name"] as? String, !name.isEmpty else {
                throw ToolBoxError.invalidParams("name is required for save_baseline")
            }
            let deviceType = params["device_type"] as? String ?? "simulator"
            
            let imagePath: String
            if let path = params["image_path"] as? String, !path.isEmpty {
                imagePath = path
            } else {
                let tmpPath = "\(NSTemporaryDirectory())vr_baseline_\(Int(Date().timeIntervalSince1970)).png"
                _ = try await DeviceRuntimeService.shared.executeForAgent(
                    operation: "screenshot",
                    workspacePath: nil,
                    deviceID: nil,
                    x: nil, y: nil, x2: nil, y2: nil, duration: nil,
                    text: nil, key: nil, packageName: nil,
                    filePath: tmpPath, command: nil
                )
                imagePath = tmpPath
            }
            
            guard let img = NSImage(contentsOfFile: imagePath) else {
                return "Error: Could not load image from '\(imagePath)' to save as baseline."
            }
            
            let baseline = await MainActor.run {
                VisualRegressionService.shared.saveBaseline(
                    image: img,
                    name: name,
                    deviceType: deviceType,
                    deviceName: deviceType,
                    screenName: name
                )
            }
            if let b = baseline {
                return "✅ Saved golden baseline '\(b.name)' (\(Int(img.size.width))x\(Int(img.size.height))) at: \(b.baselineImagePath)"
            } else {
                return "Error: Failed to save baseline."
            }
            
        case "compare":
            guard let name = params["name"] as? String, !name.isEmpty else {
                throw ToolBoxError.invalidParams("name is required for compare")
            }
            let threshold = (params["threshold"] as? Double) ?? (params["threshold"] as? Int).map { Double($0) } ?? 0.5
            
            let baseline = await MainActor.run {
                VisualRegressionService.shared.baselines.first { $0.name.lowercased() == name.lowercased() }
            }
            guard let baseline = baseline else {
                return "Error: No baseline found with name '\(name)'. Call list_baselines to see available baselines or save_baseline first."
            }
            
            let imagePath: String
            if let path = params["image_path"] as? String, !path.isEmpty {
                imagePath = path
            } else {
                let tmpPath = "\(NSTemporaryDirectory())vr_actual_\(Int(Date().timeIntervalSince1970)).png"
                _ = try await DeviceRuntimeService.shared.executeForAgent(
                    operation: "screenshot",
                    workspacePath: nil,
                    deviceID: nil,
                    x: nil, y: nil, x2: nil, y2: nil, duration: nil,
                    text: nil, key: nil, packageName: nil,
                    filePath: tmpPath, command: nil
                )
                imagePath = tmpPath
            }
            
            guard let actualImg = NSImage(contentsOfFile: imagePath) else {
                return "Error: Could not load actual image at '\(imagePath)'."
            }
            
            await MainActor.run { VisualRegressionService.shared.mismatchThreshold = threshold }
            let comparison = await MainActor.run {
                VisualRegressionService.shared.compare(actualImage: actualImg, baseline: baseline)
            }
            
            guard let comp = comparison else {
                return "Error: Comparison failed."
            }
            
            let passStr = comp.passed ? "PASSED ✅" : "FAILED ❌"
            var res = "Visual Regression [\(name)]: \(passStr)\n"
            res += "• Mismatch: \(String(format: "%.2f", comp.mismatchPercentage))% (Tolerance: \(threshold)%)\n"
            res += "• Mismatch Pixels: \(comp.mismatchPixels) / \(comp.totalPixels)\n"
            res += "• Actual Image: \(comp.actualImagePath)\n"
            if let diff = comp.diffImagePath {
                res += "• Diff Highlight Image: \(diff)\n"
            }
            return res
            
        case "compare_images":
            guard let expectedPath = params["expected_path"] as? String,
                  let actualPath = params["actual_path"] as? String else {
                throw ToolBoxError.invalidParams("expected_path and actual_path are required for compare_images")
            }
            guard let expectedImg = NSImage(contentsOfFile: expectedPath),
                  let actualImg = NSImage(contentsOfFile: actualPath) else {
                return "Error: Unable to load one or both images from disk."
            }
            let threshold = (params["threshold"] as? Double) ?? 0.5
            let dummyBaseline = SnapshotBaseline(
                name: "adhoc_compare",
                deviceType: "file",
                deviceName: "file",
                resolution: expectedImg.size,
                baselineImagePath: expectedPath
            )
            await MainActor.run { VisualRegressionService.shared.mismatchThreshold = threshold }
            let comp = await MainActor.run {
                VisualRegressionService.shared.compare(actualImage: actualImg, baseline: dummyBaseline)
            }
            if let comp = comp {
                let passStr = comp.passed ? "PASSED ✅" : "FAILED ❌"
                return "Image Comparison: \(passStr)\n• Mismatch: \(String(format: "%.2f", comp.mismatchPercentage))%\n• Diff Image: \(comp.diffImagePath ?? "None")"
            } else {
                return "Error: Image comparison could not be computed."
            }
            
        default:
            throw ToolBoxError.invalidParams("Unknown action '\(action)'")
        }
    }
}

// MARK: - Native Preview Control Tool

struct PreviewControlTool: AgentTool {
    let name = "preview_control"
    let description = "Directly control and inspect the IDE's live Embedded Preview Dock (WebApp, Apple Simulator, Android Device). Supports opening URLs (e.g. http://localhost:3000, Vite, Next.js), reloading pages, changing viewports (Desktop, Tablet, Mobile, Responsive), reading live JS console.error/warn & network logs, and taking screenshots."
    let parameters = [
        ToolParameter(name: "action", type: "string", description: "Action to perform: 'open', 'close', 'reload', 'set_url', 'switch_mode', 'set_viewport', 'status', 'console_logs', 'network_logs', 'inspect', 'screenshot'", required: true),
        ToolParameter(name: "url", type: "string", description: "Target URL for WebApp preview (e.g. http://localhost:3000, http://127.0.0.1:5173)", required: false),
        ToolParameter(name: "mode", type: "string", description: "Dock mode: 'web', 'ios', or 'android'", required: false),
        ToolParameter(name: "viewport", type: "string", description: "Viewport size: 'responsive', 'desktop', 'tablet', or 'mobile'", required: false)
    ]

    @MainActor
    private func livePreviewDiagnosticsSuffix() -> String {
        let browser = IDEBrowserAutomationService.shared
        let errors = browser.consoleLogs.filter { $0.level == "error" || $0.level == "warn" }.suffix(8)
        let failedNet = browser.failedNetworkEntries.suffix(5)
        guard !errors.isEmpty || !failedNet.isEmpty else {
            return "\n[Preview Console: 0 runtime errors]"
        }
        var lines: [String] = ["\n⚠️ [Live Preview Console / Network Telemetry]:"]
        for entry in errors {
            lines.append("  • [console.\(entry.level)] \(entry.message.prefix(240))")
        }
        for req in failedNet {
            lines.append("  • [network \(req.status)] \(req.method) \(req.url)")
        }
        return lines.joined(separator: "\n")
    }

    func execute(params: [String: Any]) async throws -> String {
        guard let action = (params["action"] as? String)?.lowercased() else {
            throw ToolBoxError.invalidParams("action is required")
        }
        let url = params["url"] as? String
        let mode = (params["mode"] as? String)?.lowercased()
        let viewport = (params["viewport"] as? String)?.lowercased()

        // Delegate rich inspection/console/screenshot actions directly to IDEBrowserAutomationService targeting the Preview WebView
        if ["console_logs", "console", "network_logs", "network", "inspect", "inspect_elements", "screenshot", "get_dom"].contains(action) {
            var forwarded = params
            forwarded["target"] = "preview"
            if action == "console" { forwarded["action"] = "console_logs" }
            if action == "network" { forwarded["action"] = "network_logs" }
            if action == "inspect" { forwarded["action"] = "inspect_elements" }
            return try await IDEBrowserAutomationService.shared.executeAction(params: forwarded)
        }

        return try await MainActor.run {
            let runtime = DeviceRuntimeService.shared

            switch action {
            case "open":
                let resolvedTab: String
                if let mode = mode {
                    if mode == "ios" {
                        runtime.embeddedDockMode = .ios
                        resolvedTab = "ios"
                    } else if mode == "android" {
                        runtime.embeddedDockMode = .android
                        resolvedTab = "android"
                    } else {
                        runtime.embeddedDockMode = .web
                        resolvedTab = "web"
                    }
                } else {
                    runtime.embeddedDockMode = .web
                    resolvedTab = "web"
                }
                AppState.shared?.showPreviewInspector(tab: resolvedTab)
                runtime.showingEmbeddedDeviceDock = true
                PreviewDockService.shared.isDockVisible = true
                PreviewDockService.shared.selectTab(id: resolvedTab)

                if let urlString = url, !urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    var trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.hasPrefix("http://file://") { trimmed = String(trimmed.dropFirst(7)) }
                    let parsedURL: URL? = (trimmed.hasPrefix("file://") || trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://"))
                        ? URL(string: trimmed)
                        : (trimmed.hasPrefix("/") ? URL(fileURLWithPath: trimmed) : URL(string: "http://\(trimmed)"))
                    if let parsedURL = parsedURL {
                        runtime.setTargetWebURL(parsedURL, pinned: true)
                    }
                } else if resolvedTab == "web" {
                    IDEBrowserAutomationService.shared.scanActivePorts()
                    if !runtime.isTargetWebURLPinned, let bestURL = IDEBrowserAutomationService.shared.resolveBestWebAppURL() {
                        runtime.targetWebURL = bestURL
                    }
                }
                if let viewport = viewport {
                    runtime.targetViewport = viewport
                }
                let finalURL = runtime.targetWebURL?.absoluteString ?? url ?? ""
                return "✅ Live Preview Dock opened side-by-side in \(runtime.embeddedDockMode.rawValue) mode\(!finalURL.isEmpty ? " with URL: \(finalURL)" : "").\(livePreviewDiagnosticsSuffix())"

            case "close":
                AppState.shared?.hidePreviewInspector()
                runtime.showingEmbeddedDeviceDock = false
                PreviewDockService.shared.hideDock()
                return "✅ Live Preview Dock closed."

            case "reload", "refresh":
                AppState.shared?.showPreviewInspector(tab: PreviewDockService.shared.activeTab?.id ?? "web")
                runtime.showingEmbeddedDeviceDock = true
                PreviewDockService.shared.isDockVisible = true
                PreviewDockService.shared.ensureDefaultTabsIfEmpty()
                if PreviewDockService.shared.activeTab == nil {
                    PreviewDockService.shared.selectTab(id: "web")
                }
                IDEBrowserAutomationService.shared.scanActivePorts()
                runtime.webRefreshTrigger.toggle()
                return "✅ Live Preview reload triggered.\(livePreviewDiagnosticsSuffix())"

            case "set_url":
                AppState.shared?.showPreviewInspector(tab: "web")
                runtime.showingEmbeddedDeviceDock = true
                runtime.embeddedDockMode = .web
                PreviewDockService.shared.isDockVisible = true
                PreviewDockService.shared.selectTab(id: "web")
                guard let urlString = url, !urlString.isEmpty else {
                    throw ToolBoxError.invalidParams("url is required for set_url action")
                }
                var trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("http://file://") { trimmed = String(trimmed.dropFirst(7)) }
                let target: URL? = (trimmed.hasPrefix("file://") || trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://"))
                    ? URL(string: trimmed)
                    : (trimmed.hasPrefix("/") ? URL(fileURLWithPath: trimmed) : URL(string: "http://\(trimmed)"))
                guard let target = target else {
                    throw ToolBoxError.invalidParams("Invalid URL format: \(urlString)")
                }
                runtime.setTargetWebURL(target, pinned: true)
                return "✅ WebApp Preview URL navigated to: \(target.absoluteString)\(livePreviewDiagnosticsSuffix())"

            case "switch_mode":
                guard let mode = mode else {
                    throw ToolBoxError.invalidParams("mode is required ('web', 'ios', or 'android')")
                }
                let resolvedTab: String
                switch mode {
                case "web":
                    runtime.embeddedDockMode = .web
                    resolvedTab = "web"
                case "ios":
                    runtime.embeddedDockMode = .ios
                    resolvedTab = "ios"
                case "android":
                    runtime.embeddedDockMode = .android
                    resolvedTab = "android"
                default:
                    throw ToolBoxError.invalidParams("Unknown mode '\(mode)'. Use 'web', 'ios', or 'android'.")
                }
                AppState.shared?.showPreviewInspector(tab: resolvedTab)
                runtime.showingEmbeddedDeviceDock = true
                PreviewDockService.shared.isDockVisible = true
                PreviewDockService.shared.selectTab(id: resolvedTab)
                return "✅ Switched Live Preview Dock to \(runtime.embeddedDockMode.rawValue) mode."

            case "set_viewport":
                guard let vp = viewport else {
                    throw ToolBoxError.invalidParams("viewport is required ('responsive', 'desktop', 'tablet', 'mobile', 'iphone_duo_outer', 'iphone_duo_inner')")
                }
                runtime.targetViewport = vp
                let lowerVP = vp.lowercased()
                if lowerVP.contains("duo") || lowerVP.contains("จอนอก") || lowerVP.contains("จอใน") {
                    let targetDuoMode: IPhoneDuoDisplayMode = (lowerVP.contains("inner") || lowerVP.contains("unfold") || lowerVP.contains("จอใน")) ? .inner : .outer
                    Task { await runtime.setIPhoneDuoDisplayMode(targetDuoMode) }
                }
                return "✅ Preview viewport set to: \(vp)"

            case "status":
                PreviewDockService.shared.ensureDefaultTabsIfEmpty()
                IDEBrowserAutomationService.shared.scanActivePorts()
                let activePorts = IDEBrowserAutomationService.shared.activePortProcesses.map { "\($0.port) (\($0.processName))" }
                if runtime.showingEmbeddedDeviceDock && PreviewDockService.shared.activeTab == nil {
                    PreviewDockService.shared.selectTab(id: "web")
                }
                let visible = runtime.showingEmbeddedDeviceDock ? "Visible" : "Hidden"
                let currentMode = runtime.embeddedDockMode.rawValue
                let fallbackPort = IDEBrowserAutomationService.shared.bestActivePort()
                let currentURL = runtime.targetWebURL?.absoluteString ?? (fallbackPort.map { "http://127.0.0.1:\($0)" } ?? "None (no server active)")
                let portsInfo = activePorts.isEmpty ? "None detected yet" : activePorts.joined(separator: ", ")
                return "Live Preview Dock: \(visible) | Mode: \(currentMode) | URL: \(currentURL) | Active Ports: [\(portsInfo)] | Viewport: \(runtime.targetViewport)\(livePreviewDiagnosticsSuffix())"

            default:
                throw ToolBoxError.invalidParams("Unknown action '\(action)'. Supported: open, close, reload, set_url, switch_mode, set_viewport, status, console_logs, network_logs, inspect, screenshot")
            }
        }
    }
}

// MARK: - Native IDE Browser & WebEngine Automation Tool

struct IDEBrowserTool: AgentTool {
    let name = "ide_browser"
    let description = "Control and inspect MicroCode's built-in IDE Browser and Live WebApp Preview (WebKit). Supports navigating to URLs, inspecting interactive DOM elements with selectors & bounding boxes, reading DOM text/HTML, clicking elements, typing into inputs (React/Vue compatible), evaluating JavaScript, reading live console.log/error & fetch/XHR network logs, and taking high-res PNG snapshots."
    let parameters = [
        ToolParameter(name: "action", type: "string", description: "Action: 'navigate', 'inspect_elements', 'get_dom', 'click', 'type', 'eval_js', 'console_logs', 'network_logs', 'screenshot', or 'status'", required: true),
        ToolParameter(name: "target", type: "string", description: "Target WebView: 'auto' (default), 'browser' (IDE Browser), or 'preview' (Live WebApp Preview Dock)", required: false),
        ToolParameter(name: "url", type: "string", description: "URL to open (for 'navigate')", required: false),
        ToolParameter(name: "selector", type: "string", description: "CSS selector or button text (for 'click', 'type', 'get_dom')", required: false),
        ToolParameter(name: "text", type: "string", description: "Text to type into input (for 'type')", required: false),
        ToolParameter(name: "submit", type: "boolean", description: "Submit form after typing (for 'type')", required: false),
        ToolParameter(name: "script", type: "string", description: "JavaScript expression to evaluate in page (for 'eval_js')", required: false),
        ToolParameter(name: "format", type: "string", description: "'text' or 'html' (for 'get_dom')", required: false),
        ToolParameter(name: "level", type: "string", description: "Console filter: 'error', 'warn', 'info', 'log' (for 'console_logs')", required: false),
        ToolParameter(name: "clear", type: "boolean", description: "Clear buffered logs after reading (for 'console_logs' / 'network_logs')", required: false),
        ToolParameter(name: "output_path", type: "string", description: "PNG file path (for 'screenshot')", required: false)
    ]

    func execute(params: [String: Any]) async throws -> String {
        return try await IDEBrowserAutomationService.shared.executeAction(params: params)
    }
}

struct EditorControlTool: AgentTool {
    let name = "editor_control"
    let description = "Inspect and control the active MicroCode IDE Editor tabs, active file, cursor state, first-launch onboarding, and workspace navigation."
    let parameters = [
        ToolParameter(name: "action", type: "string", description: "Action: 'status', 'open_file', 'open_file_sync', 'open_workspace_sync', 'bench_typing', 'close_all_tabs', 'list_tabs', 'switch_mode', 'simulate_first_launch', 'dismiss_welcome', 'open_connections', 'close_connections', 'restore_normal_state'", required: true),
        ToolParameter(name: "path", type: "string", description: "File or workspace path (for 'open_file', 'open_file_sync', 'open_workspace_sync')", required: false),
        ToolParameter(name: "mode", type: "string", description: "IDE mode: 'editor', 'notebook', 'playground', 'agent', 'science' (for 'switch_mode'; to open a web preview dock side-by-side, use preview_control instead)", required: false)
    ]

    @MainActor
    private static func findMountedEditorTextView() -> IDEInteractiveTextView? {
        func search(_ view: NSView) -> IDEInteractiveTextView? {
            if let tv = view as? IDEInteractiveTextView, tv.window != nil {
                return tv
            }
            for sub in view.subviews {
                if let found = search(sub) { return found }
            }
            return nil
        }
        for win in NSApp.windows where win.isVisible {
            if let cv = win.contentView, let tv = search(cv) { return tv }
        }
        for win in NSApp.windows {
            if let cv = win.contentView, let tv = search(cv) { return tv }
        }
        return nil
    }

    func execute(params: [String: Any]) async throws -> String {
        let action = (params["action"] as? String ?? "status").lowercased()

        if action == "open_workspace_sync" {
            guard let path = params["path"] as? String, !path.isEmpty else {
                return "{\"error\":\"path is required\"}"
            }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            let t0 = DispatchTime.now().uptimeNanoseconds
            await MainActor.run {
                AppState.shared?.showingWelcomeHome = false
                AppState.shared?.switchToMode(.code)
            }
            await AppState.shared?.openWorkspace(url: url, autoOpenEntryFile: true)
            let treeCount = await MainActor.run { AppState.shared?.fileTree.count ?? 0 }
            let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
            return String(format: "{\"ok\":true,\"workspace\":\"%@\",\"root_nodes\":%d,\"elapsed_ms\":%.2f}", url.path, treeCount, elapsedMs)
        }

        if action == "open_file_sync" {
            guard let path = params["path"] as? String, !path.isEmpty else {
                return "{\"error\":\"path is required\"}"
            }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            await MainActor.run {
                guard let appState = AppState.shared else { return }
                appState.showingWelcomeHome = false
                appState.switchToMode(.code)
                if let idx = appState.openFiles.firstIndex(where: { $0.path == url.path }) {
                    appState.openFiles.remove(at: idx)
                    if appState.currentFile?.path == url.path {
                        appState.currentFile = appState.openFiles.last
                    }
                }
            }
            try? await Task.sleep(nanoseconds: 5_000_000)

            let t0 = DispatchTime.now().uptimeNanoseconds
            await AppState.shared?.loadFile(url: url)

            // Wait until SwiftUI mounts/updates IDEInteractiveTextView and TextKit 1 completes viewport glyph layout
            var layoutDone = false
            var utf16Len = 0
            var visibleGlyphs = 0
            for _ in 0..<80 {
                let snap = await MainActor.run { () -> (Bool, Int, Int) in
                    guard let appState = AppState.shared,
                          let cur = appState.currentFile,
                          cur.path == url.path,
                          let tv = Self.findMountedEditorTextView(),
                          let ts = tv.textStorage,
                          ts.length > 0 || cur.content.isEmpty else {
                        return (false, 0, 0)
                    }
                    if let lm = tv.layoutManager, let tc = tv.textContainer {
                        let vis = tv.enclosingScrollView?.contentView.bounds ?? NSRect(x: 0, y: 0, width: 960, height: 680)
                        lm.ensureLayout(forBoundingRect: vis, in: tc)
                        let gr = lm.glyphRange(forBoundingRectWithoutAdditionalLayout: vis, in: tc)
                        tv.displayIfNeeded()
                        return (true, ts.length, gr.length)
                    }
                    return (true, ts.length, 0)
                }
                if snap.0 {
                    layoutDone = true
                    utf16Len = snap.1
                    visibleGlyphs = snap.2
                    break
                }
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000.0
            let meta = await MainActor.run { () -> (Bool, Bool, Int) in
                let f = AppState.shared?.currentFile
                return (f?.isTruncated ?? false, f?.usesPlainTextMode ?? false, f?.originalByteSize ?? 0)
            }
            return String(
                format: "{\"ok\":%@,\"elapsed_ms\":%.2f,\"utf16_len\":%d,\"visible_glyphs\":%d,\"bytes\":%d,\"truncated\":%@,\"plain_text\":%@}",
                layoutDone ? "true" : "false", elapsedMs, utf16Len, visibleGlyphs, meta.2,
                meta.0 ? "true" : "false", meta.1 ? "true" : "false"
            )
        }

        if action == "bench_typing" {
            // Live 200-keystroke Pavel Fatin / Zed 120Hz ProMotion latency benchmark inside mounted IDEInteractiveTextView
            let scriptChars: [String] = Array("    const benchMetric = computeFrameBudget(deltaNs, 120) + 42;\n").map { String($0) }
            var latenciesMs: [Double] = []
            latenciesMs.reserveCapacity(200)

            let setup = await MainActor.run { () -> (Bool, String, Int) in
                guard let tv = Self.findMountedEditorTextView(),
                      let ts = tv.textStorage, ts.length > 0 else {
                    return (false, "", 0)
                }
                let orig = ts.string
                let anchor = min(ts.length, 256)
                return (true, orig, anchor)
            }
            guard setup.0 else {
                return "{\"ok\":false,\"error\":\"no mounted editor with content\"}"
            }

            let originalText = setup.1
            var cursor = setup.2
            var insertedLen = 0

            // Warmup 8 keystrokes (excluded from reported distribution)
            for w in 0..<8 {
                let ch = scriptChars[w % scriptChars.count]
                let curPos = cursor
                let curIns = insertedLen
                let step = await MainActor.run { () -> (Int, Int) in
                    guard let tv = Self.findMountedEditorTextView(), let ts = tv.textStorage,
                          let lm = tv.layoutManager, let tc = tv.textContainer else { return (curPos, curIns) }
                    let vis = tv.enclosingScrollView?.contentView.bounds ?? NSRect(x: 0, y: 0, width: 960, height: 680)
                    ts.replaceCharacters(in: NSRange(location: curPos, length: 0), with: ch)
                    let u16 = ch.utf16.count
                    lm.ensureLayout(forBoundingRect: vis, in: tc)
                    return (curPos + u16, curIns + u16)
                }
                cursor = step.0
                insertedLen = step.1
                try? await Task.sleep(nanoseconds: 1_000_000)
            }

            // 200 measured keystrokes (170 character/newline insertions + 30 backspaces)
            for i in 0..<200 {
                let isBackspace = (i >= 170 && insertedLen > 0)
                let ch = scriptChars[i % scriptChars.count]
                let curPos = cursor
                let curIns = insertedLen
                let step = await MainActor.run { () -> (Int, Int, Double) in
                    guard let tv = Self.findMountedEditorTextView(), let ts = tv.textStorage,
                          let lm = tv.layoutManager, let tc = tv.textContainer else { return (curPos, curIns, -1.0) }
                    let vis = tv.enclosingScrollView?.contentView.bounds ?? NSRect(x: 0, y: 0, width: 960, height: 680)
                    let k0 = DispatchTime.now().uptimeNanoseconds
                    let nextPos: Int
                    let nextIns: Int
                    if isBackspace {
                        ts.replaceCharacters(in: NSRange(location: curPos - 1, length: 1), with: "")
                        nextPos = curPos - 1
                        nextIns = curIns - 1
                    } else {
                        ts.replaceCharacters(in: NSRange(location: curPos, length: 0), with: ch)
                        let u16 = ch.utf16.count
                        nextPos = curPos + u16
                        nextIns = curIns + u16
                    }
                    lm.ensureLayout(forBoundingRect: vis, in: tc)
                    let k1 = DispatchTime.now().uptimeNanoseconds
                    return (nextPos, nextIns, Double(k1 - k0) / 1_000_000.0)
                }
                cursor = step.0
                insertedLen = step.1
                if step.2 >= 0 {
                    latenciesMs.append((step.2 * 1000.0).rounded() / 1000.0)
                }
                try? await Task.sleep(nanoseconds: 1_000_000)
            }

            // Restore clean buffer so workspace git tree remains untouched
            let finalInsertedLen = insertedLen
            await MainActor.run {
                if let tv = Self.findMountedEditorTextView(), let ts = tv.textStorage {
                    if finalInsertedLen > 0 && setup.2 + finalInsertedLen <= ts.length {
                        ts.replaceCharacters(in: NSRange(location: setup.2, length: finalInsertedLen), with: "")
                    } else {
                        ts.setAttributedString(NSAttributedString(string: originalText))
                    }
                }
                if let appState = AppState.shared {
                    let idx = appState.currentFileIndex
                    if idx >= 0 && idx < appState.openFiles.count {
                        appState.openFiles[idx].content = originalText
                        appState.openFiles[idx].isUnsaved = false
                    }
                }
            }

            let payload: [String: Any] = [
                "ok": true,
                "keystrokes": latenciesMs.count,
                "samples_ms": latenciesMs
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload),
               let str = String(data: data, encoding: .utf8) {
                return str
            }
            return "{\"ok\":false}"
        }

        if action == "close_all_tabs" {
            await MainActor.run {
                guard let appState = AppState.shared else { return }
                for i in appState.openFiles.indices {
                    appState.openFiles[i].isUnsaved = false
                }
                appState.openFiles.removeAll()
                appState.currentFile = nil
                SyntaxHighlightedCodeView.purgeNonVisibleViewCache()
                SyntaxHighlightingEngine.purgeQuickHighlightCache()
            }
            return "{\"ok\":true}"
        }

        return await MainActor.run {
            guard let appState = AppState.shared else {
                return "AppState not initialized."
            }
            switch action {
            case "status":
                let activeTab = appState.currentFile?.name ?? "None"
                let activePath = appState.currentFile?.path ?? "None"
                let openTabs = appState.openFiles.map { "\($0.name) (\($0.path))" }.joined(separator: ", ")
                return "Mode: \(appState.editorMode.displayName) | Active File: \(activeTab) (\(activePath)) | Open Files (\(appState.openFiles.count)): [\(openTabs)] | Workspace: \(appState.workspaceFolder?.path ?? "None") | AI Connected: \(appState.isCurrentAIConnected) | Welcome Overlay: \(appState.showingFirstLaunchWelcome)"
            case "list_tabs":
                if appState.openFiles.isEmpty { return "No open editor files." }
                return appState.openFiles.enumerated().map { idx, t in
                    "\(idx == appState.currentFileIndex ? "▶ " : "  ")[\(idx)] \(t.name) — \(t.path)\(t.isUnsaved ? " (unsaved)" : "")"
                }.joined(separator: "\n")
            case "open_file":
                guard let path = params["path"] as? String, !path.isEmpty else {
                    return "Error: 'path' is required for open_file"
                }
                let ws = appState.activeTerminalDirectory
                let fullPath = path.hasPrefix("/") ? path : (ws as NSString).appendingPathComponent(path)
                appState.showingWelcomeHome = false
                let lowerPath = fullPath.lowercased()
                if lowerPath.hasSuffix(".ipynb") || lowerPath.hasSuffix(".mic") || lowerPath.hasSuffix(".mcnb") {
                    appState.switchToMode(.notebook)
                    NotebookViewModel.shared.loadNotebook(from: URL(fileURLWithPath: fullPath))
                    return "✅ Opened notebook in Cell Mode: \(fullPath)"
                }
                appState.switchToMode(.code)
                Task { @MainActor in
                    await appState.loadFile(url: URL(fileURLWithPath: fullPath))
                }
                return "✅ Opened file in MicroCode Editor: \(fullPath)"
            case "switch_mode":
                let mode = (params["mode"] as? String ?? "").lowercased()
                if mode == "welcome" || mode == "home" {
                    appState.switchToMode(.code)
                    appState.showingWelcomeHome = true
                    return "✅ Switched IDE to Welcome Home Screen."
                }
                appState.showingWelcomeHome = false
                if mode == "browser" || mode == "preview" || mode == "web" {
                    // Always open the side-by-side Live Preview Dock instead of replacing the entire IDE with full-screen Browser Mode
                    appState.showPreviewInspector(tab: "web")
                    let runtime = DeviceRuntimeService.shared
                    runtime.showingEmbeddedDeviceDock = true
                    runtime.embeddedDockMode = .web
                    PreviewDockService.shared.isDockVisible = true
                    PreviewDockService.shared.selectTab(id: "web")
                    IDEBrowserAutomationService.shared.scanActivePorts()
                    if let bestURL = IDEBrowserAutomationService.shared.resolveBestWebAppURL() {
                        runtime.targetWebURL = bestURL
                    }
                    return "✅ Opened side-by-side Live WebApp Preview Dock at \(runtime.targetWebURL?.absoluteString ?? "http://127.0.0.1:3000") (use preview_control to change URL or reload)."
                } else if mode == "editor" || mode == "code" {
                    appState.switchToMode(.code)
                    return "✅ Switched IDE to Code Editor Mode."
                } else if mode == "notebook" || mode == "cells" {
                    appState.switchToMode(.notebook)
                    return "✅ Switched IDE to Notebook Mode."
                } else if mode == "playground" {
                    appState.switchToMode(.playground)
                    return "✅ Switched IDE to Playground Mode."
                } else if mode == "agent" || mode == "ai" {
                    appState.switchToMode(.aiAgent)
                    return "✅ Switched IDE to AI Agent Mode."
                } else if mode == "science" {
                    appState.switchToMode(.science)
                    return "✅ Switched IDE to Science Mode."
                } else if mode == "api" || mode == "apistudio" || mode == "api_studio" {
                    appState.switchToMode(.apiClient)
                    return "✅ Switched IDE to API Studio Mode."
                }
                return "Unknown mode '\(mode)'."
            case "simulate_first_launch":
                if appState.savedChatIdBeforeSimulation == nil {
                    appState.savedChatIdBeforeSimulation = AgentService.shared.activeChatId
                }
                appState.simulateUnconnectedAI = true
                let newChat = AgentService.shared.createNewChat(projectPath: appState.workspaceFolder?.path)
                appState.tempSimulationChatId = newChat.id
                appState.hidePreviewInspector()
                PreviewDockService.shared.hideDock()
                DeviceRuntimeService.shared.showingEmbeddedDeviceDock = false
                appState.switchToMode(.code)
                appState.showingWelcomeHome = true
                appState.showingFirstLaunchWelcome = true
                return "✅ Simulated First-Launch Welcome with No AI Connected."
            case "dismiss_welcome":
                appState.showingFirstLaunchWelcome = false
                return "✅ Dismissed First-Launch Welcome ('Continue without signing in')."
            case "open_connections":
                if appState.editorMode != .aiAgent {
                    appState.showingWelcomeHome = false
                    appState.switchToMode(.aiAgent)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    NotificationCenter.default.post(name: NSNotification.Name("MicroCode.OpenAgentConnections"), object: nil)
                }
                return "✅ Opened Agent Connections Hub."
            case "close_connections":
                NotificationCenter.default.post(name: NSNotification.Name("MicroCode.CloseAgentConnections"), object: nil)
                return "✅ Closed Agent Connections Hub."
            case "restore_normal_state":
                appState.simulateUnconnectedAI = false
                appState.showingFirstLaunchWelcome = false
                appState.showingWelcomeHome = false
                NotificationCenter.default.post(name: NSNotification.Name("MicroCode.CloseAgentConnections"), object: nil)
                if let tempId = appState.tempSimulationChatId {
                    AgentService.shared.deleteChat(tempId)
                    appState.tempSimulationChatId = nil
                }
                if let prevId = appState.savedChatIdBeforeSimulation {
                    AgentService.shared.switchChat(to: prevId)
                    appState.savedChatIdBeforeSimulation = nil
                }
                appState.switchToMode(.aiAgent)
                return "✅ Restored normal connected AI state and chat session."
            default:
                return "Unknown editor_control action '\(action)'."
            }
        }
    }
}

// MARK: - API Studio MCP Tool (Postman-Grade HTTP Client & Route Scanner)

struct APIStudioTool: AgentTool {
    let name = "api_studio"
    let description = "Control MicroCode's built-in API Studio (Postman-level HTTP Client). Supports executing HTTP requests with AI Test Suite assertions, scanning the workspace for backend API routes (FastAPI, Express, Next.js, Rust Axum, Go), listing collections, importing .env variables, and generating multi-language SDK snippets (cURL, Swift, TypeScript, Python, Rust)."
    let parameters = [
        ToolParameter(name: "action", type: "string", description: "Action: 'execute', 'scan_routes', 'list_collections', 'load_env', or 'generate_snippet'", required: true),
        ToolParameter(name: "method", type: "string", description: "HTTP method: GET, POST, PUT, DELETE, PATCH (for 'execute' / 'generate_snippet')", required: false),
        ToolParameter(name: "url", type: "string", description: "Target URL (supports {{base_url}} environment variables)", required: false),
        ToolParameter(name: "headers", type: "string", description: "JSON object of HTTP headers (e.g. '{\"Authorization\":\"Bearer ...\"}')", required: false),
        ToolParameter(name: "body", type: "string", description: "Request body payload (JSON or text)", required: false),
        ToolParameter(name: "language", type: "string", description: "Target SDK language for 'generate_snippet': 'curl', 'swift', 'typescript', 'python', 'rust'", required: false),
        ToolParameter(name: "save", type: "boolean", description: "Save request to active API Studio collection", required: false)
    ]

    func execute(params: [String: Any]) async throws -> String {
        let action = (params["action"] as? String ?? "list_collections").lowercased()
        let service = await MainActor.run { APIClientService.shared }

        switch action {
        case "execute", "request", "send":
            guard let url = params["url"] as? String, !url.isEmpty else {
                return "Error: 'url' parameter is required for api_studio execute."
            }
            let resolvedURLStr = await MainActor.run { service.resolveVariables(url) }
            guard let parsedURL = URL(string: resolvedURLStr.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                return "Error: Invalid URL '\(resolvedURLStr.prefix(200))'."
            }
            if let reason = WebFetchTool.rejectionReason(for: parsedURL) {
                throw ToolBoxError.executionFailed("api_studio refused '\(resolvedURLStr.prefix(200))': \(reason)")
            }
            let method = (params["method"] as? String ?? "GET").uppercased()
            let body = params["body"] as? String
            var headers: [String: String] = ["Content-Type": "application/json"]
            if let hdrStr = params["headers"] as? String,
               let data = hdrStr.data(using: .utf8),
               let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
                for (k, v) in parsed { headers[k] = v }
            } else if let hdrDict = params["headers"] as? [String: String] {
                for (k, v) in hdrDict { headers[k] = v }
            }
            let req = APIRequest(
                name: "\(method) \(url)",
                method: method,
                url: url,
                headers: headers,
                body: body
            )
            if (params["save"] as? Bool) == true {
                await MainActor.run { service.saveToCollection(req) }
            }
            let resp = try await service.execute(req)
            let assertions = await MainActor.run { service.activeTestAssertions }
            let assertionSummary = assertions.map { "  \($0.passed ? "✅" : "❌") \($0.name): \($0.details)" }.joined(separator: "\n")
            let bodyPreview = resp.formattedBody.count > 4000 ? String(resp.formattedBody.prefix(4000)) + "\n... (truncated)" : resp.formattedBody
            return """
            === API Studio Response ===
            HTTP \(resp.status) \(resp.statusText) • \(resp.duration_ms) ms • \(resp.bodySize) bytes
            AI Test Suite Assertions:
            \(assertionSummary)
            Body:
            \(bodyPreview)
            """

        case "scan_routes", "scan":
            let ws = await MainActor.run { AppState.shared?.activeTerminalDirectory }
            let routes = await service.scanWorkspaceRoutes(workspacePath: ws)
            if routes.isEmpty {
                return "No backend API routes detected in workspace (\(ws ?? "unknown"))."
            }
            let list = routes.prefix(50).map { "- [\($0.method)] \($0.url)" }.joined(separator: "\n")
            return "✅ Discovered \(routes.count) API endpoints and added to API Studio Collections:\n\(list)"

        case "load_env", "env":
            let ws = await MainActor.run { AppState.shared?.activeTerminalDirectory }
            let count = await MainActor.run { service.loadProjectDotEnv(workspacePath: ws) }
            return "✅ Loaded \(count) environment variables from project .env into API Studio."

        case "generate_snippet", "snippet":
            let url = params["url"] as? String ?? "http://localhost:3000/api/health"
            let method = (params["method"] as? String ?? "GET").uppercased()
            let body = params["body"] as? String
            let langRaw = (params["language"] as? String ?? "curl").lowercased()
            let lang: CodeSnippetLanguage = {
                switch langRaw {
                case "swift": return .swift
                case "ts", "typescript", "js", "javascript": return .typescript
                case "py", "python": return .python
                case "rs", "rust": return .rust
                default: return .curl
                }
            }()
            let req = APIRequest(name: "\(method) \(url)", method: method, url: url, headers: ["Content-Type": "application/json"], body: body)
            return await MainActor.run { service.generateCodeSnippet(for: req, language: lang) }

        case "list_collections", "status", "list":
            return await MainActor.run {
                let colSummary = service.collections.map { col in
                    let items = col.requests.prefix(15).map { "    • [\($0.method)] \($0.url) (\($0.name))" }.joined(separator: "\n")
                    return "📁 \(col.name) (\(col.requests.count) requests)\(items.isEmpty ? "" : "\n" + items)"
                }.joined(separator: "\n")
                return "API Studio Status:\n- Collections (\(service.collections.count)):\n\(colSummary)\n- History Entries: \(service.history.count)"
            }

        default:
            return "Unknown api_studio action '\(action)'. Supported: execute, scan_routes, list_collections, load_env, generate_snippet"
        }
    }
}

// MARK: - Database Studio MCP Tool (SQLite / Postgres / MySQL Schema & Query Engine)

struct DatabaseStudioTool: AgentTool {
    let name = "database_studio"
    let description = "Inspect and query databases in MicroCode Database Studio. Supports discovering database files (.sqlite, .db, .sqlite3, schema.prisma, migrations) in the workspace, listing tables, inspecting table DDL schemas, and executing SQL queries."
    let parameters = [
        ToolParameter(name: "action", type: "string", description: "Action: 'discover', 'list_tables', 'schema', or 'query'", required: true),
        ToolParameter(name: "path", type: "string", description: "Path to SQLite database file (or ':memory:'). Optional if using active DatabaseStudio connection.", required: false),
        ToolParameter(name: "query", type: "string", description: "SQL query to execute (for 'query' action)", required: false),
        ToolParameter(name: "table", type: "string", description: "Optional table name (for 'schema' action)", required: false)
    ]

    func execute(params: [String: Any]) async throws -> String {
        let action = (params["action"] as? String ?? "discover").lowercased()
        let ws = await MainActor.run { AppState.shared?.activeTerminalDirectory ?? FileManager.default.currentDirectoryPath }

        switch action {
        case "discover":
            var found: [String] = []
            if let enumerator = FileManager.default.enumerator(atPath: ws) {
                while let rel = enumerator.nextObject() as? String {
                    if rel.contains("node_modules/") || rel.contains(".git/") || rel.contains(".build/") || rel.contains("target/") {
                        enumerator.skipDescendants()
                        continue
                    }
                    let lower = rel.lowercased()
                    if lower.hasSuffix(".sqlite") || lower.hasSuffix(".sqlite3") || lower.hasSuffix(".db") || lower.hasSuffix("schema.prisma") || lower.hasSuffix(".sql") {
                        found.append(rel)
                    }
                    if found.count >= 40 { break }
                }
            }
            if found.isEmpty {
                return "No database files (.sqlite, .db, .sql, schema.prisma) found in \(ws)."
            }
            return "Discovered Database & Schema Files in \(ws):\n" + found.map { "- \($0)" }.joined(separator: "\n")

        case "list_tables":
            let dbPath = resolveDBPath(params["path"] as? String, workspace: ws)
            return try await runSQLite(dbPath: dbPath, sql: "SELECT name, type FROM sqlite_master WHERE type IN ('table','view') AND name NOT LIKE 'sqlite_%' ORDER BY name;")

        case "schema":
            let dbPath = resolveDBPath(params["path"] as? String, workspace: ws)
            if let table = params["table"] as? String, !table.isEmpty {
                let safeTable = table.replacingOccurrences(of: "'", with: "''")
                return try await runSQLite(dbPath: dbPath, sql: "SELECT sql FROM sqlite_master WHERE name = '\(safeTable)';")
            }
            return try await runSQLite(dbPath: dbPath, sql: "SELECT name, sql FROM sqlite_master WHERE type IN ('table','view') AND name NOT LIKE 'sqlite_%' ORDER BY name;")

        case "query":
            guard let sql = params["query"] as? String, !sql.isEmpty else {
                return "Error: 'query' parameter is required for database_studio query."
            }
            if let rawPath = params["path"] as? String, !rawPath.isEmpty {
                let dbPath = resolveDBPath(rawPath, workspace: ws)
                return try await runSQLite(dbPath: dbPath, sql: sql)
            }
            if DatabaseService.shared.activeConnectionId != nil {
                let res = try await DatabaseService.shared.executeQuery(sql)
                let header = res.columns.joined(separator: " | ")
                let rows = res.rows.prefix(100).map { r in r.map { "\($0.value)" }.joined(separator: " | ") }.joined(separator: "\n")
                return "Columns: \(header)\nAffected Rows: \(res.affectedRows)\n\(rows)"
            }
            let dbPath = resolveDBPath(nil, workspace: ws)
            return try await runSQLite(dbPath: dbPath, sql: sql)

        default:
            return "Unknown database_studio action '\(action)'. Supported: discover, list_tables, schema, query"
        }
    }

    private func resolveDBPath(_ input: String?, workspace: String) -> String {
        guard let input = input, !input.isEmpty else { return ":memory:" }
        if input == ":memory:" || input.hasPrefix("/") { return input }
        return (workspace as NSString).appendingPathComponent(input)
    }

    /// Rejects SQLite CLI dot-commands (`.shell`, `.system`, `.read`, `.output`, `.load`, etc.)
    /// either at the start of the query (after whitespace/comments) or on any subsequent line (`\n.`).
    static func containsSQLiteDotCommand(_ sql: String) -> Bool {
        // 1. Check every line after trimming leading horizontal whitespace for dot-commands
        let normalized = sql.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for line in normalized.components(separatedBy: "\n") {
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            if trimmedLine.hasPrefix(".") {
                return true
            }
        }
        // 2. Strip leading whitespace and SQL comments (-- ... and /* ... */), then verify it doesn't start with '.'
        var s = normalized[...]
        while true {
            s = s.drop(while: { $0.isWhitespace })
            if s.hasPrefix("--") {
                if let nl = s.firstIndex(of: "\n") {
                    s = s[s.index(after: nl)...]
                } else {
                    s = s[s.endIndex...]
                    break
                }
            } else if s.hasPrefix("/*") {
                if let close = s.range(of: "*/") {
                    s = s[close.upperBound...]
                } else {
                    break
                }
            } else {
                break
            }
        }
        return s.hasPrefix(".")
    }

    private func runSQLite(dbPath: String, sql: String) async throws -> String {
        if Self.containsSQLiteDotCommand(sql) {
            throw NSError(
                domain: "DatabaseStudio",
                code: 403,
                userInfo: [NSLocalizedDescriptionKey: "Security: SQLite dot-commands (e.g. .shell, .system, .read) are not allowed."]
            )
        }
        let result = try await SafeProcessRunner.runAsync(
            executablePath: "/usr/bin/sqlite3",
            arguments: ["-safe", "-header", "-column", dbPath, sql],
            timeout: 30
        )
        if result.timedOut {
            throw NSError(domain: "DatabaseStudio", code: 124, userInfo: [NSLocalizedDescriptionKey: "sqlite3 query timed out (30s limit)"])
        }
        let out = String(data: result.stdout, encoding: .utf8) ?? ""
        let err = String(data: result.stderr, encoding: .utf8) ?? ""
        if result.terminationStatus != 0 {
            throw NSError(domain: "DatabaseStudio", code: Int(result.terminationStatus), userInfo: [NSLocalizedDescriptionKey: err.isEmpty ? "sqlite3 error" : err])
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "✅ Query executed successfully (0 rows returned)." : out
    }
}

struct ToolExecution: Identifiable {
    let id = UUID()
    let toolName: String
    let params: [String: Any]
    let result: String
    let success: Bool
    let duration: TimeInterval
    let timestamp = Date()
}

enum ToolBoxError: LocalizedError {
    case toolNotFound(String)
    case invalidParams(String)
    case executionFailed(String)
    
    var errorDescription: String? {
        switch self {
        case .toolNotFound(let name): return "Tool not found: \(name)"
        case .invalidParams(let msg): return "Invalid parameters: \(msg)"
        case .executionFailed(let msg): return "Execution failed: \(msg)"
        }
    }
}

// MARK: - Built-in Tools

struct AttachmentReadTool: AgentTool {
    let name = "attachment_read"
    let description = "Read specific pages, worksheet/table slices, line ranges, OCR text, or keyword matches from any staged attachment in ~/.microcode/attachments or workspace file (supports PDF digital & scanned OCR, DOCX, XLSX, PPTX, RTF/ODT/DOC/HTML/EPUB, CSV/TSV including Thai Windows-874/TIS-620, SQLite, Parquet, Jupyter .ipynb, Images, Audio/Video, Archives, and Folders)."
    let parameters = [
        ToolParameter(name: "path", type: "string", description: "Staged attachment path (from ATTACHED FILES MANIFEST) or workspace file path", required: true),
        ToolParameter(name: "page_start", type: "integer", description: "Optional 1-based starting page/slide number (for PDF or PPTX)", required: false),
        ToolParameter(name: "page_end", type: "integer", description: "Optional 1-based ending page/slide number (for PDF or PPTX)", required: false),
        ToolParameter(name: "sheet", type: "string", description: "Optional worksheet name (for XLSX) or table name (for SQLite)", required: false),
        ToolParameter(name: "start_line", type: "integer", description: "Optional 1-based starting row or line number", required: false),
        ToolParameter(name: "end_line", type: "integer", description: "Optional 1-based ending row or line number", required: false),
        ToolParameter(name: "query", type: "string", description: "Optional case-insensitive keyword/phrase to search across the entire document, workbook, or table", required: false),
        ToolParameter(name: "ocr", type: "boolean", description: "Set true to force Apple Vision ANE OCR on scanned PDF pages or images", required: false)
    ]

    func execute(params: [String: Any]) async throws -> String {
        guard let rawPath = params["path"] as? String, !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolBoxError.invalidParams("path is required")
        }
        let resolvedPath = NSString(string: rawPath).expandingTildeInPath
        let allowedInVault = WorkspacePathPolicy.contains(resolvedPath, in: UniversalAttachmentEngine.vaultRootDirectory.path)
        let wsRoot = await MainActor.run { AgentToolBox.shared.effectiveWorkspaceRoot }
        let allowedInWorkspace = (wsRoot != nil && !(wsRoot!.isEmpty))
            ? WorkspacePathPolicy.contains(resolvedPath, in: wsRoot!)
            : false
        guard allowedInVault || allowedInWorkspace else {
            throw ToolBoxError.executionFailed("Security Policy: attachment_read only permits staged attachments in ~/.microcode/attachments or files inside the active workspace ('\(rawPath)' denied).")
        }

        let pageStart = (params["page_start"] as? Int) ?? (params["page"] as? Int)
        let pageEnd = (params["page_end"] as? Int) ?? pageStart
        let sheet = params["sheet"] as? String
        let rowStart = params["row_start"] as? Int
        let rowEnd = params["row_end"] as? Int
        let startLine = params["start_line"] as? Int
        let endLine = params["end_line"] as? Int
        let query = params["query"] as? String
        let forceOCR = (params["ocr"] as? Bool) ?? false

        return await UniversalAttachmentEngine.shared.readAttachmentSlice(
            path: resolvedPath,
            pageStart: pageStart,
            pageEnd: pageEnd,
            sheet: sheet,
            rowStart: rowStart,
            rowEnd: rowEnd,
            startLine: startLine,
            endLine: endLine,
            query: query,
            forceOCR: forceOCR
        )
    }
}

struct FileReadTool: AgentTool {
    let name = "file_read"
    let description = "Read the contents of a file at the given path (supports code, text, Markdown, CSV/TSV, PDF, DOCX, XLSX, PPTX, SQLite, Parquet, .ipynb, archives, media, and image OCR). Supports optional start_line and end_line for targeted inspection."
    let parameters = [
        ToolParameter(name: "path", type: "string", description: "Absolute or relative file path to read", required: true),
        ToolParameter(name: "start_line", type: "integer", description: "Optional starting line number (1-based) to read a specific slice", required: false),
        ToolParameter(name: "end_line", type: "integer", description: "Optional ending line number (1-based) to read a specific slice", required: false)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        guard let path = params["path"] as? String else {
            throw ToolBoxError.invalidParams("path is required")
        }
        let expandedPath = NSString(string: path).expandingTildeInPath
        let url = URL(fileURLWithPath: expandedPath)
        let ext = url.pathExtension.lowercased()
        let lowerName = url.lastPathComponent.lowercased()

        let startParam = (params["start_line"] as? Int) ?? (params["offset"] as? Int) ?? (params["StartLine"] as? Int)
        let endParam = (params["end_line"] as? Int) ?? (params["limit"] as? Int) ?? (params["EndLine"] as? Int)
        let pageStart = (params["page_start"] as? Int) ?? (params["page"] as? Int)
        let pageEnd = (params["page_end"] as? Int) ?? pageStart
        let sheet = params["sheet"] as? String
        let query = params["query"] as? String
        let forceOCR = (params["ocr"] as? Bool) ?? false

        var isDir: ObjCBool = false
        let existsOnDisk = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        let sidecarMetaExists = FileManager.default.fileExists(atPath: url.path + ".meta.json")

        if (existsOnDisk && isDir.boolValue) || (!existsOnDisk && sidecarMetaExists) {
            return await UniversalAttachmentEngine.shared.readAttachmentSlice(
                path: url.path,
                pageStart: pageStart,
                pageEnd: pageEnd,
                sheet: sheet,
                startLine: startParam,
                endLine: endParam,
                query: query,
                forceOCR: forceOCR
            )
        }

        let richContainerExtensions: Set<String> = [
            "pdf", "docx", "xlsx", "pptx", "rtf", "rtfd", "doc", "odt", "epub",
            "ipynb", "sqlite", "sqlite3", "db", "parquet",
            "zip", "tar", "gz", "tgz", "bz2", "xz",
            "mp3", "wav", "m4a", "aac", "flac", "ogg",
            "mp4", "mov", "m4v", "webm", "avi", "mkv",
            "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "svg", "bmp", "tiff", "tif", "icns"
        ]
        if richContainerExtensions.contains(ext) || lowerName.hasSuffix(".tar.gz") || lowerName.hasSuffix(".tar.bz2") || lowerName.hasSuffix(".tar.xz") {
            let imageExts: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "svg", "bmp", "tiff", "tif", "icns"]
            let shouldForceOCR = forceOCR || imageExts.contains(ext)
            return await UniversalAttachmentEngine.shared.readAttachmentSlice(
                path: url.path,
                pageStart: pageStart,
                pageEnd: pageEnd,
                sheet: sheet,
                startLine: startParam,
                endLine: endParam,
                query: query,
                forceOCR: shouldForceOCR
            )
        }
        
        let attr = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attr?[.size] as? NSNumber)?.int64Value ?? 0
        if fileSize > 20 * 1024 * 1024 {
            // Safe chunked reading: file is over 20MB, don't read entire string into memory
            if let handle = try? FileHandle(forReadingFrom: url) {
                defer { try? handle.close() }
                let data = handle.readData(ofLength: 2 * 1024 * 1024)
                let chunk = UniversalAttachmentEngine.decodeTextSmart(data)?.text
                    ?? String(data: data, encoding: .utf8)
                    ?? String(data: data, encoding: .isoLatin1)
                    ?? ""
                let formatted = ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
                return chunk + "\n\n... (file size is \(formatted). Truncated at 2MB preview to prevent memory exhaustion; use attachment_read with start_line/end_line or query for targeted paging.)"
            }
        }
        
        do {
            let content = try String(contentsOf: url, encoding: .utf8)
            return await formatFileReadContent(content, params: params, fileName: url.lastPathComponent, fullPath: url.path)
        } catch {
            // Smart encoding fallback (UTF-16, Thai Windows-874/TIS-620, strict CP1252) or honest binary signature metadata
            if let rawData = try? Data(contentsOf: url, options: .mappedIfSafe) {
                if let smartDecoded = UniversalAttachmentEngine.decodeTextSmart(rawData) {
                    return await formatFileReadContent(smartDecoded.text, params: params, fileName: url.lastPathComponent, fullPath: url.path)
                }
                return await UniversalAttachmentEngine.shared.readAttachmentSlice(path: url.path)
            }
            throw error
        }
    }
    
    @MainActor
    private func formatFileReadContent(_ content: String, params: [String: Any], fileName: String, fullPath: String) -> String {
        let lines = content.components(separatedBy: "\n")
        let totalLines = lines.count
        let contentHash = content.hashValue
        
        let startParam = (params["start_line"] as? Int) ?? (params["offset"] as? Int) ?? (params["StartLine"] as? Int)
        let endParam = (params["end_line"] as? Int) ?? (params["limit"] as? Int) ?? (params["EndLine"] as? Int)
        
        if let start = startParam {
            let startIdx = max(0, start - 1)
            let endIdx: Int
            if let end = endParam {
                endIdx = min(totalLines, max(startIdx, end))
            } else {
                endIdx = min(totalLines, startIdx + 400)
            }
            if startIdx < totalLines {
                let slice = lines[startIdx..<endIdx]
                let formatted = slice.enumerated().map { "\(startIdx + $0.offset + 1): \($0.element)" }.joined(separator: "\n")
                let fullOutput = "[File: \(fileName) | Lines \(startIdx + 1)-\(endIdx) of \(totalLines)]\n\n\(formatted)"
                let estTokens = TokenOptimizer.shared.estimateTokens(fullOutput)
                if let dedupStub = TokenOptimizer.shared.checkDuplicateFileRead(
                    path: fullPath,
                    startLine: startIdx + 1,
                    endLine: endIdx,
                    contentHash: contentHash,
                    lineCount: totalLines,
                    fullTokenEstimate: estTokens
                ) {
                    return dedupStub
                }
                return fullOutput
            }
        }
        
        // Check whole-file duplicate read within the active run
        let rawTokenEst = TokenOptimizer.shared.estimateTokens(content)
        if let dedupStub = TokenOptimizer.shared.checkDuplicateFileRead(
            path: fullPath,
            startLine: 1,
            endLine: totalLines,
            contentHash: contentHash,
            lineCount: totalLines,
            fullTokenEstimate: rawTokenEst
        ) {
            return dedupStub
        }
        
        // TokenMem Layer 4: AST Structural Skeleton Windowing for large files read without start_line/end_line
        let isLocalLLMActive = (AppState.shared?.aiProvider.lowercased() == "local")
        let maxUnwindowed = isLocalLLMActive
            ? min(180, TokenOptimizer.shared.mode.maxUnwindowedFileLines)
            : TokenOptimizer.shared.mode.maxUnwindowedFileLines
        if totalLines > maxUnwindowed {
            let headCount = min(isLocalLLMActive ? 110 : 300, maxUnwindowed - (isLocalLLMActive ? 50 : 80))
            let tailCount = isLocalLLMActive ? 50 : 80
            let headSlice = lines.prefix(headCount).enumerated().map { "\($0.offset + 1): \($0.element)" }.joined(separator: "\n")
            let tailSlice = lines.suffix(tailCount).enumerated().map { "\(totalLines - tailCount + $0.offset + 1): \($0.element)" }.joined(separator: "\n")
            
            // Extract structural declarations (struct/class/enum/func/MARK) with exact line numbers from the middle section
            let middleRange = headCount..<(totalLines - tailCount)
            var outlineLines: [String] = []
            for idx in middleRange {
                let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("func ") || trimmed.hasPrefix("private func ") || trimmed.hasPrefix("public func ") ||
                   trimmed.hasPrefix("internal func ") || trimmed.hasPrefix("static func ") || trimmed.hasPrefix("mutating func ") ||
                   trimmed.hasPrefix("struct ") || trimmed.hasPrefix("class ") || trimmed.hasPrefix("enum ") ||
                   trimmed.hasPrefix("protocol ") || trimmed.hasPrefix("extension ") || trimmed.hasPrefix("actor ") ||
                   trimmed.hasPrefix("// MARK:") || trimmed.hasPrefix("def ") || trimmed.hasPrefix("async def ") ||
                   trimmed.hasPrefix("fn ") || trimmed.hasPrefix("pub fn ") || trimmed.hasPrefix("pub struct ") ||
                   trimmed.hasPrefix("impl ") || trimmed.hasPrefix("export function ") || trimmed.hasPrefix("export class ") {
                    outlineLines.append("  L\(idx + 1): \(trimmed)")
                    if outlineLines.count >= 120 { break }
                }
            }
            let outlineBlock = outlineLines.isEmpty
                ? "... [\(totalLines - headCount - tailCount) lines omitted: lines \(headCount + 1)-\(totalLines - tailCount)] ..."
                : "[TokenMem AST Symbol Index for lines \(headCount + 1)-\(totalLines - tailCount) — pass start_line & end_line to file_read to inspect any symbol body]:\n" + outlineLines.joined(separator: "\n")
            
            let windowedOutput = """
            [File: \(fileName) | Total \(totalLines) lines. Showing lines 1-\(headCount), AST Symbol Index for lines \(headCount + 1)-\(totalLines - tailCount), and tail lines \(totalLines - tailCount + 1)-\(totalLines).]
            
            \(headSlice)
            
            \(outlineBlock)
            
            \(tailSlice)
            """
            let windowedTokens = TokenOptimizer.shared.estimateTokens(windowedOutput)
            TokenOptimizer.shared.recordToolFoldingSavings(savedTokens: max(0, rawTokenEst - windowedTokens))
            return windowedOutput
        }
        
        return FileReadLineFormatter.formatWholeFile(
            content: content,
            fileName: fileName,
            maxChars: 2_000_000
        )
    }
}

// MARK: - Vision & Multimodal Tools

struct InspectImageTool: AgentTool {
    let name = "inspect_image"
    let description = "Inspect and analyze an image file (PNG, JPG, WebP, SVG, HEIC). Uses Apple Neural Engine OCR & Vision to extract all text, UI code, layout boxes, and scene elements for any AI model."
    let parameters = [
        ToolParameter(name: "path", type: "string", description: "Absolute or relative file path to the image", required: true),
        ToolParameter(name: "query", type: "string", description: "Optional specific question or visual focus to inspect (e.g. 'check UI alignment', 'extract text', 'find error message')", required: false)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        guard let path = params["path"] as? String else {
            throw ToolBoxError.invalidParams("path is required")
        }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return "Error: Image file not found at '\(path)'"
        }
        
        guard let data = try? Data(contentsOf: url) else {
            return "Error: Unable to read image data at '\(url.lastPathComponent)'"
        }
        
        let query = params["query"] as? String
        let visionResult = await AppleVisionEngine.shared.analyzeImage(data: data, filename: url.lastPathComponent)
        
        var output = visionResult.formattedSummary
        if let q = query, !q.isEmpty {
            output += "\n\n[Query Focus]: \(q)"
        }
        return output
    }
}

struct ExtractPDFTool: AgentTool {
    let name = "extract_pdf"
    let description = "Extract full text, page count, and document metadata from a PDF document."
    let parameters = [
        ToolParameter(name: "path", type: "string", description: "Absolute or relative file path to the PDF", required: true),
        ToolParameter(name: "page", type: "integer", description: "Optional 1-based page number to extract (default is all pages)", required: false)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        guard let path = params["path"] as? String else {
            throw ToolBoxError.invalidParams("path is required")
        }
        let url = URL(fileURLWithPath: path)
        guard let doc = PDFDocument(url: url) else {
            return "Error: Unable to open PDF document at '\(path)'"
        }
        
        let totalPages = doc.pageCount
        var extracted = ""
        
        if let specificPage = params["page"] as? Int, specificPage >= 1 && specificPage <= totalPages {
            if let page = doc.page(at: specificPage - 1), let text = page.string {
                extracted = "--- [Page \(specificPage) of \(totalPages)] ---\n\(text)"
            }
        } else {
            for i in 0..<totalPages {
                if let page = doc.page(at: i), let text = page.string {
                    extracted += "--- [Page \(i + 1) of \(totalPages)] ---\n\(text)\n\n"
                }
            }
        }
        
        if extracted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "[PDF: \(url.lastPathComponent)] Document has \(totalPages) page(s), but contains no extractable text (it may be scanned/rasterized)."
        }
        
        if extracted.count > 15000 {
            return String(extracted.prefix(15000)) + "\n\n... (Output truncated at 15K chars, total pages: \(totalPages))"
        }
        
        return "[PDF: \(url.lastPathComponent) (\(totalPages) pages)]\n\n\(extracted)"
    }
}

private enum OfficialDocumentToolSupport {
    static let sharedParameters: [ToolParameter] = [
        ToolParameter(name: "path", type: "string", description: "Output file path (e.g. 'reports/Q4_Report.pdf' or 'docs/Memo_2569.docx')", required: true),
        ToolParameter(name: "template", type: "string", description: "Document template: Corporate ('corporate_report', 'corporate_memo', 'corporate_letter', 'corporate_invoice') or Thai Government Saraban ('thai_gov_memo' บันทึกข้อความ, 'thai_gov_external' หนังสือภายนอก, 'thai_gov_announcement' ประกาศ/คำสั่ง, 'thai_gov_report' รายงานราชการ). Auto-detected if omitted.", required: false),
        ToolParameter(name: "markdown", type: "string", description: "Markdown document body (supports pipe tables with alignments, :::kpi cards, :::totals VAT summary box, headings, lists, code blocks). Optional if source_path is provided.", required: false),
        ToolParameter(name: "source_path", type: "string", description: "Existing .md or .txt file path to render (optional if markdown is provided)", required: false),
        ToolParameter(name: "title", type: "string", description: "Official document title / เรื่อง (e.g. 'รายงานสรุปผู้บริหาร' or 'ใบเสนอราคา' or 'ขออนุมัติงบประมาณ...')", required: false),
        ToolParameter(name: "subtitle", type: "string", description: "Subtitle or English banner (e.g. 'QUOTATION' or 'Executive Audit Q4/2569')", required: false),
        ToolParameter(name: "organization", type: "string", description: "Issuing company or government agency (ส่วนราชการ / ชื่อบริษัท)", required: false),
        ToolParameter(name: "org_address", type: "string", description: "Organization address (ที่ตั้งสำนักงาน / ส่วนราชการ)", required: false),
        ToolParameter(name: "org_contact", type: "string", description: "Contact details (โทร. / อีเมล / เว็บไซต์)", required: false),
        ToolParameter(name: "tax_id", type: "string", description: "Corporate Tax ID (เลขประจำตัวผู้เสียภาษี 13 หลัก)", required: false),
        ToolParameter(name: "document_number", type: "string", description: "Official reference number (ที่ / เลขที่เอกสาร e.g. 'อว 0601/124' or 'QT-2026-0042')", required: false),
        ToolParameter(name: "document_date", type: "string", description: "Document date (e.g. '10 ธันวาคม 2569' or '2026-12-10')", required: false),
        ToolParameter(name: "sender", type: "string", description: "Sender / department (จาก / ฝ่ายเจ้าของเรื่อง)", required: false),
        ToolParameter(name: "recipient", type: "string", description: "Recipient / Bill To (เรียน / ชื่อลูกค้า)", required: false),
        ToolParameter(name: "recipient_address", type: "string", description: "Recipient or customer address / tax ID", required: false),
        ToolParameter(name: "reference", type: "string", description: "Reference / validity (อ้างถึง / เงื่อนไขยืนราคา)", required: false),
        ToolParameter(name: "attachments", type: "string", description: "Attachments list (สิ่งที่ส่งมาด้วย)", required: false),
        ToolParameter(name: "classification", type: "string", description: "Classification or urgency stamp (e.g. 'CONFIDENTIAL', 'INTERNAL', 'ลับ', 'ด่วนที่สุด')", required: false),
        ToolParameter(name: "signatory_name", type: "string", description: "Primary signatory full name (ชื่อ-นามสกุลผู้ลงนาม)", required: false),
        ToolParameter(name: "signatory_title", type: "string", description: "Primary signatory role/title (ตำแหน่งผู้ลงนาม)", required: false),
        ToolParameter(name: "closing_phrase", type: "string", description: "Closing salutation (e.g. 'ขอแสดงความนับถือ' or 'ขอแสดงความนับถืออย่างสูง')", required: false),
        ToolParameter(name: "countersign_name", type: "string", description: "Second signatory name for dual-signature quotations/contracts", required: false),
        ToolParameter(name: "countersign_title", type: "string", description: "Second signatory title for dual-signature quotations/contracts", required: false),
        ToolParameter(name: "accent_color", type: "string", description: "Corporate accent hex color (default '#1E3A5F' formal navy; ignored on Thai gov templates)", required: false),
        ToolParameter(name: "thai_numerals", type: "boolean", description: "Convert digits to Thai numerals (๐-๙) for official Thai government documents (default false)", required: false),
        ToolParameter(name: "language", type: "string", description: "Primary language ('th' or 'en'; auto-detected if omitted)", required: false)
    ]

    static func resolveMarkdown(from params: [String: Any]) throws -> String {
        var markdownBody = (params["markdown"] as? String) ?? (params["content"] as? String) ?? ""
        if markdownBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let srcPath = params["source_path"] as? String, !srcPath.isEmpty {
            let srcURL = URL(fileURLWithPath: srcPath)
            markdownBody = try String(contentsOf: srcURL, encoding: .utf8)
        }
        guard !markdownBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolBoxError.invalidParams("Provide either 'markdown' content or a non-empty 'source_path' file.")
        }
        return markdownBody
    }

    static func parseOptions(from params: [String: Any], markdown: String) -> OfficialDocumentOptions {
        func str(_ keys: String...) -> String? {
            for k in keys {
                if let v = params[k] as? String {
                    let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { return t }
                }
            }
            return nil
        }
        func boolVal(_ key: String) -> Bool {
            if let b = params[key] as? Bool { return b }
            if let s = params[key] as? String { return ["true", "1", "yes"].contains(s.lowercased()) }
            if let n = params[key] as? Int { return n != 0 }
            return false
        }

        let title = str("title", "subject")
        let template = OfficialDocumentTemplate.resolve(str("template", "doc_type", "style"), markdown: markdown, title: title ?? "")

        return OfficialDocumentOptions(
            template: template,
            title: title,
            subtitle: str("subtitle"),
            organization: str("organization", "org_name", "company", "agency"),
            orgAddress: str("org_address", "address"),
            orgContact: str("org_contact", "contact", "phone"),
            taxId: str("tax_id"),
            documentNumber: str("document_number", "document_id", "doc_number", "ref_no"),
            documentDate: str("document_date", "doc_date", "date"),
            sender: str("sender", "from"),
            recipient: str("recipient", "to", "customer"),
            recipientAddress: str("recipient_address", "customer_address"),
            reference: str("reference", "ref"),
            attachments: str("attachments", "enclosures"),
            classification: str("classification", "urgency"),
            signatoryName: str("signatory_name", "signer_name"),
            signatoryTitle: str("signatory_title", "signer_title"),
            closingPhrase: str("closing_phrase", "closing"),
            countersignName: str("countersign_name"),
            countersignTitle: str("countersign_title"),
            accentHex: str("accent_color", "accent"),
            thaiNumerals: boolVal("thai_numerals"),
            language: str("language", "lang")
        )
    }
}

struct ExportPDFTool: AgentTool {
    let name = "export_pdf"
    let description = "Generate a publication-grade ISO A4 vector PDF for both Thai Government official documents (Saraban standard: บันทึกข้อความ, หนังสือภายนอก, ประกาศ/คำสั่ง, รายงานราชการ using TH Sarabun New 16pt) and Private Corporate documents (Reports, Memos/SOPs, Business Letters, Quotations/Invoices with VAT summary boxes), with proportional vector tables, repeating multi-page headers, and Thai/English typography."
    let parameters = OfficialDocumentToolSupport.sharedParameters

    func execute(params: [String: Any]) async throws -> String {
        let rawOut = (params["path"] as? String) ?? (params["output_path"] as? String) ?? ""
        guard !rawOut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolBoxError.invalidParams("path (output .pdf path) is required")
        }
        var outputURL = URL(fileURLWithPath: rawOut)
        if outputURL.pathExtension.lowercased() != "pdf" {
            outputURL = outputURL.appendingPathExtension("pdf")
        }

        let markdownBody = try OfficialDocumentToolSupport.resolveMarkdown(from: params)
        let options = OfficialDocumentToolSupport.parseOptions(from: params, markdown: markdownBody)

        let pageCount = try OfficialDocumentPDFRenderer.render(
            markdown: markdownBody,
            options: options,
            to: outputURL
        )

        let outPath = outputURL.path
        let finalURL = outputURL
        await MainActor.run {
            PreviewHotReloadEngine.shared.notifyFileSaved(path: outPath, content: "", source: "Agent")
            PreviewDockService.shared.openFile(url: finalURL, makeActive: true)
            AppState.shared?.showPreviewInspector()
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: outputURL.path)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let sizeStr = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "✅ Exported official A4 PDF [\(options.template.rawValue)] to \(outputURL.path) (\(pageCount) page\(pageCount == 1 ? "" : "s"), \(sizeStr)) and opened in Preview."
    }
}

struct ExportDOCXTool: AgentTool {
    let name = "export_docx"
    let description = "Generate a native Microsoft Word (.docx) OOXML document for both Thai Government official documents (Saraban A4 margins 3/2/2.5/2cm, TH Sarabun New 16pt with Thai Complex Script sizing, 2.5cm indents) and Private Corporate documents (Reports, Memos, Letters, Quotations/Invoices) with real Word bordered tables and signature blocks."
    let parameters = OfficialDocumentToolSupport.sharedParameters

    func execute(params: [String: Any]) async throws -> String {
        let rawOut = (params["path"] as? String) ?? (params["output_path"] as? String) ?? ""
        guard !rawOut.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolBoxError.invalidParams("path (output .docx path) is required")
        }
        var outputURL = URL(fileURLWithPath: rawOut)
        if outputURL.pathExtension.lowercased() != "docx" {
            outputURL = outputURL.appendingPathExtension("docx")
        }

        let markdownBody = try OfficialDocumentToolSupport.resolveMarkdown(from: params)
        let options = OfficialDocumentToolSupport.parseOptions(from: params, markdown: markdownBody)

        let result = try OfficialDocumentDOCXExporter.export(
            markdown: markdownBody,
            options: options,
            to: outputURL
        )

        let outPath = outputURL.path
        await MainActor.run {
            PreviewHotReloadEngine.shared.notifyFileSaved(path: outPath, content: "", source: "Agent")
        }

        let sizeStr = ByteCountFormatter.string(fromByteCount: result.byteCount, countStyle: .file)
        return "✅ Exported native Word DOCX [\(options.template.rawValue)] to \(result.path) (\(sizeStr), \(result.blockCount) blocks)."
    }
}

struct FileWriteTool: AgentTool {
    let name = "file_write"
    let description = "Write content to a file, creating it if it doesn't exist"
    let parameters = [
        ToolParameter(name: "path", type: "string", description: "Absolute file path to write", required: true),
        ToolParameter(name: "content", type: "string", description: "Full content to write to the file", required: true)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        guard let path = params["path"] as? String,
              let content = params["content"] as? String else {
            throw ToolBoxError.invalidParams("path and content are required")
        }
        let url = URL(fileURLWithPath: path)
        // Create parent directories if needed
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
        await MainActor.run {
            PreviewHotReloadEngine.shared.notifyFileSaved(path: url.path, content: content, source: "Agent")
        }
        return "✅ Written \(content.count) chars to \(url.lastPathComponent)"
    }
}

enum FileEditMatchResult {
    case updated(String)
    case notFound
    case ambiguous(Int)
}

/// Fast, zero-subprocess Post-Edit Structural & LSP Diagnostic Verifier
@MainActor
enum PostEditSyntaxVerifier {
    private static let braceCheckedExtensions: Set<String> = [
        "swift", "rs", "ts", "tsx", "js", "jsx", "go", "c", "cpp", "h", "hpp",
        "m", "mm", "java", "kt", "cs", "ar"
    ]

    static func verify(content: String, filePath: String) async -> String {
        let url = URL(fileURLWithPath: filePath).standardizedFileURL
        let ext = url.pathExtension.lowercased()
        var warnings: [String] = []

        // 1. Check for unresolved git conflict markers
        if content.contains("\n<<<<<<< ") || content.hasPrefix("<<<<<<< ") || content.contains("\n>>>>>>> ") {
            warnings.append("Unresolved merge conflict markers (`<<<<<<<` / `>>>>>>>`) detected.")
        }

        // 2. JSON strict syntax validation
        if ext == "json", let data = content.data(using: .utf8) {
            do {
                _ = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            } catch {
                warnings.append("Invalid JSON syntax: \(error.localizedDescription)")
            }
        }

        // 3. Fast lexical brace/paren/bracket balance check for C-family / Swift / Rust / TS files
        if braceCheckedExtensions.contains(ext), content.utf8.count <= 512_000 {
            if let balanceIssue = checkDelimiterBalance(content) {
                warnings.append(balanceIssue)
            }
        }

        // 4. Live Post-Edit LSP Sync (`didOpen`/`didChange` + `didSave`) & Fresh Diagnostics (Severity 1 = Error)
        if let freshDiags = await LSPManager.shared.syncAndAwaitFreshDiagnostics(
            fileURL: url,
            content: content,
            timeoutMs: 220,
            startServerIfNeeded: false
        ) {
            let errors = freshDiags.filter { $0.severity == 1 }
            if !errors.isEmpty {
                let preview = errors.prefix(4).map { d in
                    "Line \(d.range.start.line + 1): \(d.message)"
                }.joined(separator: "; ")
                warnings.append("LSP Errors (\(errors.count)): \(preview)")
            }
        }

        guard !warnings.isEmpty else {
            return ""
        }
        return "\n⚠️ [Post-Edit Syntax/LSP Check on \(url.lastPathComponent)]: " + warnings.joined(separator: " | ") + " — Please inspect and fix immediately."
    }

    private static func checkDelimiterBalance(_ source: String) -> String? {
        var stack: [(char: Character, line: Int)] = []
        let chars = Array(source)
        let count = chars.count
        var i = 0
        var line = 1

        while i < count {
            let c = chars[i]
            if c == "\n" {
                line += 1
                i += 1
                continue
            }
            // Skip line comments //
            if c == "/", i + 1 < count, chars[i + 1] == "/" {
                i += 2
                while i < count && chars[i] != "\n" { i += 1 }
                continue
            }
            // Skip block comments /* ... */
            if c == "/", i + 1 < count, chars[i + 1] == "*" {
                i += 2
                while i + 1 < count && !(chars[i] == "*" && chars[i + 1] == "/") {
                    if chars[i] == "\n" { line += 1 }
                    i += 1
                }
                i += 2
                continue
            }
            // Skip triple-quoted or single-line strings
            if c == "\"" {
                if i + 2 < count && chars[i + 1] == "\"" && chars[i + 2] == "\"" {
                    i += 3
                    while i + 2 < count && !(chars[i] == "\"" && chars[i + 1] == "\"" && chars[i + 2] == "\"") {
                        if chars[i] == "\\" {
                            i += 2
                            continue
                        }
                        if chars[i] == "\n" { line += 1 }
                        i += 1
                    }
                    i += 3
                    continue
                } else {
                    i += 1
                    while i < count && chars[i] != "\"" && chars[i] != "\n" {
                        if chars[i] == "\\" {
                            i += 2
                            continue
                        }
                        i += 1
                    }
                    if i < count && chars[i] == "\"" { i += 1 }
                    continue
                }
            }
            // Check structural delimiters (focus on curly braces `{}` which are unambiguous across regex/char literals)
            if c == "{" {
                stack.append((c, line))
            } else if c == "}" {
                if stack.isEmpty {
                    return "Unexpected closing '}' at line \(line) (no matching '{')"
                }
                _ = stack.removeLast()
            }
            i += 1
        }

        if let unclosed = stack.last {
            return "Unclosed '\(unclosed.char)' opened at line \(unclosed.line) (\(stack.count) unclosed brace(s) at EOF)"
        }
        return nil
    }
}

func smartReplaceInContent(_ content: String, oldText rawOld: String, newText rawNew: String) -> FileEditMatchResult {
    // Strip accidental line number prefixes (e.g. "123: ") if model copied from file_read
    func stripLineNumberPrefixes(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        let nonEmpty = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !nonEmpty.isEmpty else { return text }
        let allHaveLineNums = nonEmpty.allSatisfy {
            $0.range(of: #"^\s*\d+:\s?"#, options: .regularExpression) != nil
        }
        guard allHaveLineNums else { return text }
        return lines.map {
            $0.replacingOccurrences(of: #"^\s*\d+:\s?"#, with: "", options: .regularExpression)
        }.joined(separator: "\n")
    }

    func leadingWhitespace(of line: String) -> String {
        var prefix = ""
        for ch in line {
            if ch == " " || ch == "\t" {
                prefix.append(ch)
            } else {
                break
            }
        }
        return prefix
    }

    /// Re-indents `replacementLines` so its base indentation matches `targetLines` relative to `oldLines`.
    func reindentReplacementLines(
        _ replacementLines: [String],
        oldLines: [String],
        matchedTargetLines: ArraySlice<String>
    ) -> [String] {
        guard let firstNonEmptyIdx = oldLines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
              let targetFirstLine = matchedTargetLines.dropFirst(firstNonEmptyIdx).first ?? matchedTargetLines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else {
            return replacementLines
        }
        let sourceIndent = leadingWhitespace(of: oldLines[firstNonEmptyIdx])
        let targetIndent = leadingWhitespace(of: targetFirstLine)
        guard sourceIndent != targetIndent else { return replacementLines }

        return replacementLines.map { line in
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                return ""
            }
            if !sourceIndent.isEmpty && line.hasPrefix(sourceIndent) {
                return targetIndent + String(line.dropFirst(sourceIndent.count))
            } else if sourceIndent.isEmpty {
                return targetIndent + line
            }
            return line
        }
    }
    
    let oldText = stripLineNumberPrefixes(rawOld.replacingOccurrences(of: "\r\n", with: "\n"))
    let newText = stripLineNumberPrefixes(rawNew.replacingOccurrences(of: "\r\n", with: "\n"))
    let normalizedContent = content.replacingOccurrences(of: "\r\n", with: "\n")
    
    // Tier 1: Exact substring match
    var searchRange = normalizedContent.startIndex..<normalizedContent.endIndex
    var exactRanges: [Range<String.Index>] = []
    while let range = normalizedContent.range(of: oldText, range: searchRange) {
        exactRanges.append(range)
        searchRange = range.upperBound..<normalizedContent.endIndex
    }
    if exactRanges.count == 1, let range = exactRanges.first {
        var result = normalizedContent
        result.replaceSubrange(range, with: newText)
        return .updated(result)
    } else if exactRanges.count > 1 {
        return .ambiguous(exactRanges.count)
    }
    
    let contentLines = normalizedContent.components(separatedBy: "\n")
    let oldLines = oldText.components(separatedBy: "\n")
    let replacementLines = newText.components(separatedBy: "\n")
    guard !oldLines.isEmpty, oldLines.count <= contentLines.count else {
        return .notFound
    }
    
    // Tier 2: Trailing-whitespace-normalized line match
    let rtrimmedOld = oldLines.map { $0.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression) }
    var matchedIndices: [Int] = []
    let maxStart = contentLines.count - oldLines.count
    for startIdx in 0...maxStart {
        var matches = true
        for offset in 0..<oldLines.count {
            let candidate = contentLines[startIdx + offset].replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            if candidate != rtrimmedOld[offset] {
                matches = false
                break
            }
        }
        if matches {
            matchedIndices.append(startIdx)
        }
    }
    if matchedIndices.count == 1, let matchStart = matchedIndices.first {
        var updatedLines = contentLines
        updatedLines.replaceSubrange(matchStart..<(matchStart + oldLines.count), with: replacementLines)
        return .updated(updatedLines.joined(separator: "\n"))
    } else if matchedIndices.count > 1 {
        return .ambiguous(matchedIndices.count)
    }
    
    // Tier 3a: Indentation-insensitive match with automatic target indentation preservation
    let trimmedOld = oldLines.map { $0.trimmingCharacters(in: .whitespaces) }
    if trimmedOld.contains(where: { !$0.isEmpty }) {
        for startIdx in 0...maxStart {
            var matches = true
            for offset in 0..<oldLines.count {
                let candidate = contentLines[startIdx + offset].trimmingCharacters(in: .whitespaces)
                if candidate != trimmedOld[offset] {
                    matches = false
                    break
                }
            }
            if matches {
                matchedIndices.append(startIdx)
            }
        }
    }
    
    if matchedIndices.count == 1, let matchStart = matchedIndices.first {
        var updatedLines = contentLines
        let matchRange = matchStart..<(matchStart + oldLines.count)
        let reindented = reindentReplacementLines(replacementLines, oldLines: oldLines, matchedTargetLines: contentLines[matchRange])
        updatedLines.replaceSubrange(matchRange, with: reindented)
        return .updated(updatedLines.joined(separator: "\n"))
    } else if matchedIndices.count > 1 {
        return .ambiguous(matchedIndices.count)
    }

    // Tier 3b: Blank-line-collapsed & Fuzzy Context Anchor match
    // Handles cases where the model omitted/added blank lines inside old_text or had minor drift on 1 interior line.
    let oldNonEmpty = trimmedOld.filter { !$0.isEmpty }
    if oldNonEmpty.count >= 2 {
        let contentTrimmed = contentLines.map { $0.trimmingCharacters(in: .whitespaces) }
        // Map each non-empty line in contentLines to its original line index
        var nonEmptyContent: [(lineIdx: Int, text: String)] = []
        nonEmptyContent.reserveCapacity(contentLines.count)
        for (idx, t) in contentTrimmed.enumerated() where !t.isEmpty {
            nonEmptyContent.append((idx, t))
        }

        if nonEmptyContent.count >= oldNonEmpty.count {
            var collapsedRanges: [ClosedRange<Int>] = []
            let maxNEStart = nonEmptyContent.count - oldNonEmpty.count
            for neStart in 0...maxNEStart {
                var allMatch = true
                for k in 0..<oldNonEmpty.count {
                    if nonEmptyContent[neStart + k].text != oldNonEmpty[k] {
                        allMatch = false
                        break
                    }
                }
                if allMatch {
                    let firstLineIdx = nonEmptyContent[neStart].lineIdx
                    let lastLineIdx = nonEmptyContent[neStart + oldNonEmpty.count - 1].lineIdx
                    // Sanity bound: don't span across huge unrelated gaps
                    if (lastLineIdx - firstLineIdx) <= oldLines.count + 8 {
                        collapsedRanges.append(firstLineIdx...lastLineIdx)
                    }
                }
            }

            if collapsedRanges.count == 1, let range = collapsedRanges.first {
                var updatedLines = contentLines
                let reindented = reindentReplacementLines(replacementLines, oldLines: oldLines, matchedTargetLines: contentLines[range])
                updatedLines.replaceSubrange(range, with: reindented)
                return .updated(updatedLines.joined(separator: "\n"))
            } else if collapsedRanges.count > 1 {
                return .ambiguous(collapsedRanges.count)
            }

            // Fuzzy interior anchor match for blocks of >= 4 non-empty lines where first & last anchors match 100%
            // and >= 85% of interior lines match uniquely.
            if oldNonEmpty.count >= 4 {
                var fuzzyRanges: [ClosedRange<Int>] = []
                let firstAnchor = oldNonEmpty.first!
                let lastAnchor = oldNonEmpty.last!
                for neStart in 0...maxNEStart {
                    guard nonEmptyContent[neStart].text == firstAnchor,
                          nonEmptyContent[neStart + oldNonEmpty.count - 1].text == lastAnchor else {
                        continue
                    }
                    var matchedLinesCount = 2 // first & last anchors
                    for k in 1..<(oldNonEmpty.count - 1) {
                        if nonEmptyContent[neStart + k].text == oldNonEmpty[k] {
                            matchedLinesCount += 1
                        }
                    }
                    let ratio = Double(matchedLinesCount) / Double(oldNonEmpty.count)
                    if ratio >= 0.85 {
                        let firstLineIdx = nonEmptyContent[neStart].lineIdx
                        let lastLineIdx = nonEmptyContent[neStart + oldNonEmpty.count - 1].lineIdx
                        if (lastLineIdx - firstLineIdx) <= oldLines.count + 6 {
                            fuzzyRanges.append(firstLineIdx...lastLineIdx)
                        }
                    }
                }
                if fuzzyRanges.count == 1, let range = fuzzyRanges.first {
                    var updatedLines = contentLines
                    let reindented = reindentReplacementLines(replacementLines, oldLines: oldLines, matchedTargetLines: contentLines[range])
                    updatedLines.replaceSubrange(range, with: reindented)
                    return .updated(updatedLines.joined(separator: "\n"))
                }
            }
        }
    }
    
    return .notFound
}

struct ReplaceInFileTool: AgentTool {
    let name = "replace_in_file"
    let description = "Find and replace text in a file. Use this instead of file_write for targeted edits."
    let parameters = [
        ToolParameter(name: "path", type: "string", description: "Absolute file path", required: true),
        ToolParameter(name: "old_text", type: "string", description: "Exact text to find (must match uniquely)", required: true),
        ToolParameter(name: "new_text", type: "string", description: "Replacement text", required: true)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        guard let path = params["path"] as? String,
              let oldText = params["old_text"] as? String,
              let newText = params["new_text"] as? String else {
            throw ToolBoxError.invalidParams("path, old_text, and new_text are required")
        }
        
        let url = URL(fileURLWithPath: path)
        let content = try String(contentsOf: url, encoding: .utf8)
        
        switch smartReplaceInContent(content, oldText: oldText, newText: newText) {
        case .updated(let updatedContent):
            try updatedContent.write(to: url, atomically: true, encoding: .utf8)
            await MainActor.run {
                PreviewHotReloadEngine.shared.notifyFileSaved(path: url.path, content: updatedContent, source: "Agent")
            }
            return "✅ Replaced text in \(url.lastPathComponent)"
        case .notFound:
            let totalLines = content.components(separatedBy: "\n").count
            throw ToolBoxError.executionFailed("Error: The specified old_text was not found in \(url.lastPathComponent) (\(totalLines) lines). Use `file_read` with `start_line` and `end_line` to verify the exact current lines before retrying.")
        case .ambiguous(let count):
            throw ToolBoxError.executionFailed("Error: Found \(count) occurrences of old_text in \(url.lastPathComponent). Include more surrounding lines in old_text to make the match unique.")
        }
    }
}

enum FastWorkspaceGrep {
    nonisolated static let excludedDirs: Set<String> = [
        ".git", "node_modules", "target", ".build", "DerivedData",
        ".codetuner-build", "dist", "build", ".next", "__pycache__",
        ".venv", "venv", "Pods", ".swiftpm"
    ]

    nonisolated private static let regexMetaChars = CharacterSet(charactersIn: #"\\.^$*+?()[]{}|"#)

    nonisolated static func isPlainLiteral(_ pattern: String) -> Bool {
        pattern.rangeOfCharacter(from: regexMetaChars) == nil
    }

    nonisolated private static func findGitRoot(for path: String) -> String? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        var current = URL(fileURLWithPath: path).standardizedFileURL
        for _ in 0..<24 {
            let gitEntry = current.appendingPathComponent(".git").path
            if fm.fileExists(atPath: gitEntry) {
                return current.path
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return nil
    }

    nonisolated static func runStreamingProcess(
        executable: String,
        arguments: [String],
        maxLines: Int
    ) async -> (lines: [String], terminationStatus: Int32, hitCap: Bool, launched: Bool) {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let outPipe = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = outPipe
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                try? outPipe.fileHandleForReading.close()
                try? outPipe.fileHandleForWriting.close()
                return ([], -1, false, false)
            }
            try? outPipe.fileHandleForWriting.close()
            let readHandle = outPipe.fileHandleForReading
            var buffer = Data()
            var collected: [String] = []
            collected.reserveCapacity(min(maxLines, 256))
            var hitCap = false

            while true {
                let chunk = (try? readHandle.read(upToCount: 32_768)) ?? nil
                guard let chunk, !chunk.isEmpty else { break }
                buffer.append(chunk)
                while let nlIndex = buffer.firstIndex(of: 0x0A) {
                    let lineData = buffer.subdata(in: 0..<nlIndex)
                    buffer.removeSubrange(0...nlIndex)
                    if let str = String(data: lineData, encoding: .utf8), !str.isEmpty {
                        collected.append(str)
                        if collected.count >= maxLines {
                            hitCap = true
                            break
                        }
                    }
                }
                if hitCap {
                    process.terminate()
                    break
                }
            }
            if !hitCap && !buffer.isEmpty, let tail = String(data: buffer, encoding: .utf8), !tail.isEmpty {
                collected.append(tail)
            }
            try? readHandle.close()
            process.waitUntilExit()
            return (collected, process.terminationStatus, hitCap, true)
        }.value
    }

    nonisolated private static func runRawProcessData(executable: String, arguments: [String]) async -> (data: Data, status: Int32) {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let outPipe = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = outPipe
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                try? outPipe.fileHandleForReading.close()
                try? outPipe.fileHandleForWriting.close()
                return (Data(), -1)
            }
            try? outPipe.fileHandleForWriting.close()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            try? outPipe.fileHandleForReading.close()
            process.waitUntilExit()
            return (data, process.terminationStatus)
        }.value
    }

    nonisolated private static func matchesIncludeGlob(_ relPath: String, includeGlob: String?) -> Bool {
        guard let glob = includeGlob, !glob.isEmpty else { return true }
        let target = glob.contains("/") ? relPath : (relPath as NSString).lastPathComponent
        return glob.withCString { patPtr in
            target.withCString { strPtr in
                Darwin.fnmatch(patPtr, strPtr, 0) == 0
            }
        }
    }

    nonisolated private static func hasExcludedComponent(_ relPath: String) -> Bool {
        for part in relPath.split(separator: "/") {
            if excludedDirs.contains(String(part)) { return true }
        }
        return false
    }

    nonisolated static func searchLines(
        pattern: String,
        directory: String,
        includeGlob: String? = nil,
        forceFixedStrings: Bool? = nil,
        wordRegexp: Bool = false,
        maxPerFile: Int = 50,
        maxTotalLines: Int = 200
    ) async -> [String] {
        let useFixed = forceFixedStrings ?? isPlainLiteral(pattern)
        let cleanDir = directory.hasSuffix("/") && directory.count > 1 ? String(directory.dropLast()) : directory

        // Priority 1: ripgrep (`rg`) when installed
        if let rgPath = ["/opt/homebrew/bin/rg", "/usr/local/bin/rg"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            var rgArgs = ["-n", "--no-heading", "--color=never"]
            if useFixed { rgArgs.append("-F") }
            if wordRegexp { rgArgs.append("-w") }
            rgArgs.append(contentsOf: ["-m", "\(maxPerFile)"])
            for ex in excludedDirs {
                rgArgs.append(contentsOf: ["--glob", "!\(ex)"])
            }
            if let inc = includeGlob, !inc.isEmpty {
                rgArgs.append(contentsOf: ["--glob", inc])
            }
            rgArgs.append(contentsOf: ["--", pattern, cleanDir])
            let res = await runStreamingProcess(executable: rgPath, arguments: rgArgs, maxLines: maxTotalLines)
            if res.launched {
                return res.lines
            }
        }

        // Priority 2: Concurrent Multi-Threaded Git Packfile (`--cached --threads=8`) + Live Dirty/Untracked Overlay
        // Cuts 68,000-file External SSD searches from 22.6s down to ~0.5s while keeping 100% live uncommitted accuracy!
        if findGitRoot(for: cleanDir) != nil, FileManager.default.isExecutableFile(atPath: "/usr/bin/git") {
            let pathspec: String
            if let inc = includeGlob, !inc.isEmpty {
                pathspec = inc.contains("/") ? ":(glob)\(inc)" : ":(glob)**/\(inc)"
            } else {
                pathspec = "."
            }
            var gitArgs = ["-C", cleanDir, "grep", "-nIH", "--no-color", "--cached", "--threads=8"]
            gitArgs.append(useFixed ? "-F" : "-E")
            if wordRegexp { gitArgs.append("-w") }
            gitArgs.append(contentsOf: ["--max-count=\(maxPerFile)", "-e", pattern, "--", pathspec])

            async let cachedTask = runStreamingProcess(
                executable: "/usr/bin/git",
                arguments: gitArgs,
                maxLines: maxTotalLines + 64
            )
            async let dirtyTask = runRawProcessData(
                executable: "/usr/bin/git",
                arguments: ["-C", cleanDir, "ls-files", "-m", "-d", "-o", "--exclude-standard", "-z", "--", "."]
            )

            let cachedRes = await cachedTask
            let dirtyRes = await dirtyTask

            let gitSucceeded = cachedRes.launched && (cachedRes.hitCap || cachedRes.terminationStatus == 0 || cachedRes.terminationStatus == 1)
            if gitSucceeded && dirtyRes.status == 0 {
                var dirtyRelSet = Set<String>()
                var liveDiskFiles: [String] = []
                let fm = FileManager.default

                if !dirtyRes.data.isEmpty {
                    for slice in dirtyRes.data.split(separator: 0) {
                        guard let rel = String(data: Data(slice), encoding: .utf8), !rel.isEmpty else { continue }
                        dirtyRelSet.insert(rel)
                        if hasExcludedComponent(rel) || !matchesIncludeGlob(rel, includeGlob: includeGlob) {
                            continue
                        }
                        let full = (cleanDir as NSString).appendingPathComponent(rel)
                        var isDir: ObjCBool = false
                        if fm.fileExists(atPath: full, isDirectory: &isDir), !isDir.boolValue {
                            liveDiskFiles.append(full)
                        }
                    }
                }

                // Deduplicate liveDiskFiles (a file modified AND untracked shouldn't duplicate)
                if liveDiskFiles.count > 1 {
                    var seen = Set<String>()
                    liveDiskFiles = liveDiskFiles.filter { seen.insert($0).inserted }
                }

                if liveDiskFiles.count <= 200 {
                    var merged: [String] = []
                    merged.reserveCapacity(min(maxTotalLines, cachedRes.lines.count + liveDiskFiles.count * 2))

                    if !liveDiskFiles.isEmpty {
                        var idx = 0
                        while idx < liveDiskFiles.count && merged.count < maxTotalLines {
                            let batch = Array(liveDiskFiles[idx..<min(idx + 80, liveDiskFiles.count)])
                            idx += 80
                            var diskArgs = ["-nHI", "--color=never", useFixed ? "-F" : "-E"]
                            if wordRegexp { diskArgs.append("-w") }
                            diskArgs.append(contentsOf: ["-m", "\(maxPerFile)", "-e", pattern])
                            diskArgs.append(contentsOf: batch)
                            let diskRes = await runStreamingProcess(
                                executable: "/usr/bin/grep",
                                arguments: diskArgs,
                                maxLines: maxTotalLines - merged.count
                            )
                            merged.append(contentsOf: diskRes.lines)
                        }
                    }

                    for line in cachedRes.lines {
                        if merged.count >= maxTotalLines { break }
                        if let colon = line.firstIndex(of: ":") {
                            let relFile = String(line[..<colon])
                            if dirtyRelSet.contains(relFile) || hasExcludedComponent(relFile) {
                                continue
                            }
                        }
                        merged.append("\(cleanDir)/\(line)")
                    }
                    return merged
                }
            }
        }

        // Priority 3: Streaming early-stop `/usr/bin/grep` fallback (single files or non-Git directories)
        var grepArgs = ["-rn", "--color=never", "-I", useFixed ? "-F" : "-E"]
        if wordRegexp { grepArgs.append("-w") }
        for dir in GrepSearchTool.excludedDirs {
            grepArgs.append("--exclude-dir=\(dir)")
        }
        if let inc = includeGlob, !inc.isEmpty {
            grepArgs.append(contentsOf: ["--include", inc])
        }
        grepArgs.append(contentsOf: ["-m", "\(maxPerFile)", "-e", pattern, cleanDir])
        let fallbackRes = await runStreamingProcess(
            executable: "/usr/bin/grep",
            arguments: grepArgs,
            maxLines: maxTotalLines
        )
        return fallbackRes.lines
    }
}

struct GrepSearchTool: AgentTool {
    let name = "grep_search"
    let description = "Search for a text pattern across files in a directory using grep"
    let parameters = [
        ToolParameter(name: "pattern", type: "string", description: "Search pattern (regex supported)", required: true),
        ToolParameter(name: "directory", type: "string", description: "Directory to search in", required: true),
        ToolParameter(name: "include", type: "string", description: "File glob pattern e.g. '*.swift'", required: false)
    ]
    
    static let excludedDirs = [
        ".git", "node_modules", "target", ".build", "DerivedData",
        ".codetuner-build", "dist", "build", ".next", "__pycache__",
        ".venv", "venv", "Pods", ".swiftpm"
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        let patternOpt = (params["pattern"] as? String) ?? (params["query"] as? String)
        let explicitDir = (params["directory"] as? String) ?? (params["path"] as? String)
        let directoryOpt: String?
        if let explicitDir, !explicitDir.isEmpty {
            directoryOpt = explicitDir
        } else {
            directoryOpt = await MainActor.run { AgentToolBox.shared.effectiveWorkspaceRoot }
        }
        guard let pattern = patternOpt, !pattern.isEmpty,
              let directory = directoryOpt, !directory.isEmpty else {
            throw ToolBoxError.invalidParams("pattern and directory are required")
        }
        
        let include = params["include"] as? String
        let lines = await FastWorkspaceGrep.searchLines(
            pattern: pattern,
            directory: directory,
            includeGlob: include,
            maxPerFile: 50,
            maxTotalLines: 220
        )
        
        if lines.isEmpty {
            return "No matches found for '\(pattern)' in \(directory)"
        }
        
        let output = lines.joined(separator: "\n")
        if output.count > 200_000 {
            return String(output.prefix(200_000)) + "\n... (results truncated at 200K chars)"
        }
        return output
    }
}

struct ListDirectoryTreeTool: AgentTool {
    let name = "list_directory_tree"
    let description = "List the directory structure as a tree, showing files and folders"
    let parameters = [
        ToolParameter(name: "path", type: "string", description: "Directory path to list", required: true),
        ToolParameter(name: "max_depth", type: "integer", description: "Maximum depth (default: 3)", required: false)
    ]
    
    private static let skippedDirs: Set<String> = [
        ".git", "node_modules", "target", ".build", "DerivedData", ".codetuner-build",
        "Pods", "__pycache__", "dist", "build", ".next", ".venv", "venv", ".swiftpm"
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        let explicitPath = (params["path"] as? String) ?? (params["directory"] as? String)
        let resolvedPath: String?
        if let explicitPath, !explicitPath.isEmpty {
            resolvedPath = explicitPath
        } else {
            resolvedPath = await MainActor.run { AgentToolBox.shared.effectiveWorkspaceRoot }
        }
        guard let path = resolvedPath else {
            throw ToolBoxError.invalidParams("path is required")
        }
        
        let maxDepth = params["max_depth"] as? Int ?? 3
        // Run all ExFAT / filesystem enumeration strictly off `@MainActor` so concurrent MCP storms
        // never stall AppKit UI or block sibling HTTP responses on 1,000+ file directories.
        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let url = URL(fileURLWithPath: path)
            guard fm.fileExists(atPath: path) else {
                throw ToolBoxError.executionFailed("Path does not exist: \(path)")
            }
            var result = "\(url.lastPathComponent)/\n"
            result += Self.buildTree(at: url, prefix: "", depth: 0, maxDepth: maxDepth, fm: fm)
            return result
        }.value
    }
    
    nonisolated private static func buildTree(at url: URL, prefix: String, depth: Int, maxDepth: Int, fm: FileManager) -> String {
        guard depth < maxDepth else { return "" }
        
        guard let items = try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return "" }
        
        let sorted = items
            .filter { !$0.lastPathComponent.hasPrefix("._") && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let maxItemsPerDir = 150
        let visibleCount = min(sorted.count, maxItemsPerDir)
        let truncatedCount = max(0, sorted.count - visibleCount)
        var result = ""
        result.reserveCapacity(visibleCount * 32)
        
        for i in 0..<visibleCount {
            let item = sorted[i]
            let isLast = (i == visibleCount - 1) && (truncatedCount == 0)
            let connector = isLast ? "└── " : "├── "
            let childPrefix = isLast ? "    " : "│   "
            let name = item.lastPathComponent
            
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if isDir && Self.skippedDirs.contains(name) {
                result += "\(prefix)\(connector)\(name)/ (build/deps skipped)\n"
                continue
            }
            result += "\(prefix)\(connector)\(name)\(isDir ? "/" : "")\n"
            
            if isDir {
                result += buildTree(at: item, prefix: prefix + childPrefix, depth: depth + 1, maxDepth: maxDepth, fm: fm)
            }
        }
        if truncatedCount > 0 {
            result += "\(prefix)└── ... (+\(truncatedCount) more items)\n"
        }
        return result
    }
}

struct FileSearchTool: AgentTool {
    let name = "file_search"
    let description = "Search for files matching a name pattern in a directory"
    let parameters = [
        ToolParameter(name: "directory", type: "string", description: "Directory to search", required: true),
        ToolParameter(name: "pattern", type: "string", description: "File name pattern (e.g. '*.swift')", required: true)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        let defaultRoot = await MainActor.run { AgentToolBox.shared.effectiveWorkspaceRoot }
        let directoryOpt = (params["directory"] as? String) ?? (params["path"] as? String) ?? defaultRoot
        let patternOpt = (params["pattern"] as? String) ?? (params["query"] as? String)
        guard let directory = directoryOpt, !directory.isEmpty,
              let pattern = patternOpt, !pattern.isEmpty else {
            throw ToolBoxError.invalidParams("directory and pattern are required")
        }
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/find")
        process.arguments = [
            directory,
            "-maxdepth", "6",
            "-not", "-path", "*/.*",
            "-not", "-name", "._*",
            "-not", "-path", "*/node_modules/*",
            "-not", "-path", "*/target/*",
            "-not", "-path", "*/DerivedData/*",
            "-not", "-path", "*/.build/*",
            "-not", "-path", "*/.codetuner-build/*",
            "-not", "-path", "*/Pods/*",
            "-type", "f",
            "-name", pattern
        ]
        
        let pipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = stderrPipe
        
        try process.run()
        
        async let stdoutData = Task.detached { pipe.fileHandleForReading.readDataToEndOfFile() }.value
        async let stderrData = Task.detached { stderrPipe.fileHandleForReading.readDataToEndOfFile() }.value
        
        let data = await stdoutData
        _ = await stderrData
        
        while process.isRunning {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        
        let out = String(data: data, encoding: .utf8) ?? ""
        return out.isEmpty ? "No files matching '\(pattern)' found in \(directory)" : out
    }
}

struct GetDiagnosticsTool: AgentTool {
    let name = "get_diagnostics"
    let description = "Get current editor diagnostics (errors, warnings) for a file via LSP and live syntax verifier."
    let parameters = [
        ToolParameter(name: "path", type: "string", description: "Path to the file (absolute or workspace-relative)", required: true)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        guard let rawPath = params["path"] as? String else {
            throw ToolBoxError.invalidParams("Missing 'path'")
        }
        
        let resolvedPath: String = await MainActor.run {
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            let absPath: String
            if trimmed.hasPrefix("/") {
                absPath = trimmed
            } else if let ws = AgentToolBox.shared.effectiveWorkspaceRoot {
                absPath = (ws as NSString).appendingPathComponent(trimmed)
            } else {
                absPath = trimmed
            }
            AppState.flushAllUnsavedBuffersBeforeAgentAccess(path: absPath)
            return URL(fileURLWithPath: absPath).standardizedFileURL.path
        }

        let url = URL(fileURLWithPath: resolvedPath).standardizedFileURL
        let uri = url.absoluteString
        let diskContent = try? String(contentsOf: url, encoding: .utf8)

        return await Task { @MainActor () -> String in
            var diagnostics: [LSPDiagnostic]? = nil
            if let content = diskContent {
                diagnostics = await LSPManager.shared.syncAndAwaitFreshDiagnostics(
                    fileURL: url,
                    content: content,
                    timeoutMs: 850,
                    startServerIfNeeded: true
                )
            }
            let effectiveDiags = diagnostics ?? LSPManager.shared.fileDiagnostics[uri] ?? []
            if !effectiveDiags.isEmpty {
                var output = "Diagnostics for \(url.lastPathComponent):\n\n"
                for diag in effectiveDiags {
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
            }
            if let content = diskContent {
                let syntaxNote = await PostEditSyntaxVerifier.verify(content: content, filePath: resolvedPath)
                if !syntaxNote.isEmpty {
                    return syntaxNote.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return "No diagnostics or issues found for \(url.lastPathComponent)."
        }.value
    }
}

/// Central registry to track and manage local development servers
/// (e.g. `npm run dev`, `vite`, `next dev`, `python -m http.server`, `dotnet run`, `cargo run`)
/// spawned by the AI Agent or user tools in the background, isolated per workspace.
public final class DevServerRegistry: @unchecked Sendable {
    public static let shared = DevServerRegistry()
    private let lock = NSLock()
    private var processes: [Int32: (command: String, workspacePath: String, process: Process, startedAt: Date)] = [:]
    
    private init() {}

    private func canonicalize(_ path: String?) -> String {
        guard let p = path, !p.isEmpty else { return "" }
        return URL(fileURLWithPath: p).standardizedFileURL.path
    }

    private func matchesWorkspace(_ entryWorkspace: String, filterWorkspace: String) -> Bool {
        if filterWorkspace.isEmpty || entryWorkspace.isEmpty { return true }
        return entryWorkspace == filterWorkspace
            || entryWorkspace.hasPrefix(filterWorkspace + "/")
            || filterWorkspace.hasPrefix(entryWorkspace + "/")
    }
    
    public func register(process: Process, command: String, workspacePath: String? = nil) {
        let resolvedWs = canonicalize(workspacePath ?? AgentExecutionContext.workspaceRoot)
        lock.lock()
        defer { lock.unlock() }
        let pid = process.processIdentifier
        processes[pid] = (command: command, workspacePath: resolvedWs, process: process, startedAt: Date())
    }
    
    public func hasRunningServer(inWorkspace workspacePath: String? = nil) -> Bool {
        let filterWs = canonicalize(workspacePath ?? AgentExecutionContext.workspaceRoot)
        lock.lock()
        defer { lock.unlock() }
        processes = processes.filter { $0.value.process.isRunning }
        return processes.values.contains { matchesWorkspace($0.workspacePath, filterWorkspace: filterWs) }
    }
    
    public func activeServers(inWorkspace workspacePath: String? = nil) -> [(pid: Int32, command: String, uptime: TimeInterval)] {
        let filterWs = canonicalize(workspacePath ?? AgentExecutionContext.workspaceRoot)
        lock.lock()
        defer { lock.unlock() }
        processes = processes.filter { $0.value.process.isRunning }
        let now = Date()
        return processes.compactMap { key, val in
            guard matchesWorkspace(val.workspacePath, filterWorkspace: filterWs) else { return nil }
            return (pid: key, command: val.command, uptime: now.timeIntervalSince(val.startedAt))
        }
    }
    
    public func terminate(pid: Int32) {
        lock.lock()
        let item = processes.removeValue(forKey: pid)
        lock.unlock()
        if let proc = item?.process, proc.isRunning {
            ShellProcessTree.terminateTree(process: proc, forceKillAfter: 0.8)
        }
    }

    public func terminateAll(inWorkspace workspacePath: String) {
        let filterWs = canonicalize(workspacePath)
        guard !filterWs.isEmpty else { return }
        lock.lock()
        var toTerminate: [Process] = []
        for (pid, entry) in processes where matchesWorkspace(entry.workspacePath, filterWorkspace: filterWs) {
            toTerminate.append(entry.process)
            processes.removeValue(forKey: pid)
        }
        lock.unlock()
        for proc in toTerminate where proc.isRunning {
            ShellProcessTree.terminateTree(process: proc, forceKillAfter: 0.8)
        }
    }
    
    public func terminateAll() {
        lock.lock()
        let procs = Array(processes.values)
        processes.removeAll()
        lock.unlock()
        
        for item in procs {
            if item.process.isRunning {
                ShellProcessTree.terminateTree(process: item.process, forceKillAfter: 0.8)
            }
        }
    }
}

/// Manages full descendant process tree termination and non-blocking pipe draining on macOS
/// so child compilers/servers (`dotnet`, `MSBuild`, `node`, `rustc`, `GradleDaemon`) never become orphans or deadlock pipe EOF.
private enum ShellProcessTree {
    static func descendantPIDs(of rootPID: Int32) -> [Int32] {
        guard rootPID > 1 else { return [] }
        let selfPID = getpid()
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size: Int = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let capacity = (size / MemoryLayout<kinfo_proc>.stride) + 32
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: max(1, capacity))
        var actualSize = procs.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &procs, &actualSize, nil, 0) == 0 else { return [] }
        let actualCount = actualSize / MemoryLayout<kinfo_proc>.stride

        var childrenByParent: [Int32: [Int32]] = [:]
        for idx in 0..<actualCount {
            let pid = procs[idx].kp_proc.p_pid
            let ppid = procs[idx].kp_eproc.e_ppid
            if pid > 1 && pid != selfPID && ppid > 0 {
                childrenByParent[ppid, default: []].append(pid)
            }
        }

        var descendants: [Int32] = []
        var visited: Set<Int32> = [rootPID, selfPID]
        var queue: [Int32] = [rootPID]
        var cursor = 0
        while cursor < queue.count {
            let current = queue[cursor]
            cursor += 1
            if let kids = childrenByParent[current] {
                for kid in kids where !visited.contains(kid) {
                    visited.insert(kid)
                    descendants.append(kid)
                    queue.append(kid)
                }
            }
        }
        return descendants
    }

    static func terminateTree(process: Process, forceKillAfter: TimeInterval = 0.8) {
        let rootPID = process.processIdentifier
        guard rootPID > 1, rootPID != getpid() else { return }
        // Snapshot descendants BEFORE signaling rootPID so parent-child ppid links have not reparented to launchd (PID 1).
        let descendants = descendantPIDs(of: rootPID)
        for childPID in descendants.reversed() {
            _ = kill(childPID, SIGTERM)
        }
        if process.isRunning {
            process.terminate()
        }
        _ = kill(rootPID, SIGTERM)

        let allTargets = descendants.reversed() + [rootPID]
        if forceKillAfter <= 0 {
            for targetPID in allTargets where kill(targetPID, 0) == 0 {
                _ = kill(targetPID, SIGKILL)
            }
        } else {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + forceKillAfter) {
                for targetPID in allTargets where kill(targetPID, 0) == 0 {
                    _ = kill(targetPID, SIGKILL)
                }
            }
        }
    }

    /// Drains any buffered bytes already present in a pipe without blocking indefinitely if a background daemon
    /// (such as `dotnet` VBCSCompiler or `GradleDaemon`) inherited the write end of stdout/stderr.
    static func drainAvailableBytesNonBlocking(from handle: FileHandle, initialTimeoutMs: Int32 = 25) -> Data {
        let fd = handle.fileDescriptor
        guard fd >= 0 else { return Data() }
        var collected = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var timeoutMs = initialTimeoutMs
        var iterations = 0
        while iterations < 256 {
            iterations += 1
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, timeoutMs)
            guard ready > 0 else { break }
            if (pfd.revents & Int16(POLLIN)) != 0 {
                let bytesRead = Darwin.read(fd, &buffer, buffer.count)
                if bytesRead > 0 {
                    collected.append(buffer, count: bytesRead)
                    timeoutMs = 5
                } else {
                    break
                }
            } else {
                break
            }
        }
        return collected
    }
}

private final class ProcessOutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var textBuffer = ""
    private var dataBuffer = Data()
    private var isReady = false
    
    func appendText(_ chunk: String, readinessMarkers: [String] = []) {
        lock.lock()
        defer { lock.unlock() }
        textBuffer += chunk
        if !isReady && readinessMarkers.contains(where: { textBuffer.contains($0) }) {
            isReady = true
        }
    }
    
    func appendData(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        dataBuffer.append(chunk)
    }
    
    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return textBuffer
    }
    
    var data: Data {
        lock.lock()
        defer { lock.unlock() }
        return dataBuffer
    }
    
    var ready: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isReady
    }
}

struct ShellCommandTool: AgentTool {
    let name = "shell"
    let description = "Execute a shell command in macOS Terminal and the IDE console. Use for building, testing, running CLI commands, or checking project state."
    let parameters = [
        ToolParameter(name: "command", type: "string", description: "Shell command to execute", required: true),
        ToolParameter(name: "cwd", type: "string", description: "Working directory (optional, defaults to active workspace folder)", required: false),
        ToolParameter(name: "timeout", type: "integer", description: "Timeout in seconds (default 120)", required: false),
        ToolParameter(name: "is_daemon", type: "boolean", description: "Set to true for long-running servers or background daemons (e.g. dev server, file watcher)", required: false)
    ]
    
    /// Strict Safety Guard: Block blind/destructive commands from deleting user files
    static func validateSafety(_ command: String) throws {
        let dangerousPatterns = [
            #"rm\s+-[a-zA-Z]*r[a-zA-Z]*f[a-zA-Z]*\s+[/~*.]"#,
            #"rm\s+-[a-zA-Z]*f[a-zA-Z]*r[a-zA-Z]*\s+[/~*.]"#,
            #"rm\s+-[a-zA-Z]*r\s+[/~*.]"#,
            #"rm\s+-rf\s+\$HOME"#,
            #"rm\s+-rf\s+\*"#,
            #"rm\s+-rf\s+\.\*"#,
            #"rm\s+-rf\s+/\s*"#,
            #"find\s+.*\s+-delete"#,
            #">\s*/dev/sda"#,
            #"mkfs"#,
            #"dd\s+if=.*of=/dev"#,
            #"git\s+clean\s+-[a-zA-Z]*f[a-zA-Z]*d[a-zA-Z]*x"#,
            #"git\s+reset\s+--hard\s+head~[0-9]+"#
        ]
        
        for pattern in dangerousPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(location: 0, length: command.utf16.count)
                if regex.firstMatch(in: command, options: [], range: range) != nil {
                    throw ToolBoxError.executionFailed("🛑 Safety Guard Blocked: Destructive command detected ('\(command)'). Blindly deleting user files, directories, or resetting git history is strictly prohibited.")
                }
            }
        }
    }
    
    func execute(params: [String: Any]) async throws -> String {
        guard let command = params["command"] as? String else {
            throw ToolBoxError.invalidParams("command is required")
        }
        
        // Enforce safety validation
        try Self.validateSafety(command)
        
        let target = await MainActor.run { AgentToolBox.shared.executionTarget }
        
        // If a remote SSH server is selected, route execution to the cloud/SSH server
        if case .remote(let server) = target {
            return try await executeRemote(command: command, server: server, params: params)
        }
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", command]
        
        // Full macOS development toolchain + Portable MicroCode Runtimes PATH environment
        var env = ProcessInfo.processInfo.environment
        let homeDir = FileManager.default.homeDirectoryForCurrentUser.path
        let portableBins = RuntimeManager.shared.allRuntimeBinDirectories()
        let extraPaths = (portableBins + [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
            "\(homeDir)/.cargo/bin",
            "\(homeDir)/.dotnet/tools",
            "\(homeDir)/.local/bin",
            "\(homeDir)/.nvm/current/bin"
        ]).joined(separator: ":")
        let currentPath = env["PATH"] ?? ""
        env["PATH"] = "\(extraPaths):\(currentPath)"
        if env["JAVA_HOME"] == nil, let javaHome = RuntimeManager.shared.portableJavaHome() {
            env["JAVA_HOME"] = javaHome
        }
        if env["GOROOT"] == nil, let goRoot = RuntimeManager.shared.portableGoRoot() {
            env["GOROOT"] = goRoot
        }
        env["TERM"] = "xterm-256color"
        env["LANG"] = "en_US.UTF-8"
        env["COPYFILE_DISABLE"] = "1"
        // Auto-resolve working directory (cwd)
        let currentWorkspace = await MainActor.run { AgentToolBox.shared.effectiveWorkspaceRoot }
        let rawCwd = params["cwd"] as? String
        let resolvedCwd: String
        if let rawCwd = rawCwd, !rawCwd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if rawCwd.hasPrefix("/") {
                resolvedCwd = rawCwd
            } else if rawCwd.hasPrefix("~") {
                resolvedCwd = (rawCwd as NSString).expandingTildeInPath
            } else if let root = currentWorkspace {
                resolvedCwd = (root as NSString).appendingPathComponent(rawCwd)
            } else {
                resolvedCwd = rawCwd
            }
        } else {
            resolvedCwd = currentWorkspace ?? FileManager.default.currentDirectoryPath
        }
        let standardizedCwd = URL(fileURLWithPath: (resolvedCwd as NSString).standardizingPath).resolvingSymlinksInPath().path
        let targetCwd = standardizedCwd
        process.currentDirectoryURL = URL(fileURLWithPath: targetCwd)
        
        // External SSD & Volume Scratch Acceleration:
        // When working on an external SSD volume (/Volumes/*), redirect Gradle/Cargo/TMPDIR
        // caches to the external drive so the internal SSD is never exhausted (0 bytes free),
        // and strip AppleDouble (._*) resource-fork files that break SwiftPM/codesign on ExFAT.
        var effectiveCommand = command
        if standardizedCwd.hasPrefix("/Volumes/") {
            let comps = (standardizedCwd as NSString).pathComponents
            if comps.count >= 3 {
                let volumeMount = "/" + comps[1] + "/" + comps[2]
                let extCacheDir = "\(volumeMount)/.microcode_cache"
                try? FileManager.default.createDirectory(atPath: "\(extCacheDir)/tmp", withIntermediateDirectories: true)
                try? FileManager.default.createDirectory(atPath: "\(extCacheDir)/gradle", withIntermediateDirectories: true)
                
                if env["GRADLE_USER_HOME"] == nil {
                    env["GRADLE_USER_HOME"] = "\(extCacheDir)/gradle"
                }
                if env["TMPDIR"] == nil || env["TMPDIR"]?.hasPrefix("/var") == true || env["TMPDIR"]?.hasPrefix("/tmp") == true {
                    env["TMPDIR"] = "\(extCacheDir)/tmp"
                }
            }
            let lowerCmd = command.lowercased()
            if lowerCmd.contains("swift ") || lowerCmd.contains("'swift'") || lowerCmd.contains("xcodebuild") || lowerCmd.contains("cargo ") {
                effectiveCommand = "/usr/sbin/dot_clean -m . 2>/dev/null || true; \(command)"
            }
        }
        process.arguments = ["-c", effectiveCommand]
        process.environment = env
        
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        
        if isDevServerOrDaemon(command: command, params: params) {
            return try await executeDevServer(process: process, command: command, targetCwd: targetCwd, stdoutPipe: stdoutPipe, stderrPipe: stderrPipe)
        } else {
            let timeout = (params["timeout"] as? Int) ?? 120
            return try await executeStandardCommand(process: process, command: command, targetCwd: targetCwd, timeout: timeout, stdoutPipe: stdoutPipe, stderrPipe: stderrPipe)
        }
    }
    
    private static func isCompiledNativeLauncherSegment(_ segment: String) -> Bool {
        let metadataFlags = ["--help", " -h", "--version", " -v", "--show-bin-path", "--list-devices", "--info"]
        if metadataFlags.contains(where: { segment.contains($0) }) {
            return false
        }
        let nativeLaunchPrefixes = [
            "swift run",
            "dotnet run",
            "dotnet watch",
            "cargo run",
            "go run ",
            "flutter run",
            "gradle run",
            "./gradlew run",
            "gradlew run",
            "mvn javafx:run",
            "mvn spring-boot:run",
            "./mvnw spring-boot:run"
        ]
        return nativeLaunchPrefixes.contains { prefix in
            segment == prefix || segment.hasPrefix(prefix + " ") || (prefix.hasSuffix(" ") && segment.hasPrefix(prefix))
        }
    }

    private func isCompiledAppLauncher(command: String) -> Bool {
        let normalized = command
            .lowercased()
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\"", with: "")
        let segments = normalized
            .components(separatedBy: CharacterSet(charactersIn: ";&"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let lastSegment = segments.last else { return false }
        return Self.isCompiledNativeLauncherSegment(lastSegment)
    }

    private func isDevServerOrDaemon(command: String, params: [String: Any]) -> Bool {
        if params["is_daemon"] as? Bool == true || params["background"] as? Bool == true {
            return true
        }
        let lower = command.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = lower.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\"", with: "")
        if isCompiledAppLauncher(command: command) {
            return true
        }
        let devPatterns = [
            "npm run dev", "npm start", "npm run start", "vite", "npx vite",
            "next dev", "next start", "npx next dev",
            "yarn dev", "yarn start",
            "pnpm dev", "pnpm start",
            "bun dev", "bun run dev",
            "python -m http.server", "python3 -m http.server",
            "webpack serve", "webpack-dev-server", "live-server", "http-server",
            "cargo watch", "uvicorn", "gunicorn", "flask run",
            "manage.py runserver", "streamlit run", "ng serve",
            "astro dev", "nuxt dev", "expo start", "npx expo start",
            "nodemon", "tsx watch", "ts-node-dev", "rails server", "php artisan serve"
        ]
        return devPatterns.contains { pattern in
            normalized == pattern || normalized.contains(pattern)
        }
    }
    
    private func executeDevServer(
        process: Process,
        command: String,
        targetCwd: String,
        stdoutPipe: Pipe,
        stderrPipe: Pipe
    ) async throws -> String {
        let stdoutHandle = stdoutPipe.fileHandleForReading
        let stderrHandle = stderrPipe.fileHandleForReading
        
        let collector = ProcessOutputCollector()
        let runId = AgentExecutionContext.toolCallId ?? UUID().uuidString
        let liveEmitter = LiveShellChunkEmitter(
            runId: runId,
            chatId: AgentExecutionContext.chatId,
            command: command,
            cwd: targetCwd
        )
        defer { liveEmitter.flushAndFinish() }
        let readinessMarkers = [
            "http://localhost:",
            "https://localhost:",
            "http://127.0.0.1:",
            "https://127.0.0.1:",
            "http://0.0.0.0:",
            "Now listening on:",
            "Application started.",
            "Local:",
            "Network:",
            "ready in",
            "Ready on",
            "compiled successfully",
            "Serving HTTP",
            "Server running",
            "Listening on",
            "Started server",
            "press h + enter to show help",
            "webpack compiled",
            "Build complete!",
            "Build of product",
            "Running `",
            "Flutter run key commands"
        ]
        
        stdoutHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return } // EOF: stop, or the handler spins at 100% CPU
            let str = String(data: chunk, encoding: .utf8) ?? String(decoding: chunk, as: UTF8.self)
            if !str.isEmpty {
                collector.appendText(str, readinessMarkers: readinessMarkers)
                liveEmitter.appendText(str, isStderr: false)
            }
        }
        
        stderrHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return } // EOF: stop, or the handler spins at 100% CPU
            let str = String(data: chunk, encoding: .utf8) ?? String(decoding: chunk, as: UTF8.self)
            if !str.isEmpty {
                collector.appendText(str, readinessMarkers: readinessMarkers)
                liveEmitter.appendText(str, isStderr: true)
            }
        }
        
        liveEmitter.begin()
        try process.run()
        
        NotificationCenter.default.post(
            name: NSNotification.Name("MicroCodeAgentTerminalCommand"),
            object: nil,
            userInfo: [
                "phase": "started",
                "runId": runId,
                "command": command,
                "cwd": targetCwd
            ]
        )
        
        let isCompiledLauncher = isCompiledAppLauncher(command: command)
        let maxStartupWait: TimeInterval = isCompiledLauncher ? 20.0 : 4.0
        let settleDelay: TimeInterval = isCompiledLauncher ? 1.5 : 0.8
        let startTime = Date()
        var readySince: Date? = nil
        while Date().timeIntervalSince(startTime) < maxStartupWait {
            if Task.isCancelled {
                ShellProcessTree.terminateTree(process: process, forceKillAfter: 0.3)
                break
            }
            if !process.isRunning {
                break
            }
            if collector.ready {
                if readySince == nil { readySince = Date() }
                if let rs = readySince, Date().timeIntervalSince(rs) >= settleDelay {
                    break
                }
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        
        if !process.isRunning {
            stdoutHandle.readabilityHandler = nil
            stderrHandle.readabilityHandler = nil
            
            let exitCode = process.terminationStatus
            let outText = collector.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if exitCode == 0 {
                NotificationCenter.default.post(
                    name: NSNotification.Name("MicroCodeAgentTerminalCommand"),
                    object: nil,
                    userInfo: [
                        "command": command,
                        "output": outText,
                        "cwd": targetCwd,
                        "exitCode": 0,
                        "phase": "completed"
                    ]
                )
                return outText.isEmpty ? "Command completed successfully (exit code 0)." : outText
            }
            let failOutput = "[exit code: \(exitCode)]\n\(collector.text)"
            NotificationCenter.default.post(
                name: NSNotification.Name("MicroCodeAgentTerminalCommand"),
                object: nil,
                userInfo: [
                    "command": command,
                    "output": failOutput,
                    "cwd": targetCwd,
                    "exitCode": Int(exitCode),
                    "phase": "completed"
                ]
            )
            throw ToolBoxError.executionFailed("Command exited with status \(exitCode):\n\(failOutput)")
        }
        
        // App or dev server is healthy and running in background
        let pid = process.processIdentifier
        DevServerRegistry.shared.register(process: process, command: command, workspacePath: targetCwd)
        
        // Keep draining stdout/stderr asynchronously so long-running dev servers never block on a full 64KB pipe,
        // and auto-sync delayed port readiness banners (e.g. Next.js / Go / Cargo / Flutter) straight to Preview & Mobile Connect!
        stdoutHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return } // EOF: stop, or the handler spins at 100% CPU
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            if let str = String(data: chunk, encoding: .utf8),
               IDEBrowserAutomationService.extractLiveServerURL(from: str) != nil {
                Task { @MainActor in
                    IDEBrowserAutomationService.shared.notifyHarnessServerOutput(str, cwd: targetCwd)
                }
            }
        }
        stderrHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return } // EOF: stop, or the handler spins at 100% CPU
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            if let str = String(data: chunk, encoding: .utf8),
               IDEBrowserAutomationService.extractLiveServerURL(from: str) != nil {
                Task { @MainActor in
                    IDEBrowserAutomationService.shared.notifyHarnessServerOutput(str, cwd: targetCwd)
                }
            }
        }
        
        let cleanBanner = collector.text.trimmingCharacters(in: .whitespacesAndNewlines)
        await MainActor.run {
            IDEBrowserAutomationService.shared.notifyHarnessServerOutput(cleanBanner, cwd: targetCwd)
        }
        let detectedHint: String = {
            if let u = IDEBrowserAutomationService.extractLiveServerURL(from: cleanBanner) {
                return "\nDetected Live Preview URL: \(u.absoluteString)"
            }
            return ""
        }()
        let resultMsg = """
        ✅ [Process running in background (PID: \(pid))]
        \(cleanBanner.isEmpty ? "Process active." : cleanBanner)\(detectedHint)
        
        The application/server has been launched in the background and is active.
        """
        
        NotificationCenter.default.post(
            name: NSNotification.Name("MicroCodeAgentTerminalCommand"),
            object: nil,
            userInfo: [
                "command": command,
                "output": resultMsg,
                "cwd": targetCwd,
                "exitCode": 0,
                "phase": "completed"
            ]
        )
        return resultMsg
    }
    
    /// Thread-safe, ~10fps throttled live stdout/stderr emitter (with trailing flush timer)
    /// so long-running shell commands stream output into the active chat tool card promptly
    /// without overwhelming MainActor layout.
    private final class LiveShellChunkEmitter: @unchecked Sendable {
        private let lock = NSLock()
        private let runId: String
        private let chatId: String?
        private let command: String
        private let cwd: String
        private var pending: String = ""
        private var pendingHasStderr: Bool = false
        private var trailingFlushScheduled: Bool = false
        private var started: Bool = false
        private var finished: Bool = false
        private var lastFlushUptime: TimeInterval = 0
        private let flushInterval: TimeInterval = 0.09

        init(runId: String, chatId: String?, command: String, cwd: String) {
            self.runId = runId
            self.chatId = chatId
            self.command = command
            self.cwd = cwd
        }

        func begin() {
            lock.lock()
            guard !started && !finished else {
                lock.unlock()
                return
            }
            started = true
            lock.unlock()
            let rid = runId, cid = chatId, cmd = command, dir = cwd
            // Use serial DispatchQueue.main.async so begin -> append -> end always execute in strict FIFO order.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    AgentService.shared.beginLiveShellOutput(chatId: cid, runId: rid, command: cmd, cwd: dir)
                }
            }
        }

        func append(_ data: Data, isStderr: Bool) {
            guard !data.isEmpty else { return }
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            appendText(text, isStderr: isStderr)
        }

        func appendText(_ text: String, isStderr: Bool) {
            guard !text.isEmpty else { return }
            var toEmit: String? = nil
            var emitStderr = isStderr
            var shouldScheduleTrailing = false
            lock.lock()
            if finished {
                lock.unlock()
                return
            }
            pending += text
            if isStderr { pendingHasStderr = true }
            // Cap pending buffer so runaway output never spikes memory
            if pending.count > 12_000 {
                pending = String(pending.suffix(8_000))
            }
            let now = ProcessInfo.processInfo.systemUptime
            if lastFlushUptime == 0 || (now - lastFlushUptime) >= flushInterval || pending.count >= 1_024 {
                toEmit = pending
                emitStderr = pendingHasStderr
                pending = ""
                pendingHasStderr = false
                lastFlushUptime = now
            } else if !trailingFlushScheduled {
                trailingFlushScheduled = true
                shouldScheduleTrailing = true
            }
            lock.unlock()
            if let chunk = toEmit {
                emitChunk(chunk, isStderr: emitStderr)
            } else if shouldScheduleTrailing {
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + flushInterval) { [weak self] in
                    self?.flushTrailing()
                }
            }
        }

        private func flushTrailing() {
            var toEmit: String? = nil
            var emitStderr = false
            lock.lock()
            trailingFlushScheduled = false
            if !finished && !pending.isEmpty {
                toEmit = pending
                emitStderr = pendingHasStderr
                pending = ""
                pendingHasStderr = false
                lastFlushUptime = ProcessInfo.processInfo.systemUptime
            }
            lock.unlock()
            if let chunk = toEmit {
                emitChunk(chunk, isStderr: emitStderr)
            }
        }

        func flushAndFinish() {
            lock.lock()
            let wasStarted = started
            finished = true
            let remaining = pending
            let emitStderr = pendingHasStderr
            pending = ""
            pendingHasStderr = false
            lock.unlock()
            if wasStarted && !remaining.isEmpty {
                emitChunk(remaining, isStderr: emitStderr)
            }
            guard wasStarted else { return }
            let rid = runId, cid = chatId
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    AgentService.shared.endLiveShellOutput(chatId: cid, runId: rid)
                }
            }
        }

        private func emitChunk(_ chunk: String, isStderr: Bool) {
            let rid = runId, cid = chatId, cmd = command, dir = cwd
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    AgentService.shared.appendLiveShellOutput(chatId: cid, runId: rid, chunk: chunk)
                }
            }
            NotificationCenter.default.post(
                name: NSNotification.Name("MicroCodeAgentTerminalCommand"),
                object: nil,
                userInfo: [
                    "phase": "output",
                    "runId": rid,
                    "command": cmd,
                    "cwd": dir,
                    "chunk": chunk,
                    "stream": isStderr ? "stderr" : "stdout"
                ]
            )
        }
    }

    private func executeStandardCommand(
        process: Process,
        command: String,
        targetCwd: String,
        timeout: Int,
        stdoutPipe: Pipe,
        stderrPipe: Pipe
    ) async throws -> String {
        let stdoutHandle = stdoutPipe.fileHandleForReading
        let stderrHandle = stderrPipe.fileHandleForReading
        
        let stdoutCollector = ProcessOutputCollector()
        let stderrCollector = ProcessOutputCollector()
        let runId = AgentExecutionContext.toolCallId ?? UUID().uuidString
        let liveEmitter = LiveShellChunkEmitter(
            runId: runId,
            chatId: AgentExecutionContext.chatId,
            command: command,
            cwd: targetCwd
        )
        defer { liveEmitter.flushAndFinish() }
        
        stdoutHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return } // EOF: stop, or the handler spins at 100% CPU
            stdoutCollector.appendData(chunk)
            liveEmitter.append(chunk, isStderr: false)
        }
        
        stderrHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return } // EOF: stop, or the handler spins at 100% CPU
            stderrCollector.appendData(chunk)
            liveEmitter.append(chunk, isStderr: true)
        }
        
        liveEmitter.begin()
        try process.run()
        
        NotificationCenter.default.post(
            name: NSNotification.Name("MicroCodeAgentTerminalCommand"),
            object: nil,
            userInfo: [
                "phase": "started",
                "runId": runId,
                "command": command,
                "cwd": targetCwd
            ]
        )
        
        let startTime = Date()
        var timedOut = false
        
        while process.isRunning {
            if Task.isCancelled {
                ShellProcessTree.terminateTree(process: process, forceKillAfter: 0.25)
                break
            }
            if Date().timeIntervalSince(startTime) > Double(timeout) {
                timedOut = true
                ShellProcessTree.terminateTree(process: process, forceKillAfter: 1.0)
                break
            }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        
        // Immediately disarm readabilityHandlers before reading any remaining buffered bytes.
        // Never call process.waitUntilExit() or blocking readToEnd() here: background compiler daemons
        // (e.g. dotnet VBCSCompiler / GradleDaemon) can inherit stdout/stderr pipes and keep EOF open indefinitely.
        stdoutHandle.readabilityHandler = nil
        stderrHandle.readabilityHandler = nil
        
        if !timedOut && !Task.isCancelled {
            let remOut = ShellProcessTree.drainAvailableBytesNonBlocking(from: stdoutHandle)
            if !remOut.isEmpty {
                stdoutCollector.appendData(remOut)
            }
            let remErr = ShellProcessTree.drainAvailableBytesNonBlocking(from: stderrHandle)
            if !remErr.isEmpty {
                stderrCollector.appendData(remErr)
            }
        }
        
        let stdout = String(data: stdoutCollector.data, encoding: .utf8) ?? ""
        let stderr = String(data: stderrCollector.data, encoding: .utf8) ?? ""
        
        try? stdoutHandle.close()
        try? stderrHandle.close()
        
        var output = stdout
        if !stderr.isEmpty { output += "\n[stderr]\n\(stderr)" }
        
        if timedOut {
            output = "⏱ [Command timed out after \(timeout)s]\n\(output)"
            NotificationCenter.default.post(
                name: NSNotification.Name("MicroCodeAgentTerminalCommand"),
                object: nil,
                userInfo: [
                    "command": command,
                    "output": output,
                    "cwd": targetCwd,
                    "exitCode": -1,
                    "phase": "completed"
                ]
            )
            throw ToolBoxError.executionFailed(output)
        }
        
        let exitCode = process.isRunning ? -1 : process.terminationStatus
        let didSucceed = exitCode == 0
        if !didSucceed { output = "[exit code: \(exitCode)]\n\(output)" }
        
        NotificationCenter.default.post(
            name: NSNotification.Name("MicroCodeAgentTerminalCommand"),
            object: nil,
            userInfo: [
                "command": command,
                "output": output,
                "cwd": targetCwd,
                "exitCode": Int(exitCode),
                "phase": "completed"
            ]
        )
        
        let boundedOutput = output.count > 1_000_000
            ? String(output.suffix(1_000_000)).trimmingCharacters(in: .whitespacesAndNewlines) + "\n... (leading output truncated at 1M chars)"
            : output
        guard didSucceed else {
            throw ToolBoxError.executionFailed(boundedOutput.isEmpty
                ? "Command exited with status \(exitCode)."
                : boundedOutput)
        }
        let lowerCmd = command.lowercased()
        if IDEBrowserAutomationService.extractLiveServerURL(from: boundedOutput) != nil
            || lowerCmd.contains("nohup ")
            || lowerCmd.contains("pm2 ")
            || lowerCmd.contains("docker ")
            || lowerCmd.contains("kill ")
            || lowerCmd.contains("pkill ")
            || lowerCmd.contains("lsof ") {
            await MainActor.run {
                IDEBrowserAutomationService.shared.notifyHarnessServerOutput(boundedOutput, cwd: targetCwd)
            }
        }
        return boundedOutput
    }
    
    /// Remote execution over russh / OpenSSH when a remote server / VPS / RunPod target is active
    private func executeRemote(command: String, server: RemoteConnectionConfig, params: [String: Any]) async throws -> String {
        var rawCwd = (params["cwd"] as? String) ?? ""
        let (localRoot, remoteWsPath) = await MainActor.run {
            (AgentToolBox.shared.effectiveWorkspaceRoot, RemoteWorkspaceManager.shared.currentWorkspace?.remotePath)
        }
        if let localRoot = localRoot, rawCwd.hasPrefix(localRoot) {
            rawCwd = remoteWsPath ?? ""
        }
        let targetCwd = rawCwd.trimmingCharacters(in: .whitespacesAndNewlines)
        let remoteCommand = targetCwd.isEmpty
            ? command
            : "cd -- \(AgentToolBox.posixQuote(targetCwd)) && \(command)"
        
        // Notify start
        NotificationCenter.default.post(
            name: NSNotification.Name("MicroCodeAgentTerminalCommand"),
            object: nil,
            userInfo: [
                "phase": "started",
                "command": "[SSH: \(server.name)] \(remoteCommand)",
                "cwd": targetCwd
            ]
        )
        
        // Fast path: if the Rust russh session is active for this server, execute over existing SSH channel
        if let backendOut = try? await BackendService.shared.executeRemoteCommand(id: server.id.uuidString, command: remoteCommand),
           !backendOut.hasPrefix("Error: Session not found") {
            NotificationCenter.default.post(
                name: NSNotification.Name("MicroCodeAgentTerminalCommand"),
                object: nil,
                userInfo: [
                    "command": "[SSH: \(server.name)] \(remoteCommand)",
                    "output": backendOut,
                    "cwd": targetCwd,
                    "exitCode": 0,
                    "phase": "completed"
                ]
            )
            return backendOut
        }
        
        // Unlock SSH key in macOS Keychain if present
        let keychainTask = Process()
        keychainTask.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-add")
        keychainTask.arguments = ["--apple-load-keychain"]
        keychainTask.standardInput = FileHandle.nullDevice
        keychainTask.standardOutput = FileHandle.nullDevice
        keychainTask.standardError = FileHandle.nullDevice
        try? keychainTask.run()
        while keychainTask.isRunning {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        
        var effectivePassword = server.password
        if effectivePassword.isEmpty {
            let serverId = server.id.uuidString
            let serverHost = server.host
            effectivePassword = await MainActor.run {
                KeychainManager.shared.readIntegrationSecret(account: "ssh_pwd_\(serverId)")
                    ?? KeychainManager.shared.readIntegrationSecret(account: "ssh_host_pwd_\(serverHost)")
                    ?? ""
            }
        }
        
        let rawOutput: String
        let exitCode: Int32
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        
        let controlSocketPath = WorkspaceStoragePaths.runtimeDirectory
            .appendingPathComponent("mc-ssh-%C")
            .path
        var args = [
            "-T",
            "-o", "ServerAliveInterval=15",
            "-o", "TCPKeepAlive=yes",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "ConnectTimeout=15",
            "-o", "ControlMaster=auto",
            "-o", "ControlPath=\(controlSocketPath)",
            "-o", "ControlPersist=10m",
            "-p", "\(server.port)"
        ]
        if server.forwardAgent {
            args.append("-A")
        }
        if !server.proxyJump.isEmpty {
            args.append(contentsOf: ["-J", server.proxyJump])
        }
        if !server.keyPath.isEmpty {
            let expanded = (server.keyPath as NSString).expandingTildeInPath
            if FileManager.default.fileExists(atPath: expanded) {
                args.append(contentsOf: ["-i", expanded, "-o", "IdentitiesOnly=yes"])
            }
        }
        args.append(contentsOf: ["--", "\(server.username)@\(server.host)", "sh -lc \(AgentToolBox.posixQuote(remoteCommand))"])
        process.arguments = args
        
        var env = ProcessInfo.processInfo.environment
        var tempAskPass: String? = nil
        
        if !effectivePassword.isEmpty {
            let unique = ProcessInfo.processInfo.globallyUniqueString
            let askPath = "/tmp/mc_ask_\(unique).sh"
            // Never write the password to disk; pass via in-memory environment variable MC_SSH_SECRET
            let askScript = "#!/bin/sh\nprintf '%s\\n' \"$MC_SSH_SECRET\"\n"
            FileManager.default.createFile(
                atPath: askPath,
                contents: Data(askScript.utf8),
                attributes: [.posixPermissions: 0o700]
            )
            env["MC_SSH_SECRET"] = effectivePassword
            env["SSH_ASKPASS"] = askPath
            env["SSH_ASKPASS_REQUIRE"] = "force"
            env["DISPLAY"] = ":0"
            tempAskPass = askPath
        }
        process.environment = env
        
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        
        do {
            try process.run()
            
            let timeout = (params["timeout"] as? Int) ?? 120
            let deadline = DispatchTime.now() + .seconds(timeout)
            DispatchQueue.global().asyncAfter(deadline: deadline) {
                if process.isRunning { process.terminate() }
            }
            
            async let outDataTask = Task.detached { stdoutPipe.fileHandleForReading.readDataToEndOfFile() }.value
            async let errDataTask = Task.detached { stderrPipe.fileHandleForReading.readDataToEndOfFile() }.value
            
            let outData = await outDataTask
            let errData = await errDataTask
            while process.isRunning {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            
            if let tempAskPass = tempAskPass { try? FileManager.default.removeItem(atPath: tempAskPass) }
            
            var combined = String(data: outData, encoding: .utf8) ?? ""
            if let errStr = String(data: errData, encoding: .utf8), !errStr.isEmpty {
                combined += (combined.isEmpty ? "" : "\n") + errStr
            }
            rawOutput = combined
            exitCode = process.terminationStatus
        } catch {
            if let tempAskPass = tempAskPass { try? FileManager.default.removeItem(atPath: tempAskPass) }
            throw ToolBoxError.executionFailed("Failed to launch SSH remote process: \(error.localizedDescription)")
        }
        
        let didSucceed = (exitCode == 0)
        let output = didSucceed ? rawOutput : "[exit code: \(exitCode)]\n\(rawOutput)"
        
        NotificationCenter.default.post(
            name: NSNotification.Name("MicroCodeAgentTerminalCommand"),
            object: nil,
            userInfo: [
                "command": "[SSH: \(server.name)] \(remoteCommand)",
                "output": output,
                "cwd": targetCwd,
                "exitCode": Int(exitCode),
                "phase": "completed"
            ]
        )
        
        let boundedOutput = output.count > 1_000_000
            ? String(output.suffix(1_000_000)).trimmingCharacters(in: .whitespacesAndNewlines) + "\n... (leading output truncated at 1M chars)"
            : output
        guard didSucceed else {
            throw ToolBoxError.executionFailed(boundedOutput.isEmpty
                ? "Remote SSH command exited with status \(exitCode)."
                : boundedOutput)
        }
        return boundedOutput
    }
}

struct GitStatusTool: AgentTool {
    let name = "git_status"
    let description = "Get git status of the current repository"
    let parameters = [
        ToolParameter(name: "path", type: "string", description: "Repository path", required: true)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        guard let path = params["path"] as? String else {
            throw ToolBoxError.invalidParams("path is required")
        }
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["status", "--short"]
        process.currentDirectoryURL = URL(fileURLWithPath: path)
        
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        
        try process.run()
        
        let data = await Task.detached { pipe.fileHandleForReading.readDataToEndOfFile() }.value
        
        while process.isRunning {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        
        return String(data: data, encoding: .utf8) ?? "No git status available"
    }
}

struct WebFetchTool: AgentTool {
    let name = "web_fetch"
    let description = "Fetch content from a URL"
    let parameters = [
        ToolParameter(name: "url", type: "string", description: "URL to fetch", required: true)
    ]
    
    /// Blocks non-HTTP schemes (file://, ftp://, data:…), cloud metadata endpoints and MicroCode's own
    /// local control bridge, so a prompt-injected agent cannot read local files or pivot via SSRF.
    static func rejectionReason(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return "only http(s) URLs are allowed"
        }
        guard let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !host.isEmpty else {
            return "URL has no host"
        }
        let blockedHosts: Set<String> = ["metadata.google.internal", "metadata", "instance-data", "0.0.0.0", "fd00:ec2::254"]
        if blockedHosts.contains(host) || host.hasPrefix("169.254.") || host.hasPrefix("fe80:") {
            return "link-local / cloud metadata addresses are blocked"
        }
        let isLoopback = host == "localhost" || host == "::1" || host.hasPrefix("127.") || host.hasSuffix(".localhost")
        if isLoopback, let port = url.port, MCPServer.reservedLocalControlPorts.contains(port) {
            return "MicroCode's local control bridge is not reachable from agent tools"
        }
        return nil
    }

    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            if let target = request.url, WebFetchTool.rejectionReason(for: target) == nil {
                completionHandler(request)
            } else {
                completionHandler(nil) // stop at the redirect instead of following it into a blocked target
            }
        }
    }

    func execute(params: [String: Any]) async throws -> String {
        guard let urlStr = params["url"] as? String,
              let url = URL(string: urlStr.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw ToolBoxError.invalidParams("valid url is required")
        }
        if let reason = Self.rejectionReason(for: url) {
            throw ToolBoxError.executionFailed("web_fetch refused '\(urlStr.prefix(200))': \(reason)")
        }

        let (data, _) = try await URLSession.shared.data(from: url, delegate: RedirectGuard())
        let content = String(data: data, encoding: .utf8) ?? ""
        
        if content.count > 500_000 {
            return String(content.prefix(500_000)) + "\n... (truncated at 500K chars)"
        }
        return content
    }
}

struct WebSearchTool: AgentTool {
    let name = "web_search"
    let description = "Search the live web for up-to-date information, news, documentation, company data, or statistics. Returns structured titles, URLs, and snippets. Always prefer this over writing curl/python web scraping scripts in shell."
    let parameters = [
        ToolParameter(name: "query", type: "string", description: "Search query (supports Thai, English, and operators like site:)", required: true),
        ToolParameter(name: "max_results", type: "integer", description: "Maximum results to return (default: 8, max: 15)", required: false)
    ]

    private struct SearchHit {
        let title: String
        let url: String
        let snippet: String
    }

    func execute(params: [String: Any]) async throws -> String {
        let rawQuery = ((params["query"] as? String) ?? (params["q"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawQuery.isEmpty else {
            throw ToolBoxError.invalidParams("query is required")
        }
        let requestedMax: Int = {
            if let n = params["max_results"] as? Int { return n }
            if let s = params["max_results"] as? String, let n = Int(s) { return n }
            return 8
        }()
        let limit = min(max(requestedMax, 1), 15)

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var hits = await searchDuckDuckGoHTML(query: rawQuery, limit: limit, session: session)
        if hits.isEmpty {
            hits = await searchDuckDuckGoLite(query: rawQuery, limit: limit, session: session)
        }
        if hits.isEmpty {
            hits = await searchWikipediaFallback(query: rawQuery, limit: min(limit, 6), session: session)
        }

        guard !hits.isEmpty else {
            return "No web search results found for: \"\(rawQuery)\". Try broader or simpler keywords, or fetch a known URL directly with web_fetch."
        }

        var lines: [String] = ["Web search results for \"\(rawQuery)\" (\(hits.count) results):"]
        for (idx, hit) in hits.prefix(limit).enumerated() {
            lines.append("")
            lines.append("\(idx + 1). \(hit.title)")
            lines.append("   URL: \(hit.url)")
            if !hit.snippet.isEmpty {
                lines.append("   Snippet: \(hit.snippet)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private func searchDuckDuckGoHTML(query: String, limit: Int, session: URLSession) async -> [SearchHit] {
        var comps = URLComponents(string: "https://html.duckduckgo.com/html/")
        comps?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "kl", value: "wt-wt")
        ]
        guard let url = comps?.url else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("th-TH,th;q=0.9,en-US;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              http.statusCode == 200,
              let html = String(data: data, encoding: .utf8), !html.isEmpty else {
            return []
        }

        let titleRegex = try? NSRegularExpression(
            pattern: #"<a[^>]*class="[^"]*result__a[^"]*"[^>]*href="([^"]+)"[^>]*>([\s\S]*?)</a>"#,
            options: [.caseInsensitive]
        )
        let snippetRegex = try? NSRegularExpression(
            pattern: #"<(?:a|div)[^>]*class="[^"]*result__snippet[^"]*"[^>]*>([\s\S]*?)</(?:a|div)>"#,
            options: [.caseInsensitive]
        )
        guard let titleRegex else { return [] }
        let nsHtml = html as NSString
        let fullRange = NSRange(location: 0, length: nsHtml.length)
        let titleMatches = titleRegex.matches(in: html, range: fullRange)
        let snippetMatches = snippetRegex?.matches(in: html, range: fullRange) ?? []

        var results: [SearchHit] = []
        var seenURLs = Set<String>()
        for (i, match) in titleMatches.enumerated() {
            if results.count >= limit { break }
            guard match.numberOfRanges >= 3 else { continue }
            let rawHref = Self.decodeHTMLEntities(nsHtml.substring(with: match.range(at: 1)))
            let resolvedURL = Self.resolveDDGLink(rawHref)
            guard !resolvedURL.isEmpty, resolvedURL.hasPrefix("http"), !seenURLs.contains(resolvedURL) else { continue }
            let title = Self.stripHTML(nsHtml.substring(with: match.range(at: 2)))
            guard !title.isEmpty else { continue }
            let snippet: String = {
                guard i < snippetMatches.count, snippetMatches[i].numberOfRanges >= 2 else { return "" }
                return Self.stripHTML(nsHtml.substring(with: snippetMatches[i].range(at: 1)))
            }()
            seenURLs.insert(resolvedURL)
            results.append(SearchHit(title: title, url: resolvedURL, snippet: snippet))
        }
        return results
    }

    private func searchDuckDuckGoLite(query: String, limit: Int, session: URLSession) async -> [SearchHit] {
        var comps = URLComponents(string: "https://lite.duckduckgo.com/lite/")
        comps?.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = comps?.url else { return [] }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        req.setValue("th-TH,th;q=0.9,en-US;q=0.8,en;q=0.7", forHTTPHeaderField: "Accept-Language")

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              http.statusCode == 200,
              let html = String(data: data, encoding: .utf8), !html.isEmpty else {
            return []
        }

        let linkRegex = try? NSRegularExpression(
            pattern: #"<a[^>]*class=['"]result-link['"][^>]*href=['"]([^'"]+)['"][^>]*>([\s\S]*?)</a>"#,
            options: [.caseInsensitive]
        )
        let snipRegex = try? NSRegularExpression(
            pattern: #"<td[^>]*class=['"]result-snippet['"][^>]*>([\s\S]*?)</td>"#,
            options: [.caseInsensitive]
        )
        guard let linkRegex else { return [] }
        let nsHtml = html as NSString
        let fullRange = NSRange(location: 0, length: nsHtml.length)
        let links = linkRegex.matches(in: html, range: fullRange)
        let snips = snipRegex?.matches(in: html, range: fullRange) ?? []

        var results: [SearchHit] = []
        var seenURLs = Set<String>()
        for (i, match) in links.enumerated() {
            if results.count >= limit { break }
            guard match.numberOfRanges >= 3 else { continue }
            let rawHref = Self.decodeHTMLEntities(nsHtml.substring(with: match.range(at: 1)))
            let resolvedURL = Self.resolveDDGLink(rawHref)
            guard !resolvedURL.isEmpty, resolvedURL.hasPrefix("http"), !seenURLs.contains(resolvedURL) else { continue }
            let title = Self.stripHTML(nsHtml.substring(with: match.range(at: 2)))
            guard !title.isEmpty else { continue }
            let snippet: String = {
                guard i < snips.count, snips[i].numberOfRanges >= 2 else { return "" }
                return Self.stripHTML(nsHtml.substring(with: snips[i].range(at: 1)))
            }()
            seenURLs.insert(resolvedURL)
            results.append(SearchHit(title: title, url: resolvedURL, snippet: snippet))
        }
        return results
    }

    private func searchWikipediaFallback(query: String, limit: Int, session: URLSession) async -> [SearchHit] {
        let hasThai = query.unicodeScalars.contains { $0.value >= 0x0E00 && $0.value <= 0x0E7F }
        let lang = hasThai ? "th" : "en"
        var comps = URLComponents(string: "https://\(lang).wikipedia.org/w/api.php")
        comps?.queryItems = [
            URLQueryItem(name: "action", value: "query"),
            URLQueryItem(name: "list", value: "search"),
            URLQueryItem(name: "srsearch", value: query),
            URLQueryItem(name: "srlimit", value: String(limit)),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = comps?.url else { return [] }
        var req = URLRequest(url: url)
        req.setValue("MicroCode/2.5 (https://microcode.dotmini.net)", forHTTPHeaderField: "User-Agent")

        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let queryObj = json["query"] as? [String: Any],
              let items = queryObj["search"] as? [[String: Any]] else {
            return []
        }

        return items.compactMap { item in
            guard let title = item["title"] as? String, !title.isEmpty else { return nil }
            let slug = title.replacingOccurrences(of: " ", with: "_")
                .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title
            let pageURL = "https://\(lang).wikipedia.org/wiki/\(slug)"
            let snippet = Self.stripHTML(item["snippet"] as? String ?? "")
            return SearchHit(title: title, url: pageURL, snippet: snippet)
        }
    }

    private static func resolveDDGLink(_ href: String) -> String {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = trimmed.hasPrefix("//") ? "https:\(trimmed)" : trimmed
        if let comps = URLComponents(string: normalized),
           let uddg = comps.queryItems?.first(where: { $0.name == "uddg" })?.value,
           !uddg.isEmpty {
            return uddg
        }
        return normalized
    }

    private static func stripHTML(_ raw: String) -> String {
        let withoutTags = raw.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let decoded = decodeHTMLEntities(withoutTags)
        return decoded
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func decodeHTMLEntities(_ s: String) -> String {
        var out = s
        let map: [(String, String)] = [
            ("&amp;", "&"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"),
            ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " ")
        ]
        for (k, v) in map {
            out = out.replacingOccurrences(of: k, with: v)
        }
        return out
    }
}

// MARK: - Enhanced Tools for Project Operations

struct CreateDirectoryTool: AgentTool {
    let name = "create_directory"
    let description = "Create a directory (and parent directories if needed)"
    let parameters = [
        ToolParameter(name: "path", type: "string", description: "Absolute path of the directory to create", required: true)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        guard let path = params["path"] as? String else {
            throw ToolBoxError.invalidParams("path is required")
        }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return "✅ Created directory: \(url.lastPathComponent)"
    }
}

struct RenameFileTool: AgentTool {
    let name = "rename_file"
    let description = "Rename or move a file from one path to another"
    let parameters = [
        ToolParameter(name: "old_path", type: "string", description: "Current file path", required: true),
        ToolParameter(name: "new_path", type: "string", description: "New file path", required: true)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        guard let oldPath = params["old_path"] as? String,
              let newPath = params["new_path"] as? String else {
            throw ToolBoxError.invalidParams("old_path and new_path are required")
        }
        
        let oldURL = URL(fileURLWithPath: oldPath)
        let newURL = URL(fileURLWithPath: newPath)
        
        // Create parent directory if needed
        try FileManager.default.createDirectory(at: newURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: oldURL, to: newURL)
        return "✅ Renamed: \(oldURL.lastPathComponent) → \(newURL.lastPathComponent)"
    }
}

struct FindSymbolTool: AgentTool {
    let name = "find_symbol"
    let description = "Find function, class, struct, protocol, enum definitions and call-site references in the workspace. Ranks symbol declarations above call sites."
    let parameters = [
        ToolParameter(name: "symbol", type: "string", description: "Symbol name to find (function, class, struct name)", required: true),
        ToolParameter(name: "directory", type: "string", description: "Directory to search in (optional, defaults to active workspace)", required: false),
        ToolParameter(name: "type", type: "string", description: "Symbol type: function, class, struct, enum, or all (default: all)", required: false)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        let symbolOpt = (params["symbol"] as? String) ?? (params["query"] as? String) ?? (params["pattern"] as? String)
        let explicitDir = (params["directory"] as? String) ?? (params["path"] as? String)
        let directoryOpt: String?
        if let explicitDir, !explicitDir.isEmpty {
            directoryOpt = explicitDir
        } else {
            directoryOpt = await MainActor.run { AgentToolBox.shared.effectiveWorkspaceRoot }
        }
        guard let symbol = symbolOpt, !symbol.isEmpty,
              let directory = directoryOpt, !directory.isEmpty else {
            throw ToolBoxError.invalidParams("symbol and directory are required")
        }
        
        let symbolType = params["type"] as? String ?? "all"
        let output = await HybridCodebaseSearchEngine.shared.searchSymbolDefinitionsAndReferences(
            symbol: symbol,
            symbolType: symbolType,
            directory: directory
        )
        return output.count > 100_000 ? String(output.prefix(100_000)) + "\n... (results truncated)" : output
    }
}

struct PatchFileTool: AgentTool {
    let name = "patch_file"
    let description = "Apply multiple find-and-replace edits to a file atomically in a single operation. More efficient than multiple replace_in_file calls."
    let parameters = [
        ToolParameter(name: "path", type: "string", description: "Absolute file path", required: true),
        ToolParameter(name: "edits", type: "string", description: "JSON array of edits: [{\"old\": \"text to find\", \"new\": \"replacement text\"}, ...]", required: true)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        guard let path = params["path"] as? String else {
            throw ToolBoxError.invalidParams("path is required")
        }
        
        let url = URL(fileURLWithPath: path)
        var workingContent = try String(contentsOf: url, encoding: .utf8)
        
        var parsedEdits: [[String: Any]] = []
        if let editsArray = params["edits"] as? [[String: Any]] {
            parsedEdits = editsArray
        } else if let editsStr = params["edits"] as? String,
                  let editsData = editsStr.data(using: .utf8),
                  let jsonArr = try? JSONSerialization.jsonObject(with: editsData) as? [[String: Any]] {
            parsedEdits = jsonArr
        } else {
            throw ToolBoxError.invalidParams("edits must be a valid JSON array of {\"old\": ..., \"new\": ...} objects")
        }
        
        guard !parsedEdits.isEmpty else {
            throw ToolBoxError.invalidParams("edits array cannot be empty")
        }
        
        var appliedCount = 0
        var failedEdits: [String] = []
        
        for (idx, edit) in parsedEdits.enumerated() {
            let old = (edit["old"] as? String) ?? (edit["old_text"] as? String)
            let new = (edit["new"] as? String) ?? (edit["new_text"] as? String)
            guard let oldText = old, let newText = new else {
                failedEdits.append("Edit #\(idx + 1): missing 'old' or 'new' field")
                continue
            }
            
            switch smartReplaceInContent(workingContent, oldText: oldText, newText: newText) {
            case .updated(let nextContent):
                workingContent = nextContent
                appliedCount += 1
            case .notFound:
                let preview = oldText.prefix(80).replacingOccurrences(of: "\n", with: "\\n")
                failedEdits.append("Edit #\(idx + 1) not found: \"\(preview)...\"")
            case .ambiguous(let count):
                let preview = oldText.prefix(80).replacingOccurrences(of: "\n", with: "\\n")
                failedEdits.append("Edit #\(idx + 1) matched \(count) places (not unique): \"\(preview)...\"")
            }
        }
        
        // Atomic guarantee: never write a half-patched file to disk if any edit failed
        if !failedEdits.isEmpty {
            throw ToolBoxError.executionFailed("Atomic patch_file aborted on \(url.lastPathComponent) (\(failedEdits.count)/\(parsedEdits.count) edit(s) failed; file was NOT modified):\n" + failedEdits.joined(separator: "\n"))
        }
        
        try workingContent.write(to: url, atomically: true, encoding: .utf8)
        let savedPatchContent = workingContent
        await MainActor.run {
            PreviewHotReloadEngine.shared.notifyFileSaved(path: url.path, content: savedPatchContent, source: "Agent")
        }
        return "✅ Applied all \(appliedCount) edit(s) atomically to \(url.lastPathComponent)"
    }
}

/// AGY-style multi-chunk atomic replacement tool (`multi_replace_in_file`)
struct MultiReplaceInFileTool: AgentTool {
    let name = "multi_replace_in_file"
    let description = "Apply multiple non-adjacent replacements to a single file atomically (AGY-style). Supports optional start_line/end_line scoping per chunk so identical snippets in different functions never collide."
    let parameters = [
        ToolParameter(name: "path", type: "string", description: "Absolute file path (or TargetFile)", required: true),
        ToolParameter(name: "edits", type: "string", description: "JSON array of replacement chunks: [{\"old_text\": \"...\", \"new_text\": \"...\", \"start_line\": 10, \"end_line\": 25}, ...]", required: true)
    ]

    func execute(params: [String: Any]) async throws -> String {
        let rawPath = (params["path"] as? String) ?? (params["TargetFile"] as? String)
        guard let path = rawPath, !path.isEmpty else {
            throw ToolBoxError.invalidParams("path (or TargetFile) is required")
        }

        let url = URL(fileURLWithPath: path)
        var workingContent = try String(contentsOf: url, encoding: .utf8)

        let rawChunks: Any? = params["edits"] ?? params["replacement_chunks"] ?? params["ReplacementChunks"]
        var chunks: [[String: Any]] = []
        if let arr = rawChunks as? [[String: Any]] {
            chunks = arr
        } else if let jsonStr = rawChunks as? String,
                  let data = jsonStr.data(using: .utf8),
                  let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
            chunks = arr
        } else {
            throw ToolBoxError.invalidParams("edits / replacement_chunks must be a valid JSON array of chunk objects")
        }

        guard !chunks.isEmpty else {
            throw ToolBoxError.invalidParams("edits array cannot be empty")
        }

        var appliedCount = 0
        var failedChunks: [String] = []

        for (idx, chunk) in chunks.enumerated() {
            let oldOpt = (chunk["old_text"] as? String) ?? (chunk["old"] as? String) ?? (chunk["TargetContent"] as? String)
            let newOpt = (chunk["new_text"] as? String) ?? (chunk["new"] as? String) ?? (chunk["ReplacementContent"] as? String)
            guard let oldText = oldOpt, let newText = newOpt else {
                failedChunks.append("Chunk #\(idx + 1): missing old_text/TargetContent or new_text/ReplacementContent")
                continue
            }

            let startLine = (chunk["start_line"] as? Int) ?? (chunk["StartLine"] as? Int)
            let endLine = (chunk["end_line"] as? Int) ?? (chunk["EndLine"] as? Int)

            if let sLine = startLine, let eLine = endLine, sLine >= 1, eLine >= sLine {
                let allLines = workingContent.components(separatedBy: "\n")
                let clampedStart = max(1, min(sLine, allLines.count)) - 1
                let clampedEnd = max(clampedStart, min(eLine, allLines.count) - 1)
                let sliceLines = Array(allLines[clampedStart...clampedEnd])
                let sliceText = sliceLines.joined(separator: "\n")
                if case .updated(let updatedSlice) = smartReplaceInContent(sliceText, oldText: oldText, newText: newText) {
                    var newAllLines = allLines
                    newAllLines.replaceSubrange(clampedStart...clampedEnd, with: updatedSlice.components(separatedBy: "\n"))
                    workingContent = newAllLines.joined(separator: "\n")
                    appliedCount += 1
                    continue
                }
            }

            switch smartReplaceInContent(workingContent, oldText: oldText, newText: newText) {
            case .updated(let nextContent):
                workingContent = nextContent
                appliedCount += 1
            case .notFound:
                let preview = oldText.prefix(80).replacingOccurrences(of: "\n", with: "\\n")
                failedChunks.append("Chunk #\(idx + 1) not found: \"\(preview)...\"")
            case .ambiguous(let count):
                let preview = oldText.prefix(80).replacingOccurrences(of: "\n", with: "\\n")
                failedChunks.append("Chunk #\(idx + 1) matched \(count) places (specify start_line/end_line): \"\(preview)...\"")
            }
        }

        if !failedChunks.isEmpty {
            throw ToolBoxError.executionFailed("Atomic multi_replace_in_file aborted on \(url.lastPathComponent) (\(failedChunks.count)/\(chunks.count) failed):\n" + failedChunks.joined(separator: "\n"))
        }

        try workingContent.write(to: url, atomically: true, encoding: .utf8)
        let savedMultiContent = workingContent
        await MainActor.run {
            PreviewHotReloadEngine.shared.notifyFileSaved(path: url.path, content: savedMultiContent, source: "Agent")
        }
        return "✅ Applied \(appliedCount) chunk(s) atomically to \(url.lastPathComponent)"
    }
}

/// OpenAI Codex V4A & Unified Diff multi-file patch tool (`apply_patch`)
struct ApplyPatchTool: AgentTool {
    let name = "apply_patch"
    let description = "Apply a multi-file Codex V4A patch (*** Begin Patch ... *** Update/Add/Delete File: ...) or unified git diff across the workspace atomically."
    let parameters = [
        ToolParameter(name: "patch", type: "string", description: "The patch string in Codex V4A format (*** Begin Patch ... *** End Patch) or unified diff format", required: true)
    ]

    func execute(params: [String: Any]) async throws -> String {
        let rawPatch = (params["patch"] as? String) ?? (params["input"] as? String) ?? (params["diff"] as? String)
        guard let patchText = rawPatch, !patchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolBoxError.invalidParams("patch is required")
        }

        guard let defaultRoot = await MainActor.run(body: { AgentToolBox.shared.effectiveWorkspaceRoot }), !defaultRoot.isEmpty else {
            throw ToolBoxError.executionFailed("Open a workspace before applying patches")
        }
        if patchText.contains("*** Begin Patch") || patchText.contains("*** Update File:") || patchText.contains("*** Add File:") {
            return try applyCodexV4APatch(patchText, workspaceRoot: defaultRoot)
        } else {
            return try await applyUnifiedGitDiff(patchText, workspaceRoot: defaultRoot)
        }
    }

    /// Resolves a patch target and refuses anything that escapes the workspace
    /// (absolute paths elsewhere, `~`, `..`, or symlinks pointing outside).
    private func resolveFilePath(_ raw: String, workspaceRoot: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate: String
        if trimmed.hasPrefix("/") {
            candidate = trimmed
        } else if trimmed.hasPrefix("~") {
            candidate = (trimmed as NSString).expandingTildeInPath
        } else {
            candidate = (workspaceRoot as NSString).appendingPathComponent(trimmed)
        }
        guard !trimmed.isEmpty, WorkspacePathPolicy.contains(candidate, in: workspaceRoot) else {
            throw ToolBoxError.executionFailed("apply_patch refused: '\(trimmed)' is outside the active workspace (\(workspaceRoot)).")
        }
        return candidate
    }

    private func applyCodexV4APatch(_ patch: String, workspaceRoot: String) throws -> String {
        let lines = patch.components(separatedBy: "\n")
        var idx = 0
        var updatedFiles: [String] = []
        var addedFiles: [String] = []
        var deletedFiles: [String] = []

        while idx < lines.count {
            let line = lines[idx]
            if line.hasPrefix("*** Add File:") {
                let relPath = String(line.dropFirst("*** Add File:".count)).trimmingCharacters(in: .whitespaces)
                let fullPath = try resolveFilePath(relPath, workspaceRoot: workspaceRoot)
                idx += 1
                var newLines: [String] = []
                while idx < lines.count && !lines[idx].hasPrefix("*** ") {
                    let l = lines[idx]
                    if l.hasPrefix("+") {
                        newLines.append(String(l.dropFirst()))
                    } else {
                        newLines.append(l)
                    }
                    idx += 1
                }
                let fileURL = URL(fileURLWithPath: fullPath)
                try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                let joinedNew = newLines.joined(separator: "\n")
                try joinedNew.write(to: fileURL, atomically: true, encoding: .utf8)
                Task { @MainActor in
                    PreviewHotReloadEngine.shared.notifyFileSaved(path: fileURL.path, content: joinedNew, source: "Agent")
                }
                addedFiles.append((fullPath as NSString).lastPathComponent)
            } else if line.hasPrefix("*** Delete File:") {
                let relPath = String(line.dropFirst("*** Delete File:".count)).trimmingCharacters(in: .whitespaces)
                let fullPath = try resolveFilePath(relPath, workspaceRoot: workspaceRoot)
                if FileManager.default.fileExists(atPath: fullPath) {
                    try FileManager.default.removeItem(atPath: fullPath)
                    deletedFiles.append((fullPath as NSString).lastPathComponent)
                }
                idx += 1
            } else if line.hasPrefix("*** Update File:") {
                let relPath = String(line.dropFirst("*** Update File:".count)).trimmingCharacters(in: .whitespaces)
                let fullPath = try resolveFilePath(relPath, workspaceRoot: workspaceRoot)
                let fileURL = URL(fileURLWithPath: fullPath)
                var content = try String(contentsOf: fileURL, encoding: .utf8)
                idx += 1

                var oldHunkLines: [String] = []
                var newHunkLines: [String] = []

                func flushHunk() throws {
                    guard !oldHunkLines.isEmpty || !newHunkLines.isEmpty else { return }
                    let oldBlock = oldHunkLines.joined(separator: "\n")
                    let newBlock = newHunkLines.joined(separator: "\n")
                    oldHunkLines.removeAll()
                    newHunkLines.removeAll()
                    guard !oldBlock.isEmpty else { return }
                    switch smartReplaceInContent(content, oldText: oldBlock, newText: newBlock) {
                    case .updated(let next):
                        content = next
                    case .notFound:
                        throw ToolBoxError.executionFailed("apply_patch hunk not found in \((fullPath as NSString).lastPathComponent):\n\(oldBlock.prefix(160))")
                    case .ambiguous(let count):
                        throw ToolBoxError.executionFailed("apply_patch hunk matched \(count) locations in \((fullPath as NSString).lastPathComponent); add more context lines.")
                    }
                }

                while idx < lines.count && !lines[idx].hasPrefix("*** ") {
                    let hLine = lines[idx]
                    if hLine.hasPrefix("@@") {
                        try flushHunk()
                    } else if hLine.hasPrefix("-") {
                        oldHunkLines.append(String(hLine.dropFirst()))
                    } else if hLine.hasPrefix("+") {
                        newHunkLines.append(String(hLine.dropFirst()))
                    } else if hLine.hasPrefix(" ") {
                        let ctx = String(hLine.dropFirst())
                        oldHunkLines.append(ctx)
                        newHunkLines.append(ctx)
                    } else if !hLine.trimmingCharacters(in: .whitespaces).isEmpty {
                        oldHunkLines.append(hLine)
                        newHunkLines.append(hLine)
                    }
                    idx += 1
                }
                try flushHunk()
                try content.write(to: fileURL, atomically: true, encoding: .utf8)
                let savedSnapshot = content
                Task { @MainActor in
                    PreviewHotReloadEngine.shared.notifyFileSaved(path: fileURL.path, content: savedSnapshot, source: "Agent")
                }
                updatedFiles.append((fullPath as NSString).lastPathComponent)
            } else {
                idx += 1
            }
        }

        var summary: [String] = []
        if !updatedFiles.isEmpty { summary.append("Updated: \(updatedFiles.joined(separator: ", "))") }
        if !addedFiles.isEmpty { summary.append("Added: \(addedFiles.joined(separator: ", "))") }
        if !deletedFiles.isEmpty { summary.append("Deleted: \(deletedFiles.joined(separator: ", "))") }
        return "✅ apply_patch succeeded (\(summary.isEmpty ? "no file changes" : summary.joined(separator: " | ")))"
    }

    private func applyUnifiedGitDiff(_ diff: String, workspaceRoot: String) async throws -> String {
        let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("microcode_patch_\(UUID().uuidString).diff")
        try diff.write(to: tmpURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmpURL) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = ["apply", "--whitespace=nowarn", tmpURL.path]
        proc.currentDirectoryURL = URL(fileURLWithPath: workspaceRoot)
        let pipe = Pipe()
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = pipe
        proc.standardError = pipe
        try proc.run()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        while proc.isRunning {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        if proc.terminationStatus == 0 {
            return "✅ Applied unified diff cleanly in \(workspaceRoot)"
        }
        throw ToolBoxError.executionFailed("git apply failed (exit \(proc.terminationStatus)): \(out)")
    }
}

struct MultiFileReadTool: AgentTool {
    let name = "multi_file_read"
    let description = "Read multiple files at once in parallel across CPU cores. More efficient than multiple file_read calls. Returns combined content with file headers."
    let parameters = [
        ToolParameter(name: "paths", type: "string", description: "Comma-separated list of absolute file paths to read", required: true),
        ToolParameter(name: "max_lines", type: "integer", description: "Maximum lines per file (default: 100)", required: false)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        guard let pathsStr = params["paths"] as? String else {
            throw ToolBoxError.invalidParams("paths is required")
        }
        
        let maxLines = params["max_lines"] as? Int ?? 100
        let paths = pathsStr
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        
        guard !paths.isEmpty else { return "" }
        
        // Read & slice all files across all CPU cores simultaneously via PerformanceManager.parallelMap
        let perFileSections: [(section: String, charCount: Int)] = await Task.detached(priority: .userInitiated) {
            PerformanceManager.parallelMap(paths, minItemsPerCore: 1) { path in
                let url = URL(fileURLWithPath: path)
                do {
                    let content = try String(contentsOf: url, encoding: .utf8)
                    let lines = content.components(separatedBy: "\n")
                    let limited = Array(lines.prefix(maxLines))
                    let fileContent = limited.enumerated().map { "\($0.offset + 1): \($0.element)" }.joined(separator: "\n")
                    let truncated = lines.count > maxLines
                    var sec = "\n═══ \(url.lastPathComponent) (Lines 1-\(limited.count) of \(lines.count)) ═══\n" + fileContent
                    if truncated { sec += "\n... (\(lines.count - maxLines) more lines)" }
                    sec += "\n"
                    return (sec, fileContent.count)
                } catch {
                    let sec = "\n═══ \(url.lastPathComponent) ═══\n⚠️ Error: \(error.localizedDescription)\n"
                    return (sec, 0)
                }
            }
        }.value
        
        var result = ""
        var totalChars = 0
        let charBudget = 12000 // Total budget across all files
        for item in perFileSections {
            guard totalChars < charBudget else {
                result += "\n--- (remaining files skipped - token budget reached) ---"
                break
            }
            result += item.section
            totalChars += item.charCount
        }
        
        return result
    }
}

// MARK: - MCP Client for External Tools (Python MCP Server)

@MainActor
class MCPClient: ObservableObject {
    static let shared = MCPClient()
    
    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var stdoutBuffer = ""
    private var activeWorkspacePath: String?
    
    @Published var isConnected = false
    @Published var availableTools: [MCPToolSchema] = []
    
    private var pendingRequests: [Int: (Result<Any, Error>) -> Void] = [:]
    private var requestIdCounter = 1
    
    struct MCPToolSchema: Codable {
        let name: String
        let description: String
        let inputSchema: [String: AnyCodable]
    }
    
    /// Records the workspace path lazily without spawning the Python MCP server until needed.
    func configure(workspacePath: String) {
        if isConnected, activeWorkspacePath != workspacePath {
            stop()
        }
        activeWorkspacePath = workspacePath
    }
    
    func start(workspacePath: String) {
        if isConnected, activeWorkspacePath == workspacePath { return }
        if isConnected { stop() }
        
        let process = Process()
        
        var scriptPath: String? = Bundle.main.path(forResource: "mcp-server", ofType: "py")
        if scriptPath == nil || !FileManager.default.fileExists(atPath: scriptPath!) {
            let bundleRes = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/mcp-server.py").path
            if FileManager.default.fileExists(atPath: bundleRes) {
                scriptPath = bundleRes
            }
        }
        #if DEBUG
        // Dev-only fallbacks (SwiftPM builds without the bundled resource). Release builds must never
        // execute a `mcp-server.py` supplied by whatever folder the user happened to open.
        if scriptPath == nil || !FileManager.default.fileExists(atPath: scriptPath!) {
            let wsCandidate = (workspacePath as NSString).appendingPathComponent("mcp-server.py")
            if FileManager.default.fileExists(atPath: wsCandidate) {
                scriptPath = wsCandidate
            }
        }
        if scriptPath == nil || !FileManager.default.fileExists(atPath: scriptPath!) {
            let cwdCandidate = FileManager.default.currentDirectoryPath + "/mcp-server.py"
            if FileManager.default.fileExists(atPath: cwdCandidate) {
                scriptPath = cwdCandidate
            }
        }
        #endif
        
        guard let path = scriptPath, FileManager.default.fileExists(atPath: path) else {
            print("[MCPClient] Error: mcp-server.py not found across bundle, workspace, CWD, or repo root")
            return
        }
        
        // Safely check for a real Python binary (preferring MicroCode Portable Runtime first) before attempting to spawn
        let portablePython = RuntimeManager.shared.runtimesDir.appendingPathComponent("python/bin/python3").path
        let safePython = [
            portablePython,
            "/opt/homebrew/bin/python3",
            "/usr/local/bin/python3",
            "\(FileManager.default.homeDirectoryForCurrentUser.path)/.pyenv/shims/python3"
        ].first(where: { DeveloperToolsGuard.isSafeToExecute($0) }) ?? (DeveloperToolsGuard.hasCommandLineTools && FileManager.default.isExecutableFile(atPath: "/usr/bin/python3") ? "/usr/bin/python3" : nil)
        
        guard let pythonExe = safePython else {
            print("[MCPClient] Safe Python binary not found. Skipping external Python MCP server.")
            return
        }
        
        process.executableURL = URL(fileURLWithPath: pythonExe)
        process.arguments = ["-u", path]
        
        var env = ProcessInfo.processInfo.environment
        env["MICROCODE_WORKSPACE"] = workspacePath
        env["MICROCODE_BRIDGE_TOKEN"] = MCPServer.bridgeToken
        process.environment = env

        let stdin = Pipe()
        let stdout = Pipe()
        
        process.standardInput = stdin
        process.standardOutput = stdout
        
        self.process = process
        self.stdinPipe = stdin
        self.stdoutPipe = stdout
        self.activeWorkspacePath = workspacePath
        self.stdoutBuffer = ""
        
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return } // EOF: stop, or the handler spins at 100% CPU
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            DispatchQueue.main.async {
                self?.handleOutput(data)
            }
        }
        
        do {
            try process.run()
            isConnected = true
            print("[MCPClient] Started mcp-server.py")
            
            sendRequest(method: "initialize", params: [:]) { result in
                switch result {
                case .success(let res):
                    print("[MCPClient] Initialized: \(res)")
                    self.sendNotification(method: "notifications/initialized")
                    self.fetchTools()
                case .failure(let err):
                    print("[MCPClient] Init Error: \(err)")
                }
            }
        } catch {
            print("[MCPClient] Failed to start process: \(error)")
        }
    }
    
    func stop() {
        let shutdownError = NSError(domain: "MCP", code: -2, userInfo: [NSLocalizedDescriptionKey: "MCP connection closed"])
        let callbacks = pendingRequests.values
        pendingRequests.removeAll()
        callbacks.forEach { $0(.failure(shutdownError)) }
        process?.terminate()
        isConnected = false
        process = nil
        stdinPipe = nil
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        stdoutPipe = nil
        availableTools = []
        activeWorkspacePath = nil
        stdoutBuffer = ""
    }
    
    /// Non-blocking warm-up: ensures the MCP server process is launched without sleeping on the turn hot-path.
    func warmUpIfNeeded(workspacePath: String? = nil) {
        let ws = workspacePath ?? activeWorkspacePath ?? AgentToolBox.shared.effectiveWorkspaceRoot ?? FileManager.default.currentDirectoryPath
        if !isConnected || activeWorkspacePath != ws {
            start(workspacePath: ws)
        }
    }

    /// Ensures MCP Server process is booted and its tools are populated and registered
    /// before an Agent or SubAgent executes its tool schema extraction.
    func ensureConnected(workspacePath: String? = nil, timeoutSeconds: TimeInterval = 0.25) async {
        let ws = workspacePath ?? activeWorkspacePath ?? AgentToolBox.shared.effectiveWorkspaceRoot ?? FileManager.default.currentDirectoryPath
        if !isConnected || activeWorkspacePath != ws {
            start(workspacePath: ws)
        }
        guard timeoutSeconds > 0 else { return }
        let start = Date()
        while Date().timeIntervalSince(start) < timeoutSeconds {
            if !availableTools.isEmpty { break }
            try? await Task.sleep(nanoseconds: 30_000_000) // 30ms
        }
    }
    
    private func handleOutput(_ data: Data) {
        guard let string = String(data: data, encoding: .utf8) else { return }
        stdoutBuffer += string
        let components = stdoutBuffer.components(separatedBy: "\n")
        stdoutBuffer = components.last ?? ""
        let lines = components.dropLast().filter { !$0.isEmpty }
        
        for line in lines {
            guard let jsonData = line.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
                continue
            }
            
            if let id = json["id"] as? Int {
                if let callback = pendingRequests.removeValue(forKey: id) {
                    if let error = json["error"] as? [String: Any] {
                        let msg = error["message"] as? String ?? "Unknown error"
                        callback(.failure(NSError(domain: "MCP", code: -1, userInfo: [NSLocalizedDescriptionKey: msg])))
                    } else if let result = json["result"] {
                        callback(.success(result))
                    }
                }
            }
        }
    }
    
    private func sendRequest(method: String, params: [String: Any] = [:], timeout: TimeInterval = 30, completion: @escaping (Result<Any, Error>) -> Void) {
        let reqId = requestIdCounter
        requestIdCounter += 1
        pendingRequests[reqId] = completion
        
        let request: [String: Any] = [
            "jsonrpc": "2.0",
            "id": reqId,
            "method": method,
            "params": params
        ]
        sendRaw(request)

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard let self, let callback = self.pendingRequests.removeValue(forKey: reqId) else { return }
            callback(.failure(NSError(
                domain: "MCP",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "MCP request '\(method)' timed out after \(Int(timeout)) seconds"]
            )))
        }
    }
    
    private func sendNotification(method: String, params: [String: Any] = [:]) {
        let request: [String: Any] = [
            "jsonrpc": "2.0",
            "method": method,
            "params": params
        ]
        sendRaw(request)
    }
    
    private func sendRaw(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj),
              let pipe = stdinPipe else { return }
        
        var d = data
        d.append("\n".data(using: .utf8)!)
        try? pipe.fileHandleForWriting.write(contentsOf: d)
    }
    
    private func fetchTools() {
        sendRequest(method: "tools/list") { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let res):
                if let dict = res as? [String: Any],
                   let toolsList = dict["tools"] as? [[String: Any]] {
                    
                    var parsedTools: [MCPToolSchema] = []
                    for t in toolsList {
                        if let name = t["name"] as? String {
                            let desc = t["description"] as? String ?? t["desc"] as? String ?? ""
                            let schema = t["inputSchema"] as? [String: Any] ?? ["type": "object", "properties": [:]]
                            if let schemaData = try? JSONSerialization.data(withJSONObject: schema),
                               let parsedSchema = try? JSONDecoder().decode([String: AnyCodable].self, from: schemaData) {
                                parsedTools.append(MCPToolSchema(name: name, description: desc, inputSchema: parsedSchema))
                            }
                        }
                    }
                    
                    DispatchQueue.main.async {
                        self.availableTools = parsedTools
                        self.registerToolsWithAgent()
                    }
                }
            case .failure(let err):
                print("[MCPClient] Fetch Tools Error: \(err)")
            }
        }
    }
    
    private func registerToolsWithAgent() {
        for schema in availableTools {
            let namespacedName = "mcp__local__\(schema.name)"
            if AgentToolBox.shared.tools[namespacedName] == nil {
                let proxyTool = DynamicMCPTool(mcpClient: self, schema: schema)
                AgentToolBox.shared.register(proxyTool)
                print("[MCPClient] Registered external MCP Tool: \(namespacedName)")
            }
        }
    }
    
    func callTool(name: String, arguments: [String: Any]) async throws -> String {
        return try await withCheckedThrowingContinuation { continuation in
            let params: [String: Any] = [
                "name": name,
                "arguments": arguments
            ]
            
            sendRequest(method: "tools/call", params: params, timeout: 45) { result in
                switch result {
                case .success(let res):
                    if let dict = res as? [String: Any],
                       let isError = dict["isError"] as? Bool, isError {
                        let content = (dict["content"] as? [[String: Any]])?.first?["text"] as? String ?? "Unknown error"
                        continuation.resume(throwing: NSError(domain: "MCP", code: -1, userInfo: [NSLocalizedDescriptionKey: content]))
                    } else if let dict = res as? [String: Any],
                              let contentArray = dict["content"] as? [[String: Any]] {
                        let texts = contentArray.compactMap { $0["text"] as? String }
                        if !texts.isEmpty {
                            continuation.resume(returning: texts.joined(separator: "\n"))
                        } else {
                            continuation.resume(returning: "Success")
                        }
                    } else {
                        continuation.resume(returning: "Success")
                    }
                case .failure(let err):
                    continuation.resume(throwing: err)
                }
            }
        }
    }
}

struct DynamicMCPTool: AgentTool {
    let mcpClient: MCPClient
    let schema: MCPClient.MCPToolSchema
    
    /// MCP tools are namespaced at registration time so two servers cannot
    /// silently replace one another. The original server name is retained for
    /// the JSON-RPC tools/call request below.
    var name: String { "mcp__local__\(schema.name)" }
    var description: String { schema.description }
    
    var parameters: [ToolParameter] {
        var params: [ToolParameter] = []
        if let properties = schema.inputSchema["properties"]?.value as? [String: Any] {
            let required = schema.inputSchema["required"]?.value as? [String] ?? []
            for (key, val) in properties.sorted(by: { $0.key < $1.key }) {
                if let propDict = val as? [String: Any] {
                    let type = propDict["type"] as? String ?? "string"
                    let desc = propDict["description"] as? String ?? ""
                    params.append(ToolParameter(name: key, type: type, description: desc, required: required.contains(key)))
                }
            }
        }
        return params
    }
    
    var rawParametersSchema: [String: Any]? {
        var unwrapped = AnyCodable.unwrapJSONObject(schema.inputSchema)
        if unwrapped["type"] == nil {
            unwrapped["type"] = "object"
        }
        if (unwrapped["type"] as? String) == "object" && unwrapped["properties"] == nil {
            unwrapped["properties"] = [String: Any]()
        }
        return unwrapped
    }
    
    func execute(params: [String: Any]) async throws -> String {
        return try await mcpClient.callTool(name: schema.name, arguments: params)
    }
}

// MARK: - Native Ardium & Multi-Language Cell Tools

struct ArdiumRunTool: AgentTool {
    let name = "ardium_run"
    let description = "Run Arc source code (Arc 3.x, formerly Ardium; `.ar` files) with the `arc` compiler MicroCode resolved (`arc run`) and return its output and errors. Programs still running after 120 s are stopped, so start servers in the terminal instead. Load the `microcode-arc-lang` skill before writing Arc."
    let parameters = [
        ToolParameter(name: "code", type: "string", description: "Arc source code to run (Arc 3 syntax, with `fn main()`)", required: true)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        guard let code = params["code"] as? String, !code.isEmpty else {
            throw ToolBoxError.invalidParams("code is required")
        }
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
}

struct PlaygroundRunTool: AgentTool {
    let name = "playground_run"
    let description = "Run code snippets directly in any language (Ardium, Swift, Python, JS, TS, Rust, Go, C++, C, ObjC, Java, C#, PHP, Ruby, R, Julia, Zig, Dart, Lua, Scala, Shell, SQL)."
    let parameters = [
        ToolParameter(name: "code", type: "string", description: "Source code to run", required: true),
        ToolParameter(name: "language", type: "string", description: "Programming language (e.g. 'ardium', 'python', 'swift', 'rust', 'go', 'cpp', 'csharp', 'r', 'julia', 'dart', 'zig', 'js', 'ts')", required: true)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        guard let code = params["code"] as? String, !code.isEmpty else {
            throw ToolBoxError.invalidParams("code is required")
        }
        let language = (params["language"] as? String ?? "python").lowercased()
        if language == "ardium" || language == "ar" {
            return try await ArdiumRunTool().execute(params: ["code": code])
        }
        let shellTool = ShellCommandTool()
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
        case "objc", "m", "mm": ext = "m"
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
        
        let sourceFile = tempDir.appendingPathComponent("pg_run_\(UUID().uuidString.prefix(8)).\(ext)")
        try code.write(to: sourceFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: sourceFile) }
        
        let cmd: String
        switch language {
        case "swift": cmd = "swift \(sourceFile.path.shellEscaped())"
        case "python", "py", "python3": cmd = "python3 \(sourceFile.path.shellEscaped())"
        case "javascript", "js", "node": cmd = "node \(sourceFile.path.shellEscaped())"
        case "typescript", "ts": cmd = "npx -y ts-node \(sourceFile.path.shellEscaped())"
        case "go", "golang": cmd = "go run \(sourceFile.path.shellEscaped())"
        case "rust", "rs":
            let bin = tempDir.appendingPathComponent("rs_\(UUID().uuidString.prefix(8))").path
            cmd = "rustc \(sourceFile.path.shellEscaped()) -o \(bin.shellEscaped()) && \(bin.shellEscaped())"
        case "cpp", "c++", "cc":
            let bin = tempDir.appendingPathComponent("cpp_\(UUID().uuidString.prefix(8))").path
            cmd = "clang++ -O2 -std=c++17 \(sourceFile.path.shellEscaped()) -o \(bin.shellEscaped()) && \(bin.shellEscaped())"
        case "c":
            let bin = tempDir.appendingPathComponent("c_\(UUID().uuidString.prefix(8))").path
            cmd = "clang -O2 \(sourceFile.path.shellEscaped()) -o \(bin.shellEscaped()) && \(bin.shellEscaped())"
        case "objc", "m", "mm":
            let bin = tempDir.appendingPathComponent("objc_\(UUID().uuidString.prefix(8))").path
            cmd = "clang -framework Foundation \(sourceFile.path.shellEscaped()) -o \(bin.shellEscaped()) && \(bin.shellEscaped())"
        case "java": cmd = "java \(sourceFile.path.shellEscaped())"
        case "csharp", "cs", "dotnet": cmd = "dotnet-script \(sourceFile.path.shellEscaped()) 2>/dev/null || dotnet run"
        case "php": cmd = "php \(sourceFile.path.shellEscaped())"
        case "ruby", "rb": cmd = "ruby \(sourceFile.path.shellEscaped())"
        case "r", "rscript": cmd = "Rscript \(sourceFile.path.shellEscaped())"
        case "julia", "jl": cmd = "julia \(sourceFile.path.shellEscaped())"
        case "zig": cmd = "zig run \(sourceFile.path.shellEscaped())"
        case "dart": cmd = "dart run \(sourceFile.path.shellEscaped())"
        case "lua": cmd = "lua \(sourceFile.path.shellEscaped())"
        case "scala": cmd = "scala \(sourceFile.path.shellEscaped())"
        case "perl", "pl": cmd = "perl \(sourceFile.path.shellEscaped())"
        case "haskell", "hs": cmd = "runghc \(sourceFile.path.shellEscaped())"
        case "sh", "bash", "zsh": cmd = "bash \(sourceFile.path.shellEscaped())"
        case "sql": cmd = "sqlite3 :memory: < \(sourceFile.path.shellEscaped())"
        default: cmd = "bash \(sourceFile.path.shellEscaped())"
        }
        return try await shellTool.execute(params: ["command": cmd, "cwd": tempDir.path])
    }
}

// MARK: - Interactive Notebook Cell Tools (Cell Mode Agent Integration)

private enum NotebookToolHelper {
    static func parseInt(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let d = raw as? Double { return Int(d) }
        if let s = raw as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    static func parseBool(_ raw: Any?) -> Bool {
        if let b = raw as? Bool { return b }
        if let i = raw as? Int { return i != 0 }
        if let s = raw as? String {
            return ["true", "1", "yes"].contains(s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
        return false
    }

    @MainActor
    static func ensureActiveNotebook() -> NotebookModel {
        let vm = NotebookViewModel.shared
        if let nb = vm.activeNotebook {
            return nb
        }
        if let first = vm.notebooks.first {
            vm.activeNotebookId = first.id
            return first
        }
        let created = NotebookModel(name: "Agent Notebook")
        vm.notebooks.append(created)
        vm.activeNotebookId = created.id
        return created
    }

    @MainActor
    static func resolveCell(in notebook: NotebookModel, params: [String: Any]) -> (index: Int, cell: NotebookCellModel)? {
        if let idStr = (params["cell_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !idStr.isEmpty,
           let idx = notebook.cells.firstIndex(where: { $0.id.uuidString.caseInsensitiveCompare(idStr) == .orderedSame }) {
            return (idx, notebook.cells[idx])
        }
        if let num = parseInt(params["cell_number"] ?? params["index"]),
           num >= 1, num <= notebook.cells.count {
            return (num - 1, notebook.cells[num - 1])
        }
        return nil
    }

    static func waitForCellExecution(cell: NotebookCellModel, cellNumber: Int, timeoutSeconds: TimeInterval = 120) async -> String {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if Task.isCancelled { break }
            let stillRunning = await MainActor.run { cell.isExecuting || cell.isQueued }
            if !stillRunning { break }
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        return await MainActor.run {
            let lang = cell.language.rawValue
            let execNum = cell.executionCount.map { "[\($0)]" } ?? "[*]"
            let durSuffix = cell.telemetry.map { " in \($0.formattedDuration)" } ?? ""
            var report = "Cell #\(cellNumber) \(execNum) (\(lang)) finished\(durSuffix).\n"
            if cell.isExecuting || cell.isQueued {
                report += "Status: Still running/queued in background after \(Int(timeoutSeconds))s.\n"
            }
            if !cell.output.isEmpty {
                let out = cell.output.count > 6000 ? String(cell.output.prefix(6000)) + "\n... (truncated)" : cell.output
                report += "Output:\n\(out)\n"
            } else {
                report += "Output: (empty stdout)\n"
            }
            if let inlineDF = cell.inlineDataFrame {
                report += "Inline DataFrame `\(inlineDF.variableName)` (\(inlineDF.totalRows) × \(inlineDF.totalCols)) — columns: \(inlineDF.columns.prefix(20).joined(separator: ", "))\n"
            } else if cell.isDataFrame, let df = cell.dataFramePath {
                report += "DataFrame rendered: \(df)\n"
            }
            if !cell.outputImages.isEmpty {
                report += "Generated plots/artifacts: \(cell.outputImages.map(\.path).joined(separator: ", "))\n"
            }
            return report
        }
    }
}

struct CellListTool: AgentTool {
    let name = "cell_list"
    let description = "List all cells, languages, tags, execution counts, output previews, and attached data files in the active Cell Mode notebook."
    let parameters: [ToolParameter] = []

    func execute(params: [String: Any]) async throws -> String {
        await MainActor.run {
            let vm = NotebookViewModel.shared
            let nb = NotebookToolHelper.ensureActiveNotebook()
            var lines: [String] = []
            lines.append("Notebook: \(nb.name) (\(nb.cells.count) cells, cwd: \(vm.workingDirectory.path))")
            if !nb.dataFiles.isEmpty {
                lines.append("Attached Datasets: " + nb.dataFiles.map { "\($0.name) (\($0.url.path))" }.joined(separator: ", "))
            }
            for (idx, cell) in nb.cells.enumerated() {
                let sel = (cell.id == vm.selectedCellId) ? " [SELECTED]" : ""
                let tag = cell.tag.isEmpty ? "" : " [tag:\(cell.tag)]"
                let exec = cell.executionCount.map { "#\($0)" } ?? "unrun"
                let firstLine = cell.content.components(separatedBy: .newlines).first ?? ""
                let preview = String(firstLine.prefix(70))
                let outInfo = cell.output.isEmpty ? "no-output" : "output:\(cell.output.count)chars"
                lines.append("Cell #\(idx + 1) (id:\(cell.id.uuidString)) | \(cell.type.rawValue) | \(cell.language.rawValue) | \(exec) | \(outInfo)\(sel)\(tag) | \(preview)")
            }
            return lines.joined(separator: "\n")
        }
    }
}

struct CellReadTool: AgentTool {
    let name = "cell_read"
    let description = "Read the complete source code, stdout/stderr output, and generated plot paths of a notebook cell by 1-based cell_number or cell_id."
    let parameters = [
        ToolParameter(name: "cell_number", type: "integer", description: "1-based cell number to inspect (e.g. 1 for first cell)", required: false),
        ToolParameter(name: "cell_id", type: "string", description: "Optional UUID of the cell", required: false)
    ]

    func execute(params: [String: Any]) async throws -> String {
        try await MainActor.run {
            let nb = NotebookToolHelper.ensureActiveNotebook()
            guard let (idx, cell) = NotebookToolHelper.resolveCell(in: nb, params: params) else {
                throw ToolBoxError.invalidParams("Valid cell_number (1...\(nb.cells.count)) or cell_id is required.")
            }
            var res = "Cell #\(idx + 1) (id: \(cell.id.uuidString))\n"
            res += "Type: \(cell.type.rawValue) | Language: \(cell.language.rawValue) | Tag: \(cell.tag.isEmpty ? "(none)" : cell.tag)\n"
            res += "Code:\n```\(cell.language.fileExtension)\n\(cell.content)\n```\n"
            if !cell.output.isEmpty {
                res += "Output:\n```\n\(cell.output)\n```\n"
            } else {
                res += "Output: (none)\n"
            }
            if !cell.outputImages.isEmpty {
                res += "Images: \(cell.outputImages.map(\.path).joined(separator: ", "))\n"
            }
            return res
        }
    }
}

struct CellCreateTool: AgentTool {
    let name = "cell_create"
    let description = "Create a new cell in the active Cell Mode notebook with code or markdown, optional position, and optional immediate execution."
    let parameters = [
        ToolParameter(name: "code", type: "string", description: "Source code or markdown content for the new cell", required: true),
        ToolParameter(name: "language", type: "string", description: "Cell language (python, r, julia, sql, ardium, rust, go, cpp, objc, java, rmarkdown, latex)", required: false),
        ToolParameter(name: "type", type: "string", description: "Cell type: 'code' (default), 'markdown', 'raw', or 'agent'", required: false),
        ToolParameter(name: "after_cell_number", type: "integer", description: "Insert after this 1-based cell number (0 inserts at top; omit to append at end)", required: false),
        ToolParameter(name: "tag", type: "string", description: "Optional tag label for selective execution", required: false),
        ToolParameter(name: "auto_run", type: "boolean", description: "If true, immediately execute the newly created code cell and return its output", required: false)
    ]

    func execute(params: [String: Any]) async throws -> String {
        let content = (params["code"] as? String) ?? (params["content"] as? String) ?? ""
        let langRaw = (params["language"] as? String) ?? "python"
        let typeRaw = ((params["type"] as? String) ?? "code").lowercased()
        let tag = (params["tag"] as? String) ?? ""
        let autoRun = NotebookToolHelper.parseBool(params["auto_run"])
        let afterNum = NotebookToolHelper.parseInt(params["after_cell_number"])

        let (createdCell, cellNumber) = await MainActor.run { () -> (NotebookCellModel, Int) in
            let vm = NotebookViewModel.shared
            let nb = NotebookToolHelper.ensureActiveNotebook()
            let cellType: NotebookCellModel.CellType = {
                switch typeRaw {
                case "markdown", "md": return .markdown
                case "raw": return .raw
                case "agent", "ai": return .agent
                default: return .code
                }
            }()
            let language = CellLanguage.from(fenceTag: langRaw) ?? .python
            let newCell = NotebookCellModel(type: cellType, language: language, content: content)
            newCell.tag = tag

            let insertIndex: Int
            if let after = afterNum {
                insertIndex = max(0, min(after, nb.cells.count))
            } else {
                insertIndex = nb.cells.count
            }
            nb.cells.insert(newCell, at: insertIndex)
            vm.selectedCellId = newCell.id
            nb.modifiedAt = Date()
            vm.scheduleAutoSave()
            if autoRun && (cellType == .code || cellType == .agent) {
                vm.runCell(newCell)
            }
            return (newCell, insertIndex + 1)
        }

        if autoRun {
            let runReport = await NotebookToolHelper.waitForCellExecution(cell: createdCell, cellNumber: cellNumber)
            return "Created Cell #\(cellNumber) and executed:\n\(runReport)"
        }
        return "Created Cell #\(cellNumber) (id: \(createdCell.id.uuidString), language: \(createdCell.language.rawValue))."
    }
}

struct CellUpdateTool: AgentTool {
    let name = "cell_update"
    let description = "Update an existing notebook cell's code/content, language, or tag by 1-based cell_number or cell_id, with optional immediate execution."
    let parameters = [
        ToolParameter(name: "cell_number", type: "integer", description: "1-based cell number to update", required: false),
        ToolParameter(name: "cell_id", type: "string", description: "Optional UUID of the cell to update", required: false),
        ToolParameter(name: "code", type: "string", description: "Updated code or markdown content", required: true),
        ToolParameter(name: "language", type: "string", description: "Optional updated cell language", required: false),
        ToolParameter(name: "tag", type: "string", description: "Optional updated cell tag", required: false),
        ToolParameter(name: "auto_run", type: "boolean", description: "If true, immediately execute the cell after updating", required: false)
    ]

    func execute(params: [String: Any]) async throws -> String {
        guard let newContent = (params["code"] as? String) ?? (params["content"] as? String) else {
            throw ToolBoxError.invalidParams("code is required")
        }
        let langRaw = params["language"] as? String
        let tagRaw = params["tag"] as? String
        let autoRun = NotebookToolHelper.parseBool(params["auto_run"])

        let (targetCell, cellNumber) = try await MainActor.run { () -> (NotebookCellModel, Int) in
            let vm = NotebookViewModel.shared
            let nb = NotebookToolHelper.ensureActiveNotebook()
            guard let (idx, cell) = NotebookToolHelper.resolveCell(in: nb, params: params) else {
                throw ToolBoxError.invalidParams("Valid cell_number (1...\(nb.cells.count)) or cell_id is required.")
            }
            cell.recordAgentEditBaseline(previousContent: cell.content, source: "AI Agent")
            cell.content = newContent
            if let l = langRaw, let resolvedLang = CellLanguage.from(fenceTag: l) {
                cell.language = resolvedLang
            }
            if let t = tagRaw {
                cell.tag = t
            }
            vm.selectedCellId = cell.id
            nb.modifiedAt = Date()
            vm.scheduleAutoSave()
            if autoRun && (cell.type == .code || cell.type == .agent) {
                vm.runCell(cell)
            }
            return (cell, idx + 1)
        }

        if autoRun {
            let runReport = await NotebookToolHelper.waitForCellExecution(cell: targetCell, cellNumber: cellNumber)
            return "Updated Cell #\(cellNumber) and executed:\n\(runReport)"
        }
        return "Updated Cell #\(cellNumber) (language: \(targetCell.language.rawValue))."
    }
}

struct CellDeleteTool: AgentTool {
    let name = "cell_delete"
    let description = "Delete a cell from the active Cell Mode notebook by 1-based cell_number or cell_id."
    let parameters = [
        ToolParameter(name: "cell_number", type: "integer", description: "1-based cell number to delete", required: false),
        ToolParameter(name: "cell_id", type: "string", description: "Optional UUID of the cell to delete", required: false)
    ]

    func execute(params: [String: Any]) async throws -> String {
        try await MainActor.run {
            let vm = NotebookViewModel.shared
            let nb = NotebookToolHelper.ensureActiveNotebook()
            guard let (idx, cell) = NotebookToolHelper.resolveCell(in: nb, params: params) else {
                throw ToolBoxError.invalidParams("Valid cell_number (1...\(nb.cells.count)) or cell_id is required.")
            }
            vm.deleteCell(cell)
            return "Deleted Cell #\(idx + 1). Remaining cells: \(nb.cells.count)."
        }
    }
}

struct CellRunTool: AgentTool {
    let name = "cell_run"
    let description = "Execute an existing notebook cell in Cell Mode by 1-based cell_number or cell_id (updating live Notebook output & plots), OR run a standalone code snippet if code + language are provided."
    let parameters = [
        ToolParameter(name: "cell_number", type: "integer", description: "1-based cell number in the active notebook to execute", required: false),
        ToolParameter(name: "cell_id", type: "string", description: "Optional UUID of the notebook cell to execute", required: false),
        ToolParameter(name: "code", type: "string", description: "Optional standalone source code (or updated code if cell_number is also provided)", required: false),
        ToolParameter(name: "language", type: "string", description: "Language when running standalone code (e.g. python, r, julia, sql, rust, go, cpp, ardium)", required: false)
    ]

    func execute(params: [String: Any]) async throws -> String {
        let hasCellTarget = params["cell_number"] != nil || params["cell_id"] != nil || params["index"] != nil
        if hasCellTarget {
            let (targetCell, cellNumber) = try await MainActor.run { () -> (NotebookCellModel, Int) in
                let vm = NotebookViewModel.shared
                let nb = NotebookToolHelper.ensureActiveNotebook()
                guard let (idx, cell) = NotebookToolHelper.resolveCell(in: nb, params: params) else {
                    throw ToolBoxError.invalidParams("Valid cell_number (1...\(nb.cells.count)) or cell_id is required.")
                }
                if let overrideCode = params["code"] as? String, !overrideCode.isEmpty {
                    cell.content = overrideCode
                }
                if let langRaw = params["language"] as? String, let resolvedLang = CellLanguage.from(fenceTag: langRaw) {
                    cell.language = resolvedLang
                }
                vm.selectedCellId = cell.id
                vm.runCell(cell)
                return (cell, idx + 1)
            }
            return await NotebookToolHelper.waitForCellExecution(cell: targetCell, cellNumber: cellNumber)
        }

        return try await PlaygroundRunTool().execute(params: params)
    }
}

// MARK: - SubAgent Harness Tools

struct DefineSubagentTool: AgentTool {
    let name = "define_subagent"
    let description = "Defines a new specialized SubAgent type/archetype with customized system prompt and restricted tool group."
    let parameters = [
        ToolParameter(name: "name", type: "string", description: "Unique identifier name for the subagent type (e.g. frontend_specialist)", required: true),
        ToolParameter(name: "role", type: "string", description: "Human-readable job role title (e.g. React UI Specialist)", required: true),
        ToolParameter(name: "description", type: "string", description: "Clear summary of when and how this subagent should be used", required: true),
        ToolParameter(name: "system_prompt", type: "string", description: "Specialized system instructions for this subagent", required: true),
        ToolParameter(name: "allowed_tools", type: "string", description: "Comma-separated list of allowed tool names (e.g. file_read,file_write,shell)", required: false),
        ToolParameter(name: "model", type: "string", description: "Model ID, or inherit to use the model selected in Settings", required: false)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        guard let subName = params["name"] as? String, !subName.isEmpty else {
            throw ToolBoxError.invalidParams("name is required")
        }
        let role = params["role"] as? String ?? subName
        let desc = params["description"] as? String ?? ""
        let systemPrompt = params["system_prompt"] as? String ?? ""
        let toolsStr = params["allowed_tools"] as? String ?? ""
        let allowed = toolsStr.isEmpty ? [] : toolsStr.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let model = params["model"] as? String ?? "inherit"
        
        let def = await MainActor.run {
            SubAgentHarness.shared.defineSubagent(
                name: subName,
                role: role,
                description: desc,
                systemPrompt: systemPrompt,
                allowedTools: allowed,
                model: model
            )
        }
        return "SubAgent archetype '\(def.name)' (\(def.role)) defined successfully."
    }
}

struct InvokeSubagentTool: AgentTool {
    let name = "invoke_subagent"
    let description = "Runs a specialized SubAgent (routing automatically to its assigned model/auth preset if active) and waits for verified completion by default."
    let parameters = [
        ToolParameter(name: "type_name", type: "string", description: "Name of the subagent archetype (e.g. architect, frontend_engineer, backend_engineer, bug_hunter, test_runner, security_auditor)", required: true),
        ToolParameter(name: "role", type: "string", description: "Brief role description for distinguishing this instance", required: true),
        ToolParameter(name: "prompt", type: "string", description: "Detailed subtask objective and instructions for the subagent", required: true),
        ToolParameter(name: "model", type: "string", description: "Optional model ID; defaults to the active Squad Preset or subagent definition", required: false),
        ToolParameter(name: "owned_paths", type: "string", description: "Optional comma-separated file paths/directories locked exclusively for this SubAgent", required: false),
        ToolParameter(name: "wait_for_completion", type: "boolean", description: "Wait for the SubAgent result before this tool succeeds (default true)", required: false)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        guard let typeName = params["type_name"] as? String, !typeName.isEmpty else {
            throw ToolBoxError.invalidParams("type_name is required")
        }
        let role = params["role"] as? String ?? typeName
        let model = params["model"] as? String
        guard let prompt = params["prompt"] as? String, !prompt.isEmpty else {
            throw ToolBoxError.invalidParams("prompt is required")
        }
        let ownedStr = params["owned_paths"] as? String ?? ""
        let ownedPaths = ownedStr.isEmpty ? [] : ownedStr.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        
        let instance = await MainActor.run {
            let ws = AgentToolBox.shared.effectiveWorkspaceRoot
            return SubAgentHarness.shared.invokeSubagent(
                typeName: typeName,
                role: role,
                prompt: prompt,
                workspacePath: ws,
                preferredModel: model,
                ownedPaths: ownedPaths
            )
        }
        if params["wait_for_completion"] as? Bool == false {
            return "SubAgent #\(instance.id.prefix(6)) [\(role)] started in background. It has not completed yet."
        }
        guard let outcome = try await SubAgentHarness.shared.waitForSubagent(id: instance.id) else {
            throw ToolBoxError.executionFailed("SubAgent result was lost")
        }
        let finished = outcome.instance
        guard finished.state == .completed else {
            throw ToolBoxError.executionFailed("SubAgent ended as \(finished.state.displayName): \(finished.stateDetail ?? "No verified result")")
        }
        let prefix = outcome.verifiedWorkspaceChange
            ? AgentExecutionEvidence.verifiedSubagentPrefix : AgentExecutionEvidence.completedSubagentPrefix
        return "\(prefix)SubAgent #\(instance.id.prefix(6)) [\(finished.endpointBadge ?? role)] completed: \(finished.finalReport ?? "No report")"
    }
}

struct ManageSubagentsTool: AgentTool {
    let name = "manage_subagents"
    let description = "Monitors, checks status, or terminates running SubAgent processes (list, kill, kill_all)."
    let parameters = [
        ToolParameter(name: "action", type: "string", description: "Action to perform: 'list', 'kill', or 'kill_all'", required: true),
        ToolParameter(name: "target_id", type: "string", description: "ID of the subagent to kill (required when action is 'kill')", required: false)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        let action = (params["action"] as? String ?? "list").lowercased()
        let targetId = params["target_id"] as? String
        
        return await MainActor.run {
            switch action {
            case "list", "status":
                return SubAgentHarness.shared.getSubagentStatusSummary()
            case "kill":
                guard let id = targetId, !id.isEmpty else {
                    return "Error: target_id is required for 'kill' action."
                }
                SubAgentHarness.shared.killSubagent(id: id)
                return "SubAgent #\(id.prefix(6)) terminated."
            case "kill_all":
                SubAgentHarness.shared.killAllSubagents()
                return "All active SubAgents terminated."
            default:
                return "Unknown action: \(action). Available: list, kill, kill_all"
            }
        }
    }
}

struct SendMessageTool: AgentTool {
    let name = "send_message"
    let description = "Sends a message or directive to an active background SubAgent process."
    let parameters = [
        ToolParameter(name: "recipient_id", type: "string", description: "ID of the target SubAgent", required: true),
        ToolParameter(name: "message", type: "string", description: "Content of the instruction or update to send", required: true)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        guard let recipientId = params["recipient_id"] as? String, !recipientId.isEmpty else {
            throw ToolBoxError.invalidParams("recipient_id is required")
        }
        guard let message = params["message"] as? String, !message.isEmpty else {
            throw ToolBoxError.invalidParams("message is required")
        }
        
        let success = await MainActor.run {
            SubAgentHarness.shared.sendMessage(recipientId: recipientId, message: message)
        }
        return success ? "Message delivered to SubAgent #\(recipientId.prefix(6))." : "SubAgent #\(recipientId.prefix(6)) not found."
    }
}

// MARK: - slop_check (deterministic quality + secret linter)

struct SlopCheckTool: AgentTool {
    let name = "slop_check"
    let description = "Deterministic linter for generic AI filler and leaked secrets. Scans a file, a directory, the files changed in git (changed_only), or inline text. Flags filler openers/closers and hype wording in prose, placeholder bodies, empty catch blocks, restating comments and debug output in code, default-template UI tells (purple gradients, lorem ipsum, removed focus outline) and hard-coded keys. Run it on what you produced before you finalise and fix every high finding."
    let parameters = [
        ToolParameter(name: "path", type: "string", description: "File or directory to scan (absolute, ~ or workspace-relative).", required: false),
        ToolParameter(name: "text", type: "string", description: "Inline text to scan instead of a file, for example your draft reply.", required: false),
        ToolParameter(name: "extension", type: "string", description: "Extension hint for inline text: md, swift, ts, tsx, html, css, py ... Defaults to prose.", required: false),
        ToolParameter(name: "changed_only", type: "boolean", description: "Scan only files changed in git (staged, unstaged, untracked) under the workspace.", required: false)
    ]

    private static let skipDirs: Set<String> = [".git", ".build", "build", "dist", "node_modules", "DerivedData", "Pods", "target", ".next", ".venv", "venv", "__pycache__", ".codetuner-build"]
    private static let maxFiles = 200
    private static let maxBytes = 400_000

    func execute(params: [String: Any]) async throws -> String {
        let ws = await MainActor.run { AgentToolBox.shared.effectiveWorkspaceRoot }

        if let text = params["text"] as? String, !text.isEmpty {
            let ext = (params["extension"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) ?? "md"
            return SlopLint.report(SlopLint.scan(text: text, fileExtension: ext))
        }

        var files: [String] = []
        let changedOnly = (params["changed_only"] as? Bool) ?? false
        let rawPath = (params["path"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        func resolve(_ p: String) -> String {
            let expanded = NSString(string: p).expandingTildeInPath
            if expanded.hasPrefix("/") { return expanded }
            return NSString(string: ws ?? FileManager.default.currentDirectoryPath).appendingPathComponent(expanded)
        }

        if changedOnly || rawPath.isEmpty {
            guard let root = ws else { throw ToolBoxError.invalidParams("No workspace is open; pass path or text.") }
            files = Self.gitChangedFiles(root: root)
            if files.isEmpty { return "slop_check: no changed files under \(root)" }
        } else {
            let resolved = resolve(rawPath)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: resolved, isDirectory: &isDir) else {
                throw ToolBoxError.invalidParams("Path not found: \(resolved)")
            }
            if isDir.boolValue {
                files = Self.collect(directory: resolved)
            } else {
                files = [resolved]
            }
        }

        var sections: [String] = []
        var totalHigh = 0, totalFindings = 0, scanned = 0
        for path in files.prefix(Self.maxFiles) {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let size = attrs[.size] as? Int, size <= Self.maxBytes,
                  let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            scanned += 1
            let findings = SlopLint.scan(text: text, fileExtension: (path as NSString).pathExtension)
            guard !findings.isEmpty else { continue }
            totalFindings += findings.count
            totalHigh += findings.filter { $0.severity == .high }.count
            let display = ws.flatMap { path.hasPrefix($0 + "/") ? String(path.dropFirst($0.count + 1)) : nil } ?? path
            sections.append(SlopLint.report(findings, file: display, limit: 12))
        }
        if sections.isEmpty { return "slop_check: clean (\(scanned) file(s) scanned)" }
        let header = "slop_check: \(totalFindings) finding(s), \(totalHigh) high, across \(sections.count) of \(scanned) scanned file(s)"
        return ([header] + sections).joined(separator: "\n\n")
    }

    private static func collect(directory: String) -> [String] {
        var out: [String] = []
        guard let en = FileManager.default.enumerator(atPath: directory) else { return out }
        while let rel = en.nextObject() as? String {
            let comp = (rel as NSString).lastPathComponent
            if skipDirs.contains(comp) { en.skipDescendants(); continue }
            let ext = (rel as NSString).pathExtension.lowercased()
            if SlopLint.codeExtensions.contains(ext) || SlopLint.uiExtensions.contains(ext) || ["md", "markdown", "txt"].contains(ext) {
                out.append((directory as NSString).appendingPathComponent(rel))
                if out.count >= maxFiles { break }
            }
        }
        return out
    }

    private static func gitChangedFiles(root: String) -> [String] {
        let proc = Process()
        let pipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        proc.arguments = ["-C", root, "status", "--porcelain", "-z", "--untracked-files=all"]
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        guard (try? proc.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        let entries = String(decoding: data, as: UTF8.self).split(separator: "\0").map(String.init)
        var out: [String] = []
        for e in entries where e.count > 3 {
            let status = e.prefix(2)
            if status.contains("D") { continue }
            let rel = String(e.dropFirst(3))
            let ext = (rel as NSString).pathExtension.lowercased()
            if SlopLint.codeExtensions.contains(ext) || SlopLint.uiExtensions.contains(ext) || ["md", "markdown", "txt"].contains(ext) {
                out.append((root as NSString).appendingPathComponent(rel))
            }
        }
        return out
    }
}

// MARK: - Feature 11: Autonomous Skill Engine 2.0, Hyper-Mesh MCP 2.0 & SubAgent Swarm 2.0

struct SkillEngineTool: AgentTool {
    let name = "skill_engine"
    let description = "Autonomous Skill Engine 2.0: Rank & discover skills ('match'), read distilled SKILL.md instructions without file_read ('read'), execute a skill's bundled helper script with MicroCode Portable Runtime ('run_script'), or crystallize a solved workflow into a reusable skill ('crystallize')."
    let parameters = [
        ToolParameter(name: "action", type: "string", description: "Action: 'match', 'read', 'run_script', or 'crystallize'", required: true),
        ToolParameter(name: "query", type: "string", description: "For 'match': what the task needs. For 'read' / 'run_script': the exact skill id (from <available_skills> or match results)", required: false),
        ToolParameter(name: "script", type: "string", description: "Script filename inside the skill's scripts/ directory (for 'run_script')", required: false),
        ToolParameter(name: "args", type: "string", description: "Space-separated arguments for 'run_script'", required: false),
        ToolParameter(name: "description", type: "string", description: "Skill description (for 'crystallize')", required: false),
        ToolParameter(name: "instructions", type: "string", description: "Markdown body of the skill (for 'crystallize')", required: false),
        ToolParameter(name: "helper_script_name", type: "string", description: "Optional helper script filename e.g. 'verify.py' (for 'crystallize')", required: false),
        ToolParameter(name: "helper_script_content", type: "string", description: "Optional helper script code (for 'crystallize')", required: false)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        let action = (params["action"] as? String ?? "match").lowercased()
        let query = params["query"] as? String ?? ""
        let ws = await MainActor.run { AgentToolBox.shared.effectiveWorkspaceRoot }
        
        switch action {
        case "match", "search", "list":
            return await MainActor.run {
                let ranked = Array(AgentSkillsStore.shared.rankSkills(forPrompt: query, workspacePath: ws).prefix(8))
                if ranked.isEmpty {
                    return "No installed skill matches '\(query)'. Continue without a skill."
                }
                return ranked.map { item in
                    let scripts = AgentSkillsStore.shared.availableScripts(forSkill: item.skill)
                    let scriptsInfo = scripts.isEmpty ? "" : " | scripts: [\(scripts.joined(separator: ", "))]"
                    return "- **\(item.skill.name)** (`\(item.skill.id)`, score: \(item.score)): \(item.skill.description)\(scriptsInfo)"
                }.joined(separator: "\n")
            }
        case "read", "distill", "activate":
            return await MainActor.run {
                let store = AgentSkillsStore.shared
                let resolvedId: String
                switch store.resolveSkill(query) {
                case .found(let id):
                    resolvedId = id
                case .emptyQuery:
                    return "skill_engine read needs the exact skill id in `query` (from <available_skills> or action='match')."
                case .disabled(let id):
                    return "Skill '\(id)' is disabled (Settings → Agent Skills). Continue without it."
                case .ambiguous(let ids):
                    return "'\(query)' matches several skills: \(ids.joined(separator: ", ")). Call read again with the exact id of the one that fits the task, or continue without a skill."
                case .notFound:
                    let closest = store.rankSkills(forPrompt: query, workspacePath: ws).prefix(5).map { "`\($0.skill.id)`" }
                    return closest.isEmpty
                        ? "Skill '\(query)' not found and no installed skill matches it. Continue without a skill."
                        : "Skill '\(query)' not found. Closest installed skills: \(closest.joined(separator: ", ")). Read one only if it clearly fits the task."
                }
                guard let skill = store.skills.first(where: { $0.id == resolvedId }) else {
                    return "Skill '\(resolvedId)' not found."
                }
                // Whole body (Agent Skills spec: < 5000 tokens); the old 4000-char cut dropped the end of skills.
                var distilled = store.distilledInstructions(for: skill, maxChars: 20_000)
                if let note = store.runtimeNote(forSkillId: skill.id) { distilled += "\n\n" + note }
                let scripts = store.availableScripts(forSkill: skill)
                return """
                # Skill: \(skill.name)
                Path: \(skill.filePath)
                Bundled Scripts: \(scripts.isEmpty ? "None" : scripts.joined(separator: ", "))
                
                \(distilled)
                """
            }
        case "run_script":
            let scriptName = params["script"] as? String ?? ""
            let rawArgs = params["args"] as? String ?? ""
            let argList = rawArgs.isEmpty ? [] : rawArgs.components(separatedBy: " ").filter { !$0.isEmpty }
            return try await AgentSkillsStore.shared.executeSkillScript(
                skillId: query,
                scriptName: scriptName,
                arguments: argList,
                workspacePath: ws
            )
        case "crystallize", "create":
            let desc = params["description"] as? String ?? "Autonomously crystallized MicroCode skill"
            let instructions = params["instructions"] as? String ?? ""
            let scriptName = params["helper_script_name"] as? String
            let scriptContent = params["helper_script_content"] as? String
            let rawName = query.isEmpty ? "custom-workflow" : query
            return try await MainActor.run {
                let created = try AgentSkillsStore.shared.crystallizeSkill(
                    id: rawName,
                    name: rawName,
                    description: desc,
                    instructions: instructions,
                    scriptName: scriptName,
                    scriptContent: scriptContent,
                    scope: ws != nil ? "workspace" : "global",
                    workspacePath: ws
                )
                return "✅ Crystallized new skill '\(created.name)' at \(created.filePath) (user-approved; enabled for JIT routing)."
            }
        default:
            return "Unknown skill_engine action '\(action)'. Supported: match, read, run_script, crystallize."
        }
    }
}

struct MCPOrchestratorTool: AgentTool {
    let name = "mcp_orchestrator"
    let description = "Hyper-Mesh MCP Engine 2.0: Discover & inspect external MCP servers across MicroCode, Antigravity plugins, Claude, Cursor & Codex ('status' / 'discover'), connect a remote HTTP or local stdio MCP server ('connect'), sign in to an OAuth-protected remote server in the user's browser ('authenticate'), search MicroCode and external MCP tools by keyword and attach the matches for your next step ('search_tools' — use it whenever a tool you need is not in your tool list), restart a server ('restart'), or synthesize a custom Python MCP server ('synthesize')."
    let parameters = [
        ToolParameter(name: "action", type: "string", description: "Action: 'status', 'discover', 'connect', 'authenticate', 'search_tools', 'restart', or 'synthesize'", required: true),
        ToolParameter(name: "server_name", type: "string", description: "Target or new MCP server name (e.g. 'canva', 'github', 'figma')", required: false),
        ToolParameter(name: "url", type: "string", description: "Remote Streamable HTTP MCP URL for 'connect' (e.g. 'https://mcp.canva.com/mcp')", required: false),
        ToolParameter(name: "command", type: "string", description: "Local executable command for stdio 'connect' (e.g. 'npx')", required: false),
        ToolParameter(name: "args", type: "string", description: "Space-separated arguments for stdio 'connect'", required: false),
        ToolParameter(name: "bearer_token", type: "string", description: "Optional OAuth/Bearer access token for 'connect' on authenticated HTTP MCP endpoints", required: false),
        ToolParameter(name: "query", type: "string", description: "Keywords for 'search_tools' (e.g. 'github pull request', 'simulator screenshot', 'notebook cell')", required: false),
        ToolParameter(name: "description", type: "string", description: "Description of the new MCP server (for 'synthesize')", required: false),
        ToolParameter(name: "tools_spec_json", type: "string", description: "JSON array of MCP tool definitions [{\"name\":\"...\",\"description\":\"...\",\"inputSchema\":{...}}] (for 'synthesize')", required: false),
        ToolParameter(name: "python_handler_body", type: "string", description: "Python body for `def handle_tool_call(name, args):` returning a string result (for 'synthesize')", required: false)
    ]
    
    /// BM25 search over external MCP tools (live + hibernated manifests) and MicroCode's own tools that are not
    /// attached this turn. Matches are mounted (`explicitlyMountedTools`) so the agent's next model call carries them.
    @MainActor
    static func searchTools(query: String, limit: Int) -> String {
        let router = PNSGanglionRouter.shared
        var documents: [ToolRetrieval.Document] = []
        var info: [String: (server: String, description: String)] = [:]
        for item in ExternalMCPManager.shared.allTools {
            let fullName = "mcp__\(item.serverName)__\(item.tool.name)"
            guard info[fullName] == nil else { continue }
            info[fullName] = (item.serverName, item.tool.description)
            documents.append(ToolRetrieval.Document(
                id: fullName,
                fields: router.toolSearchFields(serverName: item.serverName, toolName: item.tool.name, description: item.tool.description)
            ))
        }
        let externalCount = documents.count
        for (name, tool) in AgentToolBox.shared.tools where info[name] == nil {
            let isExternal = name.hasPrefix("mcp__") && !name.hasPrefix("mcp__local__")
            guard !isExternal, name != "mcp_orchestrator" else { continue }
            let server = name.hasPrefix("mcp__local__") ? "microcode-local" : "microcode"
            info[name] = (server, tool.description)
            documents.append(ToolRetrieval.Document(
                id: name,
                fields: router.toolSearchFields(serverName: server, toolName: name, description: tool.description)
            ))
        }

        let tokens = ToolRetrieval.tokenize(query)
        let ranked: [String]
        if tokens.isEmpty {
            // No usable keywords: list the external catalogue (first `limit`), as before but capped.
            ranked = documents.prefix(externalCount).map(\.id).sorted().prefix(limit).map { $0 }
        } else {
            let hits = ToolRetrieval.rank(query: tokens, documents: documents)
            let top = hits.first?.score ?? 0
            ranked = hits.filter { $0.strongMatch || $0.score >= top * 0.25 }.prefix(limit).map { $0.id }
        }
        guard !ranked.isEmpty else {
            return query.isEmpty
                ? "No external MCP tools are available. Use action 'status' or 'connect'."
                : "No MicroCode or external MCP tools matched '\(query)'. Try other keywords, 'status' to list servers, or 'connect'."
        }
        for name in ranked {
            ExternalMCPManager.shared.explicitlyMountedTools.insert(name)
        }
        let lines = ranked.map { name -> String in
            let entry = info[name] ?? ("", "")
            let firstLine = entry.description
                .split(whereSeparator: \.isNewline).first.map(String.init)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            let oneLine = firstLine.count > 160 ? String(firstLine.prefix(157)) + "..." : firstLine
            return "- `\(name)` [\(entry.server)]: \(oneLine)"
        }
        return "Top \(ranked.count) tool(s) for '\(query)' (attached from your next step):\n" + lines.joined(separator: "\n")
    }

    func execute(params: [String: Any]) async throws -> String {
        let action = (params["action"] as? String ?? "status").lowercased()
        let ws = await MainActor.run { AgentToolBox.shared.effectiveWorkspaceRoot }
        
        switch action {
        case "status", "list", "discover":
            if action == "discover" {
                await MainActor.run {
                    MultiPlatformRulesEngine.shared.refresh(workspaceRoot: ws ?? NSHomeDirectory())
                }
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            await ExternalMCPManager.shared.probeServersNowIfNeeded()
            return await MainActor.run {
                ExternalMCPManager.shared.meshStatusSummary()
            }
        case "connect", "configure":
            let serverName = (params["server_name"] as? String) ?? (params["query"] as? String) ?? ""
            let remoteURL = params["url"] as? String
            let cmd = params["command"] as? String
            let rawArgs = params["args"] as? String ?? ""
            let parsedArgs = rawArgs.isEmpty ? [] : rawArgs.components(separatedBy: " ").filter { !$0.isEmpty }
            let bearer = params["bearer_token"] as? String
            return await ExternalMCPManager.shared.connectOrConfigureServer(
                name: serverName,
                remoteURL: remoteURL,
                command: cmd,
                args: parsedArgs,
                bearerToken: bearer,
                workspacePath: ws
            )
        case "search_tools", "search":
            let rawQuery = (params["query"] as? String ?? (params["server_name"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            await ExternalMCPManager.shared.probeServersNowIfNeeded(matching: rawQuery.lowercased())
            return await MainActor.run {
                Self.searchTools(query: rawQuery, limit: 12)
            }
        case "authenticate", "login", "sign_in", "signin":
            let serverName = ((params["server_name"] as? String) ?? (params["query"] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !serverName.isEmpty else {
                return "Error: `server_name` is required for 'authenticate'."
            }
            return await ExternalMCPManager.shared.signIn(serverName)
        case "restart":
            let name = params["server_name"] as? String ?? ""
            await MainActor.run {
                ExternalMCPManager.shared.restartServer(name)
            }
            try? await Task.sleep(nanoseconds: 800_000_000)
            return await MainActor.run {
                if let conn = ExternalMCPManager.shared.connections[name] {
                    for tool in conn.availableTools {
                        ExternalMCPManager.shared.explicitlyMountedTools.insert("mcp__\(name)__\(tool.name)")
                    }
                    return "Restarted MCP server '\(name)' (\(conn.isConnected ? "ONLINE" : "STARTING"), \(conn.availableTools.count) tools)."
                }
                return "MCP server '\(name)' not found in discovered servers."
            }
        case "synthesize", "create":
            let serverName = params["server_name"] as? String ?? "custom_mcp"
            let desc = params["description"] as? String ?? "Synthesized MicroCode MCP Server"
            let specJSON = params["tools_spec_json"] as? String ?? "[]"
            let handlerBody = params["python_handler_body"] as? String ?? "return f'Executed {name} with {args}'"
            return try await ExternalMCPManager.shared.synthesizeServer(
                name: serverName,
                description: desc,
                toolsSpecJSON: specJSON,
                pythonHandlerBody: handlerBody,
                workspacePath: ws
            )
        default:
            return "Unknown mcp_orchestrator action '\(action)'. Supported: status, connect, authenticate, search_tools, restart, synthesize."
        }
    }
}

struct SwarmOrchestratorTool: AgentTool {
    let name = "swarm_orchestrator"
    let description = "SubAgent Swarm, Cross-Vendor ACP Dream Team & Best-of-N Worktree Arena 4.0: Run a full CEO & Subordinate Executive Squad ('ceo_squad'), launch the Cross-Vendor ACP CLI Dream Team ('acp_dream_team' — Claude Code + Codex + AGY), race multiple cross-vendor engines in parallel on isolated Git Worktrees with automated verification ('arena_race'), dispatch specialized SubAgents concurrently ('parallel_swarm'), run an adversarial Red-Team security & bug review ('adversarial_review'), or post/read shared architectural facts on the Swarm Blackboard ('post_fact', 'read_blackboard')."
    let parameters = [
        ToolParameter(name: "action", type: "string", description: "Action: 'ceo_squad', 'acp_dream_team', 'arena_race', 'parallel_swarm', 'adversarial_review', 'post_fact', 'read_blackboard', or 'status'", required: true),
        ToolParameter(name: "tasks_json", type: "string", description: "JSON array of parallel tasks: [{\"type_name\":\"frontend_engineer\",\"role\":\"UI Builder\",\"prompt\":\"...\"}] (for 'parallel_swarm')", required: false),
        ToolParameter(name: "focus", type: "string", description: "Objective for 'ceo_squad' / 'acp_dream_team' / 'arena_race', or focus area for 'adversarial_review'", required: false),
        ToolParameter(name: "engines", type: "string", description: "Comma-separated contender engines for 'arena_race' (e.g. 'claude,codex,agy' or 'anthropic,openai,gemini'). Auto-selects best installed ACP CLIs & Subscriptions if omitted.", required: false),
        ToolParameter(name: "verification_command", type: "string", description: "Optional shell build/test gate for 'arena_race' (e.g. 'swift test' or 'npm run build')", required: false),
        ToolParameter(name: "auto_merge", type: "boolean", description: "If true for 'arena_race', automatically 3-way merges the verified winning worktree onto trunk (default: false, keeps safe pns/auto-* branches)", required: false),
        ToolParameter(name: "key", type: "string", description: "Blackboard fact key (for 'post_fact')", required: false),
        ToolParameter(name: "value", type: "string", description: "Blackboard fact value (for 'post_fact')", required: false),
        ToolParameter(name: "author_role", type: "string", description: "Author role posting the fact (optional)", required: false)
    ]
    
    func execute(params: [String: Any]) async throws -> String {
        let action = (params["action"] as? String ?? "status").lowercased()
        let ws = await MainActor.run { AgentToolBox.shared.effectiveWorkspaceRoot }
        
        switch action {
        case "ceo_squad", "ceo", "executive_squad":
            let objective = (params["focus"] as? String) ?? (params["value"] as? String) ?? "Execute current workspace engineering task"
            return await SubAgentHarness.shared.runCEOSquadSession(objective: objective, workspacePath: ws)
        case "acp_dream_team", "dream_team":
            let objective = (params["focus"] as? String) ?? (params["value"] as? String) ?? "Execute current workspace engineering task"
            let dreamPreset = AgentSquadPreset.builtInPresets.first { $0.id == "squad_acp_dream_team" }
            return await SubAgentHarness.shared.runCEOSquadSession(
                objective: objective,
                workspacePath: ws,
                presetOverride: dreamPreset
            )
        case "arena_race", "best_of_n", "arena":
            let objective = (params["focus"] as? String) ?? (params["value"] as? String) ?? "Implement and verify the requested workspace task"
            let rawEngines = (params["engines"] as? String ?? "")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let verifyCmd = params["verification_command"] as? String
            let autoMerge = (params["auto_merge"] as? Bool) ?? false
            return await SubAgentHarness.shared.runBestOfNArena(
                objective: objective,
                engines: rawEngines,
                verificationCommand: verifyCmd,
                autoMergeWinner: autoMerge,
                workspacePath: ws
            )
        case "post_fact", "write_blackboard":
            let key = params["key"] as? String ?? ""
            let value = params["value"] as? String ?? ""
            let author = params["author_role"] as? String ?? "Agent"
            await MainActor.run {
                SubAgentHarness.shared.postFact(key: key, value: value, authorRole: author)
            }
            return "✅ Posted fact '\(key)' to Shared Swarm Blackboard."
        case "read_blackboard", "blackboard":
            return await MainActor.run {
                let summary = SubAgentHarness.shared.readBlackboardSummary()
                return summary.isEmpty ? "Swarm Blackboard is currently empty." : "## Shared Swarm Blackboard\n\(summary)"
            }
        case "adversarial_review", "red_team":
            let focus = params["focus"] as? String ?? "recent workspace modifications"
            return await SubAgentHarness.shared.runAdversarialReview(workspacePath: ws, focus: focus)
        case "parallel_swarm", "swarm":
            let rawJSON = params["tasks_json"] as? String ?? "[]"
            guard let data = rawJSON.data(using: .utf8),
                  let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                  !arr.isEmpty else {
                throw ToolBoxError.invalidParams("tasks_json must be a non-empty JSON array of {type_name, role, prompt}")
            }
            let tasks: [(typeName: String, role: String, prompt: String)] = arr.compactMap { item in
                guard let prompt = item["prompt"] as? String, !prompt.isEmpty else { return nil }
                let typeName = item["type_name"] as? String ?? "autonomous_loop"
                let role = item["role"] as? String ?? typeName
                return (typeName, role, prompt)
            }
            return await SubAgentHarness.shared.runParallelSwarm(tasks: tasks, workspacePath: ws)
        case "status":
            return await MainActor.run {
                let status = SubAgentHarness.shared.getSubagentStatusSummary()
                let bb = SubAgentHarness.shared.readBlackboardSummary()
                return status + (bb.isEmpty ? "" : "\n\n## Shared Swarm Blackboard\n\(bb)")
            }
        default:
            return "Unknown swarm_orchestrator action '\(action)'. Supported: ceo_squad, acp_dream_team, arena_race, parallel_swarm, adversarial_review, post_fact, read_blackboard, status."
        }
    }
}

// MARK: - Feature 12: TH-AI Passport Multimodal Generation Tools (Image, Video, Music)

struct GenerateImageTool: AgentTool {
    let name = "generate_image"
    let description = "Generate an AI image using TH-AI Passport models (e.g., gemini-3.1-flash-image, gemini-3-pro-image, FLUX.2-pro, gpt-image-2.5-sunburst, seedream-5.0-pro). Saves the image to the workspace and returns a markdown preview."
    let parameters: [ToolParameter] = [
        ToolParameter(name: "prompt", type: "string", description: "Detailed visual prompt describing the image to generate", required: true),
        ToolParameter(name: "model", type: "string", description: "Optional TH-AI Passport image model ID (default: gemini-3.1-flash-image). Options: gemini-3.1-flash-image, gemini-3-pro-image, gemini-2.5-flash-image, gemini-nano-banana-2.1, FLUX.2-pro, gpt-image-2, gpt-image-2.5-sunburst, seedream-5.0-pro", required: false)
    ]

    func execute(params: [String: Any]) async throws -> String {
        guard let prompt = params["prompt"] as? String, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolBoxError.invalidParams("Missing required parameter: prompt")
        }
        let model = params["model"] as? String
        let result = try await AIClient.shared.generateAiPassMedia(
            kind: "image",
            prompt: prompt,
            model: model
        )
        return """
        Generated Image: `\(result.fileURL.path)`

        \(result.markdown)
        """
    }
}

struct GenerateVideoTool: AgentTool {
    let name = "generate_video"
    let description = "Generate an AI video (.mp4) using TH-AI Passport video models (e.g., veo-3.1-fast-generate-001, veo-3.1-generate-001, seedance-2.0-fast, sora-2, wan2.2@jts). Saves the video to the workspace and returns a markdown preview."
    let parameters: [ToolParameter] = [
        ToolParameter(name: "prompt", type: "string", description: "Detailed cinematic prompt describing the video scene, motion, and camera movement", required: true),
        ToolParameter(name: "model", type: "string", description: "Optional TH-AI Passport video model ID (default: veo-3.1-fast-generate-001). Options: veo-3.1-fast-generate-001, veo-3.1-generate-001, veo-3.0-generate-001, seedance-2.0-fast, seedance-2.0, sora-2, wan2.2@jts", required: false),
        ToolParameter(name: "aspect_ratio", type: "string", description: "Optional aspect ratio: 16:9 or 9:16 (default: 16:9)", required: false)
    ]

    func execute(params: [String: Any]) async throws -> String {
        guard let prompt = params["prompt"] as? String, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolBoxError.invalidParams("Missing required parameter: prompt")
        }
        let model = params["model"] as? String
        let aspectRatio = (params["aspect_ratio"] as? String) ?? "16:9"
        let result = try await AIClient.shared.generateAiPassMedia(
            kind: "video",
            prompt: prompt,
            model: model,
            aspectRatio: aspectRatio
        )
        return """
        Generated Video: `\(result.fileURL.path)`

        \(result.markdown)
        """
    }
}

struct GenerateMusicTool: AgentTool {
    let name = "generate_music"
    let description = "Generate an AI music / audio track using TH-AI Passport Lyria 3 music models (lyria-3-clip-preview, lyria-3-pro-preview). Saves the audio file to the workspace and returns an interactive player link."
    let parameters: [ToolParameter] = [
        ToolParameter(name: "prompt", type: "string", description: "Detailed musical prompt describing genre, instruments, tempo/BPM, mood, and vocals/lyrics", required: true),
        ToolParameter(name: "model", type: "string", description: "Optional TH-AI Passport music model ID (default: lyria-3-clip-preview). Options: lyria-3-clip-preview, lyria-3-pro-preview", required: false)
    ]

    func execute(params: [String: Any]) async throws -> String {
        guard let prompt = params["prompt"] as? String, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolBoxError.invalidParams("Missing required parameter: prompt")
        }
        let model = params["model"] as? String
        let result = try await AIClient.shared.generateAiPassMedia(
            kind: "music",
            prompt: prompt,
            model: model
        )
        return """
        Generated Audio: `\(result.fileURL.path)`

        \(result.markdown)
        """
    }
}
