import Foundation
import Combine

enum ToolApprovalMode: String, Codable, CaseIterable {
    case safe = "safe"           // Ask before every tool execution
    case smart = "smart"         // Ask only for mutating / non-allowlisted operations
    case yolo = "yolo"           // Explicit opt-in: auto-approve workspace tools
    
    var displayName: String {
        switch self {
        case .safe: return "Safe"
        case .smart: return "Smart"
        case .yolo: return "Full Auto"
        }
    }
    
    var icon: String {
        switch self {
        case .safe: return "lock.shield"
        case .smart: return "brain.head.profile"
        case .yolo: return "flame.fill"
        }
    }
    
    var description: String {
        switch self {
        case .safe: return "Ask before every tool execution"
        case .smart: return "Auto-allow read-only tools & allowlisted commands; ask before mutating"
        case .yolo: return "Never ask, auto-approve workspace tools"
        }
    }
}

enum ToolRiskLevel: String {
    case safe = "safe"           // read-only inspection, git reads, search, read-only shell
    case moderate = "moderate"   // file_write, patch_file
    case dangerous = "dangerous" // mutating shell, delete operations, code execution
    case critical = "critical"   // rm -rf, DROP TABLE, etc.
}

struct ToolApprovalRequest: Identifiable {
    let id: UUID
    let toolName: String
    let arguments: [String: String]
    let riskLevel: ToolRiskLevel
    let description: String
    let timestamp: Date
    var continuation: CheckedContinuation<Bool, Never>?
}

struct ToolApprovalHistoryEntry: Identifiable {
    let id = UUID()
    let toolName: String
    let approved: Bool
    let timestamp: Date
}

@MainActor
class ToolApprovalManager: ObservableObject {
    static let shared = ToolApprovalManager()
    
    private static let modeKey = "microcode.toolApprovalMode"
    private static let allowedPrefixesKey = "microcode.allowedCommandPrefixes"

    /// Read-only inspection, search, git-read, LSP, diagnostics, delegation, web-read, and document-inspection tools.
    nonisolated static let safeReadOnlyTools: Set<String> = [
        "file_read", "multi_file_read", "attachment_read",
        "list_directory", "list_directory_tree", "repo_map",
        "grep_search", "file_search", "find_symbol", "codebase_search",
        "get_diagnostics", "slop_check", "science_inspect", "alphafold_validate",
        "git_status", "git_diff", "git_log", "git_show", "git_branch",
        "lsp_hover", "lsp_definition", "lsp_completions", "lsp_diagnostics", "lsp_status", "lsp_intelligence",
        "inspect_image", "extract_pdf", "openthai_ocr",
        "cell_list", "cell_read",
        "create_plan", "agent_plan",
        "embedded_list_hardware", "embedded_decode_crash",
        "invoke_subagent", "manage_subagents", "define_subagent", "send_message",
        "web_search", "web_fetch",
        "acp.read", "acp.search", "acp.fetch", "acp.think"
    ]

    @Published var mode: ToolApprovalMode = .smart {
        didSet {
            defaults.set(mode.rawValue, forKey: Self.modeKey)
            if mode == .yolo {
                while let id = pendingRequest?.id { resolve(id: id, approved: true) }
            }
        }
    }
    @Published private(set) var pendingRequest: ToolApprovalRequest?
    @Published var approvalHistory: [ToolApprovalHistoryEntry] = []
    @Published var alwaysAllowedTools: Set<String> = ToolApprovalManager.safeReadOnlyTools
    @Published var allowedCommandPrefixes: [String] = [] {
        didSet {
            defaults.set(allowedCommandPrefixes, forKey: Self.allowedPrefixesKey)
        }
    }
    
    private var queue: [ToolApprovalRequest] = []
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let saved = defaults.string(forKey: Self.modeKey),
           let storedMode = ToolApprovalMode(rawValue: saved) {
            mode = storedMode
        }
        if let savedPrefixes = defaults.stringArray(forKey: Self.allowedPrefixesKey) {
            allowedCommandPrefixes = savedPrefixes
        }
    }

    func requestApproval(toolName: String, arguments: [String: String], description: String) async -> Bool {
        guard !Task.isCancelled else { return false }
        if mode == .yolo { return true }
        let risk = classifyRisk(toolName: toolName, arguments: arguments)
        if mode != .safe {
            if risk != .critical && (alwaysAllowedTools.contains(toolName) || (mode == .smart && risk == .safe)) {
                return true
            }
            if risk != .critical && (toolName == "shell" || toolName == "run_command"),
               let cmd = arguments["command"] ?? arguments["CommandLine"],
               isShellCommandAllowlisted(cmd) {
                return true
            }
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                queue.append(ToolApprovalRequest(id: id, toolName: toolName, arguments: arguments,
                    riskLevel: risk, description: description, timestamp: Date(), continuation: continuation))
                presentNext()
            }
        } onCancel: {
            Task { @MainActor in self.resolve(id: id, approved: false) }
        }
    }

    private func presentNext() {
        guard pendingRequest == nil, !queue.isEmpty else { return }
        // Wait indefinitely until the user approves, rejects, changes mode, or cancels the turn
        // (no 60-second auto-reject timeout that aborts long-running tasks while the user reads).
        pendingRequest = queue.removeFirst()
    }

    private func resolve(id: UUID, approved: Bool) {
        let request: ToolApprovalRequest
        if pendingRequest?.id == id {
            request = pendingRequest!
            pendingRequest = nil
        } else if let index = queue.firstIndex(where: { $0.id == id }) {
            request = queue.remove(at: index)
        } else { return }
        request.continuation?.resume(returning: approved)
        approvalHistory.append(ToolApprovalHistoryEntry(toolName: request.toolName, approved: approved, timestamp: Date()))
        if approvalHistory.count > 300 { approvalHistory.removeFirst(approvalHistory.count - 300) }
        presentNext()
    }

    /// Approval identity for tools whose actions carry very different risk (e.g. `skill_engine` read vs run_script).
    nonisolated static func approvalIdentity(toolName: String, arguments: [String: String]) -> String {
        let action = (arguments["action"] ?? "").lowercased()
        switch (toolName, action) {
        case ("skill_engine", "run_script"), ("skill_engine", "crystallize"),
             ("mcp_orchestrator", "connect"), ("mcp_orchestrator", "configure"),
             ("mcp_orchestrator", "synthesize"), ("mcp_orchestrator", "create"):
            return "\(toolName).\(action)"
        default:
            return toolName
        }
    }

    func classifyRisk(toolName: String, arguments: [String: String]) -> ToolRiskLevel {
        if Self.safeReadOnlyTools.contains(toolName) {
            return .safe
        }
        let lowerTool = toolName.lowercased()
        if lowerTool.hasPrefix("acp.") {
            if arguments["readonly"] == "true" {
                return .safe
            }
            if lowerTool == "acp.execute" || lowerTool == "acp.delete" {
                if let cmd = arguments["command"] ?? arguments["CommandLine"] {
                    let lower = cmd.lowercased()
                    if lower.range(of: #"\brm\s+(?:-[a-zA-Z]*r[a-zA-Z]*f[a-zA-Z]*|-[a-zA-Z]*f[a-zA-Z]*r[a-zA-Z]*|-[a-zA-Z]*r[a-zA-Z]*\s+-[a-zA-Z]*f[a-zA-Z]*|-[a-zA-Z]*f[a-zA-Z]*\s+-[a-zA-Z]*r[a-zA-Z]*|--recursive\s+--force|--force\s+--recursive)\b"#, options: .regularExpression) != nil
                        || lower.contains("drop table") || lower.contains("drop database") || lower.contains("mkfs") {
                        return .critical
                    }
                    if lowerTool == "acp.execute" && Self.isReadOnlyShellCommand(cmd) {
                        return .safe
                    }
                }
                return .dangerous
            }
            if lowerTool == "acp.edit" || lowerTool == "acp.move" {
                return .moderate
            }
        }
        switch toolName {
        case "skill_engine.run_script", "skill_engine.crystallize",
             "mcp_orchestrator.connect", "mcp_orchestrator.configure",
             "mcp_orchestrator.synthesize", "mcp_orchestrator.create",
             "execute_code", "computer_use", "agent_desktop":
            // Runs arbitrary code, spawns new processes, or drives the GUI with the app's TCC permissions.
            return .dangerous
        case "drop_table":
            return .critical
        case "shell", "run_command", "adb_shell", "delete_file":
            if let cmd = arguments["command"] ?? arguments["CommandLine"] {
                let lower = cmd.lowercased()
                if lower.range(of: #"\brm\s+(?:-[a-zA-Z]*r[a-zA-Z]*f[a-zA-Z]*|-[a-zA-Z]*f[a-zA-Z]*r[a-zA-Z]*|-[a-zA-Z]*r[a-zA-Z]*\s+-[a-zA-Z]*f[a-zA-Z]*|-[a-zA-Z]*f[a-zA-Z]*\s+-[a-zA-Z]*r[a-zA-Z]*|--recursive\s+--force|--force\s+--recursive)\b"#, options: .regularExpression) != nil
                    || lower.contains("drop table") || lower.contains("drop database") || lower.contains("mkfs") {
                    return .critical
                }
                if (toolName == "shell" || toolName == "run_command") && Self.isReadOnlyShellCommand(cmd) {
                    return .safe
                }
            }
            return .dangerous
        case "file_write", "patch_file", "apply_patch", "replace_in_file", "multi_replace_in_file", "rename_file", "create_directory", "execute_sql":
            return .moderate
        default:
            return .moderate
        }
    }

    // MARK: - Shell Read-Only Detection & Prefix Allowlist

    /// Splits a shell command line into top-level pipeline/chain segments (`;`, `&&`, `||`, `|`, newline),
    /// respecting single and double quotes so `grep "a|b" foo.swift` stays one segment.
    nonisolated static func splitShellSegments(_ command: String) -> [String] {
        var segments: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaped = false
        let chars = Array(command)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if escaped {
                current.append(ch)
                escaped = false
                i += 1
                continue
            }
            if ch == "\\" && !inSingle {
                current.append(ch)
                escaped = true
                i += 1
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                current.append(ch)
                i += 1
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                current.append(ch)
                i += 1
                continue
            }
            if !inSingle && !inDouble {
                if ch == ";" || ch == "\n" || ch == "\r" {
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { segments.append(trimmed) }
                    current = ""
                    i += 1
                    continue
                }
                if (ch == "&" && i + 1 < chars.count && chars[i + 1] == "&")
                    || (ch == "|" && i + 1 < chars.count && chars[i + 1] == "|") {
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { segments.append(trimmed) }
                    current = ""
                    i += 2
                    continue
                }
                // Split on background separator `&` unless part of fd redirection like `2>&1` or `<&0`
                if ch == "&" {
                    let prev = i > 0 ? chars[i - 1] : " "
                    if prev != ">" && prev != "<" {
                        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { segments.append(trimmed) }
                        current = ""
                        i += 1
                        continue
                    }
                }
                if ch == "|" {
                    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { segments.append(trimmed) }
                    current = ""
                    i += 1
                    continue
                }
            }
            current.append(ch)
            i += 1
        }
        let trailing = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trailing.isEmpty { segments.append(trailing) }
        return segments
    }

    /// True if the command contains shell metacharacters that can execute hidden commands or write to disk
    /// (redirections `>`/`>>`, command substitution `$(...)` / backticks, process substitution `<(...)`).
    nonisolated static func containsUnsafeShellRedirectionOrSubstitution(_ command: String) -> Bool {
        var inSingle = false
        var inDouble = false
        var escaped = false
        let chars = Array(command)
        for i in 0..<chars.count {
            let ch = chars[i]
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" && !inSingle {
                escaped = true
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                continue
            }
            // Command substitution works inside double quotes as well as unquoted!
            if !inSingle {
                if ch == "`" { return true }
                if ch == "$", i + 1 < chars.count, chars[i + 1] == "(" { return true }
            }
            if !inSingle && !inDouble {
                // Allow harmless fd duplication to stderr/null like `2>/dev/null`, `2>&1`, `>&2` ONLY on a token boundary,
                // otherwise any `>` writes to a file (so `>/dev/null.evil` is rejected).
                if ch == ">" {
                    let rest = String(chars[i...])
                    let safeTargets = [">&1", ">&2", ">/dev/null", "> /dev/null"]
                    let matchesSafeTarget = safeTargets.contains { target in
                        guard rest.hasPrefix(target) else { return false }
                        let afterIdx = rest.index(rest.startIndex, offsetBy: target.count)
                        if afterIdx == rest.endIndex { return true }
                        let nextCh = rest[afterIdx]
                        return nextCh.isWhitespace || nextCh == ";" || nextCh == "|" || nextCh == "&"
                    }
                    if matchesSafeTarget {
                        continue
                    }
                    return true
                }
                if ch == "<", i + 1 < chars.count, chars[i + 1] == "(" { return true }
            }
        }
        // Reject unbalanced quotes as unsafe
        return inSingle || inDouble
    }

    /// Strict read-only shell classifier: returns true ONLY when every chained/piped segment is a known
    /// side-effect-free inspection command with no file writes, command substitution, or mutating flags.
    nonisolated static func isReadOnlyShellCommand(_ command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if containsUnsafeShellRedirectionOrSubstitution(trimmed) {
            return false
        }
        let segments = splitShellSegments(trimmed)
        guard !segments.isEmpty else { return true }
        for seg in segments {
            if !isSingleReadOnlySegment(seg) {
                return false
            }
        }
        return true
    }

    /// Splits a single shell command segment into shell words respecting single quotes, double quotes, and backslash escapes.
    nonisolated static func splitShellTokens(_ segment: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaped = false
        var hasContent = false
        for ch in segment {
            if escaped {
                current.append(ch)
                escaped = false
                hasContent = true
                continue
            }
            if ch == "\\" && !inSingle {
                escaped = true
                hasContent = true
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                hasContent = true
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                hasContent = true
                continue
            }
            if !inSingle && !inDouble && (ch == " " || ch == "\t") {
                if hasContent {
                    tokens.append(current)
                    current = ""
                    hasContent = false
                }
                continue
            }
            current.append(ch)
            hasContent = true
        }
        if hasContent {
            tokens.append(current)
        }
        return tokens
    }

    nonisolated private static func isSingleReadOnlySegment(_ segment: String) -> Bool {
        let clean = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return true }
        let tokens = splitShellTokens(clean)
        guard let rawFirst = tokens.first else { return true }
        let cmd = (rawFirst as NSString).lastPathComponent.lowercased()
        let lowerSeg = clean.lowercased()

        // Explicit safe single-word or argument-safe inspection commands
        let unconditionallySafeCommands: Set<String> = [
            "cd", "ls", "pwd", "wc", "cat", "head", "tail", "grep", "egrep", "fgrep",
            "which", "whereis", "type", "file", "stat", "du", "df",
            "echo", "printf", "env", "printenv", "uname", "whoami", "id", "date", "ps", "pgrep",
            "uniq", "cut", "tr", "basename", "dirname", "realpath", "readlink",
            "sw_vers", "jq", "true", "false", "tree", "nl", "od", "hexdump", "strings", "nm", "otool"
        ]
        if unconditionallySafeCommands.contains(cmd) {
            // Ensure `env` isn't executing an arbitrary mutating subcommand (e.g. `env FOO=1 rm -rf x`)
            if cmd == "env" && tokens.dropFirst().contains(where: { !$0.contains("=") && !$0.hasPrefix("-") }) {
                return false
            }
            return true
        }

        if cmd == "rg" {
            // Ripgrep `--pre` executes an arbitrary preprocessor command on matched files.
            return !tokens.dropFirst().contains(where: { tok in
                let t = tok.lowercased()
                return t == "--pre" || t.hasPrefix("--pre=") || t == "--pre-glob" || t.hasPrefix("--pre-glob=")
            })
        }

        if cmd == "sort" {
            // `sort -o <file>` / `--output=<file>` writes directly to disk without shell redirection.
            return !tokens.dropFirst().contains(where: { tok in
                let t = tok.lowercased()
                if t == "-o" || t == "--output" || t.hasPrefix("--output=") { return true }
                if t.hasPrefix("-o") && t.count > 2 { return true }
                // Combined short flags like `-uo` containing `o`
                if t.hasPrefix("-") && !t.hasPrefix("--") && t.dropFirst().contains("o") { return true }
                return false
            })
        }

        if cmd == "xxd" {
            // `xxd [options] [infile [outfile]]`: writing to a second positional file or `-r` into outfile mutates disk.
            let valueFlags: Set<String> = ["-c", "-cols", "-g", "-groupsize", "-l", "-len", "-n", "-name", "-o", "-s", "-seek"]
            var positionalCount = 0
            var idx = 1
            while idx < tokens.count {
                let tok = tokens[idx]
                if tok == "-r" || tok == "-revert" || (tok.hasPrefix("-") && !tok.hasPrefix("--") && tok.contains("r")) {
                    return false
                }
                if valueFlags.contains(tok) {
                    idx += 2
                    continue
                }
                if tok.hasPrefix("-") {
                    idx += 1
                    continue
                }
                positionalCount += 1
                idx += 1
            }
            return positionalCount <= 1
        }

        if cmd == "sed" {
            // Only read-only `sed -n ...` without in-place (`-i`/`--in-place`), script file (`-f`/`--file`),
            // or write/exec commands (`w`/`W`/`e`) in ANY expression (including attached `-e...` / `--expression=...`).
            var hasSilentFlag = false
            var explicitExpressions: [String] = []
            var positionalArgs: [String] = []
            var idx = 1
            var afterDoubleDash = false
            while idx < tokens.count {
                let tok = tokens[idx]
                if afterDoubleDash {
                    positionalArgs.append(tok)
                    idx += 1
                    continue
                }
                if tok == "--" {
                    afterDoubleDash = true
                    idx += 1
                    continue
                }
                let lowerTok = tok.lowercased()
                if tok == "-i" || tok.hasPrefix("-i") || lowerTok == "--in-place" || lowerTok.hasPrefix("--in-place=")
                    || tok == "-f" || tok.hasPrefix("-f") || lowerTok == "--file" || lowerTok.hasPrefix("--file=") {
                    return false
                }
                if tok == "-n" || lowerTok == "--quiet" || lowerTok == "--silent" {
                    hasSilentFlag = true
                    idx += 1
                    continue
                }
                if tok == "-e" || lowerTok == "--expression" {
                    guard idx + 1 < tokens.count else { return false }
                    explicitExpressions.append(tokens[idx + 1])
                    idx += 2
                    continue
                }
                if tok.hasPrefix("-e") && tok.count > 2 {
                    explicitExpressions.append(String(tok.dropFirst(2)))
                    idx += 1
                    continue
                }
                if lowerTok.hasPrefix("--expression=") {
                    explicitExpressions.append(String(tok.dropFirst("--expression=".count)))
                    idx += 1
                    continue
                }
                if tok.hasPrefix("-") && !tok.hasPrefix("--") {
                    // Reject combined short flags containing `i` (in-place), `f` (script file), or `e`
                    let letters = tok.dropFirst()
                    if letters.contains("i") || letters.contains("f") || letters.contains("e") { return false }
                    if letters.contains("n") { hasSilentFlag = true }
                    idx += 1
                    continue
                }
                if !tok.hasPrefix("-") {
                    positionalArgs.append(tok)
                }
                idx += 1
            }
            guard hasSilentFlag else { return false }
            // Per POSIX sed: if `-e` was given, those are the scripts; otherwise the FIRST positional arg is the script.
            let scripts: [String] = explicitExpressions.isEmpty
                ? (positionalArgs.first.map { [$0] } ?? [])
                : explicitExpressions
            guard !scripts.isEmpty else { return false }
            // Inspect every sed script for write (`w`/`W`) or GNU exec (`e`) commands,
            // including substitute flags with arbitrary delimiters (e.g. `s|foo bar|baz|w file`) and unspaced `1wfile`.
            for script in scripts {
                // Bare or addressed `w`/`W` command (`1w file`, `1wfile`, `1,5w /tmp/x`, `;w out`, `/re/w out`)
                if script.range(of: #"(^|[;0-9$/,\s!])[wW](\s|[^\s]|$)"#, options: .regularExpression) != nil {
                    return false
                }
                // GNU `e` execute command (`1e`, `;e`, `e cmd`, `/re/e`)
                if script.range(of: #"(^|[;0-9$/,\s!])e(\s|;|$)"#, options: .regularExpression) != nil {
                    return false
                }
                // Substitute command with trailing `w` or `e` flag using ANY delimiter (e.g. `s|foo bar|baz|w out`, `s#a#b#e`)
                if script.range(of: #"(^|[;0-9$/,\s!])s([^\s\\])(?:\\.|(?!\2).)*\2(?:\\.|(?!\2).)*\2[0-9a-zA-Z]*[wWeE]"#, options: .regularExpression) != nil {
                    return false
                }
            }
            return true
        }

        if cmd == "find" {
            // Reject any mutating find actions
            let forbiddenFindFlags: Set<String> = ["-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0", "-fprintf", "-fls"]
            return !tokens.contains(where: { forbiddenFindFlags.contains($0.lowercased()) })
        }

        if cmd == "awk" {
            // Reject awk `system(...)` (with optional whitespace before `(`), `getline`, script files (`-f`/`--file` — note uppercase `-F` is safe field separator!),
            // module includes (`-i`/`-l`), internal output redirection (`>`), or internal command pipes (`|`).
            let hasForbiddenAwkFlag = tokens.dropFirst().contains(where: { tok in
                let lowerTok = tok.lowercased()
                return tok == "-f" || tok.hasPrefix("-f") || lowerTok == "--file" || lowerTok.hasPrefix("--file=")
                    || tok == "-i" || tok.hasPrefix("-i") || lowerTok == "--include" || lowerTok.hasPrefix("--include=")
                    || tok == "-l" || tok.hasPrefix("-l") || lowerTok == "--load" || lowerTok.hasPrefix("--load=")
            })
            if hasForbiddenAwkFlag { return false }
            if lowerSeg.range(of: #"\bsystem\s*\("#, options: .regularExpression) != nil { return false }
            return !lowerSeg.contains("getline") && !lowerSeg.contains(">") && !lowerSeg.contains("|")
        }

        if cmd == "xcode-select" {
            return tokens.contains("-p") || tokens.contains("--print-path") || tokens.contains("--version")
        }

        if ["swift", "swiftc", "cargo", "rustc", "node", "npm", "python", "python3", "go", "git"].contains(cmd),
           tokens.count == 2 && (tokens[1] == "--version" || tokens[1] == "-v" || tokens[1] == "-V" || tokens[1] == "--help") {
            return true
        }

        if cmd == "git" {
            // Skip global read-only options like `-C <dir>` or `--no-pager` to find the subcommand
            var idx = 1
            while idx < tokens.count {
                let tok = tokens[idx]
                if tok == "-C" || tok == "--git-dir" || tok == "--work-tree" {
                    idx += 2
                    continue
                }
                if tok == "--no-pager" || tok == "-p" || tok == "--paginate" || tok.hasPrefix("--git-dir=") || tok.hasPrefix("--work-tree=") {
                    idx += 1
                    continue
                }
                break
            }
            guard idx < tokens.count else { return false }
            let sub = tokens[idx].lowercased()
            let subArgs = Array(tokens.dropFirst(idx + 1))
            // Reject git flags that write files or invoke external helpers
            if subArgs.contains(where: { arg in
                let a = arg.lowercased()
                return a == "--output" || a.hasPrefix("--output=") || a == "--ext-diff" || a == "--textconv" || a == "-o"
            }) {
                return false
            }
            switch sub {
            case "status", "diff", "log", "show", "rev-parse", "ls-files", "ls-tree", "blame", "shortlog", "describe", "cat-file", "merge-base":
                return true
            case "branch":
                let mutatingBranchFlags: Set<String> = [
                    "-d", "-D", "-m", "-M", "-c", "-C", "-f", "--force", "-t", "--track",
                    "--delete", "--move", "--copy", "--set-upstream-to", "-u", "--unset-upstream",
                    "--edit-description"
                ]
                if subArgs.contains(where: { mutatingBranchFlags.contains($0) }) { return false }
                // Creating a new branch passes a non-flag positional argument (e.g. `git branch feature-x`)
                let hasPositionalArg = subArgs.contains { !$0.hasPrefix("-") }
                return !hasPositionalArg
            case "remote":
                if subArgs.isEmpty { return true }
                return subArgs.allSatisfy { $0 == "-v" || $0 == "--verbose" }
            case "tag":
                return subArgs.isEmpty || subArgs.allSatisfy { $0 == "-l" || $0 == "--list" || $0.hasPrefix("--sort") }
            default:
                return false
            }
        }

        return false
    }

    /// Suggests a safe command-prefix allowlist pattern for a shell command (e.g. `"swift test --filter X"` -> `"swift test *"`).
    /// Returns `nil` for chained, redirected, or inherently unsafe commands.
    nonisolated static func suggestedPrefixPattern(for command: String) -> String? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !containsUnsafeShellRedirectionOrSubstitution(trimmed) else { return nil }
        let segments = splitShellSegments(trimmed)
        guard segments.count == 1 else { return nil }
        let tokens = segments[0].split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let first = tokens.first else { return nil }
        let base = (first as NSString).lastPathComponent.lowercased()

        // Never suggest broad allowlist prefixes for shells, escalators, or destructive utilities
        let blockedBases: Set<String> = [
            "rm", "rmdir", "sudo", "su", "sh", "bash", "zsh", "fish", "eval", "exec",
            "dd", "mkfs", "diskutil", "chmod", "chown", "kill", "killall", "pkill",
            "curl", "wget", "osascript", "launchctl", "defaults"
        ]
        if blockedBases.contains(base) { return nil }

        let twoTokenFamilies: Set<String> = [
            "swift", "cargo", "git", "npm", "pnpm", "yarn", "bun", "npx",
            "dotnet", "go", "flutter", "dart", "docker", "kubectl", "gh", "xcodebuild", "python", "python3", "uv"
        ]
        if twoTokenFamilies.contains(base) {
            guard tokens.count >= 2 else { return nil }
            let sub = tokens[1]
            // Support `python3 -m unittest ...` -> `python3 -m unittest *` while refusing `python3 -c ...`
            if (base == "python" || base == "python3") && sub == "-m" && tokens.count >= 3 && !tokens[2].hasPrefix("-") {
                return "\(first) -m \(tokens[2]) *"
            }
            // Refuse broad prefixes when the second token is a flag (e.g. `python3 -c`, `git -C ... push`)
            if sub.hasPrefix("-") {
                return nil
            }
            if base == "git" && ["push", "reset", "clean", "rebase", "filter-branch"].contains(sub.lowercased()) {
                return nil
            }
            return "\(first) \(sub) *"
        }
        return "\(first) *"
    }

    /// Matches a single normalized command segment against a prefix pattern such as `"swift test *"` or `"git *"`.
    nonisolated static func segmentMatchesPrefix(_ segment: String, pattern: String) -> Bool {
        let cleanSeg = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        var cleanPat = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSeg.isEmpty, !cleanPat.isEmpty else { return false }

        if cleanPat.hasSuffix(" *") {
            cleanPat = String(cleanPat.dropLast(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if cleanPat.hasSuffix("*") {
            cleanPat = String(cleanPat.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !cleanPat.isEmpty else { return false }

        if cleanSeg == cleanPat {
            return true
        }
        return cleanSeg.hasPrefix(cleanPat + " ")
    }

    /// Evaluates whether a full shell command is covered by the provided prefix allowlist.
    /// Rejects shell substitution/redirections and verifies EVERY chained segment is either read-only
    /// or matches an allowed prefix (so `"swift test && rm -rf /"` can never slip past `"swift test *"`).
    nonisolated static func commandMatchesAllowlist(_ command: String, prefixes: [String]) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !prefixes.isEmpty else { return false }
        if containsUnsafeShellRedirectionOrSubstitution(trimmed) {
            return false
        }
        let segments = splitShellSegments(trimmed)
        guard !segments.isEmpty else { return false }
        var matchedAnyPrefix = false
        for seg in segments {
            if prefixes.contains(where: { segmentMatchesPrefix(seg, pattern: $0) }) {
                matchedAnyPrefix = true
                continue
            }
            if isSingleReadOnlySegment(seg) {
                continue
            }
            return false
        }
        return matchedAnyPrefix
    }

    func isShellCommandAllowlisted(_ command: String) -> Bool {
        Self.commandMatchesAllowlist(command, prefixes: allowedCommandPrefixes)
    }

    func allowCommandPrefix(_ rawPattern: String) {
        let normalized = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        if !allowedCommandPrefixes.contains(normalized) {
            allowedCommandPrefixes.append(normalized)
        }
    }

    func removeCommandPrefix(_ pattern: String) {
        allowedCommandPrefixes.removeAll { $0 == pattern }
    }

    func alwaysAllowCommandPrefix(_ pattern: String? = nil) {
        guard let request = pendingRequest else { return }
        guard request.riskLevel != .critical else {
            approve()
            return
        }
        let cmd = request.arguments["command"] ?? request.arguments["CommandLine"] ?? ""
        guard let resolved = pattern ?? Self.suggestedPrefixPattern(for: cmd) else {
            approve()
            return
        }
        allowCommandPrefix(resolved)
        let covered = queue.filter { req in
            guard req.riskLevel != .critical,
                  req.toolName == "shell" || req.toolName == "run_command",
                  let queuedCmd = req.arguments["command"] ?? req.arguments["CommandLine"] else { return false }
            return isShellCommandAllowlisted(queuedCmd)
        }.map(\.id)
        approve()
        for id in covered { resolve(id: id, approved: true) }
    }
    
    func cancelAll() {
        let ids = queue.map(\.id) + (pendingRequest.map { [$0.id] } ?? [])
        for id in ids { resolve(id: id, approved: false) }
    }

    func approve() {
        if let id = pendingRequest?.id { resolve(id: id, approved: true) }
    }

    func reject() {
        if let id = pendingRequest?.id { resolve(id: id, approved: false) }
    }

    func alwaysAllow(toolName: String) {
        guard let request = pendingRequest else { return }
        guard request.riskLevel != .critical else {
            approve()
            return
        }
        alwaysAllowedTools.insert(request.toolName)
        // Same-tool requests already queued (e.g. from one concurrent tool wave) are covered by this choice too,
        // except `.critical` requests which always require explicit per-call approval.
        let covered = queue.filter { $0.toolName == request.toolName && $0.riskLevel != .critical }.map(\.id)
        approve()
        for id in covered { resolve(id: id, approved: true) }
    }
}
