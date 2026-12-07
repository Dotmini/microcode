import Foundation

/// Deterministic line-numbered formatter for `FileReadTool` outputs so models always receive
/// accurate 1-based line numbers regardless of file length (including files <= 600 lines).
public enum FileReadLineFormatter {
    public static func formatWholeFile(
        content: String,
        fileName: String,
        maxChars: Int = 2_000_000
    ) -> String {
        if content.isEmpty {
            return "[File: \(fileName) | Empty file (0 lines)]"
        }

        let lines = content.components(separatedBy: "\n")
        let totalLines = lines.count
        let header = "[File: \(fileName) | Lines 1-\(totalLines) of \(totalLines)]\n\n"

        var output = header
        output.reserveCapacity(min(maxChars + 128, content.count + totalLines * 6 + header.count))

        for (idx, line) in lines.enumerated() {
            let prefix = "\(idx + 1): "
            let segment = idx == 0 ? (prefix + line) : ("\n" + prefix + line)
            if output.count + segment.count > maxChars {
                let remaining = max(0, maxChars - output.count)
                if remaining > 0 {
                    output += String(segment.prefix(remaining))
                }
                output += "\n\n... (file truncated at \(maxChars) chars, total: \(content.count) chars, \(totalLines) lines)"
                return output
            }
            output += segment
        }
        return output
    }
}
