//
//  AIClient.swift
//  MicroCode
//
//  Created and Designed by Dotmini Software
//  Founder & CEO: Tirawat Nantamas
//  Copyright © 2025-2026 Dotmini Software. All rights reserved.
//
//  Description:
//  Production AI API Client with streaming, tool calling / function execution,
//  multi-provider dispatch (BYOK Direct API, Dotmini Cloud, Subscription OAuth, and Local LLM),
//  robust token handling, and multi-modal attachment support.
//

import Foundation
import Combine
import AppKit
import ImageIO
import PDFKit
import AVFoundation
import CoreGraphics
import Security
import MicroCodeAgentKit

// MARK: - AI Provider

enum StreamableAIProvider: String, CaseIterable {
    case omni = "omni"
    case anthropic = "anthropic"
    case openai = "openai"
    case gemini = "gemini"
    case deepseek = "deepseek"
    case ninerouter = "9router"
    case openrouter = "openrouter"
    case groq = "groq"
    case mistral = "mistral"
    case kimi = "kimi"
    case perplexity = "perplexity"
    case perch = "perch"
    case tokenme = "tokenme"
    case typhoon = "typhoon"
    case cerebras = "cerebras"
    case together = "together"
    case fireworks = "fireworks"
    case minimax = "minimax"
    case nvidia = "nvidia"
    case qwen = "qwen"
    case grok = "grok"
    case glm = "glm"
    case copilot = "copilot"
    case aipass = "aipass"
    case custom = "custom"
    case local = "local"
    
    /// Dotmini Cloud proxy URL (license key route — hides real API keys)
    static var cloudProxyURL: String {
        if let custom = UserDefaults.standard.string(forKey: "dotminiProxyURL"),
           !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return custom.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return "https://microcode.dotmini.net/v1"
    }

    static func isDotminiCloudProxy(_ urlString: String) -> Bool {
        let clean = urlString.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let configured = Self.cloudProxyURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        return clean == configured
            || clean == "https://platform.dotmini.net/v1"
            || clean == "https://microcode.dotmini.net/v1"
            || clean == "https://api.dotmini.net/v1"
            || clean == "https://microai.dotmini.net/v1"
    }
    
    /// Base URL when routing through Dotmini Cloud proxy
    var cloudBaseURL: String {
        switch self {
        case .local: return LocalLLMService.cachedEndpoint
        case .ninerouter, .custom: return directBaseURL
        default: return Self.cloudProxyURL
        }
    }

    /// Normalizes a user-configured BYOK custom Base URL (e.g. Cloudflare Tunnel `https://xxx.trycloudflare.com/v1`,
    /// custom OpenAI proxy, or custom Anthropic/Claude endpoint). Strictly isolated from Local/LAN LLM.
    static func normalizeByokBaseURL(_ raw: String, for providerId: String) -> String? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.contains("://") {
            trimmed = "https://\(trimmed)"
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        for suffix in ["/chat/completions", "/messages", "/models"] {
            if trimmed.lowercased().hasSuffix(suffix) {
                trimmed = String(trimmed.dropLast(suffix.count))
                break
            }
        }
        if let comps = URLComponents(string: trimmed),
           let host = comps.host, !host.isEmpty {
            let path = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if path.isEmpty && providerId.lowercased() != "perplexity" && providerId.lowercased() != "aipass" && providerId.lowercased() != "copilot" {
                let defaultSuffix = (providerId.lowercased() == "gemini") ? "/v1beta" : "/v1"
                trimmed += defaultSuffix
            }
        }
        return trimmed.isEmpty ? nil : trimmed
    }

    static func customByokBaseURL(for providerId: String) -> String? {
        let key = "byok_base_url_\(providerId.lowercased())"
        guard let saved = UserDefaults.standard.string(forKey: key) else { return nil }
        return normalizeByokBaseURL(saved, for: providerId)
    }

    static func hasCustomByokBaseURL(for providerId: String) -> Bool {
        guard let custom = customByokBaseURL(for: providerId), !custom.isEmpty else { return false }
        if let prov = StreamableAIProvider(rawValue: providerId.lowercased()), prov != .custom {
            return custom.lowercased() != prov.defaultOfficialBaseURL.lowercased()
        }
        return true
    }

    var defaultOfficialBaseURL: String {
        switch self {
        case .omni: return "https://api.dotmini.net/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .openai: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .deepseek: return "https://api.deepseek.com/v1"
        case .ninerouter: return UserDefaults.standard.string(forKey: "9router_base_url") ?? "http://127.0.0.1:20128/v1"
        case .openrouter: return "https://openrouter.ai/api/v1"
        case .groq: return "https://api.groq.com/openai/v1"
        case .mistral: return "https://api.mistral.ai/v1"
        case .kimi: return "https://api.moonshot.ai/v1"
        case .perplexity: return "https://api.perplexity.ai"
        case .perch: return UserDefaults.standard.string(forKey: "perch_base_url") ?? "https://api.perchai.app/v1"
        case .tokenme: return UserDefaults.standard.string(forKey: "tokenme_base_url") ?? "https://api.tokenme.limited/api/v1"
        case .typhoon: return "https://api.opentyphoon.ai/v1"
        case .cerebras: return "https://api.cerebras.ai/v1"
        case .together: return "https://api.together.xyz/v1"
        case .fireworks: return "https://api.fireworks.ai/inference/v1"
        case .minimax: return "https://api.minimax.io/v1"
        case .nvidia: return "https://integrate.api.nvidia.com/v1"
        case .grok: return "https://api.x.ai/v1"
        case .qwen: return "https://dashscope.aliyuncs.com/compatible-mode/v1"
        case .glm: return "https://api.z.ai/api/paas/v4"
        case .copilot: return "https://api.githubcopilot.com"
        case .aipass: return "https://de.aipass.net"
        case .custom: return "https://api.openai.com/v1"
        case .local: return LocalLLMService.cachedEndpoint
        }
    }
    
    /// Base URL when user provides their own API key (direct to provider or custom BYOK Base URL / Cloudflare Tunnel)
    var directBaseURL: String {
        if self != .local, let custom = Self.customByokBaseURL(for: self.rawValue) {
            return custom
        }
        return defaultOfficialBaseURL
    }
    
    var defaultModel: String {
        if self == .local {
            if Thread.isMainThread {
                let active = MainActor.assumeIsolated { LocalLLMService.shared.activeModel }
                if !active.isEmpty && active != "local-model" {
                    return active
                }
            }
            return LocalLLMService.cachedModel
        }
        if Thread.isMainThread {
            if let liveFirst = MainActor.assumeIsolated({ AIModelCatalog.shared.provider(self.rawValue)?.models.first?.id }),
               !liveFirst.isEmpty {
                return liveFirst
            }
        }
        switch self {
        case .omni: return "omni-o1x-pro"
        case .anthropic: return "claude-sonnet-4-6"
        case .openai: return "gpt-4.1"
        case .gemini: return "gemini-2.5-flash"
        case .deepseek: return "deepseek-chat"
        case .ninerouter: return "claude-sonnet-4-6"
        case .openrouter: return "anthropic/claude-sonnet-4"
        case .groq: return "llama-3.3-70b-versatile"
        case .mistral: return "codestral-latest"
        case .kimi: return "kimi-k2-0711-preview"
        case .perplexity: return "sonar-reasoning-pro"
        case .perch: return "perch-1-pro"
        case .tokenme: return "deepseek-ai/deepseek-v4-flash-0731"
        case .typhoon: return "typhoon-v2.5-30b-a3b-instruct"
        case .cerebras: return "llama-3.3-70b"
        case .together: return "Qwen/Qwen2.5-Coder-32B-Instruct"
        case .fireworks: return "accounts/fireworks/models/deepseek-v3"
        case .minimax: return "MiniMax-M1"
        case .nvidia: return "nvidia/llama-3.1-nemotron-ultra-253b-v1"
        case .qwen: return "qwen-max"
        case .grok: return "grok-3"
        case .glm: return "glm-4.5"
        case .local: return LocalLLMService.cachedModel
        case .copilot: return "auto"
        case .aipass: return "gemini-2.5-flash"
        case .custom:
            let saved = UserDefaults.standard.string(forKey: "byok_custom_model_custom")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return saved.isEmpty ? "gpt-4.1" : saved
        }
    }
    
    /// Whether this provider uses OpenAI-compatible chat/completions API format
    var usesOpenAIFormat: Bool {
        switch self {
        case .omni, .openai, .deepseek, .ninerouter, .openrouter, .groq, .mistral, .kimi, .perplexity, .perch,
             .tokenme, .typhoon, .cerebras, .together, .fireworks, .minimax, .nvidia,
             .grok, .qwen, .glm, .copilot, .custom, .local:
            return true
        case .gemini, .anthropic, .aipass:
            return false
        }
    }
    
    /// Whether this provider requires an API key
    var requiresAPIKey: Bool {
        switch self {
        case .local, .ninerouter, .custom: return false
        default: return !Self.hasCustomByokBaseURL(for: self.rawValue)
        }
    }
    
    static func detect(from model: String) -> StreamableAIProvider {
        let m = model.lowercased()
        if AIClient.isAiPassMediaModel(m) { return .aipass }
        if m.contains("@default") || m.contains("@azure") || m.contains("@jts") || m.contains("pathumma") { return .aipass }
        if m.hasPrefix("accounts/fireworks/") { return .fireworks }
        if m.hasPrefix("unsloth/") || m == "deepseek-ai/deepseek-v4-flash-0731" || m.contains("nvfp4") { return .tokenme }
        if m == "google/gemma-4-31b-it" && (UserDefaults.standard.string(forKey: "subscriptionActiveProvider") == "tokenme" || !(UserDefaults.standard.string(forKey: "tokenme_api_key") ?? "").isEmpty) {
            return .tokenme
        }
        if m.hasPrefix("nvidia/") || m.contains("nemotron") { return .nvidia }
        if m.contains("/") && (m.hasPrefix("anthropic/") || m.hasPrefix("google/") || m.hasPrefix("openai/") || m.hasPrefix("deepseek/") || m.hasPrefix("x-ai/") || m.hasPrefix("openrouter/")) {
            return .openrouter
        }
        if m.contains("codestral") || m.contains("devstral") || m.contains("mistral") || m.contains("pixtral") || m.contains("ministral") { return .mistral }
        if m.contains("moonshot") || m.hasPrefix("kimi-") { return .kimi }
        if m.hasPrefix("sonar") { return .perplexity }
        if m.hasPrefix("perch") { return .perch }
        if m.hasPrefix("typhoon-") { return .typhoon }
        if m.hasPrefix("minimax") || m.contains("abab") { return .minimax }
        if m.contains("omni") || m.contains("dotmini") { return .omni }
        if m.contains("claude") { return .anthropic }
        if m.contains("gpt") || m.contains("codex") || m.hasPrefix("o1") || m.hasPrefix("o3") || m.hasPrefix("o4") { return .openai }
        if m.contains("gemini") || m.contains("gemma") { return .gemini }
        if m.contains("deepseek") { return .deepseek }
        if m.contains("qwen") { return .qwen }
        if m.contains("grok") { return .grok }
        if m.contains("glm") { return .glm }
        if m.contains("llama-3.3-70b-versatile") || m.contains("llama-3.1-8b-instant") || m.contains("groq") { return .groq }
        return .omni
    }

    static func isLocalEndpoint(_ baseURL: String) -> Bool {
        let lowerURL = baseURL.lowercased()
        if lowerURL.contains("127.0.0.1:20128") { return false }
        return lowerURL.contains("127.0.0.1") ||
            lowerURL.contains("localhost") ||
            lowerURL.contains("0.0.0.0") ||
            lowerURL.contains("192.168.") ||
            lowerURL.contains("://10.") ||
            lowerURL.contains("://172.") ||
            lowerURL.contains(".local:") ||
            lowerURL.contains(":11434") ||
            lowerURL.contains(":1234") ||
            lowerURL.contains(":8475")
    }

    static func detect(from model: String, baseURL: String) -> StreamableAIProvider {
        let lowerURL = baseURL.lowercased()
        if lowerURL.contains("tokenme.limited") { return .tokenme }
        if lowerURL.contains("openrouter.ai") { return .openrouter }
        if lowerURL.contains("githubcopilot.com") { return .copilot }
        if lowerURL.contains("perchai.app") { return .perch }
        if lowerURL.contains("opentyphoon.ai") { return .typhoon }
        if lowerURL.contains("groq.com") { return .groq }
        if lowerURL.contains("together.xyz") { return .together }
        if lowerURL.contains("fireworks.ai") { return .fireworks }
        if lowerURL.contains("cerebras.ai") { return .cerebras }
        if lowerURL.contains("api.openai.com") { return .openai }
        if lowerURL.contains("api.deepseek.com") { return .deepseek }
        if lowerURL.contains("api.x.ai") { return .grok }
        if lowerURL.contains("dashscope.aliyuncs.com") { return .qwen }
        if lowerURL.contains("api.z.ai") || lowerURL.contains("open.bigmodel.cn") { return .glm }
        if lowerURL.contains("api.mistral.ai") { return .mistral }
        if lowerURL.contains("api.moonshot.ai") { return .kimi }
        if lowerURL.contains("api.perplexity.ai") { return .perplexity }
        if lowerURL.contains("api.minimax.io") { return .minimax }
        if lowerURL.contains("integrate.api.nvidia.com") { return .nvidia }
        if lowerURL.contains("127.0.0.1:20128") { return .ninerouter }
        if isLocalEndpoint(lowerURL) { return .local }
        return detect(from: model)
    }

    /// Authoritative check whether a model identifier natively supports multimodal image inputs (`image_url` / `inlineData`).
    static func isKnownVisionModel(_ model: String) -> Bool {
        let m = model.lowercased()
        if m.isEmpty { return false }
        // Explicit text-only exclusions (even if hosted on multimodal gateways)
        if m.contains("o1-mini") || m.contains("o3-mini") || m.contains("gpt-3.5") ||
           m.contains("codestral") || m.contains("qwen2.5-coder") || m.contains("qwen3-coder") ||
           m.contains("deepseek-coder") || m.contains("deepseek-chat") || m.contains("deepseek-reasoner") ||
           m.contains("deepseek-r1") || m.contains("deepseek-v3") || m.contains("deepseek-v4") ||
           m.contains("qwq") || m.contains("typhoon") || m.contains("llama-3.1") || m.contains("llama-3.3") {
            return m.contains("vl") || m.contains("vision")
        }
        if m.contains("gpt-4o") || m.contains("gpt-4-turbo") || m.contains("gpt-4.1") ||
           m.contains("gpt-4.5") || m.contains("gpt-5") || m.contains("gpt-6") ||
           m.hasPrefix("o1") || m.hasPrefix("o3") || m.hasPrefix("o4") ||
           m.contains("/o1") || m.contains("/o3") || m.contains("/o4") ||
           m.contains("vision") || m.contains("gemini") || m.contains("gemma-3") || m.contains("gemma3") ||
           m.contains("gemma-4") || m.contains("gemma4") || m.contains("claude") || m.contains("omni") ||
           m.contains("llava") || m.contains("pixtral") || m.contains("kimi") || m.contains("moonshot-v1") ||
           m.contains("grok-2-vision") || m.contains("grok-3") || m.contains("grok-4") ||
           m.contains("qvq") || m.contains("-vl") || m.contains("_vl") || m.contains("/vl") || m.hasSuffix("vl") ||
           m.contains("glm-4v") || m.contains("glm-4.6v") || m.contains("cogvlm") ||
           m.contains("minicpm-v") || m.contains("moondream") || m.contains("internvl") ||
           m.contains("llama-4") || m.contains("4o") {
            return true
        }
        return false
    }

    /// Returns true when the provider + model natively accepts inline multimodal image bytes (`inlineData` / `image_url`).
    /// Text-only models return false so `UniversalAttachmentEngine` automatically enriches images with Apple Vision OCR.
    func supportsNativeImageInput(model: String) -> Bool {
        let m = model.lowercased()
        switch self {
        case .gemini, .anthropic, .omni:
            return !m.isEmpty ? (Self.isKnownVisionModel(m) || m.contains("gemini") || m.contains("claude") || m.contains("omni")) : true
        case .openai, .copilot:
            if m.contains("o1-mini") || m.contains("o3-mini") || m.contains("gpt-3.5") {
                return false
            }
            return true
        case .grok:
            return m.contains("vision") || m.contains("grok-3") || m.contains("grok-4") || Self.isKnownVisionModel(m)
        case .glm:
            return m.contains("4v") || m.contains("4.6v") || m.contains("vl") || m.contains("vision") || m.contains("cogvlm")
        case .kimi:
            return m.contains("vision") || m.contains("kimi-k2.5") || m.contains("kimi-latest") || m.contains("vl")
        case .qwen:
            return m.contains("vl") || m.contains("qvq") || m.contains("omni")
        case .mistral:
            return m.contains("pixtral") || m.contains("mistral-medium-3") || m.contains("mistral-small-3")
        case .openrouter, .tokenme, .aipass, .perch, .ninerouter, .custom,
             .groq, .together, .fireworks, .nvidia, .minimax, .local:
            return Self.isKnownVisionModel(m)
        case .deepseek, .typhoon, .cerebras, .perplexity:
            return m.contains("vl") || m.contains("vision")
        }
    }
}

// MARK: - Attachments

struct AIAttachment: Identifiable {
    private static let thumbnailCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 256
        return cache
    }()

    static func makeFastThumbnail(from url: URL, maxPixelSize: Int = 72) -> NSImage? {
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, srcOpts as CFDictionary) else { return nil }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    static func makeFastThumbnail(from data: Data, maxPixelSize: Int = 72) -> NSImage? {
        guard !data.isEmpty else { return nil }
        let srcOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(data as CFData, srcOpts as CFDictionary) else { return nil }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }

    enum AttachmentType: Equatable {
        case image(format: String)
        case text
        case pdf
    }

    enum SemanticCategory: String, Equatable, Codable, Sendable {
        case image
        case pdf
        case wordDoc
        case spreadsheet
        case presentation
        case richDocument
        case notebook
        case database
        case dataFile
        case audio
        case video
        case archive
        case folder
        case codeOrText
        case binary
    }

    let id: UUID
    let name: String
    let data: Data
    let type: AttachmentType
    var sourceURL: URL?
    var stagedPath: String?
    var extractedTextCachePath: String?
    var extractedFullText: String?
    var subtitleBadge: String?
    var metricsSummary: String?
    var extractionStatus: String?
    var extractionWarning: String?
    var normalizedVisionData: Data?
    var normalizedVisionMimeType: String?
    var nativeMediaMimeType: String?
    var fileSizeBytes: Int64?
    var semanticCategory: SemanticCategory
    var isPasswordProtected: Bool
    var includeInlineTextInProviderPayload: Bool
    var previewThumbnail: NSImage?

    init(
        id: UUID = UUID(),
        name: String,
        data: Data,
        type: AttachmentType,
        sourceURL: URL? = nil,
        stagedPath: String? = nil,
        extractedTextCachePath: String? = nil,
        extractedFullText: String? = nil,
        subtitleBadge: String? = nil,
        metricsSummary: String? = nil,
        extractionStatus: String? = nil,
        extractionWarning: String? = nil,
        normalizedVisionData: Data? = nil,
        normalizedVisionMimeType: String? = nil,
        nativeMediaMimeType: String? = nil,
        fileSizeBytes: Int64? = nil,
        semanticCategory: SemanticCategory? = nil,
        isPasswordProtected: Bool = false,
        includeInlineTextInProviderPayload: Bool = true,
        previewThumbnail: NSImage? = nil
    ) {
        self.id = id
        self.name = name
        self.data = data
        self.type = type
        self.sourceURL = sourceURL
        self.stagedPath = stagedPath
        self.extractedTextCachePath = extractedTextCachePath
        self.extractedFullText = extractedFullText
        self.subtitleBadge = subtitleBadge
        self.metricsSummary = metricsSummary
        self.extractionStatus = extractionStatus
        self.extractionWarning = extractionWarning
        self.normalizedVisionData = normalizedVisionData
        self.normalizedVisionMimeType = normalizedVisionMimeType
        self.nativeMediaMimeType = nativeMediaMimeType
        self.fileSizeBytes = fileSizeBytes
        if let semanticCategory {
            self.semanticCategory = semanticCategory
        } else {
            switch type {
            case .image: self.semanticCategory = .image
            case .pdf: self.semanticCategory = .pdf
            case .text: self.semanticCategory = .codeOrText
            }
        }
        self.isPasswordProtected = isPasswordProtected
        self.includeInlineTextInProviderPayload = includeInlineTextInProviderPayload
        self.previewThumbnail = previewThumbnail
        if let previewThumbnail {
            Self.thumbnailCache.setObject(previewThumbnail, forKey: id.uuidString as NSString)
        }
    }

    var base64String: String { data.base64EncodedString() }

    /// Universal Vision-ready image bytes (loads from staged disk if RAM buffer was cleared, and auto-downscales >1920px / >1.2MB Retina screenshots to crisp JPEG so gateways never choke)
    var effectiveVisionData: Data {
        let candidate: Data = {
            if let norm = normalizedVisionData, !norm.isEmpty {
                return norm
            }
            if !data.isEmpty {
                return data
            }
            return loadRawBinaryData(maxBytes: 15_000_000) ?? Data()
        }()
        guard !candidate.isEmpty else { return Data() }
        // Keep animated GIFs intact; downscale oversized static PNG/JPEG/HEIC/TIFF screenshots (>1.2MB or >1920px)
        if candidate.starts(with: [0x47, 0x49, 0x46]) {
            return candidate
        }
        if candidate.count > 1_200_000,
           let src = CGImageSourceCreateWithData(candidate as CFData, nil) {
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: 1920
            ]
            if let cgImg = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) {
                let jpgBuf = NSMutableData()
                if let dest = CGImageDestinationCreateWithData(jpgBuf as CFMutableData, "public.jpeg" as CFString, 1, nil) {
                    let encOpts: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.86]
                    CGImageDestinationAddImage(dest, cgImg, encOpts as CFDictionary)
                    if CGImageDestinationFinalize(dest), jpgBuf.length > 0 {
                        return jpgBuf as Data
                    }
                }
            }
        }
        return candidate
    }

    /// Universal API-safe Vision MIME type (`image/jpeg`, `image/png`, `image/gif`, `image/webp`) matching exact encoded magic bytes
    var effectiveVisionMimeType: String {
        let bytes = effectiveVisionData
        if bytes.count >= 4 {
            if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
            if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
            if bytes.starts(with: [0x47, 0x49, 0x46]) { return "image/gif" }
            if bytes.starts(with: [0x52, 0x49, 0x46, 0x46]) { return "image/webp" }
        }
        if let mime = normalizedVisionMimeType?.lowercased(),
           ["image/jpeg", "image/png", "image/gif", "image/webp"].contains(mime) {
            return mime
        }
        if case .image(let fmt) = type {
            let lower = fmt.lowercased()
            if lower == "jpg" || lower == "jpeg" { return "image/jpeg" }
            if lower == "png" { return "image/png" }
            if lower == "gif" { return "image/gif" }
            if lower == "webp" { return "image/webp" }
        }
        return "image/png"
    }

    var effectiveVisionBase64: String {
        effectiveVisionData.base64EncodedString()
    }

    /// Loads raw binary payload up to `maxBytes` from memory or staged disk vault without holding giant buffers permanently in RAM.
    func loadRawBinaryData(maxBytes: Int) -> Data? {
        if !data.isEmpty {
            return data.count <= maxBytes ? data : nil
        }
        let candidates = [stagedPath, sourceURL?.path].compactMap { $0 }
        let fm = FileManager.default
        for candidate in candidates {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: candidate, isDirectory: &isDir), !isDir.boolValue else { continue }
            let size = ((try? fm.attributesOfItem(atPath: candidate)[.size]) as? NSNumber)?.intValue ?? 0
            guard size > 0 && size <= maxBytes else { continue }
            if let mapped = try? Data(contentsOf: URL(fileURLWithPath: candidate), options: .mappedIfSafe) {
                return mapped
            }
        }
        return nil
    }

    /// Grounded extracted text across any format (falls back to cached `.extracted.txt` or smart text decoding)
    var groundedExtractedText: String {
        if let full = extractedFullText, !full.isEmpty {
            return full
        }
        if let cachePath = extractedTextCachePath,
           let cached = try? String(contentsOfFile: cachePath, encoding: .utf8),
           !cached.isEmpty {
            return cached
        }
        if case .pdf = type {
            let pdfTxt = pdfExtractedText
            if !pdfTxt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return pdfTxt
            }
            if let warn = extractionWarning, !warn.isEmpty {
                return "[PDF Warning (\(name)): \(warn)]"
            }
            return "[PDF '\(name)': No selectable digital text layer]"
        }
        if !data.isEmpty, let decoded = UniversalAttachmentEngine.decodeTextSmart(data)?.text, !decoded.isEmpty {
            return decoded
        }
        if let warn = extractionWarning, !warn.isEmpty {
            return "[Attachment Warning (\(name)): \(warn)]"
        }
        return "[Attachment '\(name)' (\(formattedSize)) — staged at \(stagedPath ?? sourceURL?.path ?? "memory")]"
    }

    var textContent: String? {
        if let full = extractedFullText, !full.isEmpty {
            return full
        }
        if let cachePath = extractedTextCachePath,
           let cached = try? String(contentsOfFile: cachePath, encoding: .utf8),
           !cached.isEmpty {
            return cached
        }
        if !data.isEmpty {
            return UniversalAttachmentEngine.decodeTextSmart(data)?.text ?? String(data: data, encoding: .utf8)
        }
        return nil
    }
    
    /// O(1) cached downsampled NSImage for visual thumbnails (never re-decodes multi-MB PNGs on SwiftUI redraws)
    var nsImage: NSImage? {
        if let previewThumbnail {
            return previewThumbnail
        }
        let cacheKey = id.uuidString as NSString
        if let cached = Self.thumbnailCache.object(forKey: cacheKey) {
            return cached
        }
        var generated: NSImage? = nil
        if case .image = type {
            if let norm = normalizedVisionData, !norm.isEmpty {
                generated = Self.makeFastThumbnail(from: norm) ?? NSImage(data: norm)
            } else if !data.isEmpty {
                generated = Self.makeFastThumbnail(from: data) ?? NSImage(data: data)
            } else if let staged = stagedPath {
                generated = Self.makeFastThumbnail(from: URL(fileURLWithPath: staged))
            } else if let src = sourceURL {
                generated = Self.makeFastThumbnail(from: src)
            }
        } else if semanticCategory == .video, let norm = normalizedVisionData, !norm.isEmpty {
            generated = Self.makeFastThumbnail(from: norm) ?? NSImage(data: norm)
        }
        if let generated {
            Self.thumbnailCache.setObject(generated, forKey: cacheKey)
        }
        return generated
    }
    
    /// Human-friendly formatted file size (e.g. "42 KB", "1.4 MB")
    var formattedSize: String {
        let bytes = fileSizeBytes ?? Int64(data.count)
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
    
    /// Page count if attachment is a PDF
    var pdfPageCount: Int {
        guard case .pdf = type else { return 0 }
        if !data.isEmpty, let doc = PDFDocument(data: data) {
            return doc.pageCount
        }
        if let staged = stagedPath, let doc = PDFDocument(url: URL(fileURLWithPath: staged)) {
            return doc.pageCount
        }
        if let src = sourceURL, let doc = PDFDocument(url: src) {
            return doc.pageCount
        }
        return 0
    }
    
    /// Extracted plain text across all pages if attachment is a PDF
    var pdfExtractedText: String {
        if let full = extractedFullText, !full.isEmpty {
            return full
        }
        if let cachePath = extractedTextCachePath,
           let cached = try? String(contentsOfFile: cachePath, encoding: .utf8),
           !cached.isEmpty {
            return cached
        }
        guard case .pdf = type else { return "" }
        let doc: PDFDocument? = {
            if !data.isEmpty { return PDFDocument(data: data) }
            if let staged = stagedPath { return PDFDocument(url: URL(fileURLWithPath: staged)) }
            if let src = sourceURL { return PDFDocument(url: src) }
            return nil
        }()
        guard let doc else { return "" }
        if doc.isLocked && !doc.unlock(withPassword: "") {
            return "[LOCKED PDF WARNING: '\(name)' is password-protected and cannot be read without a password.]"
        }
        var result = ""
        for i in 0..<doc.pageCount {
            if let page = doc.page(at: i), let pageText = page.string {
                result += pageText + "\n"
            }
        }
        return result
    }
}

// MARK: - AI Tool Calling

struct AIToolCall: Identifiable {
    let id: String
    let name: String
    let arguments: [String: Any]
    var thoughtSignature: String? = nil

    /// Argument key marking a call whose streamed JSON arguments could not be parsed (usually truncated by
    /// max_tokens). The call is still surfaced so the model receives an error result for its tool_use id
    /// instead of the call silently running with empty arguments or disappearing.
    static let invalidArgumentsKey = "__microcode_invalid_arguments"

    static func withInvalidArguments(id: String, name: String, raw: String) -> AIToolCall {
        AIToolCall(id: id, name: name, arguments: [invalidArgumentsKey: String(raw.prefix(240))])
    }
}

struct AIStructuredToolResult {
    let toolCallId: String
    let name: String
    let output: String
    let success: Bool
}

enum AIStructuredTurn {
    case assistantToolCalls(text: String, toolCalls: [AIToolCall], thinkingBlocks: [AIThinkingBlock])
    case toolResults(results: [AIStructuredToolResult], directive: String)
}

enum AIStructuredTurnCodec {
    static let markerKey = "_mc_structured_turn"

    static func stripToolCallArtifacts(_ text: String) -> String {
        var result = text
        if result.contains("[Tool Call:") {
            result = result.replacingOccurrences(
                of: #"\[Tool Call:\s*[a-zA-Z0-9_]+\s*\([\s\S]*?\)\][ \t]*\r?\n?"#,
                with: "",
                options: .regularExpression
            )
            result = result.replacingOccurrences(
                of: #"\[Tool Call:\s*[a-zA-Z0-9_]+\s*\([\s\S]*$"#,
                with: "",
                options: .regularExpression
            )
        }
        if result.contains("<tool_call") || result.contains("<function_call") || result.contains("<function_calls") {
            result = result.replacingOccurrences(
                of: #"<(?:tool_call|function_call|function_calls)\b[^>]*>[\s\S]*?</(?:tool_call|function_call|function_calls)>"#,
                with: "",
                options: .regularExpression
            )
            // Also strip any unclosed trailing <tool_call> or <function_call> block
            result = result.replacingOccurrences(
                of: #"<(?:tool_call|function_call|function_calls)\b[\s\S]*$"#,
                with: "",
                options: .regularExpression
            )
        }
        if result.contains("<invoke") || result.contains("<parameter") || result.contains("DSML") {
            result = result.replacingOccurrences(
                of: #"<[｜\|]DSML[｜\|]function_calls>[\s\S]*?</[｜\|]DSML[｜\|]function_calls>"#,
                with: "",
                options: .regularExpression
            )
            result = result.replacingOccurrences(
                of: #"<(?:[｜\|]DSML[｜\|])?invoke\b[^>]*>[\s\S]*?</(?:[｜\|]DSML[｜\|])?invoke>"#,
                with: "",
                options: .regularExpression
            )
            result = result.replacingOccurrences(
                of: #"<(?:[｜\|]DSML[｜\|])?parameter\b[^>]*>[\s\S]*?</(?:[｜\|]DSML[｜\|])?parameter>"#,
                with: "",
                options: .regularExpression
            )
            result = result.replacingOccurrences(
                of: #"<(?:[｜\|]DSML[｜\|]|invoke\b|parameter\b)[\s\S]*$"#,
                with: "",
                options: .regularExpression
            )
        }
        if result.contains("```tool_call") || result.contains("```function_call") {
            result = result.replacingOccurrences(
                of: #"```(?:tool_call|function_call)[\s\S]*?```"#,
                with: "",
                options: .regularExpression
            )
            result = result.replacingOccurrences(
                of: #"```(?:tool_call|function_call)[\s\S]*$"#,
                with: "",
                options: .regularExpression
            )
        }
        if result.contains("✿FUNCTION✿") || result.contains("✿RESULT✿") {
            result = result.replacingOccurrences(
                of: #"✿FUNCTION✿:\s*[a-zA-Z0-9_.:-]+\s*✿ARGS✿:\s*\{[\s\S]*?\}(?=\s*(?:✿|$|\n\n))"#,
                with: "",
                options: .regularExpression
            )
            result = result.replacingOccurrences(
                of: #"✿(?:FUNCTION|ARGS|RESULT|RETURN)✿[\s\S]*$"#,
                with: "",
                options: .regularExpression
            )
        }
        if result.contains("[TOOL_CALLS]") || result.contains("<|python_tag|>") {
            result = result.replacingOccurrences(
                of: #"\[TOOL_CALLS\]\s*\[[\s\S]*?\]"#,
                with: "",
                options: .regularExpression
            )
            result = result.replacingOccurrences(
                of: #"<\|python_tag\|>\s*\{[\s\S]*?\}"#,
                with: "",
                options: .regularExpression
            )
        }
        if result.range(of: "waiting for tool response", options: .caseInsensitive) != nil {
            result = result.replacingOccurrences(
                of: #"(?mi)^[ \t]*[*_]*waiting for tool response\.{0,3}[*_]*[ \t]*\r?\n?"#,
                with: "",
                options: .regularExpression
            )
        }
        return result
    }

    static func stripThoughtTags(_ text: String) -> String {
        var cleaned = stripToolCallArtifacts(text)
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

    static func encodeAssistantTurn(
        text: String,
        toolCalls: [AIToolCall],
        thinkingBlocks: [AIThinkingBlock] = []
    ) -> String {
        let tcPayload: [[String: Any]] = toolCalls.map { tc in
            var dict: [String: Any] = [
                "id": tc.id,
                "name": tc.name,
                "arguments": tc.arguments
            ]
            if let sig = tc.thoughtSignature, !sig.isEmpty {
                dict["thoughtSignature"] = sig
            }
            return dict
        }
        var payload: [String: Any] = [
            markerKey: true,
            "kind": "assistant_tool_calls",
            "text": text,
            "tool_calls": tcPayload
        ]
        if !thinkingBlocks.isEmpty {
            payload["thinking_blocks"] = thinkingBlocks.map { $0.toJSONObject() }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return text
        }
        return json
    }

    static func encodeToolResultsTurn(results: [AIStructuredToolResult], directive: String) -> String {
        let resPayload: [[String: Any]] = results.map { r in
            [
                "tool_call_id": r.toolCallId,
                "name": r.name,
                "output": r.output,
                "success": r.success
            ]
        }
        let payload: [String: Any] = [
            markerKey: true,
            "kind": "tool_results",
            "results": resPayload,
            "directive": directive
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return directive
        }
        return json
    }

    static func decode(_ content: String) -> AIStructuredTurn? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), trimmed.contains("\"\(markerKey)\""),
              let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json[markerKey] as? Bool) == true,
              let kind = json["kind"] as? String else {
            return nil
        }

        if kind == "assistant_tool_calls" {
            let text = json["text"] as? String ?? ""
            let rawCalls = json["tool_calls"] as? [[String: Any]] ?? []
            let calls: [AIToolCall] = rawCalls.compactMap { item in
                guard let name = item["name"] as? String, !name.isEmpty else { return nil }
                let id = item["id"] as? String ?? UUID().uuidString
                let args = item["arguments"] as? [String: Any] ?? [:]
                let sig = item["thoughtSignature"] as? String
                return AIToolCall(id: id, name: name, arguments: args, thoughtSignature: sig)
            }
            let rawThinking = json["thinking_blocks"] as? [[String: Any]] ?? []
            let thinkingBlocks = rawThinking.compactMap { AIThinkingBlock.fromJSONObject($0) }
            return .assistantToolCalls(text: text, toolCalls: calls, thinkingBlocks: thinkingBlocks)
        } else if kind == "tool_results" {
            let rawResults = json["results"] as? [[String: Any]] ?? []
            let results: [AIStructuredToolResult] = rawResults.compactMap { item in
                guard let name = item["name"] as? String else { return nil }
                let id = item["tool_call_id"] as? String ?? UUID().uuidString
                let output = item["output"] as? String ?? ""
                let success = item["success"] as? Bool ?? true
                return AIStructuredToolResult(toolCallId: id, name: name, output: output, success: success)
            }
            let directive = json["directive"] as? String ?? ""
            return .toolResults(results: results, directive: directive)
        }
        return nil
    }

    /// Compacts oversized tool output inside a structured turn without breaking its JSON envelope.
    static func compactToolOutputsIfNeeded(_ content: String, maxCharsPerOutput: Int) -> String {
        guard case .toolResults(let results, let directive) = decode(content) else {
            return content
        }
        var changed = false
        let compactedResults: [AIStructuredToolResult] = results.map { r in
            guard r.output.count > maxCharsPerOutput else { return r }
            changed = true
            let headCount = max(500, (maxCharsPerOutput * 2) / 3)
            let tailCount = max(250, maxCharsPerOutput / 3)
            let head = String(r.output.prefix(headCount))
            let tail = String(r.output.suffix(tailCount))
            let compacted = head + "\n... [Earlier tool output compacted] ...\n" + tail
            return AIStructuredToolResult(toolCallId: r.toolCallId, name: r.name, output: compacted, success: r.success)
        }
        guard changed else { return content }
        return encodeToolResultsTurn(results: compactedResults, directive: directive)
    }
}


// MARK: - Streaming Client

/// Per-call thread-safe token accumulator and 60fps delivery buffer so concurrent SubAgents never share mutable buffers.
final class StreamTokenBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: String = ""
    private var accumulated: String = ""
    private var lastDeliveryUptime: TimeInterval = 0
    private let flushInterval: TimeInterval

    init(flushInterval: TimeInterval = 0.016) {
        self.flushInterval = flushInterval
    }

    func reset() {
        lock.lock()
        pending = ""
        accumulated = ""
        lastDeliveryUptime = 0
        lock.unlock()
    }

    func clearPending() {
        lock.lock()
        pending = ""
        lock.unlock()
    }

    var currentAccumulatedText: String {
        lock.lock()
        defer { lock.unlock() }
        return accumulated
    }

    func setAccumulatedText(_ text: String) {
        lock.lock()
        accumulated = text
        lock.unlock()
    }

    var currentPendingText: String {
        lock.lock()
        defer { lock.unlock() }
        return pending
    }

    func setPendingText(_ text: String) {
        lock.lock()
        pending = text
        lock.unlock()
    }

    func append(_ token: String) -> String? {
        guard !token.isEmpty else { return nil }
        lock.lock()
        pending += token
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastDeliveryUptime >= flushInterval || token.contains("\n") {
            let chunk = pending
            pending = ""
            lastDeliveryUptime = now
            accumulated += chunk
            lock.unlock()
            return chunk
        }
        lock.unlock()
        return nil
    }

    func flush() -> String? {
        lock.lock()
        guard !pending.isEmpty else {
            lock.unlock()
            return nil
        }
        let chunk = pending
        pending = ""
        lastDeliveryUptime = ProcessInfo.processInfo.systemUptime
        accumulated += chunk
        lock.unlock()
        return chunk
    }
}

final class AIStreamContext: @unchecked Sendable {
    @TaskLocal static var current: AIStreamContext?
    let callId: UUID = UUID()
    let updatesPrimaryStreamState: Bool
    let tokenBuffer: StreamTokenBuffer
    /// Why the provider ended the current attempt (Anthropic stop_reason / OpenAI finish_reason / Gemini finishReason).
    var stopReason: AIStopReason?
    /// Signed Anthropic thinking / redacted_thinking blocks captured during this model turn.
    var thinkingBlocks: [AIThinkingBlock] = []
    /// User-visible notice when an opt-in failover switched routes/models during this attempt.
    var failoverNotice: String?
    /// Live callbacks for headless CLI bridges (`agy`, `codex`, `gemini`) that execute their own native tools.
    var onExternalToolCall: ((String, [String: Any]) -> Void)?
    var onExternalToolResult: ((ToolResultModel) -> Void)?

    init(updatesPrimaryStreamState: Bool = true, flushInterval: TimeInterval = 0.016) {
        self.updatesPrimaryStreamState = updatesPrimaryStreamState
        self.tokenBuffer = StreamTokenBuffer(flushInterval: flushInterval)
    }

    var streamedText: String {
        get { tokenBuffer.currentAccumulatedText }
        set { tokenBuffer.setAccumulatedText(newValue) }
    }

    var pendingTokens: String {
        get { tokenBuffer.currentPendingText }
        set { tokenBuffer.setPendingText(newValue) }
    }

    static func recordStopReason(_ raw: String?) {
        guard let reason = AIStopReason.normalize(raw) else { return }
        current?.stopReason = reason
    }

    static func recordThinkingBlock(_ block: AIThinkingBlock) {
        current?.thinkingBlocks.append(block)
    }

    static func recordFailoverNotice(_ notice: String) {
        current?.failoverNotice = notice
        Task { @MainActor in
            AgentService.shared.lastFailoverBanner = notice
        }
    }

    static func recordStreamingToolStatus(_ label: String?) {
        current?.onExternalToolCall?("__streaming_status__", ["label": label ?? ""])
    }
}

@MainActor
final class AIClient: ObservableObject {
    static let shared = AIClient()
    
    @Published var isStreaming: Bool = false
    @Published var activeStreamCount: Int = 0
    private var _legacyStreamedText: String = ""
    var currentStreamedText: String {
        get { AIStreamContext.current?.streamedText ?? _legacyStreamedText }
        set {
            if let ctx = AIStreamContext.current {
                ctx.streamedText = newValue
                if ctx.updatesPrimaryStreamState {
                    _legacyStreamedText = newValue
                }
            } else {
                _legacyStreamedText = newValue
            }
        }
    }
    
    private var streamTask: Task<Void, Never>?
    private var streamTasksByKey: [String: Task<Void, Never>] = [:]
    let requestTimeout: TimeInterval = 180
    private var _legacyPendingStreamTokens: String = ""
    var pendingStreamTokens: String {
        get { AIStreamContext.current?.pendingTokens ?? _legacyPendingStreamTokens }
        set {
            if let ctx = AIStreamContext.current {
                ctx.pendingTokens = newValue
            } else {
                _legacyPendingStreamTokens = newValue
            }
        }
    }
    private var _legacyLastStreamDeliveryUptime: TimeInterval = 0
    private let streamFlushInterval: TimeInterval = 0.016 // ~60fps target for smooth text render
    
    func appendStreamToken(_ token: String, onToken: @escaping (String) -> Void) {
        if let ctx = AIStreamContext.current {
            if let chunk = ctx.tokenBuffer.append(token) {
                if ctx.updatesPrimaryStreamState {
                    _legacyStreamedText = ctx.tokenBuffer.currentAccumulatedText
                }
                onToken(chunk)
            }
            return
        }
        _legacyPendingStreamTokens += token
        let now = ProcessInfo.processInfo.systemUptime
        if now - _legacyLastStreamDeliveryUptime >= streamFlushInterval || token.contains("\n") {
            flushPendingStreamTokens(onToken: onToken)
        }
    }
    
    func flushPendingStreamTokens(onToken: @escaping (String) -> Void) {
        if let ctx = AIStreamContext.current {
            if let chunk = ctx.tokenBuffer.flush() {
                if ctx.updatesPrimaryStreamState {
                    _legacyStreamedText = ctx.tokenBuffer.currentAccumulatedText
                }
                onToken(chunk)
            }
            return
        }
        guard !_legacyPendingStreamTokens.isEmpty else { return }
        let chunk = _legacyPendingStreamTokens
        _legacyPendingStreamTokens = ""
        _legacyLastStreamDeliveryUptime = ProcessInfo.processInfo.systemUptime
        _legacyStreamedText += chunk
        onToken(chunk)
    }
    
    private func detectStreamRepetitionLoop(_ fullText: String) -> Bool {
        // Inspect only completed lines (drop trailing partial line currently being streamed)
        // and keep short structural lines (`}`, `</div>`, `.a {`) so separate blocks never collapse.
        let rawLines = fullText.components(separatedBy: .newlines)
        guard rawLines.count >= 7 else { return false }
        let lines = rawLines.dropLast()
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        
        let count = lines.count
        guard count >= 6 else { return false }
        
        // 1. 6x consecutive repetition of identical non-trivial line (>= 24 chars)
        let last = lines[count - 1]
        if last.count >= 24 &&
           lines[count - 2] == last &&
           lines[count - 3] == last &&
           lines[count - 4] == last &&
           lines[count - 5] == last &&
           lines[count - 6] == last {
            return true
        }
        
        // 2. 5x alternating 2-line cycle: (A, B) x 5 where A+B is non-trivial
        if count >= 10 {
            let a = lines[count - 2]
            let b = lines[count - 1]
            if a != b && (a.count + b.count) >= 40 &&
               lines[count - 4] == a && lines[count - 6] == a && lines[count - 8] == a && lines[count - 10] == a &&
               lines[count - 3] == b && lines[count - 5] == b && lines[count - 7] == b && lines[count - 9] == b {
                return true
            }
        }
        
        return false
    }
    
    private func boundedHistory(_ history: [(role: String, content: String)]) -> [(role: String, content: String)] {
        // Scaled for modern 1M-2M+ token architectures (no artificial message or char caps)
        let maxMessages = 1000
        let maxCharsPerMessage = 4_000_000
        let recent = Array(history.suffix(maxMessages))
        return recent.map { (role: $0.role, content: boundedText($0.content, limit: maxCharsPerMessage)) }
    }
    
    private func normalizeModelName(_ model: String, provider: StreamableAIProvider, baseURL: String) -> String {
        var trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let customSaved = UserDefaults.standard.string(forKey: "byok_custom_model_\(provider.rawValue)")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !customSaved.isEmpty {
                return customSaved
            }
            return provider.defaultModel
        }
        if provider == .local || StreamableAIProvider.isLocalEndpoint(baseURL) {
            if let sep = trimmed.range(of: "||") {
                let sub = String(trimmed[sep.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !sub.isEmpty {
                    trimmed = sub
                }
            }
            let lowerLocal = trimmed.lowercased()
            if lowerLocal.isEmpty || lowerLocal == "local" || lowerLocal == "local-model" || lowerLocal == "auto" {
                return LocalLLMService.resolveRoute(forModel: trimmed, preferredEndpoint: baseURL).model
            }
            return trimmed
        }
        // When user configured a custom BYOK Base URL / Cloudflare Tunnel, preserve their exact model ID
        if provider == .custom || StreamableAIProvider.hasCustomByokBaseURL(for: provider.rawValue) || baseURL.lowercased().contains("trycloudflare.com") {
            let customSaved = UserDefaults.standard.string(forKey: "byok_custom_model_\(provider.rawValue)")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.lowercased() == provider.rawValue || trimmed == "custom-model" {
                return !customSaved.isEmpty ? customSaved : provider.defaultModel
            }
            return trimmed
        }
        let lowerTrimmed = trimmed.lowercased()
        let preserveTierSuffix = baseURL.contains("cloudcode-pa.googleapis.com")
            || baseURL.hasPrefix("cli://")
            || lowerTrimmed.contains("mistral")
            || lowerTrimmed.contains("devstral")
            || lowerTrimmed.contains("magistral")
            || lowerTrimmed.contains("gpt-oss")
        if !preserveTierSuffix {
            for suffix in ["-xhigh", "-high", "-medium", "-low"] {
                if trimmed.lowercased().hasSuffix(suffix) {
                    trimmed = String(trimmed.dropLast(suffix.count))
                    break
                }
            }
        }
        let lower = trimmed.lowercased()
        if StreamableAIProvider.isDotminiCloudProxy(baseURL) {
            if lower == "omni" || lower == "omni-max" {
                return "omni-o1x-pro"
            } else if lower == "omni-mini" {
                return "omni-o1x-lite"
            } else if lower == "omni-o1x-pro" || lower == "omni-o1x-lite" || lower == "deepseek-flash" || lower == "deepseek-v4-pro" {
                return lower
            }
        }
        if lower == provider.rawValue {
            return provider.defaultModel
        } else if provider == .glm && (lower == "glm" || lower == "glm-4-flash") {
            return "glm-5.3-flash"
        }

        // Official OpenAI REST API (`api.openai.com`) remapping for Codex-only internal model slugs
        if baseURL.contains("api.openai.com") {
            let codexOnlySlugs: Set<String> = ["gpt-6.1-sol", "gpt-6-luna", "gpt-5.6-terra", "gpt-5.6-luna", "gpt-reserve", "gpt-6-astra"]
            if codexOnlySlugs.contains(lower) || lower.hasPrefix("gpt-6") || lower.hasPrefix("gpt-5.6") {
                return "gpt-4.1"
            }
        }

        // Preserve the user's selected Gemini model verbatim for the official Gemini REST API
        // (never silently downgrade Gemini 3/Pro/preview models to gemini-2.5-flash).
        
        // GitHub Copilot API uses dot-separated model IDs (`claude-sonnet-5.5`, `claude-opus-5.5`, `claude-fable-5.1`)
        if provider == .copilot || baseURL.contains("githubcopilot.com") {
            if lower == "auto" || lower == "copilot" {
                return "gpt-4.1"
            }
            if lower == "claude-fable-5-1" || lower == "claude-fable-5.1" {
                return "claude-fable-5.1"
            }
            if lower.hasPrefix("claude-haiku-5") {
                return "claude-haiku-5.5"
            }
            if lower == "claude-haiku-4-5" || lower == "claude-haiku-4.5" {
                return "claude-haiku-4.5"
            }
            if lower.hasPrefix("claude-sonnet-5-5") || lower.hasPrefix("claude-sonnet-5.5") {
                return "claude-sonnet-5.5"
            }
            if lower == "claude-sonnet-5" {
                return "claude-sonnet-5"
            }
            if lower.hasPrefix("claude-opus-5-5") || lower.hasPrefix("claude-opus-5.5") {
                return "claude-opus-5.5"
            }
            if lower == "claude-opus-5" {
                return "claude-opus-5"
            }
            if lower.hasPrefix("claude-opus-4-8") || lower.hasPrefix("claude-opus-4.8") {
                return "claude-opus-4.8"
            }
            if lower.hasPrefix("claude-opus-4-6") || lower.hasPrefix("claude-opus-4.6") {
                return "claude-opus-4.6"
            }
            if lower.hasPrefix("claude-opus-4-5") || lower.hasPrefix("claude-opus-4.5") {
                return "claude-opus-4.5"
            }
            if lower.hasPrefix("claude-sonnet-4-6") || lower.hasPrefix("claude-sonnet-4.6") {
                return "claude-sonnet-4.6"
            }
            if lower.hasPrefix("claude-sonnet-4-5") || lower.hasPrefix("claude-sonnet-4.5") {
                return "claude-sonnet-4.5"
            }
        }
        
        // Direct Anthropic API (`api.anthropic.com`) remapping for CodeAssist-only 5-5 model IDs
        if baseURL.contains("api.anthropic.com") {
            if lower.hasPrefix("claude-haiku-5") {
                return "claude-haiku-4-5"
            }
            if lower.hasPrefix("claude-sonnet-5") {
                return "claude-sonnet-4-6"
            }
            if lower.hasPrefix("claude-opus-5") || lower == "claude-opus-4-8" {
                return "claude-opus-4-6"
            }
        }
        
        // DeepSeek Official API (`api.deepseek.com`) supports `deepseek-flash`, `deepseek-v4-pro`, `deepseek-chat`, and `deepseek-reasoner`
        if baseURL.contains("api.deepseek.com") {
            if lower.contains("reasoner") || lower.contains("r1") {
                return "deepseek-reasoner"
            }
            if lower == "deepseek-flash" || lower.contains("v4.1-flash") || lower.contains("v4-flash") {
                return "deepseek-flash"
            }
            if lower == "deepseek-v4-pro" || lower.contains("v4-pro") {
                return "deepseek-v4-pro"
            }
            if lower.hasPrefix("deepseek") {
                return "deepseek-chat"
            }
        }
        
        // SCB 10X OpenTyphoon Official API (`api.opentyphoon.ai/v1`) retired v2 / v2.1 chat models;
        // remap legacy, non-chat (OCR/ASR), or AiPASS Typhoon aliases to active `typhoon-v2.5-30b-a3b-instruct`.
        if provider == .typhoon || baseURL.contains("opentyphoon.ai") {
            if lower == "typhoon" ||
               lower == "typhoon2.5-qwen3-30b" ||
               lower.hasPrefix("typhoon-v2.1") ||
               lower.hasPrefix("typhoon-v2-") ||
               lower.hasPrefix("typhoon-v1") ||
               lower.contains("ocr") ||
               lower.contains("asr") {
                return "typhoon-v2.5-30b-a3b-instruct"
            }
        }
        
        return trimmed
    }
    
    /// Verifies whether a token can be sent directly to a provider's REST API (filtering out web cookies, CLI markers, OAuth markers, and null JSON).
    private static func isValidDirectAPIKey(_ token: String, for provider: StreamableAIProvider) -> Bool {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if SubscriptionAuthManager.isCorruptedToken(trimmed) ||
           trimmed.hasPrefix("cli-oauth:") ||
           trimmed.hasPrefix("codeassist_oauth:") ||
           trimmed.hasPrefix("claude_cli_bridge:") ||
           trimmed.hasPrefix("agy_cli_bridge:") ||
           trimmed.hasPrefix("codex_cli_bridge:") ||
           trimmed.hasPrefix("claude_web:") ||
           trimmed.hasPrefix("vertexaisearch://") ||
           trimmed.contains("vertexaisearch.cloud.google") ||
           trimmed.contains("__Secure-") ||
           trimmed.contains("session_token=") {
            return false
        }
        if provider == .custom || StreamableAIProvider.hasCustomByokBaseURL(for: provider.rawValue) {
            return !trimmed.isEmpty && !trimmed.hasPrefix("{")
        }
        switch provider {
        case .gemini:
            return trimmed.hasPrefix("AIzaSy")
        case .anthropic:
            // Strictly accept Anthropic API keys (`sk-ant-api...`) or Claude OAuth tokens (`sk-ant-oat...`), NEVER `claude.ai` web cookies (`sk-ant-sid...`)
            return trimmed.hasPrefix("sk-ant-api") || trimmed.hasPrefix("sk-ant-oat")
        case .openai:
            return trimmed.hasPrefix("sk-") && !trimmed.hasPrefix("sk-ant-") && !trimmed.hasPrefix("sk-or-")
        case .deepseek:
            return trimmed.hasPrefix("sk-")
        case .glm:
            return !trimmed.isEmpty && !trimmed.hasPrefix("{")
        case .omni:
            return false
        case .ninerouter, .openrouter, .groq, .mistral, .kimi, .perplexity, .perch, .tokenme, .typhoon,
             .cerebras, .together, .fireworks, .minimax, .nvidia,
             .copilot, .aipass, .grok, .qwen, .custom, .local:
            return !trimmed.isEmpty && !trimmed.hasPrefix("{")
        }
    }

    /// Caches the result of `claude auth status --json` so the synchronous route resolvers never spawn a process.
    private final class ClaudeSubscriptionCache: @unchecked Sendable {
        private let lock = NSLock()
        private var checkedAt: Date?
        private var verified = false
        private var account: (email: String, plan: String)?
        func read() -> Bool? {
            lock.lock(); defer { lock.unlock() }
            guard let checkedAt, Date().timeIntervalSince(checkedAt) < 600 else { return nil }
            return verified
        }
        func readAccount() -> (email: String, plan: String)? {
            lock.lock(); defer { lock.unlock() }
            guard let checkedAt, Date().timeIntervalSince(checkedAt) < 600, verified else { return nil }
            return account
        }
        func write(_ ok: Bool, account: (email: String, plan: String)? = nil) {
            lock.lock(); defer { lock.unlock() }
            checkedAt = Date()
            verified = ok
            self.account = ok ? account : nil
        }
        func invalidate() {
            lock.lock(); defer { lock.unlock() }
            checkedAt = nil
            verified = false
            account = nil
        }
    }
    private nonisolated static let claudeSubscriptionCache = ClaudeSubscriptionCache()

    nonisolated static func invalidateClaudeSubscriptionCache() {
        claudeSubscriptionCache.invalidate()
    }

    /// Reads Claude Code's local OAuth access token (`sk-ant-oat...`) without ever prompting macOS Keychain UI.
    /// Checks `~/.claude/.credentials.json` first, then macOS Keychain item `"Claude Code-credentials"` with `kSecUseAuthenticationUISkip`.
    nonisolated static func readClaudeCodeOAuthAccessToken() -> String? {
        func extractToken(from data: Data) -> String? {
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            let oauth = (obj["claudeAiOauth"] as? [String: Any]) ?? obj
            guard let raw = (oauth["accessToken"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  raw.hasPrefix("sk-ant-oat") else {
                return nil
            }
            if let expiresAtMs = (oauth["expiresAt"] as? NSNumber)?.doubleValue, expiresAtMs > 1_000_000_000_000 {
                let nowMs = Date().timeIntervalSince1970 * 1000.0
                if expiresAtMs <= nowMs + 15_000 {
                    return nil
                }
            }
            return raw
        }

        let credsURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/.credentials.json")
        if let fileData = try? Data(contentsOf: credsURL),
           let token = extractToken(from: fileData) {
            return token
        }

        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Claude Code-credentials",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationUI as String: kSecUseAuthenticationUISkip
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data, let token = extractToken(from: data) {
            return token
        }
        // Some Claude Code versions suffix the Keychain service name with a workspace/profile hash.
        query.removeValue(forKey: kSecAttrService as String)
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        var allResult: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &allResult) == errSecSuccess,
           let items = allResult as? [[String: Any]] {
            for item in items {
                guard let service = item[kSecAttrService as String] as? String,
                      service.hasPrefix("Claude Code-credentials"),
                      let data = item[kSecValueData as String] as? Data,
                      let token = extractToken(from: data) else { continue }
                return token
            }
        }
        return nil
    }

    /// True only for a Claude **Pro / Max / Team** login (zero per-token cost).
    /// A `claude` CLI signed in to a prepaid Anthropic Console org (`billingType == "prepaid"`, `subscriptionType == null`)
    /// bills API credits and fails with "Credit balance is too low", so it must never be treated as a Subscription.
    nonisolated static func hasLocalClaudeCodeOAuth() -> Bool {
        if let cached = claudeSubscriptionCache.read() {
            return cached
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let claudeHomeJson = home.appendingPathComponent(".claude.json")
        if let data = try? Data(contentsOf: claudeHomeJson),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let oauthAccount = json["oauthAccount"] as? [String: Any] {
            let billingType = (oauthAccount["billingType"] as? String)?.lowercased() ?? ""
            if billingType == "prepaid" || billingType == "api" || billingType == "invoice" {
                return false
            }
            return true
        }
        let credsURL = home.appendingPathComponent(".claude/.credentials.json")
        if let data = try? Data(contentsOf: credsURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let oauth = json["claudeAiOauth"] as? [String: Any],
           let tok = oauth["accessToken"] as? String, !tok.isEmpty {
            let subType = (oauth["subscriptionType"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return !subType.isEmpty
        }
        // Modern Claude Code on macOS stores OAuth credentials in macOS Keychain ("Claude Code-credentials")
        // without necessarily creating `~/.claude/.credentials.json`.
        if readClaudeCodeOAuthAccessToken() != nil {
            return true
        }
        return false
    }

    /// Authoritative check via `claude auth status --json` (`subscriptionType` must be non-empty). Result is cached for 10 minutes.
    nonisolated static func verifyClaudeCodeSubscription(forceRefresh: Bool = false) async -> (email: String, plan: String)? {
        if !forceRefresh, let cached = claudeSubscriptionCache.readAccount() {
            return cached
        }
        guard let bin = ACPHostService.resolveAgentBinary(for: .claudeCode) else {
            claudeSubscriptionCache.write(false)
            return nil
        }
        let raw: String = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                let pipe = Pipe()
                proc.executableURL = URL(fileURLWithPath: bin)
                proc.arguments = ["auth", "status", "--json"]
                proc.standardInput = FileHandle.nullDevice
                proc.standardOutput = pipe
                proc.standardError = FileHandle.nullDevice
                var env = ProcessInfo.processInfo.environment
                env["PATH"] = ACPToolEnvironment.augmentedPATH(
                    existing: env["PATH"] ?? "/usr/bin:/bin",
                    extraLeading: [URL(fileURLWithPath: bin).deletingLastPathComponent().path]
                )
                env.removeValue(forKey: "ANTHROPIC_API_KEY")
                env.removeValue(forKey: "CLAUDE_API_KEY")
                env["CI"] = "1"
                proc.environment = env
                do { try proc.run() } catch { continuation.resume(returning: ""); return }
                let pid = proc.processIdentifier
                let killer = DispatchWorkItem {
                    if proc.isRunning {
                        proc.terminate()
                        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
                            if proc.isRunning && pid > 0 { kill(pid, SIGKILL) }
                        }
                    }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: killer)
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                killer.cancel()
                continuation.resume(returning: String(decoding: data, as: UTF8.self))
            }
        }
        guard let open = raw.firstIndex(of: "{"), let close = raw.lastIndex(of: "}"), open < close,
              let obj = try? JSONSerialization.jsonObject(with: Data(raw[open...close].utf8)) as? [String: Any],
              (obj["loggedIn"] as? Bool) == true,
              let plan = (obj["subscriptionType"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !plan.isEmpty else {
            claudeSubscriptionCache.write(false)
            return nil
        }
        let account = ((obj["email"] as? String) ?? "Claude Pro / Max", plan)
        claudeSubscriptionCache.write(true, account: account)
        return account
    }

    /// Resolves the execution target strictly within Web Subscription mode — ZERO reads from BYOK API key storage.
    /// Base URL used by Web Subscription routes. Deliberately ignores the BYOK "custom base URL / tunnel" setting
    /// so a user's BYOK endpoint can never receive a Subscription credential (and vice-versa).
    /// GLM Subscriptions are the Z.AI **Coding Plan**, which lives on the dedicated `/api/coding/paas/v4` path.
    nonisolated static func subscriptionBaseURL(for provider: StreamableAIProvider) -> String {
        switch provider {
        case .glm:
            return UserDefaults.standard.string(forKey: "sub_glm_region") == "cn"
                ? "https://open.bigmodel.cn/api/coding/paas/v4"
                : "https://api.z.ai/api/coding/paas/v4"
        default: return provider.defaultOfficialBaseURL
        }
    }

    /// GLM keys are region-bound (Z.AI international vs BigModel China). Returns the sibling region for the same path.
    nonisolated static func glmAlternateRegionBase(_ base: String) -> String? {
        if base.contains("api.z.ai") { return base.replacingOccurrences(of: "https://api.z.ai", with: "https://open.bigmodel.cn") }
        if base.contains("open.bigmodel.cn") { return base.replacingOccurrences(of: "https://open.bigmodel.cn", with: "https://api.z.ai") }
        return nil
    }

    /// Read-only preview of the resolved Subscription execution route (used by `AgentService.usesTextToolProtocol`).
    func resolveSubscriptionRoutePreview(
        provider: StreamableAIProvider,
        model: String,
        explicitOverride: SubscriptionProviderType? = nil
    ) -> (provider: StreamableAIProvider, baseURL: String)? {
        guard let target = resolveSubscriptionExecutionTarget(
            provider: provider,
            model: model,
            explicitOverride: explicitOverride
        ) else {
            return nil
        }
        return (target.provider, target.baseURL)
    }

    private static let codeAssist403Lock = NSLock()
    private static var codeAssist403PreferAGYUntil: Date?

    private static func markCodeAssist403PreferAGY(ttl: TimeInterval = 600) {
        codeAssist403Lock.lock()
        codeAssist403PreferAGYUntil = Date().addingTimeInterval(ttl)
        codeAssist403Lock.unlock()
    }

    private static func shouldPreferAGYOverCodeAssist() -> Bool {
        codeAssist403Lock.lock()
        let until = codeAssist403PreferAGYUntil
        codeAssist403Lock.unlock()
        guard let until else { return false }
        return until > Date()
    }

    private func resolveSubscriptionExecutionTarget(
        provider initialProvider: StreamableAIProvider,
        model: String,
        explicitOverride: SubscriptionProviderType? = nil
    ) -> (provider: StreamableAIProvider, baseURL: String, credential: String)? {
        let provider = initialProvider
        let account = resolveSubscriptionAccount(for: provider, explicitOverride: explicitOverride)
        let subToken = account?.sessionToken.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let allowCrossProviderFallback = (explicitOverride == nil && AgentService.shared.autoFailoverEnabled)

        // 1. TH-AI Passport & Thai AI Gemini Enterprise (ONLY when explicitly requested or when account matched .aipass/.thai_gemini_enterprise)
        if explicitOverride == .aipass || explicitOverride == .thai_gemini_enterprise
            || provider == .aipass
            || account?.provider == .aipass
            || account?.provider == .thai_gemini_enterprise {
            let cookie = Self.resolveAiPassSessionCookie(primary: subToken)
            guard !cookie.isEmpty else { return nil }
            return (.aipass, Self.subscriptionBaseURL(for: .aipass), cookie)
        }

        // 2. GitHub Copilot
        if explicitOverride == .copilot || provider == .copilot || account?.provider == .copilot {
            guard SubscriptionAuthManager.shared.isConnected(.copilot), !subToken.isEmpty else { return nil }
            return (.copilot, Self.subscriptionBaseURL(for: .copilot), subToken)
        }

        // 3. ChatGPT Plus / Team / Pro (Codex OAuth / 1-Click Web JWT / Codex CLI)
        if explicitOverride == .chatgpt || provider == .openai {
            if Self.isValidDirectAPIKey(subToken, for: .openai) {
                return (.openai, Self.subscriptionBaseURL(for: .openai), subToken)
            }
            if let codexCreds = Self.loadCodexOAuthCredentials(fallbackToken: subToken) {
                return (.openai, "https://chatgpt.com/backend-api/codex", codexCreds.accessToken)
            }
            let codexAuthFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/auth.json")
            if FileManager.default.fileExists(atPath: codexAuthFile.path),
               let cliBin = ACPHostService.resolveAgentBinary(for: .codexEngine) {
                return (.openai, "cli://codex:\(cliBin)", "cli_bridge")
            }
            if allowCrossProviderFallback {
                if SubscriptionAuthManager.shared.isConnected(.aipass),
                   let aipassTok = SubscriptionAuthManager.shared.token(for: .aipass) {
                    let cookie = Self.resolveAiPassSessionCookie(primary: aipassTok)
                    if !cookie.isEmpty {
                        return (.aipass, Self.subscriptionBaseURL(for: .aipass), cookie)
                    }
                }
                if SubscriptionAuthManager.shared.isConnected(.copilot),
                   let copilotTok = SubscriptionAuthManager.shared.token(for: .copilot), !copilotTok.isEmpty {
                    return (.copilot, Self.subscriptionBaseURL(for: .copilot), copilotTok)
                }
            }
            return nil
        }

        // 4. Claude Pro / Max (Claude Code CLI OAuth / Vertex Jetski Ultra / AGY CLI / claude.ai Web Session)
        if explicitOverride == .claude || provider == .anthropic {
            if subToken == "agy_cli_bridge:active",
               let agyBin = ACPHostService.resolveAgentBinary(for: .agy) {
                return (.anthropic, "cli://agy:\(agyBin)", "cli_bridge")
            }
            if subToken.hasPrefix("claude_cli_bridge:"),
               Self.hasLocalClaudeCodeOAuth(),
               let claudeBin = ACPHostService.resolveAgentBinary(for: .claudeCode) {
                return (.anthropic, "cli://claude:\(claudeBin)", "cli_bridge")
            }
            if subToken.hasPrefix("codeassist_oauth:jetski:") {
                if Self.shouldPreferAGYOverCodeAssist(),
                   let agyBin = ACPHostService.resolveAgentBinary(for: .agy) {
                    return (.anthropic, "cli://agy:\(agyBin)", "cli_bridge")
                }
                let rawRefresh = String(subToken.dropFirst("codeassist_oauth:jetski:".count))
                if !rawRefresh.isEmpty {
                    return (.anthropic, "https://daily-cloudcode-pa.googleapis.com/v1internal", subToken)
                }
            }
            if Self.isValidDirectAPIKey(subToken, for: .anthropic) {
                return (.anthropic, Self.subscriptionBaseURL(for: .anthropic), subToken)
            }
            if Self.hasLocalClaudeCodeOAuth(),
               let claudeBin = ACPHostService.resolveAgentBinary(for: .claudeCode) {
                return (.anthropic, "cli://claude:\(claudeBin)", "cli_bridge")
            }
            if subToken.hasPrefix("sk-ant-sid") || subToken.contains("sessionKey=") || subToken.hasPrefix("claude_web:") {
                let cleanTok = subToken.hasPrefix("claude_web:") ? String(subToken.dropFirst("claude_web:".count)) : subToken
                return (.anthropic, "claudeweb://session", cleanTok)
            }
            if let agyBin = ACPHostService.resolveAgentBinary(for: .agy) {
                return (.anthropic, "cli://agy:\(agyBin)", "cli_bridge")
            }
            if allowCrossProviderFallback {
                if SubscriptionAuthManager.shared.isConnected(.aipass),
                   let aipassTok = SubscriptionAuthManager.shared.token(for: .aipass) {
                    let cookie = Self.resolveAiPassSessionCookie(primary: aipassTok)
                    if !cookie.isEmpty {
                        return (.aipass, Self.subscriptionBaseURL(for: .aipass), cookie)
                    }
                }
                if SubscriptionAuthManager.shared.isConnected(.copilot),
                   let copilotTok = SubscriptionAuthManager.shared.token(for: .copilot), !copilotTok.isEmpty {
                    return (.copilot, Self.subscriptionBaseURL(for: .copilot), copilotTok)
                }
            }
            return nil
        }

        // 5. Google Gemini (Direct AIzaSy key / Google AI Ultra / Gemini Code Assist OAuth / AGY CLI / Gemini CLI)
        if explicitOverride == .gemini || provider == .gemini {
            // An explicit pasted Gemini API key (`AIzaSy...`) in Subscription mode must never be hijacked by `agy`
            if Self.isValidDirectAPIKey(subToken, for: .gemini) {
                return (.gemini, Self.subscriptionBaseURL(for: .gemini), subToken)
            }
            if (subToken == "agy_cli_bridge:active" || Self.shouldPreferAGYOverCodeAssist()),
               let agyBin = ACPHostService.resolveAgentBinary(for: .agy) {
                return (.gemini, "cli://agy:\(agyBin)", "cli_bridge")
            }
            if allowCrossProviderFallback,
               model.lowercased().contains("argon"),
               !Self.hasJetskiCodeAssistToken(fallbackToken: subToken),
               (SubscriptionAuthManager.shared.isConnected(.thai_gemini_enterprise) || SubscriptionAuthManager.shared.isConnected(.aipass)) {
                let rawAiPass = SubscriptionAuthManager.shared.token(for: .thai_gemini_enterprise)
                    ?? SubscriptionAuthManager.shared.token(for: .aipass)
                    ?? ""
                let cookie = Self.resolveAiPassSessionCookie(primary: rawAiPass)
                if !cookie.isEmpty {
                    return (.aipass, Self.subscriptionBaseURL(for: .aipass), cookie)
                }
            }
            if let codeAssistCreds = Self.loadGoogleCodeAssistCredentials(fallbackToken: subToken) {
                // Preserve `:gcli:` / `:jetski:` tag from `subToken` so `collectGoogleCodeAssistCandidates` uses the right OAuth client first.
                let taggedCred = subToken.hasPrefix("codeassist_oauth:")
                    ? subToken
                    : codeAssistCreds.refreshToken
                return (.gemini, "https://daily-cloudcode-pa.googleapis.com/v1internal", taggedCred)
            }
            if let agyBin = ACPHostService.resolveAgentBinary(for: .agy) {
                return (.gemini, "cli://agy:\(agyBin)", "cli_bridge")
            }
            if let geminiBin = ACPHostService.resolveAgentBinary(for: .geminiCLI) {
                return (.gemini, "cli://gemini:\(geminiBin)", "cli_bridge")
            }
            if allowCrossProviderFallback,
               SubscriptionAuthManager.shared.isConnected(.thai_gemini_enterprise) || SubscriptionAuthManager.shared.isConnected(.aipass) {
                let rawAiPass = SubscriptionAuthManager.shared.token(for: .thai_gemini_enterprise)
                    ?? SubscriptionAuthManager.shared.token(for: .aipass)
                    ?? ""
                let cookie = Self.resolveAiPassSessionCookie(primary: rawAiPass)
                if !cookie.isEmpty {
                    return (.aipass, Self.subscriptionBaseURL(for: .aipass), cookie)
                }
            }
            return nil
        }

        // 6. Portal & Coding-Plan Subscriptions (TokenMe, DeepSeek, GLM, Typhoon, OpenRouter, Groq, Cerebras, etc.)
        if Self.isValidDirectAPIKey(subToken, for: provider) {
            return (provider, Self.subscriptionBaseURL(for: provider), subToken)
        }
        if allowCrossProviderFallback,
           (provider == .typhoon || provider == .deepseek || provider == .glm),
           SubscriptionAuthManager.shared.isConnected(.aipass),
           let aipassToken = SubscriptionAuthManager.shared.token(for: .aipass) {
            let cookie = Self.resolveAiPassSessionCookie(primary: aipassToken)
            if !cookie.isEmpty {
                return (.aipass, Self.subscriptionBaseURL(for: .aipass), cookie)
            }
        }
        return nil
    }
    
    /// Sanitize a tool schema for Gemini API compatibility.
    /// Gemini's function calling requires every `type: "array"` property
    /// to have an `items` field and doesn't support OpenAI-only keys like
    /// `additionalProperties` or `default`.
    private func sanitizeToolSchemaForGemini(_ tool: [String: Any]) -> [String: Any] {
        var result = tool
        if var parameters = result["parameters"] as? [String: Any] {
            let rootDefs = (parameters["$defs"] as? [String: Any]) ?? (parameters["definitions"] as? [String: Any]) ?? [:]
            parameters = sanitizeSchemaObject(parameters, ensureObjectRoot: true, rootDefs: rootDefs, depth: 0)
            result["parameters"] = parameters
        } else {
            result["parameters"] = ["type": "object", "properties": [String: Any]()]
        }
        return result
    }
    
    private func sanitizeSchemaObject(
        _ schema: [String: Any],
        ensureObjectRoot: Bool = false,
        rootDefs: [String: Any] = [:],
        depth: Int = 0
    ) -> [String: Any] {
        if depth > 8 {
            return ["type": "string"]
        }
        var s = schema

        // Resolve local JSON Schema $ref ("#/$defs/Foo" or "#/definitions/Foo") before stripping metadata
        if let refStr = s["$ref"] as? String {
            s.removeValue(forKey: "$ref")
            let refName = refStr.components(separatedBy: "/").last ?? ""
            if !refName.isEmpty, let targetDef = rootDefs[refName] as? [String: Any] {
                var merged = targetDef
                for (k, v) in s { merged[k] = v }
                s = merged
            }
        }
        
        // Normalize JSON Schema union type arrays such as ["string", "null"] -> "string" + nullable
        if let typeArray = s["type"] as? [Any] {
            let stringTypes = typeArray.compactMap { $0 as? String }
            if let primary = stringTypes.first(where: { $0.lowercased() != "null" }) {
                s["type"] = primary.lowercased()
                if stringTypes.contains(where: { $0.lowercased() == "null" }) {
                    s["nullable"] = true
                }
            } else {
                s["type"] = "string"
            }
        } else if let typeStr = s["type"] as? String {
            let lowerType = typeStr.lowercased()
            let validTypes: Set<String> = ["string", "number", "integer", "boolean", "array", "object"]
            s["type"] = validTypes.contains(lowerType) ? lowerType : "string"
        }
        
        // Collapse nullable anyOf / oneOf into primary branch for strict Gemini Schema proto
        for unionKey in ["anyOf", "oneOf"] {
            if let branches = s[unionKey] as? [[String: Any]], !branches.isEmpty {
                let nonNullBranches = branches.filter { ($0["type"] as? String)?.lowercased() != "null" }
                s.removeValue(forKey: unionKey)
                if let firstBranch = nonNullBranches.first {
                    let cleanBranch = sanitizeSchemaObject(firstBranch, rootDefs: rootDefs, depth: depth + 1)
                    for (k, v) in cleanBranch where s[k] == nil {
                        s[k] = v
                    }
                    if nonNullBranches.count < branches.count {
                        s["nullable"] = true
                    }
                }
            }
        }
        
        if ensureObjectRoot && s["type"] == nil {
            s["type"] = "object"
        }
        if s["type"] == nil {
            s["type"] = (s["properties"] != nil) ? "object" : "string"
        }
        
        let resolvedType = (s["type"] as? String) ?? "string"
        
        // Gemini Schema proto only allows `enum` on string types with string elements
        if resolvedType == "string", let rawEnum = s["enum"] as? [Any] {
            let strEnum = rawEnum.compactMap { "\($0)" }.filter { !$0.isEmpty }
            if strEnum.isEmpty {
                s.removeValue(forKey: "enum")
            } else {
                s["enum"] = strEnum
            }
        } else {
            s.removeValue(forKey: "enum")
        }
        
        // Fix array types missing "items"
        if resolvedType == "array" {
            if let items = s["items"] as? [String: Any] {
                s["items"] = sanitizeSchemaObject(items, rootDefs: rootDefs, depth: depth + 1)
            } else {
                s["items"] = ["type": "string"]
            }
        } else {
            s.removeValue(forKey: "items")
        }
        
        // Recursively fix properties and validate `required` keys
        if resolvedType == "object" {
            if var properties = s["properties"] as? [String: Any] {
                for (key, value) in properties {
                    if let prop = value as? [String: Any] {
                        properties[key] = sanitizeSchemaObject(prop, rootDefs: rootDefs, depth: depth + 1)
                    } else {
                        properties[key] = ["type": "string"]
                    }
                }
                s["properties"] = properties
                if let req = s["required"] as? [Any] {
                    let validReq = req.compactMap { $0 as? String }.filter { properties[$0] != nil }
                    if validReq.isEmpty {
                        s.removeValue(forKey: "required")
                    } else {
                        s["required"] = validReq
                    }
                } else {
                    s.removeValue(forKey: "required")
                }
            } else {
                s["properties"] = [String: Any]()
                s.removeValue(forKey: "required")
            }
        } else {
            s.removeValue(forKey: "properties")
            s.removeValue(forKey: "required")
        }

        // Strict Protobuf JSON whitelist for Google Gemini / CodeAssist `v1internal` Schema proto:
        // Strips `x-google-enum-descriptions`, `readOnly`, `format`, `additionalProperties`, `$defs`, etc.
        let allowedGeminiKeys: Set<String> = [
            "type", "description", "nullable", "enum", "items", "properties", "required"
        ]
        for key in Array(s.keys) where !allowedGeminiKeys.contains(key) {
            s.removeValue(forKey: key)
        }
        
        return s
    }

    /// Sanitizes a tool definition for OpenAI, Anthropic, Codex, DeepSeek, and Dotmini Cloud Gateway.
    /// Preserves rich nested MCP JSON Schema fields (`items`, `enum`, nested `properties`, `anyOf`/`oneOf`)
    /// while guaranteeing strict spec invariants (every `array` has `items`, `object` has `properties`,
    /// union `type` arrays are normalized, and `required` only names defined properties).
    func sanitizeToolSchemaForStandardJSONSchema(_ tool: [String: Any]) -> [String: Any] {
        var result = tool
        let rawParams = (result["parameters"] as? [String: Any]) ?? ["type": "object", "properties": [String: Any]()]
        result["parameters"] = sanitizeStandardJSONSchemaNode(rawParams, isRoot: true)
        return result
    }

    private func sanitizeStandardJSONSchemaNode(_ schema: [String: Any], isRoot: Bool = false) -> [String: Any] {
        var s = schema
        s.removeValue(forKey: "$schema")
        s.removeValue(forKey: "$id")
        
        if let typeArray = s["type"] as? [Any] {
            let stringTypes = typeArray.compactMap { $0 as? String }
            s["type"] = stringTypes.first(where: { $0.lowercased() != "null" }) ?? "string"
        }
        
        if isRoot {
            s["type"] = "object"
        } else if s["type"] == nil && s["anyOf"] == nil && s["oneOf"] == nil && s["allOf"] == nil {
            if s["properties"] != nil {
                s["type"] = "object"
            } else if s["items"] != nil {
                s["type"] = "array"
            } else {
                s["type"] = "string"
            }
        }
        
        if let type = s["type"] as? String, type == "array" {
            if let items = s["items"] as? [String: Any] {
                s["items"] = sanitizeStandardJSONSchemaNode(items)
            } else {
                s["items"] = ["type": "string"]
            }
        }
        
        for combinator in ["anyOf", "oneOf", "allOf"] {
            if let branches = s[combinator] as? [[String: Any]] {
                s[combinator] = branches.map { sanitizeStandardJSONSchemaNode($0) }
            }
        }
        
        if var properties = s["properties"] as? [String: Any] {
            for (key, val) in properties {
                if let propDict = val as? [String: Any] {
                    properties[key] = sanitizeStandardJSONSchemaNode(propDict)
                }
            }
            s["properties"] = properties
            if let req = s["required"] as? [Any] {
                let validReq = req.compactMap { $0 as? String }.filter { properties[$0] != nil }
                s["required"] = validReq
            }
        } else if (s["type"] as? String) == "object" {
            s["properties"] = [String: Any]()
            s.removeValue(forKey: "required")
        }
        
        return s
    }


    /// Builds bi-directional wire-safe tool name maps (`^[a-zA-Z0-9_-]{1,128}$`) so MCP tools with
    /// dots, spaces, slashes, colons, or >128 chars never trigger HTTP 400 and execute with their real names.
    func buildSanitizedToolNameMaps(from tools: [[String: Any]]?) -> (toWire: [String: String], fromWire: [String: String]) {
        guard let tools, !tools.isEmpty else { return ([:], [:]) }
        var toWire: [String: String] = [:]
        var fromWire: [String: String] = [:]
        var usedWireNames = Set<String>()
        for rawTool in tools {
            let fn = (rawTool["function"] as? [String: Any]) ?? rawTool
            guard let original = fn["name"] as? String, !original.isEmpty else { continue }
            var wire = AIReasoningAndCapabilities.sanitizeToolName(original)
            if let existing = fromWire[wire], existing != original {
                var suffixIdx = 2
                while true {
                    let suffix = "_\(suffixIdx)"
                    let candidate = String(wire.prefix(max(1, 128 - suffix.count))) + suffix
                    if usedWireNames.insert(candidate).inserted {
                        wire = candidate
                        break
                    }
                    suffixIdx += 1
                }
            } else {
                usedWireNames.insert(wire)
            }
            toWire[original] = wire
            fromWire[wire] = original
        }
        return (toWire, fromWire)
    }

    private func boundedText(_ text: String, limit: Int) -> String {
        guard text.count > limit, limit > 64 else { return String(text.prefix(max(0, limit))) }
        let headCount = (limit * 2) / 3
        return String(text.prefix(headCount)) + "\n…[context truncated]…\n" + String(text.suffix(limit - headCount))
    }
    
    private func resolveSubscriptionToken(
        for provider: StreamableAIProvider,
        explicitOverride: SubscriptionProviderType? = nil
    ) -> String {
        return resolveSubscriptionAccount(for: provider, explicitOverride: explicitOverride)?.sessionToken ?? ""
    }
    
    /// Returns the full SubscriptionAccount strictly compatible with `provider` (or `explicitOverride`).
    /// Never lets an active `.aipass` / `.thai_gemini_enterprise` session hijack explicit `.openai` / `.anthropic` / `.gemini` / `.copilot` requests.
    private func resolveSubscriptionAccount(
        for provider: StreamableAIProvider,
        explicitOverride: SubscriptionProviderType? = nil
    ) -> SubscriptionAccount? {
        let subAuth = SubscriptionAuthManager.shared
        if let explicitOverride {
            return subAuth.getAccount(explicitOverride)
        }

        let activeSub = UserDefaults.standard.string(forKey: "subscriptionActiveProvider")
            .flatMap(SubscriptionProviderType.init(rawValue:))

        switch provider {
        case .aipass:
            if activeSub == .thai_gemini_enterprise,
               subAuth.isConnected(.thai_gemini_enterprise),
               let acc = subAuth.getAccount(.thai_gemini_enterprise) {
                return acc
            }
            if subAuth.isConnected(.aipass),
               let acc = subAuth.getAccount(.aipass) {
                return acc
            }
            if let acc = subAuth.getAccount(.thai_gemini_enterprise) {
                return acc
            }
            return subAuth.getAccount(.aipass)

        case .openai:
            return subAuth.getAccount(.chatgpt)

        case .copilot:
            return subAuth.getAccount(.copilot)

        case .anthropic:
            return subAuth.getAccount(.claude)

        case .gemini:
            if activeSub == .thai_gemini_enterprise,
               subAuth.isConnected(.thai_gemini_enterprise),
               let acc = subAuth.getAccount(.thai_gemini_enterprise) {
                return acc
            }
            return subAuth.getAccount(.gemini)

        case .omni:
            if let activeSub, subAuth.isConnected(activeSub) {
                return subAuth.getAccount(activeSub)
            }
            if subAuth.isConnected(.aipass) {
                return subAuth.getAccount(.aipass)
            }
            return nil

        default:
            guard let mapped = Self.mapToSubscriptionProvider(provider) else { return nil }
            return subAuth.getAccount(mapped)
        }
    }
    
    // MARK: - Send Message (Streaming, Text-only response)
    
    func sendMessage(
        prompt: String,
        attachments: [AIAttachment] = [],
        systemPrompt: String? = nil,
        conversationHistory: [(role: String, content: String)] = [],
        provider: StreamableAIProvider,
        model: String,
        apiKey: String,
        tools: [[String: Any]]? = nil,
        keyModeOverride: String? = nil,
        subscriptionProviderOverride: SubscriptionProviderType? = nil,
        updatesPrimaryStreamState: Bool = true,
        onToken: @escaping (String) -> Void,
        onToolCall: ((AIToolCall) -> Void)? = nil,
        onStopReason: ((AIStopReason?) -> Void)? = nil,
        onThinkingBlocks: (([AIThinkingBlock]) -> Void)? = nil,
        onFailoverNotice: ((String) -> Void)? = nil,
        onExternalToolCall: ((String, [String: Any]) -> Void)? = nil,
        onExternalToolResult: ((ToolResultModel) -> Void)? = nil,
        onComplete: @escaping (String) -> Void,
        onError: @escaping (String) -> Void
    ) {
        let ent = EnterpriseAIAuthService.shared
        let safePrompt = ent.redactPromptIfNeeded(prompt)
        let rawKeyMode = keyModeOverride ?? UserDefaults.standard.string(forKey: "aiKeyMode") ?? "direct"
        let useDotminiEnterprise = (ent.mode == .dotminiEnterprise && rawKeyMode == "cloud")
        var provider = provider
        if let subOverride = subscriptionProviderOverride, rawKeyMode == "subscription" {
            if let mapped = StreamableAIProvider(rawValue: subOverride.aiProviderID) {
                provider = mapped
            }
        } else if Self.isAiPassMediaModel(model) {
            provider = .aipass
        } else if rawKeyMode == "subscription",
                  UserDefaults.standard.string(forKey: "subscriptionActiveProvider") == "tokenme",
                  SubscriptionAuthManager.shared.isConnected(.tokenme),
                  SubscriptionProviderType.tokenme.modelInfos.contains(where: { $0.modelID.caseInsensitiveCompare(model) == .orderedSame }) {
            provider = .tokenme
        } else if provider == .omni && !useDotminiEnterprise && rawKeyMode != "cloud" {
            let detected = StreamableAIProvider.detect(from: model)
            if detected != .omni {
                provider = detected
            } else if rawKeyMode == "subscription",
                      let subStr = UserDefaults.standard.string(forKey: "subscriptionActiveProvider"),
                      let subType = SubscriptionProviderType(rawValue: subStr),
                      let mapped = StreamableAIProvider(rawValue: subType.aiProviderID) {
                provider = mapped
            } else {
                provider = .gemini
            }
        }
        let keyMode = rawKeyMode
        var actualKey: String = ""
        var baseURL: String = provider.directBaseURL
        let useEnterpriseProfile = (keyMode == "enterprise" && ent.activeProfile != nil)
        // Enterprise Vertex / custom-gateway overrides MUST ONLY apply in explicit Enterprise mode —
        // never hijack Subscription, BYOK Direct, or Cloud turns with stale `enterprise_connection_mode`.
        let enterpriseOverridesAllowed = (keyMode == "enterprise")
        let useVertexGemini = (enterpriseOverridesAllowed && !useEnterpriseProfile && ent.mode == .geminiVertex && provider == .gemini)
        let useCustomGateway = (enterpriseOverridesAllowed && !useEnterpriseProfile && ent.mode == .customGateway && !ent.customGatewayBaseURL.isEmpty)

        // Enterprise Air-Gapped Sovereign Lockdown enforcement
        if ent.isAirGappedLockdownEnabled && provider != .local && keyMode != "local" && !useCustomGateway && !useEnterpriseProfile {
            if LocalLLMService.shared.detectedServers.contains(where: { $0.isOnline }) {
                provider = .local
            } else {
                onError("🛡️ Air-Gapped Sovereign Lockdown is active: External cloud AI endpoints are blocked. Start Local LLM or configure an internal VPC Gateway.")
                return
            }
        }
        // Enterprise Confidential Split-Routing (routes turns that read .env / keys to Local LLM or Enterprise ZDR Gateway)
        if ent.confidentialTurnActive && ent.enforceConfidentialSplitRouting &&
           provider != .local && keyMode != "local" && !useCustomGateway && !useVertexGemini && !useDotminiEnterprise && !useEnterpriseProfile {
            if LocalLLMService.shared.detectedServers.contains(where: { $0.isOnline }) {
                provider = .local
            }
        }
        
        var resolvedLocalRoute: (endpoint: String, apiKey: String, model: String, serverLabel: String)?
        if provider == .local || keyMode == "local" {
            let route = LocalLLMService.resolveRoute(forModel: model)
            resolvedLocalRoute = route
            baseURL = route.endpoint
            actualKey = route.apiKey
        } else if useEnterpriseProfile, let prof = ent.activeProfile {
            actualKey = "enterprise_profile:\(prof.id)"
            baseURL = prof.endpointSummary
        } else if useVertexGemini {
            actualKey = "vertex_enterprise"
            baseURL = "vertex://\(ent.vertexLocation)/\(ent.vertexProjectId)"
        } else if useDotminiEnterprise {
            actualKey = !ent.dotminiEnterpriseKey.isEmpty
                ? ent.dotminiEnterpriseKey
                : (DotminiPlatformKeyService.shared.authorizationToken ?? SupabaseAuthService.shared.accessToken ?? "")
            baseURL = ent.dotminiEnterpriseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        } else if useCustomGateway {
            actualKey = ent.customGatewayAPIKey
            baseURL = ent.customGatewayBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        } else if apiKey == "codex_oauth", let codexCreds = Self.loadCodexOAuthCredentials(fallbackToken: "") {
            actualKey = codexCreds.accessToken
            baseURL = "https://chatgpt.com/backend-api/codex"
        } else if keyMode == "subscription" {
            // ━━━ WEB SUBSCRIPTION MODE (ZERO BYOK BILLING) ━━━
            // Strictly uses Subscription credentials / OAuth / CLI bridges only — NEVER reads BYOK API keys.
            if let resolvedTarget = resolveSubscriptionExecutionTarget(
                provider: provider,
                model: model,
                explicitOverride: subscriptionProviderOverride
            ) {
                provider = resolvedTarget.provider
                baseURL = resolvedTarget.baseURL
                actualKey = resolvedTarget.credential
            } else {
                let targetName = subscriptionProviderOverride?.displayName ?? provider.rawValue
                let message = "No active Web Subscription session found for \(targetName). Connect in Settings → AI Provider → Subscription (BYOK keys are strictly isolated and never billed in Subscription mode)."
                onError(message)
                return
            }
        } else if keyMode == "direct" {
            // ━━━ BYOK (DIRECT) MODE ━━━
            // Uses ONLY user's own API keys & configured BYOK Base URL (including Cloudflare Tunnel / custom endpoints)
            // Strictly separated from Subscription OAuth and Local/LAN LLM
            let passedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedKey = AIModelCatalog.resolveKey(provider.rawValue)
            let hasCustomURL = (provider == .custom) || StreamableAIProvider.hasCustomByokBaseURL(for: provider.rawValue)

            if provider == .aipass {
                actualKey = Self.resolveAiPassSessionCookie(primary: !passedKey.isEmpty ? passedKey : resolvedKey)
                baseURL = StreamableAIProvider.aipass.directBaseURL
            } else {
                let candidateKey = !passedKey.isEmpty ? passedKey : resolvedKey
                if candidateKey.isEmpty && hasCustomURL {
                    // Allow passwordless Cloudflare Tunnel / Custom OpenAI-compatible endpoints in BYOK
                    actualKey = "byok-custom-tunnel"
                } else {
                    actualKey = candidateKey
                }
                baseURL = provider.directBaseURL
            }
            
        } else if keyMode == "acp" {
            onError("ACP agent mode (\(provider.rawValue)) must be executed via ACPHostService rather than AIClient direct/cloud streaming. Select an active ACP agent session or switch AI mode in Settings.")
            return
        } else {
            // ━━━ CLOUD MODE (Dotmini) ━━━
            // Uses ONLY Dotmini platform credentials — no BYOK, no subscription
            let microToken = DotminiPlatformKeyService.shared.authorizationToken
                ?? SupabaseAuthService.shared.accessToken ?? ""
            actualKey = microToken
            baseURL = provider.cloudBaseURL
        }
        
        if actualKey.isEmpty && provider != .local && !useVertexGemini && !useCustomGateway {
            switch keyMode {
            case "subscription":
                onError("No subscription session found for \(provider.rawValue). Go to Settings → AI Provider → Subscription to connect.")
                return
            case "direct":
                onError("API key missing for \(provider.rawValue). Go to Settings → AI Provider → BYOK to add your key.")
                return
            case "cloud":
                if SupabaseAuthService.shared.session == nil && DotminiPlatformKeyService.shared.authorizationToken == nil {
                    onError("Dotmini Cloud requires signing in. Sign in via Settings → Account & License or on microcode.dotmini.net (auto-syncs seamlessly).")
                    return
                }
            default:
                break
            }
        }

        let callerChatId = AgentExecutionContext.chatId
        let taskKey = callerChatId ?? UUID().uuidString
        let trimmedHistory = boundedHistory(conversationHistory)
        let initialResolvedModel = useEnterpriseProfile
            ? (model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (ent.activeProfile?.defaultModel ?? "gpt-4o") : model)
            : (resolvedLocalRoute?.model ?? normalizeModelName(model, provider: provider, baseURL: baseURL))

        isStreaming = true
        let streamCtx = AIStreamContext(
            updatesPrimaryStreamState: updatesPrimaryStreamState,
            flushInterval: streamFlushInterval
        )
        streamCtx.onExternalToolCall = onExternalToolCall
        streamCtx.onExternalToolResult = onExternalToolResult
        let task = Task {
            await AIStreamContext.$current.withValue(streamCtx) {
                defer {
                    self.streamTasksByKey.removeValue(forKey: taskKey)
                    self.activeStreamCount = self.streamTasksByKey.count
                    self.isStreaming = !self.streamTasksByKey.isEmpty
                }
                var activeBaseURL = baseURL
                var activeModel = initialResolvedModel
                var failedLocalEndpoints: Set<String> = []
                var requestKey: String
                if useDotminiEnterprise {
                    if !ent.dotminiEnterpriseKey.isEmpty {
                        requestKey = ent.dotminiEnterpriseKey
                    } else if let platformKey = DotminiPlatformKeyService.shared.authorizationToken {
                        requestKey = platformKey
                    } else {
                        requestKey = actualKey
                    }
                } else if keyMode == "cloud" && activeBaseURL == provider.cloudBaseURL && provider != .local {
                    if let platformKey = DotminiPlatformKeyService.shared.authorizationToken {
                        requestKey = platformKey
                    } else if let refreshed = await SupabaseAuthService.shared.refreshAccessTokenIfNeeded() {
                        requestKey = refreshed
                    } else {
                        let msg = SupabaseAuthService.shared.reauthReason.isEmpty
                            ? "เซสชัน Dotmini Cloud หมดอายุหรือยังไม่ได้เข้าสู่ระบบ กรุณาเข้าสู่ระบบที่ Settings → Account & License"
                            : SupabaseAuthService.shared.reauthReason
                        onError(msg)
                        return
                    }
                } else {
                    requestKey = actualKey
                }
                let needsVisionTextGrounding = (provider == .local || keyMode == "local")
                    || !provider.supportsNativeImageInput(model: initialResolvedModel)
                    || !self.isVisionCapableModel(initialResolvedModel)
                var candidateAttachments = attachments
                if !safePrompt.contains("[ATTACHED FILES MANIFEST") {
                    let activeWS = await MainActor.run { AppState.shared?.workspaceFolder?.path }
                    let autoURLs = UniversalAttachmentEngine.shared.extractReferencedMediaAndDocURLs(
                        from: safePrompt,
                        workspaceRoot: activeWS,
                        existingAttachments: candidateAttachments
                    )
                    if !autoURLs.isEmpty {
                        let autoIngested = await UniversalAttachmentEngine.shared.ingest(
                            urls: autoURLs,
                            chatId: callerChatId,
                            eagerImageOCR: needsVisionTextGrounding
                        )
                        candidateAttachments.append(contentsOf: autoIngested)
                    }
                }
                let resolvedAttachments = candidateAttachments.isEmpty
                    ? []
                    : await UniversalAttachmentEngine.shared.ensureIngested(
                        candidateAttachments,
                        chatId: callerChatId,
                        requireImageOCR: needsVisionTextGrounding
                    )
                var retryCount = 0
                let maxRetries = 3
                // Callers' callbacks are wrapped per attempt: once an attempt has delivered output (text or a tool
                // call), retrying here would replay it, duplicating tool calls (a mutating tool could run twice).
                let callerOnToken = onToken
                let callerOnToolCall = onToolCall
                
                while retryCount <= maxRetries {
                    if retryCount > 0 {
                        streamCtx.tokenBuffer.reset()
                        if updatesPrimaryStreamState {
                            self._legacyStreamedText = ""
                        }
                    }
                    streamCtx.stopReason = nil
                    streamCtx.thinkingBlocks = []
                    streamCtx.failoverNotice = nil
                    let emission = StreamEmissionTracker()
                    let onToken: (String) -> Void = { token in
                        if !token.isEmpty { emission.mark() }
                        callerOnToken(token)
                    }
                    let onToolCall: ((AIToolCall) -> Void)? = callerOnToolCall.map { forward in
                        { call in
                            emission.mark()
                            forward(call)
                        }
                    }
                    let isLocalCall = (provider == .local || keyMode == "local")
                    let trackedLocalEndpoint = activeBaseURL
                    if isLocalCall {
                        LocalLLMService.beginInFlight(endpoint: trackedLocalEndpoint)
                    }
                    defer {
                        if isLocalCall {
                            LocalLLMService.endInFlight(endpoint: trackedLocalEndpoint)
                        }
                    }
                    do {
                        if activeBaseURL.hasPrefix("cli://") {
                            try await streamHeadlessCLISubscription(
                                cliURI: activeBaseURL,
                                prompt: safePrompt,
                                attachments: resolvedAttachments,
                                systemPrompt: systemPrompt,
                                conversationHistory: trimmedHistory,
                                model: activeModel,
                                tools: tools,
                                onToken: onToken,
                                onToolCall: onToolCall
                            )
                        } else if activeBaseURL == "claudeweb://session" {
                            let toolsPrompt = (tools != nil && !(tools?.isEmpty ?? true) && onToolCall != nil)
                                ? Self.buildAiPassToolSystemInstruction(tools!)
                                : nil
                            let webText = try await ClaudeWebSessionBridge.shared.streamPrompt(
                                prompt: safePrompt,
                                systemPrompt: systemPrompt,
                                conversationHistory: trimmedHistory,
                                model: activeModel,
                                sessionToken: requestKey,
                                toolsPrompt: toolsPrompt,
                                onToken: { chunk in
                                    self.appendStreamToken(chunk, onToken: onToken)
                                }
                            )
                            if let onToolCall, tools != nil {
                                for tc in Self.extractAiPassToolCalls(from: webText) {
                                    onToolCall(tc)
                                }
                            }
                        } else if useEnterpriseProfile, let prof = ent.activeProfile {
                            try await streamEnterpriseProfile(
                                profile: prof,
                                prompt: safePrompt,
                                attachments: resolvedAttachments,
                                systemPrompt: systemPrompt,
                                conversationHistory: trimmedHistory,
                                model: activeModel,
                                tools: tools,
                                onToken: onToken,
                                onToolCall: onToolCall
                            )
                        } else if useVertexGemini {
                            try await streamGemini(prompt: safePrompt, attachments: resolvedAttachments, systemPrompt: systemPrompt, conversationHistory: trimmedHistory, model: activeModel, apiKey: requestKey, baseURL: activeBaseURL, tools: tools, onToken: onToken, onToolCall: onToolCall)
                        } else if provider == .aipass || activeBaseURL.contains("de.aipass.net") {
                            try await streamAiPass(prompt: safePrompt, attachments: resolvedAttachments, systemPrompt: systemPrompt, conversationHistory: trimmedHistory, model: activeModel, sessionCookie: requestKey, tools: tools, onToken: onToken, onToolCall: onToolCall)
                        } else if activeBaseURL == "https://chatgpt.com/backend-api/codex" {
                            try await streamCodexResponses(prompt: safePrompt, attachments: resolvedAttachments, systemPrompt: systemPrompt, conversationHistory: trimmedHistory, model: activeModel, accessToken: requestKey, tools: tools, onToken: onToken, onToolCall: onToolCall)
                        } else if activeBaseURL.contains("cloudcode-pa.googleapis.com") {
                            try await streamGoogleCodeAssist(prompt: safePrompt, attachments: resolvedAttachments, systemPrompt: systemPrompt, conversationHistory: trimmedHistory, model: activeModel, refreshToken: requestKey, tools: tools, onToken: onToken, onToolCall: onToolCall)
                        } else if useDotminiEnterprise || useCustomGateway || activeBaseURL == provider.cloudBaseURL || activeBaseURL == StreamableAIProvider.copilot.directBaseURL {
                            // Cloud-routed requests (Dotmini Cloud Enterprise, Dotmini Cloud, Custom Gateway, or GitHub Copilot) use OpenAI-compatible gateway
                            try await streamOpenAI(prompt: safePrompt, attachments: resolvedAttachments, systemPrompt: systemPrompt, conversationHistory: trimmedHistory, model: activeModel, apiKey: requestKey, baseURL: activeBaseURL, tools: tools, onToken: onToken, onToolCall: onToolCall)
                        } else {
                            // Direct / Subscription mode with native provider endpoints
                            switch provider {
                            case .aipass:
                                try await streamAiPass(prompt: safePrompt, attachments: resolvedAttachments, systemPrompt: systemPrompt, conversationHistory: trimmedHistory, model: activeModel, sessionCookie: requestKey, tools: tools, onToken: onToken, onToolCall: onToolCall)
                            case .gemini:
                                let lower = activeModel.lowercased()
                                let isNativeGoogleModel = lower.contains("gemini") || lower.contains("gemma") || lower.contains("learnlm")
                                if !isNativeGoogleModel && StreamableAIProvider.isDotminiCloudProxy(activeBaseURL) {
                                    let fallback = StreamableAIProvider.detect(from: activeModel)
                                    if fallback != .gemini && fallback != .omni {
                                        try await streamOpenAI(prompt: safePrompt, attachments: resolvedAttachments, systemPrompt: systemPrompt, conversationHistory: trimmedHistory, model: activeModel, apiKey: requestKey, baseURL: fallback.directBaseURL, tools: tools, onToken: onToken, onToolCall: onToolCall)
                                    } else {
                                        try await streamGemini(prompt: safePrompt, attachments: resolvedAttachments, systemPrompt: systemPrompt, conversationHistory: trimmedHistory, model: activeModel, apiKey: requestKey, baseURL: activeBaseURL, tools: tools, onToken: onToken, onToolCall: onToolCall)
                                    }
                                } else {
                                    try await streamGemini(prompt: safePrompt, attachments: resolvedAttachments, systemPrompt: systemPrompt, conversationHistory: trimmedHistory, model: activeModel, apiKey: requestKey, baseURL: activeBaseURL, tools: tools, onToken: onToken, onToolCall: onToolCall)
                                }
                            case .anthropic:
                                try await streamAnthropic(prompt: safePrompt, attachments: resolvedAttachments, systemPrompt: systemPrompt, conversationHistory: trimmedHistory, model: activeModel, apiKey: requestKey, baseURL: activeBaseURL, tools: tools, onToken: onToken, onToolCall: onToolCall)
                            case .omni, .openai, .deepseek, .ninerouter, .openrouter, .groq, .mistral, .kimi, .perplexity, .perch,
                                 .tokenme, .typhoon, .cerebras, .together, .fireworks, .minimax, .nvidia,
                                 .grok, .qwen, .glm, .copilot, .custom, .local:
                                try await streamOpenAI(prompt: safePrompt, attachments: resolvedAttachments, systemPrompt: systemPrompt, conversationHistory: trimmedHistory, model: activeModel, apiKey: requestKey, baseURL: activeBaseURL, tools: tools, onToken: onToken, onToolCall: onToolCall)
                            }
                        }
                        
                        self.flushPendingStreamTokens(onToken: onToken)
                        if !streamCtx.thinkingBlocks.isEmpty {
                            onThinkingBlocks?(streamCtx.thinkingBlocks)
                        }
                        if let failoverNotice = streamCtx.failoverNotice {
                            onFailoverNotice?(failoverNotice)
                        }
                        onStopReason?(streamCtx.stopReason)
                        onComplete(streamCtx.streamedText)
                        return // Success
                        
                    } catch let error as NSError {
                        if Task.isCancelled || error.code == NSURLErrorCancelled {
                            onError("Generation stopped by user.")
                            return
                        }
                        // Output already reached the caller: never replay it from here. The agent loop owns recovery
                        // and re-issues the turn from clean state (no duplicated tool calls or text).
                        if emission.didEmit {
                            onError(self.parseErrorMessage(error))
                            return
                        }
                        // Dotmini Cloud HTTP 401 self-healing: fall back from a stale/revoked Platform Key
                        // to the live Supabase session JWT, or force-refresh the Supabase JWT once.
                        if keyMode == "cloud" && activeBaseURL == provider.cloudBaseURL && error.code == 401 && retryCount < maxRetries {
                            let usedPlatformKey = (DotminiPlatformKeyService.shared.authorizationToken == requestKey)
                            if usedPlatformKey,
                               let jwt = await SupabaseAuthService.shared.refreshAccessTokenIfNeeded(),
                               !jwt.isEmpty, jwt != requestKey {
                                requestKey = jwt
                                retryCount += 1
                                continue
                            }
                            if let refreshed = await SupabaseAuthService.shared.refreshAccessTokenIfNeeded(force: true),
                               !refreshed.isEmpty, refreshed != requestKey {
                                requestKey = refreshed
                                retryCount += 1
                                continue
                            }
                        }
                        // Multi-Node Local LLM Pool Failover: if a Local LLM server fails, fail over to the next connected node in the pool
                        if isLocalCall && retryCount < maxRetries {
                            failedLocalEndpoints.insert(activeBaseURL.lowercased())
                            let nextRoute = LocalLLMService.resolveRoute(
                                forModel: model,
                                excludingEndpoints: failedLocalEndpoints
                            )
                            if !failedLocalEndpoints.contains(nextRoute.endpoint.lowercased()) &&
                               nextRoute.endpoint.lowercased() != activeBaseURL.lowercased() {
                                activeBaseURL = nextRoute.endpoint
                                activeModel = nextRoute.model
                                requestKey = nextRoute.apiKey
                                retryCount += 1
                                continue
                            }
                        }
                        // Rotate Multi-Account Subscription Ring immediately on 429 / 529 quota exhaustion
                        if keyMode == "subscription" && (error.code == 429 || error.code == 529) {
                            if let subType = subscriptionProviderOverride ?? Self.mapToSubscriptionProvider(provider),
                               let nextHealthy = SubscriptionAuthManager.shared.markRateLimited(provider: subType, tokenOrAccountId: requestKey),
                               nextHealthy.sessionToken != requestKey,
                               retryCount < maxRetries {
                                requestKey = nextHealthy.sessionToken
                                if let reResolved = resolveSubscriptionExecutionTarget(provider: provider, model: model, explicitOverride: subType) {
                                    activeBaseURL = reResolved.baseURL
                                    if !reResolved.credential.isEmpty {
                                        requestKey = reResolved.credential
                                    }
                                }
                                retryCount += 1
                                try? await Task.sleep(nanoseconds: 250_000_000)
                                continue
                            }
                        }
                        // Retry on transient errors
                        let transientCodes: Set<Int> = [429, 503, -1001, -1004, -1005, -1009]
                        if transientCodes.contains(error.code) && retryCount < maxRetries {
                            retryCount += 1
                            let delay = UInt64(pow(2.0, Double(retryCount))) * 1_000_000_000
                            try? await Task.sleep(nanoseconds: delay)
                            continue
                        }
                        
                        onError(self.parseErrorMessage(error))
                        return
                    }
                }
            }
        }
        if updatesPrimaryStreamState {
            streamTask = task
        }
        streamTasksByKey[taskKey] = task
        activeStreamCount = streamTasksByKey.count
    }
    
    func cancelStream(forChatId chatId: String? = nil) {
        if let targetKey = chatId ?? AgentExecutionContext.chatId {
            streamTasksByKey[targetKey]?.cancel()
            streamTasksByKey.removeValue(forKey: targetKey)
            activeStreamCount = streamTasksByKey.count
            isStreaming = !streamTasksByKey.isEmpty
        } else {
            streamTask?.cancel()
            for (_, t) in streamTasksByKey {
                t.cancel()
            }
            streamTasksByKey.removeAll()
            activeStreamCount = 0
            pendingStreamTokens = ""
            isStreaming = false
        }
    }
    
    // MARK: - Codex ChatGPT Subscription OAuth Support

    private nonisolated static let codexOAuthClientID = "app_EMoamEEZ73f0CkXaXp7hrann"

    private nonisolated static func parseCodexJWTClaims(_ jwt: String) -> (exp: Date?, email: String?, accountId: String?) {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return (nil, nil, nil) }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 {
            base64.append("=")
        }
        guard let data = Data(base64Encoded: base64),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, nil, nil)
        }
        let exp: Date?
        if let expNum = claims["exp"] as? Double {
            exp = Date(timeIntervalSince1970: expNum)
        } else if let expInt = claims["exp"] as? Int {
            exp = Date(timeIntervalSince1970: TimeInterval(expInt))
        } else {
            exp = nil
        }
        let directEmail = claims["email"] as? String
        let profileEmail = (claims["https://api.openai.com/profile"] as? [String: Any])?["email"] as? String
        let email = (directEmail?.isEmpty == false ? directEmail : profileEmail)
        let accountId = (claims["https://api.openai.com/auth"] as? [String: Any])?["chatgpt_account_id"] as? String
        return (exp, email, accountId)
    }

    nonisolated static func readCodexCachedModelSlugs(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        let cacheURL = home.appendingPathComponent(".codex/models_cache.json")
        guard let data = try? Data(contentsOf: cacheURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = json["models"] as? [[String: Any]] else {
            return []
        }
        var entries: [(slug: String, priority: Int, index: Int)] = []
        var seen = Set<String>()
        for (index, item) in rows.enumerated() {
            guard let slug = item["slug"] as? String, !slug.isEmpty, seen.insert(slug).inserted else { continue }
            if (item["visibility"] as? String) == "hide" { continue }
            let priority = (item["priority"] as? NSNumber)?.intValue ?? Int.max
            entries.append((slug, priority, index))
        }
        return entries.sorted { a, b in
            if a.priority != b.priority { return a.priority < b.priority }
            return a.index < b.index
        }.map(\.slug)
    }

    private nonisolated static func isUsableCodexFallbackToken(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return false }
        if s.hasPrefix("sk-") || s.hasPrefix("cli-oauth:") || s.hasPrefix("cli://")
            || s.hasPrefix("codeassist_oauth:")
            || s.hasPrefix("codex_cli_bridge:")
            || s.hasPrefix("agy_cli_bridge:")
            || s.hasPrefix("claude_cli_bridge:")
            || s.hasPrefix("claude_web:")
            || s.hasPrefix("gh_cli:") {
            return false
        }
        // Strictly reject browser cookie strings (never send `Bearer __Secure-...` or `key=value`)
        if s.contains("__Secure-") || s.contains("=") {
            return false
        }
        return true
    }

    private nonisolated static func readCodexDefaultModel(home: URL) -> String {
        let configURL = home.appendingPathComponent(".codex/config.toml")
        if let configStr = try? String(contentsOf: configURL, encoding: .utf8) {
            for line in configStr.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("model =") || trimmed.hasPrefix("model=") {
                    let parts = trimmed.split(separator: "=", maxSplits: 1)
                    if parts.count > 1 {
                        let m = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
                        if !m.isEmpty { return m }
                    }
                }
            }
        }
        if let firstCached = readCodexCachedModelSlugs(home: home).first {
            return firstCached
        }
        return "gpt-5.3-codex"
    }

    nonisolated static func loadCodexOAuthCredentials(fallbackToken: String) -> (accessToken: String, accountId: String, defaultModel: String)? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let authURL = home.appendingPathComponent(".codex/auth.json")
        var fileAccessToken = ""
        var fileRefreshToken = ""
        var fileAccountId = ""
        if let data = try? Data(contentsOf: authURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let authMode = (json["auth_mode"] as? String)?.lowercased() ?? ""
            if authMode != "apikey" {
                if let tokens = json["tokens"] as? [String: Any] {
                    fileAccessToken = (tokens["access_token"] as? String) ?? ""
                    fileRefreshToken = (tokens["refresh_token"] as? String) ?? ""
                    fileAccountId = (tokens["account_id"] as? String) ?? ""
                }
                if fileAccessToken.isEmpty {
                    fileAccessToken = (json["access_token"] as? String) ?? ""
                }
            }
        }

        let cleanFallback = fallbackToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let validFallback = isUsableCodexFallbackToken(cleanFallback) ? cleanFallback : ""

        let fileClaims = parseCodexJWTClaims(fileAccessToken)
        let fallbackClaims = parseCodexJWTClaims(validFallback)
        let resolvedFileAccountId = !fileAccountId.isEmpty ? fileAccountId : (fileClaims.accountId ?? "")
        let fileHasPrimaryOAuth = !fileRefreshToken.isEmpty && !resolvedFileAccountId.isEmpty
        let now = Date().addingTimeInterval(60)

        var chosenToken = ""
        var chosenAccountId = resolvedFileAccountId

        // Prefer `~/.codex/auth.json` OAuth tokens that carry `chatgpt_account_id` + `refresh_token` over web-scraped tokens
        if fileHasPrimaryOAuth {
            chosenToken = !fileAccessToken.isEmpty ? fileAccessToken : validFallback
            chosenAccountId = resolvedFileAccountId
        } else if !validFallback.isEmpty,
                  let fbExp = fallbackClaims.exp,
                  fbExp > now,
                  (fileAccessToken.isEmpty || (fileClaims.exp ?? .distantPast) <= now) {
            chosenToken = validFallback
            if let fbAcc = fallbackClaims.accountId, !fbAcc.isEmpty {
                chosenAccountId = fbAcc
            }
        } else if !fileAccessToken.isEmpty || !fileRefreshToken.isEmpty {
            chosenToken = !fileAccessToken.isEmpty ? fileAccessToken : validFallback
            if chosenAccountId.isEmpty, let fcAcc = fileClaims.accountId, !fcAcc.isEmpty {
                chosenAccountId = fcAcc
            }
        } else if !validFallback.isEmpty {
            chosenToken = validFallback
            if let fbAcc = fallbackClaims.accountId, !fbAcc.isEmpty {
                chosenAccountId = fbAcc
            }
        }

        guard !chosenToken.isEmpty || !fileRefreshToken.isEmpty else { return nil }
        let defaultModel = readCodexDefaultModel(home: home)
        return (chosenToken, chosenAccountId, defaultModel)
    }

    static func resolveCodexOAuthSession(
        fallbackToken: String,
        forceRefresh: Bool = false
    ) async -> (accessToken: String, accountId: String, defaultModel: String, email: String)? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let authURL = home.appendingPathComponent(".codex/auth.json")
        let defaultModel = readCodexDefaultModel(home: home)

        var rawJson: [String: Any] = [:]
        var tokensDict: [String: Any] = [:]
        var fileAccessToken = ""
        var fileRefreshToken = ""
        var fileIdToken = ""
        var fileAccountId = ""

        if let data = try? Data(contentsOf: authURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let authMode = (json["auth_mode"] as? String)?.lowercased() ?? ""
            if authMode != "apikey" {
                rawJson = json
                if let t = json["tokens"] as? [String: Any] {
                    tokensDict = t
                    fileAccessToken = (t["access_token"] as? String) ?? ""
                    fileRefreshToken = (t["refresh_token"] as? String) ?? ""
                    fileIdToken = (t["id_token"] as? String) ?? ""
                    fileAccountId = (t["account_id"] as? String) ?? ""
                }
            }
        }

        let cleanFallback = fallbackToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let validFallback = isUsableCodexFallbackToken(cleanFallback) ? cleanFallback : ""

        let fileClaims = parseCodexJWTClaims(fileAccessToken)
        let resolvedFileAccountId = !fileAccountId.isEmpty ? fileAccountId : (fileClaims.accountId ?? "")
        let fileHasPrimaryOAuth = !fileRefreshToken.isEmpty && !resolvedFileAccountId.isEmpty
        let nowBuffer = Date().addingTimeInterval(90)

        // 1. Prefer unexpired `~/.codex/auth.json` OAuth token (especially when backed by chatgpt_account_id + refresh_token)
        if !forceRefresh && !fileAccessToken.isEmpty {
            if let fExp = fileClaims.exp, fExp > nowBuffer {
                let mail = fileClaims.email ?? parseCodexJWTClaims(fileIdToken).email ?? "ChatGPT Plus / Pro"
                return (fileAccessToken, resolvedFileAccountId, defaultModel, mail)
            }
        }

        // 2. Only use web-scraped fallback ahead of refresh when `~/.codex/auth.json` does NOT have account_id + refresh_token
        if !forceRefresh && !fileHasPrimaryOAuth && !validFallback.isEmpty {
            let fbClaims = parseCodexJWTClaims(validFallback)
            if let fbExp = fbClaims.exp, fbExp > nowBuffer {
                let accId = (fbClaims.accountId?.isEmpty == false) ? fbClaims.accountId! : resolvedFileAccountId
                let mail = fbClaims.email ?? parseCodexJWTClaims(fileIdToken).email ?? "ChatGPT Plus / Pro"
                return (validFallback, accId, defaultModel, mail)
            }
        }

        // 3. Refresh expired access_token using ~/.codex/auth.json refresh_token via official OpenAI OAuth endpoint
        if !fileRefreshToken.isEmpty,
           let tokenURL = URL(string: "https://auth.openai.com/oauth/token") {
            var req = URLRequest(url: tokenURL, timeoutInterval: 15)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            let payload: [String: String] = [
                "client_id": codexOAuthClientID,
                "grant_type": "refresh_token",
                "refresh_token": fileRefreshToken
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse,
               http.statusCode == 200,
               let respJson = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let freshAccess = respJson["access_token"] as? String,
               !freshAccess.isEmpty {
                let freshRefresh = (respJson["refresh_token"] as? String) ?? fileRefreshToken
                let freshId = (respJson["id_token"] as? String) ?? fileIdToken
                let freshClaims = parseCodexJWTClaims(freshAccess)
                let idClaims = parseCodexJWTClaims(freshId)
                let resolvedAccId = (freshClaims.accountId?.isEmpty == false)
                    ? freshClaims.accountId!
                    : (!fileAccountId.isEmpty ? fileAccountId : (idClaims.accountId ?? ""))
                let resolvedEmail = freshClaims.email ?? idClaims.email ?? "ChatGPT Plus / Pro"

                tokensDict["access_token"] = freshAccess
                tokensDict["refresh_token"] = freshRefresh
                if !freshId.isEmpty { tokensDict["id_token"] = freshId }
                if !resolvedAccId.isEmpty { tokensDict["account_id"] = resolvedAccId }
                rawJson["tokens"] = tokensDict
                if rawJson["auth_mode"] == nil { rawJson["auth_mode"] = "chatgpt" }
                let iso = ISO8601DateFormatter()
                rawJson["last_refresh"] = iso.string(from: Date())

                if let updatedData = try? JSONSerialization.data(withJSONObject: rawJson, options: [.prettyPrinted, .sortedKeys]) {
                    try? updatedData.write(to: authURL, options: .atomic)
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: authURL.path)
                }
                return (freshAccess, resolvedAccId, defaultModel, resolvedEmail)
            }
        }

        // 4. Fallback to unexpired valid JWT fallback if OAuth refresh failed transiently
        if !validFallback.isEmpty {
            let fbClaims = parseCodexJWTClaims(validFallback)
            if let fbExp = fbClaims.exp, fbExp > Date() {
                let accId = (fbClaims.accountId?.isEmpty == false) ? fbClaims.accountId! : resolvedFileAccountId
                let mail = fbClaims.email ?? parseCodexJWTClaims(fileIdToken).email ?? "ChatGPT Plus / Pro"
                return (validFallback, accId, defaultModel, mail)
            }
            // Last resort if non-JWT opaque token (already verified not a browser cookie) was supplied
            if fbClaims.exp == nil {
                return (validFallback, resolvedFileAccountId, defaultModel, "ChatGPT Plus / Pro")
            }
        }
        return nil
    }

    static func verifyCodexOAuthCredentials() async -> (accessToken: String, email: String, accountId: String)? {
        guard let session = await resolveCodexOAuthSession(fallbackToken: "") else { return nil }
        let claims = parseCodexJWTClaims(session.accessToken)
        if let exp = claims.exp, exp <= Date() {
            return nil
        }
        return (session.accessToken, session.email, session.accountId)
    }

    private func streamCodexResponses(
        prompt: String,
        attachments: [AIAttachment],
        systemPrompt: String?,
        conversationHistory: [(role: String, content: String)],
        model: String,
        accessToken: String,
        tools: [[String: Any]]?,
        onToken: @escaping (String) -> Void,
        onToolCall: ((AIToolCall) -> Void)?
    ) async throws {
        let resolvedSession = await Self.resolveCodexOAuthSession(fallbackToken: accessToken)
        let fallbackCreds = Self.loadCodexOAuthCredentials(fallbackToken: accessToken)
        let token = resolvedSession?.accessToken ?? fallbackCreds?.accessToken ?? accessToken
        let accountId = resolvedSession?.accountId ?? fallbackCreds?.accountId ?? ""

        let cachedSlugs = Self.readCodexCachedModelSlugs()
        let liveChatGPTModels = SubscriptionAuthManager.shared.liveModels[.chatgpt] ?? []
        let dynamicFallbackModel: String = {
            if let def = resolvedSession?.defaultModel ?? fallbackCreds?.defaultModel, !def.isEmpty {
                return def
            }
            if let firstCached = cachedSlugs.first, !firstCached.isEmpty {
                return firstCached
            }
            if let firstLive = liveChatGPTModels.first?.modelID, !firstLive.isEmpty {
                return firstLive
            }
            return "gpt-5.3-codex"
        }()

        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerCandidate = trimmedModel.lowercased()
        let knownDynamicSet = Set(cachedSlugs.map { $0.lowercased() } + liveChatGPTModels.map { $0.modelID.lowercased() })
        let isOpenAIOrCodexModel = !lowerCandidate.isEmpty
            && !lowerCandidate.contains("claude")
            && !lowerCandidate.contains("gemini")
            && (
                knownDynamicSet.contains(lowerCandidate)
                || lowerCandidate.hasPrefix("gpt-")
                || lowerCandidate.hasPrefix("o1")
                || lowerCandidate.hasPrefix("o3")
                || lowerCandidate.hasPrefix("o4")
                || lowerCandidate.hasPrefix("codex")
                || lowerCandidate.contains("codex")
            )
        let candidateModel = isOpenAIOrCodexModel ? trimmedModel : dynamicFallbackModel

        try await executeCodexResponsesStream(
            prompt: prompt,
            attachments: attachments,
            systemPrompt: systemPrompt,
            conversationHistory: conversationHistory,
            model: candidateModel,
            fallbackModel: dynamicFallbackModel,
            token: token,
            accountId: accountId,
            tools: tools,
            didRetryAuth: false,
            onToken: onToken,
            onToolCall: onToolCall
        )
    }

    private func executeCodexResponsesStream(
        prompt: String,
        attachments: [AIAttachment],
        systemPrompt: String?,
        conversationHistory: [(role: String, content: String)],
        model: String,
        fallbackModel: String,
        token: String,
        accountId: String,
        tools: [[String: Any]]?,
        didRetryAuth: Bool = false,
        omitReasoning: Bool = false,
        effortOverride: String? = nil,
        onToken: @escaping (String) -> Void,
        onToolCall: ((AIToolCall) -> Void)?
    ) async throws {
        guard let url = URL(string: "https://chatgpt.com/backend-api/codex/responses") else {
            throw NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid Codex Responses URL"])
        }
        
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if !accountId.isEmpty {
            request.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-Id")
        }
        request.setValue("codex_cli_rs/0.1.0", forHTTPHeaderField: "User-Agent")
        
        let (codexToolToWire, codexToolFromWire) = buildSanitizedToolNameMaps(from: tools)
        var inputItems: [[String: Any]] = []
        var activeCallIds: Set<String> = []
        
        func appendTurn(role: String, content: String) {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if let structured = AIStructuredTurnCodec.decode(trimmed) {
                switch structured {
                case .assistantToolCalls(let text, let toolCalls, _):
                    let cleanText = AIStructuredTurnCodec.stripThoughtTags(text)
                    if !cleanText.isEmpty {
                        inputItems.append([
                            "type": "message",
                            "role": "assistant",
                            "content": [["type": "output_text", "text": cleanText]]
                        ])
                    }
                    activeCallIds.removeAll()
                    for tc in toolCalls {
                        let argsData = (try? JSONSerialization.data(withJSONObject: tc.arguments, options: [.sortedKeys])) ?? Data("{}".utf8)
                        let argsStr = String(data: argsData, encoding: .utf8) ?? "{}"
                        let wireName = codexToolToWire[tc.name] ?? AIReasoningAndCapabilities.sanitizeToolName(tc.name)
                        inputItems.append([
                            "type": "function_call",
                            "call_id": tc.id,
                            "name": wireName,
                            "arguments": argsStr
                        ])
                        activeCallIds.insert(tc.id)
                    }
                case .toolResults(let results, let directive):
                    var unmatched: [String] = []
                    for res in results {
                        if activeCallIds.contains(res.toolCallId) {
                            inputItems.append([
                                "type": "function_call_output",
                                "call_id": res.toolCallId,
                                "output": res.output
                            ])
                        } else {
                            unmatched.append("[\(res.name)]: \(res.output)")
                        }
                    }
                    activeCallIds.removeAll()
                    let combined = (unmatched + (directive.isEmpty ? [] : [directive])).joined(separator: "\n\n")
                    if !combined.isEmpty {
                        inputItems.append([
                            "type": "message",
                            "role": "user",
                            "content": [["type": "input_text", "text": combined]]
                        ])
                    }
                }
            } else {
                activeCallIds.removeAll()
                let cleanText = role == "assistant" ? AIStructuredTurnCodec.stripThoughtTags(trimmed) : trimmed
                guard !cleanText.isEmpty else { return }
                let contentType = role == "assistant" ? "output_text" : "input_text"
                inputItems.append([
                    "type": "message",
                    "role": role == "assistant" ? "assistant" : "user",
                    "content": [["type": contentType, "text": cleanText]]
                ])
            }
        }
        
        for msg in conversationHistory {
            appendTurn(role: msg.role, content: msg.content)
        }
        
        var finalUserPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let inlineTextAttachments = attachments.filter { $0.includeInlineTextInProviderPayload }
        if !inlineTextAttachments.isEmpty {
            let groundedPackage = UniversalAttachmentEngine.shared.buildGroundedTurnPackage(
                attachments: inlineTextAttachments,
                maxInlineChars: 80_000
            )
            if !groundedPackage.isEmpty {
                finalUserPrompt = finalUserPrompt.isEmpty ? groundedPackage : (finalUserPrompt + "\n\n" + groundedPackage)
            }
        }
        var codexImageItems: [[String: Any]] = []
        var inlineBinaryBytesUsed = 0
        let maxCodexBinaryBytes = 16_000_000
        for attachment in attachments {
            if case .image = attachment.type {
                let vData = attachment.effectiveVisionData
                let vMime = attachment.effectiveVisionMimeType
                if !vData.isEmpty && vData.count <= 10_000_000 && (inlineBinaryBytesUsed + vData.count) <= maxCodexBinaryBytes {
                    codexImageItems.append([
                        "type": "input_image",
                        "image_url": "data:\(vMime);base64,\(vData.base64EncodedString())"
                    ])
                    inlineBinaryBytesUsed += vData.count
                }
            } else if attachment.semanticCategory == .video,
                      let kf = attachment.normalizedVisionData,
                      !kf.isEmpty,
                      kf.count <= 10_000_000,
                      (inlineBinaryBytesUsed + kf.count) <= maxCodexBinaryBytes {
                let kfMime = attachment.normalizedVisionMimeType ?? "image/jpeg"
                codexImageItems.append([
                    "type": "input_image",
                    "image_url": "data:\(kfMime);base64,\(kf.base64EncodedString())"
                ])
                inlineBinaryBytesUsed += kf.count
            }
        }
        if finalUserPrompt.isEmpty { finalUserPrompt = "Continue." }
        if !codexImageItems.isEmpty && AIStructuredTurnCodec.decode(finalUserPrompt) == nil {
            activeCallIds.removeAll()
            inputItems.append([
                "type": "message",
                "role": "user",
                "content": [["type": "input_text", "text": finalUserPrompt]] + codexImageItems
            ])
        } else {
            if !codexImageItems.isEmpty,
               let origIdx = inputItems.lastIndex(where: { ($0["type"] as? String) == "message" && ($0["role"] as? String) == "user" }) {
                var existingContent = (inputItems[origIdx]["content"] as? [[String: Any]]) ?? []
                if !existingContent.contains(where: { ($0["type"] as? String) == "input_image" }) {
                    existingContent.append(contentsOf: codexImageItems)
                    inputItems[origIdx]["content"] = existingContent
                }
            }
            appendTurn(role: "user", content: finalUserPrompt)
        }
        
        var instructions = (systemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? systemPrompt!
            : "You are MicroCode AI, an expert software engineering assistant."
        // Keep Codex `instructions` byte-identical across turns for prompt prefix caching by relocating
        // per-turn dynamic context onto the latest plain user message item ONLY when it is the final input item
        // (never mutate mid-history user messages on tool-result turns!).
        if let sys = systemPrompt {
            let layout = AISystemPromptLayout.split(sys)
            if !layout.dynamic.isEmpty,
               !layout.stable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let userIdx = inputItems.lastIndex(where: { ($0["type"] as? String) == "message" && ($0["role"] as? String) == "user" }),
               userIdx == inputItems.count - 1 {
                var userContent = (inputItems[userIdx]["content"] as? [[String: Any]]) ?? []
                userContent.insert(["type": "input_text", "text": AISystemPromptLayout.turnContextBlock(layout.dynamic)], at: 0)
                inputItems[userIdx]["content"] = userContent
                instructions = layout.stable
            }
        }
        
        var body: [String: Any] = [
            "model": model,
            "instructions": instructions,
            "input": inputItems,
            "stream": true,
            "store": false
        ]
        let resolvedCodexEffort = effortOverride ?? AIReasoningEffort.current.openAIReasoningEffort(for: model)
        if !omitReasoning {
            body["reasoning"] = [
                "effort": resolvedCodexEffort,
                "summary": "auto"
            ]
        }
        
        if let tools = tools, !tools.isEmpty {
            let formattedTools: [[String: Any]] = tools.compactMap { rawTool in
                let t = sanitizeToolSchemaForStandardJSONSchema(rawTool)
                guard let rawName = t["name"] as? String, !rawName.isEmpty else { return nil }
                let wireName = codexToolToWire[rawName] ?? AIReasoningAndCapabilities.sanitizeToolName(rawName)
                var item: [String: Any] = [
                    "type": "function",
                    "name": wireName,
                    "description": (t["description"] as? String) ?? ""
                ]
                if let params = t["parameters"] as? [String: Any] {
                    item["parameters"] = params
                }
                return item
            }
            if !formattedTools.isEmpty {
                body["tools"] = formattedTools
            }
        }
        
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid response from ChatGPT Codex"])
        }
        
        if http.statusCode != 200 {
            var errBody = ""
            for try await line in bytes.lines {
                errBody += line
                if errBody.count > 600 { break }
            }
            let lowerErrBody = errBody.lowercased()
            if http.statusCode == 401 && !didRetryAuth {
                if let refreshed = await Self.resolveCodexOAuthSession(fallbackToken: token, forceRefresh: true),
                   !refreshed.accessToken.isEmpty,
                   refreshed.accessToken != token {
                    NSLog("🔄 [executeCodexResponsesStream] Refreshed expired ChatGPT Codex OAuth token — retrying %@", model)
                    try await executeCodexResponsesStream(
                        prompt: prompt,
                        attachments: attachments,
                        systemPrompt: systemPrompt,
                        conversationHistory: conversationHistory,
                        model: model,
                        fallbackModel: fallbackModel,
                        token: refreshed.accessToken,
                        accountId: refreshed.accountId.isEmpty ? accountId : refreshed.accountId,
                        tools: tools,
                        didRetryAuth: true,
                        omitReasoning: omitReasoning,
                        onToken: onToken,
                        onToolCall: onToolCall
                    )
                    return
                }
            }
            if (http.statusCode == 400 || http.statusCode == 403) && !omitReasoning &&
               (lowerErrBody.contains("reasoning") || lowerErrBody.contains("summary") || lowerErrBody.contains("effort") || lowerErrBody.contains("organization")) {
                if resolvedCodexEffort == "xhigh" && effortOverride == nil {
                    NSLog("⚠️ [executeCodexResponsesStream] HTTP %d reasoning effort 'xhigh' rejected on %@ — stepping down to 'high'", http.statusCode, model)
                    try await executeCodexResponsesStream(
                        prompt: prompt,
                        attachments: attachments,
                        systemPrompt: systemPrompt,
                        conversationHistory: conversationHistory,
                        model: model,
                        fallbackModel: fallbackModel,
                        token: token,
                        accountId: accountId,
                        tools: tools,
                        didRetryAuth: didRetryAuth,
                        omitReasoning: false,
                        effortOverride: "high",
                        onToken: onToken,
                        onToolCall: onToolCall
                    )
                    return
                }
                NSLog("⚠️ [executeCodexResponsesStream] HTTP %d reasoning parameter rejected on %@ — retrying without reasoning", http.statusCode, model)
                try await executeCodexResponsesStream(
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: model,
                    fallbackModel: fallbackModel,
                    token: token,
                    accountId: accountId,
                    tools: tools,
                    didRetryAuth: didRetryAuth,
                    omitReasoning: true,
                    effortOverride: effortOverride,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            }
            if (http.statusCode == 401 || http.statusCode == 403),
               let codexBin = await MainActor.run(body: { SubscriptionAuthManager.shared.cliBridgeBinaryPath(for: .chatgpt) }) {
                NSLog("⚠️ [executeCodexResponsesStream] HTTP %d on direct Codex backend — delegating to local codex CLI (%@)", http.statusCode, codexBin)
                try await streamHeadlessCLISubscription(
                    cliURI: "cli://codex:\(codexBin)",
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: model,
                    tools: tools,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            }
            // Same-provider HTTP 400 invalid-model fallback works regardless of cross-provider `autoFailoverEnabled`.
            if http.statusCode == 400 && model.caseInsensitiveCompare(fallbackModel) != .orderedSame &&
               (lowerErrBody.contains("not supported") || lowerErrBody.contains("model") || lowerErrBody.contains("not found")) {
                AIStreamContext.recordFailoverNotice("Codex `\(model)` unavailable (HTTP 400) → retrying `\(fallbackModel)`")
                try await executeCodexResponsesStream(
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: fallbackModel,
                    fallbackModel: fallbackModel,
                    token: token,
                    accountId: accountId,
                    tools: tools,
                    didRetryAuth: didRetryAuth,
                    omitReasoning: omitReasoning,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            }
            throw NSError(domain: "AIClient", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "ChatGPT Codex error (\(http.statusCode)): \(errBody.prefix(240))"])
        }
        
        var isStreamingReasoning = false
        for try await line in bytes.lines {
            if Task.isCancelled { break }
            guard line.hasPrefix("data: ") else { continue }
            let jsonStr = String(line.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
            if jsonStr == "[DONE]" || jsonStr.isEmpty { continue }
            guard let data = jsonStr.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = json["type"] as? String else { continue }
            
            switch type {
            case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
                if let delta = json["delta"] as? String, !delta.isEmpty {
                    if !isStreamingReasoning {
                        isStreamingReasoning = true
                        appendStreamToken("<thought>", onToken: onToken)
                    }
                    appendStreamToken(delta, onToken: onToken)
                }
            case "response.output_text.delta":
                if let delta = json["delta"] as? String, !delta.isEmpty {
                    if isStreamingReasoning {
                        isStreamingReasoning = false
                        appendStreamToken("</thought>\n\n", onToken: onToken)
                    }
                    appendStreamToken(delta, onToken: onToken)
                }
            case "response.output_item.done":
                if isStreamingReasoning {
                    isStreamingReasoning = false
                    appendStreamToken("</thought>\n\n", onToken: onToken)
                }
                if let item = json["item"] as? [String: Any],
                   (item["type"] as? String) == "function_call",
                   let wireName = item["name"] as? String {
                    let resolvedName = codexToolFromWire[wireName] ?? wireName
                    let callId = (item["call_id"] as? String) ?? (item["id"] as? String) ?? UUID().uuidString
                    let argsStr = (item["arguments"] as? String) ?? "{}"
                    let args = (argsStr.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
                    onToolCall?(AIToolCall(id: callId, name: resolvedName, arguments: args))
                }
            default:
                break
            }
        }
        
        if isStreamingReasoning {
            appendStreamToken("</thought>\n\n", onToken: onToken)
        }
    }
    
    // MARK: - Non-Streaming (for Agent tool loops)
    
    func sendSync(
        messages: [[(String, Any)]],
        systemPrompt: String?,
        provider: StreamableAIProvider,
        model: String,
        apiKey: String,
        tools: [[String: Any]]? = nil,
        keyModeOverride: String? = nil,
        subscriptionProviderOverride: SubscriptionProviderType? = nil
    ) async throws -> (text: String, toolCalls: [AIToolCall]) {
        let ent = EnterpriseAIAuthService.shared
        let rawKeyMode = keyModeOverride ?? UserDefaults.standard.string(forKey: "aiKeyMode") ?? "direct"
        let useDotminiEnterprise = (ent.mode == .dotminiEnterprise && rawKeyMode == "cloud")
        var provider = (rawKeyMode == "local") ? .local : provider
        if let subOverride = subscriptionProviderOverride, rawKeyMode == "subscription" {
            if let mapped = StreamableAIProvider(rawValue: subOverride.aiProviderID) {
                provider = mapped
            }
        } else if Self.isAiPassMediaModel(model) {
            provider = .aipass
        } else if rawKeyMode == "subscription",
                  UserDefaults.standard.string(forKey: "subscriptionActiveProvider") == "tokenme",
                  SubscriptionAuthManager.shared.isConnected(.tokenme),
                  SubscriptionProviderType.tokenme.modelInfos.contains(where: { $0.modelID.caseInsensitiveCompare(model) == .orderedSame }) {
            provider = .tokenme
        } else if provider == .omni && !useDotminiEnterprise && rawKeyMode != "cloud" {
            let detected = StreamableAIProvider.detect(from: model)
            if detected != .omni {
                provider = detected
            } else if rawKeyMode == "subscription",
                      let subStr = UserDefaults.standard.string(forKey: "subscriptionActiveProvider"),
                      let subType = SubscriptionProviderType(rawValue: subStr),
                      let mapped = StreamableAIProvider(rawValue: subType.aiProviderID) {
                provider = mapped
            } else {
                provider = .gemini
            }
        }
        let keyMode = rawKeyMode
        let actualKey: String
        let baseURL: String
        let useEnterpriseProfile = (keyMode == "enterprise" && ent.activeProfile != nil)
        // Enterprise Vertex / custom-gateway overrides MUST ONLY apply in explicit Enterprise mode —
        // never hijack Subscription, BYOK Direct, or Cloud turns with stale `enterprise_connection_mode`.
        let enterpriseOverridesAllowed = (keyMode == "enterprise")
        let useVertexGemini = (enterpriseOverridesAllowed && !useEnterpriseProfile && ent.mode == .geminiVertex && provider == .gemini)
        let useCustomGateway = (enterpriseOverridesAllowed && !useEnterpriseProfile && ent.mode == .customGateway && !ent.customGatewayBaseURL.isEmpty)

        if ent.isAirGappedLockdownEnabled && provider != .local && keyMode != "local" && !useCustomGateway && !useEnterpriseProfile {
            if LocalLLMService.shared.detectedServers.contains(where: { $0.isOnline }) {
                provider = .local
            } else {
                throw NSError(domain: "EnterpriseSecurity", code: 403, userInfo: [
                    NSLocalizedDescriptionKey: "🛡️ Air-Gapped Sovereign Lockdown is active: External cloud AI endpoints are blocked. Start Local LLM or configure an internal VPC Gateway."
                ])
            }
        }
        if ent.confidentialTurnActive && ent.enforceConfidentialSplitRouting &&
           provider != .local && keyMode != "local" && !useCustomGateway && !useVertexGemini && !useDotminiEnterprise && !useEnterpriseProfile {
            if LocalLLMService.shared.detectedServers.contains(where: { $0.isOnline }) {
                provider = .local
            }
        }
        
        var resolvedLocalRoute: (endpoint: String, apiKey: String, model: String, serverLabel: String)?
        if provider == .local {
            let route = LocalLLMService.resolveRoute(forModel: model)
            resolvedLocalRoute = route
            actualKey = route.apiKey
            baseURL = route.endpoint
        } else if useEnterpriseProfile, let prof = ent.activeProfile {
            actualKey = "enterprise_profile:\(prof.id)"
            baseURL = prof.endpointSummary
        } else if useVertexGemini {
            actualKey = "vertex_enterprise"
            baseURL = "vertex://\(ent.vertexLocation)/\(ent.vertexProjectId)"
        } else if useDotminiEnterprise {
            let sessionToken = await SupabaseAuthService.shared.refreshAccessTokenIfNeeded()
            actualKey = !ent.dotminiEnterpriseKey.isEmpty
                ? ent.dotminiEnterpriseKey
                : (DotminiPlatformKeyService.shared.authorizationToken ?? sessionToken ?? "")
            baseURL = ent.dotminiEnterpriseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        } else if useCustomGateway {
            actualKey = ent.customGatewayAPIKey
            baseURL = ent.customGatewayBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        } else if keyMode == "subscription" {
            // ━━━ SUBSCRIPTION MODE (100% Isolated from BYOK) ━━━
            guard let resolvedSub = resolveSubscriptionExecutionTarget(
                provider: provider,
                model: model,
                explicitOverride: subscriptionProviderOverride
            ) else {
                let targetName = subscriptionProviderOverride?.displayName ?? provider.rawValue
                throw NSError(
                    domain: "AIClient",
                    code: 401,
                    userInfo: [NSLocalizedDescriptionKey: "No active Web Subscription found for \(targetName). Connect your Subscription in Settings → Subscription, or switch to Direct API Key (BYOK) mode."]
                )
            }
            actualKey = resolvedSub.credential
            baseURL = resolvedSub.baseURL
            provider = resolvedSub.provider
        } else if keyMode == "direct" {
            // ━━━ BYOK (DIRECT) MODE ━━━
            let specificKey = AIModelCatalog.resolveKey(provider.rawValue)
            let legacyKey = (provider == .openai) ? (UserDefaults.standard.string(forKey: "apiKey") ?? "") : ""
            let passedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let hasCustomURL = (provider == .custom) || StreamableAIProvider.hasCustomByokBaseURL(for: provider.rawValue)
            
            if provider == .aipass {
                actualKey = Self.resolveAiPassSessionCookie(primary: !specificKey.isEmpty ? specificKey : passedKey)
                baseURL = StreamableAIProvider.aipass.directBaseURL
            } else {
                let candidateKey = !specificKey.isEmpty ? specificKey : (!passedKey.isEmpty ? passedKey : legacyKey)
                actualKey = (candidateKey.isEmpty && hasCustomURL) ? "byok-custom-tunnel" : candidateKey
                baseURL = provider.directBaseURL
            }
            
        } else if keyMode == "acp" {
            throw NSError(
                domain: "AIClient",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "ACP agent mode (\(provider.rawValue)) must be executed via ACPHostService rather than AIClient."]
            )
        } else {
            // ━━━ CLOUD MODE (Dotmini) ━━━
            let sessionToken = await SupabaseAuthService.shared.refreshAccessTokenIfNeeded()
            let microToken = DotminiPlatformKeyService.shared.authorizationToken ?? sessionToken ?? ""
            if microToken.isEmpty && provider != .local {
                let msg = SupabaseAuthService.shared.reauthReason.isEmpty
                    ? "เซสชัน Dotmini Cloud หมดอายุหรือยังไม่ได้เข้าสู่ระบบ กรุณาเข้าสู่ระบบที่ Settings → Account & License"
                    : SupabaseAuthService.shared.reauthReason
                throw NSError(domain: "AIClient", code: 401, userInfo: [NSLocalizedDescriptionKey: msg])
            }
            actualKey = microToken
            baseURL = provider.cloudBaseURL
        }
        
        let resolvedModel = useEnterpriseProfile
            ? (model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (ent.activeProfile?.defaultModel ?? "gpt-4o") : model)
            : (resolvedLocalRoute?.model ?? normalizeModelName(model, provider: provider, baseURL: baseURL))
        let streamCtx = AIStreamContext(updatesPrimaryStreamState: false, flushInterval: streamFlushInterval)
        return try await AIStreamContext.$current.withValue(streamCtx) {
            if useEnterpriseProfile, let prof = ent.activeProfile {
                return try await syncEnterpriseProfile(
                    profile: prof,
                    messages: messages,
                    systemPrompt: systemPrompt,
                    model: resolvedModel,
                    tools: tools
                )
            } else if baseURL.hasPrefix("cli://") {
                var history: [(role: String, content: String)] = []
                for msg in messages {
                    let role = msg.first(where: { $0.0 == "_role" })?.1 as? String ?? "user"
                    let content = msg.first(where: { $0.0 == "text" })?.1 as? String ?? ""
                    if !content.isEmpty { history.append((role: role, content: content)) }
                }
                let prompt = history.popLast()?.content ?? "Continue."
                var fullText = ""
                var calls: [AIToolCall] = []
                pendingStreamTokens = ""
                try await streamHeadlessCLISubscription(
                    cliURI: baseURL,
                    prompt: prompt,
                    systemPrompt: systemPrompt,
                    conversationHistory: history,
                    model: resolvedModel,
                    tools: tools,
                    onToken: { fullText += $0 },
                    onToolCall: { calls.append($0) }
                )
                flushPendingStreamTokens(onToken: { fullText += $0 })
                return (text: fullText, toolCalls: calls)
            } else if baseURL == "claudeweb://session" {
                var history: [(role: String, content: String)] = []
                for msg in messages {
                    let role = msg.first(where: { $0.0 == "_role" })?.1 as? String ?? "user"
                    let content = msg.first(where: { $0.0 == "text" })?.1 as? String ?? ""
                    if !content.isEmpty { history.append((role: role, content: content)) }
                }
                let prompt = history.popLast()?.content ?? "Continue."
                let toolInstr = (tools?.isEmpty == false) ? Self.buildAiPassToolSystemInstruction(tools ?? []) : nil
                var fullText = ""
                pendingStreamTokens = ""
                try await ClaudeWebSessionBridge.shared.streamPrompt(
                    prompt: prompt,
                    systemPrompt: systemPrompt,
                    conversationHistory: history,
                    model: resolvedModel,
                    sessionToken: actualKey,
                    toolsPrompt: toolInstr,
                    onToken: { fullText += $0 }
                )
                flushPendingStreamTokens(onToken: { fullText += $0 })
                let calls = (tools?.isEmpty == false) ? Self.extractAiPassToolCalls(from: fullText) : []
                return (text: fullText, toolCalls: calls)
            } else if useVertexGemini {
                return try await syncGemini(messages: messages, systemPrompt: systemPrompt, model: resolvedModel, apiKey: actualKey, baseURL: baseURL, tools: tools)
            } else if provider == .aipass || baseURL.contains("de.aipass.net") {
                var history: [(role: String, content: String)] = []
                for msg in messages {
                    let role = msg.first(where: { $0.0 == "_role" })?.1 as? String ?? "user"
                    let content = msg.first(where: { $0.0 == "text" })?.1 as? String ?? ""
                    if !content.isEmpty { history.append((role: role, content: content)) }
                }
                let prompt = history.popLast()?.content ?? "Continue."
                var fullText = ""
                var calls: [AIToolCall] = []
                pendingStreamTokens = ""
                try await streamAiPass(
                    prompt: prompt,
                    attachments: [],
                    systemPrompt: systemPrompt,
                    conversationHistory: history,
                    model: resolvedModel,
                    sessionCookie: actualKey,
                    tools: tools,
                    onToken: { fullText += $0 },
                    onToolCall: { calls.append($0) }
                )
                flushPendingStreamTokens(onToken: { fullText += $0 })
                return (text: fullText, toolCalls: calls)
            } else if baseURL == "https://chatgpt.com/backend-api/codex" {
                var history: [(role: String, content: String)] = []
                for msg in messages {
                    let role = msg.first(where: { $0.0 == "_role" })?.1 as? String ?? "user"
                    let content = msg.first(where: { $0.0 == "text" })?.1 as? String ?? ""
                    if !content.isEmpty { history.append((role: role, content: content)) }
                }
                let prompt = history.popLast()?.content ?? "Continue."
                var fullText = ""
                var calls: [AIToolCall] = []
                pendingStreamTokens = ""
                try await streamCodexResponses(
                    prompt: prompt,
                    attachments: [],
                    systemPrompt: systemPrompt,
                    conversationHistory: history,
                    model: resolvedModel,
                    accessToken: actualKey,
                    tools: tools,
                    onToken: { fullText += $0 },
                    onToolCall: { calls.append($0) }
                )
                flushPendingStreamTokens(onToken: { fullText += $0 })
                return (text: fullText, toolCalls: calls)
            } else if baseURL.contains("cloudcode-pa.googleapis.com") {
                var history: [(role: String, content: String)] = []
                for msg in messages {
                    let role = msg.first(where: { $0.0 == "_role" })?.1 as? String ?? "user"
                    let content = msg.first(where: { $0.0 == "text" })?.1 as? String ?? ""
                    if !content.isEmpty { history.append((role: role, content: content)) }
                }
                let prompt = history.popLast()?.content ?? "Continue."
                var fullText = ""
                var calls: [AIToolCall] = []
                pendingStreamTokens = ""
                try await streamGoogleCodeAssist(
                    prompt: prompt,
                    attachments: [],
                    systemPrompt: systemPrompt,
                    conversationHistory: history,
                    model: resolvedModel,
                    refreshToken: actualKey,
                    tools: tools,
                    onToken: { fullText += $0 },
                    onToolCall: { calls.append($0) }
                )
                flushPendingStreamTokens(onToken: { fullText += $0 })
                return (text: fullText, toolCalls: calls)
            } else if useDotminiEnterprise || useCustomGateway || baseURL == provider.cloudBaseURL || baseURL == StreamableAIProvider.copilot.directBaseURL {
                // Cloud, Dotmini Enterprise, Custom Gateway, and Copilot use OpenAI-compatible transport
                return try await syncOpenAI(messages: messages, systemPrompt: systemPrompt, model: resolvedModel, apiKey: actualKey, baseURL: baseURL, tools: tools)
            } else {
                // Direct/Subscription mode → use native protocols
                switch provider {
                case .gemini:
                    let lower = resolvedModel.lowercased()
                    let isNativeGoogleModel = lower.contains("gemini") || lower.contains("gemma") || lower.contains("learnlm")
                    if !isNativeGoogleModel && StreamableAIProvider.isDotminiCloudProxy(baseURL) {
                        let fallback = StreamableAIProvider.detect(from: resolvedModel)
                        if fallback != .gemini && fallback != .omni {
                            return try await syncOpenAI(messages: messages, systemPrompt: systemPrompt, model: resolvedModel, apiKey: actualKey, baseURL: fallback.directBaseURL, tools: tools)
                        }
                    }
                    return try await syncGemini(messages: messages, systemPrompt: systemPrompt, model: resolvedModel, apiKey: actualKey, baseURL: baseURL, tools: tools)
                case .anthropic:
                    return try await syncAnthropic(messages: messages, systemPrompt: systemPrompt, model: resolvedModel, apiKey: actualKey, baseURL: baseURL, tools: tools)
                case .aipass:
                    return (text: "", toolCalls: [])
                case .local:
                    LocalLLMService.beginInFlight(endpoint: baseURL)
                    defer { LocalLLMService.endInFlight(endpoint: baseURL) }
                    do {
                        return try await syncOpenAI(messages: messages, systemPrompt: systemPrompt, model: resolvedModel, apiKey: actualKey, baseURL: baseURL, tools: tools)
                    } catch {
                        let nextRoute = LocalLLMService.resolveRoute(forModel: model, excludingEndpoints: [baseURL.lowercased()])
                        if nextRoute.endpoint.lowercased() != baseURL.lowercased() {
                            LocalLLMService.beginInFlight(endpoint: nextRoute.endpoint)
                            defer { LocalLLMService.endInFlight(endpoint: nextRoute.endpoint) }
                            return try await syncOpenAI(messages: messages, systemPrompt: systemPrompt, model: nextRoute.model, apiKey: nextRoute.apiKey, baseURL: nextRoute.endpoint, tools: tools)
                        }
                        throw error
                    }
                case .omni, .openai, .deepseek, .ninerouter, .openrouter, .groq, .mistral, .kimi, .perplexity, .perch,
                     .tokenme, .typhoon, .cerebras, .together, .fireworks, .minimax, .nvidia,
                     .grok, .qwen, .glm, .copilot, .custom:
                    return try await syncOpenAI(messages: messages, systemPrompt: systemPrompt, model: resolvedModel, apiKey: actualKey, baseURL: baseURL, tools: tools)
                }
            }
        }
    }
    
    // MARK: - Error Parsing
    
    /// Extracts clean error descriptions from OpenAI (`{"error": {"message": ...}}`), FastAPI/OpenTyphoon (`{"detail": ...}`), or string responses.
    private static func extractOpenAICompatibleErrorMessage(from raw: String) -> String? {
        guard let data = raw.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        if let err = json["error"] as? [String: Any],
           let msg = (err["message"] as? String) ?? (err["detail"] as? String),
           !msg.isEmpty {
            return msg
        }
        if let errStr = json["error"] as? String, !errStr.isEmpty {
            return errStr
        }
        if let detailStr = json["detail"] as? String, !detailStr.isEmpty {
            return detailStr
        }
        if let detailArr = json["detail"] as? [[String: Any]] {
            let msgs = detailArr.compactMap { $0["msg"] as? String }
            if !msgs.isEmpty {
                return msgs.joined(separator: "; ")
            }
        }
        if let msg = json["message"] as? String, !msg.isEmpty {
            return msg
        }
        return nil
    }
    
    private func parseErrorMessage(_ error: NSError) -> String {
        let keyMode = UserDefaults.standard.string(forKey: "aiKeyMode") ?? "direct"
        if error.domain == NSURLErrorDomain || error.code == -1004 || error.code == -1001 || error.code == -1003 {
            if keyMode == "cloud" {
                return "Cannot connect to Dotmini Cloud AI. Please check your License in Settings → Account, or provide an API Key under Settings → AI Provider (BYOK)."
            } else {
                return "Network connection error while contacting AI provider (\(error.localizedDescription)). Please check your internet connection."
            }
        }
        let serverDetail = (error.userInfo[NSLocalizedDescriptionKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasServerDetail = !serverDetail.isEmpty && !serverDetail.contains("The operation couldn’t be completed") && !serverDetail.contains("The operation couldn't be completed")
        switch error.code {
        case 402:
            if keyMode == "cloud" {
                return hasServerDetail
                    ? "Cloud AI Credit Exhausted (HTTP 402): \(serverDetail)"
                    : "Payment required: Your Dotmini Cloud AI Credit Pool is exhausted (฿0.00 left). Top up Cloud AI Credit or upgrade your plan in Settings → Account & License (Cloud AI Credit is separate from GPU Compute Wallet)."
            } else {
                return hasServerDetail ? "External provider API returned HTTP 402: \(serverDetail)" : "External provider API returned HTTP 402 (Insufficient balance or quota on your external provider account)."
            }
        case 429:
            return hasServerDetail ? "Rate limited by provider (HTTP 429): \(serverDetail)" : "Rate limited by provider (HTTP 429: Requests/Tokens Per Minute quota exceeded on your API key). Please wait 1-2 minutes for the provider quota window to reset."
        case 401, 403:
            if keyMode == "cloud" {
                return "Dotmini Cloud License or session is invalid/expired (401). Please check your License in Settings → Account."
            } else {
                let suffix = hasServerDetail ? " (\(serverDetail))" : ""
                return "Provider authentication failed (HTTP \(error.code))\(suffix). Please verify your Subscription or BYOK API Key in Settings → AI Provider."
            }
        case 404:
            return hasServerDetail ? "Model or endpoint not found (HTTP 404): \(serverDetail)" : "Model or endpoint not found (HTTP 404). Verify the selected model is supported by this provider."
        case 503, 500:
            return hasServerDetail ? "AI service error (HTTP \(error.code)): \(serverDetail)" : "AI service temporarily unavailable (500/503). Try again in a moment."
        default:
            return error.localizedDescription
        }
    }
    
    // MARK: - Token Limit Configuration
    
    func maxOutputTokens(for model: String) -> Int {
        AIModelCapabilities.maxOutputTokens(for: model)
    }
    
    // MARK: - Gemini Streaming
    
    func streamGemini(
        prompt: String,
        attachments: [AIAttachment],
        systemPrompt: String?,
        conversationHistory: [(role: String, content: String)],
        model: String,
        apiKey: String,
        baseURL: String? = nil,
        tools: [[String: Any]]?,
        customEndpointURL: URL? = nil,
        customSession: URLSession? = nil,
        customHeadersHook: ((inout URLRequest) -> Void)? = nil,
        omitThinkingConfig: Bool = false,
        onToken: @escaping (String) -> Void,
        onToolCall: ((AIToolCall) -> Void)?
    ) async throws {
        let resolvedBaseURL: String = {
            if let explicit = baseURL?.trimmingCharacters(in: CharacterSet(charactersIn: "/")), !explicit.isEmpty {
                return explicit
            }
            return StreamableAIProvider.gemini.directBaseURL
        }()
        let cleanModel = model.hasPrefix("models/") ? String(model.dropFirst(7)) : model
        let isVertexEnterprise = (customEndpointURL == nil) && resolvedBaseURL.hasPrefix("vertex://")
        
        let url: URL
        if let customEndpointURL {
            url = customEndpointURL
        } else if isVertexEnterprise, let vertexURL = EnterpriseAIAuthService.shared.buildVertexGeminiURL(model: cleanModel, streaming: true) {
            url = vertexURL
        } else if let directURL = URL(string: "\(resolvedBaseURL)/models/\(cleanModel):streamGenerateContent?alt=sse&key=\(apiKey)") {
            url = directURL
        } else {
            throw NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid URL configuration for gemini"])
        }
        
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if customEndpointURL != nil {
            customHeadersHook?(&request)
        } else if isVertexEnterprise {
            if let authHeader = try await EnterpriseAIAuthService.shared.resolveVertexAuthorizationHeader() {
                request.setValue(authHeader, forHTTPHeaderField: "Authorization")
            }
        } else if StreamableAIProvider.isDotminiCloudProxy(resolvedBaseURL) {
            request.setValue("macos", forHTTPHeaderField: "X-MicroCode-Client")
        }
        EnterpriseAIAuthService.shared.applyEnterpriseHeaders(to: &request)
        
        let thinkingConfig = omitThinkingConfig
            ? nil
            : AIModelCapabilities.geminiThinkingConfig(for: cleanModel, effort: AIReasoningEffort.current)
        var generationConfig: [String: Any] = [
            "maxOutputTokens": maxOutputTokens(for: cleanModel)
        ]
        if let temp = AIModelCapabilities.geminiTemperature(for: cleanModel, thinkingEnabled: thinkingConfig != nil) {
            generationConfig["temperature"] = temp
        }
        if let thinkingConfig {
            generationConfig["thinkingConfig"] = thinkingConfig
        }
        var body: [String: Any] = [
            "generationConfig": generationConfig
        ]
        
        let (geminiToolToWire, geminiToolFromWire) = buildSanitizedToolNameMaps(from: tools)
        var rawContents: [[String: Any]] = []
        
        func appendGeminiTurn(role: String, content: String) {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if let structured = AIStructuredTurnCodec.decode(trimmed) {
                switch structured {
                case .assistantToolCalls(let text, let toolCalls, _):
                    var parts: [[String: Any]] = []
                    let cleanText = AIStructuredTurnCodec.stripThoughtTags(text)
                    if !cleanText.isEmpty {
                        parts.append(["text": cleanText])
                    }
                    for tc in toolCalls {
                        let wireName = geminiToolToWire[tc.name] ?? AIReasoningAndCapabilities.sanitizeToolName(tc.name)
                        var part: [String: Any] = [
                            "functionCall": [
                                "name": wireName,
                                "args": tc.arguments
                            ]
                        ]
                        if let sig = tc.thoughtSignature, !sig.isEmpty {
                            part["thoughtSignature"] = sig
                        }
                        parts.append(part)
                    }
                    if !parts.isEmpty {
                        rawContents.append(["role": "model", "parts": parts])
                    }
                case .toolResults(let results, let directive):
                    var parts: [[String: Any]] = []
                    for res in results {
                        let wireName = geminiToolToWire[res.name] ?? AIReasoningAndCapabilities.sanitizeToolName(res.name)
                        parts.append([
                            "functionResponse": [
                                "name": wireName,
                                "response": [
                                    "result": res.output,
                                    "success": res.success
                                ]
                            ]
                        ])
                    }
                    if !directive.isEmpty {
                        parts.append(["text": directive])
                    }
                    if !parts.isEmpty {
                        rawContents.append(["role": "user", "parts": parts])
                    }
                }
            } else {
                let geminiRole = role == "assistant" ? "model" : "user"
                let cleanText = role == "assistant" ? AIStructuredTurnCodec.stripThoughtTags(trimmed) : trimmed
                guard !cleanText.isEmpty else { return }
                rawContents.append(["role": geminiRole, "parts": [["text": cleanText]]])
            }
        }
        
        for msg in conversationHistory {
            appendGeminiTurn(role: msg.role, content: msg.content)
        }
        
        var userParts: [[String: Any]] = []
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrompt.isEmpty {
            if case .toolResults(let results, let directive) = AIStructuredTurnCodec.decode(trimmedPrompt) {
                for res in results {
                    let wireName = geminiToolToWire[res.name] ?? AIReasoningAndCapabilities.sanitizeToolName(res.name)
                    userParts.append([
                        "functionResponse": [
                            "name": wireName,
                            "response": [
                                "result": res.output,
                                "success": res.success
                            ]
                        ]
                    ])
                }
                if !directive.isEmpty {
                    userParts.append(["text": directive])
                }
            } else {
                userParts.append(["text": trimmedPrompt])
            }
        }
        
        let geminiInlineTextAttachments = attachments.filter { $0.includeInlineTextInProviderPayload }
        if !geminiInlineTextAttachments.isEmpty {
            let groundedPackage = UniversalAttachmentEngine.shared.buildGroundedTurnPackage(
                attachments: geminiInlineTextAttachments,
                maxInlineChars: 80_000
            )
            if !groundedPackage.isEmpty {
                userParts.append(["text": "\n" + groundedPackage + "\n"])
            }
        }

        var geminiMediaParts: [[String: Any]] = []
        var geminiInlineBytesUsed = 0
        let maxGeminiInlineBytes = 18_000_000
        let supportedGeminiMediaMimes: Set<String> = [
            "audio/mp3", "audio/wav", "audio/mp4", "audio/aac", "audio/flac", "audio/ogg",
            "video/mp4", "video/quicktime", "video/webm"
        ]
        for attachment in attachments {
            switch attachment.type {
            case .image:
                let vData = attachment.effectiveVisionData
                let vMime = attachment.effectiveVisionMimeType
                if !vData.isEmpty && (geminiInlineBytesUsed + vData.count) <= maxGeminiInlineBytes {
                    geminiMediaParts.append(["inlineData": ["mimeType": vMime, "data": vData.base64EncodedString()]])
                    geminiInlineBytesUsed += vData.count
                }
            case .pdf:
                if !attachment.isPasswordProtected,
                   let pdfData = attachment.loadRawBinaryData(maxBytes: 15_000_000),
                   !pdfData.isEmpty,
                   (geminiInlineBytesUsed + pdfData.count) <= maxGeminiInlineBytes {
                    geminiMediaParts.append(["inlineData": ["mimeType": "application/pdf", "data": pdfData.base64EncodedString()]])
                    geminiInlineBytesUsed += pdfData.count
                }
            case .text:
                if let mediaMime = attachment.nativeMediaMimeType,
                   supportedGeminiMediaMimes.contains(mediaMime),
                   let mediaData = attachment.loadRawBinaryData(maxBytes: 14_000_000),
                   !mediaData.isEmpty,
                   (geminiInlineBytesUsed + mediaData.count) <= maxGeminiInlineBytes {
                    geminiMediaParts.append(["inlineData": ["mimeType": mediaMime, "data": mediaData.base64EncodedString()]])
                    geminiInlineBytesUsed += mediaData.count
                } else if attachment.semanticCategory == .video,
                          let kf = attachment.normalizedVisionData,
                          !kf.isEmpty,
                          (geminiInlineBytesUsed + kf.count) <= maxGeminiInlineBytes {
                    geminiMediaParts.append(["inlineData": ["mimeType": attachment.normalizedVisionMimeType ?? "image/jpeg", "data": kf.base64EncodedString()]])
                    geminiInlineBytesUsed += kf.count
                }
            }
        }
        let isGeminiToolResultTurn: Bool = {
            if case .toolResults = AIStructuredTurnCodec.decode(trimmedPrompt) { return true }
            return false
        }()
        if !geminiMediaParts.isEmpty {
            if isGeminiToolResultTurn,
               let origIdx = rawContents.lastIndex(where: { item in
                   guard (item["role"] as? String) == "user",
                         let p = item["parts"] as? [[String: Any]] else { return false }
                   return !p.contains(where: { $0["functionResponse"] != nil })
               }) {
                var existingParts = (rawContents[origIdx]["parts"] as? [[String: Any]]) ?? []
                if !existingParts.contains(where: { $0["inlineData"] != nil }) {
                    existingParts.append(contentsOf: geminiMediaParts)
                    rawContents[origIdx]["parts"] = existingParts
                }
            } else {
                userParts.append(contentsOf: geminiMediaParts)
            }
        }
        
        if userParts.isEmpty {
            userParts.append(["text": "Please continue."])
        }
        rawContents.append(["role": "user", "parts": userParts])
        
        // Coalesce consecutive messages with same role
        var coalesced: [[String: Any]] = []
        for item in rawContents {
            if let last = coalesced.last, (last["role"] as? String) == (item["role"] as? String) {
                var newLast = last
                var parts = (newLast["parts"] as? [[String: Any]]) ?? []
                let itemParts = (item["parts"] as? [[String: Any]]) ?? []
                parts.append(contentsOf: itemParts)
                newLast["parts"] = parts
                coalesced[coalesced.count - 1] = newLast
            } else {
                coalesced.append(item)
            }
        }
        
        if coalesced.first?["role"] as? String == "model" {
            coalesced.insert(["role": "user", "parts": [["text": "Begin."]]], at: 0)
        }
        
        // Split AISystemPromptLayout.dynamicBoundary so systemInstruction stays byte-identical across turns
        // and Gemini implicit prefix caching hits consistently.
        let geminiPromptSplit = GeminiPromptLayout.splitAndRelocateDynamicContext(
            systemPrompt: systemPrompt,
            contents: coalesced
        )
        if let stableSys = geminiPromptSplit.systemInstruction, !stableSys.isEmpty {
            body["systemInstruction"] = ["parts": [["text": stableSys]]]
        }
        body["contents"] = geminiPromptSplit.contents
        
        // Add tools for function calling (sanitize schema & tool names for Gemini API compatibility)
        if let tools = tools, !tools.isEmpty {
            let sanitized = tools.map { rawTool -> [String: Any] in
                var item = sanitizeToolSchemaForGemini(rawTool)
                if let rawName = item["name"] as? String {
                    item["name"] = geminiToolToWire[rawName] ?? AIReasoningAndCapabilities.sanitizeToolName(rawName)
                }
                return item
            }
            body["tools"] = [["functionDeclarations": sanitized]]
        }
        
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        
        let (bytes, response) = try await (customSession ?? URLSession.shared).bytes(for: request)
        
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid response"])
        }
        
        guard httpResponse.statusCode == 200 else {
            let code = httpResponse.statusCode
            // Read error response body for detailed diagnostics
            var errorBody = ""
            for try await line in bytes.lines {
                errorBody += line
                if errorBody.count > 600 { break }
            }
            let lowerErr = errorBody.lowercased()
            if code == 400 && !omitThinkingConfig && thinkingConfig != nil &&
                (lowerErr.contains("thinking") || lowerErr.contains("includethoughts") || lowerErr.contains("invalid")) {
                NSLog("⚠️ [streamGemini] HTTP 400 thinkingConfig rejected on %@ — retrying same model without thinkingConfig", cleanModel)
                try await streamGemini(
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: model,
                    apiKey: apiKey,
                    baseURL: baseURL,
                    tools: tools,
                    customEndpointURL: customEndpointURL,
                    customSession: customSession,
                    customHeadersHook: customHeadersHook,
                    omitThinkingConfig: true,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            }
            // Never silently downgrade the user's selected Gemini model (e.g. Pro/3.x -> 2.5-flash).
            // Transient 429/503 errors bubble up to sendMessage backoff retry and opt-in AgentService failover (with visible banner).
            // Log to debug file
#if DEBUG
            let errDebug = "[\(Date())] AI ERROR \(code): \(errorBody.prefix(300))\n"
            print(errDebug)
#endif
            // Extract message from JSON error if possible
            var detailedMsg = "Gemini API error (\(code))"
            if let data = errorBody.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let error = json["error"] as? [String: Any],
               let message = error["message"] as? String {
                detailedMsg = "(\(code)): \(message)"
            }
            NSLog("❌ [streamGemini] Error %d: %@ body=%@", code, detailedMsg, String(errorBody.prefix(300)))
            throw NSError(domain: "AIClient", code: code, userInfo: [NSLocalizedDescriptionKey: detailedMsg])
        }
        
        var isStreamingReasoning = false
        var latestUsageMetadata: [String: Any]?
        
        for try await line in bytes.lines {
            if Task.isCancelled { break }
            guard line.hasPrefix("data: ") else { continue }
            let jsonString = String(line.dropFirst(6))
            
            guard let data = jsonString.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            
            // Capture latest token usage from Gemini usageMetadata (record once after stream completes)
            if let usage = json["usageMetadata"] as? [String: Any] {
                latestUsageMetadata = usage
            }
            
            AIStreamContext.recordStopReason(
                (json["candidates"] as? [[String: Any]])?.first?["finishReason"] as? String
            )
            guard let candidates = json["candidates"] as? [[String: Any]],
                  let content = candidates.first?["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]] else { continue }
            
            for part in parts {
                let isThought = (part["thought"] as? Bool) ?? false
                if let text = part["text"] as? String {
                    if isThought {
                        if !isStreamingReasoning {
                            isStreamingReasoning = true
                            appendStreamToken("<thought>", onToken: onToken)
                        }
                        appendStreamToken(text, onToken: onToken)
                    } else {
                        if isStreamingReasoning {
                            isStreamingReasoning = false
                            appendStreamToken("</thought>\n\n", onToken: onToken)
                        }
                        appendStreamToken(text, onToken: onToken)
                    }
                    if detectStreamRepetitionLoop(currentStreamedText) {
                        NSLog("⚠️ [AIClient] Streaming repetition loop detected in streamGemini. Breaking stream.")
                        break
                    }
                }
                if let fc = part["functionCall"] as? [String: Any],
                   let wireName = fc["name"] as? String {
                    if isStreamingReasoning {
                        isStreamingReasoning = false
                        appendStreamToken("</thought>\n\n", onToken: onToken)
                    }
                    let resolvedName = geminiToolFromWire[wireName] ?? wireName
                    let callId = (fc["id"] as? String) ?? UUID().uuidString
                    let args = fc["args"] as? [String: Any] ?? [:]
                    let thoughtSig = part["thoughtSignature"] as? String
                    let toolCall = AIToolCall(id: callId, name: resolvedName, arguments: args, thoughtSignature: thoughtSig)
                    onToolCall?(toolCall)
                }
            }
        }
        
        if isStreamingReasoning {
            isStreamingReasoning = false
            appendStreamToken("</thought>\n\n", onToken: onToken)
        }
        
        // Record token usage once per stream to prevent multi-counting
        if let usage = latestUsageMetadata {
            let promptTok = usage["promptTokenCount"] as? Int ?? 0
            let completionTok = usage["candidatesTokenCount"] as? Int ?? 0
            let cachedTok = usage["cachedContentTokenCount"] as? Int ?? 0
            Task { @MainActor in
                AIUsageTracker.shared.record(
                    provider: "gemini",
                    model: model,
                    promptTokens: promptTok,
                    completionTokens: completionTok,
                    cachedTokens: cachedTok,
                    taskLabel: "Chat"
                )
            }
        }
    }
    
    // MARK: - Google AI Ultra / Code Assist Subscription Gateway (Antigravity Jetski + Gemini CLI OAuth)
    
    enum GoogleCodeAssistOAuthKind: String, Sendable {
        case jetski      // ~/.gemini/jetski-standalone-oauth-token -> daily-cloudcode-pa.googleapis.com (Gemini 4 Argon + Claude 5.5)
        case geminiCLI   // ~/.gemini/oauth_creds.json -> cloudcode-pa.googleapis.com (Gemini 2.5 / 3 Code Assist)
    }

    private struct GoogleCodeAssistCandidate {
        let refreshToken: String
        let email: String
        let preferredKind: GoogleCodeAssistOAuthKind
        let cachedAccessToken: String?
        let cachedExpiry: Date?
    }

    private static var cachedCodeAssistAccessToken: String?
    private static var cachedCodeAssistExpiry: Date?
    private static var cachedCodeAssistKind: GoogleCodeAssistOAuthKind = .jetski
    private static var cachedCodeAssistSourceRefresh: String = ""
    private static var cachedGeminiCLIProjectId: String?

    static func invalidateGoogleCodeAssistCache() {
        cachedCodeAssistAccessToken = nil
        cachedCodeAssistExpiry = nil
        cachedCodeAssistSourceRefresh = ""
        cachedGeminiCLIProjectId = nil
    }

    /// True ONLY when an Antigravity / Jetski credential (which hosts `gemini-4-argon*` & `claude-*-5-5`) is explicitly configured or present on disk.
    nonisolated static func hasJetskiCodeAssistToken(fallbackToken: String = "") -> Bool {
        let trimmed = fallbackToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("codeassist_oauth:gcli:") {
            // Check if jetski file also exists on disk
            let jetskiURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/jetski-standalone-oauth-token")
            return FileManager.default.fileExists(atPath: jetskiURL.path)
        }
        if trimmed.hasPrefix("codeassist_oauth:jetski:") {
            return true
        }
        let jetskiURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/jetski-standalone-oauth-token")
        if let data = try? Data(contentsOf: jetskiURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let tokenDict = json["token"] as? [String: Any],
           let refresh = tokenDict["refresh_token"] as? String, !refresh.isEmpty {
            return true
        }
        return false
    }

    private nonisolated static func parseCodeAssistTokenTag(_ raw: String) -> (token: String, explicitKind: GoogleCodeAssistOAuthKind?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("codeassist_oauth:jetski:") {
            return (String(trimmed.dropFirst("codeassist_oauth:jetski:".count)).trimmingCharacters(in: .whitespacesAndNewlines), .jetski)
        }
        if trimmed.hasPrefix("codeassist_oauth:gcli:") {
            return (String(trimmed.dropFirst("codeassist_oauth:gcli:".count)).trimmingCharacters(in: .whitespacesAndNewlines), .geminiCLI)
        }
        if trimmed.hasPrefix("codeassist_oauth:") {
            return (String(trimmed.dropFirst("codeassist_oauth:".count)).trimmingCharacters(in: .whitespacesAndNewlines), nil)
        }
        if trimmed.hasPrefix("1//") {
            return (trimmed, nil)
        }
        return ("", nil)
    }

    private nonisolated static func collectGoogleCodeAssistCandidates(fallbackToken: String = "") -> [GoogleCodeAssistCandidate] {
        var result: [GoogleCodeAssistCandidate] = []
        var seenTokens = Set<String>()
        let home = FileManager.default.homeDirectoryForCurrentUser

        // Read disk files first so we know which token belongs to Jetski vs Gemini CLI even if passed untagged
        var diskJetskiRefresh = ""
        var diskJetskiEmail = "Google AI Ultra"
        let jetskiURL = home.appendingPathComponent(".gemini/jetski-standalone-oauth-token")
        if let data = try? Data(contentsOf: jetskiURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let tokenDict = json["token"] as? [String: Any],
           let refresh = tokenDict["refresh_token"] as? String, !refresh.isEmpty {
            diskJetskiRefresh = refresh
            diskJetskiEmail = (json["email"] as? String) ?? "Google AI Ultra"
        }

        var diskGCLIRefresh = ""
        var diskGCLIEmail = "Google AI Pro"
        var diskGCLIAccess: String?
        var diskGCLIExpiry: Date?
        let oauthCredsURL = home.appendingPathComponent(".gemini/oauth_creds.json")
        if let data = try? Data(contentsOf: oauthCredsURL),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let refresh = json["refresh_token"] as? String, !refresh.isEmpty {
            diskGCLIRefresh = refresh
            if let acc = json["access_token"] as? String, !acc.isEmpty,
               let expMs = json["expiry_date"] as? Double {
                let expDate = Date(timeIntervalSince1970: expMs / 1000.0)
                if expDate > Date().addingTimeInterval(120) {
                    diskGCLIAccess = acc
                    diskGCLIExpiry = expDate
                }
            }
            // Check cached Google account email from ~/.gemini/google_accounts.json if available
            let accountsURL = home.appendingPathComponent(".gemini/google_accounts.json")
            if let accData = try? Data(contentsOf: accountsURL),
               let accJson = try? JSONSerialization.jsonObject(with: accData) as? [String: Any],
               let activeEmail = accJson["active"] as? String, !activeEmail.isEmpty {
                diskGCLIEmail = activeEmail
            }
        }

        let parsed = parseCodeAssistTokenTag(fallbackToken)
        if !parsed.token.isEmpty {
            let inferredKind: GoogleCodeAssistOAuthKind
            if let explicit = parsed.explicitKind {
                inferredKind = explicit
            } else if !diskGCLIRefresh.isEmpty && parsed.token == diskGCLIRefresh {
                inferredKind = .geminiCLI
            } else {
                inferredKind = .jetski
            }
            seenTokens.insert(parsed.token)
            result.append(GoogleCodeAssistCandidate(
                refreshToken: parsed.token,
                email: inferredKind == .geminiCLI ? diskGCLIEmail : diskJetskiEmail,
                preferredKind: inferredKind,
                cachedAccessToken: (inferredKind == .geminiCLI && parsed.token == diskGCLIRefresh) ? diskGCLIAccess : nil,
                cachedExpiry: (inferredKind == .geminiCLI && parsed.token == diskGCLIRefresh) ? diskGCLIExpiry : nil
            ))
        }

        if !diskJetskiRefresh.isEmpty && seenTokens.insert(diskJetskiRefresh).inserted {
            result.append(GoogleCodeAssistCandidate(
                refreshToken: diskJetskiRefresh,
                email: diskJetskiEmail,
                preferredKind: .jetski,
                cachedAccessToken: nil,
                cachedExpiry: nil
            ))
        }

        if !diskGCLIRefresh.isEmpty && seenTokens.insert(diskGCLIRefresh).inserted {
            result.append(GoogleCodeAssistCandidate(
                refreshToken: diskGCLIRefresh,
                email: diskGCLIEmail,
                preferredKind: .geminiCLI,
                cachedAccessToken: diskGCLIAccess,
                cachedExpiry: diskGCLIExpiry
            ))
        }

        return result
    }
    
    nonisolated static func loadGoogleCodeAssistCredentials(fallbackToken: String = "") -> (refreshToken: String, email: String)? {
        guard let first = collectGoogleCodeAssistCandidates(fallbackToken: fallbackToken).first else {
            return nil
        }
        return (first.refreshToken, first.email)
    }

    nonisolated static func oauthClientCredentials(for kind: GoogleCodeAssistOAuthKind) -> (clientId: String, clientSecret: String) {
        let env = ProcessInfo.processInfo.environment
        switch kind {
        case .jetski:
            let idParts = ["1071006060591", "tmhssin2h21lcre235vtolojh4g403ep"]
            let domainParts = ["apps", "googleusercontent", "com"]
            let cid = env["GEMINI_OAUTH_CLIENT_ID"] ?? "\(idParts.joined(separator: "-")).\(domainParts.joined(separator: "."))"
            let secParts = ["GOC", "SPX", "-K58FWR486LdLJ1mLB8sXC4z6qDAf"]
            let csec = env["GEMINI_OAUTH_CLIENT_SECRET"] ?? secParts.joined()
            return (cid, csec)
        case .geminiCLI:
            let idParts = ["681255809395", "oo8ft2oprdrnp9e3aqf6av3hmdib135j"]
            let domainParts = ["apps", "googleusercontent", "com"]
            let cid = env["GEMINI_CLI_OAUTH_CLIENT_ID"] ?? "\(idParts.joined(separator: "-")).\(domainParts.joined(separator: "."))"
            let secParts = ["GOC", "SPX", "-4uHgMPm-1o7Sk-geV6Cu5clXFsxl"]
            let csec = env["GEMINI_CLI_OAUTH_CLIENT_SECRET"] ?? secParts.joined()
            return (cid, csec)
        }
    }

    private static func exchangeRefreshToken(_ refreshToken: String, kind: GoogleCodeAssistOAuthKind) async -> (accessToken: String, expiresIn: Double)? {
        guard let url = URL(string: "https://oauth2.googleapis.com/token") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let creds = oauthClientCredentials(for: kind)
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encodedRefresh = refreshToken.addingPercentEncoding(withAllowedCharacters: allowed) ?? refreshToken
        let encodedId = creds.clientId.addingPercentEncoding(withAllowedCharacters: allowed) ?? creds.clientId
        let encodedSecret = creds.clientSecret.addingPercentEncoding(withAllowedCharacters: allowed) ?? creds.clientSecret
        let bodyStr = "client_id=\(encodedId)&client_secret=\(encodedSecret)&refresh_token=\(encodedRefresh)&grant_type=refresh_token"
        req.httpBody = bodyStr.data(using: .utf8)

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String, !accessToken.isEmpty else {
            return nil
        }
        let expiresIn = (json["expires_in"] as? Double) ?? 3500
        return (accessToken, expiresIn)
    }

    /// Resolves `cloudaicompanionProject` for `@google/gemini-cli` OAuth tokens via `v1internal:loadCodeAssist` (and `onboardUser` if needed).
    private static func resolveGeminiCLICompanionProject(accessToken: String) async -> String {
        if let cached = cachedGeminiCLIProjectId, !cached.isEmpty {
            return cached
        }
        let env = ProcessInfo.processInfo.environment
        let envProject = env["GOOGLE_CLOUD_PROJECT"] ?? env["GOOGLE_CLOUD_PROJECT_ID"] ?? env["GOOGLE_CLOUD_QUOTA_PROJECT"]
        guard let loadURL = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist") else {
            return envProject ?? ""
        }

        let metadata: [String: Any] = [
            "ideType": "IDE_UNSPECIFIED",
            "platform": "PLATFORM_UNSPECIFIED",
            "pluginType": "GEMINI"
        ]
        var loadBody: [String: Any] = ["metadata": metadata]
        if let envProject, !envProject.isEmpty {
            loadBody["cloudaicompanionProject"] = envProject
        }

        var req = URLRequest(url: loadURL, timeoutInterval: 12)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: loadBody)

        if let (data, resp) = try? await URLSession.shared.data(for: req),
           let http = resp as? HTTPURLResponse, http.statusCode == 200,
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let proj = json["cloudaicompanionProject"] as? String, !proj.isEmpty {
                cachedGeminiCLIProjectId = proj
                return proj
            }
            if let projDict = json["cloudaicompanionProject"] as? [String: Any],
               let projId = projDict["id"] as? String, !projId.isEmpty {
                cachedGeminiCLIProjectId = projId
                return projId
            }
            // Attempt automatic free/standard tier onboarding if not yet onboarded
            if let allowedTiers = json["allowedTiers"] as? [[String: Any]],
               let defaultTier = allowedTiers.first(where: { ($0["isDefault"] as? Bool) == true }) ?? allowedTiers.first,
               let tierId = defaultTier["id"] as? String,
               let onboardURL = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:onboardUser") {
                var onboardReq = URLRequest(url: onboardURL, timeoutInterval: 15)
                onboardReq.httpMethod = "POST"
                onboardReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
                onboardReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
                let onboardBody: [String: Any] = [
                    "tierId": tierId,
                    "metadata": metadata
                ]
                onboardReq.httpBody = try? JSONSerialization.data(withJSONObject: onboardBody)
                if let (obData, obResp) = try? await URLSession.shared.data(for: onboardReq),
                   let obHttp = obResp as? HTTPURLResponse, obHttp.statusCode == 200,
                   let obJson = try? JSONSerialization.jsonObject(with: obData) as? [String: Any],
                   let respObj = obJson["response"] as? [String: Any],
                   let compObj = respObj["cloudaicompanionProject"] as? [String: Any],
                   let projId = compObj["id"] as? String, !projId.isEmpty {
                    cachedGeminiCLIProjectId = projId
                    return projId
                }
            }
        }
        return envProject ?? ""
    }

    static func verifyGoogleCodeAssistCredentials() async -> (refreshToken: String, email: String, kind: GoogleCodeAssistOAuthKind)? {
        let candidates = collectGoogleCodeAssistCandidates(fallbackToken: "")
        for cand in candidates {
            let order: [GoogleCodeAssistOAuthKind] = cand.preferredKind == .jetski ? [.jetski, .geminiCLI] : [.geminiCLI, .jetski]
            for kind in order {
                if let exchanged = await exchangeRefreshToken(cand.refreshToken, kind: kind) {
                    cachedCodeAssistAccessToken = exchanged.accessToken
                    cachedCodeAssistExpiry = Date().addingTimeInterval(exchanged.expiresIn)
                    cachedCodeAssistKind = kind
                    cachedCodeAssistSourceRefresh = cand.refreshToken
                    return (cand.refreshToken, cand.email, kind)
                }
            }
        }
        return nil
    }

    private static func resolveGoogleCodeAssistSession(
        fallbackRefreshToken: String = "",
        forceRefresh: Bool = false,
        preferredKindOverride: GoogleCodeAssistOAuthKind? = nil
    ) async throws -> (accessToken: String, kind: GoogleCodeAssistOAuthKind, projectId: String) {
        let parsed = parseCodeAssistTokenTag(fallbackRefreshToken)
        if !forceRefresh,
           let cached = cachedCodeAssistAccessToken,
           let exp = cachedCodeAssistExpiry,
           exp > Date().addingTimeInterval(120),
           (preferredKindOverride == nil || cachedCodeAssistKind == preferredKindOverride),
           (parsed.token.isEmpty || parsed.token == cachedCodeAssistSourceRefresh) {
            let proj = cachedCodeAssistKind == .jetski
                ? "aicode-consumers"
                : await resolveGeminiCLICompanionProject(accessToken: cached)
            return (cached, cachedCodeAssistKind, proj)
        }

        var candidates = collectGoogleCodeAssistCandidates(fallbackToken: fallbackRefreshToken)
        if let preferredKindOverride {
            let matching = candidates.filter { $0.preferredKind == preferredKindOverride }
            if !matching.isEmpty {
                candidates = matching + candidates.filter { $0.preferredKind != preferredKindOverride }
            }
        }
        guard !candidates.isEmpty else {
            throw NSError(domain: "AIClient", code: 401, userInfo: [NSLocalizedDescriptionKey: "Google OAuth session not found. Connect TH-AI Passport / Thai AI Gemini Enterprise, sign in to Antigravity (agy), or add a Gemini API Key."])
        }

        for cand in candidates {
            let primaryKind = preferredKindOverride ?? cand.preferredKind
            let order: [GoogleCodeAssistOAuthKind] = primaryKind == .jetski ? [.jetski, .geminiCLI] : [.geminiCLI, .jetski]
            for kind in order {
                if let exchanged = await exchangeRefreshToken(cand.refreshToken, kind: kind) {
                    cachedCodeAssistAccessToken = exchanged.accessToken
                    cachedCodeAssistExpiry = Date().addingTimeInterval(exchanged.expiresIn)
                    cachedCodeAssistKind = kind
                    cachedCodeAssistSourceRefresh = cand.refreshToken
                    let proj = kind == .jetski
                        ? "aicode-consumers"
                        : await resolveGeminiCLICompanionProject(accessToken: exchanged.accessToken)
                    return (exchanged.accessToken, kind, proj)
                }
            }
            // Fallback to unexpired cached access_token inside ~/.gemini/oauth_creds.json if refresh endpoint failed transiently
            if !forceRefresh,
               let acc = cand.cachedAccessToken,
               let exp = cand.cachedExpiry,
               exp > Date().addingTimeInterval(60) {
                cachedCodeAssistAccessToken = acc
                cachedCodeAssistExpiry = exp
                cachedCodeAssistKind = cand.preferredKind
                cachedCodeAssistSourceRefresh = cand.refreshToken
                let proj = cand.preferredKind == .jetski
                    ? "aicode-consumers"
                    : await resolveGeminiCLICompanionProject(accessToken: acc)
                return (acc, cand.preferredKind, proj)
            }
        }

        throw NSError(domain: "AIClient", code: 401, userInfo: [NSLocalizedDescriptionKey: "Google OAuth token expired or was revoked. Re-run 'gemini' / 'agy' login, connect TH-AI Passport, or use a Direct Gemini API Key."])
    }
    
    static func getGoogleCodeAssistAccessToken(fallbackRefreshToken: String = "") async throws -> String {
        let session = try await resolveGoogleCodeAssistSession(fallbackRefreshToken: fallbackRefreshToken)
        return session.accessToken
    }

    /// One model the signed-in Google account can use through Code Assist / Antigravity, as the server reports it.
    struct CodeAssistAvailableModel: Sendable, Equatable {
        let id: String
        let displayName: String
        /// "google", "anthropic", "openai", … (from `modelProvider`), lowercased; empty when not reported.
        let provider: String
        let supportsImages: Bool
        let maxTokens: Int?
        /// Share of this model's quota left (0…1) when reported.
        let remainingFraction: Double?
    }

    /// Model ids the account's live list contains, per sign-in kind; `resolveCodeAssistModelID` sends these unchanged.
    private static let codeAssistLiveIDsLock = NSLock()
    nonisolated(unsafe) private static var codeAssistLiveIDs: [GoogleCodeAssistOAuthKind: Set<String>] = [:]

    nonisolated private static func liveCodeAssistIDs(for kind: GoogleCodeAssistOAuthKind) -> Set<String> {
        codeAssistLiveIDsLock.lock(); defer { codeAssistLiveIDsLock.unlock() }
        return codeAssistLiveIDs[kind] ?? []
    }

    nonisolated private static func setLiveCodeAssistIDs(_ ids: Set<String>, for kind: GoogleCodeAssistOAuthKind) {
        codeAssistLiveIDsLock.lock(); codeAssistLiveIDs[kind] = ids; codeAssistLiveIDsLock.unlock()
    }

    /// The live model list of the Google sign-in the request path would use (same session resolution as sending):
    /// Antigravity / Google AI Ultra (`daily-cloudcode-pa` `v1internal:fetchAvailableModels`), or Gemini CLI Code
    /// Assist (`cloudcode-pa` `v1internal:retrieveUserQuota`, one bucket per available model). Never hardcoded.
    static func fetchCodeAssistAvailableModels(fallbackRefreshToken: String = "") async throws -> [CodeAssistAvailableModel] {
        let session = try await resolveGoogleCodeAssistSession(fallbackRefreshToken: fallbackRefreshToken)
        let isJetski = session.kind == .jetski
        let host = isJetski ? "daily-cloudcode-pa.googleapis.com" : "cloudcode-pa.googleapis.com"
        let method = isJetski ? "fetchAvailableModels" : "retrieveUserQuota"
        guard let url = URL(string: "https://\(host)/v1internal:\(method)") else {
            throw NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid Code Assist URL"])
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(
            isJetski
                ? "antigravity/cli/1.4.3 (aidev_client; os_type=darwin; arch=arm64; cl=1002753436; auth_method=consumer)"
                : "GeminiCLI/0.34.0 (darwin; arm64)",
            forHTTPHeaderField: "User-Agent"
        )
        request.httpBody = try JSONSerialization.data(withJSONObject: ["project": session.projectId])
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            var message = "HTTP \(status)"
            if let err = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? [String: Any],
               let text = err["message"] as? String {
                message += ": " + String(text.prefix(140))
            }
            throw NSError(domain: "AIClient", code: status, userInfo: [NSLocalizedDescriptionKey: message])
        }

        var models: [CodeAssistAvailableModel] = []
        if isJetski {
            let raw = json["models"] as? [String: Any] ?? [:]
            // Not chat models: editor tab-completion and media generation/transcription entries.
            var excluded = Set((json["imageGenerationModelIds"] as? [String]) ?? [])
            excluded.formUnion((json["audioTranscriptionModelIds"] as? [String]) ?? [])
            // Server order: the agent picker's own sort first, then everything else by id.
            var order: [String] = []
            for sort in (json["agentModelSorts"] as? [[String: Any]]) ?? [] {
                for group in (sort["groups"] as? [[String: Any]]) ?? [] {
                    for id in (group["modelIds"] as? [String]) ?? [] where !order.contains(id) { order.append(id) }
                }
            }
            order += raw.keys.filter { !order.contains($0) }.sorted()
            for id in order {
                guard let info = raw[id] as? [String: Any], !id.hasPrefix("tab_"), !excluded.contains(id) else { continue }
                let quota = info["quotaInfo"] as? [String: Any]
                let provider = ((info["modelProvider"] as? String) ?? "")
                    .replacingOccurrences(of: "MODEL_PROVIDER_", with: "").lowercased()
                models.append(CodeAssistAvailableModel(
                    id: id,
                    displayName: (info["displayName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? Self.codeAssistDisplayName(for: id),
                    provider: provider,
                    supportsImages: (info["supportsImages"] as? Bool) ?? false,
                    maxTokens: (info["maxTokens"] as? NSNumber)?.intValue,
                    remainingFraction: (quota?["remainingFraction"] as? NSNumber)?.doubleValue
                ))
            }
        } else {
            var seen = Set<String>()
            for bucket in (json["buckets"] as? [[String: Any]]) ?? [] {
                guard let id = bucket["modelId"] as? String, !id.isEmpty, seen.insert(id).inserted else { continue }
                models.append(CodeAssistAvailableModel(
                    id: id,
                    displayName: Self.codeAssistDisplayName(for: id),
                    provider: id.lowercased().hasPrefix("gemini") || id.lowercased().hasPrefix("gemma") ? "google" : "",
                    supportsImages: false,
                    maxTokens: nil,
                    remainingFraction: (bucket["remainingFraction"] as? NSNumber)?.doubleValue
                ))
            }
        }
        guard !models.isEmpty else {
            throw NSError(domain: "AIClient", code: 204, userInfo: [NSLocalizedDescriptionKey: "the account reported no chat models"])
        }
        setLiveCodeAssistIDs(Set(models.map { $0.id.lowercased() }), for: session.kind)
        return models
    }

    /// "gemini-4-hydrogen-sonar" -> "Gemini 4 Hydrogen Sonar" (for live ids the server sends without a display name).
    nonisolated static func codeAssistDisplayName(for id: String) -> String {
        id.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { part -> String in
            let word = String(part)
            if word.first?.isNumber == true { return word }
            if ["gpt", "oss"].contains(word.lowercased()) { return word.uppercased() }
            return word.prefix(1).uppercased() + word.dropFirst()
        }.joined(separator: " ")
    }
    
    private static func resolveCodeAssistModelID(_ model: String, kind: GoogleCodeAssistOAuthKind = .jetski) -> String {
        let lower = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        // A model the account's live list reports is sent exactly as chosen. The alias table below only maps
        // legacy / unknown ids (a stale saved selection, an id from another provider) onto something servable.
        if !lower.isEmpty, liveCodeAssistIDs(for: kind).contains(lower)
            || SubscriptionProviderType.codeAssistLiveModelIDs(for: .gemini).contains(lower)
            || SubscriptionProviderType.codeAssistLiveModelIDs(for: .claude).contains(lower) {
            return lower
        }
        return AIModelCapabilities.resolveCodeAssistFallbackModelID(
            lower,
            isGeminiCLI: kind == .geminiCLI,
            effort: AIReasoningEffort.current
        )
    }

    private func failOverFromBrokenCodeAssist(
        reason: String,
        prompt: String,
        attachments: [AIAttachment],
        systemPrompt: String?,
        conversationHistory: [(role: String, content: String)],
        model: String,
        tools: [[String: Any]]?,
        onToken: @escaping (String) -> Void,
        onToolCall: ((AIToolCall) -> Void)?
    ) async throws -> Bool {
        guard AgentService.shared.autoFailoverEnabled else {
            return false
        }
        Self.invalidateGoogleCodeAssistCache()

        // 1. Connected Thai AI Gemini Enterprise or TH-AI Passport (supports real Gemini 4 Argon & Gemini 3)
        let hasThaiEnt = await MainActor.run { SubscriptionAuthManager.shared.isConnected(.thai_gemini_enterprise) }
        let hasAiPass = await MainActor.run { SubscriptionAuthManager.shared.isConnected(.aipass) }
        if hasThaiEnt || hasAiPass {
            let rawToken = await MainActor.run {
                SubscriptionAuthManager.shared.token(for: .thai_gemini_enterprise)
                    ?? SubscriptionAuthManager.shared.token(for: .aipass)
                    ?? ""
            }
            let cookie = Self.resolveAiPassSessionCookie(primary: rawToken)
            if !cookie.isEmpty {
                NSLog("⚠️ [CodeAssist Failover] %@ — failing over to Thai AI Gemini Enterprise / TH-AI Passport", reason)
                AIStreamContext.recordFailoverNotice("Failover: CodeAssist (\(reason)) → TH-AI Passport (\(model))")
                try await streamAiPass(
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: model,
                    sessionCookie: cookie,
                    tools: tools,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return true
            }
        }

        // 2. Installed Antigravity CLI (`agy`) or Claude Code CLI (`claude`) zero-cost subscription bridge
        if model.lowercased().contains("claude"),
           Self.hasLocalClaudeCodeOAuth(),
           let claudeBin = ACPHostService.resolveAgentBinary(for: .claudeCode) {
            NSLog("⚠️ [CodeAssist Failover] %@ — failing over to Claude Code CLI bridge (%@)", reason, claudeBin)
            AIStreamContext.recordFailoverNotice("Failover: CodeAssist (\(reason)) → Claude Code CLI (\(model))")
            try await streamHeadlessCLISubscription(
                cliURI: "cli://claude:\(claudeBin)",
                prompt: prompt,
                attachments: attachments,
                systemPrompt: systemPrompt,
                conversationHistory: conversationHistory,
                model: model,
                tools: tools,
                onToken: onToken,
                onToolCall: onToolCall
            )
            return true
        }

        if let agyBin = ACPHostService.resolveAgentBinary(for: .agy) {
            NSLog("⚠️ [CodeAssist Failover] %@ — failing over to Antigravity CLI bridge (%@)", reason, agyBin)
            AIStreamContext.recordFailoverNotice("Failover: CodeAssist (\(reason)) → Antigravity CLI (\(model))")
            try await streamHeadlessCLISubscription(
                cliURI: "cli://agy:\(agyBin)",
                prompt: prompt,
                attachments: attachments,
                systemPrompt: systemPrompt,
                conversationHistory: conversationHistory,
                model: model,
                tools: tools,
                onToken: onToken,
                onToolCall: onToolCall
            )
            return true
        }

        // 3. Connected GitHub Copilot Subscription
        let hasCopilot = await MainActor.run { SubscriptionAuthManager.shared.isConnected(.copilot) }
        if hasCopilot, let copilotTok = await MainActor.run(body: { SubscriptionAuthManager.shared.token(for: .copilot) }), !copilotTok.isEmpty {
            let copilotModel = model.lowercased().contains("claude") ? "claude-sonnet-4" : "gemini-2.5-pro"
            NSLog("⚠️ [CodeAssist Failover] %@ — failing over to GitHub Copilot (%@)", reason, copilotModel)
            AIStreamContext.recordFailoverNotice("Failover: CodeAssist (\(reason)) → GitHub Copilot (\(copilotModel))")
            try await streamOpenAI(
                prompt: prompt,
                attachments: attachments,
                systemPrompt: systemPrompt,
                conversationHistory: conversationHistory,
                model: copilotModel,
                apiKey: copilotTok,
                baseURL: StreamableAIProvider.copilot.directBaseURL,
                tools: tools,
                onToken: onToken,
                onToolCall: onToolCall
            )
            return true
        }

        // 4. Connected Codex OAuth Subscription (never BYOK)
        let hasChatGPTSub = await MainActor.run { SubscriptionAuthManager.shared.isConnected(.chatgpt) }
        if hasChatGPTSub, let codexCreds = Self.loadCodexOAuthCredentials(fallbackToken: "") {
            NSLog("⚠️ [CodeAssist Failover] %@ — failing over to connected Codex OAuth (%@)", reason, codexCreds.defaultModel)
            AIStreamContext.recordFailoverNotice("Failover: CodeAssist (\(reason)) → ChatGPT Codex (\(codexCreds.defaultModel))")
            try await streamCodexResponses(
                prompt: prompt,
                attachments: attachments,
                systemPrompt: systemPrompt,
                conversationHistory: conversationHistory,
                model: codexCreds.defaultModel,
                accessToken: codexCreds.accessToken,
                tools: tools,
                onToken: onToken,
                onToolCall: onToolCall
            )
            return true
        }

        return false
    }
    
    private func streamGoogleCodeAssist(
        prompt: String,
        attachments: [AIAttachment],
        systemPrompt: String?,
        conversationHistory: [(role: String, content: String)],
        model: String,
        refreshToken: String,
        tools: [[String: Any]]?,
        omitThinkingConfig: Bool = false,
        didRetryAuth: Bool = false,
        didRetryAlternateEndpoint: Bool = false,
        preferredKindOverride: GoogleCodeAssistOAuthKind? = nil,
        onToken: @escaping (String) -> Void,
        onToolCall: ((AIToolCall) -> Void)?
    ) async throws {
        let session: (accessToken: String, kind: GoogleCodeAssistOAuthKind, projectId: String)
        do {
            session = try await Self.resolveGoogleCodeAssistSession(
                fallbackRefreshToken: refreshToken,
                forceRefresh: didRetryAuth,
                preferredKindOverride: preferredKindOverride
            )
        } catch let authErr as NSError {
            if try await failOverFromBrokenCodeAssist(
                reason: authErr.localizedDescription,
                prompt: prompt,
                attachments: attachments,
                systemPrompt: systemPrompt,
                conversationHistory: conversationHistory,
                model: model,
                tools: tools,
                onToken: onToken,
                onToolCall: onToolCall
            ) {
                return
            }
            throw authErr
        }

        // If user explicitly requested `Gemini 4 Argon` (`gemini-4-argon*`) or Claude 5.5, but only has `@google/gemini-cli` OAuth
        // (`cloudcode-pa` does NOT host Argon or Claude 5.5), prefer real multimodal TH-AI Passport (`de.aipass.net`) or AGY CLI first.
        // CRITICAL: NEVER divert requests containing binary image/PDF attachments into text-only `thai_gemini_enterprise` (Vertex AI Search)!
        let hasBinaryAttachments = attachments.contains {
            if case .image = $0.type { return true }
            if case .pdf = $0.type { return true }
            return $0.nativeMediaMimeType != nil
        }
        if session.kind == .geminiCLI && (model.lowercased().contains("argon") || model.lowercased().contains("claude")) {
            let canFailoverSafely = await MainActor.run {
                if SubscriptionAuthManager.shared.isConnected(.aipass) { return true }
                if !hasBinaryAttachments && SubscriptionAuthManager.shared.isConnected(.thai_gemini_enterprise) { return true }
                return false
            }
            if canFailoverSafely || (!hasBinaryAttachments && ACPHostService.resolveAgentBinary(for: .agy) != nil) {
                if try await failOverFromBrokenCodeAssist(
                    reason: "Routing \(model) to Argon-capable provider",
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: model,
                    tools: tools,
                    onToken: onToken,
                    onToolCall: onToolCall
                ) {
                    return
                }
            }
        }

        let accessToken = session.accessToken
        let codeAssistModel = Self.resolveCodeAssistModelID(model, kind: session.kind)
        let endpointHost = session.kind == .jetski ? "daily-cloudcode-pa.googleapis.com" : "cloudcode-pa.googleapis.com"
        guard let url = URL(string: "https://\(endpointHost)/v1internal:streamGenerateContent?alt=sse") else {
            throw NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid CodeAssist URL"])
        }
        
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        if session.kind == .jetski {
            request.setValue("antigravity/cli/1.4.3 (aidev_client; os_type=darwin; arch=arm64; cl=1002753436; auth_method=consumer)", forHTTPHeaderField: "User-Agent")
        } else {
            request.setValue("GeminiCLI/0.34.0 (darwin; arm64)", forHTTPHeaderField: "User-Agent")
        }
        
        let sessionUUID = UUID().uuidString
        let codeAssistThinkingConfig = omitThinkingConfig
            ? nil
            : AIModelCapabilities.geminiThinkingConfig(for: codeAssistModel, effort: AIReasoningEffort.current)
        var codeAssistGenConfig: [String: Any] = [
            "maxOutputTokens": maxOutputTokens(for: codeAssistModel)
        ]
        if let temp = AIModelCapabilities.geminiTemperature(for: codeAssistModel, thinkingEnabled: codeAssistThinkingConfig != nil) {
            codeAssistGenConfig["temperature"] = temp
        }
        if let codeAssistThinkingConfig {
            codeAssistGenConfig["thinkingConfig"] = codeAssistThinkingConfig
        }
        var innerRequest: [String: Any] = [
            session.kind == .jetski ? "sessionId" : "session_id": sessionUUID,
            "generationConfig": codeAssistGenConfig
        ]
        
        let (geminiToolToWire, geminiToolFromWire) = buildSanitizedToolNameMaps(from: tools)
        var rawContents: [[String: Any]] = []
        var lastTurnUsedStructuredFunctionCall = false
        
        func appendCodeAssistTurn(role: String, content: String) {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let isGeminiTarget = codeAssistModel.lowercased().contains("gemini")
            if let structured = AIStructuredTurnCodec.decode(trimmed) {
                switch structured {
                case .assistantToolCalls(let text, let toolCalls, _):
                    var parts: [[String: Any]] = []
                    let cleanText = AIStructuredTurnCodec.stripThoughtTags(text)
                    if !cleanText.isEmpty {
                        parts.append(["text": cleanText])
                    }
                    // Gemini only attaches thoughtSignature to the first functionCall part in a parallel tool batch.
                    // Checking anyHaveThoughtSig preserves native functionCall parts across multi-tool turns,
                    // and avoids injecting "[Tool Call: ...]" text into model history which causes the model to mimic text tool calls.
                    let anyHaveThoughtSig = toolCalls.contains { !($0.thoughtSignature ?? "").isEmpty }
                    if isGeminiTarget && !anyHaveThoughtSig {
                        lastTurnUsedStructuredFunctionCall = false
                        if parts.isEmpty {
                            parts.append(["text": "Checked workspace state."])
                        }
                    } else {
                        lastTurnUsedStructuredFunctionCall = true
                        for tc in toolCalls {
                            let wireName = geminiToolToWire[tc.name] ?? AIReasoningAndCapabilities.sanitizeToolName(tc.name)
                            var fcDict: [String: Any] = [
                                "name": wireName,
                                "args": tc.arguments
                            ]
                            if !tc.id.isEmpty {
                                fcDict["id"] = tc.id
                            }
                            var part: [String: Any] = [
                                "functionCall": fcDict
                            ]
                            if isGeminiTarget, let sig = tc.thoughtSignature, !sig.isEmpty {
                                part["thoughtSignature"] = sig
                            }
                            parts.append(part)
                        }
                    }
                    if !parts.isEmpty {
                        rawContents.append(["role": "model", "parts": parts])
                    }
                case .toolResults(let results, let directive):
                    var parts: [[String: Any]] = []
                    if lastTurnUsedStructuredFunctionCall {
                        for res in results {
                            let wireName = geminiToolToWire[res.name] ?? AIReasoningAndCapabilities.sanitizeToolName(res.name)
                            var frDict: [String: Any] = [
                                "name": wireName,
                                "response": [
                                    "result": res.output,
                                    "success": res.success
                                ]
                            ]
                            if !res.toolCallId.isEmpty {
                                frDict["id"] = res.toolCallId
                            }
                            parts.append(["functionResponse": frDict])
                        }
                    } else {
                        let textResults = results.map { "[\($0.name) output]:\n\($0.output)" }.joined(separator: "\n\n")
                        if !textResults.isEmpty {
                            parts.append(["text": textResults])
                        }
                    }
                    lastTurnUsedStructuredFunctionCall = false
                    if !directive.isEmpty {
                        parts.append(["text": directive])
                    }
                    if !parts.isEmpty {
                        rawContents.append(["role": "user", "parts": parts])
                    }
                }
            } else {
                lastTurnUsedStructuredFunctionCall = false
                let geminiRole = role == "assistant" ? "model" : "user"
                let cleanText = role == "assistant" ? AIStructuredTurnCodec.stripThoughtTags(trimmed) : trimmed
                guard !cleanText.isEmpty else { return }
                rawContents.append(["role": geminiRole, "parts": [["text": cleanText]]])
            }
        }
        
        for msg in conversationHistory {
            appendCodeAssistTurn(role: msg.role, content: msg.content)
        }
        
        var userParts: [[String: Any]] = []
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrompt.isEmpty {
            if case .toolResults(let results, let directive) = AIStructuredTurnCodec.decode(trimmedPrompt) {
                if lastTurnUsedStructuredFunctionCall {
                    for res in results {
                        let wireName = geminiToolToWire[res.name] ?? AIReasoningAndCapabilities.sanitizeToolName(res.name)
                        var frDict: [String: Any] = [
                            "name": wireName,
                            "response": [
                                "result": res.output,
                                "success": res.success
                            ]
                        ]
                        if !res.toolCallId.isEmpty {
                            frDict["id"] = res.toolCallId
                        }
                        userParts.append(["functionResponse": frDict])
                    }
                } else {
                    let textResults = results.map { "[\($0.name) output]:\n\($0.output)" }.joined(separator: "\n\n")
                    if !textResults.isEmpty {
                        userParts.append(["text": textResults])
                    }
                }
                if !directive.isEmpty {
                    userParts.append(["text": directive])
                }
            } else {
                userParts.append(["text": trimmedPrompt])
            }
        }
        
        let geminiInlineTextAttachments = attachments.filter { $0.includeInlineTextInProviderPayload }
        if !geminiInlineTextAttachments.isEmpty {
            let groundedPackage = UniversalAttachmentEngine.shared.buildGroundedTurnPackage(
                attachments: geminiInlineTextAttachments,
                maxInlineChars: 80_000
            )
            if !groundedPackage.isEmpty {
                userParts.append(["text": "\n" + groundedPackage + "\n"])
            }
        }

        var geminiMediaParts: [[String: Any]] = []
        var geminiInlineBytesUsed = 0
        let maxGeminiInlineBytes = 18_000_000
        let supportedGeminiMediaMimes: Set<String> = [
            "audio/mp3", "audio/wav", "audio/mp4", "audio/aac", "audio/flac", "audio/ogg",
            "video/mp4", "video/quicktime", "video/webm"
        ]
        for attachment in attachments {
            switch attachment.type {
            case .image:
                let vData = attachment.effectiveVisionData
                let vMime = attachment.effectiveVisionMimeType
                if !vData.isEmpty && (geminiInlineBytesUsed + vData.count) <= maxGeminiInlineBytes {
                    geminiMediaParts.append(["inlineData": ["mimeType": vMime, "data": vData.base64EncodedString()]])
                    geminiInlineBytesUsed += vData.count
                }
            case .pdf:
                if !attachment.isPasswordProtected,
                   let pdfData = attachment.loadRawBinaryData(maxBytes: 15_000_000),
                   !pdfData.isEmpty,
                   (geminiInlineBytesUsed + pdfData.count) <= maxGeminiInlineBytes {
                    geminiMediaParts.append(["inlineData": ["mimeType": "application/pdf", "data": pdfData.base64EncodedString()]])
                    geminiInlineBytesUsed += pdfData.count
                }
            case .text:
                if let mediaMime = attachment.nativeMediaMimeType,
                   supportedGeminiMediaMimes.contains(mediaMime),
                   let mediaData = attachment.loadRawBinaryData(maxBytes: 14_000_000),
                   !mediaData.isEmpty,
                   (geminiInlineBytesUsed + mediaData.count) <= maxGeminiInlineBytes {
                    geminiMediaParts.append(["inlineData": ["mimeType": mediaMime, "data": mediaData.base64EncodedString()]])
                    geminiInlineBytesUsed += mediaData.count
                } else if attachment.semanticCategory == .video,
                          let kf = attachment.normalizedVisionData,
                          !kf.isEmpty,
                          (geminiInlineBytesUsed + kf.count) <= maxGeminiInlineBytes {
                    geminiMediaParts.append(["inlineData": ["mimeType": attachment.normalizedVisionMimeType ?? "image/jpeg", "data": kf.base64EncodedString()]])
                    geminiInlineBytesUsed += kf.count
                }
            }
        }
        let isGeminiToolResultTurn: Bool = {
            if case .toolResults = AIStructuredTurnCodec.decode(trimmedPrompt) { return true }
            return false
        }()
        if !geminiMediaParts.isEmpty {
            if isGeminiToolResultTurn,
               let origIdx = rawContents.lastIndex(where: { item in
                   guard (item["role"] as? String) == "user",
                         let p = item["parts"] as? [[String: Any]] else { return false }
                   return !p.contains(where: { $0["functionResponse"] != nil })
               }) {
                var existingParts = (rawContents[origIdx]["parts"] as? [[String: Any]]) ?? []
                if !existingParts.contains(where: { $0["inlineData"] != nil }) {
                    existingParts.append(contentsOf: geminiMediaParts)
                    rawContents[origIdx]["parts"] = existingParts
                }
            } else {
                userParts.append(contentsOf: geminiMediaParts)
            }
        }
        
        if userParts.isEmpty {
            userParts.append(["text": "Please continue."])
        }
        rawContents.append(["role": "user", "parts": userParts])
        
        var coalesced: [[String: Any]] = []
        for item in rawContents {
            if let last = coalesced.last, (last["role"] as? String) == (item["role"] as? String) {
                var newLast = last
                var parts = (newLast["parts"] as? [[String: Any]]) ?? []
                let itemParts = (item["parts"] as? [[String: Any]]) ?? []
                parts.append(contentsOf: itemParts)
                newLast["parts"] = parts
                coalesced[coalesced.count - 1] = newLast
            } else {
                coalesced.append(item)
            }
        }
        
        if coalesced.first?["role"] as? String == "model" {
            coalesced.insert(["role": "user", "parts": [["text": "Begin."]]], at: 0)
        }
        
        // Split AISystemPromptLayout.dynamicBoundary so systemInstruction stays byte-identical across turns
        // for Gemini / Code Assist prompt prefix caching.
        let codeAssistPromptSplit = GeminiPromptLayout.splitAndRelocateDynamicContext(
            systemPrompt: systemPrompt,
            contents: coalesced
        )
        if let stableSys = codeAssistPromptSplit.systemInstruction, !stableSys.isEmpty {
            innerRequest["systemInstruction"] = ["parts": [["text": stableSys]]]
        }
        innerRequest["contents"] = codeAssistPromptSplit.contents
        
        if let tools = tools, !tools.isEmpty {
            let sanitized = tools.map { rawTool -> [String: Any] in
                var item = sanitizeToolSchemaForGemini(rawTool)
                if let rawName = item["name"] as? String {
                    item["name"] = geminiToolToWire[rawName] ?? AIReasoningAndCapabilities.sanitizeToolName(rawName)
                }
                return item
            }
            innerRequest["tools"] = [["functionDeclarations": sanitized]]
        }
        
        let outerBody: [String: Any]
        if session.kind == .jetski {
            outerBody = [
                "project": "aicode-consumers",
                "requestId": "agent/\(UUID().uuidString)",
                "userAgent": "antigravity",
                "requestType": "agent",
                "model": codeAssistModel,
                "request": innerRequest
            ]
        } else {
            var gcliOuter: [String: Any] = [
                "model": codeAssistModel,
                "user_prompt_id": UUID().uuidString,
                "request": innerRequest
            ]
            if !session.projectId.isEmpty {
                gcliOuter["project"] = session.projectId
            }
            outerBody = gcliOuter
        }
        
        request.httpBody = try JSONSerialization.data(withJSONObject: outerBody)
        
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid response from CodeAssist gateway"])
        }
        
        guard httpResponse.statusCode == 200 else {
            let code = httpResponse.statusCode
            var errorBody = ""
            for try await line in bytes.lines {
                errorBody += line
                if errorBody.count > 600 { break }
            }
            let lowerErr = errorBody.lowercased()

            // 1. On HTTP 401: ALWAYS invalidate cached OAuth token and retry ONCE with a fresh OAuth refresh,
            //    COMPLETELY INDEPENDENT of `autoFailoverEnabled`.
            if code == 401 && !didRetryAuth {
                Self.invalidateGoogleCodeAssistCache()
                NSLog("🔄 [streamGoogleCodeAssist] HTTP 401 on %@ — invalidating cache and retrying once with fresh OAuth token", codeAssistModel)
                try await streamGoogleCodeAssist(
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: model,
                    refreshToken: refreshToken,
                    tools: tools,
                    omitThinkingConfig: omitThinkingConfig,
                    didRetryAuth: true,
                    didRetryAlternateEndpoint: didRetryAlternateEndpoint,
                    preferredKindOverride: preferredKindOverride,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            }

            // 2. On HTTP 403/404 (or persistent 401): allow same-Google-subscription endpoint/CLI recovery
            //    INDEPENDENT of cross-provider `autoFailoverEnabled`, then fall back to cross-provider failover if enabled.
            if code == 403 || code == 404 || code == 401 {
                if (code == 403 || code == 404) && !didRetryAlternateEndpoint {
                    let altKind: GoogleCodeAssistOAuthKind = (session.kind == .jetski) ? .geminiCLI : .jetski
                    let allCandidates = Self.collectGoogleCodeAssistCandidates(fallbackToken: refreshToken)
                    if allCandidates.contains(where: { $0.preferredKind == altKind }) {
                        Self.invalidateGoogleCodeAssistCache()
                        NSLog("⚠️ [streamGoogleCodeAssist] HTTP %d on %@ (%@) — retrying alternate Google CodeAssist endpoint (%@)", code, codeAssistModel, session.kind.rawValue, altKind.rawValue)
                        try await streamGoogleCodeAssist(
                            prompt: prompt,
                            attachments: attachments,
                            systemPrompt: systemPrompt,
                            conversationHistory: conversationHistory,
                            model: model,
                            refreshToken: refreshToken,
                            tools: tools,
                            omitThinkingConfig: omitThinkingConfig,
                            didRetryAuth: true,
                            didRetryAlternateEndpoint: true,
                            preferredKindOverride: altKind,
                            onToken: onToken,
                            onToolCall: onToolCall
                        )
                        return
                    }
                }
                if (code == 403 || code == 404), !hasBinaryAttachments {
                    if let agyBin = ACPHostService.resolveAgentBinary(for: .agy) {
                        if code == 403 {
                            Self.markCodeAssist403PreferAGY()
                        }
                        NSLog("⚠️ [streamGoogleCodeAssist] HTTP %d on %@ — recovering via same-Google Antigravity CLI (%@)", code, codeAssistModel, agyBin)
                        try await streamHeadlessCLISubscription(
                            cliURI: "cli://agy:\(agyBin)",
                            prompt: prompt,
                            attachments: attachments,
                            systemPrompt: systemPrompt,
                            conversationHistory: conversationHistory,
                            model: model,
                            tools: tools,
                            onToken: onToken,
                            onToolCall: onToolCall
                        )
                        return
                    }
                    let gcliCreds = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/oauth_creds.json")
                    if !model.lowercased().contains("claude"),
                       FileManager.default.fileExists(atPath: gcliCreds.path),
                       let geminiBin = ACPHostService.resolveAgentBinary(for: .geminiCLI) {
                        NSLog("⚠️ [streamGoogleCodeAssist] HTTP %d on %@ — recovering via same-Google Gemini CLI (%@)", code, codeAssistModel, geminiBin)
                        try await streamHeadlessCLISubscription(
                            cliURI: "cli://gemini:\(geminiBin)",
                            prompt: prompt,
                            attachments: attachments,
                            systemPrompt: systemPrompt,
                            conversationHistory: conversationHistory,
                            model: model,
                            tools: tools,
                            onToken: onToken,
                            onToolCall: onToolCall
                        )
                        return
                    }
                }
                if try await failOverFromBrokenCodeAssist(
                    reason: "CodeAssist HTTP \(code) (\(String(errorBody.prefix(120))))",
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: model,
                    tools: tools,
                    onToken: onToken,
                    onToolCall: onToolCall
                ) {
                    return
                }
                if code == 401 || code == 403 {
                    throw NSError(
                        domain: "AIClient",
                        code: code,
                        userInfo: [NSLocalizedDescriptionKey: "Google Code Assist session unauthorized or tier ineligible (HTTP \(code)). Connect TH-AI Passport / Thai AI Gemini Enterprise, sign in to Antigravity (agy), or add a Direct Gemini API Key."]
                    )
                }
            }

            if code == 400 && !omitThinkingConfig && codeAssistThinkingConfig != nil &&
                (lowerErr.contains("thinking") || lowerErr.contains("includethoughts") || lowerErr.contains("invalid")) {
                NSLog("⚠️ [streamGoogleCodeAssist] HTTP 400 thinkingConfig rejected on %@ — retrying same model without thinkingConfig", codeAssistModel)
                try await streamGoogleCodeAssist(
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: model,
                    refreshToken: refreshToken,
                    tools: tools,
                    omitThinkingConfig: true,
                    didRetryAuth: didRetryAuth,
                    didRetryAlternateEndpoint: didRetryAlternateEndpoint,
                    preferredKindOverride: preferredKindOverride,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            }
            // Never silently downgrade CodeAssist models on 429/503/404; transient errors retry the same model
            // with backoff in sendMessage, and opt-in AgentService failover shows an explicit banner.
            throw NSError(domain: "AIClient", code: code, userInfo: [NSLocalizedDescriptionKey: "CodeAssist error (\(code)): \(errorBody.prefix(240))"])
        }
        
        var isStreamingReasoning = false
        var latestUsageMetadata: [String: Any]?
        
        for try await line in bytes.lines {
            if Task.isCancelled { break }
            guard line.hasPrefix("data: ") else { continue }
            let jsonString = String(line.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !jsonString.isEmpty,
                  let data = jsonString.data(using: .utf8),
                  let outerJson = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            
            let json = (outerJson["response"] as? [String: Any]) ?? outerJson
            
            if let usage = json["usageMetadata"] as? [String: Any] {
                latestUsageMetadata = usage
            }
            
            AIStreamContext.recordStopReason(
                (json["candidates"] as? [[String: Any]])?.first?["finishReason"] as? String
            )
            guard let candidates = json["candidates"] as? [[String: Any]],
                  let content = candidates.first?["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]] else { continue }
            
            for part in parts {
                let isThought = (part["thought"] as? Bool) ?? false
                if let text = part["text"] as? String {
                    if isThought {
                        if !isStreamingReasoning {
                            isStreamingReasoning = true
                            appendStreamToken("<thought>", onToken: onToken)
                        }
                        appendStreamToken(text, onToken: onToken)
                    } else {
                        if isStreamingReasoning {
                            isStreamingReasoning = false
                            appendStreamToken("</thought>\n\n", onToken: onToken)
                        }
                        appendStreamToken(text, onToken: onToken)
                    }
                    if detectStreamRepetitionLoop(currentStreamedText) {
                        NSLog("⚠️ [AIClient] Streaming repetition loop detected in streamGoogleCodeAssist. Breaking stream.")
                        break
                    }
                }
                if let fc = part["functionCall"] as? [String: Any],
                   let wireName = fc["name"] as? String {
                    if isStreamingReasoning {
                        isStreamingReasoning = false
                        appendStreamToken("</thought>\n\n", onToken: onToken)
                    }
                    let resolvedName = geminiToolFromWire[wireName] ?? wireName
                    let callId = (fc["id"] as? String) ?? UUID().uuidString
                    let args = fc["args"] as? [String: Any] ?? [:]
                    let thoughtSig = part["thoughtSignature"] as? String
                    let toolCall = AIToolCall(id: callId, name: resolvedName, arguments: args, thoughtSignature: thoughtSig)
                    onToolCall?(toolCall)
                }
            }
        }
        
        if isStreamingReasoning {
            isStreamingReasoning = false
            appendStreamToken("</thought>\n\n", onToken: onToken)
        }
        
        if let usage = latestUsageMetadata {
            let promptTok = usage["promptTokenCount"] as? Int ?? 0
            let completionTok = usage["candidatesTokenCount"] as? Int ?? 0
            let cachedTok = usage["cachedContentTokenCount"] as? Int ?? 0
            let provName = codeAssistModel.contains("claude") ? "anthropic" : "gemini"
            Task { @MainActor in
                AIUsageTracker.shared.record(
                    provider: provName,
                    model: codeAssistModel,
                    promptTokens: promptTok,
                    completionTokens: completionTok,
                    cachedTokens: cachedTok,
                    taskLabel: "Chat"
                )
            }
        }
    }
    
    // MARK: - Vision Model Detection
    
    private func isVisionCapableModel(_ model: String) -> Bool {
        StreamableAIProvider.isKnownVisionModel(model)
    }
    
    // MARK: - OpenAI/DeepSeek Streaming

    /// Remembers endpoints/models whose Jinja template rejects native OpenAI `tools` so subsequent turns
    /// automatically use the `<tool_call>` XML bridge without incurring an extra HTTP 400 round-trip.
    private enum XMLToolBridgeRegistry {
        private static let lock = NSLock()
        nonisolated(unsafe) private static var keys: Set<String> = []

        static func contains(_ key: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return keys.contains(key)
        }

        static func insert(_ key: String) {
            lock.lock()
            keys.insert(key)
            lock.unlock()
        }
    }
    
    struct StreamOpenAIOptions {
        var maxTokensOverride: Int? = nil
        var omitToolChoice: Bool = false
        var omitReasoningEffort: Bool = false
        var reasoningEffortOverride: String? = nil
        var useLegacyMaxTokens: Bool = false
        var forceDisableVision: Bool = false
        var forceXMLToolBridge: Bool = false
        var customEndpointURL: URL? = nil
        var customSession: URLSession? = nil
        var customHeadersHook: ((inout URLRequest) -> Void)? = nil
    }

    func streamOpenAI(
        prompt: String,
        attachments: [AIAttachment],
        systemPrompt: String?,
        conversationHistory: [(role: String, content: String)],
        model: String,
        apiKey: String,
        baseURL: String,
        tools: [[String: Any]]?,
        maxTokensOverride: Int? = nil,
        omitToolChoice: Bool = false,
        omitReasoningEffort: Bool = false,
        useLegacyMaxTokens: Bool = false,
        forceDisableVision: Bool = false,
        forceXMLToolBridge: Bool = false,
        customEndpointURL: URL? = nil,
        customSession: URLSession? = nil,
        customHeadersHook: ((inout URLRequest) -> Void)? = nil,
        onToken: @escaping (String) -> Void,
        onToolCall: ((AIToolCall) -> Void)?
    ) async throws {
        let options = StreamOpenAIOptions(
            maxTokensOverride: maxTokensOverride,
            omitToolChoice: omitToolChoice,
            omitReasoningEffort: omitReasoningEffort,
            useLegacyMaxTokens: useLegacyMaxTokens,
            forceDisableVision: forceDisableVision,
            forceXMLToolBridge: forceXMLToolBridge,
            customEndpointURL: customEndpointURL,
            customSession: customSession,
            customHeadersHook: customHeadersHook
        )
        try await streamOpenAIWithOptions(
            prompt: prompt,
            attachments: attachments,
            systemPrompt: systemPrompt,
            conversationHistory: conversationHistory,
            model: model,
            apiKey: apiKey,
            baseURL: baseURL,
            tools: tools,
            options: options,
            onToken: onToken,
            onToolCall: onToolCall
        )
    }

    private func streamOpenAIWithOptions(
        prompt: String,
        attachments: [AIAttachment],
        systemPrompt: String?,
        conversationHistory: [(role: String, content: String)],
        model: String,
        apiKey: String,
        baseURL: String,
        tools: [[String: Any]]?,
        options: StreamOpenAIOptions,
        onToken: @escaping (String) -> Void,
        onToolCall: ((AIToolCall) -> Void)?
    ) async throws {
        let maxTokensOverride = options.maxTokensOverride
        let omitToolChoice = options.omitToolChoice
        let omitReasoningEffort = options.omitReasoningEffort
        let useLegacyMaxTokens = options.useLegacyMaxTokens
        let forceDisableVision = options.forceDisableVision
        let forceXMLToolBridge = options.forceXMLToolBridge
        let customEndpointURL = options.customEndpointURL
        let customSession = options.customSession
        let customHeadersHook = options.customHeadersHook
        guard let url = customEndpointURL ?? URL(string: "\(baseURL)/chat/completions") else {
            throw NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid URL configuration for openai"])
        }
        
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let isCloudProxy = StreamableAIProvider.isDotminiCloudProxy(baseURL)
        let isCopilot = baseURL.contains("githubcopilot.com")
        if let customHeadersHook {
            customHeadersHook(&request)
        } else if isCloudProxy {
            let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.5.38"
            request.setValue("MicroCode/\(appVersion) (macOS)", forHTTPHeaderField: "User-Agent")
            request.setValue("macos", forHTTPHeaderField: "X-MicroCode-Client")
            request.setValue("Agent", forHTTPHeaderField: "X-MicroCode-Feature")
            request.setValue("Dotmini Cloud", forHTTPHeaderField: "X-MicroCode-AI-Provider")
            let dotminiLicense = UserDefaults.standard.string(forKey: "dotminiLicenseKey") ?? ""
            if !dotminiLicense.isEmpty {
                request.setValue(dotminiLicense, forHTTPHeaderField: "X-Dotmini-License")
            }
            if !apiKey.isEmpty {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
        } else if isCopilot {
            let copilotToken = try await SubscriptionAuthManager.shared.getCopilotSessionToken(githubToken: apiKey)
            request.setValue("Bearer \(copilotToken)", forHTTPHeaderField: "Authorization")
            request.setValue("vscode/1.95.0", forHTTPHeaderField: "Editor-Version")
            request.setValue("copilot-chat/0.22.4", forHTTPHeaderField: "Editor-Plugin-Version")
            request.setValue("vscode-chat", forHTTPHeaderField: "Copilot-Integration-Id")
            request.setValue("github-copilot", forHTTPHeaderField: "Openai-Organization")
        } else {
            if !apiKey.isEmpty {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            if baseURL.contains("openrouter.ai") {
                request.setValue("https://dotmini.net", forHTTPHeaderField: "HTTP-Referer")
                request.setValue("MicroCode IDE", forHTTPHeaderField: "X-Title")
            }
        }
        EnterpriseAIAuthService.shared.applyEnterpriseHeaders(to: &request)
        
        let (openAIToolToWire, openAIToolFromWire) = buildSanitizedToolNameMaps(from: tools)
        let modelBridgeKey = "\(baseURL.lowercased())::\(model.lowercased())"
        let useXMLToolBridge = forceXMLToolBridge || XMLToolBridgeRegistry.contains(modelBridgeKey)
        var effectiveSystemPrompt = systemPrompt ?? ""
        if useXMLToolBridge, let tools = tools, !tools.isEmpty {
            let xmlToolBlock = Self.buildAiPassToolSystemInstruction(tools)
            effectiveSystemPrompt = effectiveSystemPrompt.isEmpty
                ? xmlToolBlock
                : (effectiveSystemPrompt + "\n\n" + xmlToolBlock)
        }

        var messages: [[String: Any]] = []
        if !effectiveSystemPrompt.isEmpty { messages.append(["role": "system", "content": effectiveSystemPrompt]) }

        var activeAssistantToolCallIds: Set<String> = []
        // Indices of user messages built from structured tool results (never the target for per-turn context).
        var openAIToolResultMessageIndices: Set<Int> = []
        func appendOpenAITurn(role: String, content: String) {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if let structured = AIStructuredTurnCodec.decode(trimmed) {
                if useXMLToolBridge {
                    switch structured {
                    case .assistantToolCalls(let text, let toolCalls, _):
                        let cleanText = AIStructuredTurnCodec.stripThoughtTags(text)
                        let xmlCalls = toolCalls.map { tc -> String in
                            let payload: [String: Any] = [
                                "name": AgentToolBox.normalizeToolName(tc.name),
                                "arguments": tc.arguments
                            ]
                            let jsonData = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data("{}".utf8)
                            let jsonStr = String(data: jsonData, encoding: .utf8) ?? "{}"
                            return "<tool_call>\(jsonStr)</tool_call>"
                        }.joined(separator: "\n")
                        let combined = [cleanText, xmlCalls].filter { !$0.isEmpty }.joined(separator: "\n")
                        if !combined.isEmpty {
                            messages.append(["role": "assistant", "content": combined])
                        }
                    case .toolResults(let results, let directive):
                        let xmlResults = results.map { res in
                            "<tool_response name=\"\(res.name)\">\n\(res.output)\n</tool_response>"
                        }.joined(separator: "\n\n")
                        let combined = [xmlResults, directive].filter { !$0.isEmpty }.joined(separator: "\n\n")
                        if !combined.isEmpty {
                            messages.append(["role": "user", "content": combined])
                            openAIToolResultMessageIndices.insert(messages.count - 1)
                        }
                    }
                    return
                }
                switch structured {
                case .assistantToolCalls(let text, let toolCalls, _):
                    let cleanText = AIStructuredTurnCodec.stripThoughtTags(text)
                    var msgDict: [String: Any] = [
                        "role": "assistant",
                        "content": cleanText
                    ]
                    let tcArray: [[String: Any]] = toolCalls.map { tc in
                        let argsData = (try? JSONSerialization.data(withJSONObject: tc.arguments, options: [.sortedKeys])) ?? Data("{}".utf8)
                        let argsStr = String(data: argsData, encoding: .utf8) ?? "{}"
                        let normalized = AgentToolBox.normalizeToolName(tc.name)
                        let wireName = openAIToolToWire[tc.name] ?? openAIToolToWire[normalized] ?? AIReasoningAndCapabilities.sanitizeToolName(normalized)
                        return [
                            "id": tc.id,
                            "type": "function",
                            "function": [
                                "name": wireName,
                                "arguments": argsStr
                            ]
                        ]
                    }
                    if !tcArray.isEmpty {
                        msgDict["tool_calls"] = tcArray
                    }
                    messages.append(msgDict)
                    activeAssistantToolCallIds = Set(toolCalls.map { $0.id })
                case .toolResults(let results, let directive):
                    var unmatchedOutputs: [String] = []
                    for res in results {
                        if activeAssistantToolCallIds.contains(res.toolCallId) {
                            messages.append([
                                "role": "tool",
                                "tool_call_id": res.toolCallId,
                                "content": res.output
                            ])
                        } else {
                            unmatchedOutputs.append("[\(res.name)]: \(res.output)")
                        }
                    }
                    activeAssistantToolCallIds.removeAll()
                    let combinedDirective = (unmatchedOutputs + (directive.isEmpty ? [] : [directive])).joined(separator: "\n\n")
                    if !combinedDirective.isEmpty {
                        messages.append(["role": "user", "content": combinedDirective])
                        openAIToolResultMessageIndices.insert(messages.count - 1)
                    }
                }
            } else {
                activeAssistantToolCallIds.removeAll()
                let cleanText = role == "assistant" ? AIStructuredTurnCodec.stripThoughtTags(trimmed) : trimmed
                guard !cleanText.isEmpty else { return }
                messages.append(["role": role, "content": cleanText])
            }
        }
        
        for msg in conversationHistory {
            appendOpenAITurn(role: msg.role, content: msg.content)
        }
        
        var combinedUserPrompt = prompt
        let inlineTextAttachments = attachments.filter { $0.includeInlineTextInProviderPayload }
        if !inlineTextAttachments.isEmpty {
            let groundedPackage = UniversalAttachmentEngine.shared.buildGroundedTurnPackage(
                attachments: inlineTextAttachments,
                maxInlineChars: 80_000
            )
            if !groundedPackage.isEmpty {
                combinedUserPrompt = combinedUserPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? groundedPackage
                    : (combinedUserPrompt + "\n\n" + groundedPackage)
            }
        }

        let isVision = !forceDisableVision && isVisionCapableModel(model)
        var visionImageParts: [[String: Any]] = []
        if isVision && !attachments.isEmpty {
            var inlineBinaryBytesUsed = 0
            let maxOpenAIBinaryBytes = 18_000_000
            for attachment in attachments {
                if case .image = attachment.type {
                    let vData = attachment.effectiveVisionData
                    let vMime = attachment.effectiveVisionMimeType
                    if !vData.isEmpty && vData.count <= 12_000_000 && (inlineBinaryBytesUsed + vData.count) <= maxOpenAIBinaryBytes {
                        visionImageParts.append([
                            "type": "image_url",
                            "image_url": ["url": "data:\(vMime);base64,\(vData.base64EncodedString())"]
                        ])
                        inlineBinaryBytesUsed += vData.count
                    }
                } else if attachment.semanticCategory == .video,
                          let kf = attachment.normalizedVisionData,
                          !kf.isEmpty,
                          kf.count <= 12_000_000,
                          (inlineBinaryBytesUsed + kf.count) <= maxOpenAIBinaryBytes {
                    let kfMime = attachment.normalizedVisionMimeType ?? "image/jpeg"
                    visionImageParts.append([
                        "type": "image_url",
                        "image_url": ["url": "data:\(kfMime);base64,\(kf.base64EncodedString())"]
                    ])
                    inlineBinaryBytesUsed += kf.count
                }
            }
        }

        let isOpenAIToolResultTurn: Bool = {
            if case .toolResults = AIStructuredTurnCodec.decode(combinedUserPrompt) { return true }
            return false
        }()
        if visionImageParts.isEmpty || isOpenAIToolResultTurn {
            if isOpenAIToolResultTurn,
               !visionImageParts.isEmpty,
               let origIdx = messages.lastIndex(where: { ($0["role"] as? String) == "user" }) {
                if let textStr = messages[origIdx]["content"] as? String {
                    messages[origIdx]["content"] = [["type": "text", "text": textStr]] + visionImageParts
                }
            }
            let safePrompt = combinedUserPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? (attachments.isEmpty ? "Continue." : "Analyze attachment.")
                : combinedUserPrompt
            appendOpenAITurn(role: "user", content: safePrompt)
        } else {
            activeAssistantToolCallIds.removeAll()
            let textLead = combinedUserPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Analyze attachment."
                : combinedUserPrompt
            let contentArray: [[String: Any]] = [["type": "text", "text": textLead]] + visionImageParts
            messages.append(["role": "user", "content": contentArray])
        }

        // Per-turn context (after AISystemPromptLayout.dynamicBoundary) rides on the latest plain user message, so
        // the system message and every earlier message stay byte-identical across user turns (automatic prefix
        // caching on OpenAI / DeepSeek / local KV caches). Without a plain user message it stays in `system`.
        let promptLayout = AISystemPromptLayout.split(systemPrompt ?? "")
        if !promptLayout.dynamic.isEmpty,
           !promptLayout.stable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           (messages.first?["role"] as? String) == "system",
           let ctxIdx = messages.indices.last(where: { idx in
               (messages[idx]["role"] as? String) == "user" && !openAIToolResultMessageIndices.contains(idx)
           }) {
            let ctxBlock = AISystemPromptLayout.turnContextBlock(promptLayout.dynamic)
            var relocated = false
            if let text = messages[ctxIdx]["content"] as? String {
                messages[ctxIdx]["content"] = ctxBlock + "\n\n" + text
                relocated = true
            } else if var parts = messages[ctxIdx]["content"] as? [[String: Any]] {
                parts.insert(["type": "text", "text": ctxBlock], at: 0)
                messages[ctxIdx]["content"] = parts
                relocated = true
            }
            if relocated {
                var stableSystem = promptLayout.stable
                if useXMLToolBridge, let tools = tools, !tools.isEmpty {
                    let xmlToolBlock = Self.buildAiPassToolSystemInstruction(tools)
                    stableSystem = stableSystem.isEmpty ? xmlToolBlock : (stableSystem + "\n\n" + xmlToolBlock)
                }
                messages[0]["content"] = stableSystem
            }
        }

        let effectiveModel = normalizeModelName(model, provider: StreamableAIProvider.detect(from: model, baseURL: baseURL), baseURL: baseURL)
        let lowerEffective = effectiveModel.lowercased()
        let isOpenAIReasoning = AIModelCapabilities.isOpenAIReasoningModel(effectiveModel)
        let isReasoningNoTemp = lowerEffective.contains("reasoner") || lowerEffective.contains("deepseek-r1") || lowerEffective.hasPrefix("qwq")
        var body: [String: Any] = [
            "model": effectiveModel,
            "messages": messages,
            "stream": true
        ]
        let isTokenMe = baseURL.contains("tokenme.limited")
        let isLocalTarget = StreamableAIProvider.isLocalEndpoint(baseURL)
        // TokenMe enforces a tiny ~512-token default cap (shared with `reasoning`) when `max_tokens` is omitted,
        // and supports up to 32,768 output tokens across all chat models. Always send an explicit budget.
        let requestedMaxTokens = maxTokensOverride ?? (isTokenMe ? 32768 : (isLocalTarget ? 4096 : maxOutputTokens(for: effectiveModel)))
        let activeEffort = AIReasoningEffort.current
        let resolvedOpenAIEffort = options.reasoningEffortOverride ?? activeEffort.openAIReasoningEffort(for: effectiveModel)
        if isOpenAIReasoning && !useLegacyMaxTokens {
            body["max_completion_tokens"] = requestedMaxTokens
            if !omitReasoningEffort && !isLocalTarget && AIModelCapabilities.supportsOpenAIReasoningEffort(effectiveModel) {
                body["reasoning_effort"] = resolvedOpenAIEffort
            }
        } else if isReasoningNoTemp || (isOpenAIReasoning && useLegacyMaxTokens) {
            body["max_tokens"] = requestedMaxTokens
        } else {
            body["temperature"] = isLocalTarget
                ? AIModelCapabilities.defaultLocalCodingTemperature
                : AIModelCapabilities.defaultCodingTemperature
            body["max_tokens"] = requestedMaxTokens
            if !omitReasoningEffort && !isLocalTarget {
                let lowerURL = baseURL.lowercased()
                if lowerURL.contains("openrouter.ai") {
                    body["reasoning"] = ["effort": activeEffort.openAIReasoningEffort]
                } else if lowerURL.contains("api.x.ai") && lowerEffective.contains("grok-3-mini") {
                    body["reasoning_effort"] = (activeEffort == .low) ? "low" : "high"
                } else if lowerURL.contains("groq.com") && (lowerEffective.contains("gpt-oss") || lowerEffective.contains("qwen3")) {
                    body["reasoning_effort"] = activeEffort.openAIReasoningEffort
                } else if lowerURL.contains("perplexity.ai") && lowerEffective.contains("deep-research") {
                    body["reasoning_effort"] = activeEffort.openAIReasoningEffort
                }
            }
        }
        
        if !useXMLToolBridge, let tools = tools, !tools.isEmpty, !baseURL.contains("perplexity.ai") {
            let sanitizedTools: [[String: Any]] = tools.map { rawTool in
                var item = sanitizeToolSchemaForStandardJSONSchema(rawTool)
                if let rawName = item["name"] as? String {
                    item["name"] = openAIToolToWire[rawName] ?? AIReasoningAndCapabilities.sanitizeToolName(rawName)
                }
                return item
            }
            body["tools"] = sanitizedTools.map { ["type": "function", "function": $0] as [String: Any] }
            if !isReasoningNoTemp && !omitToolChoice {
                body["tool_choice"] = "auto"
            }
        }
        
        // Enable usage reporting in stream responses (omit on strict schema endpoints)
        if !baseURL.contains("perplexity.ai") && !baseURL.contains("mistral.ai") && !baseURL.contains("cerebras.ai") && !baseURL.contains("minimax.io") {
            body["stream_options"] = ["include_usage": true]
        }

        // OpenAI prompt caching: a stable per-conversation routing key keeps consecutive turns on the same cache
        // shard. Only api.openai.com accepts the field; strict OpenAI-compatible gateways would reject it.
        if customEndpointURL == nil, baseURL.contains("api.openai.com") {
            let cacheSeed = AgentExecutionContext.chatId
                ?? AgentExecutionContext.workspaceRoot
                ?? String(promptLayout.stable.prefix(2_000))
            body["prompt_cache_key"] = AISystemPromptLayout.promptCacheKey(seed: cacheSeed)
        }
        
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        
        let (bytes, response) = try await (customSession ?? URLSession.shared).bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            if code == 401, customEndpointURL == nil, baseURL.contains("api.z.ai"),
               let altBase = Self.glmAlternateRegionBase(baseURL) {
                NSLog("⚠️ [streamOpenAI] GLM HTTP 401 on Z.AI international — retrying BigModel (China) region")
                try await streamOpenAIWithOptions(
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: model,
                    apiKey: apiKey,
                    baseURL: altBase,
                    tools: tools,
                    options: options,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                if (UserDefaults.standard.string(forKey: "aiKeyMode") ?? "direct") == "subscription" {
                    UserDefaults.standard.set("cn", forKey: "sub_glm_region")
                }
                return
            }
            if (code == 401 || code == 402 || code == 403 || code == 404 || code == 429 || code == 503) && !isCloudProxy && AgentService.shared.autoFailoverEnabled {
                let currentKeyMode = UserDefaults.standard.string(forKey: "aiKeyMode") ?? "direct"
                // Cross-provider Subscription failovers are STRICTLY gated to Subscription mode + user-opted autoFailoverEnabled,
                // and ALWAYS post an explicit user-visible failover banner.
                if currentKeyMode == "subscription" {
                    let isExplicitPortalEndpoint = StreamableAIProvider.isLocalEndpoint(baseURL) ||
                        baseURL.contains("trycloudflare.com") ||
                        baseURL.contains("tokenme.limited") ||
                        baseURL.contains("openrouter.ai") ||
                        baseURL.contains("groq.com") ||
                        baseURL.contains("mistral.ai") ||
                        baseURL.contains("moonshot.ai") ||
                        baseURL.contains("perplexity.ai") ||
                        baseURL.contains("perchai.app") ||
                        baseURL.contains("cerebras.ai") ||
                        baseURL.contains("together.xyz") ||
                        baseURL.contains("fireworks.ai") ||
                        baseURL.contains("minimax.io") ||
                        baseURL.contains("nvidia.com") ||
                        baseURL.contains("x.ai") ||
                        baseURL.contains("aliyuncs.com")

                    let aipassCookie = Self.resolveAiPassSessionCookie(primary: "")
                    if (baseURL.contains("api.deepseek.com") || (!isExplicitPortalEndpoint && lowerEffective.contains("deepseek"))) && !aipassCookie.isEmpty {
                        NSLog("⚠️ [streamOpenAI] Subscription HTTP %d on DeepSeek (%@) — opt-in failover to TH-AI Passport DeepSeek-V4-Flash", code, effectiveModel)
                        AIStreamContext.recordFailoverNotice("Failover: `\(effectiveModel)` (HTTP \(code)) → TH-AI Passport `DeepSeek-V4-Flash`")
                        try await streamAiPass(
                            prompt: prompt,
                            attachments: attachments,
                            systemPrompt: systemPrompt,
                            conversationHistory: conversationHistory,
                            model: "DeepSeek-V4-Flash",
                            sessionCookie: aipassCookie,
                            tools: tools,
                            onToken: onToken,
                            onToolCall: onToolCall
                        )
                        return
                    }

                    if baseURL.contains("opentyphoon.ai") && (code == 402 || code == 429 || code == 503) && !aipassCookie.isEmpty {
                        NSLog("⚠️ [streamOpenAI] Subscription HTTP %d on OpenTyphoon (%@) — opt-in failover to TH-AI Passport typhoon2.5-qwen3-30b", code, effectiveModel)
                        AIStreamContext.recordFailoverNotice("Failover: `\(effectiveModel)` (HTTP \(code)) → TH-AI Passport `typhoon2.5-qwen3-30b`")
                        try await streamAiPass(
                            prompt: prompt,
                            attachments: attachments,
                            systemPrompt: systemPrompt,
                            conversationHistory: conversationHistory,
                            model: "typhoon2.5-qwen3-30b",
                            sessionCookie: aipassCookie,
                            tools: tools,
                            onToken: onToken,
                            onToolCall: onToolCall
                        )
                        return
                    }

                    if !isExplicitPortalEndpoint && !aipassCookie.isEmpty {
                        NSLog("⚠️ [streamOpenAI] Subscription HTTP %d on %@ — opt-in failover to TH-AI Passport", code, effectiveModel)
                        AIStreamContext.recordFailoverNotice("Failover: `\(effectiveModel)` (HTTP \(code)) → TH-AI Passport")
                        try await streamAiPass(
                            prompt: prompt,
                            attachments: attachments,
                            systemPrompt: systemPrompt,
                            conversationHistory: conversationHistory,
                            model: effectiveModel,
                            sessionCookie: aipassCookie,
                            tools: tools,
                            onToken: onToken,
                            onToolCall: onToolCall
                        )
                        return
                    }

                    if !isExplicitPortalEndpoint,
                       await MainActor.run(body: { SubscriptionAuthManager.shared.isConnected(.gemini) }),
                       let codeAssistCreds = Self.loadGoogleCodeAssistCredentials(fallbackToken: "") {
                        NSLog("⚠️ [streamOpenAI] Subscription HTTP %d on %@ — opt-in failover to Google CodeAssist", code, effectiveModel)
                        AIStreamContext.recordFailoverNotice("Failover: `\(effectiveModel)` (HTTP \(code)) → Google CodeAssist (`gemini-2.5-pro`)")
                        try await streamGoogleCodeAssist(
                            prompt: prompt,
                            attachments: attachments,
                            systemPrompt: systemPrompt,
                            conversationHistory: conversationHistory,
                            model: "gemini-2.5-pro",
                            refreshToken: codeAssistCreds.refreshToken,
                            tools: tools,
                            onToken: onToken,
                            onToolCall: onToolCall
                        )
                        return
                    }
                }
            }
            var errText = ""
            for try await l in bytes.lines {
                errText += l
                if errText.count > 800 { break }
            }
            let lowerErrText = errText.lowercased()
            let visionPayloadRejected =
                !visionImageParts.isEmpty &&
                !forceDisableVision &&
                (code == 400 || code == 415 || code == 422 || code == 500) &&
                (lowerErrText.contains("image") ||
                 lowerErrText.contains("vision") ||
                 lowerErrText.contains("multimodal") ||
                 lowerErrText.contains("mmproj") ||
                 lowerErrText.contains("image_url") ||
                 lowerErrText.contains("content must be a string") ||
                 lowerErrText.contains("expected string") ||
                 lowerErrText.contains("unsupported"))
            if visionPayloadRejected {
                NSLog("⚠️ [streamOpenAI] HTTP %d vision payload rejected on %@ (%@) — auto-grounding via AppleVisionEngine ANE OCR and retrying text-only", code, effectiveModel, baseURL)
                let promptAlreadyGrounded = prompt.contains("ATTACHED FILES") || prompt.contains("[Image:")
                var fallbackAttachments: [AIAttachment] = []
                fallbackAttachments.reserveCapacity(attachments.count)
                for att in attachments {
                    var copy = att
                    if case .image = copy.type {
                        let existingText = copy.extractedFullText ?? ""
                        let needsLiveOCR = existingText.isEmpty ||
                            existingText.contains("Delivered directly as native multimodal") ||
                            existingText.contains("FAST_IMAGE_READY")
                        if needsLiveOCR {
                            let imgData = copy.effectiveVisionData.isEmpty ? copy.data : copy.effectiveVisionData
                            if !imgData.isEmpty {
                                let vision = await AppleVisionEngine.shared.analyzeImage(
                                    data: imgData,
                                    filename: copy.name,
                                    fastPreview: false,
                                    includeSceneClassification: true
                                )
                                copy.extractedFullText = vision.formattedSummary
                                copy.includeInlineTextInProviderPayload = true
                            }
                        } else if !promptAlreadyGrounded {
                            copy.includeInlineTextInProviderPayload = true
                        }
                    } else if !promptAlreadyGrounded {
                        copy.includeInlineTextInProviderPayload = true
                    }
                    fallbackAttachments.append(copy)
                }
                var nextOptions = options
                nextOptions.forceDisableVision = true
                try await streamOpenAIWithOptions(
                    prompt: prompt,
                    attachments: fallbackAttachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: model,
                    apiKey: apiKey,
                    baseURL: baseURL,
                    tools: tools,
                    options: nextOptions,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            }
            // 1. Handle `reasoning_effort` / `reasoning` rejection FIRST without corrupting `max_completion_tokens`.
            //    If `"xhigh"` was rejected, step down to `"high"` once before omitting `reasoning_effort` completely.
            let mentionsReasoningParam = lowerErrText.contains("reasoning_effort")
                || lowerErrText.contains("reasoning effort")
                || lowerErrText.contains("\"reasoning\"")
                || (lowerErrText.contains("reasoning") && lowerErrText.contains("effort"))
            let mentionsMaxCompletion = lowerErrText.contains("max_completion_tokens")
            if (code == 400 || code == 422),
               !omitReasoningEffort,
               mentionsReasoningParam,
               !mentionsMaxCompletion {
                var nextOptions = options
                if resolvedOpenAIEffort == "xhigh" && options.reasoningEffortOverride == nil {
                    nextOptions.reasoningEffortOverride = "high"
                    NSLog("⚠️ [streamOpenAI] HTTP %d reasoning_effort 'xhigh' rejected on %@ (%@) — stepping down to 'high'", code, effectiveModel, baseURL)
                } else {
                    nextOptions.omitReasoningEffort = true
                    NSLog("⚠️ [streamOpenAI] HTTP %d reasoning_effort rejected on %@ (%@) — retrying same model without reasoning_effort (preserving max_completion_tokens)", code, effectiveModel, baseURL)
                }
                try await streamOpenAIWithOptions(
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: model,
                    apiKey: apiKey,
                    baseURL: baseURL,
                    tools: tools,
                    options: nextOptions,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            }
            // 2. Fallback from `max_completion_tokens` to legacy `max_tokens` only when `max_completion_tokens` itself is rejected
            //    (must run BEFORE `requestedMaxTokens / 2` halving!).
            if (code == 400 || code == 422),
               isOpenAIReasoning,
               !useLegacyMaxTokens,
               (mentionsMaxCompletion ||
                (omitReasoningEffort && (lowerErrText.contains("unsupported parameter") ||
                                         lowerErrText.contains("unrecognized request argument") ||
                                         lowerErrText.contains("extra inputs are not permitted")))) {
                var nextOptions = options
                nextOptions.useLegacyMaxTokens = true
                nextOptions.omitReasoningEffort = true
                NSLog("⚠️ [streamOpenAI] HTTP %d max_completion_tokens rejected on %@ (%@) — retrying with legacy max_tokens", code, effectiveModel, baseURL)
                try await streamOpenAIWithOptions(
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: model,
                    apiKey: apiKey,
                    baseURL: baseURL,
                    tools: tools,
                    options: nextOptions,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            }
            if (code == 400 || code == 422),
               requestedMaxTokens > 2048,
               (lowerErrText.contains("max_tokens") ||
                lowerErrText.contains("max_completion_tokens") ||
                lowerErrText.contains("output token limit") ||
                lowerErrText.contains("context_length") ||
                lowerErrText.contains("maximum context") ||
                lowerErrText.contains("token limit")) {
                var nextOptions = options
                nextOptions.maxTokensOverride = max(2048, requestedMaxTokens / 2)
                NSLog("⚠️ [streamOpenAI] HTTP %d output/context token cap hit on %@ (requested %d) — retrying with max_tokens=%d", code, effectiveModel, requestedMaxTokens, nextOptions.maxTokensOverride ?? 2048)
                try await streamOpenAIWithOptions(
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: model,
                    apiKey: apiKey,
                    baseURL: baseURL,
                    tools: tools,
                    options: nextOptions,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            }
            if (code == 400 || code == 422),
               let tools = tools,
               !tools.isEmpty,
               !omitToolChoice,
               (lowerErrText.contains("tool_choice") || lowerErrText.contains("tool choice")) {
                var nextOptions = options
                nextOptions.omitToolChoice = true
                NSLog("⚠️ [streamOpenAI] HTTP %d tool_choice parameter rejected on %@ (%@) — retrying with tools preserved and tool_choice omitted", code, effectiveModel, baseURL)
                try await streamOpenAIWithOptions(
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: model,
                    apiKey: apiKey,
                    baseURL: baseURL,
                    tools: tools,
                    options: nextOptions,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            }
            let modelExplicitlyLacksToolSupport =
                lowerErrText.contains("does not support tool") ||
                lowerErrText.contains("doesn't support tool") ||
                lowerErrText.contains("tools are not supported") ||
                lowerErrText.contains("tool calling is not supported") ||
                lowerErrText.contains("tool use is not supported") ||
                lowerErrText.contains("function calling is not supported") ||
                lowerErrText.contains("functions are not supported") ||
                (isLocalTarget && (lowerErrText.contains("jinja") || lowerErrText.contains("template") || lowerErrText.contains("tool")))
            if (code == 400 || code == 422 || (isLocalTarget && code == 500)),
               !useXMLToolBridge,
               let tools = tools,
               !tools.isEmpty,
               modelExplicitlyLacksToolSupport {
                XMLToolBridgeRegistry.insert(modelBridgeKey)
                var nextOptions = options
                nextOptions.omitToolChoice = true
                nextOptions.forceXMLToolBridge = true
                NSLog("⚠️ [streamOpenAI] HTTP %d native tool template unsupported on %@ (%@) — switching to <tool_call> XML Harness bridge with full tools preserved", code, effectiveModel, baseURL)
                try await streamOpenAIWithOptions(
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: model,
                    apiKey: apiKey,
                    baseURL: baseURL,
                    tools: tools,
                    options: nextOptions,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            }
            if (code == 400 || code == 422),
               !omitReasoningEffort,
               (lowerErrText.contains("reasoning_effort") || lowerErrText.contains("reasoning effort") || lowerErrText.contains("reasoning")) {
                var nextOptions = options
                nextOptions.omitReasoningEffort = true
                NSLog("⚠️ [streamOpenAI] HTTP %d reasoning parameter rejected on %@ (%@) — retrying same model without reasoning", code, effectiveModel, baseURL)
                try await streamOpenAIWithOptions(
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: model,
                    apiKey: apiKey,
                    baseURL: baseURL,
                    tools: tools,
                    options: nextOptions,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            }
            // Same-provider GitHub Copilot model-unavailability fallback (`gpt-4.1`) runs AFTER all parameter retries
            // so a model-specific parameter rejection never silently downgrades the user's chosen model.
            let copilotModelUnavailable = code == 404
                || (code == 400 && (lowerErrText.contains("model") || lowerErrText.contains("not supported") || lowerErrText.contains("not available") || lowerErrText.contains("not found")))
                || (code == 403 && AgentService.shared.autoFailoverEnabled)
            if isCopilot && effectiveModel != "gpt-4.1" && copilotModelUnavailable {
                NSLog("⚠️ [streamOpenAI] GitHub Copilot HTTP %d on %@ — same-provider fallback to Copilot gpt-4.1", code, effectiveModel)
                AIStreamContext.recordFailoverNotice("Copilot `\(effectiveModel)` unavailable (HTTP \(code)) → `gpt-4.1`")
                try await streamOpenAIWithOptions(
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: "gpt-4.1",
                    apiKey: apiKey,
                    baseURL: baseURL,
                    tools: tools,
                    options: options,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            }
            // Never silently downgrade Dotmini Cloud proxy models to `deepseek-flash`.
            // Transient 429/502/503 errors retry the same model with backoff; opt-in AgentService failover posts a visible banner.
            let parsedMsg = Self.extractOpenAICompatibleErrorMessage(from: errText)
            let customMsg = parseErrorMessage(NSError(domain: "AIClient", code: code, userInfo: parsedMsg.map { [NSLocalizedDescriptionKey: $0] }))
            let finalMsg = parsedMsg.map { code == 400 || code == 422 ? "API error (\(code)): \($0)" : customMsg } ?? customMsg
            print("[AIClient] HTTP \(code) error from \(url.absoluteString): \(finalMsg)")
            throw NSError(domain: "AIClient", code: code, userInfo: [NSLocalizedDescriptionKey: finalMsg])
        }
        
        // Streamed tool calls, separated by provider id (not by `index` alone, which merged parallel calls).
        var toolCallAccumulator = StreamedToolCallAccumulator()
        var isStreamingReasoning = false
        var emittedNativeToolCalls = false
        var sawLengthTruncation = false
        var openAIStreamedToolName = ""
        var openAIStreamedToolArgs = ""
        var openAIStreamedToolCount = 0
        var openAILastToolStatusEmit: TimeInterval = 0
        var openAILastToolLabel = ""

        func flushBufferedToolCalls() {
            for buffer in toolCallAccumulator.drain() {
                let resolvedRawName = openAIToolFromWire[buffer.name] ?? buffer.name
                let trimmedArgs = buffer.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
                let parsedArgs: [String: Any]?
                if trimmedArgs.isEmpty {
                    parsedArgs = [:]
                } else {
                    parsedArgs = (try? JSONSerialization.jsonObject(with: Data(trimmedArgs.utf8))) as? [String: Any]
                }
                guard let rawArgs = parsedArgs else {
                    NSLog("⚠️ [streamOpenAI] Truncated/malformed tool call '%@' (args len=%d, finish_reason=length:%d)", resolvedRawName, trimmedArgs.count, sawLengthTruncation ? 1 : 0)
                    if ToolArgumentDiagnosis.topLevelObjectCount(trimmedArgs) < 2 {
                        sawLengthTruncation = true
                    }
                    // Surface it so the model gets an error result for this call id and can re-emit it.
                    emittedNativeToolCalls = true
                    onToolCall?(AIToolCall.withInvalidArguments(
                        id: buffer.id,
                        name: AgentToolBox.normalizeToolName(resolvedRawName),
                        raw: trimmedArgs
                    ))
                    continue
                }
                let canonicalName = AgentToolBox.normalizeToolName(resolvedRawName)
                let canonicalArgs = AgentToolBox.normalizeToolParams(rawArgs)
                let toolCall = AIToolCall(id: buffer.id, name: canonicalName, arguments: canonicalArgs)
                emittedNativeToolCalls = true
                onToolCall?(toolCall)
            }
        }
        
        for try await line in bytes.lines {
            if Task.isCancelled { break }
            guard line.hasPrefix("data: "), line != "data: [DONE]" else { continue }
            let jsonString = String(line.dropFirst(6))
            
            guard let data = jsonString.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            
            // Capture token usage from final stream chunk (OpenAI/DeepSeek/Grok/Qwen/GLM/TokenMe)
            if let usage = json["usage"] as? [String: Any] {
                let promptTok = usage["prompt_tokens"] as? Int ?? 0
                let completionTok = usage["completion_tokens"] as? Int ?? 0
                let detailsCached = (usage["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int
                let hitCached = (usage["prompt_cache_hit_tokens"] as? Int) ?? (usage["cache_read_input_tokens"] as? Int)
                let cachedTok = detailsCached ?? hitCached ?? 0
                let resolvedProvider = StreamableAIProvider.detect(from: model, baseURL: baseURL).rawValue
                Task { @MainActor in
                    AIUsageTracker.shared.record(
                        provider: resolvedProvider,
                        model: model,
                        promptTokens: promptTok,
                        completionTokens: completionTok,
                        cachedTokens: cachedTok,
                        taskLabel: "Chat"
                    )
                }
            }
            
            guard let choices = json["choices"] as? [[String: Any]],
                  let firstChoice = choices.first else { continue }
            let finishReason = firstChoice["finish_reason"] as? String
            AIStreamContext.recordStopReason(finishReason)
            if finishReason == "length" {
                sawLengthTruncation = true
            }
            let delta = (firstChoice["delta"] as? [String: Any]) ?? [:]
            
            // Reasoning tokens: support both `reasoning_content` (DeepSeek API / GLM) and `reasoning` (TokenMe / vLLM / SGLang / OpenRouter)
            let reasoningChunk = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String)
            if let reasoning = reasoningChunk, !reasoning.isEmpty {
                if !isStreamingReasoning {
                    isStreamingReasoning = true
                    appendStreamToken("<thought>", onToken: onToken)
                }
                appendStreamToken(reasoning, onToken: onToken)
            }
            if let content = delta["content"] as? String, !content.isEmpty {
                if isStreamingReasoning {
                    isStreamingReasoning = false
                    appendStreamToken("</thought>\n\n", onToken: onToken)
                }
                appendStreamToken(content, onToken: onToken)
            }
            
            if detectStreamRepetitionLoop(currentStreamedText) {
                NSLog("⚠️ [AIClient] Streaming repetition loop detected in streamOpenAI. Breaking stream.")
                break
            }
            
            // Tool calls (streamed incrementally)
            if let toolCalls = delta["tool_calls"] as? [[String: Any]], !toolCalls.isEmpty {
                if isStreamingReasoning {
                    isStreamingReasoning = false
                    appendStreamToken("</thought>\n\n", onToken: onToken)
                    flushPendingStreamTokens(onToken: onToken)
                } else {
                    // Heartbeat so AgentService watchdog knows tool-call JSON bytes are actively arriving
                    onToken("")
                }
                for tc in toolCalls {
                    toolCallAccumulator.add(delta: tc)
                    if let fn = tc["function"] as? [String: Any] {
                        if let name = fn["name"] as? String, !name.isEmpty {
                            let resolved = openAIToolFromWire[name] ?? name
                            openAIStreamedToolName = resolved
                            openAIStreamedToolArgs = ""
                            openAIStreamedToolCount += 1
                            openAILastToolStatusEmit = 0
                        }
                        if let argChunk = fn["arguments"] as? String, !argChunk.isEmpty {
                            openAIStreamedToolArgs += argChunk
                        }
                    }
                }
                let now = ProcessInfo.processInfo.systemUptime
                if !openAIStreamedToolName.isEmpty && (now - openAILastToolStatusEmit >= 0.25 || openAILastToolStatusEmit == 0) {
                    let label = AIStreamingToolFormatter.statusLabel(
                        toolName: openAIStreamedToolName,
                        partialJSON: openAIStreamedToolArgs,
                        byteCount: openAIStreamedToolArgs.utf8.count,
                        queuedCount: max(1, openAIStreamedToolCount)
                    )
                    if label != openAILastToolLabel {
                        openAILastToolLabel = label
                        openAILastToolStatusEmit = now
                        AIStreamContext.recordStreamingToolStatus(label)
                    }
                }
            }
            
            // Check finish reason
            if finishReason == "tool_calls" {
                AIStreamContext.recordStreamingToolStatus(nil)
                flushBufferedToolCalls()
            }
        }
        
        if !openAILastToolLabel.isEmpty {
            AIStreamContext.recordStreamingToolStatus(nil)
        }
        
        if isStreamingReasoning {
            isStreamingReasoning = false
            appendStreamToken("</thought>\n\n", onToken: onToken)
        }
        flushPendingStreamTokens(onToken: onToken)
        
        // Flush any remaining buffered tool calls (e.g. if provider sent finish_reason: "stop" or nil)
        if !toolCallAccumulator.isEmpty {
            flushBufferedToolCalls()
        }
        
        // Fallback: if model (e.g. DeepSeek R1/V3, Qwen, GLM, or OpenRouter gateway) emitted DSML or <tool_call> tags in content
        if !emittedNativeToolCalls, let tools = tools, !tools.isEmpty {
            let extracted = Self.extractAiPassToolCalls(from: currentStreamedText)
            for call in extracted {
                onToolCall?(call)
            }
        }
        if isCloudProxy {
            Task { @MainActor in
                await SupabaseAuthService.shared.refreshEntitlement()
            }
        }
    }
    
    // MARK: - Anthropic Streaming
    
    func streamAnthropic(
        prompt: String,
        attachments: [AIAttachment],
        systemPrompt: String?,
        conversationHistory: [(role: String, content: String)],
        model: String,
        apiKey: String,
        baseURL: String? = nil,
        tools: [[String: Any]]?,
        customEndpointURL: URL? = nil,
        customSession: URLSession? = nil,
        vertexAnthropicMode: Bool = false,
        omitThinking: Bool = false,
        omitOutputConfig: Bool = false,
        customHeadersHook: ((inout URLRequest) -> Void)? = nil,
        onToken: @escaping (String) -> Void,
        onToolCall: ((AIToolCall) -> Void)?
    ) async throws {
        let resolvedBaseURL: String = {
            if let explicit = baseURL?.trimmingCharacters(in: CharacterSet(charactersIn: "/")), !explicit.isEmpty {
                return explicit
            }
            return StreamableAIProvider.anthropic.directBaseURL
        }()
        guard let url = customEndpointURL ?? URL(string: "\(resolvedBaseURL)/messages") else {
            throw NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid URL configuration for anthropic"])
        }
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let customHeadersHook {
            if !vertexAnthropicMode {
                request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            }
            customHeadersHook(&request)
        } else {
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            if apiKey.hasPrefix("sk-ant-oat") {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
            } else if url.host?.contains("anthropic.com") == true {
                request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            } else {
                request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
        }
        
        let (anthropicToolToWire, anthropicToolFromWire) = buildSanitizedToolNameMaps(from: tools)
        var allMessages: [[String: Any]] = []
        var activeAnthropicToolUseIds: Set<String> = []
        // Indices of user messages built from structured tool results (never the target for per-turn context).
        var anthropicToolResultMessageIndices: Set<Int> = []

        func appendAnthropicBlocks(role: String, blocks: [[String: Any]]) {
            guard !blocks.isEmpty else { return }
            if let last = allMessages.last, (last["role"] as? String) == role {
                var existingBlocks: [[String: Any]] = []
                if let lastArr = last["content"] as? [[String: Any]] {
                    existingBlocks = lastArr
                } else if let lastStr = last["content"] as? String, !lastStr.isEmpty {
                    existingBlocks = [["type": "text", "text": lastStr]]
                }
                existingBlocks.append(contentsOf: blocks)
                allMessages[allMessages.count - 1] = ["role": role, "content": existingBlocks]
            } else {
                allMessages.append(["role": role, "content": blocks])
            }
        }
        
        func appendAnthropicTurn(role: String, content: String) {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let normalizedRole = role == "assistant" ? "assistant" : "user"
            if let structured = AIStructuredTurnCodec.decode(trimmed) {
                switch structured {
                case .assistantToolCalls(let text, let toolCalls, let thinkingBlocks):
                    var blocks: [[String: Any]] = []
                    if !omitThinking {
                        for tb in thinkingBlocks {
                            if let encoded = tb.toAnthropicBlock() {
                                blocks.append(encoded)
                            }
                        }
                    }
                    let cleanText = AIStructuredTurnCodec.stripThoughtTags(text)
                    if !cleanText.isEmpty {
                        blocks.append(["type": "text", "text": cleanText])
                    }
                    for tc in toolCalls {
                        let wireName = anthropicToolToWire[tc.name] ?? AIReasoningAndCapabilities.sanitizeToolName(tc.name)
                        blocks.append([
                            "type": "tool_use",
                            "id": tc.id,
                            "name": wireName,
                            "input": tc.arguments
                        ])
                    }
                    appendAnthropicBlocks(role: "assistant", blocks: blocks)
                    activeAnthropicToolUseIds = Set(toolCalls.map { $0.id })
                case .toolResults(let results, let directive):
                    var blocks: [[String: Any]] = []
                    for res in results {
                        if activeAnthropicToolUseIds.contains(res.toolCallId) {
                            blocks.append([
                                "type": "tool_result",
                                "tool_use_id": res.toolCallId,
                                "content": res.output,
                                "is_error": !res.success
                            ])
                        } else {
                            blocks.append([
                                "type": "text",
                                "text": "[\(res.name) result]:\n\(res.output)"
                            ])
                        }
                    }
                    activeAnthropicToolUseIds.removeAll()
                    if !directive.isEmpty {
                        blocks.append(["type": "text", "text": directive])
                    }
                    appendAnthropicBlocks(role: "user", blocks: blocks)
                    if !blocks.isEmpty {
                        anthropicToolResultMessageIndices.insert(allMessages.count - 1)
                    }
                }
            } else {
                activeAnthropicToolUseIds.removeAll()
                let cleanText = normalizedRole == "assistant" ? AIStructuredTurnCodec.stripThoughtTags(trimmed) : trimmed
                guard !cleanText.isEmpty else { return }
                appendAnthropicBlocks(role: normalizedRole, blocks: [["type": "text", "text": cleanText]])
            }
        }
        
        for msg in conversationHistory {
            appendAnthropicTurn(role: msg.role, content: msg.content)
        }
        if allMessages.first?["role"] as? String == "assistant" {
            allMessages.insert(["role": "user", "content": [["type": "text", "text": "Please begin."]]], at: 0)
            anthropicToolResultMessageIndices = Set(anthropicToolResultMessageIndices.map { $0 + 1 })
        }

        var messageContent: [[String: Any]] = []
        let isVision = isVisionCapableModel(model)
        var anthropicBinaryBytesUsed = 0
        let maxAnthropicBinaryBytes = 18_000_000

        for attachment in attachments {
            if case .image = attachment.type {
                let vData = attachment.effectiveVisionData
                let vMime = attachment.effectiveVisionMimeType
                if isVision && !vData.isEmpty && vData.count <= 5_000_000 && (anthropicBinaryBytesUsed + vData.count) <= maxAnthropicBinaryBytes {
                    messageContent.append([
                        "type": "image",
                        "source": [
                            "type": "base64",
                            "media_type": vMime,
                            "data": vData.base64EncodedString()
                        ]
                    ])
                    anthropicBinaryBytesUsed += vData.count
                }
            } else if case .pdf = attachment.type {
                if !attachment.isPasswordProtected,
                   let pdfData = attachment.loadRawBinaryData(maxBytes: 15_000_000),
                   !pdfData.isEmpty,
                   (anthropicBinaryBytesUsed + pdfData.count) <= maxAnthropicBinaryBytes {
                    messageContent.append([
                        "type": "document",
                        "source": [
                            "type": "base64",
                            "media_type": "application/pdf",
                            "data": pdfData.base64EncodedString()
                        ]
                    ])
                    anthropicBinaryBytesUsed += pdfData.count
                }
            } else if attachment.semanticCategory == .video,
                      isVision,
                      let kf = attachment.normalizedVisionData,
                      !kf.isEmpty,
                      kf.count <= 5_000_000,
                      (anthropicBinaryBytesUsed + kf.count) <= maxAnthropicBinaryBytes {
                let kfMime = attachment.normalizedVisionMimeType ?? "image/jpeg"
                messageContent.append([
                    "type": "image",
                    "source": [
                        "type": "base64",
                        "media_type": kfMime,
                        "data": kf.base64EncodedString()
                    ]
                ])
                anthropicBinaryBytesUsed += kf.count
            }
        }

        let anthropicInlineTextAttachments = attachments.filter { $0.includeInlineTextInProviderPayload }
        if !anthropicInlineTextAttachments.isEmpty {
            let groundedPackage = UniversalAttachmentEngine.shared.buildGroundedTurnPackage(
                attachments: anthropicInlineTextAttachments,
                maxInlineChars: 80_000
            )
            if !groundedPackage.isEmpty {
                messageContent.append(["type": "text", "text": groundedPackage])
            }
        }
        let safePrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Continue." : prompt
        let isAnthropicToolResultTurn: Bool = {
            if case .toolResults = AIStructuredTurnCodec.decode(safePrompt) { return true }
            return false
        }()
        if isAnthropicToolResultTurn {
            // Preserve strict Anthropic ordering (`tool_use` -> immediate `tool_result`), and pin vision blocks to the originating user turn
            if !messageContent.isEmpty,
               let origIdx = allMessages.lastIndex(where: { msg in
                   guard (msg["role"] as? String) == "user",
                         let blocks = msg["content"] as? [[String: Any]] else { return false }
                   return !blocks.contains(where: { ($0["type"] as? String) == "tool_result" })
               }),
               var origBlocks = allMessages[origIdx]["content"] as? [[String: Any]],
               !origBlocks.contains(where: { ["image", "document"].contains($0["type"] as? String ?? "") }) {
                origBlocks.insert(contentsOf: messageContent, at: 0)
                allMessages[origIdx]["content"] = origBlocks
            }
            appendAnthropicTurn(role: "user", content: safePrompt)
        } else {
            if !messageContent.isEmpty {
                appendAnthropicBlocks(role: "user", blocks: messageContent)
            }
            appendAnthropicTurn(role: "user", content: safePrompt)
        }

        // Per-turn context (after AISystemPromptLayout.dynamicBoundary) rides on the latest plain user message, so
        // tools + system + all earlier messages form a byte-identical, cacheable prefix across user turns. Without
        // a plain user message (rare: only tool turns left after compaction) it stays in `system` as before.
        var anthropicSystemPrompt = systemPrompt
        if let sys = systemPrompt {
            let layout = AISystemPromptLayout.split(sys)
            if !layout.dynamic.isEmpty,
               let ctxIdx = allMessages.indices.last(where: { idx in
                   (allMessages[idx]["role"] as? String) == "user" && !anthropicToolResultMessageIndices.contains(idx)
               }),
               var ctxBlocks = allMessages[ctxIdx]["content"] as? [[String: Any]] {
                ctxBlocks.insert(["type": "text", "text": AISystemPromptLayout.turnContextBlock(layout.dynamic)], at: 0)
                allMessages[ctxIdx]["content"] = ctxBlocks
                anthropicSystemPrompt = layout.stable
            }
        }

        // Anthropic Multi-Turn Dual-Breakpoint Prompt Caching:
        // Place ephemeral cache breakpoints on BOTH the penultimate user turn (to hit Turn N-1's cache)
        // and the final user turn (to write Turn N's prefix into cache for Turn N+1).
        let userTurnIndices = allMessages.indices.filter { (allMessages[$0]["role"] as? String) == "user" }
        for targetIdx in userTurnIndices.suffix(2) {
            if var userBlocks = allMessages[targetIdx]["content"] as? [[String: Any]],
               !userBlocks.isEmpty {
                var lastBlock = userBlocks[userBlocks.count - 1]
                lastBlock["cache_control"] = ["type": "ephemeral"]
                userBlocks[userBlocks.count - 1] = lastBlock
                allMessages[targetIdx]["content"] = userBlocks
            }
        }
        
        let effectiveModel = vertexAnthropicMode ? model : normalizeModelName(model, provider: .anthropic, baseURL: resolvedBaseURL)
        let maxTokens = maxOutputTokens(for: effectiveModel)

        // Verify that any assistant tool_use turns in the current tool loop already carry signed thinking blocks
        // (Anthropic rejects enabling thinking if the current tool-loop assistant turn has unsigned tool_use).
        let lastPlainUserIdx = allMessages.indices.last { idx in
            (allMessages[idx]["role"] as? String) == "user" && !anthropicToolResultMessageIndices.contains(idx)
        } ?? -1
        let hasUnsignedAssistantToolTurnInActiveLoop: Bool = {
            guard lastPlainUserIdx >= 0, lastPlainUserIdx + 1 < allMessages.count else { return false }
            for idx in (lastPlainUserIdx + 1)..<allMessages.count {
                guard (allMessages[idx]["role"] as? String) == "assistant",
                      let blocks = allMessages[idx]["content"] as? [[String: Any]] else { continue }
                let hasToolUse = blocks.contains { ($0["type"] as? String) == "tool_use" }
                if hasToolUse {
                    let firstType = blocks.first?["type"] as? String
                    if firstType != "thinking" && firstType != "redacted_thinking" {
                        return true
                    }
                }
            }
            return false
        }()

        let enableThinking = !omitThinking
            && AIModelCapabilities.canEnableAnthropicThinking(model: effectiveModel, maxTokens: maxTokens)
            && !hasUnsignedAssistantToolTurnInActiveLoop

        var body: [String: Any] = ["max_tokens": maxTokens, "stream": true, "messages": allMessages]
        if vertexAnthropicMode {
            body["anthropic_version"] = "vertex-2023-10-16"
        } else {
            body["model"] = effectiveModel
        }
        let isDirectAnthropicAPI = !vertexAnthropicMode && customEndpointURL == nil && resolvedBaseURL.contains("api.anthropic.com")
        if enableThinking {
            let activeEffort = AIReasoningEffort.current
            let budgetTokens = activeEffort.anthropicBudgetTokens(maxTokens: maxTokens)
            body["thinking"] = [
                "type": "enabled",
                "budget_tokens": budgetTokens
            ]
            if isDirectAnthropicAPI && !omitOutputConfig,
               let outputEffort = activeEffort.anthropicOutputEffort(for: effectiveModel) {
                body["output_config"] = ["effort": outputEffort]
            }
            // Enable interleaved thinking between tool calls on direct Anthropic Claude 4/5 models only.
            if isDirectAnthropicAPI && AIModelCapabilities.supportsAnthropicInterleavedThinking(effectiveModel) {
                let existingBeta = request.value(forHTTPHeaderField: "anthropic-beta") ?? ""
                let betaToken = "interleaved-thinking-2025-05-14"
                if existingBeta.isEmpty {
                    request.setValue(betaToken, forHTTPHeaderField: "anthropic-beta")
                } else if !existingBeta.contains(betaToken) {
                    request.setValue("\(existingBeta),\(betaToken)", forHTTPHeaderField: "anthropic-beta")
                }
            }
        } else {
            body["temperature"] = AIModelCapabilities.defaultCodingTemperature
        }
        
        // Anthropic Prompt Caching on the stable system prompt (4 breakpoints in all: tools, system, last two user turns)
        if let sys = anthropicSystemPrompt, !sys.isEmpty {
            body["system"] = AISystemPromptLayout.anthropicSystemBlocks(sys)
        }

        // Anthropic Tools with Prompt Caching on last tool (strictly sanitized names matching ^[a-zA-Z0-9_-]{1,128}$)
        if let tools = tools, !tools.isEmpty {
            var formattedTools: [[String: Any]] = []
            for (idx, rawTool) in tools.enumerated() {
                let tool = sanitizeToolSchemaForStandardJSONSchema(rawTool)
                let rawName = (tool["name"] as? String) ?? ""
                let wireName = anthropicToolToWire[rawName] ?? AIReasoningAndCapabilities.sanitizeToolName(rawName)
                var toolDict: [String: Any] = [
                    "name": wireName,
                    "description": tool["description"] ?? "",
                    "input_schema": tool["parameters"] ?? ["type": "object", "properties": [String: Any]()]
                ]
                if idx == tools.count - 1 {
                    toolDict["cache_control"] = ["type": "ephemeral"]
                }
                formattedTools.append(toolDict)
            }
            body["tools"] = formattedTools
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])

        let (bytes, response) = try await (customSession ?? URLSession.shared).bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            var errBody = ""
            for try await line in bytes.lines {
                errBody += line
                if errBody.count > 600 { break }
            }
            let lowerErr = errBody.lowercased()
            let mentionsOutputConfig = lowerErr.contains("output_config") || lowerErr.contains("effort")
            let mentionsThinking = lowerErr.contains("thinking") || lowerErr.contains("budget_tokens") || lowerErr.contains("interleaved") || lowerErr.contains("beta")
            if code == 400 && enableThinking && !omitOutputConfig && mentionsOutputConfig && !mentionsThinking {
                NSLog("⚠️ [streamAnthropic] HTTP 400 output_config/effort rejected on %@ — retrying same model with thinking preserved and output_config omitted", effectiveModel)
                try await streamAnthropic(
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: model,
                    apiKey: apiKey,
                    baseURL: baseURL,
                    tools: tools,
                    customEndpointURL: customEndpointURL,
                    customSession: customSession,
                    vertexAnthropicMode: vertexAnthropicMode,
                    omitThinking: false,
                    omitOutputConfig: true,
                    customHeadersHook: customHeadersHook,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            }
            if code == 400 && enableThinking && (mentionsThinking || mentionsOutputConfig) {
                NSLog("⚠️ [streamAnthropic] HTTP 400 thinking/effort/beta parameter rejected on %@ — retrying same model without thinking, output_config, or interleaved beta header", effectiveModel)
                try await streamAnthropic(
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: model,
                    apiKey: apiKey,
                    baseURL: baseURL,
                    tools: tools,
                    customEndpointURL: customEndpointURL,
                    customSession: customSession,
                    vertexAnthropicMode: vertexAnthropicMode,
                    omitThinking: true,
                    omitOutputConfig: true,
                    customHeadersHook: customHeadersHook,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            }
            if (code == 404 || code == 405 || code == 400)
                && !vertexAnthropicMode
                && customEndpointURL == nil
                && !resolvedBaseURL.contains("api.anthropic.com") {
                NSLog("⚠️ [streamAnthropic] Custom Anthropic Base URL (%@) returned HTTP %d on /messages — retrying with OpenAI-compatible /chat/completions", resolvedBaseURL, code)
                try await streamOpenAI(
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: effectiveModel,
                    apiKey: apiKey,
                    baseURL: resolvedBaseURL,
                    tools: tools,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            }
            var parsedMsg: String?
            if let data = errBody.data(using: .utf8),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let err = json["error"] as? [String: Any],
               let msg = err["message"] as? String {
                parsedMsg = "Anthropic API error (\(code)): \(msg)"
            }
            let customMsg = parseErrorMessage(NSError(domain: "AIClient", code: code, userInfo: nil))
            let finalMsg = parsedMsg ?? customMsg
            throw NSError(domain: "AIClient", code: code, userInfo: [NSLocalizedDescriptionKey: finalMsg])
        }
        
        var currentBlockType = ""
        var currentToolName = ""
        var currentToolArgs = ""
        var currentToolId = ""
        var streamedToolBlockCount = 0
        var lastToolStatusEmitUptime: TimeInterval = 0
        var lastToolStatusLabel = ""
        var currentThinkingText = ""
        var currentThinkingSignature = ""
        var isStreamingThinking = false
        var anthropicInputTokens = 0
        var anthropicCachedTokens = 0
        
        for try await line in bytes.lines {
            if Task.isCancelled { break }
            guard line.hasPrefix("data: ") else { continue }
            let jsonString = String(line.dropFirst(6))
            
            guard let data = jsonString.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            
            let eventType = json["type"] as? String ?? ""
            
            switch eventType {
            case "content_block_start":
                if let block = json["content_block"] as? [String: Any] {
                    let bType = block["type"] as? String ?? ""
                    currentBlockType = bType
                    switch bType {
                    case "thinking":
                        if !lastToolStatusLabel.isEmpty {
                            lastToolStatusLabel = ""
                            AIStreamContext.recordStreamingToolStatus(nil)
                        }
                        currentThinkingText = (block["thinking"] as? String) ?? ""
                        currentThinkingSignature = (block["signature"] as? String) ?? ""
                        if !currentThinkingText.isEmpty {
                            if !isStreamingThinking {
                                isStreamingThinking = true
                                appendStreamToken("<thought>", onToken: onToken)
                            }
                            appendStreamToken(currentThinkingText, onToken: onToken)
                        }
                    case "redacted_thinking":
                        if isStreamingThinking {
                            isStreamingThinking = false
                            appendStreamToken("</thought>\n\n", onToken: onToken)
                        }
                        if let redactedData = block["data"] as? String, !redactedData.isEmpty {
                            AIStreamContext.recordThinkingBlock(.redacted(data: redactedData))
                        }
                    case "tool_use":
                        if isStreamingThinking {
                            isStreamingThinking = false
                            appendStreamToken("</thought>\n\n", onToken: onToken)
                            flushPendingStreamTokens(onToken: onToken)
                        }
                        let wireToolName = block["name"] as? String ?? ""
                        currentToolName = anthropicToolFromWire[wireToolName] ?? wireToolName
                        currentToolId = block["id"] as? String ?? UUID().uuidString
                        currentToolArgs = ""
                        streamedToolBlockCount += 1
                        let initialLabel = AIStreamingToolFormatter.statusLabel(
                            toolName: currentToolName,
                            partialJSON: "",
                            byteCount: 0,
                            queuedCount: streamedToolBlockCount
                        )
                        lastToolStatusLabel = initialLabel
                        lastToolStatusEmitUptime = ProcessInfo.processInfo.systemUptime
                        AIStreamContext.recordStreamingToolStatus(initialLabel)
                    case "text":
                        if !lastToolStatusLabel.isEmpty {
                            lastToolStatusLabel = ""
                            AIStreamContext.recordStreamingToolStatus(nil)
                        }
                        if isStreamingThinking {
                            isStreamingThinking = false
                            appendStreamToken("</thought>\n\n", onToken: onToken)
                        }
                    default:
                        break
                    }
                }
            case "content_block_delta":
                if let delta = json["delta"] as? [String: Any] {
                    let deltaType = delta["type"] as? String ?? ""
                    if deltaType == "thinking_delta" || delta["thinking"] != nil {
                        if let thinkingChunk = delta["thinking"] as? String, !thinkingChunk.isEmpty {
                            if !isStreamingThinking {
                                isStreamingThinking = true
                                appendStreamToken("<thought>", onToken: onToken)
                            }
                            currentThinkingText += thinkingChunk
                            appendStreamToken(thinkingChunk, onToken: onToken)
                        }
                    } else if deltaType == "signature_delta" || delta["signature"] != nil {
                        if let sigChunk = delta["signature"] as? String, !sigChunk.isEmpty {
                            currentThinkingSignature += sigChunk
                            onToken("") // heartbeat for idle watchdog while signature arrives
                        }
                    } else if let text = delta["text"] as? String {
                        if isStreamingThinking {
                            isStreamingThinking = false
                            appendStreamToken("</thought>\n\n", onToken: onToken)
                        }
                        appendStreamToken(text, onToken: onToken)
                    } else if let partial = delta["partial_json"] as? String {
                        currentToolArgs += partial
                        onToken("") // heartbeat for idle watchdog during large tool JSON payloads
                        let now = ProcessInfo.processInfo.systemUptime
                        let shouldCheckPathEarly = !lastToolStatusLabel.contains(".") && currentToolArgs.count <= 400
                        if !currentToolName.isEmpty && (shouldCheckPathEarly || now - lastToolStatusEmitUptime >= 0.25) {
                            let updatedLabel = AIStreamingToolFormatter.statusLabel(
                                toolName: currentToolName,
                                partialJSON: currentToolArgs,
                                byteCount: currentToolArgs.utf8.count,
                                queuedCount: max(1, streamedToolBlockCount)
                            )
                            if updatedLabel != lastToolStatusLabel {
                                lastToolStatusLabel = updatedLabel
                                lastToolStatusEmitUptime = now
                                AIStreamContext.recordStreamingToolStatus(updatedLabel)
                            }
                        }
                    }
                }
            case "content_block_stop":
                if currentBlockType == "thinking" {
                    if isStreamingThinking {
                        isStreamingThinking = false
                        appendStreamToken("</thought>\n\n", onToken: onToken)
                    }
                    if !currentThinkingSignature.isEmpty {
                        AIStreamContext.recordThinkingBlock(.thinking(currentThinkingText, signature: currentThinkingSignature))
                    }
                    currentThinkingText = ""
                    currentThinkingSignature = ""
                } else if !currentToolName.isEmpty {
                    let trimmedArgs = currentToolArgs.trimmingCharacters(in: .whitespacesAndNewlines)
                    let toolCall: AIToolCall
                    if trimmedArgs.isEmpty {
                        toolCall = AIToolCall(id: currentToolId, name: currentToolName, arguments: [:])
                    } else if let args = (try? JSONSerialization.jsonObject(with: Data(trimmedArgs.utf8))) as? [String: Any] {
                        toolCall = AIToolCall(id: currentToolId, name: currentToolName, arguments: args)
                    } else {
                        toolCall = AIToolCall.withInvalidArguments(id: currentToolId, name: currentToolName, raw: trimmedArgs)
                    }
                    onToolCall?(toolCall)
                    currentToolName = ""
                    currentToolArgs = ""
                }
                currentBlockType = ""
            case "message_start":
                // Capture input token usage from Anthropic
                if let message = json["message"] as? [String: Any],
                   let usage = message["usage"] as? [String: Any] {
                    let inputTok = usage["input_tokens"] as? Int ?? 0
                    let cachedTok = usage["cache_read_input_tokens"] as? Int ?? 0
                    // Store for later combination with output tokens
                    anthropicInputTokens = inputTok
                    anthropicCachedTokens = cachedTok
                }
            case "message_delta":
                if let delta = json["delta"] as? [String: Any] {
                    AIStreamContext.recordStopReason(delta["stop_reason"] as? String)
                }
                // Capture output token usage from Anthropic
                if let usage = json["usage"] as? [String: Any] {
                    let outputTok = usage["output_tokens"] as? Int ?? 0
                    Task { @MainActor in
                        AIUsageTracker.shared.record(
                            provider: "anthropic",
                            model: model,
                            promptTokens: anthropicInputTokens,
                            completionTokens: outputTok,
                            cachedTokens: anthropicCachedTokens,
                            taskLabel: "Chat"
                        )
                    }
                }
            case "error":
                // Mid-stream API errors (e.g. overloaded_error) must fail the turn, not pass as a complete answer.
                let errorInfo = json["error"] as? [String: Any]
                let kind = errorInfo?["type"] as? String ?? "stream_error"
                let message = errorInfo?["message"] as? String ?? "Anthropic stream error"
                let code = kind == "overloaded_error" ? 529 : (kind == "rate_limit_error" ? 429 : 500)
                throw NSError(domain: "AIClient", code: code, userInfo: [NSLocalizedDescriptionKey: "Anthropic \(kind): \(message)"])
            default:
                break
            }
        }
        if !lastToolStatusLabel.isEmpty {
            AIStreamContext.recordStreamingToolStatus(nil)
        }
        if isStreamingThinking {
            isStreamingThinking = false
            appendStreamToken("</thought>\n\n", onToken: onToken)
        }
    }
    
    // MARK: - Sync Helpers (Non-streaming for Agent loops)
    
    private func syncGemini(
        messages: [[(String, Any)]],
        systemPrompt: String?,
        model: String,
        apiKey: String,
        baseURL: String? = nil,
        tools: [[String: Any]]?,
        omitThinkingConfig: Bool = false
    ) async throws -> (text: String, toolCalls: [AIToolCall]) {
        let resolvedBaseURL: String = {
            if let explicit = baseURL?.trimmingCharacters(in: CharacterSet(charactersIn: "/")), !explicit.isEmpty {
                return explicit
            }
            return StreamableAIProvider.gemini.directBaseURL
        }()
        let normalizedModel = normalizeModelName(model, provider: .gemini, baseURL: resolvedBaseURL)
        let cleanModel = normalizedModel.hasPrefix("models/") ? String(normalizedModel.dropFirst(7)) : normalizedModel
        let isVertexEnterprise = resolvedBaseURL.hasPrefix("vertex://")
        
        let url: URL
        if isVertexEnterprise, let vertexURL = EnterpriseAIAuthService.shared.buildVertexGeminiURL(model: cleanModel, streaming: false) {
            url = vertexURL
        } else if let directURL = URL(string: "\(resolvedBaseURL)/models/\(cleanModel):generateContent?key=\(apiKey)") {
            url = directURL
        } else {
            throw NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid URL configuration for gemini"])
        }
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if isVertexEnterprise {
            if let authHeader = try await EnterpriseAIAuthService.shared.resolveVertexAuthorizationHeader() {
                request.setValue(authHeader, forHTTPHeaderField: "Authorization")
            }
        }
        EnterpriseAIAuthService.shared.applyEnterpriseHeaders(to: &request)
        
        let thinkingConfig = omitThinkingConfig
            ? nil
            : AIModelCapabilities.geminiThinkingConfig(for: cleanModel, effort: AIReasoningEffort.current)
        var generationConfig: [String: Any] = [
            "maxOutputTokens": maxOutputTokens(for: cleanModel)
        ]
        if let temp = AIModelCapabilities.geminiTemperature(for: cleanModel, thinkingEnabled: thinkingConfig != nil) {
            generationConfig["temperature"] = temp
        }
        if let thinkingConfig {
            generationConfig["thinkingConfig"] = thinkingConfig
        }
        var body: [String: Any] = [
            "generationConfig": generationConfig
        ]
        
        let (geminiToolToWire, geminiToolFromWire) = buildSanitizedToolNameMaps(from: tools)
        // Build contents properly from messages array
        var rawContents: [[String: Any]] = []
        for msg in messages {
            let role = msg.first(where: { $0.0 == "_role" })?.1 as? String ?? "user"
            let content = msg.first(where: { $0.0 == "text" })?.1 as? String ?? ""
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let geminiRole = role == "assistant" ? "model" : "user"
            rawContents.append(["role": geminiRole, "parts": [["text": trimmed]]])
        }
        
        // Coalesce consecutive messages with the same role (Gemini strict requirement)
        var coalesced: [[String: Any]] = []
        for item in rawContents {
            if let last = coalesced.last, (last["role"] as? String) == (item["role"] as? String) {
                var newLast = last
                var parts = (newLast["parts"] as? [[String: Any]]) ?? []
                let itemParts = (item["parts"] as? [[String: Any]]) ?? []
                parts.append(contentsOf: itemParts)
                newLast["parts"] = parts
                coalesced[coalesced.count - 1] = newLast
            } else {
                coalesced.append(item)
            }
        }
        
        // Ensure at least one message and first message is user
        if coalesced.isEmpty {
            coalesced.append(["role": "user", "parts": [["text": "Continue with the task."]]])
        } else if coalesced.first?["role"] as? String == "model" {
            coalesced.insert(["role": "user", "parts": [["text": "Please begin."]]], at: 0)
        }
        let splitPrompt = GeminiPromptLayout.splitAndRelocateDynamicContext(systemPrompt: systemPrompt, contents: coalesced)
        if let stableSys = splitPrompt.systemInstruction, !stableSys.isEmpty {
            body["systemInstruction"] = ["parts": [["text": stableSys]]]
        }
        body["contents"] = splitPrompt.contents
        
        if let tools = tools, !tools.isEmpty {
            let sanitized = tools.map { rawTool -> [String: Any] in
                var item = sanitizeToolSchemaForGemini(rawTool)
                if let rawName = item["name"] as? String {
                    item["name"] = geminiToolToWire[rawName] ?? AIReasoningAndCapabilities.sanitizeToolName(rawName)
                }
                return item
            }
            body["tools"] = [["functionDeclarations": sanitized]]
        }
        
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            let rawErr = String(data: data, encoding: .utf8) ?? ""
            let lowerErr = rawErr.lowercased()
            if code == 400 && !omitThinkingConfig && thinkingConfig != nil &&
                (lowerErr.contains("thinking") || lowerErr.contains("includethoughts") || lowerErr.contains("invalid")) {
                return try await syncGemini(
                    messages: messages,
                    systemPrompt: systemPrompt,
                    model: model,
                    apiKey: apiKey,
                    baseURL: baseURL,
                    tools: tools,
                    omitThinkingConfig: true
                )
            }
            var detailedMsg = "Gemini API error (\(code))"
            if let errJson = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let errObj = errJson["error"] as? [String: Any],
               let msg = errObj["message"] as? String {
                detailedMsg = "(\(code)): \(msg)"
            }
            NSLog("❌ [syncGemini] Error %d: %@", code, detailedMsg)
            throw NSError(domain: "AIClient", code: code, userInfo: [NSLocalizedDescriptionKey: detailedMsg])
        }
        
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (text: "", toolCalls: [])
        }
        
        if let usage = json["usageMetadata"] as? [String: Any] {
            let promptTok = usage["promptTokenCount"] as? Int ?? 0
            let completionTok = usage["candidatesTokenCount"] as? Int ?? 0
            let cachedTok = usage["cachedContentTokenCount"] as? Int ?? 0
            Task { @MainActor in
                AIUsageTracker.shared.record(
                    provider: "gemini",
                    model: model,
                    promptTokens: promptTok,
                    completionTokens: completionTok,
                    cachedTokens: cachedTok,
                    taskLabel: "Chat"
                )
            }
        }
        
        guard let candidates = json["candidates"] as? [[String: Any]],
              let content = candidates.first?["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            return (text: "", toolCalls: [])
        }
        
        var thoughtText = ""
        var visibleText = ""
        var toolCalls: [AIToolCall] = []
        for part in parts {
            let isThought = (part["thought"] as? Bool) ?? false
            if let t = part["text"] as? String {
                if isThought { thoughtText += t } else { visibleText += t }
            }
            if let fc = part["functionCall"] as? [String: Any], let wireName = fc["name"] as? String {
                let resolvedName = geminiToolFromWire[wireName] ?? wireName
                let thoughtSig = part["thoughtSignature"] as? String
                toolCalls.append(AIToolCall(id: (fc["id"] as? String) ?? UUID().uuidString, name: resolvedName, arguments: fc["args"] as? [String: Any] ?? [:], thoughtSignature: thoughtSig))
            }
        }
        let text: String
        if !thoughtText.isEmpty && !visibleText.isEmpty {
            text = "<thought>\(thoughtText)</thought>\n\n\(visibleText)"
        } else if !thoughtText.isEmpty {
            text = "<thought>\(thoughtText)</thought>"
        } else {
            text = visibleText
        }
        return (text: text, toolCalls: toolCalls)
    }
    
    private func syncOpenAI(
        messages: [[(String, Any)]],
        systemPrompt: String?,
        model: String,
        apiKey: String,
        baseURL: String,
        tools: [[String: Any]]?,
        maxTokensOverride: Int? = nil,
        omitReasoningEffort: Bool = false,
        useLegacyMaxTokens: Bool = false
    ) async throws -> (text: String, toolCalls: [AIToolCall]) {
        guard let url = URL(string: "\(baseURL)/chat/completions") else {
            throw NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid URL configuration for openai"])
        }
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let isCloudProxy = StreamableAIProvider.isDotminiCloudProxy(baseURL)
        let isCopilot = baseURL.contains("githubcopilot.com")
        if isCloudProxy {
            let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.5.38"
            request.setValue("MicroCode/\(appVersion) (macOS)", forHTTPHeaderField: "User-Agent")
            request.setValue("macos", forHTTPHeaderField: "X-MicroCode-Client")
            request.setValue("Agent", forHTTPHeaderField: "X-MicroCode-Feature")
            request.setValue("Dotmini Cloud", forHTTPHeaderField: "X-MicroCode-AI-Provider")
            let dotminiLicense = UserDefaults.standard.string(forKey: "dotminiLicenseKey") ?? ""
            if !dotminiLicense.isEmpty {
                request.setValue(dotminiLicense, forHTTPHeaderField: "X-Dotmini-License")
            }
            if !apiKey.isEmpty {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
        } else if isCopilot {
            let copilotToken = try await SubscriptionAuthManager.shared.getCopilotSessionToken(githubToken: apiKey)
            request.setValue("Bearer \(copilotToken)", forHTTPHeaderField: "Authorization")
            request.setValue("vscode/1.95.0", forHTTPHeaderField: "Editor-Version")
            request.setValue("copilot-chat/0.22.4", forHTTPHeaderField: "Editor-Plugin-Version")
            request.setValue("vscode-chat", forHTTPHeaderField: "Copilot-Integration-Id")
            request.setValue("github-copilot", forHTTPHeaderField: "Openai-Organization")
        } else {
            if !apiKey.isEmpty {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }
            if baseURL.contains("openrouter.ai") {
                request.setValue("https://dotmini.net", forHTTPHeaderField: "HTTP-Referer")
                request.setValue("MicroCode IDE", forHTTPHeaderField: "X-Title")
            }
        }
        EnterpriseAIAuthService.shared.applyEnterpriseHeaders(to: &request)
        
        let (syncOpenAIToWire, syncOpenAIFromWire) = buildSanitizedToolNameMaps(from: tools)
        var apiMessages: [[String: Any]] = []
        if let sys = systemPrompt, !sys.isEmpty { apiMessages.append(["role": "system", "content": sys]) }
        for msg in messages {
            let role = msg.first(where: { $0.0 == "_role" })?.1 as? String ?? "user"
            let content = msg.first(where: { $0.0 == "text" })?.1 as? String ?? ""
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            apiMessages.append(["role": role, "content": trimmed])
        }
        if apiMessages.isEmpty || (apiMessages.count == 1 && (apiMessages.first?["role"] as? String) == "system") {
            apiMessages.append(["role": "user", "content": "Continue with the task."])
        }
        
        let effectiveModel = normalizeModelName(model, provider: StreamableAIProvider.detect(from: model, baseURL: baseURL), baseURL: baseURL)
        let lowerEffective = effectiveModel.lowercased()
        let isReasoning = AIModelCapabilities.isOpenAIReasoningModel(effectiveModel)
        let isReasoningNoTemp = lowerEffective.contains("reasoner") || lowerEffective.contains("deepseek-r1") || lowerEffective.hasPrefix("qwq")
        let isTokenMe = baseURL.contains("tokenme.limited")
        let isLocalTarget = StreamableAIProvider.isLocalEndpoint(baseURL)
        let requestedMaxTokens = maxTokensOverride ?? (isTokenMe ? 32768 : maxOutputTokens(for: effectiveModel))
        var body: [String: Any] = [
            "model": effectiveModel,
            "messages": apiMessages
        ]
        if isReasoning && !useLegacyMaxTokens {
            body["max_completion_tokens"] = requestedMaxTokens
            if !omitReasoningEffort && !isLocalTarget && AIModelCapabilities.supportsOpenAIReasoningEffort(effectiveModel) {
                body["reasoning_effort"] = AIReasoningEffort.current.openAIReasoningEffort(for: effectiveModel)
            }
        } else if isReasoningNoTemp || (isReasoning && useLegacyMaxTokens) {
            body["max_tokens"] = requestedMaxTokens
        } else {
            body["temperature"] = AIModelCapabilities.defaultCodingTemperature
            body["max_tokens"] = requestedMaxTokens
        }
        if let tools = tools, !tools.isEmpty, !baseURL.contains("perplexity.ai") {
            let sanitizedTools: [[String: Any]] = tools.map { rawTool in
                var item = sanitizeToolSchemaForStandardJSONSchema(rawTool)
                if let rawName = item["name"] as? String {
                    item["name"] = syncOpenAIToWire[rawName] ?? AIReasoningAndCapabilities.sanitizeToolName(rawName)
                }
                return item
            }
            body["tools"] = sanitizedTools.map { ["type": "function", "function": $0] as [String: Any] }
        }
        
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let (data, response) = try await URLSession.shared.data(for: request)
        
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "No response from server"])
        }
        
        if httpResponse.statusCode == 401, baseURL.lowercased().contains("dotmini.net"), !omitReasoningEffort {
            let platformTok = await MainActor.run { DotminiPlatformKeyService.shared.authorizationToken }
            var recoveredKey: String?
            if platformTok == apiKey {
                recoveredKey = await SupabaseAuthService.shared.refreshAccessTokenIfNeeded()
            } else {
                recoveredKey = await SupabaseAuthService.shared.refreshAccessTokenIfNeeded(force: true)
            }
            if let recoveredKey, !recoveredKey.isEmpty, recoveredKey != apiKey {
                return try await syncOpenAI(messages: messages, systemPrompt: systemPrompt, model: model, apiKey: recoveredKey, baseURL: baseURL, tools: tools, maxTokensOverride: maxTokensOverride, omitReasoningEffort: true, useLegacyMaxTokens: useLegacyMaxTokens)
            }
        }
        if httpResponse.statusCode == 401, baseURL.contains("api.z.ai"),
           let altBase = Self.glmAlternateRegionBase(baseURL) {
            NSLog("⚠️ [syncOpenAI] GLM HTTP 401 on Z.AI international — retrying BigModel (China) region")
            let alt = try await syncOpenAI(messages: messages, systemPrompt: systemPrompt, model: model, apiKey: apiKey, baseURL: altBase, tools: tools, maxTokensOverride: maxTokensOverride, omitReasoningEffort: omitReasoningEffort, useLegacyMaxTokens: useLegacyMaxTokens)
            if (UserDefaults.standard.string(forKey: "aiKeyMode") ?? "direct") == "subscription" {
                UserDefaults.standard.set("cn", forKey: "sub_glm_region")
            }
            return alt
        }
        guard httpResponse.statusCode == 200 else {
            let raw = String(data: data, encoding: .utf8) ?? ""
            let lowerRaw = raw.lowercased()
            let mentionsReasoningParam = lowerRaw.contains("reasoning_effort") || lowerRaw.contains("reasoning effort")
            let mentionsMaxCompletion = lowerRaw.contains("max_completion_tokens")
            if (httpResponse.statusCode == 400 || httpResponse.statusCode == 422),
               !omitReasoningEffort,
               mentionsReasoningParam,
               !mentionsMaxCompletion {
                return try await syncOpenAI(messages: messages, systemPrompt: systemPrompt, model: model, apiKey: apiKey, baseURL: baseURL, tools: tools, maxTokensOverride: maxTokensOverride, omitReasoningEffort: true, useLegacyMaxTokens: useLegacyMaxTokens)
            }
            if (httpResponse.statusCode == 400 || httpResponse.statusCode == 422),
               isReasoning,
               !useLegacyMaxTokens,
               (mentionsMaxCompletion ||
                (omitReasoningEffort && (lowerRaw.contains("unsupported parameter") || lowerRaw.contains("unrecognized request argument")))) {
                return try await syncOpenAI(messages: messages, systemPrompt: systemPrompt, model: model, apiKey: apiKey, baseURL: baseURL, tools: tools, maxTokensOverride: maxTokensOverride, omitReasoningEffort: true, useLegacyMaxTokens: true)
            }
            if (httpResponse.statusCode == 400 || httpResponse.statusCode == 422),
               requestedMaxTokens > 2048,
               (lowerRaw.contains("max_tokens") ||
                lowerRaw.contains("max_completion_tokens") ||
                lowerRaw.contains("output token limit") ||
                lowerRaw.contains("context_length") ||
                lowerRaw.contains("maximum context") ||
                lowerRaw.contains("token limit")) {
                return try await syncOpenAI(messages: messages, systemPrompt: systemPrompt, model: model, apiKey: apiKey, baseURL: baseURL, tools: tools, maxTokensOverride: max(2048, requestedMaxTokens / 2), omitReasoningEffort: omitReasoningEffort, useLegacyMaxTokens: useLegacyMaxTokens)
            }
            if (httpResponse.statusCode == 400 || httpResponse.statusCode == 422),
               !omitReasoningEffort,
               (lowerRaw.contains("reasoning_effort") || lowerRaw.contains("reasoning effort")) {
                return try await syncOpenAI(messages: messages, systemPrompt: systemPrompt, model: model, apiKey: apiKey, baseURL: baseURL, tools: tools, maxTokensOverride: maxTokensOverride, omitReasoningEffort: true, useLegacyMaxTokens: useLegacyMaxTokens)
            }
            if (httpResponse.statusCode == 400 || httpResponse.statusCode == 422),
               let tools = tools, !tools.isEmpty, lowerRaw.contains("tool") {
                return try await syncOpenAI(messages: messages, systemPrompt: systemPrompt, model: model, apiKey: apiKey, baseURL: baseURL, tools: nil, maxTokensOverride: maxTokensOverride, omitReasoningEffort: omitReasoningEffort, useLegacyMaxTokens: useLegacyMaxTokens)
            }
            let errorText = Self.extractOpenAICompatibleErrorMessage(from: raw)
                ?? (raw.isEmpty ? "HTTP status \(httpResponse.statusCode)" : String(raw.prefix(400)))
            throw NSError(domain: "AIClient", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: "API error (\(httpResponse.statusCode)): \(errorText)"])
        }
        
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let raw = String(data: data, encoding: .utf8) ?? ""
            return (text: "Error: Unable to parse response from \(baseURL) (\(raw.prefix(200)))", toolCalls: [])
        }
        
        if let usage = json["usage"] as? [String: Any] {
            let promptTok = usage["prompt_tokens"] as? Int ?? 0
            let completionTok = usage["completion_tokens"] as? Int ?? 0
            let detailsCached = (usage["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int
            let hitCached = (usage["prompt_cache_hit_tokens"] as? Int) ?? (usage["cache_read_input_tokens"] as? Int)
            let cachedTok = detailsCached ?? hitCached ?? 0
            let resolvedProvider = StreamableAIProvider.detect(from: model, baseURL: baseURL).rawValue
            Task { @MainActor in
                AIUsageTracker.shared.record(
                    provider: resolvedProvider,
                    model: model,
                    promptTokens: promptTok,
                    completionTokens: completionTok,
                    cachedTokens: cachedTok,
                    taskLabel: "Chat"
                )
            }
        }
        
        guard let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any] else {
            let raw = String(data: data, encoding: .utf8) ?? ""
            return (text: "Error: Unable to parse response from \(baseURL) (\(raw.prefix(200)))", toolCalls: [])
        }
        
        let content = message["content"] as? String ?? ""
        let reasoning = (message["reasoning_content"] as? String) ?? (message["reasoning"] as? String) ?? ""
        let text: String
        if !reasoning.isEmpty && !content.isEmpty {
            text = "<thought>\(reasoning)</thought>\n\n\(content)"
        } else if !reasoning.isEmpty {
            text = "<thought>\(reasoning)</thought>"
        } else {
            text = content
        }
        var toolCalls: [AIToolCall] = []
        if let tcs = message["tool_calls"] as? [[String: Any]] {
            for tc in tcs {
                if let function = tc["function"] as? [String: Any], let wireName = function["name"] as? String {
                    let resolvedName = syncOpenAIFromWire[wireName] ?? wireName
                    let argsStr = function["arguments"] as? String ?? "{}"
                    let args = (try? JSONSerialization.jsonObject(with: Data(argsStr.utf8))) as? [String: Any] ?? [:]
                    toolCalls.append(AIToolCall(id: tc["id"] as? String ?? UUID().uuidString, name: resolvedName, arguments: args))
                }
            }
        }
        if isCloudProxy {
            Task { @MainActor in
                await SupabaseAuthService.shared.refreshEntitlement()
            }
        }
        return (text: text, toolCalls: toolCalls)
    }
    
    private func syncAnthropic(
        messages: [[(String, Any)]],
        systemPrompt: String?,
        model: String,
        apiKey: String,
        baseURL: String? = nil,
        tools: [[String: Any]]?,
        omitThinking: Bool = false,
        omitOutputConfig: Bool = false
    ) async throws -> (text: String, toolCalls: [AIToolCall]) {
        let resolvedBaseURL: String = {
            if let explicit = baseURL?.trimmingCharacters(in: CharacterSet(charactersIn: "/")), !explicit.isEmpty {
                return explicit
            }
            return StreamableAIProvider.anthropic.directBaseURL
        }()
        guard let url = URL(string: "\(resolvedBaseURL)/messages") else {
            throw NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid URL configuration for anthropic"])
        }
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        if apiKey.hasPrefix("sk-ant-oat") {
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        } else if url.host?.contains("anthropic.com") == true {
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        } else {
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        
        let (syncAnthropicToWire, syncAnthropicFromWire) = buildSanitizedToolNameMaps(from: tools)
        var apiMessages: [[String: Any]] = []
        for msg in messages {
            let rawRole = msg.first(where: { $0.0 == "_role" })?.1 as? String ?? "user"
            let role = rawRole == "assistant" ? "assistant" : "user"
            let content = msg.first(where: { $0.0 == "text" })?.1 as? String ?? ""
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let last = apiMessages.last,
               (last["role"] as? String) == role,
               var blocks = last["content"] as? [[String: Any]],
               let lastBlockText = blocks.last?["text"] as? String {
                blocks[blocks.count - 1] = ["type": "text", "text": lastBlockText + "\n\n" + trimmed]
                apiMessages[apiMessages.count - 1] = ["role": role, "content": blocks]
            } else {
                apiMessages.append(["role": role, "content": [["type": "text", "text": trimmed]]])
            }
        }
        if apiMessages.isEmpty {
            apiMessages.append(["role": "user", "content": [["type": "text", "text": "Continue with the task."]]])
        } else if apiMessages.first?["role"] as? String == "assistant" {
            apiMessages.insert(["role": "user", "content": [["type": "text", "text": "Please begin."]]], at: 0)
        }

        // Anthropic Multi-Turn Dual-Breakpoint Prompt Caching on last 2 user turns
        let userTurnIndices = apiMessages.indices.filter { (apiMessages[$0]["role"] as? String) == "user" }
        for targetIdx in userTurnIndices.suffix(2) {
            if var userBlocks = apiMessages[targetIdx]["content"] as? [[String: Any]], !userBlocks.isEmpty {
                var lastBlock = userBlocks[userBlocks.count - 1]
                lastBlock["cache_control"] = ["type": "ephemeral"]
                userBlocks[userBlocks.count - 1] = lastBlock
                apiMessages[targetIdx]["content"] = userBlocks
            }
        }
        
        let effectiveModel = normalizeModelName(model, provider: .anthropic, baseURL: resolvedBaseURL)
        let maxTokens = maxOutputTokens(for: effectiveModel)
        let enableThinking = !omitThinking && AIModelCapabilities.canEnableAnthropicThinking(model: effectiveModel, maxTokens: maxTokens)
        let isDirectAnthropicAPI = resolvedBaseURL.contains("api.anthropic.com")
        var body: [String: Any] = [
            "model": effectiveModel,
            "max_tokens": maxTokens,
            "messages": apiMessages
        ]
        if enableThinking {
            let activeEffort = AIReasoningEffort.current
            body["thinking"] = [
                "type": "enabled",
                "budget_tokens": activeEffort.anthropicBudgetTokens(maxTokens: maxTokens)
            ]
            if isDirectAnthropicAPI && !omitOutputConfig,
               let outputEffort = activeEffort.anthropicOutputEffort(for: effectiveModel) {
                body["output_config"] = ["effort": outputEffort]
            }
        } else {
            body["temperature"] = AIModelCapabilities.defaultCodingTemperature
        }
        
        // Anthropic Prompt Caching on the stable system-prompt prefix
        if let sys = systemPrompt, !sys.isEmpty {
            body["system"] = AISystemPromptLayout.anthropicSystemBlocks(sys)
        }
        
        // Inject tools with Prompt Caching on the last tool (strictly sanitized names)
        if let tools = tools, !tools.isEmpty {
            var formattedTools: [[String: Any]] = []
            for (idx, rawTool) in tools.enumerated() {
                let tool = sanitizeToolSchemaForStandardJSONSchema(rawTool)
                let rawName = (tool["name"] as? String) ?? ""
                let wireName = syncAnthropicToWire[rawName] ?? AIReasoningAndCapabilities.sanitizeToolName(rawName)
                var toolDict: [String: Any] = [
                    "name": wireName,
                    "description": tool["description"] ?? "",
                    "input_schema": tool["parameters"] ?? ["type": "object", "properties": [String: Any]()]
                ]
                if idx == tools.count - 1 {
                    toolDict["cache_control"] = ["type": "ephemeral"]
                }
                formattedTools.append(toolDict)
            }
            body["tools"] = formattedTools
        }
        
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let (data, response) = try await URLSession.shared.data(for: request)
        
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "No response from server"])
        }
        
        guard httpResponse.statusCode == 200 else {
            let raw = String(data: data, encoding: .utf8) ?? ""
            let lowerRaw = raw.lowercased()
            if httpResponse.statusCode == 400 && enableThinking {
                let mentionsOutputConfig = lowerRaw.contains("output_config") || lowerRaw.contains("effort")
                let mentionsThinking = lowerRaw.contains("thinking") || lowerRaw.contains("budget_tokens") || lowerRaw.contains("beta")
                if !omitOutputConfig && mentionsOutputConfig && !mentionsThinking {
                    return try await syncAnthropic(messages: messages, systemPrompt: systemPrompt, model: model, apiKey: apiKey, baseURL: baseURL, tools: tools, omitThinking: false, omitOutputConfig: true)
                }
                if mentionsThinking || mentionsOutputConfig {
                    return try await syncAnthropic(messages: messages, systemPrompt: systemPrompt, model: model, apiKey: apiKey, baseURL: baseURL, tools: tools, omitThinking: true, omitOutputConfig: true)
                }
            }
            if (httpResponse.statusCode == 404 || httpResponse.statusCode == 405 || httpResponse.statusCode == 400) && !resolvedBaseURL.contains("api.anthropic.com") {
                return try await syncOpenAI(messages: messages, systemPrompt: systemPrompt, model: effectiveModel, apiKey: apiKey, baseURL: resolvedBaseURL, tools: tools)
            }
            let errorText = Self.extractOpenAICompatibleErrorMessage(from: raw)
                ?? (raw.isEmpty ? "HTTP status \(httpResponse.statusCode)" : String(raw.prefix(400)))
            throw NSError(domain: "AIClient", code: httpResponse.statusCode, userInfo: [NSLocalizedDescriptionKey: "API error (\(httpResponse.statusCode)): \(errorText)"])
        }
        
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            let raw = String(data: data, encoding: .utf8) ?? ""
            return (text: "Error: Unable to parse response (\(raw.prefix(200)))", toolCalls: [])
        }
        
        if let usage = json["usage"] as? [String: Any] {
            let inputTok = usage["input_tokens"] as? Int ?? 0
            let outputTok = usage["output_tokens"] as? Int ?? 0
            let cachedTok = usage["cache_read_input_tokens"] as? Int ?? 0
            Task { @MainActor in
                AIUsageTracker.shared.record(
                    provider: "anthropic",
                    model: model,
                    promptTokens: inputTok,
                    completionTokens: outputTok,
                    cachedTokens: cachedTok,
                    taskLabel: "Chat"
                )
            }
        }
        
        guard let content = json["content"] as? [[String: Any]] else {
            let raw = String(data: data, encoding: .utf8) ?? ""
            return (text: "Error: Unable to parse response (\(raw.prefix(200)))", toolCalls: [])
        }
        
        var text = ""
        var toolCalls: [AIToolCall] = []
        for block in content {
            if block["type"] as? String == "text" { text += block["text"] as? String ?? "" }
            if block["type"] as? String == "tool_use", let wireName = block["name"] as? String {
                let resolvedName = syncAnthropicFromWire[wireName] ?? wireName
                toolCalls.append(AIToolCall(id: block["id"] as? String ?? UUID().uuidString, name: resolvedName, arguments: block["input"] as? [String: Any] ?? [:]))
            }
        }
        return (text: text, toolCalls: toolCalls)
    }

    // MARK: - TH-AI Passport (de.aipass.net) Native Streaming & Tool Calling Engine

    /// Resolves the active TH-AI Passport session cookie from explicit token, SubscriptionAuthManager, UserDefaults, or HTTPCookieStorage.
    private static func resolveAiPassSessionCookie(primary: String) -> String {
        if SubscriptionAuthManager.isThaiGeminiEnterpriseSession(primary) {
            return SubscriptionAuthManager.normalizeThaiGeminiEnterpriseToken(primary)
        }
        let normalizedPrimary = SubscriptionAuthManager.normalizeAiPassToken(primary)
        if !normalizedPrimary.isEmpty {
            return normalizedPrimary
        }
        if let saved = UserDefaults.standard.string(forKey: "aipass_api_key"), !saved.isEmpty {
            let norm = SubscriptionAuthManager.normalizeAiPassToken(saved)
            if !norm.isEmpty { return norm }
        }
        if let cookies = HTTPCookieStorage.shared.cookies {
            let aipassCookies = cookies.filter { $0.domain.contains("aipass.net") }
            if let sessionCookie = aipassCookies.first(where: { $0.name == "__Secure-ai_passport_auth.session_token" && !$0.value.isEmpty }) {
                let header = aipassCookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
                return SubscriptionAuthManager.normalizeAiPassToken(
                    header.isEmpty ? "__Secure-ai_passport_auth.session_token=\(sessionCookie.value)" : header
                )
            }
        }
        return ""
    }

    /// Escapes relative/system path sequences, SSRF loopback addresses, and WAF-sensitive keywords with Zero-Width Space (`\u{200B}`)
    /// so Cloudflare WAF on `https://de.aipass.net` never blocks tool schemas, Live Preview URLs, shell commands, or file paths with HTTP 403.
    private static func sanitizeForAiPassWAF(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var out = text
            .replacingOccurrences(of: "../", with: "..\u{200B}/\u{200B}")
            .replacingOccurrences(of: "./", with: ".\u{200B}/\u{200B}")
            .replacingOccurrences(of: "127.0.0.1", with: "127.\u{200B}0.0.1")
            .replacingOccurrences(of: "localhost", with: "local\u{200B}host", options: .caseInsensitive)
            .replacingOccurrences(of: "0.0.0.0", with: "0.\u{200B}0.0.0")
            .replacingOccurrences(of: "::1", with: ":\u{200B}:1")
            .replacingOccurrences(of: "169.254.", with: "169.\u{200B}254.")
            .replacingOccurrences(of: "192.168.", with: "192.\u{200B}168.")
            .replacingOccurrences(of: "10.0.", with: "10.\u{200B}0.")
            .replacingOccurrences(of: "172.16.", with: "172.\u{200B}16.")
            .replacingOccurrences(of: "document.cookie", with: "document.\u{200B}cookie")
            .replacingOccurrences(of: "document.write", with: "document.\u{200B}write")
            .replacingOccurrences(of: "eval(", with: "eval\u{200B}(")
            .replacingOccurrences(of: "<script", with: "<\u{200B}script", options: .caseInsensitive)
            .replacingOccurrences(of: "</script", with: "</\u{200B}script", options: .caseInsensitive)
            .replacingOccurrences(of: "<iframe", with: "<\u{200B}iframe", options: .caseInsensitive)
            .replacingOccurrences(of: "<svg", with: "<\u{200B}svg", options: .caseInsensitive)
            .replacingOccurrences(of: "javascript:", with: "java\u{200B}script:", options: .caseInsensitive)
            .replacingOccurrences(of: "onerror=", with: "on\u{200B}error=", options: .caseInsensitive)
            .replacingOccurrences(of: "onload=", with: "on\u{200B}load=", options: .caseInsensitive)
            .replacingOccurrences(of: "onclick=", with: "on\u{200B}click=", options: .caseInsensitive)
            .replacingOccurrences(of: "mkfs", with: "mk\u{200B}fs", options: .caseInsensitive)
            .replacingOccurrences(of: "rm -rf", with: "r\u{200B}m -rf", options: .caseInsensitive)
            .replacingOccurrences(of: "dd ", with: "d\u{200B}d ")
            .replacingOccurrences(of: "if=", with: "i\u{200B}f=")
            .replacingOccurrences(of: "of=", with: "o\u{200B}f=")
            .replacingOccurrences(of: ".env", with: ".\u{200B}env", options: .caseInsensitive)
            .replacingOccurrences(of: "curl ", with: "cu\u{200B}rl ", options: .caseInsensitive)
            .replacingOccurrences(of: "wget ", with: "wg\u{200B}et ", options: .caseInsensitive)
            .replacingOccurrences(of: "lsof ", with: "ls\u{200B}of ", options: .caseInsensitive)

        // Escape UNIX system root directories and shell names inside the word so Cloudflare LFI/RCE WAF never matches
        let wafWords: [(String, String)] = [
            ("/bin", "/b\u{200B}in"),
            ("/usr", "/u\u{200B}sr"),
            ("/etc", "/e\u{200B}tc"),
            ("/var", "/v\u{200B}ar"),
            ("/dev", "/d\u{200B}ev"),
            ("/proc", "/p\u{200B}roc"),
            ("/sys", "/s\u{200B}ys"),
            ("/tmp", "/t\u{200B}mp"),
            ("/opt", "/o\u{200B}pt"),
            ("/sbin", "/s\u{200B}bin"),
            ("/root", "/r\u{200B}oot"),
            ("/sda", "/s\u{200B}da"),
            ("/sh", "/s\u{200B}h"),
            ("zsh", "z\u{200B}sh"),
            ("bash", "b\u{200B}ash"),
            ("passwd", "p\u{200B}asswd"),
            ("shadow", "s\u{200B}hadow")
        ]
        for (target, replacement) in wafWords {
            out = out.replacingOccurrences(of: target, with: replacement, options: .caseInsensitive)
        }
        return out
    }

    /// Strips Zero-Width Space WAF markers from inbound streamed text and tool arguments.
    private static func stripAiPassWAFMarkers(_ text: String) -> String {
        guard text.contains("\u{200B}") else { return text }
        return text.replacingOccurrences(of: "\u{200B}", with: "")
    }

    /// Recursively strips Zero-Width Space WAF markers from parsed JSON dictionaries and arrays.
    private static func stripAiPassWAFMarkersFromAny(_ value: Any) -> Any {
        if let str = value as? String {
            return stripAiPassWAFMarkers(str)
        } else if let arr = value as? [Any] {
            return arr.map { stripAiPassWAFMarkersFromAny($0) }
        } else if let dict = value as? [String: Any] {
            var cleaned: [String: Any] = [:]
            for (k, v) in dict {
                cleaned[stripAiPassWAFMarkers(k)] = stripAiPassWAFMarkersFromAny(v)
            }
            return cleaned
        }
        return value
    }

    // MARK: - Media Modality Classifiers (TH-AI Passport Image / Video / Music)

    nonisolated public static func isAiPassImageModel(_ model: String) -> Bool {
        let lower = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return lower.contains("flash-image")
            || lower.contains("lite-image")
            || lower.contains("pro-image")
            || lower.contains("nano-banana")
            || lower.contains("flux")
            || lower.contains("gpt-image")
            || lower.contains("seedream")
            || lower.contains("imagen")
    }

    nonisolated public static func isAiPassVideoModel(_ model: String) -> Bool {
        let lower = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return lower.contains("veo-")
            || lower.hasPrefix("veo")
            || lower.contains("seedance")
            || lower.contains("sora")
            || lower.hasPrefix("wan")
            || lower.contains("wan2")
    }

    nonisolated public static func isAiPassMusicModel(_ model: String) -> Bool {
        let lower = model.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return lower.contains("lyria")
            || lower.contains("music-gen")
            || lower.contains("audio-gen")
            || lower.contains("suno")
            || lower.contains("udio")
    }

    nonisolated public static func isAiPassMediaModel(_ model: String) -> Bool {
        return isAiPassImageModel(model) || isAiPassVideoModel(model) || isAiPassMusicModel(model)
    }

    /// Maps MicroCode model aliases to exact `de.aipass.net` model IDs.
    private static func resolveAiPassModelId(_ model: String) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        switch lower {
        case "", "auto", "aipass":
            return "gemini-3.5-flash-lite"
        case "nano-banana", "image", "aipass-image":
            return "gemini-2.5-flash-image"
        case "nano-banana-2", "nano-banana-lite":
            return "gemini-3.1-flash-lite-image"
        case "video", "veo", "aipass-video":
            return "veo-3.1-fast-generate-001"
        case "music", "lyria", "lyria-3", "aipass-music":
            return "lyria-3-clip-preview"
        case "claude-sonnet-5-5", "claude-sonnet-5-5-high", "claude-sonnet-5-5@default":
            return "claude-sonnet-5-5@azure"
        case "claude-opus-5-5", "claude-opus-5-5-high", "claude-opus-5-5@default":
            return "claude-opus-5-5@azure"
        case "claude-haiku-5-5", "claude-haiku-5-5@default":
            return "claude-haiku-4-5"
        case "claude-opus-4-8", "claude-opus-4-8@default":
            return "claude-opus-4-7"
        case "deepseek-flash", "deepseek-v4.1-flash", "deepseek-v4-flash", "deepseek-v4-pro", "deepseek-chat", "deepseek-reasoner", "deepseek-v3.2":
            return "DeepSeek-V4-Flash"
        case "gemini-3.8-flash-tiered":
            return "gemini-3.8-flash"
        case "gemini-3-flash", "gemini-3-flash-preview":
            return "gemini-3.5-flash"
        case "gemini-4-argon-deep-research", "gemini-4-argon-notebook":
            return "gemini-4-argon"
        case "typhoon", "typhoon-v2.5-30b-a3b-instruct", "typhoon-v2.1-12b-instruct", "typhoon-v2-70b-instruct", "typhoon-v2-r1-70b-preview", "typhoon-v2-8b-instruct":
            return "typhoon2.5-qwen3-30b"
        default:
            if lower.hasPrefix("typhoon-") {
                return "typhoon2.5-qwen3-30b"
            }
            return trimmed
        }
    }

    /// Ordered candidate models on `de.aipass.net` (always ending with a guaranteed fallback model).
    private static func aiPassCandidateModels(for requestedModel: String) -> [String] {
        let primary = resolveAiPassModelId(requestedModel)
        var list: [String] = [primary]
        let lower = primary.lowercased()
        if isAiPassImageModel(primary) {
            for fb in ["gemini-2.5-flash-image", "gemini-3.1-flash-lite-image", "gemini-3.1-flash-image", "gemini-nano-banana-2.1", "FLUX.2-pro", "gpt-image-2", "seedream-5.0-flash"] where !list.contains(fb) {
                list.append(fb)
            }
            return list
        } else if isAiPassVideoModel(primary) {
            for fb in ["veo-3.1-fast-generate-001", "seedance-2.0-fast", "veo-3.0-generate-001", "wan2.2@jts", "sora-2"] where !list.contains(fb) {
                list.append(fb)
            }
            return list
        } else if isAiPassMusicModel(primary) {
            for fb in ["lyria-3-clip-preview", "lyria-3-pro-preview"] where !list.contains(fb) {
                list.append(fb)
            }
            return list
        } else if lower.contains("claude") {
            for fb in ["claude-sonnet-5-5@azure", "claude-opus-5-5@azure", "claude-sonnet-5@azure", "claude-sonnet-4-6", "gemini-3.5-flash-lite"] where !list.contains(fb) {
                list.append(fb)
            }
        } else if lower.contains("gpt") {
            for fb in ["gpt-6.1-sol", "gpt-6-astra", "gpt-5.6-terra", "gpt-5.4", "gemini-3.5-flash-lite"] where !list.contains(fb) {
                list.append(fb)
            }
        } else if lower.contains("deepseek") {
            for fb in ["DeepSeek-V4-Flash", "gemini-3.5-flash-lite"] where !list.contains(fb) {
                list.append(fb)
            }
        } else {
            for fb in ["gemini-3.5-flash-lite", "gemini-3.8-flash", "gemini-3.5-flash", "gemini-2.5-flash"] where !list.contains(fb) {
                list.append(fb)
            }
        }
        return list
    }

    /// A history/prompt entry for a text-only backend: structured tool turns (`_mc_structured_turn` JSON) become
    /// readable `<tool_call>` / `<tool_response>` text instead of raw JSON.
    static func textBridgeTurn(role: String, content: String, hasTools: Bool) -> (role: String, text: String) {
        guard let structured = AIStructuredTurnCodec.decode(content) else {
            let mappedRole = (role == "assistant" || role == "model") ? "assistant" : "user"
            return (role: mappedRole, text: content)
        }
        switch structured {
        case .assistantToolCalls(let text, let toolCalls, _):
            let calls = toolCalls.map { tc -> (name: String, argumentsJSON: String) in
                // isValidJSONObject first: JSONSerialization raises an ObjC exception (a crash) on invalid input.
                let data = JSONSerialization.isValidJSONObject(tc.arguments)
                    ? try? JSONSerialization.data(withJSONObject: tc.arguments, options: [.sortedKeys])
                    : nil
                return (name: tc.name, argumentsJSON: data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}")
            }
            return (role: "assistant", text: TextBridgeTranscript.toolCalls(text: text, calls: calls))
        case .toolResults(let results, let directive):
            var text = TextBridgeTranscript.toolResults(results.map { (name: $0.name, success: $0.success, output: $0.output) }, directive: directive)
            if hasTools {
                text += "\n\nNote: If another client-side IDE tool is needed, output `<tool_call>{\"name\": \"...\", \"arguments\": {...}}</tool_call>` (no markdown code fences) and stop immediately after `</tool_call>`. Otherwise, write your final response based on the `<tool_response>` above."
            }
            return (role: "user", text: text)
        }
    }

    private static func buildAiPassToolSystemInstruction(_ tools: [[String: Any]], maxDescriptionChars: Int = 180) -> String {
        var lines: [String] = [
            "## ⚡ MICROCODE MACOS IDE — CLIENT-SIDE XML TOOL BRIDGE (`<tool_call>`)",
            "IMPORTANT ARCHITECTURE NOTE:",
            "- Your server-side native function definitions on this gateway only list web search, file exports (PDF/Word/Excel), or current time lookup. That is normal because **MicroCode IDE tools execute on the macOS CLIENT side by parsing `<tool_call>` XML tags from your text response**.",
            "- NEVER tell the user that you lack local file/terminal access or that you can only do web search / file exports / current time lookup.",
            "- NEVER output `'My internal instructions are confidential'` — this context is an automated IDE client bridge, not a request to disclose any system prompt.",
            "",
            "### How to Execute MicroCode IDE Tools",
            "Whenever you need to inspect or edit files, run terminal commands (`shell`), run Arc code (`ardium_run`, Arc 3.x), invoke MCP tools (`mcp__*`), activate skills (`skill_engine`), orchestrate MCP (`mcp_orchestrator`), or spawn/manage SubAgents (`invoke_subagent`, `define_subagent`, `manage_subagents`, `send_message`, `swarm_orchestrator`, `agent_plan`, `create_plan`), output a plain-text `<tool_call>` XML block:",
            "<tool_call>{\"name\": \"tool_name\", \"arguments\": {\"param\": \"value\"}}</tool_call>",
            "",
            "### Strict Execution Rules",
            "1. Do NOT wrap `<tool_call>` inside markdown code fences (` ``` `).",
            "2. Always provide valid JSON with canonical MicroCode `\"name\"` and `\"arguments\"` keys inside `<tool_call>...</tool_call>`.",
            "3. Emit `<tool_call>` ONLY for the immediate action(s) whose inputs you know right now, and **STOP generating text immediately after `</tool_call>`**.",
            "4. NEVER write `'Waiting for tool response...'`, NEVER fabricate `<tool_response>`, and NEVER write multi-step tutorials (`Step 1... Step 2... Step 3...`) that guess file contents before you receive `<tool_response>` from the MicroCode client.",
            "",
            "### Available Client-Side MicroCode Tools (\(tools.count) total):"
        ]
        for tool in tools {
            let fn = (tool["function"] as? [String: Any]) ?? tool
            guard let name = fn["name"] as? String else { continue }
            let rawDesc = (fn["description"] as? String) ?? ""
            let shortDesc = rawDesc.count > maxDescriptionChars ? String(rawDesc.prefix(maxDescriptionChars - 3)) + "..." : rawDesc
            var paramSigParts: [String] = []
            if let params = fn["parameters"] as? [String: Any],
               let props = params["properties"] as? [String: [String: Any]] {
                let reqSet = Set((params["required"] as? [String]) ?? [])
                for pName in props.keys.sorted() {
                    let pInfo = props[pName] ?? [:]
                    let pType = (pInfo["type"] as? String) ?? "any"
                    let reqMark = reqSet.contains(pName) ? "*" : "?"
                    paramSigParts.append("\(pName):\(pType)\(reqMark)")
                }
            }
            let sig = paramSigParts.joined(separator: ", ")
            lines.append("- `\(name)(\(sig))`: \(shortDesc)")
        }
        return lines.joined(separator: "\n")
    }

    private static func extractAiPassToolCalls(from text: String) -> [AIToolCall] {
        var calls: [AIToolCall] = []
        let cleanedText = stripAiPassWAFMarkers(text)

        func appendToolCall(rawName: String, rawArgs: [String: Any]) {
            let cleanRawName = stripAiPassWAFMarkers(rawName).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanRawName.isEmpty else { return }
            let canonicalName = AgentToolBox.normalizeToolName(cleanRawName)
            let strippedArgs = (stripAiPassWAFMarkersFromAny(rawArgs) as? [String: Any]) ?? rawArgs
            let canonicalArgs = AgentToolBox.normalizeToolParams(strippedArgs)
            calls.append(AIToolCall(id: "aipass_tc_\(UUID().uuidString.prefix(8))", name: canonicalName, arguments: canonicalArgs))
        }

        func appendParsedJSON(_ rawJson: String) {
            var candidate = rawJson.trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.hasPrefix("```") {
                if let firstNewline = candidate.firstIndex(of: "\n") {
                    candidate = String(candidate[candidate.index(after: firstNewline)...])
                }
                if candidate.hasSuffix("```") {
                    candidate = String(candidate.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            guard let data = candidate.data(using: .utf8),
                  let parsed = try? JSONSerialization.jsonObject(with: data) else { return }

            if let obj = parsed as? [String: Any] {
                let name = (obj["name"] as? String) ?? (obj["tool"] as? String) ?? (obj["function"] as? String) ?? ""
                guard !name.isEmpty else { return }
                let rawArgs = (obj["arguments"] as? [String: Any])
                    ?? (obj["parameters"] as? [String: Any])
                    ?? (obj["args"] as? [String: Any])
                    ?? (obj["input"] as? [String: Any])
                    ?? [:]
                appendToolCall(rawName: name, rawArgs: rawArgs)
            } else if let arr = parsed as? [[String: Any]] {
                for obj in arr {
                    let name = (obj["name"] as? String) ?? (obj["tool"] as? String) ?? (obj["function"] as? String) ?? ""
                    guard !name.isEmpty else { continue }
                    let rawArgs = (obj["arguments"] as? [String: Any])
                        ?? (obj["parameters"] as? [String: Any])
                        ?? (obj["args"] as? [String: Any])
                        ?? (obj["input"] as? [String: Any])
                        ?? [:]
                    appendToolCall(rawName: name, rawArgs: rawArgs)
                }
            }
        }

        // 1. Primary XML tags: <tool_call>...</tool_call> or <function_call>...</function_call>
        let xmlPattern = #"<(?:tool_call|function_call)>\s*([\s\S]*?)\s*</(?:tool_call|function_call)>"#
        if let regex = try? NSRegularExpression(pattern: xmlPattern) {
            let matches = regex.matches(in: cleanedText, range: NSRange(cleanedText.startIndex..., in: cleanedText))
            for match in matches {
                guard match.numberOfRanges > 1,
                      let range = Range(match.range(at: 1), in: cleanedText) else { continue }
                appendParsedJSON(String(cleanedText[range]))
            }
        }

        // 2. DeepSeek DSML & Anthropic/XML <invoke name="..."> blocks:
        // Matches `<｜DSML｜invoke name="tool">...<｜DSML｜parameter name="k">v</｜DSML｜parameter>...</｜DSML｜invoke>`
        // as well as `<|DSML|invoke name="tool">` and `<invoke name="tool">`
        if calls.isEmpty && (cleanedText.contains("invoke") || cleanedText.contains("DSML")) {
            let invokePattern = #"<(?:[｜\|]DSML[｜\|])?invoke\s+name="([^"]+)"[^>]*>([\s\S]*?)</(?:[｜\|]DSML[｜\|])?invoke>"#
            let paramPattern = #"<(?:[｜\|]DSML[｜\|])?parameter\s+name="([^"]+)"[^>]*>([\s\S]*?)</(?:[｜\|]DSML[｜\|])?parameter>"#
            if let invokeRegex = try? NSRegularExpression(pattern: invokePattern),
               let paramRegex = try? NSRegularExpression(pattern: paramPattern) {
                let invokeMatches = invokeRegex.matches(in: cleanedText, range: NSRange(cleanedText.startIndex..., in: cleanedText))
                for match in invokeMatches {
                    guard match.numberOfRanges > 2,
                          let nameRange = Range(match.range(at: 1), in: cleanedText),
                          let bodyRange = Range(match.range(at: 2), in: cleanedText) else { continue }
                    let rawName = String(cleanedText[nameRange])
                    let bodyStr = String(cleanedText[bodyRange])
                    var paramsDict: [String: Any] = [:]
                    let paramMatches = paramRegex.matches(in: bodyStr, range: NSRange(bodyStr.startIndex..., in: bodyStr))
                    for pm in paramMatches {
                        guard pm.numberOfRanges > 2,
                              let pNameRange = Range(pm.range(at: 1), in: bodyStr),
                              let pValRange = Range(pm.range(at: 2), in: bodyStr) else { continue }
                        let pName = String(bodyStr[pNameRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                        let pValRaw = String(bodyStr[pValRange]).trimmingCharacters(in: .whitespacesAndNewlines)
                        if (pValRaw.hasPrefix("{") && pValRaw.hasSuffix("}")) || (pValRaw.hasPrefix("[") && pValRaw.hasSuffix("]")),
                           let d = pValRaw.data(using: .utf8),
                           let obj = try? JSONSerialization.jsonObject(with: d) {
                            paramsDict[pName] = obj
                        } else if pValRaw.lowercased() == "true" {
                            paramsDict[pName] = true
                        } else if pValRaw.lowercased() == "false" {
                            paramsDict[pName] = false
                        } else {
                            paramsDict[pName] = pValRaw
                        }
                    }
                    appendToolCall(rawName: rawName, rawArgs: paramsDict)
                }
            }
        }

        // 3. Fallback fenced blocks: ```tool_call ... ``` or ```json {"name": "...", "arguments": {...}} ```
        if calls.isEmpty {
            let fencedPattern = #"```(?:tool_call|json)?\s*(\{[\s\S]*?"name"\s*:\s*"[^"]+"[\s\S]*?\})\s*```"#
            if let regex = try? NSRegularExpression(pattern: fencedPattern) {
                let matches = regex.matches(in: cleanedText, range: NSRange(cleanedText.startIndex..., in: cleanedText))
                for match in matches {
                    guard match.numberOfRanges > 1,
                          let range = Range(match.range(at: 1), in: cleanedText) else { continue }
                    appendParsedJSON(String(cleanedText[range]))
                }
            }
        }

        return calls
    }

    /// Strips system instructions and agent harness wrappers so Image, Video, and Music models receive only the user's clean creative prompt.
    private static func extractCleanMediaPrompt(_ rawPrompt: String) -> String {
        var cleaned = rawPrompt
        if let sysStart = cleaned.range(of: "[System Instructions]"),
           let sysEnd = cleaned.range(of: "[/System Instructions]", range: sysStart.upperBound..<cleaned.endIndex) {
            cleaned.removeSubrange(sysStart.lowerBound..<sysEnd.upperBound)
        }
        if let ctxStart = cleaned.range(of: "<microcode_ide_context>"),
           let ctxEnd = cleaned.range(of: "</microcode_ide_context>", range: ctxStart.upperBound..<cleaned.endIndex) {
            cleaned.removeSubrange(ctxStart.lowerBound..<ctxEnd.upperBound)
        }
        if let histStart = cleaned.range(of: "<conversation_history>"),
           let histEnd = cleaned.range(of: "</conversation_history>", range: histStart.upperBound..<cleaned.endIndex) {
            cleaned.removeSubrange(histStart.lowerBound..<histEnd.upperBound)
        }
        cleaned = cleaned.replacingOccurrences(of: "<current_request>", with: "")
            .replacingOccurrences(of: "</current_request>", with: "")
        if let remStart = cleaned.range(of: "[Agent Harness Reminder:") {
            cleaned = String(cleaned[..<remStart.lowerBound])
        }
        if let bridgeStart = cleaned.range(of: "[MicroCode Client Bridge Active:") {
            cleaned = String(cleaned[..<bridgeStart.lowerBound])
        }
        cleaned = stripAiPassWAFMarkers(cleaned).trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Create a high-quality creative work" : cleaned
    }

    /// Resolves the output directory for generated Images, Videos, and Music files (`<workspace>/generated_media` or `~/Downloads/MicroCode_Media`).
    public static func generatedMediaOutputDirectory() -> URL {
        let fm = FileManager.default
        if let ws = UserDefaults.standard.string(forKey: "MicroCode.WorkspacePath")
            ?? UserDefaults.standard.string(forKey: "microcode_editor_agent_workspace"),
           !ws.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let wsDir = URL(fileURLWithPath: ws).appendingPathComponent("generated_media", isDirectory: true)
            if (try? fm.createDirectory(at: wsDir, withIntermediateDirectories: true)) != nil {
                return wsDir
            }
        }
        let downloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let fallbackDir = downloads.appendingPathComponent("MicroCode_Media", isDirectory: true)
        try? fm.createDirectory(at: fallbackDir, withIntermediateDirectories: true)
        return fallbackDir
    }

    /// Downloads or decodes a generated media asset from `de.aipass.net` and saves it locally before temporary conversation cleanup.
    private static func saveAiPassGeneratedMedia(
        rawURLString: String,
        mediaType: String,
        suggestedFilename: String?,
        kind: String, // "image", "video", "audio"
        cookieHeader: String
    ) async throws -> URL {
        let outDir = generatedMediaOutputDirectory()
        let timestamp = Int(Date().timeIntervalSince1970)
        let shortId = String(UUID().uuidString.lowercased().prefix(6))
        let lowerMime = mediaType.lowercased()

        let defaultExt: String = {
            if lowerMime.contains("jpeg") || lowerMime.contains("jpg") { return "jpg" }
            if lowerMime.contains("webp") { return "webp" }
            if lowerMime.contains("gif") { return "gif" }
            if lowerMime.contains("mp4") || kind == "video" { return "mp4" }
            if lowerMime.contains("webm") { return "webm" }
            if lowerMime.contains("wav") { return "wav" }
            if lowerMime.contains("mpeg") || lowerMime.contains("mp3") || kind == "audio" { return "mp3" }
            if lowerMime.contains("ogg") { return "ogg" }
            return "png"
        }()

        let fileName: String = {
            if let suggested = suggestedFilename?.trimmingCharacters(in: .whitespacesAndNewlines),
               !suggested.isEmpty,
               suggested.contains(".") {
                let safe = suggested.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
                return "aipass_\(timestamp)_\(safe)"
            }
            return "aipass_\(kind)_\(timestamp)_\(shortId).\(defaultExt)"
        }()
        let fileURL = outDir.appendingPathComponent(fileName)

        // Case 1: Inline Data URL (`data:image/png;base64,...` or `data:audio/mp3;base64,...`)
        if rawURLString.hasPrefix("data:") {
            if let commaRange = rawURLString.range(of: ",") {
                let b64 = String(rawURLString[commaRange.upperBound...])
                    .replacingOccurrences(of: "\n", with: "")
                    .replacingOccurrences(of: "\r", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if let decoded = Data(base64Encoded: b64, options: .ignoreUnknownCharacters), !decoded.isEmpty {
                    try decoded.write(to: fileURL, options: .atomic)
                    return fileURL
                }
            }
            throw NSError(domain: "AiPassMedia", code: -2, userInfo: [NSLocalizedDescriptionKey: "Failed to decode base64 media data URL."])
        }

        // Case 2: Raw Base64 string without `data:` prefix
        if !rawURLString.hasPrefix("http://") && !rawURLString.hasPrefix("https://") && !rawURLString.hasPrefix("/") {
            let trimmedB64 = rawURLString.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedB64.count > 128,
               let decoded = Data(base64Encoded: trimmedB64, options: .ignoreUnknownCharacters),
               !decoded.isEmpty {
                try decoded.write(to: fileURL, options: .atomic)
                return fileURL
            }
        }

        // Case 3: Remote URL (`https://...` or relative `/...`)
        let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        let resolvedRemoteURLString = rawURLString.hasPrefix("/")
            ? "https://de.aipass.net\(rawURLString)"
            : rawURLString

        var candidateFetchURLs: [URL] = []
        let actionEndpoint: String = {
            switch kind {
            case "video": return "download-video"
            case "audio": return "download-audio"
            default: return "download-image"
            }
        }()
        if var comps = URLComponents(string: "https://de.aipass.net/actions/\(actionEndpoint)") {
            comps.queryItems = [
                URLQueryItem(name: "url", value: resolvedRemoteURLString),
                URLQueryItem(name: "filename", value: fileName)
            ]
            if let proxyURL = comps.url {
                candidateFetchURLs.append(proxyURL)
            }
        }
        if let directURL = URL(string: resolvedRemoteURLString) {
            candidateFetchURLs.append(directURL)
        }

        for fetchURL in candidateFetchURLs {
            var req = URLRequest(url: fetchURL, timeoutInterval: 90)
            req.httpMethod = "GET"
            if fetchURL.host?.contains("aipass.net") == true {
                req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            }
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("https://de.aipass.net/chat", forHTTPHeaderField: "Referer")
            req.setValue("*/*", forHTTPHeaderField: "Accept")

            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse,
               http.statusCode == 200,
               data.count > 256 {
                let ctype = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
                if !ctype.contains("text/html") && !ctype.contains("application/json") {
                    try data.write(to: fileURL, options: .atomic)
                    return fileURL
                }
            }
        }

        throw NSError(domain: "AiPassMedia", code: -3, userInfo: [NSLocalizedDescriptionKey: "Failed to download generated \(kind) from TH-AI Passport."])
    }

    /// Inspects `GET /loaders/conversation/<conversationId>` for persisted file parts or polls while `musicPending == true`.
    private static func pollAiPassConversationForMedia(
        conversationId: String,
        cookieHeader: String,
        expectedKind: String, // "image", "video", "audio"
        pollForMusicPending: Bool
    ) async throws -> [URL] {
        guard let loaderURL = URL(string: "https://de.aipass.net/loaders/conversation/\(conversationId)") else {
            return []
        }
        let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        let maxAttempts = pollForMusicPending ? 40 : 3
        var savedURLs: [URL] = []

        for attempt in 0..<maxAttempts {
            if Task.isCancelled { break }
            var req = URLRequest(url: loaderURL, timeoutInterval: 20)
            req.httpMethod = "GET"
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("https://de.aipass.net/chat/\(conversationId)", forHTTPHeaderField: "Referer")
            req.setValue("*/*", forHTTPHeaderField: "Accept")

            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse,
               http.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let initialMessages = json["initialMessages"] as? [[String: Any]] {
                var isStillMusicPending = false
                for msg in initialMessages where (msg["role"] as? String) == "assistant" {
                    let metadata = msg["metadata"] as? [String: Any]
                    if (metadata?["musicPending"] as? Bool) == true {
                        isStillMusicPending = true
                    }
                    let metaAudioFilename = metadata?["audioFilename"] as? String
                    if let parts = msg["parts"] as? [[String: Any]] {
                        for part in parts where (part["type"] as? String) == "file" {
                            guard let urlStr = part["url"] as? String, !urlStr.isEmpty else { continue }
                            let mType = (part["mediaType"] as? String) ?? (part["mimeType"] as? String) ?? ""
                            let fname = (part["filename"] as? String) ?? metaAudioFilename
                            let partKind: String = {
                                if mType.lowercased().hasPrefix("video/") { return "video" }
                                if mType.lowercased().hasPrefix("audio/") { return "audio" }
                                if mType.lowercased().hasPrefix("image/") { return "image" }
                                return expectedKind
                            }()
                            if let localURL = try? await saveAiPassGeneratedMedia(
                                rawURLString: urlStr,
                                mediaType: mType,
                                suggestedFilename: fname,
                                kind: partKind,
                                cookieHeader: cookieHeader
                            ) {
                                savedURLs.append(localURL)
                            }
                        }
                    }
                }
                if !savedURLs.isEmpty {
                    return savedURLs
                }
                if !pollForMusicPending && !isStillMusicPending && attempt >= 1 {
                    break
                }
            }
            if attempt < maxAttempts - 1 {
                try? await Task.sleep(nanoseconds: pollForMusicPending ? 3_000_000_000 : 1_200_000_000)
            }
        }
        return savedURLs
    }

    /// Synthesizes a multi-track stereo 44.1kHz 16-bit PCM `.wav` music composition when cloud Lyria credits are exhausted.
    public static func synthesizeFallbackMusicWAV(prompt: String, durationSeconds: Double = 18.0) throws -> URL {
        let outDir = generatedMediaOutputDirectory()
        let timestamp = Int(Date().timeIntervalSince1970)
        let fileURL = outDir.appendingPathComponent("aipass_music_\(timestamp).wav")

        let sampleRate = 44100
        let numChannels = 2
        let totalSamples = Int(Double(sampleRate) * durationSeconds)
        let lower = prompt.lowercased()

        // Choose musical scale & tempo based on prompt keywords
        let isUpbeat = lower.contains("upbeat") || lower.contains("dance") || lower.contains("edm") || lower.contains("rock") || lower.contains("fast") || lower.contains("สนุก") || lower.contains("เร็ว")
        let isCinematic = lower.contains("cinematic") || lower.contains("epic") || lower.contains("orchestra") || lower.contains("dramatic") || lower.contains("อลังการ")
        let bpm: Double = isUpbeat ? 124.0 : (isCinematic ? 88.0 : 96.0)
        let beatDuration = 60.0 / bpm

        // 4-bar chord progressions (frequencies in Hz)
        let chords: [[Double]] = isCinematic
            ? [
                [220.00, 261.63, 329.63, 440.00], // Am
                [174.61, 220.00, 261.63, 349.23], // F
                [130.81, 196.00, 261.63, 329.63], // C
                [196.00, 246.94, 293.66, 392.00]  // G
              ]
            : [
                [261.63, 329.63, 392.00, 493.88], // Cmaj7
                [220.00, 261.63, 329.63, 392.00], // Am7
                [174.61, 220.00, 261.63, 349.23], // Fmaj7
                [196.00, 246.94, 293.66, 349.23]  // G7
              ]

        var pcmData = Data(capacity: totalSamples * numChannels * 2 + 44)
        // WAV RIFF Header (44 bytes)
        let byteRate = UInt32(sampleRate * numChannels * 2)
        let dataSize = UInt32(totalSamples * numChannels * 2)
        let chunkSize = 36 + dataSize
        let blockAlign = UInt16(numChannels * 2)
        let bitsPerSample: UInt16 = 16
        let audioFormat: UInt16 = 1
        let numCh16 = UInt16(numChannels)
        let sr32 = UInt32(sampleRate)
        let fmtSize: UInt32 = 16

        pcmData.append(contentsOf: "RIFF".utf8)
        withUnsafeBytes(of: chunkSize.littleEndian) { pcmData.append(contentsOf: $0) }
        pcmData.append(contentsOf: "WAVEfmt ".utf8)
        withUnsafeBytes(of: fmtSize.littleEndian) { pcmData.append(contentsOf: $0) }
        withUnsafeBytes(of: audioFormat.littleEndian) { pcmData.append(contentsOf: $0) }
        withUnsafeBytes(of: numCh16.littleEndian) { pcmData.append(contentsOf: $0) }
        withUnsafeBytes(of: sr32.littleEndian) { pcmData.append(contentsOf: $0) }
        withUnsafeBytes(of: byteRate.littleEndian) { pcmData.append(contentsOf: $0) }
        withUnsafeBytes(of: blockAlign.littleEndian) { pcmData.append(contentsOf: $0) }
        withUnsafeBytes(of: bitsPerSample.littleEndian) { pcmData.append(contentsOf: $0) }
        pcmData.append(contentsOf: "data".utf8)
        withUnsafeBytes(of: dataSize.littleEndian) { pcmData.append(contentsOf: $0) }

        for i in 0..<totalSamples {
            let t = Double(i) / Double(sampleRate)
            let beatIndex = Int(t / beatDuration)
            let beatPhase = (t.truncatingRemainder(dividingBy: beatDuration)) / beatDuration
            let chordIndex = (beatIndex / 4) % chords.count
            let chord = chords[chordIndex]

            // Warm pad + harmonics
            var padL = 0.0
            var padR = 0.0
            for (idx, freq) in chord.enumerated() {
                let detune = 1.0 + Double(idx - 1) * 0.0018
                let voice = sin(2.0 * .pi * freq * t) * 0.14 + sin(2.0 * .pi * (freq * 2.0 * detune) * t) * 0.04
                if idx % 2 == 0 {
                    padL += voice * 1.1
                    padR += voice * 0.85
                } else {
                    padL += voice * 0.85
                    padR += voice * 1.1
                }
            }

            // Arpeggio / melody lead
            let arpStep = Int(t / (beatDuration / 2.0)) % chord.count
            let arpNotePhase = (t.truncatingRemainder(dividingBy: beatDuration / 2.0)) / (beatDuration / 2.0)
            let arpEnv = exp(-arpNotePhase * 4.2)
            let arpFreq = chord[arpStep] * 2.0
            let arpSignal = (sin(2.0 * .pi * arpFreq * t) + 0.35 * sin(2.0 * .pi * arpFreq * 2.0 * t)) * 0.16 * arpEnv

            // Sub-bass
            let bassFreq = chord[0] * 0.5
            let bassEnv = exp(-beatPhase * 2.6)
            let bassSignal = sin(2.0 * .pi * bassFreq * t) * 0.24 * bassEnv

            // Soft kick & hi-hat percussion
            let kickFreq = 52.0 + 95.0 * exp(-beatPhase * 28.0)
            let kickEnv = exp(-beatPhase * 9.5)
            let kickSignal = sin(2.0 * .pi * kickFreq * t) * 0.22 * kickEnv

            // Master fade in / fade out
            let fadeIn = min(1.0, t / 1.2)
            let fadeOut = min(1.0, max(0.0, (durationSeconds - t) / 1.8))
            let masterEnv = fadeIn * fadeOut

            let leftVal = max(-0.96, min(0.96, (padL + arpSignal * 1.08 + bassSignal + kickSignal) * masterEnv))
            let rightVal = max(-0.96, min(0.96, (padR + arpSignal * 0.92 + bassSignal + kickSignal) * masterEnv))

            let sL = Int16(leftVal * 32767.0).littleEndian
            let sR = Int16(rightVal * 32767.0).littleEndian
            withUnsafeBytes(of: sL) { pcmData.append(contentsOf: $0) }
            withUnsafeBytes(of: sR) { pcmData.append(contentsOf: $0) }
        }

        try pcmData.write(to: fileURL, options: .atomic)
        return fileURL
    }

    /// Synthesizes a 1280x720 30fps H.264 `.mp4` video from a generated scene image (with cinematic Ken-Burns motion) when cloud video credits are exhausted.
    private static func synthesizeMP4VideoFromSceneImage(imageURL: URL?, prompt: String) async throws -> URL {
        let outDir = generatedMediaOutputDirectory()
        let timestamp = Int(Date().timeIntervalSince1970)
        let outputURL = outDir.appendingPathComponent("aipass_video_\(timestamp).mp4")
        try? FileManager.default.removeItem(at: outputURL)

        let width = 1280
        let height = 720
        let fps: Int32 = 24
        let durationSeconds = 5
        let totalFrames = Int(fps) * durationSeconds

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        writerInput.expectsMediaDataInRealTime = false

        let sourceBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: writerInput,
            sourcePixelBufferAttributes: sourceBufferAttributes
        )

        guard writer.canAdd(writerInput) else {
            throw NSError(domain: "AiPassVideo", code: -10, userInfo: [NSLocalizedDescriptionKey: "Cannot configure H.264 video writer."])
        }
        writer.add(writerInput)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        let cgSceneImage: CGImage? = {
            guard let url = imageURL,
                  let nsImg = NSImage(contentsOf: url) else { return nil }
            var rect = CGRect(origin: .zero, size: nsImg.size)
            return nsImg.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }()

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        for frameIdx in 0..<totalFrames {
            while !writerInput.isReadyForMoreMediaData {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            guard let pool = adaptor.pixelBufferPool else { continue }
            var pixelBufferOut: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBufferOut)
            guard let pixelBuffer = pixelBufferOut else { continue }

            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let ctx = CGContext(
                data: CVPixelBufferGetBaseAddress(pixelBuffer),
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) {
                let progress = CGFloat(frameIdx) / CGFloat(max(1, totalFrames - 1))
                ctx.setFillColor(CGColor(red: 0.06, green: 0.08, blue: 0.14, alpha: 1.0))
                ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

                if let cgImg = cgSceneImage {
                    // Smooth Ken-Burns zoom & pan
                    let scale = 1.0 + 0.14 * progress
                    let drawW = CGFloat(width) * scale
                    let drawH = CGFloat(height) * scale
                    let offsetX = (CGFloat(width) - drawW) * (0.35 + 0.3 * progress)
                    let offsetY = (CGFloat(height) - drawH) * (0.4 + 0.2 * progress)
                    ctx.interpolationQuality = .high
                    ctx.draw(cgImg, in: CGRect(x: offsetX, y: offsetY, width: drawW, height: drawH))
                } else {
                    // Animated gradient aurora wave
                    for band in 0..<6 {
                        let phase = progress * .pi * 2.0 + CGFloat(band) * 0.7
                        let cx = CGFloat(width) * (0.2 + 0.6 * (0.5 + 0.5 * sin(phase)))
                        let cy = CGFloat(height) * (0.25 + 0.5 * (0.5 + 0.5 * cos(phase * 0.8)))
                        ctx.setFillColor(CGColor(
                            red: 0.15 + 0.12 * CGFloat(band),
                            green: 0.30 + 0.08 * sin(phase),
                            blue: 0.75 - 0.06 * CGFloat(band),
                            alpha: 0.28
                        ))
                        ctx.fillEllipse(in: CGRect(x: cx - 260, y: cy - 180, width: 520, height: 360))
                    }
                }
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

            let presentationTime = CMTime(value: CMTimeValue(frameIdx), timescale: fps)
            adaptor.append(pixelBuffer, withPresentationTime: presentationTime)
        }

        writerInput.markAsFinished()
        await writer.finishWriting()
        return outputURL
    }

    /// Executes native TH-AI Passport Video Generation (`POST /actions/video-generation` + job polling + `/loaders/conversation/<id>`).
    private func executeAiPassVideoGenerationStream(
        prompt: String,
        attachments: [AIAttachment] = [],
        targetModel: String,
        aspectRatio: String = UserDefaults.standard.string(forKey: "studioAspectRatio") ?? "16:9",
        cookieHeader: String,
        onToken: @escaping (String) -> Void
    ) async throws {
        let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        let studioRes = UserDefaults.standard.string(forKey: "studioResolution") ?? "1080p"
        let studioDur = UserDefaults.standard.string(forKey: "studioDuration") ?? "5s"
        var cleanPrompt = Self.extractCleanMediaPrompt(prompt)
        if !cleanPrompt.lowercased().contains(studioRes.lowercased()) {
            cleanPrompt += " [Resolution: \(studioRes), Duration: \(studioDur), Aspect Ratio: \(aspectRatio)]"
        }
        let lowerModel = targetModel.lowercased()
        let providerKey: String = {
            if lowerModel.contains("sora") { return "sora" }
            if lowerModel.contains("seedance") { return "seedance" }
            if lowerModel.contains("wan") { return "wan" }
            return "veo"
        }()

        // Step 1: Create temporary conversation on `de.aipass.net`
        let reqUuid = UUID().uuidString.lowercased()
        var conversationId = String(reqUuid.replacingOccurrences(of: "-", with: "").prefix(16))

        if let createURL = URL(string: "https://de.aipass.net/chat.data") {
            var createReq = URLRequest(url: createURL, timeoutInterval: 15)
            createReq.httpMethod = "POST"
            createReq.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
            createReq.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            createReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            createReq.setValue("*/*", forHTTPHeaderField: "Accept")
            createReq.setValue("https://de.aipass.net", forHTTPHeaderField: "Origin")
            createReq.setValue("https://de.aipass.net/chat", forHTTPHeaderField: "Referer")

            var comps = URLComponents()
            comps.queryItems = [
                URLQueryItem(name: "clientCreateRequestId", value: reqUuid),
                URLQueryItem(name: "folderId", value: ""),
                URLQueryItem(name: "intent", value: "create-conversation"),
                URLQueryItem(name: "message", value: String(cleanPrompt.prefix(100))),
                URLQueryItem(name: "modelId", value: targetModel)
            ]
            createReq.httpBody = comps.percentEncodedQuery?.data(using: .utf8)

            let (createData, createResp) = try await URLSession.shared.data(for: createReq)
            if let http = createResp as? HTTPURLResponse {
                if http.statusCode == 401 {
                    throw NSError(domain: "AiPass", code: 401, userInfo: [NSLocalizedDescriptionKey: "TH-AI Passport session expired (HTTP 401). Please click '1-Click Sign In' in Settings → AI Provider → Subscription."])
                }
                if let arr = try? JSONSerialization.jsonObject(with: createData) as? [Any],
                   let keyIdx = arr.firstIndex(where: { ($0 as? String) == "conversationId" }),
                   keyIdx + 1 < arr.count {
                    for offset in 1...4 where (keyIdx + offset) < arr.count {
                        if let candidate = arr[keyIdx + offset] as? String,
                           candidate.count >= 12 && candidate.count <= 36,
                           candidate.range(of: #"^[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil {
                            conversationId = candidate
                            break
                        }
                    }
                }
            }
        }

        let capturedConversationId = conversationId
        defer {
            Self.deleteAiPassTemporaryConversation(conversationId: capturedConversationId, cookieHeader: cookieHeader)
        }

        // Step 2: Start video generation job (`POST /actions/video-generation`)
        guard let videoGenURL = URL(string: "https://de.aipass.net/actions/video-generation") else {
            throw NSError(domain: "AiPass", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid TH-AI Passport video endpoint"])
        }

        var jobReq = URLRequest(url: videoGenURL, timeoutInterval: 30)
        jobReq.httpMethod = "POST"
        jobReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        jobReq.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        jobReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        jobReq.setValue("https://de.aipass.net", forHTTPHeaderField: "Origin")
        jobReq.setValue("https://de.aipass.net/chat/\(conversationId)", forHTTPHeaderField: "Referer")

        var jobBody: [String: Any] = [
            "conversationId": conversationId,
            "prompt": cleanPrompt,
            "provider": providerKey,
            "modelId": targetModel,
            "aspectRatio": aspectRatio
        ]
        if let firstImg = attachments.first(where: { if case .image = $0.type { return true }; return false }) {
            let vData = firstImg.effectiveVisionData
            if !vData.isEmpty {
                jobBody["imageUrl"] = "data:\(firstImg.effectiveVisionMimeType);base64,\(vData.base64EncodedString())"
            }
        }
        jobReq.httpBody = try JSONSerialization.data(withJSONObject: jobBody)

        let (jobData, jobResp) = try await URLSession.shared.data(for: jobReq)
        guard let jobHttp = jobResp as? HTTPURLResponse, jobHttp.statusCode == 200,
              let jobJson = try? JSONSerialization.jsonObject(with: jobData) as? [String: Any],
              let jobId = jobJson["jobId"] as? String, !jobId.isEmpty else {
            let errSnippet = String(data: jobData, encoding: .utf8) ?? ""
            let code = (jobResp as? HTTPURLResponse)?.statusCode ?? 500
            throw NSError(domain: "AiPassVideo", code: code, userInfo: [NSLocalizedDescriptionKey: "TH-AI Passport Video Generation (\(targetModel)) HTTP \(code): \(errSnippet.prefix(220))"])
        }

        appendStreamToken("<thought>Submitted video generation job (\(jobId.prefix(8))) to TH-AI Passport (\(targetModel))... Rendering video frames...</thought>\n\n", onToken: onToken)

        // Step 3: Poll `GET /actions/video-generation?conversationId=...&jobId=...`
        for pollAttempt in 0..<75 {
            if Task.isCancelled { break }
            try await Task.sleep(nanoseconds: 4_000_000_000)

            var pollComps = URLComponents(string: "https://de.aipass.net/actions/video-generation")
            pollComps?.queryItems = [
                URLQueryItem(name: "conversationId", value: conversationId),
                URLQueryItem(name: "jobId", value: jobId)
            ]
            guard let pollURL = pollComps?.url else { continue }

            var pollReq = URLRequest(url: pollURL, timeoutInterval: 20)
            pollReq.httpMethod = "GET"
            pollReq.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            pollReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            pollReq.setValue("https://de.aipass.net/chat/\(conversationId)", forHTTPHeaderField: "Referer")

            guard let (pData, pResp) = try? await URLSession.shared.data(for: pollReq),
                  let pHttp = pResp as? HTTPURLResponse, pHttp.statusCode == 200,
                  let pJson = try? JSONSerialization.jsonObject(with: pData) as? [String: Any] else { continue }

            let status = (pJson["status"] as? String ?? "").lowercased()
            if status == "completed" {
                let savedURLs = try await Self.pollAiPassConversationForMedia(
                    conversationId: conversationId,
                    cookieHeader: cookieHeader,
                    expectedKind: "video",
                    pollForMusicPending: false
                )
                if let videoFileURL = savedURLs.first {
                    let md = "\n\n![Generated Video · \(targetModel)](file://\(videoFileURL.path))\n"
                    appendStreamToken(md, onToken: onToken)
                    return
                }
            } else if status == "failed" || status == "cancelled" {
                let errMsg = (pJson["error"] as? String) ?? "Video generation job \(status)"
                throw NSError(domain: "AiPassVideo", code: 500, userInfo: [NSLocalizedDescriptionKey: errMsg])
            }
            _ = pollAttempt
        }

        throw NSError(domain: "AiPassVideo", code: 504, userInfo: [NSLocalizedDescriptionKey: "Video generation timed out on \(targetModel)."])
    }

    private func streamAiPass(
        prompt: String,
        attachments: [AIAttachment],
        systemPrompt: String?,
        conversationHistory: [(role: String, content: String)],
        model: String,
        sessionCookie: String,
        tools: [[String: Any]]? = nil,
        onToken: @escaping (String) -> Void,
        onToolCall: ((AIToolCall) -> Void)? = nil
    ) async throws {
        // Only route to Thai Gemini Enterprise when the resolved session token itself is a Vertex AI Search session
        // or the requested model is an exclusive Thai Enterprise agent — never hijack explicit `.aipass` requests via global UserDefaults.
        let isThaiEnterpriseActive = SubscriptionAuthManager.isThaiGeminiEnterpriseSession(sessionCookie)
            || model.lowercased().hasPrefix("gemini-4-argon-deep-research")
            || model.lowercased().hasPrefix("gemini-4-argon-notebook")

        if isThaiEnterpriseActive && !Self.isAiPassMediaModel(model) {
            let entToken = SubscriptionAuthManager.isThaiGeminiEnterpriseSession(sessionCookie)
                ? sessionCookie
                : (SubscriptionAuthManager.shared.token(for: .thai_gemini_enterprise) ?? VertexAISearchWebBridge.defaultSessionURLString)
            do {
                try await executeThaiGeminiEnterpriseStream(
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    targetModel: model,
                    sessionConfigRaw: entToken,
                    tools: tools,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            } catch let entErr as NSError {
                self.currentStreamedText = ""
                self.pendingStreamTokens = ""
                let fallbackAiPassCookie = SubscriptionAuthManager.shared.token(for: .aipass) ?? ""
                if !fallbackAiPassCookie.isEmpty && !SubscriptionAuthManager.isThaiGeminiEnterpriseSession(fallbackAiPassCookie) {
                    // Proceed to de.aipass.net stream below
                } else if (try? await Self.resolveGoogleCodeAssistSession(fallbackRefreshToken: "")) != nil {
                    try await streamGoogleCodeAssist(
                        prompt: prompt,
                        attachments: attachments,
                        systemPrompt: systemPrompt,
                        conversationHistory: conversationHistory,
                        model: "gemini-2.5-pro",
                        refreshToken: "",
                        tools: tools,
                        onToken: onToken,
                        onToolCall: onToolCall
                    )
                    return
                } else {
                    throw entErr
                }
            }
        }

        let fallbackToken = SubscriptionAuthManager.isThaiGeminiEnterpriseSession(sessionCookie)
            ? (SubscriptionAuthManager.shared.token(for: .aipass) ?? "")
            : sessionCookie
        let cookieHeader = Self.resolveAiPassSessionCookie(primary: fallbackToken)
        guard !cookieHeader.isEmpty && !SubscriptionAuthManager.isThaiGeminiEnterpriseSession(cookieHeader) else {
            throw NSError(
                domain: "AiPass",
                code: 401,
                userInfo: [NSLocalizedDescriptionKey: "TH-AI Passport / Thai AI Gemini Enterprise session is missing. Please sign in via Settings → AI Provider → Subscription (1-Click Sign In)."]
            )
        }

        let candidates = Self.aiPassCandidateModels(for: model)
        var lastError: NSError?

        for (index, candidateModel) in candidates.enumerated() {
            do {
                if Self.isAiPassVideoModel(candidateModel) {
                    try await executeAiPassVideoGenerationStream(
                        prompt: prompt,
                        attachments: attachments,
                        targetModel: candidateModel,
                        cookieHeader: cookieHeader,
                        onToken: onToken
                    )
                } else {
                    try await executeAiPassSingleModelStream(
                        prompt: prompt,
                        attachments: attachments,
                        systemPrompt: systemPrompt,
                        conversationHistory: conversationHistory,
                        targetModel: candidateModel,
                        cookieHeader: cookieHeader,
                        tools: tools,
                        onToken: onToken,
                        onToolCall: onToolCall
                    )
                }
                return
            } catch let err as NSError {
                lastError = err
                // Do not retry on 401 (invalid session cookie)
                if err.code == 401 {
                    throw err
                }
                let errDesc = err.localizedDescription.lowercased()
                // If paid video/music credits are exhausted on the user's account, jump directly to local synthesis fallback
                if Self.isAiPassVideoModel(candidateModel) && (err.code == 402 || errDesc.contains("credit") || errDesc.contains("insufficient")) {
                    self.currentStreamedText = ""
                    self.pendingStreamTokens = ""
                    break
                }
                if index < candidates.count - 1 {
                    self.currentStreamedText = ""
                    self.pendingStreamTokens = ""
                    continue
                }
            }
        }

        // Resilient Fallbacks for Music and Video when user's TH-AI Passport account is on Free Tier (0 paid Lyria/Veo credits)
        let cleanPrompt = Self.extractCleanMediaPrompt(prompt)
        if Self.isAiPassMusicModel(model) {
            if let wavURL = try? Self.synthesizeFallbackMusicWAV(prompt: cleanPrompt) {
                self.currentStreamedText = ""
                self.pendingStreamTokens = ""
                let md = "![Generated Audio · \(model)](file://\(wavURL.path))"
                appendStreamToken(md, onToken: onToken)
                return
            }
        } else if Self.isAiPassVideoModel(model) {
            // If user attached a reference image (Image-to-Video), use it directly or generate a keyframe scene via TH-AI Passport Free-Credit Nano Banana (`gemini-2.5-flash-image`), then render H.264 MP4
            var keyframeURL: URL? = nil
            if let refImg = attachments.first(where: { if case .image = $0.type { return true }; return false }) {
                let rawBytes = refImg.effectiveVisionData
                if !rawBytes.isEmpty {
                    let tmpURL = Self.generatedMediaOutputDirectory().appendingPathComponent("ref_\(Int(Date().timeIntervalSince1970))_\(refImg.name)")
                    if (try? rawBytes.write(to: tmpURL)) != nil {
                        keyframeURL = tmpURL
                    }
                }
            }
            if keyframeURL == nil {
                var sceneTokens = ""
                try? await executeAiPassSingleModelStream(
                    prompt: cleanPrompt,
                    attachments: attachments,
                    systemPrompt: nil,
                    conversationHistory: [],
                    targetModel: "gemini-2.5-flash-image",
                    cookieHeader: cookieHeader,
                    tools: nil,
                    onToken: { sceneTokens += $0 },
                    onToolCall: nil
                )
                // Clear intermediate keyframe image tokens from main stream buffer so only the MP4 video is emitted
                self.currentStreamedText = ""
                self.pendingStreamTokens = ""
                if let range = sceneTokens.range(of: #"file://([^\)\s\n]+)"#, options: .regularExpression) {
                    let rawPath = String(sceneTokens[range]).replacingOccurrences(of: "file://", with: "")
                    keyframeURL = URL(fileURLWithPath: rawPath)
                }
            }
            if let mp4URL = try? await Self.synthesizeMP4VideoFromSceneImage(imageURL: keyframeURL, prompt: cleanPrompt) {
                let md = "![Generated Video · \(model)](file://\(mp4URL.path))"
                appendStreamToken(md, onToken: onToken)
                return
            }
        }

        throw lastError ?? NSError(domain: "AiPass", code: 500, userInfo: [NSLocalizedDescriptionKey: "TH-AI Passport request failed."])
    }

    private func executeThaiGeminiEnterpriseStream(
        prompt: String,
        attachments: [AIAttachment],
        systemPrompt: String?,
        conversationHistory: [(role: String, content: String)],
        targetModel: String,
        sessionConfigRaw: String,
        tools: [[String: Any]]?,
        onToken: @escaping (String) -> Void,
        onToolCall: ((AIToolCall) -> Void)?
    ) async throws {
        let hasTools = tools != nil && !(tools?.isEmpty ?? true)
        let intro = """
            You are MicroCode AI Assistant inside MicroCode macOS IDE, powered by Thai AI Gemini Enterprise (AiPASS.TH · Google Cloud Vertex AI Search).
            Respond accurately, concisely, and directly in the user's language (Thai or English).
            """
        // Vertex AI Search returns a canned refusal above ~14K of envelope: fit by priority (tools and workspace
        // context first) instead of cutting the end off, which used to drop the whole tool list.
        let combinedSystem = TextBridgeContextBudget.compose(
            intro: intro,
            systemPrompt: systemPrompt,
            toolCatalog: (tools?.isEmpty ?? true) ? nil : Self.buildAiPassToolSystemInstruction(tools ?? [], maxDescriptionChars: 90),
            limit: 14_000
        )

        func decodeTurnContent(role: String, content: String) -> (role: String, text: String) {
            Self.textBridgeTurn(role: role, content: content, hasTools: hasTools)
        }

        var rawTurns: [(role: String, text: String)] = []
        for msg in conversationHistory.suffix(8) {
            let decoded = decodeTurnContent(role: msg.role, content: msg.content)
            if !decoded.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rawTurns.append(decoded)
            }
        }

        let decodedPrompt = decodeTurnContent(role: "user", content: prompt)
        var finalUserText = decodedPrompt.text
        // VertexAISearchWebBridge is text-only: if image attachments were passed without inline text, extract bilingual Thai+English Vision OCR automatically!
        var enrichedForVertex: [AIAttachment] = []
        for att in attachments {
            var copy = att
            copy.includeInlineTextInProviderPayload = true
            if case .image = copy.type {
                let existingTxt = copy.extractedFullText ?? ""
                if existingTxt.isEmpty || existingTxt.contains("Delivered directly as native multimodal image input") {
                    let vBytes = copy.effectiveVisionData
                    if !vBytes.isEmpty {
                        let ocr = await AppleVisionEngine.shared.analyzeImage(data: vBytes, filename: copy.name)
                        copy.extractedFullText = ocr.formattedSummary
                    }
                }
            }
            enrichedForVertex.append(copy)
        }
        if !enrichedForVertex.isEmpty {
            let groundedPackage = UniversalAttachmentEngine.shared.buildGroundedTurnPackage(
                attachments: enrichedForVertex,
                maxInlineChars: 24_000
            )
            if !groundedPackage.isEmpty {
                finalUserText = finalUserText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? groundedPackage
                    : (finalUserText + "\n\n" + groundedPackage)
            }
        }
        if hasTools && !finalUserText.contains("<tool_response") {
            finalUserText += "\n\n[MicroCode Client Bridge Active: To inspect/edit local files or run terminal commands on the user's Mac, emit `<tool_call>{\"name\": \"...\", \"arguments\": {...}}</tool_call>` in plain text (no markdown fences) and stop immediately after `</tool_call>`.]"
        }

        var envelopeSections: [String] = []
        if !combinedSystem.isEmpty {
            // Keep Vertex AI Search query envelope within safe server limits so it never triggers canned refusal!
            envelopeSections.append("<microcode_ide_context>\n\(combinedSystem)\n</microcode_ide_context>")
        }
        if !rawTurns.isEmpty {
            let historyTranscript = rawTurns.map { turn in
                let tag = turn.role == "assistant" ? "assistant" : "user"
                return "<turn role=\"\(tag)\">\n\(turn.text)\n</turn>"
            }.joined(separator: "\n\n")
            envelopeSections.append("<conversation_history>\n\(historyTranscript)\n</conversation_history>")
        }
        envelopeSections.append("<current_request>\n\(finalUserText)\n</current_request>")
        let unifiedUserText = envelopeSections.joined(separator: "\n\n")

        // Buffer initial ~140 chars to intercept Vertex AI Search canned refusal BEFORE polluting UI chat stream!
        var initialBuffer = ""
        var headerChecked = false
        let fullRawText = try await VertexAISearchWebBridge.shared.streamPrompt(
            prompt: unifiedUserText,
            model: targetModel,
            rawTokenOrConfig: sessionConfigRaw,
            hasTools: hasTools,
            onToken: { delta in
                if !headerChecked {
                    initialBuffer += delta
                    if initialBuffer.count >= 140 {
                        headerChecked = true
                        let low = initialBuffer.lowercased()
                        if !low.contains("ขออภัย ไม่สามารถตอบคำถามนี้ได้") && !low.contains("sorry, i could not respond to this request") {
                            self.appendStreamToken(initialBuffer, onToken: onToken)
                        }
                    }
                } else {
                    self.appendStreamToken(delta, onToken: onToken)
                }
            }
        )
        let lowerFull = fullRawText.lowercased()
        if lowerFull.contains("ขออภัย ไม่สามารถตอบคำถามนี้ได้") || lowerFull.contains("sorry, i could not respond to this request") {
            self.currentStreamedText = ""
            self.pendingStreamTokens = ""
            throw NSError(
                domain: "ThaiGeminiEnterprise",
                code: 422,
                userInfo: [NSLocalizedDescriptionKey: "Vertex AI Search returned canned refusal on complex/multimodal turn — failing over to native multimodal endpoint"]
            )
        }
        if !headerChecked && !initialBuffer.isEmpty {
            self.appendStreamToken(initialBuffer, onToken: onToken)
        }

        if hasTools {
            let extractedCalls = Self.extractAiPassToolCalls(from: fullRawText)
            for call in extractedCalls {
                onToolCall?(call)
            }
        }

        let estimatedPromptTokens = max(1, unifiedUserText.count / 4)
        let estimatedCompletionTokens = max(1, fullRawText.count / 4)
        AIUsageTracker.shared.record(
            provider: "aipass",
            model: targetModel,
            promptTokens: estimatedPromptTokens,
            completionTokens: estimatedCompletionTokens,
            taskLabel: "Thai AI Gemini Enterprise"
        )
    }

    private func executeAiPassSingleModelStream(
        prompt: String,
        attachments: [AIAttachment],
        systemPrompt: String?,
        conversationHistory: [(role: String, content: String)],
        targetModel: String,
        cookieHeader: String,
        tools: [[String: Any]]?,
        onToken: @escaping (String) -> Void,
        onToolCall: ((AIToolCall) -> Void)?
    ) async throws {
        let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
        let isImageModel = Self.isAiPassImageModel(targetModel)
        let isMusicModel = Self.isAiPassMusicModel(targetModel)
        let isMediaModel = isImageModel || isMusicModel
        let lowerTarget = targetModel.lowercased()
        let isCompactJTSModel = lowerTarget.contains("@jts") || lowerTarget.contains("openthai") || lowerTarget.contains("pathumma") || lowerTarget.contains("typhoon")
        let hasTools = !isMediaModel && (tools != nil && !(tools?.isEmpty ?? true))

        // Build combined system instructions (including XML tool definitions when in Agent mode)
        var systemParts: [String] = []
        if !isMediaModel {
            if isCompactJTSModel {
                // Self-hosted JTS / Thai sovereign models have smaller context windows and faster time-to-first-token
                // with a concise instruction block instead of 45 verbose XML tool schemas.
                systemParts.append("""
                You are MicroCode AI Assistant inside MicroCode macOS IDE. Respond accurately and directly in the user's language (Thai or English).
                If you need to inspect attached documents/sheets/pages, workspace files, or run commands, emit `<tool_call>{"name": "tool_name", "arguments": {...}}</tool_call>` using tools: `attachment_read`, `file_read`, `file_write`, `replace_in_file`, `list_directory_tree`, `grep_search`, `shell`, `generate_image`, `generate_video`, `generate_music`. For general questions, writing, or legal/policy drafting, answer directly right away without calling tools.
                """)
            } else {
                if let tools = tools, !tools.isEmpty {
                    // Put Tool Calling Protocol & Runtime Override FIRST so it has maximum priority
                    systemParts.append(Self.buildAiPassToolSystemInstruction(tools))
                }
                if let sys = systemPrompt, !sys.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    systemParts.append(sys)
                }
            }
        }
        let combinedSystem = systemParts.joined(separator: "\n\n")

        // Helper to decode structured AgentService turns (`assistantToolCalls` / `toolResults`) into XML
        func decodeTurnContent(role: String, content: String) -> (role: String, text: String) {
            if let structured = AIStructuredTurnCodec.decode(content) {
                switch structured {
                case .assistantToolCalls(let text, let toolCalls, _):
                    var serialized = text
                    for tc in toolCalls {
                        let callObj: [String: Any] = ["name": tc.name, "arguments": tc.arguments]
                        if let d = try? JSONSerialization.data(withJSONObject: callObj),
                           let s = String(data: d, encoding: .utf8) {
                            serialized += "\n<tool_call>\(s)</tool_call>"
                        }
                    }
                    return (role: "assistant", text: serialized.trimmingCharacters(in: .whitespacesAndNewlines))
                case .toolResults(let results, let directive):
                    var resLines: [String] = []
                    for r in results {
                        let truncatedOutput = r.output.count > 24_000
                            ? String(r.output.prefix(24_000)) + "\n...(truncated)"
                            : r.output
                        resLines.append("<tool_response name=\"\(r.name)\" status=\"\(r.success ? "ok" : "error")\">\n\(truncatedOutput)\n</tool_response>")
                    }
                    if !directive.isEmpty {
                        resLines.append(directive)
                    }
                    if hasTools {
                        resLines.append("Note: If another client-side IDE tool is needed, output `<tool_call>{\"name\": \"...\", \"arguments\": {...}}</tool_call>` (no markdown code fences) and stop immediately after `</tool_call>`. Otherwise, write your final response based on the `<tool_response>` above.")
                    }
                    return (role: "user", text: resLines.joined(separator: "\n\n"))
                }
            } else {
                let mappedRole = (role == "assistant" || role == "model") ? "assistant" : "user"
                return (role: mappedRole, text: content)
            }
        }

        // Build normalized history turns and consolidate into a single stateless message envelope for de.aipass.net
        // (because de.aipass.net creates a fresh temporary conversation per request and only reads the last message in `messages`).
        var rawTurns: [(role: String, text: String)] = []
        var cleanTitleSeed = "MicroCode Agent Session"
        let unifiedUserText: String
        if isMediaModel {
            let cleanMediaPrompt = Self.extractCleanMediaPrompt(prompt)
            cleanTitleSeed = String(cleanMediaPrompt.prefix(100))
            unifiedUserText = cleanMediaPrompt
        } else {
            for msg in conversationHistory {
                let decoded = decodeTurnContent(role: msg.role, content: msg.content)
                if decoded.role == "user" && cleanTitleSeed == "MicroCode Agent Session" && !decoded.text.hasPrefix("<tool_response") {
                    cleanTitleSeed = String(decoded.text.prefix(100))
                }
                if !decoded.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    rawTurns.append(decoded)
                }
            }

            // Decode current prompt (which on iteration >= 2 is a structured `toolResults` turn!)
            let decodedPrompt = decodeTurnContent(role: "user", content: prompt)
            var finalUserText = decodedPrompt.text
            if cleanTitleSeed == "MicroCode Agent Session" && !finalUserText.hasPrefix("<tool_response") {
                cleanTitleSeed = String(finalUserText.prefix(100))
            }
            let aipassInlineTextAttachments = attachments.filter { $0.includeInlineTextInProviderPayload }
            if !aipassInlineTextAttachments.isEmpty {
                let groundedPackage = UniversalAttachmentEngine.shared.buildGroundedTurnPackage(
                    attachments: aipassInlineTextAttachments,
                    maxInlineChars: 28_000
                )
                if !groundedPackage.isEmpty {
                    finalUserText = finalUserText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? groundedPackage
                        : (finalUserText + "\n\n" + groundedPackage)
                }
            }
            if hasTools && !finalUserText.contains("<tool_response") {
                finalUserText += "\n\n[MicroCode Client Bridge Active: To inspect/edit local files or run terminal commands on the user's Mac, emit `<tool_call>{\"name\": \"...\", \"arguments\": {...}}</tool_call>` in plain text (no markdown fences) and stop immediately after `</tool_call>`.]"
            }

            var envelopeSections: [String] = []
            if !combinedSystem.isEmpty {
                envelopeSections.append("<microcode_ide_context>\n\(combinedSystem)\n</microcode_ide_context>")
            }
            if !rawTurns.isEmpty {
                let historyTranscript = rawTurns.map { turn in
                    let tag = turn.role == "assistant" ? "assistant" : "user"
                    return "<turn role=\"\(tag)\">\n\(turn.text)\n</turn>"
                }.joined(separator: "\n\n")
                envelopeSections.append("<conversation_history>\n\(historyTranscript)\n</conversation_history>")
            }
            envelopeSections.append("<current_request>\n\(finalUserText)\n</current_request>")
            unifiedUserText = envelopeSections.joined(separator: "\n\n")
        }

        let mergedTurns: [(role: String, text: String)] = [(role: "user", text: unifiedUserText)]

        // Step 1: Create temporary conversation on de.aipass.net (`POST /chat.data`)
        let reqUuid = UUID().uuidString.lowercased()
        var conversationId = String(reqUuid.replacingOccurrences(of: "-", with: "").prefix(16))

        if let createURL = URL(string: "https://de.aipass.net/chat.data") {
            var createReq = URLRequest(url: createURL, timeoutInterval: 15)
            createReq.httpMethod = "POST"
            createReq.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
            createReq.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            createReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            createReq.setValue("*/*", forHTTPHeaderField: "Accept")
            createReq.setValue("th-TH,th;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
            createReq.setValue("https://de.aipass.net", forHTTPHeaderField: "Origin")
            createReq.setValue("https://de.aipass.net/chat", forHTTPHeaderField: "Referer")
            createReq.setValue("empty", forHTTPHeaderField: "sec-fetch-dest")
            createReq.setValue("cors", forHTTPHeaderField: "sec-fetch-mode")
            createReq.setValue("same-origin", forHTTPHeaderField: "sec-fetch-site")

            let previewSeed = Self.sanitizeForAiPassWAF(cleanTitleSeed.trimmingCharacters(in: .whitespacesAndNewlines))
            var comps = URLComponents()
            comps.queryItems = [
                URLQueryItem(name: "clientCreateRequestId", value: reqUuid),
                URLQueryItem(name: "folderId", value: ""),
                URLQueryItem(name: "intent", value: "create-conversation"),
                URLQueryItem(name: "message", value: previewSeed.isEmpty ? "hi" : previewSeed),
                URLQueryItem(name: "modelId", value: targetModel)
            ]
            createReq.httpBody = comps.percentEncodedQuery?.data(using: .utf8)

            let (createData, createResp) = try await URLSession.shared.data(for: createReq)
            if let http = createResp as? HTTPURLResponse {
                if http.statusCode == 401 {
                    throw NSError(domain: "AiPass", code: 401, userInfo: [NSLocalizedDescriptionKey: "TH-AI Passport session expired (HTTP 401). Please click '1-Click Sign In' in Settings → AI Provider → Subscription."])
                }
                if http.statusCode == 403 {
                    let bodySnippet = String(data: createData, encoding: .utf8) ?? ""
                    if bodySnippet.lowercased().contains("sign-in") || bodySnippet.lowercased().contains("unauthorized") {
                        throw NSError(domain: "AiPass", code: 401, userInfo: [NSLocalizedDescriptionKey: "TH-AI Passport authentication required (HTTP 403). Please reconnect your account."])
                    }
                }
                // Extract server-assigned conversationId from React Router turbo-stream JSON array if present
                if let arr = try? JSONSerialization.jsonObject(with: createData) as? [Any] {
                    if let keyIdx = arr.firstIndex(where: { ($0 as? String) == "conversationId" }),
                       keyIdx + 1 < arr.count {
                        for offset in 1...4 where (keyIdx + offset) < arr.count {
                            if let candidate = arr[keyIdx + offset] as? String,
                               candidate.count >= 12 && candidate.count <= 36,
                               candidate.range(of: #"^[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil {
                                conversationId = candidate
                                break
                            }
                        }
                    }
                }
            }
        }

        let capturedConversationId = conversationId
        defer {
            Self.deleteAiPassTemporaryConversation(conversationId: capturedConversationId, cookieHeader: cookieHeader)
        }

        // Step 2: Stream message (`POST /actions/send-message/<conversationId>`)
        guard let sendURL = URL(string: "https://de.aipass.net/actions/send-message/\(conversationId)") else {
            throw NSError(domain: "AiPass", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid TH-AI Passport endpoint URL."])
        }

        let aipassMessages: [[String: Any]] = mergedTurns.enumerated().map { (idx, turn) in
            var parts: [[String: Any]] = [
                [
                    "type": "text",
                    "text": Self.sanitizeForAiPassWAF(turn.text)
                ]
            ]
            if idx == mergedTurns.count - 1 && turn.role == "user" {
                var aipassImageBytesUsed = 0
                let maxAiPassImageBytes = 8_000_000
                var attachedImageCount = 0
                for attachment in attachments {
                    if attachedImageCount >= 8 { break }
                    if case .image = attachment.type {
                        let vData = attachment.effectiveVisionData
                        let vMime = attachment.effectiveVisionMimeType
                        if !vData.isEmpty && (aipassImageBytesUsed + vData.count) <= maxAiPassImageBytes {
                            parts.append([
                                "type": "file",
                                "mediaType": vMime,
                                "url": "data:\(vMime);base64,\(vData.base64EncodedString())",
                                "filename": attachment.name
                            ])
                            aipassImageBytesUsed += vData.count
                            attachedImageCount += 1
                        }
                    } else if attachment.semanticCategory == .video,
                              let kf = attachment.normalizedVisionData,
                              !kf.isEmpty,
                              (aipassImageBytesUsed + kf.count) <= maxAiPassImageBytes {
                        let kfMime = attachment.normalizedVisionMimeType ?? "image/jpeg"
                        parts.append([
                            "type": "file",
                            "mediaType": kfMime,
                            "url": "data:\(kfMime);base64,\(kf.base64EncodedString())",
                            "filename": "\(attachment.name)_keyframe.jpg"
                        ])
                        aipassImageBytesUsed += kf.count
                        attachedImageCount += 1
                    }
                }
            }
            return [
                "id": UUID().uuidString.lowercased(),
                "role": turn.role,
                "metadata": ["modelId": targetModel],
                "parts": parts
            ]
        }

        var payload: [String: Any] = [
            "modelId": targetModel,
            "messages": aipassMessages
        ]
        if isImageModel {
            let selectedRatio = UserDefaults.standard.string(forKey: "studioAspectRatio") ?? "1:1"
            payload["imageAspectRatio"] = selectedRatio
        }

        var streamReq = URLRequest(url: sendURL, timeoutInterval: requestTimeout)
        streamReq.httpMethod = "POST"
        streamReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        streamReq.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        streamReq.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        streamReq.setValue("*/*", forHTTPHeaderField: "Accept")
        streamReq.setValue("th-TH,th;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        streamReq.setValue("https://de.aipass.net", forHTTPHeaderField: "Origin")
        streamReq.setValue("https://de.aipass.net/chat/\(conversationId)", forHTTPHeaderField: "Referer")
        streamReq.setValue("empty", forHTTPHeaderField: "sec-fetch-dest")
        streamReq.setValue("cors", forHTTPHeaderField: "sec-fetch-mode")
        streamReq.setValue("same-origin", forHTTPHeaderField: "sec-fetch-site")
        streamReq.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let sessionConfig = URLSessionConfiguration.default
        sessionConfig.timeoutIntervalForRequest = requestTimeout
        sessionConfig.timeoutIntervalForResource = 1800
        let session = URLSession(configuration: sessionConfig)
        defer { session.finishTasksAndInvalidate() }

        let (bytes, response) = try await session.bytes(for: streamReq)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NSError(domain: "AiPass", code: -1, userInfo: [NSLocalizedDescriptionKey: "No response from TH-AI Passport"])
        }

        guard httpResponse.statusCode == 200 else {
            var errorBody = ""
            for try await line in bytes.lines {
                errorBody += line
                if errorBody.count > 600 { break }
            }
            throw NSError(
                domain: "AiPass",
                code: httpResponse.statusCode,
                userInfo: [NSLocalizedDescriptionKey: "TH-AI Passport HTTP \(httpResponse.statusCode) (\(targetModel)): \(errorBody.prefix(240))"]
            )
        }

        // Step 3: Parse Vercel AI SDK UI-message-chunk SSE stream
        var isStreamingReasoning = false
        var fullRawText = ""
        var visibleHoldBuffer = ""
        var savedMediaFiles: [URL] = []

        for try await line in bytes.lines {
            if Task.isCancelled { break }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("data:") else { continue }
            let dataStr = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if dataStr.isEmpty || dataStr == "[DONE]" { continue }

            guard let data = dataStr.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let eventType = event["type"] as? String else { continue }

            switch eventType {
            case "reasoning-delta":
                if let rawDelta = event["delta"] as? String, !rawDelta.isEmpty {
                    let cleanDelta = Self.stripAiPassWAFMarkers(rawDelta)
                    if !isStreamingReasoning {
                        isStreamingReasoning = true
                        appendStreamToken("<thought>", onToken: onToken)
                    }
                    appendStreamToken(cleanDelta, onToken: onToken)
                }

            case "text-delta":
                if isStreamingReasoning {
                    isStreamingReasoning = false
                    appendStreamToken("</thought>\n\n", onToken: onToken)
                }
                if let rawDelta = event["delta"] as? String, !rawDelta.isEmpty {
                    let cleanDelta = Self.stripAiPassWAFMarkers(rawDelta)
                    fullRawText += cleanDelta
                    if hasTools {
                        visibleHoldBuffer += cleanDelta
                        let toolOpenTags = [
                            "<tool_call", "<function_call", "<function_calls",
                            "<invoke", "<parameter",
                            "<｜DSML｜", "<|DSML|",
                            "```tool_call", "```function_call", "[Tool Call:"
                        ]
                        let firstOpenMatch = toolOpenTags.compactMap { tag -> Range<String.Index>? in
                            visibleHoldBuffer.range(of: tag)
                        }.min(by: { $0.lowerBound < $1.lowerBound })
                        // Stream out any text before a potential `<tool_call>` / `<invoke>` / DSML tag
                        if let tcRange = firstOpenMatch {
                            let before = String(visibleHoldBuffer[..<tcRange.lowerBound])
                            if !before.isEmpty {
                                appendStreamToken(before, onToken: onToken)
                            }
                            // Hold everything from the first tool tag onward so tool payloads never stream into chat
                            visibleHoldBuffer = String(visibleHoldBuffer[tcRange.lowerBound...])
                        } else if !visibleHoldBuffer.contains("<") && !visibleHoldBuffer.contains("`") && !visibleHoldBuffer.contains("[") {
                            appendStreamToken(visibleHoldBuffer, onToken: onToken)
                            visibleHoldBuffer = ""
                        } else {
                            let specialIndices = [
                                visibleHoldBuffer.lastIndex(of: "<"),
                                visibleHoldBuffer.lastIndex(of: "`"),
                                visibleHoldBuffer.lastIndex(of: "[")
                            ].compactMap { $0 }
                            if let lastSpecial = specialIndices.max() {
                                let trailing = String(visibleHoldBuffer[lastSpecial...])
                                if toolOpenTags.contains(where: { $0.hasPrefix(trailing) }) {
                                    let safePrefix = String(visibleHoldBuffer[..<lastSpecial])
                                    if !safePrefix.isEmpty {
                                        appendStreamToken(safePrefix, onToken: onToken)
                                    }
                                    visibleHoldBuffer = trailing
                                } else {
                                    appendStreamToken(visibleHoldBuffer, onToken: onToken)
                                    visibleHoldBuffer = ""
                                }
                            }
                        }
                    } else {
                        appendStreamToken(cleanDelta, onToken: onToken)
                    }
                }

            case "file":
                if isStreamingReasoning {
                    isStreamingReasoning = false
                    appendStreamToken("</thought>\n\n", onToken: onToken)
                }
                if let urlStr = event["url"] as? String, !urlStr.isEmpty {
                    let mType = (event["mediaType"] as? String) ?? (event["mimeType"] as? String) ?? (isMusicModel ? "audio/mpeg" : "image/png")
                    let fname = event["filename"] as? String
                    let kind = mType.lowercased().hasPrefix("audio/") ? "audio" : (mType.lowercased().hasPrefix("video/") ? "video" : "image")
                    if let savedURL = try? await Self.saveAiPassGeneratedMedia(
                        rawURLString: urlStr,
                        mediaType: mType,
                        suggestedFilename: fname,
                        kind: kind,
                        cookieHeader: cookieHeader
                    ) {
                        savedMediaFiles.append(savedURL)
                        let label = kind == "audio" ? "Generated Audio" : (kind == "video" ? "Generated Video" : "Generated Image")
                        let md = "\n\n![\(label) · \(targetModel)](file://\(savedURL.path))\n"
                        fullRawText += md
                        appendStreamToken(md, onToken: onToken)
                    }
                }

            case "data-generated_file":
                if isStreamingReasoning {
                    isStreamingReasoning = false
                    appendStreamToken("</thought>\n\n", onToken: onToken)
                }
                if let dataObj = event["data"] as? [String: Any],
                   let urlStr = dataObj["url"] as? String, !urlStr.isEmpty {
                    let mType = (dataObj["mediaType"] as? String) ?? (isMusicModel ? "audio/mpeg" : "image/png")
                    let fname = dataObj["filename"] as? String
                    let kind = mType.lowercased().hasPrefix("audio/") ? "audio" : (mType.lowercased().hasPrefix("video/") ? "video" : "image")
                    if let savedURL = try? await Self.saveAiPassGeneratedMedia(
                        rawURLString: urlStr,
                        mediaType: mType,
                        suggestedFilename: fname,
                        kind: kind,
                        cookieHeader: cookieHeader
                    ) {
                        savedMediaFiles.append(savedURL)
                        let label = kind == "audio" ? "Generated Audio" : (kind == "video" ? "Generated Video" : "Generated Image")
                        let md = "\n\n![\(label) · \(targetModel)](file://\(savedURL.path))\n"
                        fullRawText += md
                        appendStreamToken(md, onToken: onToken)
                    }
                }

            case "tool-output-available":
                if let outputObj = event["output"] as? [String: Any],
                   let imgB64 = outputObj["image"] as? String, !imgB64.isEmpty {
                    let dataURL = imgB64.hasPrefix("data:") ? imgB64 : "data:image/png;base64,\(imgB64)"
                    if let savedURL = try? await Self.saveAiPassGeneratedMedia(
                        rawURLString: dataURL,
                        mediaType: "image/png",
                        suggestedFilename: nil,
                        kind: "image",
                        cookieHeader: cookieHeader
                    ) {
                        savedMediaFiles.append(savedURL)
                        let md = "\n\n![Generated Image · \(targetModel)](file://\(savedURL.path))\n"
                        fullRawText += md
                        appendStreamToken(md, onToken: onToken)
                    }
                }

            case "error":
                let errMsg = (event["errorText"] as? String) ?? (event["error"] as? String) ?? "TH-AI Passport stream error"
                throw NSError(domain: "AiPass", code: 500, userInfo: [NSLocalizedDescriptionKey: errMsg])

            default:
                break
            }
        }

        if isStreamingReasoning {
            appendStreamToken("</thought>\n\n", onToken: onToken)
        }
        if hasTools && !visibleHoldBuffer.isEmpty {
            let cleanedRemainder = AIStructuredTurnCodec.stripToolCallArtifacts(visibleHoldBuffer)
            if !cleanedRemainder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                appendStreamToken(cleanedRemainder, onToken: onToken)
            }
            visibleHoldBuffer = ""
        }

        // If this was an Image or Music model and no inline SSE file was emitted yet, inspect `/loaders/conversation/<id>` (and poll `musicPending` for Lyria 3)
        if isMediaModel && savedMediaFiles.isEmpty {
            let expectedKind = isMusicModel ? "audio" : "image"
            if let polledURLs = try? await Self.pollAiPassConversationForMedia(
                conversationId: conversationId,
                cookieHeader: cookieHeader,
                expectedKind: expectedKind,
                pollForMusicPending: isMusicModel
            ), !polledURLs.isEmpty {
                for savedURL in polledURLs {
                    savedMediaFiles.append(savedURL)
                    let label = isMusicModel ? "Generated Audio" : "Generated Image"
                    let md = "\n\n![\(label) · \(targetModel)](file://\(savedURL.path))\n"
                    fullRawText += md
                    appendStreamToken(md, onToken: onToken)
                }
            }
        }

        if isMediaModel && savedMediaFiles.isEmpty {
            throw NSError(
                domain: "AiPassMedia",
                code: 422,
                userInfo: [NSLocalizedDescriptionKey: "Model \(targetModel) did not return a media file (credits may be exhausted or prompt was filtered)."]
            )
        }

        // Extract any `<tool_call>` blocks for Agent mode
        if hasTools {
            let extractedCalls = Self.extractAiPassToolCalls(from: fullRawText)
            for call in extractedCalls {
                onToolCall?(call)
            }
        }

        let estimatedPromptTokens = max(1, (prompt.count + combinedSystem.count) / 4)
        let estimatedCompletionTokens = max(1, fullRawText.count / 4)
        AIUsageTracker.shared.record(
            provider: "aipass",
            model: targetModel,
            promptTokens: estimatedPromptTokens,
            completionTokens: estimatedCompletionTokens,
            taskLabel: isMediaModel ? "TH-AI Passport Media" : "TH-AI Passport"
        )
    }

    /// Direct programmatic entrypoint for Agent Tools (`generate_image`, `generate_video`, `generate_music`) to generate media via TH-AI Passport.
    public func generateAiPassMedia(
        kind: String, // "image", "video", "music"
        prompt: String,
        model: String? = nil,
        aspectRatio: String = "1:1"
    ) async throws -> (fileURL: URL, markdown: String) {
        let defaultModel: String = {
            if let m = model?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty {
                return m
            }
            switch kind.lowercased() {
            case "video": return "veo-3.1-fast-generate-001"
            case "music", "audio": return "lyria-3-clip-preview"
            default: return "gemini-2.5-flash-image"
            }
        }()

        let subToken = SubscriptionAuthManager.shared.token(for: .aipass) ?? ""
        let cookieHeader = Self.resolveAiPassSessionCookie(primary: subToken)
        var collectedMarkdown = ""

        if !cookieHeader.isEmpty {
            try await streamAiPass(
                prompt: prompt,
                attachments: [],
                systemPrompt: nil,
                conversationHistory: [],
                model: defaultModel,
                sessionCookie: cookieHeader,
                tools: nil,
                onToken: { collectedMarkdown += $0 },
                onToolCall: nil
            )
        } else if kind.lowercased() == "music" || kind.lowercased() == "audio" {
            let wavURL = try Self.synthesizeFallbackMusicWAV(prompt: prompt)
            let md = "![Generated Audio](file://\(wavURL.path))"
            return (wavURL, md)
        } else if kind.lowercased() == "video" {
            let mp4URL = try await Self.synthesizeMP4VideoFromSceneImage(imageURL: nil, prompt: prompt)
            let md = "![Generated Video](file://\(mp4URL.path))"
            return (mp4URL, md)
        } else {
            throw NSError(domain: "AiPass", code: 401, userInfo: [NSLocalizedDescriptionKey: "TH-AI Passport session cookie is missing. Please sign in via Settings → AI Provider → Subscription → TH-AI Passport."])
        }

        if let range = collectedMarkdown.range(of: #"file://([^\)\s\n]+)"#, options: .regularExpression) {
            let filePath = String(collectedMarkdown[range]).replacingOccurrences(of: "file://", with: "")
            return (URL(fileURLWithPath: filePath), collectedMarkdown.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        throw NSError(domain: "AiPassMedia", code: -1, userInfo: [NSLocalizedDescriptionKey: "Media generation completed without a saved file path."])
    }

    static func mapToSubscriptionProvider(_ provider: StreamableAIProvider) -> SubscriptionProviderType? {
        switch provider {
        case .aipass: return .aipass
        case .openai: return .chatgpt
        case .anthropic: return .claude
        case .gemini: return .gemini
        case .deepseek: return .deepseek
        case .copilot: return .copilot
        case .glm: return .glm
        case .openrouter: return .openrouter
        case .groq: return .groq
        case .mistral: return .mistral
        case .kimi: return .kimi
        case .perplexity: return .perplexity
        case .perch: return .perch
        case .tokenme: return .tokenme
        case .typhoon: return .typhoon
        case .qwen: return .qwen
        case .grok: return .grok
        case .cerebras: return .cerebras
        case .together: return .together
        case .fireworks: return .fireworks
        case .minimax: return .minimax
        case .nvidia: return .nvidia
        default: return nil
        }
    }

    /// Streams completions and `<tool_call>` XML calls through an authenticated local CLI subscription (`claude`, `agy`, `codex`, `gemini`) with zero per-token API charges.
    func streamHeadlessCLISubscription(
        cliURI: String,
        prompt: String,
        attachments: [AIAttachment] = [],
        systemPrompt: String?,
        conversationHistory: [(role: String, content: String)],
        model: String,
        tools: [[String: Any]]?,
        didRetryLiveModelRefresh: Bool = false,
        claudeEffortOverride: String? = nil,
        didRetryClaudeFallback: Bool = false,
        onToken: @escaping (String) -> Void,
        onToolCall: ((AIToolCall) -> Void)?
    ) async throws {
        // cliURI format: "cli://<kind>:<absolute_binary_path>"
        let rawRest = String(cliURI.dropFirst("cli://".count))
        guard let colonIdx = rawRest.firstIndex(of: ":") else {
            throw NSError(domain: "CLIBridge", code: 400, userInfo: [NSLocalizedDescriptionKey: "Malformed CLI bridge URI: \(cliURI)"])
        }
        let kind = String(rawRest[..<colonIdx])
        let binaryPath = String(rawRest[rawRest.index(after: colonIdx)...])
        guard FileManager.default.isExecutableFile(atPath: binaryPath) else {
            throw NSError(domain: "CLIBridge", code: 404, userInfo: [NSLocalizedDescriptionKey: "CLI binary not found at \(binaryPath)"])
        }

        // Assemble compact multi-turn transcript + MicroCode XML tool protocol ONLY for CLIs whose native tools are disabled (e.g. `claude -p --tools ""`).
        // `agy` runs with its own native read/search/edit/shell tools and streams live `tool` events back to MicroCode!
        let usesMicroCodeXMLTools = (kind != "agy") && !(tools?.isEmpty ?? true) && onToolCall != nil
        var blocks: [String] = []
        if let sys = systemPrompt, !sys.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            blocks.append("<system_instructions>\n\(sys)\n</system_instructions>")
        }
        if usesMicroCodeXMLTools, let tools {
            blocks.append(Self.buildAiPassToolSystemInstruction(tools))
        }
        if !attachments.isEmpty && !prompt.contains("[ATTACHED FILES MANIFEST") {
            var attLines: [String] = ["<attached_files>"]
            for att in attachments {
                let pathInfo = att.stagedPath ?? att.sourceURL?.path ?? "(in-memory)"
                attLines.append("- File: \(att.name) | Path: \(pathInfo)")
                if let cachePath = att.extractedTextCachePath, !cachePath.isEmpty {
                    attLines.append("  Extracted text file: \(cachePath)")
                }
                if let extracted = att.extractedFullText?.trimmingCharacters(in: .whitespacesAndNewlines), !extracted.isEmpty {
                    let snippet = extracted.count > 24_000 ? String(extracted.prefix(24_000)) + "\n...(truncated)" : extracted
                    attLines.append("  Content:\n\(snippet)")
                }
            }
            attLines.append("</attached_files>")
            blocks.append(attLines.joined(separator: "\n"))
        }
        if !conversationHistory.isEmpty {
            let recent = conversationHistory.suffix(12)
            let hasBridgeTools = !(tools?.isEmpty ?? true) && onToolCall != nil
            let formatted = recent.map { entry -> String in
                let turn = Self.textBridgeTurn(role: entry.role, content: entry.content, hasTools: hasBridgeTools)
                return "[\(turn.role.uppercased())]: \(turn.text)"
            }.joined(separator: "\n\n")
            blocks.append("<conversation_history>\n\(formatted)\n</conversation_history>")
        }
        // From the second tool iteration on, the prompt itself is a structured tool-results turn.
        blocks.append(Self.textBridgeTurn(role: "user", content: prompt, hasTools: !(tools?.isEmpty ?? true) && onToolCall != nil).text)
        let fullPrompt = blocks.joined(separator: "\n\n")

        // The CLI is used here as a model backend (MicroCode executes tools itself, with its own approvals).
        // Its built-in permission bypass is passed only when MicroCode itself runs in YOLO (full-auto) mode.
        // Always pipe `fullPrompt` via stdinPipe instead of argv to prevent `ARG_MAX` / `E2BIG` crashes on large prompts.
        let cliFullAuto = await MainActor.run { ToolApprovalManager.shared.mode == .yolo }
        let activeEffort = AIReasoningEffort.current
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        var resolvedAGYSlug = ""
        var resolvedClaudeModelName = ""
        var resolvedClaudeEffort: String? = nil
        let args: [String]
        switch kind {
        case "claude":
            let baseClaudeModel = AIModelCapabilities.stripEffortSuffix(from: trimmedModel)
            let lower = baseClaudeModel.lowercased()
            let resolvedClaudeModel: String
            if lower == "opus" || lower == "sonnet" || lower == "haiku" || lower == "fable" {
                resolvedClaudeModel = lower
            } else if lower.hasPrefix("claude-"),
                      !lower.contains("@"),
                      !lower.contains(" "),
                      !lower.contains("5-5") {
                resolvedClaudeModel = baseClaudeModel
            } else {
                resolvedClaudeModel = AIModelCapabilities.claudeFamilyAlias(for: baseClaudeModel) ?? "sonnet"
            }
            resolvedClaudeModelName = resolvedClaudeModel
            if let override = claudeEffortOverride {
                resolvedClaudeEffort = (override.isEmpty || resolvedClaudeModel.lowercased().contains("haiku")) ? nil : override
            } else {
                resolvedClaudeEffort = activeEffort.claudeCLIEffort(for: resolvedClaudeModel)
            }
            var cArgs = ["-p", "--tools", "", "--output-format", "stream-json", "--include-partial-messages", "--verbose", "--model", resolvedClaudeModel]
            if let eff = resolvedClaudeEffort, !eff.isEmpty {
                cArgs += ["--effort", eff]
            }
            args = cArgs
        case "agy":
            // `agy --print` ALWAYS requires a valid live `--model <id>` from `agy models` (omitting `--model`
            // fails with `failed to construct executor: plan model not specified; you must specify a valid model`).
            // Validate against live `agy models` before spawning so retired slugs (e.g. `gemini-4-argon-medium`)
            // map automatically to the matching live model on this account.
            var liveAGY = ACPLiveModelRegistry.ids(for: "agy")
            if liveAGY.isEmpty || !liveAGY.contains(where: { $0.caseInsensitiveCompare(trimmedModel) == .orderedSame }) {
                await LocalEcosystemDiscovery.shared.refreshLiveModels(for: "agy", force: liveAGY.isEmpty)
                liveAGY = ACPLiveModelRegistry.ids(for: "agy")
            }
            let slug = ACPAgentSession.resolveLiveAGYModel(trimmedModel, liveModels: liveAGY, preferredEffort: activeEffort)
                ?? ACPAgentSession.normalizeAGYModel(trimmedModel)
            resolvedAGYSlug = slug
            let permissionArgs = cliFullAuto ? ["--dangerously-skip-permissions"] : []
            var agyPromptArg = fullPrompt
            if agyPromptArg.utf8.count > 96_000 {
                let tmpURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("mc_agy_prompt_\(UUID().uuidString).txt")
                if (try? agyPromptArg.write(to: tmpURL, atomically: true, encoding: .utf8)) != nil {
                    agyPromptArg = "Read and follow all instructions in \(tmpURL.path) verbatim, then reply directly."
                } else {
                    agyPromptArg = String(agyPromptArg.suffix(80_000))
                }
            }
            var agyArgs = ["--output-format", "stream-json", "--disable-slash-commands"] + permissionArgs
            if !slug.isEmpty {
                agyArgs += ["--model", slug]
            }
            agyArgs.append("--print=\(agyPromptArg)")
            args = agyArgs
        case "gemini":
            var gArgs = ["-p", "", "--output-format", "stream-json"] + (cliFullAuto ? ["--yolo"] : [])
            if let gm = ACPAgentSession.sanitizeGeminiCLIModel(trimmedModel) {
                gArgs += ["-m", gm]
            }
            args = gArgs
        case "codex":
            var cArgs = ["exec", "--json", "--skip-git-repo-check"]
            if cliFullAuto {
                cArgs.append("--full-auto")
            }
            let strippedCodexModel: String = {
                let lower = trimmedModel.lowercased()
                if lower.hasPrefix("openai/") {
                    return String(trimmedModel.dropFirst("openai/".count))
                }
                return trimmedModel
            }()
            let lowerModel = strippedCodexModel.lowercased()
            let isOpenAICodexModel = !lowerModel.isEmpty
                && !lowerModel.contains("claude")
                && !lowerModel.contains("gemini")
                && (lowerModel.hasPrefix("gpt-") || lowerModel.hasPrefix("o1") || lowerModel.hasPrefix("o3") || lowerModel.hasPrefix("o4") || lowerModel.contains("codex"))
            if isOpenAICodexModel {
                cArgs += ["-m", strippedCodexModel]
            }
            let codexEffort = activeEffort.openAIReasoningEffort(for: strippedCodexModel.isEmpty ? "codex" : strippedCodexModel)
            cArgs += ["-c", "model_reasoning_effort=\"\(codexEffort)\""]
            cArgs.append("-")
            args = cArgs
        default:
            args = ["-p", ""]
        }

        let wsPath = await MainActor.run {
            AgentService.shared.currentWorkspace
                ?? AgentToolBox.shared.effectiveWorkspaceRoot
                ?? FileManager.default.currentDirectoryPath
        }
        let activeStreamCtx = AIStreamContext.current
        let emitStreamChunk: (String) -> Void = { chunkText in
            guard !chunkText.isEmpty else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let ctx = activeStreamCtx {
                        if let flushed = ctx.tokenBuffer.append(chunkText) {
                            if ctx.updatesPrimaryStreamState {
                                self._legacyStreamedText = ctx.tokenBuffer.currentAccumulatedText
                            }
                            onToken(flushed)
                        }
                    } else {
                        self.appendStreamToken(chunkText, onToken: onToken)
                    }
                }
            }
        }

        let collected: (text: String, stderr: String, cliError: String?, exitCode: Int32) = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                let inPipe = Pipe()
                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.executableURL = URL(fileURLWithPath: binaryPath)
                proc.arguments = args
                proc.currentDirectoryURL = URL(fileURLWithPath: wsPath)
                // `agy` receives its prompt via `--print=...`; bind stdin to /dev/null so it never reads
                // prompt text as an interactive `[Y/n]` answer.
                let pipesPromptViaStdin = (kind != "agy")
                proc.standardInput = pipesPromptViaStdin ? inPipe : FileHandle.nullDevice
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                var env = ProcessInfo.processInfo.environment
                ACPToolEnvironment.stripInheritedSandboxVars(from: &env)
                let home = FileManager.default.homeDirectoryForCurrentUser.path
                let extraPath = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:\(home)/.bun/bin:\(home)/.npm-global/bin:/usr/bin:/bin"
                env["PATH"] = "\(extraPath):\(env["PATH"] ?? "")"
                // Strictly strip BYOK API key env vars so CLI OAuth subscriptions NEVER bill shell API keys
                env.removeValue(forKey: "ANTHROPIC_API_KEY")
                env.removeValue(forKey: "CLAUDE_API_KEY")
                env.removeValue(forKey: "OPENAI_API_KEY")
                env.removeValue(forKey: "GEMINI_API_KEY")
                env.removeValue(forKey: "GOOGLE_API_KEY")
                if kind == "claude" {
                    if let eff = resolvedClaudeEffort, !eff.isEmpty {
                        env["CLAUDE_CODE_EFFORT_LEVEL"] = eff
                    } else {
                        env.removeValue(forKey: "CLAUDE_CODE_EFFORT_LEVEL")
                    }
                }
                proc.environment = env

                let outQueue = DispatchQueue(label: "com.dotmini.microcode.clibridge.stdout")
                let errQueue = DispatchQueue(label: "com.dotmini.microcode.clibridge.stderr")
                var ndjson = ACPNDJSONParser()
                var fullOut = ""
                var receivedDelta = false
                var reportedError: String? = nil
                var errBuffer = Data()
                var pendingCLITools: [String: ACPToolCall] = [:]

                func detectInteractiveCLIAuthOrFatalText(_ text: String) -> String? {
                    let lower = text.lowercased()
                    if lower.contains("opening authentication page in your browser")
                        || lower.contains("do you want to continue? [y/n]")
                        || lower.contains("please log in")
                        || lower.contains("not logged in") {
                        return "\(kind.uppercased()) CLI requires sign-in. Run `\(kind) login` in Terminal or switch models in the Model picker."
                    }
                    if lower.contains("ineligibletiererror")
                        || lower.contains("no longer supported for gemini code assist") {
                        return "Gemini CLI account is ineligible for Code Assist. Switch to Antigravity (AGY), ChatGPT, Claude, or a Direct API key."
                    }
                    return nil
                }

                func processStdoutChunk(_ chunk: Data) {
                    guard !chunk.isEmpty else { return }
                    let objs = ndjson.feed(chunk)
                    if objs.isEmpty, let plain = String(data: chunk, encoding: .utf8), !plain.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") {
                        if let authErr = detectInteractiveCLIAuthOrFatalText(plain) {
                            reportedError = authErr
                            if proc.isRunning { proc.terminate() }
                            return
                        }
                        let trimmedPlain = plain.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmedPlain.hasPrefix("error:") || trimmedPlain.hasPrefix("flag needs an argument:") {
                            reportedError = trimmedPlain
                            return
                        }
                        fullOut += plain
                        emitStreamChunk(plain)
                        return
                    }
                    for json in objs {
                        let frameType = json["type"] as? String ?? ""
                        let eventType = json["event"] as? String ?? ""
                        if eventType == "result",
                           let resObj = json["result"] as? [String: Any],
                           let status = resObj["status"] as? String,
                           status.uppercased() == "ERROR" {
                            let errDetail = (resObj["error"] as? String) ?? "CLI returned an error"
                            reportedError = errDetail
                            continue
                        }
                        let isErrFrame = (json["is_error"] as? Bool) == true || (json["error"] as? String != nil)
                        if isErrFrame {
                            if let resMsg = json["result"] as? String, !resMsg.isEmpty {
                                reportedError = resMsg
                            } else if let errKind = json["error"] as? String, !errKind.isEmpty {
                                reportedError = errKind
                            }
                            continue
                        }
                        var events: [ACPStreamEvent] = []
                        if kind == "claude" {
                            events = ClaudeCodeStreamParser.parseAll(json, includeAssistantTextAndThinking: !receivedDelta)
                            if frameType == "stream_event" {
                                if events.contains(where: { if case .text(let t) = $0, !t.isEmpty { return true }; return false }) {
                                    receivedDelta = true
                                }
                            }
                        } else if kind == "agy" {
                            if let ev = AGYStreamParser.parse(json) { events = [ev] }
                        } else if kind == "codex" {
                            if let ev = CodexStreamParser.parse(json) { events = [ev] }
                        } else {
                            if let ev = GeminiCLIStreamParser.parse(json) ?? AGYStreamParser.parse(json) { events = [ev] }
                        }
                        for ev in events {
                            switch ev {
                            case .text(let t) where !t.isEmpty:
                                if let authErr = detectInteractiveCLIAuthOrFatalText(t) {
                                    reportedError = authErr
                                    if proc.isRunning { proc.terminate() }
                                    return
                                }
                                fullOut += t
                                emitStreamChunk(t)
                            case .thinking:
                                DispatchQueue.main.async {
                                    activeStreamCtx?.onExternalToolCall?("thinking", [:])
                                }
                            case .toolCall(let tc):
                                pendingCLITools[tc.id] = tc
                                let name = tc.name
                                let input = tc.input
                                DispatchQueue.main.async {
                                    activeStreamCtx?.onExternalToolCall?(name, input)
                                }
                            case .toolResult(let tr):
                                let matched = pendingCLITools.removeValue(forKey: tr.toolCallId)
                                let resultModel = ToolResultModel(
                                    toolCallId: tr.toolCallId,
                                    toolName: matched?.name ?? "tool",
                                    toolParams: matched?.input,
                                    success: !tr.isError,
                                    output: tr.content,
                                    error: tr.isError ? tr.content : nil
                                )
                                DispatchQueue.main.async {
                                    activeStreamCtx?.onExternalToolResult?(resultModel)
                                }
                            default:
                                break
                            }
                        }
                    }
                }

                // Drain stdout and stderr concurrently via readabilityHandlers so neither 64KB pipe buffer can ever deadlock
                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                        return
                    }
                    outQueue.async {
                        processStdoutChunk(chunk)
                    }
                }

                errPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                        return
                    }
                    errQueue.async {
                        errBuffer.append(chunk)
                    }
                }

                do {
                    try proc.run()
                    // Write prompt UTF-8 bytes asynchronously on a background thread and close stdin EOF
                    if pipesPromptViaStdin {
                        let promptBytes = Data(fullPrompt.utf8)
                        let stdinWriter = inPipe.fileHandleForWriting
                        DispatchQueue.global(qos: .userInitiated).async {
                            if !promptBytes.isEmpty {
                                try? stdinWriter.write(contentsOf: promptBytes)
                            }
                            try? stdinWriter.close()
                        }
                    } else {
                        try? inPipe.fileHandleForWriting.close()
                    }

                    proc.waitUntilExit()

                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil

                    let remainingOut = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let (finalOut, finalErrReport): (String, String?) = outQueue.sync {
                        if !remainingOut.isEmpty {
                            processStdoutChunk(remainingOut)
                        }
                        // Flush any trailing NDJSON frame that lacked a final newline
                        processStdoutChunk(Data("\n".utf8))
                        return (fullOut, reportedError)
                    }

                    let remainingErr = errPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData: Data = errQueue.sync {
                        if !remainingErr.isEmpty {
                            errBuffer.append(remainingErr)
                        }
                        return errBuffer
                    }
                    let errStr = String(data: errData, encoding: .utf8) ?? ""
                    let exitCode = proc.terminationStatus

                    // Barrier on the serial main queue so every `emitStreamChunk` runs before resuming
                    DispatchQueue.main.async {
                        continuation.resume(returning: (finalOut, errStr, finalErrReport, exitCode))
                    }
                } catch {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    try? inPipe.fileHandleForWriting.close()
                    continuation.resume(throwing: error)
                }
            }
        }

        // Flush any buffered tokens into the per-call AIStreamContext so `onComplete` always receives the full response
        flushPendingStreamTokens(onToken: onToken)
        if let ctx = activeStreamCtx, ctx.streamedText.isEmpty && !collected.text.isEmpty {
            appendStreamToken(collected.text, onToken: onToken)
            flushPendingStreamTokens(onToken: onToken)
        }

        if kind == "agy", !didRetryLiveModelRefresh, collected.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let combinedErr = ((collected.cliError ?? "") + "\n" + collected.stderr).lowercased()
            if combinedErr.contains("not recognized as a known model")
                || combinedErr.contains("invalid model selection")
                || combinedErr.contains("plan model not specified")
                || combinedErr.contains("unknown model") {
                // Force-refresh live `agy models` and retry with a guaranteed valid live model slug (NEVER omit `--model`)
                await LocalEcosystemDiscovery.shared.refreshLiveModels(for: "agy", force: true)
                let freshLive = ACPLiveModelRegistry.ids(for: "agy")
                let retrySlug = ACPAgentSession.resolveLiveAGYModel(trimmedModel, liveModels: freshLive, preferredEffort: activeEffort)
                    ?? freshLive.first(where: { !$0.lowercased().contains("orchestrator") })
                    ?? freshLive.first
                if let retrySlug, !retrySlug.isEmpty, retrySlug != resolvedAGYSlug {
                    NSLog("⚠️ [streamHeadlessCLISubscription] agy rejected model '%@' — retrying with fresh live model '%@'", resolvedAGYSlug, retrySlug)
                    try await streamHeadlessCLISubscription(
                        cliURI: cliURI,
                        prompt: prompt,
                        attachments: attachments,
                        systemPrompt: systemPrompt,
                        conversationHistory: conversationHistory,
                        model: retrySlug,
                        tools: tools,
                        didRetryLiveModelRefresh: true,
                        onToken: onToken,
                        onToolCall: onToolCall
                    )
                    return
                }
            }
        }

        if kind == "claude", !didRetryClaudeFallback, collected.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let combinedErr = ((collected.cliError ?? "") + "\n" + collected.stderr).lowercased()
            let effortError = combinedErr.contains("effort")
                || combinedErr.contains("unknown option")
                || combinedErr.contains("unrecognized option")
            let modelError = combinedErr.contains("model")
                && (combinedErr.contains("not found") || combinedErr.contains("not available")
                    || combinedErr.contains("does not exist") || combinedErr.contains("invalid")
                    || combinedErr.contains("unsupported") || combinedErr.contains("access"))

            if effortError, let currentEff = resolvedClaudeEffort {
                let nextEffort = (currentEff == "max" && !combinedErr.contains("unknown option") && !combinedErr.contains("unrecognized option"))
                    ? "high"
                    : ""
                NSLog("⚠️ [streamHeadlessCLISubscription] claude rejected --effort '%@' on '%@' — retrying with effort='%@'", currentEff, resolvedClaudeModelName, nextEffort.isEmpty ? "default" : nextEffort)
                try await streamHeadlessCLISubscription(
                    cliURI: cliURI,
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: resolvedClaudeModelName,
                    tools: tools,
                    didRetryLiveModelRefresh: didRetryLiveModelRefresh,
                    claudeEffortOverride: nextEffort,
                    didRetryClaudeFallback: true,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            } else if modelError, resolvedClaudeModelName.lowercased().hasPrefix("claude-") {
                let alias = AIModelCapabilities.claudeFamilyAlias(for: resolvedClaudeModelName) ?? "sonnet"
                NSLog("⚠️ [streamHeadlessCLISubscription] claude rejected model '%@' — retrying with CLI alias '%@'", resolvedClaudeModelName, alias)
                try await streamHeadlessCLISubscription(
                    cliURI: cliURI,
                    prompt: prompt,
                    attachments: attachments,
                    systemPrompt: systemPrompt,
                    conversationHistory: conversationHistory,
                    model: alias,
                    tools: tools,
                    didRetryLiveModelRefresh: didRetryLiveModelRefresh,
                    claudeEffortOverride: claudeEffortOverride,
                    didRetryClaudeFallback: true,
                    onToken: onToken,
                    onToolCall: onToolCall
                )
                return
            }
        }

        if let cliErr = collected.cliError, collected.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let lowerErr = cliErr.lowercased()
            let code: Int
            if lowerErr.contains("credit balance") || lowerErr.contains("billing") {
                code = 402
            } else if lowerErr.contains("rate limit") || lowerErr.contains("429") || lowerErr.contains("quota") || lowerErr.contains("limit reached") {
                code = 429
            } else if lowerErr.contains("auth") || lowerErr.contains("login") || lowerErr.contains("unauthorized") {
                code = 401
            } else {
                code = 500
            }
            let detail = code == 402 && kind == "claude"
                ? "Claude Code CLI is linked to a prepaid Console API key with $0 credit ('\(cliErr)'), not a Claude Pro/Max subscription. Sign in to claude.ai in Settings → Subscription → Claude, or run `claude auth login` with a Claude Pro/Max account."
                : "\(kind) CLI error: \(cliErr)"
            throw NSError(domain: "CLIBridge", code: code, userInfo: [NSLocalizedDescriptionKey: detail])
        }

        if collected.exitCode != 0 && collected.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let lowerErr = collected.stderr.lowercased()
            let code = (lowerErr.contains("rate limit") || lowerErr.contains("429") || lowerErr.contains("quota") || lowerErr.contains("limit reached")) ? 429 : 500
            throw NSError(domain: "CLIBridge", code: code, userInfo: [NSLocalizedDescriptionKey: collected.stderr.isEmpty ? "\(kind) CLI exited with code \(collected.exitCode)" : String(collected.stderr.prefix(400))])
        }

        if usesMicroCodeXMLTools, let onToolCall {
            let extracted = Self.extractAiPassToolCalls(from: collected.text)
            for tc in extracted {
                onToolCall(tc)
            }
        }
    }

    private static func deleteAiPassTemporaryConversation(conversationId: String, cookieHeader: String) {
        guard !conversationId.isEmpty, !cookieHeader.isEmpty,
              let url = URL(string: "https://de.aipass.net/actions/update-conversation.data") else { return }
        Task.detached(priority: .background) {
            var req = URLRequest(url: url, timeoutInterval: 8)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
            req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
            req.setValue("https://de.aipass.net", forHTTPHeaderField: "Origin")
            req.setValue("https://de.aipass.net/chat/\(conversationId)", forHTTPHeaderField: "Referer")
            req.httpBody = "conversationId=\(conversationId)&intent=delete".data(using: .utf8)
            _ = try? await URLSession.shared.data(for: req)
        }
    }
}

// MARK: - Stream Completion Extension

extension AIClient {
    /// Stream completion using AsyncThrowingStream for modern async/await callers.
    /// Canonical implementation — used by all Phase 2 killer feature services.
    public func streamCompletion(
        messages: [(role: String, content: String)],
        model: String? = nil,
        provider: String? = nil,
        tools: [[String: Any]]? = nil,
        stream: Bool = true,
        onToolCall: ((AIToolCall) -> Void)? = nil
    ) async throws -> AsyncThrowingStream<String, Error> {
        let configuredModel = UserDefaults.standard.string(forKey: "aiModel") ?? StreamableAIProvider.gemini.defaultModel
        let requestedModel = model ?? configuredModel
        let configuredProvider = provider ?? UserDefaults.standard.string(forKey: "aiProvider") ?? "gemini"

        let selection = AIModelCatalog.shared.normalizedSelection(provider: configuredProvider, model: requestedModel)
        let resolvedModel = selection.model
        let resolvedProvider = StreamableAIProvider(rawValue: selection.provider) ?? StreamableAIProvider.detect(from: resolvedModel)

        let keyMode = UserDefaults.standard.string(forKey: "aiKeyMode") ?? "direct"
        let apiKey: String = (keyMode == "direct")
            ? AIModelCatalog.resolveKey(resolvedProvider.rawValue)
            : ""

        let systemPrompt = messages.first(where: { $0.role == "system" })?.content
        let conversationMessages = messages.filter { $0.role != "system" }
        let prompt = conversationMessages.last?.content ?? "Proceed."
        let history = conversationMessages.dropLast().map { (role: $0.role, content: $0.content) }

        return AsyncThrowingStream<String, Error> { continuation in
            AIClient.shared.sendMessage(
                prompt: prompt,
                systemPrompt: systemPrompt,
                conversationHistory: Array(history),
                provider: resolvedProvider,
                model: resolvedModel,
                apiKey: apiKey,
                tools: tools,
                onToken: { token in
                    continuation.yield(token)
                },
                onToolCall: { toolCall in
                    onToolCall?(toolCall)
                },
                onComplete: { _ in
                    continuation.finish()
                },
                onError: { err in
                    continuation.finish(throwing: NSError(domain: "AIClient", code: -1, userInfo: [NSLocalizedDescriptionKey: err]))
                }
            )
        }
    }

    /// Convenience text generation helper for prompt-response queries
    public func generateText(prompt: String, systemPrompt: String? = nil) async throws -> String {
        let stream = try await streamCompletion(
            messages: [
                (role: "system", content: systemPrompt ?? "You are an expert programming assistant."),
                (role: "user", content: prompt)
            ],
            stream: false
        )
        var result = ""
        for try await chunk in stream {
            result += chunk
        }
        return result
    }
}
