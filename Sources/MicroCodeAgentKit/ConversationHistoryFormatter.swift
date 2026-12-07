import Foundation

/// Lightweight, Sendable projection of a tool execution result for cross-turn history construction.
public struct HistoryToolResultSnapshot: Sendable, Equatable {
    public let toolName: String
    public let stringParams: [String: String]
    public let success: Bool
    public let output: String
    public let error: String?

    public init(
        toolName: String,
        stringParams: [String: String] = [:],
        success: Bool,
        output: String,
        error: String? = nil
    ) {
        self.toolName = toolName
        self.stringParams = stringParams
        self.success = success
        self.output = output
        self.error = error
    }
}

/// Lightweight, Sendable projection of a file change/diff for cross-turn history construction.
public struct HistoryFileChangeSnapshot: Sendable, Equatable {
    public let filePath: String
    public let additions: Int
    public let deletions: Int
    public let oldContent: String
    public let newContent: String

    public init(
        filePath: String,
        additions: Int,
        deletions: Int,
        oldContent: String,
        newContent: String
    ) {
        self.filePath = filePath
        self.additions = additions
        self.deletions = deletions
        self.oldContent = oldContent
        self.newContent = newContent
    }
}

/// Formats cross-turn assistant tool history with executed file paths, compact diffs, and bounded
/// key outputs so subsequent turns retain full engineering context instead of bare tool names.
public enum ConversationHistoryFormatter {
    private static let commandTools: Set<String> = [
        "shell", "playground_run", "ardium_run", "cell_run", "device_runtime",
        "embedded_compile", "embedded_flash", "get_diagnostics", "slop_check"
    ]

    private static let inspectionSummaryTools: Set<String> = [
        "grep_search", "file_search", "find_symbol", "codebase_search",
        "git_status", "git_diff", "git_log", "list_directory_tree",
        "lsp_diagnostics", "lsp_definition", "lsp_hover"
    ]

    private static let editTools: Set<String> = [
        "file_write", "replace_in_file", "multi_replace_in_file", "patch_file", "apply_patch", "rename_file", "delete_file"
    ]

    public static func formatAssistantToolContext(
        toolResults: [HistoryToolResultSnapshot],
        fileChanges: [HistoryFileChangeSnapshot],
        isRecentTurn: Bool,
        maxTotalChars: Int? = nil
    ) -> String {
        guard !toolResults.isEmpty || !fileChanges.isEmpty else { return "" }
        let budget = maxTotalChars ?? (isRecentTurn ? 4_500 : 1_600)
        var sections: [String] = []

        // 1. Executed tools with concrete targets (paths, line slices, queries, commands)
        let maxListedTools = isRecentTurn ? 16 : 8
        let toolLines = toolResults.prefix(maxListedTools).map { formatToolDescriptor($0) }
        if !toolLines.isEmpty {
            let overflow = toolResults.count > maxListedTools ? "\n  … (+\(toolResults.count - maxListedTools) more tools)" : ""
            sections.append("[Executed Tools:\n  - " + toolLines.joined(separator: "\n  - ") + overflow + "\n]")
        }

        // 2. Compact diffs for modified files (prefer rich fileChanges, fallback to edit tool params)
        var diffBlocks: [String] = []
        var coveredPaths = Set<String>()
        let maxDiffFiles = isRecentTurn ? 6 : 3
        let maxCharsPerDiff = isRecentTurn ? 650 : 280

        for change in fileChanges.prefix(maxDiffFiles) {
            coveredPaths.insert(change.filePath)
            let stats = "+\(change.additions)/-\(change.deletions)"
            let excerpt = buildCompactDiffExcerpt(
                oldContent: change.oldContent,
                newContent: change.newContent,
                maxChars: maxCharsPerDiff
            )
            if excerpt.isEmpty {
                diffBlocks.append("• \(change.filePath) (\(stats))")
            } else {
                diffBlocks.append("• \(change.filePath) (\(stats)):\n\(excerpt)")
            }
        }

        if diffBlocks.count < maxDiffFiles {
            for tr in toolResults where editTools.contains(tr.toolName) && tr.success {
                guard let path = primaryPath(from: tr.stringParams), !coveredPaths.contains(path) else { continue }
                coveredPaths.insert(path)
                let excerpt = buildEditToolFallbackExcerpt(tr, maxChars: maxCharsPerDiff)
                if excerpt.isEmpty {
                    diffBlocks.append("• \(path) (\(tr.toolName))")
                } else {
                    diffBlocks.append("• \(path) (\(tr.toolName)):\n\(excerpt)")
                }
                if diffBlocks.count >= maxDiffFiles { break }
            }
        }

        if !diffBlocks.isEmpty {
            sections.append("[File Changes:\n" + diffBlocks.joined(separator: "\n") + "\n]")
        }

        // 3. Bounded key outputs (failures always; command/search outputs for recent turns)
        var outputBlocks: [String] = []
        let maxOutputEntries = isRecentTurn ? 5 : 2
        let maxCharsPerOutput = isRecentTurn ? 750 : 320

        // Failures first so root causes survive across turns
        for tr in toolResults where !tr.success {
            let raw = (tr.error?.isEmpty == false ? tr.error! : tr.output).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            let target = primaryTargetSnippet(for: tr)
            let bounded = boundHeadTail(raw, maxChars: maxCharsPerOutput)
            outputBlocks.append("\(tr.toolName)\(target) [ERROR]:\n\(bounded)")
            if outputBlocks.count >= maxOutputEntries { break }
        }

        if isRecentTurn && outputBlocks.count < maxOutputEntries {
            for tr in toolResults where tr.success {
                let raw = tr.output.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else { continue }
                if commandTools.contains(tr.toolName) {
                    let target = primaryTargetSnippet(for: tr)
                    let bounded = boundHeadTail(raw, maxChars: maxCharsPerOutput)
                    outputBlocks.append("\(tr.toolName)\(target) [ok]:\n\(bounded)")
                } else if inspectionSummaryTools.contains(tr.toolName) {
                    let target = primaryTargetSnippet(for: tr)
                    let bounded = boundHeadTail(raw, maxChars: min(360, maxCharsPerOutput))
                    outputBlocks.append("\(tr.toolName)\(target) [ok]:\n\(bounded)")
                }
                if outputBlocks.count >= maxOutputEntries { break }
            }
        }

        if !outputBlocks.isEmpty {
            sections.append("[Key Tool Outputs:\n" + outputBlocks.joined(separator: "\n---\n") + "\n]")
        }

        let combined = sections.joined(separator: "\n")
        if combined.count <= budget {
            return combined
        }
        return String(combined.prefix(max(200, budget - 32))) + "\n… [tool context trimmed]"
    }

    public static func formatToolDescriptor(_ tr: HistoryToolResultSnapshot) -> String {
        let status = tr.success ? "ok" : "error"
        let params = tr.stringParams
        switch tr.toolName {
        case "file_read", "multi_file_read":
            if let path = primaryPath(from: params) {
                let start = params["start_line"] ?? params["StartLine"]
                let end = params["end_line"] ?? params["EndLine"]
                let rangeStr: String
                if let s = start, let e = end { rangeStr = " L\(s)-\(e)" }
                else if let s = start { rangeStr = " L\(s)+" }
                else { rangeStr = "" }
                return "\(tr.toolName)(\(path)\(rangeStr), \(status))"
            }
        case "file_write", "replace_in_file", "multi_replace_in_file", "patch_file", "apply_patch", "delete_file":
            if let path = primaryPath(from: params) {
                return "\(tr.toolName)(\(path), \(status))"
            }
        case "rename_file":
            let oldP = params["old_path"] ?? params["path"] ?? ""
            let newP = params["new_path"] ?? ""
            if !oldP.isEmpty || !newP.isEmpty {
                return "rename_file(\(oldP) -> \(newP), \(status))"
            }
        case "shell":
            if let cmd = (params["command"] ?? params["CommandLine"])?.trimmingCharacters(in: .whitespacesAndNewlines),
               !cmd.isEmpty {
                let singleLine = cmd.components(separatedBy: .newlines).first ?? cmd
                let snippet = singleLine.count > 100 ? String(singleLine.prefix(100)) + "…" : singleLine
                return "shell(`\(snippet)`, \(status))"
            }
        case "grep_search", "file_search", "find_symbol", "codebase_search":
            let q = params["query"] ?? params["pattern"] ?? params["symbol"] ?? ""
            let dir = params["directory"] ?? params["path"] ?? ""
            var parts: [String] = []
            if !q.isEmpty { parts.append("\"\(String(q.prefix(60)))\"") }
            if !dir.isEmpty { parts.append("in \(dir)") }
            if !parts.isEmpty {
                return "\(tr.toolName)(\(parts.joined(separator: " ")), \(status))"
            }
        default:
            if let target = primaryPath(from: params) ?? params["action"] ?? params["url"] {
                return "\(tr.toolName)(\(String(target.prefix(80))), \(status))"
            }
        }
        return "\(tr.toolName)(\(status))"
    }

    /// Produces a compact unified-style diff excerpt highlighting changed lines between `oldContent` and `newContent`.
    public static func buildCompactDiffExcerpt(
        oldContent: String,
        newContent: String,
        maxChars: Int = 650
    ) -> String {
        guard oldContent != newContent, maxChars >= 40 else { return "" }
        let oldLines = oldContent.isEmpty ? [] : oldContent.components(separatedBy: "\n")
        let newLines = newContent.isEmpty ? [] : newContent.components(separatedBy: "\n")

        if oldLines.isEmpty {
            let preview = newLines.prefix(12).map { "+ \($0)" }.joined(separator: "\n")
            let suffix = newLines.count > 12 ? "\n  … (+\(newLines.count - 12) lines)" : ""
            return boundSingle(preview + suffix, maxChars: maxChars)
        }
        if newLines.isEmpty {
            let preview = oldLines.prefix(8).map { "- \($0)" }.joined(separator: "\n")
            return boundSingle(preview, maxChars: maxChars)
        }

        // Trim common prefix and suffix to locate the changed span in O(N).
        var prefixLen = 0
        let minCount = min(oldLines.count, newLines.count)
        while prefixLen < minCount && oldLines[prefixLen] == newLines[prefixLen] {
            prefixLen += 1
        }
        var oldEnd = oldLines.count - 1
        var newEnd = newLines.count - 1
        while oldEnd >= prefixLen && newEnd >= prefixLen && oldLines[oldEnd] == newLines[newEnd] {
            oldEnd -= 1
            newEnd -= 1
        }

        var lines: [String] = ["@@ L\(prefixLen + 1) @@"]
        if prefixLen <= oldEnd {
            let removedSlice = oldLines[prefixLen...oldEnd]
            for l in removedSlice.prefix(8) { lines.append("- \(l)") }
            if removedSlice.count > 8 { lines.append("  … (-\(removedSlice.count - 8) removed lines)") }
        }
        if prefixLen <= newEnd {
            let addedSlice = newLines[prefixLen...newEnd]
            for l in addedSlice.prefix(10) { lines.append("+ \(l)") }
            if addedSlice.count > 10 { lines.append("  … (+\(addedSlice.count - 10) added lines)") }
        }
        return boundSingle(lines.joined(separator: "\n"), maxChars: maxChars)
    }

    private static func buildEditToolFallbackExcerpt(_ tr: HistoryToolResultSnapshot, maxChars: Int) -> String {
        if let oldText = tr.stringParams["old_text"], let newText = tr.stringParams["new_text"] {
            return buildCompactDiffExcerpt(oldContent: oldText, newContent: newText, maxChars: maxChars)
        }
        if let patch = tr.stringParams["patch"], !patch.isEmpty {
            return boundSingle(patch, maxChars: maxChars)
        }
        if tr.toolName == "file_write", let content = tr.stringParams["content"], !content.isEmpty {
            return buildCompactDiffExcerpt(oldContent: "", newContent: content, maxChars: maxChars)
        }
        return ""
    }

    private static func primaryPath(from params: [String: String]) -> String? {
        for key in ["path", "file_path", "TargetFile", "AbsolutePath", "directory", "paths"] {
            if let v = params[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
                return v
            }
        }
        return nil
    }

    private static func primaryTargetSnippet(for tr: HistoryToolResultSnapshot) -> String {
        if tr.toolName == "shell",
           let cmd = (tr.stringParams["command"] ?? tr.stringParams["CommandLine"])?.trimmingCharacters(in: .whitespacesAndNewlines),
           !cmd.isEmpty {
            let first = cmd.components(separatedBy: .newlines).first ?? cmd
            return "(`\(String(first.prefix(70)))`)"
        }
        if let path = primaryPath(from: tr.stringParams) {
            return "(\(path))"
        }
        if let q = tr.stringParams["query"] ?? tr.stringParams["pattern"] {
            return "(\"\(String(q.prefix(48)))\")"
        }
        return ""
    }

    private static func boundSingle(_ text: String, maxChars: Int) -> String {
        guard text.count > maxChars else { return text }
        return String(text.prefix(max(20, maxChars - 1))) + "…"
    }

    private static func boundHeadTail(_ text: String, maxChars: Int) -> String {
        guard text.count > maxChars else { return text }
        let headLen = (maxChars * 3) / 5
        let tailLen = max(40, maxChars - headLen - 16)
        return String(text.prefix(headLen)) + "\n…(trimmed)…\n" + String(text.suffix(tailLen))
    }
}
