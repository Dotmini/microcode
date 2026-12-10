//
//  DeviceRuntimeService.swift
//  MicroCode
//
//  Real local device runtimes. This service launches Apple's Simulator and
//  Google's Android Emulator as their own native windows; it intentionally
//  does not draw a fake device canvas inside the IDE.
//

import Foundation
import Darwin
import Combine
import AppKit
import ImageIO

enum DeviceRuntimePlatform: String, CaseIterable, Identifiable {
    case ios = "iOS / iPadOS"
    case android = "Android"
    case macOS = "macOS"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .ios: return "iphone"
        case .android: return "apps.iphone"
        case .macOS: return "desktopcomputer"
        }
    }
}

/// Keeps the deployment transport explicit. iOS simulators use `simctl`, while
/// paired phones and iPads use Xcode's CoreDevice (`devicectl`) APIs.
enum RuntimeDeviceKind: String, Hashable {
    case simulator
    case physical
    case generic
}

/// `simctl` reports every Apple simulator through the same inventory.  Keep
/// the family explicit so the UI does not present an Apple Watch or Apple TV
/// as an iPhone, and so run compatibility can be explained before a command
/// is launched.
enum AppleSimulatorFamily: String, CaseIterable, Hashable, Identifiable {
    case iPhone
    case iPad
    case watch
    case tv
    case vision
    case other

    var id: String { rawValue }

    init(name: String, runtime: String) {
        let value = "\(name) \(runtime)".lowercased()
        if value.contains("watch") || value.contains("watchos") { self = .watch }
        else if value.contains("apple tv") || value.contains("tvos") { self = .tv }
        else if value.contains("ipad") || value.contains("ipados") { self = .iPad }
        else if value.contains("vision") || value.contains("xros") { self = .vision }
        else if value.contains("iphone") || value.contains("ios") { self = .iPhone }
        else { self = .other }
    }

    var previewTitle: String {
        switch self {
        case .iPhone: return "iPhone Simulator"
        case .iPad: return "iPad Simulator"
        case .watch: return "Apple Watch Simulator"
        case .tv: return "Apple TV Simulator"
        case .vision: return "Apple Vision Simulator"
        case .other: return "Apple Simulator"
        }
    }

    var menuTitle: String {
        switch self {
        case .iPhone: return "iPhone Simulator"
        case .iPad: return "iPad Simulator"
        case .watch: return "Apple Watch Simulator"
        case .tv: return "Apple TV Simulator"
        case .vision: return "Apple Vision Simulator"
        case .other: return "Other Apple Simulator"
        }
    }

    var symbolName: String {
        switch self {
        case .iPhone: return "iphone"
        case .iPad: return "ipad"
        case .watch: return "applewatch"
        case .tv: return "appletv"
        case .vision: return "visionpro"
        case .other: return "rectangle.on.rectangle"
        }
    }

    var isMobile: Bool { self == .iPhone || self == .iPad }
    static let previewOrder: [AppleSimulatorFamily] = [.iPhone, .iPad, .watch, .tv, .vision, .other]
}

enum GUIProjectRuntime: String, Equatable {
    case xcode = "Apple app"
    case android = "Android app"
    case flutter = "Flutter"
    case reactNative = "React Native"
    case expo = "Expo"
    case unknown = "Unsupported"

    var supportedPlatforms: [DeviceRuntimePlatform] {
        switch self {
        case .xcode: return [.ios, .macOS]
        case .android: return [.android]
        case .flutter, .reactNative, .expo: return [.ios, .android]
        case .unknown: return []
        }
    }
}

struct RuntimeDevice: Identifiable, Hashable {
    let id: String
    let name: String
    let platform: DeviceRuntimePlatform
    let state: String
    let runtime: String
    let isReadyForLaunch: Bool
    let preflightMessage: String?
    let kind: RuntimeDeviceKind
    let deviceTypeIdentifier: String?

    init(
        id: String,
        name: String,
        platform: DeviceRuntimePlatform,
        state: String,
        runtime: String,
        isReadyForLaunch: Bool = true,
        preflightMessage: String? = nil,
        kind: RuntimeDeviceKind = .generic,
        deviceTypeIdentifier: String? = nil
    ) {
        self.id = id
        self.name = name
        self.platform = platform
        self.state = state
        self.runtime = runtime
        self.isReadyForLaunch = isReadyForLaunch
        self.preflightMessage = preflightMessage
        self.kind = kind
        self.deviceTypeIdentifier = deviceTypeIdentifier
    }

    var isAppleSimulator: Bool { platform == .ios && kind == .simulator }
    var isPhysicalAppleDevice: Bool { platform == .ios && kind == .physical }
    var isIPhoneDuoFamily: Bool {
        guard isAppleSimulator else { return false }
        if name.localizedCaseInsensitiveContains("iPhone Duo") { return true }
        if let dt = deviceTypeIdentifier, dt.localizedCaseInsensitiveContains("iPhone-Duo") { return true }
        return false
    }
    var isIPhoneDuoUnfoldedVariant: Bool {
        guard isIPhoneDuoFamily else { return false }
        if name.localizedCaseInsensitiveContains("Unfolded") { return true }
        if let dt = deviceTypeIdentifier, dt.localizedCaseInsensitiveContains("Unfolded") { return true }
        return false
    }
    var isIPhoneDuoFoldedVariant: Bool {
        guard isIPhoneDuoFamily, !isIPhoneDuoUnfoldedVariant else { return false }
        if name.localizedCaseInsensitiveContains("Folded") { return true }
        if let dt = deviceTypeIdentifier, dt.localizedCaseInsensitiveContains("Folded") { return true }
        return false
    }
    var isIPhoneDuoDualDisplay: Bool {
        isIPhoneDuoFamily && !isIPhoneDuoUnfoldedVariant && !isIPhoneDuoFoldedVariant
    }
    var appleSimulatorFamily: AppleSimulatorFamily? {
        guard isAppleSimulator else { return nil }
        return AppleSimulatorFamily(name: name, runtime: runtime)
    }
    var previewTitle: String {
        if isIPhoneDuoFamily { return "iPhone Duo" }
        return appleSimulatorFamily?.previewTitle ?? "Apple Simulator"
    }
    var displaySymbolName: String { appleSimulatorFamily?.symbolName ?? platform.icon }
    var isBooted: Bool {
        isPhysicalAppleDevice || state.caseInsensitiveCompare("booted") == .orderedSame || state.caseInsensitiveCompare("device") == .orderedSame
    }
    var detail: String { runtime.isEmpty ? state : "\(state) · \(runtime)" }
}

/// Represents a hardware SimDeviceType profile dynamically detected on the user's Mac
/// via `simctl list devicetypes -j` paired with an installed `SimRuntime`.
struct DetectedAppleSimulatorModel: Identifiable, Hashable {
    let id: String
    let name: String
    let productFamily: String
    let bundlePath: String
    let modelIdentifier: String?
    let runtimeIdentifier: String
    let runtimeName: String
    let restrictedAliases: [String]
    let isNativelySupportedByRuntime: Bool

    var family: AppleSimulatorFamily {
        let pf = productFamily.lowercased()
        if pf.contains("watch") { return .watch }
        if pf.contains("tv") { return .tv }
        if pf.contains("ipad") { return .iPad }
        if pf.contains("vision") { return .vision }
        if pf.contains("iphone") { return .iPhone }
        return AppleSimulatorFamily(name: name, runtime: runtimeName)
    }

    var isIPhoneDuo: Bool {
        name.localizedCaseInsensitiveContains("iPhone Duo") || id.localizedCaseInsensitiveContains("iPhone-Duo")
    }
}

struct GUIProjectDescriptor: Equatable {
    let runtime: GUIProjectRuntime
    let root: URL
    let displayName: String
    let xcodeContainer: URL?
    let preferredScheme: String?

    static func detect(at root: URL) -> GUIProjectDescriptor {
        let fm = FileManager.default
        let names = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        let lowerNames = Set(names.map { $0.lowercased() })
        let packageURL = root.appendingPathComponent("package.json")
        let package = (try? Data(contentsOf: packageURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let dependencies = (package?["dependencies"] as? [String: Any] ?? [:])
            .merging(package?["devDependencies"] as? [String: Any] ?? [:]) { current, _ in current }

        if let xcodeName = names.first(where: { $0.hasSuffix(".xcworkspace") || $0.hasSuffix(".xcodeproj") }) {
            return GUIProjectDescriptor(runtime: .xcode, root: root, displayName: xcodeName, xcodeContainer: root.appendingPathComponent(xcodeName), preferredScheme: nil)
        }
        if lowerNames.contains("pubspec.yaml") && (lowerNames.contains("ios") || lowerNames.contains("android")) {
            return GUIProjectDescriptor(runtime: .flutter, root: root, displayName: "Flutter", xcodeContainer: nil, preferredScheme: nil)
        }
        if dependencies["expo"] != nil {
            return GUIProjectDescriptor(runtime: .expo, root: root, displayName: "Expo", xcodeContainer: nil, preferredScheme: nil)
        }
        if dependencies["react-native"] != nil {
            return GUIProjectDescriptor(runtime: .reactNative, root: root, displayName: "React Native", xcodeContainer: nil, preferredScheme: nil)
        }
        if lowerNames.contains("settings.gradle") || lowerNames.contains("settings.gradle.kts") || lowerNames.contains("build.gradle") || lowerNames.contains("build.gradle.kts") {
            return GUIProjectDescriptor(runtime: .android, root: root, displayName: "Android", xcodeContainer: nil, preferredScheme: nil)
        }
        return GUIProjectDescriptor(runtime: .unknown, root: root, displayName: "No GUI runtime detected", xcodeContainer: nil, preferredScheme: nil)
    }
}

@MainActor
final class DeviceRuntimeService: ObservableObject {
    static let shared = DeviceRuntimeService()

    @Published private(set) var project: GUIProjectDescriptor?
    @Published private(set) var devices: [RuntimeDevice] = []
    @Published private(set) var statusMessage = "Open a GUI app project to use real devices."
    @Published private(set) var output = ""
    @Published private(set) var isWorking = false
    @Published var selectedDeviceID: String? {
        didSet {
            if !assigningSelectionAutomatically { selectionWasExplicit = true }
            if let dev = devices.first(where: { $0.id == selectedDeviceID }), dev.platform == .android {
                updateActiveAndroidSkin(for: dev)
            }
        }
    }
    /// True when `selectedDeviceID` was last assigned by `refresh` (a default
    /// pick) rather than by the user or an explicit request.
    private var assigningSelectionAutomatically = false
    private var selectionWasExplicit = false
    /// Guards against two phone-remote runs being started by quick repeated taps.
    private var companionRunInFlight = false
    /// Friendly diagnosis of the last failed device build, kept so the generic
    /// error handler does not overwrite it in `statusMessage`.
    private var lastFriendlyFailure: String?
    private static let xcodeAllowProvisioningUpdatesKey = "microcode.xcode.allowProvisioningUpdates"
    private static let xcodeDevelopmentTeamKey = "microcode.xcode.developmentTeam"
    @Published private(set) var buildSchemes: [String] = []
    @Published var selectedScheme: String?
    /// A downsampled real screen capture from an Android device/AVD. The
    /// source pixel size remains separate so display scaling never alters ADB
    /// pointer coordinates.
    @Published var embeddedAndroidImage: NSImage?
    /// The official Android SDK skin asset for the currently attached AVD.
    /// This is deliberately loaded from the AVD's configured skin rather than
    /// approximated with a SwiftUI bezel.
    @Published var embeddedAndroidFrame: NSImage?
    /// The official front camera punch-hole cutout mask for the attached AVD.
    @Published var embeddedAndroidMask: NSImage?
    @Published var embeddedAndroidPixelSize: CGSize = .zero
    @Published var embeddedAndroidSerial: String?
    @Published var isEmbeddedAndroidActive = false
    @Published var embeddedAndroidStatus = ""
    @Published var selectedAndroidSkin: AndroidDeviceSkin = .pixelPro {
        didSet {
            updateActiveAndroidSkin()
        }
    }
    @Published var activeAndroidSkinGeometry: AndroidSkinGeometry = .pixelProDefault

    func updateActiveAndroidSkin(for explicitDevice: RuntimeDevice? = nil, forceLoadBitmaps: Bool = false) {
        let shouldMaterializeBitmaps = forceLoadBitmaps || (showingEmbeddedDeviceDock && embeddedDockMode == .android)
        let target = explicitDevice ?? selectedAndroidDevice
        if let target {
            let avdLookup = target.id.hasPrefix("avd:") ? String(target.id.dropFirst(4)) : target.name
            let resolved = resolveOfficialAndroidSkin(forAVDNamed: avdLookup, loadBitmaps: shouldMaterializeBitmaps)
            activeAndroidSkinGeometry = resolved.geometry
            if shouldMaterializeBitmaps {
                embeddedAndroidFrame = resolved.frame ?? DeviceFrameAssets.loadAndroidPixelProBezel()
                embeddedAndroidMask = resolved.mask ?? DeviceFrameAssets.loadAndroidPixelProMask()
            }
        } else {
            activeAndroidSkinGeometry = .pixelProDefault
            if shouldMaterializeBitmaps {
                embeddedAndroidFrame = DeviceFrameAssets.loadAndroidPixelProBezel()
                embeddedAndroidMask = DeviceFrameAssets.loadAndroidPixelProMask()
            }
        }
    }

    func ensureAndroidSkinLoadedIfNeeded() {
        if embeddedAndroidFrame == nil {
            updateActiveAndroidSkin(forceLoadBitmaps: true)
        }
    }

    func releaseAndroidSkinBitmapsIfHidden() {
        guard !showingEmbeddedDeviceDock || embeddedDockMode != .android else { return }
        embeddedAndroidFrame = nil
        embeddedAndroidMask = nil
        DeviceFrameAssets.purgeCachedAndroidSkinImages()
    }
    enum EmbeddedDockMode: String, CaseIterable, Identifiable {
        case web = "Web"
        case ios = "iOS"
        case android = "Android"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .web: return "globe"
            case .ios: return "iphone"
            case .android: return "candybarphone"
            }
        }
    }

    @Published var embeddedDockMode: EmbeddedDockMode = .ios {
        didSet {
            if showingEmbeddedDeviceDock && embeddedDockMode == .android {
                ensureAndroidSkinLoadedIfNeeded()
            } else {
                releaseAndroidSkinBitmapsIfHidden()
            }
        }
    }
    @Published var lastDetectedDevServerPort: Int? = nil {
        didSet {
            if oldValue != lastDetectedDevServerPort {
                previewReloadSeq &+= 1
                PhoneCompanionService.shared.broadcastSSEStateNow()
            }
        }
    }
    @Published var isTargetWebURLPinned: Bool = false
    @Published var targetWebURL: URL? = nil {
        didSet {
            if let port = targetWebURL?.port, (1...65535).contains(port) {
                if lastDetectedDevServerPort != port {
                    lastDetectedDevServerPort = port
                }
            }
            if targetWebURL == nil {
                isTargetWebURLPinned = false
            }
            if oldValue != targetWebURL {
                previewReloadSeq &+= 1
                PhoneCompanionService.shared.broadcastSSEStateNow()
            }
        }
    }

    func setTargetWebURL(_ url: URL?, pinned: Bool = false) {
        if let url {
            if pinned {
                isTargetWebURLPinned = true
            }
            let unchanged = (targetWebURL == url)
            targetWebURL = url
            if unchanged {
                // Ensure WebBrowserView re-navigates even when the same URL is explicitly re-applied
                // (e.g., recovering from a standby error page or server restart).
                webRefreshTrigger.toggle()
            }
        } else {
            isTargetWebURLPinned = false
            targetWebURL = nil
        }
    }

    func clearTargetWebURL() {
        isTargetWebURLPinned = false
        targetWebURL = nil
    }
    @Published var webRefreshTrigger: Bool = false {
        didSet {
            previewReloadSeq &+= 1
            PhoneCompanionService.shared.broadcastSSEStateNow()
        }
    }
    @Published var previewReloadSeq: Int = 0
    @Published var targetViewport: String = "responsive"
    @Published var showingEmbeddedDeviceDock = false {
        didSet {
            if showingEmbeddedDeviceDock && embeddedDockMode == .android {
                ensureAndroidSkinLoadedIfNeeded()
            } else if !showingEmbeddedDeviceDock {
                releaseAndroidSkinBitmapsIfHidden()
            }
        }
    }
    @Published var showingEmbeddedAppleDock = false
    @Published var showingDeviceRuntimeSheet = false
    @Published var showingMobileDevTools = false
    @Published var iPhoneDuoDisplayMode: IPhoneDuoDisplayMode = .outer
    @Published private(set) var detectedAppleModels: [DetectedAppleSimulatorModel] = []

    /// Universal App Hot Reload state (Xcode, Android Gradle, Flutter, React Native, Expo)
    @Published var isAutoHotReloadEnabled: Bool = true
    @Published var isHotReloading: Bool = false
    @Published var lastHotReloadTimeMs: Int = 0
    @Published var hotReloadVersion: Int = 0

    /// Agent launch/deploy remains off until the owner enables it in Device & Run.
    @Published var allowAgentDeviceControl: Bool {
        didSet { UserDefaults.standard.set(allowAgentDeviceControl, forKey: Self.agentControlDefaultsKey) }
    }

    private static let agentControlDefaultsKey = "microcode.device-runtime.agent-control"
    private var autoHotReloadTask: Task<Void, Never>?
    private var cachedXcodeBuildSettings: [String: [String: String]] = [:]
    private var cachedXcodeScheme: [String: String] = [:]
    /// Device boot (Android Emulator) and the app/dev-server are independent
    /// processes. Keeping them separate is essential: launching Flutter must
    /// never terminate the AVD that is rendering beside Chat.
    private var deviceRuntimeProcess: Process?
    private var applicationProcess: Process?
    private var applicationInputHandle: FileHandle?
    private var androidMirrorProcess: Process?
    private var androidBootTask: Task<Void, Never>?
    private var androidConnectionTask: Task<Void, Never>?
    private var iosConnectionTask: Task<Void, Never>?
    private var microCodeBootedSimulatorIDs: Set<String> = []
    private var androidMirrorReadHandle: FileHandle?
    private var androidPNGBuffer = Data()
    private var pendingAndroidFrame: Data?
    private var isDecodingAndroidFrame = false
    private var androidInputProcess: Process?
    private var androidInputHandle: FileHandle?
    private var androidInputSerial: String?
    private var lastAndroidScrollEvent = Date.distantPast
    private var lastRefreshedWorkspacePath: String?
    private var lastRefreshDate: Date = .distantPast
    private var cachedGlobalHardwareDevices: [RuntimeDevice] = []
    private var lastGlobalHardwareScanDate: Date = .distantPast

    private init() {
        allowAgentDeviceControl = UserDefaults.standard.bool(forKey: Self.agentControlDefaultsKey)
        // Do not eagerly decode 32 MB of Android WebP bitmaps at launch; resolve geometry lazily when needed.
    }

    func refresh(workspace: URL?, force: Bool = false) async {
        let workspaceKey = workspace?.standardizedFileURL.path ?? ""
        if !force,
           lastRefreshedWorkspacePath == workspaceKey,
           Date().timeIntervalSince(lastRefreshDate) < 120.0,
           !devices.isEmpty {
            return
        }
        lastRefreshedWorkspacePath = workspaceKey
        lastRefreshDate = Date()

        // Device Preview is a local capability, not a property of the opened
        // project.  A user must be able to open an already-installed iOS
        // Simulator or Android AVD beside Chat while working in a non-GUI
        // repository (or before opening any repository at all).  Project
        // detection remains important for Build & Run, but must never hide
        // real devices from the Preview menu.
        let descriptor = await Task.detached(priority: .utility) {
            workspace.map(GUIProjectDescriptor.detect(at:))
        }.value
        project = descriptor
        isWorking = true
        defer { isWorking = false }
        var found: [RuntimeDevice] = []
        let isMobileUIActive = showingEmbeddedDeviceDock || showingEmbeddedAppleDock || showingDeviceRuntimeSheet || showingMobileDevTools
        let isMobileProject = descriptor != nil && descriptor?.runtime != .unknown
        let hardwareCacheTTL: TimeInterval = (isMobileUIActive || isMobileProject) ? 120.0 : 600.0
        if !force,
           !cachedGlobalHardwareDevices.isEmpty,
           Date().timeIntervalSince(lastGlobalHardwareScanDate) < hardwareCacheTTL {
            found = cachedGlobalHardwareDevices
        } else {
            var scanned: [RuntimeDevice] = []
            scanned += await listAppleSimulators()
            scanned += await listApplePhysicalDevices()
            scanned += await listAndroidDevices()
            cachedGlobalHardwareDevices = scanned
            lastGlobalHardwareScanDate = Date()
            found = scanned
        }
        if descriptor?.runtime.supportedPlatforms.contains(.macOS) == true {
            found.append(RuntimeDevice(id: "macos-host", name: "My Mac", platform: .macOS, state: "Available", runtime: "Local"))
        }
        if descriptor?.runtime == .xcode, let descriptor {
            buildSchemes = (try? await xcodeSchemes(descriptor)) ?? []
            if selectedScheme == nil || !buildSchemes.contains(selectedScheme ?? "") {
                selectedScheme = buildSchemes.first
            }
        } else {
            buildSchemes = []
            selectedScheme = nil
        }
        devices = found.sorted {
            let priority: (RuntimeDevice) -> Int = { device in
                if device.isAppleSimulator && device.isReadyForLaunch { return 0 }
                if device.isPhysicalAppleDevice && device.isReadyForLaunch { return 1 }
                if device.platform == .android && device.isReadyForLaunch { return 2 }
                if device.platform == .macOS { return 3 }
                return 4
            }
            return priority($0) == priority($1)
                ? ($0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending)
                : priority($0) < priority($1)
        }
        // A cross-platform project must not silently default to Android just
        // because its label sorts first alphabetically. Prefer a ready Apple
        // Simulator when one is installed; the chosen destination is then
        // retained until it disappears.
        if selectedDeviceID == nil || !devices.contains(where: { $0.id == selectedDeviceID }) {
            assigningSelectionAutomatically = true
            selectedDeviceID = devices.first?.id
            assigningSelectionAutomatically = false
            selectionWasExplicit = false
        }
        let runnable = devices.filter(\.isReadyForLaunch)
        statusMessage = devices.isEmpty
            ? "Install the required Xcode Simulator runtime or Android SDK/AVD, then refresh."
            : runnable.isEmpty
                ? "Runtime targets were found, but none pass the local launch preflight."
                : descriptor?.runtime == .unknown || descriptor == nil
                    ? "\(runnable.count) real runtime target\(runnable.count == 1 ? "" : "s") ready for Preview. Open a GUI app project to use Build & Run."
                    : "\(runnable.count) real runtime target\(runnable.count == 1 ? "" : "s") ready."
    }

    func startSelectedDevice() async {
        guard let device = selectedDevice else { statusMessage = "Choose a device first."; return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await startDevice(device)
        } catch {
            statusMessage = error.localizedDescription
            appendOutput(error.localizedDescription)
        }
    }

    /// Header shortcut for the Agent workspace. It deliberately starts the
    /// Android runtime without changing the chat layout; the separate preview
    /// button decides whether the in-app surface is visible.
    func startPreferredEmbeddedAndroid() async {
        // A header Preview click can occur before the asynchronous workspace
        // device discovery has completed. Refresh Android destinations here
        // rather than making that harmless timing race look like a failed
        // Preview action.
        if !devices.contains(where: { $0.platform == .android }) {
            let androidDevices = await listAndroidDevices()
            devices.removeAll { $0.platform == .android }
            devices.append(contentsOf: androidDevices)
            devices.sort { $0.platform.rawValue < $1.platform.rawValue || ($0.platform == $1.platform && $0.name < $1.name) }
            if selectedDeviceID == nil || !devices.contains(where: { $0.id == selectedDeviceID }) {
                selectedDeviceID = devices.first(where: { $0.platform == .android })?.id
            }
        }
        let preferred = selectedDevice?.platform == .android
            ? selectedDevice
            : devices.first(where: { $0.platform == .android })
        guard let device = preferred else {
            statusMessage = "No Android AVD or device was detected. Open Device & Run to refresh targets."
            return
        }
        selectedDeviceID = device.id
        await startEmbeddedAndroid()
    }

    /// Selects a default Apple Simulator target in the UI without booting it or spawning processes.
    func selectDefaultAppleSimulatorIfNeeded() {
        if let selected = selectedDevice, selected.isAppleSimulator, !detectedAppleModels.isEmpty {
            return
        }
        if selectedDevice?.isAppleSimulator != true,
           let preferred = devices.first(where: { $0.isAppleSimulator && $0.isBooted })
            ?? devices.first(where: { $0.isAppleSimulator && $0.appleSimulatorFamily == .iPhone })
            ?? devices.first(where: { $0.isAppleSimulator }) {
            selectedDeviceID = preferred.id
        }
        if detectedAppleModels.isEmpty || !devices.contains(where: { $0.isAppleSimulator && !$0.isIPhoneDuoFamily }) {
            Task { @MainActor in
                let simDevices = await listAppleSimulators()
                guard !simDevices.isEmpty else { return }
                self.devices.removeAll { $0.isAppleSimulator }
                self.devices.append(contentsOf: simDevices)
                if self.selectedDevice?.isAppleSimulator != true {
                    let preferred = simDevices.first(where: { $0.isBooted })
                        ?? simDevices.first(where: { $0.appleSimulatorFamily == .iPhone })
                        ?? simDevices.first
                    self.selectedDeviceID = preferred?.id
                }
            }
        }
    }

    /// Selects a default Android AVD / physical ADB device detected on the user's Mac without booting it.
    func selectDefaultAndroidDeviceIfNeeded() {
        if !devices.contains(where: { $0.platform == .android }) {
            let diskAVDs = discoverAndroidAVDsOnDisk()
            if !diskAVDs.isEmpty {
                devices.append(contentsOf: diskAVDs)
            }
        }
        if selectedDevice?.platform != .android,
           let preferred = androidDevices.first(where: { $0.state == "Running" }) ?? androidDevices.first {
            assigningSelectionAutomatically = true
            selectedDeviceID = preferred.id
            assigningSelectionAutomatically = false
            updateActiveAndroidSkin(for: preferred)
        } else {
            updateActiveAndroidSkin()
        }
        Task { @MainActor in
            await self.refreshAndroidDevices()
        }
    }

    func refreshAndroidDevices() async {
        let fresh = await listAndroidDevices()
        devices.removeAll { $0.platform == .android }
        devices.append(contentsOf: fresh)
        devices.sort { $0.platform.rawValue < $1.platform.rawValue || ($0.platform == $1.platform && $0.name < $1.name) }
        if selectedDevice?.platform != .android || !devices.contains(where: { $0.id == selectedDeviceID }),
           let preferred = fresh.first(where: { $0.state == "Running" }) ?? fresh.first {
            if embeddedDockMode == .android || selectedDeviceID == nil {
                assigningSelectionAutomatically = true
                selectedDeviceID = preferred.id
                assigningSelectionAutomatically = false
            }
            updateActiveAndroidSkin(for: preferred)
        } else {
            updateActiveAndroidSkin()
        }
    }

    func selectAndroidDevice(_ device: RuntimeDevice, autoStartIfActive: Bool = true) async {
        let previousDevice = selectedDevice
        selectedDeviceID = device.id
        updateActiveAndroidSkin(for: device)

        if autoStartIfActive && (isEmbeddedAndroidActive || isWorking) {
            if previousDevice?.id != device.id {
                stopEmbeddedAndroid(shutdownEmulator: previousDevice?.id.hasPrefix("avd:") == true)
            }
            await startEmbeddedAndroid()
        } else {
            statusMessage = "Selected \(device.name) (\(device.runtime))."
        }
    }

    /// Header shortcut for starting or attaching the preferred Apple Simulator
    func startPreferredEmbeddedAppleSimulator() async {
        if !devices.contains(where: { $0.isAppleSimulator }) {
            let simDevices = await listAppleSimulators()
            devices.removeAll { $0.isAppleSimulator }
            devices.append(contentsOf: simDevices)
        }
        let preferred = (selectedDevice?.isAppleSimulator == true ? selectedDevice : nil)
            ?? devices.first(where: { $0.isAppleSimulator && $0.isBooted })
            ?? devices.first(where: { $0.isAppleSimulator && $0.appleSimulatorFamily == .iPhone })
            ?? devices.first(where: { $0.isAppleSimulator })
        guard let device = preferred else {
            statusMessage = "No Apple Simulator was detected. Open Device & Run to refresh targets."
            return
        }
        selectedDeviceID = device.id
        showingEmbeddedAppleDock = true
        showingEmbeddedDeviceDock = true
        await startEmbeddedAppleSimulator()
    }

    /// Unified destination opener for both iOS Simulator and Android Emulator
    func openRuntimeDestination(_ device: RuntimeDevice) async {
        selectedDeviceID = device.id
        if device.platform == .android {
            stopEmbeddedAppleSimulator()
            showingEmbeddedDeviceDock = true
            showingEmbeddedAppleDock = false
            await startEmbeddedAndroid()
            return
        }
        if device.isAppleSimulator {
            stopEmbeddedAndroid()
            showingEmbeddedDeviceDock = true
            showingEmbeddedAppleDock = true
            await startEmbeddedAppleSimulator()
            return
        }
        if device.isPhysicalAppleDevice {
            // Real iPhone / iPad: open the native USB/wireless preview tab.
            AppState.shared?.showPreviewInspector(tab: "ios-physical")
            return
        }
        await startSelectedDevice()
    }

    func runSelectedProject() async {
        guard let project, let device = selectedDevice else { statusMessage = "Choose a project and device first."; return }
        lastFriendlyFailure = nil
        do {
            // Android's destination is the live surface beside Chat. A Build & Run
            // must therefore attach/launch that surface first rather than making
            // the user perform a separate Preview action.
            if device.platform == .android {
                await startEmbeddedAndroid()
                guard isEmbeddedAndroidActive else { return }
            } else if device.isAppleSimulator {
                // Build & Run and Preview share one destination: the genuine
                // Simulator window in the dock beside Chat.  Starting capture
                // first avoids a separate, confusing Simulator workflow.
                await startEmbeddedAppleSimulator()
            }
            try await run(project: project, on: device)
        } catch {
            statusMessage = lastFriendlyFailure ?? error.localizedDescription
            appendOutput(error.localizedDescription)
        }
    }

    func stopActiveRuntime() {
        stopEmbeddedAndroid(shutdownEmulator: true)
        stopEmbeddedAppleSimulator(shutdownSimulator: true)
        if deviceRuntimeProcess?.isRunning == true { deviceRuntimeProcess?.terminate() }
        deviceRuntimeProcess = nil
        try? applicationInputHandle?.close()
        applicationInputHandle = nil
        if applicationProcess?.isRunning == true { applicationProcess?.terminate() }
        applicationProcess = nil
        statusMessage = "Stopped the MicroCode-launched runtime process."
    }

    /// Called during normal Quit and SIGTERM/SIGINT handling. The screen
    /// capture, persistent ADB shell and child emulator/dev-server processes
    /// are all explicitly reaped so they can never keep MicroCode alive.
    func shutdownAllRuntimes() {
        stopEmbeddedAndroid(shutdownEmulator: true)
        stopEmbeddedAppleSimulator(shutdownSimulator: true)
        if deviceRuntimeProcess?.isRunning == true { deviceRuntimeProcess?.terminate() }
        deviceRuntimeProcess = nil
        try? applicationInputHandle?.close()
        applicationInputHandle = nil
        if applicationProcess?.isRunning == true { applicationProcess?.terminate() }
        applicationProcess = nil
    }

    func executeForAgent(
        operation: String,
        workspacePath: String?,
        deviceID: String?,
        x: Int? = nil,
        y: Int? = nil,
        x2: Int? = nil,
        y2: Int? = nil,
        duration: Int? = nil,
        text: String? = nil,
        key: String? = nil,
        packageName: String? = nil,
        filePath: String? = nil,
        command: String? = nil
    ) async throws -> String {
        let safeOperation = operation.lowercased()
        let allowedOps = [
            "status", "list_devices", "start", "run", "stop",
            "tap", "swipe", "type_text", "key_event", "screenshot",
            "launch_app", "install_app", "adb_shell"
        ]
        guard allowedOps.contains(safeOperation) else {
            throw ToolBoxError.invalidParams("operation must be one of: \(allowedOps.joined(separator: ", "))")
        }
        
        await refresh(workspace: workspacePath.map(URL.init(fileURLWithPath:)), force: true)
        if safeOperation == "status" || safeOperation == "list_devices" {
            return summary()
        }

        guard let targetDevice = try resolveTargetDevice(deviceID: deviceID, operation: safeOperation) else {
            throw ToolBoxError.executionFailed("No Android device, Apple Simulator or physical iPhone/iPad detected. Connect an Android phone via USB/WiFi, launch a simulator, or connect a paired, unlocked iPhone/iPad with Developer Mode enabled.")
        }
        adoptSelection(targetDevice.id, explicit: !(deviceID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true))

        switch safeOperation {
        case "status", "list_devices":
            return summary()
            
        case "start":
            await startSelectedDevice()
            return agentLogSummary()
            
        case "run":
            await runSelectedProject()
            return agentLogSummary()
            
        case "stop":
            stopActiveRuntime()
            return "Active runtime stopped successfully."
            
        case "tap":
            guard let x, let y else { throw ToolBoxError.invalidParams("tap requires 'x' and 'y' pixel coordinates") }
            return try await executeDeviceTap(device: targetDevice, x: x, y: y)
            
        case "swipe":
            guard let x, let y, let x2, let y2 else {
                throw ToolBoxError.invalidParams("swipe requires 'x', 'y', 'x2', and 'y2' pixel coordinates")
            }
            let dur = duration ?? 200
            return try await executeDeviceSwipe(device: targetDevice, x1: x, y1: y, x2: x2, y2: y2, durationMs: dur)
            
        case "type_text":
            guard let text, !text.isEmpty else { throw ToolBoxError.invalidParams("type_text requires 'text'") }
            return try await executeDeviceTypeText(device: targetDevice, text: text)
            
        case "key_event":
            guard let key, !key.isEmpty else { throw ToolBoxError.invalidParams("key_event requires 'key' (e.g. 3, 4, KEYCODE_HOME)") }
            return try await executeDeviceKeyEvent(device: targetDevice, key: key)
            
        case "screenshot":
            let destPath = filePath ?? "\(NSTemporaryDirectory())microcode_capture_\(Int(Date().timeIntervalSince1970)).png"
            return try await executeDeviceScreenshot(device: targetDevice, destinationPath: destPath)
            
        case "launch_app":
            guard let pkg = packageName ?? text, !pkg.isEmpty else {
                throw ToolBoxError.invalidParams("launch_app requires 'package_name' or bundle identifier")
            }
            return try await executeDeviceLaunchApp(device: targetDevice, identifier: pkg)
            
        case "install_app":
            guard let path = filePath ?? text, !path.isEmpty else {
                throw ToolBoxError.invalidParams("install_app requires 'file_path' to .apk or .app")
            }
            return try await executeDeviceInstallApp(device: targetDevice, packagePath: path)
            
        case "adb_shell":
            guard let cmd = command ?? text, !cmd.isEmpty else {
                throw ToolBoxError.invalidParams("adb_shell requires 'command'")
            }
            return try await executeAdbCommand(device: targetDevice, commandString: cmd)
            
        default:
            return summary()
        }
    }

    // MARK: - Device Resolution

    private func deviceKindLabel(_ device: RuntimeDevice) -> String {
        switch device.platform {
        case .macOS: return "mac"
        case .ios: return device.kind == .physical ? "physical" : "simulator"
        case .android: return (device.id.hasPrefix("emulator-") || device.id.hasPrefix("avd:")) ? "emulator" : "physical"
        }
    }

    /// Selects a device without turning an automatic pick into a sticky user choice.
    private func adoptSelection(_ id: String, explicit: Bool) {
        let previouslyExplicit = selectionWasExplicit
        selectedDeviceID = id
        if !explicit { selectionWasExplicit = previouslyExplicit }
    }

    private func describeDevices(_ list: [RuntimeDevice]) -> String {
        guard !list.isEmpty else { return "(none detected)" }
        return list.map { "- \($0.name) [\($0.id)] (\(deviceKindLabel($0)))" }.joined(separator: "\n")
    }

    /// Single resolver shared by the agent tool and the phone-remote UI.
    /// Order: explicit id, exact name, unique name substring; the user's
    /// explicit selection; the only ready physical Apple device (for
    /// run/install/launch/start); first booted ready device; first device.
    private func resolveTargetDevice(deviceID: String?, operation: String) throws -> RuntimeDevice? {
        if let raw = deviceID?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            if let exact = devices.first(where: { $0.id == raw }) { return exact }
            let byName = devices.filter { $0.name.caseInsensitiveCompare(raw) == .orderedSame }
            if byName.count == 1 { return byName[0] }
            if byName.count > 1 {
                throw ToolBoxError.executionFailed("Several devices are named '\(raw)'. Pass one of these ids as device_id:\n\(describeDevices(byName))")
            }
            let bySubstring = devices.filter { $0.name.localizedCaseInsensitiveContains(raw) || $0.id.localizedCaseInsensitiveContains(raw) }
            if bySubstring.count == 1 { return bySubstring[0] }
            if bySubstring.count > 1 {
                throw ToolBoxError.executionFailed("'\(raw)' matches several devices. Pass one of these ids as device_id:\n\(describeDevices(bySubstring))")
            }
            throw ToolBoxError.executionFailed("No device matches '\(raw)'. Available devices:\n\(describeDevices(devices))")
        }
        if devices.isEmpty { return nil }
        if selectionWasExplicit, let selected = selectedDevice { return selected }
        if ["run", "install_app", "launch_app", "start"].contains(operation) {
            let physical = devices.filter { $0.isPhysicalAppleDevice && $0.isReadyForLaunch }
            let activelyConnected = physical.filter { $0.state == "Connected" }
            if activelyConnected.count == 1 { return activelyConnected[0] }
            if physical.count == 1 { return physical[0] }
            if let preferredIPhone = physical.first(where: { $0.runtime.localizedCaseInsensitiveContains("iPhone") }) {
                return preferredIPhone
            }
        }
        if let selected = selectedDevice, selected.isReadyForLaunch { return selected }
        return devices.first(where: { $0.isBooted && $0.isReadyForLaunch })
            ?? devices.first(where: { $0.isReadyForLaunch })
            ?? devices.first
    }

    // MARK: - Agent Log Summary

    private func agentLogSummary() -> String {
        var errorLines: [String] = []
        var seen = Set<String>()
        for raw in String(output.suffix(12_000)).split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.contains("error:") || line.contains("** BUILD FAILED **") else { continue }
            let clipped = line.count > 200 ? String(line.prefix(200)) + "..." : line
            if seen.insert(clipped).inserted {
                errorLines.append(clipped)
                if errorLines.count >= 40 { break }
            }
        }
        var parts = [statusMessage]
        if !errorLines.isEmpty { parts.append("Build errors:\n" + errorLines.joined(separator: "\n")) }
        parts.append(String(output.suffix(3_000)))
        let joined = parts.joined(separator: "\n\n")
        guard joined.count > 8_000 else { return joined }
        return String(joined.prefix(4_500)) + "\n...[truncated]...\n" + String(joined.suffix(3_500))
    }

    // MARK: - Phone Companion API

    func companionDevicesPayload() -> [[String: Any]] {
        let platformLabel: (RuntimeDevice) -> String = { device in
            switch device.platform {
            case .ios: return "ios"
            case .android: return "android"
            case .macOS: return "macos"
            }
        }
        return devices.map { device in
            [
                "id": device.id,
                "name": device.name,
                "platform": platformLabel(device),
                "kind": deviceKindLabel(device),
                "ready": device.isReadyForLaunch,
                "selected": device.id == selectedDeviceID,
                "state": device.state
            ] as [String: Any]
        }
    }

    func companionRunStatusPayload() -> [String: Any] {
        [
            "isWorking": isWorking || companionRunInFlight,
            "status": statusMessage,
            "outputTail": String(output.suffix(3_000)),
            "selectedDeviceID": selectedDeviceID ?? "",
            "projectName": project?.root.lastPathComponent ?? ""
        ]
    }

    func companionStartRun(deviceID: String?, workspacePath: String?) async -> (ok: Bool, message: String) {
        if isWorking || companionRunInFlight { return (false, "A run is already in progress.") }
        companionRunInFlight = true
        await refresh(workspace: workspacePath.map(URL.init(fileURLWithPath:)), force: true)
        guard project != nil, project?.runtime != .unknown else {
            companionRunInFlight = false
            return (false, "No runnable project detected in this workspace.")
        }
        let target: RuntimeDevice
        do {
            guard let resolved = try resolveTargetDevice(deviceID: deviceID, operation: "run") else {
                companionRunInFlight = false
                return (false, "No device detected. Connect an Android phone, launch a simulator, or connect a paired, unlocked iPhone/iPad with Developer Mode enabled.")
            }
            target = resolved
        } catch {
            companionRunInFlight = false
            return (false, error.localizedDescription)
        }
        adoptSelection(target.id, explicit: !(deviceID?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true))
        Task { [weak self] in
            guard let self else { return }
            await self.runSelectedProject()
            self.companionRunInFlight = false
        }
        return (true, "Build and run started on \(target.name).")
    }

    // MARK: - Direct Device Action Executions
    
    private func executeDeviceTap(device: RuntimeDevice, x: Int, y: Int) async throws -> String {
        switch device.platform {
        case .android:
            let serial = try await readyAndroidSerial(for: device)
            let adb = try androidTool("adb")
            _ = try await command(adb, ["-s", serial, "shell", "input", "tap", "\(x)", "\(y)"], directory: nil)
            return "✅ [Android] Sent tap at (\(x), \(y)) on device \(serial)"
            
        case .ios:
            return "⚠️ Direct pixel tap on iOS Simulator requires accessibility automation. Use UI test runner or simctl openurl/launch."
            
        case .macOS:
            return "macOS does not require simulated touch events."
        }
    }
    
    private func executeDeviceSwipe(device: RuntimeDevice, x1: Int, y1: Int, x2: Int, y2: Int, durationMs: Int) async throws -> String {
        switch device.platform {
        case .android:
            let serial = try await readyAndroidSerial(for: device)
            let adb = try androidTool("adb")
            _ = try await command(adb, ["-s", serial, "shell", "input", "swipe", "\(x1)", "\(y1)", "\(x2)", "\(y2)", "\(durationMs)"], directory: nil)
            return "✅ [Android] Sent swipe from (\(x1), \(y1)) to (\(x2), \(y2)) in \(durationMs)ms on device \(serial)"
            
        case .ios:
            return "⚠️ Direct swipe on iOS Simulator requires accessibility automation."
            
        case .macOS:
            return "macOS does not require simulated swipe events."
        }
    }
    
    private func executeDeviceTypeText(device: RuntimeDevice, text: String) async throws -> String {
        switch device.platform {
        case .android:
            let serial = try await readyAndroidSerial(for: device)
            let adb = try androidTool("adb")
            let encoded = text.replacingOccurrences(of: " ", with: "%s").replacingOccurrences(of: "\n", with: "%s")
            _ = try await command(adb, ["-s", serial, "shell", "input", "text", encoded], directory: nil)
            return "✅ [Android] Typed text: '\(text)' on device \(serial)"
            
        case .ios:
            return "⚠️ Text input on iOS Simulator can be entered via pasteboard or accessibility commands."
            
        case .macOS:
            return "macOS does not require remote text input."
        }
    }
    
    private func executeDeviceKeyEvent(device: RuntimeDevice, key: String) async throws -> String {
        switch device.platform {
        case .android:
            let serial = try await readyAndroidSerial(for: device)
            let adb = try androidTool("adb")
            let resolvedKey: String
            switch key.uppercased() {
            case "HOME", "KEYCODE_HOME": resolvedKey = "3"
            case "BACK", "KEYCODE_BACK": resolvedKey = "4"
            case "ENTER", "KEYCODE_ENTER": resolvedKey = "66"
            case "POWER", "KEYCODE_POWER": resolvedKey = "26"
            case "VOLUP", "VOLUME_UP": resolvedKey = "24"
            case "VOLDOWN", "VOLUME_DOWN": resolvedKey = "25"
            case "RECENT", "RECENTS", "APP_SWITCH": resolvedKey = "187"
            default: resolvedKey = key
            }
            _ = try await command(adb, ["-s", serial, "shell", "input", "keyevent", resolvedKey], directory: nil)
            return "✅ [Android] Sent key event \(resolvedKey) to device \(serial)"
            
        case .ios:
            return "⚠️ Hardware keyevent on iOS Simulator requires simctl host shortcut."
            
        case .macOS:
            return "macOS does not require simulated keyevent."
        }
    }
    
    private func executeDeviceScreenshot(device: RuntimeDevice, destinationPath: String) async throws -> String {
        let destURL = URL(fileURLWithPath: destinationPath)
        try? FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        
        switch device.platform {
        case .android:
            let serial = try await readyAndroidSerial(for: device)
            let adb = try androidTool("adb")
            let data = try await commandData(adb, ["-s", serial, "exec-out", "screencap", "-p"], directory: nil)
            try data.write(to: destURL)
            return "📸 [Android] Screenshot saved to \(destinationPath) (\(data.count) bytes)"
            
        case .ios:
            if !device.isBooted {
                _ = try await simctlCommand(["boot", device.id])
            }
            var screenshotArgs = ["io", device.id, "screenshot"]
            if device.isIPhoneDuoDualDisplay {
                screenshotArgs += ["--display=\(iPhoneDuoDisplayMode == .inner ? "3" : "1")"]
            }
            screenshotArgs.append(destinationPath)
            _ = try await simctlCommand(screenshotArgs)
            return "📸 [iOS] Screenshot saved to \(destinationPath)"
            
        case .macOS:
            _ = try await command("/usr/sbin/screencapture", ["-x", destinationPath], directory: nil)
            return "📸 [macOS] Screen capture saved to \(destinationPath)"
        }
    }
    
    private func executeDeviceLaunchApp(device: RuntimeDevice, identifier: String) async throws -> String {
        switch device.platform {
        case .android:
            let serial = try await readyAndroidSerial(for: device)
            let adb = try androidTool("adb")
            let res = try await command(adb, ["-s", serial, "shell", "monkey", "-p", identifier, "-c", "android.intent.category.LAUNCHER", "1"], directory: nil)
            return "🚀 [Android] Launched package \(identifier) on \(serial):\n\(res.output)"
            
        case .ios:
            if !device.isBooted {
                _ = try await simctlCommand(["boot", device.id])
                _ = try await simctlCommand(["bootstatus", device.id, "-b"])
            }
            let res = try await simctlCommand(["launch", device.id, identifier])
            return "🚀 [iOS] Launched bundle \(identifier) on \(device.name):\n\(res.output)"
            
        case .macOS:
            _ = try await command("/usr/bin/open", ["-a", identifier], directory: nil)
            return "🚀 [macOS] Opened \(identifier)"
        }
    }
    
    private func executeDeviceInstallApp(device: RuntimeDevice, packagePath: String) async throws -> String {
        guard FileManager.default.fileExists(atPath: packagePath) else {
            throw ToolBoxError.executionFailed("File not found at path: \(packagePath)")
        }
        switch device.platform {
        case .android:
            let serial = try await readyAndroidSerial(for: device)
            let adb = try androidTool("adb")
            let res = try await command(adb, ["-s", serial, "install", "-r", "-t", packagePath], directory: nil)
            return "📦 [Android] Installed APK \(packagePath) on \(serial):\n\(res.output)"
            
        case .ios:
            if !device.isBooted {
                _ = try await simctlCommand(["boot", device.id])
            }
            let res = try await simctlCommand(["install", device.id, packagePath])
            return "📦 [iOS] Installed app bundle \(packagePath) on \(device.name):\n\(res.output)"
            
        case .macOS:
            return "⚠️ Install app is supported for Android APKs and iOS Simulator bundles."
        }
    }
    
    private func executeAdbCommand(device: RuntimeDevice, commandString: String) async throws -> String {
        guard device.platform == .android else {
            throw ToolBoxError.executionFailed("adb_shell is only available for Android devices/emulators.")
        }
        let serial = try await readyAndroidSerial(for: device)
        let adb = try androidTool("adb")
        let res = try await command(adb, ["-s", serial, "shell", commandString], directory: nil)
        return "📟 [ADB Output - \(serial)]:\n\(res.output)"
    }

    var selectedDevice: RuntimeDevice? { devices.first(where: { $0.id == selectedDeviceID }) }
    var selectedApplePreviewTitle: String {
        guard let selectedDevice else { return "Apple Simulator" }
        if selectedDevice.isIPhoneDuoFamily {
            let modeLabel = iPhoneDuoDisplayMode == .inner ? "จอใน · Inner" : "จอนอก · Outer"
            return "iPhone Duo (\(modeLabel))"
        }
        return selectedDevice.isAppleSimulator ? selectedDevice.name : selectedDevice.previewTitle
    }
    var selectedApplePreviewSymbolName: String {
        if let selectedDevice, selectedDevice.isIPhoneDuoFamily {
            return iPhoneDuoDisplayMode == .inner ? "iphone-duo-inner" : "iphone-duo-outer"
        }
        return selectedDevice?.displaySymbolName ?? "iphone"
    }
    var selectedAppleToolbarTitle: String {
        guard let selectedDevice, selectedDevice.isAppleSimulator else { return "iPhone Sim" }
        return selectedDevice.isIPhoneDuoFamily ? "iPhone Duo" : selectedDevice.name
    }
    var appleSimulators: [RuntimeDevice] { devices.filter { $0.isAppleSimulator } }
    var representativeIPhoneDuoSimulator: RuntimeDevice? {
        let duoCandidates = appleSimulators.filter { $0.isIPhoneDuoFamily }
        guard !duoCandidates.isEmpty else { return nil }
        return (iPhoneDuoDisplayMode == .inner
            ? duoCandidates.first(where: { $0.isIPhoneDuoUnfoldedVariant })
            : duoCandidates.first(where: { $0.isIPhoneDuoFoldedVariant }))
            ?? duoCandidates.first(where: { $0.isBooted })
            ?? duoCandidates.first
    }
    var pickerAppleSimulators: [RuntimeDevice] {
        let nonDuo = appleSimulators.filter { !$0.isIPhoneDuoFamily }
        if let duo = representativeIPhoneDuoSimulator {
            return [duo] + nonDuo
        }
        return nonDuo
    }
    var pickerIPhoneSimulators: [RuntimeDevice] {
        appleSimulators.filter { !$0.isIPhoneDuoFamily && $0.appleSimulatorFamily == .iPhone }
    }
    var pickerIPadSimulators: [RuntimeDevice] {
        appleSimulators.filter { $0.appleSimulatorFamily == .iPad }
    }
    var pickerOtherAppleSimulators: [RuntimeDevice] {
        appleSimulators.filter {
            guard let fam = $0.appleSimulatorFamily else { return false }
            return fam != .iPhone && fam != .iPad
        }
    }
    var detectedIPhoneModels: [DetectedAppleSimulatorModel] {
        detectedAppleModels.filter { $0.family == .iPhone && !$0.isIPhoneDuo }
    }
    var detectedIPadModels: [DetectedAppleSimulatorModel] {
        detectedAppleModels.filter { $0.family == .iPad }
    }
    var detectedOtherAppleModels: [DetectedAppleSimulatorModel] {
        detectedAppleModels.filter { $0.family != .iPhone && $0.family != .iPad }
    }
    var isSelectedDeviceIPhoneDuo: Bool { selectedDevice?.isIPhoneDuoFamily == true }
    var androidDevices: [RuntimeDevice] { devices.filter { $0.platform == .android } }
    var androidEmulators: [RuntimeDevice] {
        androidDevices.filter { $0.id.hasPrefix("avd:") || $0.id.hasPrefix("emulator-") }
    }
    var physicalAndroidDevices: [RuntimeDevice] {
        androidDevices.filter { !$0.id.hasPrefix("avd:") && !$0.id.hasPrefix("emulator-") }
    }
    var selectedAndroidDevice: RuntimeDevice? {
        if let selected = selectedDevice, selected.platform == .android {
            return selected
        }
        return androidDevices.first(where: { $0.state == "Running" }) ?? androidDevices.first
    }
    var selectedAndroidToolbarTitle: String {
        selectedAndroidDevice?.name ?? "Android"
    }

    /// Attaches MicroCode's native device surface to a genuine Android device.
    /// ADB is the documented, authenticated control channel; no process or RAM
    /// inspection is used.
    func startEmbeddedAndroid() async {
        androidBootTask?.cancel()
        self.embeddedDockMode = .android
        self.showingEmbeddedAppleDock = false
        self.showingEmbeddedDeviceDock = true
        PreviewDockService.shared.activateTabWithoutSideEffects(id: "android")
        if self.embeddedAndroidFrame == nil {
            self.updateActiveAndroidSkin()
        }
        self.embeddedAndroidStatus = "Preparing Android Emulator…"

        let task = Task { @MainActor in
            self.isWorking = true
            defer { self.isWorking = false }
            do {
                try Task.checkCancellation()

                var targetDevice = self.selectedDevice
                if targetDevice?.platform != .android {
                    targetDevice = self.devices.first(where: { $0.platform == .android && $0.state == "Running" })
                        ?? self.devices.first(where: { $0.platform == .android })
                    if let targetDevice {
                        self.selectedDeviceID = targetDevice.id
                    }
                }

                if targetDevice == nil || targetDevice?.platform != .android {
                    self.embeddedAndroidStatus = "Scanning for Android AVDs and ADB devices…"
                    let fresh = await self.listAndroidDevices()
                    try Task.checkCancellation()
                    if let first = fresh.first(where: { $0.state == "Running" }) ?? fresh.first {
                        self.devices.removeAll { $0.platform == .android }
                        self.devices.append(contentsOf: fresh)
                        self.selectedDeviceID = first.id
                        targetDevice = first
                    }
                }

                guard let device = targetDevice, device.platform == .android else {
                    self.statusMessage = "Choose an Android device or AVD first."
                    self.embeddedAndroidStatus = "No Android device or emulator detected. Create an AVD in Android Studio or connect via USB."
                    return
                }

                try Task.checkCancellation()

                // 1. If device ID is an active serial (e.g. "emulator-5554" or USB physical device)
                if !device.id.hasPrefix("avd:") {
                    self.startAndroidMirror(serial: device.id, deviceName: device.name)
                    self.statusMessage = "Attached to Android device: \(device.name)."
                    return
                }

                let avdName = String(device.id.dropFirst(4))
                self.embeddedAndroidStatus = "Checking running Android Emulator (\(device.name))…"

                // 2. Reattaching to an already booted AVD is immediate
                if let serial = await self.attachedAndroidSerial(named: avdName) {
                    try Task.checkCancellation()
                    self.startAndroidMirror(serial: serial, deviceName: device.name)
                    self.statusMessage = "Attached to running Android Emulator: \(device.name)."
                    return
                }

                // 3. Fast fallback: if ANY emulator-* is currently active in ADB, attach to it immediately!
                if let firstRunning = await self.firstAttachedEmulatorSerial() {
                    try Task.checkCancellation()
                    self.startAndroidMirror(serial: firstRunning, deviceName: device.name)
                    self.statusMessage = "Attached to running Android Emulator (\(firstRunning)): \(device.name)."
                    return
                }

                try Task.checkCancellation()
                self.embeddedAndroidStatus = "Starting Android Emulator: \(device.name)…"
                try await self.startDevice(device)
                try Task.checkCancellation()
                self.embeddedAndroidStatus = "Waiting for \(device.name) to connect via ADB…"
                let serial = try await self.readyAndroidSerial(for: device)
                try Task.checkCancellation()
                self.startAndroidMirror(serial: serial, deviceName: device.name)
                self.statusMessage = "Android Emulator is running inside MicroCode: \(device.name)."
            } catch is CancellationError {
                self.statusMessage = "Android Emulator launch cancelled."
                self.embeddedAndroidStatus = ""
            } catch {
                self.statusMessage = error.localizedDescription
                self.embeddedAndroidStatus = "Could not start emulator: \(error.localizedDescription)"
                self.appendOutput(error.localizedDescription)
            }
        }
        androidBootTask = task
        await task.value
    }

    var isEmbeddedApplePreviewActive: Bool { ServeSimService.shared.isActive }

    /// serve-sim is the interactive default: it supplies the device frame,
    /// keyboard, gestures, and hardware controls in one local WebView. The
    /// raw IOSurface transport remains available for diagnostics only.
    func startEmbeddedAppleSimulator() async {
        iosConnectionTask?.cancel()
        await MainActor.run {
            self.embeddedDockMode = .ios
            self.showingEmbeddedAppleDock = true
            self.showingEmbeddedDeviceDock = true
            PreviewDockService.shared.activateTabWithoutSideEffects(id: "ios")
        }
        if selectedDevice?.isAppleSimulator != true || selectedDevice?.isReadyForLaunch == false {
            let previousWasDuo = selectedDevice?.isIPhoneDuoFamily == true
            let previousName = selectedDevice?.name
            let refreshed = await listAppleSimulators()
            if !refreshed.isEmpty {
                devices.removeAll { $0.isAppleSimulator }
                devices.append(contentsOf: refreshed)
                if previousWasDuo,
                   let matchingDuo = refreshed.first(where: {
                       $0.isReadyForLaunch && (iPhoneDuoDisplayMode == .inner ? $0.isIPhoneDuoUnfoldedVariant : $0.isIPhoneDuoFoldedVariant)
                   }) ?? refreshed.first(where: { $0.isIPhoneDuoFamily && !$0.isIPhoneDuoDualDisplay && $0.isReadyForLaunch }) {
                    selectedDeviceID = matchingDuo.id
                } else if let prevName = previousName,
                          let sameNamed = refreshed.first(where: { $0.name == prevName && $0.isReadyForLaunch }) {
                    selectedDeviceID = sameNamed.id
                } else if selectedDevice?.isAppleSimulator != true || selectedDevice?.isReadyForLaunch == false {
                    let preferred = refreshed.first(where: { $0.isBooted && $0.isReadyForLaunch && !$0.isIPhoneDuoDualDisplay })
                        ?? refreshed.first(where: { $0.isIPhoneDuoFoldedVariant && $0.isReadyForLaunch })
                        ?? refreshed.first(where: { $0.isIPhoneDuoFamily && !$0.isIPhoneDuoDualDisplay && $0.isReadyForLaunch })
                        ?? refreshed.first(where: { $0.isReadyForLaunch && !$0.isIPhoneDuoDualDisplay })
                        ?? refreshed.first
                    selectedDeviceID = preferred?.id
                }
            }
        }
        guard var device = selectedDevice, device.isAppleSimulator else {
            statusMessage = "Choose an Apple Simulator first."
            return
        }
        let targetDisplayMode: IPhoneDuoDisplayMode = device.isIPhoneDuoFamily ? iPhoneDuoDisplayMode : .outer
        if device.isIPhoneDuoFamily {
            if let headlessDuo = await resolveHeadlessIPhoneDuoDevice(for: targetDisplayMode) {
                device = headlessDuo
                selectedDeviceID = headlessDuo.id
            } else if device.isIPhoneDuoDualDisplay {
                let errMsg = "Could not prepare headless iPhone Duo (\(targetDisplayMode.shortLabel)). Check free disk space for CoreSimulator and Retry."
                statusMessage = errMsg
                ServeSimService.shared.reportPreflightFailure(errMsg)
                appendOutput(errMsg)
                return
            }
        }

        // A warm preview must be an attach, not another boot + stream spawn.
        // This is the normal path after the first click and is effectively
        // immediate while preserving the existing iPhone/iPad frame.
        if ServeSimService.shared.isShowing(simulatorID: device.id, displayMode: targetDisplayMode) {
            statusMessage = "Interactive \(selectedApplePreviewTitle) is already ready beside Chat: \(device.name)."
            return
        }
        let task = Task { @MainActor in
            self.isWorking = true
            defer { self.isWorking = false }
            do {
                try Task.checkCancellation()
                try await self.startDevice(device)
                try Task.checkCancellation()
                guard self.showingEmbeddedAppleDock, self.showingEmbeddedDeviceDock else { return }
                NativeSimulatorBridgeService.shared.stop()
                AppleSimulatorCaptureService.shared.stop()
                await ServeSimService.shared.start(
                    simulatorID: device.id,
                    simulatorName: device.name,
                    displayMode: targetDisplayMode
                )
                guard !Task.isCancelled, self.showingEmbeddedAppleDock else {
                    await ServeSimService.shared.stop()
                    return
                }
                if ServeSimService.shared.isActive {
                    self.statusMessage = "Interactive \(self.selectedApplePreviewTitle) is ready beside Chat."
                } else {
                    self.statusMessage = ServeSimService.shared.statusMessage
                    self.appendOutput(self.statusMessage)
                }
            } catch is CancellationError {
                self.statusMessage = "Simulator launch cancelled."
            } catch {
                let errMsg = error.localizedDescription
                self.statusMessage = errMsg
                ServeSimService.shared.reportPreflightFailure(errMsg)
                self.appendOutput(errMsg)
            }
        }
        iosConnectionTask = task
        await task.value
    }

    /// Switches iPhone Duo between Outer Cover Display (จอนอก · 466×678 pt / 1398×2034 px) and
    /// Unfolded Inner Main Display (จอใน · 951×669 pt / 669×951 pt, 2007×2853 px).
    func setIPhoneDuoDisplayMode(_ mode: IPhoneDuoDisplayMode) async {
        iPhoneDuoDisplayMode = mode
        if selectedDevice?.isIPhoneDuoFamily != true,
           let duo = devices.first(where: { $0.isIPhoneDuoFamily }) {
            selectedDeviceID = duo.id
        }
        if let resolved = await resolveHeadlessIPhoneDuoDevice(for: mode) {
            selectedDeviceID = resolved.id
        }
        guard let target = selectedDevice, target.isIPhoneDuoFamily else { return }
        mode.persist(for: target.id)
        if ServeSimService.shared.isActive
            || target.isBooted
            || ServeSimService.shared.connectionState == .failed
            || showingEmbeddedAppleDock
            || PreviewDockService.shared.activeTab?.kind == .ios {
            await startEmbeddedAppleSimulator()
        } else {
            statusMessage = "iPhone Duo set to \(mode.shortLabel) (\(mode.resolutionLabel))."
        }
    }

    func selectAppleSimulator(_ device: RuntimeDevice, autoStartIfActive: Bool = true) async {
        let previousDevice = selectedDevice
        let newTarget: RuntimeDevice
        if device.isIPhoneDuoFamily {
            if let resolved = await resolveHeadlessIPhoneDuoDevice(for: iPhoneDuoDisplayMode) {
                newTarget = resolved
            } else {
                newTarget = device
            }
        } else {
            newTarget = device
        }
        selectedDeviceID = newTarget.id

        // If switching away from a MicroCode-booted simulator to a different non-Duo model
        // (or from a non-Duo model to iPhone Duo), shut down the old MicroCode-booted instance
        // in the background so RAM & CPU stay lean.
        if let prev = previousDevice,
           prev.id != newTarget.id,
           microCodeBootedSimulatorIDs.contains(prev.id),
           !(prev.isIPhoneDuoFamily && newTarget.isIPhoneDuoFamily) {
            microCodeBootedSimulatorIDs.remove(prev.id)
            let oldID = prev.id
            Task { [weak self] in
                _ = try? await self?.simctlCommand(["shutdown", oldID], timeoutSeconds: 8.0)
            }
        }

        if autoStartIfActive && (ServeSimService.shared.isActive || isWorking || ServeSimService.shared.connectionState == .failed) {
            await startEmbeddedAppleSimulator()
        } else {
            statusMessage = "Selected \(selectedApplePreviewTitle) (\(newTarget.runtime))."
        }
    }

    /// Selects an existing simulator matching a hardware model detected on the user's Mac,
    /// or automatically bridges + creates + selects (and optionally boots) it in 1 click.
    func selectOrProvisionDetectedModel(_ model: DetectedAppleSimulatorModel, autoStartIfActive: Bool = true) async {
        if model.isIPhoneDuo {
            if let duo = await resolveHeadlessIPhoneDuoDevice(for: iPhoneDuoDisplayMode) {
                await selectAppleSimulator(duo, autoStartIfActive: autoStartIfActive)
            } else {
                await createIPhoneDuoSimulator()
                if autoStartIfActive && (ServeSimService.shared.isActive || ServeSimService.shared.connectionState == .failed) {
                    await startEmbeddedAppleSimulator()
                }
            }
            return
        }

        if let existing = appleSimulators.first(where: {
            $0.isReadyForLaunch && $0.name.caseInsensitiveCompare(model.name) == .orderedSame
        }) {
            await selectAppleSimulator(existing, autoStartIfActive: autoStartIfActive)
            return
        }

        isWorking = true
        statusMessage = "Provisioning \(model.name) (\(model.runtimeName))…"
        let effectiveTypeID = await Task.detached(priority: .utility) {
            Self.ensureBridgedDeviceTypeIfNeeded(for: model)
        }.value

        do {
            let created = try await simctlCommand(
                ["create", model.name, effectiveTypeID, model.runtimeIdentifier],
                timeoutSeconds: 18.0
            )
            let createdUDID = created.output.trimmingCharacters(in: .whitespacesAndNewlines)
            let updated = await listAppleSimulators()
            if !updated.isEmpty {
                devices.removeAll { $0.isAppleSimulator }
                devices.append(contentsOf: updated)
            }
            isWorking = false
            if let target = updated.first(where: { $0.id == createdUDID })
                ?? updated.first(where: { $0.name.caseInsensitiveCompare(model.name) == .orderedSame }) {
                await selectAppleSimulator(target, autoStartIfActive: autoStartIfActive)
            }
        } catch {
            isWorking = false
            statusMessage = "Could not create \(model.name): \(error.localizedDescription)"
            appendOutput(statusMessage)
        }
    }

    func createIPhoneDuoSimulator() async {
        isWorking = true
        defer { isWorking = false }
        await Task.detached(priority: .utility) {
            Self.ensureHeadlessIPhoneDuoProfilesInstalled()
        }.value
        if let created = await resolveHeadlessIPhoneDuoDevice(for: iPhoneDuoDisplayMode) {
            selectedDeviceID = created.id
            statusMessage = "Created \(created.previewTitle) (\(created.runtime))."
        } else {
            statusMessage = "Could not create iPhone Duo Simulator. Ensure Xcode 27.1+ iOS Simulator runtime is installed."
            appendOutput(statusMessage)
        }
    }

    /// Resolves a crash-free single-integrated-display iPhone19,4 simulator for headless
    /// iOS 27.1+ rendering (`iPhone-Duo-Folded` 1398×2034 for Outer, `iPhone-Duo-Unfolded`
    /// 2007×2853 for Inner), auto-creating the device if needed and shutting down any
    /// headless dual-integrated-display `iPhone-Duo` instance whose `backboardd` crashes without Simulator.app.
    private func resolveHeadlessIPhoneDuoDevice(for mode: IPhoneDuoDisplayMode) async -> RuntimeDevice? {
        await Task.detached(priority: .utility) {
            Self.reconcileCoreSimulatorStorage()
        }.value

        // Shut down any stock dual-display iPhone Duo (whose backboardd crashes headlessly)
        // as well as the opposite Folded/Unfolded variant so only the active display uses RAM
        // and serve-sim binds unambiguously to the requested display.
        for candidate in devices where candidate.isIPhoneDuoFamily && candidate.isBooted {
            let isOppositeVariant = (mode == .inner && candidate.isIPhoneDuoFoldedVariant)
                || (mode == .outer && candidate.isIPhoneDuoUnfoldedVariant)
            if candidate.isIPhoneDuoDualDisplay || isOppositeVariant {
                microCodeBootedSimulatorIDs.remove(candidate.id)
                _ = try? await simctlCommand(["shutdown", candidate.id], timeoutSeconds: 8.0)
            }
        }

        let matchesRequestedVariant: (RuntimeDevice) -> Bool = { sim in
            guard sim.isReadyForLaunch else { return false }
            return mode == .inner ? sim.isIPhoneDuoUnfoldedVariant : sim.isIPhoneDuoFoldedVariant
        }

        if let existing = devices.first(where: matchesRequestedVariant) {
            mode.persist(for: existing.id)
            return existing
        }

        // Refresh device catalog in case CoreSimulator storage just switched to LocalFallback.
        let refreshedBeforeCreate = await listAppleSimulators()
        if !refreshedBeforeCreate.isEmpty {
            devices.removeAll { $0.isAppleSimulator }
            devices.append(contentsOf: refreshedBeforeCreate)
            for candidate in refreshedBeforeCreate where candidate.isIPhoneDuoFamily && candidate.isBooted {
                let isOppositeVariant = (mode == .inner && candidate.isIPhoneDuoFoldedVariant)
                    || (mode == .outer && candidate.isIPhoneDuoUnfoldedVariant)
                if candidate.isIPhoneDuoDualDisplay || isOppositeVariant {
                    microCodeBootedSimulatorIDs.remove(candidate.id)
                    _ = try? await simctlCommand(["shutdown", candidate.id], timeoutSeconds: 8.0)
                }
            }
            if let existing = refreshedBeforeCreate.first(where: matchesRequestedVariant) {
                mode.persist(for: existing.id)
                return existing
            }
        }

        await Task.detached(priority: .utility) {
            Self.ensureHeadlessIPhoneDuoProfilesInstalled()
        }.value

        let deviceName = mode == .inner ? "iPhone Duo (Unfolded)" : "iPhone Duo (Folded)"
        let deviceTypeID = mode == .inner
            ? "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo-Unfolded"
            : "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo-Folded"
        let createArgs: [String]
        if let duoRuntimeID = detectedAppleModels.first(where: \.isIPhoneDuo)?.runtimeIdentifier {
            createArgs = ["create", deviceName, deviceTypeID, duoRuntimeID]
        } else {
            createArgs = ["create", deviceName, deviceTypeID]
        }
        _ = try? await simctlCommand(createArgs, timeoutSeconds: 18.0)

        let updated = await listAppleSimulators()
        if !updated.isEmpty {
            devices.removeAll { $0.isAppleSimulator }
            devices.append(contentsOf: updated)
        }
        let resolved = updated.first(where: matchesRequestedVariant)
            ?? updated.first(where: { $0.isIPhoneDuoFamily && !$0.isIPhoneDuoDualDisplay && $0.isReadyForLaunch })
        if let resolved {
            mode.persist(for: resolved.id)
        }
        return resolved
    }

    /// Schedules an automatic debounced Hot Reload when a workspace source file is saved by the Editor or AI Agent.
    func scheduleAutoHotReload(changedFilePath: String, source: String) {
        guard isAutoHotReloadEnabled else { return }
        let dock = PreviewDockService.shared
        guard dock.isVisible else { return }

        // Only auto-trigger native device hot reload when a device tab or active app runtime is open
        let isDeviceTabActive: Bool = {
            switch dock.selectedTab {
            case .ios, .android, .iOSPhysical, .androidPhysical:
                return true
            default:
                return applicationProcess?.isRunning == true || isEmbeddedAndroidActive || ServeSimService.shared.isActive
            }
        }()
        guard isDeviceTabActive, let project = project else { return }

        let ext = (changedFilePath as NSString).pathExtension.lowercased()
        let relevantExtensions: Set<String>
        switch project.runtime {
        case .flutter:
            relevantExtensions = ["dart", "yaml", "arb", "json", "glsl", "frag"]
        case .reactNative, .expo:
            relevantExtensions = ["js", "jsx", "ts", "tsx", "json", "css"]
        case .xcode:
            relevantExtensions = ["swift", "m", "mm", "h", "c", "cpp", "metal", "plist", "strings", "xcassets", "storyboard", "xib"]
        case .android:
            relevantExtensions = ["kt", "kts", "java", "xml", "gradle", "pro", "json"]
        case .unknown:
            return
        }
        guard relevantExtensions.contains(ext) else { return }

        autoHotReloadTask?.cancel()
        let debounceNs: UInt64 = (project.runtime == .flutter || project.runtime == .reactNative || project.runtime == .expo)
            ? 250_000_000
            : 650_000_000

        let fileName = (changedFilePath as NSString).lastPathComponent
        autoHotReloadTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: debounceNs)
            guard !Task.isCancelled, let self = self else { return }
            self.performHotReload(reason: "\(source): \(fileName)")
        }
    }

    func hotReloadCurrentProject() {
        performHotReload(reason: "Manual")
    }

    /// Universal App Hot Reload across Flutter, React Native, Expo, Xcode (iOS/macOS), and Android Gradle.
    func performHotReload(reason: String = "Manual") {
        let start = CFAbsoluteTimeGetCurrent()

        // 1. If Web tab is active and no native project is running, reload WebApp
        if PreviewDockService.shared.selectedTab == .web && project == nil {
            PreviewDockService.shared.reloadWeb()
            let ms = max(1, Int((CFAbsoluteTimeGetCurrent() - start) * 1000))
            lastHotReloadTimeMs = ms
            hotReloadVersion += 1
            statusMessage = "⚡ WebApp Hot Reloaded (\(reason)) in \(ms)ms."
            return
        }

        guard let project = project else {
            // Fallback: if viewing a Swift file in Editor, trigger SwiftUI Live Preview compilation
            PreviewDockService.shared.reloadWeb()
            statusMessage = "Triggered Preview reload (\(reason))."
            return
        }

        switch project.runtime {
        case .flutter:
            if applicationProcess?.isRunning == true, let input = applicationInputHandle {
                try? input.write(contentsOf: Data("r\n".utf8))
                let ms = max(1, Int((CFAbsoluteTimeGetCurrent() - start) * 1000))
                lastHotReloadTimeMs = ms
                hotReloadVersion += 1
                statusMessage = "⚡ Flutter Hot Reload (\(reason)) in \(ms)ms · v\(hotReloadVersion)"
            } else {
                statusMessage = "Starting Flutter runtime for Hot Reload..."
                Task { await runSelectedProject() }
            }

        case .reactNative, .expo:
            let label = project.runtime == .expo ? "Expo" : "React Native"
            var triggered = false
            if applicationProcess?.isRunning == true, let input = applicationInputHandle {
                try? input.write(contentsOf: Data("r\n".utf8))
                triggered = true
            }
            if let serial = embeddedAndroidSerial, let adb = try? androidTool("adb") {
                Task.detached(priority: .userInitiated) {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: adb)
                    proc.arguments = ["-s", serial, "shell", "input", "text", "rr"]
                    proc.standardOutput = FileHandle.nullDevice
                    proc.standardError = FileHandle.nullDevice
                    try? proc.run()
                }
                triggered = true
            }
            if triggered {
                let ms = max(1, Int((CFAbsoluteTimeGetCurrent() - start) * 1000))
                lastHotReloadTimeMs = ms
                hotReloadVersion += 1
                statusMessage = "⚡ \(label) Fast Refresh (\(reason)) in \(ms)ms · v\(hotReloadVersion)"
            } else {
                statusMessage = "Starting \(label) runtime for Hot Reload..."
                Task { await runSelectedProject() }
            }

        case .xcode, .android:
            guard !isHotReloading && !isWorking else { return }
            guard let targetDevice = resolveActiveDeviceForHotReload(for: project) else {
                statusMessage = "Select an active Simulator/Emulator target to Hot Reload \(project.runtime.rawValue)."
                return
            }
            isHotReloading = true
            let runtimeName = project.runtime == .xcode ? "Xcode" : "Android"
            statusMessage = "⚡ Incremental Hot Reloading \(runtimeName) (\(reason))..."

            Task { @MainActor in
                defer { self.isHotReloading = false }
                do {
                    try await self.run(project: project, on: targetDevice)
                    let ms = max(1, Int((CFAbsoluteTimeGetCurrent() - start) * 1000))
                    self.lastHotReloadTimeMs = ms
                    self.hotReloadVersion += 1
                    self.statusMessage = "⚡ \(runtimeName) Hot Reloaded on \(targetDevice.name) in \(ms)ms · v\(self.hotReloadVersion)"
                } catch {
                    self.statusMessage = "Hot Reload failed: \(error.localizedDescription)"
                    self.appendOutput("Hot Reload error: \(error.localizedDescription)")
                }
            }

        case .unknown:
            PreviewDockService.shared.reloadWeb()
            statusMessage = "Reloaded active preview (\(reason))."
        }
    }

    private func resolveActiveDeviceForHotReload(for project: GUIProjectDescriptor) -> RuntimeDevice? {
        if let id = selectedDeviceID, let match = devices.first(where: { $0.id == id }) {
            return match
        }
        if project.runtime == .xcode {
            if let bootedSim = devices.first(where: { $0.platform == .ios && $0.isBooted }) {
                return bootedSim
            }
            if let mac = devices.first(where: { $0.platform == .macOS }) {
                return mac
            }
        }
        if project.runtime == .android {
            if let serial = embeddedAndroidSerial {
                return RuntimeDevice(id: serial, name: selectedDevice?.name ?? "Android Device", platform: .android, state: "Device", runtime: "ADB")
            }
            if let androidDev = devices.first(where: { $0.platform == .android }) {
                return androidDev
            }
        }
        return devices.first
    }

    func stopEmbeddedAndroid(shutdownEmulator: Bool = false) {
        androidBootTask?.cancel()
        androidBootTask = nil
        androidConnectionTask?.cancel()
        androidConnectionTask = nil
        isWorking = false
        AndroidStreamService.shared.stopStreaming()
        stopAndroidMirrorTransport()
        stopAndroidInputChannel()
        let activeSerial = embeddedAndroidSerial
        embeddedAndroidImage = nil
        embeddedAndroidPixelSize = .zero
        embeddedAndroidSerial = nil
        isEmbeddedAndroidActive = false
        embeddedAndroidStatus = ""
        if shutdownEmulator {
            if let proc = deviceRuntimeProcess, proc.isRunning {
                proc.terminate()
            }
            deviceRuntimeProcess = nil
            if let serial = activeSerial, serial.hasPrefix("emulator-"), let adb = try? androidTool("adb") {
                Task.detached(priority: .utility) {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: adb)
                    proc.arguments = ["-s", serial, "emu", "kill"]
                    proc.standardOutput = FileHandle.nullDevice
                    proc.standardError = FileHandle.nullDevice
                    try? proc.run()
                    proc.waitUntilExit()
                }
            }
        }
    }

    func stopEmbeddedAppleSimulator(shutdownSimulator: Bool = true) {
        iosConnectionTask?.cancel()
        iosConnectionTask = nil
        showingEmbeddedAppleDock = false
        isWorking = false
        NativeSimulatorBridgeService.shared.stop()
        AppleSimulatorCaptureService.shared.stop()
        let activeSimID = ServeSimService.shared.activeDeviceID
        var idsToShutdown = microCodeBootedSimulatorIDs
        if let activeSimID {
            idsToShutdown.insert(activeSimID)
        }
        microCodeBootedSimulatorIDs.removeAll()
        Task {
            await ServeSimService.shared.stop()
        }
        if shutdownSimulator {
            Task.detached(priority: .utility) {
                let pkill = Process()
                pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
                pkill.arguments = ["-f", "simctl boot"]
                pkill.standardOutput = FileHandle.nullDevice
                pkill.standardError = FileHandle.nullDevice
                try? pkill.run()
                pkill.waitUntilExit()

                let simctl = Self.resolvedSimctlInvocation(["shutdown"])
                for simID in idsToShutdown {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: simctl.executable)
                    proc.arguments = simctl.prefixArgs + [simID]
                    proc.standardOutput = FileHandle.nullDevice
                    proc.standardError = FileHandle.nullDevice
                    try? proc.run()
                    proc.waitUntilExit()
                }
            }
        }
    }

    func sendEmbeddedAndroidTap(normalizedX: CGFloat, normalizedY: CGFloat) {
        guard let serial = embeddedAndroidSerial, embeddedAndroidPixelSize.width > 0, embeddedAndroidPixelSize.height > 0 else { return }
        let x = max(0, min(Int(embeddedAndroidPixelSize.width * normalizedX), Int(embeddedAndroidPixelSize.width - 1)))
        let y = max(0, min(Int(embeddedAndroidPixelSize.height * normalizedY), Int(embeddedAndroidPixelSize.height - 1)))
        sendAndroidInput(serial: serial, arguments: ["shell", "input", "tap", "\(x)", "\(y)"])
    }

    /// Sends a genuine touch swipe to the attached AVD/device.  Keeping this
    /// in normalized screen coordinates lets the native preview resize freely
    /// while the ADB input still lands on the correct real-device pixels.
    func sendEmbeddedAndroidSwipe(
        from start: CGPoint,
        to end: CGPoint,
        durationMilliseconds: Int = 110
    ) {
        guard let serial = embeddedAndroidSerial, embeddedAndroidPixelSize.width > 0, embeddedAndroidPixelSize.height > 0 else { return }
        let width = max(Int(embeddedAndroidPixelSize.width - 1), 1)
        let height = max(Int(embeddedAndroidPixelSize.height - 1), 1)
        func pixelPoint(_ point: CGPoint) -> (Int, Int) {
            (
                max(0, min(Int(point.x * CGFloat(width)), width)),
                max(0, min(Int(point.y * CGFloat(height)), height))
            )
        }
        let (startX, startY) = pixelPoint(start)
        let (endX, endY) = pixelPoint(end)
        sendAndroidInput(
            serial: serial,
            arguments: ["shell", "input", "swipe", "\(startX)", "\(startY)", "\(endX)", "\(endY)", "\(max(durationMilliseconds, 80))"]
        )
    }

    func sendEmbeddedAndroidKey(_ key: String) {
        if AndroidStreamService.shared.isStreaming, let keycode = Int(key) {
            AndroidStreamService.shared.sendKey(keycode)
            return
        }
        guard let serial = embeddedAndroidSerial else { return }
        sendAndroidInput(serial: serial, arguments: ["shell", "input", "keyevent", key])
    }

    func sendEmbeddedAndroidText(_ text: String) {
        guard !text.isEmpty else { return }
        if AndroidStreamService.shared.isStreaming {
            AndroidStreamService.shared.sendText(text)
            return
        }
        guard let serial = embeddedAndroidSerial else { return }
        // `input text` accepts %s for a literal space. The persistent ADB
        // shell quotes every argument below, so this can safely accept real
        // Mac keyboard input instead of silently dropping punctuation.
        let encoded = text
            .replacingOccurrences(of: " ", with: "%s")
            .replacingOccurrences(of: "\n", with: "%s")
        guard !encoded.isEmpty else { return }
        sendAndroidInput(serial: serial, arguments: ["shell", "input", "text", encoded])
    }

    /// Wheel/trackpad events are coalesced before crossing ADB. The old
    /// gesture waited for a drag to end, which is why scrolling felt delayed.
    func sendEmbeddedAndroidScroll(deltaY: CGFloat) {
        guard let serial = embeddedAndroidSerial,
              embeddedAndroidPixelSize.width > 0,
              embeddedAndroidPixelSize.height > 0,
              abs(deltaY) > 0.1 else { return }
        let now = Date()
        guard now.timeIntervalSince(lastAndroidScrollEvent) >= 0.045 else { return }
        lastAndroidScrollEvent = now
        let x = Int(embeddedAndroidPixelSize.width / 2)
        let centerY = Int(embeddedAndroidPixelSize.height / 2)
        // Android scrolling is a finger swipe. A positive macOS delta means
        // moving content down, therefore the virtual finger travels down too.
        let distance = max(-560, min(560, Int(deltaY * 9)))
        guard abs(distance) > 3 else { return }
        let startY = max(40, min(centerY - distance / 2, Int(embeddedAndroidPixelSize.height) - 40))
        let endY = max(40, min(centerY + distance / 2, Int(embeddedAndroidPixelSize.height) - 40))
        sendAndroidInput(serial: serial, arguments: ["shell", "input", "swipe", "\(x)", "\(startY)", "\(x)", "\(endY)", "45"])
    }

    private func startAndroidMirror(serial: String, deviceName: String) {
        stopAndroidMirrorTransport()
        stopAndroidInputChannel()
        embeddedAndroidSerial = serial
        isEmbeddedAndroidActive = true
        embeddedAndroidStatus = "Connecting live display to \(deviceName)…"
        
        // Resolve official skin & layout geometry from the user's attached Android device / AVD
        updateActiveAndroidSkin()
        
        androidConnectionTask?.cancel()
        androidConnectionTask = Task { [weak self] in
            guard let self else { return }
            if Task.isCancelled { return }
            
            // Check device state via ADB
            if let adb = try? self.androidTool("adb") {
                if let check = try? await self.command(adb, ["-s", serial, "get-state"], directory: nil) {
                    if Task.isCancelled { return }
                    var st = check.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    if st == "offline" {
                        _ = try? await self.command(adb, ["-s", serial, "reconnect", "offline"], directory: nil)
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        if let recheck = try? await self.command(adb, ["-s", serial, "get-state"], directory: nil) {
                            st = recheck.output.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                    }
                    if st != "device" {
                        await MainActor.run {
                            guard !Task.isCancelled else { return }
                            self.embeddedAndroidStatus = "Device \(serial) is \(st). Click Attach / Retry."
                        }
                        return
                    }
                }
            }
            if Task.isCancelled { return }
            
            // 1. High-speed 60 FPS Metal GPU streaming via VideoToolbox H.264
            await AndroidStreamService.shared.startStreaming(serial: serial)
            if Task.isCancelled { return }
            if AndroidStreamService.shared.isStreaming {
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    self.embeddedAndroidStatus = "Live (60 FPS Native GPU)"
                }
                
                // Watchdog: If no frames decode within 3.5s, fall back to screencap
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                if Task.isCancelled { return }
                let hasFrame = await MainActor.run {
                    self.embeddedAndroidImage != nil ||
                    AndroidStreamService.shared.hasReceivedFirstFrame ||
                    AndroidStreamService.shared.latestPixelBuffer != nil
                }
                if !hasFrame && !Task.isCancelled {
                    print("[DeviceRuntime] Video stream idle after 3.5s; initiating native screencap fallback...")
                    await MainActor.run {
                        guard !Task.isCancelled else { return }
                        AndroidStreamService.shared.stopStreaming()
                        self.startAndroidScreencapFallback(serial: serial, deviceName: deviceName)
                    }
                }
            } else if !Task.isCancelled {
                // 2. Compatibility fallback: ADB screencap loop
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    self.startAndroidScreencapFallback(serial: serial, deviceName: deviceName)
                }
            }
        }
    }

    private func startAndroidScreencapFallback(serial: String, deviceName: String) {
        if androidMirrorProcess?.isRunning == true {
            androidMirrorProcess?.terminate()
            androidMirrorProcess = nil
        }
        startAndroidInputChannel(serial: serial)
        embeddedAndroidStatus = "Connecting live display to \(deviceName)…"
        do {
            let adb = try androidTool("adb")
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: adb)
            process.arguments = ["-s", serial, "exec-out", "sh", "-c", "while true; do screencap -p; sleep 0.08; done"]
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            androidMirrorProcess = process
            let readHandle = output.fileHandleForReading
            androidMirrorReadHandle = readHandle
            readHandle.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil; return } // EOF: stop, or the handler spins at 100% CPU
                guard !data.isEmpty else { return }
                Task { @MainActor [weak self] in
                    self?.consumeAndroidMirrorBytes(data)
                }
            }
            process.terminationHandler = { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.androidMirrorProcess === process else { return }
                    self.androidMirrorReadHandle?.readabilityHandler = nil
                    self.androidMirrorReadHandle = nil
                    self.androidMirrorProcess = nil
                    self.embeddedAndroidStatus = "Display stream stopped — click Attach / Retry."
                }
            }
        } catch {
            embeddedAndroidStatus = "Could not start the Android display stream: \(error.localizedDescription)"
        }
    }

    private func sendAndroidInput(serial: String, arguments: [String]) {
        if serial == androidInputSerial,
           androidInputProcess?.isRunning == true,
           let handle = androidInputHandle,
           arguments.first == "shell" {
            // Quote each value before it enters the persistent authenticated
            // ADB shell. This keeps keyboard text safe while preserving the
            // no-process-launch fast path for taps, keys and trackpad scroll.
            let command = arguments.dropFirst().map(Self.shellQuote).joined(separator: " ") + "\n"
            try? handle.write(contentsOf: Data(command.utf8))
            return
        }
        Task { [weak self] in
            guard let self, let adb = try? self.androidTool("adb") else { return }
            _ = try? await self.command(adb, ["-s", serial] + arguments, directory: nil)
        }
    }

    private nonisolated static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    private static let pngEndMarker = Data([0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82])

    private func consumeAndroidMirrorBytes(_ data: Data) {
        // Search only the newly arrived bytes (plus a marker-length overlap) instead of the whole accumulated frame on every
        // chunk: the old full-buffer scan cost 4.8 / 19 / 64 ms per 1 / 2 / 4 MB frame on the main actor (now ~1 / 1.2 / 2.4 ms).
        let overlap = Self.pngEndMarker.count - 1
        let searchStart = max(androidPNGBuffer.startIndex, androidPNGBuffer.endIndex - overlap)
        androidPNGBuffer.append(data)
        var from = searchStart
        while from < androidPNGBuffer.endIndex,
              let end = androidPNGBuffer.range(of: Self.pngEndMarker, options: [], in: from..<androidPNGBuffer.endIndex) {
            let endIndex = end.upperBound
            let rawFrame = androidPNGBuffer.prefix(upTo: endIndex)
            androidPNGBuffer.removeSubrange(..<endIndex)
            from = androidPNGBuffer.startIndex
            guard let start = rawFrame.range(of: Self.pngSignature) else { continue }
            enqueueAndroidFrame(Data(rawFrame[start.lowerBound..<rawFrame.endIndex]))
        }
        // A bad/incomplete stream must never grow the IDE's RAM indefinitely.
        if androidPNGBuffer.count > 16 * 1_024 * 1_024 {
            androidPNGBuffer.removeAll(keepingCapacity: true)
        }
    }

    private func enqueueAndroidFrame(_ data: Data) {
        pendingAndroidFrame = data
        decodeNextAndroidFrameIfNeeded()
    }

    private struct SendableAndroidPreviewFrame: Sendable {
        let cgImage: CGImage
        let thumbWidth: Int
        let thumbHeight: Int
        let sourceSize: CGSize
    }

    private func decodeNextAndroidFrameIfNeeded() {
        guard !isDecodingAndroidFrame, let data = pendingAndroidFrame else { return }
        pendingAndroidFrame = nil
        isDecodingAndroidFrame = true
        Task { [weak self] in
            let capture = await Task.detached(priority: .userInitiated) {
                Self.makeAndroidPreview(from: data)
            }.value
            guard let self else { return }
            isDecodingAndroidFrame = false
            if let capture {
                embeddedAndroidImage = NSImage(
                    cgImage: capture.cgImage,
                    size: NSSize(width: capture.thumbWidth, height: capture.thumbHeight)
                )
                embeddedAndroidPixelSize = capture.sourceSize
                embeddedAndroidStatus = "Live · \(Int(capture.sourceSize.width)) × \(Int(capture.sourceSize.height))"
            }
            decodeNextAndroidFrameIfNeeded()
        }
    }

    private func stopAndroidMirrorTransport() {
        AndroidStreamService.shared.stopStreaming()
        androidMirrorReadHandle?.readabilityHandler = nil
        try? androidMirrorReadHandle?.close()
        androidMirrorReadHandle = nil
        if let proc = androidMirrorProcess, proc.isRunning {
            proc.terminate()
            kill(proc.processIdentifier, SIGKILL)
        }
        androidMirrorProcess = nil
        androidPNGBuffer.removeAll(keepingCapacity: false)
        pendingAndroidFrame = nil
        isDecodingAndroidFrame = false
    }

    private func startAndroidInputChannel(serial: String) {
        guard androidInputSerial != serial || androidInputProcess?.isRunning != true else { return }
        stopAndroidInputChannel()
        guard let adb = try? androidTool("adb") else { return }
        let process = Process()
        let input = Pipe()
        process.executableURL = URL(fileURLWithPath: adb)
        process.arguments = ["-s", serial, "shell"]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            androidInputProcess = process
            androidInputHandle = input.fileHandleForWriting
            androidInputSerial = serial
        } catch {
            appendOutput("Android input channel unavailable: \(error.localizedDescription)")
        }
    }

    private func stopAndroidInputChannel() {
        try? androidInputHandle?.close()
        androidInputHandle = nil
        if androidInputProcess?.isRunning == true { androidInputProcess?.terminate() }
        androidInputProcess = nil
        androidInputSerial = nil
    }

    private nonisolated static func makeAndroidPreview(from data: Data) -> SendableAndroidPreviewFrame? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat,
              width > 0, height > 0 else { return nil }

        // The dock is only a few hundred points wide. 960 px keeps text sharp
        // while materially reducing ImageIO decode work during a fast scroll.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 960,
            kCGImageSourceShouldCacheImmediately: false
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return SendableAndroidPreviewFrame(
            cgImage: image,
            thumbWidth: image.width,
            thumbHeight: image.height,
            sourceSize: CGSize(width: width, height: height)
        )
    }

    /// Starts the real platform runtime. Errors propagate to Build & Run so a
    /// failed boot can never be mistaken for a successful deployment.
    private func startDevice(_ device: RuntimeDevice) async throws {
        guard device.isReadyForLaunch else {
            throw ToolBoxError.executionFailed(device.preflightMessage ?? "This device did not pass its launch preflight.")
        }
        switch device.platform {
        case .ios:
            if device.isPhysicalAppleDevice {
                statusMessage = "Physical Apple device is paired and ready: \(device.name)."
                return
            }
            try Task.checkCancellation()
            if !device.isBooted {
                microCodeBootedSimulatorIDs.insert(device.id)
            }
            do {
                _ = try await simctlCommand(["boot", device.id], timeoutSeconds: 30.0)
            } catch {
                if !error.localizedDescription.localizedCaseInsensitiveContains("current state: Booted") {
                    throw error
                }
            }
            try Task.checkCancellation()
            // `boot` was already requested above. Monitor boot completion WITHOUT `-b`
            // because passing `-b` after `simctl boot` can remain blocked on Xcode 27+
            // even after the simulator reaches the Booted state.
            do {
                _ = try await simctlCommand(["bootstatus", device.id], timeoutSeconds: 60.0)
            } catch {
                let liveSimulators = await listAppleSimulators()
                guard liveSimulators.contains(where: { $0.id == device.id && $0.isBooted }) else {
                    throw error
                }
            }
            try Task.checkCancellation()
            statusMessage = "\(device.previewTitle) is ready: \(device.name)."
        case .android:
            if device.id.hasPrefix("avd:") {
                let avdName = String(device.id.dropFirst(4))
                if let _ = await attachedAndroidSerial(named: avdName) {
                    statusMessage = "Android Emulator is already running: \(device.name)."
                    return
                }
                if let _ = await firstAttachedEmulatorSerial() {
                    statusMessage = "Android Emulator is already running: \(device.name)."
                    return
                }
                if isEmulatorProcessRunning(avdName: avdName) {
                    statusMessage = "Android Emulator is starting: \(device.name)..."
                    return
                }
                cleanStaleAVDLocks(avdName: avdName)
                let emulator = try androidTool("emulator")
                if deviceRuntimeProcess?.isRunning != true {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: emulator)
                    // Launch emulator with native window visible and sane 2048 MB guest RAM cap so QEMU never balloons MicroCode's macOS Coalition to 5+ GB
                    let configuredRAM = UserDefaults.standard.integer(forKey: "microcode.androidEmulatorMemoryMB")
                    let guestMemoryMB = String(configuredRAM >= 1536 ? configuredRAM : 2048)
                    process.arguments = ["-avd", avdName, "-memory", guestMemoryMB, "-no-audio", "-no-boot-anim", "-no-metrics", "-crash-report-mode", "disabled", "-gpu", "host", "-cores", "4", "-netdelay", "none", "-netspeed", "full"]
                    process.standardOutput = FileHandle.nullDevice
                    process.standardError = FileHandle.nullDevice
                    try process.run()
                    deviceRuntimeProcess = process
                    try await Task.sleep(nanoseconds: 800_000_000)
                    guard process.isRunning else {
                        deviceRuntimeProcess = nil
                        throw ToolBoxError.executionFailed("Android Emulator stopped before startup. Check free disk space for this AVD, or create/move the AVD to your configured external SSD location.")
                    }
                }
                statusMessage = "Starting Android Emulator: \(device.name). Build & Run will wait until ADB reports it ready."
            } else {
                statusMessage = "\(device.name) is ready through ADB."
            }
        case .macOS:
            statusMessage = "My Mac is ready."
        }
    }

    private func run(project: GUIProjectDescriptor, on device: RuntimeDevice) async throws {
        isWorking = true; defer { isWorking = false }
        if !device.isBooted && device.platform != .macOS { try await startDevice(device) }
        var readyDevice = device
        if device.platform == .android {
            let serial = try await readyAndroidSerial(for: device)
            readyDevice = RuntimeDevice(id: serial, name: device.name, platform: .android, state: "Device", runtime: "ADB")
        }
        switch project.runtime {
        case .xcode: try await runXcode(project, device: readyDevice)
        case .android: try await runAndroid(project, device: readyDevice)
        case .flutter: try await runFlutter(project, device: readyDevice)
        case .reactNative, .expo: try await runReactNative(project, device: readyDevice)
        case .unknown: throw ToolBoxError.executionFailed("No supported GUI runtime detected.")
        }
    }

    private func runXcode(_ project: GUIProjectDescriptor, device: RuntimeDevice) async throws {
        guard let container = project.xcodeContainer else { throw ToolBoxError.executionFailed("No Xcode project or workspace found.") }
        let projectKey = project.root.standardizedFileURL.path
        let scheme: String
        if let selected = selectedScheme, !selected.isEmpty {
            scheme = selected
        } else if let cached = cachedXcodeScheme[projectKey] {
            scheme = cached
        } else {
            let resolved = try await xcodeScheme(project)
            cachedXcodeScheme[projectKey] = resolved
            scheme = resolved
        }

        var base = container.pathExtension == "xcworkspace" ? ["-workspace", container.path] : ["-project", container.path]
        base += ["-scheme", scheme]
        if device.platform == .ios { base += ["-destination", "id=\(device.id)"] }
        if device.platform == .macOS { base += ["-destination", "platform=macOS"] }
        if device.isPhysicalAppleDevice {
            let defaults = UserDefaults.standard
            if defaults.bool(forKey: Self.xcodeAllowProvisioningUpdatesKey) {
                base += ["-allowProvisioningUpdates"]
            }
            let team = (defaults.string(forKey: Self.xcodeDevelopmentTeamKey) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil {
                base += ["DEVELOPMENT_TEAM=\(team)"]
            }
        }
        base += ["build"]
        let result: CommandResult
        do {
            // Signing, dependency resolution and a cold build routinely exceed
            // the 30 second default used for short device queries.
            result = try await command("/usr/bin/xcodebuild", base, directory: project.root, timeoutSeconds: 1_800)
        } catch {
            throw classifyDeviceFailure(error, device: device)
        }
        appendOutput(result.output)

        let settingsKey = "\(projectKey)::\(scheme)::\(device.id)"
        let settings: [String: String]
        if let cached = cachedXcodeBuildSettings[settingsKey],
           let targetDir = cached["TARGET_BUILD_DIR"],
           let wrapper = cached["WRAPPER_NAME"],
           FileManager.default.fileExists(atPath: URL(fileURLWithPath: targetDir).appendingPathComponent(wrapper).path) {
            settings = cached
        } else {
            let fetched = try await xcodeBuildSettings(project, scheme: scheme, device: device)
            cachedXcodeBuildSettings[settingsKey] = fetched
            settings = fetched
        }

        guard let targetDir = settings["TARGET_BUILD_DIR"], let wrapper = settings["WRAPPER_NAME"] else {
            throw ToolBoxError.executionFailed("Xcode built successfully but MicroCode could not determine the app bundle path.")
        }
        let appURL = URL(fileURLWithPath: targetDir).appendingPathComponent(wrapper)
        guard FileManager.default.fileExists(atPath: appURL.path) else {
            throw ToolBoxError.executionFailed("Xcode built successfully but app bundle was not found at \(appURL.path).")
        }
        if device.platform == .ios {
            guard let bundleID = settings["PRODUCT_BUNDLE_IDENTIFIER"], !bundleID.isEmpty else {
                throw ToolBoxError.executionFailed("The Xcode target has no PRODUCT_BUNDLE_IDENTIFIER.")
            }
            let launched: CommandResult
            if device.isPhysicalAppleDevice {
                do {
                    let installed = try await command("/usr/bin/xcrun", ["devicectl", "device", "install", "app", "--device", device.id, appURL.path], directory: project.root, timeoutSeconds: 300)
                    appendOutput(installed.output)
                    launched = try await command("/usr/bin/xcrun", ["devicectl", "device", "process", "launch", "--device", device.id, "--terminate-existing", bundleID], directory: project.root, timeoutSeconds: 120)
                } catch {
                    throw classifyDeviceFailure(error, device: device)
                }
            } else {
                _ = try await simctlCommand(["install", device.id, appURL.path], directory: project.root)
                launched = try await simctlCommand(["launch", "--terminate-running-process", device.id, bundleID], directory: project.root)
            }
            appendOutput(launched.output)
            statusMessage = "Installed and launched \(scheme) on \(device.isPhysicalAppleDevice ? "physical device" : device.previewTitle): \(device.name)."
        } else {
            _ = try await command("/usr/bin/open", ["-n", appURL.path], directory: project.root)
            statusMessage = "Launched \(scheme) on My Mac."
        }
    }

    /// Scans xcodebuild/devicectl diagnostic lines for well-known physical-device
    /// failure causes and returns a short, actionable message, or nil when unrecognised.
    /// Restricts matching to diagnostic lines and specific phrases/codes so source
    /// filenames or identifiers containing words like "trust" or "unlock" never misclassify.
    nonisolated static func friendlyDeviceFailure(from output: String) -> String? {
        let diagnosticMarkers = [
            "error:", "warning:", "nserror", "coredeviceerror", "dtdevicekit",
            "amdevice", "0xe800", "code=", "failure reason", "recovery suggestion",
            "unable to install", "unable to launch", "inaccessible", "no profiles for",
            "provisioning profile", "requires a development team", "not registered",
            "timed out", "devicectl", "lockdownd", "mobileimagemounter"
        ]
        let compilerNoisePrefixes = [
            "compileswift ", "compilec ", "swift-frontend ", "ld ", "builtin-", "cd /", "export "
        ]
        let diagnosticLines: [String] = output
            .split(whereSeparator: \.isNewline)
            .compactMap { rawLine in
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces).lowercased()
                guard !trimmed.isEmpty else { return nil }
                if compilerNoisePrefixes.contains(where: { trimmed.hasPrefix($0) }) && !trimmed.contains("error:") {
                    return nil
                }
                guard diagnosticMarkers.contains(where: { trimmed.contains($0) }) else { return nil }
                return trimmed
            }
        let text = diagnosticLines.isEmpty ? "" : diagnosticLines.joined(separator: "\n")
        guard !text.isEmpty else { return nil }
        func has(_ needles: String...) -> Bool { needles.contains { text.contains($0) } }
        let signingHint = " Enable automatic signing updates with `defaults write com.dotmini.microcode microcode.xcode.allowProvisioningUpdates -bool YES` and/or set `microcode.xcode.developmentTeam` to your 10-character Team ID, and sign in to Xcode > Settings > Accounts."
        if has(
            "device is locked", "iphone is locked", "ipad is locked", "locked and cannot",
            "unlock the device", "please unlock", "devicelocked", "0xe8000015", "0xe80000e2",
            "mobileimagemounterdevicelocked", "is currently locked"
        ) {
            return "The device is locked. Unlock the iPhone/iPad and keep it awake, then run again."
        }
        if has("developer mode is disabled", "developer mode disabled", "enable developer mode", "requires developer mode", "0xe80000ef") {
            return "Developer Mode is disabled on the device. Enable it in Settings > Privacy & Security > Developer Mode, restart the device, then run again."
        }
        if has(
            "untrusted developer", "has not been explicitly trusted", "verify the developer app certificate",
            "developer app certificate is not trusted", "profile has not been explicitly trusted",
            "invalid hostid", "0xe8008015", "0xe8000087", "pair with the device"
        ) {
            return "The device does not trust this Mac or the developer profile. Tap Trust on the device, or approve the developer under Settings > General > VPN & Device Management, then run again."
        }
        if has(
            "not registered in your developer account", "not registered in your account",
            "register the device", "none of the valid provisioning profiles allowed the specified device"
        ) {
            return "The device is not registered in your Apple Developer team." + signingHint
        }
        if has("requires a development team", "no profiles for", "no provisioning profile", "requires a provisioning profile", "provisioning profile \"") {
            return "Code signing failed: no development team or provisioning profile is available for this app." + signingHint
        }
        if has("certificate has expired", "provisioning profile has expired", "signing certificate has expired", "0xe8008011") {
            return "A signing certificate or provisioning profile has expired." + signingHint
        }
        if has("device is unavailable", "device is not connected", "no devices matched", "connection to the device was lost", "device was disconnected", "timed out waiting for device") {
            return "The device is unavailable or not connected. Reconnect it by USB (or pair it in Xcode), unlock it, and confirm it appears in `list_devices`."
        }
        return nil
    }

    /// Converts a failed xcodebuild/devicectl invocation into an actionable
    /// error for physical devices; other errors pass through unchanged.
    private func classifyDeviceFailure(_ error: Error, device: RuntimeDevice) -> Error {
        guard device.isPhysicalAppleDevice else { return error }
        let raw: String
        if case ToolBoxError.executionFailed(let message) = error { raw = message } else { raw = error.localizedDescription }
        guard let friendly = Self.friendlyDeviceFailure(from: raw) else { return error }
        lastFriendlyFailure = friendly
        statusMessage = friendly
        return ToolBoxError.executionFailed(friendly + "\n\n" + String(raw.suffix(1_500)))
    }

    private func runAndroid(_ project: GUIProjectDescriptor, device: RuntimeDevice) async throws {
        guard device.platform == .android else { throw ToolBoxError.executionFailed("Choose an Android target for this project.") }
        let serial = try await readyAndroidSerial(for: device)
        let gradle = FileManager.default.fileExists(atPath: project.root.appendingPathComponent("gradlew").path) ? "./gradlew" : "gradle"
        // Use --no-daemon and a 1536m JVM heap cap so Gradle does not leave a 1.2+ GB background Java daemon inside MicroCode's process coalition
        let result = try await command(gradle, ["installDebug", "--no-daemon", "-Dorg.gradle.jvmargs=-Xmx1536m -XX:MaxMetaspaceSize=512m"], directory: project.root)
        appendOutput(result.output)
        guard let applicationID = androidApplicationID(project.root) else {
            statusMessage = "Installed debug build on \(device.name). Add an applicationId to launch it automatically."
            return
        }
        let adb = try androidTool("adb")
        _ = try? await command(adb, ["-s", serial, "shell", "am", "force-stop", applicationID], directory: project.root)
        let launched = try await command(adb, ["-s", serial, "shell", "monkey", "-p", applicationID, "-c", "android.intent.category.LAUNCHER", "1"], directory: project.root)
        appendOutput(launched.output)
        statusMessage = "Installed and launched \(applicationID) on \(device.name)."
    }

    private func runFlutter(_ project: GUIProjectDescriptor, device: RuntimeDevice) async throws {
        guard device.platform != .macOS else { throw ToolBoxError.executionFailed("Choose an iOS or Android target for Flutter.") }
        try requireMobileAppleSimulator(device, technology: "Flutter")
        try launchLongRunning("/usr/bin/env", ["flutter", "run", "-d", device.id], directory: project.root)
        statusMessage = "Flutter is running on \(device.name)."
    }

    private func runReactNative(_ project: GUIProjectDescriptor, device: RuntimeDevice) async throws {
        let isExpo = project.runtime == .expo
        try requireMobileAppleSimulator(device, technology: isExpo ? "Expo" : "React Native")
        let args: [String]
        switch device.platform {
        case .ios:
            args = isExpo ? ["npx", "expo", "run:ios", "--device", device.name] : ["npx", "react-native", "run-ios", "--udid", device.id]
        case .android:
            args = isExpo ? ["npx", "expo", "run:android", "--device", device.id] : ["npx", "react-native", "run-android", "--deviceId", device.id]
        case .macOS:
            throw ToolBoxError.executionFailed("React Native requires an iOS or Android target.")
        }
        try launchLongRunning("/usr/bin/env", args, directory: project.root)
        statusMessage = "\(isExpo ? "Expo" : "React Native") is running on \(device.name)."
    }

    private func requireMobileAppleSimulator(_ device: RuntimeDevice, technology: String) throws {
        guard let family = device.appleSimulatorFamily, !family.isMobile else { return }
        throw ToolBoxError.executionFailed("\(technology) can run on iPhone and iPad simulators. \(family.previewTitle) remains available for interactive Preview; build a native Xcode target to deploy to it.")
    }

    private func listAppleSimulators(allowAutoSeed: Bool = true) async -> [RuntimeDevice] {
        struct Response: Decodable { let devices: [String: [Device]] }
        struct Device: Decodable {
            let name: String
            let udid: String
            let state: String
            let isAvailable: Bool?
            let deviceTypeIdentifier: String?
            let dataPath: String?
        }
        await Task.detached(priority: .utility) {
            Self.reconcileCoreSimulatorStorage()
            Self.ensureHeadlessIPhoneDuoProfilesInstalled()
        }.value

        let discoveredCatalog = await discoverAppleMachineModels()
        if !discoveredCatalog.isEmpty {
            self.detectedAppleModels = discoveredCatalog
        }

        guard let result = try? await simctlCommand(["list", "devices", "available", "-j"]),
              let response = try? JSONDecoder().decode(Response.self, from: Data(result.output.utf8)) else { return [] }
        let storagePreflight = Self.appleSimulatorStoragePreflight()
        var mapped: [RuntimeDevice] = response.devices.flatMap { runtime, list in
            list.filter { $0.isAvailable ?? true }.map { item in
                let dataExists = item.dataPath.map { FileManager.default.fileExists(atPath: $0) } ?? true
                let isReady = storagePreflight.isReady && (dataExists || storagePreflight.brokenVolume == nil)
                let preflight = isReady ? nil : storagePreflight.message
                return RuntimeDevice(
                    id: item.udid,
                    name: item.name,
                    platform: .ios,
                    state: isReady ? item.state : "Volume Offline",
                    runtime: runtime.replacingOccurrences(of: "com.apple.CoreSimulator.SimRuntime.", with: ""),
                    isReadyForLaunch: isReady,
                    preflightMessage: preflight,
                    kind: .simulator,
                    deviceTypeIdentifier: item.deviceTypeIdentifier
                )
            }
        }

        // If the active Devices directory only has iPhone Duo (e.g. fresh LocalFallback or
        // restricted beta runtime), automatically seed a rich lineup of classic + modern
        // iPhone & iPad simulators detected directly on this Mac so all standard models
        // are immediately selectable alongside iPhone Duo.
        let nonDuoReadyCount = mapped.filter { !$0.isIPhoneDuoFamily && $0.isReadyForLaunch }.count
        if allowAutoSeed && storagePreflight.isReady && nonDuoReadyCount < 6 && !discoveredCatalog.isEmpty {
            let seededAny = await seedDefaultDetectedSimulators(existing: mapped, catalog: discoveredCatalog)
            if seededAny {
                mapped = await listAppleSimulators(allowAutoSeed: false)
            }
        }

        // Remove redundant stock dual-display iPhone Duo rows from UI listings when headless Folded/Unfolded exist
        let hasHeadlessDuo = mapped.contains { $0.isIPhoneDuoFoldedVariant || $0.isIPhoneDuoUnfoldedVariant }
        let filtered = hasHeadlessDuo ? mapped.filter { !$0.isIPhoneDuoDualDisplay } : mapped

        // Sort booted first, then crash-free single-display iPhone Duo (Folded / Unfolded), then newest iPhones & iPads
        let catalogRank: [String: Int] = Dictionary(
            uniqueKeysWithValues: discoveredCatalog.enumerated().map { ($0.element.name.lowercased(), $0.offset) }
        )
        return filtered.sorted { lhs, rhs in
            if lhs.isBooted != rhs.isBooted { return lhs.isBooted }
            let lhsHeadlessDuo = lhs.isIPhoneDuoFoldedVariant || lhs.isIPhoneDuoUnfoldedVariant
            let rhsHeadlessDuo = rhs.isIPhoneDuoFoldedVariant || rhs.isIPhoneDuoUnfoldedVariant
            if lhsHeadlessDuo != rhsHeadlessDuo { return lhsHeadlessDuo }
            if lhs.isIPhoneDuoFamily != rhs.isIPhoneDuoFamily { return lhs.isIPhoneDuoFamily }
            if lhs.appleSimulatorFamily != rhs.appleSimulatorFamily {
                let order = AppleSimulatorFamily.previewOrder
                let lIdx = lhs.appleSimulatorFamily.flatMap(order.firstIndex(of:)) ?? order.count
                let rIdx = rhs.appleSimulatorFamily.flatMap(order.firstIndex(of:)) ?? order.count
                if lIdx != rIdx { return lIdx < rIdx }
            }
            let lRank = catalogRank[lhs.name.lowercased()] ?? Int.max
            let rRank = catalogRank[rhs.name.lowercased()] ?? Int.max
            if lRank != rRank { return lRank < rRank }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// Dynamically discovers all SimDeviceTypes and SimRuntimes installed on the user's Mac.
    private func discoverAppleMachineModels() async -> [DetectedAppleSimulatorModel] {
        struct DeviceTypesResponse: Decodable {
            struct Item: Decodable {
                let name: String
                let identifier: String
                let bundlePath: String?
                let productFamily: String?
                let modelIdentifier: String?
            }
            let devicetypes: [Item]
        }
        struct RuntimesResponse: Decodable {
            struct SupportedType: Decodable {
                let identifier: String
            }
            struct RuntimeItem: Decodable {
                let identifier: String
                let name: String
                let version: String?
                let platform: String?
                let isAvailable: Bool?
                let bundlePath: String?
                let supportedDeviceTypes: [SupportedType]?
            }
            let runtimes: [RuntimeItem]
        }

        async let dtCall = try? simctlCommand(["list", "devicetypes", "-j"], timeoutSeconds: 12.0)
        async let rtCall = try? simctlCommand(["list", "runtimes", "-j"], timeoutSeconds: 12.0)
        guard let dtRes = await dtCall,
              let rtRes = await rtCall,
              let dtDecoded = try? JSONDecoder().decode(DeviceTypesResponse.self, from: Data(dtRes.output.utf8)),
              let rtDecoded = try? JSONDecoder().decode(RuntimesResponse.self, from: Data(rtRes.output.utf8)) else {
            return []
        }

        let availableRuntimes = rtDecoded.runtimes.filter { $0.isAvailable ?? true }
        guard !availableRuntimes.isEmpty else { return [] }

        struct RuntimeContext {
            let identifier: String
            let name: String
            let platform: String
            let supportedIDs: Set<String>
            let restrictedAliases: [String]
        }

        let contexts: [RuntimeContext] = availableRuntimes.map { rt in
            var restricted: [String] = []
            if let bp = rt.bundlePath {
                let profPath = bp + "/Contents/Resources/profile.plist"
                if let dict = NSDictionary(contentsOfFile: profPath),
                   let aliases = dict["restrictedToDeviceTypes"] as? [String] {
                    restricted = aliases
                }
            }
            return RuntimeContext(
                identifier: rt.identifier,
                name: rt.name,
                platform: (rt.platform ?? "iOS").lowercased(),
                supportedIDs: Set((rt.supportedDeviceTypes ?? []).map(\.identifier)),
                restrictedAliases: restricted
            )
        }

        // Pick newest runtime per platform (simctl lists newest or sort by version descending)
        func preferredRuntime(forPlatformKey key: String) -> RuntimeContext? {
            contexts
                .filter { $0.platform == key }
                .sorted { $0.identifier.localizedStandardCompare($1.identifier) == .orderedDescending }
                .first
        }

        let iosRuntime = preferredRuntime(forPlatformKey: "ios")
        let watchRuntime = preferredRuntime(forPlatformKey: "watchos")
        let tvRuntime = preferredRuntime(forPlatformKey: "tvos")
        let visionRuntime = preferredRuntime(forPlatformKey: "xros") ?? preferredRuntime(forPlatformKey: "visionos")

        var seenNames = Set<String>()
        var models: [DetectedAppleSimulatorModel] = []

        for dt in dtDecoded.devicetypes {
            if dt.identifier.contains(".MicroCode.") { continue }
            if dt.identifier.hasSuffix("-Folded") || dt.identifier.hasSuffix("-Unfolded") { continue }
            if dt.name.contains("(Folded)") || dt.name.contains("(Unfolded)") { continue }
            guard let bundlePath = dt.bundlePath, FileManager.default.fileExists(atPath: bundlePath) else { continue }

            let familyRaw = dt.productFamily ?? (dt.name.contains("iPad") ? "iPad" : "iPhone")
            let familyLower = familyRaw.lowercased()
            if familyLower.contains("ipod") { continue }

            let targetRuntime: RuntimeContext?
            if familyLower.contains("watch") {
                targetRuntime = watchRuntime
            } else if familyLower.contains("tv") {
                targetRuntime = tvRuntime
            } else if familyLower.contains("vision") {
                targetRuntime = visionRuntime
            } else {
                targetRuntime = iosRuntime
            }
            guard let rt = targetRuntime else { continue }

            // Clean RAM-tier suffix duplicates (e.g. prefer "iPad Pro 13-inch (M5)" once instead of 8GB + 16GB clones)
            let cleanName = dt.name
                .replacingOccurrences(of: " (16GB)", with: "")
                .replacingOccurrences(of: " (12GB)", with: "")
                .replacingOccurrences(of: " (8GB)", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let dedupKey = "\(familyLower)::\(cleanName.lowercased())"
            guard !seenNames.contains(dedupKey) else { continue }
            seenNames.insert(dedupKey)

            let nativelySupported = rt.supportedIDs.contains(dt.identifier)
            // Only offer non-native models when we know the runtime's restrictedToDeviceTypes alias so bridging is guaranteed to succeed
            guard nativelySupported || !rt.restrictedAliases.isEmpty else { continue }

            models.append(DetectedAppleSimulatorModel(
                id: dt.identifier,
                name: cleanName,
                productFamily: familyRaw,
                bundlePath: bundlePath,
                modelIdentifier: dt.modelIdentifier,
                runtimeIdentifier: rt.identifier,
                runtimeName: rt.name,
                restrictedAliases: rt.restrictedAliases,
                isNativelySupportedByRuntime: nativelySupported
            ))
        }

        return models
    }

    /// Seeds a curated set of flagship + classic iPhone & iPad simulators detected on the user's Mac
    /// whenever the active CoreSimulator `Devices` directory has fewer than 6 non-Duo simulators.
    private func seedDefaultDetectedSimulators(
        existing: [RuntimeDevice],
        catalog: [DetectedAppleSimulatorModel]
    ) async -> Bool {
        let existingNames = Set(existing.map { $0.name.lowercased() })

        let nonDuoIPhones = catalog.filter { $0.family == .iPhone && !$0.isIPhoneDuo }
        let iPads = catalog.filter { $0.family == .iPad }

        var desired: [DetectedAppleSimulatorModel] = []
        // 1. Top 6 modern iPhones detected on this Mac (e.g. iPhone 18 Pro/Max, iPhone 17 Pro/Max, iPhone Air, iPhone 17)
        for model in nonDuoIPhones.prefix(6) where !desired.contains(model) {
            desired.append(model)
        }
        // 2. Classic / earlier generations detected on this Mac (iPhone 16 Pro, iPhone 15 Pro, iPhone SE)
        let classicKeywords = ["iPhone 16 Pro", "iPhone 16", "iPhone 15 Pro", "iPhone SE"]
        for kw in classicKeywords {
            if let match = nonDuoIPhones.first(where: { $0.name == kw || $0.name.hasPrefix(kw + " (") }),
               !desired.contains(match) {
                desired.append(match)
            }
        }
        // 3. Top 4 diverse iPads detected on this Mac (Pro 13, Pro 11, Air, mini)
        let iPadCategories = ["iPad Pro 13", "iPad Pro (12.9", "iPad Pro 11", "iPad Pro (11", "iPad Air 11", "iPad Air", "iPad mini", "iPad ("]
        for cat in iPadCategories {
            if desired.filter({ $0.family == .iPad }).count >= 4 { break }
            if let match = iPads.first(where: { $0.name.hasPrefix(cat) }),
               !desired.contains(match) {
                desired.append(match)
            }
        }
        for model in iPads.prefix(3) where desired.filter({ $0.family == .iPad }).count < 3 && !desired.contains(model) {
            desired.append(model)
        }

        let toCreate = desired.filter { !existingNames.contains($0.name.lowercased()) }
        guard !toCreate.isEmpty else { return false }

        // Bridge any restricted profiles in one batch before restarting CoreSimulatorService once
        let bridgedMap: [String: String] = await Task.detached(priority: .utility) {
            var map: [String: String] = [:]
            var wroteAnyProfile = false
            for model in toCreate {
                let (effectiveID, didWrite) = Self.bridgeDeviceTypeBundle(for: model, restartDaemon: false)
                map[model.id] = effectiveID
                if didWrite { wroteAnyProfile = true }
            }
            if wroteAnyProfile {
                Self.restartCoreSimulatorDaemon()
                Thread.sleep(forTimeInterval: 0.6)
            }
            return map
        }.value

        var createdAny = false
        for model in toCreate {
            let typeID = bridgedMap[model.id] ?? model.id
            if (try? await simctlCommand(["create", model.name, typeID, model.runtimeIdentifier], timeoutSeconds: 12.0)) != nil {
                createdAny = true
            }
        }
        return createdAny
    }

    private nonisolated static func ensureBridgedDeviceTypeIfNeeded(for model: DetectedAppleSimulatorModel) -> String {
        bridgeDeviceTypeBundle(for: model, restartDaemon: true).effectiveTypeID
    }

    private nonisolated static func bridgeDeviceTypeBundle(
        for model: DetectedAppleSimulatorModel,
        restartDaemon: Bool
    ) -> (effectiveTypeID: String, didWriteNewBundle: Bool) {
        if model.isNativelySupportedByRuntime || model.restrictedAliases.isEmpty {
            return (model.id, false)
        }
        let fm = FileManager.default
        let slug = model.id.split(separator: ".").last.map(String.init) ?? model.name.replacingOccurrences(of: " ", with: "-")
        let bridgedID = "com.apple.CoreSimulator.SimDeviceType.MicroCode.\(slug)"
        let userProfilesDir = NSHomeDirectory() + "/Library/Developer/CoreSimulator/Profiles/DeviceTypes"
        let bundleFileName = (model.bundlePath as NSString).lastPathComponent
        let destBundle = userProfilesDir + "/" + bundleFileName
        let infoPath = destBundle + "/Contents/Info.plist"

        if fm.fileExists(atPath: infoPath),
           let existingInfo = NSDictionary(contentsOfFile: infoPath),
           (existingInfo["CFBundleIdentifier"] as? String) == bridgedID {
            // Ensure createByDefaultForRuntimeVersions is stripped so CoreSimulator doesn't duplicate on restart
            let profPath = destBundle + "/Contents/Resources/profile.plist"
            if let profDict = NSMutableDictionary(contentsOfFile: profPath),
               profDict["createByDefaultForRuntimeVersions"] != nil {
                profDict.removeObject(forKey: "createByDefaultForRuntimeVersions")
                profDict.write(toFile: profPath, atomically: true)
            }
            return (bridgedID, false)
        }

        guard fm.fileExists(atPath: model.bundlePath) else {
            return (model.id, false)
        }
        try? fm.createDirectory(atPath: userProfilesDir, withIntermediateDirectories: true)
        try? fm.removeItem(atPath: destBundle)
        guard (try? fm.copyItem(atPath: model.bundlePath, toPath: destBundle)) != nil else {
            return (model.id, false)
        }

        if let infoDict = NSMutableDictionary(contentsOfFile: infoPath) {
            infoDict["CFBundleIdentifier"] = bridgedID
            infoDict["CFBundleName"] = model.name
            infoDict.write(toFile: infoPath, atomically: true)
        }

        let profPath = destBundle + "/Contents/Resources/profile.plist"
        if let profDict = NSMutableDictionary(contentsOfFile: profPath) {
            profDict.removeObject(forKey: "createByDefaultForRuntimeVersions")
            var aliases = (profDict["aliases"] as? [String]) ?? []
            for req in model.restrictedAliases where !aliases.contains(req) {
                aliases.append(req)
            }
            profDict["aliases"] = aliases
            let features = ((profDict["supportedFeatures"] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary) ?? NSMutableDictionary()
            features["com.apple.CoreSimulator.framebuffer.27"] = true
            profDict["supportedFeatures"] = features
            profDict.write(toFile: profPath, atomically: true)
        }

        if restartDaemon {
            restartCoreSimulatorDaemon()
            Thread.sleep(forTimeInterval: 0.6)
        }
        return (bridgedID, true)
    }

    /// Ensures single-integrated-display `iPhone Duo (Folded)` (1398×2034 · Outer) and
    /// `iPhone Duo (Unfolded)` (2007×2853 · Inner) SimDeviceType bundles exist in
    /// `~/Library/Developer/CoreSimulator/Profiles/DeviceTypes` so headless `simctl boot`
    /// runs `SpringBoard` and `backboardd` cleanly on iOS 27.1+ without `Simulator.app`.
    private nonisolated static func ensureHeadlessIPhoneDuoProfilesInstalled() {
        let fm = FileManager.default
        let stockPath = "/Library/Developer/CoreSimulator/Profiles/DeviceTypes/iPhone Duo.simdevicetype"
        guard fm.fileExists(atPath: stockPath) else { return }

        let userProfilesDir = NSHomeDirectory() + "/Library/Developer/CoreSimulator/Profiles/DeviceTypes"
        let specs: [(
            bundleName: String,
            bundleID: String,
            chromeID: String,
            maskID: String,
            width: Int,
            height: Int,
            cornerLL: Int,
            cornerLR: Int,
            cornerUL: Int,
            cornerUR: Int
        )] = [
            (
                bundleName: "iPhone Duo (Folded)",
                bundleID: "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo-Folded",
                chromeID: "com.apple.dt.devicekit.chrome.phone15",
                maskID: "1C896A2B-F0D7-405C-8D0F-66E4B80AD044",
                width: 1398,
                height: 2034,
                cornerLL: 8,
                cornerLR: 59,
                cornerUL: 8,
                cornerUR: 59
            ),
            (
                bundleName: "iPhone Duo (Unfolded)",
                bundleID: "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo-Unfolded",
                chromeID: "com.apple.dt.devicekit.chrome.phone14",
                maskID: "BF0DC480-5EE2-4EC1-B02B-C75E94759832",
                width: 2007,
                height: 2853,
                cornerLL: 55,
                cornerLR: 55,
                cornerUL: 55,
                cornerUR: 55
            )
        ]

        var installedNewProfile = false
        for spec in specs {
            let destBundle = userProfilesDir + "/\(spec.bundleName).simdevicetype"
            if fm.fileExists(atPath: destBundle + "/Contents/Info.plist") {
                continue
            }
            try? fm.createDirectory(atPath: userProfilesDir, withIntermediateDirectories: true)
            try? fm.removeItem(atPath: destBundle)
            guard (try? fm.copyItem(atPath: stockPath, toPath: destBundle)) != nil else { continue }

            let infoPath = destBundle + "/Contents/Info.plist"
            if let infoDict = NSMutableDictionary(contentsOfFile: infoPath) {
                infoDict["CFBundleIdentifier"] = spec.bundleID
                infoDict["CFBundleName"] = spec.bundleName
                infoDict.write(toFile: infoPath, atomically: true)
            }

            let profilePath = destBundle + "/Contents/Resources/profile.plist"
            if let profileDict = NSMutableDictionary(contentsOfFile: profilePath) {
                profileDict["chromeIdentifier"] = spec.chromeID
                profileDict["framebufferMask"] = spec.maskID
                profileDict.write(toFile: profilePath, atomically: true)
            }

            let capPath = destBundle + "/Contents/Resources/capabilities.plist"
            if let rootDict = NSMutableDictionary(contentsOfFile: capPath),
               let capDict = (rootDict["capabilities"] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary {
                capDict["marketing-name"] = spec.bundleName
                capDict["subtype"] = spec.height
                capDict["memoryClass"] = 8
                if let artwork = (capDict["ArtworkTraits"] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary {
                    artwork["ArtworkDeviceSubType"] = spec.height
                    artwork["DevicePerformanceMemoryClass"] = 8
                    capDict["ArtworkTraits"] = artwork
                }
                if let screenDims = (capDict["ScreenDimensionsCapability"] as? NSDictionary)?.mutableCopy() as? NSMutableDictionary {
                    screenDims["main-screen-width"] = spec.width
                    screenDims["main-screen-height"] = spec.height
                    capDict["ScreenDimensionsCapability"] = screenDims
                }
                let singleDisplay: NSDictionary = [
                    "chromeIdentifier": spec.chromeID,
                    "colorspace": "P3",
                    "cornerRadiusLL": spec.cornerLL,
                    "cornerRadiusLR": spec.cornerLR,
                    "cornerRadiusUL": spec.cornerUL,
                    "cornerRadiusUR": spec.cornerUR,
                    "deviceName": "primary",
                    "displayName": "LCD",
                    "displayType": "integrated",
                    "framebufferMaskIdentifier": spec.maskID,
                    "hasDigitizer": true,
                    "hdpi": 460,
                    "height": spec.height,
                    "nativeOrientation": 0,
                    "nativeRotation": 0,
                    "powerState": 1,
                    "refreshRate": 60,
                    "scale": 3,
                    "screenID": 1,
                    "surfaceType": 1,
                    "vdpi": 460,
                    "width": spec.width
                ]
                capDict["displays"] = [singleDisplay]
                rootDict["capabilities"] = capDict
                rootDict.write(toFile: capPath, atomically: true)
            }
            installedNewProfile = true
        }

        if installedNewProfile {
            restartCoreSimulatorDaemon()
        }
    }

    /// Validates that a CoreSimulator directory resides on a mounted, writable filesystem
    /// with POSIX ownership enabled (`!MNT_IGNORE_OWNERSHIP`) and at least 1.5 GB free space.
    /// External volumes mounted with `noowners` or near-zero free space cause `simctl create`
    /// and headless SpringBoard launches to fail with `NSPOSIXErrorDomain Code=22 (EINVAL)`.
    private nonisolated static func isHealthyCoreSimulatorDirectory(_ path: String) -> (healthy: Bool, reason: String?) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else {
            return (false, "directory is unmounted or missing")
        }
        var fs = Darwin.statfs()
        guard path.withCString({ statfs($0, &fs) }) == 0 else {
            return (false, "unable to inspect volume filesystem")
        }
        if (fs.f_flags & UInt32(MNT_RDONLY)) != 0 {
            return (false, "volume is mounted read-only")
        }
        if (fs.f_flags & UInt32(MNT_IGNORE_OWNERSHIP)) != 0 {
            return (false, "volume has Ignore Ownership (noowners) enabled, which breaks CoreSimulator device creation")
        }
        let freeBytes = UInt64(fs.f_bavail) * UInt64(fs.f_bsize)
        let minFreeBytes: UInt64 = 1_500_000_000 // 1.5 GB minimum headroom for CoreSimulator caches & runtime state
        if freeBytes < minFreeBytes {
            let freeMB = freeBytes / (1024 * 1024)
            return (false, "low free space (\(freeMB) MB available; at least 1.5 GB required)")
        }
        return (true, nil)
    }

    /// Automatically switches CoreSimulator storage symlinks (Devices, Caches, Temp, Logs)
    /// to a local fallback directory when an external SSD (e.g. /Volumes/AeroIOSBuild) is
    /// unplugged, mounted with `noowners`, or out of disk space — and seamlessly restores
    /// the external symlinks only when the drive is reconnected AND passes health checks.
    private nonisolated static func reconcileCoreSimulatorStorage() {
        let home = NSHomeDirectory()
        let csRoot = home + "/Library/Developer/CoreSimulator"
        let metaPath = csRoot + "/.microcode-external-links.json"
        let fallbackRoot = csRoot + "/LocalFallback"
        let fm = FileManager.default

        let managedLinks: [(key: String, linkPath: String)] = [
            ("Devices", csRoot + "/Devices"),
            ("Caches", csRoot + "/Caches"),
            ("Temp", csRoot + "/Temp"),
            ("Logs", home + "/Library/Logs/CoreSimulator")
        ]

        var savedExternal: [String: String] = [:]
        if let data = try? Data(contentsOf: URL(fileURLWithPath: metaPath)),
           let decoded = try? JSONSerialization.jsonObject(with: data) as? [String: String] {
            savedExternal = decoded
        }

        var hasUnmountedExternalLink = false
        var hasUnhealthyExternalLink = false
        var brokenVolumeNames: Set<String> = []
        var isUsingLocalFallback = false

        for item in managedLinks {
            guard let dest = try? fm.destinationOfSymbolicLink(atPath: item.linkPath) else { continue }
            if dest.contains("/LocalFallback/") {
                isUsingLocalFallback = true
            } else {
                savedExternal[item.key] = dest
                if !fm.fileExists(atPath: item.linkPath) {
                    hasUnmountedExternalLink = true
                    let parts = dest.split(separator: "/").map(String.init)
                    if parts.count >= 2 && parts[0] == "Volumes" {
                        brokenVolumeNames.insert(parts[1])
                    }
                } else if !isHealthyCoreSimulatorDirectory(item.linkPath).healthy {
                    hasUnhealthyExternalLink = true
                }
            }
        }

        // 1. If currently on LocalFallback, restore external links ONLY when the external
        //    volume is online AND passes POSIX ownership + free-space health checks.
        if isUsingLocalFallback,
           let extDevices = savedExternal["Devices"],
           isHealthyCoreSimulatorDirectory(extDevices).healthy {
            let allExternalTargetsHealthy = managedLinks.allSatisfy { item in
                guard let extTarget = savedExternal[item.key] else { return true }
                try? fm.createDirectory(atPath: extTarget, withIntermediateDirectories: true)
                return isHealthyCoreSimulatorDirectory(extTarget).healthy
            }
            guard allExternalTargetsHealthy else { return }

            var restoredAny = false
            for item in managedLinks {
                guard let extTarget = savedExternal[item.key] else { continue }
                if (try? fm.destinationOfSymbolicLink(atPath: item.linkPath)) != extTarget {
                    try? fm.removeItem(atPath: item.linkPath)
                    if ((try? fm.createSymbolicLink(atPath: item.linkPath, withDestinationPath: extTarget)) != nil) {
                        restoredAny = true
                    }
                }
            }
            if restoredAny {
                restartCoreSimulatorDaemon()
            }
            return
        }

        guard hasUnmountedExternalLink || hasUnhealthyExternalLink else { return }

        // 2. If unmounted, try auto-mounting attached APFS volume(s) once before falling back locally.
        if hasUnmountedExternalLink {
            for vol in brokenVolumeNames {
                let mountProc = Process()
                mountProc.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
                mountProc.arguments = ["mount", vol]
                mountProc.standardOutput = FileHandle.nullDevice
                mountProc.standardError = FileHandle.nullDevice
                if (try? mountProc.run()) != nil {
                    mountProc.waitUntilExit()
                }
            }
        }

        let stillNeedsFallback = managedLinks.contains { item in
            guard let dest = try? fm.destinationOfSymbolicLink(atPath: item.linkPath),
                  !dest.contains("/LocalFallback/") else { return false }
            return !isHealthyCoreSimulatorDirectory(item.linkPath).healthy
        }
        guard stillNeedsFallback else { return }

        // 3. Persist external symlink targets and switch all external symlinks together to LocalFallback.
        if !savedExternal.isEmpty,
           let encoded = try? JSONSerialization.data(withJSONObject: savedExternal, options: [.prettyPrinted, .sortedKeys]) {
            try? fm.createDirectory(atPath: csRoot, withIntermediateDirectories: true)
            try? encoded.write(to: URL(fileURLWithPath: metaPath), options: .atomic)
        }

        var switchedAny = false
        for item in managedLinks {
            guard let dest = try? fm.destinationOfSymbolicLink(atPath: item.linkPath),
                  !dest.contains("/LocalFallback/") else { continue }
            let fbTarget = fallbackRoot + "/" + item.key
            try? fm.createDirectory(atPath: fbTarget, withIntermediateDirectories: true)
            try? fm.createDirectory(atPath: (item.linkPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? fm.removeItem(atPath: item.linkPath)
            if ((try? fm.createSymbolicLink(atPath: item.linkPath, withDestinationPath: fbTarget)) != nil) {
                switchedAny = true
            }
        }

        if switchedAny {
            restartCoreSimulatorDaemon()
        }
    }

    private nonisolated static func restartCoreSimulatorDaemon() {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        proc.arguments = ["-9", "com.apple.CoreSimulator.CoreSimulatorService"]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        if (try? proc.run()) != nil {
            proc.waitUntilExit()
        }
    }

    private nonisolated static func appleSimulatorStoragePreflight() -> (isReady: Bool, brokenVolume: String?, message: String?) {
        reconcileCoreSimulatorStorage()
        let devicesDir = NSHomeDirectory() + "/Library/Developer/CoreSimulator/Devices"
        let fm = FileManager.default
        if let dest = try? fm.destinationOfSymbolicLink(atPath: devicesDir), !fm.fileExists(atPath: devicesDir) {
            let parts = dest.split(separator: "/").map(String.init)
            let volumeName = (parts.count >= 2 && parts[0] == "Volumes") ? "/Volumes/\(parts[1])" : dest
            return (
                false,
                volumeName,
                "CoreSimulator Devices directory points to unmounted external drive (\(volumeName)). Mount \(volumeName) to boot iOS Sim, or test immediately in Web Preview → iPhone Duo (Outer / Inner)."
            )
        }
        return (true, nil, nil)
    }

    private nonisolated static func resolvedSimctlInvocation(_ simctlArgs: [String]) -> (executable: String, prefixArgs: [String]) {
        let systemSimctl = "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/Versions/A/Resources/bin/simctl"
        let devDirProc = Process()
        let pipe = Pipe()
        devDirProc.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        devDirProc.arguments = ["-p"]
        devDirProc.standardOutput = pipe
        devDirProc.standardError = FileHandle.nullDevice
        if (try? devDirProc.run()) != nil {
            devDirProc.waitUntilExit()
            let devDir = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let xcodeSimctl = "\(devDir)/usr/bin/simctl"
            if FileManager.default.isExecutableFile(atPath: xcodeSimctl) {
                return (xcodeSimctl, simctlArgs)
            }
        }
        if FileManager.default.isExecutableFile(atPath: systemSimctl) {
            return (systemSimctl, simctlArgs)
        }
        return ("/usr/bin/xcrun", ["simctl"] + simctlArgs)
    }

    private nonisolated func simctlCommand(
        _ simctlArgs: [String],
        directory: URL? = nil,
        timeoutSeconds: TimeInterval = 30.0
    ) async throws -> CommandResult {
        let resolved = Self.resolvedSimctlInvocation(simctlArgs)
        return try await command(resolved.executable, resolved.prefixArgs, directory: directory, timeoutSeconds: timeoutSeconds)
    }

    /// Uses the active Xcode's CoreDevice inventory rather than an old
    /// `instruments` parser. The JSON schema is versioned by Apple and lists
    /// both USB and paired wireless iPhone/iPad destinations.
    private func listApplePhysicalDevices() async -> [RuntimeDevice] {
        let jsonURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("microcode-devicectl-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: jsonURL) }
        _ = try? await command(
            "/usr/bin/xcrun",
            ["devicectl", "list", "devices", "--json-output", jsonURL.path, "--omit-deprecated-fields-in-json", "--timeout", "5"],
            directory: nil
        )
        guard let jsonData = try? Data(contentsOf: jsonURL),
              let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let payload = root["result"] as? [String: Any],
              let rawDevices = payload["devices"] as? [[String: Any]] else { return [] }

        return rawDevices.compactMap { raw in
            guard let properties = raw["properties"] as? [String: Any],
                  let hardware = properties["hardware"] as? [String: Any],
                  let reality = hardware["reality"] as? String,
                  reality.caseInsensitiveCompare("physical") == .orderedSame,
                  let platform = hardware["platform"] as? String,
                  platform.lowercased().contains("ios"),
                  let identifier = hardware["udid"] as? String ?? raw["identifier"] as? String else { return nil }

            let stateProperties = properties["state"] as? [String: Any]
            let connection = properties["connection"] as? [String: Any]
            let name = (stateProperties?["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? (hardware["marketingName"] as? String)
                ?? "Apple device"
            let connectionState = (connection?["state"] as? String) ?? "Unavailable"
            let pairingState = (connection?["pairingState"] as? String) ?? ""
            let bootState = (stateProperties?["bootState"] as? String) ?? ""
            let isConnected = connectionState.caseInsensitiveCompare("connected") == .orderedSame
            let isAvailablePaired = !isConnected
                && connectionState.caseInsensitiveCompare("unavailable") != .orderedSame
                && pairingState.caseInsensitiveCompare("paired") == .orderedSame
                && bootState.caseInsensitiveCompare("booted") == .orderedSame
            let devModeDict = stateProperties?["developerModeStatus"] as? [String: Any]
            let devModeDisabled = (devModeDict != nil && devModeDict?["enabled"] == nil)
            let ready = (isConnected || isAvailablePaired) && !devModeDisabled
            let model = (hardware["marketingName"] as? String) ?? (hardware["productType"] as? String) ?? "iPhone/iPad"
            let stateLabel: String = {
                if devModeDisabled { return "Developer Mode Off" }
                if isConnected { return "Connected" }
                if isAvailablePaired { return "Available (Paired)" }
                return connectionState.capitalized
            }()
            let preflight: String? = {
                if devModeDisabled {
                    return "Enable Developer Mode in Settings > Privacy & Security > Developer Mode on this device before Build & Run."
                }
                return ready ? nil : "Connect/unlock this device by USB or pair it in Xcode Device Hub; enable Developer Mode before Build & Run."
            }()
            return RuntimeDevice(
                id: identifier,
                name: name,
                platform: .ios,
                state: stateLabel,
                runtime: "Physical · \(model)",
                isReadyForLaunch: ready,
                preflightMessage: preflight,
                kind: .physical
            )
        }
    }

    /// Synchronously discovers all configured Android AVDs on disk (`~/.android/avd/*.ini`) in <1ms.
    func discoverAndroidAVDsOnDisk() -> [RuntimeDevice] {
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment
        let roots = [
            env["ANDROID_AVD_HOME"],
            NSHomeDirectory() + "/.android/avd",
            NSHomeDirectory() + "/Library/Android/sdk/avd"
        ].compactMap { $0 }

        var seen = Set<String>()
        var found: [RuntimeDevice] = []
        for root in roots {
            guard let items = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for item in items.sorted() where item.hasSuffix(".ini") {
                let rawName = String(item.dropLast(4))
                guard !rawName.isEmpty, seen.insert(rawName).inserted else { continue }
                let preflight = androidAVDPreflight(named: rawName)
                found.append(
                    RuntimeDevice(
                        id: "avd:\(rawName)",
                        name: preflight.displayName,
                        platform: .android,
                        state: preflight.isReady ? "Stopped" : "Needs space",
                        runtime: preflight.runtimeDetail,
                        isReadyForLaunch: preflight.isReady,
                        preflightMessage: preflight.message
                    )
                )
            }
        }
        return found
    }

    private func humanizeAndroidDeviceName(_ raw: String, configText: String = "") -> String {
        if let configuredDisplay = iniValue("avd.ini.displayname", in: configText),
           !configuredDisplay.isEmpty,
           configuredDisplay != "<build>" {
            return configuredDisplay
        }
        let cleaned = raw
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? raw : cleaned
    }

    private func listAndroidDevices() async -> [RuntimeDevice] {
        var result = discoverAndroidAVDsOnDisk()
        var seenAVDs = Set(result.map(\.id))

        if let emulator = try? androidTool("emulator"), let avds = try? await command(emulator, ["-list-avds"], directory: nil) {
            for rawSub in avds.output.split(whereSeparator: \.isNewline) {
                let rawName = String(rawSub).trimmingCharacters(in: .whitespacesAndNewlines)
                let avdID = "avd:\(rawName)"
                guard !rawName.isEmpty, seenAVDs.insert(avdID).inserted else { continue }
                let preflight = androidAVDPreflight(named: rawName)
                result.append(
                    RuntimeDevice(
                        id: avdID,
                        name: preflight.displayName,
                        platform: .android,
                        state: preflight.isReady ? "Stopped" : "Needs space",
                        runtime: preflight.runtimeDetail,
                        isReadyForLaunch: preflight.isReady,
                        preflightMessage: preflight.message
                    )
                )
            }
        }
        if let adb = try? androidTool("adb"), let attached = try? await command(adb, ["devices", "-l"], directory: nil) {
            for line in attached.output.split(whereSeparator: \.isNewline).dropFirst() {
                let fields = line.split(separator: " ", omittingEmptySubsequences: true)
                guard let id = fields.first, fields.dropFirst().contains("device") else { continue }
                let serial = String(id)
                // An AVD is simultaneously listed by the emulator binary and
                // by ADB. Treat those as one destination, never as a generic
                // `emulator-5554` device plus a second stopped AVD.
                if serial.hasPrefix("emulator-"),
                   let avdName = await androidAVDName(serial: serial),
                   let index = result.firstIndex(where: { $0.id == "avd:\(avdName)" }) {
                    let configured = result[index]
                    result[index] = RuntimeDevice(
                        id: configured.id,
                        name: configured.name,
                        platform: .android,
                        state: "Running",
                        runtime: configured.runtime,
                        isReadyForLaunch: true,
                        preflightMessage: nil
                    )
                } else {
                    var modelLabel = serial
                    if let modelField = fields.first(where: { $0.hasPrefix("model:") }) {
                        let rawModel = String(modelField.dropFirst("model:".count))
                        if !rawModel.isEmpty {
                            modelLabel = humanizeAndroidDeviceName(rawModel)
                        }
                    } else if let prop = try? await command(adb, ["-s", serial, "shell", "getprop", "ro.product.model"], directory: nil) {
                        let trimmed = prop.output.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            modelLabel = trimmed
                        }
                    }
                    result.removeAll { $0.id == serial }
                    result.append(
                        RuntimeDevice(
                            id: serial,
                            name: modelLabel,
                            platform: .android,
                            state: "Running",
                            runtime: "USB · ADB",
                            isReadyForLaunch: true,
                            preflightMessage: nil,
                            kind: .physical
                        )
                    )
                }
            }
        }
        return result
    }

    /// Reads the AVD's own config before any emulator process is launched.
    /// This makes a low-space AVD visibly unavailable rather than presenting a
    /// Start button that is guaranteed to fail.
    private func androidAVDPreflight(named name: String) -> (displayName: String, isReady: Bool, runtimeDetail: String, message: String?) {
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment
        let roots = [env["ANDROID_AVD_HOME"], NSHomeDirectory() + "/.android/avd"].compactMap { $0 }
        var apiTargetLabel: String?
        let avdPath: String? = roots.lazy.compactMap { root in
            let metadata = URL(fileURLWithPath: root).appendingPathComponent("\(name).ini")
            if let text = try? String(contentsOf: metadata, encoding: .utf8) {
                if let target = self.iniValue("target", in: text) {
                    apiTargetLabel = target.replacingOccurrences(of: "android-", with: "API ")
                }
                if let path = self.iniValue("path", in: text) {
                    return path
                }
            }
            let fallback = URL(fileURLWithPath: root).appendingPathComponent("\(name).avd").path
            return fm.fileExists(atPath: fallback) ? fallback : nil
        }.first

        guard let avdPath, fm.fileExists(atPath: avdPath) else {
            return (humanizeAndroidDeviceName(name), false, "AVD configuration unavailable", "MicroCode could not locate the storage directory for Android AVD ‘\(name)’. Refresh Android Studio Device Manager, then refresh MicroCode.")
        }
        let configURL = URL(fileURLWithPath: avdPath).appendingPathComponent("config.ini")
        let config = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        let friendlyName = humanizeAndroidDeviceName(name, configText: config)
        let configuredBytes = storageSize(in: config, key: "disk.dataPartition.size") ?? 2 * 1_024 * 1_024 * 1_024
        let avdDirURL = URL(fileURLWithPath: avdPath)
        let existingUserdataBytes: UInt64 = [
            "userdata-qemu.img.qcow2",
            "userdata-qemu.img",
            "userdata.img"
        ].reduce(0) { acc, fileName in
            let fileURL = avdDirURL.appendingPathComponent(fileName)
            let size = ((try? fm.attributesOfItem(atPath: fileURL.path))?[.size] as? NSNumber)?.uint64Value ?? 0
            return acc + size
        }
        let unallocatedDataBytes = configuredBytes > existingUserdataBytes ? (configuredBytes - existingUserdataBytes) : 0
        let reserve: UInt64 = 512 * 1_024 * 1_024
        // If userdata is already initialized on disk, only require headroom for runtime snapshots/logs
        let required: UInt64 = existingUserdataBytes > 0
            ? min(unallocatedDataBytes + reserve, 1_536 * 1_024 * 1_024)
            : (configuredBytes + reserve)
        let available = ((try? fm.attributesOfFileSystem(forPath: avdPath))?[.systemFreeSize] as? NSNumber)?.uint64Value ?? 0
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let freeText = formatter.string(fromByteCount: Int64(available))
        let dataText = formatter.string(fromByteCount: Int64(configuredBytes))
        let neededText = formatter.string(fromByteCount: Int64(required))
        let prefix = apiTargetLabel ?? "AVD"
        let detail = "\(prefix) · \(freeText) free"
        guard available >= required else {
            return (
                friendlyName,
                false,
                detail,
                "Android AVD ‘\(friendlyName)’ is stored at \(avdPath). Its data partition is \(dataText); MicroCode requires at least \(neededText) free on that volume, but only \(freeText) is available. Free space or move/create this AVD on a volume with sufficient capacity."
            )
        }
        return (friendlyName, true, detail, nil)
    }

    /// Resolves the exact skin selected in this AVD's `config.ini` or matches the AVD model to installed SDK skins.
    /// Android Studio ships `back.webp`, `mask.webp`, and `layout`; using them preserves exact hardware proportions.
    func resolveOfficialAndroidSkin(forAVDNamed name: String, loadBitmaps: Bool = true) -> (frame: NSImage?, mask: NSImage?, geometry: AndroidSkinGeometry) {
        let fm = FileManager.default
        let env = ProcessInfo.processInfo.environment
        let roots = [
            env["ANDROID_AVD_HOME"],
            NSHomeDirectory() + "/.android/avd",
            NSHomeDirectory() + "/Library/Android/sdk/avd"
        ].compactMap { $0 }

        let sdkSkinRoots = [
            NSHomeDirectory() + "/Library/Android/sdk/skins",
            env["ANDROID_HOME"].map { "\($0)/skins" },
            env["ANDROID_SDK_ROOT"].map { "\($0)/skins" }
        ].compactMap { $0 }

        func loadSkinBundle(at dirURL: URL) -> (frame: NSImage?, mask: NSImage?, geometry: AndroidSkinGeometry)? {
            let back = dirURL.appendingPathComponent("back.webp")
            let mask = dirURL.appendingPathComponent("mask.webp")
            let layout = dirURL.appendingPathComponent("layout")
            guard fm.fileExists(atPath: back.path) else { return nil }
            let geo = DeviceFrameAssets.parseAndroidSkinLayout(at: layout) ?? .pixelProDefault
            guard loadBitmaps else {
                return (nil, nil, geo)
            }
            guard let frameImg = DeviceFrameAssets.loadDownsampledImage(at: back) else { return nil }
            let maskImg = fm.fileExists(atPath: mask.path) ? DeviceFrameAssets.loadDownsampledImage(at: mask) : nil
            return (frameImg, maskImg, geo)
        }

        // 1. Try resolving through AVD config.ini
        for root in roots {
            var candidateConfigURLs: [URL] = []
            let iniPath = URL(fileURLWithPath: root).appendingPathComponent("\(name).ini")
            if let iniText = try? String(contentsOf: iniPath, encoding: .utf8),
               let path = self.iniValue("path", in: iniText) {
                candidateConfigURLs.append(URL(fileURLWithPath: path).appendingPathComponent("config.ini"))
            }
            candidateConfigURLs.append(URL(fileURLWithPath: root).appendingPathComponent("\(name).avd/config.ini"))
            candidateConfigURLs.append(URL(fileURLWithPath: root).appendingPathComponent("\(name)/config.ini"))

            for configURL in candidateConfigURLs {
                guard let config = try? String(contentsOf: configURL, encoding: .utf8) else { continue }
                let skinName = iniValue("skin.name", in: config)
                let skinPath = iniValue("skin.path", in: config)

                if let skinPath, skinPath.hasPrefix("/"), fm.fileExists(atPath: skinPath),
                   let bundle = loadSkinBundle(at: URL(fileURLWithPath: skinPath)) {
                    return bundle
                }

                let identifiers = [skinName, skinPath?.replacingOccurrences(of: "skins/", with: "")].compactMap { $0 }
                for id in identifiers {
                    for sdkRoot in sdkSkinRoots {
                        let candidateDir = URL(fileURLWithPath: sdkRoot).appendingPathComponent(id)
                        if let bundle = loadSkinBundle(at: candidateDir) {
                            return bundle
                        }
                    }
                }
            }
        }

        // 2. Try fuzzy matching device/AVD name to installed SDK skins (e.g. Pixel 11 Pro -> pixel_10_pro / pixel_9_pro)
        let cleanName = name.lowercased()
            .replacingOccurrences(of: "_arm64", with: "")
            .replacingOccurrences(of: "-arm64", with: "")
            .replacingOccurrences(of: " ", with: "_")
        var candidateSkinNames = [cleanName]
        if cleanName.contains("pixel_11") {
            if cleanName.contains("xl") {
                candidateSkinNames.append("pixel_10_pro_xl")
            } else if cleanName.contains("fold") {
                candidateSkinNames.append("pixel_10_pro_fold")
            } else if cleanName.contains("pro") {
                candidateSkinNames.append("pixel_10_pro")
            } else {
                candidateSkinNames.append("pixel_10")
            }
        }
        candidateSkinNames.append("pixel_10_pro")

        for skinFolder in candidateSkinNames {
            for sdkRoot in sdkSkinRoots {
                let candidateDir = URL(fileURLWithPath: sdkRoot).appendingPathComponent(skinFolder)
                if let bundle = loadSkinBundle(at: candidateDir) {
                    return bundle
                }
            }
        }

        // 3. Fallback: Authentic Pixel Pro frame & mask
        guard loadBitmaps else {
            return (nil, nil, .pixelProDefault)
        }
        let frameImg = DeviceFrameAssets.loadAndroidPixelProBezel()
        let maskImg = DeviceFrameAssets.loadAndroidPixelProMask()
        return (frameImg, maskImg, .pixelProDefault)
    }

    func officialAndroidFrame(forAVDNamed name: String) -> NSImage? {
        return resolveOfficialAndroidSkin(forAVDNamed: name).frame ?? DeviceFrameAssets.loadAndroidPixelProBezel()
    }

    /// Android Studio writes some AVD config keys as `key=value` and others
    /// as `key = value`. Treat those as the same format; requiring an exact
    /// no-space prefix was why the official Pixel 9 Pro skin silently became
    /// the generic fallback frame.
    private func iniValue(_ key: String, in text: String) -> String? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let parts = rawLine.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespacesAndNewlines) == key else { continue }
            let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { return value }
        }
        return nil
    }

    private func storageSize(in config: String, key: String) -> UInt64? {
        guard let line = config.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("\(key)=") }) else { return nil }
        let raw = String(line.dropFirst(key.count + 1)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let pattern = "^([0-9]+)\\s*([kmgt]?)(?:b)?$"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
              let valueRange = Range(match.range(at: 1), in: raw),
              let value = UInt64(raw[valueRange]) else { return nil }
        let unit = match.range(at: 2).location == NSNotFound ? "" : String(raw[Range(match.range(at: 2), in: raw)!])
        let multiplier: UInt64
        switch unit {
        case "k": multiplier = 1_024
        case "m": multiplier = 1_024 * 1_024
        case "g": multiplier = 1_024 * 1_024 * 1_024
        case "t": multiplier = 1_024 * 1_024 * 1_024 * 1_024
        default: multiplier = 1
        }
        return value.multipliedReportingOverflow(by: multiplier).overflow ? nil : value * multiplier
    }

    private func xcodeScheme(_ project: GUIProjectDescriptor) async throws -> String {
        if let selectedScheme, buildSchemes.contains(selectedScheme) { return selectedScheme }
        let schemes = try await xcodeSchemes(project)
        guard let scheme = schemes.first else {
            throw ToolBoxError.executionFailed("No shared Xcode scheme found. Mark a scheme as Shared in Xcode first.")
        }
        return scheme
    }

    private func xcodeSchemes(_ project: GUIProjectDescriptor) async throws -> [String] {
        guard let container = project.xcodeContainer else { throw ToolBoxError.executionFailed("No Xcode container found.") }
        let args = container.pathExtension == "xcworkspace" ? ["-workspace", container.path, "-list", "-json"] : ["-project", container.path, "-list", "-json"]
        let result = try await command("/usr/bin/xcodebuild", args, directory: project.root)
        let json = try JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [String: Any]
        let root = container.pathExtension == "xcworkspace" ? json?["workspace"] as? [String: Any] : json?["project"] as? [String: Any]
        return (root?["schemes"] as? [String] ?? []).sorted()
    }

    private func xcodeBuildSettings(_ project: GUIProjectDescriptor, scheme: String, device: RuntimeDevice) async throws -> [String: String] {
        guard let container = project.xcodeContainer else { throw ToolBoxError.executionFailed("No Xcode container found.") }
        var args = container.pathExtension == "xcworkspace" ? ["-workspace", container.path] : ["-project", container.path]
        args += ["-scheme", scheme]
        args += device.platform == .ios ? ["-destination", "id=\(device.id)"] : ["-destination", "platform=macOS"]
        args += ["-showBuildSettings", "-json"]
        let result = try await command("/usr/bin/xcodebuild", args, directory: project.root)
        guard let list = try JSONSerialization.jsonObject(with: Data(result.output.utf8)) as? [[String: Any]],
              let first = list.first,
              let settings = first["buildSettings"] as? [String: String] else {
            throw ToolBoxError.executionFailed("Unable to read Xcode build settings.")
        }
        return settings
    }

    private func androidApplicationID(_ root: URL) -> String? {
        let candidates = [
            root.appendingPathComponent("app/build.gradle"),
            root.appendingPathComponent("app/build.gradle.kts"),
            root.appendingPathComponent("app/src/main/AndroidManifest.xml")
        ]
        let patterns = ["applicationId\\s*[=\\s]*[\\\"']([^\\\"']+)", "package=\\\"([^\\\"]+)\\\""]
        for url in candidates {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for pattern in patterns {
                guard let regex = try? NSRegularExpression(pattern: pattern),
                      let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                      let range = Range(match.range(at: 1), in: text) else { continue }
                return String(text[range])
            }
        }
        return nil
    }

    private func isEmulatorProcessRunning(avdName: String) -> Bool {
        if deviceRuntimeProcess?.isRunning == true { return true }
        let fm = FileManager.default
        let roots = [
            ProcessInfo.processInfo.environment["ANDROID_AVD_HOME"],
            NSHomeDirectory() + "/.android/avd",
            NSHomeDirectory() + "/Library/Android/sdk/avd"
        ].compactMap { $0 }
        for root in roots {
            let lockPath = "\(root)/\(avdName).avd/hardware-qemu.ini.lock"
            if fm.fileExists(atPath: lockPath) {
                if let pidStr = try? String(contentsOfFile: lockPath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
                   let pid = Int32(pidStr), pid > 0 {
                    if kill(pid, 0) == 0 {
                        return true
                    }
                }
            }
        }
        return false
    }

    private func cleanStaleAVDLocks(avdName: String) {
        let fm = FileManager.default
        let roots = [
            ProcessInfo.processInfo.environment["ANDROID_AVD_HOME"],
            NSHomeDirectory() + "/.android/avd",
            NSHomeDirectory() + "/Library/Android/sdk/avd"
        ].compactMap { $0 }
        for root in roots {
            let avdDir = "\(root)/\(avdName).avd"
            guard fm.fileExists(atPath: avdDir) else { continue }
            for lockName in ["hardware-qemu.ini.lock", "multiinstance.lock"] {
                let lockPath = "\(avdDir)/\(lockName)"
                if fm.fileExists(atPath: lockPath) {
                    try? fm.removeItem(atPath: lockPath)
                }
            }
        }
    }

    /// A newly launched AVD is not immediately visible to Gradle/ADB.  Wait for
    /// the *actual* device connection rather than racing an install against boot.
    private func readyAndroidSerial(for device: RuntimeDevice) async throws -> String {
        if !device.id.hasPrefix("avd:") { return device.id }
        let avdName = String(device.id.dropFirst(4))
        for attempt in 0..<90 {
            try Task.checkCancellation()
            if let serial = await attachedAndroidSerial(named: avdName) { return serial }
            if let first = await firstAttachedEmulatorSerial() { return first }
            if attempt > 2, let proc = deviceRuntimeProcess, !proc.isRunning {
                let code = proc.terminationStatus
                deviceRuntimeProcess = nil
                throw ToolBoxError.executionFailed("Android Emulator process exited unexpectedly (code \(code)).")
            }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
        throw ToolBoxError.executionFailed("Android Emulator did not become ready within 90 seconds. Open it once from Android Studio, then try again.")
    }

    /// `adb devices` alone cannot tell which AVD owns an emulator serial. The
    /// emulator console can, and lets us attach to the requested AVD instead
    /// of racing whichever Android target happened to boot first.
    private func attachedAndroidSerial(named avdName: String) async -> String? {
        guard let adb = try? androidTool("adb"),
              let result = try? await command(adb, ["devices"], directory: nil) else { return nil }
        let lines = result.output.split(whereSeparator: \.isNewline).dropFirst()
        var serials: [String] = []
        for line in lines {
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard parts.count >= 2, parts[0].hasPrefix("emulator-") else { continue }
            let state = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if state == "offline" {
                _ = try? await command(adb, ["-s", String(parts[0]), "reconnect", "offline"], directory: nil)
            } else if state == "device" {
                serials.append(String(parts[0]))
            }
        }
        if serials.count == 1 {
            return serials[0]
        }
        for serial in serials {
            guard let name = try? await command(adb, ["-s", serial, "emu", "avd", "name"], directory: nil) else { continue }
            let reportedName = name.output
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty && $0 != "OK" })
            if reportedName == avdName ||
               reportedName?.lowercased().replacingOccurrences(of: "_", with: " ") == avdName.lowercased().replacingOccurrences(of: "_", with: " ") {
                return serial
            }
        }
        return serials.first
    }

    private func androidAVDName(serial: String) async -> String? {
        guard let adb = try? androidTool("adb"),
              let name = try? await command(adb, ["-s", serial, "emu", "avd", "name"], directory: nil) else { return nil }
        return name.output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty && $0 != "OK" })
    }

    private func firstAttachedEmulatorSerial() async -> String? {
        guard let adb = try? androidTool("adb"),
              let result = try? await command(adb, ["devices"], directory: nil) else { return nil }
        let lines = result.output.split(whereSeparator: \.isNewline).dropFirst()
        for line in lines {
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard parts.count >= 2, parts[0].hasPrefix("emulator-") else { continue }
            let state = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if state == "offline" {
                _ = try? await command(adb, ["-s", String(parts[0]), "reconnect", "offline"], directory: nil)
            } else if state == "device" {
                return String(parts[0])
            }
        }
        return nil
    }

    private func androidTool(_ name: String) throws -> String {
        let env = ProcessInfo.processInfo.environment
        let homes = [env["ANDROID_SDK_ROOT"], env["ANDROID_HOME"], NSHomeDirectory() + "/Library/Android/sdk"].compactMap { $0 }
        for home in homes {
            let path = name == "adb" ? "\(home)/platform-tools/adb" : "\(home)/emulator/emulator"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        throw ToolBoxError.executionFailed("Android SDK \(name) is not installed. Install Android Studio with Emulator and Platform Tools, then refresh.")
    }

    private func launchLongRunning(_ executable: String, _ arguments: [String], directory: URL) throws {
        try? applicationInputHandle?.close()
        applicationInputHandle = nil
        applicationProcess?.terminate()
        let process = Process()
        let input = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        // React Native/Flutter keep writing while their dev server runs.  A
        // non-drained Pipe eventually fills and freezes the child process.
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard self?.applicationProcess === process else { return }
                self?.applicationInputHandle = nil
                self?.applicationProcess = nil
            }
        }
        try process.run()
        applicationInputHandle = input.fileHandleForWriting
        applicationProcess = process
    }

    private func appendOutput(_ text: String) {
        output = String((output + (output.isEmpty ? "" : "\n\n") + text).suffix(30_000))
    }

    private func summary() -> String {
        let projectText = project.map { "Project: \($0.runtime.rawValue)" } ?? "Project: not detected"
        let deviceText = devices.map { "- \($0.id): \($0.name) [\($0.platform.rawValue), \($0.detail)]" }.joined(separator: "\n")
        return "\(projectText)\n\(statusMessage)\n\nDevices:\n\(deviceText.isEmpty ? "None found" : deviceText)"
    }

    private struct CommandResult { let output: String; let status: Int32 }

    private nonisolated func command(_ executable: String, _ arguments: [String], directory: URL?, timeoutSeconds: TimeInterval = 30.0) async throws -> CommandResult {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.currentDirectoryURL = directory
            // xcodebuild can produce megabytes of logs. Writing to an unread
            // Pipe can block the build indefinitely, so capture into a bounded-
            // lifetime file and read it once the process exits.
            let outputURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("microcode-device-command-\(UUID().uuidString).log")
            FileManager.default.createFile(atPath: outputURL.path, contents: nil)
            let outputHandle: FileHandle
            do {
                outputHandle = try FileHandle(forWritingTo: outputURL)
            } catch {
                continuation.resume(throwing: error)
                return
            }
            process.standardOutput = outputHandle
            process.standardError = outputHandle
            
            let lock = NSLock()
            var isResumed = false
            
            // Watchdog timer to kill hanging commands
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + timeoutSeconds)
            timer.setEventHandler {
                lock.lock()
                guard !isResumed else {
                    lock.unlock()
                    return
                }
                isResumed = true
                lock.unlock()
                
                if process.isRunning { process.terminate() }
                try? outputHandle.close()
                try? FileManager.default.removeItem(at: outputURL)
                continuation.resume(throwing: ToolBoxError.executionFailed("Command timed out after \(Int(timeoutSeconds))s: \(executable)"))
            }
            timer.resume()

            process.terminationHandler = { process in
                timer.cancel()
                lock.lock()
                guard !isResumed else {
                    lock.unlock()
                    return
                }
                isResumed = true
                lock.unlock()
                
                try? outputHandle.close()
                let data = (try? Data(contentsOf: outputURL)) ?? Data()
                let output = String(data: data, encoding: .utf8) ?? ""
                try? FileManager.default.removeItem(at: outputURL)
                if process.terminationStatus == 0 { continuation.resume(returning: CommandResult(output: output, status: process.terminationStatus)) }
                else { continuation.resume(throwing: ToolBoxError.executionFailed(output.isEmpty ? "\(executable) exited with status \(process.terminationStatus)." : output)) }
            }
            do {
                try process.run()
            } catch {
                timer.cancel()
                lock.lock()
                guard !isResumed else {
                    lock.unlock()
                    return
                }
                isResumed = true
                lock.unlock()
                continuation.resume(throwing: error)
            }
        }
    }

    /// Binary command variant for Android's PNG screen capture. The reader is
    /// started before the child can fill its pipe, eliminating per-frame
    /// temporary files and SSD I/O without risking a producer deadlock.
    private nonisolated func commandData(_ executable: String, _ arguments: [String], directory: URL?, timeoutSeconds: TimeInterval = 8.0) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.currentDirectoryURL = directory
            let outputPipe = Pipe()
            process.standardOutput = outputPipe
            process.standardError = FileHandle.nullDevice
            
            let lock = NSLock()
            var isResumed = false
            
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
            timer.schedule(deadline: .now() + timeoutSeconds)
            timer.setEventHandler {
                lock.lock()
                guard !isResumed else {
                    lock.unlock()
                    return
                }
                isResumed = true
                lock.unlock()
                
                if process.isRunning { process.terminate() }
                continuation.resume(throwing: ToolBoxError.executionFailed("Data command timed out after \(Int(timeoutSeconds))s: \(executable)"))
            }
            timer.resume()
            
            do {
                try process.run()
            } catch {
                timer.cancel()
                continuation.resume(throwing: error)
                return
            }
            let readHandle = outputPipe.fileHandleForReading
            DispatchQueue.global(qos: .userInitiated).async {
                let data = readHandle.readDataToEndOfFile()
                process.waitUntilExit()
                timer.cancel()
                lock.lock()
                guard !isResumed else {
                    lock.unlock()
                    return
                }
                isResumed = true
                lock.unlock()
                if process.terminationStatus == 0, !data.isEmpty {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: ToolBoxError.executionFailed("Android screen capture failed (status \(process.terminationStatus))."))
                }
            }
        }
    }
}
