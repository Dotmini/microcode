//
//  IdleStateCompactor.swift
//  MicroCode
//
//  High-performance, zero-jank Idle State Manager and Memory Compactor.
//  Executes on background E-Core to maintain an ultra-lean idle memory footprint (<= 50MB)
//  without causing UI stutters or frame drops.
//  Copyright © 2026 Dotmini Company Limited. All rights reserved.
//

import Foundation
import AppKit
import os

/// Manages application idle lifecycle and executes transparent state compression.
@MainActor
public final class IdleStateCompactor: ObservableObject {
    public static let shared = IdleStateCompactor()
    
    public enum LifecycleState: String, Sendable {
        case active = "Active"
        case settling = "Settling"
        case idleCompressed = "Idle (Compressed)"
    }
    
    @Published public private(set) var currentState: LifecycleState = .active
    @Published public private(set) var lastCompactedMemoryBytes: UInt64 = 0
    @Published public private(set) var totalMemorySavedBytes: Int = 0
    @Published public private(set) var isCompacting: Bool = false
    
    private var idleTimer: Timer?
    private var lastUserActivity: Date = .distantPast
    private var eventMonitor: Any?
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    /// Full compaction (compress inactive tabs, drop highlight / diff / markdown caches) only after a real break.
    /// Running it after a few seconds, or on every app switch, threw away caches the user needed again moments later
    /// and paid to rebuild them. Memory pressure from the kernel still triggers it immediately.
    private let defaultIdleThreshold: TimeInterval = 180.0
    private var isMonitoringStarted: Bool = false
    
    private init() {}
    
    /// Starts monitoring user interaction and idle state transitions.
    public func startMonitoring() {
        guard !isMonitoringStarted else { return }
        isMonitoringStarted = true
        URLCache.shared.memoryCapacity = 512 * 1024
        URLCache.shared.removeAllCachedResponses()
        setupEventMonitors()
        setupKernelMemoryPressureMonitor()
        resetIdleTimer(delay: defaultIdleThreshold)
        
        // Return startup allocator fragmentation back to the kernel without wiping active UI caches
        // that the user is immediately viewing. Full cache compaction runs after real idle or memory pressure.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) {
            Task.detached(priority: .background) {
                Self.relieveAllMallocZones()
            }
        }
    }
    
    private func setupKernelMemoryPressureMonitor() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in
                self?.performIdleCompaction()
            }
        }
        source.resume()
        self.memoryPressureSource = source
    }
    
    /// Record active user interaction (keystroke, click, scroll).
    /// Throttled to avoid 120Hz Timer allocation and @Published mutations during trackpad scrolling.
    public func recordActivity() {
        let now = Date()
        if currentState != .active {
            currentState = .active
            // Immediate wakeup: decompress only the currently selected file tab if needed
            AppState.shared?.decompressActiveFile()
            lastUserActivity = now
            resetIdleTimer(delay: defaultIdleThreshold)
            return
        }
        // Throttle timer resets to at most once every 2.0 seconds during continuous scrolling/typing
        guard now.timeIntervalSince(lastUserActivity) >= 2.0 else { return }
        lastUserActivity = now
        resetIdleTimer(delay: defaultIdleThreshold)
    }
    
    private func resetIdleTimer(delay: TimeInterval) {
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.performIdleCompaction()
            }
        }
    }
    
    private func setupEventMonitors() {
        // Local monitor for user actions inside any MicroCode window
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
            self?.recordActivity()
            return event
        }
        
        // Listen to window focus and backgrounding
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            // Switching apps is not idleness: only hand free heap pages back. The idle timer keeps running and
            // does the full pass if the user really stays away.
            Task.detached(priority: .background) {
                Self.relieveAllMallocZones()
            }
        }
        
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.recordActivity()
        }
    }
    
    /// Executes idle state compression and memory compaction.
    public func performIdleCompaction() {
        guard !isCompacting else { return }
        isCompacting = true
        if currentState != .idleCompressed { currentState = .idleCompressed }
        
        Task.detached(priority: .background) {
            var bytesSaved = 0
            
            // 1. Compress inactive open file buffers in AppState
            if let appState = await AppState.shared {
                bytesSaved += await appState.compressInactiveFiles()
            }
            
            // 2. Purge cached NSScrollViews, active highlight/diff/markdown/tool/AX caches
            await MainActor.run {
                SyntaxHighlightedCodeView.purgeNonVisibleViewCache()
                SyntaxHighlightingEngine.purgeQuickHighlightCache()
                DiffCacheManager.clearAll()
                MarkdownAttrCache.clearAll()
                AgentCodeAndDiffCache.clearAll()
                NativeComputerUseService.shared.clearCache()
                AgentToolBox.shared.purgeCaches()
                PreviewHotReloadEngine.shared.purgeLiveBufferOverrides()
            }
            
            // 3. Shut down idle heavyweight helper daemons (e.g. ~450MB OpenThai ONNX Python daemon) & native FFI sessions
            OpenThaiOCREngine.shared.stopDaemon()
            AgentDesktopFFILoader.shared.evictAllSessions()
            SyntaxCache.shared.purgeMemory()
            
            // 4. Purge system and network image/URL caches
            URLCache.shared.removeAllCachedResponses()
            
            // 5. Instruct Darwin kernel to release dirty heap pages across ALL malloc zones back to macOS
            Self.relieveAllMallocZones()
            
            let residentMemory = await PerformanceManager.shared.getResidentMemory()
            
            await MainActor.run {
                self.lastCompactedMemoryBytes = residentMemory
                self.totalMemorySavedBytes += bytesSaved
                self.isCompacting = false
                
                os_log(.info, log: .performance, "🍃 Idle Memory Compaction complete: Resident RAM is %{public}llu bytes, compressed %{public}d bytes", residentMemory, bytesSaved)
            }
        }
    }
    
    /// Light heap relief called after AI assistant streaming and tool executions complete.
    /// Returns free malloc pages to macOS without wiping Markdown/Diff caches while the user is actively reading.
    public nonisolated func performAIWorkloadCompaction() {
        Task.detached(priority: .background) {
            autoreleasepool {
                Self.relieveAllMallocZones()
                URLCache.shared.removeAllCachedResponses()
            }
        }
    }
    
    /// Relieves memory pressure across all active Darwin malloc zones and purgeable memory.
    public nonisolated static func relieveAllMallocZones() {
        #if os(macOS)
        malloc_zone_pressure_relief(nil, 0)
        var count: UInt32 = 0
        var zonesList: UnsafeMutablePointer<vm_address_t>?
        if malloc_get_all_zones(mach_task_self_, nil, &zonesList, &count) == KERN_SUCCESS, let zonesList = zonesList {
            for i in 0..<Int(count) {
                let address = zonesList[i]
                if let zone = UnsafeMutablePointer<malloc_zone_t>(bitPattern: UInt(address)) {
                    malloc_zone_pressure_relief(zone, 0)
                }
            }
        }
        if let purgeableZone = malloc_default_purgeable_zone() {
            malloc_zone_pressure_relief(purgeableZone, 0)
        }
        #endif
    }
}
