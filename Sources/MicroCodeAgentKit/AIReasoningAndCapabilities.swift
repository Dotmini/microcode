import Foundation

/// User-selectable reasoning depth across flagship providers (Anthropic, Gemini, OpenAI/Codex).
public enum AIReasoningEffort: String, Codable, CaseIterable, Identifiable, Sendable {
    case low = "low"
    case medium = "medium"
    case high = "high"
    case max = "max"

    public static let userDefaultsKey = "microcode.aiReasoningEffort"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .max: return "Max"
        }
    }

    public var shortLabel: String { displayName }

    public var iconName: String {
        switch self {
        case .low: return "bolt"
        case .medium: return "brain"
        case .high: return "brain.head.profile"
        case .max: return "gauge.with.needle.fill"
        }
    }

    public var subtitle: String {
        switch self {
        case .low: return "Fast responses with a light reasoning budget"
        case .medium: return "Balanced reasoning depth for everyday engineering"
        case .high: return "Deep reasoning for complex debugging and architecture"
        case .max: return "Maximum thinking budget for the hardest tasks"
        }
    }

    public static var current: AIReasoningEffort {
        if let raw = UserDefaults.standard.string(forKey: userDefaultsKey),
           let effort = AIReasoningEffort(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            return effort
        }
        return .medium
    }

    public static func save(_ effort: AIReasoningEffort, defaults: UserDefaults = .standard) {
        defaults.set(effort.rawValue, forKey: userDefaultsKey)
    }

    /// Extracts an explicit effort tier suffix embedded in a model identifier
    /// (e.g. `claude-opus-5-5-high` -> `.high`, `gemini-4-argon-low` -> `.low`, `gemini-4-argon-extra` -> `.max`).
    public static func inferred(fromModelID modelID: String) -> AIReasoningEffort? {
        let lower = modelID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return nil }
        if lower.hasSuffix("-xhigh") || lower.hasSuffix("-extra-high") || lower.hasSuffix("-extra") || lower.hasSuffix("-max") {
            return .max
        }
        if lower.hasSuffix("-high") {
            return .high
        }
        if lower.hasSuffix("-medium") || lower.hasSuffix("-med") {
            return .medium
        }
        if lower.hasSuffix("-low") || lower.hasSuffix("-minimal") {
            return .low
        }
        return nil
    }

    /// Reconciles the user's selected reasoning effort with an explicitly tiered model slug so the UI pill
    /// never disagrees with the model variant being dispatched.
    /// Preserves `.max` when the highest available slug uses `-high` (e.g. `claude-opus-5-5-high`).
    public func reconciled(withModelID modelID: String) -> AIReasoningEffort {
        guard let embedded = AIReasoningEffort.inferred(fromModelID: modelID) else {
            return self
        }
        if self == .max && embedded == .high {
            return .max
        }
        return embedded
    }

    /// Anthropic extended thinking `budget_tokens`. Always >= 1024 and strictly < `maxTokens` when `maxTokens > 1024`.
    public func anthropicBudgetTokens(maxTokens: Int) -> Int {
        guard maxTokens > 1_024 else { return 0 }
        let desired: Int
        switch self {
        case .low: desired = 2_048
        case .medium: desired = 8_192
        case .high: desired = 20_480
        case .max: desired = 32_768
        }
        let headroom = maxTokens > 8_192 ? 4_096 : Swift.max(1_024, maxTokens / 3)
        let ceiling = Swift.min(maxTokens - 1, Swift.max(1_024, maxTokens - headroom))
        return Swift.max(1_024, Swift.min(desired, ceiling))
    }

    /// Gemini 2.5 `thinkingBudget` token count.
    public func geminiThinkingBudget(for model: String) -> Int {
        let lower = model.lowercased()
        let isFlashLite = lower.contains("flash-lite")
        switch self {
        case .low: return isFlashLite ? 1_024 : 2_048
        case .medium: return isFlashLite ? 4_096 : 8_192
        case .high: return isFlashLite ? 8_192 : 16_384
        case .max: return isFlashLite ? 16_384 : 24_576
        }
    }

    /// Gemini 3+ `thinkingLevel` value.
    public var geminiThinkingLevel: String {
        switch self {
        case .low: return "low"
        case .medium: return "medium"
        case .high, .max: return "high"
        }
    }

    /// OpenAI / Codex `reasoning_effort` value.
    public var openAIReasoningEffort: String {
        switch self {
        case .low: return "low"
        case .medium: return "medium"
        case .high, .max: return "high"
        }
    }

    /// Model-aware OpenAI / Codex `reasoning_effort` value.
    /// Uses `"xhigh"` for `.max` on Codex / GPT-5.2+ / GPT-5.6 / GPT-6 models that natively support it,
    /// and clamps `.max` to `"high"` on earlier o-series / GPT-5.0 / GPT-5.1 models.
    public func openAIReasoningEffort(for model: String) -> String {
        guard self == .max else { return openAIReasoningEffort }
        let lower = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let supportsXHigh = lower.contains("codex")
            || lower.contains("gpt-5.2") || lower.contains("gpt-5-2")
            || lower.contains("gpt-5.3") || lower.contains("gpt-5-3")
            || lower.contains("gpt-5.4") || lower.contains("gpt-5-4")
            || lower.contains("gpt-5.5") || lower.contains("gpt-5-5")
            || lower.contains("gpt-5.6") || lower.contains("gpt-5-6")
            || lower.contains("gpt-6")
            || lower.contains("gpt-reserve")
        return supportsXHigh ? "xhigh" : "high"
    }

    /// CodeAssist / Jetski tier suffix (`"low"`, `"medium"`, or `"high"`).
    public var codeAssistTierSuffix: String {
        switch self {
        case .low: return "low"
        case .medium: return "medium"
        case .high, .max: return "high"
        }
    }

    /// Claude Code CLI `--effort <level>` / `CLAUDE_CODE_EFFORT_LEVEL` value (`low`, `medium`, `high`, `max`).
    public var claudeCLIEffort: String {
        switch self {
        case .low: return "low"
        case .medium: return "medium"
        case .high: return "high"
        case .max: return "max"
        }
    }

    /// Claude Code CLI `--effort` for a specific model. Returns `nil` for Haiku models, which reject `--effort`.
    public func claudeCLIEffort(for model: String) -> String? {
        let lower = model.lowercased()
        if lower.contains("haiku") {
            return nil
        }
        return claudeCLIEffort
    }

    /// Anthropic Messages API `output_config.effort` value for Claude 4.5 / 4.6 / 4.7 / 4.8 / 5.x models (nil on Haiku or older models).
    /// `"max"` is enabled on Opus 4.6+ / 5.x and clamped to `"high"` on Sonnet / 4.5 to prevent HTTP 400 rejections.
    public func anthropicOutputEffort(for model: String) -> String? {
        let lower = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lower.contains("haiku") else { return nil }
        guard lower.contains("claude") || lower == "opus" || lower == "sonnet" else { return nil }
        let supportsEffort = lower.contains("-4-5") || lower.contains("-4.5")
            || lower.contains("-4-6") || lower.contains("-4.6")
            || lower.contains("-4-7") || lower.contains("-4.7")
            || lower.contains("-4-8") || lower.contains("-4.8")
            || lower.contains("opus-5") || lower.contains("sonnet-5")
            || lower.contains("claude-5")
            || lower == "opus" || lower == "sonnet"
        guard supportsEffort else { return nil }
        if self == .max {
            let supportsMax = (lower == "opus")
                || (lower.contains("opus")
                    && (lower.contains("-4-6") || lower.contains("-4.6")
                        || lower.contains("-4-7") || lower.contains("-4.7")
                        || lower.contains("-4-8") || lower.contains("-4.8")
                        || lower.contains("opus-5") || lower.contains("claude-5")))
            return supportsMax ? "max" : "high"
        }
        return claudeCLIEffort
    }
}

/// Signed thinking block returned by Anthropic extended thinking, preserved verbatim across tool turns.
public struct AIThinkingBlock: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case thinking = "thinking"
        case redactedThinking = "redacted_thinking"
    }

    public let kind: Kind
    public let thinking: String?
    public let signature: String?
    public let data: String?

    public init(kind: Kind, thinking: String? = nil, signature: String? = nil, data: String? = nil) {
        self.kind = kind
        self.thinking = thinking
        self.signature = signature
        self.data = data
    }

    public static func thinking(_ text: String, signature: String) -> AIThinkingBlock {
        AIThinkingBlock(kind: .thinking, thinking: text, signature: signature, data: nil)
    }

    public static func redacted(data: String) -> AIThinkingBlock {
        AIThinkingBlock(kind: .redactedThinking, thinking: nil, signature: nil, data: data)
    }

    /// Encodes into the exact Anthropic Messages API assistant content block format.
    public func toAnthropicBlock() -> [String: Any]? {
        switch kind {
        case .thinking:
            guard let sig = signature, !sig.isEmpty else { return nil }
            return [
                "type": "thinking",
                "thinking": thinking ?? "",
                "signature": sig
            ]
        case .redactedThinking:
            guard let payload = data, !payload.isEmpty else { return nil }
            return [
                "type": "redacted_thinking",
                "data": payload
            ]
        }
    }

    public func toJSONObject() -> [String: Any] {
        var dict: [String: Any] = ["type": kind.rawValue]
        if let thinking { dict["thinking"] = thinking }
        if let signature { dict["signature"] = signature }
        if let data { dict["data"] = data }
        return dict
    }

    public static func fromJSONObject(_ dict: [String: Any]) -> AIThinkingBlock? {
        guard let rawType = dict["type"] as? String,
              let kind = Kind(rawValue: rawType) else { return nil }
        switch kind {
        case .thinking:
            guard let sig = dict["signature"] as? String, !sig.isEmpty else { return nil }
            return .thinking(dict["thinking"] as? String ?? "", signature: sig)
        case .redactedThinking:
            guard let data = dict["data"] as? String, !data.isEmpty else { return nil }
            return .redacted(data: data)
        }
    }
}

/// Authoritative model capability table (output token budgets, thinking protocols, coding temperatures).
public enum AIModelCapabilities {
    /// Low-variance coding temperature used by default for non-reasoning / temperature-capable models.
    public static let defaultCodingTemperature: Double = 0.2
    public static let defaultLocalCodingTemperature: Double = 0.25

    /// Sanitizes an arbitrary tool name (e.g. MCP tool identifiers containing dots, slashes, colons, spaces, or >128 chars)
    /// into a provider-safe identifier strictly matching `^[a-zA-Z0-9_-]{1,128}$`.
    public static func sanitizeToolName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "tool" }
        var out = String()
        out.reserveCapacity(Swift.min(trimmed.utf8.count, 128))
        for scalar in trimmed.unicodeScalars {
            if out.count >= 128 { break }
            let v = scalar.value
            let isAllowed = (v >= 0x41 && v <= 0x5A) // A-Z
                || (v >= 0x61 && v <= 0x7A)          // a-z
                || (v >= 0x30 && v <= 0x39)          // 0-9
                || v == 0x5F                         // _
                || v == 0x2D                         // -
            out.append(isAllowed ? Character(scalar) : "_")
        }
        return out.isEmpty ? "tool" : out
    }

    public static func maxOutputTokens(for model: String) -> Int {
        let lower = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

        // Google Gemini family
        if lower.contains("gemini") {
            if lower.contains("gemini-1.5") || lower.contains("gemini-2.0") || lower.contains("gemini-1.0") {
                return 8_192
            }
            return 65_536
        }

        // Anthropic Claude family
        if lower.contains("claude") {
            // Claude Opus 4 / 4.1 cap at 32,000 output tokens on direct Anthropic API
            if lower.contains("claude-opus-4-1") || lower.contains("claude-opus-4.1")
                || lower == "claude-opus-4" || lower.contains("claude-opus-4-2025") {
                return 32_000
            }
            // Frontier Claude 3.7 / 4 / 4.5 / 4.6 / 4.7 / 4.8 / 5 / 5.5
            if lower.contains("claude-opus-4-5") || lower.contains("claude-opus-4.5")
                || lower.contains("claude-opus-4-6") || lower.contains("claude-opus-4.6")
                || lower.contains("claude-opus-4-7") || lower.contains("claude-opus-4.7")
                || lower.contains("claude-opus-4-8") || lower.contains("claude-opus-4.8")
                || lower.contains("claude-opus-5")
                || lower.contains("claude-sonnet-4") || lower.contains("claude-sonnet-5")
                || lower.contains("claude-haiku-4-5") || lower.contains("claude-haiku-4.5")
                || lower.contains("claude-haiku-5")
                || lower.contains("claude-fable-5")
                || lower.contains("claude-4") || lower.contains("claude-5")
                || lower.contains("claude-3-7") || lower.contains("claude-3.7") {
                return 64_000
            }
            if lower.contains("claude-3-opus") {
                return 4_096
            }
            if lower.contains("claude-3-5") || lower.contains("claude-3.5") || lower.contains("claude-3-") {
                return 8_192
            }
            return 32_000
        }

        // OpenAI reasoning & frontier models (o1/o3/o4, GPT-5*, GPT-6*, Codex)
        if isOpenAIReasoningModel(lower) {
            return 65_536
        }
        if lower.contains("gpt-4.1") {
            return 32_768
        }
        if lower.contains("gpt-4o") || lower.contains("gpt-4") {
            return 16_384
        }

        // DeepSeek / Grok / Qwen / Typhoon
        if lower.contains("deepseek-reasoner") || lower.contains("deepseek-r1") || lower.contains("deepseek-v4") {
            return 64_000
        }
        if lower.contains("deepseek") {
            return 16_384
        }
        if lower.contains("grok-3") || lower.contains("grok-4") {
            return 32_768
        }
        if lower.contains("qwen3") || lower.contains("qwq") {
            return 32_768
        }
        if lower.contains("typhoon") {
            return 8_192
        }
        return 16_384
    }

    /// True for OpenAI models that use `max_completion_tokens` + `reasoning_effort` (and reject `max_tokens` / custom `temperature`).
    public static func isOpenAIReasoningModel(_ model: String) -> Bool {
        let lower = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lower.isEmpty else { return false }
        if lower.contains("gpt-5-chat") { return false }
        if lower.hasPrefix("o1") || lower.hasPrefix("o3") || lower.hasPrefix("o4")
            || lower.contains("/o1") || lower.contains("/o3") || lower.contains("/o4") {
            return true
        }
        if lower.contains("gpt-5") || lower.contains("gpt-6") || lower.contains("codex") {
            return true
        }
        return false
    }

    /// True for Anthropic models that accept native `thinking: { type: "enabled", budget_tokens: N }`.
    public static func supportsAnthropicThinking(_ model: String) -> Bool {
        let lower = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard lower.contains("claude") else { return false }
        if lower.contains("claude-3-5") || lower.contains("claude-3.5")
            || lower.contains("claude-3-opus") || lower.contains("claude-3-sonnet")
            || lower.contains("claude-3-haiku") || lower.contains("claude-2") {
            return false
        }
        return lower.contains("claude-3-7") || lower.contains("claude-3.7")
            || lower.contains("claude-sonnet-4") || lower.contains("claude-opus-4")
            || lower.contains("claude-haiku-4-5") || lower.contains("claude-haiku-4.5")
            || lower.contains("claude-4") || lower.contains("claude-5")
            || lower.contains("claude-sonnet-5") || lower.contains("claude-opus-5")
            || lower.contains("claude-haiku-5") || lower.contains("claude-fable-5")
    }

    /// True for Anthropic Claude 4/5 models that support interleaved thinking between tool calls on the direct Anthropic API.
    public static func supportsAnthropicInterleavedThinking(_ model: String) -> Bool {
        let lower = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard supportsAnthropicThinking(lower) else { return false }
        if lower.contains("claude-3-7") || lower.contains("claude-3.7") {
            return false
        }
        return true
    }

    /// True only when both the model supports Anthropic extended thinking AND `maxTokens` exceeds the 1024-token minimum budget.
    public static func canEnableAnthropicThinking(model: String, maxTokens: Int) -> Bool {
        supportsAnthropicThinking(model) && maxTokens > 1_024
    }

    /// Extracts an explicit `-low` / `-medium` / `-high` (or `-extra` -> `"high"`) tier suffix from a normalized model slug,
    /// ignoring any trailing `@provider` qualifier (e.g. `gemini-4-argon-low@vertex` -> `"low"`).
    private static func explicitCodeAssistTierSuffix(in lowerModel: String) -> String? {
        let base = lowerModel.split(separator: "@", maxSplits: 1).first.map(String.init) ?? lowerModel
        if base.hasSuffix("-high") || base.hasSuffix("-extra") || base.contains("-high-") { return "high" }
        if base.hasSuffix("-medium") || base.contains("-medium-") { return "medium" }
        if base.hasSuffix("-low") || base.contains("-low-") { return "low" }
        return nil
    }

    /// Fallback alias mapping for Google CodeAssist / Jetski when `model` is not already in the account's live model list.
    /// Explicit `-low`/`-medium`/`-high` suffixes are preserved verbatim; generic unsuffixed `claude-opus`, `claude-sonnet`,
    /// `gemini-4-argon`, and `gemini-3.6..3.8-pro` aliases follow `effort.codeAssistTierSuffix`.
    public static func resolveCodeAssistFallbackModelID(
        _ model: String,
        isGeminiCLI: Bool = false,
        effort: AIReasoningEffort = .medium
    ) -> String {
        let lower = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let base = lower.split(separator: "@", maxSplits: 1).first.map(String.init) ?? lower
        if isGeminiCLI {
            // Standard @google/gemini-cli Code Assist (`cloudcode-pa.googleapis.com`) hosts Gemini 2.5 Pro/Flash & Gemini 3 Preview
            if base.contains("flash-lite") || base.contains("lite") {
                return "gemini-2.5-flash-lite"
            }
            if base.contains("2.5-pro") || base.contains("argon") || base.contains("pro") || base.contains("ultra") || base.contains("opus") || base.contains("sonnet") {
                return "gemini-2.5-pro"
            }
            if base.contains("3.0-flash") || base.contains("3-flash") || base.contains("3.8-flash") || base.contains("3.5-flash") {
                return "gemini-2.5-flash"
            }
            return "gemini-2.5-flash"
        }

        if base.hasPrefix("gpt-oss-") {
            return "gpt-oss-120b-medium"
        }

        let resolvedTier = explicitCodeAssistTierSuffix(in: base) ?? effort.codeAssistTierSuffix
        if base.contains("claude") {
            if base.contains("haiku") {
                return "claude-haiku-4-5"
            }
            if base.contains("4-5") || base.contains("4.5") {
                return base.contains("opus") ? "claude-opus-4-5" : "claude-sonnet-4-5"
            }
            return base.contains("opus") ? "claude-opus-4-6" : "claude-sonnet-4-6"
        }
        if base.contains("argon") {
            return "gemini-4-argon-\(resolvedTier)"
        }
        if base == "gemini-3.8-pro" || base.hasPrefix("gemini-3.8-pro-")
            || base == "gemini-3.7-pro" || base.hasPrefix("gemini-3.7-pro-")
            || base == "gemini-3.6-pro" || base.hasPrefix("gemini-3.6-pro-") {
            return "gemini-4-argon-\(resolvedTier)"
        }
        if base == "gemini-3.8-flash-high" { return "gemini-3.8-flash-high" }
        if base == "gemini-3.8-flash-medium" { return "gemini-3.8-flash-medium" }
        if base == "gemini-3.8-flash-low" { return "gemini-3.8-flash-low" }
        if base.contains("3.8") || base.contains("3.7") || base.contains("3.6") {
            return "gemini-3.8-flash-tiered"
        }
        if base.contains("3.5-flash-lite") || base.contains("3.1-flash-lite") || base == "gemini-flash-lite" {
            return "gemini-3.5-flash-lite"
        }
        if base == "gemini-2.5-pro" || base.hasPrefix("gemini-2.5-pro-") {
            return "gemini-2.5-pro"
        }
        if base == "gemini-2.5-flash" || base == "gemini-2.5-flash-lite" {
            return "gemini-2.5-flash"
        }
        return "gemini-3-flash"
    }

    /// Returns Gemini `generationConfig.thinkingConfig` payload for thinking-capable Gemini models.
    public static func geminiThinkingConfig(for model: String, effort: AIReasoningEffort) -> [String: Any]? {
        let lower = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard lower.contains("gemini") else { return nil }
        // Exclude legacy non-thinking models and image-only models
        if lower.contains("gemini-1.") || lower.contains("gemini-2.0") || lower.contains("-image") || lower.contains("embedding") {
            return nil
        }
        // Tiered v1internal slugs already carry an explicit thinking tier; sending thinkingLevel causes HTTP 400.
        let base = lower.split(separator: "@", maxSplits: 1).first.map(String.init) ?? lower
        if base.hasSuffix("-low") || base.hasSuffix("-medium") || base.hasSuffix("-high")
            || base.hasSuffix("-xhigh") || base.hasSuffix("-max")
            || base.hasSuffix("-minimal") || base.hasSuffix("-tiered") || base.hasSuffix("-extra") {
            return nil
        }
        if lower.contains("gemini-3") || lower.contains("gemini-4") || lower.contains("argon") {
            // Early Gemini 3.0 Pro endpoints accept LOW/HIGH (not MEDIUM); Gemini 3.1 Pro+ supports MEDIUM.
            let isGemini30Pro = (base.contains("gemini-3-pro") || base.contains("gemini-3.0-pro"))
                && !base.contains("-flash")
            let thinkingLevel = (isGemini30Pro && effort == .medium) ? "low" : effort.geminiThinkingLevel
            return [
                "includeThoughts": true,
                "thinkingLevel": thinkingLevel
            ]
        }
        if lower.contains("gemini-2.5") {
            return [
                "includeThoughts": true,
                "thinkingBudget": effort.geminiThinkingBudget(for: lower)
            ]
        }
        return nil
    }

    /// Strips trailing effort/thinking tier suffixes (`-xhigh`, `-extra`, `-max`, `-high`, `-medium`, `-low`, `-thinking`)
    /// from tiered model slugs (e.g. `claude-opus-5-5-high` -> `claude-opus-5-5`).
    public static func stripEffortSuffix(from model: String) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        for suffix in ["-xhigh", "-extra", "-max", "-high", "-medium", "-low", "-thinking"] {
            if lower.hasSuffix(suffix), trimmed.count > suffix.count {
                return String(trimmed.dropLast(suffix.count))
            }
        }
        return trimmed
    }

    /// Returns true when the OpenAI reasoning model accepts the `reasoning_effort` parameter
    /// (`o1-mini` and `o1-preview` require `max_completion_tokens` but reject `reasoning_effort`).
    public static func supportsOpenAIReasoningEffort(_ model: String) -> Bool {
        guard isOpenAIReasoningModel(model) else { return false }
        let lower = model.lowercased()
        if lower.contains("o1-mini") || lower.contains("o1-preview") {
            return false
        }
        return true
    }

    /// Maps a Claude model identifier or display label to its Claude Code CLI family alias (`opus`, `sonnet`, `haiku`, `fable`).
    public static func claudeFamilyAlias(for model: String) -> String? {
        let lower = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lower.isEmpty else { return nil }
        if lower.contains("fable") { return "fable" }
        if lower.contains("opus") { return "opus" }
        if lower.contains("sonnet") { return "sonnet" }
        if lower.contains("haiku") { return "haiku" }
        return nil
    }

    /// Coding temperature for Gemini requests: Gemini 3+ recommends omitting temperature when thinking is enabled;
    /// Gemini 2.5 and non-thinking models use `defaultCodingTemperature`.
    public static func geminiTemperature(for model: String, thinkingEnabled: Bool) -> Double? {
        let lower = model.lowercased()
        if thinkingEnabled && (lower.contains("gemini-3") || lower.contains("gemini-4") || lower.contains("argon")) {
            return nil
        }
        return defaultCodingTemperature
    }
}

/// Alias exposing `AIReasoningAndCapabilities.sanitizeToolName(_:)` alongside `AIModelCapabilities`.
public typealias AIReasoningAndCapabilities = AIModelCapabilities

/// Formats live status labels while an LLM is still streaming large `tool_use` / `tool_calls` JSON payloads
/// (for example multi-file parallel `file_write` batches), so the UI shows concrete progress instead of a static timer.
public enum AIStreamingToolFormatter {
    public static func statusLabel(
        toolName: String,
        partialJSON: String,
        byteCount: Int,
        queuedCount: Int = 1
    ) -> String {
        let lower = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pathValue = extractFirstJSONStringValue(keys: ["path", "file_path", "target_file", "filePath", "filename"], in: partialJSON)
        let basename = pathValue.map { ($0 as NSString).lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 }
        let sizeSuffix: String = {
            guard byteCount >= 512 else { return "" }
            let kb = Double(byteCount) / 1024.0
            return String(format: " (%.1f KB)", kb)
        }()
        let batchSuffix = queuedCount > 1 ? " · #\(queuedCount)" : ""

        if lower.contains("write") || lower == "create_file" {
            if let file = basename {
                return "Writing \(file)\(sizeSuffix)\(batchSuffix)…"
            }
            return "Writing file\(sizeSuffix)\(batchSuffix)…"
        }
        if lower.contains("replace") || lower.contains("patch") || lower.contains("edit") {
            if let file = basename {
                return "Editing \(file)\(sizeSuffix)\(batchSuffix)…"
            }
            return "Editing file\(sizeSuffix)\(batchSuffix)…"
        }
        if lower.contains("read") {
            if let file = basename {
                return "Preparing to read \(file)…"
            }
            return "Preparing file read…"
        }
        if lower == "shell" || lower == "run_terminal" || lower == "bash" {
            if let cmd = extractFirstJSONStringValue(keys: ["command", "cmd"], in: partialJSON, allowIncomplete: true) {
                let firstLine = cmd.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces) ?? ""
                if !firstLine.isEmpty {
                    let preview = firstLine.count > 44 ? String(firstLine.prefix(44)) + "…" : firstLine
                    return "Preparing command: \(preview)"
                }
            }
            return "Preparing shell command…"
        }
        if lower == "preview_control" || lower == "ide_browser" {
            if let act = extractFirstJSONStringValue(keys: ["action"], in: partialJSON), !act.isEmpty {
                return "Preparing preview (\(act))…"
            }
            return "Preparing live preview…"
        }
        if !lower.isEmpty {
            return "Preparing \(toolName)\(sizeSuffix)\(batchSuffix)…"
        }
        return "Preparing tool call\(sizeSuffix)…"
    }

    /// Lightweight scanner for `"key": "value"` inside an incomplete JSON fragment (no full JSON parse required).
    public static func extractFirstJSONStringValue(
        keys: [String],
        in partialJSON: String,
        allowIncomplete: Bool = false
    ) -> String? {
        guard !partialJSON.isEmpty else { return nil }
        for key in keys {
            let needle = "\"\(key)\""
            guard let keyRange = partialJSON.range(of: needle) else { continue }
            var idx = keyRange.upperBound
            while idx < partialJSON.endIndex, partialJSON[idx].isWhitespace {
                idx = partialJSON.index(after: idx)
            }
            guard idx < partialJSON.endIndex, partialJSON[idx] == ":" else { continue }
            idx = partialJSON.index(after: idx)
            while idx < partialJSON.endIndex, partialJSON[idx].isWhitespace {
                idx = partialJSON.index(after: idx)
            }
            guard idx < partialJSON.endIndex, partialJSON[idx] == "\"" else { continue }
            idx = partialJSON.index(after: idx)
            var result = ""
            var escaped = false
            while idx < partialJSON.endIndex {
                let ch = partialJSON[idx]
                if escaped {
                    switch ch {
                    case "n": result.append("\n")
                    case "t": result.append("\t")
                    case "r": result.append("\r")
                    default: result.append(ch)
                    }
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    return result.isEmpty ? nil : result
                } else {
                    result.append(ch)
                }
                if result.count >= 240 {
                    return result
                }
                idx = partialJSON.index(after: idx)
            }
            if allowIncomplete && !result.isEmpty {
                return result
            }
        }
        return nil
    }
}
