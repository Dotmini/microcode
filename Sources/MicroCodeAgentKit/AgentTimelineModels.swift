import Foundation

/// Chronological segment inside a multi-step assistant turn, preserving interleaved thoughts,
/// interim explanations, tool execution batches, file edits, and the final answer without overwriting prior steps.
public enum AgentTimelineSegment: Codable, Equatable, Hashable, Identifiable, Sendable {
    case thought(id: String, content: String, durationSeconds: Int?)
    case prose(id: String, text: String)
    case toolGroup(id: String, toolCallIds: [String])
    case fileChanges(id: String, filePaths: [String])

    public var id: String {
        switch self {
        case .thought(let id, _, _),
             .prose(let id, _),
             .toolGroup(let id, _),
             .fileChanges(let id, _):
            return id
        }
    }
}

/// Real-time streaming stdout/stderr buffer for an actively executing `shell` tool call.
public struct LiveShellExecution: Identifiable, Equatable, Sendable {
    public let id: String
    public let command: String
    public let cwd: String
    public var outputTail: String
    /// Monotonically increasing total characters appended across the command's lifetime
    /// (keeps SwiftUI scroll tracking working even after `outputTail` hits its rolling cap).
    public var totalOutputChars: Int
    public let startedAt: Date
    public var isRunning: Bool

    public init(
        id: String,
        command: String,
        cwd: String,
        outputTail: String = "",
        totalOutputChars: Int? = nil,
        startedAt: Date = Date(),
        isRunning: Bool = true
    ) {
        self.id = id
        self.command = command
        self.cwd = cwd
        self.outputTail = outputTail
        self.totalOutputChars = totalOutputChars ?? outputTail.count
        self.startedAt = startedAt
        self.isRunning = isRunning
    }

    public mutating func appendOutput(_ chunk: String, maxChars: Int = 8_000) {
        guard !chunk.isEmpty else { return }
        totalOutputChars += chunk.count
        outputTail += chunk
        if outputTail.count > maxChars {
            let trimmed = String(outputTail.suffix(maxChars))
            if let nl = trimmed.firstIndex(of: "\n") {
                outputTail = "…\n" + String(trimmed[trimmed.index(after: nl)...])
            } else {
                outputTail = "…" + trimmed
            }
        }
    }
}

/// Parses an iteration's streamed output into chronological `.thought` and `.prose` timeline segments.
public enum AgentTimelineBuilder {
    private static let thoughtRegex = try? NSRegularExpression(
        pattern: #"<(?:thought|think)>([\s\S]*?)</(?:thought|think)>"#,
        options: []
    )

    /// Splits a single model iteration output into ordered `.thought` and `.prose` segments.
    /// When `stripFencedCodeBlocks` is true (pre-tool interim step), large fenced source dumps are removed
    /// while preserving the model's explanation and thoughts.
    public static func extractSegments(
        fromIterationText rawText: String,
        stripFencedCodeBlocks: Bool,
        thoughtDurationSeconds: Int? = nil,
        idPrefix: String = UUID().uuidString
    ) -> [AgentTimelineSegment] {
        guard !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        var segments: [AgentTimelineSegment] = []
        var cursor = rawText.startIndex
        var seq = 0

        func nextId(_ kind: String) -> String {
            seq += 1
            return "\(idPrefix)-\(kind)-\(seq)"
        }

        func appendProse(_ raw: String) {
            var cleaned = raw
            if stripFencedCodeBlocks {
                cleaned = cleaned
                    .replacingOccurrences(of: #"```[\s\S]*?```"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"```[\s\S]*$"#, with: "", options: .regularExpression)
            }
            cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return }
            segments.append(.prose(id: nextId("prose"), text: cleaned))
        }

        if let regex = thoughtRegex {
            let ns = rawText as NSString
            let matches = regex.matches(in: rawText, range: NSRange(location: 0, length: ns.length))
            for match in matches {
                guard let fullRange = Range(match.range, in: rawText),
                      let bodyRange = Range(match.range(at: 1), in: rawText) else { continue }
                if cursor < fullRange.lowerBound {
                    appendProse(String(rawText[cursor..<fullRange.lowerBound]))
                }
                let thoughtBody = String(rawText[bodyRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !thoughtBody.isEmpty {
                    segments.append(.thought(
                        id: nextId("thought"),
                        content: thoughtBody,
                        durationSeconds: thoughtDurationSeconds
                    ))
                }
                cursor = fullRange.upperBound
            }
        }

        if cursor < rawText.endIndex {
            let trailing = String(rawText[cursor...])
            // Handle unclosed streaming <thought> / <think> tag gracefully
            if let openRange = trailing.range(of: #"<(?:thought|think)>"#, options: .regularExpression) {
                let before = String(trailing[..<openRange.lowerBound])
                appendProse(before)
                let body = String(trailing[openRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty {
                    segments.append(.thought(id: nextId("thought"), content: body, durationSeconds: nil))
                }
            } else {
                appendProse(trailing)
            }
        }

        return segments
    }

    /// Combines already-committed segments from earlier iterations with the currently streaming iteration's text.
    public static func liveTimeline(
        committedSegments: [AgentTimelineSegment],
        activeIterationText: String
    ) -> [AgentTimelineSegment] {
        let liveTail = extractSegments(
            fromIterationText: activeIterationText,
            stripFencedCodeBlocks: false,
            thoughtDurationSeconds: nil,
            idPrefix: "live"
        )
        return committedSegments + liveTail
    }

    /// Ensures a tool call ID is unique within a multi-step turn so providers that recycle IDs (e.g. `"call_0"`)
    /// across iterations never collide or crash timeline lookup tables.
    public static func uniqueToolCallId(_ rawId: String, existingIds: Set<String>) -> String {
        let base = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        let seed = base.isEmpty ? UUID().uuidString : base
        if !existingIds.contains(seed) {
            return seed
        }
        var suffix = 2
        while existingIds.contains("\(seed)#\(suffix)") {
            suffix += 1
        }
        return "\(seed)#\(suffix)"
    }
}
