//
//  SubscriptionAuthManager.swift
//  MicroCode
//
//  Created and Designed by Dotmini Software
//  Founder & CEO: Tirawat Nantamas
//  Copyright © 2025-2026 Dotmini Software. All rights reserved.
//
//  Description:
//  Manages web subscription connections (ChatGPT Plus/Team/Pro, Claude Pro, Gemini Advanced, DeepSeek, Copilot, Zhipu GLM)
//  without requiring per-token pay-as-you-go API keys.
//

import Foundation
import Combine
import AppKit
import Security
import WebKit
import Network
import CryptoKit

public struct SubscriptionModelInfo: Identifiable, Hashable, Codable {
    public var id: String { "\(provider.rawValue):\(modelID)" }
    public let modelID: String
    public let name: String
    public let provider: SubscriptionProviderType
    public let badge: String
    public let description: String
    public let aiProviderID: String // "openai", "anthropic", "gemini", "deepseek", "glm", "aipass"
    
    public init(modelID: String, name: String, provider: SubscriptionProviderType, badge: String, description: String, aiProviderID: String) {
        self.modelID = modelID
        self.name = name
        self.provider = provider
        self.badge = badge
        self.description = description
        self.aiProviderID = aiProviderID
    }

    /// Same model with an OFFLINE / CACHED list marker on its badge (media badges are left alone: they drive grouping).
    func withListBadge(_ marker: String) -> SubscriptionModelInfo {
        guard !AIModelCatalog.mediaBadges.contains(badge), badge != "CUSTOM" else { return self }
        return SubscriptionModelInfo(
            modelID: modelID,
            name: name,
            provider: provider,
            badge: AIModelCatalog.markedBadge(badge, as: marker),
            description: description,
            aiProviderID: aiProviderID
        )
    }
}

public enum SubscriptionProviderType: String, CaseIterable, Identifiable, Codable {
    case aipass = "omni_ai"
    case thai_gemini_enterprise = "thai_gemini_enterprise"
    case tokenme = "tokenme"
    case chatgpt = "chatgpt"
    case claude = "claude"
    case gemini = "gemini"
    case deepseek = "deepseek"
    case copilot = "copilot"
    case glm = "glm"
    case openrouter = "openrouter"
    case groq = "groq"
    case mistral = "mistral"
    case kimi = "kimi"
    case perplexity = "perplexity"
    case perch = "perch"
    case typhoon = "typhoon"
    case qwen = "qwen"
    case grok = "grok"
    case cerebras = "cerebras"
    case together = "together"
    case fireworks = "fireworks"
    case minimax = "minimax"
    case nvidia = "nvidia"
    
    public var id: String { rawValue }
    
    public var displayName: String {
        switch self {
        case .aipass: return "Omni AI (Dotmini Cloud · omni.ai)"
        case .thai_gemini_enterprise: return "Thai AI Gemini Enterprise (AiPASS.TH · Vertex AI Search)"
        case .tokenme: return "TokenMe (9ARM — tokenme.limited)"
        case .chatgpt: return "ChatGPT Plus / Team / Pro"
        case .claude: return "Claude Pro / Team"
        case .gemini: return "Gemini Advanced (Google One)"
        case .deepseek: return "DeepSeek Web (Unlimited)"
        case .copilot: return "GitHub Copilot (CLI / Web)"
        case .glm: return "Zhipu GLM (BigModel)"
        case .openrouter: return "OpenRouter Web (Free & Pro)"
        case .groq: return "GroqCloud Developer (Free LPU)"
        case .mistral: return "Mistral Le Chat Pro / Console"
        case .kimi: return "Moonshot Kimi K2.5 Web"
        case .perplexity: return "Perplexity Pro / Sonar Web"
        case .perch: return "Perch AI Pro / Agent Hub"
        case .typhoon: return "SCB 10X Typhoon Playground"
        case .qwen: return "Alibaba Qwen Chat / DashScope"
        case .grok: return "xAI SuperGrok / X Premium+"
        case .cerebras: return "Cerebras Cloud (Free Wafer-Scale)"
        case .together: return "Together AI Web Cloud"
        case .fireworks: return "Fireworks AI Web Console"
        case .minimax: return "MiniMax M2.7 / Hailuo Web"
        case .nvidia: return "NVIDIA NIM Developer (Free Credits)"
        }
    }
    
    public var providerIcon: String {
        switch self {
        case .aipass, .thai_gemini_enterprise: return "aipass"
        case .tokenme: return "tokenme"
        case .chatgpt: return "openai"
        case .claude: return "anthropic"
        case .gemini: return "gemini"
        case .deepseek: return "deepseek"
        case .copilot: return "github"
        case .glm: return "glm"
        case .openrouter: return "openrouter"
        case .groq: return "groq"
        case .mistral: return "mistral"
        case .kimi: return "kimi"
        case .perplexity: return "perplexity"
        case .perch: return "perch"
        case .typhoon: return "typhoon"
        case .qwen: return "qwen"
        case .grok: return "grok"
        case .cerebras: return "cerebras"
        case .together: return "together"
        case .fireworks: return "fireworks"
        case .minimax: return "minimax"
        case .nvidia: return "nvidia"
        }
    }
    
    @MainActor
    public var defaultModel: String {
        if let firstLive = Self.liveModelInfos[self]?.first?.modelID {
            return firstLive
        }
        if let firstDefault = defaultModelInfos.first?.modelID {
            return firstDefault
        }
        if let firstCatalog = AIModelCatalog.shared.provider(aiProviderID)?.models.first?.id {
            return firstCatalog
        }
        switch self {
        case .aipass:
            return "gemini-3.5-flash-lite"
        case .thai_gemini_enterprise:
            return "gemini-4-argon"
        case .tokenme:
            return "deepseek-ai/deepseek-v4-flash-0731"
        case .chatgpt:
            return "gpt-6-luna"
        case .claude:
            return "claude-sonnet-5-5"
        case .gemini:
            return "gemini-2.5-flash"
        case .deepseek:
            return "deepseek-flash"
        case .copilot:
            return "auto"
        case .glm:
            return "glm-5.3-flash"
        case .openrouter:
            return "openrouter/auto"
        case .groq:
            return "llama-3.3-70b-versatile"
        case .mistral:
            return "codestral-latest"
        case .kimi:
            return "kimi-k2.5"
        case .perplexity:
            return "sonar-reasoning-pro"
        case .perch:
            return "perch-1-pro"
        case .typhoon:
            return "typhoon-v2.5-30b-a3b-instruct"
        case .qwen:
            return "qwen3-coder-plus"
        case .grok:
            return "grok-4"
        case .cerebras:
            return "qwen-3-coder-480b"
        case .together:
            return "deepseek-ai/DeepSeek-V3"
        case .fireworks:
            return "accounts/fireworks/models/deepseek-v3"
        case .minimax:
            return "MiniMax-M2.7"
        case .nvidia:
            return "deepseek-ai/deepseek-r1"
        }
    }
    
    public var shortLabel: String {
        switch self {
        case .aipass: return "TH-AI Pass"
        case .thai_gemini_enterprise: return "Thai AI Gemini"
        case .tokenme: return "TokenMe"
        case .chatgpt: return "ChatGPT Plus"
        case .claude: return "Claude Pro"
        case .gemini: return "Gemini Adv"
        case .deepseek: return "DeepSeek Web"
        case .copilot: return "Copilot"
        case .glm: return "GLM Member"
        case .openrouter: return "OpenRouter"
        case .groq: return "Groq Free"
        case .mistral: return "Mistral Pro"
        case .kimi: return "Kimi Web"
        case .perplexity: return "Perplexity Pro"
        case .perch: return "Perch AI"
        case .typhoon: return "Typhoon TH"
        case .qwen: return "Qwen Chat"
        case .grok: return "SuperGrok"
        case .cerebras: return "Cerebras Free"
        case .together: return "Together AI"
        case .fireworks: return "Fireworks AI"
        case .minimax: return "MiniMax Web"
        case .nvidia: return "NVIDIA NIM"
        }
    }
    
    // MARK: - Live Model Store
    // Lists fetched from the provider with the subscription's own credentials. Persisted so launch shows the last
    // real list; `defaultModelInfos` is only the offline fallback (badged OFFLINE) when no live list exists.
    private struct PersistedLiveModels: Codable {
        var models: [String: [SubscriptionModelInfo]]
        var fetchedAt: [String: Date]
        var sources: [String: String]
    }

    private static let liveModelsDefaultsKey = "microcode.subscriptionLiveModels.v2"
    private static let persistedLiveModels: PersistedLiveModels? = {
        guard let data = UserDefaults.standard.data(forKey: liveModelsDefaultsKey) else { return nil }
        return try? JSONDecoder().decode(PersistedLiveModels.self, from: data)
    }()
    private static var liveModelInfos: [SubscriptionProviderType: [SubscriptionModelInfo]] = {
        var result: [SubscriptionProviderType: [SubscriptionModelInfo]] = [:]
        for (raw, models) in persistedLiveModels?.models ?? [:] {
            if let provider = SubscriptionProviderType(rawValue: raw), !models.isEmpty { result[provider] = models }
        }
        return result
    }()
    private static var liveModelFetchedAt: [SubscriptionProviderType: Date] = {
        var result: [SubscriptionProviderType: Date] = [:]
        for (raw, date) in persistedLiveModels?.fetchedAt ?? [:] {
            if let provider = SubscriptionProviderType(rawValue: raw) { result[provider] = date }
        }
        return result
    }()
    private static var liveModelSources: [SubscriptionProviderType: String] = {
        var result: [SubscriptionProviderType: String] = [:]
        for (raw, source) in persistedLiveModels?.sources ?? [:] {
            if let provider = SubscriptionProviderType(rawValue: raw) { result[provider] = source }
        }
        return result
    }()
    /// Last refresh error per provider (cleared by the next success); not persisted.
    private static var liveModelErrors: [SubscriptionProviderType: String] = [:]

    public var lastLiveModelError: String? {
        Self.liveModelErrors[self]
    }
    /// Providers whose list was fetched live in this app session (a persisted list from an earlier launch is not here).
    private static var liveModelsFetchedThisSession: Set<SubscriptionProviderType> = []

    public static func setLiveModels(for provider: SubscriptionProviderType, models: [SubscriptionModelInfo], source: String? = nil) {
        guard !models.isEmpty else { return }
        liveModelInfos[provider] = models
        liveModelFetchedAt[provider] = Date()
        liveModelErrors[provider] = nil
        liveModelsFetchedThisSession.insert(provider)
        if let source {
            liveModelSources[provider] = source
        } else {
            liveModelSources.removeValue(forKey: provider)
        }
        persistLiveModels()
        notifyLiveModelsChanged()
    }

    /// A live refresh failed: keep the last live list (now shown as CACHED) or the OFFLINE fallback.
    static func recordLiveModelFailure(for provider: SubscriptionProviderType, message: String) {
        liveModelErrors[provider] = message
        notifyLiveModelsChanged()
    }

    /// Credentials removed: back to the offline fallback list.
    static func clearLiveModels(for provider: SubscriptionProviderType) {
        guard liveModelInfos[provider] != nil || liveModelErrors[provider] != nil || liveModelsFetchedThisSession.contains(provider) else { return }
        liveModelInfos.removeValue(forKey: provider)
        liveModelFetchedAt.removeValue(forKey: provider)
        liveModelSources.removeValue(forKey: provider)
        liveModelErrors.removeValue(forKey: provider)
        liveModelsFetchedThisSession.remove(provider)
        persistLiveModels()
        notifyLiveModelsChanged()
    }

    private static func persistLiveModels() {
        var models: [String: [SubscriptionModelInfo]] = [:]
        for (provider, list) in liveModelInfos { models[provider.rawValue] = list }
        var fetchedAt: [String: Date] = [:]
        for (provider, date) in liveModelFetchedAt { fetchedAt[provider.rawValue] = date }
        var sources: [String: String] = [:]
        for (provider, source) in liveModelSources { sources[provider.rawValue] = source }
        let payload = PersistedLiveModels(models: models, fetchedAt: fetchedAt, sources: sources)
        if let data = try? JSONEncoder().encode(payload) {
            UserDefaults.standard.set(data, forKey: liveModelsDefaultsKey)
        }
    }

    private static func notifyLiveModelsChanged() {
        SubscriptionAuthManager.invalidateModelInfoCache()
        DispatchQueue.main.async {
            SubscriptionAuthManager.shared.objectWillChange.send()
        }
    }

    static func allLiveModelInfosSnapshot() -> [SubscriptionProviderType: [SubscriptionModelInfo]] {
        liveModelInfos
    }

    static let codeAssistLiveSource = "Google account (Code Assist)"

    /// Ids of the last live list for `provider` that came from the Google account (Code Assist), this session's or
    /// restored from disk, lowercased. Lists from other sources (e.g. Anthropic /v1/models) are not Code Assist ids.
    static func codeAssistLiveModelIDs(for provider: SubscriptionProviderType) -> Set<String> {
        guard liveModelSources[provider] == codeAssistLiveSource else { return [] }
        return Set((liveModelInfos[provider] ?? []).map { $0.modelID.lowercased() })
    }

    static func liveModelFetchedAtDate(for provider: SubscriptionProviderType) -> Date? {
        liveModelFetchedAt[provider]
    }

    /// True when the list shown is one the provider returned (possibly cached after a failed refresh).
    public var hasLiveModelList: Bool {
        !(Self.liveModelInfos[self]?.isEmpty ?? true)
    }

    /// True when the live list exists and its last refresh succeeded.
    public var hasFreshLiveModelList: Bool {
        hasLiveModelList && Self.liveModelErrors[self] == nil
    }

    /// True when the provider returned this list during the current app session (not only restored from disk).
    var hasLiveModelListFromThisSession: Bool {
        hasFreshLiveModelList && Self.liveModelsFetchedThisSession.contains(self)
    }

    /// One line for menus / Settings, e.g. "Live from provider · updated 12s ago · Codex CLI cache".
    public var liveModelListSummary: String {
        if hasLiveModelList {
            let updated = Self.liveModelFetchedAt[self].map { " · updated \(AIProviderModelStatus.ago($0))" } ?? ""
            let via = Self.liveModelSources[self].map { " · \($0)" } ?? ""
            if let error = Self.liveModelErrors[self] {
                return "Cached list · refresh failed: \(error)\(updated)\(via)"
            }
            return "Live from provider\(updated)\(via)"
        }
        if let error = Self.liveModelErrors[self] {
            return "Offline built-in list · \(error)"
        }
        return "Offline built-in list · fetch live models to replace it"
    }

    public var isAPIKeyBackedPortal: Bool {
        switch self {
        case .deepseek, .glm, .openrouter, .groq, .mistral, .kimi, .perplexity, .perch, .tokenme, .typhoon,
             .qwen, .grok, .cerebras, .together, .fireworks, .minimax, .nvidia:
            return true
        case .aipass, .thai_gemini_enterprise, .chatgpt, .claude, .gemini, .copilot:
            return false
        }
    }

    public static func registerCustomSubscriptionModel(provider: SubscriptionProviderType, modelId: String) {
        let cleanId = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return }
        
        let customKey = "microcode_sub_custom_models_\(provider.rawValue)"
        var saved = UserDefaults.standard.stringArray(forKey: customKey) ?? []
        if !saved.contains(cleanId) {
            saved.append(cleanId)
            UserDefaults.standard.set(saved, forKey: customKey)
        }
        // `modelInfos` adds user-registered IDs on top of whatever list is shown; never write them into the live
        // store (that used to turn the built-in fallback list into a fake "live" list).
        notifyLiveModelsChanged()
    }

    public var aiProviderID: String {
        switch self {
        case .aipass, .thai_gemini_enterprise: return "aipass"
        case .tokenme: return "tokenme"
        case .chatgpt: return "openai"
        case .claude: return "anthropic"
        case .gemini: return "gemini"
        case .deepseek: return "deepseek"
        case .copilot: return "copilot"
        case .glm: return "glm"
        case .openrouter: return "openrouter"
        case .groq: return "groq"
        case .mistral: return "mistral"
        case .kimi: return "kimi"
        case .perplexity: return "perplexity"
        case .perch: return "perch"
        case .typhoon: return "typhoon"
        case .qwen: return "qwen"
        case .grok: return "grok"
        case .cerebras: return "cerebras"
        case .together: return "together"
        case .fireworks: return "fireworks"
        case .minimax: return "minimax"
        case .nvidia: return "nvidia"
        }
    }

    public var modelInfos: [SubscriptionModelInfo] {
        var res: [SubscriptionModelInfo] = []
        var seen = Set<String>()
        let mediaBadges = AIModelCatalog.mediaBadges
        if let live = Self.liveModelInfos[self], !live.isEmpty {
            // Exactly the provider's list (flagged CACHED when its last refresh failed) — no built-in IDs mixed in.
            let refreshFailed = Self.liveModelErrors[self] != nil
            for m in live where seen.insert(m.modelID).inserted {
                res.append(refreshFailed ? m.withListBadge(AIModelCatalog.cachedBadge) : m)
            }
            // TH-AI Passport serves media generation through separate loaders `/loaders/list-models` doesn't
            // enumerate, so its Image / Video / Music models stay selectable.
            if self == .aipass {
                for m in defaultModelInfos where mediaBadges.contains(m.badge) && seen.insert(m.modelID).inserted {
                    res.append(m)
                }
            }
        } else if self == .thai_gemini_enterprise {
            // Vertex AI Search / Agentspace has no model-list API endpoint.
            for m in defaultModelInfos where seen.insert(m.modelID).inserted {
                res.append(m)
            }
        }
        // Never substitute hardcoded mock models for providers that expose live model lists.
        let customKey = "microcode_sub_custom_models_\(rawValue)"
        let customs = UserDefaults.standard.stringArray(forKey: customKey) ?? []
        for cid in customs.reversed() {
            if seen.insert(cid).inserted {
                res.insert(SubscriptionModelInfo(
                    modelID: cid,
                    name: AIModelCatalog.formatModelName(cid),
                    provider: self,
                    badge: "CUSTOM",
                    description: "Custom model",
                    aiProviderID: self.aiProviderID
                ), at: 0)
            }
        }
        return res
    }

    public var defaultModelInfos: [SubscriptionModelInfo] {
        switch self {
        case .aipass:
            return [
                SubscriptionModelInfo(modelID: "gemini-3.5-flash-lite", name: "Gemini 3.5 Flash Lite (Free)", provider: .aipass, badge: "FREE", description: "TH-AI Passport free unlimited credit model", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "claude-sonnet-5-5@azure", name: "Claude Sonnet 5.5 (AiPASS)", provider: .aipass, badge: "AGENT", description: "Anthropic Claude Sonnet 5.5 via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "claude-opus-5-5@azure", name: "Claude Opus 5.5 (AiPASS)", provider: .aipass, badge: "FLAGSHIP", description: "Anthropic Claude Opus 5.5 via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "claude-sonnet-5@azure", name: "Claude Sonnet 5 Azure (AiPASS)", provider: .aipass, badge: "AGENT", description: "Anthropic Claude Sonnet 5 via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "claude-opus-5@azure", name: "Claude Opus 5 Azure (AiPASS)", provider: .aipass, badge: "REASONING", description: "Anthropic Claude Opus 5 via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "claude-opus-4-7", name: "Claude Opus 4.7 (AiPASS)", provider: .aipass, badge: "REASONING", description: "Anthropic Claude Opus 4.7 via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "claude-sonnet-4-6", name: "Claude Sonnet 4.6 (AiPASS)", provider: .aipass, badge: "AGENT", description: "Anthropic Claude Sonnet 4.6 via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "claude-haiku-4-5", name: "Claude Haiku 4.5 (AiPASS)", provider: .aipass, badge: "FAST", description: "Anthropic Claude Haiku 4.5 via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gpt-6.1-sol", name: "GPT 6.1 Sol (AiPASS)", provider: .aipass, badge: "FLAGSHIP", description: "OpenAI GPT 6.1 Sol via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gpt-6-astra", name: "GPT 6 Astra (AiPASS)", provider: .aipass, badge: "REASONING", description: "OpenAI GPT 6 Astra via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gpt-5.6-terra", name: "GPT 5.6 Terra (AiPASS)", provider: .aipass, badge: "FAST", description: "OpenAI GPT 5.6 Terra via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gpt-5.4", name: "GPT 5.4 (AiPASS)", provider: .aipass, badge: "CHAT", description: "OpenAI GPT 5.4 via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gemini-4-argon", name: "Gemini 4 Argon (AiPASS)", provider: .aipass, badge: "FLAGSHIP", description: "Google Gemini 4 Argon via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gemini-3.8-flash", name: "Gemini 3.8 Flash (AiPASS)", provider: .aipass, badge: "FAST", description: "Google Gemini 3.8 Flash via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gemini-3.5-flash", name: "Gemini 3.5 Flash (AiPASS)", provider: .aipass, badge: "FAST", description: "Google Gemini 3.5 Flash via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gemini-3.1-pro-preview", name: "Gemini 3.1 Pro Preview (AiPASS)", provider: .aipass, badge: "PRO", description: "Google Gemini 3.1 Pro via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gemini-2.5-pro", name: "Gemini 2.5 Pro (AiPASS)", provider: .aipass, badge: "PRO", description: "Google Gemini 2.5 Pro via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gemini-2.5-flash", name: "Gemini 2.5 Flash (AiPASS)", provider: .aipass, badge: "FAST", description: "Google Gemini 2.5 Flash via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "DeepSeek-V4-Flash", name: "DeepSeek V4 Flash (AiPASS)", provider: .aipass, badge: "FAST", description: "DeepSeek V4 Flash via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "glm-5.3", name: "GLM 5.3 (AiPASS)", provider: .aipass, badge: "FLAGSHIP", description: "Zhipu GLM 5.3 via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "grok-4.6", name: "Grok 4.6 (AiPASS)", provider: .aipass, badge: "FLAGSHIP", description: "xAI Grok 4.6 via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "Kimi-K2.7-Code", name: "Kimi K2.7 Code (AiPASS)", provider: .aipass, badge: "CODE", description: "Moonshot Kimi K2.7 Code via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "qwen3-next-80b-a3b-instruct-maas", name: "Qwen3 Next 80B (AiPASS)", provider: .aipass, badge: "QWEN", description: "Alibaba Qwen3 Next 80B via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "typhoon2.5-qwen3-30b", name: "Typhoon 2.5 30B (AiPASS)", provider: .aipass, badge: "THAI", description: "SCB10X Typhoon 2.5 30B via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "pathumma-thaillm-8b", name: "Pathumma ThaiLLM 8B (AiPASS)", provider: .aipass, badge: "THAI", description: "NECTEC Pathumma ThaiLLM 8B via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "sonar-reasoning-pro", name: "Sonar Reasoning Pro (AiPASS)", provider: .aipass, badge: "SEARCH", description: "Perplexity Sonar Reasoning Pro via TH-AI Passport", aiProviderID: "aipass"),
                // Image Generation Models (TH-AI Passport)
                SubscriptionModelInfo(modelID: "gemini-2.5-flash-image", name: "Nano Banana — Gemini 2.5 Flash Image (Free)", provider: .aipass, badge: "IMAGE", description: "Google Nano Banana fast image generation via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gemini-3.1-flash-lite-image", name: "Nano Banana 2 Lite — Gemini 3.1 Image (Free)", provider: .aipass, badge: "IMAGE", description: "Google Nano Banana 2 Lite image generation via TH-AI Passport", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gemini-3.1-flash-image", name: "Nano Banana 2 — Gemini 3.1 Flash Image (AiPASS)", provider: .aipass, badge: "IMAGE", description: "Google Nano Banana 2 high-fidelity image generation", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gemini-nano-banana-2.1", name: "Nano Banana 2.1 — Gemini Image (AiPASS)", provider: .aipass, badge: "IMAGE", description: "Google Nano Banana 2.1 studio image generation", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gemini-3-pro-image", name: "Nano Banana Pro — Gemini 3 Pro Image (AiPASS)", provider: .aipass, badge: "IMAGE", description: "Google Nano Banana Pro photorealistic image generation", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "FLUX.2-pro", name: "Flux 2 Pro — Studio Image (AiPASS)", provider: .aipass, badge: "IMAGE", description: "Black Forest Labs Flux 2 Pro image generation", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "flux2-klein-4b@jts", name: "Flux 2 Klein 4B — Image (AiPASS)", provider: .aipass, badge: "IMAGE", description: "Flux 2 Klein 4B JTS image generation", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gpt-image-2", name: "GPT-Image-2 (AiPASS)", provider: .aipass, badge: "IMAGE", description: "OpenAI GPT-Image-2 high-precision image generation", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gpt-image-2.5-flare", name: "GPT-Image-2.5 Flare (AiPASS)", provider: .aipass, badge: "IMAGE", description: "OpenAI GPT-Image-2.5 Flare studio image generation", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gpt-image-2.5-sunburst", name: "GPT-Image-2.5 Sunburst (AiPASS)", provider: .aipass, badge: "IMAGE", description: "OpenAI GPT-Image-2.5 Sunburst flagship image generation", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "seedream-5.0-flash", name: "Seedream 5.0 Flash — Image (AiPASS)", provider: .aipass, badge: "IMAGE", description: "ByteDance Seedream 5.0 Flash image generation", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "seedream-5.0-pro", name: "Seedream 5.0 Pro — Image (AiPASS)", provider: .aipass, badge: "IMAGE", description: "ByteDance Seedream 5.0 Pro flagship image generation", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "seedream-4.5", name: "Seedream 4.5 — Image (AiPASS)", provider: .aipass, badge: "IMAGE", description: "ByteDance Seedream 4.5 image generation", aiProviderID: "aipass"),
                // Video Generation Models (TH-AI Passport)
                SubscriptionModelInfo(modelID: "veo-3.1-fast-generate-001", name: "Veo 3.1 Fast — Video Gen (AiPASS)", provider: .aipass, badge: "VIDEO", description: "Google Veo 3.1 Fast AI Video Generation (16:9 / 9:16)", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "veo-3.1-generate-001", name: "Veo 3.1 — Cinema Video Gen (AiPASS)", provider: .aipass, badge: "VIDEO", description: "Google Veo 3.1 Flagship AI Video Generation", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "veo-3.0-generate-001", name: "Veo 3.0 — Video Gen (AiPASS)", provider: .aipass, badge: "VIDEO", description: "Google Veo 3.0 AI Video Generation", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "seedance-2.0-fast", name: "Seedance 2.0 Fast — Video Gen (AiPASS)", provider: .aipass, badge: "VIDEO", description: "ByteDance Seedance 2.0 Fast AI Video Generation", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "seedance-2.0", name: "Seedance 2.0 — Video Gen (AiPASS)", provider: .aipass, badge: "VIDEO", description: "ByteDance Seedance 2.0 AI Video Generation", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "wan2.2@jts", name: "Wan 2.2 — Video Gen (AiPASS)", provider: .aipass, badge: "VIDEO", description: "Alibaba Wan 2.2 AI Video Generation", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "sora-2", name: "Sora 2 — Video Gen (AiPASS)", provider: .aipass, badge: "VIDEO", description: "OpenAI Sora 2 AI Video Generation", aiProviderID: "aipass"),
                // Music & Audio Generation Models (TH-AI Passport)
                SubscriptionModelInfo(modelID: "lyria-3-clip-preview", name: "Lyria 3 Clip — 30s Music Gen (AiPASS)", provider: .aipass, badge: "MUSIC", description: "Google DeepMind Lyria 3 Clip (30-second AI Music Generation)", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "lyria-3-pro-preview", name: "Lyria 3 Pro — Full Song + Vocals (AiPASS)", provider: .aipass, badge: "MUSIC", description: "Google DeepMind Lyria 3 Pro (Full-length AI Song & Vocal Generation)", aiProviderID: "aipass")
            ]
        case .thai_gemini_enterprise:
            return [
                SubscriptionModelInfo(modelID: "gemini-4-argon", name: "Gemini 4 Argon (Thai AI Enterprise)", provider: .thai_gemini_enterprise, badge: "FLAGSHIP", description: "Google Gemini 4 Argon via Thai AI Gemini Enterprise (vertexaisearch.cloud.google / AiPASS.TH)", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gemini-4-argon-deep-research", name: "Gemini 4 Argon · Deep Research Agent", provider: .thai_gemini_enterprise, badge: "AGENT", description: "Autonomous Deep Research Agent on Thai AI Gemini Enterprise", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gemini-4-argon-notebook", name: "Gemini Notebook Agent (Thai AI Enterprise)", provider: .thai_gemini_enterprise, badge: "AGENT", description: "Grounded Notebook & Document Synthesis Agent on Thai AI Gemini Enterprise", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gemini-3.8-pro", name: "Gemini 3.8 Pro (Thai AI Enterprise)", provider: .thai_gemini_enterprise, badge: "PRO", description: "Google Gemini 3.8 Pro via Thai AI Gemini Enterprise", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gemini-3.8-flash", name: "Gemini 3.8 Flash (Thai AI Enterprise)", provider: .thai_gemini_enterprise, badge: "FAST", description: "Google Gemini 3.8 Flash via Thai AI Gemini Enterprise", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gemini-2.5-pro", name: "Gemini 2.5 Pro (Thai AI Enterprise)", provider: .thai_gemini_enterprise, badge: "PRO", description: "Google Gemini 2.5 Pro via Thai AI Gemini Enterprise", aiProviderID: "aipass"),
                SubscriptionModelInfo(modelID: "gemini-2.5-flash", name: "Gemini 2.5 Flash (Thai AI Enterprise)", provider: .thai_gemini_enterprise, badge: "FAST", description: "Google Gemini 2.5 Flash via Thai AI Gemini Enterprise", aiProviderID: "aipass")
            ]
        case .chatgpt:
            return [
                SubscriptionModelInfo(modelID: "gpt-6-luna", name: "GPT 6 Luna (Codex Flagship)", provider: .chatgpt, badge: "FLAGSHIP", description: "ChatGPT Plus / Pro Codex high-speed flagship model", aiProviderID: "openai"),
                SubscriptionModelInfo(modelID: "gpt-5.6-terra", name: "GPT 5.6 Terra (Codex Architecture)", provider: .chatgpt, badge: "AGENT", description: "ChatGPT Plus / Pro Codex 5.6 Terra coding & reasoning model", aiProviderID: "openai"),
                SubscriptionModelInfo(modelID: "gpt-5.6-luna", name: "GPT 5.6 Luna (Codex Fast)", provider: .chatgpt, badge: "FAST", description: "ChatGPT Plus / Pro GPT-5.6 Luna low-latency model", aiProviderID: "openai"),
                SubscriptionModelInfo(modelID: "gpt-6.1-sol", name: "GPT 6.1 Sol", provider: .chatgpt, badge: "FLAGSHIP", description: "ChatGPT Pro flagship reasoning model (auto-routes to Luna on Codex OAuth)", aiProviderID: "openai"),
                SubscriptionModelInfo(modelID: "gpt-6-sol", name: "GPT 6 Sol", provider: .chatgpt, badge: "FLAGSHIP", description: "ChatGPT Plus / Pro coding & architecture model", aiProviderID: "openai"),
                SubscriptionModelInfo(modelID: "gpt-6-astra", name: "GPT 6 Astra", provider: .chatgpt, badge: "REASONING", description: "ChatGPT Plus / Pro deep reasoning model", aiProviderID: "openai"),
                SubscriptionModelInfo(modelID: "gpt-5.6-sol", name: "GPT 5.6 Sol", provider: .chatgpt, badge: "FLAGSHIP", description: "ChatGPT Plus / Pro GPT-5.6 Sol model", aiProviderID: "openai"),
                SubscriptionModelInfo(modelID: "gpt-5.5", name: "GPT 5.5", provider: .chatgpt, badge: "CHAT", description: "ChatGPT Plus GPT-5.5 model", aiProviderID: "openai"),
                SubscriptionModelInfo(modelID: "gpt-5.4", name: "GPT 5.4", provider: .chatgpt, badge: "CHAT", description: "ChatGPT Plus general model", aiProviderID: "openai"),
                SubscriptionModelInfo(modelID: "gpt-5.4-mini", name: "GPT 5.4 Mini", provider: .chatgpt, badge: "FAST", description: "ChatGPT Plus fast lightweight model", aiProviderID: "openai"),
                SubscriptionModelInfo(modelID: "gpt-5.3-codex", name: "GPT 5.3 Codex", provider: .chatgpt, badge: "AGENT", description: "ChatGPT Codex agentic coding model", aiProviderID: "openai"),
                SubscriptionModelInfo(modelID: "gpt-5.2-codex", name: "GPT 5.2 Codex", provider: .chatgpt, badge: "AGENT", description: "ChatGPT Codex 5.2 coding model", aiProviderID: "openai"),
                SubscriptionModelInfo(modelID: "o3", name: "OpenAI o3", provider: .chatgpt, badge: "REASONING", description: "OpenAI o3 frontier reasoning model", aiProviderID: "openai"),
                SubscriptionModelInfo(modelID: "o4-mini", name: "OpenAI o4-mini", provider: .chatgpt, badge: "REASONING", description: "OpenAI o4-mini fast reasoning model", aiProviderID: "openai"),
                SubscriptionModelInfo(modelID: "gpt-4.1", name: "GPT-4.1", provider: .chatgpt, badge: "CODE", description: "OpenAI GPT-4.1 coding model", aiProviderID: "openai"),
                SubscriptionModelInfo(modelID: "gpt-4o", name: "GPT-4o", provider: .chatgpt, badge: "FAST", description: "OpenAI GPT-4o multimodal model", aiProviderID: "openai")
            ]
        case .claude:
            return [
                SubscriptionModelInfo(modelID: "claude-sonnet-5-5", name: "Claude Sonnet 5.5", provider: .claude, badge: "AGENT", description: "Anthropic Claude Sonnet 5.5 coding & agent model", aiProviderID: "anthropic"),
                SubscriptionModelInfo(modelID: "claude-opus-5-5", name: "Claude Opus 5.5", provider: .claude, badge: "FLAGSHIP", description: "Anthropic Claude Opus 5.5 frontier reasoning model", aiProviderID: "anthropic"),
                SubscriptionModelInfo(modelID: "claude-sonnet-5-5-high", name: "Claude Sonnet 5.5 (High Thinking)", provider: .claude, badge: "THINKING", description: "Anthropic Claude Sonnet 5.5 with extended thinking", aiProviderID: "anthropic"),
                SubscriptionModelInfo(modelID: "claude-opus-5-5-high", name: "Claude Opus 5.5 (High Thinking)", provider: .claude, badge: "THINKING", description: "Anthropic Claude Opus 5.5 with extended thinking", aiProviderID: "anthropic"),
                SubscriptionModelInfo(modelID: "claude-haiku-5-5", name: "Claude Haiku 5.5", provider: .claude, badge: "FAST", description: "Anthropic Claude Haiku 5.5 high-speed model", aiProviderID: "anthropic"),
                SubscriptionModelInfo(modelID: "claude-sonnet-5", name: "Claude Sonnet 5", provider: .claude, badge: "AGENT", description: "Anthropic Claude Sonnet 5 model", aiProviderID: "anthropic"),
                SubscriptionModelInfo(modelID: "claude-opus-5", name: "Claude Opus 5", provider: .claude, badge: "REASONING", description: "Anthropic Claude Opus 5 model", aiProviderID: "anthropic"),
                SubscriptionModelInfo(modelID: "claude-opus-4-8", name: "Claude Opus 4.8", provider: .claude, badge: "REASONING", description: "Anthropic Claude Opus 4.8 reasoning model", aiProviderID: "anthropic"),
                SubscriptionModelInfo(modelID: "claude-sonnet-4-6", name: "Claude Sonnet 4.6", provider: .claude, badge: "AGENT", description: "Anthropic Claude Sonnet 4.6 coding model", aiProviderID: "anthropic"),
                SubscriptionModelInfo(modelID: "claude-opus-4-6", name: "Claude Opus 4.6", provider: .claude, badge: "REASONING", description: "Anthropic Claude Opus 4.6 reasoning model", aiProviderID: "anthropic"),
                SubscriptionModelInfo(modelID: "claude-sonnet-4-5", name: "Claude Sonnet 4.5", provider: .claude, badge: "AGENT", description: "Anthropic Claude Sonnet 4.5 model", aiProviderID: "anthropic"),
                SubscriptionModelInfo(modelID: "claude-haiku-4-5", name: "Claude Haiku 4.5", provider: .claude, badge: "FAST", description: "Anthropic Claude Haiku 4.5 fast model", aiProviderID: "anthropic")
            ]
        case .gemini:
            return [
                SubscriptionModelInfo(modelID: "gemini-4-hydrogen", name: "Gemini 4 Hydrogen (Flagship Reasoning)", provider: .gemini, badge: "FLAGSHIP", description: "Google Gemini 4 Hydrogen flagship reasoning model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-4-orchestra", name: "Gemini 4 Orchestra (Multi-Modal Orchestrator)", provider: .gemini, badge: "FLAGSHIP", description: "Google Gemini 4 Orchestra multi-modal orchestrator model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-4-argon", name: "Gemini 4 Argon (Pro / Ultra)", provider: .gemini, badge: "FLAGSHIP", description: "Google Gemini 4 Argon frontier reasoning model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-4-argon-extra", name: "Gemini 4 Argon (Extra Thinking)", provider: .gemini, badge: "THINKING", description: "Google Gemini 4 Argon with extra thinking budget", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-4-argon-high", name: "Gemini 4 Argon (High Thinking)", provider: .gemini, badge: "THINKING", description: "Google Gemini 4 Argon with high thinking budget", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-4-argon-medium", name: "Gemini 4 Argon (Medium Thinking)", provider: .gemini, badge: "THINKING", description: "Google Gemini 4 Argon with medium thinking budget", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-4-argon-low", name: "Gemini 4 Argon (Low Thinking)", provider: .gemini, badge: "FAST", description: "Google Gemini 4 Argon fast low-thinking tier", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-3.8-pro", name: "Gemini 3.8 Pro", provider: .gemini, badge: "PRO", description: "Google Gemini 3.8 Pro reasoning & coding model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-3.8-flash-tiered", name: "Gemini 3.8 Flash (Ultra)", provider: .gemini, badge: "FLAGSHIP", description: "Google AI Ultra Gemini 3.8 Flash high-speed agent model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-3.8-flash-high", name: "Gemini 3.8 Flash (High Thinking)", provider: .gemini, badge: "THINKING", description: "Google Gemini 3.8 Flash with extended thinking", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-3.8-flash", name: "Gemini 3.8 Flash", provider: .gemini, badge: "FAST", description: "Google Gemini 3.8 Flash high-speed model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-3.7-pro", name: "Gemini 3.7 Pro", provider: .gemini, badge: "PRO", description: "Google Gemini 3.7 Pro model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-3.7-flash", name: "Gemini 3.7 Flash", provider: .gemini, badge: "FAST", description: "Google Gemini 3.7 Flash model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-3.6-pro", name: "Gemini 3.6 Pro", provider: .gemini, badge: "PRO", description: "Google Gemini 3.6 Pro model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-3.6-flash", name: "Gemini 3.6 Flash", provider: .gemini, badge: "FAST", description: "Google Gemini 3.6 Flash model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-3.5-pro", name: "Gemini 3.5 Pro", provider: .gemini, badge: "PRO", description: "Google Gemini 3.5 Pro model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-3.5-flash", name: "Gemini 3.5 Flash", provider: .gemini, badge: "FAST", description: "Google Gemini 3.5 Flash model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-3.5-flash-lite", name: "Gemini 3.5 Flash Lite", provider: .gemini, badge: "FAST", description: "Google Gemini 3.5 Flash Lite subscription model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-3.1-pro-preview", name: "Gemini 3.1 Pro Preview", provider: .gemini, badge: "PRO", description: "Google Gemini 3.1 Pro Preview model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-3.1-pro-high", name: "Gemini 3.1 Pro (High Thinking)", provider: .gemini, badge: "THINKING", description: "Google Gemini 3.1 Pro High Thinking model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-3.1-flash-lite", name: "Gemini 3.1 Flash Lite", provider: .gemini, badge: "FAST", description: "Google Gemini 3.1 Flash Lite model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-3-flash", name: "Gemini 3 Flash", provider: .gemini, badge: "FAST", description: "Google Gemini 3 Flash subscription model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-2.5-pro", name: "Gemini 2.5 Pro", provider: .gemini, badge: "PRO", description: "Google Gemini 2.5 Pro reasoning model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-2.5-flash", name: "Gemini 2.5 Flash", provider: .gemini, badge: "FAST", description: "Google Gemini 2.5 Flash high-speed agent model", aiProviderID: "gemini"),
                SubscriptionModelInfo(modelID: "gemini-2.5-flash-lite", name: "Gemini 2.5 Flash Lite", provider: .gemini, badge: "FAST", description: "Google Gemini 2.5 Flash Lite high-quota model", aiProviderID: "gemini")
            ]
        case .deepseek:
            return [
                SubscriptionModelInfo(modelID: "deepseek-flash", name: "DeepSeek V4.1 Flash", provider: .deepseek, badge: "FAST", description: "DeepSeek V4.1 Flash high-speed model", aiProviderID: "deepseek"),
                SubscriptionModelInfo(modelID: "deepseek-v4-pro", name: "DeepSeek V4 Pro", provider: .deepseek, badge: "FLAGSHIP", description: "DeepSeek V4 Pro flagship model", aiProviderID: "deepseek"),
                SubscriptionModelInfo(modelID: "deepseek-v3.2", name: "DeepSeek V3.2", provider: .deepseek, badge: "CHAT", description: "DeepSeek V3.2 coding & reasoning model", aiProviderID: "deepseek"),
                SubscriptionModelInfo(modelID: "deepseek-chat", name: "DeepSeek V3 Chat", provider: .deepseek, badge: "CHAT", description: "DeepSeek V3 general coding & chat model", aiProviderID: "deepseek"),
                SubscriptionModelInfo(modelID: "deepseek-reasoner", name: "DeepSeek R1 Reasoner", provider: .deepseek, badge: "REASONING", description: "DeepSeek R1 deep reasoning model", aiProviderID: "deepseek")
            ]
        case .copilot:
            return [
                SubscriptionModelInfo(modelID: "auto", name: "Copilot Auto (GPT-4.1)", provider: .copilot, badge: "AUTO", description: "GitHub Copilot fast coding router", aiProviderID: "copilot"),
                SubscriptionModelInfo(modelID: "gpt-4.1", name: "GPT-4.1 (Copilot)", provider: .copilot, badge: "CODE", description: "OpenAI GPT-4.1 via GitHub Copilot", aiProviderID: "copilot"),
                SubscriptionModelInfo(modelID: "gpt-4o", name: "GPT-4o (Copilot)", provider: .copilot, badge: "FAST", description: "OpenAI GPT-4o via GitHub Copilot", aiProviderID: "copilot"),
                SubscriptionModelInfo(modelID: "gpt-4o-mini", name: "GPT-4o Mini (Copilot)", provider: .copilot, badge: "FAST", description: "OpenAI GPT-4o Mini via GitHub Copilot", aiProviderID: "copilot"),
                SubscriptionModelInfo(modelID: "claude-sonnet-5.5", name: "Claude Sonnet 5.5 (Copilot Pro+)", provider: .copilot, badge: "AGENT", description: "Anthropic Claude Sonnet 5.5 via GitHub Copilot", aiProviderID: "copilot"),
                SubscriptionModelInfo(modelID: "claude-opus-5.5", name: "Claude Opus 5.5 (Copilot Pro+)", provider: .copilot, badge: "FLAGSHIP", description: "Anthropic Claude Opus 5.5 via GitHub Copilot", aiProviderID: "copilot"),
                SubscriptionModelInfo(modelID: "claude-fable-5.1", name: "Claude Fable 5.1 (Copilot Pro+)", provider: .copilot, badge: "FLAGSHIP", description: "Anthropic Claude Fable 5.1 via GitHub Copilot", aiProviderID: "copilot"),
                SubscriptionModelInfo(modelID: "claude-haiku-4.5", name: "Claude Haiku 4.5 (Copilot)", provider: .copilot, badge: "FAST", description: "Anthropic Claude Haiku 4.5 via GitHub Copilot", aiProviderID: "copilot"),
                SubscriptionModelInfo(modelID: "gemini-4-argon", name: "Gemini 4 Argon (Copilot Pro+)", provider: .copilot, badge: "PRO", description: "Google Gemini 4 Argon via GitHub Copilot", aiProviderID: "copilot")
            ]
        case .glm:
            return [
                SubscriptionModelInfo(modelID: "glm-5.3-flash", name: "GLM 5.3 Flash", provider: .glm, badge: "FAST", description: "Zhipu GLM-5.3 Flash high-speed model", aiProviderID: "glm"),
                SubscriptionModelInfo(modelID: "glm-5.3", name: "GLM 5.3", provider: .glm, badge: "FLAGSHIP", description: "Zhipu GLM-5.3 flagship model", aiProviderID: "glm"),
                SubscriptionModelInfo(modelID: "glm-5.2", name: "GLM 5.2", provider: .glm, badge: "FLAGSHIP", description: "Zhipu GLM-5.2 coding & reasoning model", aiProviderID: "glm"),
                SubscriptionModelInfo(modelID: "glm-5", name: "GLM 5", provider: .glm, badge: "CHAT", description: "Zhipu GLM-5 model", aiProviderID: "glm"),
                SubscriptionModelInfo(modelID: "glm-4.7", name: "GLM 4.7", provider: .glm, badge: "CHAT", description: "Zhipu GLM-4.7 model", aiProviderID: "glm"),
                SubscriptionModelInfo(modelID: "glm-4.5-air", name: "GLM 4.5 Air", provider: .glm, badge: "BALANCED", description: "Zhipu GLM-4.5 Air balanced model", aiProviderID: "glm")
            ]
        case .openrouter:
            return [
                SubscriptionModelInfo(modelID: "openrouter/auto", name: "OpenRouter Auto Router", provider: .openrouter, badge: "AUTO", description: "OpenRouter smart routing across 300+ models", aiProviderID: "openrouter"),
                SubscriptionModelInfo(modelID: "deepseek/deepseek-chat-v3-0324:free", name: "DeepSeek V3 (Free)", provider: .openrouter, badge: "FREE", description: "Free DeepSeek V3 via OpenRouter", aiProviderID: "openrouter"),
                SubscriptionModelInfo(modelID: "deepseek/deepseek-r1:free", name: "DeepSeek R1 (Free)", provider: .openrouter, badge: "FREE", description: "Free DeepSeek R1 reasoning via OpenRouter", aiProviderID: "openrouter"),
                SubscriptionModelInfo(modelID: "qwen/qwen3-coder:free", name: "Qwen3 Coder (Free)", provider: .openrouter, badge: "FREE", description: "Free Qwen3 Coder via OpenRouter", aiProviderID: "openrouter"),
                SubscriptionModelInfo(modelID: "anthropic/claude-sonnet-4", name: "Claude Sonnet 4 (OpenRouter)", provider: .openrouter, badge: "AGENT", description: "Anthropic Claude Sonnet 4 via OpenRouter", aiProviderID: "openrouter"),
                SubscriptionModelInfo(modelID: "google/gemini-2.5-pro", name: "Gemini 2.5 Pro (OpenRouter)", provider: .openrouter, badge: "PRO", description: "Google Gemini 2.5 Pro via OpenRouter", aiProviderID: "openrouter")
            ]
        case .groq:
            return [
                SubscriptionModelInfo(modelID: "llama-3.3-70b-versatile", name: "Llama 3.3 70B Versatile (LPU)", provider: .groq, badge: "FAST", description: "Groq LPU ultra-fast Llama 3.3 70B", aiProviderID: "groq"),
                SubscriptionModelInfo(modelID: "deepseek-r1-distill-llama-70b", name: "DeepSeek R1 Distill Llama 70B (LPU)", provider: .groq, badge: "REASONING", description: "Groq LPU DeepSeek R1 reasoning", aiProviderID: "groq"),
                SubscriptionModelInfo(modelID: "qwen-qwq-32b", name: "Qwen QwQ 32B Reasoning (LPU)", provider: .groq, badge: "REASONING", description: "Groq LPU Qwen QwQ 32B reasoning", aiProviderID: "groq"),
                SubscriptionModelInfo(modelID: "llama-3.1-8b-instant", name: "Llama 3.1 8B Instant (LPU)", provider: .groq, badge: "FAST", description: "Groq LPU 1000+ tok/s Llama 3.1 8B", aiProviderID: "groq")
            ]
        case .mistral:
            return [
                SubscriptionModelInfo(modelID: "codestral-latest", name: "Codestral (Latest)", provider: .mistral, badge: "CODE", description: "Mistral Codestral code generation & FIM model", aiProviderID: "mistral"),
                SubscriptionModelInfo(modelID: "devstral-medium-latest", name: "Devstral Medium (SWE Agent)", provider: .mistral, badge: "AGENT", description: "Mistral Devstral autonomous software engineering model", aiProviderID: "mistral"),
                SubscriptionModelInfo(modelID: "mistral-large-latest", name: "Mistral Large (Latest)", provider: .mistral, badge: "FLAGSHIP", description: "Mistral Large flagship reasoning model", aiProviderID: "mistral"),
                SubscriptionModelInfo(modelID: "magistral-medium-latest", name: "Magistral Medium (Reasoning)", provider: .mistral, badge: "REASONING", description: "Mistral Magistral chain-of-thought reasoning", aiProviderID: "mistral")
            ]
        case .kimi:
            return [
                SubscriptionModelInfo(modelID: "kimi-k2.5", name: "Kimi K2.5 Flagship", provider: .kimi, badge: "FLAGSHIP", description: "Moonshot Kimi K2.5 256K context model", aiProviderID: "kimi"),
                SubscriptionModelInfo(modelID: "kimi-k2-0905-preview", name: "Kimi K2 Coding Preview", provider: .kimi, badge: "CODE", description: "Moonshot Kimi K2 agentic coding model", aiProviderID: "kimi"),
                SubscriptionModelInfo(modelID: "kimi-thinking-preview", name: "Kimi Thinking Preview", provider: .kimi, badge: "REASONING", description: "Moonshot Kimi deep reasoning model", aiProviderID: "kimi")
            ]
        case .perplexity:
            return [
                SubscriptionModelInfo(modelID: "sonar-reasoning-pro", name: "Sonar Reasoning Pro (Live Web)", provider: .perplexity, badge: "SEARCH", description: "Perplexity Sonar Pro with real-time web search & citations", aiProviderID: "perplexity"),
                SubscriptionModelInfo(modelID: "sonar-pro", name: "Sonar Pro (Live Web)", provider: .perplexity, badge: "SEARCH", description: "Perplexity Sonar Pro grounded web search", aiProviderID: "perplexity"),
                SubscriptionModelInfo(modelID: "sonar-deep-research", name: "Sonar Deep Research", provider: .perplexity, badge: "REASONING", description: "Perplexity multi-step autonomous web research", aiProviderID: "perplexity")
            ]
        case .perch:
            return [
                SubscriptionModelInfo(modelID: "perch-1-pro", name: "Perch 1 Pro Flagship", provider: .perch, badge: "FLAGSHIP", description: "Perch AI flagship coding & multi-step reasoning model", aiProviderID: "perch"),
                SubscriptionModelInfo(modelID: "perch-coder-v2", name: "Perch Coder v2 (Autonomous SWE)", provider: .perch, badge: "CODE", description: "Perch AI autonomous software engineering & repository agent", aiProviderID: "perch"),
                SubscriptionModelInfo(modelID: "perch-1-fast", name: "Perch 1 Fast (Low-Latency)", provider: .perch, badge: "FAST", description: "Perch AI ultra-low-latency streaming assistant", aiProviderID: "perch"),
                SubscriptionModelInfo(modelID: "perch-reasoning-r1", name: "Perch Reasoning R1", provider: .perch, badge: "REASONING", description: "Perch AI deep chain-of-thought reasoning model", aiProviderID: "perch")
            ]
        case .tokenme:
            return [
                SubscriptionModelInfo(modelID: "deepseek-ai/deepseek-v4-flash-0731", name: "DeepSeek V4 Flash 0731 (TokenMe • 1M)", provider: .tokenme, badge: "FAST", description: "TokenMe (9ARM) Thai GPU inference — DeepSeek V4 Flash 0731 (1M context, zero prompt retention)", aiProviderID: "tokenme"),
                SubscriptionModelInfo(modelID: "unsloth/qwen3.8-27b-nvfp4", name: "Qwen 3.8 27B NVFP4 (TokenMe • Vision)", provider: .tokenme, badge: "NVFP4", description: "TokenMe (9ARM) Blackwell NVFP4 Qwen 3.8 27B coding, reasoning & vision (256K context)", aiProviderID: "tokenme"),
                SubscriptionModelInfo(modelID: "google/gemma-4-31b-it", name: "Gemma 4 31B IT (TokenMe • Vision)", provider: .tokenme, badge: "VISION", description: "TokenMe (9ARM) Google Gemma 4 31B Instruct multimodal model (256K context)", aiProviderID: "tokenme")
            ]
        case .typhoon:
            return [
                SubscriptionModelInfo(modelID: "typhoon-v2.5-30b-a3b-instruct", name: "Typhoon v2.5 30B A3B Instruct", provider: .typhoon, badge: "THAI", description: "SCB 10X Typhoon v2.5 30B sovereign Thai LLM", aiProviderID: "typhoon")
            ]
        case .qwen:
            return [
                SubscriptionModelInfo(modelID: "qwen3-coder-plus", name: "Qwen3 Coder Plus", provider: .qwen, badge: "CODE", description: "Alibaba Qwen3 Coder Plus flagship coding agent", aiProviderID: "qwen"),
                SubscriptionModelInfo(modelID: "qwen3-235b-a22b", name: "Qwen3 235B A22B Flagship", provider: .qwen, badge: "FLAGSHIP", description: "Alibaba Qwen3 235B MoE flagship model", aiProviderID: "qwen"),
                SubscriptionModelInfo(modelID: "qwq-plus", name: "QwQ Plus (Reasoning)", provider: .qwen, badge: "REASONING", description: "Alibaba QwQ Plus deep reasoning model", aiProviderID: "qwen"),
                SubscriptionModelInfo(modelID: "qwen-max-latest", name: "Qwen Max (Latest)", provider: .qwen, badge: "PRO", description: "Alibaba Qwen Max model", aiProviderID: "qwen")
            ]
        case .grok:
            return [
                SubscriptionModelInfo(modelID: "grok-4", name: "Grok 4 Flagship", provider: .grok, badge: "FLAGSHIP", description: "xAI Grok 4 frontier reasoning & coding model", aiProviderID: "grok"),
                SubscriptionModelInfo(modelID: "grok-3", name: "Grok 3", provider: .grok, badge: "PRO", description: "xAI Grok 3 model", aiProviderID: "grok"),
                SubscriptionModelInfo(modelID: "grok-3-mini", name: "Grok 3 Mini (Reasoning)", provider: .grok, badge: "REASONING", description: "xAI Grok 3 Mini fast reasoning model", aiProviderID: "grok")
            ]
        case .cerebras:
            return [
                SubscriptionModelInfo(modelID: "qwen-3-coder-480b", name: "Qwen 3 Coder 480B (Wafer-Scale)", provider: .cerebras, badge: "CODE", description: "Cerebras 2,000+ tok/s Qwen 3 Coder 480B", aiProviderID: "cerebras"),
                SubscriptionModelInfo(modelID: "qwen-3-235b-a22b", name: "Qwen 3 235B A22B (Wafer-Scale)", provider: .cerebras, badge: "FLAGSHIP", description: "Cerebras Wafer-Scale Qwen 3 235B", aiProviderID: "cerebras"),
                SubscriptionModelInfo(modelID: "llama-3.3-70b", name: "Llama 3.3 70B (Wafer-Scale)", provider: .cerebras, badge: "FAST", description: "Cerebras Wafer-Scale Llama 3.3 70B", aiProviderID: "cerebras")
            ]
        case .together:
            return [
                SubscriptionModelInfo(modelID: "deepseek-ai/DeepSeek-V3", name: "DeepSeek V3 (Together)", provider: .together, badge: "FLAGSHIP", description: "DeepSeek V3 on Together AI Cloud", aiProviderID: "together"),
                SubscriptionModelInfo(modelID: "deepseek-ai/DeepSeek-R1", name: "DeepSeek R1 (Together)", provider: .together, badge: "REASONING", description: "DeepSeek R1 on Together AI Cloud", aiProviderID: "together"),
                SubscriptionModelInfo(modelID: "Qwen/Qwen3-235B-A22B-fp8-tput", name: "Qwen3 235B FP8 (Together)", provider: .together, badge: "FAST", description: "Qwen3 235B high-throughput on Together AI", aiProviderID: "together")
            ]
        case .fireworks:
            return [
                SubscriptionModelInfo(modelID: "accounts/fireworks/models/deepseek-v3", name: "DeepSeek V3 (Fireworks)", provider: .fireworks, badge: "FLAGSHIP", description: "DeepSeek V3 on Fireworks FireAttention", aiProviderID: "fireworks"),
                SubscriptionModelInfo(modelID: "accounts/fireworks/models/deepseek-r1", name: "DeepSeek R1 (Fireworks)", provider: .fireworks, badge: "REASONING", description: "DeepSeek R1 on Fireworks FireAttention", aiProviderID: "fireworks"),
                SubscriptionModelInfo(modelID: "accounts/fireworks/models/qwen3-235b-a22b", name: "Qwen3 235B A22B (Fireworks)", provider: .fireworks, badge: "CODE", description: "Qwen3 235B on Fireworks AI", aiProviderID: "fireworks")
            ]
        case .minimax:
            return [
                SubscriptionModelInfo(modelID: "MiniMax-M2.7", name: "MiniMax M2.7 Flagship", provider: .minimax, badge: "FLAGSHIP", description: "MiniMax M2.7 1M-context coding & agent model", aiProviderID: "minimax"),
                SubscriptionModelInfo(modelID: "MiniMax-M1", name: "MiniMax M1 Reasoning (1M Context)", provider: .minimax, badge: "REASONING", description: "MiniMax M1 hybrid-attention reasoning model", aiProviderID: "minimax"),
                SubscriptionModelInfo(modelID: "MiniMax-Text-01", name: "MiniMax Text 01 (4M Context)", provider: .minimax, badge: "CHAT", description: "MiniMax Text 01 ultra-long context model", aiProviderID: "minimax")
            ]
        case .nvidia:
            return [
                SubscriptionModelInfo(modelID: "deepseek-ai/deepseek-r1", name: "DeepSeek R1 (NVIDIA NIM)", provider: .nvidia, badge: "REASONING", description: "DeepSeek R1 on NVIDIA NIM TensorRT-LLM", aiProviderID: "nvidia"),
                SubscriptionModelInfo(modelID: "nvidia/llama-3.1-nemotron-ultra-253b-v1", name: "Nemotron Ultra 253B (NVIDIA NIM)", provider: .nvidia, badge: "FLAGSHIP", description: "NVIDIA Llama 3.1 Nemotron Ultra 253B", aiProviderID: "nvidia"),
                SubscriptionModelInfo(modelID: "qwen/qwen3-235b-a22b", name: "Qwen3 235B A22B (NVIDIA NIM)", provider: .nvidia, badge: "CODE", description: "Qwen3 235B on NVIDIA NIM", aiProviderID: "nvidia")
            ]
        }
    }

    public var availableModels: [String] {
        return modelInfos.map(\.modelID)
    }
    
    public var webLoginURL: URL {
        switch self {
        case .aipass: return URL(string: "https://de.aipass.net/sign-in?redirect_to=%2Fchat")!
        case .thai_gemini_enterprise:
            return VertexAISearchWebBridge.parseConfig(from: nil).activeURL
        case .chatgpt: return URL(string: "https://chatgpt.com")!
        case .claude: return URL(string: "https://claude.ai/login")!
        case .gemini: return URL(string: "https://gemini.google.com")!
        case .deepseek: return URL(string: "https://platform.deepseek.com/api_keys")!
        case .copilot: return URL(string: "https://github.com/login/device")!
        case .glm: return URL(string: "https://bigmodel.cn/usercenter/proj-mgmt/apikeys")!
        case .openrouter: return URL(string: "https://openrouter.ai/settings/keys")!
        case .groq: return URL(string: "https://console.groq.com/keys")!
        case .mistral: return URL(string: "https://console.mistral.ai/api-keys")!
        case .kimi: return URL(string: "https://platform.moonshot.ai/console/api-keys")!
        case .perplexity: return URL(string: "https://www.perplexity.ai/settings/api")!
        case .perch: return URL(string: "https://perchcode.dev")!
        case .tokenme: return URL(string: "https://www.tokenme.limited/login")!
        case .typhoon: return URL(string: "https://playground.opentyphoon.ai/settings/api-key")!
        case .qwen: return URL(string: "https://bailian.console.aliyun.com/?apiKey=1")!
        case .grok: return URL(string: "https://console.x.ai")!
        case .cerebras: return URL(string: "https://cloud.cerebras.ai")!
        case .together: return URL(string: "https://api.together.xyz/settings/api-keys")!
        case .fireworks: return URL(string: "https://fireworks.ai/account/api-keys")!
        case .minimax: return URL(string: "https://platform.minimax.io/user-center/basic-information/interface-key")!
        case .nvidia: return URL(string: "https://build.nvidia.com")!
        }
    }
    
    public var tokenHelpTitle: String {
        switch self {
        case .aipass: return "How to get TH-AI Passport Session Cookie"
        case .thai_gemini_enterprise: return "How to connect Thai AI Gemini Enterprise (vertexaisearch.cloud.google)"
        case .chatgpt: return "How to get ChatGPT Token"
        case .claude: return "How to get Claude Token"
        case .gemini: return "How to get Gemini Cookie"
        case .deepseek: return "How to get DeepSeek Token"
        case .copilot: return "How to get Copilot Token"
        case .glm: return "How to get GLM Token"
        case .openrouter: return "How to connect OpenRouter Web / Free Tier"
        case .groq: return "How to connect GroqCloud Developer Tier"
        case .mistral: return "How to connect Mistral Le Chat Pro / Console"
        case .kimi: return "How to connect Moonshot Kimi Web / Console"
        case .perplexity: return "How to connect Perplexity Pro / Sonar"
        case .perch: return "How to connect Perch AI (Web / CLI / API)"
        case .tokenme: return "How to connect TokenMe (9ARM — tokenme.limited)"
        case .typhoon: return "How to connect SCB 10X Typhoon Playground"
        case .qwen: return "How to connect Alibaba Qwen / DashScope"
        case .grok: return "How to connect xAI SuperGrok Console"
        case .cerebras: return "How to connect Cerebras Cloud Free Tier"
        case .together: return "How to connect Together AI Web Cloud"
        case .fireworks: return "How to connect Fireworks AI Web Console"
        case .minimax: return "How to connect MiniMax M2.7 / Hailuo Web"
        case .nvidia: return "How to connect NVIDIA NIM Developer Program"
        }
    }
    
    public var tokenGuideSteps: [String] {
        switch self {
        case .aipass:
            return [
                "1. Click '1-Click Sign In (Auto-Detect)' to log in at de.aipass.net/chat (captures HttpOnly cookie automatically).",
                "2. Or open DevTools (⌥⌘I) on de.aipass.net → Application → Cookies → copy '__Secure-ai_passport_auth.session_token'.",
                "3. Or right-click any request in Network tab → 'Copy as cURL' and paste directly below."
            ]
        case .thai_gemini_enterprise:
            return [
                "1. Click '1-Click Sign In (Auto-Detect)' to sign in at vertexaisearch.cloud.google/us/home/cid/1b5ab175-0783-4463-8a33-b61845396a2b.",
                "2. Or paste your session URL (https://vertexaisearch.cloud.google/us/home/cid/.../r/session/...?csesidx=...) directly below.",
                "3. Or right-click any request in DevTools Network tab → 'Copy as cURL' and paste below."
            ]
        case .chatgpt:
            return [
                "1. Click 'Open Web Portal' to sign in to chatgpt.com",
                "2. Press ⌥⌘I (DevTools) → Application → Cookies (chatgpt.com)",
                "3. Copy value of '__Secure-next-auth.session-token' or run `codex login` in Terminal and click 'Auto-detect CLI Auth'."
            ]
        case .claude:
            return [
                "1. Log in to claude.ai in browser or install Claude Code (`npm i -g @anthropic-ai/claude-code`)",
                "2. If using Claude Code, run `claude login` in Terminal then click 'Auto-detect CLI Auth'.",
                "3. Or in browser DevTools → Application → Cookies → copy 'sessionKey'."
            ]
        case .gemini:
            return [
                "1. Click '1-Click Sign In' and tap 'Sign in with Google Browser (Official OAuth)' for zero-cost Code Assist access.",
                "2. Or run `gemini` / `agy` login in Terminal and click 'Auto-detect & Verify CLI Auth'."
            ]
        case .deepseek:
            return [
                "1. Click '1-Click Sign In' to open platform.deepseek.com/api_keys and copy your `sk-...` key (or connect TH-AI Passport for free DeepSeek V4 Flash).",
                "2. Note: chat.deepseek.com web uses anti-bot PoW and cannot be called without a platform/subscription token."
            ]
        case .copilot:
            return [
                "1. Open Terminal and run `gh auth login` with GitHub Copilot access.",
                "2. Click 'Auto-detect CLI Auth' above to import automatically.",
                "3. Or paste your personal access token (PAT) with copilot scopes."
            ]
        case .glm:
            return [
                "1. Go to bigmodel.cn/usercenter/proj-mgmt/apikeys",
                "2. Sign in with your subscription account.",
                "3. Copy your User/Authorization Token and paste below."
            ]
        case .openrouter:
            return [
                "1. Click '1-Click Sign In' to open openrouter.ai/settings/keys and sign in with Google/GitHub.",
                "2. Create a key (free models require 0 credits) — MicroCode auto-detects `sk-or-v1-...` on screen or you can paste it below."
            ]
        case .groq:
            return [
                "1. Click '1-Click Sign In' to open console.groq.com/keys.",
                "2. Generate a free GroqCloud key (`gsk_...`) — MicroCode auto-captures it or you can paste it below."
            ]
        case .mistral:
            return [
                "1. Click '1-Click Sign In' to open console.mistral.ai/api-keys.",
                "2. Copy your La Plateforme / Codestral token and paste it below."
            ]
        case .kimi:
            return [
                "1. Click '1-Click Sign In' to open platform.moonshot.ai/console/api-keys.",
                "2. Generate a Kimi key (`sk-...`) and paste it below."
            ]
        case .perplexity:
            return [
                "1. Click '1-Click Sign In' to open perplexity.ai/settings/api (Perplexity Pro includes $5/mo free Sonar credits).",
                "2. Copy your `pplx-...` token — MicroCode auto-detects it or you can paste it below."
            ]
        case .perch:
            return [
                "1. Click '1-Click Sign In' to open perchcode.dev or your Perch AI console.",
                "2. Copy your Perch AI token (`perch-...` or `sk-...`) and paste it below."
            ]
        case .tokenme:
            return [
                "1. Click '1-Click Sign In' to open tokenme.limited Console → API keys.",
                "2. Copy your TOKENME_API_KEY — MicroCode auto-captures it on Copy, or paste it below (also supports TOKENME_API_KEY env var)."
            ]
        case .typhoon:
            return [
                "1. Click '1-Click Sign In' to open playground.opentyphoon.ai/settings/api-key.",
                "2. Sign in and create or copy your SCB 10X Typhoon `sk-...` key — MicroCode auto-captures it on Copy, or paste it below."
            ]
        case .qwen:
            return [
                "1. Click '1-Click Sign In' to open Alibaba Cloud ModelStudio / DashScope.",
                "2. Copy your `sk-...` DashScope token and paste it below."
            ]
        case .grok:
            return [
                "1. Click '1-Click Sign In' to open console.x.ai and sign in with your X / SuperGrok account.",
                "2. Create an `xai-...` token — MicroCode auto-detects it or you can paste it below."
            ]
        case .cerebras:
            return [
                "1. Click '1-Click Sign In' to open cloud.cerebras.ai (Free 1M tokens/day tier).",
                "2. Copy your `csk-...` token — MicroCode auto-detects it or you can paste it below."
            ]
        case .together:
            return [
                "1. Click '1-Click Sign In' to open api.together.xyz/settings/api-keys.",
                "2. Copy your Together AI token and paste it below."
            ]
        case .fireworks:
            return [
                "1. Click '1-Click Sign In' to open fireworks.ai/account/api-keys.",
                "2. Copy your `fw_...` token — MicroCode auto-detects it or you can paste it below."
            ]
        case .minimax:
            return [
                "1. Click '1-Click Sign In' to open platform.minimax.io.",
                "2. Copy your MiniMax Coding Plan / Interface key and paste it below."
            ]
        case .nvidia:
            return [
                "1. Click '1-Click Sign In' to open build.nvidia.com and click 'Get API Key'.",
                "2. Copy your `nvapi-...` token — MicroCode auto-detects it or you can paste it below."
            ]
        }
    }
    
    public var consoleExtractionSnippet: String {
        switch self {
        case .aipass:
            return "__Secure-ai_passport_auth.session_token (Application → Cookies → https://de.aipass.net)"
        case .thai_gemini_enterprise:
            return "https://vertexaisearch.cloud.google/us/home/cid/1b5ab175-0783-4463-8a33-b61845396a2b"
        case .chatgpt:
            return "(() => { const c = document.cookie.split('; '); const d = c.find(r => r.startsWith('__Secure-next-auth.session-token='))?.split('=')[1]; if (d) return d; const chunks = c.filter(r => r.trim().startsWith('__Secure-next-auth.session-token.')).sort().map(r => r.split('=')[1]).join(''); return chunks || localStorage.getItem('accessToken') || ''; })()"
        case .claude:
            return "document.cookie.split('; ').find(r => r.startsWith('sessionKey='))?.split('=')[1] || ''"
        case .gemini:
            return "document.cookie.split('; ').find(r => r.startsWith('__Secure-1PSID='))?.split('=')[1] || ''"
        case .deepseek:
            return "JSON.parse(localStorage.getItem('userToken') || '{}')?.value || localStorage.getItem('userToken') || ''"
        case .copilot:
            return "gh auth token"
        case .glm:
            return "localStorage.getItem('token') || ''"
        case .openrouter:
            return "https://openrouter.ai/settings/keys (sk-or-v1-...)"
        case .groq:
            return "https://console.groq.com/keys (gsk_...)"
        case .mistral:
            return "https://console.mistral.ai/api-keys"
        case .kimi:
            return "https://platform.moonshot.ai/console/api-keys"
        case .perplexity:
            return "https://www.perplexity.ai/settings/api (pplx-...)"
        case .perch:
            return "https://perchcode.dev (perch-...)"
        case .tokenme:
            return "https://www.tokenme.limited/login (Console → API keys → Copy TOKENME_API_KEY)"
        case .typhoon:
            return "https://playground.opentyphoon.ai/settings/api-key (sk-...)"
        case .qwen:
            return "https://bailian.console.aliyun.com/?apiKey=1"
        case .grok:
            return "https://console.x.ai (xai-...)"
        case .cerebras:
            return "https://cloud.cerebras.ai (csk-...)"
        case .together:
            return "https://api.together.xyz/settings/api-keys"
        case .fireworks:
            return "https://fireworks.ai/account/api-keys (fw_...)"
        case .minimax:
            return "https://platform.minimax.io/user-center/basic-information/interface-key"
        case .nvidia:
            return "https://build.nvidia.com (nvapi-...)"
        }
    }
    
    public var helpInstruction: String {
        switch self {
        case .aipass:
            return "Uses your TH-AI Passport (de.aipass.net) account to access 35+ frontier models (Claude 5.5, GPT-6, Gemini 4/3.8, DeepSeek V4, GLM 5.3, Grok 4.7, Typhoon 2.5)."
        case .thai_gemini_enterprise:
            return "Uses your Thai AI Gemini Enterprise (AiPASS.TH · vertexaisearch.cloud.google/us/home/cid/1b5ab175-0783-4463-8a33-b61845396a2b) workspace session for Gemini 4 Argon, Gemini Notebook, and Deep Research."
        case .chatgpt:
            return "Uses your ChatGPT Plus/Pro session or Codex CLI token. Zero API per-token charges."
        case .claude:
            return "Uses Claude Code CLI auth (~/.claude) or session token from claude.ai."
        case .gemini:
            return "Uses Gemini Advanced (Google One AI Premium) session cookie."
        case .deepseek:
            return "Uses DeepSeek Web chat session (DeepSeek V3 & R1 reasoning free/unlimited)."
        case .copilot:
            return "Uses GitHub Copilot CLI session (~/.config/gh) or token."
        case .glm:
            return "Uses Zhipu BigModel GLM-4 Plus membership token."
        case .openrouter:
            return "Uses OpenRouter Web account (includes free `:free` models + 300+ frontier models)."
        case .groq:
            return "Uses GroqCloud Developer account (free high-speed LPU tier for Llama 3.3, QwQ, DeepSeek R1)."
        case .mistral:
            return "Uses Mistral Le Chat Pro / La Plateforme account (Codestral & Devstral SWE Agent)."
        case .kimi:
            return "Uses Moonshot AI Kimi K2.5 Web / Developer console account."
        case .perplexity:
            return "Uses Perplexity Pro ($5/mo included Sonar credits) for real-time web-grounded reasoning."
        case .perch:
            return "Uses Perch AI Pro / Agent Hub account for agentic coding, repository analysis, and OpenAI-compatible inference."
        case .tokenme:
            return "Uses TokenMe (9ARM / Siam AI Cloud) API Subscription (api.tokenme.limited/api/v1) — zero prompt retention, DeepSeek V4 Flash 0731 & Qwen 3.8 27B NVFP4 + live model sync."
        case .typhoon:
            return "Uses SCB 10X OpenTyphoon Playground account for Thai sovereign LLM (Typhoon v2.5 30B A3B Instruct)."
        case .qwen:
            return "Uses Alibaba Cloud Qwen / DashScope account (Qwen3-Coder-Plus, Qwen3-235B, QwQ-Plus)."
        case .grok:
            return "Uses xAI SuperGrok / X Premium+ Developer console account (Grok 4 & Grok 3)."
        case .cerebras:
            return "Uses Cerebras Cloud Free Tier (1M free tokens/day at 2,000+ tok/sec on Wafer-Scale Engine)."
        case .together:
            return "Uses Together AI Web Cloud account for open-weights clusters (DeepSeek V3/R1, Qwen3, Llama 4)."
        case .fireworks:
            return "Uses Fireworks AI Web Console account for low-latency FireAttention models."
        case .minimax:
            return "Uses MiniMax Coding Plan / Open Platform account (MiniMax M2.7 & M1 1M-context)."
        case .nvidia:
            return "Uses NVIDIA NIM Developer Program (1,000+ free credits at build.nvidia.com)."
        }
    }
}

public struct SubscriptionAccount: Identifiable, Codable {
    public var id: String
    public var provider: SubscriptionProviderType
    public var emailOrUser: String
    public var sessionToken: String
    public var isValid: Bool
    public var source: String
    public var expiresAt: Date?
    public var lastVerified: Date
    public var rateLimitedUntil: Date?
    public var consecutiveFailures: Int?
    
    public var isCoolingDown: Bool {
        if let until = rateLimitedUntil, until > Date() {
            return true
        }
        return false
    }
    
    public var isHealthyNow: Bool {
        isValid && !sessionToken.isEmpty && (expiresAt.map { $0 > Date() } ?? true) && !isCoolingDown
    }
    
    public init(id: String = UUID().uuidString,
                provider: SubscriptionProviderType,
                emailOrUser: String,
                sessionToken: String,
                isValid: Bool = true,
                source: String = "Manual",
                expiresAt: Date? = nil,
                lastVerified: Date = Date(),
                rateLimitedUntil: Date? = nil,
                consecutiveFailures: Int? = nil) {
        self.id = id
        self.provider = provider
        self.emailOrUser = emailOrUser
        self.sessionToken = sessionToken
        self.isValid = isValid
        self.source = source
        self.expiresAt = expiresAt
        self.lastVerified = lastVerified
        self.rateLimitedUntil = rateLimitedUntil
        self.consecutiveFailures = consecutiveFailures
    }
}

public class SubscriptionAuthManager: ObservableObject {
    public static let shared = SubscriptionAuthManager()
    
    @Published public var activeProvider: SubscriptionProviderType = .chatgpt
    @Published public var accounts: [SubscriptionProviderType: SubscriptionAccount] = [:]
    /// Multi-account rotation ring per provider (allows stacking multiple Claude, Copilot, Groq, Cerebras, OpenRouter, or AiPass accounts)
    @Published public var accountPools: [SubscriptionProviderType: [SubscriptionAccount]] = [:]
    @Published public var isVerifying: Bool = false
    @Published public var detectedSessionCount: Int = 0
    @Published public var lastDetectionMessage: String = ""
    @Published public var lastFailoverBanner: String = ""
    
    private let userDefaultsKey = "microcode_subscription_accounts_v1"
    private let accountPoolsDefaultsKey = "microcode_subscription_pools_v1"
    private let poolLock = NSLock()
    
    private init() {
        // Restore the subscription the user last chose; other code writes this key but nothing read it back here.
        if let saved = UserDefaults.standard.string(forKey: "subscriptionActiveProvider"),
           let provider = SubscriptionProviderType(rawValue: saved) {
            activeProvider = provider
        }
        loadSavedAccounts()
        Task {
            await self.detectLocalCLISessions()
            await self.refreshSubscriptionModelLists()
        }
    }
    
    public func isConnected(_ provider: SubscriptionProviderType) -> Bool {
        if let pool = accountPools[provider], pool.contains(where: { $0.isValid && !$0.sessionToken.isEmpty && ($0.expiresAt.map { $0 > Date() } ?? true) }) {
            return true
        }
        guard let acc = accounts[provider] else { return false }
        return acc.isValid && !acc.sessionToken.isEmpty && (acc.expiresAt.map { $0 > Date() } ?? true)
    }
    
    /// Returns true if the provider has at least one connected, verified subscription account not currently in 429/529 cooldown.
    public func hasHealthyRoute(_ provider: SubscriptionProviderType) -> Bool {
        return nextHealthyAccount(for: provider) != nil
    }
    
    public var hasAnyConnected: Bool {
        return SubscriptionProviderType.allCases.contains { isConnected($0) }
    }
    
    public func connectedProviders() -> [SubscriptionProviderType] {
        return SubscriptionProviderType.allCases.filter { isConnected($0) }
    }
    
    /// Returns the next healthy (non-rate-limited, non-expired) account from the provider's multi-account ring.
    public func nextHealthyAccount(for provider: SubscriptionProviderType) -> SubscriptionAccount? {
        poolLock.lock()
        defer { poolLock.unlock() }
        if let active = accounts[provider], active.isHealthyNow {
            return active
        }
        if let pool = accountPools[provider], let healthy = pool.first(where: { $0.isHealthyNow }) {
            return healthy
        }
        return nil
    }
    
    /// Marks the matching account as rate-limited (429 / 5-hour quota cap) and rotates `accounts[provider]` to the next healthy account in the ring if available.
    @discardableResult
    public func markRateLimited(
        provider: SubscriptionProviderType,
        tokenOrAccountId: String? = nil,
        cooldownSeconds: TimeInterval = 180
    ) -> SubscriptionAccount? {
        poolLock.lock()
        let until = Date().addingTimeInterval(max(15, cooldownSeconds))
        var pool = accountPools[provider] ?? []
        if pool.isEmpty, let primary = accounts[provider] {
            pool = [primary]
        }
        for i in pool.indices {
            let matches: Bool
            if let needle = tokenOrAccountId, !needle.isEmpty {
                matches = (pool[i].id == needle || pool[i].sessionToken == needle)
            } else {
                matches = (pool[i].id == accounts[provider]?.id || pool[i].sessionToken == accounts[provider]?.sessionToken)
            }
            if matches {
                pool[i].rateLimitedUntil = until
                pool[i].consecutiveFailures = (pool[i].consecutiveFailures ?? 0) + 1
            }
        }
        let nextHealthy = pool.first(where: { $0.isHealthyNow })
        poolLock.unlock()
        
        let applyUpdate = {
            self.accountPools[provider] = pool
            if let nextHealthy {
                self.accounts[provider] = nextHealthy
                self.lastFailoverBanner = "Auto-rotated \(provider.shortLabel) to healthy account (\(nextHealthy.emailOrUser))."
            } else if var cur = self.accounts[provider] {
                cur.rateLimitedUntil = until
                self.accounts[provider] = cur
            }
            self.persistAccounts()
        }
        if Thread.isMainThread {
            applyUpdate()
        } else {
            DispatchQueue.main.async(execute: applyUpdate)
        }
        return nextHealthy
    }
    
    public func clearCooldown(for provider: SubscriptionProviderType, tokenOrAccountId: String? = nil) {
        poolLock.lock()
        var pool = accountPools[provider] ?? []
        for i in pool.indices {
            if tokenOrAccountId == nil || pool[i].id == tokenOrAccountId || pool[i].sessionToken == tokenOrAccountId {
                pool[i].rateLimitedUntil = nil
                pool[i].consecutiveFailures = 0
            }
        }
        poolLock.unlock()
        let applyClear = {
            if !pool.isEmpty {
                self.accountPools[provider] = pool
            }
            if var cur = self.accounts[provider] {
                cur.rateLimitedUntil = nil
                cur.consecutiveFailures = 0
                self.accounts[provider] = cur
            }
            self.persistAccounts()
        }
        if Thread.isMainThread {
            applyClear()
        } else {
            DispatchQueue.main.async(execute: applyClear)
        }
    }
    
    /// Resolves an authenticated local CLI binary path when a user connects Claude Pro/Max, ChatGPT Plus, or Gemini without a paid per-token API key.
    public func cliBridgeBinaryPath(for provider: SubscriptionProviderType) -> String? {
        switch provider {
        case .claude:
            if AIClient.hasLocalClaudeCodeOAuth(), let bin = ACPHostService.resolveAgentBinary(for: .claudeCode) {
                return bin
            }
            if AIClient.hasJetskiCodeAssistToken(fallbackToken: ""), let agyBin = ACPHostService.resolveAgentBinary(for: .agy) {
                return agyBin
            }
            return nil
        case .chatgpt:
            let codexAuth = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/auth.json")
            guard FileManager.default.fileExists(atPath: codexAuth.path) else { return nil }
            return ACPHostService.resolveAgentBinary(for: .codexEngine)
        case .gemini:
            if AIClient.hasJetskiCodeAssistToken(fallbackToken: ""), let agyBin = ACPHostService.resolveAgentBinary(for: .agy) {
                return agyBin
            }
            if AIClient.loadGoogleCodeAssistCredentials(fallbackToken: "") != nil {
                return ACPHostService.resolveAgentBinary(for: .geminiCLI)
            }
            return nil
        case .copilot:
            return isConnected(.copilot) ? ACPHostService.resolveAgentBinary(for: .githubCopilot) : nil
        case .qwen:
            return isConnected(.qwen) ? ACPHostService.resolveAgentBinary(for: .qwenCode) : nil
        default:
            return nil
        }
    }
    
    private static let modelCacheLock = NSLock()
    nonisolated(unsafe) private static var _cachedAllModelInfos: [SubscriptionModelInfo]?
    nonisolated(unsafe) private static var _cachedModelsByID: [String: [SubscriptionModelInfo]]?

    public static func invalidateModelInfoCache() {
        modelCacheLock.lock()
        _cachedAllModelInfos = nil
        _cachedModelsByID = nil
        modelCacheLock.unlock()
    }

    /// Live-fetched model lists keyed by subscription provider (read dynamically from the live store).
    public var liveModels: [SubscriptionProviderType: [SubscriptionModelInfo]] {
        SubscriptionProviderType.allLiveModelInfosSnapshot()
    }

    private static func currentAllModelInfos() -> [SubscriptionModelInfo] {
        modelCacheLock.lock()
        if let cached = _cachedAllModelInfos {
            modelCacheLock.unlock()
            return cached
        }
        modelCacheLock.unlock()
        let fresh = SubscriptionProviderType.allCases.flatMap { $0.modelInfos }
        let byID = Dictionary(grouping: fresh, by: { $0.modelID })
        modelCacheLock.lock()
        _cachedAllModelInfos = fresh
        _cachedModelsByID = byID
        modelCacheLock.unlock()
        return fresh
    }

    private static func currentModelsByID() -> [String: [SubscriptionModelInfo]] {
        modelCacheLock.lock()
        if let cached = _cachedModelsByID {
            modelCacheLock.unlock()
            return cached
        }
        modelCacheLock.unlock()
        _ = currentAllModelInfos()
        modelCacheLock.lock()
        let byID = _cachedModelsByID ?? [:]
        modelCacheLock.unlock()
        return byID
    }

    public func connectedModelInfos() -> [SubscriptionModelInfo] {
        return connectedProviders().flatMap { $0.modelInfos }
    }
    
    public func allModelInfos() -> [SubscriptionModelInfo] {
        return Self.currentAllModelInfos()
    }
    
    public func findModel(id: String, provider: SubscriptionProviderType? = nil) -> SubscriptionModelInfo? {
        guard let matches = Self.currentModelsByID()[id], !matches.isEmpty else {
            return nil
        }
        if let provider = provider {
            return matches.first(where: { $0.provider == provider })
        }
        if let active = matches.first(where: { $0.provider == activeProvider && isConnected($0.provider) }) {
            return active
        }
        if let connected = matches.first(where: { isConnected($0.provider) }) {
            return connected
        }
        return matches.first
    }
    
    public func getAccount(_ provider: SubscriptionProviderType) -> SubscriptionAccount? {
        if let healthy = nextHealthyAccount(for: provider) {
            return healthy
        }
        return accounts[provider] ?? accountPools[provider]?.first
    }
    
    public func token(for provider: SubscriptionProviderType) -> String? {
        return getAccount(provider)?.sessionToken
    }
    
    /// Returns the preferred local CLI engine (`claude`, `codex`, `agy`) when Subscription Mode has a web/CLI subscription without a direct API key.
    @MainActor
    public func preferredCLIEngine(for provider: SubscriptionProviderType, model: String) -> String? {
        let tok = (token(for: provider) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch provider {
        case .claude:
            if tok.hasPrefix("sk-ant-api") || tok.hasPrefix("codeassist_oauth:") {
                return nil
            }
            return cliBridgeBinaryPath(for: .claude)
        case .chatgpt:
            if tok.hasPrefix("sk-") || AIClient.loadCodexOAuthCredentials(fallbackToken: tok) != nil {
                return nil
            }
            return cliBridgeBinaryPath(for: .chatgpt)
        case .gemini:
            if tok.hasPrefix("AIzaSy") || tok.hasPrefix("codeassist_oauth:") || AIClient.loadGoogleCodeAssistCredentials(fallbackToken: tok) != nil {
                return nil
            }
            return cliBridgeBinaryPath(for: .gemini)
        default:
            return nil
        }
    }
    
    public static func setLiveModels(for provider: SubscriptionProviderType, models: [SubscriptionModelInfo], source: String? = nil) {
        SubscriptionProviderType.setLiveModels(for: provider, models: models, source: source)
    }

    public static func registerCustomSubscriptionModel(provider: SubscriptionProviderType, modelId: String) {
        SubscriptionProviderType.registerCustomSubscriptionModel(provider: provider, modelId: modelId)
    }

    // MARK: - Live Model Fetching & Sync
    @MainActor
    public func fetchLiveModels(for provider: SubscriptionProviderType) async {
        switch provider {
        case .copilot:
            await AIModelCatalog.shared.fetchLiveCopilotModels()
            let copilotStatus = AIModelCatalog.shared.status(for: "copilot")
            if !copilotStatus.isLive, let err = copilotStatus.lastError, !err.isEmpty {
                SubscriptionProviderType.recordLiveModelFailure(for: .copilot, message: err)
            }
        case .aipass:
            await AIModelCatalog.shared.fetchLiveAiPassModels()
            let aipassStatus = AIModelCatalog.shared.status(for: "aipass")
            if !aipassStatus.isLive, let err = aipassStatus.lastError, !err.isEmpty {
                SubscriptionProviderType.recordLiveModelFailure(for: .aipass, message: err)
            }
        case .thai_gemini_enterprise:
            // Curated Vertex AI Search / Agentspace agents: there is no model-list endpoint, so the built-in list
            // stays (badged OFFLINE) instead of being presented as live.
            SubscriptionProviderType.recordLiveModelFailure(for: provider, message: "no model-list endpoint for Agentspace agents")
        case .chatgpt:
            await fetchChatGPTSubscriptionModels()
        case .claude:
            await fetchClaudeSubscriptionModels()
        case .gemini:
            await fetchGeminiSubscriptionModels()
        default:
            // Fetch API-key-backed Subscription portals directly using the Subscription token & official endpoint,
            // strictly independent of `aiKeyMode` so BYOK and Subscription catalogs never cross-contaminate or fail.
            let tok = (token(for: provider) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tok.isEmpty else {
                SubscriptionProviderType.recordLiveModelFailure(for: provider, message: "No credentials configured")
                break
            }
            let outcome = await AIModelCatalog.fetchSubscriptionPortalModels(providerId: provider.aiProviderID, token: tok)
            switch outcome {
            case .live:
                applySubscriptionOutcome(outcome, to: provider, source: "\(AIModelCatalog.friendlyProviderName(provider.aiProviderID)) API")
            case .noListEndpoint:
                // Providers without `GET /models` (e.g. Perplexity, MiniMax) surface their curated official API list.
                if let fallback = AIModelCatalog.fallbackProviders.first(where: { $0.id == provider.aiProviderID }), !fallback.models.isEmpty {
                    let curated = fallback.models.map { m in
                        SubscriptionModelInfo(
                            modelID: m.id,
                            name: m.name,
                            provider: provider,
                            badge: "API",
                            description: "\(provider.displayName) official model: \(m.id)",
                            aiProviderID: provider.aiProviderID
                        )
                    }
                    Self.setLiveModels(for: provider, models: curated, source: "Curated Official API")
                } else {
                    SubscriptionProviderType.recordLiveModelFailure(for: provider, message: "no model-list endpoint")
                }
            default:
                applySubscriptionOutcome(outcome, to: provider, source: "\(AIModelCatalog.friendlyProviderName(provider.aiProviderID)) API")
            }
        }
        if UserDefaults.standard.string(forKey: "aiKeyMode") == "subscription", let appState = AppState.shared {
            revalidateSelection(appState: appState)
        }
    }

    /// Fetches only if this provider's live list is older than `maxAge` (used when a picker submenu opens).
    @MainActor
    public func refreshLiveModelsIfStale(for provider: SubscriptionProviderType, maxAge: TimeInterval = 60) {
        guard isConnected(provider) else { return }
        if let fetchedAt = SubscriptionProviderType.liveModelFetchedAtDate(for: provider),
           Date().timeIntervalSince(fetchedAt) < maxAge {
            return
        }
        Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            await self.fetchLiveModels(for: provider)
        }
    }

    /// Refreshes live model lists for all connected subscription providers.
    @MainActor
    public func refreshSubscriptionModelLists() async {
        for provider in connectedProviders() {
            await fetchLiveModels(for: provider)
        }
    }

    /// API-key-backed portals (DeepSeek, GLM, OpenRouter, …) use the same API as BYOK, so their live list is the
    /// catalog's list — copied only when that list is live, never padded with built-in IDs.
    @MainActor
    public func syncLiveModelsFromCatalog(for provider: SubscriptionProviderType) {
        guard provider.isAPIKeyBackedPortal, isConnected(provider) else { return }
        guard (UserDefaults.standard.string(forKey: "aiKeyMode") ?? "direct") == "subscription" else { return }
        let catalog = AIModelCatalog.shared
        let catalogProviderId = provider.aiProviderID
        guard catalog.status(for: catalogProviderId).isLive, let catalogProv = catalog.provider(catalogProviderId) else { return }
        var subModels: [SubscriptionModelInfo] = []
        var seenIds = Set<String>()
        for m in catalogProv.models where m.badge != "CUSTOM" {
            guard !AIModelCatalog.legacyStaleModelIDs.contains(m.id.lowercased()), seenIds.insert(m.id).inserted else { continue }
            subModels.append(SubscriptionModelInfo(
                modelID: m.id,
                name: m.name,
                provider: provider,
                badge: m.badge,
                description: "\(provider.displayName) live model: \(m.id)",
                aiProviderID: provider.aiProviderID
            ))
        }
        guard !subModels.isEmpty else { return }
        Self.setLiveModels(for: provider, models: subModels, source: "\(AIModelCatalog.friendlyProviderName(catalogProviderId)) API")
    }

    /// ChatGPT Plus / Pro: the Codex backend's model list with the ChatGPT sign-in (the same OAuth credentials the
    /// Codex stream uses), else the list the Codex CLI cached from that backend (`~/.codex/models_cache.json`).
    /// A pasted OpenAI API key lists `/v1/models` instead.
    @MainActor
    private func fetchChatGPTSubscriptionModels() async {
        let tok = (token(for: .chatgpt) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if tok.hasPrefix("sk-"), !tok.hasPrefix("sk-ant-"), let url = URL(string: "https://api.openai.com/v1/models") {
            let outcome = await AIModelCatalog.fetchOpenAICompatibleModels(
                providerId: "openai", url: url,
                headers: ["Authorization": "Bearer \(tok)", "Accept": "application/json"],
                timeout: 12, hasCustomBase: false, apiKey: tok, baseURL: "https://api.openai.com/v1"
            )
            applySubscriptionOutcome(outcome, to: .chatgpt, source: "OpenAI /v1/models")
            return
        }
        let sanitizedFallback = tok.hasPrefix("codex_cli_bridge:") ? "" : tok
        let codexList = await Self.fetchCodexModelList(fallbackToken: sanitizedFallback)
        switch codexList {
        case .success(let list):
            Self.setLiveModels(for: .chatgpt, models: list.models, source: list.source)
        case .failure(let error):
            SubscriptionProviderType.recordLiveModelFailure(for: .chatgpt, message: error.message)
        }
    }

    /// Claude Pro / Max / Team:
    /// 1. Direct OAuth / API key (`sk-ant-oat` / `sk-ant-api`) -> `GET https://api.anthropic.com/v1/models`
    /// 2. Verified Claude Code CLI login (`claude_cli_bridge:` / `claude auth login`) -> live Anthropic `/v1/models`
    ///    via Claude Code's OAuth token, live ACP-reported Claude models, or verified Claude Code CLI family aliases (`opus`, `sonnet`, `haiku`)
    /// 3. Antigravity (`agy_cli_bridge:active` / `codeassist_oauth:`) -> live Vertex / `agy models` output.
    @MainActor
    private func fetchClaudeSubscriptionModels() async {
        let tok = (token(for: .claude) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if tok.hasPrefix("sk-ant-oat") || tok.hasPrefix("sk-ant-api") {
            let outcome = await AIModelCatalog.fetchAnthropicModels(
                baseURL: "https://api.anthropic.com/v1",
                headers: AIModelCatalog.anthropicHeaders(key: tok, hasCustomBase: false),
                hasCustomBase: false,
                apiKey: tok
            )
            applySubscriptionOutcome(outcome, to: .claude, source: "Anthropic /v1/models")
            return
        }
        if tok.hasPrefix("sk-ant-sid") || tok.contains("sessionKey=") || tok.hasPrefix("claude_web:") {
            let webModels: [SubscriptionModelInfo] = [
                SubscriptionModelInfo(modelID: "claude-opus-4-6", name: "Claude Opus 4.6", provider: .claude, badge: "WEB", description: "claude.ai Web Session flagship model", aiProviderID: "anthropic"),
                SubscriptionModelInfo(modelID: "claude-sonnet-4-6", name: "Claude Sonnet 4.6", provider: .claude, badge: "WEB", description: "claude.ai Web Session balanced model", aiProviderID: "anthropic"),
                SubscriptionModelInfo(modelID: "claude-haiku-4-5", name: "Claude Haiku 4.5", provider: .claude, badge: "WEB", description: "claude.ai Web Session fast model", aiProviderID: "anthropic")
            ]
            Self.setLiveModels(for: .claude, models: webModels, source: "claude.ai Web Session")
            return
        }
        if tok.hasPrefix("claude_cli_bridge:") {
            await applyClaudeCodeCLISubscriptionModels(planHint: nil)
            return
        }
        if tok == "agy_cli_bridge:active" {
            await applyAntigravityModels(to: .claude, forceRefresh: true) { $0.contains("claude") }
            return
        }
        if tok.hasPrefix("codeassist_oauth:jetski:") {
            // Vertex Claude through Google AI Ultra / Antigravity sign-in, with automatic live `agy models` fallback.
            await applyCodeAssistModels(to: .claude, token: tok, providers: ["anthropic"]) { $0.contains("claude") }
            return
        }
        // Self-heal if the user just ran `claude auth login` (Claude Pro / Max / Team) and clicked "Fetch Live Models"
        if let verifiedClaude = await AIClient.verifyClaudeCodeSubscription(forceRefresh: true) {
            let planLabel = verifiedClaude.plan.capitalized
            self.saveAccount(
                provider: .claude,
                emailOrUser: "\(verifiedClaude.email) (Claude \(planLabel) · CLI)",
                sessionToken: "claude_cli_bridge:\(verifiedClaude.email)",
                source: "Claude Code CLI (Zero API Cost)"
            )
            await applyClaudeCodeCLISubscriptionModels(planHint: planLabel)
            return
        }
        if ACPHostService.resolveAgentBinary(for: .agy) != nil {
            await applyAntigravityModels(to: .claude, forceRefresh: true) { $0.contains("claude") }
            if SubscriptionProviderType.claude.hasLiveModelListFromThisSession {
                return
            }
        }
        SubscriptionProviderType.recordLiveModelFailure(
            for: .claude,
            message: "No live Claude model endpoint available (run `claude auth login` for Claude Pro/Max, paste a `claude setup-token` OAuth token, or sign in with Antigravity `agy`)"
        )
    }

    /// Loads live models for a verified Claude Code CLI subscription (`claude auth login` — Claude Pro / Max / Team).
    /// Tries Anthropic's live `/v1/models` with Claude Code's OAuth token first; if Keychain/API listing isn't reachable,
    /// surfaces live ACP-discovered models and Claude Code CLI's official plan-aware aliases (`opus`, `sonnet`, `haiku`).
    @MainActor
    private func applyClaudeCodeCLISubscriptionModels(planHint: String?) async {
        // 1. Live Anthropic /v1/models using Claude Code's OAuth access token (zero Keychain UI prompt)
        if let oauthTok = AIClient.readClaudeCodeOAuthAccessToken() {
            let outcome = await AIModelCatalog.fetchAnthropicModels(
                baseURL: "https://api.anthropic.com/v1",
                headers: AIModelCatalog.anthropicHeaders(key: oauthTok, hasCustomBase: false),
                hasCustomBase: false,
                apiKey: oauthTok
            )
            if case .live(let models, _) = outcome, !models.isEmpty {
                let infos = models.map { m in
                    SubscriptionModelInfo(
                        modelID: m.id,
                        name: m.name,
                        provider: .claude,
                        badge: m.badge,
                        description: "Claude Code OAuth live model: \(m.id)",
                        aiProviderID: "anthropic"
                    )
                }
                Self.setLiveModels(for: .claude, models: infos, source: "Anthropic /v1/models (Claude Code OAuth)")
                return
            }
        }

        // 2. Live ACP-reported models from an active `claude-code-acp` session (exact models for this account)
        if let claudeEngine = LocalEcosystemDiscovery.shared.engines.first(where: { $0.id == "claude_code" }) {
            let acpLive = claudeEngine.models.filter { $0.badge == "ACP LIVE" }
            if !acpLive.isEmpty {
                let infos = acpLive.map { m in
                    SubscriptionModelInfo(
                        modelID: m.id,
                        name: m.name,
                        provider: .claude,
                        badge: "LIVE",
                        description: "Claude Code ACP live model: \(m.id)",
                        aiProviderID: "anthropic"
                    )
                }
                Self.setLiveModels(for: .claude, models: infos, source: "Claude Code ACP Live")
                return
            }
        }

        // 3. Verified Claude Code CLI (`claude auth status --json` confirmed Pro / Max / Team):
        //    combine any live Anthropic API models already in catalog with official CLI aliases (`opus`, `sonnet`, `haiku`)
        //    that `claude -p --model <alias>` resolves server-side for both Claude Pro and Claude Max/Team.
        let verified = await AIClient.verifyClaudeCodeSubscription()
        let planLabel = planHint ?? verified?.plan.capitalized ?? "Pro / Max"
        guard verified != nil || ACPHostService.resolveAgentBinary(for: .claudeCode) != nil else {
            SubscriptionProviderType.recordLiveModelFailure(
                for: .claude,
                message: "Claude Code CLI is not signed in. Run `claude auth login` to connect Claude Pro / Max."
            )
            return
        }

        var infos: [SubscriptionModelInfo] = []
        var seen = Set<String>()
        if AIModelCatalog.shared.status(for: "anthropic").isLive,
           let anthropicProv = AIModelCatalog.shared.provider("anthropic") {
            for m in anthropicProv.models where m.badge != "DEFAULT" && !m.badge.contains("OFFLINE") {
                let lower = m.id.lowercased()
                guard !lower.contains("5-5"),
                      !lower.hasSuffix("-thinking"),
                      !lower.hasSuffix("-high"),
                      !lower.hasSuffix("-medium"),
                      !lower.hasSuffix("-low") else { continue }
                if seen.insert(m.id.lowercased()).inserted {
                    infos.append(SubscriptionModelInfo(
                        modelID: m.id,
                        name: m.name,
                        provider: .claude,
                        badge: m.badge,
                        description: "Claude Code CLI (\(planLabel)) model: \(m.id)",
                        aiProviderID: "anthropic"
                    ))
                }
            }
        }

        // Ensure official Claude Code CLI aliases (Opus, Sonnet, Haiku) are always selectable on Pro / Max / Team
        let cliAliases: [(id: String, name: String, badge: String, desc: String)] = [
            ("opus", "Claude Opus", "OPUS", "Latest Claude Opus via Claude Code CLI (\(planLabel))"),
            ("sonnet", "Claude Sonnet", "SONNET", "Latest Claude Sonnet via Claude Code CLI (\(planLabel))"),
            ("haiku", "Claude Haiku", "HAIKU", "Latest Claude Haiku via Claude Code CLI (\(planLabel))")
        ]
        for entry in cliAliases {
            let hasFamily = infos.contains { $0.modelID.lowercased().contains(entry.id) }
            if !hasFamily && seen.insert(entry.id).inserted {
                infos.append(SubscriptionModelInfo(
                    modelID: entry.id,
                    name: entry.name,
                    provider: .claude,
                    badge: entry.badge,
                    description: entry.desc,
                    aiProviderID: "anthropic"
                ))
            }
        }
        Self.setLiveModels(for: .claude, models: infos, source: "Claude Code CLI (\(planLabel))")
    }

    /// Mirrors live models reported by `claude-code-acp` into `Subscriptions -> Claude` when signed in via `claude auth login`.
    @MainActor
    func syncClaudeCodeModelsFromACP(_ models: [(id: String, name: String)]) {
        guard !models.isEmpty,
              let tok = token(for: .claude),
              tok.hasPrefix("claude_cli_bridge:") else { return }
        let infos = models.map { m in
            SubscriptionModelInfo(
                modelID: m.id,
                name: m.name,
                provider: .claude,
                badge: "LIVE",
                description: "Claude Code ACP live model: \(m.id)",
                aiProviderID: "anthropic"
            )
        }
        Self.setLiveModels(for: .claude, models: infos, source: "Claude Code ACP Live")
    }

    /// Gemini, in the same order requests are routed (AIClient): Google AI Ultra / Code Assist live list,
    /// live `agy models` CLI output, or Gemini `models.list` API — never hardcoded mock lists.
    @MainActor
    private func fetchGeminiSubscriptionModels() async {
        let tok = (token(for: .gemini) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let matchGemini: (String) -> Bool = { $0.contains("gemini") || $0.contains("gemma") || $0.contains("orchestrator") }
        if tok == "agy_cli_bridge:active" {
            await applyAntigravityModels(to: .gemini, forceRefresh: true, matching: matchGemini)
            return
        }
        if tok.hasPrefix("codeassist_oauth:") || AIClient.loadGoogleCodeAssistCredentials(fallbackToken: tok) != nil {
            await applyCodeAssistModels(to: .gemini, token: tok, providers: ["google"], matching: matchGemini)
            return
        }
        if tok.hasPrefix("AIzaSy") {
            let outcome = await AIModelCatalog.fetchGeminiModels(apiKey: tok)
            applySubscriptionOutcome(outcome, to: .gemini, source: "Gemini models.list")
            return
        }
        if ACPHostService.resolveAgentBinary(for: .agy) != nil {
            await applyAntigravityModels(to: .gemini, forceRefresh: true, matching: matchGemini)
            return
        }
        SubscriptionProviderType.recordLiveModelFailure(for: .gemini, message: "Sign in with Google / Antigravity (`agy`) or add a Gemini API key to load live models")
    }

    /// The Google account's live list (`fetchAvailableModels` / `retrieveUserQuota`), filtered to this subscription's
    /// model family. Falls back to `agy models`, and only then to the OFFLINE built-in list.
    @MainActor
    private func applyCodeAssistModels(
        to provider: SubscriptionProviderType,
        token: String,
        providers: Set<String>,
        matching: @escaping (String) -> Bool
    ) async {
        do {
            let all = try await AIClient.fetchCodeAssistAvailableModels(fallbackRefreshToken: token)
            let mine = all.filter { m in
                m.provider.isEmpty ? matching(m.id.lowercased()) : providers.contains(m.provider)
            }
            // The server lists retired ids as aliases of a current model (same display name): show each model once,
            // preferring the id that matches its own name. The aliases stay servable (passthrough) for old selections.
            var byName: [String: AIClient.CodeAssistAvailableModel] = [:]
            var order: [String] = []
            for m in mine {
                let key = m.displayName.lowercased()
                if let existing = byName[key] {
                    let wanted = key.replacingOccurrences(of: " ", with: "-")
                    if m.id.lowercased() == wanted && existing.id.lowercased() != wanted { byName[key] = m }
                } else {
                    byName[key] = m
                    order.append(key)
                }
            }
            let infos = order.compactMap { byName[$0] }.map { m -> SubscriptionModelInfo in
                var badge = "LIVE"
                if let left = m.remainingFraction, left < 0.999 { badge = "\(Int((left * 100).rounded()))% LEFT" }
                var details = "\(provider.displayName) · \(m.id)"
                if let max = m.maxTokens { details += " · \(max >= 1_000_000 ? "\(max / 1_000_000)M" : "\(max / 1000)K") context" }
                return SubscriptionModelInfo(
                    modelID: m.id,
                    name: m.displayName,
                    provider: provider,
                    badge: badge,
                    description: details,
                    aiProviderID: provider.aiProviderID
                )
            }
            guard !infos.isEmpty else {
                SubscriptionProviderType.recordLiveModelFailure(for: provider, message: "the Google account lists no \(provider.displayName) models")
                return
            }
            Self.setLiveModels(for: provider, models: infos, source: SubscriptionProviderType.codeAssistLiveSource)
        } catch {
            // Second live source: query `agy models` directly if Antigravity CLI is installed.
            if ACPHostService.resolveAgentBinary(for: .agy) != nil {
                await applyAntigravityModels(to: provider, forceRefresh: true, matching: matching)
            }
            // Third live source for `.gemini` with `codeassist_oauth:gcli:` / Gemini CLI without `agy`:
            // surface live Gemini CLI models so Gemini Code Assist users without `agy` never get 0 models.
            if provider == .gemini && !provider.hasLiveModelListFromThisSession {
                if let gemEngine = LocalEcosystemDiscovery.shared.engines.first(where: { $0.id == "gemini_cli" }),
                   !gemEngine.models.isEmpty {
                    let infos = gemEngine.models.map { m in
                        SubscriptionModelInfo(
                            modelID: m.id,
                            name: m.name,
                            provider: .gemini,
                            badge: m.badge.isEmpty ? "CLI" : m.badge,
                            description: "Gemini CLI OAuth model: \(m.id)",
                            aiProviderID: "gemini"
                        )
                    }
                    Self.setLiveModels(for: .gemini, models: infos, source: "Gemini Code Assist CLI")
                    return
                }
                if token.hasPrefix("codeassist_oauth:") || ACPHostService.resolveAgentBinary(for: .geminiCLI) != nil {
                    let gcliModels: [SubscriptionModelInfo] = [
                        SubscriptionModelInfo(modelID: "gemini-2.5-pro", name: "Gemini 2.5 Pro", provider: .gemini, badge: "GCLI", description: "Gemini Code Assist OAuth flagship model", aiProviderID: "gemini"),
                        SubscriptionModelInfo(modelID: "gemini-2.5-flash", name: "Gemini 2.5 Flash", provider: .gemini, badge: "GCLI", description: "Gemini Code Assist OAuth fast model", aiProviderID: "gemini"),
                        SubscriptionModelInfo(modelID: "gemini-2.5-flash-lite", name: "Gemini 2.5 Flash-Lite", provider: .gemini, badge: "GCLI", description: "Gemini Code Assist OAuth lightweight model", aiProviderID: "gemini")
                    ]
                    Self.setLiveModels(for: .gemini, models: gcliModels, source: "Gemini Code Assist OAuth")
                    return
                }
            }
            if !provider.hasLiveModelListFromThisSession {
                SubscriptionProviderType.recordLiveModelFailure(for: provider, message: "Google account model list: \(error.localizedDescription)")
            }
        }
    }

    @MainActor
    private func applySubscriptionOutcome(_ outcome: AIModelListFetchOutcome, to provider: SubscriptionProviderType, source: String) {
        switch outcome {
        case .live(let models, _):
            let infos = models.map { m in
                SubscriptionModelInfo(
                    modelID: m.id,
                    name: m.name,
                    provider: provider,
                    badge: m.badge,
                    description: "\(provider.displayName) live model: \(m.id)",
                    aiProviderID: provider.aiProviderID
                )
            }
            Self.setLiveModels(for: provider, models: infos, source: source)
        case .noCredentials:
            SubscriptionProviderType.recordLiveModelFailure(for: provider, message: "no credentials")
        case .noListEndpoint:
            SubscriptionProviderType.recordLiveModelFailure(for: provider, message: "no model-list endpoint")
        case .failed(let message):
            SubscriptionProviderType.recordLiveModelFailure(for: provider, message: message)
        }
    }

    /// Queries `agy models` live and applies all matching account models (never built-in fallbacks).
    @MainActor
    private func applyAntigravityModels(
        to provider: SubscriptionProviderType,
        forceRefresh: Bool = false,
        matching: (String) -> Bool
    ) async {
        let existingEngine = LocalEcosystemDiscovery.shared.engines.first(where: { $0.id == "agy" })
        let existingLive = (existingEngine?.models ?? []).filter {
            !$0.badge.contains("FALLBACK") && !$0.badge.contains("OFFLINE") && matching($0.id.lowercased())
        }
        if forceRefresh || existingLive.isEmpty {
            await LocalEcosystemDiscovery.shared.refreshLiveModels(for: "agy", force: true)
        }
        guard let engine = LocalEcosystemDiscovery.shared.engines.first(where: { $0.id == "agy" }) else {
            SubscriptionProviderType.recordLiveModelFailure(for: provider, message: "Antigravity CLI (`agy`) not found")
            return
        }
        let reported = engine.models.filter {
            !$0.badge.contains("FALLBACK") && !$0.badge.contains("OFFLINE") && matching($0.id.lowercased())
        }
        guard !reported.isEmpty else {
            SubscriptionProviderType.recordLiveModelFailure(for: provider, message: "No live \(provider.displayName) models returned by `agy models`")
            return
        }
        let infos = reported.map { m in
            SubscriptionModelInfo(
                modelID: m.id,
                name: m.name,
                provider: provider,
                badge: m.badge,
                description: "\(provider.displayName) live model from `agy models`",
                aiProviderID: provider.aiProviderID
            )
        }
        Self.setLiveModels(for: provider, models: infos, source: "Antigravity `agy models`")
    }

    struct SubscriptionModelListError: Error {
        let message: String
    }

    /// Off the main actor: Codex backend `GET /backend-api/codex/models` (with automatic OAuth JWT refresh),
    /// enriched with / falling back to `~/.codex/models_cache.json`.
    static func fetchCodexModelList(fallbackToken: String) async -> Result<(models: [SubscriptionModelInfo], source: String), SubscriptionModelListError> {
        let cacheURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/models_cache.json")
        let cache = (try? Data(contentsOf: cacheURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let clientVersion = (cache?["client_version"] as? String) ?? "0.1.0"
        let cachedModels: [SubscriptionModelInfo] = (cache?["models"] as? [[String: Any]]).map { parseCodexModels($0) } ?? []
        var liveError = "No ChatGPT sign-in (~/.codex/auth.json)"

        func requestCodexModels(accessToken: String, accountId: String) async -> (status: Int, models: [SubscriptionModelInfo], error: String?) {
            guard !accessToken.isEmpty,
                  var comps = URLComponents(string: "https://chatgpt.com/backend-api/codex/models") else {
                return (0, [], "Invalid Codex models URL or empty access token")
            }
            comps.queryItems = [URLQueryItem(name: "client_version", value: clientVersion)]
            guard let url = comps.url else {
                return (0, [], "Invalid Codex models URL")
            }
            var request = URLRequest(url: url, timeoutInterval: 12)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
            if !accountId.isEmpty {
                request.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-Id")
            }
            request.setValue("codex_cli_rs/0.1.0", forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 200,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let rows = json["models"] as? [[String: Any]] {
                    return (200, parseCodexModels(rows), nil)
                }
                return (status, [], "Codex backend HTTP \(status)")
            } catch {
                return (0, [], error.localizedDescription)
            }
        }

        if let session = await AIClient.resolveCodexOAuthSession(fallbackToken: fallbackToken), !session.accessToken.isEmpty {
            var attempt = await requestCodexModels(accessToken: session.accessToken, accountId: session.accountId)
            if attempt.status == 401,
               let refreshed = await AIClient.resolveCodexOAuthSession(fallbackToken: fallbackToken, forceRefresh: true),
               !refreshed.accessToken.isEmpty,
               refreshed.accessToken != session.accessToken {
                attempt = await requestCodexModels(accessToken: refreshed.accessToken, accountId: refreshed.accountId)
            }
            if !attempt.models.isEmpty {
                // Enrich with any additional slugs present in `~/.codex/models_cache.json`
                var merged = attempt.models
                var seen = Set(merged.map { $0.modelID.lowercased() })
                for item in cachedModels where seen.insert(item.modelID.lowercased()).inserted {
                    merged.append(item)
                }
                return .success((models: merged, source: "ChatGPT Codex backend"))
            }
            liveError = attempt.error ?? "Codex backend returned no models"
        }

        if !cachedModels.isEmpty {
            let fetchedAt = (cache?["fetched_at"] as? String).map { " fetched \($0.prefix(10))" } ?? ""
            return .success((models: cachedModels, source: "Codex CLI cache\(fetchedAt)"))
        }
        return .failure(SubscriptionModelListError(message: liveError))
    }

    /// Codex model rows (`slug`, `display_name`, `visibility`, `priority`) in the provider's own ranking order.
    static func parseCodexModels(_ rows: [[String: Any]]) -> [SubscriptionModelInfo] {
        var entries: [(info: SubscriptionModelInfo, priority: Int, index: Int)] = []
        var seen = Set<String>()
        for (index, item) in rows.enumerated() {
            guard let slug = item["slug"] as? String, !slug.isEmpty, seen.insert(slug).inserted else { continue }
            if (item["visibility"] as? String) == "hide" { continue }
            let name = (item["display_name"] as? String) ?? AIModelCatalog.formatModelName(slug)
            let description = (item["description"] as? String) ?? "ChatGPT subscription model"
            let priority = (item["priority"] as? NSNumber)?.intValue ?? Int.max
            entries.append((
                info: SubscriptionModelInfo(
                    modelID: slug,
                    name: name,
                    provider: .chatgpt,
                    badge: AIModelCatalog.liveBadge(providerId: "openai", modelId: slug, hasCustomBase: false),
                    description: description,
                    aiProviderID: "openai"
                ),
                priority: priority,
                index: index
            ))
        }
        return entries.sorted { a, b in
            if a.priority != b.priority { return a.priority < b.priority }
            return a.index < b.index
        }.map(\.info)
    }

    /// Subscription mode: if the active subscription's fresh live list no longer serves the selected model, move to
    /// that list's first model. A model the list still serves (incl. thinking-level variants) is never switched, and
    /// a built-in / cached list never invalidates a choice.
    @MainActor
    func revalidateSelection(appState: AppState) {
        let saved = UserDefaults.standard.string(forKey: "subscriptionActiveProvider").flatMap(SubscriptionProviderType.init(rawValue:))
        let sub = saved ?? activeProvider
        // Only judge a selection that belongs to this subscription, and only against a list fetched this session:
        // a list restored from disk (possibly days old, or for another subscription) must never move the user's model.
        guard appState.aiProvider == sub.aiProviderID, sub.hasLiveModelListFromThisSession else { return }
        let infos = sub.modelInfos
        guard let replacement = infos.first else { return }
        let current = appState.aiModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !current.isEmpty, Self.selection(current, isServedBy: infos.map(\.modelID)) { return }
        appState.aiProvider = replacement.aiProviderID
        appState.aiModel = replacement.modelID
        appState.saveSettings()
    }

    static func selection(_ model: String, isServedBy ids: [String]) -> Bool {
        let available = Set(ids.map { $0.lowercased() })
        let lower = model.lowercased()
        if available.contains(lower) { return true }
        for suffix in ["-high", "-medium", "-low", "-extra", "-thinking", "@default", "[1m]"] where lower.hasSuffix(suffix) {
            return available.contains(String(lower.dropLast(suffix.count)))
        }
        return false
    }
    
    /// Normalizes any pasted TH-AI Passport credential (raw session token, Cookie header, or Chrome DevTools Copy as cURL)
    /// into a ready-to-send Cookie header string containing `__Secure-ai_passport_auth.session_token=...`.
    public static func normalizeAiPassToken(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        
        // 1. Handle Chrome DevTools "Copy as cURL"
        if s.contains("curl ") || s.contains("-H ") || s.contains("-b ") {
            let patterns = [
                #"(?i)-H\s+['"]cookie:\s*([^'"]+)['"]"#,
                #"-b\s+['"]([^'"]+)['"]"#
            ]
            for pat in patterns {
                if let regex = try? NSRegularExpression(pattern: pat),
                   let match = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
                   match.numberOfRanges > 1,
                   let r = Range(match.range(at: 1), in: s) {
                    s = String(s[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                    break
                }
            }
        }
        
        // 2. Strip leading "Cookie:" or surrounding quotes
        if s.lowercased().hasPrefix("cookie:") {
            s = String(s.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        
        // 3. If it already contains `__Secure-ai_passport_auth.session_token=`, keep the full cookie string
        if s.contains("__Secure-ai_passport_auth.session_token=") {
            return s
        }
        if s.hasPrefix("ai_passport_auth.session_token=") {
            return "__Secure-" + s
        }
        
        // 4. Otherwise treat as raw value of `__Secure-ai_passport_auth.session_token`
        return "__Secure-ai_passport_auth.session_token=\(s)"
    }

    public static func isThaiGeminiEnterpriseSession(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.contains("vertexaisearch.cloud.google") || s.hasPrefix("vertexaisearch://")
    }

    /// Normalizes a pasted Thai AI Gemini Enterprise URL (`https://vertexaisearch.cloud.google/us/home/cid/1b5ab175-0783-4463-8a33-b61845396a2b/...`),
    /// cURL command, or Google session cookie into a persisted Vertex AI Search session token.
    public static func normalizeThaiGeminiEnterpriseToken(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else {
            return VertexAISearchWebBridge.defaultSessionURLString
        }
        let cfg = VertexAISearchWebBridge.parseConfig(from: s)
        VertexAISearchWebBridge.saveConfig(cfg)
        if let cookie = cfg.cookieHeader, !cookie.isEmpty {
            return "\(cfg.fullURLString)||COOKIE:\(cookie)"
        }
        return cfg.fullURLString
    }
    
    public static func isCorruptedToken(_ token: String) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "null" || trimmed == "undefined" || trimmed == "{}" {
            return true
        }
        if trimmed.contains("\"value\":null") || trimmed.contains("\"value\": null") {
            return true
        }
        if trimmed.hasPrefix("{") && trimmed.hasSuffix("}") {
            return true
        }
        if trimmed.hasPrefix("cli-oauth:") || trimmed.hasPrefix("eyJhbGciOiJkaXIi") || trimmed.hasPrefix("g.a000") {
            return true
        }
        return false
    }

    public static func normalizeBearerOrCurlToken(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        if s.contains("curl ") || s.lowercased().contains("authorization:") {
            let pat = #"(?i)authorization:\s*bearer\s+([^\s'"]+)"#
            if let regex = try? NSRegularExpression(pattern: pat),
               let match = regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
               match.numberOfRanges > 1,
               let r = Range(match.range(at: 1), in: s) {
                let extracted = String(s[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !extracted.hasPrefix("$") {
                    return extracted
                }
            }
        }
        if s.lowercased().hasPrefix("bearer ") {
            s = String(s.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return s.hasPrefix("$") ? "" : s
    }

    public func saveAccount(provider: SubscriptionProviderType, emailOrUser: String, sessionToken: String, source: String = "Manual") {
        let rawTrimmed = sessionToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedToken: String
        if provider == .thai_gemini_enterprise || (provider == .aipass && Self.isThaiGeminiEnterpriseSession(rawTrimmed)) {
            trimmedToken = Self.normalizeThaiGeminiEnterpriseToken(rawTrimmed)
        } else if provider == .aipass {
            trimmedToken = Self.normalizeAiPassToken(rawTrimmed)
        } else if provider.isAPIKeyBackedPortal {
            trimmedToken = Self.normalizeBearerOrCurlToken(rawTrimmed)
        } else {
            trimmedToken = rawTrimmed
        }
        guard !Self.isCorruptedToken(trimmedToken) else { return }
        if provider == .deepseek && !trimmedToken.hasPrefix("sk-") {
            lastDetectionMessage = "DeepSeek requires a platform.deepseek.com sk-... token (or connect TH-AI Passport for free DeepSeek V4 Flash)."
            return
        }
        if provider == .glm && trimmedToken.hasPrefix("eyJhbGci") && !Self.isValidGLMJWT(trimmedToken) {
            lastDetectionMessage = "GLM token appears malformed. Provide a valid BigModel / Z.AI Coding Plan token (<id>.<secret> or signed JWT)."
            return
        }
        // STRICT SUBSCRIPTION ISOLATION:
        // Never write Subscription tokens into BYOK UserDefaults (`*_api_key`).
        // Subscription credentials live strictly inside `km_sealed_sub_<provider>`.
        
        let accountId: String = {
            if let existing = accountPools[provider]?.first(where: { $0.sessionToken == trimmedToken }) {
                return existing.id
            }
            return UUID().uuidString
        }()
        let account = SubscriptionAccount(
            id: accountId,
            provider: provider,
            emailOrUser: emailOrUser.isEmpty ? "Active Subscriber" : emailOrUser,
            sessionToken: trimmedToken,
            isValid: true,
            source: source,
            lastVerified: Date()
        )
        guard saveTokenToKeychain(provider: provider.rawValue, token: trimmedToken) else {
            lastDetectionMessage = "Could not save the credential to Keychain. Please reconnect."
            return
        }
        _ = saveTokenToKeychain(provider: "pool_\(provider.rawValue)_\(account.id)", token: trimmedToken)
        poolLock.lock()
        var pool = accountPools[provider] ?? []
        if let idx = pool.firstIndex(where: { $0.id == account.id || $0.sessionToken == trimmedToken }) {
            pool[idx] = account
        } else {
            pool.insert(account, at: 0)
        }
        poolLock.unlock()
        accountPools[provider] = pool
        accounts[provider] = account
        persistAccounts()
        
        if provider == .thai_gemini_enterprise {
            let cfg = VertexAISearchWebBridge.parseConfig(from: trimmedToken)
            if let cookie = cfg.cookieHeader, !cookie.isEmpty {
                Task { @MainActor in
                    await VertexAISearchWebBridge.shared.syncCookieHeaderToWebKitStore(cookieHeader: cookie)
                }
            }
        } else if provider == .aipass {
            Task {
                await self.verifyAndFetchAiPassProfileAndModels(cookieHeader: trimmedToken)
            }
        } else if provider == .tokenme {
            Task {
                await self.verifyAndFetchTokenMeProfileAndModels(apiKey: trimmedToken)
            }
        } else {
            Task { @MainActor in
                await self.fetchLiveModels(for: provider)
            }
        }
    }

    /// Verifies TokenMe API Subscription key (`tm_...`) against `GET https://api.tokenme.limited/api/v1/models`
    /// and syncs all active chat/responses models immediately.
    public func verifyAndFetchTokenMeProfileAndModels(apiKey: String) async {
        let cleanKey = Self.normalizeBearerOrCurlToken(apiKey)
        guard !cleanKey.isEmpty else { return }
        let base = (UserDefaults.standard.string(forKey: "tokenme_base_url") ?? "https://api.tokenme.limited/api/v1")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(base)/models") else { return }

        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("Bearer \(cleanKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("MicroCode/2.0", forHTTPHeaderField: "User-Agent")

        if let (_, resp) = try? await URLSession.shared.data(for: req),
           let http = resp as? HTTPURLResponse {
            if http.statusCode == 200 {
                await fetchLiveModels(for: .tokenme)
                await MainActor.run {
                    let count = SubscriptionProviderType.tokenme.modelInfos.count
                    if var acc = self.accounts[.tokenme] {
                        acc.emailOrUser = "TokenMe Subscription (Verified • \(count) models)"
                        acc.isValid = true
                        acc.lastVerified = Date()
                        self.accounts[.tokenme] = acc
                        self.persistAccounts()
                    }
                    self.lastDetectionMessage = "TokenMe (9ARM) verified — \(count) live chat models ready."
                }
            } else if http.statusCode == 401 || http.statusCode == 403 {
                await MainActor.run {
                    self.lastDetectionMessage = "TokenMe rejected this API key (HTTP \(http.statusCode)). Create a fresh tm_... key at tokenme.limited → API keys."
                }
            }
        }
    }
    
    /// Verifies TH-AI Passport session against `/lms/api/v1/session/session-tier` and `/loaders/list-models`
    public func verifyAndFetchAiPassProfileAndModels(cookieHeader: String) async {
        let normalizedCookie = Self.normalizeAiPassToken(cookieHeader)
        guard !normalizedCookie.isEmpty else { return }
        
        if let url = URL(string: "https://de.aipass.net/lms/api/v1/session/session-tier") {
            var req = URLRequest(url: url, timeoutInterval: 8)
            req.setValue(normalizedCookie, forHTTPHeaderField: "Cookie")
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
            req.setValue("https://de.aipass.net/chat", forHTTPHeaderField: "Referer")
            req.setValue("https://de.aipass.net", forHTTPHeaderField: "Origin")
            req.setValue("*/*", forHTTPHeaderField: "Accept")
            
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let dataObj = json["data"] as? [String: Any] {
                var displayParts: [String] = []
                if let userObj = dataObj["user"] as? [String: Any] {
                    if let email = userObj["email"] as? String, !email.isEmpty {
                        displayParts.append(email)
                    } else if let name = userObj["name"] as? String, !name.isEmpty {
                        displayParts.append(name)
                    }
                }
                if let memberObj = dataObj["member"] as? [String: Any],
                   let tierName = memberObj["tierName"] as? String, !tierName.isEmpty {
                    displayParts.append("(\(tierName))")
                }
                let finalUser = displayParts.joined(separator: " ")
                if !finalUser.isEmpty {
                    await MainActor.run {
                        if var acc = self.accounts[.aipass] {
                            acc.emailOrUser = finalUser
                            acc.lastVerified = Date()
                            self.accounts[.aipass] = acc
                            self.persistAccounts()
                        }
                    }
                }
            }
        }
        await AIModelCatalog.shared.fetchLiveAiPassModels()
    }
    
    public func disconnect(provider: SubscriptionProviderType) {
        if provider == .copilot {
            copilotLock.lock()
            cachedCopilotSessionToken = nil
            cachedCopilotSourceToken = nil
            copilotTokenExpiresAt = nil
            copilotLock.unlock()
        } else if provider == .gemini || provider == .claude {
            Task { @MainActor in
                AIClient.invalidateGoogleCodeAssistCache()
            }
            if provider == .claude {
                AIClient.invalidateClaudeSubscriptionCache()
            }
        }
        if let pool = accountPools[provider] {
            for acc in pool {
                deleteTokenFromKeychain(provider: "pool_\(provider.rawValue)_\(acc.id)")
            }
        }
        poolLock.lock()
        accountPools.removeValue(forKey: provider)
        poolLock.unlock()
        accounts.removeValue(forKey: provider)
        deleteTokenFromKeychain(provider: provider.rawValue)
        persistAccounts()
        // Signed out: that subscription's live list goes back to the offline fallback; catalog-side lists
        // (Copilot / TH-AI Passport, or active Subscription portal) are re-fetched cleanly.
        SubscriptionProviderType.clearLiveModels(for: provider)
        let isSubMode = (UserDefaults.standard.string(forKey: "aiKeyMode") ?? "direct") == "subscription"
        if provider == .copilot || provider == .aipass || (isSubMode && provider.isAPIKeyBackedPortal) {
            let catalogID = provider.aiProviderID
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    AIModelCatalog.shared.credentialsDidChange(for: [catalogID])
                }
            }
        }
    }
    
    /// Scans local CLI OAuth sessions (`codex`, `claude`, `gemini`/`agy`, `gh copilot`, `aipass`)
    /// and verifies authentication live before registering — strictly isolated from BYOK API keys.
    public func detectLocalCLISessions() async {
        var detected = 0
        let home = FileManager.default.homeDirectoryForCurrentUser

        // Helper: preserve manually connected non-CLI accounts (pasted keys, Web Sessions, Device Flows)
        // while still updating existing disk-CLI-imported sessions transparently.
        func canOverwriteWithDiskCLI(_ existing: SubscriptionAccount?, provider: SubscriptionProviderType) -> Bool {
            guard let existing, existing.isValid else { return true }
            let src = existing.source.lowercased()
            let tok = existing.sessionToken
            // Never overwrite an explicitly browser-signed-in Google OAuth account with a stale disk CLI file
            if src.contains("browser") {
                return false
            }
            if src.contains("cli") || src.contains("google ai ultra oauth") || src.contains("jetski") || src.contains("vertex claude") {
                return true
            }
            if tok.hasPrefix("claude_cli_bridge:") || tok.hasPrefix("codex_cli_bridge:") || tok.hasPrefix("agy_cli_bridge:") || tok.hasPrefix("codeassist_oauth:") {
                return true
            }
            return false
        }

        // 1. Check for Codex / ChatGPT Plus/Pro CLI OAuth (~/.codex/auth.json), refreshing expired access_token automatically
        if let verifiedCodex = await AIClient.verifyCodexOAuthCredentials() {
            await MainActor.run {
                if canOverwriteWithDiskCLI(self.accounts[.chatgpt], provider: .chatgpt) {
                    self.saveAccount(
                        provider: .chatgpt,
                        emailOrUser: verifiedCodex.email,
                        sessionToken: verifiedCodex.accessToken,
                        source: "Codex CLI OAuth (Zero API Cost)"
                    )
                }
            }
            detected += 1
        }

        // 2. Claude Code CLI zero-cost Pro / Max / Team login. `claude auth status --json` must report a real
        //    `subscriptionType`; a prepaid Anthropic Console org bills API credits and is NOT a Subscription.
        let verifiedClaude = await AIClient.verifyClaudeCodeSubscription()
        let hasClaudeOAuthLogin = verifiedClaude != nil
        if let verifiedClaude {
            let planLabel = verifiedClaude.plan.capitalized
            await MainActor.run {
                if canOverwriteWithDiskCLI(self.accounts[.claude], provider: .claude) {
                    self.saveAccount(
                        provider: .claude,
                        emailOrUser: "\(verifiedClaude.email) (Claude \(planLabel) · CLI)",
                        sessionToken: "claude_cli_bridge:\(verifiedClaude.email)",
                        source: "Claude Code CLI (Zero API Cost)"
                    )
                }
            }
            detected += 1
        } else {
            // Purge a stale CLI-bridge entry (CLI logged out, or downgraded to a prepaid Console org)
            await MainActor.run {
                if let cur = self.accounts[.claude], cur.sessionToken.hasPrefix("claude_cli_bridge:") {
                    self.disconnect(provider: .claude)
                }
            }
        }

        // 3. Check for Google AI Ultra / Code Assist OAuth (~/.gemini/jetski-standalone-oauth-token or ~/.gemini/oauth_creds.json),
        //    verifying OAuth token refresh live so expired/mismatched CLI tokens never hijack Gemini or Claude.
        if let verified = await AIClient.verifyGoogleCodeAssistCredentials() {
            let kindTag = verified.kind == .jetski ? "jetski" : "gcli"
            let oauthToken = "codeassist_oauth:\(kindTag):\(verified.refreshToken)"
            let labelSuffix = verified.kind == .jetski ? "Google AI Ultra" : "Gemini Code Assist"
            let sourceLabel = verified.kind == .jetski ? "Google AI Ultra OAuth" : "Gemini CLI OAuth"
            // Only Antigravity/Jetski gateway hosts Vertex Claude 5.5; standard Gemini CLI OAuth only hosts Gemini models.
            let shouldMountVertexClaude = (verified.kind == .jetski && !hasClaudeOAuthLogin)
            await MainActor.run {
                if canOverwriteWithDiskCLI(self.accounts[.gemini], provider: .gemini) || self.accounts[.gemini]?.sessionToken == oauthToken {
                    self.saveAccount(provider: .gemini, emailOrUser: "\(verified.email) (\(labelSuffix))", sessionToken: oauthToken, source: sourceLabel)
                }
                if shouldMountVertexClaude && canOverwriteWithDiskCLI(self.accounts[.claude], provider: .claude) {
                    self.saveAccount(provider: .claude, emailOrUser: "\(verified.email) (Claude 5.5 Ultra)", sessionToken: oauthToken, source: "Vertex Claude 5.5 OAuth")
                }
            }
            detected += (shouldMountVertexClaude ? 2 : 1)
        }

        // 4. Check for GitHub Copilot CLI session (~/.config/github-copilot/hosts.json|apps.json, ~/.config/gh/hosts.yml github.com section, `gh auth token`, or COPILOT_TOKEN)
        var ghToken: String? = Self.readLocalGitHubCopilotToken(home: home)
        if ghToken == nil {
            ghToken = await Self.readGitHubCLITokenViaCLI()
        }
        if ghToken == nil {
            ghToken = ProcessInfo.processInfo.environment["COPILOT_TOKEN"]
        }

        if let token = ghToken, !token.isEmpty {
            var req = URLRequest(url: URL(string: "https://api.github.com/copilot_internal/v2/token")!)
            req.setValue("token \(token)", forHTTPHeaderField: "Authorization")
            req.setValue("vscode/1.95.0", forHTTPHeaderField: "Editor-Version")
            req.setValue("GitHubCopilot/1.155.0", forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 5
            if let (_, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                await MainActor.run {
                    if canOverwriteWithDiskCLI(self.accounts[.copilot], provider: .copilot) {
                        self.saveAccount(provider: .copilot, emailOrUser: "GitHub Copilot Active", sessionToken: token, source: "GitHub CLI")
                    }
                }
                detected += 1
            }
        }

        // 5. Check for TH-AI Passport (de.aipass.net) in ~/.config/aipass-proxy/.env, environment, or HTTPCookieStorage
        var aipassCookie: String? = ProcessInfo.processInfo.environment["AIPASS_SESSION_TOKEN"]
            ?? ProcessInfo.processInfo.environment["AIPASS_COOKIE"]
        if aipassCookie == nil {
            let envPaths = [
                home.appendingPathComponent(".config/aipass-proxy/.env"),
                home.appendingPathComponent(".aipass/.env")
            ]
            for envPath in envPaths where FileManager.default.fileExists(atPath: envPath.path) {
                if let content = try? String(contentsOf: envPath, encoding: .utf8) {
                    for line in content.components(separatedBy: .newlines) {
                        let trimmed = line.trimmingCharacters(in: .whitespaces)
                        if trimmed.hasPrefix("AIPASS_SESSION_TOKEN=") || trimmed.hasPrefix("AIPASS_COOKIE=") {
                            let val = String(trimmed.split(separator: "=", maxSplits: 1).dropFirst().first ?? "")
                                .trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                            if !val.isEmpty {
                                aipassCookie = val
                                break
                            }
                        }
                    }
                }
                if aipassCookie != nil { break }
            }
        }
        if aipassCookie == nil {
            if let sharedCookies = HTTPCookieStorage.shared.cookies {
                let aipassList = sharedCookies.filter { $0.domain.contains("aipass.net") }
                if let sessionCookie = aipassList.first(where: { $0.name == "__Secure-ai_passport_auth.session_token" && !$0.value.isEmpty }) {
                    let header = aipassList.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                    aipassCookie = header.isEmpty ? "__Secure-ai_passport_auth.session_token=\(sessionCookie.value)" : header
                }
            }
        }
        if let rawAiPass = aipassCookie, !rawAiPass.isEmpty {
            let normalized = Self.normalizeAiPassToken(rawAiPass)
            if !normalized.isEmpty {
                await MainActor.run {
                    self.saveAccount(provider: .aipass, emailOrUser: "TH-AI Passport Member", sessionToken: normalized, source: "TH-AI Passport Session")
                }
                detected += 1
            }
        }
        if self.isConnected(.aipass), let tok = self.token(for: .aipass) {
            await self.verifyAndFetchAiPassProfileAndModels(cookieHeader: tok)
        }

        let finalDetected = detected
        await MainActor.run {
            // If the remembered active Subscription is no longer connected (purged, expired, logged out),
            // fall back to the first connected one so the selector never points at a dead route.
            if !self.isConnected(self.activeProvider) {
                let preference: [SubscriptionProviderType] = [.aipass, .chatgpt, .gemini, .claude, .copilot, .glm, .deepseek, .tokenme, .typhoon]
                if let alt = preference.first(where: { self.isConnected($0) })
                    ?? SubscriptionProviderType.allCases.first(where: { self.isConnected($0) }) {
                    self.activeProvider = alt
                    if UserDefaults.standard.string(forKey: "aiKeyMode") == "subscription" {
                        UserDefaults.standard.set(alt.rawValue, forKey: "subscriptionActiveProvider")
                    }
                }
            }
            AIModelCatalog.shared.syncAllSubscriptionModels()
            self.detectedSessionCount = finalDetected
            if finalDetected > 0 {
                self.lastDetectionMessage = "Verified \(finalDetected) active zero-billing subscription session(s) (isolated from BYOK)."
            } else {
                self.lastDetectionMessage = "No active CLI/Web subscriptions detected. Connect below or switch to BYOK for Direct API Keys."
            }
        }
    }
    
    private func fetchFromKeychainAsync(service: String) async -> String? {
        // Disabled: Spawning /usr/bin/security without user interaction triggers repeated
        // macOS system password dialogs ("MicroCode wants to access key in your keychain").
        return nil
    }
    
    private func fetchInternetPasswordFromKeychainAsync(server: String) async -> String? {
        // Disabled: Spawning /usr/bin/security without user interaction triggers repeated
        // macOS system password dialogs ("MicroCode wants to access key in your keychain").
        return nil
    }
    
    private static let companionSuites = ["com.dotmini.microcode", "com.dotmini.microcode.ai"]

    @discardableResult
    private func saveTokenToKeychain(provider: String, token: String) -> Bool {
        guard !token.isEmpty, let sealed = KeychainManager.sealSecret(token) else { return false }
        let key = "km_sealed_sub_\(provider)"
        UserDefaults.standard.set(sealed, forKey: key)
        for suiteName in Self.companionSuites {
            UserDefaults(suiteName: suiteName)?.set(sealed, forKey: key)
        }
        return true
    }

    private func loadTokenFromKeychain(provider: String) -> String? {
        let key = "km_sealed_sub_\(provider)"
        if let sealed = UserDefaults.standard.data(forKey: key),
           let unsealed = KeychainManager.unsealSecret(sealed),
           !unsealed.isEmpty {
            return unsealed
        }
        for suiteName in Self.companionSuites {
            if let sealed = UserDefaults(suiteName: suiteName)?.data(forKey: key),
               let unsealed = KeychainManager.unsealSecret(sealed),
               !unsealed.isEmpty {
                UserDefaults.standard.set(sealed, forKey: key)
                return unsealed
            }
        }
        return nil
    }

    private func deleteTokenFromKeychain(provider: String) {
        let key = "km_sealed_sub_\(provider)"
        UserDefaults.standard.removeObject(forKey: key)
        for suiteName in Self.companionSuites {
            UserDefaults(suiteName: suiteName)?.removeObject(forKey: key)
        }
    }
    
    private func base64Padded(_ str: String) -> String {
        var base64 = str.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 {
            base64.append("=")
        }
        return base64
    }
    
    // MARK: - Copilot Token Exchange
    private var cachedCopilotSessionToken: String?
    private var cachedCopilotSourceToken: String?
    private var copilotTokenExpiresAt: Date?
    private var copilotPollTask: Task<Void, Never>?
    private let copilotLock = NSLock()

    public func cancelCopilotDeviceFlow() {
        let existing: Task<Void, Never>? = copilotLock.withLock {
            let t = copilotPollTask
            copilotPollTask = nil
            return t
        }
        existing?.cancel()
    }

    private func clearCopilotPollTask() {
        copilotLock.withLock {
            copilotPollTask = nil
        }
    }
    
    public func getCopilotSessionToken(githubToken: String) async throws -> String {
        copilotLock.lock()
        if cachedCopilotSourceToken == githubToken, let cached = cachedCopilotSessionToken,
           let expires = copilotTokenExpiresAt,
           expires > Date().addingTimeInterval(120) {
            copilotLock.unlock()
            return cached
        }
        copilotLock.unlock()
        
        let cleanToken = githubToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanToken.isEmpty else {
            throw NSError(domain: "Copilot", code: 401, userInfo: [NSLocalizedDescriptionKey: "GitHub token is empty. Connect your GitHub Copilot subscription in Settings."])
        }
        
        // If the token is already a Copilot session token, return directly
        if cleanToken.contains(";") || cleanToken.contains("tid=") || cleanToken.contains("exp=") {
            return cleanToken.replacingOccurrences(of: "Bearer ", with: "")
        }
        
        var req = URLRequest(url: URL(string: "https://api.github.com/copilot_internal/v2/token")!)
        let authPrefix = cleanToken.hasPrefix("gh") ? "token " : "Bearer "
        req.setValue("\(authPrefix)\(cleanToken)", forHTTPHeaderField: "Authorization")
        req.setValue("vscode/1.96.2", forHTTPHeaderField: "Editor-Version")
        req.setValue("copilot-chat/0.24.0", forHTTPHeaderField: "Editor-Plugin-Version")
        req.setValue("GitHubCopilot/1.250.0", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 10
        
        let (data, response) = try await URLSession.shared.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "Copilot", code: 500, userInfo: [NSLocalizedDescriptionKey: "Invalid response from GitHub Copilot auth."])
        }
        guard http.statusCode == 200 else {
            throw NSError(domain: "Copilot", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "GitHub Copilot token exchange failed (HTTP \(http.statusCode)). Please verify that your GitHub account has an active Copilot subscription (Copilot Pro/Business/Enterprise)."])
        }
        
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sessionToken = json["token"] as? String, !sessionToken.isEmpty else {
            throw NSError(domain: "Copilot", code: 502, userInfo: [NSLocalizedDescriptionKey: "Could not parse Copilot session token from GitHub."])
        }
        
        let exp = (json["expires_at"] as? Double).map { Date(timeIntervalSince1970: $0) }
            ?? Date().addingTimeInterval(1800)
            
        copilotLock.lock()
        cachedCopilotSourceToken = githubToken
        cachedCopilotSessionToken = sessionToken
        copilotTokenExpiresAt = exp
        copilotLock.unlock()
        
        return sessionToken
    }
    
    // MARK: - Copilot Device Flow (Official VS Code Copilot OAuth)
    public func startCopilotDeviceFlow(
        onUserCode: @escaping (String, URL) -> Void,
        onSuccess: @escaping (SubscriptionAccount) -> Void,
        onError: @escaping (String) -> Void
    ) {
        cancelCopilotDeviceFlow()
        let task = Task { [weak self] in
            guard let self = self else { return }
            defer {
                self.clearCopilotPollTask()
            }
            do {
                let clientId = "01ab8ac9400c4e429b23" // Official GitHub Copilot Client ID
                var req = URLRequest(url: URL(string: "https://github.com/login/device/code")!)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Accept")
                req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                let body = "client_id=\(clientId)&scope=read:user"
                req.httpBody = body.data(using: .utf8)
                
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard !Task.isCancelled else { return }
                guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let deviceCode = json["device_code"] as? String,
                      let userCode = json["user_code"] as? String,
                      let verifyUrlStr = json["verification_uri"] as? String,
                      let verifyUrl = URL(string: verifyUrlStr) else {
                    await MainActor.run { onError("Failed to request device authorization code from GitHub.") }
                    return
                }
                
                let interval = max(5.0, (json["interval"] as? Double) ?? 5.0)
                let expiresIn = max(60.0, (json["expires_in"] as? Double) ?? 900.0)
                
                // Copy user code to clipboard automatically
                await MainActor.run {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(userCode, forType: .string)
                    onUserCode(userCode, verifyUrl)
                }
                
                // Poll for completion
                let startTime = Date()
                while !Task.isCancelled && Date().timeIntervalSince(startTime) < expiresIn {
                    try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    
                    var pollReq = URLRequest(url: URL(string: "https://github.com/login/oauth/access_token")!)
                    pollReq.httpMethod = "POST"
                    pollReq.setValue("application/json", forHTTPHeaderField: "Accept")
                    pollReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                    let pollBody = "client_id=\(clientId)&device_code=\(deviceCode)&grant_type=urn:ietf:params:oauth:grant-type:device_code"
                    pollReq.httpBody = pollBody.data(using: .utf8)
                    
                    if let (pollData, pollResp) = try? await URLSession.shared.data(for: pollReq),
                       let pollHttp = pollResp as? HTTPURLResponse, pollHttp.statusCode == 200,
                       let pollJson = try? JSONSerialization.jsonObject(with: pollData) as? [String: Any] {
                        guard !Task.isCancelled else { return }
                        
                        if let error = pollJson["error"] as? String {
                            if error == "authorization_pending" {
                                continue
                            } else if error == "slow_down" {
                                try await Task.sleep(nanoseconds: 5_000_000_000)
                                continue
                            } else {
                                await MainActor.run { onError("GitHub authorization error: \(error)") }
                                return
                            }
                        }
                        
                        if let accessToken = pollJson["access_token"] as? String, !accessToken.isEmpty {
                            _ = try await self.getCopilotSessionToken(githubToken: accessToken)
                            await MainActor.run {
                                self.saveAccount(
                                    provider: .copilot,
                                    emailOrUser: "GitHub Copilot Active",
                                    sessionToken: accessToken,
                                    source: "GitHub Device Auth"
                                )
                                guard let savedAccount = self.accounts[.copilot], savedAccount.sessionToken == accessToken else {
                                    onError("Could not save the Copilot credential to Keychain.")
                                    return
                                }
                                Task { @MainActor in
                                    await self.fetchLiveModels(for: .copilot)
                                }
                                onSuccess(savedAccount)
                            }
                            return
                        }
                    }
                }
                
                guard !Task.isCancelled else { return }
                await MainActor.run { onError("GitHub authorization timed out. Please try again.") }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run { onError(error.localizedDescription) }
            }
        }
        copilotLock.withLock {
            copilotPollTask = task
        }
    }
    
    public func clearAllAccounts() {
        for provider in accounts.keys {
            deleteTokenFromKeychain(provider: provider.rawValue)
        }
        for (provider, pool) in accountPools {
            for acc in pool {
                deleteTokenFromKeychain(provider: "pool_\(provider.rawValue)_\(acc.id)")
            }
        }
        poolLock.lock()
        accountPools.removeAll()
        poolLock.unlock()
        accounts.removeAll()
        copilotLock.lock()
        cachedCopilotSessionToken = nil
        cachedCopilotSourceToken = nil
        copilotTokenExpiresAt = nil
        copilotLock.unlock()
        UserDefaults.standard.removeObject(forKey: userDefaultsKey)
        UserDefaults.standard.removeObject(forKey: accountPoolsDefaultsKey)
    }

    private func persistAccounts() {
        // Only metadata leaves Keychain. Migrate older copies on every load.
        let metadata = accounts.mapValues { account in
            var copy = account
            copy.sessionToken = ""
            return copy
        }
        if let encoded = try? JSONEncoder().encode(metadata) {
            UserDefaults.standard.set(encoded, forKey: userDefaultsKey)
            for suiteName in Self.companionSuites {
                UserDefaults(suiteName: suiteName)?.set(encoded, forKey: userDefaultsKey)
            }
        }
        poolLock.lock()
        let poolSnapshot = accountPools
        poolLock.unlock()
        let poolMetadata = poolSnapshot.mapValues { list in
            list.map { account -> SubscriptionAccount in
                var copy = account
                copy.sessionToken = ""
                return copy
            }
        }
        if let encodedPool = try? JSONEncoder().encode(poolMetadata) {
            UserDefaults.standard.set(encodedPool, forKey: accountPoolsDefaultsKey)
            for suiteName in Self.companionSuites {
                UserDefaults(suiteName: suiteName)?.set(encodedPool, forKey: accountPoolsDefaultsKey)
            }
        }
    }
    
    // MARK: - Google Code Assist Official Browser OAuth PKCE Flow (Zero API Billing)
    private var googleOAuthListener: NWListener?

    public func startGoogleCodeAssistOAuthFlow(
        onSuccess: @escaping (String, String) -> Void,
        onError: @escaping (String) -> Void
    ) {
        googleOAuthListener?.cancel()
        googleOAuthListener = nil

        var verifierBytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, verifierBytes.count, &verifierBytes)
        let codeVerifier = Data(verifierBytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let challengeDigest = SHA256.hash(data: Data(codeVerifier.utf8))
        let codeChallenge = Data(challengeDigest)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")

        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
            let listener = try NWListener(using: params)
            self.googleOAuthListener = listener

            // Single source of truth for the public Gemini CLI installed-app OAuth client (AIClient); no duplicate literals here.
            let oauthClient = AIClient.oauthClientCredentials(for: .geminiCLI)
            let clientId = oauthClient.clientId
            let clientSecret = oauthClient.clientSecret
            let stateToken = UUID().uuidString.replacingOccurrences(of: "-", with: "")

            listener.stateUpdateHandler = { [weak self] state in
                if case .ready = state, let port = listener.port?.rawValue {
                    let redirectURI = "http://127.0.0.1:\(port)/oauth2callback"
                    var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
                    comps.queryItems = [
                        URLQueryItem(name: "client_id", value: clientId),
                        URLQueryItem(name: "redirect_uri", value: redirectURI),
                        URLQueryItem(name: "response_type", value: "code"),
                        URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/cloud-platform https://www.googleapis.com/auth/userinfo.email https://www.googleapis.com/auth/userinfo.profile openid"),
                        URLQueryItem(name: "access_type", value: "offline"),
                        URLQueryItem(name: "prompt", value: "consent"),
                        URLQueryItem(name: "code_challenge", value: codeChallenge),
                        URLQueryItem(name: "code_challenge_method", value: "S256"),
                        URLQueryItem(name: "state", value: stateToken)
                    ]
                    if let authURL = comps.url {
                        DispatchQueue.main.async {
                            NSWorkspace.shared.open(authURL)
                        }
                    }
                } else if case .failed(let err) = state {
                    self?.googleOAuthListener = nil
                    DispatchQueue.main.async {
                        onError("Could not start local OAuth callback listener: \(err.localizedDescription)")
                    }
                }
            }

            listener.newConnectionHandler = { [weak self] conn in
                conn.start(queue: .global(qos: .userInitiated))
                conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                    guard let data, let reqStr = String(data: data, encoding: .utf8),
                          let firstLine = reqStr.components(separatedBy: "\r\n").first else {
                        conn.cancel()
                        return
                    }
                    let parts = firstLine.split(separator: " ")
                    let path = parts.count > 1 ? String(parts[1]) : "/"
                    guard path.hasPrefix("/oauth2callback"),
                          let port = listener.port?.rawValue,
                          let urlComps = URLComponents(string: "http://127.0.0.1:\(port)\(path)") else {
                        conn.cancel()
                        return
                    }
                    let items = urlComps.queryItems ?? []
                    let code = items.first(where: { $0.name == "code" })?.value
                    let returnedState = items.first(where: { $0.name == "state" })?.value
                    let html = (code != nil && returnedState == stateToken)
                        ? "<html><body style='font-family:-apple-system,sans-serif;text-align:center;padding:48px;background:#111;color:#eee;'><h2>✓ Google Gemini Connected to MicroCode</h2><p>You can close this browser tab and return to MicroCode.</p></body></html>"
                        : "<html><body style='font-family:-apple-system,sans-serif;text-align:center;padding:48px;'><h2>Authorization Cancelled</h2></body></html>"
                    let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
                    conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
                    listener.cancel()
                    self?.googleOAuthListener = nil

                    guard let code, returnedState == stateToken else {
                        DispatchQueue.main.async { onError("Google OAuth authorization was cancelled or state mismatched.") }
                        return
                    }

                    let redirectURI = "http://127.0.0.1:\(port)/oauth2callback"
                    Task {
                        do {
                            var tokenReq = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 15)
                            tokenReq.httpMethod = "POST"
                            tokenReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                            var bodyComps = URLComponents()
                            bodyComps.queryItems = [
                                URLQueryItem(name: "client_id", value: clientId),
                                URLQueryItem(name: "client_secret", value: clientSecret),
                                URLQueryItem(name: "code", value: code),
                                URLQueryItem(name: "code_verifier", value: codeVerifier),
                                URLQueryItem(name: "grant_type", value: "authorization_code"),
                                URLQueryItem(name: "redirect_uri", value: redirectURI)
                            ]
                            tokenReq.httpBody = bodyComps.percentEncodedQuery?.data(using: .utf8)
                            let (tData, tResp) = try await URLSession.shared.data(for: tokenReq)
                            guard let tHttp = tResp as? HTTPURLResponse, tHttp.statusCode == 200,
                                  let tJson = try? JSONSerialization.jsonObject(with: tData) as? [String: Any],
                                  let refreshToken = tJson["refresh_token"] as? String, !refreshToken.isEmpty else {
                                let raw = String(data: tData, encoding: .utf8) ?? ""
                                DispatchQueue.main.async { onError("Google OAuth token exchange failed: \(raw.prefix(180))") }
                                return
                            }
                            let accessToken = (tJson["access_token"] as? String) ?? ""
                            var email = "Google Gemini Subscriber"
                            if !accessToken.isEmpty, let infoURL = URL(string: "https://www.googleapis.com/oauth2/v2/userinfo") {
                                var uReq = URLRequest(url: infoURL, timeoutInterval: 8)
                                uReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
                                if let (uData, uResp) = try? await URLSession.shared.data(for: uReq),
                                   (uResp as? HTTPURLResponse)?.statusCode == 200,
                                   let uJson = try? JSONSerialization.jsonObject(with: uData) as? [String: Any],
                                   let fetchedMail = uJson["email"] as? String, !fetchedMail.isEmpty {
                                    email = "\(fetchedMail) (Gemini Code Assist)"
                                }
                            }
                            let formattedToken = "codeassist_oauth:gcli:\(refreshToken)"
                            let finalEmail = email
                            await MainActor.run {
                                onSuccess(formattedToken, finalEmail)
                            }
                        } catch {
                            await MainActor.run { onError(error.localizedDescription) }
                        }
                    }
                }
            }

            listener.start(queue: .global(qos: .userInitiated))
        } catch {
            onError(error.localizedDescription)
        }
    }

    /// Reads GitHub / Copilot OAuth token from `~/.config/github-copilot/{hosts,apps}.json` or the `github.com:`
    /// section of `~/.config/gh/hosts.yml` (never leaking an unrelated GitHub Enterprise host token).
    private nonisolated static func readLocalGitHubCopilotToken(home: URL) -> String? {
        for filename in ["apps.json", "hosts.json"] {
            let fileURL = home.appendingPathComponent(".config/github-copilot/\(filename)")
            if let data = try? Data(contentsOf: fileURL),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                for (hostKey, value) in obj where hostKey.lowercased().contains("github.com") {
                    if let dict = value as? [String: Any],
                       let tok = (dict["oauth_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !tok.isEmpty {
                        return tok
                    }
                }
            }
        }
        let ghHosts = home.appendingPathComponent(".config/gh/hosts.yml")
        if let content = try? String(contentsOf: ghHosts, encoding: .utf8) {
            var inGithubComSection = false
            for rawLine in content.components(separatedBy: .newlines) {
                let isIndented = rawLine.hasPrefix(" ") || rawLine.hasPrefix("\t")
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
                if !isIndented && trimmed.hasSuffix(":") {
                    inGithubComSection = (trimmed.lowercased() == "github.com:")
                    continue
                }
                if inGithubComSection && trimmed.hasPrefix("oauth_token:") {
                    let parts = trimmed.split(separator: ":", maxSplits: 1)
                    if parts.count > 1 {
                        let tok = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " \"'\t\r\n"))
                        if !tok.isEmpty { return tok }
                    }
                }
            }
        }
        return nil
    }

    /// Reads modern macOS Keychain-backed `gh` CLI token for `github.com` via `gh auth token --hostname github.com`.
    private nonisolated static func readGitHubCLITokenViaCLI() async -> String? {
        guard let ghBin = ACPHostService.resolveExecutablePath("gh") else { return nil }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                let pipe = Pipe()
                proc.executableURL = URL(fileURLWithPath: ghBin)
                proc.arguments = ["auth", "token", "--hostname", "github.com"]
                proc.standardInput = FileHandle.nullDevice
                proc.standardOutput = pipe
                proc.standardError = FileHandle.nullDevice
                var env = ProcessInfo.processInfo.environment
                env["PATH"] = ACPToolEnvironment.augmentedPATH(existing: env["PATH"] ?? "/usr/bin:/bin")
                proc.environment = env
                do { try proc.run() } catch { continuation.resume(returning: nil); return }
                let pid = proc.processIdentifier
                let killer = DispatchWorkItem {
                    if proc.isRunning {
                        proc.terminate()
                        DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) {
                            if proc.isRunning && pid > 0 { kill(pid, SIGKILL) }
                        }
                    }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: killer)
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                killer.cancel()
                guard proc.terminationStatus == 0 else { continuation.resume(returning: nil); return }
                let tok = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: tok.isEmpty ? nil : tok)
            }
        }
    }

    private static func isAgyCLIInstalled() -> Bool {
        ACPHostService.resolveAgentBinary(for: .agy) != nil
    }

    private static func isValidGLMJWT(_ token: String) -> Bool {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty, !parts[1].isEmpty, !parts[2].isEmpty else { return false }
        var payloadB64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while payloadB64.count % 4 != 0 { payloadB64.append("=") }
        guard let data = Data(base64Encoded: payloadB64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              !json.isEmpty else {
            return false
        }
        return true
    }

    private func loadSavedAccounts() {
        let agyInstalled = Self.isAgyCLIInstalled()
        let legacyByokMirrorSources: Set<String> = [
            "Direct / Env",
            "Anthropic Direct",
            "Google AI",
            "Z.AI International"
        ]
        var validAccounts: [SubscriptionProviderType: SubscriptionAccount] = [:]
        var validPools: [SubscriptionProviderType: [SubscriptionAccount]] = [:]
        if let poolData = UserDefaults.standard.data(forKey: accountPoolsDefaultsKey),
           let decodedPools = try? JSONDecoder().decode([SubscriptionProviderType: [SubscriptionAccount]].self, from: poolData) {
            for (prov, list) in decodedPools {
                var hydratedList: [SubscriptionAccount] = []
                for acc in list {
                    if legacyByokMirrorSources.contains(acc.source) {
                        deleteTokenFromKeychain(provider: "pool_\(prov.rawValue)_\(acc.id)")
                        continue
                    }
                    let tok = (loadTokenFromKeychain(provider: "pool_\(prov.rawValue)_\(acc.id)") ?? acc.sessionToken)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !Self.isCorruptedToken(tok), acc.isValid, !tok.isEmpty else { continue }
                    if tok == "agy_cli_bridge:active" && !agyInstalled { continue }
                    if prov == .deepseek && !tok.hasPrefix("sk-") { continue }
                    if prov == .glm && tok.hasPrefix("eyJhbGci") && !Self.isValidGLMJWT(tok) { continue }
                    var updated = acc
                    updated.sessionToken = tok
                    hydratedList.append(updated)
                }
                if !hydratedList.isEmpty {
                    validPools[prov] = hydratedList
                }
            }
        }
        var mergedDecoded: [SubscriptionProviderType: SubscriptionAccount] = [:]
        for suiteName in Self.companionSuites {
            if let suiteData = UserDefaults(suiteName: suiteName)?.data(forKey: userDefaultsKey),
               let d = try? JSONDecoder().decode([SubscriptionProviderType: SubscriptionAccount].self, from: suiteData) {
                for (k, v) in d where mergedDecoded[k] == nil {
                    mergedDecoded[k] = v
                }
            }
        }
        if let data = UserDefaults.standard.data(forKey: userDefaultsKey),
           let decoded = try? JSONDecoder().decode([SubscriptionProviderType: SubscriptionAccount].self, from: data) {
            for (k, v) in decoded {
                mergedDecoded[k] = v
            }
        }
        if !mergedDecoded.isEmpty {
            let decoded = mergedDecoded
            for (prov, acc) in decoded {
                if legacyByokMirrorSources.contains(acc.source) {
                    deleteTokenFromKeychain(provider: prov.rawValue)
                    continue
                }
                var loadedToken = acc.sessionToken
                if let keychainToken = loadTokenFromKeychain(provider: prov.rawValue) {
                    loadedToken = keychainToken
                } else if !loadedToken.isEmpty {
                    guard saveTokenToKeychain(provider: prov.rawValue, token: loadedToken) else { continue }
                }
                let tok = loadedToken.trimmingCharacters(in: .whitespacesAndNewlines)
                if Self.isCorruptedToken(tok) || (tok == "agy_cli_bridge:active" && !agyInstalled) || (prov == .deepseek && !tok.hasPrefix("sk-")) || (prov == .glm && tok.hasPrefix("eyJhbGci") && !Self.isValidGLMJWT(tok)) {
                    deleteTokenFromKeychain(provider: prov.rawValue)
                    continue
                }
                // STRICT SUBSCRIPTION ISOLATION:
                // Never mirror Subscription tokens into BYOK UserDefaults (`*_api_key`),
                // and never hydrate BYOK keys into Subscription pools.
                if acc.isValid && !tok.isEmpty {
                    var updatedAcc = acc
                    updatedAcc.sessionToken = tok
                    validAccounts[prov] = updatedAcc
                    _ = saveTokenToKeychain(provider: "pool_\(prov.rawValue)_\(updatedAcc.id)", token: tok)
                    var pool = validPools[prov] ?? []
                    if !pool.contains(where: { $0.sessionToken == tok }) {
                        pool.insert(updatedAcc, at: 0)
                    }
                    validPools[prov] = pool
                }
            }
        }

        self.accounts = validAccounts
        poolLock.lock()
        self.accountPools = validPools
        poolLock.unlock()
        persistAccounts()
    }
}
