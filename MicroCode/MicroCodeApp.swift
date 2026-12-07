//
//  MicroCodeApp.swift
//  MicroCode
//
//  Created by Tirawat Nantamas
//  Copyright © 2024 Dotmini Company Limited. All rights reserved.
//
//  Performance Optimized Entry Point
//

import SwiftUI
import AppKit
import UserNotifications

enum AppEdition {
    static let isStandaloneAI: Bool = {
        if Bundle.main.bundleIdentifier == "com.dotmini.microcode.ai" {
            return true
        }
        if (Bundle.main.object(forInfoDictionaryKey: "MicroCodeStandaloneAI") as? Bool) == true {
            return true
        }
        let bundleName = Bundle.main.bundleURL.deletingPathExtension().lastPathComponent
        if bundleName == "MicroCode AI" || bundleName == "MicroCodeAI" {
            return true
        }
        if ProcessInfo.processInfo.environment["MICROCODE_STANDALONE_AI"] == "1" {
            return true
        }
        if CommandLine.arguments.contains("--standalone-ai") {
            return true
        }
        return false
    }()

    static var displayName: String {
        isStandaloneAI ? "MicroCode AI" : "MicroCode"
    }
}

@main
enum MicroCodeEntryPoint {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--pns-daemon") {
            PNSDaemonRunner.runHeadlessDaemon(arguments: args)
        }
        MicroCodeApp.main()
    }
}

struct MicroCodeApp: App {
    // Core delegates
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    
    // Core state - Initialized lazily where possible inside AppState
    @StateObject private var appState = AppState()

    static func parseCLILaunchURLs() -> [URL] {
        let args = Array(CommandLine.arguments.dropFirst())
        guard !args.contains("--acp-server") && !args.contains("--pns-daemon") else { return [] }
        var launchURLs: [URL] = []
        var skipNext = false
        for arg in args {
            if skipNext { skipNext = false; continue }
            if arg == "-NSDocumentRevisionsDebugMode" || arg == "-ApplePersistenceIgnoreState" {
                skipNext = true
                continue
            }
            guard !arg.hasPrefix("-") else { continue }
            let expanded = (arg as NSString).expandingTildeInPath
            if FileManager.default.fileExists(atPath: expanded) {
                launchURLs.append(URL(fileURLWithPath: expanded))
            }
        }
        return launchURLs
    }

    init() {
        // ACP stdio server: claim stdout for JSON-RPC frames before anything else can print to it.
        if CommandLine.arguments.contains("--acp-server") {
            ACPServerService.claimStdoutForProtocol()
        }
        // Install crash/error capture as early as possible so Swift traps,
        // signals and exceptions during startup are recorded too.
        CrashReporter.shared.install()
        CrashReporter.shared.breadcrumb("MicroCodeApp.init")

        // Diagnostics: `MICROCODE_SKILLS_DUMP_OUT=/path/report.json` writes what the skill loader found in this bundle, then exits.
        if let dumpOut = ProcessInfo.processInfo.environment["MICROCODE_SKILLS_DUMP_OUT"], !dumpOut.isEmpty {
            Task { @MainActor in
                let store = AgentSkillsStore.shared
                let probes: [String: String] = [
                    "ui_th": "ออกแบบหน้าเว็บ landing page ให้สวย",
                    "swift": "fix the SwiftUI sidebar layout in macOS",
                    "thai_text": "ช่วยเขียนข้อความบนปุ่มและฟอร์มภาษาไทย",
                    "security": "review how we store the oauth token",
                    "unrelated_th": "ช่วยดู bug ว่าทำไมแอปค้าง"
                ]
                var routed: [String: [String]] = [:]
                for (k, q) in probes {
                    routed[k] = store.rankSkills(forPrompt: q).filter { !AgentSkillsStore.coreSkillIds.contains($0.skill.id) }.prefix(3).map { "\($0.skill.id):\($0.score)" }
                }
                let report: [String: Any] = [
                    "builtinRoot": AgentSkillsStore.builtinRootPath ?? "MISSING",
                    "builtin": store.skills.filter { $0.isBuiltin }.map { ["id": $0.id, "enabled": $0.isEnabled, "provider": $0.provider, "descChars": $0.description.count] as [String: Any] },
                    "coreSnippetChars": store.coreProtocolSnippet().count,
                    "coreSnippetHead": String(store.coreProtocolSnippet().prefix(160)),
                    "routing": routed,
                    "promptSnippetHasCore": store.activeSkillsPromptSnippet(forPrompt: "hello").contains("MICROCODE CORE HARNESS")
                ]
                if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                    try? data.write(to: URL(fileURLWithPath: dumpOut), options: .atomic)
                }
                exit(0)
            }
        }

        // Diagnostics: `MICROCODE_CLOUD_PROBE_OUT=/path/report.json` checks the Dotmini Cloud purchase chain with the signed-in session (no payment made), then exits.
        if let cloudOut = ProcessInfo.processInfo.environment["MICROCODE_CLOUD_PROBE_OUT"], !cloudOut.isEmpty {
            Task { @MainActor in
                await DotminiCloudProbe.runAndWrite(to: cloudOut)
                exit(0)
            }
        }

        // Diagnostics: `MICROCODE_SUB_PROBE_OUT=/path/report.json` runs a live Web Subscription health
        // check with the app's own credentials (redacted report only), then exits.
        if let probeOut = ProcessInfo.processInfo.environment["MICROCODE_SUB_PROBE_OUT"], !probeOut.isEmpty {
            Task { @MainActor in
                _ = SubscriptionAuthManager.shared
                await SubscriptionAuthManager.shared.detectLocalCLISessions()
                await SubscriptionHealthProbe.shared.runAllAndWrite(to: probeOut)
                exit(0)
            }
        }
        
        // Replay eval of the real agent loop: `MICROCODE_AGENT_EVAL_CASES` + `MICROCODE_AGENT_EVAL_OUT` (Scripts/eval/run-agent-eval.sh).
        AgentEvalRunner.runIfRequested()

        // Launch ACP 1.0 JSON-RPC stdio server when invoked with `--acp-server`
        let args = CommandLine.arguments
        if args.contains("--acp-server") {
            let wsIdx = args.firstIndex(of: "--workspace")
            let workspacePath: String
            if let idx = wsIdx, idx + 1 < args.count {
                workspacePath = args[idx + 1]
            } else {
                workspacePath = FileManager.default.currentDirectoryPath
            }
            Task { @MainActor in
                ACPServerService.shared.startServing(workspacePath: workspacePath)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appState)
                .ignoresSafeArea(.all, edges: .top)
                .frame(minWidth: 1200, minHeight: 800)
                .preferredColorScheme(appState.appTheme.colorScheme)
                .onAppear {
                    // Critical: Perform window setup on main thread
                    setupWindow()
                    
                    // Activate Idle State Compactor for <= 50MB RAM management
                    IdleStateCompactor.shared.startMonitoring()
                    
                    // Defer heavy non-critical setup to background
                    Task.detached(priority: .background) {
                        await performBackgroundStartup()
                    }
                    
                    // Handle any files/folders passed via CLI or open -a MicroCode
                    for url in appDelegate.consumePendingOpenURLs() {
                        handleIncomingDeepLink(url)
                    }
                    if !appState.hasBootstrappedCLITargets {
                        let launchURLs = Self.parseCLILaunchURLs()
                        if !launchURLs.isEmpty {
                            appState.hasBootstrappedCLITargets = true
                            openLocalLaunchTargets(launchURLs)
                        }
                    }
                }
                .onOpenURL { url in
                    handleIncomingDeepLink(url)
                }
                .onReceive(NotificationCenter.default.publisher(for: Notification.Name("MicroCodeOAuthCallback"))) { notification in
                    if let url = notification.object as? URL {
                        handleIncomingDeepLink(url)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("MicroCodeOpenOmniAISnippet"))) { notif in
                    if let info = notif.userInfo,
                       let code = info["code"] as? String {
                        let lang = info["language"] as? String ?? "swift"
                        let shouldRun = info["shouldRun"] as? Bool ?? true
                        appState.openSnippetFromOmniAI(code: code, language: lang, shouldRun: shouldRun)
                    }
                }
                .onChange(of: appState.appTheme) { _ in
                    setupWindow()
                }
                .handlesExternalEvents(preferring: Set(arrayLiteral: "*"), allowing: Set(arrayLiteral: "*"))
        }
        .handlesExternalEvents(matching: Set(arrayLiteral: "*"))
        .windowStyle(.hiddenTitleBar)
        .commands {
            // ... (Menu commands remain same, omitted for brevity in optimization view)
            AppCommands(appState: appState)
        }

    }

    private static var configuredWindowNumbers = Set<Int>()

    static func isPrimaryWorkspaceWindow(_ win: NSWindow) -> Bool {
        guard !(win is NSPanel),
              !win.isSheet,
              win.sheetParent == nil,
              win.styleMask.contains(.titled),
              win.styleMask.contains(.closable),
              !win.className.contains("Sheet"),
              !win.className.contains("Popover"),
              win.className != "NSStatusBarWindow" else {
            return false
        }
        return true
    }

    private func setupWindow() {
        let allowsWindowVibrancy = appState.appTheme.isGlass || appState.appTheme.usesDarkGlassSidebar
        let targetAppearance = NSAppearance(named: appState.appTheme.colorScheme == .light ? .aqua : .darkAqua)
        let candidateWindows = NSApplication.shared.windows.filter { win in
            Self.isPrimaryWorkspaceWindow(win)
        }
        for window in candidateWindows {
            let isFirstConfiguration = Self.configuredWindowNumbers.insert(window.windowNumber).inserted
            window.toolbar = nil
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert([.resizable, .fullSizeContentView])
            window.minSize = NSSize(width: 720, height: 480)
            // Keep false so splitters, canvases, and drag gestures resize panels instead of dragging the window
            window.isMovableByWindowBackground = false
            window.acceptsMouseMovedEvents = true
            window.appearance = targetAppearance

            // Dynamic behind-window vibrancy support for Glass & Smoked Black Glass Sidebar:
            // Keep `isOpaque = false` for `usesDarkGlassSidebar` so `NSVisualEffectView(.behindWindow)` samples the backdrop,
            // while setting `window.backgroundColor` to solid `workspaceBackground` (instead of `.clear`) so subpixel seams never flash white!
            window.backgroundColor = appState.appTheme.isGlass ? .clear : appState.appTheme.workspaceBackground
            window.isOpaque = !allowsWindowVibrancy
            window.hasShadow = true
            WindowTrafficLightsController.shared.register(window: window)
            if isFirstConfiguration {
                if Self.configuredWindowNumbers.count == 1 {
                    window.center()
                }
                if window.attachedSheet == nil {
                    window.makeKeyAndOrderFront(nil)
                }
            }
        }
    }
    
    private func performBackgroundStartup() async {
        // Stagger background warmup to allow cold-launch first frame to stay under 50MB RAM
        Task.detached(priority: .background) {
            WorkspaceStoragePaths.hardenAndConsolidateMicrocodeStorage()
            try? await Task.sleep(nanoseconds: 2_000_000_000) // 2s deferral

            let isAgentActive = await MainActor.run {
                AppState.shared?.editorMode == .aiAgent
            }
            if isAgentActive {
                _ = AuthService.shared
                _ = LocalEcosystemDiscovery.shared
                await AIModelCatalog.shared.refreshIfNeeded(force: false)
            }
            await MainActor.run {
                // Start Local MCP & HTTP Daemon Bridge for Omni AI + Built-in Subscription Gateway (:20128)
                MCPServer.shared.startLocalHttpBridge(port: 18888)
                LocalSubscriptionGatewayService.shared.startIfNeeded()
                TelemetryService.shared.start()
                // Opt-in (`defaults write com.dotmini.microcode microcode.perfTelemetry -bool YES`): reports stores that publish
                // faster than a 60 Hz view tree can show, i.e. the SwiftUI invalidation fan-out of large ObservableObjects.
                if let appState = AppState.shared {
                    PerfPublishRateMonitor.shared.watch("AppState", publisher: appState.objectWillChange)
                }
            }
        }
        
        // A license must be issued and signed by Dotmini's entitlement service.
        // Never manufacture mc_live_* values locally: they look valid in the UI
        // but fail at the gateway and leave the user in a false signed-in state.
        let defaults = UserDefaults.standard
        // v2 account migration: values in these UserDefaults keys used to be
        // Firebase ID tokens. A Supabase session lives in Keychain, so clear
        // the old credentials once instead of sending them to the new gateway.
        if !defaults.bool(forKey: "supabaseSessionMigrationV1Complete") {
            ["cloudGPUAuthToken", "cloudGPURefreshToken", "microRentToken", "dotminiLicenseKey"].forEach {
                defaults.removeObject(forKey: $0)
            }
            defaults.set(true, forKey: "supabaseSessionMigrationV1Complete")
        }
        let currentLicense = defaults.string(forKey: "dotminiLicenseKey") ?? ""
        if currentLicense.hasPrefix("mc_live_auto_") ||
            currentLicense.hasPrefix("mc_live_free_") ||
            currentLicense.hasPrefix("mc_live_pro_") ||
            currentLicense == "mc_live_admin_tirawatnantamas" {
            defaults.removeObject(forKey: "dotminiLicenseKey")
            print("Removed a legacy locally-generated license label")
        }
        
        // Log startup
        ReportLogManager.shared.log("App Started & Omni AI Local Bridge Initialized on Port 18888", type: .info)
        
        // Log startup performance
        await PerformanceManager.shared.runOnECore {
            print("🚀 App Startup: Background services and Omni AI Bridge warmed up")
        }
    }
    
    // MARK: - Omni AI & Deep Link Integration
    
    private func handleIncomingDeepLink(_ url: URL) {
        NSApp.activate(ignoringOtherApps: true)

        if url.isFileURL {
            openLocalFileOrFolder(url)
            return
        }

        if url.scheme?.lowercased() == "microcode-file" {
            Task { @MainActor in
                _ = MarkdownAttrCache.handleOpenURL(url, appState: appState)
            }
            return
        }

        // Supabase OAuth uses the app URL scheme. Its browser callback carries
        // real access/refresh tokens; do not treat it as a human license key.
        if url.scheme?.lowercased() == "microcode", url.host?.lowercased() == "auth" {
            Task { @MainActor in
                guard await SupabaseAuthService.shared.handleCallback(url) else { return }
                let session = SupabaseAuthService.shared.session
                appState.syncGoogleOrDotminiAccount(
                    email: session?.email ?? "",
                    token: session?.accessToken ?? "",
                    displayName: session?.email.components(separatedBy: "@").first ?? "User"
                )
                TelemetryService.shared.record(name: "account_signed_in")
                TelemetryService.shared.flush()
                NotificationCenter.default.post(name: NSNotification.Name("MicroCodeAccountLoggedIn"), object: nil)
            }
            return
        }
        
        // Google Colab Cloud GPU Deep Link (e.g. microcode://colab?endpoint=https://...&token=mc_...)
        if (url.scheme?.lowercased() == "microcode" || url.scheme?.lowercased() == "codetuner"),
           (url.host?.lowercased() == "colab" || url.host?.lowercased() == "colab-connect" || url.host?.lowercased() == "colab_connect") {
            if let components = URLComponents(url: url, resolvingAgainstBaseURL: true) {
                let queryItems = components.queryItems ?? []
                let endpoint = queryItems.first(where: { $0.name.lowercased() == "endpoint" || $0.name.lowercased() == "url" })?.value ?? ""
                let token = queryItems.first(where: { $0.name.lowercased() == "token" })?.value ?? ""
                Task { @MainActor in
                    await GoogleColabService.shared.connectToColab(endpoint: endpoint, token: token)
                    AppState.shared?.currentComputeTarget = .googleColab
                }
            }
            return
        }

        // Team Collaboration Deep Link (e.g. microcode://collab?token=192.168.1.50:8472%23ABCD12 or ?action=host&mode=lan)
        if (url.scheme?.lowercased() == "microcode" || url.scheme?.lowercased() == "codetuner"),
           (url.host?.lowercased() == "collab" || url.host?.lowercased() == "team-collab") {
            let components = URLComponents(url: url, resolvingAgainstBaseURL: true)
            let queryItems = components?.queryItems ?? []
            let action = queryItems.first(where: { $0.name.lowercased() == "action" })?.value?.lowercased() ?? ""
            let mode = queryItems.first(where: { $0.name.lowercased() == "mode" })?.value?.lowercased() ?? ""
            let token = queryItems.first(where: {
                let n = $0.name.lowercased()
                return n == "token" || n == "code" || n == "url"
            })?.value ?? ""
            Task { @MainActor in
                let collab = CollaborationService.shared
                // Any web page can open a microcode:// URL, so sharing or joining always needs a click in the app.
                if action == "host" {
                    let online = mode == "tunnel" || mode == "online"
                    let wsName = AppState.shared?.workspaceFolder?.lastPathComponent ?? "Workspace"
                    guard CollabDeepLinkConfirmation.ask(
                        title: "Share “\(wsName)” for live collaboration?",
                        detail: online
                            ? "A link opened MicroCode asking to share this workspace over the internet. Anyone with the invite link and room code can read and edit its files."
                            : "A link opened MicroCode asking to share this workspace on your local network. Anyone on the network with the room code can read and edit its files.",
                        confirm: "Share Workspace"
                    ) else { return }
                    collab.setTransportMode(online ? .online : .lan)
                    _ = try? await collab.createSession(projectId: wsName)
                    AppState.shared?.showingCollaborationView = true
                } else if action == "leave" || action == "stop" {
                    await collab.leaveSession()
                } else if !token.isEmpty {
                    let target = CollabDeepLinkConfirmation.describe(token: token)
                    if let current = collab.currentSession, target.code.isEmpty == false,
                       current.shareCode.uppercased() == target.code {
                        AppState.shared?.showingCollaborationView = true
                        return
                    }
                    let leaving = collab.currentSession != nil
                        ? "\n\nYou will leave your current session first."
                        : ""
                    guard CollabDeepLinkConfirmation.ask(
                        title: "Join live session \(target.code.isEmpty ? "" : target.code)?",
                        detail: "Host: \(target.host)\nMicroCode will open the shared workspace and sync your edits with everyone in the session in real time.\(leaving)",
                        confirm: "Join Session"
                    ) else { return }
                    if collab.currentSession != nil { await collab.leaveSession() }
                    AppState.shared?.showingCollaborationView = true
                    do {
                        _ = try await collab.joinSession(shareCode: token, mountWorkspace: true)
                    } catch {
                        ReportLogManager.shared.log("Collaboration deep link join failed: \(error.localizedDescription)", type: .error)
                    }
                } else {
                    AppState.shared?.showingCollaborationView = true
                }
            }
            return
        }

        // 1-Click Dotmini Platform Connect Deep Link (e.g. microcode://platform-connect?code=otc_...)
        if (url.scheme?.lowercased() == "microcode" || url.scheme?.lowercased() == "codetuner"),
           ["platform-connect", "platform_connect", "platform"].contains(url.host?.lowercased() ?? "") {
            let components = URLComponents(url: url, resolvingAgainstBaseURL: true)
            let code = components?.queryItems?.first(where: { $0.name.lowercased() == "code" })?.value ?? ""
            Task { @MainActor in
                appState.settingsSelectedTab = 6
                appState.showingSettingsDialog = true
                if !code.isEmpty {
                    let ok = await DotminiPlatformKeyService.shared.redeemConnectCode(code)
                    if ok {
                        await SupabaseAuthService.shared.refreshEntitlement()
                        await AIModelCatalog.shared.refreshIfNeeded(force: true)
                    }
                }
            }
            return
        }

        // 1-Click Enterprise Team Setup Deep Link (e.g. microcode://enterprise?config=<base64url>)
        if (url.scheme?.lowercased() == "microcode" || url.scheme?.lowercased() == "codetuner"),
           (url.host?.lowercased() == "enterprise" || url.host?.lowercased() == "enterprise-connect") {
            Task { @MainActor in
                if EnterpriseAIAuthService.shared.applySmartPaste(url.absoluteString) != nil {
                    appState.settingsSelectedTab = 2
                    appState.showingSettingsDialog = true
                }
            }
            return
        }

        // Worldwide & LAN QR Local LLM Pairing Deep Link (e.g. microcode://llm-connect?endpoint=https://...&token=sk-mc-...&name=MacStudio)
        if (url.scheme?.lowercased() == "microcode" || url.scheme?.lowercased() == "codetuner"),
           ["llm-connect", "llm_connect", "local-llm", "localllm"].contains(url.host?.lowercased() ?? "") {
            Task { @MainActor in
                let ok = await LocalLLMService.shared.connectOrPairEndpoint(url.absoluteString)
                if ok {
                    let chosenModel = LocalLLMService.shared.activeModel
                    appState.aiProvider = "local"
                    appState.aiModel = chosenModel
                    let defaults = UserDefaults.standard
                    defaults.set("local", forKey: "aiKeyMode")
                    defaults.set("local", forKey: "aiProvider")
                    defaults.set(chosenModel, forKey: "aiModel")
                    ReportLogManager.shared.log("Paired remote Local LLM via QR deep link (\(LocalLLMService.shared.activeEndpoint))", type: .info)
                }
            }
            return
        }
        
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return }
        let host = components.host ?? url.path
        let queryItems = components.queryItems ?? []
        
        func queryValue(for key: String) -> String? {
            return queryItems.first(where: { $0.name.lowercased() == key.lowercased() })?.value
        }
        
        // Account identity is accepted only through the correlated Supabase
        // authorization-code callback above. Legacy snippet links cannot sign in.

        // Universal Preview Dock Deep Link
        if host == "preview" || host == "preview_dock" || host == "preview-dock" {
            if let path = queryValue(for: "path"), !path.isEmpty {
                let fileURL = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
                Task { @MainActor in
                    PreviewDockService.shared.openFile(url: fileURL, makeActive: true)
                }
            } else if let tab = queryValue(for: "tab"), !tab.isEmpty {
                Task { @MainActor in
                    appState.showPreviewInspector(tab: tab)
                }
            } else {
                Task { @MainActor in
                    appState.showPreviewInspector()
                }
            }
            return
        }
        
        // Universal Agent & Ecosystem Settings Deep Link
        if host == "ecosystem" || host == "agent-settings" || host == "agent-config" || host == "rules" || host == "mcp" {
            let tab = queryValue(for: "tab") ?? (host == "rules" ? "rules" : (host == "mcp" ? "mcp" : "agents"))
            NotificationCenter.default.post(name: NSNotification.Name("MicroCode.OpenAgentEcosystem"), object: tab)
            return
        }
        
        // Extension Studio Deep Link
        if host == "extensions" || host == "extension-studio" {
            Task { @MainActor in
                appState.openExtensionStudio()
            }
            return
        }
        
        // Code Execution / Open
        if host == "open" || host == "run" || host == "playground" || host.contains("snippet") {
            if let path = queryValue(for: "path"), !path.isEmpty {
                let expanded = (path as NSString).expandingTildeInPath
                openLocalFileOrFolder(URL(fileURLWithPath: expanded))
                return
            }
            var rawCode = queryValue(for: "code") ?? ""
            if let b64 = queryValue(for: "base64"), let data = Data(base64Encoded: b64), let decoded = String(data: data, encoding: .utf8) {
                rawCode = decoded
            }
            
            let language = queryValue(for: "lang") ?? queryValue(for: "language") ?? "swift"
            let action = queryValue(for: "action") ?? (host == "run" ? "run" : "open")
            let shouldRun = (action == "run" || action == "open_and_run" || host == "run")
            
            if !rawCode.isEmpty {
                appState.openSnippetFromOmniAI(code: rawCode, language: language, shouldRun: shouldRun)
            }
        }
    }

    private func openLocalFileOrFolder(_ url: URL) {
        openLocalLaunchTargets([url])
    }

    private func openLocalLaunchTargets(_ urls: [URL]) {
        appState.openLaunchTargetsParallel(urls)
    }
}

// MARK: - App Delegate

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var signalSources: [DispatchSourceSignal] = []
    private var windowObserver: NSObjectProtocol?
    private weak var mainWorkspaceWindow: NSWindow?
    private var pendingOpenURLs: [URL] = []
    private var hasConsumedInitialOpenURLs = false

    func consumePendingOpenURLs() -> [URL] {
        hasConsumedInitialOpenURLs = true
        let urls = pendingOpenURLs
        pendingOpenURLs.removeAll()
        return urls
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if !hasConsumedInitialOpenURLs {
                pendingOpenURLs.append(url)
            }
            NotificationCenter.default.post(name: Notification.Name("MicroCodeOAuthCallback"), object: url)
        }
    }

    var isAnyAITaskRunning: Bool {
        AgentService.shared.isLoading ||
        AgentService.shared.isProcessingQueue ||
        AIClient.shared.isStreaming ||
        ACPHostService.shared.isAnySessionRunning
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Optimization: Don't block main thread with heavy inits here
        CrashReporter.shared.install() // idempotent backstop
        CrashReporter.shared.breadcrumb("applicationDidFinishLaunching")

        // Configure appearance and bring window to front
        NSApp.setActivationPolicy(.regular)
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.activate(ignoringOtherApps: true)

        // Defer user notification permission XPC until after cold-launch window is settled
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        }

        // Keep the Arc toolchain on the newest commit of the Arc source repo (first check ~20 s after launch, then hourly).
        ArcToolchainUpdater.shared.start()

        // Attach window delegate to primary workspace windows so closing the window (Cmd+W / red close button)
        // hides the window instead of destroying the view hierarchy or killing in-flight AI work.
        attachWindowDelegates()
        windowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeMainNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self = self, let win = note.object as? NSWindow else { return }
            self.configureManagedWindow(win)
        }

        // applicationWillTerminate is NOT called on SIGTERM/SIGINT (e.g. a
        // `kill`, IDE stop, logout). Trap them so we still reap the backend
        // instead of leaving a re-parented CPU-spinning orphan.
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN) // disable default termination; let the source run
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler {
                ReportLogManager.shared.log("Signal \(sig) — flushing AI checkpoints and stopping backend", type: .info)
                MainActor.assumeIsolated {
                    AgentService.shared.saveChats()
                    AgentService.shared.saveArx()
                    UserDefaults.standard.synchronize()
                    PhoneCompanionService.shared.stopOnlineTunnel()
                    LocalLLMGatewayService.shared.stopWorldwideTunnel()
                    CollaborationService.shared.stopOnlineTunnel()
                    DevPortTunnelService.shared.stopAllTunnels()
                    for (_, client) in LSPManager.shared.activeClients {
                        client.stop()
                    }
                    DeviceRuntimeService.shared.shutdownAllRuntimes()
                }
                BackendService.shared.stopBackend()
                exit(0)
            }
            src.resume()
            signalSources.append(src)
        }
    }

    private func attachWindowDelegates() {
        for win in NSApp.windows {
            configureManagedWindow(win)
        }
    }

    private func configureManagedWindow(_ window: NSWindow) {
        // Only manage standard titled document/workspace windows (not panels, popovers, or sheets)
        guard window.styleMask.contains(.titled),
              window.styleMask.contains(.closable),
              !(window is NSPanel),
              window.sheetParent == nil else { return }
        if mainWorkspaceWindow == nil {
            mainWorkspaceWindow = window
        }
        window.styleMask.insert(.resizable)
        window.minSize = NSSize(width: 720, height: 480)
        window.isMovableByWindowBackground = false
        window.acceptsMouseMovedEvents = true
        if window.delegate !== self {
            window.delegate = self
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Keep the main workspace window alive in memory by hiding it instead of destroying it.
        // This guarantees any active AI streaming / tool execution continues uninterrupted in the background,
        // and reopening from the Dock restores the exact live UI state immediately.
        mainWorkspaceWindow = sender
        sender.orderOut(nil)
        if isAnyAITaskRunning {
            NSApp.dockTile.badgeLabel = "AI"
            AgentService.shared.postBackgroundStatusNotification(
                title: "MicroCode AI กำลังทำงานต่อเบื้องหลัง",
                body: "หน้าต่างถูกซ่อนไว้โดยไม่ตัดการทำงานของ AI คลิกไอคอน MicroCode บน Dock เพื่อกลับมาดูผลลัพธ์ได้ตลอดเวลา"
            )
        }
        return false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NSApp.dockTile.badgeLabel = isAnyAITaskRunning ? "AI" : nil
        if !flag {
            if let win = mainWorkspaceWindow {
                win.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                return false
            }
            for win in sender.windows where win.styleMask.contains(.titled) && !(win is NSPanel) {
                win.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                return false
            }
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        ReportLogManager.shared.log("App Terminating", type: .info)
        AgentService.shared.saveChats(touchUpdatedAt: false)
        AgentService.shared.saveArx()
        PhoneCompanionService.shared.stopOnlineTunnel()
        LocalLLMGatewayService.shared.stopWorldwideTunnel()
        CollaborationService.shared.stopOnlineTunnel()
        DevPortTunnelService.shared.stopAllTunnels()
        OpenThaiOCREngine.shared.stopDaemon()
        AgentDesktopFFILoader.shared.evictAllSessions()
        ExternalMCPManager.shared.stopAll()
        ExtensionHostService.shared.deactivateAll()
        UniversalAppPreviewBridge.shared.stopRunningPreview(resetCanvas: false)
        for (_, client) in LSPManager.shared.activeClients {
            client.stop()
        }
        DevServerRegistry.shared.terminateAll()
        DeviceRuntimeService.shared.shutdownAllRuntimes()
        // Stop backend server
        BackendService.shared.stopBackend()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isAnyAITaskRunning && !AgentService.shared.shouldTerminateAfterBackgroundCompletion {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = "AI Agent กำลังทำงานอยู่เบื้องหลัง"
            alert.informativeText = "ขณะนี้ AI กำลังประมวลผลหรือแก้ไขโค้ดอยู่ คุณต้องการซ่อนหน้าต่างเพื่อให้ AI ทำงานต่อเบื้องหลังจนเสร็จแบบไม่ตัดจบ หรือต้องการบันทึก Checkpoint แล้วปิดแอปทันที?"
            alert.addButton(withTitle: "ทำงานต่อเบื้องหลัง (ซ่อนหน้าต่าง)")
            alert.addButton(withTitle: "ทำจนเสร็จแล้วปิดแอปอัตโนมัติ")
            alert.addButton(withTitle: "บันทึก Checkpoint แล้วปิดทันที")
            alert.addButton(withTitle: "ยกเลิก")

            let response = alert.runModal()
            switch response {
            case .alertFirstButtonReturn:
                // Hide windows and continue running in background
                for win in sender.windows where win.isVisible && !(win is NSPanel) {
                    if mainWorkspaceWindow == nil { mainWorkspaceWindow = win }
                    win.orderOut(nil)
                }
                NSApp.dockTile.badgeLabel = "AI"
                AgentService.shared.postBackgroundStatusNotification(
                    title: "MicroCode AI กำลังทำงานต่อเบื้องหลัง",
                    body: "ระบบจะแจ้งเตือนเมื่อ AI ทำงานเสร็จสิ้น"
                )
                return .terminateCancel

            case .alertSecondButtonReturn:
                // Hide windows, let AI finish its current task + queue, then auto-quit
                AgentService.shared.shouldTerminateAfterBackgroundCompletion = true
                for win in sender.windows where win.isVisible && !(win is NSPanel) {
                    if mainWorkspaceWindow == nil { mainWorkspaceWindow = win }
                    win.orderOut(nil)
                }
                NSApp.dockTile.badgeLabel = "AI"
                AgentService.shared.postBackgroundStatusNotification(
                    title: "MicroCode AI จะปิดแอปอัตโนมัติเมื่อทำเสร็จ",
                    body: "ระบบกำลังทำงานต่อเบื้องหลังและจะบันทึกข้อมูลก่อนปิดแอปให้อัตโนมัติ"
                )
                return .terminateCancel

            case .alertThirdButtonReturn:
                // Flush checkpoints and terminate now
                AgentService.shared.saveChats()
                AgentService.shared.saveArx()
                DeviceRuntimeService.shared.shutdownAllRuntimes()
                return .terminateNow

            default:
                return .terminateCancel
            }
        }

        // Always flush latest chat & ARX state before terminating
        AgentService.shared.saveChats()
        AgentService.shared.saveArx()
        DeviceRuntimeService.shared.shutdownAllRuntimes()
        return .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Never kill the app when the last window is closed so background AI tasks and state survive
        return false
    }
}

// MARK: - Extracted Commands to Reduce Main Struct Size

struct AppCommands: Commands {
    @ObservedObject var appState: AppState
    
    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings...") {
                appState.showingSettingsDialog = true
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(replacing: .newItem) {
            Button(appState.editorMode == .aiAgent ? "New Conversation" : "New File") {
                if appState.editorMode == .aiAgent {
                    ImplementationPlanManager.shared.clearPlan()
                    let ws = appState.workspaceFolder?.path ?? AgentService.shared.currentWorkspace
                    _ = AgentService.shared.createNewChat(projectPath: ws)
                } else {
                    appState.createNewFile()
                }
            }
                .keyboardShortcut("n", modifiers: .command)
            Button("New AI Conversation") {
                ImplementationPlanManager.shared.clearPlan()
                let ws = appState.workspaceFolder?.path ?? AgentService.shared.currentWorkspace
                _ = AgentService.shared.createNewChat(projectPath: ws)
                appState.switchToMode(.aiAgent)
            }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Open File...") { appState.openFile() }
                .keyboardShortcut("o", modifiers: .command)
            Button("Open Folder...") { appState.openFolder() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Divider()
            Button("Import .ARX Capsule…") {
                ARXCapsuleService.shared.importCapsuleWithOpenPanel(appState: appState)
            }
            Button("Export .ARX Capsule…") {
                ARXCapsuleService.shared.exportCapsuleWithSavePanel(
                    chatId: AgentService.shared.activeChatId,
                    workspacePath: appState.workspaceFolder?.path ?? AgentService.shared.currentWorkspace
                )
            }
            Divider()
            Button("Close Tab") {
                if let cur = appState.currentFile {
                    appState.closeFile(cur)
                }
            }
            .keyboardShortcut("w", modifiers: .command)
            .disabled(appState.currentFile == nil)
            Button("Close Other Tabs") {
                appState.closeOtherTabs()
            }
            .keyboardShortcut("w", modifiers: [.command, .option])
            .disabled(appState.openFiles.count <= 1)
            Button("Close Workspace") { appState.closeWorkspace() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
            Divider()
            Button("Next Tab") {
                appState.selectNextTab()
            }
            .keyboardShortcut("]", modifiers: .command)
            Button("Previous Tab") {
                appState.selectPreviousTab()
            }
            .keyboardShortcut("[", modifiers: .command)
        }

        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts...") {
                appState.showingKeyboardShortcuts = true
            }
            .keyboardShortcut("/", modifiers: .command)
            Divider()
            Button("Welcome to MicroCode") { appState.showWelcomeScreen() }
            Button("First-Launch Onboarding...") { appState.showFirstLaunchOnboarding() }
        }
        
        CommandGroup(replacing: .saveItem) {
            Button("Save") { appState.saveCurrentFile() }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(!appState.hasUnsavedChanges)
            Button("Save As...") { appState.saveFileAs() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
        }

        CommandMenu("Modes") {
            Button("Code Editor") { appState.switchToMode(.code) }
                .keyboardShortcut("1", modifiers: .control)
            Button("AI Agent Workspace") { appState.switchToMode(.aiAgent) }
                .keyboardShortcut("2", modifiers: .control)
            Button("Cell Mode (Notebook)") { appState.switchToMode(.notebook) }
                .keyboardShortcut("3", modifiers: .control)
            Button("Playground Mode") { appState.switchToMode(.playground) }
                .keyboardShortcut("4", modifiers: .control)
            Button("Science Mode") { appState.switchToMode(.science) }
                .keyboardShortcut("5", modifiers: .control)
            Button("IDE Web Browser") { appState.switchToMode(.browser) }
                .keyboardShortcut("6", modifiers: .control)
            Button("Remote Explorer (SSH)") { appState.switchToMode(.remoteX) }
                .keyboardShortcut("7", modifiers: .control)
            Button("Embed & IoT Studio") { appState.switchToMode(.embedded) }
                .keyboardShortcut("8", modifiers: .control)
            Button("API Studio") { appState.openAPIStudio() }
                .keyboardShortcut("9", modifiers: .control)
            Button("Extension Studio") { appState.switchToMode(.extensions) }
                .keyboardShortcut("e", modifiers: .control)
            Divider()
            Button("Welcome Dashboard") { appState.showingWelcomeHome = true }
                .keyboardShortcut("0", modifiers: .control)
        }
        
        CommandMenu("Code") {
            Button("Run Code") { appState.runCode() }
                .keyboardShortcut("r", modifiers: .command)
            Button("Debug with LLDB (DAP)") {
                if let file = appState.currentFile {
                    appState.consoleVisible = true
                    let wsPath = appState.workspaceFolder?.path
                    Task { @MainActor in
                        await DebugService.shared.startDebugSession(
                            filePath: file.path,
                            workspacePath: wsPath
                        )
                    }
                }
            }
                .keyboardShortcut("y", modifiers: [.command, .option])
            Button("Build Project") { appState.buildProject() }
                .keyboardShortcut("b", modifiers: [.command, .shift])
            Button("Stop Execution") { appState.stopExecution() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!appState.isExecuting)
            Divider()
            Button("Find in Workspace...") {
                appState.sidebarVisible = true
                NotificationCenter.default.post(
                    name: Notification.Name("MicroCodeOpenWorkspaceSearch"),
                    object: nil,
                    userInfo: ["replace": false]
                )
            }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            Button("Replace in Workspace...") {
                appState.sidebarVisible = true
                NotificationCenter.default.post(
                    name: Notification.Name("MicroCodeOpenWorkspaceSearch"),
                    object: nil,
                    userInfo: ["replace": true]
                )
            }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            Divider()
            Button("Format Code") { appState.formatCode() }
                .keyboardShortcut("f", modifiers: [.command, .option])
            Button("Refactor with AI") { appState.showRefactorDialog() }
                .keyboardShortcut("r", modifiers: [.command, .option])
            Button("Explain Code") { appState.explainCode() }
                .keyboardShortcut("e", modifiers: [.command, .option])
            Divider()
            Button("Code Analysis") {
                appState.selectedConsoleTab = 3
                appState.consoleVisible = true
            }
                .keyboardShortcut("a", modifiers: [.command, .option])
        }
        
        CommandMenu("View") {
            Button("Toggle Sidebar") {
                appState.toggleSidebar()
            }
                .keyboardShortcut("b", modifiers: .command)
            Button("Toggle Preview & Inspector") {
                withAnimation(.easeInOut(duration: 0.2)) {
                    appState.toggleAgenticContext()
                }
            }
                .keyboardShortcut("i", modifiers: .command)
            Button("Toggle Terminal / Console") {
                withAnimation(.easeInOut(duration: 0.2)) {
                    appState.toggleConsole()
                }
            }
                .keyboardShortcut("j", modifiers: .command)
            Button("Toggle Git Panel") {
                withAnimation(.easeInOut(duration: 0.2)) {
                    appState.toggleGitPanel()
                }
            }
                .keyboardShortcut("g", modifiers: [.command, .option])
            Button("Toggle Device Preview Dock") {
                withAnimation(.easeInOut(duration: 0.2)) {
                    appState.showingPreviewView.toggle()
                }
            }
                .keyboardShortcut("p", modifiers: [.command, .option])

            Button(WindowTrafficLightsController.shared.autoHideEnabled ? "Show Window Controls Always" : "Auto-Hide Window Controls") {
                WindowTrafficLightsController.shared.autoHideEnabled.toggle()
            }

            Divider()

            Button("Keyboard Shortcuts...") {
                appState.showingKeyboardShortcuts = true
            }
            .keyboardShortcut("/", modifiers: .command)

            Divider()

            Button("Increase Font Size") { appState.increaseFontSize() }
                .keyboardShortcut("+", modifiers: .command)
            Button("Decrease Font Size") { appState.decreaseFontSize() }
                .keyboardShortcut("-", modifiers: .command)
            Button("Reset Font Size") { appState.resetFontSize() }
                .keyboardShortcut("0", modifiers: .command)
        }
        
        CommandMenu("Tools") {
            Button("Runtime Manager") { appState.showingRuntimeManager = true }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Divider()
            Button("Terminal") { appState.toggleConsole() }
                .keyboardShortcut("t", modifiers: [.command, .option])
        }
        
        CommandMenu("Git") {
            Button("Refresh Status") { appState.gitRefresh() }
                .keyboardShortcut("r", modifiers: [.command, .control])
            Button("Commit Changes") { appState.showCommitDialog() }
                .keyboardShortcut("k", modifiers: .command)
            Button("Push") { appState.gitPush() }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Pull") { appState.gitPull() }
                .keyboardShortcut("p", modifiers: [.command, .option])
            Divider()
            Button("Git Settings...") { appState.showingGitSettings = true }
        }

        CommandMenu("Diagnostics") {
            Button("Open Crash & Error Logs Folder") {
                NSWorkspace.shared.activateFileViewerSelecting([CrashReporter.shared.logDirectory])
            }
            Button("Show Latest Crash Report") {
                let dir = CrashReporter.shared.logDirectory
                let latest = dir.appendingPathComponent("latest-crash.log")
                if FileManager.default.fileExists(atPath: latest.path) {
                    NSWorkspace.shared.open(latest)
                } else {
                    NSWorkspace.shared.activateFileViewerSelecting([dir])
                }
            }
            Button("Open Breadcrumb Trail") {
                NSWorkspace.shared.open(CrashReporter.shared.logDirectory.appendingPathComponent("breadcrumbs.log"))
            }
            Divider()
            Button("Detect Installed Languages") {
                Task { @MainActor in
                    let servers = LSPManager.shared.detectInstalledServers(refresh: true)
                    let langs = LSPManager.shared.detectedLanguages()
                    let rt = RuntimeManager.shared
                    rt.detectAll()
                    let alert = NSAlert()
                    alert.messageText = "Detected Languages on this Mac"
                    var body = "Language servers (full IDE support):\n"
                    body += servers.isEmpty ? "  (none found)\n"
                        : servers.map { "  • \($0.rawValue)" }.joined(separator: "\n") + "\n"
                    body += "\nLanguages with LSP: \(langs.isEmpty ? "(none)" : langs.joined(separator: ", "))"
                    body += "\n\nRuntimes:\n" + rt.runtimes.map {
                        "  • \($0.type.rawValue): \($0.isInstalled ? ($0.path ?? "installed") : "not found")"
                    }.joined(separator: "\n")
                    alert.informativeText = body
                    alert.addButton(withTitle: "OK")
                    alert.addButton(withTitle: "Copy")
                    if alert.runModal() == .alertSecondButtonReturn {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(body, forType: .string)
                    }
                }
            }
            Divider()
            Button("Copy Recent Breadcrumbs") {
                let text = CrashReporter.shared.recentBreadcrumbs().joined(separator: "\n")
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
        }
    }
}

// MARK: - Auto-Hiding macOS Window Traffic Lights Controller

private final class TrafficLightsHoverSensorView: NSView {
    static let sensorIdentifier = NSUserInterfaceItemIdentifier("MicroCodeTrafficLightsSensor")
    private var sensorTrackingArea: NSTrackingArea?

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = sensorTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        sensorTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard let win = window else { return }
        Task { @MainActor in
            WindowTrafficLightsController.shared.handleSensorActivity(in: win)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        guard let win = window else { return }
        Task { @MainActor in
            WindowTrafficLightsController.shared.handleSensorActivity(in: win)
        }
    }

    override func mouseExited(with event: NSEvent) {
        guard let win = window else { return }
        Task { @MainActor in
            WindowTrafficLightsController.shared.handleSensorActivity(in: win)
        }
    }
}

@MainActor
final class WindowTrafficLightsController: ObservableObject {
    static let shared = WindowTrafficLightsController()

    /// v2: the close / minimize / zoom buttons are always shown by default (auto-hide is opt-in). The key changed so
    /// installs that had the old default (hidden) start with the buttons visible too.
    private static let storageKey = "autoHideWindowTrafficLights.v2"

    @Published var autoHideEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoHideEnabled, forKey: Self.storageKey)
            dwellRevealTask?.cancel()
            dwellRevealTask = nil
            if !autoHideEnabled {
                stopKeepAliveTimer()
                isHoverRevealed = false
                removeMouseMonitor()
            } else {
                installMonitorsIfNeeded()
            }
            syncAllWindows(animated: true)
        }
    }

    @Published private(set) var isHoverRevealed: Bool = false
    @Published private(set) var isFullScreen: Bool = false

    private var trackedWindowNumbers = Set<Int>()
    private var localMouseMonitor: Any?
    private var keepAliveWatchTimer: Timer?
    private var dwellRevealTask: Task<Void, Never>?
    private var installedWindowObservers = false

    var showsInlineTrafficLights: Bool {
        !isFullScreen && (!autoHideEnabled || isHoverRevealed)
    }

    /// Dynamic leading inset ONLY for non-interactive static titles (e.g. `"MicroCode"` label when sidebar is open).
    func leadingInset(whenVisible: CGFloat, whenHidden: CGFloat) -> CGFloat {
        showsInlineTrafficLights ? whenVisible : whenHidden
    }

    /// Stationary leading inset for toolbars/headers that start with interactive buttons (`[◧]`, `[+]`, `📁 🔀 🔍 ⚠️`).
    /// Never shifts when hovering near the top-left corner (`0pt` button movement); only collapses in macOS Full Screen.
    func interactiveLeadingInset(windowed: CGFloat, fullScreen: CGFloat = 12) -> CGFloat {
        isFullScreen ? fullScreen : windowed
    }

    private func trafficLightsMaxX(in window: NSWindow) -> CGFloat {
        if let zoom = window.standardWindowButton(.zoomButton), zoom.frame.maxX > 0 {
            return min(max(zoom.frame.maxX, 58), 68)
        }
        return 64
    }

    private init() {
        if let stored = UserDefaults.standard.object(forKey: Self.storageKey) as? Bool {
            self.autoHideEnabled = stored
        } else {
            self.autoHideEnabled = false
        }
        UserDefaults.standard.removeObject(forKey: "autoHideWindowTrafficLights")
    }

    func register(window: NSWindow) {
        guard MicroCodeApp.isPrimaryWorkspaceWindow(window) else { return }
        trackedWindowNumbers.insert(window.windowNumber)
        window.acceptsMouseMovedEvents = true
        installHoverSensorIfNeeded(on: window)
        isFullScreen = window.styleMask.contains(.fullScreen)
        installMonitorsIfNeeded()
        applyVisibility(to: window, animated: false)
    }

    func handleSensorActivity(in window: NSWindow) {
        guard autoHideEnabled, !isFullScreen, trackedWindowNumbers.contains(window.windowNumber) else { return }
        window.acceptsMouseMovedEvents = true
        evaluateCursor(in: window)
    }

    private func installHoverSensorIfNeeded(on window: NSWindow) {
        guard let contentView = window.contentView else { return }
        if contentView.subviews.contains(where: { $0.identifier == TrafficLightsHoverSensorView.sensorIdentifier }) {
            return
        }
        let sensor = TrafficLightsHoverSensorView(frame: .zero)
        sensor.identifier = TrafficLightsHoverSensorView.sensorIdentifier
        sensor.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(sensor)
        NSLayoutConstraint.activate([
            sensor.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            sensor.topAnchor.constraint(equalTo: contentView.topAnchor),
            sensor.widthAnchor.constraint(equalToConstant: 82),
            sensor.heightAnchor.constraint(equalToConstant: 36)
        ])
    }

    private func installMonitorsIfNeeded() {
        if !installedWindowObservers {
            installedWindowObservers = true
            let nc = NotificationCenter.default
            nc.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: nil, queue: .main) { [weak self] notif in
                guard let win = notif.object as? NSWindow else { return }
                Task { @MainActor in
                    guard let self, self.trackedWindowNumbers.contains(win.windowNumber) else { return }
                    self.isFullScreen = true
                    self.isHoverRevealed = false
                    self.stopKeepAliveTimer()
                    self.applyVisibility(to: win, animated: false)
                }
            }
            nc.addObserver(forName: NSWindow.didExitFullScreenNotification, object: nil, queue: .main) { [weak self] notif in
                guard let win = notif.object as? NSWindow else { return }
                Task { @MainActor in
                    guard let self, self.trackedWindowNumbers.contains(win.windowNumber) else { return }
                    self.isFullScreen = win.styleMask.contains(.fullScreen)
                    self.applyVisibility(to: win, animated: false)
                }
            }
            nc.addObserver(forName: NSWindow.didResizeNotification, object: nil, queue: .main) { [weak self] notif in
                guard let win = notif.object as? NSWindow else { return }
                Task { @MainActor in
                    guard let self, self.trackedWindowNumbers.contains(win.windowNumber) else { return }
                    self.applyVisibility(to: win, animated: false)
                }
            }
            nc.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] notif in
                guard let win = notif.object as? NSWindow else { return }
                Task { @MainActor in
                    guard let self, self.trackedWindowNumbers.contains(win.windowNumber) else { return }
                    self.isFullScreen = win.styleMask.contains(.fullScreen)
                    self.applyVisibility(to: win, animated: false)
                }
            }
        }

        // The mouse monitor is only needed for hover-reveal; with the buttons always shown (the default) it would run
        // a Task on every mouse move for nothing.
        if autoHideEnabled && localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.mouseMoved, .mouseEntered, .leftMouseDragged, .leftMouseDown, .mouseExited]
            ) { [weak self] event in
                Task { @MainActor in
                    self?.handleMouseEvent(event)
                }
                return event
            }
        }
    }

    private func removeMouseMonitor() {
        if let monitor = localMouseMonitor {
            NSEvent.removeMonitor(monitor)
            localMouseMonitor = nil
        }
    }

    private func handleMouseEvent(_ event: NSEvent) {
        guard autoHideEnabled, !isFullScreen else { return }

        guard let targetWindow = event.window ?? NSApplication.shared.keyWindow,
              !targetWindow.isSheet,
              targetWindow.sheetParent == nil,
              targetWindow.attachedSheet == nil,
              trackedWindowNumbers.contains(targetWindow.windowNumber),
              !targetWindow.styleMask.contains(.fullScreen) else {
            dwellRevealTask?.cancel()
            dwellRevealTask = nil
            return
        }

        if event.type == .leftMouseDown {
            let ptInWin = targetWindow.convertPoint(fromScreen: NSEvent.mouseLocation)
            let leftX = ptInWin.x
            let topY = targetWindow.frame.height - ptInWin.y
            let maxBtnX = trafficLightsMaxX(in: targetWindow)
            if leftX > maxBtnX + 4 || topY > 32 {
                // Clicking any app toolbar button (e.g. [◧] at x >= 78 or 📁 at x >= 76) never reveals traffic lights
                dwellRevealTask?.cancel()
                dwellRevealTask = nil
                if isHoverRevealed {
                    hideNow()
                }
                return
            } else if !isHoverRevealed {
                revealNow()
                return
            }
        }

        evaluateCursor(in: targetWindow)
    }

    private func evaluateCursor(in window: NSWindow) {
        let ptInWin = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let leftX = ptInWin.x
        let topY = window.frame.height - ptInWin.y
        let maxBtnX = trafficLightsMaxX(in: window)
        // Strictly stay left of stationary interactive toolbar buttons ([◧] starts at x=78, 📁 starts at x=76)
        let triggerMaxX = min(maxBtnX + 4, 68)
        let keepAliveMaxX = min(maxBtnX + 7, 71)

        if isHoverRevealed {
            let insideKeepAlive = (leftX >= -6 && leftX <= keepAliveMaxX) && (topY >= -6 && topY <= 34)
            if !insideKeepAlive {
                hideNow()
            }
            return
        }

        let inInstantCornerZone = (leftX >= -2 && leftX <= 10) && (topY >= -2 && topY <= 28)
        if inInstantCornerZone {
            revealNow()
            return
        }

        let inTrafficLightsBox = (leftX >= 0 && leftX <= triggerMaxX) && (topY >= 0 && topY <= 30)
        if inTrafficLightsBox {
            let isAgentStaticHeader = (AppState.shared?.editorMode == .aiAgent) && (AppState.shared?.sidebarVisible == true)
            let dwellNs: UInt64 = isAgentStaticHeader ? 50_000_000 : 90_000_000
            if dwellRevealTask == nil {
                dwellRevealTask = Task { @MainActor [weak self, weak window] in
                    try? await Task.sleep(nanoseconds: dwellNs)
                    guard !Task.isCancelled, let self, self.autoHideEnabled, !self.isFullScreen else { return }
                    self.dwellRevealTask = nil
                    if let checkWin = window ?? NSApplication.shared.keyWindow {
                        let checkPt = checkWin.convertPoint(fromScreen: NSEvent.mouseLocation)
                        let cx = checkPt.x
                        let cy = checkWin.frame.height - checkPt.y
                        let checkMaxX = min(self.trafficLightsMaxX(in: checkWin) + 4, 68)
                        if cx >= -2 && cx <= checkMaxX && cy >= -2 && cy <= 32 {
                            self.revealNow()
                        }
                    }
                }
            }
        } else {
            dwellRevealTask?.cancel()
            dwellRevealTask = nil
        }
    }

    private func revealNow() {
        dwellRevealTask?.cancel()
        dwellRevealTask = nil
        guard !isHoverRevealed else { return }
        withAnimation(.easeOut(duration: 0.15)) {
            isHoverRevealed = true
        }
        syncAllWindows(animated: true)
        startKeepAliveTimer()
    }

    private func hideNow() {
        dwellRevealTask?.cancel()
        dwellRevealTask = nil
        stopKeepAliveTimer()
        guard isHoverRevealed else { return }
        withAnimation(.easeOut(duration: 0.15)) {
            isHoverRevealed = false
        }
        syncAllWindows(animated: true)
    }

    private func startKeepAliveTimer() {
        keepAliveWatchTimer?.invalidate()
        keepAliveWatchTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                guard self.isHoverRevealed, self.autoHideEnabled, !self.isFullScreen else {
                    self.stopKeepAliveTimer()
                    return
                }
                if let win = NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first(where: { self.trackedWindowNumbers.contains($0.windowNumber) }) {
                    self.evaluateCursor(in: win)
                } else {
                    self.hideNow()
                }
            }
        }
    }

    private func stopKeepAliveTimer() {
        keepAliveWatchTimer?.invalidate()
        keepAliveWatchTimer = nil
    }

    func syncAllWindows(animated: Bool = false) {
        for win in NSApplication.shared.windows where trackedWindowNumbers.contains(win.windowNumber) {
            applyVisibility(to: win, animated: animated)
        }
    }

    private func applyVisibility(to window: NSWindow, animated: Bool) {
        let inFS = window.styleMask.contains(.fullScreen)
        let shouldShow = inFS || !autoHideEnabled || isHoverRevealed
        let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

        for kind in buttonTypes {
            guard let btn = window.standardWindowButton(kind) else { continue }
            if shouldShow {
                let wasHidden = btn.isHidden
                if wasHidden {
                    btn.alphaValue = 0
                    btn.isHidden = false
                }
                if animated && wasHidden {
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.14
                        btn.animator().alphaValue = 1
                    }
                } else {
                    btn.alphaValue = 1
                }
                btn.superview?.updateTrackingAreas()
                btn.superview?.needsDisplay = true
            } else {
                btn.isHidden = true
                btn.alphaValue = 0
            }
        }
    }
}


/// Confirmation for `microcode://collab` links (they can come from any web page or chat message).
@MainActor
enum CollabDeepLinkConfirmation {
    static func ask(title: String, detail: String, confirm: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.alertStyle = .informational
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Host and room code shown in the prompt, parsed from `http(s)://host[:port][/path]/?code=XXXX` or `host:port#CODE`.
    static func describe(token: String) -> (host: String, code: String) {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if let comps = URLComponents(string: trimmed), let host = comps.host {
            let port = comps.port.map { ":\($0)" } ?? ""
            let code = comps.queryItems?.first(where: { $0.name == "code" })?.value?.uppercased() ?? ""
            return (host + port, code)
        }
        let parts = trimmed.components(separatedBy: "#")
        return (parts.first ?? trimmed, parts.count > 1 ? parts[1].uppercased() : "")
    }
}
