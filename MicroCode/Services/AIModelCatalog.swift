//
//  AIModelCatalog.swift
//  MicroCode
//
//  Unified Real-Time Model Catalog & Dynamic Provider Discovery
//  Provides verified live frontier model fetching for BYOK (OpenAI, Gemini, Anthropic, DeepSeek, Groq, GLM),
//  Dotmini Cloud Sovereign AI, Local LLM engines (Ollama, LM Studio, MLX), and ACP Agent protocols.
//
//  Created & Designed by Dotmini Software
//  Founder & CEO: Tirawat Nantamas
//  Copyright © 2025-2026 Dotmini Software. All rights reserved.
//

import Foundation
import Combine
import AppKit

struct AIModelDefinition: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let provider: String
    let badge: String
    let inputPricePerMillion: Double
    let outputPricePerMillion: Double
    let inputTHBPerMillion: Double
    let outputTHBPerMillion: Double

    enum CodingKeys: String, CodingKey {
        case id, name, provider, badge
        case inputPricePerMillion, outputPricePerMillion
        case inputTHBPerMillion, outputTHBPerMillion
    }

    init(
        id: String,
        name: String? = nil,
        provider: String,
        badge: String = "",
        inputPricePerMillion: Double = 0,
        outputPricePerMillion: Double = 0,
        inputTHBPerMillion: Double = 0,
        outputTHBPerMillion: Double = 0
    ) {
        self.id = id
        self.name = name ?? id
        self.provider = provider
        self.badge = badge
        self.inputPricePerMillion = inputPricePerMillion
        self.outputPricePerMillion = outputPricePerMillion
        self.inputTHBPerMillion = inputTHBPerMillion
        self.outputTHBPerMillion = outputTHBPerMillion
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? self.id
        self.provider = try c.decode(String.self, forKey: .provider)
        self.badge = try c.decodeIfPresent(String.self, forKey: .badge) ?? ""
        self.inputPricePerMillion = try c.decodeIfPresent(Double.self, forKey: .inputPricePerMillion) ?? 0
        self.outputPricePerMillion = try c.decodeIfPresent(Double.self, forKey: .outputPricePerMillion) ?? 0
        self.inputTHBPerMillion = try c.decodeIfPresent(Double.self, forKey: .inputTHBPerMillion) ?? 0
        self.outputTHBPerMillion = try c.decodeIfPresent(Double.self, forKey: .outputTHBPerMillion) ?? 0
    }

    var fullDisplayName: String {
        AIModelCatalog.formatFullDisplayName(provider: provider, modelId: id, modelName: name)
    }

    /// Per-1M token rate in THB on Dotmini Cloud (exact server ledger rate when provided, else Upstream USD × 36.5 × 1.20).
    var cloudTHBRateSummary: String {
        let inTHB: Double
        let outTHB: Double
        if inputTHBPerMillion > 0 || outputTHBPerMillion > 0 {
            inTHB = inputTHBPerMillion
            outTHB = outputTHBPerMillion
        } else {
            let base = (inputPricePerMillion > 0 || outputPricePerMillion > 0)
                ? (input: inputPricePerMillion, output: outputPricePerMillion)
                : AIModelCatalog.estimatedUpstreamUSDPer1M(for: id)
            let multiplier = 36.5 * 1.20
            inTHB = base.input * multiplier
            outTHB = base.output * multiplier
        }
        func fmt(_ val: Double) -> String {
            if val >= 100 { return String(format: "฿%.0f", val) }
            if val >= 10 { return String(format: "฿%.1f", val) }
            return String(format: "฿%.2f", val)
        }
        return "\(fmt(inTHB))/\(fmt(outTHB)) · 1M"
    }
}

struct AIProviderDefinition: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let icon: String
    let endpoint: String
    var models: [AIModelDefinition]
}

/// Where one provider's model list currently comes from. Pickers and Settings show `summary()` next to the list so a
/// built-in or cached list is never mistaken for the provider's real, current one.
struct AIProviderModelStatus: Codable, Equatable {
    enum State: String, Codable {
        /// The last fetch succeeded: the list is exactly what the provider returned.
        case live
        /// The last fetch failed: showing the last list the provider returned (models badged CACHED).
        case cached
        /// No credentials, or never fetched successfully: showing the built-in list (models badged OFFLINE).
        case offline
        /// The provider has no model-list endpoint: showing the built-in list (models badged OFFLINE).
        case notLive
    }

    var state: State = .offline
    var lastSuccess: Date?
    var lastAttempt: Date?
    var lastError: String?
    var source: String?
    /// In-flight flag; never persisted.
    var isRefreshing = false

    enum CodingKeys: String, CodingKey {
        case state, lastSuccess, lastAttempt, lastError, source
    }

    var isLive: Bool { state == .live }

    /// One line for menus / Settings, e.g. "Live from provider · updated 12s ago".
    func summary(now: Date = Date()) -> String {
        if isRefreshing {
            if let lastSuccess { return "Refreshing live models… (last live list \(Self.ago(lastSuccess, now)))" }
            return "Fetching live models…"
        }
        switch state {
        case .live:
            let updated = lastSuccess.map { " · updated \(Self.ago($0, now))" } ?? ""
            let via = source.map { " · \($0)" } ?? ""
            return "Live from provider\(updated)\(via)"
        case .cached:
            let live = lastSuccess.map { " · last live list \(Self.ago($0, now))" } ?? ""
            return "Cached list · refresh failed: \(lastError ?? "unknown error")\(live)"
        case .offline:
            if let lastError { return "Offline built-in list · \(lastError)" }
            return "Offline built-in list · add credentials to load the provider's live models"
        case .notLive:
            return "Built-in list · this provider has no model-list endpoint"
        }
    }

    static func ago(_ date: Date, _ now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "\(seconds)s ago" }
        if seconds < 3600 { return "\(seconds / 60)m ago" }
        if seconds < 86_400 { return "\(seconds / 3600)h ago" }
        return "\(seconds / 86_400)d ago"
    }
}

/// What one provider's live model-list fetch produced.
enum AIModelListFetchOutcome {
    case live([AIModelDefinition], source: String?)
    case noCredentials
    case noListEndpoint
    case failed(String)
}

struct AIModelListHTTPError: Error {
    let message: String
    let isMissingEndpoint: Bool
}

enum AIModelListPagination {
    case none
    /// Anthropic `/v1/models`: `has_more` + `last_id` -> `after_id`.
    case anthropic
    /// Gemini `models.list`: `nextPageToken` -> `pageToken`.
    case gemini
    /// OpenAI-style lists: `has_more` + `last_id` -> `after`, or an absolute `next` URL.
    case openAICompatible
}

fileprivate extension URL {
    func replacingQueryItem(_ name: String, with value: String) -> URL? {
        guard var comps = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return nil }
        var items = (comps.queryItems ?? []).filter { $0.name != name }
        items.append(URLQueryItem(name: name, value: value))
        comps.queryItems = items
        return comps.url
    }
}

/// Keeps an open model-picker `NSMenu` in sync with the live catalog. The picker starts forced refreshes when it
/// opens; each bound submenu is rebuilt in place (only when its content changed) as results arrive, so the user never
/// has to close and reopen the menu to see the provider's current list.
@MainActor
final class LiveModelMenuBinder: NSObject, NSMenuDelegate {
    private struct Binding {
        let signature: () -> String
        let build: (NSMenu) -> Void
        let onOpen: (() -> Void)?
        var lastSignature: String
    }

    private var bindings: [ObjectIdentifier: Binding] = [:]
    private var menus: [NSMenu] = []
    private var titleTrackers: [(item: NSMenuItem, title: () -> String)] = []
    private var cancellables: Set<AnyCancellable> = []
    private var rebuildScheduled = false

    override init() {
        super.init()
        observe(AIModelCatalog.shared.objectWillChange)
        observe(SubscriptionAuthManager.shared.objectWillChange)
        observe(LocalLLMService.shared.objectWillChange)
        observe(LocalEcosystemDiscovery.shared.objectWillChange)
    }

    /// Fills `menu` with `build` now and again whenever `signature` changes while the picker is open.
    /// `onOpen` runs each time the submenu opens (used to start a refresh of that provider).
    func bind(_ menu: NSMenu, onOpen: (() -> Void)? = nil, signature: @escaping () -> String, build: @escaping (NSMenu) -> Void) {
        menu.delegate = self
        let current = signature()
        menu.removeAllItems()
        build(menu)
        bindings[ObjectIdentifier(menu)] = Binding(signature: signature, build: build, onOpen: onOpen, lastSignature: current)
        menus.append(menu)
    }

    /// Keeps a parent item's title (e.g. "OpenAI (No Key)") current without rebuilding its parent menu, which would
    /// close an open child submenu.
    func trackTitle(of item: NSMenuItem, _ title: @escaping () -> String) {
        item.title = title()
        titleTrackers.append((item: item, title: title))
    }

    /// Call once the menu has closed (`popUp` returned).
    func stop() {
        cancellables.removeAll()
        for menu in menus where menu.delegate === self {
            menu.delegate = nil
        }
        bindings.removeAll()
        menus.removeAll()
        titleTrackers.removeAll()
    }

    func menuWillOpen(_ menu: NSMenu) {
        bindings[ObjectIdentifier(menu)]?.onOpen?()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuildIfChanged(menu)
    }

    private func observe<P: Publisher>(_ publisher: P) where P.Failure == Never {
        publisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.scheduleRebuild()
                }
            }
            .store(in: &cancellables)
    }

    private func scheduleRebuild() {
        guard !rebuildScheduled else { return }
        rebuildScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.rebuildScheduled = false
                self.refreshAll()
            }
        }
    }

    private func refreshAll() {
        for tracker in titleTrackers {
            let title = tracker.title()
            if tracker.item.title != title { tracker.item.title = title }
        }
        for menu in menus {
            rebuildIfChanged(menu)
        }
    }

    private func rebuildIfChanged(_ menu: NSMenu) {
        let key = ObjectIdentifier(menu)
        guard var binding = bindings[key] else { return }
        let current = binding.signature()
        guard current != binding.lastSignature else { return }
        binding.lastSignature = current
        bindings[key] = binding
        menu.removeAllItems()
        binding.build(menu)
    }
}

/// The single source of truth for every model picker and usage record.
/// Dotmini's OpenAI-compatible `/models` response is preferred; a versioned
/// built-in catalog keeps the IDE usable offline and before sign-in.
@MainActor
final class AIModelCatalog: ObservableObject {
    static let shared = AIModelCatalog()

    @Published private(set) var providers: [AIProviderDefinition]
    @Published private(set) var cloudGatewayModels: [AIModelDefinition] = []
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var isRefreshing = false
    @Published private(set) var source = "Built-in catalog"
    @Published private(set) var cloudSource = "Fetching live models…"
    /// Per-provider provenance of each model list (live / cached / offline / no list endpoint), last success, last
    /// error and whether a fetch is in flight.
    @Published private(set) var providerStatus: [String: AIProviderModelStatus] = [:]

    /// 100% pure live models served by `microcode.dotmini.net/v1/models` — zero hardcoded placeholders.
    var dotminiCloudModels: [AIModelDefinition] {
        cloudGatewayModels
    }

    /// Groups `dotminiCloudModels` by true upstream provider for crisp Settings & Menu navigation.
    var dotminiCloudModelsByProvider: [(provider: String, providerName: String, models: [AIModelDefinition])] {
        let preferredOrder = ["openai", "gemini", "anthropic", "deepseek", "glm", "qwen", "grok", "typhoon", "openrouter", "omni"]
        var grouped: [String: [AIModelDefinition]] = [:]
        for m in cloudGatewayModels {
            grouped[m.provider, default: []].append(m)
        }
        let sortedKeys = grouped.keys.sorted { a, b in
            let ia = preferredOrder.firstIndex(of: a) ?? 999
            let ib = preferredOrder.firstIndex(of: b) ?? 999
            if ia != ib { return ia < ib }
            return a < b
        }
        return sortedKeys.compactMap { key in
            guard let list = grouped[key], !list.isEmpty else { return nil }
            return (provider: key, providerName: Self.friendlyProviderName(key), models: list)
        }
    }

    // v19: v18 persisted live lists mixed with built-in IDs and CLI-engine lists stored under API provider ids.
    private let cacheKey = "microcode.aiModelCatalog.v19"
    private let cloudGatewayCacheKey = "microcode.cloudGatewayModels.v2"
    private let refreshDateKey = "microcode.aiModelCatalogRefreshDate.v19"
    private let providerStatusKey = "microcode.aiModelCatalogProviderStatus.v1"
    private let refreshInterval: TimeInterval = 15 * 60 // 15-minute live model refresh TTL
    /// A full refresh where every fetch failed is not "fresh"; automatic (non-forced) retries wait this long.
    private let failedRefreshRetryInterval: TimeInterval = 60
    private var lastFullRefreshAttempt: Date?
    private var liveRefreshTask: Task<Void, Never>?
    private var pendingForcedRefresh: Task<Void, Never>?
    private var providerRefreshTasks: [String: Task<Void, Never>] = [:]
    private var pendingForcedProviderRefresh: [String: Task<Void, Never>] = [:]
    private var inFlightCounts: [String: Int] = [:]
    /// Per-provider fetch generations: a fetch that started earlier never overwrites the result of one that started
    /// later (e.g. a full refresh using the old key landing after the forced fetch for a just-changed/removed key).
    private var fetchGenerationCounter: [String: Int] = [:]
    private var subscriptionPickerFetchInFlight: Set<SubscriptionProviderType> = []
    private var subscriptionPickerFetchAt: [SubscriptionProviderType: Date] = [:]
    private var appliedFetchGeneration: [String: Int] = [:]

    /// Providers whose model list is fetched from a provider API in a full refresh.
    nonisolated static let liveRefreshProviderIDs: [String] = [
        "openai", "gemini", "anthropic", "deepseek", "glm", "groq", "grok", "qwen", "copilot", "aipass",
        "9router", "openrouter", "mistral", "kimi", "perch", "tokenme", "typhoon", "cerebras", "together",
        "fireworks", "nvidia", "perplexity", "minimax", "custom"
    ]

    /// CLI engines whose id equals an API provider id ("copilot", "qwen") are stored under this prefix so they never
    /// overwrite that provider's live API list.
    nonisolated static let ecosystemEngineProviderPrefix = "acp_"

    nonisolated static func isNamespacedEngineProviderID(_ id: String) -> Bool {
        id.hasPrefix(ecosystemEngineProviderPrefix)
    }

    nonisolated static let offlineBadge = "OFFLINE"
    nonisolated static let cachedBadge = "CACHED"
    nonisolated static let mediaBadges: Set<String> = ["IMAGE", "VIDEO", "MUSIC"]

    private init() {
        providers = Self.fallbackProviders.map(Self.builtInMarked)
        // Prune all legacy catalog cache versions (v1..v18) so UserDefaults never retains ~600KB+ of orphaned blobs
        for oldVer in 1..<19 {
            UserDefaults.standard.removeObject(forKey: "microcode.aiModelCatalog.v\(oldVer)")
            UserDefaults.standard.removeObject(forKey: "microcode.aiModelCatalogRefreshDate.v\(oldVer)")
        }
        for oldEcoVer in 1..<7 {
            UserDefaults.standard.removeObject(forKey: "microcode_ecosystem_discovered_models_v\(oldEcoVer)")
        }
        loadCachedCatalog()
        // Fetch live Dotmini Cloud gateway models immediately on launch; refresh full provider catalog shortly after
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.integrateEcosystemEngines(LocalEcosystemDiscovery.shared.engines)
            await self.refreshCloudProxyModels(forceRefresh: false)
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await self.refreshIfNeeded(force: false)
        }
    }

    func provider(_ id: String) -> AIProviderDefinition? {
        providers.first { $0.id == id }
    }

    func models(for provider: String) -> [AIModelDefinition] {
        self.provider(provider)?.models ?? []
    }

    func model(id: String) -> AIModelDefinition? {
        if let match = providers.lazy.filter({ $0.id != "omni" }).flatMap(\.models).first(where: { $0.id == id }) {
            return match
        }
        if let match = providers.lazy.flatMap(\.models).first(where: { $0.id == id }) {
            return match
        }
        // Cloud gateway models are no longer merged into BYOK lists; still resolvable for pricing / display.
        return cloudGatewayModels.first { $0.id == id }
    }

    /// Provenance of `providerID`'s current model list.
    func status(for providerID: String) -> AIProviderModelStatus {
        providerStatus[Self.canonicalProviderID(providerID)] ?? AIProviderModelStatus()
    }

    /// e.g. "Live from provider · updated 12s ago" / "Offline built-in list · add credentials …".
    func statusSummary(for providerID: String) -> String {
        status(for: providerID).summary()
    }

    nonisolated static func canonicalProviderID(_ id: String) -> String {
        let lower = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower == "github" ? "copilot" : lower
    }

    // MARK: - List badges (OFFLINE / CACHED)

    /// "FAST" -> "OFFLINE · FAST"; re-marking replaces an earlier OFFLINE/CACHED marker.
    nonisolated static func markedBadge(_ badge: String, as marker: String) -> String {
        let base = unmarkedBadge(badge)
        return base.isEmpty ? marker : "\(marker) · \(base)"
    }

    nonisolated static func unmarkedBadge(_ badge: String) -> String {
        for marker in [offlineBadge, cachedBadge] {
            if badge == marker { return "" }
            let prefix = "\(marker) · "
            if badge.hasPrefix(prefix) { return String(badge.dropFirst(prefix.count)) }
        }
        return badge
    }

    nonisolated static func marking(_ model: AIModelDefinition, as marker: String) -> AIModelDefinition {
        // Media badges drive the Image / Video / Music grouping, so they are never rewritten.
        guard !mediaBadges.contains(model.badge) else { return model }
        return AIModelDefinition(
            id: model.id,
            name: model.name,
            provider: model.provider,
            badge: markedBadge(model.badge, as: marker),
            inputPricePerMillion: model.inputPricePerMillion,
            outputPricePerMillion: model.outputPricePerMillion,
            inputTHBPerMillion: model.inputTHBPerMillion,
            outputTHBPerMillion: model.outputTHBPerMillion
        )
    }

    /// Cold-start provider list before live fetch completes: empty (only custom models) so hardcoded mock models are never shown.
    nonisolated static func builtInMarked(_ provider: AIProviderDefinition) -> AIProviderDefinition {
        guard provider.id != "omni", provider.id != "local" else { return provider }
        var copy = provider
        copy.models = []
        return copy
    }

    // MARK: - Menu grouping (instead of truncating long lists)

    /// Splits a long list into provider/family groups (keeping the list order inside each group); nil when the list is
    /// short enough to show flat.
    nonisolated static func menuFamilyGroups<T>(_ items: [T], id: (T) -> String, threshold: Int = 60) -> [(title: String, items: [T])]? {
        guard items.count > threshold else { return nil }
        var order: [String] = []
        var groups: [String: [T]] = [:]
        for item in items {
            let key = familyKey(id(item))
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(item)
        }
        guard order.count > 1 else { return nil }
        let collapseSingles = order.count > 24
        var result: [(title: String, items: [T])] = []
        var other: [T] = []
        for key in order {
            let list = groups[key] ?? []
            if collapseSingles && list.count == 1 {
                other.append(contentsOf: list)
            } else {
                result.append((title: "\(familyTitle(key)) (\(list.count))", items: list))
            }
        }
        if !other.isEmpty {
            result.append((title: "Other (\(other.count))", items: other))
        }
        return result
    }

    nonisolated static func familyKey(_ rawID: String) -> String {
        var id = rawID.lowercased()
        if id.hasPrefix("models/") { id.removeFirst("models/".count) }
        if id.hasPrefix("accounts/"), let range = id.range(of: "/models/") {
            id = String(id[range.upperBound...])
        }
        if let slash = id.firstIndex(of: "/") {
            return String(id[..<slash])
        }
        let letters = id.prefix(while: { $0.isLetter })
        if letters.count >= 2 { return String(letters) }
        if id.range(of: #"^o[0-9]"#, options: .regularExpression) != nil { return "o-series" }
        return id.split(whereSeparator: { "-_.:".contains($0) }).first.map(String.init) ?? id
    }

    nonisolated static func familyTitle(_ key: String) -> String {
        switch key {
        case "gpt": return "GPT"
        case "o-series": return "OpenAI o-series"
        case "glm": return "GLM"
        case "qwq": return "QwQ"
        case "deepseek", "deepseek-ai": return "DeepSeek"
        case "meta-llama": return "Meta Llama"
        case "x-ai": return "xAI"
        default: return key.capitalized
        }
    }

    nonisolated public static let legacyStaleModelIDs: Set<String> = [
        "gemini-2.0-flash",
        "gemini-1.5-flash",
        "gemini-1.5-pro",
        "claude-3-5-sonnet",
        "claude-3-7-sonnet",
        "claude-3-5-sonnet-20241022",
        "claude-3-7-sonnet-20250219",
        "typhoon-v2.1-12b-instruct",
        "typhoon-v2-70b-instruct",
        "typhoon-v2-r1-70b-preview",
        "typhoon-v2-8b-instruct"
    ]

    private static let acpProviderIDs: Set<String> = [
        "agy", "codex", "claude_code", "opencode", "zed",
        "gemini_cli", "cursor", "goose", "cline", "aider", "copilot", "qwen", "custom"
    ]

    func normalizedSelection(provider: String, model: String) -> (provider: String, model: String) {
        let keyMode = UserDefaults.standard.string(forKey: "aiKeyMode") ?? "direct"
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        var effectiveProvider = provider.trimmingCharacters(in: .whitespacesAndNewlines)
        if keyMode == "acp" {
            // Never let the BYOK API catalog overwrite an active external ACP / CLI agent selection
            // (e.g. cursor, goose, cline, aider, qwen, gemini_cli before live ACP models arrive).
            return (effectiveProvider, trimmed)
        }
        if keyMode == "enterprise" {
            let fallbackModel = EnterpriseAIAuthService.shared.activeProfile?.defaultModel ?? "gpt-4o"
            let fallbackProv = EnterpriseAIAuthService.shared.activeProfile?.dialect.brandIconKey ?? (effectiveProvider.isEmpty ? "openai" : effectiveProvider)
            return (fallbackProv, trimmed.isEmpty ? fallbackModel : trimmed)
        }
        
        // Never let "omni" claim third-party models in non-cloud modes; in Dotmini Cloud mode, preserve cloud selection
        if effectiveProvider == "omni" {
            let detected = StreamableAIProvider.detect(from: trimmed).rawValue
            if keyMode == "cloud" {
                if !dotminiCloudModels.isEmpty {
                    if trimmed.isEmpty || !dotminiCloudModels.contains(where: { $0.id == trimmed }) {
                        if let firstCloud = dotminiCloudModels.first {
                            return (firstCloud.provider, firstCloud.id)
                        }
                    }
                }
                if detected != "omni" && !trimmed.isEmpty {
                    effectiveProvider = detected
                }
            } else if detected != "omni" {
                effectiveProvider = detected
            } else {
                if keyMode == "subscription",
                   let subStr = UserDefaults.standard.string(forKey: "subscriptionActiveProvider"),
                   let subType = SubscriptionProviderType(rawValue: subStr) {
                    effectiveProvider = subType.aiProviderID
                } else {
                    effectiveProvider = "gemini"
                }
            }
        }
        
        if trimmed.isEmpty {
            if keyMode == "cloud", let firstCloud = dotminiCloudModels.first {
                return (firstCloud.provider, firstCloud.id)
            }
            let fallbackProvider = self.provider(effectiveProvider) ?? providers.first(where: { $0.id != "omni" }) ?? providers.first!
            return (fallbackProvider.id, fallbackProvider.models.first?.id ?? "")
        }
        
        let lower = trimmed.lowercased()
        // Only resolve bare provider name aliases ("gemini", "openai", "anthropic", "deepseek", "glm", "aipass", "tokenme", "typhoon")
        if lower == "gemini" || lower == "openai" || lower == "anthropic" || lower == "deepseek" || lower == "glm" || lower == "aipass" || lower == "tokenme" || lower == "typhoon" {
            let candidateModels = self.provider(effectiveProvider)?.models ?? self.provider(lower)?.models ?? []
            if let firstLive = candidateModels.first?.id {
                return (effectiveProvider, firstLive)
            }
        }
        
        if Self.legacyStaleModelIDs.contains(lower),
           let prov = self.provider(effectiveProvider),
           let firstLive = prov.models.first?.id,
           !Self.legacyStaleModelIDs.contains(firstLive.lowercased()) {
            return (prov.id, firstLive)
        }
        
        if self.provider(effectiveProvider)?.models.contains(where: { $0.id == trimmed }) == true {
            return (effectiveProvider, trimmed)
        }
        // If caller already specified a concrete provider (Subscription / BYOK / ACP / Local), respect it directly
        // and NEVER let "omni" (Dotmini Cloud) hijack the provider!
        let knownDirectProviders: Set<String> = [
            "gemini", "openai", "anthropic", "deepseek", "glm", "copilot", "aipass",
            "9router", "openrouter", "groq", "mistral", "kimi", "perplexity", "perch", "tokenme", "typhoon",
            "cerebras", "together", "fireworks", "minimax", "nvidia",
            "qwen", "grok", "local"
        ]
        if knownDirectProviders.contains(effectiveProvider) || Self.acpProviderIDs.contains(effectiveProvider) {
            return (effectiveProvider, trimmed)
        }
        
        let isCallerACP = Self.acpProviderIDs.contains(effectiveProvider)
        if let matchedProvider = providers.first(where: {
            $0.id != "omni" &&
            (isCallerACP || !Self.acpProviderIDs.contains($0.id)) &&
            $0.models.contains(where: { $0.id == trimmed })
        }) {
            return (matchedProvider.id, trimmed)
        }
        // Direct pass-through of any live model returned by API or subscription
        return (effectiveProvider, trimmed)
    }

    func refreshIfNeeded(force: Bool = false) async {
        if !force, liveRefreshTask == nil, pendingForcedRefresh == nil {
            if let lastUpdated, Date().timeIntervalSince(lastUpdated) < refreshInterval { return }
            // The last full refresh failed everywhere (offline?): don't hammer providers on every caller.
            if let lastFullRefreshAttempt, Date().timeIntervalSince(lastFullRefreshAttempt) < failedRefreshRetryInterval { return }
        }
        await refreshLiveProviderModels(force: force)
    }

    /// Dynamically fetches models directly from every provider API (OpenAI, Gemini, Anthropic, DeepSeek, Groq, Grok,
    /// GLM, Qwen, Copilot, TH-AI Passport, OpenAI-compatible routers, Perplexity, MiniMax, Custom URL), subscription
    /// lists and local installed engines in parallel.
    ///
    /// Single flight: a caller arriving mid-refresh shares the running one. A forced refresh arriving mid-refresh is
    /// never dropped: it waits for the running one and then runs a fresh refresh (all forced callers arriving during
    /// the same run share that one follow-up).
    public func refreshLiveProviderModels(force: Bool = false) async {
        if let pending = pendingForcedRefresh {
            await pending.value
            return
        }
        if let running = liveRefreshTask {
            guard force else {
                await running.value
                return
            }
            let pending = Task { @MainActor [weak self] () -> Void in
                await running.value
                guard let self else { return }
                self.pendingForcedRefresh = nil
                await self.startLiveRefresh(force: true)
            }
            pendingForcedRefresh = pending
            await pending.value
            return
        }
        await startLiveRefresh(force: force)
    }

    private func startLiveRefresh(force: Bool) async {
        let task = Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            await self.performLiveProviderRefresh(force: force)
        }
        liveRefreshTask = task
        isRefreshing = true
        await task.value
        if liveRefreshTask == task {
            liveRefreshTask = nil
            isRefreshing = false
        }
    }

    private func performLiveProviderRefresh(force: Bool) async {
        lastFullRefreshAttempt = Date()
        let ids = Self.liveRefreshProviderIDs
        var generations: [String: Int] = [:]
        for id in ids { generations[id] = beginFetch(id) }

        async let cloudTask: Bool = fetchCloudGatewayModels(forceRefresh: force)
        async let ecosystemTask: Void = LocalEcosystemDiscovery.shared.refresh()

        var successes = 0
        var failures = 0
        await withTaskGroup(of: (String, AIModelListFetchOutcome).self) { group in
            for id in ids {
                group.addTask { [weak self] () -> (String, AIModelListFetchOutcome) in
                    guard let self else { return (id, .failed("Cancelled")) }
                    return (id, await self.fetchOutcome(for: id))
                }
            }
            for await (id, outcome) in group {
                switch outcome {
                case .live: successes += 1
                case .failed: failures += 1
                case .noCredentials, .noListEndpoint: break
                }
                apply(outcome, to: id, generation: generations[id] ?? 0)
                endFetch(id)
            }
        }

        let cloudSucceeded = await cloudTask
        _ = await ecosystemTask
        await SubscriptionAuthManager.shared.refreshSubscriptionModelLists()
        integrateLocalModels()
        rebuildOmniCloudCatalog()
        syncAllSubscriptionModels()
        syncActiveAppStateSelection()
        // A refresh where every fetch failed must not make a stale catalog look fresh for 15 minutes.
        if successes > 0 || cloudSucceeded || failures == 0 {
            lastUpdated = Date()
        }
        let liveCount = providerStatus.values.filter(\.isLive).count
        source = "Live API & CLI Discovery (\(providers.flatMap(\.models).count) models · \(liveCount) live providers)"
        saveCachedCatalog()
        IdleStateCompactor.relieveAllMallocZones()
    }

    /// Refreshes one provider's live list. With `force: false` the fetch is skipped when its last attempt is younger
    /// than `maxAge`. A forced request arriving while that provider is already being fetched waits for it and then
    /// fetches again (so a just-changed key is always used).
    public func refreshProvider(_ providerID: String, force: Bool = true, maxAge: TimeInterval = 60) async {
        let id = Self.canonicalProviderID(providerID)
        guard !id.isEmpty else { return }
        if !force, let last = providerStatus[id]?.lastAttempt, Date().timeIntervalSince(last) < maxAge { return }
        if let pending = pendingForcedProviderRefresh[id] {
            await pending.value
            return
        }
        if let running = providerRefreshTasks[id] {
            guard force else {
                await running.value
                return
            }
            let pending = Task { @MainActor [weak self] () -> Void in
                await running.value
                guard let self else { return }
                self.pendingForcedProviderRefresh[id] = nil
                await self.startProviderRefresh(id)
            }
            pendingForcedProviderRefresh[id] = pending
            await pending.value
            return
        }
        await startProviderRefresh(id)
    }

    private func startProviderRefresh(_ id: String) async {
        let task = Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            await self.performProviderRefresh(id)
        }
        providerRefreshTasks[id] = task
        await task.value
        if providerRefreshTasks[id] == task {
            providerRefreshTasks[id] = nil
        }
    }

    private func performProviderRefresh(_ id: String) async {
        switch id {
        case "local":
            beginFetch("local")
            await LocalLLMService.shared.scanForServers()
            endFetch("local")
            integrateLocalModels()
        case "omni", "cloud":
            _ = await fetchCloudGatewayModels(forceRefresh: true)
        case _ where Self.acpProviderIDs.contains(id) || Self.isNamespacedEngineProviderID(id):
            await LocalEcosystemDiscovery.shared.refresh()
        case _ where Self.liveRefreshProviderIDs.contains(id):
            let generation = beginFetch(id)
            let outcome = await fetchOutcome(for: id)
            apply(outcome, to: id, generation: generation)
            endFetch(id)
        default:
            // Unknown id (e.g. a Dotmini Cloud upstream name): the gateway is the only live source for it.
            _ = await fetchCloudGatewayModels(forceRefresh: false)
        }
        syncAllSubscriptionModels()
        syncActiveAppStateSelection()
        saveCachedCatalog()
    }

    /// Model picker opened: force-refresh the provider(s) the user is on right now, TTL-refresh everything else.
    /// Open menus bound through `LiveModelMenuBinder` update in place as results land.
    public func refreshForModelPicker(activeProviderID: String, keyMode: String? = nil) {
        let mode = keyMode ?? UserDefaults.standard.string(forKey: "aiKeyMode") ?? "direct"
        Task { @MainActor [weak self] () -> Void in
            guard let self else { return }
            switch mode {
            case "subscription":
                // Single flight + 15 s floor: rapid picker open/close must not fan out parallel requests with the
                // user's OAuth token (failures do not update the provider's fetchedAt, so its own TTL can't throttle).
                let sub = SubscriptionAuthManager.shared.activeProvider
                if self.subscriptionPickerFetchInFlight.contains(sub) { break }
                if let last = self.subscriptionPickerFetchAt[sub], Date().timeIntervalSince(last) < 15 { break }
                self.subscriptionPickerFetchInFlight.insert(sub)
                self.subscriptionPickerFetchAt[sub] = Date()
                await SubscriptionAuthManager.shared.fetchLiveModels(for: sub)
                self.subscriptionPickerFetchInFlight.remove(sub)
            case "cloud":
                _ = await self.fetchCloudGatewayModels(forceRefresh: true)
            case "acp":
                // Local agents that can list their models (agy, opencode) re-query on picker open (60 s cache);
                // ACP agents report their own list in-session, so this returns immediately for them.
                await LocalEcosystemDiscovery.shared.refreshLiveModels(for: activeProviderID)
            case "enterprise":
                break
            default:
                let id = activeProviderID.trimmingCharacters(in: .whitespacesAndNewlines)
                if !id.isEmpty {
                    await self.refreshProvider(id, force: true)
                }
            }
            await self.refreshIfNeeded(force: false)
        }
    }

    /// A key / base URL / sign-in for these providers was added, changed or removed: fetch each one now (forced).
    /// A removed credential resolves to "no credentials" and puts that provider back to its built-in, OFFLINE list.
    public func credentialsDidChange(for providerIDs: [String]) {
        for id in Set(providerIDs.map(Self.canonicalProviderID)) where !id.isEmpty {
            Task { @MainActor [weak self] () -> Void in
                guard let self else { return }
                await self.refreshProvider(id, force: true)
            }
        }
    }

    // MARK: - Per-provider state

    @discardableResult
    private func beginFetch(_ id: String) -> Int {
        defer {
            var status = providerStatus[id] ?? AIProviderModelStatus()
            if !status.isRefreshing {
                status.isRefreshing = true
                providerStatus[id] = status
            }
        }
        inFlightCounts[id, default: 0] += 1
        let generation = (fetchGenerationCounter[id] ?? 0) + 1
        fetchGenerationCounter[id] = generation
        return generation
    }

    private func endFetch(_ id: String) {
        let remaining = max(0, (inFlightCounts[id] ?? 1) - 1)
        inFlightCounts[id] = remaining
        guard remaining == 0 else { return }
        var status = providerStatus[id] ?? AIProviderModelStatus()
        status.isRefreshing = false
        providerStatus[id] = status
    }

    private func apply(_ outcome: AIModelListFetchOutcome, to providerID: String, generation: Int) {
        // A newer fetch for this provider already landed: this older result (e.g. made with a since-changed key) is stale.
        guard generation > (appliedFetchGeneration[providerID] ?? 0) else { return }
        appliedFetchGeneration[providerID] = generation
        var status = providerStatus[providerID] ?? AIProviderModelStatus()
        status.lastAttempt = Date()
        switch outcome {
        case .live(let models, let via):
            setModels(models, for: providerID)
            status.state = .live
            status.lastSuccess = Date()
            status.lastError = nil
            status.source = via
        case .noCredentials:
            resetToBuiltIn(providerID)
            status.state = .offline
            status.lastError = nil
            status.source = nil
        case .noListEndpoint:
            // Providers without a `GET /models` endpoint (e.g. Perplexity, MiniMax) keep their curated official
            // model list when credentials are configured, instead of wiping the picker to empty.
            if let fallback = Self.fallbackProviders.first(where: { $0.id == providerID }), !fallback.models.isEmpty {
                let curated = fallback.models.map { Self.marking($0, as: "API") }
                setModels(curated, for: providerID)
                status.source = "Curated Official API"
            } else {
                resetToBuiltIn(providerID)
                status.source = nil
            }
            status.state = .notLive
            status.lastError = nil
        case .failed(let message):
            status.lastError = message
            let showingLiveList = status.state == .live || status.state == .cached
            if showingLiveList, let idx = providers.firstIndex(where: { $0.id == providerID }), !providers[idx].models.isEmpty {
                // Keep the last list the provider really returned, flagged as cached.
                providers[idx].models = providers[idx].models.map { $0.badge == "CUSTOM" ? $0 : Self.marking($0, as: Self.cachedBadge) }
                status.state = .cached
            } else {
                resetToBuiltIn(providerID)
                status.state = .offline
            }
        }
        providerStatus[providerID] = status
    }

    /// The provider's live list, exactly, plus the user's own registered custom model IDs on top.
    private func setModels(_ models: [AIModelDefinition], for providerID: String) {
        let finalModels = withUserCustomModels(models, providerID: providerID)
        if let idx = providers.firstIndex(where: { $0.id == providerID }) {
            providers[idx].models = finalModels
        } else if let fallback = Self.fallbackProviders.first(where: { $0.id == providerID }) {
            var def = fallback
            def.models = finalModels
            providers.append(def)
        } else {
            providers.append(AIProviderDefinition(
                id: providerID,
                name: Self.friendlyProviderName(providerID),
                icon: "sparkles",
                endpoint: StreamableAIProvider(rawValue: providerID)?.directBaseURL ?? providerID,
                models: finalModels
            ))
        }
    }

    /// Clears non-custom models when credentials are missing or no live list has been fetched yet (no hardcoded mock lists).
    private func resetToBuiltIn(_ providerID: String) {
        guard let idx = providers.firstIndex(where: { $0.id == providerID }) else { return }
        providers[idx].models = withUserCustomModels([], providerID: providerID)
    }

    private func withUserCustomModels(_ models: [AIModelDefinition], providerID: String) -> [AIModelDefinition] {
        let customs = UserDefaults.standard.stringArray(forKey: "microcode_custom_models_\(providerID)") ?? []
        guard !customs.isEmpty else { return models }
        var result = models
        for cid in customs where !result.contains(where: { $0.id == cid }) {
            result.insert(AIModelDefinition(id: cid, name: Self.formatModelName(cid), provider: providerID, badge: "CUSTOM"), at: 0)
        }
        return result
    }

    public func integrateEcosystemEngines(_ engines: [EcosystemEngineInfo]) {
        let apiProviderIDs = Set(Self.fallbackProviders.map(\.id))
        for engine in engines {
            guard !engine.models.isEmpty else { continue }
            // A CLI engine named like an API provider ("copilot", "qwen") gets its own namespaced entry instead of
            // overwriting that provider's live API list.
            let collides = apiProviderIDs.contains(engine.id)
            let providerID = collides ? Self.ecosystemEngineProviderPrefix + engine.id : engine.id
            if let idx = providers.firstIndex(where: { $0.id == providerID }) {
                providers[idx].models = engine.models
            } else {
                let newProvider = AIProviderDefinition(
                    id: providerID,
                    name: collides ? "\(engine.name) (CLI)" : engine.name,
                    icon: engine.icon,
                    endpoint: "local://\(engine.id)",
                    models: engine.models
                )
                // Append ACP engines at the end so they never shadow standard Subscription/BYOK providers
                providers.append(newProvider)
            }
        }

        rebuildOmniCloudCatalog()
        syncAllSubscriptionModels()
        syncActiveAppStateSelection()
        saveCachedCatalog()
    }

    private func rebuildOmniCloudCatalog() {
        guard let omniIdx = providers.firstIndex(where: { $0.id == "omni" }) else { return }
        // Only keep real live Sovereign Omni models returned by the server (never hardcode fake models).
        let omniOnly = cloudGatewayModels.filter { $0.provider == "omni" || $0.id.lowercased().hasPrefix("omni") }
        providers[omniIdx].models = omniOnly
    }

    private func syncActiveAppStateSelection() {
        guard let appState = AppState.shared else { return }
        let mode = UserDefaults.standard.string(forKey: "aiKeyMode") ?? ""
        if mode == "acp" || mode == "enterprise" {
            return
        }
        if mode == "subscription" {
            // Re-validated against the active subscription's live list only; a still-served model is never switched.
            SubscriptionAuthManager.shared.revalidateSelection(appState: appState)
            return
        }
        let currentProv = appState.aiProvider
        let currentMod = appState.aiModel
        let normalized = normalizedSelection(provider: currentProv, model: currentMod)
        if normalized.provider != currentProv || normalized.model != currentMod {
            appState.aiProvider = normalized.provider
            appState.aiModel = normalized.model
            appState.saveSettings()
        }
    }

    public func syncAllSubscriptionModels() {
        for subProv in SubscriptionProviderType.allCases where subProv != .copilot {
            SubscriptionAuthManager.shared.syncLiveModelsFromCatalog(for: subProv)
        }
    }

    public func refreshCloudProxyModels(forceRefresh: Bool = false) async {
        _ = await fetchCloudGatewayModels(forceRefresh: forceRefresh)
    }

    /// Dotmini Cloud gateway list. Feeds the Cloud menu / Omni entries only — never injected into BYOK provider lists.
    @discardableResult
    private func fetchCloudGatewayModels(forceRefresh: Bool) async -> Bool {
        let base = StreamableAIProvider.cloudProxyURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let urlString = forceRefresh ? "\(base)/models?refresh=1" : "\(base)/models"
        guard let url = URL(string: urlString) else { return false }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let sessionToken = await SupabaseAuthService.shared.refreshAccessTokenIfNeeded()
        let authorization = DotminiPlatformKeyService.shared.authorizationToken
            ?? sessionToken
            ?? ""
        if !authorization.isEmpty {
            request.setValue("Bearer \(authorization)", forHTTPHeaderField: "Authorization")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                cloudSource = cloudGatewayModels.isEmpty
                    ? (code == 401 ? "Sign in to load Dotmini Cloud models" : "Cloud catalog unavailable (HTTP \(code))")
                    : "\(cloudGatewayModels.count) cached models"
                return false
            }
            let entries = try Self.decodeRemoteModels(data)
            guard !entries.isEmpty else {
                cloudSource = cloudGatewayModels.isEmpty
                    ? "No Dotmini Cloud models returned"
                    : "\(cloudGatewayModels.count) cached models"
                return false
            }
            var gatewayList: [AIModelDefinition] = []
            var seenGateway = Set<String>()
            var seenProviders = Set<String>()
            for item in entries {
                let rawID = item.id.replacingOccurrences(of: "models/", with: "")
                guard Self.isChatModel(rawID), seenGateway.insert(rawID).inserted else { continue }
                let provID = Self.inferProvider(rawID, ownedBy: item.ownedBy)
                seenProviders.insert(provID)
                let fallbackUSD = Self.estimatedUpstreamUSDPer1M(for: rawID)
                let cleanDisplayName = Self.preferredCloudDisplayName(rawID: rawID, serverName: item.name)
                gatewayList.append(AIModelDefinition(
                    id: rawID,
                    name: cleanDisplayName,
                    provider: provID,
                    badge: "",
                    inputPricePerMillion: item.inputUSDPer1M ?? fallbackUSD.input,
                    outputPricePerMillion: item.outputUSDPer1M ?? fallbackUSD.output,
                    inputTHBPerMillion: item.inputTHBPer1M ?? 0,
                    outputTHBPerMillion: item.outputTHBPer1M ?? 0
                ))
            }
            gatewayList.sort { a, b in
                let sa = Self.universalModelPriorityScore(a.id)
                let sb = Self.universalModelPriorityScore(b.id)
                if sa != sb { return sa > sb }
                return a.id.localizedStandardCompare(b.id) == .orderedDescending
            }
            cloudGatewayModels = gatewayList
            cloudSource = "\(gatewayList.count) live models · \(seenProviders.count) providers"
            if let encoded = try? JSONEncoder().encode(gatewayList) {
                UserDefaults.standard.set(encoded, forKey: cloudGatewayCacheKey)
            }
            rebuildOmniCloudCatalog()
            return true
        } catch {
            cloudSource = cloudGatewayModels.isEmpty
                ? "Unable to reach Dotmini Cloud"
                : "\(cloudGatewayModels.count) cached models"
            return false
        }
    }

    // MARK: - Live fetch: shared HTTP + parsing (off the main actor)

    /// GETs a model list and follows its pagination to the end. Any failed page fails the whole fetch, so a
    /// truncated list is never presented as the provider's live list.
    nonisolated static func fetchModelRows(
        firstURL: URL,
        headers: [String: String],
        timeout: TimeInterval,
        pagination: AIModelListPagination
    ) async -> Result<[[String: Any]], AIModelListHTTPError> {
        var rows: [[String: Any]] = []
        var nextURL: URL? = firstURL
        var seenCursors = Set<String>()
        var pages = 0
        while let url = nextURL, pages < 100 {
            pages += 1
            var request = URLRequest(url: url, timeoutInterval: timeout)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            for (field, value) in headers {
                request.setValue(value, forHTTPHeaderField: field)
            }
            let fetched: (Data, URLResponse)
            do {
                fetched = try await URLSession.shared.data(for: request)
            } catch {
                return .failure(AIModelListHTTPError(message: error.localizedDescription, isMissingEndpoint: false))
            }
            let (data, response) = fetched
            guard let http = response as? HTTPURLResponse else {
                return .failure(AIModelListHTTPError(message: "No HTTP response", isMissingEndpoint: false))
            }
            guard (200..<300).contains(http.statusCode) else {
                let reason = HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
                return .failure(AIModelListHTTPError(
                    message: "HTTP \(http.statusCode) (\(reason))",
                    isMissingEndpoint: [404, 405, 501].contains(http.statusCode)
                ))
            }
            guard let object = try? JSONSerialization.jsonObject(with: data) else {
                return .failure(AIModelListHTTPError(message: "Model list is not JSON", isMissingEndpoint: false))
            }
            var envelope: [String: Any] = [:]
            var pageRows: [[String: Any]] = []
            if let array = object as? [[String: Any]] {
                pageRows = array
            } else if let dict = object as? [String: Any] {
                envelope = dict
                if let list = (dict["data"] as? [[String: Any]]) ?? (dict["models"] as? [[String: Any]]) {
                    pageRows = list
                } else if dict["error"] != nil {
                    return .failure(AIModelListHTTPError(message: "Provider returned an error", isMissingEndpoint: false))
                } else if dict["data"] != nil || dict["models"] != nil {
                    pageRows = []
                } else {
                    return .failure(AIModelListHTTPError(message: "Unexpected model-list format", isMissingEndpoint: false))
                }
            } else {
                return .failure(AIModelListHTTPError(message: "Unexpected model-list format", isMissingEndpoint: false))
            }
            rows.append(contentsOf: pageRows)
            nextURL = nextPageURL(after: url, envelope: envelope, pageRows: pageRows, pagination: pagination, seenCursors: &seenCursors)
        }
        return .success(rows)
    }

    nonisolated private static func nextPageURL(
        after url: URL,
        envelope: [String: Any],
        pageRows: [[String: Any]],
        pagination: AIModelListPagination,
        seenCursors: inout Set<String>
    ) -> URL? {
        guard !pageRows.isEmpty else { return nil }
        switch pagination {
        case .none:
            return nil
        case .gemini:
            guard let token = envelope["nextPageToken"] as? String, !token.isEmpty, seenCursors.insert(token).inserted else { return nil }
            return url.replacingQueryItem("pageToken", with: token)
        case .anthropic, .openAICompatible:
            if pagination == .openAICompatible,
               let next = envelope["next"] as? String, !next.isEmpty,
               let nextURL = URL(string: next, relativeTo: url)?.absoluteURL,
               // The next page is fetched with the same Authorization header: never follow it to another origin
               // (or downgrade https -> http), or a relay could harvest the user's key.
               nextURL.scheme?.lowercased() == url.scheme?.lowercased(),
               nextURL.host?.lowercased() == url.host?.lowercased(),
               nextURL.port == url.port,
               seenCursors.insert(nextURL.absoluteString).inserted {
                return nextURL
            }
            guard (envelope["has_more"] as? Bool) == true,
                  let last = (envelope["last_id"] as? String) ?? (pageRows.last?["id"] as? String),
                  seenCursors.insert(last).inserted else { return nil }
            return url.replacingQueryItem(pagination == .anthropic ? "after_id" : "after", with: last)
        }
    }

    /// `created` (Unix s / ms) or `created_at` (ISO 8601) as Unix seconds.
    nonisolated static func createdTimestamp(_ item: [String: Any]) -> Double? {
        for key in ["created", "created_at", "createdAt"] {
            if let number = item[key] as? NSNumber {
                let value = number.doubleValue
                guard value > 0 else { continue }
                return value > 100_000_000_000 ? value / 1000 : value
            }
            if let text = item[key] as? String, !text.isEmpty {
                if let date = try? Date(text, strategy: .iso8601) { return date.timeIntervalSince1970 }
                if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
                    return date.timeIntervalSince1970
                }
                if let value = Double(text), value > 0 { return value > 100_000_000_000 ? value / 1000 : value }
            }
        }
        return nil
    }

    /// Newest first by the API's own timestamp; the version-score ladder only breaks ties / orders undated lists.
    nonisolated static func sortNewestFirst(_ entries: [(model: AIModelDefinition, created: Double?)], score: (String) -> Int) -> [AIModelDefinition] {
        let scored = entries.map { (model: $0.model, created: $0.created ?? 0, score: score($0.model.id)) }
        return scored.sorted { a, b in
            if a.created != b.created { return a.created > b.created }
            if a.score != b.score { return a.score > b.score }
            return a.model.id.localizedStandardCompare(b.model.id) == .orderedDescending
        }.map(\.model)
    }

    nonisolated static func tieBreakScore(providerId: String, modelId: String) -> Int {
        switch providerId {
        case "openai": return openAIModelSortScore(modelId)
        case "anthropic": return claudeModelSortScore(modelId)
        case "gemini": return geminiModelSortScore(modelId)
        case "glm": return glmModelSortScore(modelId)
        default: return universalModelPriorityScore(modelId)
        }
    }

    /// Capability data from the API itself. true = chat-capable, false = not, nil = the API says nothing.
    nonisolated static func chatCapabilityVerdict(_ item: [String: Any]) -> Bool? {
        if let methods = item["supportedGenerationMethods"] as? [String] {             // Gemini
            return methods.contains("generateContent")
        }
        if let arch = item["architecture"] as? [String: Any] {                           // OpenRouter
            if let output = arch["output_modalities"] as? [String] {
                let input = (arch["input_modalities"] as? [String]) ?? ["text"]
                return output.contains("text") && input.contains("text")
            }
            if let modality = arch["modality"] as? String, let arrow = modality.range(of: "->") {
                return modality[arrow.upperBound...].contains("text") && modality[..<arrow.lowerBound].contains("text")
            }
        }
        if let caps = item["capabilities"] as? [String: Any] {
            if let chat = caps["completion_chat"] as? Bool { return chat }                // Mistral
            if let type = (caps["type"] as? String)?.lowercased() { return type == "chat" } // GitHub Copilot
            if let chat = caps["chat"] as? Bool { return chat }
        }
        if let type = (item["type"] as? String)?.lowercased() {                          // Together and others
            if ["chat", "language", "code"].contains(type) { return true }
            if ["embedding", "embeddings", "image", "moderation", "rerank", "audio", "transcribe", "video", "tts", "stt"].contains(type) {
                return false
            }
        }
        if let active = item["active"] as? Bool, !active { return false }                 // Groq: retired models
        return nil
    }

    /// Lower-cased alphanumeric tokens of a model id ("text-embedding-3-small" -> text, embedding, 3, small).
    nonisolated static func nameTokens(_ id: String) -> Set<String> {
        Set(id.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
    }

    /// OpenAI families that are not chat models, matched as id prefixes (never bare substrings).
    nonisolated static let openAINonChatPattern = #"^(dall-e|whisper|tts|text-embedding|omni-moderation|text-moderation|babbage|davinci|gpt-image|chatgpt-image|sora)"#

    nonisolated static func isOpenAIChatModel(_ id: String) -> Bool {
        let lower = id.lowercased()
        if lower.range(of: openAINonChatPattern, options: .regularExpression) != nil { return false }
        if lower.contains("computer-use") { return false }       // Responses-only computer-use tool model
        if lower.hasSuffix("-instruct") { return false }         // Legacy /v1/completions-only model
        // OpenAI BYOK routes via /v1/chat/completions; exclude Responses-API-only models that return HTTP 404 there.
        if lower.hasPrefix("codex-") || lower.contains("-codex")
            || lower == "o1-pro" || lower.hasPrefix("o1-pro-")
            || lower == "o3-pro" || lower.hasPrefix("o3-pro-")
            || lower == "gpt-5-pro" || lower.hasPrefix("gpt-5-pro-") {
            return false
        }
        let tokens = nameTokens(lower)
        if tokens.contains("realtime") || tokens.contains("transcribe") { return false }
        return isChatModel(lower)
    }

    nonisolated static func isGeminiChatModel(_ id: String) -> Bool {
        let lower = id.lowercased()
        let tokens = nameTokens(lower)
        let excluded: Set<String> = ["tts", "image", "embedding", "embed", "lyria", "veo", "imagen", "antigravity", "aqa"]
        if !tokens.isDisjoint(with: excluded) { return false }
        if lower.contains("computer-use") || lower.contains("deep-research") || lower.contains("native-audio") { return false }
        return true
    }

    nonisolated static func liveBadge(providerId: String, modelId: String, hasCustomBase: Bool) -> String {
        if hasCustomBase {
            return (providerId == "openai" || providerId == "anthropic") ? "CUSTOM URL" : "TUNNEL / URL"
        }
        let lower = modelId.lowercased()
        switch providerId {
        case "openai":
            if lower.contains("reason") || lower.range(of: #"^o[0-9]"#, options: .regularExpression) != nil { return "REASONING" }
            if lower.contains("codex") { return "AGENT" }
            if lower.contains("mini") || lower.contains("flash") || lower.contains("nano") || lower.contains("luna") { return "FAST" }
            if lower.contains("astra") || lower.contains("sol") || lower.contains("pro") || lower.contains("plus") || lower.contains("max") { return "FLAGSHIP" }
            if lower.contains("preview") || lower.contains("exp") { return "PREVIEW" }
            return "CHAT"
        case "anthropic":
            if lower.contains("opus") { return "REASONING" }
            if lower.contains("sonnet") { return "AGENT" }
            if lower.contains("haiku") { return "FAST" }
            return "CLAUDE"
        case "gemini":
            if lower.contains("argon") { return "FLAGSHIP" }
            if lower.contains("thinking") { return "THINKING" }
            if lower.contains("pro") { return "PRO" }
            if lower.contains("flash") { return "FAST" }
            return "GEMINI"
        case "deepseek":
            if lower.contains("reasoner") || lower.contains("r1") { return "REASONING" }
            if lower.contains("pro") { return "FLAGSHIP" }
            if lower.contains("flash") { return "FAST" }
            return "CHAT"
        case "glm":
            if lower.contains("5.3") || lower.contains("5.2") || lower.contains("5.1") || lower.contains("plus") { return "FLAGSHIP" }
            if lower.contains("codegeex") { return "CODE" }
            if lower.contains("air") || lower.contains("turbo") { return "FAST" }
            return "CHAT"
        case "grok":
            if lower.contains("mini") { return "FAST" }
            if lower.contains("reason") || lower.contains("think") { return "REASONING" }
            return "GROK"
        case "groq":
            if lower.contains("deepseek") { return "REASONING" }
            if lower.contains("llama") { return "LLAMA" }
            return "FAST"
        case "qwen":
            return lower.contains("coder") ? "CODE" : "QWEN"
        case "copilot":
            if lower.contains("sonnet") { return "AGENT" }
            if lower.contains("o3") || lower.contains("o1") { return "REASONING" }
            return "COPILOT"
        case "typhoon":
            return "THAI"
        case "tokenme" where lower.contains("nvfp4"):
            return "NVFP4"
        default:
            if lower.contains("code") || lower.contains("devstral") { return "CODE" }
            if lower.contains("reason") || lower.contains("r1") || lower.contains("thinking") { return "REASONING" }
            if lower.contains("flash") || lower.contains("mini") || lower.contains("8b") || lower.contains("small") { return "FAST" }
            return providerId.uppercased()
        }
    }

    /// Any OpenAI-compatible `GET {base}/models` (OpenAI, DeepSeek, Groq, xAI, DashScope, routers, Perplexity,
    /// MiniMax, Custom URL / tunnels). Falls back to Ollama `/api/tags` for custom endpoints.
    nonisolated static func fetchOpenAICompatibleModels(
        providerId: String,
        url: URL,
        headers: [String: String],
        timeout: TimeInterval,
        hasCustomBase: Bool,
        apiKey: String,
        baseURL: String
    ) async -> AIModelListFetchOutcome {
        let result = await fetchModelRows(firstURL: url, headers: headers, timeout: timeout, pagination: .openAICompatible)
        var rows: [[String: Any]] = []
        var fetchError: AIModelListHTTPError?
        switch result {
        case .success(let fetchedRows): rows = fetchedRows
        case .failure(let error): fetchError = error
        }
        if rows.isEmpty && hasCustomBase {
            rows = await probeOllamaTagsFallback(baseURL: baseURL, apiKey: apiKey)
        }
        if rows.isEmpty {
            if let fetchError {
                return fetchError.isMissingEndpoint ? .noListEndpoint : .failed(fetchError.message)
            }
            return .failed("Provider returned no models")
        }

        var entries: [(model: AIModelDefinition, created: Double?)] = []
        var seen = Set<String>()
        for item in rows {
            guard let rawID = ((item["id"] as? String) ?? (item["name"] as? String))?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawID.isEmpty else { continue }
            let mid = rawID.hasPrefix("models/") ? String(rawID.dropFirst("models/".count)) : rawID
            guard seen.insert(mid).inserted else { continue }
            let lower = mid.lowercased()
            if !hasCustomBase {
                if legacyStaleModelIDs.contains(lower) { continue }
                if let verdict = chatCapabilityVerdict(item) {
                    if !verdict { continue }
                } else if providerId == "openai" {
                    if !isOpenAIChatModel(mid) { continue }
                } else if !isChatModel(mid) {
                    continue
                }
            }
            let rawName = (item["display_name"] as? String) ?? (item["name"] as? String)
            let displayName: String
            if hasCustomBase {
                displayName = mid
            } else if providerId != "openai", let rawName, !rawName.isEmpty, rawName.lowercased() != lower {
                displayName = rawName
            } else {
                displayName = formatModelName(mid)
            }
            entries.append((
                model: AIModelDefinition(
                    id: mid,
                    name: displayName,
                    provider: providerId,
                    badge: liveBadge(providerId: providerId, modelId: mid, hasCustomBase: hasCustomBase)
                ),
                created: createdTimestamp(item)
            ))
        }
        guard !entries.isEmpty else { return .failed("Provider returned no chat models") }
        // A custom server's own order is kept; provider APIs are shown newest first.
        let models = hasCustomBase
            ? entries.map(\.model)
            : sortNewestFirst(entries, score: { tieBreakScore(providerId: providerId, modelId: $0) })
        return .live(models, source: nil)
    }

    nonisolated static func fetchAnthropicModels(
        baseURL: String,
        headers: [String: String],
        hasCustomBase: Bool,
        apiKey: String
    ) async -> AIModelListFetchOutcome {
        let urlString = hasCustomBase ? "\(baseURL)/models" : "\(baseURL)/models?limit=1000"
        guard let url = URL(string: urlString) else { return .failed("Invalid base URL") }
        let result = await fetchModelRows(firstURL: url, headers: headers, timeout: 12, pagination: .anthropic)
        var rows: [[String: Any]] = []
        var fetchError: AIModelListHTTPError?
        switch result {
        case .success(let fetchedRows): rows = fetchedRows
        case .failure(let error): fetchError = error
        }
        if rows.isEmpty && hasCustomBase {
            rows = await probeOllamaTagsFallback(baseURL: baseURL, apiKey: apiKey)
        }
        if rows.isEmpty {
            if let fetchError {
                return fetchError.isMissingEndpoint ? .noListEndpoint : .failed(fetchError.message)
            }
            return .failed("Provider returned no models")
        }
        var entries: [(model: AIModelDefinition, created: Double?)] = []
        var seen = Set<String>()
        for item in rows {
            guard let mid = (item["id"] as? String) ?? (item["name"] as? String), !mid.isEmpty, seen.insert(mid).inserted else { continue }
            let displayName = (item["display_name"] as? String) ?? (hasCustomBase ? mid : formatModelName(mid))
            entries.append((
                model: AIModelDefinition(
                    id: mid,
                    name: displayName,
                    provider: "anthropic",
                    badge: liveBadge(providerId: "anthropic", modelId: mid, hasCustomBase: hasCustomBase)
                ),
                created: createdTimestamp(item)
            ))
        }
        let models = hasCustomBase
            ? entries.map(\.model)
            : sortNewestFirst(entries, score: { claudeModelSortScore($0) })
        return .live(models, source: nil)
    }

    /// Gemini `models.list` on `v1beta` (matching `streamGemini` / `syncGemini`), every page, keeping models whose
    /// `supportedGenerationMethods` include `generateContent`. Supports custom BYOK Base URLs cleanly.
    nonisolated static func fetchGeminiModels(apiKey: String, baseURL: String? = nil, hasCustomBase: Bool = false) async -> AIModelListFetchOutcome {
        var entries: [(model: AIModelDefinition, created: Double?)] = []
        var seen = Set<String>()
        var anySuccess = false
        var lastError: AIModelListHTTPError?
        let endpointURLs: [String] = {
            if let custom = baseURL?.trimmingCharacters(in: CharacterSet(charactersIn: "/")), !custom.isEmpty, hasCustomBase {
                return ["\(custom)/models?pageSize=1000", "\(custom)/models"]
            }
            return ["https://generativelanguage.googleapis.com/v1beta/models?pageSize=1000"]
        }()
        for endpoint in endpointURLs {
            guard let url = URL(string: endpoint) else { continue }
            var headers = ["Accept": "application/json"]
            if !apiKey.isEmpty {
                headers["x-goog-api-key"] = apiKey
                if hasCustomBase {
                    headers["Authorization"] = "Bearer \(apiKey)"
                }
            }
            let result = await fetchModelRows(
                firstURL: url,
                headers: headers,
                timeout: 12,
                pagination: .gemini
            )
            switch result {
            case .failure(let error):
                lastError = error
            case .success(let rows):
                anySuccess = true
                for item in rows {
                    guard let rawName = (item["name"] as? String) ?? (item["id"] as? String) else { continue }
                    let mid = rawName.replacingOccurrences(of: "models/", with: "")
                    guard !mid.isEmpty, !seen.contains(mid) else { continue }
                    if let verdict = chatCapabilityVerdict(item), !verdict { continue }
                    guard isGeminiChatModel(mid) else { continue }
                    seen.insert(mid)
                    let displayName = (item["displayName"] as? String) ?? formatModelName(mid)
                    entries.append((
                        model: AIModelDefinition(
                            id: mid,
                            name: displayName,
                            provider: "gemini",
                            badge: liveBadge(providerId: "gemini", modelId: mid, hasCustomBase: hasCustomBase)
                        ),
                        created: createdTimestamp(item)
                    ))
                }
                if !entries.isEmpty { break }
            }
        }
        guard anySuccess else {
            if let lastError, lastError.isMissingEndpoint { return .noListEndpoint }
            return .failed(lastError?.message ?? "Request failed")
        }
        guard !entries.isEmpty else { return .failed("Provider returned no chat models") }
        return .live(sortNewestFirst(entries, score: { geminiModelSortScore($0) }), source: nil)
    }

    // MARK: - Live fetch: per provider (credentials resolved on the main actor, network off it)

    private func fetchOutcome(for id: String) async -> AIModelListFetchOutcome {
        switch id {
        case "openai": return await fetchOpenAIOutcome()
        case "gemini": return await fetchGeminiOutcome()
        case "anthropic": return await fetchAnthropicOutcome()
        case "glm": return await fetchGLMOutcome()
        case "copilot": return await fetchCopilotOutcome()
        case "aipass": return await fetchAiPassOutcome()
        default: return await fetchOpenAICompatibleOutcome(providerId: id)
        }
    }

    private func fetchOpenAIOutcome() async -> AIModelListFetchOutcome {
        let key = resolveKey("openai")
        let baseURL = StreamableAIProvider.openai.directBaseURL
        let hasCustomBase = StreamableAIProvider.hasCustomByokBaseURL(for: "openai")
        guard !key.isEmpty || hasCustomBase else { return .noCredentials }
        guard let url = URL(string: "\(baseURL)/models") else { return .failed("Invalid base URL") }
        var headers = ["Accept": "application/json"]
        if !key.isEmpty {
            headers["Authorization"] = "Bearer \(key)"
        }
        return await Self.fetchOpenAICompatibleModels(
            providerId: "openai", url: url, headers: headers, timeout: 12,
            hasCustomBase: hasCustomBase, apiKey: key, baseURL: baseURL
        )
    }

    private func fetchGeminiOutcome() async -> AIModelListFetchOutcome {
        let key = resolveKey("gemini")
        let hasCustomBase = StreamableAIProvider.hasCustomByokBaseURL(for: "gemini")
        let baseURL = StreamableAIProvider.gemini.directBaseURL
        guard !key.isEmpty || hasCustomBase else { return .noCredentials }
        return await Self.fetchGeminiModels(apiKey: key, baseURL: baseURL, hasCustomBase: hasCustomBase)
    }

    private func fetchAnthropicOutcome() async -> AIModelListFetchOutcome {
        let key = resolveKey("anthropic")
        let baseURL = StreamableAIProvider.anthropic.directBaseURL
        let hasCustomBase = StreamableAIProvider.hasCustomByokBaseURL(for: "anthropic")
        guard !key.isEmpty || hasCustomBase else { return .noCredentials }
        return await Self.fetchAnthropicModels(
            baseURL: baseURL,
            headers: Self.anthropicHeaders(key: key, hasCustomBase: hasCustomBase),
            hasCustomBase: hasCustomBase,
            apiKey: key
        )
    }

    /// Same auth rules as `AIClient` uses for Messages: OAuth token -> Bearer + `oauth-2025-04-20` beta;
    /// API key -> `x-api-key` (plus Bearer for custom gateways).
    nonisolated static func anthropicHeaders(key: String, hasCustomBase: Bool) -> [String: String] {
        var headers = ["anthropic-version": "2023-06-01", "Accept": "application/json"]
        guard !key.isEmpty else { return headers }
        if key.hasPrefix("sk-ant-oat") {
            headers["Authorization"] = "Bearer \(key)"
            headers["anthropic-beta"] = "oauth-2025-04-20"
        } else if hasCustomBase {
            headers["x-api-key"] = key
            headers["Authorization"] = "Bearer \(key)"
        } else {
            headers["x-api-key"] = key
        }
        return headers
    }

    private func fetchGLMOutcome() async -> AIModelListFetchOutcome {
        let isSubMode = (UserDefaults.standard.string(forKey: "aiKeyMode") ?? "direct") == "subscription"
        if !isSubMode && StreamableAIProvider.hasCustomByokBaseURL(for: "glm") {
            return await fetchOpenAICompatibleOutcome(providerId: "glm")
        }
        let key = credentialKey(for: "glm")
        guard !key.isEmpty else { return .noCredentials }
        return await Self.fetchGLMModels(apiKey: key, isSubscription: isSubMode)
    }

    /// Fetches GLM models from Z.AI / BigModel, respecting `sub_glm_region` and Coding Plan path in Subscription mode.
    nonisolated static func fetchGLMModels(apiKey: String, isSubscription: Bool) async -> AIModelListFetchOutcome {
        guard !apiKey.isEmpty else { return .noCredentials }
        let headers = ["Authorization": "Bearer \(apiKey)", "Accept": "application/json"]
        let isCN = UserDefaults.standard.string(forKey: "sub_glm_region") == "cn"
        let endpoints: [String]
        if isSubscription {
            endpoints = isCN
                ? [
                    "https://open.bigmodel.cn/api/coding/paas/v4/models",
                    "https://open.bigmodel.cn/api/paas/v4/models",
                    "https://api.z.ai/api/coding/paas/v4/models",
                    "https://api.z.ai/api/paas/v4/models"
                ]
                : [
                    "https://api.z.ai/api/coding/paas/v4/models",
                    "https://api.z.ai/api/paas/v4/models",
                    "https://open.bigmodel.cn/api/coding/paas/v4/models",
                    "https://open.bigmodel.cn/api/paas/v4/models"
                ]
        } else {
            endpoints = [
                "https://api.z.ai/api/paas/v4/models",
                "https://open.bigmodel.cn/api/paas/v4/models"
            ]
        }
        var last: AIModelListFetchOutcome = .failed("Request failed")
        for endpoint in endpoints {
            guard let url = URL(string: endpoint) else { continue }
            let outcome = await Self.fetchOpenAICompatibleModels(
                providerId: "glm", url: url, headers: headers, timeout: 10,
                hasCustomBase: false, apiKey: apiKey, baseURL: endpoint
            )
            if case .live = outcome { return outcome }
            last = outcome
        }
        return last
    }

    /// Fetches live models directly for an API-key-backed Web Subscription portal using its explicit Subscription token
    /// and official subscription base URL — strictly isolated from BYOK `aiKeyMode` and BYOK custom base URLs.
    nonisolated static func fetchSubscriptionPortalModels(providerId: String, token: String) async -> AIModelListFetchOutcome {
        let key = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .noCredentials }
        if providerId == "glm" {
            return await fetchGLMModels(apiKey: key, isSubscription: true)
        }
        guard let streamable = StreamableAIProvider(rawValue: providerId) else {
            return .failed("Unknown subscription provider '\(providerId)'")
        }
        let baseURL = AIClient.subscriptionBaseURL(for: streamable).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !baseURL.isEmpty, let url = URL(string: "\(baseURL)/models") else {
            return .noListEndpoint
        }
        var headers = ["Accept": "application/json", "Authorization": "Bearer \(key)"]
        if providerId == "openrouter" {
            headers["HTTP-Referer"] = "https://dotmini.net"
            headers["X-Title"] = "MicroCode IDE"
        }
        return await fetchOpenAICompatibleModels(
            providerId: providerId,
            url: url,
            headers: headers,
            timeout: 12,
            hasCustomBase: false,
            apiKey: key,
            baseURL: baseURL
        )
    }

    /// BYOK key; in Subscription mode ONLY the sealed Web Subscription portal key (strictly isolated from BYOK keys,
    /// as before this refactor).
    private func credentialKey(for providerId: String) -> String {
        let isSubMode = (UserDefaults.standard.string(forKey: "aiKeyMode") ?? "direct") == "subscription"
        return isSubMode ? Self.resolveSubscriptionPortalKey(providerId) : resolveKey(providerId)
    }

    private func fetchOpenAICompatibleOutcome(providerId: String) async -> AIModelListFetchOutcome {
        let isSubMode = (UserDefaults.standard.string(forKey: "aiKeyMode") ?? "direct") == "subscription"
        if providerId == "custom", StreamableAIProvider.customByokBaseURL(for: "custom") == nil {
            return .noCredentials
        }
        let key = credentialKey(for: providerId)
        let hasCustomBase = !isSubMode && (providerId == "custom" || StreamableAIProvider.hasCustomByokBaseURL(for: providerId))
        let allowNoKey = providerId == "9router" || hasCustomBase
        guard !key.isEmpty || allowNoKey else { return .noCredentials }
        // Subscription portal keys only ever go to the provider's official endpoint, never a user BYOK relay/tunnel.
        let streamable = StreamableAIProvider(rawValue: providerId)
        let rawBase = (isSubMode && providerId != "custom" ? streamable?.defaultOfficialBaseURL : streamable?.directBaseURL) ?? ""
        let baseURL = rawBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !baseURL.isEmpty, let url = URL(string: "\(baseURL)/models") else { return .failed("No base URL configured") }
        var headers = ["Accept": "application/json"]
        if !key.isEmpty {
            headers["Authorization"] = "Bearer \(key)"
        }
        if providerId == "openrouter" {
            headers["HTTP-Referer"] = "https://dotmini.net"
            headers["X-Title"] = "MicroCode IDE"
        }
        let outcome = await Self.fetchOpenAICompatibleModels(
            providerId: providerId, url: url, headers: headers,
            timeout: providerId == "9router" ? 3.5 : 12,
            hasCustomBase: hasCustomBase, apiKey: key, baseURL: baseURL
        )
        if case .failed(let message) = outcome, providerId == "9router", key.isEmpty {
            return .failed("9Router not reachable at \(baseURL) (\(message))")
        }
        return outcome
    }

    private func fetchCopilotOutcome() async -> AIModelListFetchOutcome {
        guard let token = SubscriptionAuthManager.shared.token(for: .copilot), !token.isEmpty else { return .noCredentials }
        let sessionToken: String
        do {
            sessionToken = try await SubscriptionAuthManager.shared.getCopilotSessionToken(githubToken: token)
        } catch {
            return .failed("Copilot session: \(error.localizedDescription)")
        }
        guard let url = URL(string: "https://api.githubcopilot.com/models") else { return .failed("Invalid URL") }
        let headers = [
            "Authorization": "Bearer \(sessionToken)",
            "Editor-Version": "vscode/1.96.2",
            "Editor-Plugin-Version": "copilot-chat/0.24.0",
            "User-Agent": "GitHubCopilot/1.250.0",
            "Copilot-Integration-Id": "vscode-chat",
            "Openai-Organization": "github-copilot",
            "Accept": "application/json"
        ]
        let result = await Self.fetchModelRows(firstURL: url, headers: headers, timeout: 12, pagination: .none)
        let rows: [[String: Any]]
        switch result {
        case .success(let fetchedRows): rows = fetchedRows
        case .failure(let error): return error.isMissingEndpoint ? .noListEndpoint : .failed(error.message)
        }
        var entries: [(model: AIModelDefinition, created: Double?)] = []
        var seen = Set<String>()
        for item in rows {
            guard let mid = item["id"] as? String, !mid.isEmpty, seen.insert(mid).inserted else { continue }
            if let pickerEnabled = item["model_picker_enabled"] as? Bool, !pickerEnabled { continue }
            if let endpoints = item["supported_endpoints"] as? [String], !endpoints.isEmpty,
               !endpoints.contains(where: { $0.contains("chat/completions") }) {
                continue
            }
            if let verdict = Self.chatCapabilityVerdict(item), !verdict { continue }
            let name = (item["name"] as? String) ?? Self.formatModelName(mid)
            entries.append((
                model: AIModelDefinition(id: mid, name: name, provider: "copilot", badge: Self.liveBadge(providerId: "copilot", modelId: mid, hasCustomBase: false)),
                created: Self.createdTimestamp(item)
            ))
        }
        guard !entries.isEmpty else { return .failed("Copilot returned no chat models") }
        var liveModels = Self.sortNewestFirst(entries, score: { Self.universalModelPriorityScore($0) })
        // Copilot's own server-side router ("auto"), not a built-in model ID.
        if !seen.contains("auto") {
            liveModels.insert(AIModelDefinition(id: "auto", name: "Copilot Auto", provider: "copilot", badge: "AUTO"), at: 0)
        }
        let subModels = liveModels.map { m in
            SubscriptionModelInfo(
                modelID: m.id,
                name: m.name,
                provider: .copilot,
                badge: m.badge,
                description: m.id == "auto" ? "GitHub Copilot dynamic routing" : "GitHub Copilot live subscription model",
                aiProviderID: "copilot"
            )
        }
        SubscriptionAuthManager.setLiveModels(for: .copilot, models: subModels, source: "GitHub Copilot /models")
        return .live(liveModels, source: nil)
    }

    nonisolated private static func probeOllamaTagsFallback(baseURL: String, apiKey: String) async -> [[String: Any]] {
        var origin = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if origin.lowercased().hasSuffix("/v1") {
            origin = String(origin.dropLast(3))
        }
        guard let url = URL(string: "\(origin)/api/tags") else { return [] }
        var req = URLRequest(url: url, timeoutInterval: 8)
        if !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let models = json["models"] as? [[String: Any]] else {
            return []
        }
        return models.compactMap { m in
            guard let name = (m["name"] as? String) ?? (m["model"] as? String) else { return nil }
            return ["id": name, "name": name]
        }
    }

    private static let microcodeDefaults = UserDefaults(suiteName: "com.dotmini.microcode")
    private static let codetunnerDefaults = UserDefaults(suiteName: "com.dotmini.codetunner")
    private static var checkedOpenCodeConfig: Set<String> = []

    public static func resolveKey(_ provider: String) -> String {
        let directKey = "\(provider)_api_key"
        if let val = UserDefaults.standard.string(forKey: directKey), !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return val.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let val = UserDefaults.standard.string(forKey: "microcode_cached_key_\(provider)"), !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return val.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let val = UserDefaults.standard.string(forKey: "km_cached_\(provider.uppercased())_API_KEY"), !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return val.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let authServiceKey = AIProviderAuthService.shared.getKey(for: provider)
        if !authServiceKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return authServiceKey.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for suiteDefaults in [microcodeDefaults, codetunnerDefaults] {
            if let val = suiteDefaults?.string(forKey: directKey), !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return val.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if provider == "openai" {
            if let val = UserDefaults.standard.string(forKey: "apiKey"), !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return val.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let val = codetunnerDefaults?.string(forKey: "api_key_ChatGPT"), !val.isEmpty {
                return val
            }
        }
        let envKey = "\(provider.uppercased())_API_KEY"
        if let val = ProcessInfo.processInfo.environment[envKey], !val.isEmpty {
            return val
        }
        if provider == "gemini", let val = ProcessInfo.processInfo.environment["GOOGLE_API_KEY"], !val.isEmpty {
            return val
        }
        if (provider == "glm" || provider == "deepseek") && !checkedOpenCodeConfig.contains(provider) {
            checkedOpenCodeConfig.insert(provider)
            let opencodeURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/opencode/opencode.json")
            if let data = try? Data(contentsOf: opencodeURL),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let provDict = json["provider"] as? [String: Any] {
                let targetKeys = provider == "glm" ? ["zai", "glm", "zhipu"] : ["deepseek"]
                for tk in targetKeys {
                    if let p = provDict[tk] as? [String: Any],
                       let opts = p["options"] as? [String: Any],
                       let k = opts["apiKey"] as? String, !k.isEmpty {
                        UserDefaults.standard.set(k, forKey: directKey)
                        return k
                    }
                }
            }
        }
        if let pk = KeychainManager.ProviderKey(rawValue: "\(provider.uppercased())_API_KEY"),
           let val = KeychainManager.shared.read(for: pk), !val.isEmpty {
            return val
        }
        let envCandidates: [String] = {
            switch provider.lowercased() {
            case "typhoon": return ["TYPHOON_API_KEY", "OPENTYPHOON_API_KEY"]
            case "gemini": return ["GEMINI_API_KEY", "GOOGLE_API_KEY"]
            case "anthropic": return ["ANTHROPIC_API_KEY", "CLAUDE_API_KEY"]
            case "kimi": return ["KIMI_API_KEY", "MOONSHOT_API_KEY"]
            case "perplexity": return ["PERPLEXITY_API_KEY", "PPLX_API_KEY"]
            case "perch": return ["PERCH_API_KEY", "PERCHAI_API_KEY"]
            case "tokenme": return ["TOKENME_API_KEY", "TOKEN_ME_API_KEY"]
            case "qwen": return ["QWEN_API_KEY", "DASHSCOPE_API_KEY"]
            case "grok": return ["GROK_API_KEY", "XAI_API_KEY"]
            case "glm": return ["GLM_API_KEY", "ZHIPU_API_KEY"]
            case "nvidia": return ["NVIDIA_API_KEY", "NGC_API_KEY"]
            default: return ["\(provider.uppercased())_API_KEY"]
            }
        }()
        for envName in envCandidates {
            if let envVal = ProcessInfo.processInfo.environment[envName]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !envVal.isEmpty {
                return envVal
            }
        }
        return ""
    }

    /// Reads ONLY the sealed Web Subscription portal credential (`km_sealed_sub_<provider>`), strictly isolated from BYOK keys.
    public static func resolveSubscriptionPortalKey(_ provider: String) -> String {
        let subKeyName: String = {
            switch provider.lowercased() {
            case "openai": return "chatgpt"
            case "anthropic": return "claude"
            default: return provider.lowercased()
            }
        }()
        if let sealed = UserDefaults.standard.data(forKey: "km_sealed_sub_\(subKeyName)"),
           let unsealed = KeychainManager.unsealSecret(sealed)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !unsealed.isEmpty,
           !SubscriptionAuthManager.isCorruptedToken(unsealed),
           !unsealed.hasPrefix("codeassist_oauth:"),
           !unsealed.hasPrefix("cli-oauth:"),
           !unsealed.hasPrefix("agy_cli_bridge:"),
           !unsealed.hasPrefix("claude_cli_bridge:"),
           !unsealed.hasPrefix("codex_cli_bridge:"),
           !unsealed.hasPrefix("claude_web:"),
           !unsealed.hasPrefix("gh_cli:") {
            return unsealed
        }
        return ""
    }

    public func resolveKey(_ provider: String) -> String {
        Self.resolveKey(provider)
    }

    nonisolated public static func openAIModelSortScore(_ id: String) -> Int {
        let lower = id.lowercased()
        var score = 0
        if lower.contains("gpt-6.1") || lower.contains("gpt-6-1") { score += 6100 }
        else if lower.contains("gpt-6") { score += 6000 }
        else if lower.contains("gpt-5.6") { score += 5600 }
        else if lower.contains("gpt-5.5") { score += 5500 }
        else if lower.contains("gpt-5.4") { score += 5400 }
        else if lower.contains("gpt-5.3") { score += 5300 }
        else if lower.contains("gpt-5.2") { score += 5200 }
        else if lower.contains("gpt-5.1") { score += 5100 }
        else if lower.contains("gpt-5") { score += 5000 }
        else if lower.hasPrefix("o4") { score += 4800 }
        else if lower.hasPrefix("o3") { score += 4700 }
        else if lower.contains("gpt-4.5") { score += 4500 }
        else if lower.contains("gpt-4.1") { score += 4400 }
        else if lower.contains("gpt-4o") || lower.contains("chatgpt-4o") { score += 4200 }
        else if lower.hasPrefix("o1") { score += 4000 }
        else if lower.contains("gpt-4") { score += 3500 }
        else { score += 2000 }

        if lower.contains("sol") || lower.contains("pro") || lower.contains("max") { score += 80 }
        else if lower.contains("astra") || lower.contains("codex") { score += 60 }
        else if lower.contains("luna") || lower.contains("mini") { score += 40 }
        else if lower.contains("nano") { score += 20 }
        else { score += 50 }

        // Put dated snapshots (e.g. -2025-08-07) below canonical model aliases
        if lower.range(of: #"-\d{4}-\d{2}-\d{2}"#, options: .regularExpression) != nil {
            score -= 300
        }
        return score
    }

    nonisolated private static func geminiModelSortScore(_ id: String) -> Int {
        let lower = id.lowercased()
        var score = 0
        if lower.contains("gemini-5") { score += 6000 }
        else if lower.contains("gemini-4") { score += 5000 }
        else if lower.contains("gemini-3.8") || lower.contains("gemini-3-8") { score += 4800 }
        else if lower.contains("gemini-3.7") || lower.contains("gemini-3-7") { score += 4700 }
        else if lower.contains("gemini-3.6") || lower.contains("gemini-3-6") { score += 4600 }
        else if lower.contains("gemini-3.5") || lower.contains("gemini-3-5") { score += 4500 }
        else if lower.contains("gemini-3.1") || lower.contains("gemini-3-1") { score += 4100 }
        else if lower.contains("gemini-3") { score += 4000 }
        else if lower.contains("gemini-2.5") || lower.contains("gemini-2-5") { score += 2500 }
        else if lower.contains("gemini-2.0") || lower.contains("gemini-2-0") { score += 2000 }
        else if lower.contains("gemini-1.5") { score += 1500 }
        
        if (lower.contains("argon") || lower.contains("hydrogen") || lower.contains("carbon")) && !lower.contains("low") && !lower.contains("medium") && !lower.contains("high") { score += 400 }
        else if lower.contains("pro") { score += 350 }
        else if lower.contains("tiered") || lower.contains("high") { score += 320 }
        else if lower.contains("flash") && !lower.contains("lite") { score += 280 }
        else if lower.contains("lite") { score += 220 }
        else if lower.contains("argon") || lower.contains("hydrogen") || lower.contains("carbon") { score += 200 }
        return score
    }

    nonisolated public static func claudeModelSortScore(_ id: String) -> Int {
        let lower = id.lowercased()
        var score = 0
        if lower.contains("5-5") || lower.contains("5.5") { score += 5500 }
        else if lower.contains("5-2") || lower.contains("5.2") { score += 5200 }
        else if lower.contains("5-1") || lower.contains("5.1") { score += 5100 }
        else if lower.contains("5-0") || lower.contains("5.0") || lower.contains("claude-5") || lower.hasSuffix("-5") { score += 5000 }
        else if lower.contains("4-8") || lower.contains("4.8") { score += 4800 }
        else if lower.contains("4-7") || lower.contains("4.7") { score += 4700 }
        else if lower.contains("4-6") || lower.contains("4.6") { score += 4600 }
        else if lower.contains("4-5") || lower.contains("4.5") { score += 4500 }
        else if lower.contains("4-1") || lower.contains("4.1") { score += 4100 }
        else if lower.contains("4-0") || lower.contains("4.0") || lower.contains("claude-4") { score += 4000 }
        else if lower.contains("3-7") || lower.contains("3.7") { score += 3700 }
        else if lower.contains("3-5") || lower.contains("3.5") { score += 3500 }
        else if lower.contains("3-") { score += 3000 }

        if lower.contains("opus") { score += 400 }
        else if lower.contains("sonnet") { score += 300 }
        else if lower.contains("fable") { score += 250 }
        else if lower.contains("haiku") { score += 150 }

        if lower.contains("high") { score += 35 }
        else if lower.contains("medium") { score += 25 }
        else if lower.contains("low") { score += 10 }
        else { score += 30 }
        return score
    }

    nonisolated public static func universalModelPriorityScore(_ id: String) -> Int {
        let lower = id.lowercased()
        let isDatedPin = lower.range(of: #"-\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil
        let datePenalty = isDatedPin ? 80 : 0
        if lower.contains("gemini") || lower.contains("gemma") {
            return geminiModelSortScore(lower) + 100 - datePenalty
        }
        if lower.contains("claude") {
            return claudeModelSortScore(lower) - datePenalty
        }
        var score = 2000
        if lower.contains("gpt-6.1") || lower.contains("gpt-6-1") { score = 4450 }
        else if lower.contains("gpt-6") { score = 4400 }
        else if lower.contains("gpt-5.6") { score = 4250 }
        else if lower.contains("gpt-5.5") { score = 4200 }
        else if lower.contains("gpt-5.4") { score = 4150 }
        else if lower.contains("gpt-5.3") { score = 4120 }
        else if lower.contains("gpt-5.2") { score = 4090 }
        else if lower.contains("gpt-5.1") { score = 4060 }
        else if lower.contains("gpt-5") { score = 4020 }
        else if lower.hasPrefix("o3") || lower.hasPrefix("o4") { score = 3980 }
        else if lower.contains("gpt-4.1") { score = 3850 }
        else if lower.contains("gpt-4o") { score = 3800 }
        else if lower.contains("deepseek-v4") { score = 4350 }
        else if lower.contains("deepseek-r") || lower.contains("deepseek-reasoner") { score = 3900 }
        else if lower.contains("deepseek") { score = 3700 }
        else if lower.contains("glm-5.3") { score = 4150 }
        else if lower.contains("glm-5.2") { score = 4100 }
        else if lower.contains("glm-5.1") { score = 4050 }
        else if lower.contains("glm-5") { score = 3950 }
        else if lower.contains("glm-4.7") { score = 3820 }
        else if lower.contains("glm-4.6") { score = 3780 }
        else if lower.contains("glm-4.5") { score = 3740 }
        else if lower.contains("omni-o1x") { score = 4300 }
        if lower.contains("-pro") { score += 20 }
        else if lower.contains("-mini") { score -= 15 }
        else if lower.contains("-nano") { score -= 25 }
        return score - datePenalty
    }

    nonisolated private static func glmModelSortScore(_ id: String) -> Int {
        let lower = id.lowercased()
        if lower == "glm-5.3-flash" { return 5350 }
        if lower.contains("glm-5.3") { return 5300 }
        if lower.contains("glm-5.2") { return 5200 }
        if lower.contains("glm-5.1") { return 5100 }
        if lower.contains("glm-5-turbo") { return 5050 }
        if lower.contains("glm-5") { return 5000 }
        if lower.contains("glm-4.7") { return 4700 }
        if lower.contains("glm-4.6") { return 4600 }
        if lower.contains("glm-4.5-air") { return 4520 }
        if lower.contains("glm-4.5") { return 4500 }
        return 3000
    }

    /// Fetches live authorized models from user's GitHub Copilot subscription
    public func fetchLiveCopilotModels() async {
        await refreshProvider("copilot", force: true)
    }

    /// Fetches live authorized models from TH-AI Passport (`https://de.aipass.net/loaders/list-models`)
    public func fetchLiveAiPassModels() async {
        await refreshProvider("aipass", force: true)
    }

    private func fetchAiPassOutcome() async -> AIModelListFetchOutcome {
        let rawToken = SubscriptionAuthManager.shared.token(for: .aipass) ?? resolveKey("aipass")
        let cookieHeader = SubscriptionAuthManager.normalizeAiPassToken(rawToken)
        guard !cookieHeader.isEmpty else { return .noCredentials }
        guard let url = URL(string: "https://de.aipass.net/loaders/list-models") else { return .failed("Invalid URL") }
        let headers = [
            "Cookie": cookieHeader,
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
            "Referer": "https://de.aipass.net/chat",
            "Origin": "https://de.aipass.net",
            "Accept": "*/*",
            "Accept-Language": "th-TH,th;q=0.9,en;q=0.8",
            "sec-fetch-dest": "empty",
            "sec-fetch-mode": "cors",
            "sec-fetch-site": "same-origin"
        ]
        let result = await Self.fetchModelRows(firstURL: url, headers: headers, timeout: 12, pagination: .none)
        let list: [[String: Any]]
        switch result {
        case .success(let rows): list = rows
        case .failure(let error): return error.isMissingEndpoint ? .noListEndpoint : .failed(error.message)
        }

        var liveModels: [AIModelDefinition] = []
        var subModels: [SubscriptionModelInfo] = []
        var seen = Set<String>()

        for item in list {
            guard let mid = item["id"] as? String else { continue }
            let ready = (item["ready"] as? Bool) ?? true
            guard ready else { continue }
            let lower = mid.lowercased()
            guard seen.insert(mid).inserted else { continue }
            let isFree = (item["isFreeCredit"] as? Bool) ?? false
            let hasThinking = (item["thinkingConfig"] as? [String: Any]) != nil
            let badge: String
            if lower.contains("lyria") || lower.contains("music") || lower.contains("audio-gen") {
                badge = "MUSIC"
            } else if lower.contains("veo") || lower.contains("seedance") || lower.contains("sora") || lower.hasPrefix("wan") {
                badge = "VIDEO"
            } else if lower.contains("image") || lower.contains("imagen") || lower.contains("flux") || lower.contains("seedream") || lower.contains("banana") {
                badge = "IMAGE"
            } else if isFree {
                badge = "FREE"
            } else if lower.contains("opus") || lower.contains("sol") || lower.contains("argon") || lower.contains("pro") {
                badge = "FLAGSHIP"
            } else if hasThinking || lower.contains("reason") {
                badge = "REASONING"
            } else if lower.contains("sonnet") || lower.contains("code") {
                badge = "AGENT"
            } else {
                badge = "FAST"
            }
            let displayName = "\(Self.formatModelName(mid))\(isFree ? " (Free)" : " (AiPASS)")"
            liveModels.append(AIModelDefinition(id: mid, name: displayName, provider: "aipass", badge: badge))
            subModels.append(SubscriptionModelInfo(
                modelID: mid,
                name: displayName,
                provider: .aipass,
                badge: badge,
                description: isFree ? "TH-AI Passport free unlimited credit model" : "TH-AI Passport live model (\(mid))",
                aiProviderID: "aipass"
            ))
        }

        // Ensure all official TH-AI Passport Image, Video, and Music generation models are always selectable
        let guaranteedMediaModels: [(id: String, name: String, badge: String, desc: String)] = [
            ("gemini-2.5-flash-image", "Nano Banana — Gemini 2.5 Flash Image (Free)", "IMAGE", "Google Nano Banana fast image generation"),
            ("gemini-3.1-flash-lite-image", "Nano Banana 2 Lite — Gemini 3.1 Image (Free)", "IMAGE", "Google Nano Banana 2 Lite image generation"),
            ("gemini-3.1-flash-image", "Nano Banana 2 — Gemini 3.1 Flash Image (AiPASS)", "IMAGE", "Google Nano Banana 2 high-fidelity image generation"),
            ("gemini-nano-banana-2.1", "Nano Banana 2.1 — Gemini Image (AiPASS)", "IMAGE", "Google Nano Banana 2.1 studio image generation"),
            ("gemini-3-pro-image", "Nano Banana Pro — Gemini 3 Pro Image (AiPASS)", "IMAGE", "Google Nano Banana Pro photorealistic image generation"),
            ("FLUX.2-pro", "Flux 2 Pro — Studio Image (AiPASS)", "IMAGE", "Black Forest Labs Flux 2 Pro image generation"),
            ("flux2-klein-4b@jts", "Flux 2 Klein 4B — Image (AiPASS)", "IMAGE", "Flux 2 Klein 4B JTS image generation"),
            ("gpt-image-2", "GPT-Image-2 (AiPASS)", "IMAGE", "OpenAI GPT-Image-2 high-precision image generation"),
            ("gpt-image-2.5-flare", "GPT-Image-2.5 Flare (AiPASS)", "IMAGE", "OpenAI GPT-Image-2.5 Flare studio image generation"),
            ("gpt-image-2.5-sunburst", "GPT-Image-2.5 Sunburst (AiPASS)", "IMAGE", "OpenAI GPT-Image-2.5 Sunburst flagship image generation"),
            ("seedream-5.0-flash", "Seedream 5.0 Flash — Image (AiPASS)", "IMAGE", "ByteDance Seedream 5.0 Flash image generation"),
            ("seedream-5.0-pro", "Seedream 5.0 Pro — Image (AiPASS)", "IMAGE", "ByteDance Seedream 5.0 Pro flagship image generation"),
            ("seedream-4.5", "Seedream 4.5 — Image (AiPASS)", "IMAGE", "ByteDance Seedream 4.5 image generation"),
            ("veo-3.1-fast-generate-001", "Veo 3.1 Fast — Video Gen (AiPASS)", "VIDEO", "Google Veo 3.1 Fast AI Video Generation"),
            ("veo-3.1-generate-001", "Veo 3.1 — Cinema Video Gen (AiPASS)", "VIDEO", "Google Veo 3.1 Flagship AI Video Generation"),
            ("veo-3.0-generate-001", "Veo 3.0 — Video Gen (AiPASS)", "VIDEO", "Google Veo 3.0 AI Video Generation"),
            ("seedance-2.0-fast", "Seedance 2.0 Fast — Video Gen (AiPASS)", "VIDEO", "ByteDance Seedance 2.0 Fast AI Video Generation"),
            ("seedance-2.0", "Seedance 2.0 — Video Gen (AiPASS)", "VIDEO", "ByteDance Seedance 2.0 AI Video Generation"),
            ("wan2.2@jts", "Wan 2.2 — Video Gen (AiPASS)", "VIDEO", "Alibaba Wan 2.2 AI Video Generation"),
            ("sora-2", "Sora 2 — Video Gen (AiPASS)", "VIDEO", "OpenAI Sora 2 AI Video Generation"),
            ("lyria-3-clip-preview", "Lyria 3 Clip — 30s Music Gen (AiPASS)", "MUSIC", "Google DeepMind Lyria 3 Clip (30s AI Music Generation)"),
            ("lyria-3-pro-preview", "Lyria 3 Pro — Full Song + Vocals (AiPASS)", "MUSIC", "Google DeepMind Lyria 3 Pro (Full-length AI Song Generation)")
        ]
        for media in guaranteedMediaModels where seen.insert(media.id).inserted {
            liveModels.append(AIModelDefinition(id: media.id, name: media.name, provider: "aipass", badge: media.badge))
            subModels.append(SubscriptionModelInfo(
                modelID: media.id,
                name: media.name,
                provider: .aipass,
                badge: media.badge,
                description: media.desc,
                aiProviderID: "aipass"
            ))
        }

        // Sort so general-purpose fast free model (`gemini-3.5-flash-lite`) and top frontier models appear first,
        // specialized domain/@jts models after, followed by IMAGE / VIDEO / MUSIC models
        func groupRank(_ modelId: String, badge: String) -> Int {
            let lower = modelId.lowercased()
            if lower == "gemini-3.5-flash-lite" { return 0 }
            if badge == "IMAGE" || badge == "VIDEO" || badge == "MUSIC" { return 3 }
            if lower.contains("@jts") || lower.contains("legal") || lower.contains("pathumma") { return 2 }
            if badge == "FREE" { return 0 }
            return 1
        }
        liveModels.sort { a, b in
            let ga = groupRank(a.id, badge: a.badge)
            let gb = groupRank(b.id, badge: b.badge)
            if ga != gb { return ga < gb }
            return Self.universalModelPriorityScore(a.id) > Self.universalModelPriorityScore(b.id)
        }
        subModels.sort { a, b in
            let ga = groupRank(a.modelID, badge: a.badge)
            let gb = groupRank(b.modelID, badge: b.badge)
            if ga != gb { return ga < gb }
            return Self.universalModelPriorityScore(a.modelID) > Self.universalModelPriorityScore(b.modelID)
        }

        guard !liveModels.isEmpty else { return .failed("TH-AI Passport returned no models") }
        SubscriptionAuthManager.setLiveModels(for: .aipass, models: subModels, source: "TH-AI Passport /loaders/list-models")
        return .live(liveModels, source: nil)
    }

    /// Fetches live models dynamically for a specific provider via direct HTTP API calls (always a fresh fetch).
    public func fetchLiveModelsForProvider(_ providerId: String) async {
        await refreshProvider(providerId, force: true)
    }

    /// Allows users to register any custom or newly released model ID dynamically
    public func registerCustomModel(provider: String, modelId: String) {
        let cleanId = modelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanId.isEmpty else { return }
        
        let customKey = "microcode_custom_models_\(provider)"
        var saved = UserDefaults.standard.stringArray(forKey: customKey) ?? []
        if !saved.contains(cleanId) {
            saved.append(cleanId)
            UserDefaults.standard.set(saved, forKey: customKey)
        }
        
        let newModel = AIModelDefinition(id: cleanId, name: Self.formatModelName(cleanId), provider: provider, badge: "CUSTOM")
        if let idx = providers.firstIndex(where: { $0.id == provider }) {
            if !providers[idx].models.contains(where: { $0.id == cleanId }) {
                providers[idx].models.insert(newModel, at: 0)
            }
        } else {
            providers.append(AIProviderDefinition(
                id: provider,
                name: Self.friendlyProviderName(provider),
                icon: "sparkles",
                endpoint: "custom",
                models: [newModel]
            ))
        }
        saveCachedCatalog()
    }

    /// Integrates all connected local/LAN/Tailscale/QR engines (Ollama, LM Studio, MLX, vLLM, etc.) into the catalog
    public func integrateLocalModels() {
        LocalLLMService.shared.syncPoolSnapshot()
        let detected = LocalLLMService.shared.connectedServers
        var localModels: [AIModelDefinition] = []
        var seenModelIds: Set<String> = []

        if detected.count > 1 {
            localModels.append(AIModelDefinition(
                id: "auto",
                name: "⚡ Multi-Node Auto Pool (\(detected.count) Servers Load-Balanced)",
                provider: "local",
                badge: "POOL×\(detected.count)"
            ))
        }

        for server in detected {
            let hostBadge = server.sourceKind != .thisMac ? "\(server.type.rawValue.uppercased())·\(server.hostPortLabel)" : "\(server.type.rawValue.uppercased())·:\(server.port)"
            for m in server.models {
                if !seenModelIds.contains(m.id) {
                    seenModelIds.insert(m.id)
                    localModels.append(AIModelDefinition(
                        id: m.id,
                        name: "\(m.displayName) (\(server.displayName))",
                        provider: "local",
                        badge: hostBadge
                    ))
                }
                if detected.count > 1 {
                    let pinnedId = "\(server.endpoint)||\(m.id)"
                    localModels.append(AIModelDefinition(
                        id: pinnedId,
                        name: "\(m.displayName) @ \(server.host):\(server.port)",
                        provider: "local",
                        badge: hostBadge
                    ))
                }
            }
        }
        let hasLiveLocalModels = !seenModelIds.isEmpty
        if localModels.isEmpty {
            localModels = [
                AIModelDefinition(id: "local-model", name: "Default Local Model (Ollama / LM Studio)", provider: "local", badge: "LOCAL")
            ]
        }
        if let idx = providers.firstIndex(where: { $0.id == "local" }) {
            if providers[idx].models != localModels {
                providers[idx].models = localModels
            }
        } else {
            providers.append(AIProviderDefinition(
                id: "local",
                name: "Local LLM",
                icon: "desktopcomputer",
                endpoint: LocalLLMService.cachedEndpoint,
                models: localModels
            ))
        }

        // Status: the list is live exactly when it came from running servers' own model lists.
        var status = providerStatus["local"] ?? AIProviderModelStatus()
        let previous = status
        status.lastAttempt = Date()
        if hasLiveLocalModels {
            status.state = .live
            status.lastSuccess = Date()
            status.lastError = nil
            status.source = "\(detected.count) local server\(detected.count == 1 ? "" : "s")"
        } else {
            status.state = .offline
            status.lastError = "no running local LLM server found"
            status.source = nil
        }
        // Avoid republishing for timestamp-only changes (this runs on every local pool update).
        let successIsStale = hasLiveLocalModels && (previous.lastSuccess.map { Date().timeIntervalSince($0) > 30 } ?? true)
        if previous.state != status.state || previous.source != status.source || previous.lastError != status.lastError || successIsStale {
            providerStatus["local"] = status
        }
    }

    private struct RemoteModelItem {
        let id: String
        let name: String?
        let ownedBy: String?
        let inputUSDPer1M: Double?
        let outputUSDPer1M: Double?
        let inputTHBPer1M: Double?
        let outputTHBPer1M: Double?
    }

    nonisolated static func estimatedUpstreamUSDPer1M(for modelID: String) -> (input: Double, output: Double) {
        let m = modelID.lowercased()
        if m.contains("omni-o1x-lite") || m.contains("omni-lite") { return (0.15, 0.60) }
        if m.hasPrefix("omni") { return (0.30, 1.20) }
        if m.contains("claude") && m.contains("opus") {
            return m.contains("4-5") || m.contains("4.5") || m.contains("5") ? (5.00, 25.00) : (15.00, 75.00)
        }
        if m.contains("claude") && m.contains("haiku") { return (0.80, 4.00) }
        if m.contains("claude") { return (3.00, 15.00) }
        if m.contains("o3-pro") { return (20.00, 80.00) }
        if m.contains("gpt-4.5") { return (75.00, 150.00) }
        if m.contains("gpt-5") && m.contains("nano") { return (0.10, 0.40) }
        if m.contains("gpt-5") && m.contains("mini") { return (0.25, 2.00) }
        if m.contains("gpt-5") || m.contains("gpt-6") { return (1.25, 10.00) }
        if m.contains("o4-mini") || m.contains("o3-mini") { return (1.10, 4.40) }
        if m.contains("gpt-4.1-nano") { return (0.10, 0.40) }
        if m.contains("gpt-4.1-mini") { return (0.40, 1.60) }
        if m.contains("gpt-4.1") { return (2.00, 8.00) }
        if m.contains("gpt-4o-mini") { return (0.15, 0.60) }
        if m.contains("gpt-4o") { return (2.50, 10.00) }
        if m.contains("gemini") && m.contains("lite") { return (0.10, 0.40) }
        if m.contains("gemini") && m.contains("flash") { return (0.30, 2.50) }
        if m.contains("gemini") { return (1.25, 10.00) }
        if m.contains("deepseek") && (m.contains("reasoner") || m.contains("r1")) { return (0.55, 2.19) }
        if m.contains("deepseek") { return (0.27, 1.10) }
        if m.contains("grok") && m.contains("mini") { return (0.30, 0.50) }
        if m.contains("grok") { return (3.00, 15.00) }
        if m.contains("qwen") && m.contains("max") { return (1.60, 6.40) }
        if m.contains("qwen") { return (0.40, 1.20) }
        if m.contains("glm") { return (0.50, 2.00) }
        if m.contains("typhoon") { return (0.20, 0.60) }
        return (2.50, 10.00)
    }

    private static func parseRemoteModelDict(_ dict: [String: Any], allowNameFallback: Bool = false) -> RemoteModelItem? {
        let id = (dict["id"] as? String) ?? (allowNameFallback ? (dict["name"] as? String) : nil)
        guard let id, !id.isEmpty else { return nil }
        let rawName = (dict["displayName"] as? String) ?? (dict["display_name"] as? String) ?? (dict["name"] as? String)
        let inUSD = (dict["input_usd_per_1m"] as? Double) ?? (dict["input_usd_per_1m"] as? NSNumber)?.doubleValue
        let outUSD = (dict["output_usd_per_1m"] as? Double) ?? (dict["output_usd_per_1m"] as? NSNumber)?.doubleValue
        let inTHB = (dict["input_thb_per_1m"] as? Double) ?? (dict["input_thb_per_1m"] as? NSNumber)?.doubleValue
        let outTHB = (dict["output_thb_per_1m"] as? Double) ?? (dict["output_thb_per_1m"] as? NSNumber)?.doubleValue
        return RemoteModelItem(
            id: id,
            name: (rawName != id) ? rawName : nil,
            ownedBy: dict["owned_by"] as? String,
            inputUSDPer1M: inUSD,
            outputUSDPer1M: outUSD,
            inputTHBPer1M: inTHB,
            outputTHBPer1M: outTHB
        )
    }

    nonisolated private static func preferredCloudDisplayName(rawID: String, serverName: String?) -> String {
        if let sn = serverName?.trimmingCharacters(in: .whitespacesAndNewlines), !sn.isEmpty {
            let lowerSN = sn.lowercased()
            // Replace naive space-split names like "Gpt 5 4 2026 03 05" or "Glm 4 5" with clean canonical formatting
            let looksAutoSplit = lowerSN.hasPrefix("gpt ") || lowerSN.hasPrefix("glm ") || lowerSN.hasPrefix("deepseek ") ||
                sn.range(of: #"\b202[4-9]\s+\d{2}\s+\d{2}\b"#, options: .regularExpression) != nil
            if !looksAutoSplit {
                return sn
            }
        }
        return formatModelName(rawID)
    }

    private static func decodeRemoteModels(_ data: Data) throws -> [RemoteModelItem] {
        let object = try JSONSerialization.jsonObject(with: data)
        if let rows = object as? [[String: Any]] {
            return rows.compactMap { parseRemoteModelDict($0) }
        }
        if let dictionary = object as? [String: Any], let rows = dictionary["data"] as? [[String: Any]] {
            return rows.compactMap { parseRemoteModelDict($0) }
        }
        if let dictionary = object as? [String: Any], let rows = dictionary["models"] as? [[String: Any]] {
            return rows.compactMap { parseRemoteModelDict($0, allowNameFallback: true) }
        }
        return []
    }

    nonisolated public static func friendlyProviderName(_ provider: String) -> String {
        switch provider.lowercased() {
        case "agy", "antigravity": return "Antigravity"
        case "gemini", "google": return "Google Gemini"
        case "gemini_cli": return "Google Gemini CLI"
        case "openai": return "OpenAI"
        case "claude_code", "claude": return "Claude Code"
        case "anthropic": return "Anthropic"
        case "opencode": return "OpenCode"
        case "codex": return "Codex"
        case "cursor", "cursor-agent": return "Cursor Agent"
        case "goose": return "Block Goose"
        case "cline": return "Cline"
        case "roo": return "Roo Code"
        case "windsurf": return "Windsurf"
        case "amp": return "Sourcegraph Amp"
        case "zed": return "Zed"
        case "aider": return "Aider"
        case "omni": return "Dotmini Cloud"
        case "deepseek": return "DeepSeek"
        case "9router": return "9Router Gateway"
        case "openrouter": return "OpenRouter"
        case "litellm": return "LiteLLM"
        case "vllm": return "vLLM"
        case "lmstudio": return "LM Studio"
        case "groq": return "Groq"
        case "mistral": return "Mistral AI"
        case "kimi", "moonshot": return "Moonshot Kimi"
        case "perplexity": return "Perplexity Sonar"
        case "perch": return "Perch AI"
        case "tokenme", "token_me": return "TokenMe (9ARM)"
        case "typhoon": return "SCB 10X Typhoon"
        case "cerebras": return "Cerebras"
        case "together": return "Together AI"
        case "fireworks": return "Fireworks AI"
        case "minimax": return "MiniMax"
        case "nvidia": return "NVIDIA NIM"
        case "qwen": return "Alibaba Qwen"
        case "grok": return "xAI Grok"
        case "glm": return "Zhipu GLM"
        case "copilot": return "GitHub Copilot"
        case "aipass": return "TH-AI Passport"
        case "custom": return "Custom URL / Cloudflare Tunnel"
        case "local": return "Local LLM"
        default: return provider.isEmpty ? "AI" : provider.capitalized
        }
    }

    nonisolated public static func formatFullDisplayName(provider: String?, modelId: String, modelName: String? = nil) -> String {
        let inferred = inferProvider(modelId)
        let provId: String = {
            if let p = provider, !p.isEmpty {
                if p.lowercased() == "omni" && inferred != "omni" {
                    return inferred
                }
                return p
            }
            return inferred
        }()
        let prov = friendlyProviderName(provId)
        let model = modelName ?? formatModelName(modelId)
        return "\(prov) : \(model)"
    }

    nonisolated public static func formatModelName(_ id: String) -> String {
        var clean = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.hasPrefix("models/") {
            clean = String(clean.dropFirst(7))
        }
        
        // Preserve org prefix if any (e.g. "meta-llama/llama-3.3-70b-instruct" -> "Meta-Llama / ...")
        let prefix: String
        if let slashIndex = clean.firstIndex(of: "/") {
            let org = String(clean[..<slashIndex])
            prefix = org.capitalized + " / "
            clean = String(clean[clean.index(after: slashIndex)...])
        } else {
            prefix = ""
        }
        
        // Extract trailing -YYYY-MM-DD snapshot suffix cleanly before splitting
        var dateSuffix = ""
        if let range = clean.range(of: #"-(202[4-9]-\d{2}-\d{2})$"#, options: .regularExpression) {
            let dateStr = String(clean[range].dropFirst())
            dateSuffix = " (\(dateStr))"
            clean = String(clean[..<range.lowerBound])
        }

        // Split by hyphens or underscores
        let parts = clean.components(separatedBy: CharacterSet(charactersIn: "-_"))
        var formattedParts: [String] = []
        
        for part in parts {
            let lower = part.lowercased()
            if lower.isEmpty { continue }
            
            // Check if it's a date stamp like 20250219 or 20241022
            if lower.count == 8, let dateNum = Int(lower), dateNum > 20200000 {
                let year = lower.prefix(4)
                let month = lower.dropFirst(4).prefix(2)
                let day = lower.suffix(2)
                formattedParts.append("(\(year)-\(month)-\(day))")
                continue
            }
            
            // Acronyms and specific technical casing
            switch lower {
            case "deepseek": formattedParts.append("DeepSeek")
            case "glm": formattedParts.append("GLM")
            case "gpt": formattedParts.append("GPT")
            case "ai": formattedParts.append("AI")
            case "llm": formattedParts.append("LLM")
            case "moe": formattedParts.append("MoE")
            case "oss": formattedParts.append("OSS")
            case "api": formattedParts.append("API")
            case "tts": formattedParts.append("TTS")
            case "exp": formattedParts.append("Experimental")
            case "r1": formattedParts.append("R1")
            case "r2": formattedParts.append("R2")
            case "r3": formattedParts.append("R3")
            case "v1", "v2", "v3", "v4", "v5", "v6", "v7", "v8", "v9", "nvfp4", "fp8", "fp4", "bf16":
                formattedParts.append(lower.uppercased())
            default:
                if lower.hasSuffix("b"), let _ = Double(lower.dropLast()) {
                    formattedParts.append(lower.uppercased()) // e.g. 70B, 32B, 8B
                } else if lower.range(of: #"^o[0-9]"#, options: .regularExpression) != nil {
                    formattedParts.append(lower) // e.g. o1, o3, o4
                } else if lower.hasPrefix("gpt") {
                    formattedParts.append("GPT-" + lower.dropFirst(3))
                } else {
                    formattedParts.append(part.capitalized)
                }
            }
        }
        
        let result = prefix + formattedParts.joined(separator: " ") + dateSuffix
        return result.isEmpty ? id : result
    }

    nonisolated private static func inferProvider(_ model: String, ownedBy: String? = nil) -> String {
        if let owner = ownedBy?.lowercased() {
            if owner.contains("deepseek") { return "deepseek" }
            if owner.contains("gemini") || owner.contains("google") { return "gemini" }
            if owner.contains("anthropic") || owner.contains("claude") { return "anthropic" }
            if owner.contains("openai") { return "openai" }
            if owner.contains("openrouter") { return "openrouter" }
            if owner.contains("mistral") { return "mistral" }
            if owner.contains("moonshot") || owner.contains("kimi") { return "kimi" }
            if owner.contains("perplexity") { return "perplexity" }
            if owner.contains("perch") { return "perch" }
            if owner.contains("tokenme") || owner.contains("9arm") || owner.contains("siam") { return "tokenme" }
            if owner.contains("typhoon") || owner.contains("scb") { return "typhoon" }
            if owner.contains("cerebras") { return "cerebras" }
            if owner.contains("together") { return "together" }
            if owner.contains("fireworks") { return "fireworks" }
            if owner.contains("minimax") { return "minimax" }
            if owner.contains("nvidia") { return "nvidia" }
            if owner.contains("qwen") || owner.contains("alibaba") { return "qwen" }
            if owner.contains("groq") { return "groq" }
            if owner.contains("zhipu") || owner.contains("glm") { return "glm" }
        }
        let value = model.lowercased()
        if value.hasPrefix("accounts/fireworks/") { return "fireworks" }
        if value.hasPrefix("unsloth/") || value == "deepseek-ai/deepseek-v4-flash-0731" || value.contains("nvfp4") { return "tokenme" }
        if value.hasPrefix("nvidia/") || value.contains("nemotron") { return "nvidia" }
        if value.contains("codestral") || value.contains("devstral") || value.contains("mistral") || value.contains("pixtral") { return "mistral" }
        if value.contains("moonshot") || value.hasPrefix("kimi-") { return "kimi" }
        if value.hasPrefix("sonar") { return "perplexity" }
        if value.hasPrefix("perch") { return "perch" }
        if value.hasPrefix("typhoon-") { return "typhoon" }
        if value.hasPrefix("minimax") || value.contains("abab") { return "minimax" }
        if value.contains("gemini") || value.contains("gemma") { return "gemini" }
        if value.contains("claude") { return "anthropic" }
        if value.contains("deepseek") { return "deepseek" }
        if value.contains("gpt") || value.contains("chatgpt") || value.range(of: #"^o[0-9]"#, options: .regularExpression) != nil { return "openai" }
        if value.contains("grok") { return "grok" }
        if value.contains("qwen") { return "qwen" }
        if value.contains("glm") || value.contains("codegeex") { return "glm" }
        if value.contains("local") || value.contains("ollama") { return "local" }
        return "omni"
    }

    /// Non-chat families matched as whole id tokens ("text-embedding-3" -> embedding), never as bare substrings, so a
    /// new chat model whose name merely contains one of these letters is not hidden.
    nonisolated static let nonChatNameTokens: Set<String> = [
        "embed", "embedding", "embeddings", "moderation", "tts", "whisper", "transcribe", "transcription",
        "dall", "ocr", "asr", "rerank", "reranker", "diarize"
    ]

    nonisolated static func isChatModel(_ id: String) -> Bool {
        nameTokens(id).isDisjoint(with: nonChatNameTokens)
    }

    private func loadCachedCatalog() {
        if let cloudData = UserDefaults.standard.data(forKey: cloudGatewayCacheKey),
           let cachedCloud = try? JSONDecoder().decode([AIModelDefinition].self, from: cloudData),
           !cachedCloud.isEmpty {
            cloudGatewayModels = cachedCloud
            let provCount = Set(cachedCloud.map(\.provider)).count
            cloudSource = "\(cachedCloud.count) live models · \(provCount) providers"
        }
        if let statusData = UserDefaults.standard.data(forKey: providerStatusKey),
           let cachedStatus = try? JSONDecoder().decode([String: AIProviderModelStatus].self, from: statusData) {
            providerStatus = cachedStatus
        }
        if let data = UserDefaults.standard.data(forKey: cacheKey),
           var cached = try? JSONDecoder().decode([AIProviderDefinition].self, from: data),
           !cached.isEmpty {
            // Merge any newly added built-in providers (e.g. tokenme) into existing persistent cache
            for (fallbackIdx, fallbackProv) in Self.fallbackProviders.enumerated() {
                if !cached.contains(where: { $0.id == fallbackProv.id }) {
                    let insertIdx = min(fallbackIdx, cached.count)
                    cached.insert(Self.builtInMarked(fallbackProv), at: insertIdx)
                }
            }
            providers = cached
            lastUpdated = UserDefaults.standard.object(forKey: refreshDateKey) as? Date
            source = "Persistent Cache (\(cached.flatMap(\.models).count) models)"
        } else {
            // No persisted lists to go with any persisted provenance.
            providerStatus = [:]
        }

        // Restore user registered custom models for each provider
        for provider in providers {
            let customKey = "microcode_custom_models_\(provider.id)"
            if let customs = UserDefaults.standard.stringArray(forKey: customKey) {
                if let idx = providers.firstIndex(where: { $0.id == provider.id }) {
                    for cid in customs {
                        if !providers[idx].models.contains(where: { $0.id == cid }) {
                            providers[idx].models.insert(AIModelDefinition(id: cid, name: Self.formatModelName(cid), provider: provider.id, badge: "CUSTOM"), at: 0)
                        }
                    }
                }
            }
        }
    }

    private func saveCachedCatalog() {
        guard let data = try? JSONEncoder().encode(providers) else { return }
        UserDefaults.standard.set(data, forKey: cacheKey)
        UserDefaults.standard.set(lastUpdated, forKey: refreshDateKey)
        if let statusData = try? JSONEncoder().encode(providerStatus) {
            UserDefaults.standard.set(statusData, forKey: providerStatusKey)
        }
    }

    static let fallbackProviders: [AIProviderDefinition] = [
        AIProviderDefinition(id: "gemini", name: "Google Gemini", icon: "sparkles", endpoint: "generativelanguage.googleapis.com", models: [
        AIModelDefinition(id: "gemini-4-hydrogen", name: "Gemini 4 Hydrogen (Flagship Reasoning)", provider: "gemini", badge: "FLAGSHIP"),
            AIModelDefinition(id: "gemini-4-orchestra", name: "Gemini 4 Orchestra (Multi-Modal Orchestrator)", provider: "gemini", badge: "FLAGSHIP"),
            AIModelDefinition(id: "gemini-4-argon", name: "Gemini 4 Argon (Pro / Ultra)", provider: "gemini", badge: "FLAGSHIP"),
            AIModelDefinition(id: "gemini-4-argon-extra", name: "Gemini 4 Argon (Extra Thinking)", provider: "gemini", badge: "THINKING"),
            AIModelDefinition(id: "gemini-4-argon-high", name: "Gemini 4 Argon (High Thinking)", provider: "gemini", badge: "THINKING"),
            AIModelDefinition(id: "gemini-4-argon-medium", name: "Gemini 4 Argon (Medium Thinking)", provider: "gemini", badge: "THINKING"),
            AIModelDefinition(id: "gemini-4-argon-low", name: "Gemini 4 Argon (Low Thinking)", provider: "gemini", badge: "FAST"),
            AIModelDefinition(id: "gemini-3.8-pro", name: "Gemini 3.8 Pro", provider: "gemini", badge: "PRO"),
            AIModelDefinition(id: "gemini-3.8-flash-tiered", name: "Gemini 3.8 Flash (Ultra)", provider: "gemini", badge: "FLAGSHIP"),
            AIModelDefinition(id: "gemini-3.8-flash-high", name: "Gemini 3.8 Flash (High Thinking)", provider: "gemini", badge: "THINKING"),
            AIModelDefinition(id: "gemini-3.8-flash", name: "Gemini 3.8 Flash", provider: "gemini", badge: "FAST"),
            AIModelDefinition(id: "gemini-3.7-pro", name: "Gemini 3.7 Pro", provider: "gemini", badge: "PRO"),
            AIModelDefinition(id: "gemini-3.7-flash", name: "Gemini 3.7 Flash", provider: "gemini", badge: "FAST"),
            AIModelDefinition(id: "gemini-3.6-pro", name: "Gemini 3.6 Pro", provider: "gemini", badge: "PRO"),
            AIModelDefinition(id: "gemini-3.6-flash", name: "Gemini 3.6 Flash", provider: "gemini", badge: "FAST"),
            AIModelDefinition(id: "gemini-3.5-pro", name: "Gemini 3.5 Pro", provider: "gemini", badge: "PRO"),
            AIModelDefinition(id: "gemini-3.5-flash", name: "Gemini 3.5 Flash", provider: "gemini", badge: "FAST"),
            AIModelDefinition(id: "gemini-3.5-flash-lite", name: "Gemini 3.5 Flash Lite", provider: "gemini", badge: "FAST"),
            AIModelDefinition(id: "gemini-3.1-pro-preview", name: "Gemini 3.1 Pro Preview", provider: "gemini", badge: "PRO"),
            AIModelDefinition(id: "gemini-3.1-flash-lite", name: "Gemini 3.1 Flash Lite", provider: "gemini", badge: "FAST"),
            AIModelDefinition(id: "gemini-3-flash-preview", name: "Gemini 3 Flash Preview", provider: "gemini", badge: "FAST"),
            AIModelDefinition(id: "gemini-2.5-pro", name: "Gemini 2.5 Pro", provider: "gemini", badge: "PRO"),
            AIModelDefinition(id: "gemini-2.5-flash", name: "Gemini 2.5 Flash", provider: "gemini", badge: "FAST"),
            AIModelDefinition(id: "gemini-2.5-flash-lite", name: "Gemini 2.5 Flash Lite", provider: "gemini", badge: "FAST")
        ]),
        AIProviderDefinition(id: "anthropic", name: "Anthropic Claude", icon: "bubble.left.and.text.bubble.right", endpoint: "api.anthropic.com", models: [
            AIModelDefinition(id: "claude-sonnet-4-6", name: "Claude Sonnet 4.6", provider: "anthropic", badge: "AGENT"),
            AIModelDefinition(id: "claude-opus-4-6", name: "Claude Opus 4.6", provider: "anthropic", badge: "REASONING"),
            AIModelDefinition(id: "claude-sonnet-4-5", name: "Claude Sonnet 4.5", provider: "anthropic", badge: "AGENT"),
            AIModelDefinition(id: "claude-haiku-4-5", name: "Claude Haiku 4.5", provider: "anthropic", badge: "FAST"),
            AIModelDefinition(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5", provider: "anthropic", badge: "AGENT"),
            AIModelDefinition(id: "claude-opus-5-5", name: "Claude Opus 5.5", provider: "anthropic", badge: "REASONING"),
            AIModelDefinition(id: "claude-sonnet-5-5-high", name: "Claude Sonnet 5.5 (High Thinking)", provider: "anthropic", badge: "THINKING"),
            AIModelDefinition(id: "claude-opus-5-5-high", name: "Claude Opus 5.5 (High Thinking)", provider: "anthropic", badge: "THINKING"),
            AIModelDefinition(id: "claude-haiku-5-5", name: "Claude Haiku 5.5", provider: "anthropic", badge: "FAST"),
            AIModelDefinition(id: "claude-sonnet-5", name: "Claude Sonnet 5", provider: "anthropic", badge: "AGENT"),
            AIModelDefinition(id: "claude-opus-5", name: "Claude Opus 5", provider: "anthropic", badge: "REASONING"),
            AIModelDefinition(id: "claude-opus-4-8", name: "Claude Opus 4.8", provider: "anthropic", badge: "REASONING")
        ]),
        AIProviderDefinition(id: "openai", name: "OpenAI", icon: "brain.head.profile", endpoint: "api.openai.com", models: [
            AIModelDefinition(id: "gpt-4.1", name: "GPT-4.1", provider: "openai", badge: "CODE"),
            AIModelDefinition(id: "gpt-4o", name: "GPT-4o", provider: "openai", badge: "FAST"),
            AIModelDefinition(id: "o3", name: "OpenAI o3", provider: "openai", badge: "REASONING"),
            AIModelDefinition(id: "o4-mini", name: "OpenAI o4-mini", provider: "openai", badge: "REASONING"),
            AIModelDefinition(id: "gpt-5.4", name: "GPT-5.4", provider: "openai", badge: "CHAT"),
            AIModelDefinition(id: "gpt-5.4-mini", name: "GPT-5.4 Mini", provider: "openai", badge: "FAST"),
            AIModelDefinition(id: "gpt-5.3-codex", name: "GPT-5.3 Codex", provider: "openai", badge: "AGENT"),
            AIModelDefinition(id: "gpt-5.5", name: "GPT-5.5", provider: "openai", badge: "CHAT"),
            AIModelDefinition(id: "gpt-5.6-sol", name: "GPT-5.6 Sol", provider: "openai", badge: "FLAGSHIP"),
            AIModelDefinition(id: "gpt-5.6-luna", name: "GPT-5.6 Luna", provider: "openai", badge: "FAST"),
            AIModelDefinition(id: "gpt-6.1-sol", name: "GPT-6.1 Sol", provider: "openai", badge: "FLAGSHIP"),
            AIModelDefinition(id: "gpt-6-sol", name: "GPT-6 Sol", provider: "openai", badge: "FLAGSHIP"),
            AIModelDefinition(id: "gpt-6-luna", name: "GPT-6 Luna", provider: "openai", badge: "FAST"),
            AIModelDefinition(id: "gpt-6-astra", name: "GPT-6 Astra", provider: "openai", badge: "REASONING")
        ]),
        AIProviderDefinition(id: "custom", name: "Custom URL / Cloudflare Tunnel", icon: "network", endpoint: "Custom / Cloudflare Tunnel (/v1)", models: [
            AIModelDefinition(id: "gpt-4.1", name: "Default Model (or Fetch / Enter Custom Model ID)", provider: "custom", badge: "CUSTOM URL"),
            AIModelDefinition(id: "qwen2.5-coder:32b", name: "Qwen 2.5 Coder 32B (Tunnel)", provider: "custom", badge: "TUNNEL"),
            AIModelDefinition(id: "deepseek-r1:32b", name: "DeepSeek R1 32B (Tunnel)", provider: "custom", badge: "TUNNEL"),
            AIModelDefinition(id: "llama3.3:70b", name: "Llama 3.3 70B (Tunnel)", provider: "custom", badge: "TUNNEL")
        ]),
        AIProviderDefinition(id: "deepseek", name: "DeepSeek (Dotmini Direct Bridge - Free Lifetime)", icon: "water.waves", endpoint: "api.deepseek.com", models: [
            AIModelDefinition(id: "deepseek-flash", name: "DeepSeek V4.1 Flash", provider: "deepseek", badge: "FREE"),
            AIModelDefinition(id: "deepseek-v4-pro", name: "DeepSeek V4 Pro", provider: "deepseek", badge: "FREE"),
            AIModelDefinition(id: "deepseek-v3.2", name: "DeepSeek V3.2", provider: "deepseek", badge: "FREE"),
            AIModelDefinition(id: "deepseek-chat", name: "DeepSeek V3.2 Chat", provider: "deepseek", badge: "FREE"),
            AIModelDefinition(id: "deepseek-reasoner", name: "DeepSeek R1 Reasoner", provider: "deepseek", badge: "FREE")
        ]),
        AIProviderDefinition(id: "omni", name: "Dotmini Sovereign AI", icon: "sparkles", endpoint: "api.dotmini.net/v1", models: [
            AIModelDefinition(id: "omni-o1x-pro", name: "Omni O1X Pro (3B MoE)", provider: "omni", badge: "SOVEREIGN"),
            AIModelDefinition(id: "omni-o1x-lite", name: "Omni O1X Lite (0.8B)", provider: "omni", badge: "FAST")
        ]),
        AIProviderDefinition(id: "copilot", name: "GitHub Copilot", icon: "github", endpoint: "api.githubcopilot.com", models: [
            AIModelDefinition(id: "auto", name: "Copilot Auto", provider: "copilot", badge: "AUTO"),
            AIModelDefinition(id: "claude-sonnet-5-5", name: "Claude Sonnet 5.5 (Copilot)", provider: "copilot", badge: "AGENT"),
            AIModelDefinition(id: "claude-opus-5-5", name: "Claude Opus 5.5 (Copilot)", provider: "copilot", badge: "FLAGSHIP"),
            AIModelDefinition(id: "claude-sonnet-4.5", name: "Claude Sonnet 4.5 (Copilot)", provider: "copilot", badge: "AGENT"),
            AIModelDefinition(id: "gpt-6.1-sol", name: "GPT-6.1 Sol (Copilot)", provider: "copilot", badge: "FLAGSHIP"),
            AIModelDefinition(id: "gpt-5.4", name: "GPT-5.4 (Copilot)", provider: "copilot", badge: "COPILOT"),
            AIModelDefinition(id: "gpt-5", name: "GPT-5 (Copilot)", provider: "copilot", badge: "COPILOT"),
            AIModelDefinition(id: "gpt-4.1", name: "GPT-4.1 (Copilot)", provider: "copilot", badge: "COPILOT"),
            AIModelDefinition(id: "gpt-4o", name: "GPT-4o (Copilot)", provider: "copilot", badge: "COPILOT"),
            AIModelDefinition(id: "gemini-2.5-pro", name: "Gemini 2.5 Pro (Copilot)", provider: "copilot", badge: "PRO")
        ]),
        AIProviderDefinition(id: "aipass", name: "TH-AI Passport", icon: "aipass", endpoint: "de.aipass.net", models: [
            AIModelDefinition(id: "gemini-3.5-flash-lite", name: "Gemini 3.5 Flash Lite (Free)", provider: "aipass", badge: "FREE"),
            AIModelDefinition(id: "claude-sonnet-5-5@azure", name: "Claude Sonnet 5.5 (AiPASS)", provider: "aipass", badge: "AGENT"),
            AIModelDefinition(id: "claude-opus-5-5@azure", name: "Claude Opus 5.5 (AiPASS)", provider: "aipass", badge: "FLAGSHIP"),
            AIModelDefinition(id: "gpt-6.1-sol", name: "GPT 6.1 Sol (AiPASS)", provider: "aipass", badge: "FLAGSHIP"),
            AIModelDefinition(id: "gpt-6-astra", name: "GPT 6 Astra (AiPASS)", provider: "aipass", badge: "REASONING"),
            AIModelDefinition(id: "gpt-5.6-terra", name: "GPT 5.6 Terra (AiPASS)", provider: "aipass", badge: "FAST"),
            AIModelDefinition(id: "gemini-4-argon", name: "Gemini 4 Argon (AiPASS)", provider: "aipass", badge: "FLAGSHIP"),
            AIModelDefinition(id: "gemini-3.8-flash", name: "Gemini 3.8 Flash (AiPASS)", provider: "aipass", badge: "FAST"),
            AIModelDefinition(id: "DeepSeek-V4-Flash", name: "DeepSeek V4 Flash (AiPASS)", provider: "aipass", badge: "FAST"),
            AIModelDefinition(id: "glm-5.3", name: "GLM 5.3 (AiPASS)", provider: "aipass", badge: "FLAGSHIP"),
            AIModelDefinition(id: "Kimi-K2.7-Code", name: "Kimi K2.7 Code (AiPASS)", provider: "aipass", badge: "CODE"),
            AIModelDefinition(id: "grok-4.6", name: "Grok 4.6 (AiPASS)", provider: "aipass", badge: "FLAGSHIP"),
            AIModelDefinition(id: "typhoon2.5-qwen3-30b", name: "Typhoon 2.5 30B (AiPASS)", provider: "aipass", badge: "THAI"),
            // Image Generation Models
            AIModelDefinition(id: "gemini-2.5-flash-image", name: "Nano Banana — Gemini 2.5 Flash Image (Free)", provider: "aipass", badge: "IMAGE"),
            AIModelDefinition(id: "gemini-3.1-flash-lite-image", name: "Nano Banana 2 Lite — Gemini 3.1 Image (Free)", provider: "aipass", badge: "IMAGE"),
            AIModelDefinition(id: "gemini-3.1-flash-image", name: "Nano Banana 2 — Gemini 3.1 Flash Image (AiPASS)", provider: "aipass", badge: "IMAGE"),
            AIModelDefinition(id: "gemini-nano-banana-2.1", name: "Nano Banana 2.1 — Gemini Image (AiPASS)", provider: "aipass", badge: "IMAGE"),
            AIModelDefinition(id: "gemini-3-pro-image", name: "Nano Banana Pro — Gemini 3 Pro Image (AiPASS)", provider: "aipass", badge: "IMAGE"),
            AIModelDefinition(id: "FLUX.2-pro", name: "Flux 2 Pro — Studio Image (AiPASS)", provider: "aipass", badge: "IMAGE"),
            AIModelDefinition(id: "gpt-image-2", name: "GPT-Image-2 (AiPASS)", provider: "aipass", badge: "IMAGE"),
            AIModelDefinition(id: "gpt-image-2.5-flare", name: "GPT-Image-2.5 Flare (AiPASS)", provider: "aipass", badge: "IMAGE"),
            AIModelDefinition(id: "seedream-5.0-flash", name: "Seedream 5.0 Flash — Image (AiPASS)", provider: "aipass", badge: "IMAGE"),
            AIModelDefinition(id: "seedream-5.0-pro", name: "Seedream 5.0 Pro — Image (AiPASS)", provider: "aipass", badge: "IMAGE"),
            // Video Generation Models
            AIModelDefinition(id: "veo-3.1-fast-generate-001", name: "Veo 3.1 Fast — Video Gen (AiPASS)", provider: "aipass", badge: "VIDEO"),
            AIModelDefinition(id: "veo-3.1-generate-001", name: "Veo 3.1 — Cinema Video Gen (AiPASS)", provider: "aipass", badge: "VIDEO"),
            AIModelDefinition(id: "veo-3.0-generate-001", name: "Veo 3.0 — Video Gen (AiPASS)", provider: "aipass", badge: "VIDEO"),
            AIModelDefinition(id: "seedance-2.0-fast", name: "Seedance 2.0 Fast — Video Gen (AiPASS)", provider: "aipass", badge: "VIDEO"),
            AIModelDefinition(id: "seedance-2.0", name: "Seedance 2.0 — Video Gen (AiPASS)", provider: "aipass", badge: "VIDEO"),
            AIModelDefinition(id: "wan2.2@jts", name: "Wan 2.2 — Video Gen (AiPASS)", provider: "aipass", badge: "VIDEO"),
            AIModelDefinition(id: "sora-2", name: "Sora 2 — Video Gen (AiPASS)", provider: "aipass", badge: "VIDEO"),
            // Music & Audio Generation Models
            AIModelDefinition(id: "lyria-3-clip-preview", name: "Lyria 3 Clip — 30s Music Gen (AiPASS)", provider: "aipass", badge: "MUSIC"),
            AIModelDefinition(id: "lyria-3-pro-preview", name: "Lyria 3 Pro — Full Song + Vocals (AiPASS)", provider: "aipass", badge: "MUSIC")
        ]),
        AIProviderDefinition(id: "tokenme", name: "TokenMe (9ARM)", icon: "tokenme", endpoint: "api.tokenme.limited/api/v1", models: [
            AIModelDefinition(id: "deepseek-ai/deepseek-v4-flash-0731", name: "DeepSeek V4 Flash 0731", provider: "tokenme", badge: "FAST"),
            AIModelDefinition(id: "unsloth/qwen3.8-27b-nvfp4", name: "Qwen 3.8 27B NVFP4", provider: "tokenme", badge: "NVFP4"),
            AIModelDefinition(id: "google/gemma-4-31b-it", name: "Gemma 4 31B IT (Vision)", provider: "tokenme", badge: "VISION")
        ]),
        AIProviderDefinition(id: "9router", name: "9Router Smart Gateway", icon: "9router", endpoint: "localhost:20128/v1", models: [
            AIModelDefinition(id: "claude-sonnet-4-6", name: "Claude Sonnet 4.6 (9Router Tier 1)", provider: "9router", badge: "3-TIER AUTO"),
            AIModelDefinition(id: "claude-opus-4-6", name: "Claude Opus 4.6 (9Router Tier 1)", provider: "9router", badge: "FLAGSHIP"),
            AIModelDefinition(id: "gpt-5.4", name: "GPT-5.4 (9Router Tier 1)", provider: "9router", badge: "FLAGSHIP"),
            AIModelDefinition(id: "gemini-2.5-pro", name: "Gemini 2.5 Pro (9Router Tier 1)", provider: "9router", badge: "PRO"),
            AIModelDefinition(id: "gemini-2.5-flash", name: "Gemini 2.5 Flash (9Router Tier 3 Free)", provider: "9router", badge: "FREE TIER"),
            AIModelDefinition(id: "glm-4.7", name: "GLM-4.7 (9Router Tier 2 Cheap)", provider: "9router", badge: "CHEAP TIER"),
            AIModelDefinition(id: "kimi-k2", name: "Kimi K2 (9Router Tier 2 Cheap)", provider: "9router", badge: "CHEAP TIER"),
            AIModelDefinition(id: "qwen3-coder-plus", name: "Qwen3 Coder Plus (9Router Tier 3 Free)", provider: "9router", badge: "FREE TIER"),
            AIModelDefinition(id: "deepseek-r1", name: "DeepSeek R1 (9Router Smart Fallback)", provider: "9router", badge: "REASONING")
        ]),
        AIProviderDefinition(id: "openrouter", name: "OpenRouter", icon: "point.3.connected.trianglepath.dotted", endpoint: "openrouter.ai/api/v1", models: [
            AIModelDefinition(id: "anthropic/claude-sonnet-4", name: "Claude Sonnet 4 (OpenRouter)", provider: "openrouter", badge: "AGENT"),
            AIModelDefinition(id: "anthropic/claude-opus-4", name: "Claude Opus 4 (OpenRouter)", provider: "openrouter", badge: "FLAGSHIP"),
            AIModelDefinition(id: "google/gemini-2.5-pro", name: "Gemini 2.5 Pro (OpenRouter)", provider: "openrouter", badge: "FLAGSHIP"),
            AIModelDefinition(id: "google/gemini-2.5-flash", name: "Gemini 2.5 Flash (OpenRouter)", provider: "openrouter", badge: "FAST"),
            AIModelDefinition(id: "openai/gpt-4.1", name: "GPT-4.1 (OpenRouter)", provider: "openrouter", badge: "CODE"),
            AIModelDefinition(id: "openai/o3", name: "OpenAI o3 (OpenRouter)", provider: "openrouter", badge: "REASONING"),
            AIModelDefinition(id: "deepseek/deepseek-r1-0528", name: "DeepSeek R1 0528 (OpenRouter)", provider: "openrouter", badge: "REASONING"),
            AIModelDefinition(id: "deepseek/deepseek-chat-v3-0324", name: "DeepSeek V3 0324 (OpenRouter)", provider: "openrouter", badge: "CHAT"),
            AIModelDefinition(id: "qwen/qwen3-coder", name: "Qwen3 Coder (OpenRouter)", provider: "openrouter", badge: "CODE"),
            AIModelDefinition(id: "moonshotai/kimi-k2", name: "Kimi K2 (OpenRouter)", provider: "openrouter", badge: "AGENT"),
            AIModelDefinition(id: "mistralai/codestral-2501", name: "Codestral 2501 (OpenRouter)", provider: "openrouter", badge: "CODE"),
            AIModelDefinition(id: "x-ai/grok-3", name: "Grok 3 (OpenRouter)", provider: "openrouter", badge: "FLAGSHIP")
        ]),
        AIProviderDefinition(id: "groq", name: "Groq (LPU Inference)", icon: "bolt.horizontal.fill", endpoint: "api.groq.com/openai/v1", models: [
            AIModelDefinition(id: "llama-3.3-70b-versatile", name: "Llama 3.3 70B Versatile", provider: "groq", badge: "LPU FAST"),
            AIModelDefinition(id: "llama-3.1-8b-instant", name: "Llama 3.1 8B Instant", provider: "groq", badge: "ULTRA FAST"),
            AIModelDefinition(id: "deepseek-r1-distill-llama-70b", name: "DeepSeek R1 Distill Llama 70B", provider: "groq", badge: "REASONING"),
            AIModelDefinition(id: "qwen/qwen3-32b", name: "Qwen 3 32B (Groq LPU)", provider: "groq", badge: "CODE"),
            AIModelDefinition(id: "meta-llama/llama-4-scout-17b-16e-instruct", name: "Llama 4 Scout 17B", provider: "groq", badge: "FAST"),
            AIModelDefinition(id: "meta-llama/llama-4-maverick-17b-128e-instruct", name: "Llama 4 Maverick 17B", provider: "groq", badge: "FLAGSHIP")
        ]),
        AIProviderDefinition(id: "mistral", name: "Mistral AI & Codestral", icon: "wind", endpoint: "api.mistral.ai/v1", models: [
            AIModelDefinition(id: "codestral-latest", name: "Codestral Latest", provider: "mistral", badge: "CODE"),
            AIModelDefinition(id: "devstral-small-latest", name: "Devstral Small (SWE Agent)", provider: "mistral", badge: "AGENT"),
            AIModelDefinition(id: "mistral-large-latest", name: "Mistral Large", provider: "mistral", badge: "FLAGSHIP"),
            AIModelDefinition(id: "mistral-medium-latest", name: "Mistral Medium 3", provider: "mistral", badge: "CHAT"),
            AIModelDefinition(id: "mistral-small-latest", name: "Mistral Small 3.1", provider: "mistral", badge: "FAST"),
            AIModelDefinition(id: "magistral-medium-latest", name: "Magistral Medium (Reasoning)", provider: "mistral", badge: "REASONING"),
            AIModelDefinition(id: "pixtral-large-latest", name: "Pixtral Large (Vision)", provider: "mistral", badge: "VISION")
        ]),
        AIProviderDefinition(id: "kimi", name: "Moonshot AI (Kimi)", icon: "moon.stars.fill", endpoint: "api.moonshot.ai/v1", models: [
            AIModelDefinition(id: "kimi-k2-0711-preview", name: "Kimi K2 (1T MoE Coding & Agent)", provider: "kimi", badge: "AGENT"),
            AIModelDefinition(id: "kimi-latest", name: "Kimi Latest (Auto Context)", provider: "kimi", badge: "FLAGSHIP"),
            AIModelDefinition(id: "kimi-thinking-preview", name: "Kimi Thinking Preview", provider: "kimi", badge: "REASONING"),
            AIModelDefinition(id: "moonshot-v1-128k", name: "Moonshot V1 128K", provider: "kimi", badge: "128K"),
            AIModelDefinition(id: "moonshot-v1-32k", name: "Moonshot V1 32K", provider: "kimi", badge: "FAST")
        ]),
        AIProviderDefinition(id: "perplexity", name: "Perplexity Sonar", icon: "magnifyingglass.circle.fill", endpoint: "api.perplexity.ai", models: [
            AIModelDefinition(id: "sonar-reasoning-pro", name: "Sonar Reasoning Pro (Live Web)", provider: "perplexity", badge: "SEARCH+REASON"),
            AIModelDefinition(id: "sonar-pro", name: "Sonar Pro (Live Citations)", provider: "perplexity", badge: "SEARCH PRO"),
            AIModelDefinition(id: "sonar-reasoning", name: "Sonar Reasoning", provider: "perplexity", badge: "REASONING"),
            AIModelDefinition(id: "sonar", name: "Sonar (Fast Web Search)", provider: "perplexity", badge: "FAST"),
            AIModelDefinition(id: "sonar-deep-research", name: "Sonar Deep Research", provider: "perplexity", badge: "RESEARCH")
        ]),
        AIProviderDefinition(id: "perch", name: "Perch AI", icon: "bird.fill", endpoint: "api.perchai.app/v1", models: [
            AIModelDefinition(id: "perch-1-pro", name: "Perch 1 Pro Flagship", provider: "perch", badge: "FLAGSHIP"),
            AIModelDefinition(id: "perch-coder-v2", name: "Perch Coder v2 (Autonomous SWE)", provider: "perch", badge: "CODE"),
            AIModelDefinition(id: "perch-1-fast", name: "Perch 1 Fast (Low-Latency)", provider: "perch", badge: "FAST"),
            AIModelDefinition(id: "perch-reasoning-r1", name: "Perch Reasoning R1", provider: "perch", badge: "REASONING")
        ]),
        AIProviderDefinition(id: "typhoon", name: "SCB 10X Typhoon", icon: "hurricane", endpoint: "api.opentyphoon.ai/v1", models: [
            AIModelDefinition(id: "typhoon-v2.5-30b-a3b-instruct", name: "Typhoon v2.5 30B A3B Instruct", provider: "typhoon", badge: "THAI")
        ]),
        AIProviderDefinition(id: "cerebras", name: "Cerebras Inference", icon: "memorychip.fill", endpoint: "api.cerebras.ai/v1", models: [
            AIModelDefinition(id: "llama-3.3-70b", name: "Llama 3.3 70B (Wafer-Scale 2000+ tok/s)", provider: "cerebras", badge: "WAFER FAST"),
            AIModelDefinition(id: "qwen-3-32b", name: "Qwen 3 32B (Cerebras)", provider: "cerebras", badge: "CODE"),
            AIModelDefinition(id: "llama-4-scout-17b-16e-instruct", name: "Llama 4 Scout 17B (Cerebras)", provider: "cerebras", badge: "FAST"),
            AIModelDefinition(id: "deepseek-r1-distill-llama-70b", name: "DeepSeek R1 Distill 70B (Cerebras)", provider: "cerebras", badge: "REASONING"),
            AIModelDefinition(id: "llama3.1-8b", name: "Llama 3.1 8B (Cerebras)", provider: "cerebras", badge: "ULTRA FAST")
        ]),
        AIProviderDefinition(id: "together", name: "Together AI", icon: "square.stack.3d.up.fill", endpoint: "api.together.xyz/v1", models: [
            AIModelDefinition(id: "Qwen/Qwen2.5-Coder-32B-Instruct", name: "Qwen 2.5 Coder 32B Instruct", provider: "together", badge: "CODE"),
            AIModelDefinition(id: "Qwen/Qwen3-235B-A22B-fp8-tput", name: "Qwen 3 235B A22B MoE", provider: "together", badge: "FLAGSHIP"),
            AIModelDefinition(id: "deepseek-ai/DeepSeek-R1", name: "DeepSeek R1 (Together)", provider: "together", badge: "REASONING"),
            AIModelDefinition(id: "deepseek-ai/DeepSeek-V3", name: "DeepSeek V3 (Together)", provider: "together", badge: "CHAT"),
            AIModelDefinition(id: "meta-llama/Llama-3.3-70B-Instruct-Turbo", name: "Llama 3.3 70B Instruct Turbo", provider: "together", badge: "FAST"),
            AIModelDefinition(id: "meta-llama/Llama-4-Maverick-17B-128E-Instruct-FP8", name: "Llama 4 Maverick 17B", provider: "together", badge: "FLAGSHIP")
        ]),
        AIProviderDefinition(id: "fireworks", name: "Fireworks AI", icon: "flame.fill", endpoint: "api.fireworks.ai/inference/v1", models: [
            AIModelDefinition(id: "accounts/fireworks/models/deepseek-v3", name: "DeepSeek V3 (Fireworks)", provider: "fireworks", badge: "FLAGSHIP"),
            AIModelDefinition(id: "accounts/fireworks/models/deepseek-r1", name: "DeepSeek R1 (Fireworks)", provider: "fireworks", badge: "REASONING"),
            AIModelDefinition(id: "accounts/fireworks/models/qwen3-235b-a22b", name: "Qwen 3 235B A22B (Fireworks)", provider: "fireworks", badge: "FLAGSHIP"),
            AIModelDefinition(id: "accounts/fireworks/models/qwen2p5-coder-32b-instruct", name: "Qwen 2.5 Coder 32B (Fireworks)", provider: "fireworks", badge: "CODE"),
            AIModelDefinition(id: "accounts/fireworks/models/llama-v3p3-70b-instruct", name: "Llama 3.3 70B Instruct (Fireworks)", provider: "fireworks", badge: "FAST")
        ]),
        AIProviderDefinition(id: "minimax", name: "MiniMax", icon: "waveform.path.ecg", endpoint: "api.minimax.io/v1", models: [
            AIModelDefinition(id: "MiniMax-M1", name: "MiniMax M1 (1M Context Reasoning)", provider: "minimax", badge: "REASONING"),
            AIModelDefinition(id: "MiniMax-Text-01", name: "MiniMax Text 01 (4M Context)", provider: "minimax", badge: "4M CTX"),
            AIModelDefinition(id: "abab6.5s-chat", name: "ABAB 6.5s Chat", provider: "minimax", badge: "FAST")
        ]),
        AIProviderDefinition(id: "nvidia", name: "NVIDIA NIM", icon: "cpu.fill", endpoint: "integrate.api.nvidia.com/v1", models: [
            AIModelDefinition(id: "nvidia/llama-3.1-nemotron-ultra-253b-v1", name: "Llama 3.1 Nemotron Ultra 253B", provider: "nvidia", badge: "FLAGSHIP"),
            AIModelDefinition(id: "nvidia/llama-3.3-nemotron-super-49b-v1", name: "Llama 3.3 Nemotron Super 49B", provider: "nvidia", badge: "REASONING"),
            AIModelDefinition(id: "deepseek-ai/deepseek-r1", name: "DeepSeek R1 (NVIDIA NIM)", provider: "nvidia", badge: "REASONING"),
            AIModelDefinition(id: "qwen/qwen2.5-coder-32b-instruct", name: "Qwen 2.5 Coder 32B (NVIDIA NIM)", provider: "nvidia", badge: "CODE"),
            AIModelDefinition(id: "meta/llama-3.3-70b-instruct", name: "Llama 3.3 70B Instruct (NVIDIA NIM)", provider: "nvidia", badge: "FAST")
        ]),
        AIProviderDefinition(id: "qwen", name: "Alibaba Qwen (DashScope)", icon: "cloud.fill", endpoint: "dashscope.aliyuncs.com", models: [
            AIModelDefinition(id: "qwen-max", name: "Qwen Max (Flagship)", provider: "qwen", badge: "FLAGSHIP"),
            AIModelDefinition(id: "qwen-plus", name: "Qwen Plus", provider: "qwen", badge: "CHAT"),
            AIModelDefinition(id: "qwen-turbo", name: "Qwen Turbo", provider: "qwen", badge: "FAST"),
            AIModelDefinition(id: "qwen3-coder-plus", name: "Qwen3 Coder Plus", provider: "qwen", badge: "CODE"),
            AIModelDefinition(id: "qwen2.5-coder-32b-instruct", name: "Qwen 2.5 Coder 32B Instruct", provider: "qwen", badge: "CODE"),
            AIModelDefinition(id: "qwq-plus", name: "QwQ Plus (Reasoning)", provider: "qwen", badge: "REASONING")
        ]),
        AIProviderDefinition(id: "grok", name: "xAI Grok", icon: "bolt.fill", endpoint: "api.x.ai", models: [
            AIModelDefinition(id: "grok-3", name: "Grok 3 Flagship", provider: "grok", badge: "FLAGSHIP"),
            AIModelDefinition(id: "grok-3-mini", name: "Grok 3 Mini (Reasoning)", provider: "grok", badge: "REASONING"),
            AIModelDefinition(id: "grok-3-fast", name: "Grok 3 Fast", provider: "grok", badge: "FAST"),
            AIModelDefinition(id: "grok-2-vision-1212", name: "Grok 2 Vision", provider: "grok", badge: "VISION")
        ]),
        AIProviderDefinition(id: "glm", name: "Zhipu GLM", icon: "globe.asia.australia", endpoint: "api.z.ai", models: [
            AIModelDefinition(id: "glm-5.3-flash", name: "GLM-5.3 Flash", provider: "glm", badge: "FAST"),
            AIModelDefinition(id: "glm-5.3", name: "GLM-5.3 Flagship", provider: "glm", badge: "FLAGSHIP"),
            AIModelDefinition(id: "glm-5.2", name: "GLM-5.2", provider: "glm", badge: "CHAT"),
            AIModelDefinition(id: "glm-4.7", name: "GLM-4.7 Coding", provider: "glm", badge: "CODE")
        ]),
        AIProviderDefinition(id: "local", name: "Local LLM", icon: "desktopcomputer", endpoint: "http://127.0.0.1:11434/v1", models: [])
    ]
}
