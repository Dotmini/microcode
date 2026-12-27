//
//  PhoneCompanionService.swift
//  MicroCode
//
//  Zero-Setup Mobile Companion Server (LAN + Online HTTPS Quick Tunnel)
//  Allows users to scan a QR Code with their iPhone or Android camera to monitor,
//  chat with, and approve AI Agent tasks remotely with zero app installation.
//
//  Created by Dotmini Software
//

import Foundation
import Network
import AppKit
import Combine
import CoreImage
import CoreImage.CIFilterBuiltins
import CryptoKit
import Darwin
import Security

private final class RelayLoopbackNoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

// MARK: - Models

enum PhoneConnectionMode: String, CaseIterable, Identifiable {
    case lan = "lan"
    case tailscale = "tailscale"
    case online = "online"
    
    var id: String { rawValue }
    
    var title: String {
        switch self {
        case .lan: return "Wi-Fi / LAN"
        case .tailscale: return "Tailscale"
        case .online: return "Cellular"
        }
    }
    
    var subtitle: String {
        switch self {
        case .lan: return "Same Wi-Fi or Personal Hotspot"
        case .tailscale: return "Private WireGuard Mesh"
        case .online: return "4G / 5G · Anywhere via HTTPS"
        }
    }
    
    var icon: String {
        switch self {
        case .lan: return "wifi"
        case .tailscale: return "network.badge.shield.half.filled"
        case .online: return "antenna.radiowaves.left.and.right"
        }
    }
}

enum OnlineTunnelState: Equatable {
    case stopped
    case starting(String)
    case connected(url: String, provider: String)
    case failed(String)
}

enum PhoneDeviceApprovalState: String, Codable, Equatable {
    case pending
    case approved
    case rejected
}

struct ConnectedPhoneDevice: Identifiable, Equatable {
    let id: String
    var name: String
    var ipAddress: String
    var connectionVia: String // "LAN" or "Online"
    var firstConnectedAt: Date
    var lastSeenAt: Date
    var approvalState: PhoneDeviceApprovalState = .approved
}

// MARK: - PhoneCompanionService

@MainActor
final class PhoneCompanionService: ObservableObject {
    static let shared = PhoneCompanionService()
    
    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "microcode.phoneCompanion.enabled")
            if isEnabled {
                startServerIfNeeded()
                ensureBackgroundMonitorRunning()
                if connectionMode == .online {
                    startOnlineTunnel()
                } else if connectionMode == .tailscale {
                    refreshTailscaleStatus()
                }
            } else {
                stopOnlineTunnel()
                stopServer()
                backgroundMonitorTimer?.invalidate()
                backgroundMonitorTimer = nil
                isHoldingSleepAssertion = MobileSleepGuard.shared.update(shouldHold: false)
            }
        }
    }
    
    @Published var connectionMode: PhoneConnectionMode = .lan {
        didSet {
            UserDefaults.standard.set(connectionMode.rawValue, forKey: "microcode.phoneCompanion.mode")
            if connectionMode == .online && isEnabled {
                if case .connected = tunnelState {
                    // Already connected to cloudai.dotmini.net
                } else {
                    startOnlineTunnel()
                }
            } else if connectionMode == .tailscale && isEnabled {
                refreshTailscaleStatus()
            }
            regenerateQRCode()
        }
    }
    
    @Published private(set) var isServerRunning: Bool = false
    @Published private(set) var listeningPort: UInt16 = 8470
    @Published private(set) var lanIPAddress: String = "127.0.0.1"
    @Published private(set) var allNetworkAddresses: [(interface: String, ip: String)] = []
    @Published private(set) var bonjourHostname: String = ""
    @Published private(set) var pairingToken: String = ""
    @Published private(set) var oneTimePairingCode: String = ""
    @Published private(set) var sixDigitPairingPIN: String = ""
    @Published var requireMacApprovalForNewDevices: Bool = true {
        didSet {
            UserDefaults.standard.set(requireMacApprovalForNewDevices, forKey: Self.requireApprovalDefaultsKey)
        }
    }
    @Published var preventMacSleepWhileActive: Bool = true {
        didSet {
            UserDefaults.standard.set(preventMacSleepWhileActive, forKey: "microcode.phoneCompanion.preventSleep")
            syncSleepAssertionAndPushEvents()
        }
    }
    @Published var isHoldingSleepAssertion: Bool = false
    @Published var tailscaleInfo: TailscaleNodeInfo = TailscaleNodeInfo()
    @Published var pushSettings: MobilePushSettings = MobilePushSettings.load() {
        didSet {
            pushSettings.save()
        }
    }
    @Published var lastPushStatusMessage: String = ""
    @Published private(set) var tunnelState: OnlineTunnelState = .stopped {
        didSet {
            regenerateQRCode()
        }
    }
    @Published private(set) var connectedDevices: [ConnectedPhoneDevice] = []
    @Published private(set) var qrCodeImage: NSImage? = nil
    @Published var selectedLANIP: String = "" {
        didSet {
            regenerateQRCode()
        }
    }

    var pendingApprovalCount: Int {
        connectedDevices.filter { $0.approvalState == .pending }.count
    }
    
    /// Weak reference to AppState for reading active provider/model/workspace
    weak var appState: AppState?
    
    private var listener: NWListener?
    private var secondaryListener: NWListener?
    private let networkQueue = DispatchQueue(label: "com.dotmini.microcode.phone-companion", qos: .userInitiated)
    private var relayWebSocketTask: URLSessionWebSocketTask?
    private var relayWebSocketSession: URLSession?
    private var relayConnectTask: Task<Void, Never>?
    private var relayReconnectAttempt: Int = 0
    private var relayPingTimer: Timer?
    private var lastSyncedCloudOpSeq: Int64 = 0
    private var lastShadowFingerprint: String = ""
    private var lastFullShadowPushAt: Date = .distantPast
    private var shadowPushWorkItem: DispatchWorkItem?
    private var appliedCloudMessageIDs: Set<String> = []
    private let relayNoRedirectDelegate = RelayLoopbackNoRedirectDelegate()
    private lazy var relayLoopbackSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.timeoutIntervalForRequest = 40
        cfg.timeoutIntervalForResource = 45
        return URLSession(configuration: cfg, delegate: relayNoRedirectDelegate, delegateQueue: nil)
    }()
    @Published private(set) var activeRelayShapeID: Int? = nil
    private var networkRefreshTimer: Timer?
    private var backgroundMonitorTimer: Timer?
    private var lastGeneratedQRURL: String = ""
    var cachedStateFingerprint: String = ""
    private var cachedStateData: Data = Data("{}".utf8)
    private struct ThoughtParseKey: Equatable {
        let byteCount: Int
        let hash: Int
    }
    /// Per-message memo of `extractThoughtsAndCleanContent` (see `buildCompanionStateJSON`).
    private var thoughtParseCache: [String: (key: ThoughtParseKey, value: (clean: String, thought: String, isStreamingThought: Bool))] = [:]
    var sseConnections: [UUID: NWConnection] = [:]
    private var sseBroadcastTimer: Timer?
    private var lastBroadcastFingerprint: String = ""
    private var sseTickCounter: Int = 0
    var wasAgentLoadingLastTick: Bool = false
    var lastPushedEventKey: String = ""
    var pinFailedAttempts: [String: (count: Int, lastAttempt: Date)] = [:]
    private var workspaceLanguageCache: [String: (primary: String, label: String, langs: [String])] = [:]
    private var approvedDeviceIDs: Set<String> = []
    private var promptedPendingDeviceIDs: Set<String> = []
    /// Scoped pending-approval poll tokens (`pendingToken -> deviceId`) so `.pending` devices can poll
    /// `/api/pair/status` and redeem `mc_token` ONLY after Mac-side approval — never leaking `pairingToken` pre-approval.
    private var pendingApprovalTokens: [String: String] = [:]
    lazy var cachedMacName: String = {
        let raw = ProcessInfo.processInfo.hostName
            .replacingOccurrences(of: ".local", with: "")
            .replacingOccurrences(of: "-", with: " ")
        return raw.isEmpty ? "Mac" : raw
    }()
    private static let closedThoughtRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: "(?is)<(?:thought|thinking|think)>([\\s\\S]*?)</(?:thought|thinking|think)>",
        options: []
    )
    
    private init() {
        self.isEnabled = (UserDefaults.standard.object(forKey: "microcode.phoneCompanion.enabled") as? Bool) ?? true
        let savedMode = UserDefaults.standard.string(forKey: "microcode.phoneCompanion.mode") ?? "lan"
        self.connectionMode = PhoneConnectionMode(rawValue: savedMode) ?? .lan
        self.requireMacApprovalForNewDevices = (UserDefaults.standard.object(forKey: Self.requireApprovalDefaultsKey) as? Bool) ?? true
        self.preventMacSleepWhileActive = (UserDefaults.standard.object(forKey: "microcode.phoneCompanion.preventSleep") as? Bool) ?? true
        if let savedApproved = UserDefaults.standard.stringArray(forKey: Self.approvedDevicesDefaultsKey) {
            self.approvedDeviceIDs = Set(savedApproved)
        }
        self.pairingToken = Self.loadOrCreatePairingToken()
        self.oneTimePairingCode = Self.generateSecureToken()
        self.sixDigitPairingPIN = Self.generateRandomSixDigitPIN()
    }

    nonisolated private static let hasConnectedDeviceDefaultsKey = "microcode.phoneCompanion.hasConnectedDevice"

    /// Whether to open the listeners and Bonjour when the app launches.
    ///
    /// Mobile Connect is on by default, but until the user has actually used it there is nothing to connect: pairing
    /// needs the QR / PIN from the Mobile Connect page, and opening that page starts the server. So launch only brings
    /// it up for people who engaged with it: changed any of its settings, approved a device, or had a device connect.
    var shouldStartAtLaunch: Bool {
        guard isEnabled else { return false }
        let defaults = UserDefaults.standard
        let engagementKeys = [
            "microcode.phoneCompanion.enabled",
            "microcode.phoneCompanion.mode",
            "microcode.phoneCompanion.preventSleep",
            Self.requireApprovalDefaultsKey,
            Self.approvedDevicesDefaultsKey,
            Self.hasConnectedDeviceDefaultsKey
        ]
        return engagementKeys.contains { defaults.object(forKey: $0) != nil }
    }

    func regenerateSixDigitPIN() {
        sixDigitPairingPIN = Self.generateRandomSixDigitPIN()
    }

    nonisolated private static func generateRandomSixDigitPIN() -> String {
        var val: UInt32 = 0
        _ = SecRandomCopyBytes(kSecRandomDefault, MemoryLayout<UInt32>.size, &val)
        let num = Int(val % 900_000) + 100_000
        return String(num)
    }

    func ensureBackgroundMonitorRunning() {
        guard backgroundMonitorTimer == nil else { return }
        backgroundMonitorTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncSleepAssertionAndPushEvents()
            }
        }
    }

    // MARK: - Pairing token storage (Keychain when signed with Team ID; 0600 file fallback for ad-hoc dev builds)

    nonisolated private static let tokenLegacyDefaultsKey = "microcode.phoneCompanion.token"
    nonisolated private static let tokenIssuedAtKey = "microcode.phoneCompanion.tokenIssuedAt"
    nonisolated private static let tokenMaxAgeDaysKey = "microcode.phoneCompanion.tokenMaxAgeDays"
    nonisolated private static let requireApprovalDefaultsKey = "microcode.phoneCompanion.requireApproval"
    nonisolated private static let approvedDevicesDefaultsKey = "microcode.phoneCompanion.approvedDeviceIDs"
    nonisolated private static let keychainService = "com.dotmini.microcode.phone-companion"
    nonisolated private static let keychainAccount = "pairing-token"

    /// Returns true only when the running executable is signed with a stable Apple Developer / Developer ID TeamIdentifier
    /// (e.g. XT657U53XT or A58QB9B355). Ad-hoc (`codesign --sign -`) builds change CDHash on every recompile, which would
    /// cause the legacy macOS Keychain to prompt for the login password on update; those builds use an owner-only (0600) file.
    nonisolated static func hasStableCodeSigningIdentity() -> Bool {
        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let code = selfCode else { return false }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let sCode = staticCode else { return false }
        var infoRef: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(sCode, flags, &infoRef) == errSecSuccess,
              let info = infoRef as? [String: Any] else { return false }
        if let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String, !teamID.isEmpty {
            return true
        }
        return false
    }

    nonisolated private static func localTokenFileURL() -> URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MicroCode", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("companion_token.secret")
    }

    nonisolated private static func fileTokenRead() -> String? {
        let url = localTokenFileURL()
        guard let data = try? Data(contentsOf: url),
              let token = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else { return nil }
        return token
    }

    @discardableResult
    nonisolated private static func fileTokenWrite(_ token: String) -> Bool {
        let url = localTokenFileURL()
        let data = Data(token.utf8)
        if FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        }
        return false
    }

    nonisolated private static func keychainRead() -> String? {
        guard hasStableCodeSigningIdentity() else {
            return fileTokenRead()
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var out: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
           let data = out as? Data, let token = String(data: data, encoding: .utf8), !token.isEmpty {
            return token
        }
        return fileTokenRead()
    }

    @discardableResult
    nonisolated private static func keychainWrite(_ token: String) -> Bool {
        _ = fileTokenWrite(token)
        guard hasStableCodeSigningIdentity() else {
            return true
        }
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(token.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    /// Stores the token in the Keychain (or 0600 Application Support file for ad-hoc builds) and restarts its expiry clock.
    nonisolated private static func persistPairingToken(_ token: String) {
        let defaults = UserDefaults.standard
        if keychainWrite(token) {
            defaults.removeObject(forKey: tokenLegacyDefaultsKey)
        } else {
            defaults.set(token, forKey: tokenLegacyDefaultsKey)
        }
        defaults.set(Date(), forKey: tokenIssuedAtKey)
    }

    /// Returns the stored token, migrating a legacy UserDefaults token into secure storage. A token older than
    /// `microcode.phoneCompanion.tokenMaxAgeDays` (default 30, 0 disables expiry) is replaced, which un-pairs old phones.
    nonisolated private static func loadOrCreatePairingToken() -> String {
        let defaults = UserDefaults.standard
        var token = keychainRead()
        if token == nil, let legacy = defaults.string(forKey: tokenLegacyDefaultsKey), !legacy.isEmpty {
            token = legacy
            if keychainWrite(legacy) { defaults.removeObject(forKey: tokenLegacyDefaultsKey) }
        }
        let maxAgeDays = (defaults.object(forKey: tokenMaxAgeDaysKey) as? Int) ?? 30
        let issuedAt = defaults.object(forKey: tokenIssuedAtKey) as? Date
        let expired = maxAgeDays > 0 && (issuedAt.map { Date().timeIntervalSince($0) > Double(maxAgeDays) * 86_400 } ?? false)
        if let existing = token, !expired {
            if issuedAt == nil { defaults.set(Date(), forKey: tokenIssuedAtKey) }
            return existing
        }
        let fresh = generateSecureToken()
        persistPairingToken(fresh)
        return fresh
    }
    
    // MARK: - URLs & QR Generation
    
    var activeLANHost: String {
        if !selectedLANIP.isEmpty {
            return selectedLANIP
        }
        if lanIPAddress != "127.0.0.1" {
            return lanIPAddress
        }
        if !bonjourHostname.isEmpty {
            return bonjourHostname
        }
        return "127.0.0.1"
    }
    
    var lanPairingURL: String {
        "http://\(activeLANHost):\(listeningPort)/?pair=\(oneTimePairingCode)"
    }

    var tailscalePairingURL: String? {
        guard tailscaleInfo.isAvailable, !tailscaleInfo.bestHost.isEmpty else { return nil }
        return "http://\(tailscaleInfo.bestHost):\(listeningPort)/?pair=\(oneTimePairingCode)"
    }
    
    var onlinePairingURL: String? {
        if case .connected(let base, _) = tunnelState {
            let cleanBase = base.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return "\(cleanBase)/?pair=\(oneTimePairingCode)"
        }
        return nil
    }
    
    var activePairingURL: String {
        switch connectionMode {
        case .lan:
            return lanPairingURL
        case .tailscale:
            return tailscalePairingURL ?? lanPairingURL
        case .online:
            return onlinePairingURL ?? lanPairingURL
        }
    }
    
    func rotatePairingToken() {
        let newToken = Self.generateSecureToken()
        pairingToken = newToken
        oneTimePairingCode = Self.generateSecureToken()
        sixDigitPairingPIN = Self.generateRandomSixDigitPIN()
        Self.persistPairingToken(newToken)
        _ = Self.incrementRelayPatternEpoch()
        connectedDevices.removeAll()
        approvedDeviceIDs.removeAll()
        promptedPendingDeviceIDs.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.approvedDevicesDefaultsKey)
        if isEnabled && connectionMode == .online {
            startOnlineTunnel()
        } else {
            regenerateQRCode()
        }
    }

    func approveDevice(id: String) {
        approvedDeviceIDs.insert(id)
        UserDefaults.standard.set(Array(approvedDeviceIDs), forKey: Self.approvedDevicesDefaultsKey)
        if let idx = connectedDevices.firstIndex(where: { $0.id == id }) {
            connectedDevices[idx].approvalState = .approved
        }
    }

    func rejectDevice(id: String) {
        approvedDeviceIDs.remove(id)
        UserDefaults.standard.set(Array(approvedDeviceIDs), forKey: Self.approvedDevicesDefaultsKey)
        if let idx = connectedDevices.firstIndex(where: { $0.id == id }) {
            connectedDevices[idx].approvalState = .rejected
        }
    }

    func revokeDevice(id: String) {
        approvedDeviceIDs.remove(id)
        UserDefaults.standard.set(Array(approvedDeviceIDs), forKey: Self.approvedDevicesDefaultsKey)
        connectedDevices.removeAll { $0.id == id }
    }
    
    nonisolated private static func generateSecureToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 18)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    
    func regenerateQRCode() {
        guard qrCodeViewerCount > 0 else {
            if qrCodeImage != nil { qrCodeImage = nil }
            lastGeneratedQRURL = ""
            return
        }
        let urlString = activePairingURL
        guard !urlString.isEmpty else {
            lastGeneratedQRURL = ""
            qrCodeImage = nil
            return
        }
        if urlString == lastGeneratedQRURL, qrCodeImage != nil {
            return
        }
        lastGeneratedQRURL = urlString
        qrCodeImage = QRCodeRenderer.image(for: urlString, correctionLevel: "M", moduleScale: 10)
    }

    /// QR views currently on screen. The QR is only rendered while one is visible; state changes in between just
    /// drop the stale image, and the next `qrCodeViewDidAppear()` renders the current URL.
    private var qrCodeViewerCount = 0

    func qrCodeViewDidAppear() {
        qrCodeViewerCount += 1
        regenerateQRCode()
    }

    func qrCodeViewDidDisappear() {
        qrCodeViewerCount = max(0, qrCodeViewerCount - 1)
    }
    
    // MARK: - Network Interface Discovery (Zero-Setup LAN / Hotspot / Tailscale)
    
    func refreshNetworkAddresses() {
        var found: [(interface: String, ip: String)] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>? = nil
        
        if getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr {
            var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
            while let current = ptr {
                let flags = Int32(current.pointee.ifa_flags)
                let isUp = (flags & IFF_UP) != 0
                let isLoopback = (flags & IFF_LOOPBACK) != 0
                
                if isUp && !isLoopback, let addr = current.pointee.ifa_addr {
                    if addr.pointee.sa_family == UInt8(AF_INET) {
                        let name = String(cString: current.pointee.ifa_name)
                        var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                        if getnameinfo(
                            addr,
                            socklen_t(addr.pointee.sa_len),
                            &hostname,
                            socklen_t(hostname.count),
                            nil,
                            0,
                            NI_NUMERICHOST
                        ) == 0 {
                            let ip = String(cString: hostname)
                            if !ip.hasPrefix("169.254.") && !ip.isEmpty {
                                found.append((interface: name, ip: ip))
                            }
                        }
                    }
                }
                ptr = current.pointee.ifa_next
            }
            freeifaddrs(ifaddr)
        }
        
        // Sort so en0 (Wi-Fi) and en1 come first, followed by bridge (Hotspot) and utun (Tailscale/VPN)
        found.sort { a, b in
            func rank(_ name: String, _ ip: String) -> Int {
                if name == "en0" { return 0 }
                if name == "en1" { return 1 }
                if name.hasPrefix("en") { return 2 }
                if name.hasPrefix("bridge") { return 3 }
                if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.") { return 4 }
                return 5
            }
            return rank(a.interface, a.ip) < rank(b.interface, b.ip)
        }
        
        // Deduplicate by IP
        var unique: [(interface: String, ip: String)] = []
        var seenIPs = Set<String>()
        for item in found {
            if !seenIPs.contains(item.ip) {
                seenIPs.insert(item.ip)
                unique.append(item)
            }
        }
        
        let rawHost = ProcessInfo.processInfo.hostName
        let cleanHost = rawHost
            .replacingOccurrences(of: ".local", with: "")
            .replacingOccurrences(of: " ", with: "-")
        let newBonjour = cleanHost.isEmpty ? "" : "\(cleanHost).local"
        
        let newPrimaryIP = unique.first?.ip ?? "127.0.0.1"
        let changed = (newPrimaryIP != self.lanIPAddress) || (unique.map(\.ip) != self.allNetworkAddresses.map(\.ip))
        
        if changed {
            self.allNetworkAddresses = unique
            self.lanIPAddress = newPrimaryIP
        }
        if self.bonjourHostname != newBonjour {
            self.bonjourHostname = newBonjour
        }
        if selectedLANIP.isEmpty || !seenIPs.contains(selectedLANIP) {
            selectedLANIP = newPrimaryIP
        }
        if changed {
            regenerateQRCode()
        }
        refreshTailscaleStatus()
    }
    
    // MARK: - Embedded HTTP Companion Server (NWListener)
    
    func startServerIfNeeded() {
        guard isEnabled else { return }
        ensureBackgroundMonitorRunning()
        guard !isServerRunning && listener == nil else { return }
        refreshNetworkAddresses()
        startServer(onPort: 8470)
    }
    
    private func startServer(onPort candidatePort: UInt16, attempt: Int = 0) {
        stopServer()
        
        guard let nwPort = NWEndpoint.Port(rawValue: candidatePort) else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        
        do {
            let newListener = try NWListener(using: params, on: nwPort)
            newListener.service = NWListener.Service(name: "MicroCode Companion", type: "_microcode-phone._tcp")
            
            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self = self, self.listener === newListener else { return }
                    switch state {
                    case .ready:
                        if let actualPort = newListener.port?.rawValue {
                            self.listeningPort = actualPort
                        }
                        self.isServerRunning = true
                        self.startMirrorListenerIfPossible(primaryPort: self.listeningPort)
                        if self.connectionMode == .online {
                            if case .connected = self.tunnelState {
                                // Already connected
                            } else {
                                self.startOnlineTunnel()
                            }
                        }
                        if self.qrCodeImage != nil {
                            self.regenerateQRCode()
                        }
                    case .failed:
                        self.isServerRunning = false
                        newListener.cancel()
                        self.listener = nil
                        if attempt < 15 {
                            self.startServer(onPort: candidatePort + 1, attempt: attempt + 1)
                        }
                    case .cancelled:
                        self.isServerRunning = false
                    default:
                        break
                    }
                }
            }
            
            newListener.newConnectionHandler = { [weak self] connection in
                self?.handleIncomingConnection(connection)
            }
            
            self.listener = newListener
            newListener.start(queue: networkQueue)
        } catch {
            if attempt < 15 {
                startServer(onPort: candidatePort + 1, attempt: attempt + 1)
            }
        }
    }
    
    /// Also binds the adjacent companion port (8471 when primary is 8470, or 8470 when primary is 8471)
    /// so existing mobile Safari tabs on either port continue working seamlessly across restarts.
    private func startMirrorListenerIfPossible(primaryPort: UInt16) {
        secondaryListener?.cancel()
        secondaryListener = nil
        let mirrorPort: UInt16 = (primaryPort == 8470) ? 8471 : 8470
        guard let nwPort = NWEndpoint.Port(rawValue: mirrorPort) else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        if let mirror = try? NWListener(using: params, on: nwPort) {
            mirror.newConnectionHandler = { [weak self] connection in
                self?.handleIncomingConnection(connection)
            }
            mirror.start(queue: networkQueue)
            self.secondaryListener = mirror
        }
    }
    
    func stopServer() {
        listener?.cancel()
        listener = nil
        secondaryListener?.cancel()
        secondaryListener = nil
        sseBroadcastTimer?.invalidate()
        sseBroadcastTimer = nil
        for (_, conn) in sseConnections {
            conn.cancel()
        }
        sseConnections.removeAll()
        isServerRunning = false
    }
    
    // MARK: - Official Dotmini CloudAI Relay (Polymorphic Per-User HTTPS) + Cloudflare/SSH Fallbacks

    nonisolated private static let relayEpochDefaultsKey = "microcode.phoneCompanion.relayPatternEpoch"

    nonisolated private static func localRelayNodeSecretURL() -> URL {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MicroCode", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("companion_relay_node.secret")
    }

    nonisolated private static func loadOrCreateRelayNodeProof() -> String {
        let url = localRelayNodeSecretURL()
        var secret: String? = nil
        if let data = try? Data(contentsOf: url),
           let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           raw.count >= 32 {
            secret = raw
        }
        if secret == nil {
            let fresh = generateSecureToken() + generateSecureToken()
            let data = Data(fresh.utf8)
            _ = FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            secret = fresh
        }
        let appScope = Bundle.main.bundlePath
        let digest = SHA256.hash(data: Data("dotmini-relay-node-v2:\(secret ?? "")|\(appScope)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func currentRelayPatternEpoch() -> Int {
        UserDefaults.standard.integer(forKey: relayEpochDefaultsKey)
    }

    @discardableResult
    nonisolated private static func incrementRelayPatternEpoch() -> Int {
        let next = UserDefaults.standard.integer(forKey: relayEpochDefaultsKey) + 1
        UserDefaults.standard.set(next, forKey: relayEpochDefaultsKey)
        return next
    }

    private func currentRelayUserHintHash() -> String {
        let authIdent: String
        if let sess = SupabaseAuthService.shared.session, !sess.userID.isEmpty {
            authIdent = "\(sess.userID)|\(sess.email.lowercased())"
        } else {
            authIdent = "macuser:\(NSUserName())|\(cachedMacName)"
        }
        let digest = SHA256.hash(data: Data("dotmini-user-hint-v2:\(authIdent)".utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    func startOnlineTunnel(resetBackoff: Bool = true) {
        stopOnlineTunnel(resetBackoff: resetBackoff)
        tunnelState = .starting("Connecting to cloudai.dotmini.net…")
        startCloudAITunnel(port: Int(listeningPort))
    }

    private func startCloudAITunnel(port: Int) {
        let nodeProof = Self.loadOrCreateRelayNodeProof()
        let epoch = String(Self.currentRelayPatternEpoch())
        let userHint = currentRelayUserHintHash()
        let bearer = SupabaseAuthService.shared.accessToken

        relayConnectTask = Task { @MainActor [weak self] in
            guard let self = self else { return }

            let hosts = ["cloudai.dotmini.net", "api.dotmini.net"]
            for host in hosts {
                if Task.isCancelled { return }
                guard let wsURL = URL(string: "wss://\(host)/api/v2/mobile-relay/uplink") else { continue }

                var req = URLRequest(url: wsURL)
                req.timeoutInterval = 8
                req.setValue(nodeProof, forHTTPHeaderField: "X-Relay-Node-Proof")
                req.setValue(epoch, forHTTPHeaderField: "X-Relay-Epoch")
                req.setValue(userHint, forHTTPHeaderField: "X-Relay-User-Hint")
                if let bearer, !bearer.isEmpty {
                    req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
                }

                let wsConfig = URLSessionConfiguration.ephemeral
                wsConfig.waitsForConnectivity = false
                let wsSession = URLSession(configuration: wsConfig)
                let wsTask = wsSession.webSocketTask(with: req)

                self.relayWebSocketSession = wsSession
                self.relayWebSocketTask = wsTask
                wsTask.resume()

                do {
                    let firstMsg = try await wsTask.receive()
                    guard !Task.isCancelled, self.relayWebSocketTask === wsTask else { return }

                    let regData: Data
                    switch firstMsg {
                    case .string(let s): regData = Data(s.utf8)
                    case .data(let d): regData = d
                    @unknown default: regData = Data()
                    }

                    guard let json = try? JSONSerialization.jsonObject(with: regData) as? [String: Any],
                          (json["type"] as? String) == "registered",
                          let polyPrefix = json["poly_prefix"] as? String,
                          !polyPrefix.isEmpty else {
                        wsTask.cancel(with: .protocolError, reason: nil)
                        wsSession.invalidateAndCancel()
                        continue
                    }

                    self.activeRelayShapeID = json["shape_id"] as? Int
                    self.relayReconnectAttempt = 0
                    let publicBaseURL = "https://\(host)\(polyPrefix)"

                    self.tunnelState = .connected(
                        url: publicBaseURL,
                        provider: host
                    )
                    self.startRelayKeepaliveTimer(for: wsTask)
                    Task { @MainActor [weak self] in
                        await self?.pushShadowSnapshotToRelay(force: true)
                    }
                    await self.receiveDotminiRelayLoop(wsTask: wsTask, localPort: port)
                    return
                } catch {
                    wsTask.cancel(with: .goingAway, reason: nil)
                    wsSession.invalidateAndCancel()
                    if self.relayWebSocketTask === wsTask {
                        self.relayWebSocketTask = nil
                        self.relayWebSocketSession = nil
                    }
                    continue
                }
            }

            guard !Task.isCancelled, self.isEnabled, self.connectionMode == .online else { return }
            let delaySeconds = min(60, 5 * (1 << min(self.relayReconnectAttempt, 4)))
            self.relayReconnectAttempt = min(self.relayReconnectAttempt + 1, 10)
            self.tunnelState = .failed("Unable to reach cloudai.dotmini.net. Retrying in \(delaySeconds)s…")
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds) * 1_000_000_000)
            guard !Task.isCancelled, self.isEnabled, self.connectionMode == .online else { return }
            self.startOnlineTunnel(resetBackoff: false)
        }
    }

    private func startRelayKeepaliveTimer(for wsTask: URLSessionWebSocketTask) {
        relayPingTimer?.invalidate()
        var tickCount = 0
        relayPingTimer = Timer.scheduledTimer(withTimeInterval: 3.5, repeats: true) { [weak self] _ in
            tickCount &+= 1
            let shouldPing = (tickCount % 6 == 0)
            Task { @MainActor [weak self] in
                guard let self = self, self.relayWebSocketTask === wsTask else { return }
                if shouldPing {
                    wsTask.sendPing { _ in }
                    wsTask.send(.string("{\"type\":\"ping\"}")) { _ in }
                }
                await self.pushShadowSnapshotToRelay(force: false)
            }
        }
    }

    private func receiveDotminiRelayLoop(wsTask: URLSessionWebSocketTask, localPort: Int) async {
        while !Task.isCancelled && self.relayWebSocketTask === wsTask {
            do {
                let message = try await wsTask.receive()
                let data: Data
                switch message {
                case .string(let s): data = Data(s.utf8)
                case .data(let d): data = d
                @unknown default: continue
                }
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let msgType = json["type"] as? String else { continue }
                if msgType == "http_request" {
                    let session = self.relayLoopbackSession
                    Task.detached(priority: .userInitiated) {
                        await Self.forwardRelayHTTPRequestToLocalServer(
                            payload: json,
                            localPort: localPort,
                            loopbackSession: session,
                            wsTask: wsTask
                        )
                    }
                } else if msgType == "cloud_delta" {
                    await self.handleRelayCloudDelta(json: json, wsTask: wsTask)
                } else if msgType == "sync_shadow_ack" {
                    if let seq = (json["cloud_op_seq"] as? NSNumber)?.int64Value, seq > self.lastSyncedCloudOpSeq {
                        self.lastSyncedCloudOpSeq = seq
                    }
                }
            } catch {
                break
            }
        }

        // Auto-reconnect if dropped unexpectedly while Online mode remains active
        guard !Task.isCancelled, self.relayWebSocketTask === wsTask, self.isEnabled, self.connectionMode == .online else {
            return
        }
        self.relayPingTimer?.invalidate()
        self.relayPingTimer = nil
        self.relayWebSocketTask = nil
        let reconnectDelay = min(60, 5 * (1 << min(self.relayReconnectAttempt, 4)))
        self.relayReconnectAttempt = min(self.relayReconnectAttempt + 1, 10)
        try? await Task.sleep(nanoseconds: UInt64(reconnectDelay) * 1_000_000_000)
        guard !Task.isCancelled, self.isEnabled, self.connectionMode == .online else { return }
        self.startOnlineTunnel(resetBackoff: false)
    }

    // MARK: - Cloud Standby Shadow Sync & Wake Reconciliation

    private func sha256HexString(_ input: String) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func scheduleCloudShadowPush(immediate: Bool = false) {
        guard relayWebSocketTask != nil else { return }
        shadowPushWorkItem?.cancel()
        let delay: DispatchTimeInterval = immediate ? .milliseconds(80) : .milliseconds(550)
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                await self?.pushShadowSnapshotToRelay(force: false)
            }
        }
        shadowPushWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func pushShadowSnapshotToRelay(force: Bool = false) async {
        guard let wsTask = relayWebSocketTask else { return }
        let stateData = buildCompanionStateJSON()
        let currentFP = cachedStateFingerprint
        let now = Date()
        let needsHeavyAssets = force || (now.timeIntervalSince(lastFullShadowPushAt) > 120)
        if !force && !needsHeavyAssets && currentFP == lastShadowFingerprint {
            return
        }

        var stateObj = (try? JSONSerialization.jsonObject(with: stateData) as? [String: Any]) ?? [:]
        let wsPath = currentCompanionWorkspacePath()
        stateObj["workspacePath"] = wsPath

        let activeState = appState ?? AppState.shared
        let activeModelId = activeState?.aiModel ?? UserDefaults.standard.string(forKey: "aiModel") ?? ""
        let activeProviderId = activeState?.aiProvider ?? UserDefaults.standard.string(forKey: "aiProvider") ?? ""
        let activeKeyMode = UserDefaults.standard.string(forKey: "aiKeyMode") ?? "subscription"

        var payload: [String: Any] = [
            "type": "sync_shadow",
            "pairing_token_hash": sha256HexString(pairingToken),
            "pin_hash": sha256HexString("mc-pin:" + sixDigitPairingPIN),
            "mac_name": cachedMacName,
            "active_model_id": activeModelId,
            "active_provider_id": activeProviderId,
            "active_key_mode": activeKeyMode,
            "mac_op_seq": lastSyncedCloudOpSeq,
            "state": stateObj
        ]

        if needsHeavyAssets {
            lastFullShadowPushAt = now
            payload["models"] = buildAvailableModelsPayload()
            // Move workspace file enumeration & file reads off @MainActor so the UI never freezes.
            let heavySnapshot = await Task.detached(priority: .utility) { () -> ([[String: Any]], [String: String]) in
                let files = PhoneCompanionService.searchWorkspaceFilesOffMain(wsPath: wsPath, query: "", limit: 120)
                var fileCache: [String: String] = [:]
                for f in files.prefix(8) {
                    if let p = f["path"] as? String {
                        let readRes = PhoneCompanionService.readWorkspaceFileSafeOffMain(wsPath: wsPath, relativePath: p)
                        if (readRes["ok"] as? Bool) == true,
                           let content = readRes["content"] as? String,
                           content.utf8.count <= 24_000 {
                            fileCache[p] = content
                        }
                    }
                }
                return (files, fileCache)
            }.value
            payload["files_manifest"] = heavySnapshot.0
            payload["file_cache"] = heavySnapshot.1
            payload["git_status"] = await handleGitStatus()
            payload["pwa_html_template"] = buildMobileCompanionHTML(token: "__MC_TOKEN_PLACEHOLDER__", localLLMGatewayInfo: nil)
        }

        guard let encoded = try? JSONSerialization.data(withJSONObject: payload),
              let jsonStr = String(data: encoded, encoding: .utf8) else { return }
        lastShadowFingerprint = currentFP
        wsTask.send(.string(jsonStr)) { _ in }
    }

    private func handleRelayCloudDelta(json: [String: Any], wsTask: URLSessionWebSocketTask) async {
        let cloudSeq = (json["cloud_op_seq"] as? NSNumber)?.int64Value ?? 0
        if let selModel = json["selected_model"] as? [String: Any],
           let modelId = selModel["modelId"] as? String, !modelId.isEmpty {
            let mode = (selModel["mode"] as? String) ?? "cloud"
            let provider = (selModel["provider"] as? String) ?? "omni"
            selectRemoteModel(mode: mode, provider: provider, modelId: modelId)
        }

        var appliedOpIDs: [String] = []
        if let ops = json["pending_mac_ops"] as? [[String: Any]] {
            for op in ops {
                let opID = (op["id"] as? String) ?? ""
                let kind = (op["kind"] as? String) ?? ""
                let opPayload = (op["payload"] as? [String: Any]) ?? [:]
                switch kind {
                case "model_select":
                    if let modelId = opPayload["modelId"] as? String, !modelId.isEmpty {
                        selectRemoteModel(
                            mode: (opPayload["mode"] as? String) ?? "cloud",
                            provider: (opPayload["provider"] as? String) ?? "omni",
                            modelId: modelId
                        )
                    }
                case "workspace_switch":
                    let path = (opPayload["path"] as? String) ?? ""
                    let sessionId = opPayload["sessionId"] as? String
                    switchRemoteWorkspace(path: path, sessionId: sessionId)
                case "session_switch":
                    if let sid = opPayload["sessionId"] as? String, !sid.isEmpty {
                        switchRemoteSession(sessionId: sid)
                    }
                case "session_new":
                    let projectPath = opPayload["projectPath"] as? String
                    createRemoteSession(projectPath: projectPath)
                case "terminal":
                    if let cmd = opPayload["command"] as? String, !cmd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        _ = await executeMobileTerminalCommand(cmd)
                    }
                case "git":
                    if let action = opPayload["action"] as? String, !action.isEmpty {
                        _ = await handleGitAction(action: action, body: opPayload)
                    }
                case "run":
                    let wsPath = currentCompanionWorkspacePath()
                    _ = await DeviceRuntimeService.shared.companionStartRun(
                        deviceID: opPayload["deviceId"] as? String,
                        workspacePath: (wsPath.isEmpty || wsPath == "__general__") ? nil : wsPath
                    )
                default:
                    break
                }
                if !opID.isEmpty {
                    appliedOpIDs.append(opID)
                }
            }
        }

        let agent = AgentService.shared
        var mergedAnyMessage = false
        if let cloudMsgs = json["messages"] as? [[String: Any]] {
            for m in cloudMsgs {
                guard let mid = m["id"] as? String, !mid.isEmpty else { continue }
                if appliedCloudMessageIDs.contains(mid) || agent.messages.contains(where: { $0.id == mid }) {
                    continue
                }
                appliedCloudMessageIDs.insert(mid)
                if let sid = m["sessionId"] as? String, !sid.isEmpty,
                   agent.activeChatId != sid,
                   agent.chatSessions.contains(where: { $0.id == sid }) {
                    agent.switchChat(to: sid)
                }
                let roleStr = (m["role"] as? String) ?? "assistant"
                let role: AgentMessageModel.MessageRole = (roleStr == "user") ? .user : .assistant
                let content = (m["content"] as? String) ?? ""
                let thought = (m["thought"] as? String) ?? ""
                let fullContent: String = thought.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? content
                    : "<thought>\(thought)</thought>\n\n\(content)"
                let tsMs = (m["timestampMs"] as? NSNumber)?.doubleValue ?? Date().timeIntervalSince1970 * 1000.0
                let modelLabel = m["modelLabel"] as? String
                agent.messages.append(
                    AgentMessageModel(
                        id: mid,
                        role: role,
                        content: fullContent,
                        toolResults: [],
                        pendingChanges: [],
                        timestamp: Date(timeIntervalSince1970: tsMs / 1000.0),
                        turnTelemetryLabel: modelLabel
                    )
                )
                mergedAnyMessage = true
            }
        }
        if mergedAnyMessage {
            agent.saveChats()
        }

        if cloudSeq > lastSyncedCloudOpSeq {
            lastSyncedCloudOpSeq = cloudSeq
        }

        let ackPayload: [String: Any] = [
            "type": "sync_reconciled",
            "acked_op_seq": lastSyncedCloudOpSeq,
            "applied_mac_op_ids": appliedOpIDs
        ]
        if let ackData = try? JSONSerialization.data(withJSONObject: ackPayload),
           let ackStr = String(data: ackData, encoding: .utf8) {
            wsTask.send(.string(ackStr)) { _ in }
        }
        broadcastSSEStateNow()
        await pushShadowSnapshotToRelay(force: true)
    }

    nonisolated private static func forwardRelayHTTPRequestToLocalServer(
        payload: [String: Any],
        localPort: Int,
        loopbackSession: URLSession,
        wsTask: URLSessionWebSocketTask
    ) async {
        guard let reqID = payload["id"] as? String, !reqID.isEmpty else { return }
        let method = ((payload["method"] as? String) ?? "GET").uppercased()
        let rawTarget = (payload["target"] as? String) ?? "/"
        let cleanTarget = rawTarget.hasPrefix("/") ? rawTarget : "/\(rawTarget)"

        guard let localURL = URL(string: "http://127.0.0.1:\(localPort)\(cleanTarget)") else {
            sendRelayErrorResponse(id: reqID, status: 400, message: "Invalid target URI", wsTask: wsTask)
            return
        }

        var urlReq = URLRequest(url: localURL)
        urlReq.httpMethod = method
        if let hdrs = payload["headers"] as? [String: String] {
            for (k, v) in hdrs {
                let lk = k.lowercased()
                if lk == "host" || lk == "content-length" || lk == "connection" { continue }
                urlReq.setValue(v, forHTTPHeaderField: k)
            }
        }
        urlReq.setValue("1", forHTTPHeaderField: "X-Dotmini-Relay")

        if let bodyB64 = payload["body_b64"] as? String, !bodyB64.isEmpty,
           let bodyData = Data(base64Encoded: bodyB64) {
            urlReq.httpBody = bodyData
        }

        do {
            let (respData, rawResp) = try await loopbackSession.data(for: urlReq)
            let httpResp = rawResp as? HTTPURLResponse
            let statusCode = httpResp?.statusCode ?? 200

            var outHeaders: [String: String] = [:]
            var setCookies: [String] = []
            if let allHeaders = httpResp?.allHeaderFields {
                for (rawKey, rawVal) in allHeaders {
                    let keyStr = String(describing: rawKey)
                    let valStr = String(describing: rawVal)
                    let lk = keyStr.lowercased()
                    if lk == "set-cookie" {
                        setCookies.append(valStr)
                    } else if lk != "content-length" && lk != "connection" && lk != "transfer-encoding" {
                        outHeaders[keyStr] = valStr
                    }
                }
            }

            var respObj: [String: Any] = [
                "type": "http_response",
                "id": reqID,
                "status": statusCode,
                "headers": outHeaders
            ]
            if !setCookies.isEmpty {
                respObj["set_cookies"] = setCookies
            }
            if !respData.isEmpty {
                respObj["body_b64"] = respData.base64EncodedString()
            }

            if let jsonBytes = try? JSONSerialization.data(withJSONObject: respObj),
               let jsonText = String(data: jsonBytes, encoding: .utf8) {
                try? await wsTask.send(.string(jsonText))
            }
        } catch {
            sendRelayErrorResponse(id: reqID, status: 502, message: "Local companion error", wsTask: wsTask)
        }
    }

    nonisolated private static func sendRelayErrorResponse(
        id: String,
        status: Int,
        message: String,
        wsTask: URLSessionWebSocketTask
    ) {
        let obj: [String: Any] = [
            "type": "http_response",
            "id": id,
            "status": status,
            "headers": ["Content-Type": "text/plain; charset=utf-8"],
            "body_b64": Data(message.utf8).base64EncodedString()
        ]
        if let b = try? JSONSerialization.data(withJSONObject: obj),
           let s = String(data: b, encoding: .utf8) {
            wsTask.send(.string(s)) { _ in }
        }
    }

    func stopOnlineTunnel(resetBackoff: Bool = true) {
        relayConnectTask?.cancel()
        relayConnectTask = nil
        if resetBackoff {
            relayReconnectAttempt = 0
        }
        relayPingTimer?.invalidate()
        relayPingTimer = nil
        if let ws = relayWebSocketTask {
            ws.cancel(with: .goingAway, reason: nil)
        }
        relayWebSocketTask = nil
        relayWebSocketSession?.invalidateAndCancel()
        relayWebSocketSession = nil
        activeRelayShapeID = nil
        tunnelState = .stopped
    }
    
    nonisolated static let pinnedLocalhostRunHostKeys = """
    localhost.run ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILVqOuSMnyeGDVO1lG6EaG5In/dXABCchhmHKkuRU2s9
    localhost.run ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQC3lJnhW1oCXuAYV9IBdcJA+Vx7AHL5S/ZQvV2fhceOAPgO2kNQZla6xvUwoE4iw8lYu3zoE1KtieCU9yInWOVI6W/wFaT/ETH1tn55T2FVsK/zaxPiHZVJGLPPdEEid0vS2p1JDfc9onZ0pNSHLl1QusIOeMUyZ2bUMMLLgw46KOT9S3s/LmxgoJ3PocVUn5rVXz/Dng7Y8jYNe4IFrZOAUsi7hNBa+OYja6ceefpDvNDEJ1BdhbYfGolBdNA7f+FNl0kfaWru4Cblr843wBe2ckO/sNqgeAMXO/qH+SSgQxUXF2AgAw+TGp3yCIyYoOPvOgvcPsQziJLmDbUuQpnH
    """

    nonisolated static func ensurePinnedKnownHostsFile() -> URL {
        let supportDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MicroCode", isDirectory: true)
        try? FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)
        let knownHostsURL = supportDir.appendingPathComponent("tunnel_known_hosts")
        let pinnedData = Data((Self.pinnedLocalhostRunHostKeys + "\n").utf8)
        FileManager.default.createFile(atPath: knownHostsURL.path, contents: pinnedData, attributes: [.posixPermissions: 0o600])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: knownHostsURL.path)
        return knownHostsURL
    }
    
    // MARK: - HTTP Connection Handling
    
    nonisolated private func handleIncomingConnection(_ connection: NWConnection) {
        connection.start(queue: networkQueue)
        receiveHTTPRequest(on: connection, accumulated: Data())
    }
    
    nonisolated private func receiveHTTPRequest(on connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] content, _, isComplete, error in
            guard let self = self else {
                connection.cancel()
                return
            }
            var buffer = accumulated
            if let content = content {
                buffer.append(content)
            }
            
            // Check if we have received the complete HTTP headers + body
            if let headerEndRange = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let headerData = buffer.subdata(in: 0..<headerEndRange.lowerBound)
                let headerString = String(data: headerData, encoding: .utf8) ?? ""
                let bodyStartIndex = headerEndRange.upperBound
                let currentBodyLength = buffer.count - bodyStartIndex
                
                var expectedContentLength = 0
                for line in headerString.components(separatedBy: "\r\n") {
                    if line.lowercased().hasPrefix("content-length:") {
                        let val = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                        expectedContentLength = Int(val) ?? 0
                    }
                }
                
                if currentBodyLength >= expectedContentLength || isComplete {
                    let bodyData = buffer.subdata(in: bodyStartIndex..<min(buffer.count, bodyStartIndex + expectedContentLength))
                    let remoteIP = Self.extractRemoteIP(from: connection)
                    Task { @MainActor in
                        if let responseData = await self.processHTTPRequest(
                            headerString: headerString,
                            bodyData: bodyData,
                            remoteIP: remoteIP,
                            connection: connection
                        ) {
                            connection.send(content: responseData, completion: .contentProcessed { _ in
                                connection.cancel()
                            })
                        }
                    }
                    return
                }
            }
            
            if isComplete || error != nil || buffer.count > 26_214_400 {
                connection.cancel()
                return
            }
            
            self.receiveHTTPRequest(on: connection, accumulated: buffer)
        }
    }
    
    nonisolated private static func extractRemoteIP(from connection: NWConnection) -> String {
        switch connection.endpoint {
        case .hostPort(let host, _):
            let raw = "\(host)"
            return raw.components(separatedBy: "%").first ?? raw
        default:
            return "Mobile Device"
        }
    }
    
    // MARK: - HTTP Router (@MainActor)
    
    private func processHTTPRequest(
        headerString: String,
        bodyData: Data,
        remoteIP: String,
        connection: NWConnection? = nil
    ) async -> Data? {
        let lines = headerString.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            return makeHTTPResponse(status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
        }
        
        let parts = requestLine.components(separatedBy: " ")
        guard parts.count >= 2 else {
            return makeHTTPResponse(status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
        }
        
        let method = parts[0].uppercased()
        let rawTarget = parts[1]
        
        // Parse headers
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                headers[key] = value
            }
        }
        
        let urlComponents = URLComponents(string: "http://localhost\(rawTarget)")
        let path = urlComponents?.path ?? "/"
        let queryItems = urlComponents?.queryItems ?? []
        
        // Extract one-time pairing code (`?pair=`) or session token (`X-Companion-Token` header, `Authorization: Bearer`, `mc_token` cookie, or legacy `?token=`)
        let queryPairCode = queryItems.first(where: { $0.name == "pair" })?.value
        let queryToken = queryItems.first(where: { $0.name == "token" })?.value
        let headerToken = headers["x-companion-token"]
        let bearerToken: String? = {
            if let auth = headers["authorization"] {
                if auth.lowercased().hasPrefix("bearer ") {
                    return String(auth.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return auth.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return headers["x-api-key"]
        }()
        let cookieToken: String? = {
            guard let cookieHeader = headers["cookie"] else { return nil }
            for pair in cookieHeader.components(separatedBy: ";") {
                let kv = pair.trimmingCharacters(in: .whitespaces).components(separatedBy: "=")
                if kv.count == 2 && kv[0] == "mc_token" {
                    return kv[1]
                }
            }
            return nil
        }()
        
        // SECURITY [SEC-01]: Never accept LocalLLMGatewayService.shared.apiToken as a Companion session token.
        let suppliedToken = queryToken ?? headerToken ?? bearerToken ?? cookieToken ?? ""
        let matchedOneTimePair = (queryPairCode != nil) && Self.constantTimeEquals(queryPairCode ?? "", oneTimePairingCode)
        let matchedSessionToken = Self.constantTimeEquals(suppliedToken, pairingToken)
        // SECURITY: only the Mac itself is trusted without the pairing token/code. Every other peer, including devices on the same
        // Wi-Fi / office LAN, must present either the one-time QR pairing code (`?pair=`) or the `mc_token` session token.
        // Loopback alone is not "the Mac": relay frames and tunnels arrive on 127.0.0.1, and so do requests from any web page
        // in the user's browser (incl. DNS rebinding) — LocalServerTrust rejects those.
        let isLocalMac = LocalServerTrust.isTrustedLocalRequest(remoteIP: remoteIP, headers: headers)

        // Public static brand icon asset route (contains zero user/workspace data; ensures <img> tags always render crisply)
        if method == "GET" && path == "/api/icon/provider" {
            let provId = queryItems.first(where: { $0.name == "id" })?.value ?? "microcode"
            if let png = AIProviderBrandIcon.pngData(for: provId) {
                return makeHTTPResponse(
                    status: "200 OK",
                    contentType: "image/png",
                    extraHeaders: ["Cache-Control": "public, max-age=86400"],
                    body: png
                )
            }
            return makeHTTPResponse(status: "404 Not Found", contentType: "text/plain", body: Data())
        }

        // Pending-approval status polling via scoped one-time pending token (never exposes `pairingToken` while `.pending`)
        if method == "GET" && path == "/api/pair/status",
           let pendingTok = (headers["x-pending-token"] ?? queryItems.first(where: { $0.name == "pending" })?.value),
           !pendingTok.isEmpty,
           let matchedKey = pendingApprovalTokens.keys.first(where: { Self.constantTimeEquals($0, pendingTok) }),
           let pendingDeviceId = pendingApprovalTokens[matchedKey],
           let dev = connectedDevices.first(where: { $0.id == pendingDeviceId }) {
            if dev.approvalState == .rejected {
                pendingApprovalTokens.removeValue(forKey: matchedKey)
                return makeHTTPResponse(status: "403 Forbidden", contentType: "text/plain; charset=utf-8", body: Data("Connection denied on Mac.".utf8))
            }
            if dev.approvalState == .approved {
                pendingApprovalTokens.removeValue(forKey: matchedKey)
                let viaHTTPS = (headers["x-forwarded-proto"]?.lowercased() == "https")
                let extraHeaders = ["Set-Cookie": "mc_token=\(pairingToken); Path=/; SameSite=Lax; HttpOnly" + (viaHTTPS ? "; Secure" : "")]
                let body = (try? JSONSerialization.data(withJSONObject: [
                    "ok": true,
                    "approved": true,
                    "status": dev.approvalState.rawValue,
                    "deviceId": dev.id,
                    "deviceName": dev.name
                ])) ?? Data("{\"ok\":true,\"approved\":true}".utf8)
                return makeHTTPResponse(status: "200 OK", contentType: "application/json; charset=utf-8", extraHeaders: extraHeaders, body: body)
            }
            return makeJSONResponse([
                "ok": true,
                "approved": false,
                "status": dev.approvalState.rawValue,
                "deviceId": dev.id,
                "deviceName": dev.name
            ])
        }

        // 6-Digit Pairing PIN verification endpoint (rate-limited per IP, rotates PIN on success)
        if method == "POST" && path == "/api/pair/verify-pin" {
            let json = (try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any]) ?? [:]
            let suppliedPIN = (json["pin"] as? String) ?? ""
            let result = verifySixDigitPINAttempt(suppliedPIN: suppliedPIN, remoteIP: remoteIP, headers: headers)
            if result.ok {
                let viaHTTPS = (headers["x-forwarded-proto"]?.lowercased() == "https")
                let extraHeaders = ["Set-Cookie": "mc_token=\(pairingToken); Path=/; SameSite=Lax; HttpOnly" + (viaHTTPS ? "; Secure" : "")]
                let body = (try? JSONSerialization.data(withJSONObject: ["ok": true, "token": pairingToken])) ?? Data("{\"ok\":true}".utf8)
                return makeHTTPResponse(status: "200 OK", contentType: "application/json; charset=utf-8", extraHeaders: extraHeaders, body: body)
            } else {
                return makeJSONResponse(["ok": false, "error": result.error ?? "Invalid PIN"], status: "401 Unauthorized")
            }
        }

        guard matchedOneTimePair || matchedSessionToken || isLocalMac else {
            let unauthorizedHTML = """
            <!DOCTYPE html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
            <title>MicroCode Companion — Pair Device</title>
            <style>body{background:#0d0f14;color:#f3f4f6;font-family:-apple-system,BlinkMacSystemFont,sans-serif;display:flex;align-items:center;justify-content:center;min-height:92vh;margin:0;padding:24px;text-align:center}
            .card{width:100%;max-width:360px;background:#161922;border:1px solid rgba(255,255,255,0.1);border-radius:16px;padding:26px}
            h2{margin:0 0 8px;font-size:18px}p{color:#9ca3af;font-size:13.5px;line-height:1.5;margin:0 0 16px}
            input{width:100%;box-sizing:border-box;background:#0d0f14;color:#fff;border:1px solid rgba(255,255,255,0.18);border-radius:10px;padding:12px;font-size:22px;font-family:ui-monospace,SFMono-Regular,Menlo,monospace;letter-spacing:0.28em;text-align:center;outline:none;margin-bottom:10px}
            button{width:100%;background:#f3f4f6;color:#0d0f14;border:none;border-radius:10px;padding:11px;font-size:14px;font-weight:600;cursor:pointer}
            #err{color:#f87171;font-size:12.5px;margin-top:10px;min-height:18px}</style></head>
            <body><div class="card"><div style="display:inline-flex;align-items:center;justify-content:center;width:38px;height:38px;border-radius:10px;background:rgba(255,255,255,0.05);border:1px solid rgba(255,255,255,0.1);margin-bottom:12px;color:#e5e7eb"><svg width="17" height="17" viewBox="0 0 16 16" fill="none"><rect x="3" y="7" width="10" height="7" rx="1.8" stroke="currentColor" stroke-width="1.4"/><path d="M5 7V5a3 3 0 1 1 6 0v2" stroke="currentColor" stroke-width="1.4" stroke-linecap="round"/></svg></div><h2>Pair MicroCode Mobile</h2>
            <p>Scan the QR code in <b>MicroCode → Phone</b> on your Mac, or enter the <b>6-Digit Pairing PIN</b> displayed below the QR code:</p>
            <input id="pinBox" type="tel" inputmode="numeric" maxlength="7" placeholder="000 000" autocomplete="one-time-code">
            <button onclick="unlockPIN()">Unlock with PIN</button>
            <div id="err"></div></div>
            <script>
            async function unlockPIN(){
              const pin=document.getElementById('pinBox').value.replace(/\\D/g,'');
              const err=document.getElementById('err');
              if(pin.length!==6){err.textContent='Enter the 6-digit PIN shown on your Mac.';return;}
              err.textContent='Verifying…';
              try{
                const r=await fetch('/api/pair/verify-pin',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({pin})});
                const j=await r.json();
                if(j&&j.ok){window.location.href='/';}else{err.textContent=(j&&j.error)||'Incorrect PIN.';}
              }catch(e){err.textContent='Network error.';}
            }
            document.getElementById('pinBox').addEventListener('keydown',e=>{if(e.key==='Enter')unlockPIN();});
            </script></body></html>
            """
            return makeHTTPResponse(status: "401 Unauthorized", contentType: "text/html; charset=utf-8", body: Data(unauthorizedHTML.utf8))
        }
        
        // Rotate the one-time QR pairing code immediately on redemption so the scanned URL cannot be reused from history.
        if matchedOneTimePair {
            oneTimePairingCode = Self.generateSecureToken()
            regenerateQRCode()
        }

        // SECURITY [SEC-07]: Enforce Mac-side new device approval BEFORE `/v1/*` and all authenticated routes.
        // Never set `mc_token` cookie or embed `pairingToken` in HTML while the device is `.pending`.
        let device = recordConnectedDevice(headers: headers, remoteIP: remoteIP, isLocalMac: isLocalMac)
        if !isLocalMac {
            if device.approvalState == .rejected {
                return makeHTTPResponse(status: "403 Forbidden", contentType: "text/plain; charset=utf-8", body: Data("Connection denied on Mac.".utf8))
            }
            if path == "/api/pair/status" {
                return makeJSONResponse([
                    "ok": true,
                    "approved": device.approvalState == .approved,
                    "status": device.approvalState.rawValue,
                    "deviceId": device.id,
                    "deviceName": device.name
                ])
            }
            if device.approvalState == .pending {
                promptMacApprovalIfNeeded(for: device)
                if method == "GET" && path == "/" {
                    let pendingTok = issuePendingApprovalToken(for: device.id)
                    let pendingHTML = buildPendingApprovalHTML(device: device, pendingToken: pendingTok)
                    return makeHTTPResponse(status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(pendingHTML.utf8))
                }
                return makeJSONResponse(["ok": false, "error": "Pending approval on Mac"], status: "403 Forbidden")
            }
        } else if path == "/api/pair/status" {
            return makeJSONResponse(["ok": true, "approved": true, "status": "approved", "deviceId": device.id])
        }

        // OpenAI-compatible `/v1/*` Local LLM Gateway endpoints (only reachable after device approval)
        if (path.hasPrefix("/v1/") || path == "/models" || path == "/api/tags"), let conn = connection {
            await LocalLLMGatewayService.shared.handleDirectOpenAIEndpoint(
                method: method,
                path: path,
                bodyData: bodyData,
                on: conn
            )
            return nil
        }

        // State-changing `/api/*` companion requests must carry the token in the custom `X-Companion-Token` header.
        // Reverse-proxied dev servers under `/preview/*` (and root-escaped sub-requests from a `/preview/*` iframe) are authenticated by `matchedSessionToken || isLocalMac`.
        let postCustomToken = headers["x-companion-token"] ?? ""
        let refererPreviewTarget = Self.extractPreviewTargetFromReferer(headers["referer"])
        let isCompanionControlAPI = path.hasPrefix("/api/") && (
            path == "/api/send" || path == "/api/stop" || path.hasPrefix("/api/preview/") ||
            path.hasPrefix("/api/git/") || path.hasPrefix("/api/terminal/") || path.hasPrefix("/api/model/") ||
            path.hasPrefix("/api/plan/") || path.hasPrefix("/api/tool/") || path.hasPrefix("/api/workspace/") ||
            path.hasPrefix("/api/session/") || path.hasPrefix("/api/run") || path.hasPrefix("/api/pair/")
        )
        if method == "POST" && !path.hasPrefix("/preview/") && (isCompanionControlAPI || refererPreviewTarget == nil),
           !Self.constantTimeEquals(postCustomToken, pairingToken) {
            return makeJSONResponse(["ok": false, "error": "Missing X-Companion-Token header"], status: "403 Forbidden")
        }

        return await handleAuthenticatedRoute(
            method: method,
            path: path,
            rawTarget: rawTarget,
            queryItems: queryItems,
            headers: headers,
            bodyData: bodyData,
            connection: connection,
            sessionToken: pairingToken,
            cookieName: "mc_token",
            localLLMGatewayInfo: nil,
            remoteIP: remoteIP
        )
    }

    private func issuePendingApprovalToken(for deviceId: String) -> String {
        if let existing = pendingApprovalTokens.first(where: { $0.value == deviceId })?.key {
            return existing
        }
        if pendingApprovalTokens.count > 64 {
            pendingApprovalTokens.removeAll()
        }
        let token = Self.generateSecureToken()
        pendingApprovalTokens[token] = deviceId
        return token
    }

    nonisolated static func extractPreviewTargetFromReferer(_ referer: String?) -> String? {
        guard let ref = referer, let range = ref.range(of: "/preview/") else { return nil }
        let after = ref[range.upperBound...]
        let segEnd = after.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? after.endIndex
        let seg = String(after[..<segEnd])
        if seg == "local" { return "local" }
        if let port = Int(seg), (1...65535).contains(port) { return String(port) }
        return nil
    }

    func handleAuthenticatedRoute(
        method: String,
        path: String,
        rawTarget: String? = nil,
        queryItems: [URLQueryItem],
        headers: [String: String],
        bodyData: Data,
        connection: NWConnection?,
        sessionToken: String,
        cookieName: String = "mc_token",
        localLLMGatewayInfo: (nodeName: String, apiToken: String)? = nil,
        remoteIP: String = "127.0.0.1"
    ) async -> Data? {
        // Reverse-proxy authenticated local dev servers (/preview/<port>/*) over LAN, Tailscale, or 4G/5G Tunnel
        if path.hasPrefix("/preview/") {
            return await handlePreviewReverseProxy(
                method: method,
                rawTarget: rawTarget ?? path,
                headers: headers,
                bodyData: bodyData,
                remoteIP: remoteIP
            )
        }

        // Route endpoints
        switch (method, path) {
        case ("GET", "/"):
            if localLLMGatewayInfo != nil {
                if let srv = await LocalLLMService.shared.ensureAnyLocalLLMServerRunning(),
                   let firstModel = srv.models.first?.id {
                    let currentMode = UserDefaults.standard.string(forKey: "aiKeyMode") ?? ""
                    let currentModel = (appState ?? AppState.shared)?.aiModel ?? ""
                    let validModels = Set(srv.models.map(\.id))
                    let targetModel = (currentMode == "local" && validModels.contains(currentModel)) ? currentModel : firstModel
                    selectRemoteModel(mode: "local", provider: "local", modelId: targetModel)
                }
            }
            IDEBrowserAutomationService.shared.scanActivePorts()
            let html = buildMobileCompanionHTML(token: sessionToken, localLLMGatewayInfo: localLLMGatewayInfo)
            // HttpOnly: the page never reads the cookie from JS. SameSite=Lax allows 1-Click SSO links & iframe sub-resources cleanly.
            let viaHTTPS = (headers["x-forwarded-proto"]?.lowercased() == "https")
            let extraHeaders = ["Set-Cookie": "\(cookieName)=\(sessionToken); Path=/; SameSite=Lax; HttpOnly" + (viaHTTPS ? "; Secure" : "")]
            return makeHTTPResponse(status: "200 OK", contentType: "text/html; charset=utf-8", extraHeaders: extraHeaders, body: Data(html.utf8))

        case ("GET", "/manifest.json"):
            return makeHTTPResponse(status: "200 OK", contentType: "application/manifest+json; charset=utf-8", body: buildPWAManifestJSON())

        case ("GET", "/sw.js"):
            return makeHTTPResponse(status: "200 OK", contentType: "application/javascript; charset=utf-8", body: buildPWAServiceWorkerJS())

        case ("GET", "/apple-touch-icon.png"):
            return makeHTTPResponse(
                status: "200 OK",
                contentType: "image/png",
                extraHeaders: ["Cache-Control": "public, max-age=3600"],
                body: buildTouchIconPNGData()
            )
            
        case ("GET", "/api/state"):
            let statePayload = buildCompanionStateJSON()
            return makeHTTPResponse(status: "200 OK", contentType: "application/json; charset=utf-8", body: statePayload)
            
        case ("GET", "/api/stream"):
            if headers["x-dotmini-relay"] == "1" {
                let statePayload = buildCompanionStateJSON()
                let stateStr = String(data: statePayload, encoding: .utf8) ?? "{}"
                let sseFrame = "retry: 1200\ndata: \(stateStr)\n\n"
                return makeHTTPResponse(
                    status: "200 OK",
                    contentType: "text/event-stream; charset=utf-8",
                    extraHeaders: ["Cache-Control": "no-cache"],
                    body: Data(sseFrame.utf8)
                )
            }
            if let conn = connection {
                registerSSEConnection(conn)
                return nil
            }
            let statePayload = buildCompanionStateJSON()
            return makeHTTPResponse(status: "200 OK", contentType: "application/json; charset=utf-8", body: statePayload)
            
        case ("GET", "/api/models"):
            if LocalLLMService.shared.detectedServers.filter({ $0.isOnline && !$0.models.isEmpty }).isEmpty {
                _ = await LocalLLMService.shared.ensureAnyLocalLLMServerRunning()
            }
            let models = buildAvailableModelsPayload()
            return makeJSONResponse(["ok": true, "models": models])
            
        case ("GET", "/api/icon/provider"):
            let provId = queryItems.first(where: { $0.name == "id" })?.value ?? "microcode"
            if let png = AIProviderBrandIcon.pngData(for: provId) {
                return makeHTTPResponse(
                    status: "200 OK",
                    contentType: "image/png",
                    extraHeaders: ["Cache-Control": "public, max-age=86400"],
                    body: png
                )
            }
            return makeHTTPResponse(status: "404 Not Found", contentType: "text/plain", body: Data())
            
        case ("POST", "/api/send"):
            if let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] {
                let rawPrompt = (json["prompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let rawAtts = (json["attachments"] as? [[String: Any]]) ?? []
                let builtAtts = buildMobileAttachments(from: rawAtts)
                if !rawPrompt.isEmpty || !builtAtts.isEmpty {
                    let effectivePrompt = rawPrompt.isEmpty ? "Analyze the attached file(s)." : rawPrompt
                    let enqueueOnly = (json["enqueue"] as? Bool) ?? false
                    dispatchRemotePrompt(effectivePrompt, enqueueOnly: enqueueOnly, attachments: builtAtts)
                    broadcastSSEStateNow()
                    return makeJSONResponse(["ok": true, "attached": builtAtts.count])
                }
            }
            return makeJSONResponse(["ok": false, "error": "Empty prompt and no attachments"], status: "400 Bad Request")

        case ("GET", "/api/preview/ports"):
            await IDEBrowserAutomationService.shared.scanActivePortsNow()
            return makeJSONResponse(buildPreviewPortsPayload())

        case ("POST", "/api/preview/start"):
            let wsPath = currentCompanionWorkspacePath()
            if !wsPath.isEmpty && wsPath != "__general__" {
                let wsURL = URL(fileURLWithPath: wsPath)
                if AppState.shared?.workspaceFolder?.standardizedFileURL.path != wsURL.standardizedFileURL.path {
                    AppState.shared?.workspaceFolder = wsURL
                }
            }
            AppState.shared?.showPreviewInspector(tab: "web")
            DeviceRuntimeService.shared.showingEmbeddedDeviceDock = true
            DeviceRuntimeService.shared.embeddedDockMode = .web
            PreviewDockService.shared.isDockVisible = true
            PreviewDockService.shared.selectTab(id: "web")

            await UniversalAppPreviewBridge.shared.buildAndPreview()
            await IDEBrowserAutomationService.shared.scanActivePortsNow()
            for _ in 0..<12 {
                if DeviceRuntimeService.shared.lastDetectedDevServerPort != nil
                    || DeviceRuntimeService.shared.targetWebURL != nil
                    || !IDEBrowserAutomationService.shared.activePortProcesses.isEmpty {
                    break
                }
                try? await Task.sleep(nanoseconds: 150_000_000)
                await IDEBrowserAutomationService.shared.scanActivePortsNow()
            }
            broadcastSSEStateNow()
            return makeJSONResponse(buildPreviewPortsPayload())

        case ("POST", "/api/preview/tunnel"):
            let json = (try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any]) ?? [:]
            let port = (json["port"] as? Int) ?? Int((json["port"] as? String) ?? "") ?? 0
            let action = (json["action"] as? String) ?? "start"
            guard (1...65535).contains(port) else {
                return makeJSONResponse(["ok": false, "error": "Invalid port"], status: "400 Bad Request")
            }
            if action == "stop" {
                DevPortTunnelService.shared.stopTunnel(for: port)
            } else {
                DevPortTunnelService.shared.startTunnel(for: port)
                try? await Task.sleep(nanoseconds: 450_000_000)
            }
            return makeJSONResponse(buildPreviewPortsPayload())

        case ("GET", "/api/files/search"):
            let q = queryItems.first(where: { $0.name == "q" })?.value ?? ""
            return makeJSONResponse(["ok": true, "files": searchWorkspaceFiles(query: q)])

        case ("GET", "/api/files/read"):
            let p = queryItems.first(where: { $0.name == "path" })?.value ?? ""
            return makeJSONResponse(readWorkspaceFileSafe(relativePath: p))

        case ("GET", "/api/git/status"):
            return makeJSONResponse(await handleGitStatus())

        case ("GET", "/api/git/diff"):
            let p = queryItems.first(where: { $0.name == "path" })?.value ?? ""
            let staged = (queryItems.first(where: { $0.name == "staged" })?.value == "1")
            return makeJSONResponse(await handleGitDiff(filePath: p, staged: staged))

        case ("POST", "/api/git/action"):
            let json = (try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any]) ?? [:]
            let action = (json["action"] as? String) ?? ""
            return makeJSONResponse(await handleGitAction(action: action, body: json))

        case ("GET", "/api/terminal/scripts"):
            return makeJSONResponse(["ok": true, "scripts": discoverWorkspaceQuickScripts()])

        case ("POST", "/api/terminal/exec"):
            let json = (try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any]) ?? [:]
            let command = (json["command"] as? String) ?? ""
            return makeJSONResponse(await executeMobileTerminalCommand(command))
            
        case ("POST", "/api/model/select"):
            if let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any],
               let mode = json["mode"] as? String,
               let provider = json["provider"] as? String,
               let modelId = json["modelId"] as? String {
                selectRemoteModel(mode: mode, provider: provider, modelId: modelId)
                broadcastSSEStateNow()
                return makeJSONResponse(["ok": true])
            }
            return makeJSONResponse(["ok": false, "error": "Invalid model payload"], status: "400 Bad Request")
            
        case ("POST", "/api/stop"):
            AgentService.shared.stopGeneration()
            ACPHostService.shared.stopActiveAgent()
            broadcastSSEStateNow()
            return makeJSONResponse(["ok": true])
            
        case ("POST", "/api/plan/approve"):
            ImplementationPlanManager.shared.approve()
            broadcastSSEStateNow()
            return makeJSONResponse(["ok": true])
            
        case ("POST", "/api/plan/reject"):
            ImplementationPlanManager.shared.reject()
            broadcastSSEStateNow()
            return makeJSONResponse(["ok": true])
            
        case ("POST", "/api/tool/approve"):
            ToolApprovalManager.shared.approve()
            broadcastSSEStateNow()
            return makeJSONResponse(["ok": true])
            
        case ("POST", "/api/tool/reject"):
            ToolApprovalManager.shared.reject()
            broadcastSSEStateNow()
            return makeJSONResponse(["ok": true])
            
        case ("POST", "/api/workspace/switch"):
            if let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] {
                let targetPath = (json["path"] as? String) ?? ""
                let sessionId = json["sessionId"] as? String
                switchRemoteWorkspace(path: targetPath, sessionId: sessionId)
                broadcastSSEStateNow()
                return makeJSONResponse(["ok": true])
            }
            return makeJSONResponse(["ok": false, "error": "Invalid workspace payload"], status: "400 Bad Request")
            
        case ("POST", "/api/session/switch"):
            if let json = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any],
               let sessionId = json["sessionId"] as? String {
                switchRemoteSession(sessionId: sessionId)
                broadcastSSEStateNow()
                return makeJSONResponse(["ok": true])
            }
            return makeJSONResponse(["ok": false], status: "400 Bad Request")
            
        case ("GET", "/api/devices"):
            let wsPath = currentCompanionWorkspacePath()
            await DeviceRuntimeService.shared.refresh(
                workspace: (wsPath.isEmpty || wsPath == "__general__") ? nil : URL(fileURLWithPath: wsPath)
            )
            return makeJSONResponse([
                "devices": DeviceRuntimeService.shared.companionDevicesPayload(),
                "workspace": wsPath.isEmpty ? "__general__" : wsPath
            ])

        case ("GET", "/api/run/status"):
            return makeJSONResponse(DeviceRuntimeService.shared.companionRunStatusPayload())

        case ("POST", "/api/run"):
            let json = (try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any]) ?? [:]
            let requestedDevice = (json["deviceId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let wsPath = currentCompanionWorkspacePath()
            let result = await DeviceRuntimeService.shared.companionStartRun(
                deviceID: (requestedDevice?.isEmpty ?? true) ? nil : requestedDevice,
                workspacePath: (wsPath.isEmpty || wsPath == "__general__") ? nil : wsPath
            )
            broadcastSSEStateNow()
            return makeJSONResponse(["ok": result.ok, "message": result.message], status: result.ok ? "200 OK" : "409 Conflict")

        case ("POST", "/api/session/new"):
            let requestedPath = (try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any])?["projectPath"] as? String
            createRemoteSession(projectPath: requestedPath)
            broadcastSSEStateNow()
            return makeJSONResponse(["ok": true])
            
        default:
            // Transparently proxy root-escaped Vite/Next/React/SvelteKit/API requests originating from a `/preview/<port|local>/` iframe
            if let refTarget = Self.extractPreviewTargetFromReferer(headers["referer"]) {
                let targetWithPrefix = "/preview/\(refTarget)\(rawTarget ?? path)"
                return await handlePreviewReverseProxy(
                    method: method,
                    rawTarget: targetWithPrefix,
                    headers: headers,
                    bodyData: bodyData
                )
            }
            if path.hasPrefix("/@vite/") || path.hasPrefix("/@fs/") || path.hasPrefix("/@id/") || path.hasPrefix("/@react-refresh") || path.hasPrefix("/_next/") {
                if let fallbackPort = IDEBrowserAutomationService.shared.bestActivePort(forWorkspace: currentCompanionWorkspacePath()) ?? DeviceRuntimeService.shared.lastDetectedDevServerPort {
                    let targetWithPrefix = "/preview/\(fallbackPort)\(rawTarget ?? path)"
                    return await handlePreviewReverseProxy(
                        method: method,
                        rawTarget: targetWithPrefix,
                        headers: headers,
                        bodyData: bodyData
                    )
                }
            }
            return makeJSONResponse(["ok": false, "error": "Not found"], status: "404 Not Found")
        }
    }
    
    // MARK: - Real-Time Server-Sent Events (SSE) Streaming Engine
    
    private func registerSSEConnection(_ connection: NWConnection) {
        let connId = UUID()
        sseConnections[connId] = connection
        
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                Task { @MainActor [weak self] in
                    self?.sseConnections.removeValue(forKey: connId)
                }
            default:
                break
            }
        }
        
        let initialPayload = buildCompanionStateJSON()
        lastBroadcastFingerprint = cachedStateFingerprint
        let initialJSON = String(data: initialPayload, encoding: .utf8) ?? "{}"
        let sseHeaderAndFirstFrame = [
            "HTTP/1.1 200 OK",
            "Content-Type: text/event-stream; charset=utf-8",
            "Cache-Control: no-cache, no-transform",
            "Connection: keep-alive",
            "X-Accel-Buffering: no",
            // No CORS: the companion web app is same-origin; a wildcard let any web page read the stream.
            "",
            "data: \(initialJSON)\n\n"
        ].joined(separator: "\r\n")
        
        connection.send(content: Data(sseHeaderAndFirstFrame.utf8), completion: .contentProcessed { [weak self] error in
            if error != nil {
                Task { @MainActor [weak self] in
                    self?.sseConnections.removeValue(forKey: connId)
                    connection.cancel()
                }
            }
        })
        
        ensureSSEBroadcastTimerRunning()
    }
    
    private func ensureSSEBroadcastTimerRunning() {
        guard sseBroadcastTimer == nil else { return }
        sseBroadcastTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tickSSEBroadcast()
            }
        }
    }
    
    func broadcastSSEStateNow() {
        cachedStateFingerprint = ""
        scheduleCloudShadowPush(immediate: false)
        guard !sseConnections.isEmpty else { return }
        tickSSEBroadcast(force: true)
    }
    
    private func tickSSEBroadcast(force: Bool = false) {
        guard !sseConnections.isEmpty else {
            sseBroadcastTimer?.invalidate()
            sseBroadcastTimer = nil
            return
        }
        sseTickCounter &+= 1
        if sseTickCounter % 8 == 0 {
            syncSleepAssertionAndPushEvents()
        }
        let payload = buildCompanionStateJSON()
        if force || cachedStateFingerprint != lastBroadcastFingerprint {
            lastBroadcastFingerprint = cachedStateFingerprint
            scheduleCloudShadowPush(immediate: false)
            let jsonString = String(data: payload, encoding: .utf8) ?? "{}"
            let frameData = Data("data: \(jsonString)\n\n".utf8)
            for (id, conn) in sseConnections {
                conn.send(content: frameData, completion: .contentProcessed { [weak self] error in
                    if error != nil {
                        Task { @MainActor [weak self] in
                            self?.sseConnections.removeValue(forKey: id)
                            conn.cancel()
                        }
                    }
                })
            }
        } else if sseTickCounter % 100 == 0 {
            // Send lightweight SSE heartbeat comment every ~12s to keep proxies/Safari alive
            let pingData = Data(": keepalive\n\n".utf8)
            for (id, conn) in sseConnections {
                conn.send(content: pingData, completion: .contentProcessed { [weak self] error in
                    if error != nil {
                        Task { @MainActor [weak self] in
                            self?.sseConnections.removeValue(forKey: id)
                            conn.cancel()
                        }
                    }
                })
            }
        }
    }

    /// Extracts the real client IP, honoring `CF-Connecting-IP` / `X-Forwarded-For` ONLY when the request
    /// arrives over loopback from our own Dotmini relay (`x-dotmini-relay: 1`). Never trust spoofed headers from LAN peers.
    nonisolated static func effectiveClientIP(remoteIP: String, headers: [String: String]) -> (ip: String, isTrustedRelay: Bool) {
        let isTrustedRelay = LocalServerTrust.isLoopbackAddress(remoteIP) && headers["x-dotmini-relay"] == "1"
        if isTrustedRelay,
           let forwarded = headers["cf-connecting-ip"] ?? headers["x-forwarded-for"],
           let first = forwarded.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespaces),
           !first.isEmpty {
            return (first, true)
        }
        return (remoteIP, isTrustedRelay)
    }

    @discardableResult
    func recordConnectedDevice(headers: [String: String], remoteIP: String, isLocalMac: Bool = false) -> ConnectedPhoneDevice {
        let ua = headers["user-agent"] ?? ""
        let resolvedClient = Self.effectiveClientIP(remoteIP: remoteIP, headers: headers)
        let effectiveIP = resolvedClient.ip
        let via: String = {
            if resolvedClient.isTrustedRelay || effectiveIP == "127.0.0.1" { return "Online Tunnel" }
            let octets = effectiveIP.split(separator: ".").compactMap { Int($0) }
            if octets.count == 4 && octets[0] == 100 && octets[1] >= 64 && octets[1] <= 127 {
                return "Tailscale VPN"
            }
            return "Same Wi-Fi / LAN"
        }()
        
        let deviceName: String = {
            if ua.contains("iPhone") { return "iPhone (iOS)" }
            if ua.contains("iPad") { return "iPad (iPadOS)" }
            if ua.contains("Android") { return "Android Phone" }
            if ua.contains("Macintosh") { return "Mac Browser" }
            return "Mobile Browser"
        }()
        
        let deviceId = "\(deviceName)-\(effectiveIP)"
        let now = Date()
        if let idx = connectedDevices.firstIndex(where: { $0.id == deviceId }) {
            connectedDevices[idx].lastSeenAt = now
            connectedDevices[idx].connectionVia = via
            return connectedDevices[idx]
        } else {
            let initialApproval: PhoneDeviceApprovalState = {
                if isLocalMac || !requireMacApprovalForNewDevices || approvedDeviceIDs.contains(deviceId) {
                    return .approved
                }
                return .pending
            }()
            let created = ConnectedPhoneDevice(
                id: deviceId,
                name: deviceName,
                ipAddress: effectiveIP,
                connectionVia: via,
                firstConnectedAt: now,
                lastSeenAt: now,
                approvalState: initialApproval
            )
            connectedDevices.insert(created, at: 0)
            if !UserDefaults.standard.bool(forKey: Self.hasConnectedDeviceDefaultsKey) {
                UserDefaults.standard.set(true, forKey: Self.hasConnectedDeviceDefaultsKey)
            }
            return created
        }
    }

    private func promptMacApprovalIfNeeded(for device: ConnectedPhoneDevice) {
        guard !promptedPendingDeviceIDs.contains(device.id) else { return }
        promptedPendingDeviceIDs.insert(device.id)
        notifyMacNewPendingDeviceNonBlocking(device)
    }

    private func buildPendingApprovalHTML(device: ConnectedPhoneDevice, pendingToken: String) -> String {
        return """
        <!DOCTYPE html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
        <title>MicroCode Companion — Approve Session</title>
        <style>body{background:#09090b;color:#f4f4f5;font-family:-apple-system,BlinkMacSystemFont,sans-serif;display:flex;align-items:center;justify-content:center;min-height:92vh;margin:0;padding:24px;text-align:center}
        .card{width:100%;max-width:360px;background:#121215;border:1px solid rgba(255,255,255,0.1);border-radius:14px;padding:26px}
        h2{margin:0 0 8px;font-size:17px;font-weight:600}p{color:#a1a1aa;font-size:13px;line-height:1.5;margin:0 0 12px}
        .meta{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:11.5px;color:#d4d4d8;background:rgba(255,255,255,0.05);padding:8px 10px;border-radius:8px;margin-bottom:14px}
        input{width:100%;box-sizing:border-box;background:#09090b;color:#fff;border:1px solid rgba(255,255,255,0.16);border-radius:9px;padding:10px;font-size:20px;font-family:ui-monospace,SFMono-Regular,Menlo,monospace;letter-spacing:0.26em;text-align:center;outline:none;margin-bottom:8px}
        button{width:100%;background:#f4f4f5;color:#09090b;border:none;border-radius:9px;padding:10px;font-size:13.5px;font-weight:600;cursor:pointer}
        #pinErr{color:#f87171;font-size:12px;margin-top:8px;min-height:16px}</style></head>
        <body><div class="card"><h2>Confirm Connection</h2>
        <p id="statusDesc">Click <b>Approve</b> in <b>MicroCode → Phone</b> on your Mac, or enter your <b>6-Digit Pairing PIN</b> below:</p>
        <div class="meta">\(device.name) · \(device.ipAddress)</div>
        <input id="pinBox" type="tel" inputmode="numeric" maxlength="7" placeholder="000 000" autocomplete="one-time-code">
        <button onclick="unlockPIN()">Approve with PIN</button>
        <div id="pinErr"></div></div>
        <script>
        if (window.location.search) { try { window.history.replaceState(null, "", window.location.pathname); } catch (_) {} }
        async function unlockPIN() {
          const pin = document.getElementById("pinBox").value.replace(/\\D/g, "");
          const err = document.getElementById("pinErr");
          if (pin.length !== 6) { err.textContent = "Enter the 6-digit PIN shown on your Mac."; return; }
          err.textContent = "Verifying…";
          try {
            const r = await fetch("/api/pair/verify-pin", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ pin }) });
            const j = await r.json();
            if (j && j.ok) { window.location.reload(); } else { err.textContent = (j && j.error) || "Incorrect PIN."; }
          } catch (_) { err.textContent = "Network error."; }
        }
        document.getElementById("pinBox").addEventListener("keydown", e => { if (e.key === "Enter") unlockPIN(); });
        setInterval(async () => {
          try {
            const r = await fetch("/api/pair/status", { headers: { "X-Pending-Token": "\(pendingToken)" } });
            if (r.status === 403) { document.getElementById("statusDesc").textContent = "Connection was denied on your Mac."; return; }
            const j = await r.json();
            if (j && j.approved) { window.location.reload(); }
          } catch (_) {}
        }, 1200);
        </script></body></html>
        """
    }
    
    private func selectRemoteModel(mode: String, provider: String, modelId: String) {
        guard let state = appState ?? AppState.shared else { return }
        switch mode {
        case "enterprise":
            EnterpriseAIAuthService.shared.activateEnterpriseSelection(profileId: provider, modelId: modelId)
        case "acp":
            let configs = ACPHostService.shared.registeredConfigs
            if let cfg = configs.first(where: { $0.id.uuidString == provider || $0.type.engineId == provider }) {
                AgentWorkspaceBarState.switchToACPConfig(cfg, appState: state)
                if !modelId.isEmpty {
                    state.aiModel = modelId
                    state.saveSettings()
                }
            }
        case "subscription":
            ACPHostService.shared.activeAgentId = nil
            if let subType = SubscriptionProviderType(rawValue: provider) {
                SubscriptionAuthManager.shared.activeProvider = subType
                UserDefaults.standard.set(subType.rawValue, forKey: "subscriptionActiveProvider")
                UserDefaults.standard.set("subscription", forKey: "aiKeyMode")
                state.aiProvider = subType.aiProviderID
                state.aiModel = modelId
                state.saveSettings()
            }
        case "local":
            ACPHostService.shared.activeAgentId = nil
            UserDefaults.standard.set("local", forKey: "aiKeyMode")
            state.aiProvider = "local"
            state.aiModel = modelId
            LocalLLMService.shared.selectModelAcrossServers(modelId: modelId)
            state.saveSettings()
        case "cloud":
            ACPHostService.shared.activeAgentId = nil
            UserDefaults.standard.set("cloud", forKey: "aiKeyMode")
            state.aiProvider = "omni"
            state.aiModel = modelId
            state.saveSettings()
        default:
            ACPHostService.shared.activeAgentId = nil
            UserDefaults.standard.set("direct", forKey: "aiKeyMode")
            state.aiProvider = provider
            state.aiModel = modelId
            state.saveSettings()
        }
        cachedStateFingerprint = ""
    }
    
    private func switchRemoteWorkspace(path: String, sessionId: String? = nil) {
        let agent = AgentService.shared
        let state = appState ?? AppState.shared
        let canonicalTarget = AgentService.canonicalWorkspacePath(path)
        
        if let sid = sessionId, !sid.isEmpty, agent.chatSessions.contains(where: { $0.id == sid }) {
            agent.switchChat(to: sid)
        } else if let target = canonicalTarget {
            let matchingChats = agent.chats(for: target)
            if let existingChat = matchingChats.first {
                agent.switchChat(to: existingChat.id)
            } else {
                _ = agent.createNewChat(projectPath: target)
            }
            agent.setWorkspace(target)
        } else {
            let unassignedChats = agent.chats(for: nil)
            if let generalChat = unassignedChats.first {
                agent.switchChat(to: generalChat.id)
            } else {
                _ = agent.createNewChat(projectPath: nil)
            }
        }
        
        if let target = canonicalTarget {
            let folderURL = URL(fileURLWithPath: target)
            if AgentService.canonicalWorkspacePath(state?.workspaceFolder?.path) != target {
                Task { @MainActor in
                    await state?.openWorkspace(url: folderURL)
                }
            }
        }
        cachedStateFingerprint = ""
    }
    
    private func switchRemoteSession(sessionId: String) {
        let agent = AgentService.shared
        let state = appState ?? AppState.shared
        agent.switchChat(to: sessionId)
        if let chat = agent.chatSessions.first(where: { $0.id == sessionId }),
           let canonicalPath = AgentService.canonicalWorkspacePath(chat.projectPath) {
            agent.setWorkspace(canonicalPath)
            let folderURL = URL(fileURLWithPath: canonicalPath)
            if AgentService.canonicalWorkspacePath(state?.workspaceFolder?.path) != canonicalPath {
                Task { @MainActor in
                    await state?.openWorkspace(url: folderURL)
                }
            }
        }
        cachedStateFingerprint = ""
    }
    
    private func createRemoteSession(projectPath: String?) {
        let agent = AgentService.shared
        let state = appState ?? AppState.shared
        let resolvedPath: String? = {
            if let explicit = AgentService.canonicalWorkspacePath(projectPath) {
                return explicit
            }
            return AgentService.canonicalWorkspacePath(agent.currentWorkspace ?? state?.workspaceFolder?.path)
        }()
        _ = agent.createNewChat(projectPath: resolvedPath)
        if let path = resolvedPath, !path.isEmpty {
            agent.setWorkspace(path)
            let folderURL = URL(fileURLWithPath: path)
            if AgentService.canonicalWorkspacePath(state?.workspaceFolder?.path) != path {
                Task { @MainActor in
                    await state?.openWorkspace(url: folderURL)
                }
            }
        }
        cachedStateFingerprint = ""
    }
    
    private func dispatchRemotePrompt(_ prompt: String, enqueueOnly: Bool = false, attachments: [AIAttachment] = []) {
        let agent = AgentService.shared
        let state = appState ?? AppState.shared
        let provider = state?.aiProvider ?? UserDefaults.standard.string(forKey: "aiProvider") ?? "gemini"
        let model = state?.aiModel ?? UserDefaults.standard.string(forKey: "aiModel") ?? "gemini-2.5-flash"
        let apiKey = state?.resolveApiKey(for: provider) ?? ""
        
        if let ws = state?.workspaceFolder?.path, agent.currentWorkspace != ws {
            agent.setWorkspace(ws)
        }
        
        if enqueueOnly && agent.isLoading {
            agent.enqueueMessage(
                prompt,
                attachments: attachments
            )
        } else {
            agent.startOrEnqueueMessage(
                prompt,
                provider: provider,
                model: model,
                apiKey: apiKey,
                attachments: attachments
            )
        }
        scheduleCloudShadowPush(immediate: true)
    }
    
    // MARK: - Rich Real-Time Companion State Builder
    
    private func currentModelDisplayLabel() -> String {
        let state = appState ?? AppState.shared
        let keyMode = UserDefaults.standard.string(forKey: "aiKeyMode") ?? "subscription"
        let activeModelId = state?.aiModel ?? ""
        let activeProvId = state?.aiProvider ?? "gemini"
        
        if keyMode == "enterprise" {
            let pName = EnterpriseAIAuthService.shared.activeProfile?.name ?? "Enterprise"
            let mName = activeModelId.isEmpty ? "Default" : AIModelCatalog.formatModelName(activeModelId)
            return "Enterprise · \(pName) : \(mName)"
        } else if keyMode == "acp" || ACPHostService.shared.activeAgentId != nil {
            let acpHost = ACPHostService.shared
            let cfg = acpHost.registeredConfigs.first(where: { $0.id == acpHost.activeAgentId })
            let aName = cfg?.name ?? activeProvId.uppercased()
            let mName = activeModelId.isEmpty ? "CLI" : AIModelCatalog.formatModelName(activeModelId)
            return "ACP · \(aName) : \(mName)"
        } else if keyMode == "subscription" {
            let activeSub = UserDefaults.standard.string(forKey: "subscriptionActiveProvider")
            let provType = activeSub.flatMap { SubscriptionProviderType(rawValue: $0) }
            if let info = SubscriptionAuthManager.shared.findModel(id: activeModelId, provider: provType) ?? SubscriptionAuthManager.shared.findModel(id: activeModelId) {
                let pName = info.provider.displayName.components(separatedBy: " ").first ?? "Subscription"
                return "Subscription · \(pName) : \(info.name)"
            }
            let pName = provType?.displayName.components(separatedBy: " ").first ?? "Gemini"
            let mName = activeModelId.isEmpty ? "Default" : AIModelCatalog.formatModelName(activeModelId)
            return "Subscription · \(pName) : \(mName)"
        } else if keyMode == "local" || activeProvId == "local" {
            let mName = activeModelId.isEmpty ? "Local Model" : AIModelCatalog.formatModelName(activeModelId)
            return "Local LLM · \(mName)"
        } else if keyMode == "cloud" || activeProvId == "omni" {
            let mName = AIModelCatalog.shared.model(id: activeModelId)?.name ?? AIModelCatalog.formatModelName(activeModelId)
            return "Sovereign AI · \(mName)"
        } else {
            let pName = AIModelCatalog.shared.provider(activeProvId)?.name ?? activeProvId.uppercased()
            let mName = AIModelCatalog.shared.model(id: activeModelId)?.name ?? AIModelCatalog.formatModelName(activeModelId)
            return "BYOK · \(pName) : \(mName)"
        }
    }
    
    private static func inferBrandIconId(fromModelId rawModelId: String, fallbackProvider: String? = nil) -> String? {
        let m = rawModelId.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if m.contains("claude") || m.contains("anthropic") { return "claude" }
        if m.contains("gemini") || m.contains("gemma") { return "gemini" }
        if m.hasPrefix("gpt") || m.hasPrefix("o1") || m.hasPrefix("o3") || m.hasPrefix("o4") || m.contains("chatgpt") || m.contains("codex") || m.contains("openai") { return "openai" }
        if m.contains("deepseek") { return "deepseek" }
        if m.contains("grok") || m.contains("xai") { return "grok" }
        if m.contains("qwen") { return "qwen" }
        if m.contains("glm") || m.contains("zhipu") { return "glm" }
        if m.contains("omni") || m.contains("dotmini") { return "omni" }
        if let fb = fallbackProvider?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !fb.isEmpty {
            return fb
        }
        return nil
    }

    private func currentProviderBrandId() -> String {
        let state = appState ?? AppState.shared
        let activeModelId = state?.aiModel ?? ""
        let keyMode = UserDefaults.standard.string(forKey: "aiKeyMode") ?? "subscription"
        if keyMode == "enterprise" {
            if let inferred = Self.inferBrandIconId(fromModelId: activeModelId) {
                return inferred
            }
            return EnterpriseAIAuthService.shared.activeProfile?.dialect.brandIconKey ?? "microcode"
        } else if keyMode == "acp" || ACPHostService.shared.activeAgentId != nil {
            if let cfg = ACPHostService.shared.registeredConfigs.first(where: { $0.id == ACPHostService.shared.activeAgentId }) {
                return cfg.type.engineId
            }
            return Self.inferBrandIconId(fromModelId: activeModelId, fallbackProvider: state?.aiProvider) ?? "microcode"
        } else if keyMode == "subscription" {
            if !activeModelId.isEmpty,
               let info = SubscriptionAuthManager.shared.findModel(id: activeModelId) {
                return info.provider.rawValue
            }
            if let inferred = Self.inferBrandIconId(fromModelId: activeModelId) {
                return inferred
            }
            if let sub = UserDefaults.standard.string(forKey: "subscriptionActiveProvider"), !sub.isEmpty {
                return sub
            }
            return "gemini"
        } else if keyMode == "local" {
            return "local"
        } else if keyMode == "cloud" {
            return "omni"
        }
        return Self.inferBrandIconId(fromModelId: activeModelId, fallbackProvider: state?.aiProvider) ?? "gemini"
    }
    
    private func buildAvailableModelsPayload() -> [[String: Any]] {
        let state = appState ?? AppState.shared
        let keyMode = UserDefaults.standard.string(forKey: "aiKeyMode") ?? "subscription"
        let activeModelId = state?.aiModel ?? ""
        let activeProvId = state?.aiProvider ?? ""
        var list: [[String: Any]] = []

        // 0A. Enterprise API Profiles (shown at top when Enterprise profiles exist)
        let entService = EnterpriseAIAuthService.shared
        for prof in entService.profiles {
            let groupTitle = "Enterprise · \(prof.name)"
            let models = prof.availableModels.prefix(25)
            for mId in models {
                let isCurrent = (keyMode == "enterprise" && entService.activeProfileID == prof.id && activeModelId == mId)
                list.append([
                    "group": groupTitle,
                    "mode": "enterprise",
                    "provider": prof.id,
                    "iconId": Self.inferBrandIconId(fromModelId: mId) ?? prof.dialect.brandIconKey,
                    "modelId": mId,
                    "name": AIModelCatalog.formatModelName(mId),
                    "badge": prof.dialect.shortTitle,
                    "active": isCurrent
                ])
            }
        }
        
        // 0B. Local LLM Servers (shown near top when Local mode is active)
        var localItems: [[String: Any]] = []
        for srv in LocalLLMService.shared.detectedServers where srv.isOnline {
            let groupTitle = "Local LLM · \(srv.displayName)"
            for m in srv.models.prefix(30) {
                let isCurrent = ((keyMode == "local" || activeProvId == "local") && activeModelId == m.id)
                localItems.append([
                    "group": groupTitle,
                    "mode": "local",
                    "provider": "local",
                    "iconId": "local",
                    "modelId": m.id,
                    "name": m.displayName,
                    "badge": m.size ?? "Local",
                    "active": isCurrent
                ])
            }
        }
        if keyMode == "local" || activeProvId == "local" {
            list.append(contentsOf: localItems)
        }

        // 0C. External ACP CLI Agents (Claude Code, Codex, AGY, Gemini CLI, Zed, etc.)
        let acpHost = ACPHostService.shared
        for cfg in acpHost.registeredConfigs {
            let engId = cfg.type.engineId
            let groupTitle = "ACP CLI Agent · \(cfg.name)"
            let discovered = LocalEcosystemDiscovery.shared.models(for: engId)
            if discovered.isEmpty {
                let isCurrent = (acpHost.activeAgentId == cfg.id)
                list.append([
                    "group": groupTitle,
                    "mode": "acp",
                    "provider": cfg.id.uuidString,
                    "iconId": engId,
                    "modelId": "",
                    "name": cfg.name,
                    "badge": "ACP CLI",
                    "active": isCurrent
                ])
            } else {
                for m in discovered.prefix(15) {
                    let isCurrent = (acpHost.activeAgentId == cfg.id && activeModelId == m.id)
                    list.append([
                        "group": groupTitle,
                        "mode": "acp",
                        "provider": cfg.id.uuidString,
                        "iconId": engId,
                        "modelId": m.id,
                        "name": m.name,
                        "badge": m.badge.isEmpty ? "ACP" : m.badge,
                        "active": isCurrent
                    ])
                }
            }
        }

        // 1. Subscription Providers
        let connected = Set(SubscriptionAuthManager.shared.connectedProviders())
        let orderedSub = SubscriptionAuthManager.shared.connectedProviders() + SubscriptionProviderType.allCases.filter { !connected.contains($0) }
        for prov in orderedSub {
            let groupTitle = "Subscription · \(prov.displayName)\(connected.contains(prov) ? " (Connected)" : "")"
            for m in prov.modelInfos.prefix(30) {
                let isCurrent = (keyMode == "subscription" && (activeModelId == m.modelID || activeModelId == m.id))
                list.append([
                    "group": groupTitle,
                    "mode": "subscription",
                    "provider": prov.rawValue,
                    "iconId": prov.rawValue,
                    "modelId": m.modelID,
                    "name": m.name,
                    "badge": m.badge,
                    "active": isCurrent
                ])
            }
        }
        
        // 2. BYOK Providers
        let acpSet: Set<String> = ["omni", "agy", "codex", "claude_code", "opencode", "zed", "gemini_cli", "cursor", "goose", "cline", "aider", "local"]
        for prov in AIModelCatalog.shared.providers where !acpSet.contains(prov.id) {
            let groupTitle = "BYOK · \(prov.name)"
            for m in prov.models.prefix(20) {
                let isCurrent = (keyMode == "direct" && activeProvId == prov.id && activeModelId == m.id)
                list.append([
                    "group": groupTitle,
                    "mode": "direct",
                    "provider": prov.id,
                    "iconId": prov.id,
                    "modelId": m.id,
                    "name": m.name,
                    "badge": m.badge,
                    "active": isCurrent
                ])
            }
        }
        
        // 3. Local LLM Servers (when not already placed at top)
        if keyMode != "local" && activeProvId != "local" {
            list.append(contentsOf: localItems)
        }
        
        // 4. Dotmini Sovereign AI
        if let omni = AIModelCatalog.shared.provider("omni") {
            for m in omni.models where m.id.lowercased().hasPrefix("omni") {
                let isCurrent = (keyMode == "cloud" && activeModelId == m.id)
                list.append([
                    "group": "Dotmini Sovereign AI",
                    "mode": "cloud",
                    "provider": "omni",
                    "iconId": "omni",
                    "modelId": m.id,
                    "name": m.name,
                    "badge": m.badge,
                    "active": isCurrent
                ])
            }
        }
        
        return list
    }
    
    private static func extractThoughtsAndCleanContent(_ raw: String) -> (clean: String, thought: String, isStreamingThought: Bool) {
        var working = AIStructuredTurnCodec.stripToolCallArtifacts(raw)
        var thoughts: [String] = []
        var isStreaming = false
        
        // 1. Extract closed <thought>...</thought>, <thinking>...</thinking>, <think>...</think>
        if let regex = Self.closedThoughtRegex {
            let ns = working as NSString
            let matches = regex.matches(in: working, options: [], range: NSRange(location: 0, length: ns.length))
            for m in matches {
                if m.numberOfRanges > 1, m.range(at: 1).location != NSNotFound {
                    let body = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !body.isEmpty { thoughts.append(body) }
                }
            }
            working = regex.stringByReplacingMatches(in: working, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "")
        }
        
        // 2. Check for unclosed streaming <thought>, <thinking>, or <think>
        for openTag in ["<thought>", "<thinking>", "<think>"] {
            if let r = working.range(of: openTag, options: .caseInsensitive) {
                let streamingPart = String(working[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !streamingPart.isEmpty {
                    thoughts.append(streamingPart)
                }
                isStreaming = true
                working = String(working[..<r.lowerBound])
                break
            }
        }
        
        // 3. Strip stray closing tags
        for tag in ["</thought>", "</thinking>", "</think>", "<thought>", "<thinking>", "<think>"] {
            working = working.replacingOccurrences(of: tag, with: "", options: .caseInsensitive)
        }
        
        let finalClean = working.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalThought = thoughts.joined(separator: "\n\n")
        return (finalClean, finalThought, isStreaming)
    }
    
    private static func formatToolActivityItem(_ tr: ToolResultModel) -> [String: Any] {
        let params = AgentToolBox.normalizeToolParams(tr.toolParams ?? [:])
        let preview = tr.outputPreview
        
        var lineInfo = ""
        if let s = params["StartLine"] as? Int, let e = params["EndLine"] as? Int {
            lineInfo = "#L\(s)-\(e)"
        } else if let m = preview.range(of: #"#L\d+(-\d+)?"#, options: .regularExpression) {
            lineInfo = String(preview[m])
        }
        
        let targetPath = (params["path"] as? String)
            ?? (params["TargetFile"] as? String)
            ?? (params["AbsolutePath"] as? String)
            ?? (params["file_path"] as? String)
        let fileName: String = {
            if let p = targetPath, !p.isEmpty {
                return URL(fileURLWithPath: p).lastPathComponent
            }
            if let r = preview.range(of: #"/[^\s\n:{}"']+\.[a-zA-Z0-9]+"#, options: .regularExpression) {
                return URL(fileURLWithPath: String(preview[r])).lastPathComponent
            }
            return ""
        }()
        let fileExt = fileName.contains(".") ? URL(fileURLWithPath: fileName).pathExtension.uppercased() : "FILE"
        
        switch tr.toolName {
        case "file_read", "read_file", "view_file", "multi_file_read":
            let name = fileName.isEmpty ? "source file" : fileName
            let lines = lineInfo.isEmpty && tr.outputLineCount > 1 ? "#L1-\(min(350, tr.outputLineCount))" : lineInfo
            return [
                "id": tr.toolCallId,
                "kind": "analyze",
                "verb": "Analyzed",
                "target": name,
                "ext": fileExt,
                "lineRange": lines,
                "success": tr.success,
                "output": String(tr.output.prefix(1200))
            ]
            
        case "file_write", "replace_in_file", "multi_replace_in_file", "write_to_file", "patch_file", "apply_patch":
            let name = fileName.isEmpty ? "file" : fileName
            let oldStr = (params["old_str"] as? String) ?? (params["Target"] as? String) ?? (params["target"] as? String) ?? (params["search"] as? String) ?? ""
            let newStr = (params["new_str"] as? String) ?? (params["Replacement"] as? String) ?? (params["replacement"] as? String) ?? (params["replace"] as? String) ?? ""
            let fullContent = (params["content"] as? String) ?? (params["Content"] as? String) ?? ""
            
            var added = 0
            var removed = 0
            var diffLines: [String] = []
            
            if !oldStr.isEmpty || !newStr.isEmpty {
                let oldArr = oldStr.isEmpty ? [] : oldStr.components(separatedBy: .newlines)
                let newArr = newStr.isEmpty ? [] : newStr.components(separatedBy: .newlines)
                let oldSet = NSCountedSet(array: oldArr)
                for l in newArr {
                    if oldSet.count(for: l) > 0 {
                        oldSet.remove(l)
                    } else {
                        added += 1
                    }
                }
                for item in oldSet { removed += oldSet.count(for: item) }
                if added == 0 && removed == 0 && oldStr != newStr {
                    added = max(1, newArr.count)
                    removed = max(1, oldArr.count)
                }
                for l in oldArr.prefix(40) { diffLines.append("- " + l) }
                for l in newArr.prefix(40) { diffLines.append("+ " + l) }
            } else if !fullContent.isEmpty {
                let arr = fullContent.components(separatedBy: .newlines)
                added = max(1, arr.count)
                for l in arr.prefix(50) { diffLines.append("+ " + l) }
            } else {
                added = 1
                removed = 1
            }
            
            return [
                "id": tr.toolCallId,
                "kind": "edit",
                "verb": "Edited",
                "target": name,
                "ext": fileExt,
                "added": added,
                "removed": removed,
                "diff": diffLines.joined(separator: "\n"),
                "success": tr.success,
                "output": String(tr.output.prefix(1000))
            ]
            
        case "shell", "run_command":
            let summary: String = {
                if let s = (params["toolSummary"] as? String) ?? (params["description"] as? String), !s.isEmpty {
                    return s
                }
                if let cmd = (params["command"] as? String) ?? (params["CommandLine"] as? String) {
                    return String((cmd.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first ?? cmd).prefix(68))
                }
                return "terminal command"
            }()
            return [
                "id": tr.toolCallId,
                "kind": "command",
                "verb": "Ran",
                "target": summary,
                "exitNote": tr.success ? "" : "Exited with code 1",
                "success": tr.success,
                "output": String((tr.success ? tr.output : (tr.error ?? tr.output)).prefix(1500))
            ]
            
        case "grep_search", "file_search", "find_symbol":
            let q = (params["query"] as? String) ?? (params["pattern"] as? String) ?? (params["symbol"] as? String) ?? "workspace"
            return [
                "id": tr.toolCallId,
                "kind": "generic",
                "verb": "Searched",
                "target": String(q.prefix(48)),
                "success": tr.success,
                "output": String(tr.output.prefix(1000))
            ]
            
        case "list_directory_tree", "list_dir":
            return [
                "id": tr.toolCallId,
                "kind": "generic",
                "verb": "Listed",
                "target": fileName.isEmpty ? "workspace" : fileName,
                "success": tr.success,
                "output": String(tr.output.prefix(1000))
            ]
            
        case "preview_control", "ide_browser":
            let act = (params["action"] as? String) ?? "open"
            let u = (params["url"] as? String) ?? "live preview"
            return [
                "id": tr.toolCallId,
                "kind": "generic",
                "verb": "Previewed",
                "target": "\(u) (\(act))",
                "success": tr.success,
                "output": String(tr.output.prefix(800))
            ]
            
        default:
            return [
                "id": tr.toolCallId,
                "kind": "generic",
                "verb": "Executed",
                "target": tr.toolName.replacingOccurrences(of: "_", with: " "),
                "success": tr.success,
                "output": String(tr.output.prefix(1000))
            ]
        }
    }
    
    private static func languageDisplayLabel(for key: String) -> String {
        switch key {
        case "swift": return "Swift"
        case "rs": return "Rust"
        case "ts": return "TypeScript"
        case "tsx", "jsx", "react": return "React"
        case "js": return "JavaScript"
        case "py": return "Python"
        case "go": return "Go"
        case "dart": return "Flutter"
        case "kt": return "Kotlin"
        case "java": return "Java"
        case "cpp": return "C++"
        case "c": return "C"
        case "cs": return "C#"
        case "ar": return "Ardium"
        case "svelte": return "Svelte"
        case "vue": return "Vue"
        case "html": return "HTML"
        case "css", "scss": return "CSS"
        case "rb": return "Ruby"
        case "php": return "PHP"
        case "sh": return "Shell"
        case "sql": return "SQL"
        case "md": return "Markdown"
        case "json": return "JSON"
        default: return "Code"
        }
    }
    
    func detectWorkspaceLanguageInfo(path: String) -> (primary: String, label: String, langs: [String]) {
        if path.isEmpty || path == "__general__" {
            return ("code", "General", [])
        }
        if let cached = workspaceLanguageCache[path] {
            return cached
        }
        
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: path)
        var detected: [String] = []
        func appendLang(_ k: String) {
            if !k.isEmpty && !detected.contains(k) && detected.count < 3 {
                detected.append(k)
            }
        }
        
        let rootItems = (try? fm.contentsOfDirectory(atPath: path)) ?? []
        let lowerSet = Set(rootItems.map { $0.lowercased() })
        
        if lowerSet.contains("package.swift") || rootItems.contains(where: { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }) {
            appendLang("swift")
        }
        if lowerSet.contains("cargo.toml") || fm.fileExists(atPath: rootURL.appendingPathComponent("backend/Cargo.toml").path) {
            appendLang("rs")
        }
        if lowerSet.contains("svelte.config.js") || lowerSet.contains("svelte.config.ts") {
            appendLang("svelte")
        }
        if lowerSet.contains("vue.config.js") || lowerSet.contains("nuxt.config.ts") || lowerSet.contains("nuxt.config.js") {
            appendLang("vue")
        }
        if lowerSet.contains("next.config.js") || lowerSet.contains("next.config.mjs") || lowerSet.contains("next.config.ts") {
            appendLang("tsx")
        }
        if lowerSet.contains("tsconfig.json") {
            appendLang("ts")
        }
        if lowerSet.contains("pubspec.yaml") {
            appendLang("dart")
        }
        if lowerSet.contains("go.mod") {
            appendLang("go")
        }
        if lowerSet.contains("pyproject.toml") || lowerSet.contains("requirements.txt") || lowerSet.contains("setup.py") || lowerSet.contains("main.py") || lowerSet.contains("app.py") {
            appendLang("py")
        }
        if lowerSet.contains("build.gradle.kts") {
            appendLang("kt")
        } else if lowerSet.contains("build.gradle") || lowerSet.contains("pom.xml") {
            appendLang("java")
        }
        if lowerSet.contains("cmakelists.txt") {
            appendLang("cpp")
        }
        if lowerSet.contains("package.json") && !detected.contains("ts") && !detected.contains("tsx") && !detected.contains("svelte") && !detected.contains("vue") {
            appendLang("js")
        }
        
        // Scan root and common source subdirectories for source file extensions
        let scanDirs: [String] = [path] + ["src", "app", "lib", "MicroCode", "backend/src"].map {
            rootURL.appendingPathComponent($0).path
        }.filter { fm.fileExists(atPath: $0) }
        
        let extOrder: [(ext: String, key: String)] = [
            ("ar", "ar"), ("swift", "swift"), ("rs", "rs"), ("tsx", "tsx"), ("ts", "ts"),
            ("jsx", "tsx"), ("svelte", "svelte"), ("vue", "vue"), ("py", "py"), ("go", "go"),
            ("dart", "dart"), ("kt", "kt"), ("java", "java"), ("cpp", "cpp"), ("cc", "cpp"),
            ("c", "c"), ("cs", "cs"), ("js", "js"), ("rb", "rb"), ("php", "php"),
            ("html", "html"), ("css", "css"), ("sql", "sql"), ("sh", "sh")
        ]
        var extCounts: [String: Int] = [:]
        for dir in scanDirs {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for item in items.prefix(80) {
                let ext = (item as NSString).pathExtension.lowercased()
                if !ext.isEmpty {
                    extCounts[ext, default: 0] += 1
                }
            }
        }
        for pair in extOrder {
            if (extCounts[pair.ext] ?? 0) > 0 {
                appendLang(pair.key)
            }
        }
        
        // Also infer from workspace name if still empty
        if detected.isEmpty {
            let lowerName = rootURL.lastPathComponent.lowercased()
            if lowerName.contains("ardium") { appendLang("ar") }
            else if lowerName.contains("swift") || lowerName.contains("ios") || lowerName.contains("mac") { appendLang("swift") }
            else if lowerName.contains("rust") { appendLang("rs") }
            else if lowerName.contains("python") || lowerName.contains("omni") || lowerName.contains("ai") { appendLang("py") }
            else if lowerName.contains("flutter") || lowerName.contains("dart") { appendLang("dart") }
            else if lowerName.contains("react") || lowerName.contains("next") { appendLang("tsx") }
            else if lowerName.contains("web") || lowerName.contains("app") { appendLang("ts") }
        }
        
        let primary = detected.first ?? "code"
        let labels = detected.prefix(2).map { Self.languageDisplayLabel(for: $0) }
        let label = labels.isEmpty ? "Workspace" : labels.joined(separator: " · ")
        let info = (primary: primary, label: label, langs: detected.isEmpty ? ["code"] : detected)
        workspaceLanguageCache[path] = info
        return info
    }
    
    private func buildWorkspacesPayload(currentWorkspacePath: String) -> [[String: Any]] {
        let agent = AgentService.shared
        let canonicalCurrent = AgentService.canonicalWorkspacePath(currentWorkspacePath) ?? ""
        
        var result: [[String: Any]] = []
        var seenPaths: Set<String> = []
        
        // 1. All IDE projectGroups in exact IDE order (each Workspace contains its own Chats)
        for group in agent.projectGroups {
            let canonicalPath = AgentService.canonicalWorkspacePath(group.projectPath) ?? "__general__"
            let groupKey = canonicalPath == "__general__" ? "general:\(group.projectName)" : canonicalPath
            guard !seenPaths.contains(groupKey) else { continue }
            seenPaths.insert(groupKey)
            
            let isGroupActive: Bool = {
                if canonicalPath != "__general__" && !canonicalCurrent.isEmpty {
                    return canonicalPath == canonicalCurrent
                }
                return group.chats.contains(where: { $0.id == agent.activeChatId })
            }()
            
            let chatsPayload: [[String: Any]] = group.chats.prefix(40).map { chat in
                [
                    "id": chat.id,
                    "name": chat.name,
                    "active": chat.id == agent.activeChatId,
                    "messageCount": chat.messageCount ?? 0
                ]
            }
            
            let wsLang = detectWorkspaceLanguageInfo(path: canonicalPath)
            result.append([
                "id": group.id,
                "name": group.projectName,
                "path": canonicalPath,
                "lang": wsLang.primary,
                "langLabel": wsLang.label,
                "active": isGroupActive,
                "chatCount": group.chats.count,
                "chats": chatsPayload
            ])
        }
        
        // 2. Also include recent workspaces not yet in projectGroups so user can start a new chat in them
        for url in AppState.getRecentWorkspaces() {
            guard let canonicalPath = AgentService.canonicalWorkspacePath(url.path),
                  !seenPaths.contains(canonicalPath) else { continue }
            seenPaths.insert(canonicalPath)
            let wsLang = detectWorkspaceLanguageInfo(path: canonicalPath)
            result.append([
                "id": canonicalPath,
                "name": url.lastPathComponent,
                "path": canonicalPath,
                "lang": wsLang.primary,
                "langLabel": wsLang.label,
                "active": canonicalPath == canonicalCurrent,
                "chatCount": 0,
                "chats": []
            ])
        }
        
        return result
    }
    
    private func buildCompanionStateJSON() -> Data {
        let agent = AgentService.shared
        let planMgr = ImplementationPlanManager.shared
        let toolMgr = ToolApprovalManager.shared
        
        let currentWsPath: String = {
            if let activeId = agent.activeChatId,
               let activeChat = agent.chatSessions.first(where: { $0.id == activeId }),
               let canonical = AgentService.canonicalWorkspacePath(activeChat.projectPath) {
                return canonical
            }
            if let ws = AgentService.canonicalWorkspacePath(agent.currentWorkspace ?? appState?.workspaceFolder?.path) {
                return ws
            }
            return ""
        }()
        
        let lastMsg = agent.messages.last
        let browserAuto = IDEBrowserAutomationService.shared
        let livePortSet = Set(browserAuto.activePortProcesses.map(\.port))
        let bridgeRunning = UniversalAppPreviewBridge.shared.activeProcess?.isRunning == true
        let activePort: Int? = {
            if let tPort = DeviceRuntimeService.shared.targetWebURL?.port,
               (livePortSet.contains(tPort) || bridgeRunning) {
                return tPort
            }
            if let best = browserAuto.bestActivePort(forWorkspace: currentWsPath.isEmpty ? nil : currentWsPath) {
                return best
            }
            if let dPort = DeviceRuntimeService.shared.lastDetectedDevServerPort,
               (livePortSet.contains(dPort) || bridgeRunning) {
                return dPort
            }
            return nil
        }()
        let hasLocalPreview = (activePort == nil) && ((resolveLocalStaticPreviewEntryFile() != nil) || UniversalAppPreviewBridge.shared.isUsingNativeCanvas)
        let reloadSeq = DeviceRuntimeService.shared.previewReloadSeq
        let providerBrand = currentProviderBrandId()
        let modelLabel = currentModelDisplayLabel()
        
        let activeChatIdStr: String = agent.activeChatId ?? ""
        let lastMsgIdStr: String = lastMsg?.id ?? ""
        let lastMsgHash: Int = lastMsg?.content.hashValue ?? 0
        let lastMsgToolCount: Int = lastMsg?.toolResults.count ?? 0
        let currentToolStr: String = agent.currentToolExecution ?? ""
        let planStateStr: String = planMgr.currentPlan?.approvalState.rawValue ?? ""
        let planCompletedCount: Int = planMgr.currentPlan?.completedSteps ?? 0
        let pendingReqIdStr: String = toolMgr.pendingRequest?.id.uuidString ?? ""
        let activePortInt: Int = activePort ?? 0
        let livePortsSig = browserAuto.activePortProcesses.map { "\($0.port)" }.joined(separator: ",")

        let fingerprintParts: [String] = [
            currentWsPath,
            activeChatIdStr,
            String(agent.chatSessions.count),
            String(agent.projectGroups.count),
            String(agent.messages.count),
            lastMsgIdStr,
            String(lastMsgHash),
            String(lastMsgToolCount),
            String(agent.isLoading),
            agent.agentPhase.displayText,
            currentToolStr,
            String(agent.messageQueue.count),
            modelLabel,
            providerBrand,
            planStateStr,
            String(planCompletedCount),
            pendingReqIdStr,
            String(activePortInt),
            String(hasLocalPreview),
            String(reloadSeq),
            livePortsSig
        ]
        let fingerprint = fingerprintParts.joined(separator: "|")
        
        if fingerprint == cachedStateFingerprint, !cachedStateData.isEmpty {
            return cachedStateData
        }
        
        let workspaceName: String = {
            if !currentWsPath.isEmpty {
                return URL(fileURLWithPath: currentWsPath).lastPathComponent
            }
            return "General"
        }()
        
        let activeSessionName: String = {
            if let activeId = agent.activeChatId,
               let match = agent.chatSessions.first(where: { $0.id == activeId }) {
                return match.name
            }
            return "Conversation"
        }()
        
        // Finished messages never change, so their thought/artifact parsing is memoised per message id. Only the message that is
        // still streaming (content length/hash changed) is re-parsed on each 120 ms tick instead of all 30 (measured 53 ms -> ~2 ms).
        let recentSlice = agent.messages.suffix(30)
        let recentMessages = recentSlice.map { msg -> [String: Any] in
            let tools = msg.toolResults.suffix(24).map { Self.formatToolActivityItem($0) }
            let parseKey = ThoughtParseKey(byteCount: msg.content.utf8.count, hash: msg.content.hashValue)
            let parsed: (clean: String, thought: String, isStreamingThought: Bool)
            if let hit = thoughtParseCache[msg.id], hit.key == parseKey {
                parsed = hit.value
            } else {
                parsed = Self.extractThoughtsAndCleanContent(msg.content)
                thoughtParseCache[msg.id] = (parseKey, parsed)
            }
            let attItems: [[String: String]] = msg.attachments.map {
                ["name": $0.name, "badge": $0.badge]
            }
            return [
                "id": msg.id,
                "role": msg.role.rawValue,
                "content": parsed.clean,
                "thought": String(parsed.thought.suffix(3000)),
                "thoughtStreaming": parsed.isStreamingThought,
                "tools": tools,
                "attachments": attItems
            ]
        }
        
        if thoughtParseCache.count > 64 {
            let liveIds = Set(recentSlice.map { $0.id })
            thoughtParseCache = thoughtParseCache.filter { liveIds.contains($0.key) }
        }
        
        let workspacesList = buildWorkspacesPayload(currentWorkspacePath: currentWsPath)
        
        // Strictly scope chats to the active workspace — never mix chats from different workspaces
        let scopedChats: [ChatSession] = agent.chats(for: currentWsPath.isEmpty ? nil : currentWsPath)
        
        let sessionsList = scopedChats.prefix(40).map { s -> [String: Any] in
            [
                "id": s.id,
                "name": s.name,
                "active": s.id == agent.activeChatId
            ]
        }
        
        var pendingPlanDict: [String: Any]? = nil
        if let plan = planMgr.currentPlan {
            pendingPlanDict = [
                "title": plan.title,
                "summary": plan.summary,
                "state": plan.approvalState.rawValue,
                "totalSteps": plan.totalSteps,
                "completedSteps": plan.completedSteps
            ]
        }
        
        var pendingToolDict: [String: Any]? = nil
        if let req = toolMgr.pendingRequest {
            pendingToolDict = [
                "id": req.id.uuidString,
                "toolName": req.toolName,
                "description": req.description,
                "risk": req.riskLevel.rawValue
            ]
        }
        
        var webPreviewLANURL: String? = nil
        var webPreviewProxyURL: String? = nil
        if let port = activePort {
            let subPath = (DeviceRuntimeService.shared.targetWebURL?.port == port)
                ? (DeviceRuntimeService.shared.targetWebURL?.path ?? "/")
                : "/"
            let normalizedSub = subPath.isEmpty ? "/" : (subPath.hasPrefix("/") ? subPath : "/\(subPath)")
            webPreviewProxyURL = "/preview/\(port)\(normalizedSub)"
            if activeLANHost != "127.0.0.1" {
                webPreviewLANURL = "http://\(activeLANHost):\(port)\(normalizedSub)"
            }
        } else if hasLocalPreview {
            webPreviewProxyURL = "/preview/local/"
        }
        
        let latestStepCount = lastMsg?.toolResults.count ?? 0
        let activeWsLang = detectWorkspaceLanguageInfo(path: currentWsPath)
        let detectedPortsSummary: [[String: Any]] = browserAuto.activePortProcesses.prefix(12).map { p in
            [
                "port": p.port,
                "name": p.processName
            ]
        }
        
        var payload: [String: Any] = [
            "macName": cachedMacName,
            "workspace": workspaceName,
            "workspacePath": currentWsPath.isEmpty ? "__general__" : currentWsPath,
            "workspaceLang": activeWsLang.primary,
            "workspaceLangLabel": activeWsLang.label,
            "workspaceLangs": activeWsLang.langs,
            "sessionTitle": activeSessionName,
            "modelLabel": modelLabel,
            "providerId": providerBrand,
            "previewReloadSeq": reloadSeq,
            "hasLocalPreview": hasLocalPreview,
            "detectedPorts": detectedPortsSummary,
            "isLoading": agent.isLoading,
            "phase": agent.agentPhase.displayText,
            "currentTool": agent.currentToolExecution ?? "",
            "stepCount": latestStepCount,
            "queueCount": agent.messageQueue.count,
            "activeChatId": agent.activeChatId ?? "",
            "workspaces": workspacesList,
            "sessions": sessionsList,
            "messages": recentMessages
        ]
        if let pendingPlanDict { payload["plan"] = pendingPlanDict }
        if let pendingToolDict { payload["pendingTool"] = pendingToolDict }
        if let webPreviewLANURL { payload["webPreviewLANURL"] = webPreviewLANURL }
        if let webPreviewProxyURL { payload["webPreviewProxyURL"] = webPreviewProxyURL }
        if let activePort { payload["activeDevPort"] = activePort }
        
        let serialized = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data("{}".utf8)
        cachedStateFingerprint = fingerprint
        cachedStateData = serialized
        return serialized
    }
    
    /// Canonical path of the workspace the phone is currently looking at ("" when none), same rule as the state payload.
    func currentCompanionWorkspacePath() -> String {
        let agent = AgentService.shared
        if let activeId = agent.activeChatId,
           let activeChat = agent.chatSessions.first(where: { $0.id == activeId }),
           let canonical = AgentService.canonicalWorkspacePath(activeChat.projectPath) {
            return canonical
        }
        if let ws = AgentService.canonicalWorkspacePath(agent.currentWorkspace ?? appState?.workspaceFolder?.path) {
            return ws
        }
        return ""
    }

    nonisolated static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard !y.isEmpty, x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    func makeJSONResponse(_ object: [String: Any], status: String = "200 OK") -> Data {
        let body = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        return makeHTTPResponse(status: status, contentType: "application/json; charset=utf-8", body: body)
    }
    
    func makeHTTPResponse(
        status: String,
        contentType: String,
        extraHeaders: [String: String] = [:],
        body: Data
    ) -> Data {
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: \(contentType)\r\n"
        header += "Content-Length: \(body.count)\r\n"
        header += "Cache-Control: no-store, no-cache, must-revalidate\r\n"
        // No CORS: the companion web app is same-origin. A wildcard let any web page read responses.
        header += "Connection: close\r\n"
        for (k, v) in extraHeaders {
            header += "\(k): \(v)\r\n"
        }
        header += "\r\n"
        var response = Data(header.utf8)
        response.append(body)
        return response
    }
    
    // MARK: - Embedded Formal MicroCode IDE Mobile Web App
    
    private func buildMobileCompanionHTML(token: String, localLLMGatewayInfo: (nodeName: String, apiToken: String)? = nil) -> String {
        let brandTitle = localLLMGatewayInfo.map { "\($0.nodeName) · Local LLM" } ?? "MicroCode AI"
        let apiKeyForDrawer = localLLMGatewayInfo?.apiToken ?? LocalLLMGatewayService.shared.apiToken
        let nodeNameForDrawer = localLLMGatewayInfo?.nodeName ?? cachedMacName
        return #"""
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover">
        <meta name="apple-mobile-web-app-capable" content="yes">
        <meta name="mobile-web-app-capable" content="yes">
        <meta name="apple-mobile-web-app-status-bar-style" content="black-translucent">
        <meta name="apple-mobile-web-app-title" content="\#(brandTitle)">
        <meta name="theme-color" content="#141417">
        <link rel="manifest" href="/manifest.json">
        <link rel="apple-touch-icon" href="/apple-touch-icon.png">
        <title>\#(brandTitle)</title>
        <style>
          :root {
            --bg: #0d0d0f;
            --panel: #141417;
            --surface: #1b1b20;
            --surface-hover: #232329;
            --border: rgba(255,255,255,0.08);
            --border-strong: rgba(255,255,255,0.14);
            --text: #ededf0;
            --secondary: #9898a0;
            --muted: #686870;
            --accent: #3b82f6;
            --green: #22c55e;
            --red: #ef4444;
            --mono: ui-monospace, "SF Mono", SFMono-Regular, Menlo, monospace;
            --sans: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Inter", sans-serif;
          }
          * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
          body {
            margin: 0; padding: 0;
            background: var(--bg); color: var(--text);
            font-family: var(--sans);
            display: flex; flex-direction: column;
            height: 100dvh; overflow: hidden;
            -webkit-font-smoothing: antialiased;
          }

          /* 1. Formal Single-Row IDE Navigation Header */
          header {
            padding: max(8px, env(safe-area-inset-top)) 10px 8px;
            background: rgba(20, 20, 23, 0.94);
            -webkit-backdrop-filter: blur(16px);
            backdrop-filter: blur(16px);
            border-bottom: 1px solid var(--border);
            z-index: 20;
          }
          .ide-navbar {
            display: flex; align-items: center; justify-content: space-between; gap: 6px;
            min-height: 32px;
          }
          .nav-left {
            display: flex; align-items: center; gap: 4px; min-width: 0; flex: 1;
          }
          .nav-right {
            display: flex; align-items: center; gap: 4px; flex-shrink: 0;
          }
          .nav-icon-btn {
            width: 32px; height: 32px; border-radius: 7px;
            background: transparent; color: var(--secondary);
            border: 1px solid transparent;
            display: inline-flex; align-items: center; justify-content: center;
            cursor: pointer; flex-shrink: 0; padding: 0;
            transition: background 0.12s ease, color 0.12s ease;
          }
          .nav-icon-btn:active {
            background: var(--surface-hover); color: var(--text);
          }
          .nav-icon-btn.active-state {
            color: var(--text);
          }
          .conn-indicator {
            width: 6px; height: 6px; border-radius: 50%;
            background: var(--green); flex-shrink: 0;
          }
          .nav-context-btn {
            display: inline-flex; align-items: center; gap: 6px;
            min-width: 0; max-width: 100%;
            background: transparent; border: none;
            padding: 5px 7px; border-radius: 7px;
            cursor: pointer; text-align: left;
          }
          .nav-context-btn:active { background: var(--surface-hover); }
          .nav-ws-name {
            font-size: 13px; font-weight: 600; color: var(--text);
            overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
            max-width: 125px;
          }
          .nav-sep {
            font-size: 12px; color: var(--muted); flex-shrink: 0;
          }
          .nav-chat-name {
            font-size: 12.5px; font-weight: 400; color: var(--secondary);
            overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
            min-width: 0; flex: 1;
          }
          .nav-port-chip {
            display: none; align-items: center; gap: 5px;
            font-family: var(--mono); font-size: 11px; font-weight: 500;
            color: var(--text); background: var(--surface);
            border: 1px solid var(--border-strong);
            border-radius: 6px; padding: 4px 8px;
            cursor: pointer; flex-shrink: 0;
          }
          .nav-port-chip:active { background: var(--surface-hover); }
          .nav-port-dot {
            width: 5.5px; height: 5.5px; border-radius: 50%; background: var(--green); flex-shrink: 0;
          }
          .tools-grid {
            display: grid; grid-template-columns: repeat(2, minmax(0, 1fr));
            gap: 8px; padding: 12px;
          }
          .tool-tile {
            display: flex; align-items: center; gap: 10px;
            padding: 11px 12px; border-radius: 9px;
            background: var(--surface); border: 1px solid var(--border);
            color: var(--text); text-align: left; cursor: pointer;
            min-width: 0;
          }
          .tool-tile:active { background: var(--surface-hover); border-color: var(--border-strong); }
          .tool-tile-icon {
            width: 30px; height: 30px; border-radius: 7px;
            background: rgba(255,255,255,0.04); border: 1px solid var(--border);
            display: inline-flex; align-items: center; justify-content: center;
            color: var(--secondary); flex-shrink: 0;
          }
          .tool-tile-body {
            display: flex; flex-direction: column; gap: 1.5px; min-width: 0; flex: 1;
          }
          .tool-tile-title {
            font-size: 12.5px; font-weight: 600; color: var(--text);
            overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
          }
          .tool-tile-sub {
            font-family: var(--mono); font-size: 10.5px; color: var(--secondary);
            overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
          }
          .lang-icon-badge {
            display: inline-flex; align-items: center; justify-content: center;
            flex-shrink: 0; vertical-align: middle; line-height: 1;
          }
          .ws-lang-stack {
            display: inline-flex; align-items: center; gap: 3px; flex-shrink: 0;
          }
          .ws-lang-tag {
            font-family: var(--mono); font-size: 9.5px; font-weight: 600;
            color: var(--secondary); padding: 1px 5px; border-radius: 4px;
            background: rgba(255,255,255,0.05); border: 1px solid rgba(255,255,255,0.06);
            flex-shrink: 0;
          }
          .tb-btn {
            flex-shrink: 0; white-space: nowrap;
            background: var(--surface); color: var(--text);
            border: 1px solid var(--border); border-radius: 6px;
            padding: 5px 9px; font-size: 11.5px; font-weight: 500;
            display: inline-flex; align-items: center; gap: 5px;
            cursor: pointer; text-decoration: none;
          }
          .tb-btn:active { background: var(--surface-hover); }
          .ws-group-card {
            border: 1px solid var(--border);
            border-radius: 8px;
            background: rgba(255,255,255,0.02);
            margin-bottom: 8px;
            overflow: hidden;
          }
          .ws-group-card.active {
            border-color: var(--border-strong);
            background: rgba(255,255,255,0.04);
          }
          .ws-group-header {
            display: flex; align-items: center; justify-content: space-between;
            padding: 8px 10px; gap: 8px; cursor: pointer;
          }
          .ws-group-header:active { background: var(--surface-hover); }
          .ws-group-left {
            display: flex; align-items: center; gap: 7px; min-width: 0; flex: 1;
          }
          .ws-group-name {
            font-size: 12.5px; font-weight: 600; color: var(--text);
            overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
          }
          .ws-group-count {
            font-family: var(--mono); font-size: 10px; color: var(--secondary);
            padding: 1px 5px; border-radius: 4px; background: rgba(255,255,255,0.05);
            flex-shrink: 0;
          }
          .ws-chat-list {
            border-top: 1px solid var(--border);
            padding: 4px 6px;
            display: flex; flex-direction: column; gap: 2px;
          }
          .ws-chat-row {
            display: flex; align-items: center; justify-content: space-between;
            padding: 6px 8px 6px 22px; border-radius: 5px;
            font-size: 12px; color: var(--secondary); cursor: pointer;
          }
          .ws-chat-row.active {
            background: rgba(255,255,255,0.08);
            color: var(--text); font-weight: 500;
          }
          .ws-chat-row:active { background: var(--surface-hover); }

          /* 2. Approval Banners */
          #banners { padding: 0 12px; display: flex; flex-direction: column; gap: 6px; }
          .approval-card {
            margin-top: 8px; padding: 10px 12px; border-radius: 8px;
            background: var(--surface); border: 1px solid var(--border-strong);
            display: flex; flex-direction: column; gap: 7px;
          }
          .approval-title { font-size: 12px; font-weight: 600; color: var(--text); }
          .approval-desc { font-size: 11.5px; color: var(--secondary); font-family: var(--mono); }
          .approval-actions { display: flex; gap: 6px; }
          .btn-allow {
            flex: 1; background: var(--text); color: var(--bg);
            border: none; padding: 6px 10px; border-radius: 6px;
            font-size: 11.5px; font-weight: 600; cursor: pointer;
          }
          .btn-deny {
            flex: 1; background: transparent; color: var(--secondary);
            border: 1px solid var(--border-strong); padding: 6px 10px;
            border-radius: 6px; font-size: 11.5px; font-weight: 500; cursor: pointer;
          }

          /* 3. Chat Stream */
          #chat {
            flex: 1; overflow-y: auto; padding: 14px 12px 18px;
            display: flex; flex-direction: column; gap: 14px;
          }
          .turn-user {
            align-self: flex-end;
            max-width: 86%;
            background: #232329;
            color: var(--text);
            border: 1px solid var(--border);
            padding: 9px 13px;
            border-radius: 10px;
            font-size: 13.5px; line-height: 1.48;
            white-space: pre-wrap; word-break: break-word;
          }
          .turn-assistant {
            align-self: stretch;
            display: flex; flex-direction: column; gap: 6px;
            min-width: 0;
          }

          /* Collapsible Thought Block (IDE Style) */
          details.thought-block {
            border-radius: 6px;
            background: rgba(255,255,255,0.02);
            border: 1px solid rgba(255,255,255,0.05);
            overflow: hidden;
          }
          details.thought-block summary {
            list-style: none; cursor: pointer;
            padding: 5px 8px;
            font-size: 11.5px; color: var(--secondary);
            display: flex; align-items: center; gap: 6px;
            user-select: none;
          }
          details.thought-block summary::-webkit-details-marker { display: none; }
          .thought-body {
            padding: 6px 10px 8px;
            border-top: 1px solid rgba(255,255,255,0.05);
            font-size: 12px; line-height: 1.48; color: var(--secondary);
            white-space: pre-wrap; word-break: break-word;
          }

          /* IDE Tool Activity Rows (100% matching ToolActivityItemRow) */
          .tool-list {
            display: flex; flex-direction: column; gap: 3px;
            margin: 1px 0 3px;
          }
          details.tool-row {
            border-radius: 5px;
          }
          details.tool-row summary {
            list-style: none; cursor: pointer;
            padding: 2.5px 4px;
            display: flex; align-items: center; gap: 6px;
            font-size: 12.5px; color: var(--secondary);
            user-select: none; min-width: 0;
          }
          details.tool-row summary::-webkit-details-marker { display: none; }
          .tool-verb { color: var(--secondary); flex-shrink: 0; }
          .file-pill {
            display: inline-flex; align-items: center; gap: 5px;
            padding: 1.5px 6px; border-radius: 5px;
            background: rgba(255,255,255,0.04);
            border: 1px solid rgba(255,255,255,0.06);
            color: var(--text); font-size: 12px; font-weight: 500;
            min-width: 0; max-width: 100%; overflow: hidden;
          }
          .ext-badge {
            font-family: var(--mono); font-size: 9px; font-weight: 700;
            padding: 1px 3.5px; border-radius: 3px;
            background: rgba(255,255,255,0.09); color: var(--text);
            flex-shrink: 0;
          }
          .file-name {
            overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
          }
          .line-range {
            font-family: var(--mono); font-size: 11px; color: var(--secondary); flex-shrink: 0;
          }
          .diff-add { color: var(--green); font-family: var(--mono); font-size: 11.5px; font-weight: 600; flex-shrink: 0; }
          .diff-del { color: var(--red); font-family: var(--mono); font-size: 11.5px; font-weight: 600; flex-shrink: 0; }
          .cmd-summary {
            font-family: var(--mono); font-size: 12px; color: var(--secondary);
            overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
          }
          .chev {
            font-size: 10px; color: var(--muted); margin-left: 2px; flex-shrink: 0;
            transition: transform 0.12s ease;
          }
          details[open] > summary .chev { transform: rotate(90deg); }
          .tool-drawer {
            margin: 4px 0 6px 10px;
            background: #09090b;
            border: 1px solid var(--border);
            border-radius: 6px;
            overflow-x: auto;
            font-family: var(--mono); font-size: 11px; line-height: 1.45;
          }
          .tool-output-pre {
            margin: 0; padding: 8px 10px; color: var(--secondary);
            white-space: pre-wrap; word-break: break-word; max-height: 240px; overflow-y: auto;
          }

          /* Markdown & Code Block / Diff Preview Styling */
          .prose {
            font-size: 13.5px; line-height: 1.55; color: var(--text);
            word-break: break-word;
          }
          .prose h1, .prose h2, .prose h3, .prose h4 {
            margin: 12px 0 6px; font-size: 14px; font-weight: 600; color: #fff;
          }
          .prose p { margin: 0 0 8px; }
          .prose p:last-child { margin-bottom: 0; }
          .prose ul, .prose ol { margin: 4px 0 8px 18px; padding: 0; }
          .prose li { margin-bottom: 4px; }
          .prose blockquote {
            margin: 6px 0; padding: 4px 10px;
            border-left: 2px solid var(--border-strong); color: var(--secondary);
          }
          .inline-code {
            font-family: var(--mono); font-size: 12px;
            background: rgba(255,255,255,0.07); color: #e4e4e7;
            padding: 1.5px 5px; border-radius: 4px;
          }

          /* IDE Code Block & Diff Card */
          .code-card {
            margin: 8px 0;
            border-radius: 8px;
            background: #0a0a0c;
            border: 1px solid var(--border);
            overflow: hidden;
          }
          .code-header {
            display: flex; align-items: center; justify-content: space-between;
            padding: 5px 10px;
            background: #141418;
            border-bottom: 1px solid var(--border);
            font-family: var(--mono); font-size: 10.5px; color: var(--secondary);
          }
          .code-lang { font-weight: 600; text-transform: uppercase; color: var(--text); }
          .copy-btn {
            background: rgba(255,255,255,0.06); color: var(--secondary);
            border: 1px solid var(--border); border-radius: 4px;
            padding: 2px 7px; font-size: 10px; font-family: var(--sans); cursor: pointer;
          }
          .code-lines {
            padding: 6px 0; overflow-x: auto;
            font-family: var(--mono); font-size: 11.5px; line-height: 1.48;
          }
          .code-line {
            display: flex; padding: 0 10px; white-space: pre; min-width: max-content;
          }
          .code-line.add { background: rgba(34,197,94,0.13); color: #86efac; }
          .code-line.del { background: rgba(239,68,68,0.13); color: #fca5a5; }
          .code-line.hunk { background: rgba(59,130,246,0.10); color: #93c5fd; }
          .ln {
            width: 28px; flex-shrink: 0; color: var(--muted);
            text-align: right; padding-right: 10px; user-select: none;
          }
          .lc { flex: 1; }

          /* 4. Live Task Activity Bar (matching liveTaskActivityBanner in AIAgentView) */
          .live-activity-bar {
            margin: 0 12px 6px;
            padding: 6px 10px;
            background: var(--panel);
            border: 1px solid var(--border);
            border-radius: 8px;
            display: none; align-items: center; gap: 8px;
          }
          .spinner {
            width: 12px; height: 12px;
            border: 1.6px solid rgba(255,255,255,0.2);
            border-top-color: var(--text);
            border-radius: 50%;
            animation: spin 0.75s linear infinite;
            flex-shrink: 0;
          }
          @keyframes spin { to { transform: rotate(360deg); } }
          .live-activity-text {
            font-family: var(--mono); font-size: 11px; color: var(--text);
            flex: 1; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
          }
          .step-pill {
            font-family: var(--mono); font-size: 10px; font-weight: 600;
            padding: 1.5px 6px; border-radius: 999px;
            background: rgba(255,255,255,0.07); color: var(--secondary);
            flex-shrink: 0;
          }

          /* 5. IDE Composer Box (100% Matching Mac IDE Bottom Bar) */
          .composer-wrap {
            padding: 4px 10px max(10px, env(safe-area-inset-bottom));
            background: var(--bg);
          }
          .composer-box {
            background: var(--panel);
            border: 1px solid var(--border-strong);
            border-radius: 11px;
            padding: 8px 10px 7px;
            display: flex; flex-direction: column; gap: 6px;
          }
          .composer-input {
            width: 100%; background: transparent; color: var(--text);
            border: none; outline: none; resize: none;
            font-family: var(--sans); font-size: 14px; line-height: 1.42;
            min-height: 22px; max-height: 110px; padding: 0; margin: 0;
          }
          .composer-input::placeholder { color: var(--muted); }
          .composer-toolbar {
            display: flex; align-items: center; justify-content: space-between; gap: 6px;
            min-width: 0;
          }
          .composer-left, .composer-right {
            display: flex; align-items: center; gap: 5px; min-width: 0;
          }
          .composer-left { flex: 1; overflow: hidden; }
          .circle-icon-btn {
            width: 24px; height: 24px; border-radius: 50%;
            background: rgba(255,255,255,0.05); color: var(--secondary);
            border: 1px solid var(--border);
            display: inline-flex; align-items: center; justify-content: center;
            cursor: pointer; flex-shrink: 0; padding: 0;
          }
          .model-pill-btn {
            display: inline-flex; align-items: center; gap: 5px;
            background: rgba(255,255,255,0.05); color: var(--text);
            border: 1px solid var(--border); border-radius: 6px;
            padding: 3.5px 7px; font-size: 11px; font-weight: 500;
            min-width: 0; max-width: 215px; cursor: pointer;
          }
          .model-pill-btn span {
            overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
          }
          .meta-pill {
            display: inline-flex; align-items: center; gap: 4px;
            background: rgba(255,255,255,0.04); color: var(--secondary);
            border: 1px solid var(--border); border-radius: 6px;
            padding: 3px 6px; font-size: 10.5px; font-weight: 500;
            flex-shrink: 0;
          }
          .ide-send-btn {
            width: 26px; height: 26px; border-radius: 50%;
            background: var(--text); color: var(--bg);
            border: none; display: inline-flex; align-items: center; justify-content: center;
            cursor: pointer; flex-shrink: 0; padding: 0;
          }
          .ide-send-btn.disabled {
            background: rgba(255,255,255,0.1); color: var(--muted);
          }
          .ide-stop-btn {
            width: 26px; height: 26px; border-radius: 50%;
            background: rgba(239,68,68,0.88); color: #fff;
            border: none; display: none; align-items: center; justify-content: center;
            cursor: pointer; flex-shrink: 0; padding: 0;
          }
          .ide-queue-btn {
            width: 24px; height: 24px; border-radius: 50%;
            background: rgba(255,255,255,0.14); color: var(--text);
            border: 1px solid var(--border-strong);
            display: none; align-items: center; justify-content: center;
            cursor: pointer; flex-shrink: 0; padding: 0;
          }

          /* 6. Model Picker Modal Sheet */
          .modal-backdrop {
            position: fixed; inset: 0; background: rgba(0,0,0,0.65);
            display: none; align-items: flex-end; justify-content: center;
            z-index: 100;
          }
          .modal-sheet {
            width: 100%; max-width: 520px; max-height: 76dvh;
            background: var(--panel); border-top: 1px solid var(--border-strong);
            border-radius: 14px 14px 0 0;
            display: flex; flex-direction: column;
            padding-bottom: max(12px, env(safe-area-inset-bottom));
          }
          .modal-header {
            padding: 12px 14px; border-bottom: 1px solid var(--border);
            display: flex; align-items: center; justify-content: space-between;
            font-size: 13px; font-weight: 600;
          }
          .modal-search {
            margin: 8px 12px; padding: 7px 10px;
            background: var(--surface); color: var(--text);
            border: 1px solid var(--border); border-radius: 7px;
            font-size: 12.5px; outline: none;
          }
          .modal-list {
            flex: 1; overflow-y: auto; padding: 4px 12px 12px;
          }
          .model-group-title {
            font-family: var(--mono); font-size: 10px; font-weight: 600;
            color: var(--secondary); margin: 10px 0 4px; text-transform: uppercase;
          }
          .model-option {
            display: flex; align-items: center; justify-content: space-between;
            padding: 8px 10px; border-radius: 6px; cursor: pointer;
            font-size: 12.5px; color: var(--text);
          }
          .model-option:active, .model-option.active {
            background: var(--surface-hover);
          }
          .model-badge {
            font-family: var(--mono); font-size: 10px; color: var(--secondary);
            padding: 1px 5px; border-radius: 4px; background: rgba(255,255,255,0.05);
          }
          .run-log {
            font-family: var(--mono); font-size: 10.5px; line-height: 1.45; white-space: pre-wrap; word-break: break-word;
            max-height: 30dvh; overflow-y: auto; margin: 6px 12px 0; padding: 8px 10px;
            background: var(--surface); border: 1px solid var(--border); border-radius: 7px; color: var(--secondary);
          }
          .run-status { margin: 8px 12px 0; font-size: 12px; color: var(--text); }

          /* 7. Mobile Connect 2.0: Action Strip, Attachments, @mention, Mic, TTS, Preview, Git & Terminal */
          .ide-actions-strip {
            display: flex; align-items: center; gap: 5px; overflow-x: auto;
            scrollbar-width: none; -ms-overflow-style: none; padding-bottom: 1px;
          }
          .ide-actions-strip::-webkit-scrollbar { display: none; }
          .tb-btn.live-accent {
            border-color: rgba(34,197,94,0.45); color: #86efac; background: rgba(34,197,94,0.09);
          }
          .att-strip {
            display: flex; align-items: center; gap: 6px; overflow-x: auto; padding-bottom: 2px;
          }
          .att-chip {
            display: inline-flex; align-items: center; gap: 6px; flex-shrink: 0;
            background: var(--surface); border: 1px solid var(--border-strong);
            border-radius: 7px; padding: 3px 7px; font-size: 11px; color: var(--text);
            max-width: 190px;
          }
          .att-chip img { width: 20px; height: 20px; border-radius: 4px; object-fit: cover; flex-shrink: 0; }
          .att-chip-name { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
          .att-chip-rm {
            background: none; border: none; color: var(--secondary); font-size: 13px;
            padding: 0 2px; cursor: pointer; line-height: 1;
          }
          .user-att-row {
            display: flex; flex-wrap: wrap; gap: 4px; margin-bottom: 5px;
          }
          .user-att-pill {
            display: inline-flex; align-items: center; gap: 4px;
            font-family: var(--mono); font-size: 10.5px; color: #d4d4d8;
            background: rgba(255,255,255,0.08); border: 1px solid rgba(255,255,255,0.12);
            padding: 2px 6px; border-radius: 5px;
          }
          .composer-wrap { position: relative; }
          .at-popup {
            position: absolute; left: 10px; right: 10px; bottom: calc(100% + 4px);
            max-height: 210px; overflow-y: auto;
            background: var(--panel); border: 1px solid var(--border-strong);
            border-radius: 10px; box-shadow: 0 -8px 24px rgba(0,0,0,0.55);
            display: none; flex-direction: column; padding: 4px; z-index: 60;
          }
          .at-item {
            display: flex; align-items: center; justify-content: space-between; gap: 8px;
            padding: 7px 9px; border-radius: 6px; font-size: 12px; color: var(--text); cursor: pointer;
          }
          .at-item:active { background: var(--surface-hover); }
          .at-path { font-family: var(--mono); font-size: 10.5px; color: var(--secondary); overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
          .circle-icon-btn.recording {
            background: rgba(239,68,68,0.22); border-color: var(--red); color: #fca5a5;
            animation: pulseMic 1.1s ease-in-out infinite;
          }
          @keyframes pulseMic { 0%,100% { transform: scale(1); } 50% { transform: scale(1.08); } }
          .turn-footer {
            display: flex; align-items: center; gap: 6px; margin-top: 2px;
          }
          .tts-btn {
            background: transparent; color: var(--muted); border: 1px solid var(--border);
            border-radius: 5px; padding: 2px 7px; font-size: 10.5px; cursor: pointer;
            display: inline-flex; align-items: center; gap: 4px;
          }
          .tts-btn.speaking { color: var(--text); border-color: var(--border-strong); background: var(--surface); }
          .modal-sheet.tall { max-height: 88dvh; height: 86dvh; }
          .git-toolbar, .term-chips {
            display: flex; align-items: center; gap: 6px; flex-wrap: wrap; padding: 8px 12px;
            border-bottom: 1px solid var(--border);
          }
          .git-file-row {
            display: flex; align-items: center; justify-content: space-between; gap: 8px;
            padding: 7px 9px; border-radius: 6px; border: 1px solid var(--border);
            background: rgba(255,255,255,0.02); margin-bottom: 5px;
          }
          .git-status-badge {
            font-family: var(--mono); font-size: 10px; font-weight: 700;
            width: 18px; height: 18px; border-radius: 4px;
            display: inline-flex; align-items: center; justify-content: center; flex-shrink: 0;
            background: rgba(255,255,255,0.08); color: var(--text);
          }
          .git-status-badge.M { color: #fbbf24; background: rgba(251,191,36,0.14); }
          .git-status-badge.A, .git-status-badge.U { color: #4ade80; background: rgba(74,222,128,0.14); }
          .git-status-badge.D { color: #f87171; background: rgba(248,113,113,0.14); }
          .preview-iframe-wrap {
            flex: 1; background: #0d0d10; position: relative; overflow: hidden;
          }
          .preview-iframe-wrap iframe {
            width: 100%; height: 100%; border: none; background: #fff;
          }
          .assistant-brand-hdr {
            display: inline-flex; align-items: center; gap: 6px;
            font-size: 11px; font-weight: 500; color: var(--secondary);
            margin-bottom: 4px;
          }
          .assistant-brand-hdr img {
            width: 14px; height: 14px; border-radius: 3.5px; object-fit: contain; flex-shrink: 0;
          }
          .port-pill {
            display: inline-flex; align-items: center; gap: 5px;
            background: var(--surface); color: var(--secondary);
            border: 1px solid var(--border); border-radius: 6px;
            padding: 4px 8px; font-family: var(--mono); font-size: 11px;
            cursor: pointer; flex-shrink: 0;
          }
          .port-pill.active {
            color: #86efac; border-color: rgba(34,197,94,0.48); background: rgba(34,197,94,0.12);
          }
        </style>
        </head>
        <body>
          <header>
            <div class="ide-navbar">
              <div class="nav-left">
                <button class="nav-icon-btn" onclick="openWorkspaceModal()" title="Workspaces &amp; Conversations">
                  <svg width="16" height="16" viewBox="0 0 16 16" fill="none"><rect x="1.75" y="2.5" width="12.5" height="11" rx="2" stroke="currentColor" stroke-width="1.35"/><path d="M5.75 2.5v11" stroke="currentColor" stroke-width="1.35"/></svg>
                </button>
                <button class="nav-context-btn" onclick="openWorkspaceModal()" title="Switch Workspace or Conversation">
                  <span class="conn-indicator" id="connDot"></span>
                  <span id="wsLangIcon" style="display:inline-flex;align-items:center;flex-shrink:0"></span>
                  <span class="nav-ws-name" id="wsNameLabel">Workspace</span>
                  <span class="nav-sep">/</span>
                  <span class="nav-chat-name" id="chatNameLabel">Chat</span>
                  <svg width="10" height="10" viewBox="0 0 12 12" fill="none" style="flex-shrink:0;color:var(--muted)"><path d="M3 4.5 6 7.5l3-3" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"/></svg>
                </button>
              </div>
              <div class="nav-right">
                <button class="nav-port-chip" id="livePortChip" style="display:none" onclick="openPreviewModal()" title="Open Live Preview">
                  <span class="nav-port-dot"></span>
                  <span id="livePortText"></span>
                </button>
                <button class="nav-icon-btn" id="navPreviewBtn" onclick="openPreviewModal()" title="Live Preview">
                  <svg width="15" height="15" viewBox="0 0 16 16" fill="none"><rect x="1.75" y="2.5" width="12.5" height="11" rx="2" stroke="currentColor" stroke-width="1.35"/><path d="M1.75 5.75h12.5" stroke="currentColor" stroke-width="1.35"/><circle cx="3.9" cy="4.15" r="0.65" fill="currentColor"/><circle cx="6.1" cy="4.15" r="0.65" fill="currentColor"/></svg>
                </button>
                <button class="nav-icon-btn" id="toolsMenuBtn" onclick="openToolsModal()" title="Workspace Tools">
                  <svg width="15" height="15" viewBox="0 0 16 16" fill="none"><rect x="2" y="2" width="5" height="5" rx="1.2" stroke="currentColor" stroke-width="1.35"/><rect x="9" y="2" width="5" height="5" rx="1.2" stroke="currentColor" stroke-width="1.35"/><rect x="2" y="9" width="5" height="5" rx="1.2" stroke="currentColor" stroke-width="1.35"/><rect x="9" y="9" width="5" height="5" rx="1.2" stroke="currentColor" stroke-width="1.35"/></svg>
                </button>
                <button class="nav-icon-btn" id="notifToggleBtn" onclick="toggleBrowserAlerts()" title="Notifications"></button>
                <button class="nav-icon-btn" onclick="newSession()" title="New Conversation">
                  <svg width="15" height="15" viewBox="0 0 16 16" fill="none"><path d="M8 3.25v9.5M3.25 8h9.5" stroke="currentColor" stroke-width="1.45" stroke-linecap="round"/></svg>
                </button>
              </div>
            </div>
          </header>

          <div id="banners"></div>
          <div id="chat"></div>

          <div class="live-activity-bar" id="liveActivityBar">
            <div class="spinner"></div>
            <div class="live-activity-text" id="liveActivityText">Processing…</div>
            <div class="step-pill" id="liveStepPill" style="display:none">0 steps</div>
          </div>

          <div class="composer-wrap">
            <div class="at-popup" id="atPopup"></div>
            <input type="file" id="camInput" accept="image/*" capture="environment" style="display:none" onchange="handleFilesSelected(this.files);this.value=''">
            <input type="file" id="fileInput" multiple accept="image/*,application/pdf,text/*,.swift,.rs,.py,.ts,.tsx,.js,.json,.md,.yaml,.yml,.toml,.sh,.sql,.html,.css,.c,.cpp,.h,.go,.dart,.kt,.java" style="display:none" onchange="handleFilesSelected(this.files);this.value=''">
            <div class="composer-box">
              <div class="att-strip" id="attStrip" style="display:none"></div>
              <textarea class="composer-input" id="promptInput" rows="1" placeholder="Ask anything, @file, photo, or voice…"></textarea>
              <div class="composer-toolbar">
                <div class="composer-left">
                  <button class="circle-icon-btn" onclick="document.getElementById('camInput').click()" title="Take Photo / Camera">
                    <svg width="12" height="12" viewBox="0 0 16 16" fill="none"><path d="M2 5.5A1.5 1.5 0 0 1 3.5 4h1.1l.8-1.2A1 1 0 0 1 6.23 2.4h3.54a1 1 0 0 1 .83.4L11.4 4h1.1A1.5 1.5 0 0 1 14 5.5v6a1.5 1.5 0 0 1-1.5 1.5h-9A1.5 1.5 0 0 1 2 11.5v-6Z" stroke="currentColor" stroke-width="1.3"/><circle cx="8" cy="8.5" r="2.2" stroke="currentColor" stroke-width="1.3"/></svg>
                  </button>
                  <button class="circle-icon-btn" onclick="document.getElementById('fileInput').click()" title="Upload Screenshot, PDF or Code File">
                    <svg width="12" height="12" viewBox="0 0 16 16" fill="none"><path d="M10.5 4.5 5.8 9.2a1.5 1.5 0 1 0 2.1 2.1l5-5a3 3 0 1 0-4.24-4.24l-5.2 5.2a4.5 4.5 0 0 0 6.36 6.36l4.4-4.4" stroke="currentColor" stroke-width="1.3" stroke-linecap="round"/></svg>
                  </button>
                  <button class="model-pill-btn" onclick="openModelModal()">
                    <img id="modelPillIcon" src="/api/icon/provider?id=gemini" width="14" height="14" alt="" style="width:14px;height:14px;border-radius:3.5px;object-fit:contain;flex-shrink:0">
                    <span id="modelPillText">Select Model</span>
                    <svg width="9" height="9" viewBox="0 0 12 12" fill="none" style="flex-shrink:0;color:var(--muted)"><path d="M3 4.5 6 7.5l3-3" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"/></svg>
                  </button>
                </div>
                <div class="composer-right">
                  <div class="meta-pill" id="voiceLangPill" onclick="toggleVoiceLang()" style="cursor:pointer" title="Voice Recognition Language">TH</div>
                  <button class="circle-icon-btn" id="micBtn" onclick="toggleVoiceInput()" title="Voice-to-Agent Dictation">
                    <svg width="12" height="12" viewBox="0 0 16 16" fill="none"><rect x="5.5" y="1.5" width="5" height="8" rx="2.5" stroke="currentColor" stroke-width="1.3"/><path d="M3.5 7.5a4.5 4.5 0 0 0 9 0M8 12v2.5M5.5 14.5h5" stroke="currentColor" stroke-width="1.3" stroke-linecap="round"/></svg>
                  </button>
                  <div class="meta-pill" id="modePill" onclick="togglePlanPrefix()" style="cursor:pointer">Agent</div>
                  <button class="ide-queue-btn" id="queueBtn" onclick="sendPrompt(true)" title="Add to Queue">+</button>
                  <button class="ide-stop-btn" id="stopBtn" onclick="stopAgent()" title="Stop">
                    <svg width="8" height="8" viewBox="0 0 8 8"><rect width="8" height="8" rx="1.5" fill="currentColor"/></svg>
                  </button>
                  <button class="ide-send-btn disabled" id="sendBtn" onclick="sendPrompt(false)" title="Send">
                    <svg width="12" height="12" viewBox="0 0 12 12" fill="none"><path d="M6 10V2M6 2L2.5 5.5M6 2l3.5 3.5" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/></svg>
                  </button>
                </div>
              </div>
            </div>
          </div>

          <!-- Formal Workspace Tools Sheet -->
          <div class="modal-backdrop" id="toolsModal" onclick="if(event.target===this)closeToolsModal()">
            <div class="modal-sheet">
              <div class="modal-header">
                <span style="font-family:var(--mono);font-size:11px;letter-spacing:0.04em;color:var(--secondary)">WORKSPACE TOOLS</span>
                <button class="tb-btn" onclick="closeToolsModal()">Close</button>
              </div>
              <div class="tools-grid">
                <button class="tool-tile" onclick="closeToolsModal();openPreviewModal()">
                  <span class="tool-tile-icon">
                    <svg width="15" height="15" viewBox="0 0 16 16" fill="none"><rect x="1.75" y="2.5" width="12.5" height="11" rx="2" stroke="currentColor" stroke-width="1.35"/><path d="M1.75 5.75h12.5" stroke="currentColor" stroke-width="1.35"/></svg>
                  </span>
                  <span class="tool-tile-body">
                    <span class="tool-tile-title">Live Preview</span>
                    <span class="tool-tile-sub" id="toolsPreviewSub">Auto-detect &amp; Run</span>
                  </span>
                </button>
                <button class="tool-tile" onclick="closeToolsModal();openGitModal()">
                  <span class="tool-tile-icon">
                    <svg width="15" height="15" viewBox="0 0 16 16" fill="none"><circle cx="4.5" cy="4" r="1.6" stroke="currentColor" stroke-width="1.35"/><circle cx="4.5" cy="12" r="1.6" stroke="currentColor" stroke-width="1.35"/><circle cx="11.5" cy="6" r="1.6" stroke="currentColor" stroke-width="1.35"/><path d="M4.5 5.6v4.8M11.5 7.6c0 2.2-1.8 2.8-7 2.8" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"/></svg>
                  </span>
                  <span class="tool-tile-body">
                    <span class="tool-tile-title">Source Control</span>
                    <span class="tool-tile-sub" id="toolsGitSub">Diff, commit, push</span>
                  </span>
                </button>
                <button class="tool-tile" onclick="closeToolsModal();openTermModal()">
                  <span class="tool-tile-icon">
                    <svg width="15" height="15" viewBox="0 0 16 16" fill="none"><rect x="1.75" y="2.5" width="12.5" height="11" rx="2" stroke="currentColor" stroke-width="1.35"/><path d="m4.5 6 2.5 2-2.5 2M8.25 10h3" stroke="currentColor" stroke-width="1.35" stroke-linecap="round" stroke-linejoin="round"/></svg>
                  </span>
                  <span class="tool-tile-body">
                    <span class="tool-tile-title">Terminal</span>
                    <span class="tool-tile-sub">Shell &amp; scripts</span>
                  </span>
                </button>
                <button class="tool-tile" onclick="closeToolsModal();openFilesModal()">
                  <span class="tool-tile-icon">
                    <svg width="15" height="15" viewBox="0 0 16 16" fill="none"><path d="M4 2h5.2L12.5 5.3V13a1.25 1.25 0 0 1-1.25 1.25h-7.25A1.25 1.25 0 0 1 2.75 13V3.25A1.25 1.25 0 0 1 4 2Z" stroke="currentColor" stroke-width="1.35"/><path d="M9 2v3.5h3.5" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round"/></svg>
                  </span>
                  <span class="tool-tile-body">
                    <span class="tool-tile-title">Files</span>
                    <span class="tool-tile-sub">Browse &amp; inspect</span>
                  </span>
                </button>
                <button class="tool-tile" onclick="closeToolsModal();openRunModal()">
                  <span class="tool-tile-icon">
                    <svg width="15" height="15" viewBox="0 0 16 16" fill="none"><path d="M4.5 3.25 12.25 8 4.5 12.75V3.25Z" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round"/></svg>
                  </span>
                  <span class="tool-tile-body">
                    <span class="tool-tile-title">Build &amp; Run</span>
                    <span class="tool-tile-sub">Device &amp; simulator</span>
                  </span>
                </button>
                <button class="tool-tile" onclick="closeToolsModal();openApiModal()">
                  <span class="tool-tile-icon">
                    <svg width="15" height="15" viewBox="0 0 16 16" fill="none"><rect x="2" y="3" width="12" height="4" rx="1.2" stroke="currentColor" stroke-width="1.35"/><rect x="2" y="9" width="12" height="4" rx="1.2" stroke="currentColor" stroke-width="1.35"/><circle cx="4.5" cy="5" r="0.75" fill="currentColor"/><circle cx="4.5" cy="11" r="0.75" fill="currentColor"/></svg>
                  </span>
                  <span class="tool-tile-body">
                    <span class="tool-tile-title">API Gateway</span>
                    <span class="tool-tile-sub">OpenAI /v1 endpoint</span>
                  </span>
                </button>
              </div>
            </div>
          </div>

          <!-- Workspaces & Chats Sheet (100% Matching Mac IDE Projects & Conversations) -->
          <div class="modal-backdrop" id="workspaceModal" onclick="if(event.target===this)closeWorkspaceModal()">
            <div class="modal-sheet">
              <div class="modal-header">
                <span style="font-family:var(--mono);font-size:11px;letter-spacing:0.04em;color:var(--secondary)">WORKSPACES &amp; CHATS</span>
                <button class="tb-btn" onclick="closeWorkspaceModal()">Close</button>
              </div>
              <input class="modal-search" id="workspaceSearch" type="text" placeholder="Search workspaces or chat conversations…" oninput="renderWorkspaceList()">
              <div class="modal-list" id="workspaceList"></div>
            </div>
          </div>

          <!-- Model Picker Sheet -->
          <div class="modal-backdrop" id="modelModal" onclick="if(event.target===this)closeModelModal()">
            <div class="modal-sheet">
              <div class="modal-header">
                <span>Select AI Model</span>
                <button class="tb-btn" onclick="closeModelModal()">Close</button>
              </div>
              <input class="modal-search" id="modelSearch" type="text" placeholder="Filter models (Enterprise, Gemini, Claude, GPT, Local, ACP…)" oninput="renderModelList()">
              <div class="modal-list" id="modelList"></div>
            </div>
          </div>

          <!-- Live Web Preview Reverse Proxy & 1-Tap Public Tunnel Sheet -->
          <div class="modal-backdrop" id="previewModal" onclick="if(event.target===this)closePreviewModal()">
            <div class="modal-sheet tall">
              <div class="modal-header">
                <span id="previewTitle">Live Preview</span>
                <div style="display:flex;gap:6px;align-items:center">
                  <button class="btn-allow" id="runPreviewBtn" style="flex:0 0 auto;padding:4px 9px;font-size:11px;display:inline-flex;align-items:center;gap:4px" onclick="startWorkspacePreview()">
                    <svg width="9" height="9" viewBox="0 0 12 12" fill="none"><path d="M3 2l7 4-7 4V2Z" fill="currentColor"/></svg>
                    <span id="runPreviewBtnText">Run Preview</span>
                  </button>
                  <button class="tb-btn" onclick="reloadPreviewFrame()">Reload</button>
                  <a class="tb-btn" id="previewExternalLink" href="#" target="_blank">Full Tab ↗</a>
                  <button class="tb-btn" onclick="closePreviewModal()">Close</button>
                </div>
              </div>
              <div class="git-toolbar" id="previewPortsBar">
                <div id="detectedPortsList" style="display:flex;gap:5px;align-items:center;flex-wrap:wrap"></div>
                <div style="display:flex;gap:5px;align-items:center;margin-left:auto">
                  <input id="customPreviewPort" type="number" min="1" max="65535" placeholder="Port (auto)" style="width:96px;background:var(--surface);color:var(--text);border:1px solid var(--border);border-radius:6px;padding:4px 8px;font-size:11.5px;font-family:var(--mono)">
                  <button class="tb-btn" onclick="openCustomPreviewPort()">Open</button>
                  <button class="tb-btn" id="publicPortTunnelBtn" onclick="togglePublicPortTunnel()">Public HTTPS</button>
                </div>
              </div>
              <div id="publicTunnelBanner" style="display:none;padding:6px 12px;background:rgba(34,197,94,0.1);border-bottom:1px solid var(--border);font-family:var(--mono);font-size:11px;align-items:center;justify-content:space-between;gap:8px"></div>
              <div class="preview-iframe-wrap">
                <iframe id="previewFrame" src="about:blank"></iframe>
              </div>
            </div>
          </div>

          <!-- Mobile Git Review, Colored Diff & AI Commit Sheet -->
          <div class="modal-backdrop" id="gitModal" onclick="if(event.target===this)closeGitModal()">
            <div class="modal-sheet tall">
              <div class="modal-header">
                <span id="gitHeaderTitle">Git Source Control</span>
                <div style="display:flex;gap:6px">
                  <button class="tb-btn" onclick="refreshGitStatus()">Refresh</button>
                  <button class="tb-btn" onclick="closeGitModal()">Close</button>
                </div>
              </div>
              <div class="git-toolbar">
                <input id="gitCommitInput" type="text" placeholder="Commit message…" style="flex:1;min-width:150px;background:var(--surface);color:var(--text);border:1px solid var(--border);border-radius:6px;padding:6px 9px;font-size:12px;outline:none">
                <button class="tb-btn" onclick="generateAICommitMsg()" id="aiCommitBtn">Generate</button>
                <button class="btn-allow" style="flex:0 0 auto;padding:6px 11px" onclick="runGitAction('commit')">Commit All</button>
                <button class="tb-btn" onclick="runGitAction('push')">Push ↑</button>
                <button class="tb-btn" onclick="runGitAction('pull')">Pull ↓</button>
              </div>
              <div id="gitStatusBanner" style="padding:4px 12px;font-size:11.5px;color:var(--secondary);display:none"></div>
              <div class="modal-list" id="gitFilesList"></div>
            </div>
          </div>

          <!-- Quick Terminal & Project Scripts Sheet -->
          <div class="modal-backdrop" id="termModal" onclick="if(event.target===this)closeTermModal()">
            <div class="modal-sheet tall">
              <div class="modal-header">
                <span>Workspace Quick Terminal</span>
                <button class="tb-btn" onclick="closeTermModal()">Close</button>
              </div>
              <div class="term-chips" id="termScriptsBar"></div>
              <div style="display:flex;gap:6px;padding:8px 12px;border-bottom:1px solid var(--border)">
                <input id="termCmdInput" type="text" placeholder="Run zsh command in workspace…" style="flex:1;background:var(--surface);color:var(--text);border:1px solid var(--border);border-radius:6px;padding:7px 9px;font-family:var(--mono);font-size:12px;outline:none">
                <button class="btn-allow" style="flex:0 0 auto;padding:6px 13px" id="termRunBtn" onclick="execTermCommand()">Run</button>
              </div>
              <pre class="modal-list" id="termOutputBox" style="margin:0;background:#09090b;font-family:var(--mono);font-size:11px;line-height:1.48;color:#d4d4d8;white-space:pre-wrap;word-break:break-word;padding:10px 12px">Ready. Tap a project script above or enter any shell command.</pre>
            </div>
          </div>

          <!-- Workspace File Browser & Code Viewer Sheet -->
          <div class="modal-backdrop" id="filesModal" onclick="if(event.target===this)closeFilesModal()">
            <div class="modal-sheet tall">
              <div class="modal-header">
                <span id="filesModalTitle">Workspace Files</span>
                <div style="display:flex;gap:6px">
                  <button class="tb-btn" id="filesBackBtn" style="display:none" onclick="showFilesListMode()">← Back</button>
                  <button class="tb-btn" onclick="closeFilesModal()">Close</button>
                </div>
              </div>
              <input class="modal-search" id="filesSearchInput" type="text" placeholder="Search files by name or path…" oninput="searchFilesDebounced()">
              <div class="modal-list" id="filesModalBody"></div>
            </div>
          </div>

          <!-- Build & Run Sheet -->
          <div class="modal-backdrop" id="runModal" onclick="if(event.target===this)closeRunModal()">
            <div class="modal-sheet">
              <div class="modal-header">
                <span>Build &amp; Run on Device</span>
                <button class="tb-btn" onclick="closeRunModal()">Close</button>
              </div>
              <div class="modal-list" id="runDevices"></div>
              <div class="run-status" id="runStatus"></div>
              <pre class="run-log" id="runLog" style="display:none"></pre>
            </div>
          </div>

          <!-- OpenAI /v1 API & Remote MicroCode IDE Sheet -->
          <div class="modal-backdrop" id="apiModal" onclick="if(event.target===this)closeApiModal()">
            <div class="modal-sheet">
              <div class="modal-header">
                <span>Local LLM OpenAI /v1 Gateway &amp; IDE</span>
                <button class="tb-btn" onclick="closeApiModal()">Close</button>
              </div>
              <div class="modal-list" style="display:flex;flex-direction:column;gap:10px;padding-top:10px">
                <div style="font-size:12px;color:var(--secondary)">Use your Mac's Local LLM from any OpenAI-compatible app, Python/JS SDK, or remote MicroCode IDE:</div>
                <div style="display:flex;gap:6px;align-items:center">
                  <code id="apiBaseUrlBox" style="flex:1;background:var(--surface);padding:7px 9px;border-radius:6px;border:1px solid var(--border);font-family:var(--mono);font-size:11px;overflow-x:auto;white-space:nowrap"></code>
                  <button class="tb-btn" onclick="navigator.clipboard&&navigator.clipboard.writeText(document.getElementById('apiBaseUrlBox').textContent)">Copy /v1</button>
                </div>
                <div style="display:flex;gap:6px;align-items:center">
                  <code id="apiKeyBox" style="flex:1;background:var(--surface);padding:7px 9px;border-radius:6px;border:1px solid var(--border);font-family:var(--mono);font-size:11px;overflow-x:auto;white-space:nowrap">\#(apiKeyForDrawer)</code>
                  <button class="tb-btn" onclick="navigator.clipboard&&navigator.clipboard.writeText('\#(apiKeyForDrawer)')">Copy Key</button>
                </div>
                <button class="btn-allow" style="padding:9px 12px;margin-top:4px" onclick="connectRemoteMicroCodeIDE()">Open in MicroCode IDE</button>
              </div>
            </div>
          </div>

        <script>
          const TOKEN = "\#(token)";
          const GATEWAY_API_KEY = "\#(apiKeyForDrawer)";
          const GATEWAY_NODE_NAME = "\#(nodeNameForDrawer)";
          function openToolsModal() {
            document.getElementById("toolsModal").style.display = "flex";
          }
          function closeToolsModal() {
            document.getElementById("toolsModal").style.display = "none";
          }
          function openApiModal() {
            document.getElementById("apiBaseUrlBox").textContent = window.location.origin + "/v1";
            document.getElementById("apiModal").style.display = "flex";
          }
          function closeApiModal() {
            document.getElementById("apiModal").style.display = "none";
          }
          function connectRemoteMicroCodeIDE() {
            const baseV1 = window.location.origin + "/v1";
            window.location.href = "microcode://llm-connect?endpoint=" + encodeURIComponent(baseV1) + "&token=" + encodeURIComponent(GATEWAY_API_KEY) + "&name=" + encodeURIComponent(GATEWAY_NODE_NAME);
          }
          if (window.location.search) {
            try { window.history.replaceState(null, "", window.location.pathname); } catch (_) {}
          }
          let lastRenderKey = "";
          let autoScroll = true;
          let isAgentLoading = false;
          let wasAgentLoadingClient = false;
          let lastNotifiedAlertKey = "";
          let browserAlertsEnabled = (localStorage.getItem("mc_alerts") === "1");
          let availableModels = [];
          let availableWorkspaces = [];
          let openDrawerIds = new Set();
          let stagedAttachments = [];
          let activePreviewPort = 0;
          let activePreviewPath = "";
          let voiceLang = localStorage.getItem("mc_voice_lang") || "th-TH";

          if ("serviceWorker" in navigator) {
            navigator.serviceWorker.register("/sw.js").catch(() => {});
          }

          const chatEl = document.getElementById("chat");
          const promptInput = document.getElementById("promptInput");

          const BELL_ON_SVG = `<svg width="15" height="15" viewBox="0 0 16 16" fill="none"><path d="M8 2.25a3.75 3.75 0 0 0-3.75 3.75v2.35c0 .53-.21 1.04-.59 1.41l-.66.66h10l-.66-.66a2 2 0 0 1-.59-1.41V6A3.75 3.75 0 0 0 8 2.25Z" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round"/><path d="M6.5 12.25a1.5 1.5 0 0 0 3 0" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"/></svg>`;
          const BELL_OFF_SVG = `<svg width="15" height="15" viewBox="0 0 16 16" fill="none"><path d="M8 2.25a3.75 3.75 0 0 1 3.75 3.75v2.1M4.25 5.6v2.75c0 .53-.21 1.04-.59 1.41l-.66.66h7.6M6.5 12.25a1.5 1.5 0 0 0 3 0M2.5 2.5l11 11" stroke="currentColor" stroke-width="1.35" stroke-linecap="round" stroke-linejoin="round"/></svg>`;
          const SPEAKER_SVG = `<svg width="11" height="11" viewBox="0 0 16 16" fill="none"><path d="M2.5 6h2.75L8.75 3v10l-3.5-3H2.5V6Z" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round"/><path d="M11 5.5a3.5 3.5 0 0 1 0 5" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"/></svg>`;
          const STOP_SQ_SVG = `<svg width="9" height="9" viewBox="0 0 12 12" fill="none"><rect x="2" y="2" width="8" height="8" rx="1.4" fill="currentColor"/></svg>`;
          const CLIP_INLINE_SVG = `<svg width="11" height="11" viewBox="0 0 16 16" fill="none" style="flex-shrink:0"><path d="M10.5 4.5 5.8 9.2a1.5 1.5 0 1 0 2.1 2.1l5-5a3 3 0 1 0-4.24-4.24l-5.2 5.2a4.5 4.5 0 0 0 6.36 6.36l4.4-4.4" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"/></svg>`;

          function syncAlertBtnUI() {
            const b = document.getElementById("notifToggleBtn");
            if (!b) return;
            b.classList.toggle("active-state", browserAlertsEnabled);
            b.style.opacity = browserAlertsEnabled ? "1" : "0.65";
            b.innerHTML = browserAlertsEnabled ? BELL_ON_SVG : BELL_OFF_SVG;
          }
          syncAlertBtnUI();

          const voicePillInit = document.getElementById("voiceLangPill");
          if (voicePillInit) voicePillInit.textContent = voiceLang.startsWith("th") ? "TH" : "EN";

          chatEl.addEventListener("scroll", () => {
            const dist = chatEl.scrollHeight - chatEl.scrollTop - chatEl.clientHeight;
            autoScroll = dist < 90;
          });

          promptInput.addEventListener("input", () => {
            promptInput.style.height = "auto";
            promptInput.style.height = Math.min(110, promptInput.scrollHeight) + "px";
            updateComposerButtons();
            handleAtMentionInput();
          });

          function updateComposerButtons() {
            const hasContent = promptInput.value.trim().length > 0 || stagedAttachments.length > 0;
            const sendBtn = document.getElementById("sendBtn");
            const stopBtn = document.getElementById("stopBtn");
            const queueBtn = document.getElementById("queueBtn");
            if (isAgentLoading) {
              stopBtn.style.display = "inline-flex";
              queueBtn.style.display = hasContent ? "inline-flex" : "none";
              sendBtn.style.display = hasContent ? "inline-flex" : "none";
              sendBtn.classList.toggle("disabled", !hasContent);
            } else {
              stopBtn.style.display = "none";
              queueBtn.style.display = "none";
              sendBtn.style.display = "inline-flex";
              sendBtn.classList.toggle("disabled", !hasContent);
            }
          }

          async function api(path, body) {
            const opts = {
              method: body ? "POST" : "GET",
              headers: { "X-Companion-Token": TOKEN, "Content-Type": "application/json" }
            };
            if (body) opts.body = JSON.stringify(body);
            const sep = path.includes("?") ? "&" : "?";
            const res = await fetch(path + sep + "token=" + encodeURIComponent(TOKEN), opts);
            return await res.json();
          }

          function esc(str) {
            return String(str == null ? "" : str)
              .replace(/&/g, "&amp;")
              .replace(/</g, "&lt;")
              .replace(/>/g, "&gt;")
              .replace(/"/g, "&quot;")
              .replace(/'/g, "&#39;");
          }

          function extFromPath(p) {
            const m = (p || "").match(/\.([a-zA-Z0-9]+)(?:#.*)?$/);
            return m ? m[1].toUpperCase().slice(0, 5) : "FILE";
          }

          function resolveLangKey(fileName, langHint) {
            const cleanFile = String(fileName || "").split("#")[0].split("?")[0].trim();
            const base = (cleanFile.split("/").pop() || "").toLowerCase();
            if (base === "dockerfile" || base.startsWith("dockerfile.") || base === "docker-compose.yml" || base === "docker-compose.yaml") return "docker";
            if (base === "cargo.toml" || base === "cargo.lock") return "rs";
            if (base === "package.json" || base === "package-lock.json") return "npm";
            if (base === "go.mod" || base === "go.sum") return "go";
            if (base === "pubspec.yaml") return "dart";
            if (base === "cmakelists.txt") return "cpp";
            if (base.startsWith(".git")) return "git";
            const dotIdx = base.lastIndexOf(".");
            const ext = dotIdx > 0 ? base.slice(dotIdx + 1) : "";
            const raw = (ext || String(langHint || "").trim().toLowerCase());
            switch (raw) {
              case "swift": return "swift";
              case "ts": case "mts": case "cts": case "typescript": return "ts";
              case "js": case "mjs": case "cjs": case "javascript": return "js";
              case "tsx": return "tsx";
              case "jsx": case "react": return "jsx";
              case "py": case "pyw": case "ipynb": case "python": return "py";
              case "rs": case "rust": return "rs";
              case "go": case "golang": return "go";
              case "html": case "htm": case "ejs": case "hbs": return "html";
              case "css": return "css";
              case "scss": case "sass": case "less": return "scss";
              case "svelte": return "svelte";
              case "vue": return "vue";
              case "c": case "h": return "c";
              case "cpp": case "cc": case "cxx": case "hpp": case "c++": return "cpp";
              case "m": case "mm": case "objc": case "objective-c": return "objc";
              case "cs": case "csharp": return "cs";
              case "java": case "jar": case "gradle": return "java";
              case "kt": case "kts": case "kotlin": return "kt";
              case "dart": case "flutter": return "dart";
              case "rb": case "ruby": return "rb";
              case "php": return "php";
              case "ar": case "ardium": return "ar";
              case "json": case "jsonc": case "jsonl": return "json";
              case "nodejs": case "node": return "nodejs";
              case "npm": return "npm";
              case "md": case "mdx": case "markdown": return "md";
              case "toml": return "toml";
              case "plist": case "xml": case "svg": return "xml";
              case "yml": case "yaml": case "ini": case "conf": return "yaml";
              case "sh": case "zsh": case "bash": case "fish": case "env": case "shell": return "sh";
              case "sql": case "db": case "sqlite": case "prisma": return "sql";
              case "docker": case "dockerfile": return "docker";
              case "git": case "diff": case "patch": return "git";
              default: return "code";
            }
          }

          // 100% Official PKief.material-icon-theme SVG Vector Icons (Matching Mac IDE ExtensionManager)
          function renderLangIcon(fileName, langHint, size) {
            const sz = size || 14;
            const key = resolveLangKey(fileName, langHint);
            let vb = "0 0 24 24";
            let inner = "";
            switch (key) {
              case "swift":
                vb = "0 0 24 24";
                inner = `<path fill="#ff6e40" d="M17.087 19.721c-2.36 1.36-5.59 1.5-8.86.1a13.8 13.8 0 0 1-6.23-5.32c.67.55 1.46 1 2.3 1.4 3.37 1.57 6.73 1.46 9.1 0-3.37-2.59-6.24-5.96-8.37-8.71-.45-.45-.78-1.01-1.12-1.51 8.28 6.05 7.92 7.59 2.41-1.01 4.89 4.94 9.43 7.74 9.43 7.74.16.09.25.16.36.22.1-.25.19-.51.26-.78.79-2.85-.11-6.12-2.08-8.81 4.55 2.75 7.25 7.91 6.12 12.24-.03.11-.06.22-.05.39 2.24 2.83 1.64 5.78 1.35 5.22-1.21-2.39-3.48-1.65-4.62-1.17"/>`;
                break;
              case "ts":
                vb = "0 0 16 16";
                inner = `<path fill="#0288d1" d="M2 2v12h12V2zm4 6h3v1H8v4H7V9H6zm5 0h2v1h-2v1h1a1.003 1.003 0 0 1 1 1v1a1.003 1.003 0 0 1-1 1h-2v-1h2v-1h-1a1.003 1.003 0 0 1-1-1V9a1.003 1.003 0 0 1 1-1"/>`;
                break;
              case "js":
                vb = "0 0 16 16";
                inner = `<path fill="#ffca28" d="M2 2v12h12V2zm6 6h1v4a1.003 1.003 0 0 1-1 1H7a1.003 1.003 0 0 1-1-1v-1h1v1h1zm3 0h2v1h-2v1h1a1.003 1.003 0 0 1 1 1v1a1.003 1.003 0 0 1-1 1h-2v-1h2v-1h-1a1.003 1.003 0 0 1-1-1V9a1.003 1.003 0 0 1 1-1"/>`;
                break;
              case "tsx":
                vb = "0 0 32 32";
                inner = `<path fill="#0288d1" d="M16 12c7.444 0 12 2.59 12 4s-4.556 4-12 4-12-2.59-12-4 4.556-4 12-4m0-2c-7.732 0-14 2.686-14 6s6.268 6 14 6 14-2.686 14-6-6.268-6-14-6"/><path fill="#0288d1" d="M16 14a2 2 0 1 0 2 2 2 2 0 0 0-2-2"/><path fill="#0288d1" d="M10.458 5.507c2.017 0 5.937 3.177 9.006 8.493 3.722 6.447 3.757 11.687 2.536 12.392a.9.9 0 0 1-.457.1c-2.017 0-5.938-3.176-9.007-8.492C8.814 11.553 8.779 6.313 10 5.608a.9.9 0 0 1 .458-.1m-.001-2A2.87 2.87 0 0 0 9 3.875C6.13 5.532 6.938 12.304 10.804 19c3.284 5.69 7.72 9.493 10.74 9.493A2.87 2.87 0 0 0 23 28.124c2.87-1.656 2.062-8.428-1.804-15.124-3.284-5.69-7.72-9.493-10.74-9.493Z"/><path fill="#0288d1" d="M21.543 5.507a.9.9 0 0 1 .457.1c1.221.706 1.186 5.946-2.536 12.393-3.07 5.316-6.99 8.493-9.007 8.493a.9.9 0 0 1-.457-.1C8.779 25.686 8.814 20.446 12.536 14c3.07-5.316 6.99-8.493 9.007-8.493m0-2c-3.02 0-7.455 3.804-10.74 9.493C6.939 19.696 6.13 26.468 9 28.124a2.87 2.87 0 0 0 1.457.369c3.02 0 7.455-3.804 10.74-9.493C25.061 12.304 25.87 5.532 23 3.876a2.87 2.87 0 0 0-1.457-.369"/>`;
                break;
              case "jsx":
                vb = "0 0 32 32";
                inner = `<path fill="#00bcd4" d="M16 12c7.444 0 12 2.59 12 4s-4.556 4-12 4-12-2.59-12-4 4.556-4 12-4m0-2c-7.732 0-14 2.686-14 6s6.268 6 14 6 14-2.686 14-6-6.268-6-14-6"/><path fill="#00bcd4" d="M16 14a2 2 0 1 0 2 2 2 2 0 0 0-2-2"/><path fill="#00bcd4" d="M10.458 5.507c2.017 0 5.937 3.177 9.006 8.493 3.722 6.447 3.757 11.687 2.536 12.392a.9.9 0 0 1-.457.1c-2.017 0-5.938-3.176-9.007-8.492C8.814 11.553 8.779 6.313 10 5.608a.9.9 0 0 1 .458-.1m-.001-2A2.87 2.87 0 0 0 9 3.875C6.13 5.532 6.938 12.304 10.804 19c3.284 5.69 7.72 9.493 10.74 9.493A2.87 2.87 0 0 0 23 28.124c2.87-1.656 2.062-8.428-1.804-15.124-3.284-5.69-7.72-9.493-10.74-9.493Z"/><path fill="#00bcd4" d="M21.543 5.507a.9.9 0 0 1 .457.1c1.221.706 1.186 5.946-2.536 12.393-3.07 5.316-6.99 8.493-9.007 8.493a.9.9 0 0 1-.457-.1C8.779 25.686 8.814 20.446 12.536 14c3.07-5.316 6.99-8.493 9.007-8.493m0-2c-3.02 0-7.455 3.804-10.74 9.493C6.939 19.696 6.13 26.468 9 28.124a2.87 2.87 0 0 0 1.457.369c3.02 0 7.455-3.804 10.74-9.493C25.061 12.304 25.87 5.532 23 3.876a2.87 2.87 0 0 0-1.457-.369"/>`;
                break;
              case "py":
                vb = "0 0 24 24";
                inner = `<path fill="#0288d1" d="M9.86 2A2.86 2.86 0 0 0 7 4.86v1.68h4.29c.39 0 .71.57.71.96H4.86A2.86 2.86 0 0 0 2 10.36v3.781a2.86 2.86 0 0 0 2.86 2.86h1.18v-2.68a2.85 2.85 0 0 1 2.85-2.86h5.25c1.58 0 2.86-1.271 2.86-2.851V4.86A2.86 2.86 0 0 0 14.14 2zm-.72 1.61c.4 0 .72.12.72.71s-.32.891-.72.891c-.39 0-.71-.3-.71-.89s.32-.711.71-.711"/><path fill="#fdd835" d="M17.959 7v2.68a2.85 2.85 0 0 1-2.85 2.859H9.86A2.85 2.85 0 0 0 7 15.389v3.75a2.86 2.86 0 0 0 2.86 2.86h4.28A2.86 2.86 0 0 0 17 19.14v-1.68h-4.291c-.39 0-.709-.57-.709-.96h7.14A2.86 2.86 0 0 0 22 13.64V9.86A2.86 2.86 0 0 0 19.14 7zM8.32 11.513l-.004.004.038-.004zm6.54 7.276c.39 0 .71.3.71.89a.71.71 0 0 1-.71.71c-.4 0-.72-.12-.72-.71s.32-.89.72-.89"/>`;
                break;
              case "rs":
                vb = "0 0 32 32";
                inner = `<path fill="#ff7043" d="m30 12-4-2V6h-4l-2-4-4 2-4-2-2 4H6v4l-4 2 2 4-2 4 4 2v4h4l2 4 4-2 4 2 2-4h4v-4l4-2-2-4ZM6 16a9.9 9.9 0 0 1 .842-4H10v8H6.842A9.9 9.9 0 0 1 6 16m10 10a9.98 9.98 0 0 1-7.978-4H16v-2h-2v-2h4c.819.819.297 2.308 1.179 3.37a1.89 1.89 0 0 0 1.46.63h3.34A9.98 9.98 0 0 1 16 26m-2-12v-2h4a1 1 0 0 1 0 2Zm11.158 6H24a2.006 2.006 0 0 1-2-2 2 2 0 0 0-2-2 3 3 0 0 0 3-3q0-.08-.004-.161A3.115 3.115 0 0 0 19.83 10H8.022a9.986 9.986 0 0 1 17.136 10"/>`;
                break;
              case "go":
                vb = "0 0 32 32";
                inner = `<path fill="#00acc1" d="M2 12h4v2H2zm-2 4h6v2H0zm4 4h2v2H4zm16.954-5H14v3h3.239a4.42 4.42 0 0 1-3.531 2 2.65 2.65 0 0 1-2.053-.858 2.86 2.86 0 0 1-.628-2.28A4.515 4.515 0 0 1 15.292 13a2.73 2.73 0 0 1 1.749.584l2.962-1.185A5.6 5.6 0 0 0 15.292 10a7.526 7.526 0 0 0-7.243 6.5 5.614 5.614 0 0 0 5.659 6.5 7.526 7.526 0 0 0 7.243-6.5 6.4 6.4 0 0 0 .003-1.5"/><path fill="#00acc1" d="M26.292 10a7.526 7.526 0 0 0-7.243 6.5 5.614 5.614 0 0 0 5.659 6.5 7.526 7.526 0 0 0 7.243-6.5 5.614 5.614 0 0 0-5.659-6.5m2.681 6.137A4.515 4.515 0 0 1 24.708 20a2.65 2.65 0 0 1-2.053-.858 2.86 2.86 0 0 1-.628-2.28A4.515 4.515 0 0 1 26.292 13a2.65 2.65 0 0 1 2.053.858 2.86 2.86 0 0 1 .628 2.28Z"/>`;
                break;
              case "html":
                vb = "0 0 32 32";
                inner = `<path fill="#e65100" d="m4 4 2 22 10 2 10-2 2-22Zm19.72 7H11.28l.29 3h11.86l-.802 9.335L15.99 25l-6.635-1.646L8.93 19h3.02l.19 2 3.86.77 3.84-.77.29-4H8.84L8 8h16Z"/>`;
                break;
              case "css":
                vb = "0 0 32 32";
                inner = `<path fill="#7e57c2" d="M20 18h-2v-2h-2v2c0 .193 0 .703 1.254 1.033A3.345 3.345 0 0 1 20 22h2v2h2v-2c0-.388-.562-.851-1.254-1.034C20.356 20.34 20 18.84 20 18m-3.254 2.966C14.356 20.34 14 18.84 14 18h-2v-2h-2v8h2v-2h4v2h2v-2c0-.388-.562-.851-1.254-1.034"/><path fill="#7e57c2" d="M24 4H4v20a4 4 0 0 0 4 4h16.16A3.84 3.84 0 0 0 28 24.16V8a4 4 0 0 0-4-4m2 14h-2v-2h-2v2c0 .193 0 .703 1.254 1.033A3.345 3.345 0 0 1 26 22v2a2 2 0 0 1-2 2h-2a2 2 0 0 1-2-2 2 2 0 0 1-2 2h-2a2 2 0 0 1-2-2 2 2 0 0 1-2 2h-2a2 2 0 0 1-2-2v-8a2 2 0 0 1 2-2h2a2 2 0 0 1 2 2 2 2 0 0 1 2-2h2a2 2 0 0 1 2 2 2 2 0 0 1 2-2h2a2 2 0 0 1 2 2Z"/>`;
                break;
              case "scss":
                vb = "0 0 32 32";
                inner = `<path fill="#ec407a" d="M27.837 5.673a4.33 4.33 0 0 0-2.293-2.701c-2.362-1.261-6.11-1.298-9.548-.092a26.3 26.3 0 0 0-8.76 4.966c-2.752 2.542-3.438 4.925-3.189 6.194.523 2.668 3.274 4.539 5.485 6.042.418.284.822.559 1.175.816-1.429.76-4.261 2.444-5.088 4.248a3.88 3.88 0 0 0-.118 3.332A2.37 2.37 0 0 0 6.869 29.8a5.6 5.6 0 0 0 1.49.2 6.35 6.35 0 0 0 5.19-2.856 6.74 6.74 0 0 0 .864-5.382 7.3 7.3 0 0 1 2.044-.03 3.92 3.92 0 0 1 2.816 1.311 1.82 1.82 0 0 1 .423 1.262 1.55 1.55 0 0 1-.772 1.05c-.234.14-.586.355-.504.803.036.194.198.633.894.512a2.93 2.93 0 0 0 2.145-2.651 4 4 0 0 0-1.197-2.904 5.94 5.94 0 0 0-4.396-1.626 10.6 10.6 0 0 0-2.672.304 20 20 0 0 0-2.203-1.846c-1.712-1.3-3.33-2.529-3.235-4.26.125-2.263 2.468-4.532 6.964-6.744 4.016-1.976 7.254-2.037 8.944-1.438a2 2 0 0 1 1.204.883 2.77 2.77 0 0 1-.36 2.47 9.71 9.71 0 0 1-7.425 4.304 3.86 3.86 0 0 1-3.238-.757c-.278-.302-.593-.645-1.074-.383q-.565.31-.225 1.189a3.9 3.9 0 0 0 2.407 1.92 11.7 11.7 0 0 0 7.128-.671c3.527-1.35 6.681-5.202 5.756-8.787M11.895 24.475a4 4 0 0 1-.192.468 4.5 4.5 0 0 1-.753 1.081 2.83 2.83 0 0 1-2.533 1.107c-.056-.032-.078-.146-.085-.193a3.28 3.28 0 0 1 1.076-2.284 11.3 11.3 0 0 1 2.644-1.933 3.85 3.85 0 0 1-.157 1.754"/>`;
                break;
              case "svelte":
                vb = "0 0 300 300";
                inner = `<path fill="#ff5722" d="M175.94 24.328c-13.037.252-26.009 3.872-37.471 11.174L79.912 72.818a67.13 67.13 0 0 0-30.355 44.906 70.8 70.8 0 0 0 6.959 45.445 67.2 67.2 0 0 0-10.035 25.102 71.54 71.54 0 0 0 12.236 54.156c23.351 33.41 69.468 43.311 102.81 22.07l58.559-37.158a67.36 67.36 0 0 0 30.355-44.906 70.77 70.77 0 0 0-6.982-45.422 67.65 67.65 0 0 0 10.059-25.102 71.63 71.63 0 0 0-12.236-54.156v-.18c-15.324-21.925-40.453-33.727-65.342-33.246zm5.137 28.68a46.5 46.5 0 0 1 36.09 19.969 42.98 42.98 0 0 1 7.365 32.557 45 45 0 0 1-1.393 5.455l-1.123 3.37-2.986-2.247a75.9 75.9 0 0 0-22.902-11.45l-2.244-.651.201-2.246a13.16 13.16 0 0 0-2.379-8.711 13.99 13.99 0 0 0-14.953-5.412 12.8 12.8 0 0 0-3.594 1.572l-58.578 37.25a12.24 12.24 0 0 0-5.502 8.15 13.1 13.1 0 0 0 2.246 9.834 14.03 14.03 0 0 0 14.93 5.569 13.5 13.5 0 0 0 3.594-1.573l22.453-14.234a41.8 41.8 0 0 1 11.898-5.232 46.48 46.48 0 0 1 49.914 18.502 43.02 43.02 0 0 1 7.363 32.557 40.42 40.42 0 0 1-18.254 27.078l-58.58 37.316a43 43 0 0 1-11.898 5.23A46.545 46.545 0 0 1 82.81 227.14a42.98 42.98 0 0 1-7.341-32.557 38 38 0 0 1 1.39-5.41l1.102-3.37 3.008 2.246a75.9 75.9 0 0 0 22.836 11.361l2.244.65-.201 2.247a13.25 13.25 0 0 0 2.447 8.644 14.03 14.03 0 0 0 15.043 5.569 13.1 13.1 0 0 0 3.592-1.573l58.467-37.316a12.17 12.17 0 0 0 5.502-8.173 12.96 12.96 0 0 0-2.246-9.811 14.03 14.03 0 0 0-15.043-5.568 12.8 12.8 0 0 0-3.592 1.57l-22.453 14.258a42.9 42.9 0 0 1-11.877 5.209 46.52 46.52 0 0 1-49.846-18.5 43.02 43.02 0 0 1-7.297-32.557A40.42 40.42 0 0 1 96.798 96.98l58.646-37.316a42.8 42.8 0 0 1 11.811-5.21 46.5 46.5 0 0 1 13.822-1.444z"/>`;
                break;
              case "vue":
                vb = "0 0 24 24";
                inner = `<path fill="#41b883" d="M1.791 3.851 12 21.471 22.209 3.936V3.85H18.24l-6.18 10.616L5.906 3.851z"/><path fill="#35495e" d="m5.907 3.851 6.152 10.617L18.24 3.851h-3.723L12.084 8.03 9.66 3.85z"/>`;
                break;
              case "c":
                vb = "0 0 32 32";
                inner = `<path fill="#0288d1" d="M19.563 22A5.57 5.57 0 0 1 14 16.437v-2.873A5.57 5.57 0 0 1 19.563 8H24V2h-4.437A11.563 11.563 0 0 0 8 13.563v2.873A11.564 11.564 0 0 0 19.563 28H24v-6Z"/>`;
                break;
              case "cpp":
                vb = "0 0 32 32";
                inner = `<path fill="#0288d1" d="M28 14v-4h-2v4h-6v-4h-2v4h-4v2h4v4h2v-4h6v4h2v-4h4v-2z"/><path fill="#0288d1" d="M13.563 22A5.57 5.57 0 0 1 8 16.437v-2.873A5.57 5.57 0 0 1 13.563 8H18V2h-4.437A11.563 11.563 0 0 0 2 13.563v2.873A11.564 11.564 0 0 0 13.563 28H18v-6Z"/>`;
                break;
              case "objc":
                vb = "0 0 32 32";
                inner = `<path fill="#ffab40" d="M19.563 22A5.57 5.57 0 0 1 14 16.437v-2.873A5.57 5.57 0 0 1 19.563 8H24V2h-4.437A11.563 11.563 0 0 0 8 13.563v2.873A11.564 11.564 0 0 0 19.563 28H24v-6Z"/>`;
                break;
              case "cs":
                vb = "0 0 32 32";
                inner = `<path fill="#0288d1" d="M30 14v-2h-2V8h-2v4h-2V8h-2v4h-2v2h2v2h-2v2h2v4h2v-4h2v4h2v-4h2v-2h-2v-2Zm-4 2h-2v-2h2Zm-12.437 6A5.57 5.57 0 0 1 8 16.437v-2.873A5.57 5.57 0 0 1 13.563 8H18V2h-4.437A11.563 11.563 0 0 0 2 13.563v2.873A11.564 11.564 0 0 0 13.563 28H18v-6Z"/>`;
                break;
              case "java":
                vb = "0 0 32 32";
                inner = `<path fill="#f44336" d="M4 26h24v2H4zM28 4H7a1 1 0 0 0-1 1v13a4 4 0 0 0 4 4h10a4 4 0 0 0 4-4v-4h4a2 2 0 0 0 2-2V6a2 2 0 0 0-2-2m0 8h-4V6h4Z"/>`;
                break;
              case "kt":
                vb = "0 0 24 24";
                inner = `<path fill="#b388ff" d="M2.975 2.976v18.048h18.05v-.03l-4.478-4.511-4.48-4.515 4.48-4.515 4.443-4.477z"/><path fill="#ff8a80" d="M2.975 2.976 12.018 12l9.007-9.024H2.975z" opacity=".75"/>`;
                break;
              case "dart":
                vb = "0 0 32 32";
                inner = `<path fill="#4fc3f7" d="M16.83 2a1.3 1.3 0 0 0-.916.377l-.013.01L7.323 7.34l8.556 8.55v.005l10.283 10.277 1.96-3.529-7.068-16.96-3.299-3.297A1.3 1.3 0 0 0 16.828 2Z"/><path fill="#01579b" d="m7.343 7.32-4.955 8.565-.01.013a1.297 1.297 0 0 0 .004 1.835l.005.005 4.106 4.107 16.064 6.314 3.632-2.015-.098-.098-.025.002L15.995 15.97h-.012z"/><path fill="#01579b" d="m7.321 7.324 8.753 8.755h.013L26.16 26.156l3.835-.73L30 14.089l-4.049-3.965a6.5 6.5 0 0 0-3.618-1.612l.002-.043L7.323 7.325Z"/><path fill="#64b5f6" d="m7.332 7.335 8.758 8.75v.013l10.079 10.071L25.436 30H14.09l-3.967-4.048a6.5 6.5 0 0 1-1.611-3.618l-.045.004Z"/>`;
                break;
              case "rb":
                vb = "0 0 24 24";
                inner = `<path fill="#f44336" d="M18.041 3.177c2.24.382 2.879 1.919 2.843 3.527V6.67l-1.013 13.266-13.132.897h.008c-1.093-.044-3.518-.151-3.634-3.545l1.217-2.222 2.462 5.74 2.097-6.77-.045.009.018-.018 6.85 2.186L13.945 9.3l6.53-.409-5.144-4.212 2.71-1.51v.009M3.113 17.252v.017zM6.916 6.874c2.63-2.622 6.033-4.168 7.34-2.844 1.297 1.306-.072 4.523-2.702 7.135-2.666 2.613-6.015 4.248-7.322 2.933-1.306-1.324.036-4.612 2.675-7.224z"/>`;
                break;
              case "php":
                vb = "0 0 24 24";
                inner = `<path fill="#1e88e5" d="M12 18.08c-6.63 0-12-2.72-12-6.08s5.37-6.08 12-6.08S24 8.64 24 12s-5.37 6.08-12 6.08m-5.19-7.95c.54 0 .91.1 1.09.31.18.2.22.56.13 1.03-.1.53-.29.87-.58 1.09q-.42.33-1.29.33h-.87l.53-2.76zm-3.5 5.55h1.44l.34-1.75h1.23c.54 0 .98-.06 1.33-.17.35-.12.67-.31.96-.58.24-.22.43-.46.58-.73.15-.26.26-.56.31-.88.16-.78.05-1.39-.33-1.82-.39-.44-.99-.65-1.82-.65H4.59zm7.25-8.33-1.28 6.58h1.42l.74-3.77h1.14c.36 0 .6.06.71.18s.13.34.07.66l-.57 2.93h1.45l.59-3.07c.13-.62.03-1.07-.27-1.36-.3-.27-.85-.4-1.65-.4h-1.27L12 7.35zM18 10.13c.55 0 .91.1 1.09.31.18.2.22.56.13 1.03-.1.53-.29.87-.57 1.09-.29.22-.72.33-1.3.33h-.85l.5-2.76zm-3.5 5.55h1.44l.34-1.75h1.22c.55 0 1-.06 1.35-.17.35-.12.65-.31.95-.58.24-.22.44-.46.58-.73.15-.26.26-.56.32-.88.15-.78.04-1.39-.34-1.82-.36-.44-.99-.65-1.82-.65h-2.75z"/>`;
                break;
              case "ar":
                vb = "0 0 24 24";
                inner = `<path fill="#7c4dff" d="M12 2L2 19h4.2l2.1-4h7.4l2.1 4H22L12 2zm-1.9 9.5L12 6.8l1.9 4.7h-3.8z"/>`;
                break;
              case "json":
                vb = "0 -960 960 960";
                inner = `<path fill="#f9a825" d="M560-160v-80h120q17 0 28.5-11.5T720-280v-80q0-38 22-69t58-44v-14q-36-13-58-44t-22-69v-80q0-17-11.5-28.5T680-720H560v-80h120q50 0 85 35t35 85v80q0 17 11.5 28.5T840-560h40v160h-40q-17 0-28.5 11.5T800-360v80q0 50-35 85t-85 35zm-280 0q-50 0-85-35t-35-85v-80q0-17-11.5-28.5T120-400H80v-160h40q17 0 28.5-11.5T160-600v-80q0-50 35-85t85-35h120v80H280q-17 0-28.5 11.5T240-680v80q0 38-22 69t-58 44v14q36 13 58 44t22 69v80q0 17 11.5 28.5T280-240h120v80z"/>`;
                break;
              case "nodejs":
                vb = "0 0 32 32";
                inner = `<path fill="#8bc34a" d="M16 20.003v2h4a2 2 0 0 0 2-2v-2a2 2 0 0 0-2-2h-2v-2h4v-2h-4a2 2 0 0 0-2 2v2a2 2 0 0 0 2 2h2v2Z"/><path fill="#8bc34a" d="m16 3.003-12 7v14l4 2h6v-13.5a.5.5 0 0 0-.5-.5h-1a.5.5 0 0 0-.5.5v11.5H8l-2-1.034V11.15l10-5.833 10 5.833v11.703l-10 5.833-1.745-1.022L13 29.253l3 1.75 12-7v-14Z"/>`;
                break;
              case "npm":
                vb = "0 0 32 32";
                inner = `<path fill="#e53935" d="M4 4v24h24V4Zm20 20h-4V12h-4v12H8V8h16Z"/>`;
                break;
              case "md":
                vb = "0 0 32 32";
                inner = `<path fill="#42a5f5" d="m14 10-4 3.5L6 10H4v12h4v-6l2 2 2-2v6h4V10zm12 6v-6h-4v6h-4l6 8 6-8z"/>`;
                break;
              case "toml":
                vb = "0 0 16 16";
                inner = `<path fill="#cfd8dc" d="M4 6V4h8v2H9v7H7V6z"/><path fill="#ef5350" d="M4 1v1H2v12h2v1H1V1zm8 0v1h2v12h-2v1h3V1z"/>`;
                break;
              case "xml":
                vb = "0 0 24 24";
                inner = `<path fill="#8bc34a" d="M13 9h5.5L13 3.5zM6 2h8l6 6v12a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V4c0-1.11.89-2 2-2m.12 13.5 3.74 3.74 1.42-1.41-2.33-2.33 2.33-2.33-1.42-1.41zm11.16 0-3.74-3.74-1.42 1.41 2.33 2.33-2.33 2.33 1.42 1.41z"/>`;
                break;
              case "yaml":
                vb = "0 0 24 24";
                inner = `<path fill="#ff5252" d="M13 9h5.5L13 3.5zM6 2h8l6 6v12c0 1.1-.9 2-2 2H6c-1.1 0-2-.9-2-2V4c0-1.1.9-2 2-2m12 16v-2H9v2zm-4-4v-2H6v2z"/>`;
                break;
              case "sh":
                vb = "0 0 16 16";
                inner = `<path fill="#ff7043" d="M2 2a1 1 0 0 0-1 1v10c0 .554.446 1 1 1h12c.554 0 1-.446 1-1V3a1 1 0 0 0-1-1zm0 3h12v8H2zm1 2 2 2-2 2 1 1 3-3-3-3zm5 3.5V12h5v-1.5z"/>`;
                break;
              case "sql":
                vb = "0 0 32 32";
                inner = `<path fill="#ffca28" d="M16 24c-5.525 0-10-.9-10-2v4c0 1.1 4.475 2 10 2s10-.9 10-2v-4c0 1.1-4.475 2-10 2m0-8c-5.525 0-10-.9-10-2v4c0 1.1 4.475 2 10 2s10-.9 10-2v-4c0 1.1-4.475 2-10 2m0-12C10.477 4 6 4.895 6 6v4c0 1.1 4.475 2 10 2s10-.9 10-2V6c0-1.105-4.477-2-10-2"/>`;
                break;
              case "docker":
                vb = "0 0 24 24";
                inner = `<path fill="#0288d1" d="M21.81 10.25c-.06-.04-.56-.43-1.64-.43-.28 0-.56.03-.84.08-.21-1.4-1.38-2.11-1.43-2.14l-.29-.17-.18.27c-.24.36-.43.77-.51 1.19-.2.8-.08 1.56.33 2.21-.49.28-1.29.35-1.46.35H2.62c-.34 0-.62.28-.62.63 0 1.15.18 2.3.58 3.38.45 1.19 1.13 2.07 2 2.61.98.6 2.59.94 4.42.94.79 0 1.61-.07 2.42-.22 1.12-.2 2.2-.59 3.19-1.16A8.3 8.3 0 0 0 16.78 16c1.05-1.17 1.67-2.5 2.12-3.65h.19c1.14 0 1.85-.46 2.24-.85.26-.24.45-.53.59-.87l.08-.24zm-17.96.99h1.76c.08 0 .16-.07.16-.16V9.5c0-.08-.07-.16-.16-.16H3.85c-.09 0-.16.07-.16.16v1.58c.01.09.07.16.16.16m2.43 0h1.76c.08 0 .16-.07.16-.16V9.5c0-.08-.07-.16-.16-.16H6.28c-.09 0-.16.07-.16.16v1.58c.01.09.07.16.16.16m2.47 0h1.75c.1 0 .17-.07.17-.16V9.5c0-.08-.06-.16-.17-.16H8.75c-.08 0-.15.07-.15.16v1.58c0 .09.06.16.15.16m2.44 0h1.77c.08 0 .15-.07.15-.16V9.5c0-.08-.06-.16-.15-.16h-1.77c-.08 0-.15.07-.15.16v1.58c0 .09.07.16.15.16M6.28 9h1.76c.08 0 .16-.09.16-.18V7.25c0-.09-.07-.16-.16-.16H6.28c-.09 0-.16.06-.16.16v1.57c.01.09.07.18.16.18m2.47 0h1.75c.1 0 .17-.09.17-.18V7.25c0-.09-.06-.16-.17-.16H8.75c-.08 0-.15.06-.15.16v1.57c0 .09.06.18.15.18m2.44 0h1.77c.08 0 .15-.09.15-.18V7.25c0-.09-.07-.16-.15-.16h-1.77c-.08 0-.15.06-.15.16v1.57c0 .09.07.18.15.18m0-2.28h1.77c.08 0 .15-.07.15-.16V5c0-.1-.07-.17-.15-.17h-1.77c-.08 0-.15.06-.15.17v1.56c0 .08.07.16.15.16m2.46 4.52h1.76c.09 0 .16-.07.16-.16V9.5c0-.08-.07-.16-.16-.16h-1.76c-.08 0-.15.07-.15.16v1.58c0 .09.07.16.15.16"/>`;
                break;
              case "git":
                vb = "0 0 32 32";
                inner = `<path fill="#e64a19" d="M13.172 2.828 11.78 4.22l1.91 1.91 2 2A2.986 2.986 0 0 1 20 10.81a3.25 3.25 0 0 1-.31 1.31l2.06 2a2.68 2.68 0 0 1 3.37.57 2.86 2.86 0 0 1 .88 2.117 3.02 3.02 0 0 1-.856 2.109A2.9 2.9 0 0 1 23 19.81a2.93 2.93 0 0 1-2.13-.87 2.694 2.694 0 0 1-.56-3.38l-2-2.06a3 3 0 0 1-.31.12V20a3 3 0 0 1 1.44 1.09 2.92 2.92 0 0 1 .56 1.72 2.88 2.88 0 0 1-.878 2.128 2.98 2.98 0 0 1-2.048.871 2.981 2.981 0 0 1-2.514-4.719A3 3 0 0 1 16 20v-6.38a2.96 2.96 0 0 1-1.44-1.09 2.9 2.9 0 0 1-.56-1.72 2.9 2.9 0 0 1 .31-1.31l-3.9-3.9-7.579 7.572a4 4 0 0 0-.001 5.658l10.342 10.342a4 4 0 0 0 5.656 0l10.344-10.344a4 4 0 0 0 0-5.656L18.828 2.828a4 4 0 0 0-5.656 0"/>`;
                break;
              default:
                vb = "0 0 24 24";
                inner = `<path fill="#90a4ae" d="M14.6 16.6 19.2 12l-4.6-4.6L16 6l6 6-6 6-1.4-1.4m-5.2 0L4.8 12l4.6-4.6L8 6l-6 6 6 6 1.4-1.4z"/>`;
                break;
            }
            return `<span class="lang-icon-badge" style="width:${sz}px;height:${sz}px"><svg width="${sz}" height="${sz}" viewBox="${vb}" fill="none">${inner}</svg></span>`;
          }

          function renderCodeCard(lang, rawCode, fileHint) {
            const rawLang = (lang || "").trim();
            const cleanLang = rawLang.toLowerCase() || "code";
            const displayTitle = fileHint || rawLang || "code";
            const lines = (rawCode || "").replace(/\n$/, "").split("\n");
            const isDiff = cleanLang === "diff" || cleanLang === "patch" || lines.some(l => l.startsWith("@@ ") || (l.startsWith("+ ") && lines.some(x => x.startsWith("- "))));
            const encoded = encodeURIComponent(rawCode || "");
            let addedCount = 0;
            let removedCount = 0;
            const rows = lines.map((line, i) => {
              let cls = "code-line";
              if (isDiff) {
                if (line.startsWith("+") && !line.startsWith("+++")) { cls += " add"; addedCount++; }
                else if (line.startsWith("-") && !line.startsWith("---")) { cls += " del"; removedCount++; }
                else if (line.startsWith("@@")) cls += " hunk";
              }
              return `<div class="${cls}"><span class="ln">${i + 1}</span><span class="lc">${esc(line)}</span></div>`;
            }).join("");
            const diffStats = isDiff
              ? `${addedCount > 0 ? `<span class="diff-add" style="margin-left:5px">+${addedCount}</span>` : ""}${removedCount > 0 ? `<span class="diff-del" style="margin-left:4px">-${removedCount}</span>` : ""}`
              : "";
            const iconHTML = renderLangIcon(fileHint || cleanLang, cleanLang, 14);
            return `<div class="code-card">
              <div class="code-header">
                <span style="display:inline-flex;align-items:center;gap:6px;min-width:0">${iconHTML}<span class="code-lang" style="text-transform:${fileHint ? 'none' : 'uppercase'}">${esc(displayTitle)}</span>${diffStats} <span style="color:var(--muted)">· ${lines.length} line${lines.length === 1 ? "" : "s"}</span></span>
                <button class="copy-btn" onclick="copyCode(this, '${encoded}')">Copy</button>
              </div>
              <div class="code-lines">${rows}</div>
            </div>`;
          }

          function copyCode(btn, encoded) {
            try {
              navigator.clipboard.writeText(decodeURIComponent(encoded));
              btn.textContent = "Copied";
              setTimeout(() => { btn.textContent = "Copy"; }, 1400);
            } catch (_) {}
          }

          function formatInline(text) {
            let s = esc(text);
            // File links [label](file:///...) -> formal IDE file badge with authentic Language Icon
            s = s.replace(/\[\s*([^\]]+?)\s*\]\((?:file:\/\/[^)]+)\)/g, (_, label) => {
              return `<span class="file-pill">${renderLangIcon(label, "", 13)}<span class="file-name">${esc(label)}</span></span>`;
            });
            // Web links
            s = s.replace(/\[\s*([^\]]+?)\s*\]\((https?:\/\/[^)]+)\)/g, '<a href="$2" target="_blank" style="color:#93c5fd;text-decoration:underline">$1</a>');
            // Inline code
            s = s.replace(/`([^`\n]+)`/g, '<span class="inline-code">$1</span>');
            // Bold
            s = s.replace(/\*\*([^*]+)\*\*/g, '<strong>$1</strong>');
            return s;
          }

          function parseProseSegment(segment) {
            const lines = (segment || "").split("\n");
            let out = [];
            let inUL = false;
            let inOL = false;
            const closeLists = () => {
              if (inUL) { out.push("</ul>"); inUL = false; }
              if (inOL) { out.push("</ol>"); inOL = false; }
            };
            for (let rawLine of lines) {
              const t = rawLine.trim();
              if (!t) { closeLists(); continue; }
              if (/^#{1,4}\s+/.test(t)) {
                closeLists();
                out.push(`<h3>${formatInline(t.replace(/^#{1,4}\s+/, ""))}</h3>`);
              } else if (/^[-*]\s+/.test(t)) {
                if (inOL) { out.push("</ol>"); inOL = false; }
                if (!inUL) { out.push("<ul>"); inUL = true; }
                out.push(`<li>${formatInline(t.replace(/^[-*]\s+/, ""))}</li>`);
              } else if (/^\d+\.\s+/.test(t)) {
                if (inUL) { out.push("</ul>"); inUL = false; }
                if (!inOL) { out.push("<ol>"); inOL = true; }
                out.push(`<li>${formatInline(t.replace(/^\d+\.\s+/, ""))}</li>`);
              } else if (t.startsWith("> ")) {
                closeLists();
                out.push(`<blockquote>${formatInline(t.slice(2))}</blockquote>`);
              } else {
                closeLists();
                out.push(`<p>${formatInline(rawLine)}</p>`);
              }
            }
            closeLists();
            return out.join("");
          }

          function parseMessageContent(raw) {
            if (!raw) return "";
            const fenceRegex = /```([^\r\n`]*)\r?\n([\s\S]*?)```/g;
            let lastIdx = 0;
            let parts = [];
            let match;
            while ((match = fenceRegex.exec(raw)) !== null) {
              if (match.index > lastIdx) {
                parts.push(parseProseSegment(raw.slice(lastIdx, match.index)));
              }
              parts.push(renderCodeCard(match[1], match[2]));
              lastIdx = fenceRegex.lastIndex;
            }
            if (lastIdx < raw.length) {
              const rest = raw.slice(lastIdx);
              const openFence = rest.match(/```([^\r\n`]*)\r?\n([\s\S]*)$/);
              if (openFence) {
                const before = rest.slice(0, openFence.index);
                if (before.trim()) parts.push(parseProseSegment(before));
                parts.push(renderCodeCard(openFence[1], openFence[2]));
              } else {
                parts.push(parseProseSegment(rest));
              }
            }
            return `<div class="prose">${parts.join("")}</div>`;
          }

          function renderToolItem(t, msgId, idx) {
            const drawerId = `tool-${msgId}-${idx}`;
            const isOpen = openDrawerIds.has(drawerId) ? "open" : "";
            if (t.kind === "analyze") {
              const lr = t.lineRange ? `<span class="line-range">${esc(t.lineRange)}</span>` : "";
              const body = t.output ? `<div class="tool-drawer"><pre class="tool-output-pre">${esc(t.output)}</pre></div>` : "";
              return `<details class="tool-row" data-did="${drawerId}" ${isOpen} ontoggle="trackDrawer(this)">
                <summary>
                  <span class="tool-verb">Analyzed</span>
                  <span class="file-pill">
                    ${renderLangIcon(t.target, t.ext, 14)}
                    <span class="file-name">${esc(t.target)}</span>
                    ${lr}
                  </span>
                  <span class="chev">›</span>
                </summary>
                ${body}
              </details>`;
            }
            if (t.kind === "edit") {
              const addStr = (t.added > 0 || t.removed === 0) ? `<span class="diff-add">+${t.added || 0}</span>` : "";
              const delStr = (t.removed > 0) ? `<span class="diff-del">-${t.removed}</span>` : "";
              const diffCard = t.diff ? renderCodeCard("diff", t.diff, t.target) : "";
              return `<details class="tool-row" data-did="${drawerId}" ${isOpen} ontoggle="trackDrawer(this)">
                <summary>
                  <span class="tool-verb">Edited</span>
                  <span class="file-pill">
                    ${renderLangIcon(t.target, t.ext, 14)}
                    <span class="file-name">${esc(t.target)}</span>
                    ${addStr} ${delStr}
                  </span>
                  <span class="chev">›</span>
                </summary>
                <div style="margin-left:10px">${diffCard}</div>
              </details>`;
            }
            if (t.kind === "command") {
              const exitNote = t.exitNote ? `<span class="diff-del">· ${esc(t.exitNote)}</span>` : "";
              const body = t.output ? `<div class="tool-drawer"><pre class="tool-output-pre">${esc(t.output)}</pre></div>` : "";
              return `<details class="tool-row" data-did="${drawerId}" ${isOpen} ontoggle="trackDrawer(this)">
                <summary>
                  <span class="tool-verb">Ran</span>
                  <span class="file-pill" style="background:rgba(255,255,255,0.03)">
                    ${renderLangIcon("sh", "sh", 13)}
                    <span class="cmd-summary">${esc(t.target)}</span>
                  </span>
                  ${exitNote}
                  <span class="chev">›</span>
                </summary>
                ${body}
              </details>`;
            }
            const body = t.output ? `<div class="tool-drawer"><pre class="tool-output-pre">${esc(t.output)}</pre></div>` : "";
            return `<details class="tool-row" data-did="${drawerId}" ${isOpen} ontoggle="trackDrawer(this)">
              <summary>
                <span class="tool-verb">${esc(t.verb || "Executed")}</span>
                <span class="cmd-summary">${esc(t.target)}</span>
                <span class="chev">›</span>
              </summary>
              ${body}
            </details>`;
          }

          function trackDrawer(el) {
            const id = el.getAttribute("data-did");
            if (!id) return;
            if (el.open) openDrawerIds.add(id);
            else openDrawerIds.delete(id);
          }

          let pollTimer = null;
          let sseConnected = false;
          let evtSource = null;
          let consecutiveConnFailures = 0;
          let lastStateSnapshot = null;
          const OUTBOX_STORAGE_KEY = "mc_outbox_queue_v1";
          const STATE_CACHE_KEY = "mc_cached_state_v1";

          function loadDeviceOutbox() {
            try { return JSON.parse(localStorage.getItem(OUTBOX_STORAGE_KEY) || "[]") || []; } catch (_) { return []; }
          }
          function saveDeviceOutbox(items) {
            try { localStorage.setItem(OUTBOX_STORAGE_KEY, JSON.stringify(items || [])); } catch (_) {}
          }
          async function flushDeviceOutbox() {
            const queue = loadDeviceOutbox();
            if (!queue.length) return;
            const remaining = [];
            let flushedAny = false;
            for (let i = 0; i < queue.length; i++) {
              const item = queue[i];
              try {
                const res = await api("/api/send", { prompt: item.prompt, enqueue: !!item.enqueue, attachments: item.attachments || [] });
                if (res && res.ok) {
                  flushedAny = true;
                } else {
                  remaining.push(item);
                }
              } catch (_) {
                for (let j = i; j < queue.length; j++) remaining.push(queue[j]);
                break;
              }
            }
            saveDeviceOutbox(remaining);
            if (flushedAny) {
              lastRenderKey = "";
              pollState();
            } else if (lastStateSnapshot) {
              applyStatePayload(lastStateSnapshot);
            }
          }

          function schedulePoll(delayMs) {
            if (pollTimer) clearTimeout(pollTimer);
            pollTimer = setTimeout(pollLoop, delayMs);
          }

          function connectSSEStream() {
            if (typeof EventSource === "undefined") return;
            try {
              if (evtSource) { try { evtSource.close(); } catch (_) {} }
              evtSource = new EventSource("/api/stream?token=" + encodeURIComponent(TOKEN));
              evtSource.onopen = () => {
                sseConnected = true;
                consecutiveConnFailures = 0;
                document.getElementById("connDot").style.background = "#22c55e";
                flushDeviceOutbox();
              };
              evtSource.onmessage = (ev) => {
                if (!ev || !ev.data) return;
                try {
                  const s = JSON.parse(ev.data);
                  sseConnected = true;
                  consecutiveConnFailures = 0;
                  applyStatePayload(s);
                } catch (_) {}
              };
              evtSource.onerror = () => {
                sseConnected = false;
                try { evtSource.close(); } catch (_) {}
                evtSource = null;
                setTimeout(connectSSEStream, 1100);
              };
            } catch (_) {
              sseConnected = false;
            }
          }

          async function pollLoop() {
            if (!document.hidden && !sseConnected) {
              await pollState();
            }
            schedulePoll(sseConnected ? 5000 : (isAgentLoading ? 380 : 1400));
          }

          async function pollState() {
            try {
              const s = await api("/api/state");
              consecutiveConnFailures = 0;
              applyStatePayload(s);
              if (loadDeviceOutbox().length > 0) flushDeviceOutbox();
            } catch (e) {
              consecutiveConnFailures += 1;
              if (!sseConnected && consecutiveConnFailures >= 3) {
                document.getElementById("connDot").style.background = navigator.onLine ? "#f59e0b" : "#71717a";
              }
            }
          }

          let lastSeenReloadSeq = -1;
          let lastSeenActivePort = 0;

          function providerIconURL(id) {
            return "/api/icon/provider?id=" + encodeURIComponent(id || "microcode");
          }

          function applyStatePayload(s) {
            try {
              lastStateSnapshot = s;
              try { localStorage.setItem(STATE_CACHE_KEY, JSON.stringify(s)); } catch (_) {}
              consecutiveConnFailures = 0;
              document.getElementById("connDot").style.background = "#22c55e";
              const wsLabelEl = document.getElementById("wsNameLabel");
              const chatLabelEl = document.getElementById("chatNameLabel");
              const wsIconEl = document.getElementById("wsLangIcon");
              if (wsLabelEl) wsLabelEl.textContent = s.workspace || "Workspace";
              if (chatLabelEl) chatLabelEl.textContent = s.sessionTitle || "Chat";
              const wsLangKey = s.workspaceLang || "code";
              if (wsIconEl && wsIconEl.getAttribute("data-lang") !== wsLangKey) {
                wsIconEl.setAttribute("data-lang", wsLangKey);
                wsIconEl.innerHTML = renderLangIcon("", wsLangKey, 14);
              }

              const cleanModelLabel = String(s.modelLabel || "Select Model").replace(/^(Subscription|Enterprise|API|BYOK|Local|Local LLM|Sovereign AI|ACP)\s*·\s*/i, "");
              document.getElementById("modelPillText").textContent = cleanModelLabel;
              const pillIconEl = document.getElementById("modelPillIcon");
              const activeBrandId = s.providerId || "gemini";
              if (pillIconEl && pillIconEl.getAttribute("data-pid") !== activeBrandId) {
                pillIconEl.setAttribute("data-pid", activeBrandId);
                pillIconEl.src = providerIconURL(activeBrandId);
              }

              const portChip = document.getElementById("livePortChip");
              const portText = document.getElementById("livePortText");
              const navPrevBtn = document.getElementById("navPreviewBtn");
              const toolsPrevSub = document.getElementById("toolsPreviewSub");
              const livePort = parseInt(s.activeDevPort || 0, 10) || 0;
              const hasLocalPrev = !!s.hasLocalPreview;

              if (livePort > 0) {
                activePreviewPort = livePort;
                activePreviewPath = s.webPreviewProxyURL || ("/preview/" + livePort + "/");
                if (portChip) portChip.style.display = "inline-flex";
                if (navPrevBtn) navPrevBtn.style.display = "none";
                if (portText) portText.textContent = ":" + livePort;
                if (toolsPrevSub) toolsPrevSub.textContent = "Live on :" + livePort;
              } else if (hasLocalPrev) {
                activePreviewPort = 0;
                activePreviewPath = s.webPreviewProxyURL || "/preview/local/";
                if (portChip) portChip.style.display = "inline-flex";
                if (navPrevBtn) navPrevBtn.style.display = "none";
                if (portText) portText.textContent = "Local";
                if (toolsPrevSub) toolsPrevSub.textContent = "Workspace HTML / Canvas";
              } else {
                activePreviewPort = 0;
                activePreviewPath = "";
                if (portChip) portChip.style.display = "none";
                if (navPrevBtn) navPrevBtn.style.display = "inline-flex";
                if (toolsPrevSub) toolsPrevSub.textContent = "Auto-detect & Run";
              }

              // Smart Harness Sync: auto-switch/reload open Preview modal when port or reloadSeq changes
              const reloadSeq = (typeof s.previewReloadSeq === "number") ? s.previewReloadSeq : 0;
              const prevModalOpen = (document.getElementById("previewModal").style.display === "flex");
              if (livePort > 0 && livePort !== lastSeenActivePort) {
                lastSeenActivePort = livePort;
                if (prevModalOpen) {
                  loadPreviewPort(livePort);
                  refreshPreviewPorts(false);
                }
              } else if (livePort === 0 && lastSeenActivePort !== 0) {
                lastSeenActivePort = 0;
                if (prevModalOpen) {
                  refreshPreviewPorts(true);
                }
              }
              if (lastSeenReloadSeq >= 0 && reloadSeq !== lastSeenReloadSeq && prevModalOpen) {
                if (livePort > 0 && currentPreviewPort !== livePort) {
                  loadPreviewPort(livePort);
                } else {
                  reloadPreviewFrame();
                }
                refreshPreviewPorts(false);
              }
              lastSeenReloadSeq = reloadSeq;

              // Instant Mobile Notifications, Haptics & Subtle Audio Chime
              if (s.pendingTool && s.pendingTool.id) {
                const k = "tool:" + s.pendingTool.id;
                if (lastNotifiedAlertKey !== k) {
                  lastNotifiedAlertKey = k;
                  fireMobileAlert("Approval Needed: " + s.pendingTool.toolName, s.pendingTool.description || "Tap to approve or deny.");
                }
              } else if (s.plan && s.plan.state === "pending") {
                const k = "plan:" + s.plan.title + ":" + s.plan.totalSteps;
                if (lastNotifiedAlertKey !== k) {
                  lastNotifiedAlertKey = k;
                  fireMobileAlert("Plan Ready for Review", s.plan.title + " (" + s.plan.totalSteps + " steps)");
                }
              } else if (wasAgentLoadingClient && !s.isLoading) {
                fireMobileAlert("MicroCode Task Complete", (s.workspace || "Workspace") + " finished executing.");
              }
              wasAgentLoadingClient = !!s.isLoading;

              // Workspaces list (ordered 100% like Mac IDE Projects -> Chats)
              availableWorkspaces = s.workspaces || [];
              if (document.getElementById("workspaceModal").style.display === "flex") {
                renderWorkspaceList();
              }

              // Live Task Activity Bar & Composer State
              isAgentLoading = !!s.isLoading;
              updateComposerButtons();
              const activityBar = document.getElementById("liveActivityBar");
              if (isAgentLoading) {
                activityBar.style.display = "flex";
                document.getElementById("liveActivityText").textContent = s.currentTool || s.phase || "Running agent step…";
                const stepPill = document.getElementById("liveStepPill");
                if (s.stepCount > 0) {
                  stepPill.style.display = "inline-block";
                  stepPill.textContent = s.stepCount + (s.stepCount === 1 ? " step" : " steps");
                } else {
                  stepPill.style.display = "none";
                }
              } else {
                activityBar.style.display = "none";
              }

              // Approval Banners
              let bannersHTML = "";
              if (s.plan && s.plan.state === "pending") {
                bannersHTML += `<div class="approval-card">
                  <div class="approval-title">Implementation Plan Approval Required</div>
                  <div class="approval-desc">${esc(s.plan.title)} (${s.plan.totalSteps} steps)</div>
                  <div class="approval-actions">
                    <button class="btn-allow" onclick="api('/api/plan/approve',{})">Proceed</button>
                    <button class="btn-deny" onclick="api('/api/plan/reject',{})">Reject</button>
                  </div>
                </div>`;
              }
              if (s.pendingTool) {
                bannersHTML += `<div class="approval-card">
                  <div class="approval-title">Tool Execution Approval: ${esc(s.pendingTool.toolName)}</div>
                  <div class="approval-desc">${esc(s.pendingTool.description)}</div>
                  <div class="approval-actions">
                    <button class="btn-allow" onclick="api('/api/tool/approve',{})">Approve</button>
                    <button class="btn-deny" onclick="api('/api/tool/reject',{})">Deny</button>
                  </div>
                </div>`;
              }
              const bannersEl = document.getElementById("banners");
              if (bannersEl.innerHTML !== bannersHTML) bannersEl.innerHTML = bannersHTML;

              // Chat Messages
              const deviceOutbox = loadDeviceOutbox();
              const msgKey = JSON.stringify(s.messages || []) + "|" + JSON.stringify(deviceOutbox) + "|" + isAgentLoading + "|" + (s.currentTool || "") + "|" + (s.workspacePath || "") + "|" + activeBrandId + "|" + cleanModelLabel;
              if (msgKey !== lastRenderKey) {
                lastRenderKey = msgKey;
                const msgs = (s.messages || []).slice();
                for (let oi = 0; oi < deviceOutbox.length; oi++) {
                  const qo = deviceOutbox[oi];
                  msgs.push({ id: qo.id || ("outbox-" + oi), role: "user", content: qo.prompt || "", attachments: qo.attachments || [], _localQueued: true });
                }
                const brandIconSrc = providerIconURL(activeBrandId);
                if (msgs.length === 0) {
                  chatEl.innerHTML = `<div style="text-align:center;color:var(--secondary);margin-top:26vh;font-size:13px;display:flex;flex-direction:column;align-items:center;gap:8px">
                    <div style="display:inline-flex;align-items:center;gap:8px;padding:6px 11px;border-radius:9px;background:var(--surface);border:1px solid var(--border)">
                      ${renderLangIcon("", wsLangKey, 16)}
                      <span style="color:var(--text);font-weight:600">${esc(s.workspace)}</span>
                      <span style="color:var(--muted)">·</span>
                      <img src="${brandIconSrc}" width="15" height="15" alt="" style="width:15px;height:15px;border-radius:3.5px;object-fit:contain">
                      <span style="font-size:12px">${esc(cleanModelLabel)}</span>
                    </div>
                    <span style="color:var(--muted);font-size:12px">Synchronized with ${esc(s.macName)}</span>
                  </div>`;
                } else {
                  chatEl.innerHTML = msgs.map((m, mIdx) => {
                    if (m.role === "user") {
                      const atts = (m.attachments && m.attachments.length)
                        ? `<div class="user-att-row">` + m.attachments.map(a => `<span class="user-att-pill">${CLIP_INLINE_SVG} ${esc(a.name)}</span>`).join("") + `</div>`
                        : "";
                      const qBadge = m._localQueued ? `<div style="font-size:10px;color:var(--secondary);margin-top:4px">Waiting for signal · queued on device</div>` : "";
                      return `<div class="turn-user">${atts}${esc(m.content)}${qBadge}</div>`;
                    }
                    const turnModel = m.modelLabel ? String(m.modelLabel) : cleanModelLabel;
                    const turnBrand = m.providerId ? providerIconURL(m.providerId) : brandIconSrc;
                    const brandHdr = `<div class="assistant-brand-hdr"><img src="${turnBrand}" width="14" height="14" alt=""><span>${esc(turnModel)}</span></div>`;
                    const tId = `thought-${m.id || mIdx}`;
                    const thoughtOpen = (m.thoughtStreaming || openDrawerIds.has(tId)) ? "open" : "";
                    const thoughtLabel = m.thoughtStreaming ? "Thinking…" : "Thought process";
                    const thoughtHTML = m.thought
                      ? `<details class="thought-block" data-did="${tId}" ${thoughtOpen} ontoggle="trackDrawer(this)">
                          <summary><span>${thoughtLabel}</span><span class="chev">›</span></summary>
                          <div class="thought-body">${esc(m.thought)}</div>
                        </details>`
                      : "";

                    const toolsHTML = (m.tools && m.tools.length)
                      ? `<div class="tool-list">` + m.tools.map((t, i) => renderToolItem(t, m.id || mIdx, i)).join("") + `</div>`
                      : "";

                    const bodyHTML = m.content ? parseMessageContent(m.content) : "";
                    const ttsHTML = (m.content && !isAgentLoading)
                      ? `<div class="turn-footer"><button class="tts-btn" data-raw="${encodeURIComponent(m.content.slice(0, 1800))}" onclick="speakAssistantTurn(this)">${SPEAKER_SVG}<span>Read</span></button></div>`
                      : "";
                    return `<div class="turn-assistant">${brandHdr}${thoughtHTML}${toolsHTML}${bodyHTML}${ttsHTML}</div>`;
                  }).join("");
                  if (autoScroll) chatEl.scrollTop = chatEl.scrollHeight;
                }
              }
            } catch (e) {
              document.getElementById("connDot").style.background = "#ef4444";
            }
          }

          async function sendPrompt(enqueueOnly) {
            const text = promptInput.value.trim();
            if (!text && stagedAttachments.length === 0) return;
            const attsToSend = stagedAttachments.map(a => ({ name: a.name, mimeType: a.mimeType, dataBase64: a.dataBase64 }));
            promptInput.value = "";
            promptInput.style.height = "auto";
            stagedAttachments = [];
            renderAttachmentStrip();
            hideAtPopup();
            updateComposerButtons();
            autoScroll = true;
            try {
              const res = await api("/api/send", { prompt: text, enqueue: !!enqueueOnly, attachments: attsToSend });
              if (!res || !res.ok) throw new Error("send rejected");
              pollState();
            } catch (_) {
              const q = loadDeviceOutbox();
              q.push({ id: "local-" + Date.now(), prompt: text, enqueue: !!enqueueOnly, attachments: attsToSend });
              saveDeviceOutbox(q);
              lastRenderKey = "";
              if (lastStateSnapshot) applyStatePayload(lastStateSnapshot);
            }
          }

          async function stopAgent() {
            await api("/api/stop", {});
            pollState();
          }

          async function switchWorkspace(path, sessionId) {
            closeWorkspaceModal();
            await api("/api/workspace/switch", { path: path || "", sessionId: sessionId || "" });
            lastRenderKey = "";
            pollState();
          }

          async function switchSession(id) {
            closeWorkspaceModal();
            await api("/api/session/switch", { sessionId: id });
            lastRenderKey = "";
            pollState();
          }

          async function newSession(projectPath) {
            closeWorkspaceModal();
            await api("/api/session/new", projectPath ? { projectPath } : {});
            lastRenderKey = "";
            pollState();
          }

          function openWorkspaceModal() {
            document.getElementById("workspaceModal").style.display = "flex";
            document.getElementById("workspaceSearch").value = "";
            renderWorkspaceList();
          }

          function closeWorkspaceModal() {
            document.getElementById("workspaceModal").style.display = "none";
          }

          function renderWorkspaceList() {
            const q = (document.getElementById("workspaceSearch").value || "").toLowerCase().trim();
            const listEl = document.getElementById("workspaceList");
            const chatSVG = `<svg width="12" height="12" viewBox="0 0 16 16" fill="none" style="flex-shrink:0;color:var(--secondary)"><path d="M2.5 3h11A1.5 1.5 0 0 1 15 4.5v6a1.5 1.5 0 0 1-1.5 1.5H6l-3.5 2.5V12A1.5 1.5 0 0 1 1 10.5v-6A1.5 1.5 0 0 1 2.5 3Z" stroke="currentColor" stroke-width="1.3" stroke-linejoin="round"/></svg>`;
            let html = "";
            for (let i = 0; i < availableWorkspaces.length; i++) {
              const w = availableWorkspaces[i];
              const chats = w.chats || [];
              const matchWs = !q || (w.name || "").toLowerCase().includes(q) || (w.path || "").toLowerCase().includes(q) || (w.langLabel || "").toLowerCase().includes(q);
              const matchingChats = matchWs ? chats : chats.filter(c => (c.name || "").toLowerCase().includes(q));
              if (!matchWs && matchingChats.length === 0) continue;

              const wsIconHTML = renderLangIcon("", w.lang || "code", 15);
              const langBadge = (w.langLabel && w.langLabel !== "Workspace" && w.langLabel !== "Code")
                ? `<span class="ws-group-count">${esc(w.langLabel)}</span>`
                : "";
              const activeBadge = w.active ? `<span class="model-badge" style="color:var(--green)">Active</span>` : "";
              const chatCountNum = w.chatCount || chats.length || 0;
              const countBadge = `<span class="ws-group-count">${chatCountNum} chat${chatCountNum === 1 ? "" : "s"}</span>`;
              const chatsRows = matchingChats.length > 0
                ? matchingChats.map(c => {
                    const check = c.active ? `<span style="color:var(--green);font-weight:700;flex-shrink:0">✓</span>` : "";
                    return `<div class="ws-chat-row ${c.active ? 'active' : ''}" data-widx="${i}" data-cid="${esc(c.id)}" onclick="selectWorkspaceChat(this)">
                      <span style="display:inline-flex;align-items:center;gap:7px;min-width:0;overflow:hidden">${chatSVG}<span style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap">${esc(c.name)}</span></span>
                      ${check}
                    </div>`;
                  }).join("")
                : `<div class="ws-chat-row" data-widx="${i}" onclick="createChatInWorkspace(this)" style="color:var(--muted);font-style:italic">
                    <span style="display:inline-flex;align-items:center;gap:7px">${chatSVG}<span>+ Start new chat in ${esc(w.name)}</span></span>
                  </div>`;

              html += `<div class="ws-group-card ${w.active ? 'active' : ''}">
                <div class="ws-group-header" data-widx="${i}" onclick="selectWorkspaceGroup(this)">
                  <div class="ws-group-left">
                    ${wsIconHTML}
                    <span class="ws-group-name">${esc(w.name)}</span>
                    ${langBadge}
                    ${activeBadge}
                  </div>
                  <div style="display:flex;align-items:center;gap:6px;flex-shrink:0">
                    ${countBadge}
                    <button class="tb-btn" style="padding:2px 7px;font-size:11px" data-widx="${i}" onclick="event.stopPropagation();createChatInWorkspace(this)">+ Chat</button>
                  </div>
                </div>
                <div class="ws-chat-list">${chatsRows}</div>
              </div>`;
            }
            listEl.innerHTML = html || `<div style="padding:14px;color:var(--secondary);font-size:12px">No matching workspaces or chats</div>`;
          }

          function selectWorkspaceGroup(el) {
            const idx = parseInt(el.getAttribute("data-widx"), 10);
            const w = availableWorkspaces[idx];
            if (w) switchWorkspace(w.path, "");
          }

          function selectWorkspaceChat(el) {
            const idx = parseInt(el.getAttribute("data-widx"), 10);
            const cid = el.getAttribute("data-cid") || "";
            const w = availableWorkspaces[idx];
            if (w) switchWorkspace(w.path, cid);
          }

          function createChatInWorkspace(el) {
            const idx = parseInt(el.getAttribute("data-widx"), 10);
            const w = availableWorkspaces[idx];
            if (w) newSession(w.path);
          }

          function togglePlanPrefix() {
            const modePill = document.getElementById("modePill");
            if (promptInput.value.startsWith("/plan ")) {
              promptInput.value = promptInput.value.slice(6);
              modePill.textContent = "Agent";
            } else {
              promptInput.value = "/plan " + promptInput.value;
              modePill.textContent = "Plan";
            }
            updateComposerButtons();
          }

          function cycleQuickPrefix() {
            if (!promptInput.value.startsWith("/")) {
              promptInput.value = "/plan " + promptInput.value;
            } else if (promptInput.value.startsWith("/plan ")) {
              promptInput.value = "/review " + promptInput.value.slice(6);
            } else {
              promptInput.value = promptInput.value.replace(/^\/\w+\s*/, "");
            }
            updateComposerButtons();
            promptInput.focus();
          }

          async function openModelModal() {
            document.getElementById("modelModal").style.display = "flex";
            document.getElementById("modelSearch").value = "";
            if (availableModels.length === 0) {
              document.getElementById("modelList").innerHTML = `<div style="padding:14px;color:var(--secondary);font-size:12px">Loading models…</div>`;
            } else {
              renderModelList();
            }
            try {
              const res = await api("/api/models");
              if (res && res.models) {
                availableModels = res.models;
                renderModelList();
              }
            } catch (e) {}
          }

          function closeModelModal() {
            document.getElementById("modelModal").style.display = "none";
          }

          function renderModelList() {
            const q = (document.getElementById("modelSearch").value || "").toLowerCase().trim();
            const listEl = document.getElementById("modelList");
            let currentGroup = "";
            let html = "";
            for (let i = 0; i < availableModels.length; i++) {
              const m = availableModels[i];
              if (q && !(m.name || "").toLowerCase().includes(q) && !(m.modelId || "").toLowerCase().includes(q) && !(m.group || "").toLowerCase().includes(q)) {
                continue;
              }
              if (m.group !== currentGroup) {
                currentGroup = m.group;
                html += `<div class="model-group-title">${esc(currentGroup)}</div>`;
              }
              const iconSrc = providerIconURL(m.iconId || m.provider || "microcode");
              const iconImg = `<img src="${iconSrc}" width="16" height="16" alt="" style="width:16px;height:16px;border-radius:4px;object-fit:contain;flex-shrink:0">`;
              const badge = m.badge ? `<span class="model-badge">${esc(m.badge)}</span>` : "";
              const check = m.active ? `<span style="color:var(--green);font-weight:700;font-size:12px;flex-shrink:0">✓</span>` : "";
              html += `<div class="model-option ${m.active ? 'active' : ''}" data-midx="${i}" onclick="selectModelByIndex(this)">
                <span style="display:inline-flex;align-items:center;gap:8px;min-width:0">${iconImg}<span style="overflow:hidden;text-overflow:ellipsis;white-space:nowrap">${esc(m.name)}</span></span>
                <span style="display:inline-flex;align-items:center;gap:6px;flex-shrink:0">${badge}${check}</span>
              </div>`;
            }
            listEl.innerHTML = html || `<div style="padding:14px;color:var(--secondary);font-size:12px">No matching models</div>`;
          }

          async function selectModelByIndex(el) {
            const idx = parseInt(el.getAttribute("data-midx"), 10);
            const m = availableModels[idx];
            if (!m) return;
            closeModelModal();
            await api("/api/model/select", { mode: m.mode, provider: m.provider, modelId: m.modelId });
            availableModels = [];
            pollState();
          }

          // ---- Build & Run on a device (Mac builds with xcodebuild/gradle and installs over USB/Wi-Fi) ----
          let runDevices = [];
          let runPollTimer = null;

          function openRunModal() {
            document.getElementById("runModal").style.display = "flex";
            document.getElementById("runDevices").innerHTML = `<div style="padding:14px;color:var(--secondary);font-size:12px">Looking for devices…</div>`;
            loadRunDevices();
            pollRunStatus();
          }

          function closeRunModal() {
            document.getElementById("runModal").style.display = "none";
            if (runPollTimer) { clearTimeout(runPollTimer); runPollTimer = null; }
          }

          async function loadRunDevices() {
            const listEl = document.getElementById("runDevices");
            try {
              const res = await api("/api/devices");
              runDevices = (res && res.devices) || [];
              if (runDevices.length === 0) {
                listEl.innerHTML = `<div style="padding:14px;color:var(--secondary);font-size:12px">No device found. Connect an iPhone or iPad (unlocked, Developer Mode on) or start a simulator on the Mac.</div>`;
                return;
              }
              listEl.innerHTML = runDevices.map((d, i) => {
                const badge = esc(d.kind || "") + (d.ready ? "" : " · not ready");
                return `<div class="model-option ${d.selected ? "active" : ""}" data-ridx="${i}" onclick="startRunByIndex(this)">
                  <span>${esc(d.name)}</span><span class="model-badge">${badge}</span></div>`;
              }).join("");
            } catch (e) {
              listEl.innerHTML = `<div style="padding:14px;color:var(--secondary);font-size:12px">Could not load devices.</div>`;
            }
          }

          async function startRunByIndex(el) {
            const d = runDevices[parseInt(el.getAttribute("data-ridx"), 10)];
            if (!d) return;
            if (!confirm("Build and run the current workspace on " + d.name + "?")) return;
            document.getElementById("runStatus").textContent = "Starting…";
            try {
              const res = await api("/api/run", { deviceId: d.id });
              document.getElementById("runStatus").textContent = res.message || (res.ok ? "Started." : "Could not start.");
              if (res.ok) { pollRunStatus(); }
            } catch (e) {
              document.getElementById("runStatus").textContent = "Could not reach the Mac.";
            }
          }

          async function pollRunStatus() {
            if (runPollTimer) { clearTimeout(runPollTimer); runPollTimer = null; }
            if (document.getElementById("runModal").style.display !== "flex") return;
            try {
              const s = await api("/api/run/status");
              const prefix = s.isWorking ? "Running · " : "";
              if (s.status) { document.getElementById("runStatus").textContent = prefix + s.status; }
              const logEl = document.getElementById("runLog");
              if (s.outputTail) { logEl.style.display = "block"; logEl.textContent = s.outputTail; logEl.scrollTop = logEl.scrollHeight; }
              if (s.isWorking) { runPollTimer = setTimeout(pollRunStatus, 1500); }
            } catch (e) {
              runPollTimer = setTimeout(pollRunStatus, 4000);
            }
          }

          // ---- Mobile Connect 2.0: Alerts, Camera/Files, @file Mention, Voice/TTS, Preview, Git & Terminal ----

          async function toggleBrowserAlerts() {
            if (!browserAlertsEnabled) {
              if ("Notification" in window && Notification.permission === "default") {
                try { await Notification.requestPermission(); } catch (_) {}
              }
              browserAlertsEnabled = true;
              localStorage.setItem("mc_alerts", "1");
              playSubtleChime();
            } else {
              browserAlertsEnabled = false;
              localStorage.setItem("mc_alerts", "0");
            }
            syncAlertBtnUI();
          }

          function playSubtleChime() {
            try {
              const Ctx = window.AudioContext || window.webkitAudioContext;
              if (!Ctx) return;
              const ctx = new Ctx();
              const osc = ctx.createOscillator();
              const gain = ctx.createGain();
              osc.type = "sine";
              osc.frequency.setValueAtTime(587.33, ctx.currentTime);
              osc.frequency.setValueAtTime(880, ctx.currentTime + 0.09);
              gain.gain.setValueAtTime(0.08, ctx.currentTime);
              gain.gain.exponentialRampToValueAtTime(0.001, ctx.currentTime + 0.28);
              osc.connect(gain);
              gain.connect(ctx.destination);
              osc.start();
              osc.stop(ctx.currentTime + 0.3);
            } catch (_) {}
          }

          function fireMobileAlert(title, body) {
            if (!browserAlertsEnabled) return;
            if (navigator.vibrate) { try { navigator.vibrate([110, 50, 110]); } catch (_) {} }
            playSubtleChime();
            if ("Notification" in window && Notification.permission === "granted") {
              if (navigator.serviceWorker && navigator.serviceWorker.ready) {
                navigator.serviceWorker.ready.then(reg => {
                  reg.showNotification(title, { body, icon: "/apple-touch-icon.png", badge: "/apple-touch-icon.png" });
                }).catch(() => { try { new Notification(title, { body }); } catch (_) {} });
              } else {
                try { new Notification(title, { body }); } catch (_) {}
              }
            }
          }

          async function handleFilesSelected(fileList) {
            if (!fileList || !fileList.length) return;
            for (const f of Array.from(fileList).slice(0, 6)) {
              if (stagedAttachments.length >= 8) break;
              try {
                if (f.type && f.type.startsWith("image/") && f.size > 450000) {
                  const compressed = await compressImageToDataURL(f, 1600, 0.84);
                  stagedAttachments.push({ name: f.name.replace(/\.[a-zA-Z0-9]+$/, ".jpg"), mimeType: "image/jpeg", dataBase64: compressed, previewURL: compressed });
                } else {
                  const dataURL = await readFileAsDataURL(f);
                  stagedAttachments.push({ name: f.name, mimeType: f.type || "application/octet-stream", dataBase64: dataURL, previewURL: (f.type && f.type.startsWith("image/")) ? dataURL : "" });
                }
              } catch (_) {}
            }
            renderAttachmentStrip();
            updateComposerButtons();
          }

          function readFileAsDataURL(file) {
            return new Promise((resolve, reject) => {
              const r = new FileReader();
              r.onload = () => resolve(String(r.result || ""));
              r.onerror = reject;
              r.readAsDataURL(file);
            });
          }

          function compressImageToDataURL(file, maxDim, quality) {
            return new Promise((resolve, reject) => {
              const r = new FileReader();
              r.onerror = reject;
              r.onload = () => {
                const img = new Image();
                img.onerror = () => resolve(String(r.result || ""));
                img.onload = () => {
                  let w = img.width, h = img.height;
                  if (w > maxDim || h > maxDim) {
                    if (w >= h) { h = Math.round(h * maxDim / w); w = maxDim; }
                    else { w = Math.round(w * maxDim / h); h = maxDim; }
                  }
                  const c = document.createElement("canvas");
                  c.width = w; c.height = h;
                  const ctx = c.getContext("2d");
                  ctx.drawImage(img, 0, 0, w, h);
                  resolve(c.toDataURL("image/jpeg", quality));
                };
                img.src = String(r.result || "");
              };
              r.readAsDataURL(file);
            });
          }

          function renderAttachmentStrip() {
            const strip = document.getElementById("attStrip");
            if (!stagedAttachments.length) {
              strip.style.display = "none";
              strip.innerHTML = "";
              return;
            }
            strip.style.display = "flex";
            strip.innerHTML = stagedAttachments.map((a, idx) => {
              const thumb = a.previewURL ? `<img src="${a.previewURL}" alt="">` : renderLangIcon(a.name, "", 14);
              return `<div class="att-chip">${thumb}<span class="att-chip-name">${esc(a.name)}</span><button class="att-chip-rm" onclick="removeAttachment(${idx})">×</button></div>`;
            }).join("");
          }

          function removeAttachment(idx) {
            stagedAttachments.splice(idx, 1);
            renderAttachmentStrip();
            updateComposerButtons();
          }

          // @file Workspace Autocomplete
          let atDebounce = null;
          function hideAtPopup() {
            document.getElementById("atPopup").style.display = "none";
          }

          function handleAtMentionInput() {
            const pos = promptInput.selectionStart || promptInput.value.length;
            const before = promptInput.value.slice(0, pos);
            const m = before.match(/(?:^|\s)@([^\s@]*)$/);
            if (!m) { hideAtPopup(); return; }
            const query = m[1] || "";
            if (atDebounce) clearTimeout(atDebounce);
            atDebounce = setTimeout(async () => {
              try {
                const res = await api("/api/files/search?q=" + encodeURIComponent(query));
                const files = (res && res.files) || [];
                const pop = document.getElementById("atPopup");
                if (!files.length) { hideAtPopup(); return; }
                pop.style.display = "flex";
                pop.innerHTML = files.slice(0, 12).map(f =>
                  `<div class="at-item" data-fpath="${esc(f.path)}" onclick="insertAtMention(this.getAttribute('data-fpath'))">
                    <span style="display:inline-flex;align-items:center;gap:6px;min-width:0">${renderLangIcon(f.name, f.ext, 14)}<span class="at-path">${esc(f.path)}</span></span>
                  </div>`
                ).join("");
              } catch (_) { hideAtPopup(); }
            }, 130);
          }

          function insertAtMention(relPath) {
            const pos = promptInput.selectionStart || promptInput.value.length;
            const before = promptInput.value.slice(0, pos);
            const after = promptInput.value.slice(pos);
            const replaced = before.replace(/(^|\s)@([^\s@]*)$/, `$1@${relPath} `);
            promptInput.value = replaced + after;
            hideAtPopup();
            promptInput.focus();
            updateComposerButtons();
          }

          // Voice-to-Agent (SpeechRecognition) & Read-Aloud TTS
          let speechRec = null;
          let isRecordingVoice = false;

          function toggleVoiceLang() {
            voiceLang = voiceLang.startsWith("th") ? "en-US" : "th-TH";
            localStorage.setItem("mc_voice_lang", voiceLang);
            document.getElementById("voiceLangPill").textContent = voiceLang.startsWith("th") ? "TH" : "EN";
          }

          function toggleVoiceInput() {
            const SR = window.SpeechRecognition || window.webkitSpeechRecognition;
            if (!SR) {
              alert("Speech recognition is not supported in this browser. Use iOS Safari or Chrome.");
              return;
            }
            const micBtn = document.getElementById("micBtn");
            if (isRecordingVoice && speechRec) {
              try { speechRec.stop(); } catch (_) {}
              isRecordingVoice = false;
              micBtn.classList.remove("recording");
              return;
            }
            speechRec = new SR();
            speechRec.lang = voiceLang;
            speechRec.interimResults = true;
            speechRec.continuous = false;
            const prefix = promptInput.value ? (promptInput.value.trimEnd() + " ") : "";
            isRecordingVoice = true;
            micBtn.classList.add("recording");
            speechRec.onresult = (ev) => {
              let transcript = "";
              for (let i = 0; i < ev.results.length; i++) {
                transcript += ev.results[i][0].transcript;
              }
              promptInput.value = prefix + transcript;
              promptInput.style.height = "auto";
              promptInput.style.height = Math.min(110, promptInput.scrollHeight) + "px";
              updateComposerButtons();
            };
            speechRec.onend = () => {
              isRecordingVoice = false;
              micBtn.classList.remove("recording");
            };
            speechRec.onerror = () => {
              isRecordingVoice = false;
              micBtn.classList.remove("recording");
            };
            try { speechRec.start(); } catch (_) { isRecordingVoice = false; micBtn.classList.remove("recording"); }
          }

          function speakAssistantTurn(btn) {
            if (!("speechSynthesis" in window)) return;
            const resetBtn = (b) => { b.classList.remove("speaking"); b.innerHTML = `${SPEAKER_SVG}<span>Read</span>`; };
            if (window.speechSynthesis.speaking) {
              window.speechSynthesis.cancel();
              document.querySelectorAll(".tts-btn.speaking").forEach(resetBtn);
              return;
            }
            const raw = decodeURIComponent(btn.getAttribute("data-raw") || "").replace(/```[\s\S]*?```/g, " [code block] ").replace(/[#*`_]/g, "");
            if (!raw.trim()) return;
            const u = new SpeechSynthesisUtterance(raw);
            u.lang = /[\u0E00-\u0E7F]/.test(raw) ? "th-TH" : "en-US";
            btn.classList.add("speaking");
            btn.innerHTML = `${STOP_SQ_SVG}<span>Stop</span>`;
            u.onend = () => resetBtn(btn);
            u.onerror = () => resetBtn(btn);
            window.speechSynthesis.speak(u);
          }

          // Live Preview Reverse Proxy, Auto-Port Detection & 1-Tap Run Preview
          let currentPreviewPort = 0;
          let currentPreviewIsLocal = false;
          let currentPublicTunnelURL = "";

          window.addEventListener("message", (ev) => {
            if (ev && ev.data && ev.data.type === "mc_run_preview") {
              startWorkspacePreview();
            }
          });

          async function openPreviewModal() {
            document.getElementById("previewModal").style.display = "flex";
            await refreshPreviewPorts(true);
          }

          function closePreviewModal() {
            document.getElementById("previewModal").style.display = "none";
          }

          async function startWorkspacePreview() {
            const btn = document.getElementById("runPreviewBtn");
            const txt = document.getElementById("runPreviewBtnText");
            if (txt) txt.textContent = "Starting…";
            if (btn) btn.style.opacity = "0.75";
            try {
              const res = await api("/api/preview/start", {});
              const startedPort = parseInt((res && res.recommendedPort) || 0, 10) || 0;
              if (startedPort > 0) {
                loadPreviewPort(startedPort);
              } else if (res && res.hasLocalStaticPreview) {
                loadLocalPreview(res.localPreviewPath || "/preview/local/");
              }
              await refreshPreviewPorts(!startedPort);
              setTimeout(() => { pollState(); refreshPreviewPorts(currentPreviewPort === 0); }, 1400);
              setTimeout(() => { pollState(); refreshPreviewPorts(currentPreviewPort === 0); }, 3200);
            } catch (_) {}
            if (txt) txt.textContent = "Run Preview";
            if (btn) btn.style.opacity = "1";
          }

          async function refreshPreviewPorts(loadDefault) {
            try {
              const res = await api("/api/preview/ports");
              const ports = (res && res.ports) || [];
              const recPort = parseInt((res && res.recommendedPort) || 0, 10) || 0;
              const hasLocal = !!(res && res.hasLocalStaticPreview);
              const localPath = (res && res.localPreviewPath) || "/preview/local/";

              // Evict dead currentPreviewPort if it is no longer among live ports (unless user typed custom port manually)
              const liveSet = new Set(ports.map(p => p.port));
              if (loadDefault) {
                if (recPort > 0) {
                  currentPreviewPort = recPort;
                  currentPreviewIsLocal = false;
                } else if (activePreviewPort > 0 && liveSet.has(activePreviewPort)) {
                  currentPreviewPort = activePreviewPort;
                  currentPreviewIsLocal = false;
                } else if (ports.length > 0) {
                  currentPreviewPort = ports[0].port;
                  currentPreviewIsLocal = false;
                } else {
                  currentPreviewPort = 0;
                  currentPreviewIsLocal = hasLocal;
                }
              }

              document.getElementById("customPreviewPort").value = currentPreviewPort > 0 ? currentPreviewPort : "";

              // Render live detected port pills
              const listEl = document.getElementById("detectedPortsList");
              if (listEl) {
                let pillsHTML = ports.map(p => {
                  const isAct = (!currentPreviewIsLocal && p.port === currentPreviewPort);
                  const procLabel = p.name ? ` · ${esc(p.name)}` : "";
                  const dot = p.isWorkspace
                    ? `<span style="width:6px;height:6px;border-radius:50%;background:var(--green);flex-shrink:0"></span>`
                    : `<span style="width:5px;height:5px;border-radius:50%;background:var(--secondary);flex-shrink:0"></span>`;
                  return `<button class="port-pill ${isAct ? 'active' : ''}" onclick="loadPreviewPort(${p.port});refreshPreviewPorts(false)">${dot}<span>:${p.port}${procLabel}</span></button>`;
                }).join("");
                if (hasLocal) {
                  pillsHTML += `<button class="port-pill ${currentPreviewIsLocal ? 'active' : ''}" onclick="loadLocalPreview('${esc(localPath)}');refreshPreviewPorts(false)"><span>Local</span></button>`;
                }
                if (!pillsHTML) {
                  pillsHTML = `<span style="font-size:11px;color:var(--muted);font-family:var(--mono)">No active port detected</span>`;
                }
                listEl.innerHTML = pillsHTML;
              }

              const matched = ports.find(p => p.port === currentPreviewPort);
              currentPublicTunnelURL = (matched && matched.publicTunnelURL) || "";
              const banner = document.getElementById("publicTunnelBanner");
              const tBtn = document.getElementById("publicPortTunnelBtn");
              if (tBtn) {
                tBtn.style.display = currentPreviewPort > 0 ? "inline-flex" : "none";
              }
              if (currentPublicTunnelURL) {
                banner.style.display = "flex";
                banner.innerHTML = `<a href="${esc(currentPublicTunnelURL)}" target="_blank" style="color:#86efac;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">${esc(currentPublicTunnelURL)}</a>
                  <button class="tb-btn" onclick="navigator.clipboard&&navigator.clipboard.writeText('${esc(currentPublicTunnelURL)}')">Copy</button>`;
                if (tBtn) tBtn.textContent = "Stop Public Link";
              } else {
                banner.style.display = "none";
                if (tBtn) tBtn.textContent = "Public HTTPS";
              }

              if (loadDefault) {
                if (currentPreviewPort > 0) {
                  loadPreviewPort(currentPreviewPort);
                } else {
                  loadLocalPreview(localPath);
                }
              }
            } catch (_) {}
          }

          function loadPreviewPort(port) {
            currentPreviewPort = port;
            currentPreviewIsLocal = false;
            document.getElementById("customPreviewPort").value = port || "";
            const subPath = (activePreviewPort === port && activePreviewPath && activePreviewPath.startsWith(`/preview/${port}/`))
              ? activePreviewPath
              : `/preview/${port}/`;
            const sep = subPath.includes("?") ? "&" : "?";
            const proxyUrl = `${subPath}${sep}token=${encodeURIComponent(TOKEN)}`;
            document.getElementById("previewTitle").textContent = `Live Preview · :${port}`;
            document.getElementById("previewExternalLink").href = proxyUrl;
            document.getElementById("previewFrame").src = proxyUrl;
          }

          function loadLocalPreview(localPath) {
            currentPreviewPort = 0;
            currentPreviewIsLocal = true;
            document.getElementById("customPreviewPort").value = "";
            const base = (localPath && localPath.startsWith("/preview/")) ? localPath : "/preview/local/";
            const sep = base.includes("?") ? "&" : "?";
            const proxyUrl = `${base}${sep}token=${encodeURIComponent(TOKEN)}`;
            document.getElementById("previewTitle").textContent = "Live Preview · Workspace";
            document.getElementById("previewExternalLink").href = proxyUrl;
            document.getElementById("previewFrame").src = proxyUrl;
          }

          function openCustomPreviewPort() {
            const p = parseInt(document.getElementById("customPreviewPort").value, 10);
            if (p >= 1 && p <= 65535) {
              loadPreviewPort(p);
              refreshPreviewPorts(false);
            }
          }

          function reloadPreviewFrame() {
            const f = document.getElementById("previewFrame");
            if (f && f.src && f.src !== "about:blank") {
              const clean = f.src.replace(/([?&])_r=\d+/, "");
              const sep = clean.includes("?") ? "&" : "?";
              f.src = clean + sep + "_r=" + Date.now();
            }
          }

          async function togglePublicPortTunnel() {
            const p = currentPreviewPort || parseInt(document.getElementById("customPreviewPort").value, 10);
            if (!p || p < 1 || p > 65535) return;
            const tBtn = document.getElementById("publicPortTunnelBtn");
            tBtn.textContent = currentPublicTunnelURL ? "Stopping…" : "Starting HTTPS Tunnel…";
            try {
              await api("/api/preview/tunnel", { port: p, action: currentPublicTunnelURL ? "stop" : "start" });
              setTimeout(() => refreshPreviewPorts(false), 900);
              setTimeout(() => refreshPreviewPorts(false), 2600);
            } catch (_) {}
          }

          // Mobile Git Suite
          async function openGitModal() {
            document.getElementById("gitModal").style.display = "flex";
            await refreshGitStatus();
          }

          function closeGitModal() {
            document.getElementById("gitModal").style.display = "none";
          }

          async function refreshGitStatus() {
            const listEl = document.getElementById("gitFilesList");
            listEl.innerHTML = `<div style="padding:12px;color:var(--secondary);font-size:12px">Loading git status…</div>`;
            try {
              const res = await api("/api/git/status");
              if (!res || !res.ok) {
                listEl.innerHTML = `<div style="padding:12px;color:var(--secondary);font-size:12px">${esc((res && res.error) || "Not a git repository.")}</div>`;
                return;
              }
              const syncInfo = (res.ahead || res.behind) ? ` · ↑${res.ahead || 0} ↓${res.behind || 0}` : "";
              document.getElementById("gitHeaderTitle").textContent = `Git · ${res.branch}${syncInfo}`;
              const files = res.files || [];
              const gitSubEl = document.getElementById("toolsGitSub");
              if (gitSubEl) gitSubEl.textContent = files.length ? `${files.length} changed · ${res.branch}` : `${res.branch} · clean`;
              if (!files.length) {
                listEl.innerHTML = `<div style="padding:16px;text-align:center;color:var(--secondary);font-size:12.5px">Working tree clean ✓</div>`;
                return;
              }
              listEl.innerHTML = files.map((f, idx) => {
                const stAct = f.staged ? "unstage" : "stage";
                const stLabel = f.staged ? "Unstage" : "Stage";
                return `<div>
                  <div class="git-file-row">
                    <div style="display:flex;align-items:center;gap:7px;min-width:0;flex:1;cursor:pointer" data-gpath="${esc(f.path)}" data-gstaged="${f.staged ? '1' : '0'}" data-gidx="${idx}" onclick="toggleGitFileDiff(this)">
                      <span class="git-status-badge ${esc(f.status)}">${esc(f.status)}</span>
                      ${renderLangIcon(f.path, "", 14)}
                      <span style="font-family:var(--mono);font-size:11.5px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">${esc(f.path)}</span>
                    </div>
                    <div style="display:flex;gap:4px;flex-shrink:0">
                      <button class="tb-btn" style="padding:3px 7px;font-size:10.5px" data-gpath="${esc(f.path)}" onclick="runGitFileAction('${stAct}', this.getAttribute('data-gpath'))">${stLabel}</button>
                      <button class="tb-btn" style="padding:3px 7px;font-size:10.5px;color:#fca5a5" data-gpath="${esc(f.path)}" onclick="confirmGitRevert(this.getAttribute('data-gpath'))">Revert</button>
                    </div>
                  </div>
                  <div id="gitDiffBox-${idx}" style="display:none;margin-bottom:8px"></div>
                </div>`;
              }).join("");
            } catch (_) {
              listEl.innerHTML = `<div style="padding:12px;color:var(--secondary);font-size:12px">Failed to load git status.</div>`;
            }
          }

          async function toggleGitFileDiff(el) {
            const idx = el.getAttribute("data-gidx");
            const box = document.getElementById("gitDiffBox-" + idx);
            if (!box) return;
            if (box.style.display === "block") { box.style.display = "none"; return; }
            box.style.display = "block";
            box.innerHTML = `<div style="padding:8px;font-size:11px;color:var(--secondary)">Loading diff…</div>`;
            const path = el.getAttribute("data-gpath") || "";
            const staged = el.getAttribute("data-gstaged") || "0";
            try {
              const res = await api(`/api/git/diff?path=${encodeURIComponent(path)}&staged=${staged}`);
              box.innerHTML = (res && res.diff) ? renderCodeCard("diff", res.diff, path) : `<div style="padding:8px;font-size:11px;color:var(--secondary)">No text diff available.</div>`;
            } catch (_) {
              box.innerHTML = `<div style="padding:8px;font-size:11px;color:var(--red)">Could not load diff.</div>`;
            }
          }

          async function runGitFileAction(action, path) {
            await api("/api/git/action", { action, path });
            await refreshGitStatus();
          }

          async function confirmGitRevert(path) {
            if (!confirm(`Discard all local changes in ${path}?`)) return;
            await runGitFileAction("revert", path);
          }

          async function generateAICommitMsg() {
            const btn = document.getElementById("aiCommitBtn");
            btn.textContent = "Generating…";
            try {
              const res = await api("/api/git/action", { action: "ai-message" });
              if (res && res.ok && res.message) {
                document.getElementById("gitCommitInput").value = res.message;
              } else if (res && res.error) {
                showGitBanner(res.error, true);
              }
            } catch (_) {}
            btn.textContent = "Generate";
          }

          function showGitBanner(msg, isErr) {
            const b = document.getElementById("gitStatusBanner");
            b.style.display = "block";
            b.style.color = isErr ? "#fca5a5" : "#86efac";
            b.textContent = msg;
          }

          async function runGitAction(action) {
            const msg = document.getElementById("gitCommitInput").value.trim();
            if (action === "commit" && !msg) { showGitBanner("Enter or generate a commit message first.", true); return; }
            showGitBanner(`Running git ${action}…`, false);
            try {
              const res = await api("/api/git/action", { action, message: msg });
              showGitBanner((res && (res.message || res.error)) || (res && res.ok ? "Done" : "Failed"), !(res && res.ok));
              if (action === "commit" && res && res.ok) document.getElementById("gitCommitInput").value = "";
              await refreshGitStatus();
            } catch (_) {
              showGitBanner("Network error running git command.", true);
            }
          }

          // Quick Terminal & Auto-Detected Scripts
          async function openTermModal() {
            document.getElementById("termModal").style.display = "flex";
            try {
              const res = await api("/api/terminal/scripts");
              const scripts = (res && res.scripts) || [];
              document.getElementById("termScriptsBar").innerHTML = scripts.map(s =>
                `<button class="tb-btn" data-cmd="${esc(s.cmd)}" onclick="runQuickScript(this.getAttribute('data-cmd'))">▶ ${esc(s.label)}</button>`
              ).join("");
            } catch (_) {}
          }

          function closeTermModal() {
            document.getElementById("termModal").style.display = "none";
          }

          function runQuickScript(cmd) {
            document.getElementById("termCmdInput").value = cmd;
            execTermCommand();
          }

          async function execTermCommand() {
            const inp = document.getElementById("termCmdInput");
            const out = document.getElementById("termOutputBox");
            const btn = document.getElementById("termRunBtn");
            const cmd = inp.value.trim();
            if (!cmd) return;
            btn.textContent = "Running…";
            out.textContent = `$ ${cmd}\nRunning in workspace…`;
            try {
              const res = await api("/api/terminal/exec", { command: cmd });
              const hdr = `$ ${cmd}  [exit ${res.exitCode ?? "?"}, ${res.durationMs ?? 0}ms]\n\n`;
              out.textContent = hdr + (res.output || res.error || "");
              pollState();
              setTimeout(pollState, 1200);
            } catch (_) {
              out.textContent = `$ ${cmd}\nError reaching Mac Companion.`;
            }
            btn.textContent = "Run";
          }

          document.getElementById("termCmdInput").addEventListener("keydown", (e) => {
            if (e.key === "Enter") { e.preventDefault(); execTermCommand(); }
          });

          // Workspace File Explorer & Viewer
          let filesSearchTimer = null;
          function openFilesModal() {
            document.getElementById("filesModal").style.display = "flex";
            showFilesListMode();
          }

          function closeFilesModal() {
            document.getElementById("filesModal").style.display = "none";
          }

          function showFilesListMode() {
            document.getElementById("filesBackBtn").style.display = "none";
            document.getElementById("filesSearchInput").style.display = "block";
            document.getElementById("filesModalTitle").textContent = "Workspace Files";
            loadWorkspaceFilesList(document.getElementById("filesSearchInput").value || "");
          }

          function searchFilesDebounced() {
            if (filesSearchTimer) clearTimeout(filesSearchTimer);
            filesSearchTimer = setTimeout(() => {
              loadWorkspaceFilesList(document.getElementById("filesSearchInput").value || "");
            }, 140);
          }

          async function loadWorkspaceFilesList(q) {
            const body = document.getElementById("filesModalBody");
            try {
              const res = await api("/api/files/search?q=" + encodeURIComponent(q));
              const files = (res && res.files) || [];
              if (!files.length) {
                body.innerHTML = `<div style="padding:14px;color:var(--secondary);font-size:12px">No matching files in workspace.</div>`;
                return;
              }
              body.innerHTML = files.map(f =>
                `<div class="model-option" style="gap:8px">
                  <div style="display:flex;align-items:center;gap:7px;min-width:0;flex:1" data-fpath="${esc(f.path)}" onclick="openWorkspaceFileViewer(this.getAttribute('data-fpath'))">
                    ${renderLangIcon(f.name, f.ext, 15)}
                    <span style="font-family:var(--mono);font-size:11.5px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">${esc(f.path)}</span>
                  </div>
                  <button class="tb-btn" style="padding:2px 7px;font-size:10.5px" data-fpath="${esc(f.path)}" onclick="mentionFileFromBrowser(this.getAttribute('data-fpath'))">@ Mention</button>
                </div>`
              ).join("");
            } catch (_) {}
          }

          function mentionFileFromBrowser(relPath) {
            closeFilesModal();
            promptInput.value = (promptInput.value ? promptInput.value.trimEnd() + " " : "") + "@" + relPath + " ";
            promptInput.focus();
            updateComposerButtons();
          }

          async function openWorkspaceFileViewer(relPath) {
            const body = document.getElementById("filesModalBody");
            document.getElementById("filesBackBtn").style.display = "inline-flex";
            document.getElementById("filesSearchInput").style.display = "none";
            document.getElementById("filesModalTitle").textContent = relPath;
            body.innerHTML = `<div style="padding:12px;color:var(--secondary);font-size:12px">Reading file…</div>`;
            try {
              const res = await api("/api/files/read?path=" + encodeURIComponent(relPath));
              if (!res || !res.ok) {
                body.innerHTML = `<div style="padding:12px;color:var(--red);font-size:12px">${esc((res && res.error) || "Cannot read file.")}</div>`;
                return;
              }
              const ext = (relPath.split(".").pop() || "txt").toLowerCase();
              body.innerHTML = `<div style="margin-bottom:8px;display:flex;justify-content:flex-end">
                  <button class="tb-btn" data-fpath="${esc(relPath)}" onclick="mentionFileFromBrowser(this.getAttribute('data-fpath'))">@ Mention in Chat</button>
                </div>` + renderCodeCard(ext, res.content || "", relPath);
            } catch (_) {
              body.innerHTML = `<div style="padding:12px;color:var(--red);font-size:12px">Failed to load file.</div>`;
            }
          }

          promptInput.addEventListener("keydown", (e) => {
            if (e.key === "Enter" && !e.shiftKey) {
              e.preventDefault();
              sendPrompt(false);
            }
          });

          document.addEventListener("visibilitychange", () => {
            if (!document.hidden) {
              if (!sseConnected) connectSSEStream();
              pollState();
              flushDeviceOutbox();
            }
          });
          window.addEventListener("online", () => {
            flushDeviceOutbox();
            if (!sseConnected) connectSSEStream();
            pollState();
          });
          try {
            const cachedRaw = localStorage.getItem(STATE_CACHE_KEY);
            if (cachedRaw) {
              const cachedObj = JSON.parse(cachedRaw);
              if (cachedObj) applyStatePayload(cachedObj);
            }
          } catch (_) {}

          connectSSEStream();
          pollLoop();

          // Seamless MicroCode Android App Handoff (only shown on external Android browsers, never inside MicroCode-Android WebView)
          (function setupAndroidAppHandoff() {
            const ua = navigator.userAgent || "";
            if (!/Android/i.test(ua) || /MicroCode-Android/i.test(ua)) return;
            const base = location.origin + location.pathname.replace(/\/$/, "");
            const q = "url=" + encodeURIComponent(base) + (TOKEN ? "&token=" + encodeURIComponent(TOKEN) : "");
            const fallback = encodeURIComponent(location.href);
            const intentHref = "intent://mobile-connect?" + q + "#Intent;scheme=microcode;package=com.dotmini.microcode;S.browser_fallback_url=" + fallback + ";end";
            const bar = document.createElement("div");
            bar.style.cssText = "position:fixed;bottom:78px;right:12px;z-index:9999;display:flex;align-items:center;gap:6px;background:#141418;border:1px solid rgba(59,130,246,0.55);border-radius:999px;padding:6px 10px 6px 12px;box-shadow:0 8px 24px rgba(0,0,0,0.45);font-family:-apple-system,sans-serif;";
            bar.innerHTML = '<a href="' + intentHref + '" style="color:#fff;text-decoration:none;font-size:12px;font-weight:600;display:flex;align-items:center;gap:6px;">Open in MicroCode App ↗</a><button type="button" style="background:none;border:none;color:#9898a0;font-size:14px;cursor:pointer;padding:0 2px;" aria-label="Dismiss">×</button>';
            bar.querySelector("button").onclick = () => bar.remove();
            document.body.appendChild(bar);
          })();
        </script>
        </body>
        </html>
        """#
    }
}
