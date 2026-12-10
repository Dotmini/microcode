import Foundation

/// Explicit aesthetic opt-ins parsed from the user's request so the anti-slop gate
/// enforces strict formal / Human Interface defaults without ever overriding explicit user intent.
public struct UIQualityOptIn: Sendable, Equatable {
    public let allowsPurpleOrNeon: Bool
    public let allowsGlassmorphism: Bool
    public let allowsEmojiIcons: Bool
    public let allowsDecorativeSparkles: Bool

    public init(
        allowsPurpleOrNeon: Bool = false,
        allowsGlassmorphism: Bool = false,
        allowsEmojiIcons: Bool = false,
        allowsDecorativeSparkles: Bool = false
    ) {
        self.allowsPurpleOrNeon = allowsPurpleOrNeon
        self.allowsGlassmorphism = allowsGlassmorphism
        self.allowsEmojiIcons = allowsEmojiIcons
        self.allowsDecorativeSparkles = allowsDecorativeSparkles
    }

    public static func from(userPrompt: String) -> UIQualityOptIn {
        let lower = userPrompt.lowercased()
        let purpleOrNeon = containsAny(lower, [
            "neon", "cyberpunk", "synthwave", "vaporwave", "retrowave",
            "purple gradient", "violet gradient", "gradient text", "glow effect",
            "สีม่วง", "นีออน", "เรืองแสง", "ไซเบอร์พังก์", "ไล่สีม่วง"
        ])
        let glass = containsAny(lower, [
            "glassmorphism", "glassmorphic", "frosted glass", "translucent glass",
            "กระจกฝ้า", "กลาส"
        ])
        let emoji = containsAny(lower, [
            "emoji", "emojis", "playful", "kawaii", "cute", "cartoon", "kids game",
            "อีโมจิ", "น่ารัก", "การ์ตูน"
        ])
        let sparkles = containsAny(lower, [
            "sparkle", "sparkles", "magic wand", "fairy", "เวทมนตร์", "ประกายดาว"
        ])
        return UIQualityOptIn(
            allowsPurpleOrNeon: purpleOrNeon,
            allowsGlassmorphism: glass,
            allowsEmojiIcons: emoji,
            allowsDecorativeSparkles: sparkles
        )
    }

    private static func containsAny(_ text: String, _ needles: [String]) -> Bool {
        for needle in needles where text.contains(needle) {
            return true
        }
        return false
    }
}

public enum UIQualitySeverity: Int, Comparable, Sendable {
    case medium = 1
    case high = 2

    public static func < (lhs: UIQualitySeverity, rhs: UIQualitySeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .medium: return "medium"
        case .high: return "high"
        }
    }
}

public struct UIQualityFinding: Sendable, Equatable {
    public let ruleID: String
    public let severity: UIQualitySeverity
    public let file: String
    public let line: Int
    public let excerpt: String
    public let message: String

    public init(ruleID: String, severity: UIQualitySeverity, file: String, line: Int, excerpt: String, message: String) {
        self.ruleID = ruleID
        self.severity = severity
        self.file = file
        self.line = line
        self.excerpt = excerpt
        self.message = message
    }
}

public struct UIQualityAuditReport: Sendable, Equatable {
    public let scannedFiles: Int
    public let findings: [UIQualityFinding]

    public var highCount: Int { findings.filter { $0.severity == .high }.count }
    public var mediumCount: Int { findings.filter { $0.severity == .medium }.count }

    /// Passes when there are 0 high-severity AI-slop / HI violations and at most 1 medium advisory finding.
    public var passed: Bool {
        highCount == 0 && mediumCount < 2
    }

    /// Concise, actionable remediation prompt injected into the harness `check.ui_slop` intervention.
    public var remediationPrompt: String {
        guard !passed else { return "" }
        var lines: [String] = [
            "[MicroCode Harness — Zero-AI-Slop & Human Interface Quality Gate]",
            "Automated UI/HI audit flagged \(findings.count) issue(s) (\(highCount) high, \(mediumCount) medium) across \(scannedFiles) UI file(s):"
        ]
        for f in findings.prefix(12) {
            let loc = f.line > 0 ? ":\(f.line)" : ""
            lines.append("- [\(f.severity.label.uppercased())] \(f.ruleID) \(f.file)\(loc) — \(f.message)")
            if !f.excerpt.isEmpty {
                lines.append("    \(f.excerpt)")
            }
        }
        if findings.count > 12 {
            lines.append("… \(findings.count - 12) additional finding(s) omitted.")
        }
        lines.append("")
        lines.append("Fix every flagged AI-slop or Human Interface issue surgically in place (keep layout formal, clean, restrained, and native to the platform), re-run verification/preview, and then report the final result.")
        return lines.joined(separator: "\n")
    }
}

/// Deterministic UX / UI / Human Interface (HI) anti-AI-slop auditor and harness design contract.
/// Used both by the agent system prompt and by the automatic `check.ui_slop` pre-finish harness gate.
public enum UIQualityGate {

    /// Compact, cache-friendly UX/UI/HI design contract injected into the stable harness prompt prefix.
    /// Applies to every model, provider, and frontend sub-agent by default.
    public static let designContractPrompt: String = """
    ## UX / UI & Human Interface Engineering Mandate (Zero AI Slop — Strictly Enforced)
    Whenever you design or build a WebApp, desktop app, mobile app, dashboard, form, or document, enforce formal, authoritative Human Interface (Apple HIG / Swiss institutional) craft by default unless the user explicitly asks for a playful or artistic style:
    - Visual Restraint & Formal Palette: Use calm, high-contrast neutral surfaces (paper/canvas `#F6F7F9`–`#FFFFFF` or native semantic colors like `Color(nsColor: .windowBackgroundColor)` / `.controlBackgroundColor`), crisp 1px structural borders (`#D8DEE6` / `.separatorColor`), and ONE restrained domain-appropriate accent (e.g. institutional navy `#1B365D`, clinical teal `#0F4C5C`, executive slate `#1E293B`). Reserve saturated red/amber/green strictly for real status indicators or alerts.
    - Strictly Forbidden AI-Slop Patterns (unless explicitly requested by the user):
      1. NO purple/violet/indigo/pink gradients (`linear-gradient`, `from-purple-*`, `LinearGradient([.purple, .blue])`) and NO gradient text (`background-clip: text`).
      2. NO neon glow `box-shadow` washes and NO decorative frosted-glass card soup (`backdrop-filter: blur(...)` stacked on cards).
      3. NO emojis (`✨`, `🚀`, `🔥`, `💡`, `🎉`, `⚡`, `📊`, etc.) used as UI icons or in headings/buttons/tabs, and NO `sparkles` / `wand.and.stars` / `<Sparkles>` icons — use clean platform icons (SF Symbols / crisp monochrome 1.5px stroke SVGs) or plain typography.
      4. NO lorem ipsum, fake placeholder entities (`Acme Corp`, `John Doe`), or hype buzzwords (`Supercharge`, `Unlock the power`, `Next-Gen AI-Powered`, `Revolutionize`, `Seamless synergy`). Write concrete, domain-authentic copy in the user's language.
      5. NO tracked ALL-CAPS eyebrow labels above every heading, NO `→` appended to every CTA button, and NO identical floating card grids with soft grey drop shadows where a crisp bordered table or split pane communicates better.
    - Typography, Thai Script & Tabular Precision:
      * Use `font-variant-numeric: tabular-nums` (Web) or `.monospacedDigit()` (SwiftUI) for all monetary amounts, IDs, counts, dates, and table columns; right-align numeric columns.
      * For Thai UI, keep `line-height: 1.55–1.65`, `word-break: normal; overflow-wrap: break-word;`, never apply `letter-spacing` or synthetic italics to Thai text, and never clip Thai tone marks with tight fixed heights.
    - Layout, Accessibility & Platform HI Safety:
      * Web CSS: Always declare `[hidden] { display: none !important; }` whenever using `hidden` on flex/grid modals or drawers; use `minmax(0, 1fr)` on CSS grids containing tables so narrow viewports never overflow horizontally; preserve visible `:focus-visible` outlines and honor `prefers-reduced-motion`.
      * Native macOS SwiftUI (SwiftPM): Use `NavigationSplitView` / native controls / semantic system colors, and ALWAYS call `NSApplication.shared.setActivationPolicy(.regular)` and `NSApp.activate(ignoringOtherApps: true)` on launch so the window opens cleanly as a foreground desktop app.
    - Visual Self-QA: After starting a WebApp or native GUI app, open Live Preview (`preview_control`) or capture the live window and inspect it (`screenshot` / `inspect_image` / `console_logs`) to catch and fix any layout, overflow, clipping, or console issues before finishing.
    """

    public static let webUIExtensions: Set<String> = [
        "html", "htm", "css", "scss", "sass", "less", "vue", "svelte", "tsx", "jsx", "astro"
    ]

    public static let nativeUIExtensions: Set<String> = [
        "swift", "dart", "kt", "kts", "xaml", "axaml"
    ]

    public static let scriptUIExtensions: Set<String> = [
        "js", "mjs", "cjs", "ts"
    ]

    /// Determines whether a modified file is a UI source file eligible for the harness UI/HI audit.
    public static func isUIFile(path: String, content: String) -> Bool {
        let lowerPath = path.lowercased()
        // Never lint test fixtures, linters themselves, or documentation quoting banned patterns.
        if lowerPath.contains("/tests/") || lowerPath.contains("/test/")
            || lowerPath.hasSuffix("tests.swift") || lowerPath.hasSuffix("test.swift")
            || lowerPath.contains(".test.") || lowerPath.contains(".spec.")
            || lowerPath.contains("sloplint") || lowerPath.contains("uiqualitygate") {
            return false
        }
        if content.prefix(800).contains("slop:ignore-file") {
            return false
        }
        let ext = (path as NSString).pathExtension.lowercased()
        if webUIExtensions.contains(ext) {
            return true
        }
        if ext == "swift" {
            return content.contains("import SwiftUI")
                || content.contains("import AppKit")
                || content.contains(": View")
                || content.contains(": App")
        }
        if ext == "dart" {
            return content.contains("package:flutter/") || content.contains("StatelessWidget") || content.contains("StatefulWidget")
        }
        if ext == "kt" || ext == "kts" {
            return content.contains("@Composable") || content.contains("androidx.compose")
        }
        if ext == "xaml" || ext == "axaml" {
            return true
        }
        if scriptUIExtensions.contains(ext) {
            let inFrontendDir = lowerPath.contains("/public/")
                || lowerPath.contains("/static/")
                || lowerPath.contains("/components/")
                || lowerPath.contains("/views/")
                || lowerPath.contains("/pages/")
                || lowerPath.contains("/frontend/")
            let rendersMarkup = content.contains("innerHTML")
                || content.contains("document.createElement")
                || content.contains("classList")
                || content.contains("<div")
                || content.contains("<button")
            return inFrontendDir && rendersMarkup
        }
        return false
    }

    // MARK: - Compiled Patterns

    private static func rx(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    private static let emojiPattern = "[\\x{1F300}-\\x{1FAFF}\\x{2600}-\\x{27BF}\\x{2B50}]"
    private static let purpleToken = "(purple|violet|indigo|fuchsia|magenta|#(7c3aed|8b5cf6|6366f1|a855f7|9333ea|667eea|764ba2|6d28d9|4f46e5|c084fc|d946ef|e879f9))"
    private static let neonPartnerToken = "(blue|cyan|sky|pink|rose|purple|violet|indigo|fuchsia|#(3b82f6|06b6d4|ec4899|2563eb|4facfe|00f2fe|f472b6|0ea5e9|8b5cf6|a855f7|9333ea|6366f1|7c3aed))"

    private static let cssPurpleGradientRx = rx(
        "(linear-gradient|radial-gradient|conic-gradient)\\([^\\n]*\(purpleToken)[^\\n]*\(neonPartnerToken)|(linear-gradient|radial-gradient|conic-gradient)\\([^\\n]*\(neonPartnerToken)[^\\n]*\(purpleToken)|bg-gradient-to-[a-z]+[^\\n]*from-\(purpleToken)|from-\(purpleToken)-?\\d*[^\\n]*(via|to)-\(neonPartnerToken)",
        [.caseInsensitive]
    )
    private static let swiftPurpleGradientRx = rx(
        "LinearGradient\\([^\\n]*\\.(purple|indigo|pink|mint)|\\.foregroundStyle\\([^\\n]*LinearGradient",
        []
    )
    private static let gradientTextRx = rx(
        "(background-clip:\\s*text|-webkit-background-clip:\\s*text|\\bbg-clip-text\\b[^\\n]*\\btext-transparent\\b|\\btext-transparent\\b[^\\n]*\\bbg-clip-text\\b)",
        [.caseInsensitive]
    )
    private static let neonGlowShadowRx = rx(
        "(box-shadow:[^;\\n]*rgba\\(\\s*(139,\\s*92,\\s*246|168,\\s*85,\\s*247|147,\\s*51,\\s*234|236,\\s*72,\\s*153|99,\\s*102,\\s*241|124,\\s*58,\\s*237)|\\bshadow-(purple|violet|indigo|fuchsia|pink)-\\d{2,3}\\b|\\.shadow\\(\\s*color:\\s*\\.(purple|pink|indigo))",
        [.caseInsensitive]
    )
    private static let htmlEmojiChromeRx = rx(
        "<(h[1-6]|li|button|a|span|div|label|th|nav|header|p)\\b[^>]*>[^<\\n]{0,40}\(emojiPattern)",
        [.caseInsensitive]
    )
    private static let swiftEmojiChromeRx = rx(
        "\\b(Text|Label|Button|Section|NavigationLink)\\s*\\(\\s*\"[^\"\\n]{0,40}\(emojiPattern)"
    )
    private static let jsEmojiChromeRx = rx(
        "(textContent|innerText|innerHTML)\\s*\\+?=\\s*[\"'`][^\"'`\\n]{0,40}\(emojiPattern)"
    )
    private static let sparkleIconRx = rx(
        "(systemName:\\s*\"(sparkles|sparkles\\.rectangle\\.stack(\\.fill)?|wand\\.and\\.stars(\\.inverse)?)\"|systemImage:\\s*\"(sparkles|sparkles\\.rectangle\\.stack(\\.fill)?|wand\\.and\\.stars(\\.inverse)?)\"|<(Sparkles|Wand2|WandSparkles)\\b)"
    )
    private static let placeholderOrHypeRx = rx(
        "(lorem ipsum|dolor sit amet|\\b(acme (inc|corp|co)\\b|john doe|jane doe|your company name)|\\b(supercharg(e|es|ing) your|unlock(s|ing)? the (power|potential) of|elevate your (workflow|experience|business)|next[- ]gen(eration)? ai[- ]powered|revolutioniz(e|es|ing) your|seamless synergy)\\b)",
        [.caseInsensitive]
    )
    private static let glassSoupRx = rx(
        "(backdrop-filter:\\s*blur\\(\\s*(1[6-9]|[2-9]\\d)px|\\bbackdrop-blur-(lg|xl|2xl|3xl)\\b)"
    )
    private static let trackedCapsEyebrowRx = rx(
        "(text-transform:\\s*uppercase[^;\\n]*letter-spacing:\\s*0?\\.(1\\d|[2-9]\\d*)em|letter-spacing:\\s*0?\\.(1\\d|[2-9]\\d*)em[^;\\n]*text-transform:\\s*uppercase|\\buppercase\\b[^\"'\\n]*\\btracking-(wider|widest)\\b|\\btracking-(wider|widest)\\b[^\"'\\n]*\\buppercase\\b)",
        [.caseInsensitive]
    )
    private static let ctaArrowRx = rx(
        "\\b(Get started|Learn more|Read more|Sign up|Try it (free|now)|Explore now)\\s*(→|->|&rarr;)"
    )
    private static let hiddenDisplayFlexRx = rx(
        "(drawer|modal|dialog|overlay|backdrop|panel|sheet|popover)[^{]*\\{[^}]*display:\\s*(flex|grid)",
        [.caseInsensitive]
    )
    private static let gridBare1frRx = rx(
        "grid-template-columns\\s*:[^;\\n]*\\b1fr\\b",
        [.caseInsensitive]
    )

    // MARK: - Audit Entry Point

    public static func audit(
        files: [(path: String, content: String)],
        userPrompt: String = ""
    ) -> UIQualityAuditReport {
        let optIn = UIQualityOptIn.from(userPrompt: userPrompt)
        let uiFiles = files.filter { isUIFile(path: $0.path, content: $0.content) }
        guard !uiFiles.isEmpty else {
            return UIQualityAuditReport(scannedFiles: 0, findings: [])
        }

        var findings: [UIQualityFinding] = []

        // Project-level context signals across the modified UI files
        let combinedWebHTML = uiFiles
            .filter { ["html", "htm", "jsx", "tsx", "vue", "svelte", "js", "mjs", "ts"].contains(($0.path as NSString).pathExtension.lowercased()) }
            .map(\.content)
            .joined(separator: "\n")
        let combinedWebCSS = uiFiles
            .filter { ["css", "scss", "sass", "less", "html", "htm", "vue", "svelte"].contains(($0.path as NSString).pathExtension.lowercased()) }
            .map(\.content)
            .joined(separator: "\n")
        let hasWebTable = combinedWebHTML.lowercased().contains("<table")
        let usesHTMLHiddenAttr = combinedWebHTML.contains(" hidden") || combinedWebHTML.contains(".hidden =")
        let hasHiddenImportantRule = combinedWebCSS.replacingOccurrences(of: " ", with: "")
            .lowercased()
            .contains("[hidden]{display:none!important")

        for item in uiFiles {
            let ext = (item.path as NSString).pathExtension.lowercased()
            let display = (item.path as NSString).lastPathComponent
            let lines = item.content.components(separatedBy: "\n")

            var glassHitsInFile = 0
            var bare1frLine: Int? = nil

            for (idx, rawLine) in lines.enumerated() {
                let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                if line.count > 2_000 { continue }
                let range = NSRange(line.startIndex..., in: line)
                let excerpt = String(line.trimmingCharacters(in: .whitespaces).prefix(110))

                if !optIn.allowsPurpleOrNeon {
                    if cssPurpleGradientRx.firstMatch(in: line, options: [], range: range) != nil
                        || (ext == "swift" && swiftPurpleGradientRx.firstMatch(in: line, options: [], range: range) != nil) {
                        findings.append(UIQualityFinding(
                            ruleID: "HI-SLOP-01", severity: .high, file: display, line: idx + 1, excerpt: excerpt,
                            message: "Unrequested purple/neon gradient wash; replace with a restrained neutral surface and a single formal domain accent."
                        ))
                    }
                    if gradientTextRx.firstMatch(in: line, options: [], range: range) != nil {
                        findings.append(UIQualityFinding(
                            ruleID: "HI-SLOP-02", severity: .high, file: display, line: idx + 1, excerpt: excerpt,
                            message: "Gradient text is an AI-slop tell; use solid high-contrast typography."
                        ))
                    }
                    if neonGlowShadowRx.firstMatch(in: line, options: [], range: range) != nil {
                        findings.append(UIQualityFinding(
                            ruleID: "HI-SLOP-03", severity: .high, file: display, line: idx + 1, excerpt: excerpt,
                            message: "Neon/purple glow shadow; replace with crisp 1px hairline borders or subtle neutral elevation."
                        ))
                    }
                }

                if !optIn.allowsEmojiIcons {
                    let hasEmojiInChrome = htmlEmojiChromeRx.firstMatch(in: line, options: [], range: range) != nil
                        || (ext == "swift" && swiftEmojiChromeRx.firstMatch(in: line, options: [], range: range) != nil)
                        || (scriptUIExtensions.contains(ext) && jsEmojiChromeRx.firstMatch(in: line, options: [], range: range) != nil)
                    if hasEmojiInChrome {
                        findings.append(UIQualityFinding(
                            ruleID: "HI-SLOP-04", severity: .high, file: display, line: idx + 1, excerpt: excerpt,
                            message: "Decorative emoji in UI chrome; remove emoji and use crisp platform icons or clean typography."
                        ))
                    }
                }

                if !optIn.allowsDecorativeSparkles {
                    if sparkleIconRx.firstMatch(in: line, options: [], range: range) != nil {
                        findings.append(UIQualityFinding(
                            ruleID: "HI-SLOP-05", severity: .high, file: display, line: idx + 1, excerpt: excerpt,
                            message: "AI-slop sparkle/wand icon; replace with a semantic domain or Apple HIG SF Symbol."
                        ))
                    }
                }

                if placeholderOrHypeRx.firstMatch(in: line, options: [], range: range) != nil {
                    findings.append(UIQualityFinding(
                        ruleID: "HI-SLOP-06", severity: .high, file: display, line: idx + 1, excerpt: excerpt,
                        message: "Placeholder or AI hype buzzword copy in UI; replace with concrete, domain-authentic text."
                    ))
                }

                if !optIn.allowsGlassmorphism {
                    if glassSoupRx.firstMatch(in: line, options: [], range: range) != nil {
                        glassHitsInFile += 1
                    }
                }

                if trackedCapsEyebrowRx.firstMatch(in: line, options: [], range: range) != nil {
                    findings.append(UIQualityFinding(
                        ruleID: "HI-SLOP-08", severity: .medium, file: display, line: idx + 1, excerpt: excerpt,
                        message: "Tracked ALL-CAPS eyebrow tell; use clean sentence-case hierarchy."
                    ))
                }

                if ctaArrowRx.firstMatch(in: line, options: [], range: range) != nil {
                    findings.append(UIQualityFinding(
                        ruleID: "HI-SLOP-08", severity: .medium, file: display, line: idx + 1, excerpt: excerpt,
                        message: "Generic CTA button with trailing arrow; use a specific action verb."
                    ))
                }

                if bare1frLine == nil,
                   (ext == "css" || ext == "scss"),
                   gridBare1frRx.firstMatch(in: line, options: [], range: range) != nil,
                   !line.lowercased().contains("minmax(0,") {
                    bare1frLine = idx + 1
                }
            }

            if glassHitsInFile >= 2 {
                findings.append(UIQualityFinding(
                    ruleID: "HI-SLOP-07", severity: .medium, file: display, line: 0,
                    excerpt: "\(glassHitsInFile) heavy backdrop-blur rules",
                    message: "Unprompted frosted-glass card soup; use solid opaque paper/surface backgrounds with 1px hairline borders."
                ))
            }

            // Document-level HI layout & accessibility checks
            if ext == "css" || ext == "scss" || ext == "html" || ext == "vue" || ext == "svelte" {
                let lower = item.content.lowercased()
                if (lower.contains("outline: none") || lower.contains("outline:none") || lower.contains("outline: 0"))
                    && !lower.contains("focus-visible") && !lower.contains(":focus") {
                    findings.append(UIQualityFinding(
                        ruleID: "HI-A11Y-01", severity: .medium, file: display, line: 0,
                        excerpt: "outline removed without focus indicator",
                        message: "Focus outline stripped without a :focus-visible replacement; keep keyboard focus clearly visible."
                    ))
                }

                if usesHTMLHiddenAttr && !hasHiddenImportantRule {
                    let fullRange = NSRange(item.content.startIndex..., in: item.content)
                    if hiddenDisplayFlexRx.firstMatch(in: item.content, options: [], range: fullRange) != nil {
                        findings.append(UIQualityFinding(
                            ruleID: "HI-BUG-01", severity: .high, file: display, line: 0,
                            excerpt: "display: flex/grid on modal/drawer without [hidden]{display:none!important}",
                            message: "CSS `display: flex/grid` overrides the HTML `hidden` attribute and leaves drawers/modals stuck open; add `[hidden] { display: none !important; }`."
                        ))
                    }
                }

                if hasWebTable, let gridLine = bare1frLine, !lower.contains("minmax(0, 1fr)") && !lower.contains("minmax(0,1fr)") {
                    findings.append(UIQualityFinding(
                        ruleID: "HI-GRID-01", severity: .medium, file: display, line: gridLine,
                        excerpt: "grid-template-columns uses bare 1fr alongside <table>",
                        message: "Use `minmax(0, 1fr)` in CSS grids containing tables so narrow viewports do not overflow horizontally."
                    ))
                }
            }

            // SwiftPM macOS SwiftUI App entry-point activation check
            if ext == "swift",
               item.content.contains("@main"),
               item.content.contains(": App"),
               item.content.contains("WindowGroup") || item.content.contains("Window("),
               item.content.contains("import AppKit") || item.content.contains("NSApplication") || item.path.lowercased().contains("/sources/"),
               !item.content.contains("setActivationPolicy") {
                findings.append(UIQualityFinding(
                    ruleID: "HI-BUG-02", severity: .high, file: display, line: 0,
                    excerpt: "@main SwiftUI App without setActivationPolicy(.regular)",
                    message: "SwiftPM macOS executable apps must call `NSApplication.shared.setActivationPolicy(.regular)` and `NSApp.activate(ignoringOtherApps: true)` so the window opens in the foreground."
                ))
            }
        }

        // Cross-file numeric alignment check for web apps that have tables
        if hasWebTable && !combinedWebCSS.isEmpty && !combinedWebCSS.lowercased().contains("tabular-nums") {
            findings.append(UIQualityFinding(
                ruleID: "HI-NUM-01", severity: .medium, file: "styles", line: 0,
                excerpt: "<table> present without font-variant-numeric: tabular-nums",
                message: "Add `font-variant-numeric: tabular-nums` to table cells, KPI numbers, dates, and currency columns for crisp institutional alignment."
            ))
        }

        // Deduplicate identical (ruleID, file, line) pairs and sort high-first
        var seen = Set<String>()
        let unique = findings.filter { f in
            let key = "\(f.ruleID)|\(f.file)|\(f.line)"
            return seen.insert(key).inserted
        }.sorted { lhs, rhs in
            if lhs.severity != rhs.severity { return lhs.severity > rhs.severity }
            if lhs.file != rhs.file { return lhs.file < rhs.file }
            return lhs.line < rhs.line
        }

        return UIQualityAuditReport(scannedFiles: uiFiles.count, findings: unique)
    }
}
