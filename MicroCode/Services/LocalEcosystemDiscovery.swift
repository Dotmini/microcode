//
//  LocalEcosystemDiscovery.swift
//  MicroCode
//
//  Created and Designed by Dotmini Software
//  Founder & CEO: Tirawat Nantamas
//  Copyright © 2025-2026 Dotmini Software. All rights reserved.
//
//  Description:
//  Discovers real, installed AI engines and models dynamically from disk and CLI tools:
//  1. OpenAI Codex: ~/.codex/models_cache.json, ~/.codex/config.toml, ~/.codex/auth.json
//  2. Google Antigravity (AGY): `agy models` CLI and local configuration
//  3. Anthropic Claude Code: ~/.claude/settings.json and CLI binary
//  4. Zed / ZCode Assistant: ~/.config/zed/settings.json
//

import Foundation
import Combine

struct EcosystemEngineInfo: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let icon: String
    let binaryPath: String?
    let isInstalled: Bool
    let isAuthenticated: Bool
    let activeModel: String?
    var models: [AIModelDefinition]
    let details: String
    
    init(
        id: String,
        name: String,
        icon: String,
        binaryPath: String?,
        isInstalled: Bool,
        isAuthenticated: Bool,
        activeModel: String?,
        models: [AIModelDefinition],
        details: String
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.binaryPath = binaryPath
        self.isInstalled = isInstalled
        self.isAuthenticated = isAuthenticated
        self.activeModel = activeModel
        self.models = models
        self.details = details
    }
}

@MainActor
final class LocalEcosystemDiscovery: ObservableObject {
    static let shared = LocalEcosystemDiscovery()
    
    @Published private(set) var engines: [EcosystemEngineInfo] = []
    @Published private(set) var isScanning: Bool = false
    @Published private(set) var lastScanDate: Date?
    
    private let userDefaultsCacheKey = "microcode_ecosystem_discovered_models_v7"
    private let legacyCacheKeyV5 = "microcode_ecosystem_discovered_models_v5"
    private let launchDate = Date()
    private var loadedFromPersistedCache = false
    /// Last successful live model query per engine (`agy models`, `opencode models`).
    private var lastLiveQuery: [String: Date] = [:]
    /// Live CLI model lists are re-queried after this long (picker opens within it reuse the result).
    private let liveQueryTTL: TimeInterval = 60
    /// Boot window during which non-forced scans never spawn the (slow, Electron-based) model CLIs.
    private let bootQuietPeriod: TimeInterval = 20
    private var liveRefreshTasks: [String: Task<Void, Never>] = [:]

    /// Model lists an agent reported itself over ACP (`session/new` → models / configOptions). These replace
    /// discovery lists for that engine, so its picker shows exactly the agent's models.
    private struct AgentReportedModels: Codable {
        let models: [AIModelDefinition]
        let currentModelId: String?
        let reportedAt: Date
    }
    private var agentReportedModels: [String: AgentReportedModels] = [:]
    private let agentReportedCacheKey = "microcode_acp_agent_reported_models_v1"
    
    private init() {
        UserDefaults.standard.removeObject(forKey: legacyCacheKeyV5)
        if let data = UserDefaults.standard.data(forKey: agentReportedCacheKey),
           let stored = try? JSONDecoder().decode([String: AgentReportedModels].self, from: data) {
            agentReportedModels = stored
        }
        loadCachedEngines()
        engines = applyingAgentReportedModels(to: engines)
        for engine in engines where !engine.models.isEmpty {
            ACPLiveModelRegistry.set(engine.models.map(\.id), for: engine.id)
        }
        if !loadedFromPersistedCache {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                await self.refresh(force: true)
            }
        }
    }
    
    func models(for engineId: String) -> [AIModelDefinition] {
        engines.first(where: { $0.id == engineId })?.models ?? []
    }
    
    var allDiscoveredModels: [AIModelDefinition] {
        engines.flatMap(\.models)
    }
    
    func refresh(force: Bool = false) async {
        guard !isScanning else { return }
        if !force, loadedFromPersistedCache, Date().timeIntervalSince(launchDate) < 3.5, !engines.isEmpty {
            return
        }
        self.isScanning = true
        defer {
            self.isScanning = false
        }
        
        // Discover all installed CLI engines concurrently (only spawn heavy external CLI processes when forced or uncached)
        async let agyTask = discoverAGY(force: force)
        async let openCodeTask = discoverOpenCode(force: force)
        let codexEngine = discoverCodex()
        let zedEngine = discoverZed()
        let geminiCLIEngine = discoverGeminiCLI()
        let cursorEngine = discoverCursorAgent()
        let copilotEngine = discoverCopilot()
        let gooseEngine = discoverGoose()
        let clineEngine = discoverCline()
        let qwenEngine = discoverQwenCode()
        let aiderEngine = discoverAider()
        
        let (agyEngine, openCodeEngine) = await (agyTask, openCodeTask)
        let claudeEngine = await discoverClaude(agyModels: agyEngine.models)
        
        let discovered: [EcosystemEngineInfo] = [
            agyEngine,
            claudeEngine,
            codexEngine,
            geminiCLIEngine,
            openCodeEngine,
            cursorEngine,
            copilotEngine,
            gooseEngine,
            clineEngine,
            qwenEngine,
            aiderEngine,
            zedEngine
        ]
        
        let merged = applyingAgentReportedModels(to: discovered)
        self.engines = merged
        self.lastScanDate = Date()
        saveCachedEngines(discovered)
        for engine in merged where !engine.models.isEmpty {
            ACPLiveModelRegistry.set(engine.models.map(\.id), for: engine.id)
        }
        AIModelCatalog.shared.integrateEcosystemEngines(merged)
    }

    /// Whether a CLI that can list its models should be queried now (forced, cold cache, or TTL expired
    /// after the boot quiet period — so picker opens get fresh lists without slowing app launch).
    private func shouldQueryLiveModels(engineId: String, force: Bool, hasCachedModels: Bool) -> Bool {
        if force || !loadedFromPersistedCache || !hasCachedModels { return true }
        guard Date().timeIntervalSince(launchDate) > bootQuietPeriod else { return false }
        guard let last = lastLiveQuery[engineId] else { return true }
        return Date().timeIntervalSince(last) > liveQueryTTL
    }

    /// Live-queries one engine's model list (`agy models`, `opencode models`, or disk/subscription-backed engines)
    /// — call when that agent's model picker opens. Results younger than `liveQueryTTL` are reused; concurrent calls share one query.
    func refreshLiveModels(for engineId: String, force: Bool = false) async {
        let supported: Set<String> = ["agy", "opencode", "codex", "claude_code", "gemini_cli", "copilot", "qwen", "goose", "aider", "zed"]
        guard supported.contains(engineId) else { return }
        if !force, let last = lastLiveQuery[engineId], Date().timeIntervalSince(last) < liveQueryTTL { return }
        if let running = liveRefreshTasks[engineId] {
            await running.value
            return
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let refreshed: EcosystemEngineInfo
            switch engineId {
            case "agy": refreshed = await self.discoverAGY(force: true)
            case "opencode": refreshed = await self.discoverOpenCode(force: true)
            case "codex": refreshed = self.discoverCodex()
            case "claude_code": refreshed = await self.discoverClaude()
            case "gemini_cli": refreshed = self.discoverGeminiCLI()
            case "copilot": refreshed = self.discoverCopilot()
            case "qwen": refreshed = self.discoverQwenCode()
            case "goose": refreshed = self.discoverGoose()
            case "aider": refreshed = self.discoverAider()
            case "zed": refreshed = self.discoverZed()
            default: return
            }
            self.lastLiveQuery[engineId] = Date()
            var updated = self.engines
            if let idx = updated.firstIndex(where: { $0.id == engineId }) {
                updated[idx] = refreshed
            } else {
                updated.append(refreshed)
            }
            self.saveCachedEngines(updated)
            let merged = self.applyingAgentReportedModels(to: updated)
            self.engines = merged
            if let engine = merged.first(where: { $0.id == engineId }), !engine.models.isEmpty {
                ACPLiveModelRegistry.set(engine.models.map(\.id), for: engineId)
            }
            AIModelCatalog.shared.integrateEcosystemEngines(merged)
        }
        liveRefreshTasks[engineId] = task
        await task.value
        liveRefreshTasks[engineId] = nil
    }

    /// Records the model list an agent reported over ACP and shows it in that engine's picker right away.
    func applyAgentReportedModels(engineId: String, models: [AIModelDefinition], currentModelId: String?) {
        guard !models.isEmpty else { return }
        if let existing = agentReportedModels[engineId], existing.models == models, existing.currentModelId == currentModelId {
            return
        }
        agentReportedModels[engineId] = AgentReportedModels(models: models, currentModelId: currentModelId, reportedAt: Date())
        if let data = try? JSONEncoder().encode(agentReportedModels) {
            UserDefaults.standard.set(data, forKey: agentReportedCacheKey)
        }
        let merged = applyingAgentReportedModels(to: engines)
        engines = merged
        AIModelCatalog.shared.integrateEcosystemEngines(merged)
    }

    /// Replaces an engine's discovered list with the agent's own ACP list, unless that agent is known to
    /// run headless now (its ACP adapter was removed), in which case the discovery list applies.
    private func applyingAgentReportedModels(to list: [EcosystemEngineInfo]) -> [EcosystemEngineInfo] {
        guard ACPAdapterResolver.prefersAdapters, !agentReportedModels.isEmpty else { return list }
        return list.map { engine in
            guard let reported = agentReportedModels[engine.id], !reported.models.isEmpty, engine.isInstalled else { return engine }
            if let type = ACPAgentType.allCases.first(where: { $0.engineId == engine.id }),
               let resolution = ACPHostService.shared.adapterResolutions[type], !resolution.usesACP {
                return engine
            }
            return EcosystemEngineInfo(
                id: engine.id,
                name: engine.name,
                icon: engine.icon,
                binaryPath: engine.binaryPath,
                isInstalled: engine.isInstalled,
                isAuthenticated: engine.isAuthenticated,
                activeModel: reported.currentModelId ?? reported.models.first?.id,
                models: reported.models,
                details: "Models reported live by the agent over ACP (\(reported.models.count) models)"
            )
        }
    }

    /// Hard-coded lists are only a fallback; label them so they never pass as live provider data.
    static func markedAsFallback(_ models: [AIModelDefinition]) -> [AIModelDefinition] {
        models.map { AIModelDefinition(id: $0.id, name: $0.name, provider: $0.provider, badge: "FALLBACK") }
    }
    
    // MARK: - 1. Antigravity (AGY) Discovery
    
    private func discoverAGY(force: Bool = false) async -> EcosystemEngineInfo {
        let path = resolveBinaryFast("agy") ?? resolveBinary("agy")
        let isInstalled = path != nil
        var models: [AIModelDefinition] = []
        let cachedModels = (engines.first(where: { $0.id == "agy" })?.models ?? []).filter {
            !$0.badge.contains("FALLBACK") && !$0.badge.contains("OFFLINE")
        }

        var source = "live"
        if let path = path, shouldQueryLiveModels(engineId: "agy", force: force, hasCachedModels: !cachedModels.isEmpty) {
            // `agy models` is spawned on explicit refresh, cold cache, or (after boot) when the cached list is older than the TTL.
            let cliOutput = await runCommand(executable: path, arguments: ["models"], timeoutSeconds: 25.0)
            let parsed = parseAGYModelsOutput(cliOutput)
            if !parsed.isEmpty {
                models = parsed
                lastLiveQuery["agy"] = Date()
            }
        }

        // Preserve previously discovered live AGY models from cache (never inject hardcoded fallback models)
        if models.isEmpty, !cachedModels.isEmpty {
            models = cachedModels
            source = "cached"
        }
        
        let active = models.first?.id
        
        return EcosystemEngineInfo(
            id: "agy",
            name: "Google Antigravity (AGY)",
            icon: "sparkles",
            binaryPath: path,
            isInstalled: isInstalled,
            isAuthenticated: isInstalled && !models.isEmpty,
            activeModel: active,
            models: models,
            details: models.isEmpty
                ? (isInstalled ? "Run `agy models` or `agy acp --login` to fetch live models" : "Antigravity CLI (`agy`) not installed")
                : (source == "live"
                    ? "Live models fetched via `agy models` (\(models.count) models)"
                    : (source == "cached"
                        ? "Cached `agy models` list (\(models.count) models)"
                        : "Built-in fallback list — `agy models` returned nothing (\(models.count) models)"))
        )
    }
    
    static let defaultAGYModels: [AIModelDefinition] = [
        AIModelDefinition(id: "gemini-4-argon-high", name: "Gemini 4 Argon (High)", provider: "agy", badge: "FLAGSHIP"),
        AIModelDefinition(id: "gemini-4-argon-medium", name: "Gemini 4 Argon (Medium)", provider: "agy", badge: "FLAGSHIP"),
        AIModelDefinition(id: "gemini-4-argon-low", name: "Gemini 4 Argon (Low)", provider: "agy", badge: "FLAGSHIP"),
        AIModelDefinition(id: "gemini-3.8-flash-high", name: "Gemini 3.8 Flash (High)", provider: "agy", badge: "HIGH REASONING"),
        AIModelDefinition(id: "gemini-3.8-flash-medium", name: "Gemini 3.8 Flash (Medium)", provider: "agy", badge: "FAST"),
        AIModelDefinition(id: "gemini-3.8-flash-low", name: "Gemini 3.8 Flash (Low)", provider: "agy", badge: "FAST"),
        AIModelDefinition(id: "claude-opus-5-5-high", name: "Claude Opus 5.5 (High)", provider: "agy", badge: "HIGH REASONING"),
        AIModelDefinition(id: "claude-opus-5-5-medium", name: "Claude Opus 5.5 (Medium)", provider: "agy", badge: "REASONING"),
        AIModelDefinition(id: "claude-opus-5-5-low", name: "Claude Opus 5.5 (Low)", provider: "agy", badge: "REASONING"),
        AIModelDefinition(id: "claude-sonnet-5-5-high", name: "Claude Sonnet 5.5 (High)", provider: "agy", badge: "HIGH REASONING"),
        AIModelDefinition(id: "claude-sonnet-5-5-medium", name: "Claude Sonnet 5.5 (Medium)", provider: "agy", badge: "PRO"),
        AIModelDefinition(id: "claude-sonnet-5-5-low", name: "Claude Sonnet 5.5 (Low)", provider: "agy", badge: "PRO"),
        AIModelDefinition(id: "gpt-oss-120b-medium", name: "GPT-OSS 120B (Medium)", provider: "agy", badge: "AGY LIVE")
    ]
    
    private func parseAGYModelsOutput(_ output: String) -> [AIModelDefinition] {
        var results: [AIModelDefinition] = []
        var seenIds = Set<String>()
        
        // Strip ANSI escape sequences
        let ansiPattern = #"\u{001B}\[[0-9;]*[a-zA-Z]"#
        let cleanOutput = output.replacingOccurrences(of: ansiPattern, with: "", options: .regularExpression)
        
        // Split by both \r and \n because `agy models` uses \r for its braille progress spinner
        // right before printing the first model line.
        let spinnerChars = CharacterSet(charactersIn: "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏")
        let rawSegments = cleanOutput.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
        
        for segment in rawSegments {
            var trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            trimmed = trimmed.trimmingCharacters(in: spinnerChars).trimmingCharacters(in: .whitespacesAndNewlines)
            
            guard !trimmed.isEmpty else { continue }
            let lowerLine = trimmed.lowercased()
            if lowerLine.contains("fetching available models") ||
               lowerLine.hasPrefix("fetching") ||
               lowerLine.hasPrefix("usage") ||
               lowerLine.hasPrefix("error") ||
               lowerLine.hasPrefix("warn") {
                continue
            }
            
            var id = ""
            var displayName = ""
            
            if trimmed.contains("\t") {
                let parts = trimmed.split(separator: "\t", maxSplits: 1).map(String.init)
                id = parts[0].trimmingCharacters(in: .whitespaces)
                displayName = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : id
            } else {
                let parts = trimmed.components(separatedBy: CharacterSet.whitespaces).filter { !$0.isEmpty }
                guard let first = parts.first else { continue }
                id = first
                displayName = parts.count > 1 ? parts.dropFirst().joined(separator: " ") : id
            }
            
            // Valid model IDs have no spaces and contain letters/hyphens
            guard !id.isEmpty,
                  !id.contains(" "),
                  id.range(of: #"^[a-zA-Z0-9._/-]+$"#, options: .regularExpression) != nil,
                  !seenIds.contains(id) else { continue }
            seenIds.insert(id)
            
            let lower = id.lowercased()
            let badge: String
            if lower.contains("argon") { badge = "FLAGSHIP" }
            else if lower.contains("high") { badge = "HIGH REASONING" }
            else if lower.contains("opus") { badge = "REASONING" }
            else if lower.contains("sonnet") || lower.contains("pro") { badge = "PRO" }
            else if lower.contains("thinking") { badge = "THINKING" }
            else if lower.contains("flash") || lower.contains("low") { badge = "FAST" }
            else { badge = "AGY LIVE" }
            
            results.append(AIModelDefinition(
                id: id,
                name: displayName.isEmpty ? AIModelCatalog.formatModelName(id) : displayName,
                provider: "agy",
                badge: badge
            ))
        }
        return results
    }
    
    // MARK: - 2. OpenCode Discovery
    
    private func discoverOpenCode(force: Bool = false) async -> EcosystemEngineInfo {
        let path = resolveBinaryFast("opencode") ?? resolveBinary("opencode")
        let isInstalled = path != nil
        
        let home = FileManager.default.homeDirectoryForCurrentUser
        let authPath = home.appendingPathComponent(".local/share/opencode/auth.json")
        let configPath = home.appendingPathComponent(".config/opencode/opencode.json")
        var isAuthenticated = false
        if let authData = try? Data(contentsOf: authPath),
           let json = try? JSONSerialization.jsonObject(with: authData) as? [String: Any],
           !json.isEmpty {
            isAuthenticated = true
        }
        if !isAuthenticated,
           let cfgData = try? Data(contentsOf: configPath),
           let cfgJson = try? JSONSerialization.jsonObject(with: cfgData) as? [String: Any],
           let providersObj = cfgJson["provider"] as? [String: Any],
           !providersObj.isEmpty {
            isAuthenticated = true
        }
        if !isAuthenticated {
            // MicroCode forwards configured BYOK keys / 9Router into OpenCode's environment
            let hasForwardedKey = !AIModelCatalog.resolveKey("openai").isEmpty
                || !AIModelCatalog.resolveKey("anthropic").isEmpty
                || !AIModelCatalog.resolveKey("gemini").isEmpty
                || !AIModelCatalog.resolveKey("deepseek").isEmpty
                || UserDefaults.standard.bool(forKey: "use9RouterForHarnesses")
            isAuthenticated = hasForwardedKey
        }
        
        var models: [AIModelDefinition] = []
        let cachedModels = (engines.first(where: { $0.id == "opencode" })?.models ?? []).filter {
            !$0.badge.contains("FALLBACK")
                && !$0.badge.contains("OFFLINE")
                && !ACPAgentSession.retiredOpenCodeModels.contains($0.id.lowercased())
        }
        var source = "live"
        if isInstalled, let path = path, shouldQueryLiveModels(engineId: "opencode", force: force, hasCachedModels: !cachedModels.isEmpty) {
            let cliOutput = await runCommand(executable: path, arguments: ["models"], timeoutSeconds: 15.0)
            let ansiPattern = #"\u{001B}\[[0-9;]*[a-zA-Z]"#
            let cleanOutput = cliOutput.replacingOccurrences(of: ansiPattern, with: "", options: .regularExpression)
            let lines = cleanOutput.components(separatedBy: CharacterSet(charactersIn: "\r\n"))
            var seen = Set<String>()
            for line in lines {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty,
                      !trimmed.contains("┌"), !trimmed.contains("└"), !trimmed.contains("│"),
                      !trimmed.lowercased().contains("error"),
                      !trimmed.lowercased().contains("usage") else { continue }
                
                let parts = trimmed.split(separator: " ").map(String.init)
                if let modelId = parts.first,
                   modelId.contains("/"),
                   !ACPAgentSession.retiredOpenCodeModels.contains(modelId.lowercased()),
                   !seen.contains(modelId) {
                    seen.insert(modelId)
                    let displayName = parts.count > 1 ? parts.dropFirst().joined(separator: " ") : AIModelCatalog.formatModelName(modelId)
                    let isFree = modelId.lowercased().contains("free")
                    let badge = isFree ? "FREE" : (isAuthenticated ? "LIVE" : "NEEDS AUTH")
                    models.append(AIModelDefinition(
                        id: modelId,
                        name: displayName,
                        provider: "opencode",
                        badge: badge
                    ))
                }
            }
        }
        
        if !models.isEmpty {
            lastLiveQuery["opencode"] = Date()
        } else if !cachedModels.isEmpty {
            models = cachedModels
            source = "cached"
        }
        
        // Sort: verified primary free model first, then other free models, then authenticated models
        models.sort { a, b in
            let aPrimary = a.id == ACPAgentSession.fallbackOpenCodeFreeModel
            let bPrimary = b.id == ACPAgentSession.fallbackOpenCodeFreeModel
            if aPrimary != bPrimary { return aPrimary }
            let aFree = a.id.lowercased().contains("free")
            let bFree = b.id.lowercased().contains("free")
            if aFree && !bFree { return true }
            if !aFree && bFree { return false }
            return a.id < b.id
        }
        
        let defaultModel = models.first?.id
        
        return EcosystemEngineInfo(
            id: "opencode",
            name: "OpenCode",
            icon: "laptopcomputer",
            binaryPath: path,
            isInstalled: isInstalled,
            isAuthenticated: isAuthenticated,
            activeModel: defaultModel,
            models: models,
            details: isInstalled
                ? (source == "live"
                    ? "Live models fetched via `opencode models` (\(models.count) models)"
                    : (source == "cached"
                        ? "Cached `opencode models` list (\(models.count) models)"
                        : "Built-in fallback model — `opencode models` returned nothing"))
                : "OpenCode CLI not installed"
        )
    }
    
    // MARK: - 3. OpenAI Codex Discovery
    
    private func discoverCodex() -> EcosystemEngineInfo {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let codexDir = home.appendingPathComponent(".codex")
        let cacheFile = codexDir.appendingPathComponent("models_cache.json")
        let configFile = codexDir.appendingPathComponent("config.toml")
        let authFile = codexDir.appendingPathComponent("auth.json")
        
        let binaryPath = resolveBinary("codex") ?? resolveBinaryFast("codex")
        let isInstalled = binaryPath != nil
        let isAuthenticated = FileManager.default.fileExists(atPath: authFile.path)
            || SubscriptionAuthManager.shared.isConnected(.chatgpt)
            || !AIModelCatalog.resolveKey("openai").isEmpty
        
        var activeModel: String? = nil
        if let configData = try? String(contentsOf: configFile, encoding: .utf8) {
            for rawLine in configData.components(separatedBy: .newlines) {
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
                // Stop at first TOML [section] so profile overrides don't overwrite the top-level default model
                if trimmed.hasPrefix("[") { break }
                if trimmed.hasPrefix("model =") || trimmed.hasPrefix("model=") {
                    let parts = trimmed.split(separator: "=", maxSplits: 1)
                    if parts.count > 1 {
                        let withoutComment = parts[1].split(separator: "#", maxSplits: 1).first.map(String.init) ?? String(parts[1])
                        let parsed = withoutComment.trimmingCharacters(in: CharacterSet(charactersIn: " \"'\t\r"))
                        if !parsed.isEmpty { activeModel = parsed }
                    }
                }
            }
        }
        
        var models: [AIModelDefinition] = []
        if let data = try? Data(contentsOf: cacheFile),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let modelList = json["models"] as? [[String: Any]] {
            for item in modelList {
                guard let slug = item["slug"] as? String else { continue }
                let vis = (item["visibility"] as? String) ?? "list"
                if vis == "hide" && slug != activeModel { continue }
                
                let displayName = (item["display_name"] as? String) ?? AIModelCatalog.formatModelName(slug)
                let lower = slug.lowercased()
                let badge: String
                if slug == activeModel {
                    badge = "ACTIVE • CODEX"
                } else if lower.contains("astra") || lower.contains("6") {
                    badge = "FLAGSHIP"
                } else if lower.contains("sol") || lower.contains("pro") {
                    badge = "HIGH PERF"
                } else if lower.contains("luna") {
                    badge = "FAST"
                } else {
                    badge = "CODEX LIVE"
                }
                
                models.append(AIModelDefinition(
                    id: slug,
                    name: displayName,
                    provider: "codex",
                    badge: badge
                ))
            }
        }
        
        if models.isEmpty {
            let subModels = SubscriptionProviderType.chatgpt.modelInfos
            if !subModels.isEmpty {
                models = subModels.map {
                    AIModelDefinition(id: $0.modelID, name: $0.name, provider: "codex", badge: $0.badge)
                }
            } else if let cached = engines.first(where: { $0.id == "codex" })?.models, !cached.isEmpty {
                models = cached
            }
        }
        
        return EcosystemEngineInfo(
            id: "codex",
            name: "OpenAI Codex",
            icon: "terminal.fill",
            binaryPath: binaryPath,
            isInstalled: isInstalled,
            isAuthenticated: isAuthenticated,
            activeModel: activeModel ?? models.first?.id,
            models: models,
            details: !models.isEmpty
                ? "Live models from ~/.codex/models_cache.json (\(models.count) models)"
                : (isInstalled ? "OpenAI Codex CLI installed" : "Codex CLI not installed")
        )
    }
    
    // MARK: - 4. Claude Code Discovery
    
    private func discoverClaude(agyModels: [AIModelDefinition] = []) async -> EcosystemEngineInfo {
        let path = resolveBinary("claude") ?? resolveBinaryFast("claude")
        let isInstalled = path != nil
        let home = FileManager.default.homeDirectoryForCurrentUser
        let settingsFile = home.appendingPathComponent(".claude/settings.json")
        
        var activeModel: String? = nil
        if let data = try? Data(contentsOf: settingsFile),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let m = json["model"] as? String, !m.isEmpty {
            activeModel = m
        }
        
        var models: [AIModelDefinition] = []
        var seen = Set<String>()
        
        // 1. Include any live Anthropic API models already fetched in AIModelCatalog (excluding AGY-exclusive slugs)
        let anthropicIsLive = AIModelCatalog.shared.status(for: "anthropic").isLive
        if anthropicIsLive, let anthropicProv = AIModelCatalog.shared.provider("anthropic") {
            for m in anthropicProv.models where m.badge != "DEFAULT" && !m.badge.contains("OFFLINE") {
                let lower = m.id.lowercased()
                guard !lower.contains("5-5"),
                      !lower.hasSuffix("-thinking"),
                      !lower.hasSuffix("-high"),
                      !lower.hasSuffix("-medium"),
                      !lower.hasSuffix("-low") else { continue }
                if !seen.contains(m.id) {
                    seen.insert(m.id)
                    models.append(AIModelDefinition(
                        id: m.id,
                        name: m.name,
                        provider: "claude_code",
                        badge: m.id == activeModel ? "ACTIVE • \(m.badge)" : m.badge
                    ))
                }
            }
        }
        // 1b. Include live Claude models fetched via Claude Code OAuth Subscription if BYOK Anthropic catalog isn't live
        if models.isEmpty {
            for m in SubscriptionProviderType.claude.modelInfos {
                let lower = m.modelID.lowercased()
                guard !lower.contains("5-5"),
                      !lower.hasSuffix("-thinking"),
                      !lower.hasSuffix("-high"),
                      !lower.hasSuffix("-medium"),
                      !lower.hasSuffix("-low") else { continue }
                if !seen.contains(m.modelID) {
                    seen.insert(m.modelID)
                    models.append(AIModelDefinition(
                        id: m.modelID,
                        name: m.name,
                        provider: "claude_code",
                        badge: m.modelID == activeModel ? "ACTIVE • \(m.badge)" : m.badge
                    ))
                }
            }
        }
        let hasLiveAnthropicModels = !models.isEmpty
        
        models.sort { a, b in
            let sa = AIModelCatalog.claudeModelSortScore(a.id)
            let sb = AIModelCatalog.claudeModelSortScore(b.id)
            if sa != sb { return sa > sb }
            return a.id.localizedStandardCompare(b.id) == .orderedDescending
        }
        
        // 3. Append standard Claude Code CLI aliases after the concrete live models
        for (alias, label, badge) in [
            ("opus", "Claude Opus (Latest Alias)", "OPUS"),
            ("sonnet", "Claude Sonnet (Latest Alias)", "SONNET"),
            ("haiku", "Claude Haiku (Latest Alias)", "HAIKU")
        ] {
            if !seen.contains(alias) {
                seen.insert(alias)
                models.append(AIModelDefinition(
                    id: alias,
                    name: label,
                    provider: "claude_code",
                    badge: alias == activeModel ? "ACTIVE • \(badge)" : badge
                ))
            }
        }
        
        if let active = activeModel, !seen.contains(active) {
            seen.insert(active)
            models.append(AIModelDefinition(
                id: active,
                name: "Claude (\(active))",
                provider: "claude_code",
                badge: "ACTIVE"
            ))
        }
        
        let isClaudeAuthed = isInstalled && (
            AIClient.hasLocalClaudeCodeOAuth()
            || SubscriptionAuthManager.shared.isConnected(.claude)
            || !AIModelCatalog.resolveKey("anthropic").isEmpty
            || !(ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"] ?? "").isEmpty
        )
        return EcosystemEngineInfo(
            id: "claude_code",
            name: "Anthropic Claude Code",
            icon: "command.square.fill",
            binaryPath: path,
            isInstalled: isInstalled,
            isAuthenticated: isClaudeAuthed,
            activeModel: activeModel ?? models.first?.id,
            models: models,
            details: isInstalled
                ? (hasLiveAnthropicModels
                    ? "Claude Code CLI with \(models.count) live models (active: '\(activeModel ?? models.first?.id ?? "default")')"
                    : "Claude Code CLI aliases (opus, sonnet, haiku) — connect over ACP for live account list")
                : "Claude Code CLI not installed"
        )
    }
    
    static let defaultClaudeCodeModels: [(String, String, String)] = [
        ("claude-opus-4-6", "Claude Opus 4.6", "FLAGSHIP"),
        ("claude-sonnet-4-6", "Claude Sonnet 4.6", "PRO"),
        ("claude-haiku-4-5", "Claude Haiku 4.5", "FAST")
    ]
    
    // MARK: - 5. Zed / ZCode Discovery
    
    private func discoverZed() -> EcosystemEngineInfo {
        let acpBinaryPath = ACPHostService.resolveAgentBinary(for: .zedEngine)
        let home = FileManager.default.homeDirectoryForCurrentUser
        let zedSettings = home.appendingPathComponent(".config/zed/settings.json")
        let isInstalled = acpBinaryPath != nil
        
        var models: [AIModelDefinition] = []
        var seen = Set<String>()
        var defaultModel: String? = nil
        
        if let rawText = try? String(contentsOf: zedSettings, encoding: .utf8) {
            let stripped = stripJSONCComments(rawText)
            if let data = stripped.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if let agent = json["agent"] as? [String: Any] {
                    if let def = agent["default_model"] as? [String: Any], let m = def["model"] as? String, !m.isEmpty {
                        defaultModel = m
                        seen.insert(m)
                        models.append(AIModelDefinition(
                            id: m,
                            name: AIModelCatalog.formatModelName(m),
                            provider: "zed",
                            badge: "ZED DEFAULT"
                        ))
                    }
                    if let inl = agent["inline_assistant_model"] as? [String: Any], let m = inl["model"] as? String, !m.isEmpty, !seen.contains(m) {
                        seen.insert(m)
                        models.append(AIModelDefinition(
                            id: m,
                            name: AIModelCatalog.formatModelName(m),
                            provider: "zed",
                            badge: "ZED INLINE"
                        ))
                    }
                }
                if let assistant = json["assistant"] as? [String: Any],
                   let def = assistant["default_model"] as? [String: Any],
                   let m = def["model"] as? String, !m.isEmpty, !seen.contains(m) {
                    if defaultModel == nil { defaultModel = m }
                    seen.insert(m)
                    models.append(AIModelDefinition(
                        id: m,
                        name: AIModelCatalog.formatModelName(m),
                        provider: "zed",
                        badge: "ZED DEFAULT"
                    ))
                }
            }
        }
        
        return EcosystemEngineInfo(
            id: "zed",
            name: "Zed / ZCode Assistant",
            icon: "chevron.left.forwardslash.chevron.right",
            binaryPath: acpBinaryPath,
            isInstalled: isInstalled,
            isAuthenticated: isInstalled,
            activeModel: defaultModel ?? models.first?.id,
            models: isInstalled ? models : [],
            details: defaultModel != nil
                ? "Zed settings imported from ~/.config/zed/settings.json (Default: \(defaultModel!))"
                : "Zed assistant settings (~/.config/zed/settings.json)"
        )
    }
    
    // MARK: - 6. Additional Major Harnesses (Gemini CLI, Cursor, Copilot, Goose, Cline, Qwen Code, Aider)
    
    private func discoverGeminiCLI() -> EcosystemEngineInfo {
        let path = resolveBinary("gemini") ?? resolveBinaryFast("gemini")
        let home = FileManager.default.homeDirectoryForCurrentUser
        let settingsFile = home.appendingPathComponent(".gemini/settings.json")
        let isInstalled = path != nil
        var activeModel: String? = nil
        if let data = try? Data(contentsOf: settingsFile),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let m = json["model"] as? String, !m.isEmpty {
                activeModel = m
            } else if let mObj = json["model"] as? [String: Any],
                      let name = mObj["name"] as? String, !name.isEmpty {
                activeModel = name
            }
        }
        var models: [AIModelDefinition] = []
        var seen = Set<String>()
        if isInstalled, AIModelCatalog.shared.status(for: "gemini").isLive,
           let geminiProv = AIModelCatalog.shared.provider("gemini") {
            for m in geminiProv.models where !m.badge.contains("OFFLINE") && !m.badge.contains("FALLBACK") {
                if seen.insert(m.id).inserted {
                    models.append(AIModelDefinition(id: m.id, name: m.name, provider: "gemini_cli", badge: m.badge))
                }
            }
        }
        // Populate from live Gemini Code Assist / Subscription models when BYOK Gemini key isn't active
        if isInstalled && models.isEmpty {
            for m in SubscriptionProviderType.gemini.modelInfos {
                let lower = m.modelID.lowercased()
                guard !lower.contains("argon") && !lower.contains("orchestrator") else { continue }
                if seen.insert(m.modelID).inserted {
                    models.append(AIModelDefinition(id: m.modelID, name: m.name, provider: "gemini_cli", badge: m.badge))
                }
            }
        }
        if isInstalled, let active = activeModel, !active.isEmpty, seen.insert(active).inserted {
            models.insert(AIModelDefinition(id: active, name: AIModelCatalog.formatModelName(active), provider: "gemini_cli", badge: "ACTIVE"), at: 0)
        }
        let isGeminiAuthed = isInstalled && (
            FileManager.default.fileExists(atPath: home.appendingPathComponent(".gemini/oauth_creds.json").path)
            || SubscriptionAuthManager.shared.isConnected(.gemini)
            || !AIModelCatalog.resolveKey("gemini").isEmpty
            || !(ProcessInfo.processInfo.environment["GEMINI_API_KEY"] ?? "").isEmpty
            || !(ProcessInfo.processInfo.environment["GOOGLE_API_KEY"] ?? "").isEmpty
        )
        return EcosystemEngineInfo(
            id: "gemini_cli",
            name: "Google Gemini CLI",
            icon: "sparkles",
            binaryPath: path,
            isInstalled: isInstalled,
            isAuthenticated: isGeminiAuthed,
            activeModel: activeModel ?? models.first?.id,
            models: models,
            details: isInstalled
                ? (models.isEmpty
                    ? "Google Gemini CLI (`@google/gemini-cli`) ready — uses live default model or ACP-reported models"
                    : "Google Gemini CLI (`@google/gemini-cli`) with \(models.count) live Gemini models")
                : "Install via `npm install -g @google/gemini-cli`"
        )
    }
    
    private func discoverCursorAgent() -> EcosystemEngineInfo {
        let path = resolveBinary("cursor-agent") ?? resolveBinaryFast("cursor-agent")
        let isInstalled = path != nil
        let models: [AIModelDefinition] = []
        return EcosystemEngineInfo(
            id: "cursor",
            name: "Cursor Agent CLI",
            icon: "cursorarrow.rays",
            binaryPath: path,
            isInstalled: isInstalled,
            isAuthenticated: isInstalled,
            activeModel: nil,
            models: models,
            details: isInstalled
                ? "Cursor Agent CLI (`cursor-agent`) ready — uses active account default or Custom ID"
                : "Cursor Agent CLI (`cursor-agent`) not installed"
        )
    }
    
    private func discoverCopilot() -> EcosystemEngineInfo {
        let path = ACPHostService.resolveAgentBinary(for: .githubCopilot)
        let isInstalled = path != nil
        let hasGH = (resolveBinaryFast("gh") ?? resolveBinary("gh")) != nil
        let home = FileManager.default.homeDirectoryForCurrentUser
        var models: [AIModelDefinition] = []
        if isInstalled {
            let liveCopilot = SubscriptionProviderType.copilot.modelInfos
            if !liveCopilot.isEmpty {
                models = liveCopilot.map {
                    AIModelDefinition(id: $0.modelID, name: $0.name, provider: "copilot", badge: $0.badge)
                }
            }
        }
        let isCopilotAuthed = isInstalled && (
            SubscriptionAuthManager.shared.isConnected(.copilot)
            || FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/github-copilot/hosts.json").path)
            || FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/github-copilot/apps.json").path)
            || FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/gh/hosts.yml").path)
            || !(ProcessInfo.processInfo.environment["COPILOT_TOKEN"] ?? "").isEmpty
        )
        return EcosystemEngineInfo(
            id: "copilot",
            name: "GitHub Copilot CLI",
            icon: "chevron.left.forwardslash.chevron.right",
            binaryPath: path,
            isInstalled: isInstalled,
            isAuthenticated: isCopilotAuthed,
            activeModel: models.first?.id,
            models: models,
            details: isInstalled
                ? "GitHub Copilot CLI (`\(path ?? "copilot")`) detected"
                : (hasGH
                    ? "GitHub CLI (`gh`) found — run `gh copilot` once in Terminal to install Copilot CLI"
                    : "Install via `npm install -g @github/copilot` or `gh copilot`")
        )
    }
    
    private func discoverGoose() -> EcosystemEngineInfo {
        let path = resolveBinary("goose") ?? resolveBinaryFast("goose")
        let isInstalled = path != nil
        let home = FileManager.default.homeDirectoryForCurrentUser
        let configURL = home.appendingPathComponent(".config/goose/config.yaml")
        var models: [AIModelDefinition] = []
        var activeModel: String? = nil
        if let content = try? String(contentsOf: configURL, encoding: .utf8) {
            for line in content.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("GOOSE_MODEL:") {
                    let val = String(trimmed.dropFirst("GOOSE_MODEL:".count)).trimmingCharacters(in: CharacterSet(charactersIn: " \"'\t\r"))
                    if !val.isEmpty {
                        activeModel = val
                        models.append(AIModelDefinition(id: val, name: AIModelCatalog.formatModelName(val), provider: "goose", badge: "ACTIVE"))
                    }
                }
            }
        }
        let isGooseAuthed = isInstalled && (
            FileManager.default.fileExists(atPath: configURL.path)
            || !AIModelCatalog.resolveKey("openai").isEmpty
            || !AIModelCatalog.resolveKey("anthropic").isEmpty
        )
        return EcosystemEngineInfo(
            id: "goose",
            name: "Block Goose (ACP)",
            icon: "bird.fill",
            binaryPath: path,
            isInstalled: isInstalled,
            isAuthenticated: isGooseAuthed,
            activeModel: activeModel,
            models: models,
            details: isInstalled
                ? "Block Goose CLI (`goose acp`) native ACP v1 agent — models reported live over ACP"
                : "Install via `brew install block-goose-cli`"
        )
    }
    
    private func discoverCline() -> EcosystemEngineInfo {
        let path = resolveBinary("cline") ?? resolveBinaryFast("cline")
        let isInstalled = path != nil
        let models: [AIModelDefinition] = []
        return EcosystemEngineInfo(
            id: "cline",
            name: "Cline CLI",
            icon: "terminal",
            binaryPath: path,
            isInstalled: isInstalled,
            isAuthenticated: isInstalled,
            activeModel: nil,
            models: models,
            details: isInstalled
                ? "Cline CLI (`cline`) autonomous coding harness — uses active account default or Custom ID"
                : "Install via `npm install -g cline`"
        )
    }
    
    private func discoverQwenCode() -> EcosystemEngineInfo {
        let path = resolveBinary("qwen") ?? resolveBinaryFast("qwen")
        let isInstalled = path != nil
        let home = FileManager.default.homeDirectoryForCurrentUser
        var models: [AIModelDefinition] = []
        var seen = Set<String>()
        var activeModel: String? = nil
        let settingsURL = home.appendingPathComponent(".qwen/settings.json")
        if let data = try? Data(contentsOf: settingsURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let m = json["model"] as? String, !m.isEmpty {
                activeModel = m
            } else if let mObj = json["model"] as? [String: Any], let name = mObj["name"] as? String, !name.isEmpty {
                activeModel = name
            }
        }
        if let active = activeModel, seen.insert(active).inserted {
            models.append(AIModelDefinition(id: active, name: AIModelCatalog.formatModelName(active), provider: "qwen", badge: "ACTIVE"))
        }
        if isInstalled, AIModelCatalog.shared.status(for: "qwen").isLive,
           let qwenProv = AIModelCatalog.shared.provider("qwen") {
            for m in qwenProv.models where !m.badge.contains("OFFLINE") && !m.badge.contains("FALLBACK") {
                if seen.insert(m.id).inserted {
                    models.append(AIModelDefinition(id: m.id, name: m.name, provider: "qwen", badge: m.badge))
                }
            }
        }
        let isQwenAuthed = isInstalled && (
            FileManager.default.fileExists(atPath: home.appendingPathComponent(".qwen/oauth_creds.json").path)
            || FileManager.default.fileExists(atPath: settingsURL.path)
            || !AIModelCatalog.resolveKey("qwen").isEmpty
            || !(ProcessInfo.processInfo.environment["DASHSCOPE_API_KEY"] ?? "").isEmpty
        )
        return EcosystemEngineInfo(
            id: "qwen",
            name: "Alibaba Qwen Code",
            icon: "cpu.fill",
            binaryPath: path,
            isInstalled: isInstalled,
            isAuthenticated: isQwenAuthed,
            activeModel: activeModel ?? models.first?.id,
            models: models,
            details: isInstalled
                ? "Qwen Code CLI (`@qwen-code/qwen-code`) detected — models reported live over ACP"
                : "Install via `npm install -g @qwen-code/qwen-code`"
        )
    }
    
    private func discoverAider() -> EcosystemEngineInfo {
        let path = resolveBinary("aider") ?? resolveBinaryFast("aider")
        let isInstalled = path != nil
        let home = FileManager.default.homeDirectoryForCurrentUser
        var models: [AIModelDefinition] = []
        var activeModel: String? = nil
        let confURL = home.appendingPathComponent(".aider.conf.yml")
        if let content = try? String(contentsOf: confURL, encoding: .utf8) {
            for line in content.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("model:") {
                    let val = String(trimmed.dropFirst("model:".count)).trimmingCharacters(in: CharacterSet(charactersIn: " \"'\t\r"))
                    if !val.isEmpty {
                        activeModel = val
                        models.append(AIModelDefinition(id: val, name: AIModelCatalog.formatModelName(val), provider: "aider", badge: "ACTIVE"))
                    }
                }
            }
        }
        let isAiderAuthed = isInstalled && (
            FileManager.default.fileExists(atPath: confURL.path)
            || !AIModelCatalog.resolveKey("openai").isEmpty
            || !AIModelCatalog.resolveKey("anthropic").isEmpty
            || !AIModelCatalog.resolveKey("deepseek").isEmpty
            || !AIModelCatalog.resolveKey("gemini").isEmpty
        )
        return EcosystemEngineInfo(
            id: "aider",
            name: "Aider Architect",
            icon: "hammer.fill",
            binaryPath: path,
            isInstalled: isInstalled,
            isAuthenticated: isAiderAuthed,
            activeModel: activeModel,
            models: models,
            details: isInstalled
                ? "Aider AI Pair Programmer (`aider`) ready — uses configured live model or Custom ID"
                : "Install via `pipx install aider-chat` or `brew install aider`"
        )
    }
    
    // MARK: - Helpers
    
    private func resolveBinary(_ name: String) -> String? {
        return ACPHostService.resolveExecutablePath(name)
    }
    
    /// Runs a model-listing CLI off the main thread: stdout and stderr are both drained (a chatty stderr can
    /// no longer block the child), the timeout holds even when grandchildren keep the pipes open, and the
    /// whole process group is SIGKILLed on timeout. Returns stdout.
    private func runCommand(executable: String, arguments: [String], timeoutSeconds: Double = 25.0) async -> String {
        let result = await ACPProcessRunner.run(
            executable: executable,
            arguments: arguments,
            environment: ACPToolEnvironment.environment(forExecutable: executable),
            timeout: timeoutSeconds
        )
        if result.timedOut {
            print("[Ecosystem] `\(URL(fileURLWithPath: executable).lastPathComponent) \(arguments.joined(separator: " "))` timed out after \(Int(timeoutSeconds)) s")
        }
        return result.stdout
    }
    
    /// Quote-aware JSONC comment stripper: strips `//` and `/* ... */` comments without corrupting URLs like `"https://..."`.
    private func stripJSONCComments(_ input: String) -> String {
        var result = ""
        result.reserveCapacity(input.count)
        let chars = Array(input)
        let count = chars.count
        var i = 0
        var inString = false
        var escaped = false
        var inLineComment = false
        var inBlockComment = false

        while i < count {
            let c = chars[i]
            if inLineComment {
                if c == "\n" {
                    inLineComment = false
                    result.append(c)
                }
                i += 1
                continue
            }
            if inBlockComment {
                if c == "*", i + 1 < count, chars[i + 1] == "/" {
                    inBlockComment = false
                    i += 2
                } else {
                    if c == "\n" { result.append(c) }
                    i += 1
                }
                continue
            }
            if inString {
                result.append(c)
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
                i += 1
                continue
            }
            if c == "\"" {
                inString = true
                result.append(c)
                i += 1
                continue
            }
            if c == "/", i + 1 < count {
                if chars[i + 1] == "/" {
                    inLineComment = true
                    i += 2
                    continue
                } else if chars[i + 1] == "*" {
                    inBlockComment = true
                    i += 2
                    continue
                }
            }
            result.append(c)
            i += 1
        }
        return result
    }
    
    private func resolveBinaryFast(_ name: String) -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let checkPaths = [
            "\(home)/.local/bin/\(name)",
            "\(home)/.opencode/bin/\(name)",
            "\(home)/.codex/plugins/.plugin-appserver/codex-cli/bin/\(name)",
            "\(home)/.codex/plugins/.plugin-appserver/codex-cli/CodexCLI.app/Contents/MacOS/\(name)",
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "\(home)/.cargo/bin/\(name)",
            "\(home)/.bun/bin/\(name)",
            "\(home)/.npm-global/bin/\(name)",
            "/usr/bin/\(name)"
        ]
        return checkPaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }
    
    private func saveCachedEngines(_ discovered: [EcosystemEngineInfo]) {
        loadedFromPersistedCache = true
        if let data = try? JSONEncoder().encode(discovered) {
            UserDefaults.standard.set(data, forKey: userDefaultsCacheKey)
        }
    }
    
    private func loadCachedEngines() {
        // 1. Load previously persisted live-discovered engines if available
        if let data = UserDefaults.standard.data(forKey: userDefaultsCacheKey),
           let cached = try? JSONDecoder().decode([EcosystemEngineInfo].self, from: data),
           !cached.isEmpty {
            loadedFromPersistedCache = true
            self.engines = cached.map { eng in
                if eng.id == "codex", let bp = eng.binaryPath, bp.contains(".plugin-appserver/codex-cli"),
                   let healed = resolveBinaryFast("codex") {
                    return EcosystemEngineInfo(
                        id: eng.id, name: eng.name, icon: eng.icon, binaryPath: healed,
                        isInstalled: eng.isInstalled, isAuthenticated: eng.isAuthenticated,
                        activeModel: eng.activeModel, models: eng.models, details: eng.details
                    )
                }
                if eng.id == "agy" {
                    let validModels = eng.models.filter {
                        let lower = $0.id.lowercased()
                        return !$0.badge.contains("FALLBACK")
                            && !$0.badge.contains("OFFLINE")
                            && !lower.contains("4-6")
                            && !lower.hasSuffix("-thinking")
                    }
                    return EcosystemEngineInfo(
                        id: eng.id, name: eng.name, icon: eng.icon, binaryPath: eng.binaryPath,
                        isInstalled: eng.isInstalled, isAuthenticated: eng.isInstalled && !validModels.isEmpty,
                        activeModel: validModels.first?.id, models: validModels, details: eng.details
                    )
                }
                if eng.id == "opencode" {
                    let validModels = eng.models.filter {
                        !$0.badge.contains("FALLBACK")
                            && !$0.badge.contains("OFFLINE")
                            && !ACPAgentSession.retiredOpenCodeModels.contains($0.id.lowercased())
                    }
                    return EcosystemEngineInfo(
                        id: eng.id, name: eng.name, icon: eng.icon, binaryPath: eng.binaryPath,
                        isInstalled: eng.isInstalled, isAuthenticated: eng.isAuthenticated,
                        activeModel: validModels.first?.id,
                        models: validModels, details: eng.details
                    )
                }
                if eng.id == "gemini_cli" {
                    return discoverGeminiCLI()
                }
                if eng.id == "copilot" {
                    return discoverCopilot()
                }
                if eng.id == "zed" {
                    return discoverZed()
                }
                let liveOnly = eng.models.filter { !$0.badge.contains("FALLBACK") && !$0.badge.contains("OFFLINE") }
                return EcosystemEngineInfo(
                    id: eng.id, name: eng.name, icon: eng.icon, binaryPath: eng.binaryPath,
                    isInstalled: eng.isInstalled, isAuthenticated: eng.isAuthenticated,
                    activeModel: liveOnly.first?.id ?? eng.activeModel, models: liveOnly, details: eng.details
                )
            }
            return
        }
        
        // 2. Otherwise synchronously read fast local disk caches (~/.codex/models_cache.json, ~/.claude/settings.json, ~/.config/zed/settings.json)
        let codex = discoverCodex()
        let zed = discoverZed()
        let agyBin = resolveBinaryFast("agy")
        let claudeBin = resolveBinaryFast("claude")
        let openCodeBin = resolveBinaryFast("opencode")
        let initialClaudeModels: [AIModelDefinition] = claudeBin != nil
            ? [
                AIModelDefinition(id: "opus", name: "Claude Opus (Latest Alias)", provider: "claude_code", badge: "OPUS"),
                AIModelDefinition(id: "sonnet", name: "Claude Sonnet (Latest Alias)", provider: "claude_code", badge: "SONNET"),
                AIModelDefinition(id: "haiku", name: "Claude Haiku (Latest Alias)", provider: "claude_code", badge: "HAIKU")
            ]
            : []
        self.engines = [
            EcosystemEngineInfo(
                id: "agy",
                name: "Google Antigravity (AGY)",
                icon: "sparkles",
                binaryPath: agyBin,
                isInstalled: agyBin != nil,
                isAuthenticated: agyBin != nil,
                activeModel: nil,
                models: [],
                details: "Fetching live models from `agy models`…"
            ),
            EcosystemEngineInfo(
                id: "claude_code",
                name: "Anthropic Claude Code",
                icon: "command.square.fill",
                binaryPath: claudeBin,
                isInstalled: claudeBin != nil,
                isAuthenticated: claudeBin != nil,
                activeModel: initialClaudeModels.first?.id,
                models: initialClaudeModels,
                details: "Reading ~/.claude/settings.json..."
            ),
            codex,
            discoverGeminiCLI(),
            EcosystemEngineInfo(
                id: "opencode",
                name: "OpenCode",
                icon: "laptopcomputer",
                binaryPath: openCodeBin,
                isInstalled: openCodeBin != nil,
                isAuthenticated: false,
                activeModel: nil,
                models: [],
                details: "Fetching live models from `opencode models`..."
            ),
            discoverCursorAgent(),
            discoverCopilot(),
            discoverGoose(),
            discoverCline(),
            discoverQwenCode(),
            discoverAider(),
            zed
        ]
    }
}
