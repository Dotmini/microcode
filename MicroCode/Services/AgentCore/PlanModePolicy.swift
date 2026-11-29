import Foundation

/// Plan mode is a promise to the user: research only, no changes until they click Approve on the plan.
/// Previously only the prompt said so and every editing tool stayed callable. The gate is bound per run as a
/// task-local (so sub-agents spawned while planning inherit it) and opened when `create_plan` is approved.
final class PlanModeGate: @unchecked Sendable {
    private let lock = NSLock()
    private var locked = true

    var isLocked: Bool {
        lock.lock(); defer { lock.unlock() }
        return locked
    }

    func unlock() {
        lock.lock(); locked = false; lock.unlock()
    }
}

enum PlanModePolicy {
    /// Marker inserted by the `/plan` slash command (SlashCommandService).
    static func isPlanModePrompt(_ content: String) -> Bool {
        content.contains("[PLAN MODE")
    }

    /// Tools that only read, search, or present the plan.
    static let readOnlyTools: Set<String> = [
        "file_read", "multi_file_read", "attachment_read", "list_directory_tree", "grep_search", "file_search",
        "find_symbol", "codebase_search", "repo_map", "get_diagnostics", "git_status", "git_diff", "git_log",
        "lsp_hover", "lsp_definition", "lsp_completions", "lsp_diagnostics", "lsp_status", "lsp_intelligence",
        "inspect_image", "extract_pdf", "openthai_ocr", "slop_check", "web_fetch", "web_search",
        "create_plan", "agent_plan", "send_message", "manage_subagents"
    ]

    /// Multi-action tools: only their read-only actions are allowed while the plan is unapproved.
    static let readOnlyActions: [String: Set<String>] = [
        "skill_engine": ["match", "read", "distill", "activate"],
        "mcp_orchestrator": ["status", "list", "discover", "search_tools"],
        "swarm_orchestrator": ["post_fact", "read_facts", "blackboard", "status"]
    ]

    /// External MCP tools have no local side-effect metadata here: allow only clearly read-style names.
    /// The FIRST word of the tool name must be one of these (whole word, not a prefix: `listing_create` is not `list`).
    /// `query` is deliberately absent: SQL-style `query` tools run arbitrary statements, including writes.
    private static let readStyleVerbs: Set<String> = ["get", "list", "search", "read", "fetch", "find", "describe", "view", "lookup"]

    /// Any of these words anywhere in the name makes it a write (`get_or_create_issue`, `fetch_and_merge`).
    private static let mutatingWords: Set<String> = [
        "create", "update", "upsert", "delete", "remove", "send", "post", "put", "patch", "write", "set", "add",
        "insert", "drop", "merge", "move", "rename", "upload", "publish", "reply", "exec", "execute", "run",
        "replace", "edit", "modify", "save", "submit", "approve", "close", "archive", "invite", "assign",
        "commit", "push", "deploy", "trigger", "start", "stop", "kill", "cancel", "transfer", "pay", "share",
        "grant", "revoke", "enable", "disable", "install", "uninstall", "clear", "reset", "import", "sync"
    ]

    /// Splits `getOrCreateIssue` / `list_repo-files` into lowercase words.
    static func nameWords(_ name: String) -> [String] {
        var words: [String] = []
        var current = ""
        var previousWasLower = false
        for ch in name {
            if ch == "_" || ch == "-" || ch == "." || ch == " " {
                if !current.isEmpty { words.append(current.lowercased()); current = "" }
                previousWasLower = false
                continue
            }
            if ch.isUppercase && previousWasLower && !current.isEmpty {
                words.append(current.lowercased()); current = ""
            }
            current.append(ch)
            previousWasLower = ch.isLowercase || ch.isNumber
        }
        if !current.isEmpty { words.append(current.lowercased()) }
        return words
    }

    /// True only for a clearly read-style external MCP tool name (used by plan mode, Chat mode and Cmd-K).
    static func isReadStyleMCPToolName(_ leaf: String) -> Bool {
        let words = nameWords(leaf)
        guard let first = words.first, readStyleVerbs.contains(first) else { return false }
        return !words.contains(where: { mutatingWords.contains($0) })
    }

    static func isAllowedWhileLocked(toolName: String, arguments: [String: Any], isReadOnlyShell: (String) -> Bool) -> Bool {
        if readOnlyTools.contains(toolName) { return true }
        if let actions = readOnlyActions[toolName] {
            let action = (arguments["action"] as? String ?? "").lowercased()
            return actions.contains(action)
        }
        if toolName == "shell" {
            guard let command = arguments["command"] as? String else { return false }
            return isReadOnlyShell(command)
        }
        if toolName.hasPrefix("mcp__") {
            // Keep the original case so camelCase names split into words.
            let fullLeaf = toolName.components(separatedBy: "__").last ?? ""
            return isReadStyleMCPToolName(fullLeaf)
        }
        return false
    }

    static func lockedMessage(toolName: String) -> String {
        "Plan mode: `\(toolName)` can change the workspace or external systems and is blocked until the user approves the plan. Research with read-only tools, then present the plan with `create_plan` and wait for approval."
    }
}
