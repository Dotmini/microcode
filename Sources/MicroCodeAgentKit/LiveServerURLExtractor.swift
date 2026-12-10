//
//  LiveServerURLExtractor.swift
//  MicroCodeAgentKit
//
//  Detects the dev-server URL announced in terminal output (Vite, Next.js, Go, Node,
//  Python http.server, …) so the Live Preview Dock can follow it. Lines that merely
//  *mention* a loopback URL — proxy environment variables (`HTTP_PROXY=http://127.0.0.1:52081`)
//  and connection failures (`curl: (7) Failed to connect to 127.0.0.1 port 4186`) — are ignored,
//  otherwise an agent running `env | grep -i proxy` would hijack the preview to a dead port.
//

import Foundation

public enum LiveServerURLExtractor {
    /// Ports owned by MicroCode itself (local bridge / companion range) and Ollama, never a user dev server.
    static let reservedPorts: ClosedRange<Int> = 8470...8515
    static let ollamaPort = 11434

    private static let ansiRegex = try? NSRegularExpression(pattern: #"\x1B\[[0-9;?]*[A-Za-z]"#)
    private static let proxyVarRegex = try? NSRegularExpression(
        pattern: #"\b(?:all|http|https|ftp|socks|no)_proxy\b"#,
        options: .caseInsensitive
    )
    private static let urlRegex = try? NSRegularExpression(
        pattern: #"https?://(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?\]):(\d{2,5})(/[^\s"'<>)]*)?"#,
        options: .caseInsensitive
    )
    private static let bannerPortRegex = try? NSRegularExpression(
        pattern: #"(?:listening\s+on(?:\s+port)?|server\s+(?:running|started)\s+(?:on|at)(?:\s+port)?|serving\s+http\s+on\s+[^\n]*?\bport|ready\s+on)\s*:?\s*(\d{4,5})\b"#,
        options: .caseInsensitive
    )

    public static func extract(from rawText: String) -> URL? {
        guard !rawText.isEmpty else { return nil }
        let clean = stripANSI(rawText)
        let relevant = clean
            .components(separatedBy: .newlines)
            .filter { !isNoiseLine($0) }
            .joined(separator: "\n")
        guard !relevant.isEmpty else { return nil }

        if let regex = urlRegex {
            let ns = relevant as NSString
            for match in regex.matches(in: relevant, range: NSRange(location: 0, length: ns.length)).reversed() {
                let portStr = ns.substring(with: match.range(at: 1))
                guard let port = Int(portStr), isUserDevPort(port) else { continue }
                let normalized = ns.substring(with: match.range)
                    .replacingOccurrences(of: "0.0.0.0", with: "127.0.0.1")
                    .replacingOccurrences(of: "[::]", with: "127.0.0.1")
                    .replacingOccurrences(of: "[::1]", with: "localhost")
                if let url = URL(string: normalized) {
                    return url
                }
            }
        }

        if let regex = bannerPortRegex {
            let ns = relevant as NSString
            if let m = regex.matches(in: relevant, range: NSRange(location: 0, length: ns.length)).last,
               let port = Int(ns.substring(with: m.range(at: 1))),
               isUserDevPort(port) {
                return URL(string: "http://127.0.0.1:\(port)/")
            }
        }
        return nil
    }

    static func isUserDevPort(_ port: Int) -> Bool {
        (1024...65535).contains(port) && !reservedPorts.contains(port) && port != ollamaPort
    }

    static func isNoiseLine(_ line: String) -> Bool {
        let ns = line as NSString
        if let regex = proxyVarRegex,
           regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) != nil {
            return true
        }
        let lower = line.lowercased()
        if lower.contains("failed to connect") || lower.contains("connection refused") || lower.contains("could not connect") {
            return true
        }
        return lower.trimmingCharacters(in: .whitespaces).hasPrefix("curl:")
    }

    private static func stripANSI(_ text: String) -> String {
        guard let regex = ansiRegex else { return text }
        let ns = text as NSString
        return regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "")
    }
}
