//
//  AgentConnectionsView.swift
//  MicroCode
//
//  Created and Designed by Dotmini Software
//  Founder & CEO: Tirawat Nantamas
//  Copyright © 2025-2026 Dotmini Software. All rights reserved.
//
//  Description:
//  Frictionless, 1-Click Agent Connections & Setup Wizard.
//  Zero-friction agent onboarding with embedded terminal, 1-click install/login runners,
//  and live subscription / local ecosystem verification.
//

import SwiftUI
import AppKit
import MicroCodeAgentKit

// MARK: - Agent Connection Model

public enum AgentConnectionType: String, CaseIterable, Identifiable {
    case claudeCode = "claude_code"
    case agy = "agy"
    case codex = "codex"
    case geminiCLI = "gemini_cli"
    case openCode = "opencode"
    case nineRouter = "9router"
    case cursorAgent = "cursor_agent"
    case githubCopilot = "github_copilot"
    case goose = "goose"
    case cline = "cline"
    case qwenCode = "qwen"
    case aider = "aider"
    case microcodeNative = "microcode_native"
    case freeModel = "free_model"
    
    public var id: String { rawValue }
    
    public var title: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .agy: return "Antigravity (AGY)"
        case .codex: return "OpenAI Codex"
        case .geminiCLI: return "Google Gemini CLI"
        case .openCode: return "OpenCode"
        case .nineRouter: return "9Router Smart Gateway"
        case .cursorAgent: return "Cursor Agent"
        case .githubCopilot: return "GitHub Copilot CLI"
        case .goose: return "Block Goose (ACP)"
        case .cline: return "Cline CLI"
        case .qwenCode: return "Alibaba Qwen Code"
        case .aider: return "Aider Architect"
        case .microcodeNative: return "MicroCode Native"
        case .freeModel: return "Free AI Model"
        }
    }
    
    public var subtitle: String {
        switch self {
        case .claudeCode: return "Anthropic CLI agent with hybrid reasoning"
        case .agy: return "Google Antigravity CLI (Live `agy models` discovery)"
        case .codex: return "OpenAI Codex CLI & flagship coding models"
        case .geminiCLI: return "Official `@google/gemini-cli` autonomous agent"
        case .openCode: return "Open-source coding agent & local models"
        case .nineRouter: return "3-Tier Smart Auto-Fallback Router (Sub → Cheap API → Free)"
        case .cursorAgent: return "Cursor background agent CLI (`cursor-agent`)"
        case .githubCopilot: return "GitHub Copilot workspace CLI (`copilot` / `gh copilot`)"
        case .goose: return "Block Goose native ACP v1 agent (`goose acp`)"
        case .cline: return "Cline autonomous coding CLI (`cline`)"
        case .qwenCode: return "Alibaba Qwen3-Coder terminal agent (`qwen`)"
        case .aider: return "Aider AI pair programming architect (`aider`)"
        case .microcodeNative: return "In-app engine with BYOK / Web Subscription"
        case .freeModel: return "DeepSeek & Nemotron free models — no card needed"
        }
    }
    
    public var requirementBadge: String {
        switch self {
        case .claudeCode: return "Claude Pro / API"
        case .agy: return "Live AGY Models"
        case .codex: return "ChatGPT Plus / API"
        case .geminiCLI: return "Free Tier / Google AI"
        case .openCode: return "Free & Local Models"
        case .nineRouter: return "localhost:20128 • Zero Downtime"
        case .cursorAgent: return "Cursor Pro"
        case .githubCopilot: return "GitHub Copilot"
        case .goose: return "ACP v1 Native"
        case .cline: return "Any Provider / 9Router"
        case .qwenCode: return "Qwen OAuth / Free Quota"
        case .aider: return "Git-Native Architect"
        case .microcodeNative: return "Ready — one click"
        case .freeModel: return "Free to run, no card needed"
        }
    }
    
    public var isRecommended: Bool {
        return self == .claudeCode || self == .agy || self == .nineRouter
    }
    
    public var iconName: String {
        return id
    }
    
    public var iconColor: Color {
        switch self {
        case .claudeCode: return Color(red: 0.85, green: 0.47, blue: 0.34)
        case .agy: return Color(red: 0.26, green: 0.52, blue: 0.96)
        case .openCode: return Color(red: 0.88, green: 0.35, blue: 0.28)
        case .codex: return Color(red: 0.06, green: 0.64, blue: 0.50)
        case .nineRouter: return .orange
        case .microcodeNative: return .accentColor
        case .cursorAgent: return .purple
        case .githubCopilot: return .primary
        default: return .blue
        }
    }
    
    public var installCommand: String {
        switch self {
        case .claudeCode: return "npm install -g @anthropic-ai/claude-code"
        case .agy: return "curl -fsSL https://antigravity.google/install.sh | bash"
        case .codex: return "npm install -g @openai/codex"
        case .geminiCLI: return "npm install -g @google/gemini-cli"
        case .openCode: return "npm install -g opencode-ai@latest"
        case .nineRouter: return "npm install -g 9router"
        case .cursorAgent: return "curl -fsSL https://cursor.com/install-cli | bash"
        case .githubCopilot: return "npm install -g @github/copilot"
        case .goose: return "brew install block-goose-cli"
        case .cline: return "npm install -g cline"
        case .qwenCode: return "npm install -g @qwen-code/qwen-code"
        case .aider: return "pipx install aider-chat"
        case .freeModel, .microcodeNative: return ""
        }
    }
    
    public var loginCommand: String {
        switch self {
        case .claudeCode: return "claude auth login"
        case .agy: return "agy acp --login"
        case .codex: return "codex login"
        case .geminiCLI: return "gemini"
        case .openCode: return "opencode auth login"
        case .nineRouter: return "9router"
        case .cursorAgent: return "cursor-agent login"
        case .githubCopilot: return "copilot auth"
        case .goose: return "goose configure"
        case .cline: return "cline auth"
        case .qwenCode: return "qwen"
        case .aider: return "aider --help"
        case .freeModel, .microcodeNative: return ""
        }
    }
    
    var acpType: ACPAgentType? {
        switch self {
        case .claudeCode: return .claudeCode
        case .agy: return .agy
        case .openCode: return .openCode
        case .codex: return .codexEngine
        case .geminiCLI: return .geminiCLI
        case .cursorAgent: return .cursorAgent
        case .githubCopilot: return .githubCopilot
        case .goose: return .goose
        case .cline: return .cline
        case .qwenCode: return .qwenCode
        case .aider: return .aider
        default: return nil
        }
    }
}

// MARK: - Main Agent Connections View

public struct AgentConnectionsView: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var acpHost = ACPHostService.shared
    @ObservedObject var discovery = LocalEcosystemDiscovery.shared
    @Environment(\.presentationMode) var presentationMode
    @Environment(\.colorScheme) private var colorScheme
    
    @State private var activeWizardTarget: AgentConnectionType? = nil
    @State private var toastMessage: String? = nil
    @AppStorage("use9RouterForHarnesses") private var use9RouterForHarnesses: Bool = false
    
    private var modalBackground: Color {
        colorScheme == .dark ? Color.black : Color(nsColor: .windowBackgroundColor)
    }
    
    private var cardSurface: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.04 : 0.03)
    }
    
    private var cardBorder: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.12)
    }
    
    public init() {}
    
    public var body: some View {
        ZStack {
            modalBackground
                .ignoresSafeArea()
            
            if let target = activeWizardTarget {
                AgentSetupWizardView(target: target, onBack: {
                    activeWizardTarget = nil
                }, onConnected: {
                    activeWizardTarget = nil
                    presentationMode.wrappedValue.dismiss()
                })
            } else {
                connectionsList
            }
        }
        .frame(minWidth: 740, idealWidth: 780, minHeight: 580, idealHeight: 620)
        .background(modalBackground)
        .overlay(alignment: .bottom) {
            if let toast = toastMessage {
                Text(toast)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(colorScheme == .dark ? .white : .black)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(colorScheme == .dark ? Color.black.opacity(0.95) : Color.white.opacity(0.95))
                    .overlay(Capsule().stroke(Color.primary.opacity(0.2), lineWidth: 1))
                    .clipShape(Capsule())
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onAppear {
            acpHost.detectInstalledAgents()
            Task {
                await discovery.refresh()
            }
        }
    }
    
    // MARK: - Connections List
    
    private var connectionsList: some View {
        VStack(spacing: 0) {
            // Header
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Agent connections")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.primary)
                    
                    Text("MicroCode runs your tasks on an AI coding agent installed on this computer, under your own subscription. You stay signed in to the agent's own CLI — MicroCode never sees those credentials.")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        .lineSpacing(2)
                }
                
                Spacer()
                
                Button {
                    presentationMode.wrappedValue.dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Color.primary.opacity(0.7))
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.08))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 26)
            .padding(.top, 24)
            .padding(.bottom, 16)
            
            // List of Agents
            ScrollView {
                VStack(spacing: 10) {
                    enterpriseQuickConnectBanner
                    nineRouterProxyBanner
                    ForEach(AgentConnectionType.allCases) { type in
                        if type == .freeModel {
                            freeModelCard
                        } else {
                            agentCard(for: type)
                        }
                    }
                }
                .padding(.horizontal, 26)
                .padding(.bottom, 20)
            }
            
            Divider()
                .background(Color.primary.opacity(0.08))
            
            // Footer
            HStack(spacing: 14) {
                Button {
                    presentationMode.wrappedValue.dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        NotificationCenter.default.post(name: NSNotification.Name("MicroCode.OpenAgentEcosystem"), object: "rules")
                    }
                } label: {
                    Label("Rules, MCP & Advanced Paths…", systemImage: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                
                Spacer()
                
                Button {
                    presentationMode.wrappedValue.dismiss()
                } label: {
                    Text("Skip for now")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.primary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.06))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(Color.primary.opacity(0.18), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 14)
            .background(modalBackground)
        }
    }
    
    // MARK: - Agent Card
    
    private func agentCard(for type: AgentConnectionType) -> some View {
        let status = statusFor(type)
        let isConnected = isCurrentAgent(type)
        
        return Button {
            activeWizardTarget = type
        } label: {
            HStack(spacing: 14) {
                // Authentic Brand Icon
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                        .frame(width: 38, height: 38)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                        )
                    
                    AIProviderBrandIcon(provider: type.id, size: 24)
                }
                
                // Details
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(type.title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.primary)
                        
                        if !type.requirementBadge.isEmpty {
                            Text(type.requirementBadge)
                                .font(.system(size: 9, weight: .medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.06))
                                .foregroundColor(.secondary)
                                .clipShape(Capsule())
                        }
                        
                        if type.isRecommended {
                            Text("Recommended")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.12))
                                .foregroundColor(.primary)
                                .clipShape(Capsule())
                                .overlay(
                                    Capsule().stroke(Color.primary.opacity(0.25), lineWidth: 0.8)
                                )
                        }
                    }
                    
                    HStack(spacing: 6) {
                        Circle()
                            .fill(status.color == .secondary ? Color.secondary.opacity(0.35) : Color.primary.opacity(0.85))
                            .frame(width: 6, height: 6)
                        
                        Text(status.label)
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)

                        if status.color != .secondary, let acpType = type.acpType {
                            transportBadge(for: acpType)
                        }
                        
                        if isConnected {
                            Text("Active in Chat")
                                .font(.system(size: 9, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.primary.opacity(0.12))
                                .foregroundColor(.primary)
                                .clipShape(Capsule())
                                .overlay(
                                    Capsule().stroke(Color.primary.opacity(0.25), lineWidth: 0.8)
                                )
                        }
                    }
                }
                
                Spacer()
                
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(cardSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(isConnected ? Color.primary.opacity(0.4) : cardBorder, lineWidth: isConnected ? 1.5 : 1)
                    )
            )
        }
        .buttonStyle(.plain)
    }
    
    /// "ACP" when a real ACP adapter will be used, "Headless CLI" otherwise (tooltip: adapter / install command).
    private func transportBadge(for acpType: ACPAgentType) -> some View {
        let summary = acpHost.transportSummary(for: acpType)
        let title: String
        switch summary.usesACP {
        case .some(true): title = "ACP"
        case .some(false): title = "Headless CLI"
        case .none: title = "Checking…"
        }
        var tooltip = summary.label
        if let install = summary.installCommand {
            tooltip += "\nInstall the ACP adapter: \(install)"
        }
        return Text(title)
            .font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Color.primary.opacity(summary.usesACP == true ? 0.12 : 0.05))
            .foregroundColor(summary.usesACP == true ? .primary : .secondary)
            .clipShape(Capsule())
            .help(tooltip)
    }
    
    // MARK: - Free Model Banner Card
    
    private var freeModelCard: some View {
        Button {
            connectFreeModel()
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                        .frame(width: 38, height: 38)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                        )
                    AIProviderBrandIcon(provider: "local", size: 24)
                }
                
                VStack(alignment: .leading, spacing: 2) {
                    Text("Don't have an AI subscription? Try a free AI model")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.primary)
                    Text("Sets up OpenCode / MicroCode with mimo-v2.6-flash-free — free to run, no card needed.")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                }
                
                Spacer()
                
                Text("1-Click Connect")
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.primary.opacity(0.12))
                    .foregroundColor(.primary)
                    .clipShape(Capsule())
                    .overlay(
                        Capsule().stroke(Color.primary.opacity(0.25), lineWidth: 0.8)
                    )
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(cardSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(cardBorder, lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
    }
    
    // MARK: - Enterprise API 1-Click Connect Banner

    private var enterpriseQuickConnectBanner: some View {
        let ent = EnterpriseAIAuthService.shared
        let isEnterpriseMode = UserDefaults.standard.string(forKey: "aiKeyMode") == "enterprise"
        let activeName = ent.activeProfile?.name ?? "Corporate Gateway / Vertex / Azure / Bedrock"
        return HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.indigo.opacity(0.12))
                    .frame(width: 38, height: 38)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.indigo.opacity(0.32), lineWidth: 1)
                    )
                Image(systemName: "building.2.crop.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.indigo)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Enterprise API & Corporate Gateway")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.primary)
                    Text(isEnterpriseMode ? "ACTIVE • \(activeName)" : "1-CLICK CONNECT")
                        .font(.system(size: 8.5, weight: .bold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background((isEnterpriseMode ? Color.green : Color.indigo).opacity(0.15))
                        .foregroundColor(isEnterpriseMode ? .green : .indigo)
                        .clipShape(Capsule())
                }
                Text("LiteLLM / Kong / Apigee • Azure OpenAI • Vertex AI & Gemini Enterprise • AWS Bedrock • CLI SSO (gcloud / az / aws)")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }

            Spacer()

            HStack(spacing: 6) {
                Button {
                    if let clip = NSPasteboard.general.string(forType: .string), !clip.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        if let parsed = ent.applySmartPaste(clip) {
                            toastMessage = "✓ \(parsed.summary)"
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
                                toastMessage = nil
                                presentationMode.wrappedValue.dismiss()
                            }
                        } else {
                            toastMessage = "Clipboard has no recognized Enterprise URL, cURL, or .env — opening Hub…"
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                                toastMessage = nil
                                openEnterpriseHubInSettings()
                            }
                        }
                    } else {
                        openEnterpriseHubInSettings()
                    }
                } label: {
                    Label("Paste URL / cURL", systemImage: "doc.on.clipboard")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.indigo.opacity(0.14))
                        .foregroundColor(.indigo)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Color.indigo.opacity(0.30), lineWidth: 0.8))
                }
                .buttonStyle(.plain)

                Button {
                    openEnterpriseHubInSettings()
                } label: {
                    Text("Configure Hub")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.10))
                        .foregroundColor(.primary)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(Color.primary.opacity(0.22), lineWidth: 0.8))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(cardSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(isEnterpriseMode ? Color.indigo.opacity(0.55) : cardBorder, lineWidth: isEnterpriseMode ? 1.5 : 1)
                )
        )
    }

    private func openEnterpriseHubInSettings() {
        UserDefaults.standard.set("enterprise", forKey: "aiKeyMode")
        appState.settingsSelectedTab = 2
        presentationMode.wrappedValue.dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            appState.showingSettingsDialog = true
        }
    }

    // MARK: - 9Router Harness Proxy Banner
    
    private var nineRouterProxyBanner: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
                    .frame(width: 38, height: 38)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                    )
                AIProviderBrandIcon(provider: "9router", size: 24)
            }
            
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Route CLI Harnesses via Built-in Subscription Gateway (127.0.0.1:20128)")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(.primary)
                    Text(LocalSubscriptionGatewayService.shared.isRunning ? "LIVE • 3-TIER POOL" : "3-TIER SMART PROXY")
                        .font(.system(size: 8.5, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background((LocalSubscriptionGatewayService.shared.isRunning ? Color.green : Color.primary).opacity(0.14))
                        .foregroundColor(LocalSubscriptionGatewayService.shared.isRunning ? .green : .primary)
                        .clipShape(Capsule())
                        .overlay(
                            Capsule().stroke((LocalSubscriptionGatewayService.shared.isRunning ? Color.green : Color.primary).opacity(0.3), lineWidth: 0.8)
                        )
                }
                Text("Embedded inside MicroCode (no external install needed) — injects OPENAI_BASE_URL & ANTHROPIC_BASE_URL=http://127.0.0.1:20128 into Claude Code, Codex, OpenCode, Goose, Cline & Aider for zero-downtime Subscription Pool rotation.")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            
            Spacer()
            
            Toggle("", isOn: Binding(
                get: { use9RouterForHarnesses },
                set: { newVal in
                    use9RouterForHarnesses = newVal
                    if newVal {
                        LocalSubscriptionGatewayService.shared.startIfNeeded()
                    }
                }
            ))
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(cardSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(use9RouterForHarnesses ? Color.primary.opacity(0.4) : cardBorder, lineWidth: use9RouterForHarnesses ? 1.5 : 1)
                )
        )
    }
    
    // MARK: - Helpers
    
    private struct AgentStatus {
        let label: String
        let color: Color
    }
    
    private func statusFor(_ type: AgentConnectionType) -> AgentStatus {
        func authAwareStatus(engineId: String, readyLabel: String = "Ready — one click", installHint: String = "Not installed") -> AgentStatus {
            if let engine = discovery.engines.first(where: { $0.id == engineId && $0.isInstalled }) {
                return engine.isAuthenticated
                    ? AgentStatus(label: readyLabel, color: .green)
                    : AgentStatus(label: "Installed, needs sign-in", color: .orange)
            }
            if let acpType = type.acpType, acpHost.detectedAgents[acpType] != nil {
                return AgentStatus(label: readyLabel, color: .green)
            }
            return AgentStatus(label: installHint, color: .secondary)
        }
        switch type {
        case .claudeCode:
            return authAwareStatus(engineId: "claude_code")
        case .agy:
            return authAwareStatus(engineId: "agy")
        case .openCode:
            return authAwareStatus(engineId: "opencode")
        case .codex:
            return authAwareStatus(engineId: "codex")
        case .geminiCLI:
            return authAwareStatus(engineId: "gemini_cli", installHint: "Not installed (`npm i -g @google/gemini-cli`)")
        case .nineRouter:
            if LocalLLMService.shared.detectedServers.contains(where: { $0.type == .nineRouter && $0.isOnline }) || ACPHostService.resolveExecutablePath("9router") != nil {
                return AgentStatus(label: "Ready on localhost:20128", color: .green)
            }
            return AgentStatus(label: "Install via `npm i -g 9router`", color: .secondary)
        case .cursorAgent:
            return authAwareStatus(engineId: "cursor")
        case .githubCopilot:
            return authAwareStatus(engineId: "copilot")
        case .goose:
            return authAwareStatus(engineId: "goose", readyLabel: "Ready — native ACP v1", installHint: "Not installed (`brew install block-goose-cli`)")
        case .cline:
            return authAwareStatus(engineId: "cline", installHint: "Not installed (`npm i -g cline`)")
        case .qwenCode:
            return authAwareStatus(engineId: "qwen", installHint: "Not installed (`npm i -g @qwen-code/qwen-code`)")
        case .aider:
            return authAwareStatus(engineId: "aider", installHint: "Not installed (`pipx install aider-chat`)")
        case .microcodeNative:
            return AgentStatus(label: "Ready — one click", color: .green)
        case .freeModel:
            return AgentStatus(label: "Free to run", color: .blue)
        }
    }
    
    private func isCurrentAgent(_ type: AgentConnectionType) -> Bool {
        if !appState.isCurrentAIConnected {
            return false
        }
        if type == .nineRouter {
            return appState.aiProvider == "9router"
        }
        if let acpType = type.acpType {
            return appState.aiProvider == acpType.engineId
        }
        if type == .microcodeNative {
            let acpIds = Set(ACPAgentType.allCases.map(\.engineId))
            return !acpIds.contains(appState.aiProvider) && appState.aiProvider != "9router"
        }
        return false
    }
    
    private func connectFreeModel() {
        if let openCode = discovery.engines.first(where: { $0.id == "opencode" && $0.isInstalled }) {
            let bestFree = ACPAgentSession.resolveOpenCodeModel(
                nil,
                discoveredModels: openCode.models.map(\.id),
                isAuthenticated: openCode.isAuthenticated
            )
            UserDefaults.standard.set("acp", forKey: "aiKeyMode")
            appState.aiProvider = "opencode"
            appState.aiModel = bestFree
            _ = acpHost.quickConnect(.openCode)
            showToast("Connected to Free \(bestFree) via OpenCode!")
        } else {
            appState.aiProvider = "deepseek"
            appState.aiModel = "deepseek-flash"
            showToast("Configured Free DeepSeek Flash model!")
        }
        appState.saveSettings()
    }
    
    private func showToast(_ msg: String) {
        withAnimation { toastMessage = msg }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            withAnimation { toastMessage = nil }
        }
    }
}

// MARK: - Agent Setup Wizard View (with Embedded Interactive Terminal)

public struct AgentSetupWizardView: View {
    let target: AgentConnectionType
    let onBack: () -> Void
    let onConnected: () -> Void
    
    @EnvironmentObject var appState: AppState
    @ObservedObject var acpHost = ACPHostService.shared
    @ObservedObject var discovery = LocalEcosystemDiscovery.shared
    @Environment(\.colorScheme) private var colorScheme
    
    private var modalBackground: Color {
        colorScheme == .dark ? Color.black : Color(nsColor: .windowBackgroundColor)
    }
    
    private var cardSurface: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.04 : 0.03)
    }
    
    private var cardBorder: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.12)
    }
    
    @State private var terminalLog: String = ""
    @State private var terminalInput: String = ""
    @State private var isRunningCommand: Bool = false
    @State private var currentProcess: Process? = nil
    @State private var currentStdin: Pipe? = nil
    
    @State private var selectedModel: String = "Agent default"
    @State private var selectedEffort: String = "Agent default"
    @State private var selectedPermission: ACPPermissionMode = .reviewEach
    @State private var copyFeedbackInstall: Bool = false
    @State private var copyFeedbackLogin: Bool = false
    @State private var copyFeedbackAdapter: Bool = false
    @State private var connectionError: String? = nil
    
    private var detectedPath: String? {
        if let type = target.acpType {
            return acpHost.detectedAgents[type]
        }
        return nil
    }
    
    private var isDetected: Bool {
        if let path = detectedPath, !path.isEmpty {
            return true
        }
        return false
    }
    
    public var body: some View {
        VStack(spacing: 0) {
            // Header Bar
            headerBar
            Divider()
            
            // Main Content Area
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Security & Subprocess Isolation Notice
                    securityNoticeBanner
                    
                    // Step 1: Toolchain Installation
                    if !target.installCommand.isEmpty {
                        installationSection
                    }
                    
                    // Step 2: Authentication
                    if !target.loginCommand.isEmpty {
                        authenticationSection
                    }

                    // How the agent will run: real ACP adapter or headless CLI fallback
                    if let acpType = target.acpType {
                        protocolSection(for: acpType)
                    }
                    
                    // Step 3: Diagnostics Console
                    diagnosticsConsoleSection
                    
                    // Step 4: Reasoning & Runtime Configuration
                    reasoningConfigurationSection
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 18)
            }
            
            // Connection Error Banner
            if let err = connectionError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                        .font(.system(size: 11))
                    Text(err)
                        .font(.system(size: 11))
                        .foregroundColor(.primary)
                    Spacer()
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
                .overlay(Rectangle().frame(height: 1).foregroundColor(Color.orange.opacity(0.2)), alignment: .top)
            }
            
            Divider()
            
            // Footer Navigation Bar
            footerBar
        }
        .onAppear {
            let user = NSUserName()
            let host = ProcessInfo.processInfo.hostName
            terminalLog = "\(user)@\(host) ~ %\n"
            acpHost.detectInstalledAgents()
            if let engineId = target.acpType?.engineId {
                Task { await discovery.refreshLiveModels(for: engineId) }
            }
        }
        .onDisappear {
            currentProcess?.terminate()
            currentProcess = nil
            currentStdin = nil
        }
    }
    
    // MARK: - Header Bar
    
    private var headerBar: some View {
        HStack(spacing: 14) {
            // Agent Branding Tile
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
                    .frame(width: 38, height: 38)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                    )
                
                AIProviderBrandIcon(provider: target.id, size: 24)
            }
            
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("Connect \(target.title)")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.primary)
                    
                    // Status Badge
                    if isDetected, let path = detectedPath {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color.primary)
                                .frame(width: 5, height: 5)
                            Text("INSTALLED (\(path))")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundColor(.primary)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.12))
                        .clipShape(Capsule())
                    } else {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color.secondary.opacity(0.4))
                                .frame(width: 5, height: 5)
                            Text("NOT DETECTED IN PATH")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Capsule())
                    }
                }
                
                Text(headerProtocolCaption)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundColor(.secondary)
                    .tracking(0.6)
            }
            
            Spacer()
            
            Button {
                onBack()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(Color.primary.opacity(0.7))
                    .frame(width: 24, height: 24)
                    .background(Color.primary.opacity(0.08))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Close Wizard")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(modalBackground)
    }
    
    private var headerProtocolCaption: String {
        guard let acpType = target.acpType else { return "LOCAL STDIO BRIDGE" }
        switch acpHost.transportSummary(for: acpType).usesACP {
        case .some(true): return "AGENT CLIENT PROTOCOL (ACP) • LOCAL STDIO BRIDGE"
        case .some(false): return "HEADLESS CLI • LOCAL STDIO BRIDGE"
        case .none: return "LOCAL STDIO BRIDGE"
        }
    }

    // MARK: - Agent Protocol (ACP adapter vs headless CLI)

    private func protocolSection(for acpType: ACPAgentType) -> some View {
        let summary = acpHost.transportSummary(for: acpType)
        return VStack(alignment: .leading, spacing: 6) {
            Text("AGENT PROTOCOL")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(.secondary)
                .tracking(0.6)

            HStack(spacing: 6) {
                Image(systemName: summary.usesACP == true ? "checkmark.seal" : "terminal")
                    .font(.system(size: 11))
                    .foregroundColor(summary.usesACP == true ? .primary : .secondary)
                Text(summary.label)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.primary)
                    .textSelection(.enabled)
            }

            if summary.usesACP == true {
                Text("Runs over the Agent Client Protocol: the model list, modes and permission prompts come from the agent itself.")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            } else if summary.usesACP == false {
                if let install = summary.installCommand {
                    Text("No ACP adapter found, so this agent runs as a headless CLI. To run it over ACP (live model list, modes, in-app permission prompts), install the adapter in Terminal, then reopen this sheet:")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Text(install)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.primary)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(cardSurface)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(cardBorder, lineWidth: 1)
                            )
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(install, forType: .string)
                            copyFeedbackAdapter = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copyFeedbackAdapter = false }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: copyFeedbackAdapter ? "checkmark" : "doc.on.doc")
                                    .font(.system(size: 10))
                                Text(copyFeedbackAdapter ? "Copied" : "Copy")
                                    .font(.system(size: 10.5))
                            }
                            .frame(width: 65, height: 26)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else {
                    Text("This agent has no ACP adapter; it runs as a headless CLI.")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
            } else {
                Text("Checking for an installed ACP adapter…")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
        }
    }

    // MARK: - Security Notice Banner
    
    private var securityNoticeBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.shield")
                .font(.system(size: 14))
                .foregroundColor(.secondary)
                .padding(.top, 1)
            
            VStack(alignment: .leading, spacing: 2) {
                Text("Subprocess Sandboxing & Privacy Assurance")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.primary)
                
                Text("Tasks execute strictly within your local shell via standard input/output (stdio NDJSON). MicroCode does not transmit, intercept, or store credentials; your subscription tokens remain entirely within your local CLI environment.")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .lineSpacing(2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardSurface)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(cardBorder, lineWidth: 1)
        )
    }
    
    // MARK: - Step 1: Toolchain Installation
    
    private var installationSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("1. CLI TOOLCHAIN INSTALLATION")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.secondary)
                    .tracking(0.6)
                
                Spacer()
                
                if isDetected {
                    Text("Verified")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.primary)
                }
            }
            
            commandRow(
                command: target.installCommand,
                isCopied: copyFeedbackInstall,
                onCopy: { copyToClipboard(target.installCommand, isInstall: true) },
                onRun: { runInTerminal(target.installCommand) }
            )
        }
    }
    
    // MARK: - Step 2: Authentication
    
    private var authenticationSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("2. LOCAL AUTHENTICATION")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(.secondary)
                .tracking(0.6)
            
            commandRow(
                command: target.loginCommand,
                isCopied: copyFeedbackLogin,
                onCopy: { copyToClipboard(target.loginCommand, isInstall: false) },
                onRun: { runInTerminal(target.loginCommand) }
            )
            
            Text("Launches the official CLI authentication flow in your local environment. MicroCode never observes or receives credentials.")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
        }
    }
    
    // MARK: - Step 3: Diagnostics Console
    
    private var diagnosticsConsoleSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("DIAGNOSTICS & VERIFICATION CONSOLE", systemImage: "terminal")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(.secondary)
                    .tracking(0.6)
                
                Spacer()
                
                if isRunningCommand {
                    ProgressView()
                        .scaleEffect(0.6)
                }
            }
            
            ScrollViewReader { proxy in
                ScrollView {
                    Text(terminalLog)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(colorScheme == .dark ? .white : Color(white: 0.1))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .id("terminalBottom")
                }
                .frame(height: 120)
                .background(colorScheme == .dark ? Color.black : Color(white: 0.95))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(cardBorder, lineWidth: 1)
                )
                .onChange(of: terminalLog) { _ in
                    proxy.scrollTo("terminalBottom", anchor: .bottom)
                }
            }
        }
    }
    
    // MARK: - Step 4: Reasoning & Runtime Configuration
    
    private var reasoningConfigurationSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("3. RUNTIME & CAPABILITY PROFILE")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(.secondary)
                .tracking(0.6)
            
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("AGENT AUTONOMY LEVEL")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.secondary)
                    
                    Picker("", selection: $selectedPermission) {
                        ForEach(ACPPermissionMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(selectedPermission.cliBehaviorSummary)
                        .font(.system(size: 9.5))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                
                if target.acpType?.supportsEffortFlag == true {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("REASONING EFFORT")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(.secondary)
                        
                        Picker("", selection: $selectedEffort) {
                            Text("Agent default").tag("Agent default")
                            Text("Max (Deepest thinking budget)").tag("Max")
                            Text("High (Real-time thinking stream)").tag("High")
                            Text("Medium").tag("Medium")
                            Text("Low").tag("Low")
                        }
                        .pickerStyle(.menu)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            
            HStack(spacing: 5) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 9.5))
                    .foregroundColor(.primary)
                Text(target.acpType?.supportsEffortFlag == true
                     ? "High reasoning enables real-time token streaming of internal thoughts and step deliberation."
                     : "Reasoning effort tier is automatically controlled by the selected model variant.")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
            .padding(.top, 2)
        }
        .padding(14)
        .background(cardSurface)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(cardBorder, lineWidth: 1)
        )
    }
    
    // MARK: - Footer Navigation Bar
    
    private var footerBar: some View {
        HStack {
            Button {
                onBack()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 9, weight: .semibold))
                    Text("Back to Agents")
                }
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            
            Spacer()
            
            Button {
                onBack()
            } label: {
                Text("Cancel")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.primary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.primary.opacity(0.18), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            
            Button {
                connectAgent()
            } label: {
                Text("Connect \(target.title)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(colorScheme == .dark ? .black : .white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5)
                    .background(Color.primary)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(modalBackground)
    }
    
    // MARK: - Subviews & Actions
    
    private func commandRow(command: String, isCopied: Bool, onCopy: @escaping () -> Void, onRun: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Text("$")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(.secondary)
                
                Text(command)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardSurface)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(cardBorder, lineWidth: 1)
            )
            
            Button {
                onCopy()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10))
                    Text(isCopied ? "Copied" : "Copy")
                        .font(.system(size: 10.5))
                }
                .frame(width: 65, height: 26)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            
            Button {
                onRun()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "play.fill")
                        .font(.system(size: 8))
                    Text("Run")
                        .font(.system(size: 10.5))
                }
                .frame(width: 55, height: 26)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
    }
    
    private func copyToClipboard(_ text: String, isInstall: Bool) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        if isInstall {
            copyFeedbackInstall = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copyFeedbackInstall = false }
        } else {
            copyFeedbackLogin = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copyFeedbackLogin = false }
        }
    }
    
    private func runInTerminal(_ cmd: String) {
        guard !isRunningCommand else { return }
        isRunningCommand = true
        terminalLog += "\n$ \(cmd)\n"
        
        let proc = Process()
        let pipe = Pipe()
        let stdin = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = ["-c", cmd]
        proc.standardOutput = pipe
        proc.standardError = pipe
        proc.standardInput = stdin
        
        var env = ProcessInfo.processInfo.environment
        ACPToolEnvironment.stripInheritedSandboxVars(from: &env)
        env["PATH"] = ACPToolEnvironment.augmentedPATH(existing: env["PATH"] ?? "/usr/bin:/bin")
        proc.environment = env
        
        currentProcess = proc
        currentStdin = stdin
        
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return } // EOF: stop, or the handler spins at 100% CPU
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async {
                self.terminalLog += text
            }
        }
        
        proc.terminationHandler = { p in
            DispatchQueue.main.async {
                self.isRunningCommand = false
                self.terminalLog += "\n[Process exited with code \(p.terminationStatus)]\n"
                self.currentProcess = nil
                self.currentStdin = nil
                self.acpHost.detectInstalledAgents()
                // A just-installed adapter / CLI must be picked up now, not after the probe cache expires.
                self.acpHost.refreshAdapterResolutions(force: true)
                if p.terminationStatus == 0 {
                    let targetKind = self.target
                    Task {
                        if targetKind == .claudeCode {
                            AIClient.invalidateClaudeSubscriptionCache()
                        }
                        await SubscriptionAuthManager.shared.detectLocalCLISessions()
                        if targetKind == .claudeCode {
                            await SubscriptionAuthManager.shared.fetchLiveModels(for: .claude)
                        } else if targetKind == .codex {
                            await SubscriptionAuthManager.shared.fetchLiveModels(for: .chatgpt)
                        } else if targetKind == .geminiCLI || targetKind == .agy {
                            await SubscriptionAuthManager.shared.fetchLiveModels(for: .gemini)
                        } else if targetKind == .githubCopilot {
                            await SubscriptionAuthManager.shared.fetchLiveModels(for: .copilot)
                        }
                        await LocalEcosystemDiscovery.shared.refresh(force: true)
                    }
                }
            }
        }
        
        do {
            try proc.run()
        } catch {
            isRunningCommand = false
            terminalLog += "Failed to start process: \(error.localizedDescription)\n"
        }
    }
    
    private func sendInputToRunningProcess(_ text: String) {
        guard let stdin = currentStdin, let data = text.data(using: .utf8) else { return }
        try? stdin.fileHandleForWriting.write(contentsOf: data)
        terminalLog += text
    }
    
    private func availableModelsForTarget() -> [String] {
        if target == .nineRouter {
            return AIModelCatalog.shared.provider("9router")?.models.map(\.id) ?? []
        }
        if let acpType = target.acpType {
            return discovery.models(for: acpType.engineId).map(\.id)
        }
        return []
    }
    
    private func connectAgent() {
        connectionError = nil
        let effortParam: String? = (selectedEffort == "Agent default") ? nil : selectedEffort
        
        if target == .nineRouter {
            acpHost.activeAgentId = nil
            UserDefaults.standard.set("direct", forKey: "aiKeyMode")
            appState.aiProvider = "9router"
            let targetModel = selectedModel == "Agent default"
                ? (AIModelCatalog.shared.provider("9router")?.models.first?.id ?? "claude-sonnet-4-6")
                : selectedModel
            appState.aiModel = targetModel
            appState.saveSettings()
            Task { await AIModelCatalog.shared.fetchLiveModelsForProvider("9router") }
            onConnected()
            return
        }
        
        if let acpType = target.acpType {
            if let connectedConfig = acpHost.quickConnect(acpType, effort: effortParam) {
                acpHost.setPermissionMode(selectedPermission, for: connectedConfig.id)
                let prevMode = UserDefaults.standard.string(forKey: "aiKeyMode") ?? ""
                if !prevMode.isEmpty && prevMode != "acp" {
                    UserDefaults.standard.set(prevMode, forKey: "lastNativeKeyMode")
                }
                UserDefaults.standard.set("acp", forKey: "aiKeyMode")
                let engId = acpType.engineId
                appState.aiProvider = engId
                let targetModel = selectedModel == "Agent default"
                    ? (discovery.models(for: engId).first?.id ?? "")
                    : selectedModel
                appState.aiModel = targetModel
                if let effRaw = effortParam?.lowercased(), let mappedEffort = AIReasoningEffort(rawValue: effRaw) {
                    appState.aiReasoningEffort = mappedEffort
                }
                appState.saveSettings()
                Task {
                    if acpType == .claudeCode {
                        AIClient.invalidateClaudeSubscriptionCache()
                    }
                    await SubscriptionAuthManager.shared.detectLocalCLISessions()
                    switch acpType {
                    case .claudeCode:
                        await SubscriptionAuthManager.shared.fetchLiveModels(for: .claude)
                    case .codexEngine:
                        await SubscriptionAuthManager.shared.fetchLiveModels(for: .chatgpt)
                    case .geminiCLI, .agy:
                        await SubscriptionAuthManager.shared.fetchLiveModels(for: .gemini)
                    case .githubCopilot:
                        await SubscriptionAuthManager.shared.fetchLiveModels(for: .copilot)
                    default:
                        break
                    }
                    await LocalEcosystemDiscovery.shared.refreshLiveModels(for: engId, force: true)
                }
                onConnected()
            } else {
                connectionError = "Could not find '\(acpType.defaultCommand)' executable. Please run the installation command above."
            }
            return
        }
        
        switch target {
        case .microcodeNative:
            acpHost.activeAgentId = nil
            if SubscriptionAuthManager.shared.isConnected(.gemini) {
                UserDefaults.standard.set("subscription", forKey: "aiKeyMode")
                UserDefaults.standard.set("subscription", forKey: "lastNativeKeyMode")
                SubscriptionAuthManager.shared.activeProvider = .gemini
                UserDefaults.standard.set(SubscriptionProviderType.gemini.rawValue, forKey: "subscriptionActiveProvider")
                appState.aiProvider = SubscriptionProviderType.gemini.aiProviderID
                appState.aiModel = SubscriptionProviderType.gemini.modelInfos.first?.modelID ?? SubscriptionProviderType.gemini.defaultModel
            } else if !AIModelCatalog.resolveKey("gemini").isEmpty {
                UserDefaults.standard.set("direct", forKey: "aiKeyMode")
                UserDefaults.standard.set("direct", forKey: "lastNativeKeyMode")
                appState.aiProvider = "gemini"
                appState.aiModel = AIModelCatalog.shared.provider("gemini")?.models.first?.id ?? StreamableAIProvider.gemini.defaultModel
            } else {
                UserDefaults.standard.set("cloud", forKey: "aiKeyMode")
                UserDefaults.standard.set("cloud", forKey: "lastNativeKeyMode")
                appState.aiProvider = "gemini"
                appState.aiModel = AIModelCatalog.shared.provider("gemini")?.models.first?.id ?? StreamableAIProvider.gemini.defaultModel
            }
            appState.saveSettings()
            onConnected()
            
        case .freeModel:
            if let openCode = discovery.engines.first(where: { $0.id == "opencode" && $0.isInstalled }) {
                _ = acpHost.quickConnect(.openCode, effort: effortParam)
                let prevMode = UserDefaults.standard.string(forKey: "aiKeyMode") ?? ""
                if !prevMode.isEmpty && prevMode != "acp" {
                    UserDefaults.standard.set(prevMode, forKey: "lastNativeKeyMode")
                }
                UserDefaults.standard.set("acp", forKey: "aiKeyMode")
                appState.aiProvider = "opencode"
                appState.aiModel = ACPAgentSession.resolveOpenCodeModel(
                    nil,
                    discoveredModels: openCode.models.map(\.id),
                    isAuthenticated: openCode.isAuthenticated
                )
            } else {
                appState.aiProvider = "deepseek"
                appState.aiModel = "deepseek-chat"
            }
            appState.saveSettings()
            onConnected()
            
        default:
            connectionError = "This agent is not currently installed."
        }
    }
}
