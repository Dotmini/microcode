import Foundation

/// Completion checkpoints shared by the primary agent and its harness.
/// A successful read or a started background task is not a verified change.
struct AgentExecutionEvidence {
    static let verifiedSubagentPrefix = "SUBAGENT_VERIFIED_CHANGE\n"
    static let completedSubagentPrefix = "SUBAGENT_COMPLETED\n"

    private var step = 0
    private var latestMutation: Int?
    private var latestVerification: Int?
    private var latestExecution: Int?
    private var latestLaunch: Int?
    private var latestFailure: Int?
    private var latestObservation: Int?
    private(set) var successfulTools = 0

    mutating func record(name: String, arguments: [String: Any], success: Bool, output: String = "") {
        step += 1
        guard success else { latestFailure = step; return }
        successfulTools += 1
        let base = Self.normalize(name)
        let delegatedChange = base == "invoke_subagent" && output.hasPrefix(Self.verifiedSubagentPrefix)
        if Self.mutates(name: name, arguments: arguments) || delegatedChange { latestMutation = step }
        if Self.verifies(name: name, arguments: arguments) || delegatedChange { latestVerification = step }
        if Self.executes(name: name, arguments: arguments) { latestExecution = step }
        if Self.launches(name: name, arguments: arguments) { latestLaunch = step }
        if !["agent_plan", "create_plan", "define_subagent", "send_message", "manage_subagents"].contains(base),
           base != "invoke_subagent" || output.hasPrefix(Self.completedSubagentPrefix) || delegatedChange {
            latestObservation = step
        }
    }

    var hasMutation: Bool { latestMutation != nil }
    var hasVerifiedMutation: Bool {
        guard let mutation = latestMutation else { return true }
        guard let verification = latestVerification ?? latestExecution ?? latestLaunch else { return false }
        return verification >= mutation
    }

    func satisfies(
        requiresMutation: Bool,
        requiresExecution: Bool = false,
        requiresLaunch: Bool = false,
        allowSubstantiveAdvisory: Bool = false
    ) -> Bool {
        if requiresMutation {
            guard hasMutation && hasVerifiedMutation else { return false }
        }
        if requiresExecution {
            guard latestExecution != nil || latestLaunch != nil || latestVerification != nil else { return false }
        }
        if requiresLaunch {
            guard latestLaunch != nil || latestExecution != nil else { return false }
        }
        if !requiresMutation && !requiresExecution && !requiresLaunch && allowSubstantiveAdvisory {
            return true
        }
        return successfulTools > 0 || (latestObservation ?? 0) > 0
    }

    static func normalize(_ name: String) -> String {
        name.replacingOccurrences(of: "mcp__local__", with: "")
    }

    static func workspaceHasProjectFiles(_ workspaceRoot: String?) -> Bool {
        guard let root = workspaceRoot, !root.isEmpty else { return false }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: root) else { return false }
        let ignoredTopLevel: Set<String> = [
            ".git", ".microcode", ".DS_Store", "task.md", "agent.md", ".cursor", ".vscode", ".claude"
        ]
        return items.contains { !ignoredTopLevel.contains($0) && !$0.hasPrefix("._") }
    }

    static func taskExplicitlyRequestsNewProjectScaffold(_ task: String) -> Bool {
        let lower = task.lowercased()
        let scaffoldPhrases = [
            "สร้างโปรเจกต์", "สร้างเว็บ", "สร้างหน้าเว็บ", "สร้างแอป", "สร้างไฟล์", "เขียนโค้ด", "เขียนโปรแกรม",
            "ทำเว็บ", "ทำหน้าเว็บ", "ทำแอป", "ทำระบบ", "ขึ้นโปรเจกต์",
            "เขียนเอกสาร", "สร้างเอกสาร", "สร้าง pdf", "ทำ pdf", "export เป็น pdf", "export pdf",
            "create a ", "create new ", "build a ", "scaffold", "initialize project", "init project",
            "generate index.html", "write index.html", "new file", "implement a "
        ]
        return scaffoldPhrases.contains(where: lower.contains)
    }

    static func taskRequiresPDFExport(_ task: String) -> Bool {
        let lower = task.lowercased()
        let readOnly = ["read-only", "read only", "ห้ามแก้", "อย่าแก้", "อ่าน pdf", "สรุป pdf", "extract pdf", "ocr "]
        if readOnly.contains(where: lower.contains) && !lower.contains("export") && !lower.contains("สร้าง pdf") {
            return false
        }
        let pdfPhrases = [
            "export pdf", "export เป็น pdf", "เป็น pdf", "เป็นไฟล์ pdf", "ออกเป็น pdf",
            "สร้าง pdf", "ทำ pdf", "แปลงเป็น pdf", "ออกรายงาน pdf", "save as pdf", "generate pdf", "to pdf"
        ]
        return pdfPhrases.contains(where: lower.contains)
    }

    static func taskRequiresMutation(
        _ task: String,
        workspaceRoot: String? = nil,
        hasMediaAttachments: Bool = false
    ) -> Bool {
        var value = task.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        // Strip [PLAN MODE] boilerplate ("do not edit or modify any files until the user explicitly clicks Approve")
        // so we evaluate the actual user objective rather than the pre-approval safety rule.
        value = value.replacingOccurrences(of: "strictly do not edit or modify any files until the user explicitly clicks approve", with: "")
        value = value.replacingOccurrences(of: "do not edit or modify any files until the user explicitly clicks approve", with: "")
        let readOnly = ["read-only", "read only", "do not modify", "don't modify", "do not edit", "don't edit",
                        "do not change", "don't change", "plan only", "ห้ามแก้", "อย่าแก้", "ไม่ต้องแก้", "ตรวจอย่างเดียว", "วางแผนอย่างเดียว"]
        if readOnly.contains(where: value.contains) { return false }

        // MCP / Skill / Capability / Setup queries must NEVER force workspace source-file mutations
        let mcpOrCapabilityIntent = [
            "เชื่อม ", "เชื่อมต่อ", "ต่อ mcp", "canva mcp", "mcp server", "คุณทำไรได้", "ทำไรได้บ้าง", "ทำอะไรได้บ้าง",
            "connect mcp", "setup mcp", "install mcp", "what can you do", "list skills", "list tools"
        ]
        let explicitCodeTarget = [
            ".swift", ".ts", ".tsx", ".js", ".jsx", ".py", ".rs", ".go", ".html", ".css", ".vue", ".dart",
            "แก้ไฟล์", "สร้างไฟล์", "เขียนโค้ด", "ในโค้ด", "ในโปรเจกต์"
        ]
        if mcpOrCapabilityIntent.contains(where: value.contains) && !explicitCodeTarget.contains(where: value.contains) {
            return false
        }

        if taskRequiresPDFExport(value) {
            return true
        }

        let pureQuestionOrReview = [
            "ทำไม", "เพราะอะไร", "คืออะไร", "อธิบาย", "เล่าให้ฟัง", "วิเคราะห์", "รีวิว", "ช่วยดู", "เป็นไง", "ดีไหม",
            "research", "explain", "why ", "what is", "what does", "how does", "review ", "critique"
        ]
        let explicitAction = [
            "ช่วยแก้", "เริ่มปรับ", "แก้ไข", "แก้ไฟล์", "สร้างไฟล์", "สร้างโปรเจกต์", "สร้างเว็บ", "สร้างแอป",
            "เขียนโค้ด", "เขียนโปรแกรม", "เขียนเอกสาร", "สร้างเอกสาร", "ทำเว็บ", "ทำแอป", "ทำระบบ", "เพิ่มฟีเจอร์",
            "แล้วแก้", "และแก้", "พร้อมแก้", "ให้เสร็จ", "export",
            "implement", "refactor", "fix ", "patch ", "create ", "write ", "build a ", "update ", "add "
        ]
        if pureQuestionOrReview.contains(where: value.contains) && !explicitAction.contains(where: value.contains) {
            return false
        }

        // Multimodal image/design attachment guard: short vague prompts like "ปรับปรุงหน่อย" with an attached screenshot
        // in an empty workspace or without naming any code file/scaffold target are visual critique/MCP tasks, NOT blind file generation!
        if hasMediaAttachments && value.count < 80 && !explicitCodeTarget.contains(where: value.contains) && !taskExplicitlyRequestsNewProjectScaffold(value) {
            if let ws = workspaceRoot, !workspaceHasProjectFiles(ws) {
                return false
            }
            let vagueVisualPrompts = ["ปรับปรุงหน่อย", "ปรับปรุงหน่อน", "ปรับหน่อย", "แก้หน่อย", "ดูหน่อย", "improve this", "improve it", "feedback"]
            if vagueVisualPrompts.contains(where: { value == $0 || value.hasPrefix($0) }) && !workspaceHasProjectFiles(workspaceRoot) {
                return false
            }
        }

        // Empty workspace guard: never force source file edits when the workspace has 0 project files
        // unless the user explicitly asked to create/scaffold a new project, app, webpage, or file.
        if let ws = workspaceRoot, !ws.isEmpty, !workspaceHasProjectFiles(ws) {
            return taskExplicitlyRequestsNewProjectScaffold(value) || explicitCodeTarget.contains(where: value.contains)
        }

        return ["fix", "implement", "add", "create", "edit", "modify", "change", "redesign", "refactor",
                "rewrite", "patch", "remove", "delete", "write", "update", "convert", "transform",
                "แก้", "ทำให้", "เพิ่ม", "สร้าง", "เขียน", "เปลี่ยน", "ออกแบบใหม่", "ลบ", "อัปเดต",
                "ปรับปรุง", "ปรับ", "พัฒนา", "ทำระบบ", "ทำหน้า", "ทำเว็บ", "แปลง"].contains(where: value.contains)
    }

    static func isInternalAgentArtifactPath(_ rawPath: String) -> Bool {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let normalized = trimmed.replacingOccurrences(of: "\\", with: "/")
        let lower = normalized.lowercased()
        if lower.contains("/.microcode/") || lower.hasPrefix(".microcode/") || lower.hasPrefix("./.microcode/") {
            return true
        }
        let fileName = (lower as NSString).lastPathComponent
        if fileName == "task.md" || fileName == "agent.md" {
            // Managed workspace scratchpads (whether referenced relatively or inside state storage)
            // are agent bookkeeping artifacts, not buildable project source mutations.
            return true
        }
        return false
    }

    static func mutates(name: String, arguments: [String: Any]) -> Bool {
        let base = normalize(name)
        if base == "shell" { return shellMutates(arguments["command"] as? String ?? "") }
        if ["file_write", "replace_in_file", "multi_replace_in_file", "patch_file", "apply_patch"].contains(base) {
            let targetPath = (arguments["path"] as? String)
                ?? (arguments["file_path"] as? String)
                ?? (arguments["TargetFile"] as? String)
                ?? (arguments["AbsolutePath"] as? String)
            if let targetPath, isInternalAgentArtifactPath(targetPath) {
                return false
            }
            return true
        }
        return ["export_pdf", "export_docx", "rename_file", "create_directory", "delete_file",
                "cell_create", "cell_update", "cell_delete"].contains(base)
    }

    static func verifies(name: String, arguments: [String: Any]) -> Bool {
        let base = normalize(name)
        if base == "export_pdf" || base == "export_docx" { return true }
        if base == "shell" { return (shellVerifies(arguments["command"] as? String ?? "") || launches(name: name, arguments: arguments)) && !mutates(name: name, arguments: arguments) }
        if base == "device_runtime" {
            return ["build", "test", "run", "diagnostics"].contains((arguments["operation"] as? String ?? "").lowercased())
        }
        return ["get_diagnostics", "lsp_diagnostics", "playground_run", "cell_run", "ardium_run",
                "ardium_compile", "ardium_test", "ardium_diagnose", "visual_regression", "preview_control"].contains(base)
    }

    static func executes(name: String, arguments: [String: Any]) -> Bool {
        let base = normalize(name)
        if base == "shell" {
            let cmd = (arguments["command"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !cmd.isEmpty { return true }
        }
        return verifies(name: name, arguments: arguments) || launches(name: name, arguments: arguments)
    }

    static func launches(name: String, arguments: [String: Any]) -> Bool {
        let base = normalize(name)
        if base == "preview_control" { return true }
        if ["playground_run", "cell_run", "ardium_run"].contains(base) { return true }
        if base == "device_runtime" {
            let op = (arguments["operation"] as? String ?? "").lowercased()
            return ["run", "launch", "open", "start"].contains(op) || op.isEmpty
        }
        guard base == "shell" else { return false }
        let command = (arguments["command"] as? String ?? "").lowercased()
        return ["simctl launch", "devicectl device process launch", "flutter run", "npm run", "npm start",
                "pnpm ", "yarn ", "bun ", "npx vite", "vite", "next ", "nuxt", "svelte", "astro",
                "http.server", "localhost", "127.0.0.1", "lsof -i", "open ", "cargo run", "swift run",
                "dotnet run", "go run", "python", "node ", "deno "].contains(where: command.contains)
    }

    static func shellMutates(_ command: String) -> Bool {
        let value = command.lowercased()
        let markers = ["perl -pi", "perl -i", "sed -i", "apply_patch", "write_text(", "write_bytes(",
                       "shutil.copy", "shutil.move", "os.remove(", "os.rename("]
        if markers.contains(where: value.contains) { return true }
        // Ignore redirections purely to /tmp, /var/tmp, or /dev/null
        let strippedTmpRedirects = value.replacingOccurrences(
            of: #">{1,2}\s*(?:/tmp/[^\s;&|]+|/var/tmp/[^\s;&|]+|/dev/null)"#,
            with: "",
            options: .regularExpression
        )
        return matches(#"(?:^|[;&|]\s*)(?:cp|mv|rm|mkdir|touch|truncate|tee)\s+(?!/tmp/|/var/tmp/)"#, strippedTmpRedirects)
            || matches(#"(?:^|[;&|]\s*)(?:cat|echo|printf)\b[^\n]*[^>]>{1,2}\s*[^&]"#, strippedTmpRedirects)
            || matches(#"open\s*\([^\n]*[,'\"]\s*['\"](?:w|a|x)"#, strippedTmpRedirects)
    }

    static func shellVerifies(_ command: String) -> Bool {
        shellCommands(command).contains { tokens in
            var words = tokens.map { $0.lowercased() }
            if words.first == "env" || words.first == "command" { words.removeFirst() }
            while let first = words.first, matches(#"^[a-z_][a-z0-9_]*="#, first) { words.removeFirst() }
            guard let executable = words.first else { return false }
            let name = (executable as NSString).lastPathComponent
            let args = Array(words.dropFirst())
            if ["cargo", "go", "swift", "dotnet"].contains(name) {
                return args.first.map { ["build", "test", "check", "vet", "run"].contains($0) } ?? false
            }
            if ["npm", "pnpm", "yarn", "bun", "npx"].contains(name) {
                let action = args.first == "run" ? args.dropFirst().first : args.first
                return action.map { ["build", "test", "lint", "typecheck", "check", "dev", "start", "preview", "vite"].contains($0) } ?? false
            }
            if ["flutter", "gradle", "gradlew"].contains(name) {
                return args.contains { ["build", "test", "check", "lint", "analyze", "run"].contains($0) || $0.contains("assemble") }
            }
            if ["python", "python2", "python3"].contains(name) {
                return args.count >= 1
            }
            if ["xcodebuild", "swiftc", "pytest", "tsc", "clang", "clang++", "gcc", "g++", "curl", "lsof"].contains(name) {
                return !args.contains { ["--version", "-version", "--help", "-help", "-list", "-showsdks", "-showbuildsettings"].contains($0) }
            }
            return executable.hasPrefix("./") && matches(#"^(?:build|test|check|verify|run)[^\s]*\.(?:sh|py)$"#, name)
        }
    }

    /// Split actual shell commands while keeping quoted argument text opaque.
    /// For example, `echo "cargo test"` cannot become test evidence.
    private static func shellCommands(_ command: String) -> [[String]] {
        var commands: [[String]] = [], words: [String] = [], word = ""
        var quote: Character?, escaped = false
        func finishWord() { if !word.isEmpty { words.append(word); word = "" } }
        func finishCommand() { finishWord(); if !words.isEmpty { commands.append(words); words = [] } }
        for character in command {
            if escaped { word.append(character); escaped = false; continue }
            if character == "\\", quote != "'" { escaped = true; continue }
            if let activeQuote = quote {
                if character == activeQuote { quote = nil } else { word.append(character) }
                continue
            }
            if character == "'" || character == "\"" { quote = character; continue }
            if character == ";" || character == "&" || character == "|" || character == "\n" { finishCommand(); continue }
            if character.isWhitespace { finishWord() } else { word.append(character) }
        }
        finishCommand()
        return commands
    }

    private static func matches(_ pattern: String, _ value: String) -> Bool {
        value.range(of: pattern, options: .regularExpression) != nil
    }
}
