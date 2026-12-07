import Foundation

/// Input turn fed into `/compact` structured summarization.
public struct CompactionMessageInput: Sendable, Equatable {
    public let role: String
    public let content: String
    public let toolContext: String

    public init(role: String, content: String, toolContext: String = "") {
        self.role = role
        self.content = content
        self.toolContext = toolContext
    }
}

/// Structured result of compacting a conversation.
public struct CompactionOutcome: Sendable, Equatable {
    public let summaryMarkdown: String
    public let usedLLM: Bool
    public let compactedMessageCount: Int
    public let keptMessageCount: Int
    public let estimatedTokensBefore: Int
    public let estimatedTokensAfter: Int

    public init(
        summaryMarkdown: String,
        usedLLM: Bool,
        compactedMessageCount: Int,
        keptMessageCount: Int,
        estimatedTokensBefore: Int,
        estimatedTokensAfter: Int
    ) {
        self.summaryMarkdown = summaryMarkdown
        self.usedLLM = usedLLM
        self.compactedMessageCount = compactedMessageCount
        self.keptMessageCount = keptMessageCount
        self.estimatedTokensBefore = estimatedTokensBefore
        self.estimatedTokensAfter = estimatedTokensAfter
    }
}

/// Builds LLM-structured `/compact` prompts and provides a deterministic 5-section safe fallback
/// preserving goal, architectural decisions, modified/inspected files, test status, and next steps.
public enum ConversationCompactionEngine {
    public static let summaryHeaderMarker = "Compacted Conversation Summary"

    public static func buildCompactionSystemPrompt() -> String {
        """
        You are compacting an active software engineering conversation into a dense, lossless working memory handoff so the coding agent can continue seamlessly without losing technical state.

        Output ONLY clean Markdown with these exact five sections:
        ## Goal & User Constraints
        ## Architecture & Key Decisions
        ## Modified & Inspected Files
        ## Build & Test Status
        ## Open Issues & Next Steps

        Rules:
        - Preserve exact file paths, symbol names, CLI commands, compiler errors, and test outcomes.
        - Never fabricate files, edits, or test results that did not appear in the transcript.
        - Keep each section crisp and factual (bullet points, no filler prose).
        - If a section has no concrete items yet, state "None yet." concisely.
        """
    }

    public static func buildCompactionUserPrompt(
        messages: [CompactionMessageInput],
        focus: String = "",
        maxTranscriptChars: Int = 48_000
    ) -> String {
        var transcript = ""
        transcript.reserveCapacity(min(maxTranscriptChars, 16_000))

        for (idx, msg) in messages.enumerated() {
            let roleLabel = msg.role.lowercased() == "user" ? "USER" : "ASSISTANT"
            var block = "### Turn \(idx + 1) [\(roleLabel)]\n"
            if !msg.toolContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                block += msg.toolContext + "\n"
            }
            let body = msg.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty {
                let cappedBody = body.count > 3_200
                    ? String(body.prefix(2_100)) + "\n…[trimmed]…\n" + String(body.suffix(900))
                    : body
                block += cappedBody + "\n"
            }
            block += "\n"

            if transcript.count + block.count > maxTranscriptChars {
                let remaining = max(0, maxTranscriptChars - transcript.count)
                if remaining > 120 {
                    transcript += String(block.prefix(remaining)) + "\n…[earlier turns truncated]\n"
                }
                break
            }
            transcript += block
        }

        let trimmedFocus = focus.trimmingCharacters(in: .whitespacesAndNewlines)
        let focusInstruction = trimmedFocus.isEmpty
            ? ""
            : "\nAdditional user focus to prioritize in the summary: \(trimmedFocus)\n"

        return """
        Summarize the following \(messages.count) conversation message(s) into the 5 required handoff sections.\(focusInstruction)

        <conversation_transcript>
        \(transcript)
        </conversation_transcript>
        """
    }

    /// Validates that an LLM compaction reply is usable (not empty, not an error banner or canned refusal).
    public static func isValidLLMSummary(_ raw: String) -> Bool {
        let trimmed = stripThoughtTags(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 60 else { return false }
        let lower = trimmed.lowercased()
        let badPrefixes = [
            "error:", "api error", "sorry, i could not respond",
            "i cannot fulfill", "⚠️ execution error", "rate limit"
        ]
        if badPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return false
        }
        return true
    }

    public static func stripThoughtTags(_ text: String) -> String {
        var cleaned = text
        if cleaned.contains("<thought>") || cleaned.contains("<think>") {
            cleaned = cleaned.replacingOccurrences(
                of: "<(?:thought|think)>[\\s\\S]*?</(?:thought|think)>",
                with: "",
                options: .regularExpression
            )
            cleaned = cleaned.replacingOccurrences(
                of: "<(?:thought|think)>[\\s\\S]*$",
                with: "",
                options: .regularExpression
            )
        }
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Deterministic offline fallback that produces the same 5 structured handoff sections when
    /// an LLM call fails, times out, or is unavailable.
    public static func buildStructuredExtractiveFallback(
        messages: [CompactionMessageInput],
        focus: String = ""
    ) -> String {
        let userTurns = messages.filter { $0.role.lowercased() == "user" }
        let assistantTurns = messages.filter { $0.role.lowercased() != "user" }

        // 1. Goal & User Constraints
        var goals: [String] = []
        if let firstGoal = userTurns.first?.content.trimmingCharacters(in: .whitespacesAndNewlines), !firstGoal.isEmpty {
            goals.append("- Primary request: \(compactLine(firstGoal, maxChars: 240))")
        }
        for followUp in userTurns.dropFirst().suffix(3) {
            let clean = followUp.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                goals.append("- Follow-up: \(compactLine(clean, maxChars: 200))")
            }
        }
        let trimmedFocus = focus.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedFocus.isEmpty {
            goals.append("- Requested compaction focus: \(trimmedFocus)")
        }
        if goals.isEmpty { goals.append("- None recorded.") }

        // 2. Architecture & Key Decisions
        var decisions: [String] = []
        for turn in assistantTurns.suffix(6) {
            let clean = stripThoughtTags(turn.content)
            for rawLine in clean.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.count >= 18 && line.count <= 220 &&
                    (line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("1.") || line.lowercased().contains("decid") || line.lowercased().contains("implement") || line.lowercased().contains("refactor")) {
                    let normalized = line.hasPrefix("- ") ? line : "- \(line.trimmingCharacters(in: CharacterSet(charactersIn: "*- ")))"
                    if !decisions.contains(normalized) {
                        decisions.append(normalized)
                    }
                    if decisions.count >= 6 { break }
                }
            }
            if decisions.count >= 6 { break }
        }
        if decisions.isEmpty, let lastAssistant = assistantTurns.last {
            let clean = stripThoughtTags(lastAssistant.content)
            if !clean.isEmpty {
                decisions.append("- Latest summary: \(compactLine(clean, maxChars: 260))")
            }
        }
        if decisions.isEmpty { decisions.append("- None recorded.") }

        // 3. Modified & Inspected Files (extract file paths from tool contexts and prose)
        let fileRegex = try? NSRegularExpression(
            pattern: #"(?:[A-Za-z0-9_.\-]+/)+[A-Za-z0-9_.\-]+\.[A-Za-z0-9]{1,8}"#,
            options: []
        )
        var seenFiles: [String] = []
        var seenSet = Set<String>()
        for msg in messages {
            let corpus = msg.toolContext + "\n" + msg.content
            if let regex = fileRegex {
                let ns = corpus as NSString
                for match in regex.matches(in: corpus, range: NSRange(location: 0, length: ns.length)) {
                    let path = ns.substring(with: match.range)
                    if !path.hasPrefix("http") && seenSet.insert(path).inserted {
                        seenFiles.append(path)
                        if seenFiles.count >= 20 { break }
                    }
                }
            }
            if seenFiles.count >= 20 { break }
        }
        let filesSection = seenFiles.isEmpty
            ? "- None recorded."
            : seenFiles.map { "- `\($0)`" }.joined(separator: "\n")

        // 4. Build & Test Status
        var testLines: [String] = []
        for msg in assistantTurns {
            let combined = msg.toolContext + "\n" + msg.content
            for rawLine in combined.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                let lower = line.lowercased()
                if lower.contains("shell(") || lower.contains("[error]") || lower.contains("error:")
                    || lower.contains("passed") || lower.contains("failed") || lower.contains("swift test")
                    || lower.contains("cargo test") || lower.contains("swift build") {
                    let bullet = "- \(compactLine(line, maxChars: 180))"
                    if !testLines.contains(bullet) {
                        testLines.append(bullet)
                    }
                    if testLines.count >= 8 { break }
                }
            }
        }
        let testsSection = testLines.isEmpty ? "- No build/test runs recorded." : testLines.joined(separator: "\n")

        // 5. Open Issues & Next Steps
        var nextSteps: [String] = []
        if let lastErrorLine = testLines.last(where: { $0.lowercased().contains("error") || $0.lowercased().contains("fail") }) {
            nextSteps.append("- Resolve remaining failure: \(lastErrorLine.dropFirst(2))")
        }
        if let latestUser = userTurns.last?.content.trimmingCharacters(in: .whitespacesAndNewlines), !latestUser.isEmpty {
            nextSteps.append("- Continue addressing latest user request: \(compactLine(latestUser, maxChars: 200))")
        }
        if nextSteps.isEmpty { nextSteps.append("- Continue with user's next instruction.") }

        return """
        ## Goal & User Constraints
        \(goals.joined(separator: "\n"))

        ## Architecture & Key Decisions
        \(decisions.joined(separator: "\n"))

        ## Modified & Inspected Files
        \(filesSection)

        ## Build & Test Status
        \(testsSection)

        ## Open Issues & Next Steps
        \(nextSteps.joined(separator: "\n"))
        """
    }

    public static func formatCompactedMessage(
        summaryBody: String,
        usedLLM: Bool,
        modelLabel: String?,
        compactedCount: Int,
        keptCount: Int,
        tokensBefore: Int,
        tokensAfter: Int
    ) -> String {
        let modeNote: String
        if usedLLM {
            let m = (modelLabel?.isEmpty == false) ? " via `\(modelLabel!)`" : ""
            modeNote = "LLM-structured summary\(m)"
        } else {
            modeNote = "deterministic structured fallback"
        }
        let saved = max(0, tokensBefore - tokensAfter)
        return """
        🗜️ **\(summaryHeaderMarker)** (\(modeNote) · compacted \(compactedCount) older message\(compactedCount == 1 ? "" : "s"), kept \(keptCount) recent · ~\(tokensBefore) → ~\(tokensAfter) tokens, saved ~\(saved))

        \(stripThoughtTags(summaryBody))
        """
    }

    private static func compactLine(_ text: String, maxChars: Int) -> String {
        let collapsed = text
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard collapsed.count > maxChars else { return collapsed }
        return String(collapsed.prefix(max(16, maxChars - 1))) + "…"
    }
}
