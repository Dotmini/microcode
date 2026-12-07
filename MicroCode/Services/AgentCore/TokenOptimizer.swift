//
//  TokenOptimizer.swift
//  MicroCode
//
//  Advanced Token Optimizer — LLMLingua-inspired context compression
//  Techniques: Extractive summarization, sliding window, stop-word pruning,
//  semantic deduplication, budget-aware truncation.
//  Open-source inspiration: LLMLingua, LongLLMLingua, AutoCompressor
//

import Foundation
import NaturalLanguage

// MARK: - Token Budget Configuration

struct TokenBudget {
    var maxSystemTokens: Int = 64_000
    var maxHistoryTokens: Int = 1_000_000
    var maxContextTokens: Int = 1_500_000
    var maxUserTokens: Int = 250_000
    var totalBudget: Int = 2_500_000
    
    /// Dynamic budget allocation based on task complexity (supporting modern 1M–2M+ context models)
    static func forTask(_ complexity: TaskComplexity) -> TokenBudget {
        switch complexity {
        case .simple:
            return TokenBudget(maxSystemTokens: 32_000, maxHistoryTokens: 250_000, maxContextTokens: 250_000, maxUserTokens: 64_000, totalBudget: 500_000)
        case .moderate:
            return TokenBudget(maxSystemTokens: 64_000, maxHistoryTokens: 500_000, maxContextTokens: 750_000, maxUserTokens: 128_000, totalBudget: 1_200_000)
        case .complex:
            return TokenBudget(maxSystemTokens: 128_000, maxHistoryTokens: 1_200_000, maxContextTokens: 1_800_000, maxUserTokens: 500_000, totalBudget: 2_500_000)
        case .chat:
            return TokenBudget(maxSystemTokens: 16_000, maxHistoryTokens: 150_000, maxContextTokens: 64_000, maxUserTokens: 32_000, totalBudget: 300_000)
        }
    }
    
    enum TaskComplexity {
        case simple, moderate, complex, chat
    }
}

// MARK: - TokenMem Optimization Mode

enum TokenMemMode: String, CaseIterable, Codable, Identifiable {
    case balanced = "Balanced"
    case ultraSave = "Ultra-Save"
    case maxRecall = "Max Recall"
    
    var id: String { rawValue }
    
    var subtitle: String {
        switch self {
        case .balanced:
            return "AST folding, file-read dedup, and cache-aligned 6-turn epochs"
        case .ultraSave:
            return "Aggressive AST skeleton windowing and tight tool output budgets"
        case .maxRecall:
            return "Full file slices with KV-prefix caching and schema deduplication"
        }
    }
    
    var maxUnwindowedFileLines: Int {
        switch self {
        case .ultraSave: return 360
        case .balanced: return 600
        case .maxRecall: return 1400
        }
    }
    
    var iterativeBudgetMultiplier: Double {
        switch self {
        case .ultraSave: return 0.55
        case .balanced: return 1.0
        case .maxRecall: return 1.6
        }
    }
}

// MARK: - Token Usage Stats

struct TokenUsageStats: Codable {
    var inputTokens: Int = 0
    var outputTokens: Int = 0
    var savedTokens: Int = 0
    var compressionRatio: Double = 1.0
    var totalRequests: Int = 0
    var totalCost: Double = 0.0  // Estimated cost in USD
    var cacheHits: Int = 0
    var cacheMisses: Int = 0
    var cachedTokens: Int = 0
    var activeProvider: String = ""
    var activeModel: String = ""
    
    // Per-Layer TokenMem v3 Breakdown
    var savedBySchemaDedup: Int = 0
    var savedByFileReadDedup: Int = 0
    var savedByToolFolding: Int = 0
    var savedByEpochCompaction: Int = 0
    
    var effectiveSavingsPercent: Double {
        let totalSavedAndCached = savedTokens + cachedTokens
        let baseline = max(1, inputTokens + savedTokens)
        return min(99.0, (Double(totalSavedAndCached) / Double(baseline)) * 100.0)
    }
    
    var formattedSavings: String {
        return String(format: "%.0f%% saved", effectiveSavingsPercent)
    }
}

// MARK: - Token Optimizer (TokenMem v3 Engine)

@MainActor
class TokenOptimizer: ObservableObject {
    static let shared = TokenOptimizer()
    
    @Published var stats = TokenUsageStats()
    @Published var isOptimizing = false
    @Published var mode: TokenMemMode = {
        let raw = UserDefaults.standard.string(forKey: "microcode.tokenMemMode") ?? TokenMemMode.balanced.rawValue
        return TokenMemMode(rawValue: raw) ?? .balanced
    }() {
        didSet {
            UserDefaults.standard.set(mode.rawValue, forKey: "microcode.tokenMemMode")
        }
    }
    
    struct FileReadCacheEntry {
        let contentHash: Int
        let lineCount: Int
        let timestamp: Date
        var hitCount: Int
    }
    
    /// Session-scoped file slice deduplication registry (`path#start-end` -> entry)
    private var fileReadRegistry: [String: FileReadCacheEntry] = [:]
    
    // Stop words for light prose pruning (NEVER include negations, modals, or directional prepositions)
    private nonisolated static let stopWords: Set<String> = [
        "the", "a", "an", "been", "being",
        "very", "just", "too", "also", "that", "this", "these", "those"
    ]
    
    // Code-related keywords that should never be pruned
    private let codeKeywords: Set<String> = [
        "function", "class", "struct", "enum", "protocol", "extension", "import",
        "return", "throw", "try", "catch", "async", "await", "var", "let",
        "const", "static", "private", "public", "internal", "override", "init",
        "deinit", "guard", "switch", "case", "default", "break", "continue",
        "while", "for", "if", "else", "nil", "null", "true", "false",
        "self", "super", "type", "error", "file", "path", "url", "data",
        "string", "int", "float", "double", "bool", "array", "dict",
        "func", "fn", "def", "pub", "mod", "use", "impl", "trait",
        "interface", "abstract", "final", "sealed", "open", "package",
        "create", "read", "write", "delete", "update", "list", "search",
        "build", "run", "test", "deploy", "install", "remove", "add",
        "fix", "bug", "feature", "refactor", "optimize", "debug",
        "not", "no", "never", "always", "must", "should", "only"
    ]

    private let statsKey = "microcode.agentUsage.v2"

    private init() {
        if let data = UserDefaults.standard.data(forKey: statsKey),
           let saved = try? JSONDecoder().decode(TokenUsageStats.self, from: data) {
            stats = saved
        }
    }
    
    // MARK: - Estimate Token Count (Unicode / Thai / CJK & Code aware, O(1) UTF-8 byte analysis)
    
    nonisolated func estimateTokens(_ text: String) -> Int {
        Self.estimateTokenCount(text)
    }

    /// Thread-safe token estimate used by the off-main compaction paths.
    nonisolated static func estimateTokenCount(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        let charCount = text.count
        let utf8Count = text.utf8.count
        let hasCode = text.contains("{") || text.contains("func ") || text.contains("def ") || text.contains("fn ")
        let asciiRatio: Double = hasCode ? 3.0 : 4.0
        // Multi-byte scripts (Thai, CJK, etc.) use ~3 UTF-8 bytes per char (2 extra bytes beyond charCount)
        // and consume ~1.05 BPE tokens per character instead of 0.25 tokens per character.
        let extraBytes = max(0, utf8Count - charCount)
        let approxMultiByteChars = min(Double(charCount), Double(extraBytes) / 2.0)
        let approxAsciiChars = max(0.0, Double(charCount) - approxMultiByteChars)
        let estimated = (approxMultiByteChars * 1.05) + (approxAsciiChars / asciiRatio)
        return max(1, Int(ceil(estimated)))
    }

    nonisolated static func estimateTokenCount(_ messages: [(role: String, content: String)]) -> Int {
        messages.reduce(0) { $0 + estimateTokenCount($1.content) }
    }

    nonisolated private static func isToolResultTurn(_ msg: (role: String, content: String)) -> Bool {
        guard msg.role == "user" else { return false }
        if msg.content.contains(AIStructuredTurnCodec.markerKey),
           case .toolResults = AIStructuredTurnCodec.decode(msg.content) {
            return true
        }
        return msg.content.hasPrefix("Tool execution results:")
    }

    nonisolated private static func isAssistantToolCallTurn(_ msg: (role: String, content: String)) -> Bool {
        guard msg.role == "assistant" else { return false }
        if msg.content.contains(AIStructuredTurnCodec.markerKey),
           case .assistantToolCalls(_, let calls, _) = AIStructuredTurnCodec.decode(msg.content) {
            return !calls.isEmpty
        }
        return false
    }

    /// Adjusts a history split index backward so an `assistant (tool_calls)` turn and its paired `user (tool_results)`
    /// turn are never severed across summarization or epoch compaction boundaries.
    nonisolated private static func alignAtomicToolBoundary(
        _ messages: [(role: String, content: String)],
        candidateIndex: Int,
        minIndex: Int = 0
    ) -> Int {
        var idx = max(minIndex, min(candidateIndex, messages.count))
        while idx > minIndex && idx < messages.count {
            if isToolResultTurn(messages[idx]) {
                idx -= 1
                continue
            }
            if isAssistantToolCallTurn(messages[idx - 1]) {
                idx -= 1
                continue
            }
            break
        }
        return idx
    }

    // MARK: - Model-Aware Context Budget

    /// Input context window (tokens) of the selected model. No provider API in the app reports it, so this is a
    /// family table with conservative provider defaults; local servers use the size the server reported.
    static func contextWindowTokens(provider: StreamableAIProvider, model: String) -> Int {
        if provider == .local {
            let lowerId = model.lowercased()
            for server in LocalLLMService.shared.detectedServers {
                if let match = server.models.first(where: { $0.id.lowercased() == lowerId }),
                   let reported = match.contextLength, reported > 0 {
                    return reported
                }
            }
            return 32_768
        }
        return contextWindowTokens(providerID: provider.rawValue, model: model)
    }

    nonisolated static func contextWindowTokens(providerID: String, model: String) -> Int {
        let m = model.lowercased()
        // Explicit long-context variants first ("[1m]", "-1m", "1m-context").
        if m.contains("[1m]") || m.hasSuffix("-1m") || m.contains("1m-context") || m.contains("-1m-") { return 1_000_000 }
        if m.contains("claude") || m.contains("opus") || m.contains("sonnet") || m.contains("haiku") { return 200_000 }
        if m.contains("gemini") { return 1_048_576 }
        if m.contains("gemma") { return 128_000 }
        if m.contains("gpt-4.1") { return 1_047_576 }
        if m.contains("gpt-5") || m.contains("codex") { return 400_000 }
        if m.contains("gpt-4o") || m.contains("gpt-4-turbo") || m.contains("chatgpt-4o") { return 128_000 }
        if m.hasPrefix("o1") || m.hasPrefix("o3") || m.hasPrefix("o4") || m.contains("/o3") || m.contains("/o4") { return 200_000 }
        if m.contains("gpt-3.5") { return 16_385 }
        if m.contains("gpt-4") { return 128_000 }
        if m.contains("minimax") { return 1_000_000 }
        if m.contains("llama-4") || m.contains("llama4") { return 1_000_000 }
        if m.contains("kimi-k2") || m.contains("k2-") { return 256_000 }
        if m.contains("grok-4") { return 256_000 }
        if m.contains("grok") { return 131_072 }
        if m.contains("qwen3-coder") || m.contains("qwen-coder-plus") { return 256_000 }
        if m.contains("codestral") || m.contains("devstral") { return 256_000 }
        if m.contains("deepseek") || m.contains("qwen") || m.contains("glm") || m.contains("kimi") || m.contains("moonshot")
            || m.contains("mistral") || m.contains("llama") || m.contains("sonar") || m.contains("typhoon") {
            return 128_000
        }
        switch providerID.lowercased() {
        case "anthropic", "claude": return 200_000
        case "gemini", "google": return 1_048_576
        case "openai": return 128_000
        case "copilot": return 64_000
        case "cerebras": return 64_000
        case "local": return 32_768
        default: return 128_000
        }
    }

    /// History token budget that keeps the whole request (system + tool schemas + history + reply) at or below
    /// `fraction` of the model's context window, so compaction happens before the provider rejects the request.
    nonisolated static func proactiveHistoryBudget(
        contextWindow: Int,
        systemTokens: Int,
        toolSchemaTokens: Int,
        fraction: Double = 0.70
    ) -> Int {
        let outputReserve = min(16_000, max(2_000, contextWindow / 8))
        let usable = Int(Double(contextWindow) * fraction) - systemTokens - toolSchemaTokens - outputReserve
        return max(6_000, usable)
    }

    /// Approximate token cost of the tool schemas sent with each request.
    nonisolated static func estimateToolSchemaTokens(_ tools: [[String: Any]]) -> Int {
        guard !tools.isEmpty else { return 0 }
        var total = 0
        for tool in tools {
            if let data = try? JSONSerialization.data(withJSONObject: tool, options: []) {
                total += max(40, data.count / 4)
            } else {
                total += 145
            }
        }
        return total
    }
    
    // MARK: - Compress System Prompt
    
    /// Compress system prompt by removing redundant formatting while strictly preserving negative constraints.
    /// When the stable/dynamic boundary is present the stable prefix (core rules + Provider Harness Contract, the
    /// prompt-cache prefix) is never rewritten: only the per-turn context after the boundary is compacted.
    func compressSystemPrompt(_ prompt: String, budget: Int) -> String {
        let tokens = estimateTokens(prompt)
        if tokens <= budget { return prompt }

        func lightlyCompacted(_ text: String) -> String {
            // Strategy 1: Remove markdown formatting overhead without stripping semantic modals (NEVER/ALWAYS/MUST)
            var compacted = text
                .replacingOccurrences(of: "### ", with: "# ")
                .replacingOccurrences(of: "## ", with: "# ")
                .replacingOccurrences(of: "---\n", with: "\n")
            // Strategy 2: Remove only filler politeness phrases that never alter constraints
            for pattern in ["Please ensure that ", "It is important to note that ", "Keep in mind that "] {
                compacted = compacted.replacingOccurrences(of: pattern, with: "")
            }
            return compacted
        }

        // Strategy 3: Head + Tail preservation if still over budget.
        // NEVER slice off the tail blindly: Pinned User Constraints and Strict Editing Scope live at the end
        // of `buildSystemPrompt`.
        if let boundary = prompt.range(of: AISystemPromptLayout.dynamicBoundary) {
            let stablePrefix = String(prompt[..<boundary.lowerBound])
            let stableTokens = estimateTokens(stablePrefix)
            if stableTokens < budget {
                var condensed = lightlyCompacted(String(prompt[boundary.upperBound...]))
                let dynamicTokens = max(1, estimateTokens(condensed))
                if stableTokens + dynamicTokens > budget {
                    let allowedChars = max(400, Int(Double(condensed.count) * Double(budget - stableTokens) / Double(dynamicTokens)))
                    if condensed.count > allowedChars {
                        let headChars = Int(Double(allowedChars) * 0.45)
                        let tailChars = max(300, allowedChars - headChars)
                        condensed = String(condensed.prefix(headChars))
                            + "\n\n... [per-message context condensed to fit budget] ...\n\n"
                            + String(condensed.suffix(tailChars))
                    }
                }
                let result = stablePrefix + AISystemPromptLayout.dynamicBoundary + condensed
                stats.savedTokens += max(0, tokens - estimateTokens(result))
                return result
            }
        }

        var compressed = lightlyCompacted(prompt)
        let compressedTokens = estimateTokens(compressed)
        if compressedTokens > budget {
            let ratio = Double(budget) / Double(max(1, compressedTokens))
            let targetChars = max(1_200, Int(Double(compressed.count) * ratio))
            if compressed.count > targetChars {
                let headChars = Int(Double(targetChars) * 0.55)
                let tailChars = max(400, targetChars - headChars)
                let head = String(compressed.prefix(headChars))
                let tail = String(compressed.suffix(tailChars))
                compressed = head + "\n\n... [middle system context condensed to fit budget] ...\n\n" + tail
            }
        }
        
        stats.savedTokens += max(0, tokens - estimateTokens(compressed))
        return compressed
    }
    
    // MARK: - Compress Conversation History

    /// Result of a pure (thread-safe) history compaction; stats are applied on the main actor afterwards.
    struct HistoryCompaction: Sendable {
        var messages: [(role: String, content: String)]
        var savedTokens: Int
        var didCompactFileReads: Bool
        /// True when the input was returned as-is (no stats to record).
        var isUnchanged: Bool = false
    }
    
    /// Compress conversation history using summarization and deduplication
    func compressHistory(_ messages: [(role: String, content: String)], budget: Int) -> [(role: String, content: String)] {
        applyHistoryCompaction(Self.compactConversationHistory(messages, budget: budget), epoch: false)
    }

    /// Same as `compressHistory`, with the CPU work (token estimation, summarization) off the main actor.
    func compressHistoryOffMain(_ messages: [(role: String, content: String)], budget: Int) async -> [(role: String, content: String)] {
        let compaction = await Task.detached(priority: .userInitiated) {
            TokenOptimizer.compactConversationHistory(messages, budget: budget)
        }.value
        return applyHistoryCompaction(compaction, epoch: false)
    }

    private func applyHistoryCompaction(_ compaction: HistoryCompaction, epoch: Bool) -> [(role: String, content: String)] {
        if compaction.didCompactFileReads {
            fileReadRegistry.removeAll()
        }
        if compaction.savedTokens > 0 {
            stats.savedTokens += compaction.savedTokens
            if epoch {
                stats.savedByEpochCompaction += compaction.savedTokens
            }
        }
        if epoch {
            updateCompressionRatio()
            persistStats()
        }
        return compaction.messages
    }

    nonisolated static func compactConversationHistory(_ messages: [(role: String, content: String)], budget: Int) -> HistoryCompaction {
        guard !messages.isEmpty else { return HistoryCompaction(messages: [], savedTokens: 0, didCompactFileReads: false) }
        
        // Strategy 0: Compact only very old, massive tool dumps (> 40,000 chars) outside the recent window
        var sanitizedMessages: [(role: String, content: String)] = []
        let recentProtectedCount = 6
        var didCompactFileReads = false
        for (idx, msg) in messages.enumerated() {
            if idx < messages.count - recentProtectedCount && msg.content.count > 40_000 {
                if msg.content.contains(AIStructuredTurnCodec.markerKey) {
                    if case .toolResults(let results, _) = AIStructuredTurnCodec.decode(msg.content),
                       results.contains(where: { ($0.name == "file_read" || $0.name == "multi_file_read") && $0.output.count > 6_000 }) {
                        didCompactFileReads = true
                    }
                    let compacted = AIStructuredTurnCodec.compactToolOutputsIfNeeded(msg.content, maxCharsPerOutput: 6_000)
                    sanitizedMessages.append((role: msg.role, content: compacted))
                } else if msg.content.contains("Tool execution results:") {
                    didCompactFileReads = true
                    let head = String(msg.content.prefix(4_000))
                    let tail = String(msg.content.suffix(2_000))
                    let summary = head + "\n\n... [Older bulky tool output compacted] ...\n\n" + tail
                    sanitizedMessages.append((role: msg.role, content: summary))
                } else {
                    sanitizedMessages.append(msg)
                }
            } else {
                sanitizedMessages.append(msg)
            }
        }
        
        let totalTokens = estimateTokenCount(sanitizedMessages)
        let effectiveBudget = budget <= 20_000 ? max(4_000, budget) : max(min(40_000, budget), min(budget, 160_000))
        if totalTokens <= effectiveBudget {
            return HistoryCompaction(messages: sanitizedMessages, savedTokens: 0, didCompactFileReads: didCompactFileReads)
        }
        
        var result: [(role: String, content: String)] = []
        let originalTokens = totalTokens
        
        // Strategy 1: Keep recent messages intact without ever splitting an assistant(tool_call) / user(tool_result) pair
        let candidateSplit = max(0, sanitizedMessages.count - min(8, sanitizedMessages.count))
        let safeSplitIndex = alignAtomicToolBoundary(sanitizedMessages, candidateIndex: candidateSplit, minIndex: 0)
        let toSummarize = Array(sanitizedMessages[0..<safeSplitIndex])
        let recentMessages = Array(sanitizedMessages[safeSplitIndex..<sanitizedMessages.count])
        
        // Summarize older messages while maintaining strict user/assistant turn alternation
        if !toSummarize.isEmpty {
            let summary = summarizeMessages(toSummarize)
            if !summary.isEmpty {
                result.append((role: "user", content: "[Previous conversation summary: \(summary)]"))
                if recentMessages.first?.role == "user" {
                    result.append((role: "assistant", content: "Understood. Continuing with the prior workspace context."))
                }
            }
        }
        
        // Add recent messages with per-message compression only if over budget (preserving structured JSON envelopes)
        let remainingBudget = effectiveBudget - estimateTokenCount(result)
        let perMessageBudget = max(2_000, remainingBudget / max(1, recentMessages.count))
        
        for msg in recentMessages {
            let msgTokens = estimateTokenCount(msg.content)
            if msgTokens > perMessageBudget {
                if msg.content.contains(AIStructuredTurnCodec.markerKey) {
                    if msg.role == "user" {
                        let compacted = AIStructuredTurnCodec.compactToolOutputsIfNeeded(msg.content, maxCharsPerOutput: perMessageBudget * 3)
                        result.append((role: msg.role, content: compacted))
                    } else if msg.role == "assistant",
                              case .assistantToolCalls(let text, let toolCalls, let thinkingBlocks) = AIStructuredTurnCodec.decode(msg.content) {
                        let compressedText = compressTextStatic(text, targetTokens: max(500, perMessageBudget / 2))
                        let reencoded = AIStructuredTurnCodec.encodeAssistantTurn(text: compressedText, toolCalls: toolCalls, thinkingBlocks: thinkingBlocks)
                        result.append((role: "assistant", content: reencoded))
                    } else {
                        result.append(msg)
                    }
                } else {
                    let compressed = compressTextStatic(msg.content, targetTokens: perMessageBudget)
                    result.append((role: msg.role, content: compressed))
                }
            } else {
                result.append(msg)
            }
        }
        
        let finalTokens = estimateTokenCount(result)
        return HistoryCompaction(messages: result, savedTokens: max(0, originalTokens - finalTokens), didCompactFileReads: didCompactFileReads)
    }
    
    // MARK: - Compress File Content
    
    /// Compress file content by extracting relevant sections
    func compressFileContent(_ content: String, query: String? = nil, budget: Int = 150_000) -> String {
        let tokens = estimateTokens(content)
        if tokens <= budget { return content }
        
        let lines = content.components(separatedBy: "\n")
        
        // Strategy 1: If we have a query, extract relevant sections
        if let query = query?.lowercased(), !query.isEmpty {
            let queryWords = Set(query.components(separatedBy: .whitespaces).filter { $0.count > 2 })
            var scored: [(index: Int, score: Double)] = []
            
            for (i, line) in lines.enumerated() {
                let lower = line.lowercased()
                var score: Double = 0
                
                // Keyword relevance
                for word in queryWords {
                    if lower.contains(word) { score += 2.0 }
                }
                
                // Structure relevance (function/class definitions)
                if isStructuralLine(line) { score += 1.5 }
                
                // Proximity boost (nearby lines inherit score)
                scored.append((index: i, score: score))
            }
            
            // Propagate scores to neighboring lines (context window)
            let contextWindow = 3
            var boosted = scored
            for (i, s) in scored.enumerated() {
                if s.score > 0 {
                    for j in max(0, i - contextWindow)...min(lines.count - 1, i + contextWindow) {
                        if i != j { boosted[j].score += s.score * 0.3 }
                    }
                }
            }
            
            // Select top-scoring lines within budget
            let sorted = boosted.sorted { $0.score > $1.score }
            var selectedIndices = Set<Int>()
            var currentTokens = 0
            
            for item in sorted {
                let lineTokens = estimateTokens(lines[item.index])
                if currentTokens + lineTokens > budget { break }
                selectedIndices.insert(item.index)
                currentTokens += lineTokens
            }
            
            // Rebuild in order with ellipsis markers
            var result = ""
            var lastIncluded = -2
            for i in 0..<lines.count {
                if selectedIndices.contains(i) {
                    if i - lastIncluded > 1 { result += "\n... (lines \(lastIncluded + 2)-\(i) omitted) ...\n" }
                    result += lines[i] + "\n"
                    lastIncluded = i
                }
            }
            
            stats.savedTokens += tokens - estimateTokens(result)
            return result
        }
        
        // Strategy 2: No query — smart structural extraction
        var result = ""
        var currentTokens = 0
        
        // Always include first 20 lines (imports, declarations)
        let headerLines = Array(lines.prefix(20))
        for line in headerLines {
            result += line + "\n"
            currentTokens += estimateTokens(line)
        }
        
        // Include structural lines (function/class definitions)
        for (i, line) in lines.enumerated() where i >= 20 {
            if currentTokens >= budget { break }
            if isStructuralLine(line) {
                result += line + "\n"
                currentTokens += estimateTokens(line)
                // Include next 2 lines for context
                for j in 1...2 {
                    if i + j < lines.count {
                        result += lines[i + j] + "\n"
                        currentTokens += estimateTokens(lines[i + j])
                    }
                }
            }
        }
        
        // Add last 10 lines
        if lines.count > 30 {
            result += "\n... (middle section omitted) ...\n"
            for line in lines.suffix(10) {
                result += line + "\n"
            }
        }
        
        stats.savedTokens += tokens - estimateTokens(result)
        return result
    }
    
    // MARK: - Compress Tool Output
    
    /// Compress tool execution output while preserving compiler errors, stack traces, and code context
    func compressToolOutput(_ output: String, toolName: String, budget: Int = 24_000) -> String {
        let compressed = Self.compressToolOutputPure(output, toolName: toolName, budget: budget)
        if compressed.savedTokens > 0 { stats.savedTokens += compressed.savedTokens }
        return compressed.output
    }

    /// Thread-safe tool-output compression; the caller adds `savedTokens` to the stats on the main actor.
    nonisolated static func compressToolOutputPure(_ output: String, toolName: String, budget: Int = 24_000) -> (output: String, savedTokens: Int) {
        let tokens = estimateTokenCount(output)
        if tokens <= budget { return (output, 0) }
        
        switch toolName {
        case "grep_search":
            // Keep unique file matches, up to 15 matches per file
            let lines = output.components(separatedBy: "\n")
            var fileGroups: [String: [String]] = [:]
            var fileOrder: [String] = []
            for line in lines {
                if let colonIdx = line.firstIndex(of: ":") {
                    let file = String(line[..<colonIdx])
                    if fileGroups[file] == nil {
                        fileGroups[file] = []
                        fileOrder.append(file)
                    }
                    if (fileGroups[file]?.count ?? 0) < 15 {
                        fileGroups[file]?.append(line)
                    }
                }
            }
            let compressed = fileOrder.flatMap { fileGroups[$0] ?? [] }.joined(separator: "\n")
            return (compressed + "\n(results compressed: \(lines.count) → \(fileGroups.values.reduce(0) { $0 + $1.count }) lines)", max(0, tokens - estimateTokenCount(compressed)))
            
        case "list_directory_tree":
            // Allow up to 250 lines so full module trees remain visible
            let lines = output.components(separatedBy: "\n")
            let limit = 250
            let limited = Array(lines.prefix(limit))
            let result = limited.joined(separator: "\n") + (lines.count > limit ? "\n... (\(lines.count - limit) more entries)" : "")
            return (result, max(0, tokens - estimateTokenCount(result)))
            
        case "shell":
            // Preserve head, tail, AND any middle compiler/test error & warning lines with surrounding context
            let lines = output.components(separatedBy: "\n")
            if lines.count > 220 {
                let headCount = 50
                let tailCount = 90
                let head = Array(lines.prefix(headCount)).joined(separator: "\n")
                let tail = Array(lines.suffix(tailCount)).joined(separator: "\n")
                
                let middleStart = headCount
                let middleEnd = max(middleStart, lines.count - tailCount)
                var diagnosticIndices = Set<Int>()
                let errorPatterns = ["error:", "error[", "warning:", "failed", "fatal", "panic", "exception", "traceback", "undefined", "cannot find", "❌"]
                if middleStart < middleEnd {
                    for idx in middleStart..<middleEnd {
                        let lower = lines[idx].lowercased()
                        if errorPatterns.contains(where: { lower.contains($0) }) {
                            for ctx in max(middleStart, idx - 2)...min(middleEnd - 1, idx + 3) {
                                diagnosticIndices.insert(ctx)
                            }
                        }
                    }
                }
                
                var middleDiagnostics = ""
                if !diagnosticIndices.isEmpty {
                    let sortedIndices = diagnosticIndices.sorted().prefix(120)
                    let extracted = sortedIndices.map { "L\($0 + 1): \(lines[$0])" }.joined(separator: "\n")
                    middleDiagnostics = "\n\n--- [Extracted Diagnostics from lines \(middleStart + 1)-\(middleEnd)] ---\n\(extracted)\n"
                }
                
                let omittedCount = max(0, (middleEnd - middleStart) - diagnosticIndices.count)
                let result = head + middleDiagnostics + "\n\n... (\(omittedCount) non-diagnostic lines omitted) ...\n\n" + tail
                return (result, max(0, tokens - estimateTokenCount(result)))
            }
            let maxChars = max(16_000, budget * 4)
            return (output.count > maxChars ? String(output.prefix(maxChars)) : output, 0)
            
        default:
            // Generic truncation with generous head + tail strategy
            let maxChars = max(16_000, budget * 4)
            if output.count > maxChars {
                let headChars = (maxChars * 2) / 3
                let tailChars = maxChars / 3
                let result = String(output.prefix(headChars)) + "\n\n... (truncated \(output.count - maxChars) chars) ...\n\n" + String(output.suffix(tailChars))
                return (result, max(0, tokens - estimateTokenCount(result)))
            }
            return (output, 0)
        }
    }
    
    // MARK: - Detect Task Complexity
    
    func detectComplexity(_ message: String, hasToolCalls: Bool = false) -> TokenBudget.TaskComplexity {
        if hasToolCalls { return .moderate }
        let lower = message.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        
        let engineeringSignals = [
            "code", "file", "project", "build", "fix", "create", "bug", "error", "crash", "test",
            "api", "mcp", "harness", "agent", "tool", "ui", "ux", "css", "html", "swift", "rust",
            "python", "sql", "database", "deploy", "server", "preview", "cell", "button", "admin",
            "แก้", "สร้าง", "รัน", "บั๊ก", "พัง", "เพี้ยน", "ค้าง", "ปุ่ม", "หน้า", "ระบบ", "เว็บ",
            "แอป", "โค้ด", "ไฟล์", "เชื่อม", "จ่ายเงิน", "เพิ่ม", "ลบ", "ปรับ", "เช็ค", "ตรวจ",
            "วิจัย", "research", "ทำเลย", "ดีพลอย", "บัง"
        ]
        let hasEngineeringSignal = engineeringSignals.contains(where: { lower.contains($0) })
        
        // Only classify short greetings/chit-chat as `.chat` — NEVER classify bug reports ("ทำไมไม่ได้", "พังตรงไหน") as `.chat`!
        let pureGreetingIndicators = [
            "สวัสดี", "hello", "hi", "hey", "how are you", "what's up", "ขอบคุณ", "thanks", "thank you",
            "เล่าเรื่องตลก", "tell me a joke", "คุยเล่น"
        ]
        if lower.count < 80 && !hasEngineeringSignal && pureGreetingIndicators.contains(where: { lower.contains($0) }) {
            return .chat
        }
        
        // Code-related complexity detection
        let complexIndicators = [
            "refactor", "migrate", "redesign", "architecture", "full stack",
            "multiple files", "entire project", "database", "authentication",
            "deploy", "ci/cd", "pipeline", "production", "ระดับprod", "prod",
            "ทำ project", "สร้างโปรเจค", "ยกเครื่อง", "วิจัย", "research",
            "build the", "create a new", "implement", "integrate"
        ]
        let simpleIndicators = [
            "fix this typo", "one line", "typo", "rename variable", "small change"
        ]
        
        if complexIndicators.contains(where: { lower.contains($0) }) { return .complex }
        if simpleIndicators.contains(where: { lower.contains($0) }) { return .simple }
        
        return .moderate
    }
    
    // MARK: - Private Helpers
    
    nonisolated private static func summarizeMessages(_ messages: [(role: String, content: String)]) -> String {
        // Extractive summarization: decode structured tool turns cleanly instead of summarizing raw JSON
        var summaryParts: [String] = []
        
        for msg in messages {
            if msg.content.contains(AIStructuredTurnCodec.markerKey),
               let decoded = AIStructuredTurnCodec.decode(msg.content) {
                switch decoded {
                case .assistantToolCalls(let text, let toolCalls, _):
                    let toolNames = toolCalls.map(\.name).joined(separator: ", ")
                    let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let shortNote = note.isEmpty ? "" : " (\(String(note.prefix(140))))"
                    if !toolNames.isEmpty {
                        summaryParts.append("AI tools [\(toolNames)]\(shortNote)")
                    } else if !shortNote.isEmpty {
                        summaryParts.append("AI:\(shortNote)")
                    }
                case .toolResults(let results, _):
                    let outcomes = results.prefix(4).map { r in
                        "\(r.name): \(r.success ? "ok" : "err")"
                    }.joined(separator: ", ")
                    if !outcomes.isEmpty {
                        summaryParts.append("Results [\(outcomes)]")
                    }
                }
                continue
            }

            let sentences = msg.content.components(separatedBy: CharacterSet(charactersIn: ".!?\n"))
                .filter { $0.trimmingCharacters(in: .whitespaces).count > 10 }
            
            // Score sentences by keyword density
            let scored = sentences.map { sentence -> (String, Double) in
                let words = sentence.lowercased().components(separatedBy: .whitespaces)
                let importantWords = words.filter { !stopWords.contains($0) && $0.count > 2 }
                let score = Double(importantWords.count) / max(1, Double(words.count))
                return (sentence.trimmingCharacters(in: .whitespaces), score)
            }.sorted { $0.1 > $1.1 }
            
            // Take top 1-2 sentences per message
            let topSentences = scored.prefix(2).map { $0.0 }
            if !topSentences.isEmpty {
                let role = msg.role == "user" ? "User" : "AI"
                summaryParts.append("\(role): \(topSentences.joined(separator: ". "))")
            }
        }
        
        let joined = summaryParts.joined(separator: " | ")
        return joined.count > 6_000 ? String(joined.suffix(6_000)) : joined
    }
    
    func compressText(_ text: String, targetTokens: Int) -> String {
        Self.compressTextStatic(text, targetTokens: targetTokens)
    }

    nonisolated static func compressTextStatic(_ text: String, targetTokens: Int) -> String {
        let currentTokens = estimateTokenCount(text)
        if currentTokens <= targetTokens { return text }
        
        // Preserve head and tail cleanly without mangling grammar via aggressive word deletion
        let ratio = Double(targetTokens) / Double(max(1, currentTokens))
        let targetChars = max(500, Int(Double(text.count) * ratio))
        if text.count > targetChars {
            let headChars = (targetChars * 2) / 3
            let tailChars = targetChars / 3
            return String(text.prefix(headChars)) + "\n... (compressed) ...\n" + String(text.suffix(tailChars))
        }
        return text
    }
    
    nonisolated private func isStructuralLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let patterns = [
            "func ", "fn ", "def ", "function ", "async func ",
            "class ", "struct ", "enum ", "protocol ", "trait ",
            "extension ", "impl ", "interface ",
            "pub fn ", "pub struct ", "pub enum ",
            "private func ", "public func ", "internal func ",
            "override func ", "static func ",
            "// MARK:", "/// ", "# "
        ]
        return patterns.contains(where: { trimmed.hasPrefix($0) })
    }
    
    // MARK: - Reset Stats & Session Deduplication Registry
    
    func resetStats() {
        stats = TokenUsageStats()
        fileReadRegistry.removeAll()
        persistStats()
    }
    
    /// Called at the start of each new user prompt turn so intra-loop re-reads of unchanged files are deduplicated
    func beginTurnLoop() {
        fileReadRegistry.removeAll()
    }
    
    /// Invalidates cached file-read fingerprints whenever a file is modified on disk
    func invalidateFileRead(path: String) {
        let stdPath = (path as NSString).standardizingPath
        fileReadRegistry = fileReadRegistry.filter { !$0.key.hasPrefix(stdPath + "#") }
    }
    
    /// Checks if the exact file slice was already read in the current agent loop with identical content hash.
    /// Returns a compact reference stub if unchanged, saving thousands of redundant tokens.
    func checkDuplicateFileRead(
        path: String,
        startLine: Int?,
        endLine: Int?,
        contentHash: Int,
        lineCount: Int,
        fullTokenEstimate: Int
    ) -> String? {
        guard mode != .maxRecall, fullTokenEstimate > 120 else { return nil }
        let stdPath = (path as NSString).standardizingPath
        let sliceKey = "\(stdPath)#\(startLine ?? 1)-\(endLine ?? lineCount)"
        
        if var existing = fileReadRegistry[sliceKey], existing.contentHash == contentHash {
            existing.hitCount += 1
            fileReadRegistry[sliceKey] = existing
            let stub = "[TokenMem File Cache Hit: \((stdPath as NSString).lastPathComponent) (lines \(startLine ?? 1)-\(endLine ?? lineCount), \(lineCount) total lines) is unchanged since earlier read in this run. Refer to the file content already in context above.]"
            let saved = max(0, fullTokenEstimate - estimateTokens(stub))
            stats.savedTokens += saved
            stats.savedByFileReadDedup += saved
            updateCompressionRatio()
            persistStats()
            return stub
        }
        
        fileReadRegistry[sliceKey] = FileReadCacheEntry(
            contentHash: contentHash,
            lineCount: lineCount,
            timestamp: Date(),
            hitCount: 0
        )
        return nil
    }
    
    /// Records token savings from AST skeleton windowing or tool output folding
    func recordToolFoldingSavings(savedTokens: Int) {
        guard savedTokens > 0 else { return }
        stats.savedTokens += savedTokens
        stats.savedByToolFolding += savedTokens
        updateCompressionRatio()
        persistStats()
    }
    
    /// Records token savings from deduplicating MCP schemas and adaptive ToolScope pruning
    func recordSchemaOptimization(totalSchemasCount: Int, activeSchemasCount: Int) {
        let prunedCount = max(0, totalSchemasCount - activeSchemasCount)
        guard prunedCount > 0 else { return }
        // Each tool schema averages ~145 tokens across JSON schema declarations
        let saved = prunedCount * 145
        stats.savedTokens += saved
        stats.savedBySchemaDedup += saved
        updateCompressionRatio()
        persistStats()
    }

    func recordUsage(provider: String, model: String, inputTokens: Int, outputTokens: Int, costOverride: Double? = nil) {
        stats.inputTokens += max(0, inputTokens)
        stats.outputTokens += max(0, outputTokens)
        stats.totalRequests += 1
        stats.totalCost += costOverride ?? estimateCost(inputTokens: inputTokens, outputTokens: outputTokens, model: model)
        updateCompressionRatio()
        stats.activeProvider = provider
        stats.activeModel = model
        persistStats()
    }

    func recordContextCache(hit: Bool, tokens: Int) {
        if hit && tokens > 0 {
            stats.cacheHits += 1
            stats.cachedTokens += max(0, tokens)
        } else {
            stats.cacheMisses += 1
        }
        updateCompressionRatio()
        persistStats()
    }
    
    private func updateCompressionRatio() {
        let totalSavedAndCached = stats.savedTokens + stats.cachedTokens
        let baseline = max(1, stats.inputTokens + stats.savedTokens)
        stats.compressionRatio = min(0.99, Double(totalSavedAndCached) / Double(baseline))
    }

    private func persistStats() {
        guard let data = try? JSONEncoder().encode(stats) else { return }
        UserDefaults.standard.set(data, forKey: statsKey)
    }
    
    // MARK: - Cache-Aligned Epoch Context Compaction for Agent Loops
    
    /// Compresses tool history dynamically during long-running multi-turn loops.
    /// Uses Cache-Aligned Epoch Compaction (quantized in blocks of 6 messages) so earlier
    /// compacted messages stay 100% byte-identical across consecutive turns, preserving
    /// provider KV-prefix caches (Anthropic, OpenAI, Gemini, DeepSeek).
    func compressIterativeToolHistory(
        _ history: [(role: String, content: String)],
        budget: Int = 120_000,
        pinnedObjective: String? = nil
    ) -> [(role: String, content: String)] {
        let compaction = Self.compactIterativeHistory(
            history,
            budget: budget,
            pinnedObjective: pinnedObjective,
            iterativeMultiplier: mode.iterativeBudgetMultiplier
        )
        return compaction.isUnchanged ? compaction.messages : applyHistoryCompaction(compaction, epoch: true)
    }

    /// Same as `compressIterativeToolHistory`, with token estimation and compaction off the main actor.
    func compressIterativeToolHistoryOffMain(
        _ history: [(role: String, content: String)],
        budget: Int = 120_000,
        pinnedObjective: String? = nil
    ) async -> [(role: String, content: String)] {
        let multiplier = mode.iterativeBudgetMultiplier
        let compaction = await Task.detached(priority: .userInitiated) {
            TokenOptimizer.compactIterativeHistory(history, budget: budget, pinnedObjective: pinnedObjective, iterativeMultiplier: multiplier)
        }.value
        return compaction.isUnchanged ? compaction.messages : applyHistoryCompaction(compaction, epoch: true)
    }

    nonisolated static func compactIterativeHistory(
        _ history: [(role: String, content: String)],
        budget: Int,
        pinnedObjective: String?,
        iterativeMultiplier: Double
    ) -> HistoryCompaction {
        let unchanged = HistoryCompaction(messages: history, savedTokens: 0, didCompactFileReads: false, isUnchanged: true)
        let isTightLocalBudget = budget <= 20_000
        if !isTightLocalBudget && history.count <= 8 { return unchanged }
        if history.count <= 2 { return unchanged }
        
        let scaledBudget = isTightLocalBudget
            ? max(4_500, budget)
            : Int(Double(budget) * iterativeMultiplier)
        let effectiveBudget = isTightLocalBudget
            ? scaledBudget
            : max(min(40_000, budget), min(scaledBudget, 200_000))
        let totalTokens = history.reduce(0) { $0 + estimateTokenCount($1.content) }
        if totalTokens <= effectiveBudget { return unchanged }

        // Fast compaction path for tight Local LLM KV windows (4K–12K ctx) when <= 8 turns already exceed budget
        if isTightLocalBudget && history.count <= 6 {
            var compactLocal: [(role: String, content: String)] = []
            for (idx, item) in history.enumerated() {
                if idx == 0 {
                    compactLocal.append(item)
                } else if item.content.contains(AIStructuredTurnCodec.markerKey), item.role == "user" {
                    let compacted = AIStructuredTurnCodec.compactToolOutputsIfNeeded(item.content, maxCharsPerOutput: 2_600)
                    compactLocal.append((role: "user", content: compacted))
                } else if item.role == "user" && item.content.count > 9_000 {
                    let head = String(item.content.prefix(5_500))
                    let tail = String(item.content.suffix(1_800))
                    compactLocal.append((role: "user", content: head + "\n... [Condensed for Local LLM context window] ...\n" + tail))
                } else {
                    compactLocal.append(item)
                }
            }
            return HistoryCompaction(messages: compactLocal, savedTokens: 0, didCompactFileReads: false)
        }
        
        var optimized: [(role: String, content: String)] = []
        
        // 1. Keep the first user prompt intact (the primary goal)
        if let first = history.first {
            optimized.append(first)
        }
        
        // 2. Cache-Aligned Epoch Tail: Quantize the uncompacted recent tail in blocks of 6 messages
        // while locking atomic assistant(tool_call)/user(tool_result) boundaries.
        let remainingCount = history.count - 1
        let epochAlignedRecentCount = min(remainingCount, 6 + (remainingCount % 6))
        let candidateTailStart = max(1, history.count - epochAlignedRecentCount)
        let safeTailStart = alignAtomicToolBoundary(history, candidateIndex: candidateTailStart, minIndex: 1)
        let middleTurns = history[1..<safeTailStart]
        let recentTurns = history[safeTailStart..<history.count]
        
        // 3. Compact older middle turns deterministically while keeping file headers, errors, and code excerpts.
        // CRITICAL: If any `file_read` / `multi_file_read` output in `middleTurns` is truncated here, evict
        // `fileReadRegistry` so a subsequent `file_read` re-fetches full verbatim lines instead of returning
        // a cache-hit stub pointing to already-compacted context!
        var didCompactEarlierFileReads = false
        for item in middleTurns {
            if item.content.contains(AIStructuredTurnCodec.markerKey) {
                if item.role == "user" {
                    if case .toolResults(let results, _) = AIStructuredTurnCodec.decode(item.content),
                       results.contains(where: { ($0.name == "file_read" || $0.name == "multi_file_read") && $0.output.count > 3_500 }) {
                        didCompactEarlierFileReads = true
                    }
                    let compacted = AIStructuredTurnCodec.compactToolOutputsIfNeeded(item.content, maxCharsPerOutput: 3_500)
                    optimized.append((role: "user", content: compacted))
                } else if item.role == "assistant",
                          case .assistantToolCalls(let text, let toolCalls, let thinkingBlocks) = AIStructuredTurnCodec.decode(item.content),
                          text.count > 1_500 {
                    let trimmedText = String(text.prefix(1_500)) + "... [earlier response compacted]"
                    let reencoded = AIStructuredTurnCodec.encodeAssistantTurn(text: trimmedText, toolCalls: toolCalls, thinkingBlocks: thinkingBlocks)
                    optimized.append((role: "assistant", content: reencoded))
                } else {
                    optimized.append(item)
                }
            } else if item.role == "user" && item.content.contains("Tool execution results:") {
                if item.content.count > 4_000 {
                    didCompactEarlierFileReads = true
                    let head = String(item.content.prefix(2_500))
                    let tail = String(item.content.suffix(1_000))
                    let summaryContent = head + "\n... [Earlier tool output compacted] ...\n" + tail
                    optimized.append((role: "user", content: summaryContent))
                } else {
                    optimized.append(item)
                }
            } else if item.role == "assistant" {
                if item.content.count > 1_500 {
                    let trimmed = item.content.prefix(1_500)
                    optimized.append((role: "assistant", content: String(trimmed) + "... [earlier response compacted]"))
                } else {
                    optimized.append(item)
                }
            } else {
                optimized.append(item)
            }
        }
        
        // 4. Append recent turns with 100% verbatim fidelity
        for recent in recentTurns {
            optimized.append(recent)
        }

        // 5. Deep-Run Overflow Guard (for unlimited autonomous runs with 50-300+ tool turns):
        // If compacted history still exceeds effectiveBudget, fold the oldest middle-turn pairs atomically
        // into a synthetic checkpoint turn while strictly preserving role alternation and recent tool pairs.
        let compactedTokens = optimized.reduce(0) { $0 + estimateTokenCount($1.content) }
        if compactedTokens > effectiveBudget {
            let protectedTailCount = max(recentTurns.count, min(12, optimized.count - 1))
            let maxFoldLimit = max(1, optimized.count - protectedTailCount)
            if maxFoldLimit > 2 {
                let foldEnd = alignAtomicToolBoundary(optimized, candidateIndex: maxFoldLimit, minIndex: 1)
                if foldEnd > 1 {
                    didCompactEarlierFileReads = true
                    let foldedSlice = Array(optimized[1..<foldEnd])
                    let foldedSummary = summarizeMessages(foldedSlice)
                    var rebuilt: [(role: String, content: String)] = [optimized[0]]
                    // history[0] is the OLDEST message of the conversation, not the task at hand. When the current
                    // request falls inside the folded span, carry it forward verbatim so the goal is never lost.
                    var objectiveNote = ""
                    if let objective = pinnedObjective?.trimmingCharacters(in: .whitespacesAndNewlines), !objective.isEmpty,
                       foldedSlice.contains(where: { $0.content.contains(String(objective.prefix(200))) }) {
                        objectiveNote = "\nCurrent objective (verbatim): " + String(objective.prefix(4_000))
                    }
                    let checkpointMsg = "[Earlier autonomous execution checkpoint (\(foldedSlice.count / 2) tool steps folded): \(foldedSummary)\(objectiveNote)]"
                    if foldEnd < optimized.count && optimized[foldEnd].role == "assistant" {
                        rebuilt.append((role: "assistant", content: checkpointMsg))
                        rebuilt.append((role: "user", content: "Continue executing from the checkpoint above without repeating completed steps."))
                    } else {
                        rebuilt.append((role: "assistant", content: checkpointMsg))
                    }
                    rebuilt.append(contentsOf: optimized[foldEnd..<optimized.count])
                    optimized = rebuilt
                }
            }
        }
        
        let finalTokens = optimized.reduce(0) { $0 + estimateTokenCount($1.content) }
        return HistoryCompaction(
            messages: optimized,
            savedTokens: max(0, totalTokens - finalTokens),
            didCompactFileReads: didCompactEarlierFileReads
        )
    }

    nonisolated func estimateCost(inputTokens: Int, outputTokens: Int, model: String) -> Double {
        // Approximate pricing per 1M tokens (input/output)
        let pricing: (input: Double, output: Double) = {
            switch model {
            case _ where model.contains("gpt-4o"):
                return (2.50, 10.0)
            case _ where model.contains("gpt-4o-mini"):
                return (0.15, 0.60)
            case _ where model.contains("claude-3-7-sonnet") || model.contains("claude-3-5-sonnet"):
                return (3.0, 15.0)
            case _ where model.contains("claude-3-5-haiku"):
                return (0.80, 4.00)
            case _ where model.contains("gemini-2.5-pro") || model.contains("gemini-1.5-pro") || model.contains("gemini-2.0-pro"):
                return (1.25, 5.0)
            case _ where model.contains("gemini"):
                return (0.10, 0.40)
            case _ where model.contains("deepseek-r1") || model.contains("deepseek-reasoner"):
                return (0.55, 2.19)
            case _ where model.contains("deepseek"):
                return (0.14, 0.28)
            case _ where model.contains("qwen"):
                return (0.80, 3.20)
            default:
                return (0.50, 2.00) // Realistic default
            }
        }()
        
        return (Double(inputTokens) / 1_000_000 * pricing.input) +
               (Double(outputTokens) / 1_000_000 * pricing.output)
    }
}
