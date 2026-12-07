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
    /// Marker inserted by the `/plan` slash command or raw `/plan` user input.
    static func isPlanModePrompt(_ content: String) -> Bool {
        if content.contains("[PLAN MODE") { return true }
        let lower = content.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "/plan" || lower.hasPrefix("/plan ") || lower.hasPrefix("/plan\n")
    }

    /// Extracts the clean user-visible message from either `/plan <objective>` or legacy expanded `[PLAN MODE ...]` prompts.
    static func cleanDisplayText(from raw: String) -> (isPlan: Bool, displayText: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower == "/plan" {
            return (true, "Create an implementation plan")
        }
        if lower.hasPrefix("/plan ") || lower.hasPrefix("/plan\n") {
            let body = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            return (true, body.isEmpty ? "Create an implementation plan" : body)
        }
        if trimmed.hasPrefix("[PLAN MODE") {
            // Extract `Objective: ...` line before `\n\nEXECUTION INSTRUCTIONS:`
            var extracted = trimmed
            if let execRange = extracted.range(of: "\n\nEXECUTION INSTRUCTIONS:") ?? extracted.range(of: "\nEXECUTION INSTRUCTIONS:") {
                extracted = String(extracted[..<execRange.lowerBound])
            }
            if let objRange = extracted.range(of: "Objective:") {
                extracted = String(extracted[objRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                let lines = extracted.components(separatedBy: .newlines).dropFirst()
                extracted = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return (true, extracted.isEmpty ? "Plan mode" : extracted)
        }
        return (false, raw)
    }

    /// Expands a compact `/plan <objective>` turn into the full read-only deep-analysis instructions sent ONLY to the AI model.
    static func modelPromptExpansion(for content: String) -> String {
        guard isPlanModePrompt(content) else { return content }
        if content.contains("EXECUTION INSTRUCTIONS:") { return content }
        let cleaned = cleanDisplayText(from: content).displayText
        let objective = cleaned.isEmpty ? "the requested task" : cleaned
        return """
        [PLAN MODE — MANDATORY DEEP ANALYSIS BEFORE PLANNING (ห้ามมั่วเด็ดขาด)]:
        Objective: \(objective)

        EXECUTION INSTRUCTIONS:
        1. PHASE 1: THOROUGH RESEARCH & EXPLORATION FIRST:
           - You MUST inspect and read the actual workspace codebase using read tools (`list_directory_tree`, `file_read`, `grep_search`, `find_symbol`, `git_status`) to understand existing architecture, dependencies, data models, and logic flow.
           - NEVER invent file paths or write generic boilerplate steps (such as "Phase 1: Baseline Analysis", "1.1 Inspect files").
           - The plan MUST be grounded in REAL files, REAL functions, and REAL changes discovered during research.
        2. PHASE 2: STRUCTURED & CONCRETE IMPLEMENTATION PLAN:
           - Formulate a detailed plan referencing exact file paths with explicit tags: `[NEW]`, `[MODIFY]`, or `[DELETE]`.
           - Detail specific methods, structs, and logic changes.
           - Specify Open Questions & architectural risks.
           - Specify exact verification commands (e.g. `xcodebuild`, `cargo test`, `swift test`).
        3. PHASE 3: PRESENT FOR USER APPROVAL:
           - Present the plan using `create_plan(title: ..., markdown: ...)` and WAIT for user approval.
        4. ABSOLUTE ZERO CODE MUTATION:
           - STRICTLY DO NOT edit or modify any files until the user explicitly clicks Approve.
        """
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
