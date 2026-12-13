//
//  AIAgentTimelineAndMenus.swift
//  MicroCode
//
//  Created by Tirawat Nantamas
//  Copyright © 2024 Dotmini Company Limited. All rights reserved.
//

import SwiftUI
import Combine
import MicroCodeSupport
import MicroCodeAgentKit
import AppKit
import WebKit
import UniformTypeIdentifiers
import PDFKit
import AVKit
import AVFoundation

// MARK: - Chat List Row

struct ChatListRow: View {
    let chat: ChatSession
    let isActive: Bool
    let onSelect: () -> Void
    let onDelete: () -> Void
    
    @State private var isHovering = false
    
    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(chat.name)
                        .font(.system(size: 11, weight: isActive ? .semibold : .regular))
                        .foregroundColor(isActive ? .primary : .secondary)
                        .lineLimit(1)
                    
                    Text((chat.messageCount ?? chat.messages.count) == 0 ? "Empty" : "\(chat.messageCount ?? chat.messages.count) messages")
                        .font(.system(size: 9))
                        .foregroundColor(.secondary.opacity(0.7))
                }
                
                Spacer()
                
                if isHovering {
                    Button(action: onDelete) {
                        Text("Delete")
                            .font(.system(size: 9))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(isActive ? Color.primary.opacity(0.09) : (isHovering ? Color.primary.opacity(0.05) : Color.clear))
            .cornerRadius(4)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovering = hovering
        }
        .contextMenu {
            Button("Delete Chat", role: .destructive) {
                onDelete()
            }
        }
    }
}

// MARK: - Antigravity-Style Thinking & Reasoning Block

struct AntigravityThoughtBlockView: View {
    let content: String
    let durationSeconds: Int?
    var isActivelyStreaming: Bool = false
    
    @State private var isExpanded: Bool = false
    @State private var userToggled: Bool = false
    @State private var liveElapsedSeconds: Int = 1
    @State private var liveTimer: Timer? = nil
    
    private var isStreaming: Bool {
        isActivelyStreaming && durationSeconds == nil
    }
    
    private var durationText: String {
        if isStreaming {
            return "Thinking for \(liveElapsedSeconds)s"
        }
        if let d = durationSeconds, d > 0 {
            return "Thought for \(d)s"
        }
        return "Thought for \(max(1, liveElapsedSeconds))s"
    }

    private var liveThoughtPreview: String? {
        guard isStreaming && !isExpanded else { return nil }
        let lines = content.split(whereSeparator: \.isNewline)
        for rawLine in lines.reversed() {
            let cleaned = rawLine
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
            if cleaned.count >= 4 && cleaned != "..." && cleaned != "…" {
                return cleaned
            }
        }
        return nil
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // AGY-Style Minimalist Collapsible Thought Header ("Thought for 5s ›")
            Button(action: {
                userToggled = true
                withAnimation(.easeInOut(duration: 0.16)) {
                    isExpanded.toggle()
                }
            }) {
                HStack(spacing: 5) {
                    Text(durationText)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundColor(.secondary.opacity(isStreaming ? 0.88 : 0.78))
                        .fixedSize(horizontal: true, vertical: false)
                    
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(.secondary.opacity(0.6))
                    
                    if let snippet = liveThoughtPreview {
                        Text("· \(snippet)")
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundColor(.secondary.opacity(0.55))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            
            // Expanded Thought Body
            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
                    if cleanContent.isEmpty && isStreaming {
                        Text("Formulating reasoning steps…")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary.opacity(0.75))
                            .padding(.vertical, 2)
                    } else {
                        let visibleContent: String = {
                            guard isStreaming, cleanContent.count > 2200 else { return cleanContent }
                            let tail = String(cleanContent.suffix(2200))
                            if let nl = tail.firstIndex(of: "\n") {
                                return "…\n" + String(tail[tail.index(after: nl)...])
                            }
                            return "…" + tail
                        }()
                        let sections = parseThoughtSections(visibleContent)
                        ForEach(sections) { sec in
                            VStack(alignment: .leading, spacing: 4) {
                                if let title = sec.title, !title.isEmpty {
                                    Text(title)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(.primary.opacity(0.88))
                                }
                                
                                Text(sec.body)
                                    .font(.system(size: 12, design: .default))
                                    .foregroundColor(.secondary.opacity(0.82))
                                    .lineSpacing(3)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
                .padding(.leading, 12)
                .padding(.vertical, 4)
                .overlay(
                    HStack {
                        Rectangle()
                            .fill(Color.primary.opacity(0.14))
                            .frame(width: 1.5)
                        Spacer()
                    }
                )
                .transition(.opacity)
            }
        }
        .padding(.vertical, 2)
        .onAppear {
            if isStreaming {
                startLiveTimer()
            } else {
                if !userToggled { isExpanded = false }
            }
        }
        .onChange(of: isStreaming) { streaming in
            if streaming {
                startLiveTimer()
            } else {
                liveTimer?.invalidate()
                liveTimer = nil
                if !userToggled {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isExpanded = false
                    }
                }
            }
        }
        .onDisappear {
            liveTimer?.invalidate()
            liveTimer = nil
        }
    }
    
    private func startLiveTimer() {
        liveTimer?.invalidate()
        liveTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            DispatchQueue.main.async {
                self.liveElapsedSeconds += 1
            }
        }
    }
    
    private struct ThoughtSection: Identifiable {
        let id: Int
        let title: String?
        let body: String
    }
    
    private func parseThoughtSections(_ text: String) -> [ThoughtSection] {
        let paragraphs = text.components(separatedBy: "\n\n")
        var result: [ThoughtSection] = []
        var sectionIndex = 0
        
        for para in paragraphs {
            let trimmed = para.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            
            // Check for markdown bold heading at start: **Title**\nBody or **Title** Body
            if trimmed.hasPrefix("**") {
                let parts = trimmed.components(separatedBy: "**")
                if parts.count >= 3 {
                    let title = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                    let remainingBody = parts.dropFirst(2).joined(separator: "**").trimmingCharacters(in: .whitespacesAndNewlines)
                    result.append(ThoughtSection(id: sectionIndex, title: title, body: remainingBody.isEmpty ? trimmed : remainingBody))
                    sectionIndex += 1
                    continue
                }
            } else if trimmed.hasPrefix("### ") || trimmed.hasPrefix("## ") || trimmed.hasPrefix("# ") {
                let lines = trimmed.components(separatedBy: .newlines)
                let title = lines.first?.replacingOccurrences(of: "#", with: "").trimmingCharacters(in: .whitespaces)
                let body = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                result.append(ThoughtSection(id: sectionIndex, title: title, body: body.isEmpty ? trimmed : body))
                sectionIndex += 1
                continue
            }
            
            result.append(ThoughtSection(id: sectionIndex, title: nil, body: trimmed))
            sectionIndex += 1
        }
        
        return result.isEmpty ? [ThoughtSection(id: 0, title: nil, body: text)] : result
    }
}

// MARK: - Antigravity-Style Live Agent Thinking & Activity Tree

struct AgentThinkingView: View {
    let currentTool: String?
    let phase: AgentPhase
    
    @State private var elapsedSeconds: Int = 1
    @State private var isExpanded: Bool = true
    @State private var dotCount: Int = 1
    @State private var isPulsing: Bool = false
    @State private var rotationAngle: Double = 0
    @State private var elapsedTimer: Timer? = nil
    @State private var dotAnimTimer: Timer? = nil
    
    private var workingText: String {
        let dots = String(repeating: ".", count: dotCount)
        if let tool = currentTool, !tool.isEmpty {
            return "\(tool)\(dots)"
        }
        return "Autonomous agent executing\(dots)"
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                // Low-overhead discrete step indicator (avoids 60/120Hz CoreAnimation backdrop recomposition on GPU)
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.accentColor)
                    .rotationEffect(.degrees(rotationAngle))
                    .frame(width: 14, height: 14)
                
                Text(elapsedSeconds > 0 ? "Agent Working • \(elapsedSeconds)s" : "Agent Working")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.primary)
                
                // Live badge (updates at 1Hz with elapsed timer instead of 120Hz repeatForever)
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 5, height: 5)
                        .opacity(isPulsing ? 1.0 : 0.45)
                    
                    Text("LIVE")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(.green)
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.green.opacity(0.12))
                .cornerRadius(4)
                
                Spacer()
                
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        isExpanded.toggle()
                    }
                }) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
            
            if isExpanded {
                HStack(spacing: 6) {
                    Image(systemName: "terminal")
                        .font(.system(size: 9.5))
                        .foregroundColor(.secondary)
                    
                    Text(workingText)
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                }
                .padding(.leading, 4)
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.04))
        .cornerRadius(6)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(Color.accentColor.opacity(0.3), lineWidth: 1)
        )
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .onAppear {
            elapsedTimer?.invalidate()
            dotAnimTimer?.invalidate()
            isPulsing = true
            // Single lightweight 1Hz + 0.5Hz discrete tick (0% idle GPU vs 60/120fps repeatForever)
            elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
                Task { @MainActor in
                    elapsedSeconds += 1
                    isPulsing.toggle()
                }
            }
            dotAnimTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
                Task { @MainActor in
                    dotCount = (dotCount % 3) + 1
                    rotationAngle = (rotationAngle + 45).truncatingRemainder(dividingBy: 360)
                }
            }
        }
        .onDisappear {
            // Kill timers immediately when view leaves the hierarchy
            elapsedTimer?.invalidate()
            elapsedTimer = nil
            dotAnimTimer?.invalidate()
            dotAnimTimer = nil
        }
    }
}

// MARK: - Live Streaming Shell Command Output Card

struct LiveShellOutputCardView: View, Equatable {
    let execution: LiveShellExecution
    @State private var isExpanded: Bool = true
    @State private var elapsedSeconds: Int = 0
    @State private var timer: Timer? = nil

    static func == (lhs: LiveShellOutputCardView, rhs: LiveShellOutputCardView) -> Bool {
        lhs.execution == rhs.execution
    }

    private var commandSummary: String {
        let firstLine = execution.command
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines)
            .first ?? execution.command
        return firstLine.count > 96 ? String(firstLine.prefix(96)) + "…" : firstLine
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.14)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 7) {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.8)
                    Image(systemName: "terminal.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.accentColor)
                    Text(commandSummary)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundColor(.primary.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 6)
                    Text("LIVE · \(max(1, elapsedSeconds))s")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.green)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.12))
                        .cornerRadius(4)
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                let displayTail = execution.outputTail.trimmingCharacters(in: .newlines)
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(displayTail.isEmpty ? "Running in \(URL(fileURLWithPath: execution.cwd).lastPathComponent)…" : displayTail)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(displayTail.isEmpty ? .secondary : .primary.opacity(0.88))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                            Color.clear
                                .frame(height: 1)
                                .id("live-shell-bottom")
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 190)
                    .background(Color.black.opacity(0.24))
                    .cornerRadius(6)
                    .onChange(of: execution.totalOutputChars) { _ in
                        proxy.scrollTo("live-shell-bottom", anchor: .bottom)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.04))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.accentColor.opacity(0.22), lineWidth: 0.8)
        )
        .onAppear {
            elapsedSeconds = max(1, Int(Date().timeIntervalSince(execution.startedAt)))
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
                DispatchQueue.main.async {
                    self.elapsedSeconds = max(1, Int(Date().timeIntervalSince(execution.startedAt)))
                }
            }
        }
        .onDisappear {
            timer?.invalidate()
            timer = nil
        }
    }
}

// MARK: - Reasoning Effort Picker (Low / Medium / High / Max)

struct ReasoningEffortPickerView: View {
    @Binding var effort: AIReasoningEffort

    private var tint: Color {
        switch effort {
        case .low: return .secondary
        case .medium: return .accentColor
        case .high: return .purple
        case .max: return .orange
        }
    }

    var body: some View {
        Menu {
            Section("Reasoning Effort") {
                ForEach(AIReasoningEffort.allCases) { level in
                    Button {
                        effort = level
                    } label: {
                        HStack {
                            Label(level.displayName, systemImage: level.iconName)
                            if effort == level {
                                Spacer()
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 3.5) {
                Image(systemName: effort.iconName)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(tint)
                Text(effort.shortLabel)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.primary.opacity(0.85))
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .frame(height: 22)
            .background(tint.opacity(0.10))
            .overlay(
                RoundedRectangle(cornerRadius: 5)
                    .stroke(tint.opacity(0.24), lineWidth: 0.6)
            )
            .cornerRadius(5)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Reasoning Effort (\(effort.displayName)): \(effort.subtitle). Configures Anthropic thinking budget, Gemini thinkingConfig, and OpenAI/Codex reasoning_effort.")
    }
}

// MARK: - Antigravity (AGY) Minimalist Agent Action Timeline

struct ToolExecutionStepsView: View {
    let results: [ToolResultModel]
    var isStreaming: Bool = false
    @State private var isExpandedOverride: Bool? = nil
    
    private var isExpanded: Bool {
        isExpandedOverride ?? (isStreaming || results.count <= 4)
    }
    
    private var headerTitle: String {
        if let last = results.last {
            let headline = ToolActivityItemRow.summaryHeadline(for: last)
            if !isExpanded && results.count > 1 {
                return "\(headline) · \(results.count) steps"
            }
            return headline
        }
        return isStreaming ? "Working…" : "Completed \(results.count) step\(results.count == 1 ? "" : "s")"
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // AGY-Style Clean Borderless Collapsible Header
            Button(action: {
                withAnimation(.easeInOut(duration: 0.16)) {
                    isExpandedOverride = !isExpanded
                }
            }) {
                HStack(spacing: 5) {
                    Text(headerTitle)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundColor(.secondary.opacity(0.88))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundColor(.secondary.opacity(0.65))
                    
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            
            if isExpanded {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(Array(results.enumerated()), id: \.element.toolCallId) { _, result in
                        ToolActivityItemRow(result: result)
                    }
                    
                    if isStreaming {
                        HStack(spacing: 7) {
                            AIStreamingThreeDotsView(dotSize: 5, spacing: 4)
                            Text("Working…")
                                .font(.system(size: 12.5, weight: .regular))
                                .foregroundColor(.secondary.opacity(0.75))
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(.leading, 12)
                .padding(.vertical, 2)
            }
        }
        .padding(.vertical, 2)
    }
}

struct ToolActivityItemRow: View {
    let result: ToolResultModel
    @State private var showDetails: Bool = false
    @State private var isHoveringFilePill: Bool = false
    
    enum RowStyle {
        case fileAnalyze(fileName: String, lineRange: String?)
        case fileEdit(verb: String, fileName: String, added: Int, removed: Int)
        case commandRun(summary: String, exitNote: String?)
        case generic(verb: String, detail: String)
    }

    @discardableResult
    private func openTargetFileInPreviewDock(fallbackFileName: String? = nil, lineRangeString: String? = nil) -> Bool {
        let params = AgentToolBox.normalizeToolParams(result.toolParams ?? [:])
        var startLine = (params["StartLine"] as? Int) ?? (params["start_line"] as? Int) ?? (params["startLine"] as? Int)
        var endLine = (params["EndLine"] as? Int) ?? (params["end_line"] as? Int) ?? (params["endLine"] as? Int)
        if startLine == nil, let lr = lineRangeString, let parsed = PreviewDockService.parseLineFragment(lr) {
            startLine = parsed.start
            endLine = parsed.end
        }

        let explicitPath = (params["path"] as? String)
            ?? (params["TargetFile"] as? String)
            ?? (params["AbsolutePath"] as? String)
            ?? (params["file_path"] as? String)
            ?? (params["Path"] as? String)
            ?? ((params["paths"] as? [String])?.first)

        if let explicitPath, !explicitPath.isEmpty {
            if PreviewDockService.shared.openFileFromReference(
                explicitPath,
                defaultStartLine: startLine,
                defaultEndLine: endLine
            ) {
                return true
            }
        }

        // Fallback: try extracting full path from output or resolving fallbackFileName in workspace
        if let range = result.output.range(of: #"/[^\s\n:"']+\.[a-zA-Z0-9]+"#, options: .regularExpression) {
            let candidate = String(result.output[range])
            if PreviewDockService.shared.openFileFromReference(
                candidate,
                defaultStartLine: startLine,
                defaultEndLine: endLine
            ) {
                return true
            }
        }

        if let fallbackFileName, !fallbackFileName.isEmpty {
            return PreviewDockService.shared.openFileFromReference(
                fallbackFileName,
                defaultStartLine: startLine,
                defaultEndLine: endLine
            )
        }
        return false
    }
    
    static func summaryHeadline(for result: ToolResultModel) -> String {
        let params = AgentToolBox.normalizeToolParams(result.toolParams ?? [:])
        let targetFile = (params["path"] as? String) ?? (params["TargetFile"] as? String) ?? (params["AbsolutePath"] as? String) ?? (params["file_path"] as? String)
        let fileName = targetFile.map {
            URL(fileURLWithPath: $0).lastPathComponent.trimmingCharacters(in: CharacterSet(charactersIn: "{}\"'"))
        }
        
        if let summary = (params["toolSummary"] as? String) ?? (params["description"] as? String), !summary.isEmpty {
            return summary
        }
        switch result.toolName {
        case "file_read", "read_file", "view_file", "multi_file_read":
            return "Analyzed \(fileName ?? "source file")"
        case "file_write", "replace_in_file", "multi_replace_in_file", "write_to_file", "patch_file", "apply_patch":
            return "Edited \(fileName ?? "file")"
        case "shell", "run_command":
            if let cmd = (params["command"] as? String) ?? (params["CommandLine"] as? String) {
                let firstLine = cmd.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first ?? cmd
                return "Ran \(String(firstLine.prefix(64)))"
            }
            return "Ran terminal command"
        case "grep_search", "file_search", "find_symbol":
            let q = (params["query"] as? String) ?? (params["pattern"] as? String) ?? (params["symbol"] as? String) ?? "codebase"
            return "Searched \(String(q.prefix(44)))"
        case "list_directory_tree", "list_dir":
            return "Listed \(fileName ?? "workspace")"
        case "preview_control", "ide_browser":
            let action = (params["action"] as? String) ?? "preview"
            return "Previewed \(action)"
        default:
            return "Executed \(result.toolName.replacingOccurrences(of: "_", with: " "))"
        }
    }
    
    private var rowStyle: RowStyle {
        let preview = result.outputPreview
        let params = AgentToolBox.normalizeToolParams(result.toolParams ?? [:])
        var lineInfo: String? = nil
        
        if let startLine = params["StartLine"] as? Int, let endLine = params["EndLine"] as? Int {
            lineInfo = "#L\(startLine)-\(endLine)"
        } else if let lineMatch = preview.range(of: #"#L\d+(-\d+)?"#, options: .regularExpression) {
            lineInfo = String(preview[lineMatch])
        }
        
        let targetFile = (params["path"] as? String) ?? (params["TargetFile"] as? String) ?? (params["AbsolutePath"] as? String) ?? (params["file_path"] as? String)
        let resolvedFileName = (targetFile != nil ? URL(fileURLWithPath: targetFile!).lastPathComponent : extractFileName(preview))?
            .trimmingCharacters(in: CharacterSet(charactersIn: "{}\"'"))
        
        switch result.toolName {
        case "file_read", "read_file", "view_file":
            let name = resolvedFileName ?? "source file"
            let lines = lineInfo ?? (result.outputLineCount > 1 ? "#L1-\(min(350, result.outputLineCount))" : nil)
            return .fileAnalyze(fileName: name, lineRange: lines)
            
        case "multi_file_read":
            if let paths = params["paths"] as? [String], let first = paths.first {
                let name = URL(fileURLWithPath: first).lastPathComponent
                let countStr = paths.count > 1 ? " (+\(paths.count - 1) more)" : ""
                return .fileAnalyze(fileName: "\(name)\(countStr)", lineRange: nil)
            }
            return .fileAnalyze(fileName: "project files", lineRange: nil)
            
        case "file_write", "replace_in_file", "multi_replace_in_file", "write_to_file", "patch_file", "apply_patch":
            let name = resolvedFileName ?? "file"
            let stats = computeDiffLineStats(params: params, output: preview)
            return .fileEdit(verb: "Edited", fileName: name, added: stats.added, removed: stats.removed)
            
        case "shell", "run_command":
            let summaryText: String = {
                if let summary = (params["toolSummary"] as? String) ?? (params["description"] as? String), !summary.isEmpty {
                    return summary.lowercased()
                }
                if let cmd = (params["command"] as? String) ?? (params["CommandLine"] as? String) {
                    let cleanCmd = cmd.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).first ?? cmd
                    return String(cleanCmd.prefix(68))
                }
                return "terminal command"
            }()
            let exitNote: String? = result.success ? nil : "Exited with code 1"
            return .commandRun(summary: summaryText, exitNote: exitNote)
            
        case "preview_control", "ide_browser":
            let action = (params["action"] as? String) ?? "open"
            let target = (params["url"] as? String) ?? (params["path"] as? String) ?? "live preview"
            return .generic(verb: "Previewed", detail: "\(target) (\(action))")
            
        case "device_runtime":
            let action = (params["action"] as? String) ?? "run"
            return .generic(verb: "Device", detail: action)
            
        case "grep_search", "file_search", "find_symbol":
            let query = (params["query"] as? String) ?? (params["pattern"] as? String) ?? (params["symbol"] as? String) ?? extractQuery(preview)
            return .generic(verb: "Searched", detail: String(query.prefix(48)))
            
        case "list_directory_tree", "list_dir":
            let dirName = resolvedFileName ?? "workspace"
            return .generic(verb: "Listed", detail: dirName)
            
        case "create_directory":
            let dirName = resolvedFileName ?? "directory"
            return .generic(verb: "Created", detail: dirName)
            
        case "rename_file":
            let oldName = (params["old_path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } ?? resolvedFileName ?? "file"
            let newName = (params["new_path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }
            let detail = newName != nil ? "\(oldName) → \(newName!)" : oldName
            return .generic(verb: "Renamed", detail: detail)
            
        case "delete_file":
            let name = resolvedFileName ?? "file"
            return .generic(verb: "Deleted", detail: name)
            
        case "git_status":
            return .generic(verb: "Inspected", detail: "git status")
            
        case "git_diff":
            return .generic(verb: "Inspected", detail: "git diff")
            
        default:
            let cleanName = result.toolName.replacingOccurrences(of: "_", with: " ")
            return .generic(verb: "Ran", detail: cleanName)
        }
    }
    
    private func computeDiffLineStats(params: [String: Any], output: String) -> (added: Int, removed: Int) {
        let oldStr = (params["old_text"] as? String)
            ?? (params["old_str"] as? String)
            ?? (params["Target"] as? String)
            ?? (params["target"] as? String)
            ?? (params["search"] as? String)
            ?? (params["TargetContent"] as? String)
        let newStr = (params["new_text"] as? String)
            ?? (params["new_str"] as? String)
            ?? (params["Replacement"] as? String)
            ?? (params["replacement"] as? String)
            ?? (params["replace"] as? String)
            ?? (params["ReplacementContent"] as? String)
        
        if let oldStr = oldStr, let newStr = newStr {
            let oldLines = oldStr.isEmpty ? [] : oldStr.components(separatedBy: .newlines)
            let newLines = newStr.isEmpty ? [] : newStr.components(separatedBy: .newlines)
            let oldSet = NSCountedSet(array: oldLines)
            var added = 0
            for line in newLines {
                if oldSet.count(for: line) > 0 {
                    oldSet.remove(line)
                } else {
                    added += 1
                }
            }
            var removed = 0
            for item in oldSet {
                removed += oldSet.count(for: item)
            }
            if added == 0 && removed == 0 && oldStr != newStr {
                return (max(1, newLines.count), max(1, oldLines.count))
            }
            return (added, removed)
        }
        
        if let content = (params["content"] as? String) ?? (params["CodeContent"] as? String) ?? (params["Content"] as? String) {
            let count = max(1, content.components(separatedBy: .newlines).count)
            return (count, 0)
        }
        
        if let match = output.range(of: #"\+(\d+)\s+-(\d+)"#, options: .regularExpression) {
            let sub = String(output[match])
            let nums = sub.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }
            if nums.count >= 2 {
                return (nums[0], nums[1])
            }
        }
        return (1, 1)
    }
    
    @ViewBuilder
    private func fileTypeBadge(for fileName: String) -> some View {
        ProgrammingLanguageIconView(fileName: fileName, size: 14)
    }
    
    private func extractFileName(_ text: String) -> String? {
        if let range = text.range(of: #"/[^\s\n:{}"']+\.[a-zA-Z0-9]+"#, options: .regularExpression) {
            let path = String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;)'\"{}"))
            return URL(fileURLWithPath: path).lastPathComponent
        }
        if let range = text.range(of: #"/[^\s\n:{}"']+"#, options: .regularExpression) {
            let path = String(text[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;)'\"{}"))
            let last = URL(fileURLWithPath: path).lastPathComponent
            if !last.isEmpty && last != "/" {
                return last
            }
        }
        return nil
    }
    
    private func extractQuery(_ text: String) -> String {
        if let firstLine = text.components(separatedBy: .newlines).first, !firstLine.isEmpty {
            return String(firstLine.prefix(40))
        }
        return "codebase"
    }
    
    static func extractedScreenshotPaths(from result: ToolResultModel) -> [String] {
        var found: [String] = []
        var seen = Set<String>()
        let output = result.output
        let params = result.toolParams ?? [:]
        let wsRoot = AgentToolBox.shared.workspaceRoot ?? AppState.shared?.workspaceFolder?.path
        
        func recordIfValid(_ rawCandidate: String) {
            var cleaned = rawCandidate.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r\"'()[]<>.,;"))
            if cleaned.hasPrefix("file://") {
                cleaned = String(cleaned.dropFirst("file://".count))
                cleaned = cleaned.removingPercentEncoding ?? cleaned
            }
            guard !cleaned.isEmpty else { return }
            let lower = cleaned.lowercased()
            guard lower.hasSuffix(".png") || lower.hasSuffix(".jpg") || lower.hasSuffix(".jpeg") || lower.hasSuffix(".webp") else { return }
            let resolved: String
            if cleaned.hasPrefix("/") {
                resolved = cleaned
            } else if cleaned.hasPrefix("~") {
                resolved = (cleaned as NSString).expandingTildeInPath
            } else if let ws = wsRoot, !ws.isEmpty {
                resolved = (ws as NSString).appendingPathComponent(cleaned)
            } else {
                return
            }
            guard !seen.contains(resolved), FileManager.default.fileExists(atPath: resolved) else { return }
            seen.insert(resolved)
            found.append(resolved)
        }
        
        // 1. Check explicit [SCREENSHOT_PATH: ...] marker
        if let range = output.range(of: #"\[SCREENSHOT_PATH:\s*([^\]]+)\]"#, options: .regularExpression) {
            let sub = String(output[range])
                .replacingOccurrences(of: "[SCREENSHOT_PATH:", with: "")
                .replacingOccurrences(of: "]", with: "")
            recordIfValid(sub)
        }
        
        // 2. Check snapshot saved to ...
        if let range = output.range(of: #"saved to\s+(/[^\s\(\)\n]+\.(?:png|jpg|jpeg|webp))"#, options: .regularExpression) {
            let sub = String(output[range]).replacingOccurrences(of: "saved to", with: "")
            recordIfValid(sub)
        }
        
        // 3. Check tool parameters (output_path / filePath / path for screenshot actions)
        let actionStr = ((params["action"] as? String) ?? (params["operation"] as? String) ?? "").lowercased()
        if actionStr == "screenshot" || actionStr == "snapshot" || result.toolName == "preview_control" || result.toolName == "ide_browser" {
            if let outParam = (params["output_path"] as? String) ?? (params["filePath"] as? String) ?? (params["path"] as? String) {
                recordIfValid(outParam)
            }
        }
        
        // 4. Check shell commands that generated preview_screenshot.png or similar
        if result.toolName == "shell" || result.toolName == "run_command" {
            let cmd = (params["command"] as? String) ?? (params["CommandLine"] as? String) ?? ""
            let combined = cmd + "\n" + output
            if let regex = try? NSRegularExpression(pattern: #"([/\w\-\._~]*(?:screenshot|snapshot|preview_cap|webapp_cap)[/\w\-\._]*\.(?:png|jpg|jpeg|webp))"#, options: [.caseInsensitive]) {
                let ns = combined as NSString
                for match in regex.matches(in: combined, options: [], range: NSRange(location: 0, length: ns.length)) {
                    recordIfValid(ns.substring(with: match.range))
                }
            }
        }
        
        return found
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                switch rowStyle {
                case .fileAnalyze(let fileName, let lineRange):
                    Text("Analyzed")
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundColor(.secondary.opacity(0.82))
                    
                    Button(action: {
                        if !openTargetFileInPreviewDock(fallbackFileName: fileName, lineRangeString: lineRange) {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                showDetails.toggle()
                            }
                        }
                    }) {
                        HStack(spacing: 5) {
                            fileTypeBadge(for: fileName)
                            
                            Text(fileName)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundColor(isHoveringFilePill ? .accentColor : .primary.opacity(0.95))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            
                            if let lines = lineRange {
                                Text(lines)
                                    .font(.system(size: 12, weight: .regular))
                                    .foregroundColor(.secondary.opacity(0.72))
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(isHoveringFilePill ? Color.primary.opacity(0.09) : Color.primary.opacity(0.035))
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        isHoveringFilePill = hovering
                    }
                    .help("Click to preview \(fileName) in Right Split Pane")
                    
                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showDetails.toggle()
                        }
                    }) {
                        Image(systemName: showDetails ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(.secondary.opacity(0.55))
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(showDetails ? "Hide inline snippet" : "Show inline snippet")
                    
                case .fileEdit(let verb, let fileName, let added, let removed):
                    Text(verb)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundColor(.secondary.opacity(0.82))
                    
                    Button(action: {
                        if !openTargetFileInPreviewDock(fallbackFileName: fileName, lineRangeString: nil) {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                showDetails.toggle()
                            }
                        }
                    }) {
                        HStack(spacing: 5) {
                            fileTypeBadge(for: fileName)
                            
                            Text(fileName)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundColor(isHoveringFilePill ? .accentColor : .primary.opacity(0.95))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(isHoveringFilePill ? Color.primary.opacity(0.09) : Color.primary.opacity(0.035))
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        isHoveringFilePill = hovering
                    }
                    .help("Click to preview \(fileName) in Right Split Pane")

                    // Clickable +N -M Diff Badge -> Opens Diff directly in Right Split Pane
                    Button(action: {
                        if let pair = extractedEditDiffPair() {
                            PreviewDockService.shared.openDiff(
                                id: "tooldiff:\(result.toolCallId)",
                                title: fileName,
                                oldContent: pair.old,
                                newContent: pair.new,
                                makeActive: true
                            )
                        } else if !openTargetFileInPreviewDock(fallbackFileName: fileName, lineRangeString: nil) {
                            withAnimation(.easeInOut(duration: 0.15)) {
                                showDetails.toggle()
                            }
                        }
                    }) {
                        HStack(spacing: 4) {
                            if added > 0 || removed == 0 {
                                Text("+\(added)")
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundColor(Color(red: 0.25, green: 0.78, blue: 0.38))
                            }
                            if removed > 0 {
                                Text("-\(removed)")
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundColor(Color(red: 0.96, green: 0.33, blue: 0.31))
                            }
                        }
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.primary.opacity(0.04))
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Click to inspect Diff for \(fileName) in Right Split Pane")
                    
                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showDetails.toggle()
                        }
                    }) {
                        Image(systemName: showDetails ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(.secondary.opacity(0.55))
                            .frame(width: 16, height: 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(showDetails ? "Hide inline diff" : "Show inline diff")
                    
                case .commandRun(let summary, let exitNote):
                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showDetails.toggle()
                        }
                    }) {
                        HStack(spacing: 6) {
                            Text("Ran \(summary)")
                                .font(.system(size: 12.5, weight: .regular))
                                .foregroundColor(.secondary.opacity(0.82))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            
                            if let exitNote = exitNote {
                                Text("· \(exitNote)")
                                    .font(.system(size: 12.5, weight: .regular))
                                    .foregroundColor(.secondary.opacity(0.75))
                            }
                            
                            Image(systemName: showDetails ? "chevron.down" : "chevron.right")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundColor(.secondary.opacity(0.6))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    
                case .generic(let verb, let detail):
                    Button(action: {
                        if result.toolName == "preview_control" || result.toolName == "ide_browser" {
                            AppState.shared?.showPreviewInspector(tab: "web")
                        }
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showDetails.toggle()
                        }
                    }) {
                        HStack(spacing: 6) {
                            Text("\(verb) \(detail)")
                                .font(.system(size: 12.5, weight: .regular))
                                .foregroundColor(.secondary.opacity(0.82))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            
                            Image(systemName: showDetails ? "chevron.down" : "chevron.right")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundColor(.secondary.opacity(0.6))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                
                Spacer(minLength: 0)
            }
            
            if showDetails {
                let theme = AppState.shared?.appTheme ?? .dark
                let detailCanvas = theme.isGlass ? Color.primary.opacity(0.04) : Color(nsColor: theme.editorBackground)
                if let pair = extractedEditDiffPair() {
                    let entry = DiffCacheManager.getOrComputeDiffEntry(
                        id: "inline-tool-diff:\(result.toolCallId)",
                        old: pair.old,
                        new: pair.new
                    )
                    let previewLines = entry.lines.prefix(28)
                    let baseTextColor = Color(nsColor: theme.editorText)
                    let lineNumColor = Color(nsColor: theme.commentColor).opacity(0.75)

                    ScrollView(.horizontal, showsIndicators: true) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(previewLines)) { diffLine in
                                if diffLine.type == .hunkHeader {
                                    HStack(spacing: 0) {
                                        Rectangle().fill(Color.cyan.opacity(0.85)).frame(width: 2.5, height: 19)
                                        Text(diffLine.text)
                                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                            .foregroundColor(.cyan.opacity(0.9))
                                            .padding(.horizontal, 10)
                                        Spacer(minLength: 0)
                                    }
                                    .frame(minWidth: entry.minContentWidth, minHeight: 19, maxHeight: 19, alignment: .leading)
                                    .background(Color.cyan.opacity(theme.isDark ? 0.09 : 0.07))
                                } else {
                                    HStack(spacing: 0) {
                                        Rectangle().fill(diffLine.accentColor).frame(width: 2.5, height: 18)
                                        Text(diffLine.gutterNumbers)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundColor(lineNumColor)
                                            .frame(width: 60, alignment: .trailing)
                                            .padding(.trailing, 5)
                                        Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 1, height: 18)
                                        Text(diffLine.prefix)
                                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                            .foregroundColor(diffLine.prefixColor)
                                            .frame(width: 16, alignment: .center)
                                        Text(diffLine.displayText)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(diffLine.type == .deletion ? baseTextColor.opacity(0.76) : baseTextColor)
                                            .lineLimit(1)
                                            .fixedSize(horizontal: true, vertical: false)
                                            .padding(.trailing, 16)
                                        Spacer(minLength: 0)
                                    }
                                    .frame(minWidth: entry.minContentWidth, minHeight: 18, maxHeight: 18, alignment: .leading)
                                    .background(
                                        diffLine.type == .addition ? Color.green.opacity(theme.isDark ? 0.15 : 0.12) :
                                        (diffLine.type == .deletion ? Color.red.opacity(theme.isDark ? 0.14 : 0.10) : Color.clear)
                                    )
                                }
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    .background(detailCanvas)
                    .cornerRadius(6)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12), lineWidth: 1))
                    .padding(.leading, 12)
                } else {
                    let rawOutput = result.success ? result.output : (result.error ?? result.output)
                    let trimmedOutput = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
                    Text(trimmedOutput.isEmpty ? "(Completed)" : String(trimmedOutput.prefix(1500)))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(result.success ? Color(nsColor: theme.editorText).opacity(0.8) : .red.opacity(0.85))
                        .lineLimit(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(detailCanvas)
                        .cornerRadius(6)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.10), lineWidth: 1))
                        .padding(.leading, 12)
                }
            }
        }
    }

    private func extractedEditDiffPair() -> (old: String, new: String)? {
        let params = AgentToolBox.normalizeToolParams(result.toolParams ?? [:])
        let oldStr = (params["old_str"] as? String)
            ?? (params["Target"] as? String)
            ?? (params["target"] as? String)
            ?? (params["search"] as? String)
            ?? (params["TargetContent"] as? String)
        let newStr = (params["new_str"] as? String)
            ?? (params["Replacement"] as? String)
            ?? (params["replacement"] as? String)
            ?? (params["replace"] as? String)
            ?? (params["ReplacementContent"] as? String)
        if let oldStr, let newStr {
            return (oldStr, newStr)
        }
        if ["file_write", "write_to_file"].contains(result.toolName),
           let content = (params["content"] as? String) ?? (params["CodeContent"] as? String) ?? (params["Content"] as? String) {
            return ("", content)
        }
        return nil
    }
}

// MARK: - Sleek Project Workspace Dropdown (Matching media_1787685893773.png)

struct ProjectWorkspaceSelectorMenu: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject var agent = AgentService.shared
    @Binding var isPresented: Bool
    @State private var searchText = ""
    
    private var availableProjects: [(name: String, path: String)] {
        var list: [(name: String, path: String)] = []
        var seen = Set<String>()
        
        if let current = appState.workspaceFolder?.path, !current.isEmpty {
            list.append((URL(fileURLWithPath: current).lastPathComponent, current))
            seen.insert(current)
        }
        
        for g in agent.projectGroups {
            if let p = g.projectPath, !p.isEmpty, !seen.contains(p) {
                list.append((g.projectName, p))
                seen.insert(p)
            }
        }
        
        if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return list
        } else {
            let q = searchText.lowercased()
            return list.filter { $0.name.lowercased().contains(q) || $0.path.lowercased().contains(q) }
        }
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Search Bar
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                TextField("Search", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.8))
            .cornerRadius(6)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12), lineWidth: 1))
            .padding(.horizontal, 8)
            .padding(.top, 8)
            
            // Projects List
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(availableProjects, id: \.path) { proj in
                        let isSelected = (appState.workspaceFolder?.path == proj.path)
                        Button(action: {
                            selectProject(proj.path)
                        }) {
                            HStack(spacing: 8) {
                                Image(systemName: "folder")
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                                Text(proj.name)
                                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                                    .foregroundColor(.primary)
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundColor(.accentColor)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(isSelected ? Color.primary.opacity(0.08) : Color.clear)
                            .cornerRadius(5)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 6)
            }
            .frame(maxHeight: 180)
            
            Divider().padding(.horizontal, 4)
            
            // Actions matching user's screenshot
            VStack(alignment: .leading, spacing: 2) {
                Button(action: openNewProjectPicker) {
                    HStack(spacing: 8) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Text("New Project")
                            .font(.system(size: 11.5))
                            .foregroundColor(.primary)
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                
                Button(action: quickStartAction) {
                    let generated = nextQuickStartFolderInfo()
                    HStack(spacing: 8) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 11))
                            .foregroundColor(.accentColor)
                        Text("Quick Start")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.primary)
                        Spacer()
                        Text(generated.name)
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.primary.opacity(0.06))
                            .cornerRadius(4)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Auto-generate a new project folder (\(nextQuickStartFolderInfo().name)) and start immediately")
                
                Button(action: noProjectAction) {
                    HStack(spacing: 8) {
                        Image(systemName: "slash.circle")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Text("No Project")
                            .font(.system(size: 11.5))
                            .foregroundColor(.primary)
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
        }
        .frame(width: 250)
        .background(Color(nsColor: appState.appTheme.panelBackground))
    }
    
    private func quickStartParentDirectory() -> URL {
        return WorkspaceStoragePaths.defaultProjectsRootDirectory()
    }
    
    private func nextQuickStartFolderInfo() -> (name: String, url: URL) {
        let parent = quickStartParentDirectory()
        let fm = FileManager.default
        let existingNames = Set(agent.projectGroups.map { $0.projectName.lowercased() })
        
        var index = 1
        while index < 1000 {
            let candidateName = String(format: "QuickStart-%02d", index)
            let candidateURL = parent.appendingPathComponent(candidateName, isDirectory: true)
            if !fm.fileExists(atPath: candidateURL.path) && !existingNames.contains(candidateName.lowercased()) {
                return (candidateName, candidateURL)
            }
            index += 1
        }
        
        let formatter = DateFormatter()
        formatter.dateFormat = "MMdd-HHmmss"
        let fallbackName = "QuickStart-\(formatter.string(from: Date()))"
        return (fallbackName, parent.appendingPathComponent(fallbackName, isDirectory: true))
    }
    
    private func quickStartAction() {
        let info = nextQuickStartFolderInfo()
        do {
            try FileManager.default.createDirectory(at: info.url, withIntermediateDirectories: true)
        } catch {
            print("[QuickStart] Failed to create directory at \(info.url.path): \(error)")
        }
        AppState.recordRecentWorkspace(url: info.url)
        selectProject(info.url.path)
    }
    
    private func selectProject(_ path: String) {
        guard !path.isEmpty else { return }
        let url = URL(fileURLWithPath: path)
        let keepAgentSurface = (appState.editorMode == .aiAgent)
        agent.setWorkspace(path)
        Task { @MainActor in
            await appState.openWorkspace(url: url, autoOpenEntryFile: !keepAgentSurface)
            agent.setWorkspace(path)
        }
        isPresented = false
    }
    
    private func openNewProjectPicker() {
        isPresented = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false
            panel.directoryURL = WorkspaceStoragePaths.defaultProjectsRootDirectory()
            panel.prompt = "Select Project Folder"
            panel.message = "Select an existing folder or create a new project directory"
            
            if panel.runModal() == .OK, let url = panel.url {
                selectProject(url.path)
            }
        }
    }
    
    private func noProjectAction() {
        appState.workspaceFolder = nil
        agent.setWorkspace("")
        isPresented = false
    }
}

// MARK: - SubAgent Selector & Deployment Dropdown Menu

struct SubAgentSelectorMenu: View {
    @EnvironmentObject var appState: AppState
    @Binding var selectedType: String
    @Binding var isPresented: Bool
    @ObservedObject private var harness = SubAgentHarness.shared
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack {
                Text("Select Agent Mode")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                
                Spacer()
                
                let activeCount = harness.activeSubagents.filter { $0.state == .running }.count
                if activeCount > 0 {
                    HStack(spacing: 4) {
                        Circle().fill(Color.primary.opacity(0.8)).frame(width: 5, height: 5)
                        Text("\(activeCount) Running")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.06))
                    .cornerRadius(4)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            
            Divider()
                .opacity(0.4)
            
            ScrollView {
                VStack(spacing: 2) {
                    // Main Agent
                    agentOptionRow(
                        type: "main",
                        icon: "bolt.fill",
                        title: "Main Agent",
                        subtitle: "Autonomous orchestrator with multi-agent delegation"
                    )
                    
                    Divider()
                        .opacity(0.3)
                        .padding(.vertical, 4)
                    
                    HStack {
                        Text("MULTI-AGENT TEAMS")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundColor(.secondary.opacity(0.6))
                        Spacer()
                        Button {
                            isPresented = false
                            harness.showSquadBuilderSheet = true
                        } label: {
                            Text("+ Custom Team")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.top, 2)
                    .padding(.bottom, 2)
                    
                    ForEach(harness.squadPresets) { preset in
                        agentOptionRow(
                            type: "squad:\(preset.id)",
                            icon: preset.icon == "crown.fill" ? "square.stack.3d.up" : preset.icon,
                            title: preset.name.replacingOccurrences(of: "CEO ", with: ""),
                            subtitle: preset.subtitle
                        )
                    }
                    
                    Divider()
                        .opacity(0.3)
                        .padding(.vertical, 4)
                    
                    Text("SPECIALIZED SUBAGENTS")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(.secondary.opacity(0.6))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.top, 2)
                        .padding(.bottom, 2)
                    
                    // Built-in & Registered SubAgents
                    ForEach(Array(harness.registeredDefinitions.values.sorted(by: { $0.name < $1.name }))) { def in
                        agentOptionRow(
                            type: def.name,
                            icon: subagentIcon(def.name),
                            title: def.role,
                            subtitle: def.description
                        )
                    }
                }
                .padding(6)
            }
            .frame(maxHeight: 330)
            
            Divider()
                .opacity(0.4)
            
            // Bottom Action Controls
            HStack {
                Button(action: {
                    isPresented = false
                    harness.showSquadBuilderSheet = true
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 10))
                        Text("Customize Squad")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundColor(.accentColor)
                }
                .buttonStyle(.plain)
                
                Text("•")
                    .foregroundColor(.secondary.opacity(0.4))
                
                Button(action: {
                    isPresented = false
                    harness.showSubAgentMonitor = true
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "cpu")
                            .font(.system(size: 10))
                        Text("Monitor HUD")
                            .font(.system(size: 10.5, weight: .regular))
                    }
                    .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                
                Spacer()
                
                if !harness.activeSubagents.filter({ $0.state == .running }).isEmpty {
                    Button(action: {
                        harness.killAllSubagents()
                        isPresented = false
                    }) {
                        Text("Kill All")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.red.opacity(0.9))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.02))
        }
        .frame(width: 300)
        .background(Color(nsColor: appState.appTheme.panelBackground))
    }
    
    @ViewBuilder
    private func agentOptionRow(type: String, icon: String, title: String, subtitle: String) -> some View {
        let isSelected = selectedType == type
        Button(action: {
            selectedType = type
            isPresented = false
        }) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundColor(isSelected ? .primary : .secondary.opacity(0.8))
                    .frame(width: 16, height: 16)
                    .padding(.top, 2)
                
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(title)
                            .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                            .foregroundColor(.primary)
                        
                        Spacer()
                        
                        if isSelected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(.primary)
                        }
                    }
                    
                    Text(subtitle)
                        .font(.system(size: 9.5))
                        .foregroundColor(.secondary.opacity(0.85))
                        .lineLimit(2)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(isSelected ? Color.primary.opacity(0.07) : Color.clear)
            .cornerRadius(6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
    
    private func subagentIcon(_ name: String) -> String {
        switch name {
        case "architect": return "square.stack.3d.up"
        case "frontend_engineer": return "macwindow"
        case "backend_engineer": return "server.rack"
        case "bug_hunter": return "wrench.and.screwdriver"
        case "test_runner": return "checkmark.seal"
        case "security_auditor": return "shield"
        default: return "cube"
        }
    }
}

// MARK: - Agent Target Environment Menu (Local vs Remote SSH / Cloud)

struct AgentTargetEnvironmentMenu: View {
    @ObservedObject private var toolBox = AgentToolBox.shared
    @ObservedObject private var remoteManager = RemoteConnectionManager.shared
    @Binding var showingAddServer: Bool
    
    var body: some View {
        Menu {
            // Local Mac
            Button {
                toolBox.executionTarget = .local
            } label: {
                HStack {
                    Label("Local Mac (Native)", systemImage: "desktopcomputer")
                    if toolBox.executionTarget.isLocal {
                        Image(systemName: "checkmark")
                    }
                }
            }
            
            Divider()
            
            // Remote Servers Header
            Text("REMOTE SERVERS / CLOUD")
            
            let servers = remoteManager.servers
            if servers.isEmpty {
                Text("No SSH servers configured")
            } else {
                ForEach(servers) { server in
                    Button {
                        toolBox.executionTarget = .remote(server)
                    } label: {
                        HStack {
                            let labelText = "\(server.name) (\(server.username)@\(server.host))"
                            Label(labelText, systemImage: server.provider.icon)
                            if toolBox.executionTarget.remoteServer?.id == server.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
            
            Divider()
            
            // Add/Manage Server
            Button {
                showingAddServer = true
            } label: {
                Label("Add Remote Server...", systemImage: "plus.circle")
            }
        } label: {
            HStack(spacing: 5) {
                if let remote = toolBox.executionTarget.remoteServer {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 6, height: 6)
                    Image(systemName: remote.provider.icon)
                        .font(.system(size: 10.5))
                    Text(remote.name)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                } else {
                    Image(systemName: "laptopcomputer")
                        .font(.system(size: 10.5))
                    Text("Local")
                        .font(.system(size: 11.5, weight: .regular))
                        .lineLimit(1)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundColor(.secondary.opacity(0.65))
            }
            .foregroundColor(toolBox.executionTarget.isLocal ? .secondary.opacity(0.9) : .accentColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(toolBox.executionTarget.isLocal ? Color.clear : Color.accentColor.opacity(0.10))
            .cornerRadius(6)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

// MARK: - Rich Attachment Chip View

struct AttachmentChipView: View {
    let file: AIAttachment
    var onRemove: () -> Void
    
    var body: some View {
        HStack(spacing: 6) {
            // Real Image/Video-keyframe thumbnail or semantic category icon
            if let image = file.nsImage, (file.semanticCategory == .image || file.semanticCategory == .video) {
                ZStack(alignment: .bottomTrailing) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 24, height: 24)
                        .cornerRadius(4)
                        .clipped()
                    if file.semanticCategory == .video {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 9))
                            .foregroundColor(.white)
                            .shadow(radius: 1)
                            .padding(1)
                    }
                }
            } else {
                Image(systemName: iconName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(iconColor)
            }
            
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(file.name)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    if let warning = file.extractionWarning, !warning.isEmpty {
                        Image(systemName: file.isPasswordProtected ? "lock.trianglebadge.exclamationmark.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 9))
                            .foregroundColor(.orange)
                            .help(warning)
                    }
                }
                
                Text(subtitle)
                    .font(.system(size: 9))
                    .foregroundColor(file.isPasswordProtected ? .orange : .secondary)
                    .lineLimit(1)
            }
            
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(.secondary)
                    .padding(3)
                    .background(Color.primary.opacity(0.08))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Remove attachment")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.85))
        .cornerRadius(6)
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(
                    file.isPasswordProtected
                        ? Color.orange.opacity(0.45)
                        : Color.primary.opacity(0.12),
                    lineWidth: 1
                )
        )
        .help(chipTooltip)
    }
    
    private var chipTooltip: String {
        var lines = [file.name, subtitle]
        if let metrics = file.metricsSummary, !metrics.isEmpty {
            lines.append("Extracted: \(metrics)")
        }
        if let warning = file.extractionWarning, !warning.isEmpty {
            lines.append("Note: \(warning)")
        }
        return lines.joined(separator: "\n")
    }
    
    private var iconName: String {
        switch file.semanticCategory {
        case .pdf: return file.isPasswordProtected ? "lock.doc.fill" : "doc.richtext.fill"
        case .wordDoc: return "doc.text.fill"
        case .spreadsheet: return "tablecells.fill"
        case .presentation: return "rectangle.on.rectangle.angled"
        case .richDocument: return "doc.richtext"
        case .notebook: return "book.pages.fill"
        case .database: return "cylinder.split.1x2.fill"
        case .dataFile: return "curlybraces.square.fill"
        case .codeOrText: return "doc.plaintext"
        case .image: return "photo"
        case .audio: return "waveform"
        case .video: return "film.fill"
        case .archive: return "archivebox.fill"
        case .folder: return "folder.fill"
        case .binary: return "memorychip"
        }
    }
    
    private var iconColor: Color {
        switch file.semanticCategory {
        case .pdf: return .red.opacity(0.88)
        case .wordDoc: return .blue
        case .spreadsheet: return .green
        case .presentation: return .orange
        case .richDocument: return .indigo
        case .notebook: return .purple
        case .database: return .teal
        case .dataFile: return .mint
        case .codeOrText: return .accentColor
        case .image: return .cyan
        case .audio: return .pink
        case .video: return .purple
        case .archive, .folder: return .yellow.opacity(0.9)
        case .binary: return .gray
        }
    }
    
    private var subtitle: String {
        if let badge = file.subtitleBadge, !badge.isEmpty {
            return badge
        }
        switch file.type {
        case .image:
            return "Image • \(file.formattedSize)"
        case .pdf:
            let pages = file.pdfPageCount
            return "PDF • \(pages > 0 ? "\(pages)p • " : "")\(file.formattedSize)"
        case .text:
            return "File • \(file.formattedSize)"
        }
    }
}

// MARK: - Inline Generated Media Renderer (Image, Video, Music/Audio)

@MainActor
final class ChatAudioPlayerController: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var isPlaying: Bool = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    
    private var audioPlayer: AVAudioPlayer?
    private var timer: Timer?
    private var loadedURL: URL?
    
    func loadIfNeeded(url: URL) {
        guard loadedURL != url else { return }
        stop()
        loadedURL = url
        if let player = try? AVAudioPlayer(contentsOf: url) {
            player.delegate = self
            player.prepareToPlay()
            audioPlayer = player
            duration = max(player.duration, 0.1)
        }
    }
    
    func togglePlay(url: URL) {
        loadIfNeeded(url: url)
        guard let player = audioPlayer else {
            NSWorkspace.shared.open(url)
            return
        }
        if player.isPlaying {
            player.pause()
            isPlaying = false
            timer?.invalidate()
        } else {
            player.play()
            isPlaying = true
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self = self, let p = self.audioPlayer else { return }
                    self.currentTime = p.currentTime
                    if !p.isPlaying {
                        self.isPlaying = false
                        self.timer?.invalidate()
                    }
                }
            }
        }
    }
    
    func seek(to time: Double) {
        audioPlayer?.currentTime = time
        currentTime = time
    }
    
    func stop() {
        audioPlayer?.stop()
        isPlaying = false
        currentTime = 0
        timer?.invalidate()
        timer = nil
    }
    
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.isPlaying = false
            self.currentTime = 0
            self.timer?.invalidate()
        }
    }
}

/// Native AppKit `AVPlayerView` wrapper so `.mp4` / `.mov` videos always render their frames and playback controls reliably inside macOS `ScrollView`.
struct NativeAVPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.showsFullScreenToggleButton = true
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}

struct ChatMediaBlockView: View {
    let kind: GeneratedMediaKind
    let title: String
    let target: String
    
    @StateObject private var audioController = ChatAudioPlayerController()
    @State private var videoPlayer: AVPlayer? = nil
    @State private var copiedFeedback: Bool = false
    
    private var resolvedFileURL: URL? {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("file://") {
            let rawPath = String(trimmed.dropFirst("file://".count))
            let decoded = rawPath.removingPercentEncoding ?? rawPath
            return URL(fileURLWithPath: decoded)
        } else if trimmed.hasPrefix("/") || trimmed.hasPrefix("~") {
            let expanded = (trimmed as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded)
        } else if let u = URL(string: trimmed), u.isFileURL {
            return u
        }
        return nil
    }
    
    private var loadedNSImage: NSImage? {
        if let fileURL = resolvedFileURL, let img = NSImage(contentsOf: fileURL) {
            return img
        }
        if target.hasPrefix("data:image/"),
           let commaIdx = target.firstIndex(of: ",") {
            let b64 = String(target[target.index(after: commaIdx)...])
            if let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters),
               let img = NSImage(data: data) {
                return img
            }
        }
        return nil
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Formal Monochrome Header Bar
            HStack(spacing: 8) {
                Image(systemName: headerIcon)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                
                Text(badgeLabel)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .tracking(0.5)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.07))
                    .foregroundColor(.secondary)
                    .cornerRadius(3)
                
                Text(displaySubtitle)
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundColor(.primary.opacity(0.82))
                    .lineLimit(1)
                
                Spacer(minLength: 12)
                
                HStack(spacing: 10) {
                    if kind == .image, let img = loadedNSImage {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.writeObjects([img])
                            copiedFeedback = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                copiedFeedback = false
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: copiedFeedback ? "checkmark" : "doc.on.doc")
                                Text(copiedFeedback ? "Copied" : "Copy")
                            }
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    
                    if let fileURL = resolvedFileURL {
                        Button {
                            saveMediaAs(from: fileURL)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "square.and.arrow.down")
                                Text("Save As")
                            }
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                        
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "folder")
                                Text("Finder")
                            }
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                        
                        Button {
                            NSWorkspace.shared.open(fileURL)
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.up.right.square")
                                Text("Open")
                            }
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.primary.opacity(0.85))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.primary.opacity(0.03))
            
            Divider().opacity(0.25)
            
            // Media Content Body
            Group {
                switch kind {
                case .image:
                    imageBody
                case .video:
                    videoBody
                case .audio:
                    audioBody
                }
            }
            .padding(10)
        }
        .frame(maxWidth: 520, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.35))
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.primary.opacity(0.10), lineWidth: 1)
        )
        .padding(.vertical, 4)
        .onDisappear {
            audioController.stop()
            videoPlayer?.pause()
        }
    }
    
    @ViewBuilder
    private var imageBody: some View {
        if let nsImage = loadedNSImage {
            VStack(alignment: .leading, spacing: 6) {
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 500, maxHeight: 400)
                    .cornerRadius(6)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                    .onTapGesture {
                        if let fileURL = resolvedFileURL {
                            NSWorkspace.shared.open(fileURL)
                        }
                    }
                
                HStack(spacing: 8) {
                    Text("\(Int(nsImage.size.width)) × \(Int(nsImage.size.height)) px")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.secondary)
                    if let fileURL = resolvedFileURL {
                        Text("· \(fileURL.lastPathComponent)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.secondary.opacity(0.75))
                            .lineLimit(1)
                    }
                }
            }
        } else {
            HStack(spacing: 8) {
                Image(systemName: "photo")
                    .foregroundColor(.secondary)
                Text(resolvedFileURL?.lastPathComponent ?? target)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            .padding(8)
        }
    }
    
    @ViewBuilder
    private var videoBody: some View {
        if let fileURL = resolvedFileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            VStack(alignment: .leading, spacing: 8) {
                if let player = videoPlayer {
                    NativeAVPlayerView(player: player)
                        .frame(width: 500, height: 282)
                        .cornerRadius(6)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                        )
                } else {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.black.opacity(0.4))
                        .frame(width: 500, height: 282)
                        .overlay(
                            ProgressView()
                                .controlSize(.small)
                        )
                }
                
                HStack(spacing: 12) {
                    Button {
                        if let player = videoPlayer {
                            if player.rate == 0 {
                                player.seek(to: .zero)
                                player.play()
                            } else {
                                player.pause()
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "play.fill")
                                .font(.system(size: 9.5))
                            Text("Play / Replay")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .foregroundColor(.primary.opacity(0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Color.primary.opacity(0.07))
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                    
                    Text("1280 × 720 px · H.264 MP4 · \(fileURL.lastPathComponent)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            .onAppear {
                if videoPlayer == nil {
                    let player = AVPlayer(url: fileURL)
                    videoPlayer = player
                }
            }
        } else {
            HStack(spacing: 8) {
                Image(systemName: "film")
                    .foregroundColor(.secondary)
                Text(resolvedFileURL?.lastPathComponent ?? target)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            .padding(8)
        }
    }
    
    @ViewBuilder
    private var audioBody: some View {
        if let fileURL = resolvedFileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Button {
                        audioController.togglePlay(url: fileURL)
                    } label: {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.primary.opacity(0.08))
                                .frame(width: 34, height: 34)
                            Image(systemName: audioController.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.primary)
                        }
                    }
                    .buttonStyle(.plain)
                    
                    VStack(alignment: .leading, spacing: 4) {
                        Text(fileURL.lastPathComponent)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(.primary.opacity(0.9))
                            .lineLimit(1)
                        
                        Slider(
                            value: Binding(
                                get: { audioController.currentTime },
                                set: { audioController.seek(to: $0) }
                            ),
                            in: 0...max(audioController.duration, 1.0)
                        )
                        .tint(.primary)
                        
                        HStack {
                            Text(formatTime(audioController.currentTime))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                            Spacer()
                            Text(formatTime(audioController.duration))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .onAppear {
                    audioController.loadIfNeeded(url: fileURL)
                }
            }
        } else {
            HStack(spacing: 8) {
                Image(systemName: "waveform")
                    .foregroundColor(.secondary)
                Text(resolvedFileURL?.lastPathComponent ?? target)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
            }
            .padding(8)
        }
    }
    
    private var headerIcon: String {
        switch kind {
        case .image: return "photo"
        case .video: return "film"
        case .audio: return "waveform"
        }
    }
    
    private var badgeLabel: String {
        switch kind {
        case .image: return "IMAGE"
        case .video: return "VIDEO"
        case .audio: return "AUDIO"
        }
    }
    
    private var displaySubtitle: String {
        if title.contains("·") {
            let parts = title.components(separatedBy: "·")
            if let modelPart = parts.last?.trimmingCharacters(in: .whitespacesAndNewlines), !modelPart.isEmpty {
                return modelPart
            }
        }
        if let fileURL = resolvedFileURL {
            return fileURL.lastPathComponent
        }
        return title
    }
    
    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00" }
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return String(format: "%d:%02d", mins, secs)
    }
    
    private func saveMediaAs(from sourceURL: URL) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = sourceURL.lastPathComponent
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let destURL = panel.url {
            try? FileManager.default.removeItem(at: destURL)
            try? FileManager.default.copyItem(at: sourceURL, to: destURL)
        }
    }
}

final class ClosureMenuActionHandler: NSObject {
    static let shared = ClosureMenuActionHandler()
    @objc func performMenuAction(_ sender: NSMenuItem) {
        if let action = sender.representedObject as? () -> Void {
            action()
        }
    }
}

// MARK: - Formal Model Picker Label Normalizer & Deduplicator

enum ModelPickerLabelFormatter {
    private static let effortTokens: [(suffix: String, effort: AIReasoningEffort)] = [
        ("(extra high)", .max),
        ("(xhigh)", .max),
        ("(max)", .max),
        ("(high)", .high),
        ("(medium)", .medium),
        ("(med)", .medium),
        ("(low)", .low),
        ("(minimal)", .low),
    ]

    private static let noisyParentheticalKeywords: [String] = [
        "dotmini direct bridge",
        "free lifetime",
        "9arm",
        "tokenme.limited",
        "lpu inference",
        "free wafer-scale",
        "free credits",
        "free & pro",
        "free lpu",
        "unlimited",
        "google one",
        "bigmodel",
        "cli / web",
        "vertex ai search",
        "aipass.th",
        "omni.ai",
        "dashscope",
        "x premium+",
        "hailuo web",
        "sonar web",
        "agent hub",
        "playground",
    ]

    /// Produces a formal, clean model name free of noisy badges, cache tags, redundant provider prefixes, and duplicate effort suffixes.
    static func cleanModelName(_ raw: String, stripProviderPrefix: Bool = true, stripEffort: Bool = true) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip redundant "Provider : Model" prefix when requested
        if stripProviderPrefix, let colonRange = text.range(of: " : ") {
            let after = String(text[colonRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !after.isEmpty {
                text = after
            }
        }

        // Strip trailing bracketed metadata such as "[CACHED · 16% LEFT]" or "[LIVE]"
        while let openBracket = text.range(of: "["),
              let closeBracket = text.range(of: "]", range: openBracket.upperBound..<text.endIndex) {
            let inner = String(text[openBracket.upperBound..<closeBracket.lowerBound]).lowercased()
            if inner.contains("cached") || inner.contains("% left") || inner.contains("live") || inner.contains("quota") {
                text.removeSubrange(openBracket.lowerBound..<closeBracket.upperBound)
                text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                break
            }
        }

        if stripEffort {
            let lower = text.lowercased()
            for pair in effortTokens {
                if lower.hasSuffix(pair.suffix) {
                    let cutIndex = text.index(text.endIndex, offsetBy: -pair.suffix.count)
                    text = String(text[..<cutIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
                    break
                }
            }
        }

        return text.isEmpty ? raw : text
    }

    /// Produces a clean, formal provider display name without marketing clutter.
    static func cleanProviderName(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let openParen = text.lastIndex(of: "("),
              let closeParen = text.lastIndex(of: ")"),
              openParen < closeParen {
            let inner = String(text[text.index(after: openParen)..<closeParen]).lowercased()
            if noisyParentheticalKeywords.contains(where: { inner.contains($0) }) {
                text.removeSubrange(openParen...closeParen)
                text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                break
            }
        }
        return text.isEmpty ? raw : text
    }

    static func shortProviderTag(for provider: SubscriptionProviderType) -> String {
        switch provider {
        case .chatgpt: return "ChatGPT"
        case .claude: return "Claude"
        case .gemini: return "Gemini"
        case .copilot: return "Copilot"
        case .aipass: return "TH-AI"
        case .thai_gemini_enterprise: return "Thai Gemini"
        case .tokenme: return "TokenMe"
        case .deepseek: return "DeepSeek"
        case .glm: return "GLM"
        case .typhoon: return "Typhoon"
        case .openrouter: return "OpenRouter"
        case .groq: return "Groq"
        case .mistral: return "Mistral"
        case .kimi: return "Kimi"
        case .perplexity: return "Perplexity"
        case .perch: return "Perch"
        case .qwen: return "Qwen"
        case .grok: return "Grok"
        case .cerebras: return "Cerebras"
        case .together: return "Together"
        case .fireworks: return "Fireworks"
        case .minimax: return "MiniMax"
        case .nvidia: return "NVIDIA"
        }
    }

    static func embeddedEffort(in model: SubscriptionModelInfo) -> AIReasoningEffort? {
        let lowerName = model.name.lowercased()
        for pair in effortTokens where lowerName.contains(pair.suffix) {
            return pair.effort
        }
        let lowerID = model.modelID.lowercased()
        if lowerID.hasSuffix("-xhigh") || lowerID.hasSuffix("-extra-high") || lowerID.hasSuffix("-max") { return .max }
        if lowerID.hasSuffix("-high") { return .high }
        if lowerID.hasSuffix("-medium") || lowerID.hasSuffix("-med") { return .medium }
        if lowerID.hasSuffix("-low") || lowerID.hasSuffix("-minimal") { return .low }
        return nil
    }

    struct DeduplicatedSubscriptionEntry: Identifiable {
        let id: String
        let baseName: String
        let provider: SubscriptionProviderType
        let defaultModel: SubscriptionModelInfo
        let untieredBase: SubscriptionModelInfo?
        let effortVariants: [AIReasoningEffort: SubscriptionModelInfo]
        let allModelIDs: Set<String>

        func resolvedModel(for effort: AIReasoningEffort) -> SubscriptionModelInfo {
            if let exact = effortVariants[effort] { return exact }
            switch effort {
            case .max:
                return effortVariants[.high] ?? untieredBase ?? defaultModel
            case .high:
                return untieredBase ?? defaultModel
            case .medium:
                return untieredBase ?? effortVariants[.high] ?? effortVariants[.low] ?? defaultModel
            case .low:
                return untieredBase ?? effortVariants[.medium] ?? defaultModel
            }
        }
    }

    /// Collapses duplicate effort-tiered rows (e.g. Gemini 4 Neon Low/Medium/High/XHigh) into one clean row.
    static func deduplicate(_ models: [SubscriptionModelInfo]) -> [DeduplicatedSubscriptionEntry] {
        var order: [String] = []
        var bucket: [String: (baseName: String, provider: SubscriptionProviderType, first: SubscriptionModelInfo, untiered: SubscriptionModelInfo?, variants: [AIReasoningEffort: SubscriptionModelInfo], ids: Set<String>)] = [:]

        for info in models {
            let cleanBase = cleanModelName(info.name, stripProviderPrefix: false, stripEffort: true)
            let key = "\(info.provider.rawValue)|\(cleanBase.lowercased())"
            let effort = embeddedEffort(in: info)

            if var existing = bucket[key] {
                existing.ids.insert(info.modelID)
                if let eff = effort {
                    if existing.variants[eff] == nil {
                        existing.variants[eff] = info
                    }
                } else if existing.untiered == nil {
                    existing.untiered = info
                }
                bucket[key] = existing
            } else {
                var variants: [AIReasoningEffort: SubscriptionModelInfo] = [:]
                if let eff = effort { variants[eff] = info }
                bucket[key] = (baseName: cleanBase, provider: info.provider, first: info, untiered: effort == nil ? info : nil, variants: variants, ids: [info.modelID])
                order.append(key)
            }
        }

        return order.compactMap { key in
            guard let item = bucket[key] else { return nil }
            let preferredDefault = item.variants[.medium] ?? item.untiered ?? item.variants[.high] ?? item.first
            return DeduplicatedSubscriptionEntry(
                id: key,
                baseName: item.baseName,
                provider: item.provider,
                defaultModel: preferredDefault,
                untieredBase: item.untiered,
                effortVariants: item.variants,
                allModelIDs: item.ids
            )
        }
    }
}

// MARK: - Executive 2-Pane Master-Detail Model & Effort Studio Popover

struct MicroCodeModelPickerPopover: View {
    @EnvironmentObject var appState: AppState
    @ObservedObject private var subscriptionAuth = SubscriptionAuthManager.shared
    @ObservedObject private var catalog = AIModelCatalog.shared
    @ObservedObject private var localLLM = LocalLLMService.shared
    @ObservedObject private var ecosystem = LocalEcosystemDiscovery.shared
    @ObservedObject private var enterprise = EnterpriseAIAuthService.shared
    @ObservedObject private var acpHost = ACPHostService.shared

    @Binding var isPresented: Bool
    let currentKeyMode: String
    let activeExternalAgentId: String?
    let hasActiveKey: (String) -> Bool
    let onSelectSubscription: (SubscriptionModelInfo) -> Void
    let onSelectBYOK: (String, String) -> Void
    let onSelectLocal: (String, String?, Bool) -> Void
    let onSelectACP: (String, String) -> Void
    let onSelectCloud: (String, String) -> Void
    let onSelectEnterprise: (String, String) -> Void
    let onSignInSubscription: (SubscriptionProviderType) -> Void
    let onPromptCustomModel: (String, Bool) -> Void
    let onOpenConnections: () -> Void
    let onOpenSettings: () -> Void

    private enum SourceSelection: Hashable {
        case quickPick
        case subscription(SubscriptionProviderType)
        case acp(String)
        case byok(String)
        case local(String)
        case enterprise(String)
        case cloud
        case connect
    }

    @State private var selectedSource: SourceSelection = .quickPick
    @State private var searchText: String = ""
    @State private var hoveredRowID: String? = nil
    @State private var hoveredRailID: SourceSelection? = nil
    @State private var isRefreshing: Bool = false

    private static let acpExcludedProviderIDs: Set<String> = [
        "omni", "agy", "codex", "claude_code", "opencode", "zed", "gemini_cli", "cursor", "goose", "cline", "aider", "local"
    ]

    private var normalizedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var isACPActive: Bool {
        currentKeyMode == "acp" || activeExternalAgentId != nil
    }

    private var connectedSubscriptions: [SubscriptionProviderType] {
        prioritizedSubscriptionList(subscriptionAuth.connectedProviders())
    }

    private var installedACPEngines: [EcosystemEngineInfo] {
        ecosystem.engines.filter { $0.isInstalled && ($0.id != "zed" || $0.isInstalled) }
    }

    private var configuredBYOKProviders: [AIProviderDefinition] {
        catalog.providers.filter {
            !Self.acpExcludedProviderIDs.contains($0.id)
                && !AIModelCatalog.isNamespacedEngineProviderID($0.id)
                && hasActiveKey($0.id)
        }
    }

    private var onlineLocalServers: [DetectedLLMServer] {
        localLLM.detectedServers.filter { $0.isOnline && !$0.requiresAuthToUnlock }
    }

    private var isShowingACPDetail: Bool {
        if case .acp = selectedSource { return true }
        return false
    }

    private var acpDetailSupportsEffort: Bool {
        guard case .acp(let engineID) = selectedSource else { return false }
        if ["claude_code", "agy", "codex", "gemini_cli", "opencode", "aider"].contains(engineID) {
            return true
        }
        // Dynamically enable Effort controls for ANY ACP agent advertising a live `thought_level`/`effort` configOption
        return acpHost.sessions.values.contains { session in
            session.config.type.engineId == engineID
                && ACPSessionSetup.effortOption(in: session.configOptions) != nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            topSearchBar
            Divider().opacity(0.14)

            HStack(spacing: 0) {
                leftSourceRail
                    .frame(width: 176)
                    .background(Color.primary.opacity(0.024))

                Divider().opacity(0.14)

                VStack(spacing: 0) {
                    rightDetailPane
                    Divider().opacity(0.14)
                    rightBottomBar
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 536, height: 400)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.97))
        .onAppear {
            selectedSource = initialSourceSelection()
            AIModelCatalog.shared.refreshForModelPicker(activeProviderID: appState.aiProvider)
            for prov in subscriptionAuth.connectedProviders() {
                if prov.modelInfos.isEmpty {
                    Task { await subscriptionAuth.fetchLiveModels(for: prov) }
                } else {
                    subscriptionAuth.refreshLiveModelsIfStale(for: prov, maxAge: 15)
                }
            }
            Task {
                await LocalEcosystemDiscovery.shared.refreshLiveModels(for: "agy", force: false)
                await LocalEcosystemDiscovery.shared.refreshLiveModels(for: "opencode", force: false)
                if isACPActive && !appState.aiProvider.isEmpty {
                    await LocalEcosystemDiscovery.shared.refreshLiveModels(for: appState.aiProvider, force: false)
                }
            }
        }
    }

    // MARK: - Top Global Search Bar

    private var topSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5, weight: .regular))
                .foregroundColor(.secondary.opacity(0.75))

            TextField("Search models or providers…", text: $searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary.opacity(0.75))
                }
                .buttonStyle(.plain)
            }

            Button {
                triggerRefresh()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary.opacity(0.8))
                    .rotationEffect(.degrees(isRefreshing ? 360 : 0))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Refresh live model lists")
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
    }

    // MARK: - Left Source Rail

    private var leftSourceRail: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    railRow(
                        source: .quickPick,
                        brandKey: nil,
                        systemIcon: "star",
                        title: "Quick Pick",
                        isActiveNow: false
                    )

                    if !connectedSubscriptions.isEmpty {
                        railSectionHeader("SUBSCRIPTIONS")
                        ForEach(connectedSubscriptions, id: \.rawValue) { prov in
                            railRow(
                                source: .subscription(prov),
                                brandKey: prov.rawValue,
                                systemIcon: nil,
                                title: ModelPickerLabelFormatter.shortProviderTag(for: prov),
                                isActiveNow: currentKeyMode == "subscription" && subscriptionAuth.activeProvider == prov
                            )
                        }
                    }

                    if !installedACPEngines.isEmpty {
                        railSectionHeader("ACP AGENTS")
                        ForEach(installedACPEngines, id: \.id) { engine in
                            railRow(
                                source: .acp(engine.id),
                                brandKey: engine.id,
                                systemIcon: nil,
                                title: engine.name,
                                statusDot: engine.isAuthenticated
                                    ? Color(red: 0.22, green: 0.78, blue: 0.56)
                                    : Color.orange.opacity(0.85),
                                isActiveNow: isACPActive && appState.aiProvider == engine.id
                            )
                        }
                    }

                    let hasDotminiCloudAuth = SupabaseAuthService.shared.session != nil
                        || DotminiPlatformKeyService.shared.authorizationToken != nil
                    let hasDirectOrLocal = !configuredBYOKProviders.isEmpty
                        || !onlineLocalServers.isEmpty
                        || !enterprise.profiles.isEmpty
                        || (hasDotminiCloudAuth && !catalog.dotminiCloudModels.isEmpty)

                    if hasDirectOrLocal {
                        railSectionHeader("API & LOCAL")
                        ForEach(configuredBYOKProviders, id: \.id) { prov in
                            railRow(
                                source: .byok(prov.id),
                                brandKey: prov.id,
                                systemIcon: nil,
                                title: ModelPickerLabelFormatter.cleanProviderName(prov.name),
                                isActiveNow: currentKeyMode == "direct" && appState.aiProvider == prov.id
                            )
                        }
                        ForEach(onlineLocalServers, id: \.endpoint) { srv in
                            let isThisLocalActive = currentKeyMode == "local" && (
                                onlineLocalServers.count == 1
                                || LocalLLMService.cachedEndpoint == srv.endpoint
                                || appState.aiModel.hasPrefix("\(srv.endpoint)||")
                            )
                            railRow(
                                source: .local(srv.endpoint),
                                brandKey: srv.type.brandKey,
                                systemIcon: nil,
                                title: srv.displayName,
                                statusDot: Color(red: 0.22, green: 0.78, blue: 0.56),
                                isActiveNow: isThisLocalActive
                            )
                        }
                        ForEach(enterprise.profiles, id: \.id) { prof in
                            railRow(
                                source: .enterprise(prof.id),
                                brandKey: prof.dialect.brandIconKey,
                                systemIcon: nil,
                                title: prof.name,
                                isActiveNow: currentKeyMode == "enterprise" && enterprise.activeProfileID == prof.id
                            )
                        }
                        if hasDotminiCloudAuth && !catalog.dotminiCloudModels.isEmpty {
                            railRow(
                                source: .cloud,
                                brandKey: "microcode",
                                systemIcon: nil,
                                title: "Dotmini Cloud",
                                isActiveNow: currentKeyMode == "cloud"
                            )
                        }
                    }
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 6)
            }

            Divider().opacity(0.14)

            Button {
                searchText = ""
                selectedSource = .connect
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("Connect Provider")
                        .font(.system(size: 11.5, weight: selectedSource == .connect ? .semibold : .regular))
                    Spacer()
                }
                .foregroundColor(selectedSource == .connect ? .primary : .secondary)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34)
                .background(selectedSource == .connect ? Color.primary.opacity(0.08) : Color.clear)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func railSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 9.5, weight: .semibold))
            .tracking(0.5)
            .foregroundColor(.secondary.opacity(0.65))
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }

    private func railRow(
        source: SourceSelection,
        brandKey: String?,
        systemIcon: String?,
        title: String,
        statusDot: Color? = nil,
        isActiveNow: Bool
    ) -> some View {
        let isSelected = normalizedQuery.isEmpty && selectedSource == source
        let isHovered = hoveredRailID == source
        return Button {
            searchText = ""
            selectedSource = source
            if case .acp(let engineID) = source {
                let isEmpty = ecosystem.engines.first(where: { $0.id == engineID })?.models.isEmpty ?? true
                Task { await LocalEcosystemDiscovery.shared.refreshLiveModels(for: engineID, force: isEmpty) }
            } else if case .subscription(let prov) = source {
                if prov.modelInfos.isEmpty {
                    Task { await subscriptionAuth.fetchLiveModels(for: prov) }
                } else {
                    subscriptionAuth.refreshLiveModelsIfStale(for: prov, maxAge: 15)
                }
            } else if case .byok(let providerID) = source {
                let isEmpty = catalog.models(for: providerID).isEmpty
                Task { await catalog.refreshProvider(providerID, force: isEmpty, maxAge: 15) }
            }
        } label: {
            HStack(spacing: 7) {
                if let brandKey {
                    AIProviderBrandIcon(provider: brandKey, size: 13)
                } else if let systemIcon {
                    Image(systemName: systemIcon)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.secondary)
                        .frame(width: 13)
                }

                Text(title)
                    .font(.system(size: 11.5, weight: (isSelected || isActiveNow) ? .medium : .regular))
                    .foregroundColor(isSelected ? .primary : (isActiveNow ? .primary.opacity(0.92) : .primary.opacity(0.76)))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                if isActiveNow {
                    Circle()
                        .fill(Color.primary.opacity(0.85))
                        .frame(width: 5, height: 5)
                } else if let dot = statusDot {
                    Circle()
                        .fill(dot.opacity(0.8))
                        .frame(width: 5, height: 5)
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 27, maxHeight: 27)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.primary.opacity(0.11) : (isHovered ? Color.primary.opacity(0.05) : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering { hoveredRailID = source } else if hoveredRailID == source { hoveredRailID = nil }
        }
    }

    // MARK: - Right Detail Pane

    @ViewBuilder
    private var rightDetailPane: some View {
        if !normalizedQuery.isEmpty {
            globalSearchPane
        } else {
            switch selectedSource {
            case .quickPick:
                quickPickPane
            case .subscription(let prov):
                subscriptionDetailPane(prov)
            case .acp(let engineID):
                acpDetailPane(engineID)
            case .byok(let providerID):
                byokDetailPane(providerID)
            case .local(let endpoint):
                localDetailPane(endpoint)
            case .enterprise(let profileID):
                enterpriseDetailPane(profileID)
            case .cloud:
                cloudDetailPane
            case .connect:
                connectProvidersPane
            }
        }
    }

    private func detailHeader(brandKey: String?, title: String, subtitle: String?, customAction: (() -> Void)? = nil) -> some View {
        HStack(spacing: 7) {
            if let brandKey {
                AIProviderBrandIcon(provider: brandKey, size: 14)
            }
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.primary.opacity(0.92))
                .lineLimit(1)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary.opacity(0.75))
            }
            Spacer()
            if let customAction {
                Button("Custom ID…", action: customAction)
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    // 1. Quick Pick (Curated 1 flagship model per ready source — max ~10 rows, zero clutter!)
    private var quickPickPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            detailHeader(brandKey: nil, title: "Quick Pick", subtitle: "Top ready models")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !connectedSubscriptions.isEmpty {
                        detailSubheader("Subscriptions")
                        ForEach(connectedSubscriptions, id: \.rawValue) { prov in
                            let dedup = ModelPickerLabelFormatter.deduplicate(prov.modelInfos)
                            if let top = dedup.first {
                                let isSelected = currentKeyMode == "subscription"
                                    && subscriptionAuth.activeProvider == prov
                                    && top.allModelIDs.contains(appState.aiModel)
                                modelRow(
                                    rowID: "qp-sub-\(prov.rawValue)",
                                    brandKey: prov.rawValue,
                                    title: top.baseName,
                                    trailingTag: ModelPickerLabelFormatter.shortProviderTag(for: prov),
                                    isSelected: isSelected
                                ) {
                                    onSelectSubscription(top.resolvedModel(for: appState.aiReasoningEffort))
                                    isPresented = false
                                }
                            }
                        }
                    }

                    if !installedACPEngines.isEmpty {
                        detailSubheader("ACP Agents")
                        ForEach(installedACPEngines, id: \.id) { engine in
                            let isSelected = isACPActive && appState.aiProvider == engine.id
                            let targetModelID = (isSelected && !appState.aiModel.isEmpty)
                                ? appState.aiModel
                                : (engine.models.first?.id ?? "")
                            modelRow(
                                rowID: "qp-acp-\(engine.id)",
                                brandKey: engine.id,
                                title: engine.name,
                                trailingTag: "ACP",
                                isSelected: isSelected
                            ) {
                                onSelectACP(engine.id, targetModelID)
                                isPresented = false
                            }
                        }
                    }

                    if !configuredBYOKProviders.isEmpty {
                        detailSubheader("Direct API")
                        ForEach(configuredBYOKProviders, id: \.id) { prov in
                            if let firstModel = catalog.models(for: prov.id).first {
                                let isSelected = currentKeyMode == "direct" && appState.aiProvider == prov.id && appState.aiModel == firstModel.id
                                modelRow(
                                    rowID: "qp-byok-\(prov.id)",
                                    brandKey: prov.id,
                                    title: ModelPickerLabelFormatter.cleanModelName(firstModel.name, stripProviderPrefix: true, stripEffort: false),
                                    trailingTag: ModelPickerLabelFormatter.cleanProviderName(prov.name),
                                    isSelected: isSelected
                                ) {
                                    onSelectBYOK(prov.id, firstModel.id)
                                    isPresented = false
                                }
                            }
                        }
                    }

                    if let firstServer = onlineLocalServers.first, let firstModel = firstServer.models.first {
                        detailSubheader("Local")
                        let pinnedId = "\(firstServer.endpoint)||\(firstModel.id)"
                        let isSelected = currentKeyMode == "local" && (appState.aiModel == pinnedId || appState.aiModel == firstModel.id)
                        modelRow(
                            rowID: "qp-local-\(firstModel.id)",
                            brandKey: firstServer.type.brandKey,
                            title: firstModel.displayName,
                            trailingTag: firstServer.displayName,
                            isSelected: isSelected
                        ) {
                            onSelectLocal(firstModel.id, firstServer.endpoint, onlineLocalServers.count > 1)
                            isPresented = false
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
    }

    // 2. Subscription Detail
    private func subscriptionDetailPane(_ prov: SubscriptionProviderType) -> some View {
        let dedup = ModelPickerLabelFormatter.deduplicate(prov.modelInfos)
        let lastErr = prov.lastLiveModelError
        return VStack(alignment: .leading, spacing: 0) {
            detailHeader(
                brandKey: prov.rawValue,
                title: ModelPickerLabelFormatter.cleanProviderName(prov.displayName),
                subtitle: dedup.isEmpty ? (isRefreshing ? "Fetching…" : "Live") : "\(dedup.count) live",
                customAction: {
                    isPresented = false
                    onPromptCustomModel(prov.rawValue, true)
                }
            )
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if dedup.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(lastErr ?? "Fetching live models from \(ModelPickerLabelFormatter.cleanProviderName(prov.displayName))…")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Fetch Live Models") {
                                Task { await subscriptionAuth.fetchLiveModels(for: prov) }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.08))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(Color.primary.opacity(0.12), lineWidth: 0.6)
                            )
                            .cornerRadius(6)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 12)
                    } else {
                        ForEach(dedup) { entry in
                            let isSelected = currentKeyMode == "subscription"
                                && subscriptionAuth.activeProvider == prov
                                && entry.allModelIDs.contains(appState.aiModel)
                            modelRow(
                                rowID: "sub-\(entry.id)",
                                brandKey: prov.rawValue,
                                title: entry.baseName,
                                trailingTag: entry.effortVariants.isEmpty ? nil : appState.aiReasoningEffort.shortLabel,
                                isSelected: isSelected
                            ) {
                                onSelectSubscription(entry.resolvedModel(for: appState.aiReasoningEffort))
                                isPresented = false
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
    }

    // 3. ACP Agent Detail
    private func acpDetailPane(_ engineID: String) -> some View {
        let engine = ecosystem.engines.first(where: { $0.id == engineID })
        let models = engine?.models ?? []
        let isSelectedEngine = isACPActive && appState.aiProvider == engineID
        return VStack(alignment: .leading, spacing: 0) {
            detailHeader(
                brandKey: engineID,
                title: engine?.name ?? engineID,
                subtitle: models.isEmpty ? "ACP CLI" : "\(models.count) models",
                customAction: {
                    isPresented = false
                    onPromptCustomModel(engineID, false)
                }
            )
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if models.isEmpty {
                        modelRow(
                            rowID: "acp-default-\(engineID)",
                            brandKey: engineID,
                            title: "Default \(engine?.name ?? engineID) Model",
                            trailingTag: "ACP",
                            isSelected: isSelectedEngine
                        ) {
                            onSelectACP(engineID, "")
                            isPresented = false
                        }
                    } else {
                        ForEach(models, id: \.id) { m in
                            let isSelected = isSelectedEngine && appState.aiModel == m.id
                            modelRow(
                                rowID: "acp-\(engineID)-\(m.id)",
                                brandKey: engineID,
                                title: ModelPickerLabelFormatter.cleanModelName(m.name, stripProviderPrefix: true, stripEffort: false),
                                trailingTag: nil,
                                isSelected: isSelected
                            ) {
                                onSelectACP(engineID, m.id)
                                isPresented = false
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
    }

    // 4. Direct API (BYOK) Detail
    private func byokDetailPane(_ providerID: String) -> some View {
        let prov = catalog.providers.first(where: { $0.id == providerID })
        let models = catalog.models(for: providerID)
        let status = catalog.status(for: providerID)
        return VStack(alignment: .leading, spacing: 0) {
            detailHeader(
                brandKey: providerID,
                title: ModelPickerLabelFormatter.cleanProviderName(prov?.name ?? providerID),
                subtitle: models.isEmpty ? (status.isRefreshing ? "Fetching…" : "Live") : "\(models.count) live",
                customAction: {
                    isPresented = false
                    onPromptCustomModel(providerID, false)
                }
            )
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if models.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(status.lastError ?? (status.isRefreshing ? "Fetching live models…" : "No live models loaded yet."))
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Fetch Live Models") {
                                Task { await catalog.refreshProvider(providerID, force: true) }
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.primary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.08))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(Color.primary.opacity(0.12), lineWidth: 0.6)
                            )
                            .cornerRadius(6)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 12)
                    } else {
                        ForEach(models, id: \.id) { m in
                            let isSelected = currentKeyMode == "direct" && appState.aiProvider == providerID && appState.aiModel == m.id
                            modelRow(
                                rowID: "byok-\(providerID)-\(m.id)",
                                brandKey: providerID,
                                title: ModelPickerLabelFormatter.cleanModelName(m.name, stripProviderPrefix: true, stripEffort: false),
                                trailingTag: nil,
                                isSelected: isSelected
                            ) {
                                onSelectBYOK(providerID, m.id)
                                isPresented = false
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
    }

    // 5. Local LLM Server Detail
    private func localDetailPane(_ endpoint: String) -> some View {
        let srv = onlineLocalServers.first(where: { $0.endpoint == endpoint })
        let models = srv?.models ?? []
        return VStack(alignment: .leading, spacing: 0) {
            detailHeader(
                brandKey: srv?.type.brandKey ?? "local",
                title: srv?.displayName ?? "Local LLM",
                subtitle: "\(models.count) models"
            )
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(models, id: \.id) { m in
                        let pinnedId = "\(endpoint)||\(m.id)"
                        let endpointMatches = (onlineLocalServers.count == 1)
                            || (LocalLLMService.cachedEndpoint == endpoint)
                            || appState.aiModel.hasPrefix("\(endpoint)||")
                        let isSelected = currentKeyMode == "local" && (appState.aiModel == pinnedId || (endpointMatches && appState.aiModel == m.id))
                        modelRow(
                            rowID: "local-\(endpoint)-\(m.id)",
                            brandKey: srv?.type.brandKey ?? "local",
                            title: m.displayName,
                            trailingTag: m.size,
                            isSelected: isSelected
                        ) {
                            onSelectLocal(m.id, endpoint, onlineLocalServers.count > 1)
                            isPresented = false
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
    }

    // 6. Enterprise Detail
    private func enterpriseDetailPane(_ profileID: String) -> some View {
        let prof = enterprise.profiles.first(where: { $0.id == profileID })
        let models = prof?.availableModels ?? []
        return VStack(alignment: .leading, spacing: 0) {
            detailHeader(
                brandKey: prof?.dialect.brandIconKey ?? "openai",
                title: prof?.name ?? "Enterprise",
                subtitle: prof?.dialect.shortTitle
            )
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(models, id: \.self) { m in
                        let isSelected = currentKeyMode == "enterprise" && enterprise.activeProfileID == profileID && appState.aiModel == m
                        modelRow(
                            rowID: "ent-\(profileID)-\(m)",
                            brandKey: prof?.dialect.brandIconKey ?? "openai",
                            title: m,
                            trailingTag: nil,
                            isSelected: isSelected
                        ) {
                            onSelectEnterprise(profileID, m)
                            isPresented = false
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
    }

    // 7. Dotmini Cloud Detail
    private var cloudDetailPane: some View {
        let models = catalog.dotminiCloudModels
        return VStack(alignment: .leading, spacing: 0) {
            detailHeader(brandKey: "microcode", title: "Dotmini Cloud", subtitle: "\(models.count) models")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(models, id: \.id) { m in
                        let isSelected = currentKeyMode == "cloud" && appState.aiModel == m.id
                        modelRow(
                            rowID: "cloud-\(m.id)",
                            brandKey: m.provider == "omni" ? "microcode" : m.provider,
                            title: ModelPickerLabelFormatter.cleanModelName(m.name, stripProviderPrefix: true, stripEffort: false),
                            trailingTag: nil,
                            isSelected: isSelected
                        ) {
                            onSelectCloud(m.provider, m.id)
                            isPresented = false
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
    }

    // 8. Connect Providers Pane (Keeps unconnected providers cleanly separated!)
    private var connectProvidersPane: some View {
        let connectedSet = Set(connectedSubscriptions)
        let unconnectedSubs = SubscriptionProviderType.allCases.filter { !connectedSet.contains($0) }
        let uninstalledACP = ecosystem.engines.filter { !$0.isInstalled && $0.id != "zed" }
        return VStack(alignment: .leading, spacing: 0) {
            detailHeader(brandKey: nil, title: "Connect Provider", subtitle: "Sign in or add API keys")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    if !unconnectedSubs.isEmpty {
                        detailSubheader("Subscriptions")
                        ForEach(unconnectedSubs, id: \.rawValue) { prov in
                            HStack(spacing: 8) {
                                AIProviderBrandIcon(provider: prov.rawValue, size: 13)
                                Text(ModelPickerLabelFormatter.cleanProviderName(prov.displayName))
                                    .font(.system(size: 12))
                                    .foregroundColor(.primary.opacity(0.84))
                                    .lineLimit(1)
                                Spacer()
                                Button("Sign in") {
                                    isPresented = false
                                    onSignInSubscription(prov)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(.primary.opacity(0.9))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.primary.opacity(0.08))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .stroke(Color.primary.opacity(0.11), lineWidth: 0.6)
                                )
                                .cornerRadius(5)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 30)
                        }
                    }

                    if !uninstalledACP.isEmpty {
                        detailSubheader("CLI & ACP Agents")
                        ForEach(uninstalledACP, id: \.id) { engine in
                            HStack(spacing: 8) {
                                AIProviderBrandIcon(provider: engine.id, size: 13)
                                    .opacity(0.65)
                                Text(engine.name)
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                Spacer()
                                Button("Setup") {
                                    isPresented = false
                                    onOpenConnections()
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.primary.opacity(0.06))
                                .cornerRadius(5)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 30)
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
    }

    // 9. Global Instant Search Results Pane
    private var globalSearchPane: some View {
        let subMatches = connectedSubscriptions.flatMap { prov in
            ModelPickerLabelFormatter.deduplicate(prov.modelInfos).filter {
                matchesQuery($0.baseName, ModelPickerLabelFormatter.shortProviderTag(for: prov), $0.defaultModel.modelID)
            }
        }
        let acpMatches: [(id: String, engine: EcosystemEngineInfo, model: AIModelDefinition)] = installedACPEngines.flatMap { eng in
            eng.models.filter { matchesQuery($0.name, eng.name, $0.id, "acp") }.map { ("\(eng.id)|\($0.id)", eng, $0) }
        }
        let byokMatches: [(id: String, prov: AIProviderDefinition, model: AIModelDefinition)] = configuredBYOKProviders.flatMap { prov in
            catalog.models(for: prov.id).filter { matchesQuery($0.name, prov.name, $0.id) }.map { ("\(prov.id)|\($0.id)", prov, $0) }
        }
        let localMatches: [(id: String, server: DetectedLLMServer, model: LocalLLMModel)] = onlineLocalServers.flatMap { srv in
            srv.models.filter { matchesQuery($0.displayName, $0.id, srv.displayName, "local") }.map { ("\(srv.endpoint)|\($0.id)", srv, $0) }
        }
        let enterpriseMatches: [(id: String, profile: EnterpriseAPIProfile, modelID: String)] = enterprise.profiles.flatMap { prof in
            prof.availableModels.filter { matchesQuery($0, prof.name, prof.dialect.shortTitle, "enterprise") }.map { ("\(prof.id)|\($0)", prof, $0) }
        }
        let hasDotminiCloudAuth = SupabaseAuthService.shared.session != nil
            || DotminiPlatformKeyService.shared.authorizationToken != nil
        let cloudMatches: [AIModelDefinition] = hasDotminiCloudAuth
            ? catalog.dotminiCloudModels.filter { matchesQuery($0.name, $0.id, "cloud", "dotmini") }
            : []

        return VStack(alignment: .leading, spacing: 0) {
            detailHeader(brandKey: nil, title: "Search Results", subtitle: "\"\(searchText)\"")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if subMatches.isEmpty && acpMatches.isEmpty && byokMatches.isEmpty && localMatches.isEmpty && enterpriseMatches.isEmpty && cloudMatches.isEmpty {
                        Text("No matching connected models")
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 16)
                    } else {
                        ForEach(subMatches) { entry in
                            let isSelected = currentKeyMode == "subscription"
                                && subscriptionAuth.activeProvider == entry.provider
                                && entry.allModelIDs.contains(appState.aiModel)
                            modelRow(
                                rowID: "s-sub-\(entry.id)",
                                brandKey: entry.provider.rawValue,
                                title: entry.baseName,
                                trailingTag: ModelPickerLabelFormatter.shortProviderTag(for: entry.provider),
                                isSelected: isSelected
                            ) {
                                onSelectSubscription(entry.resolvedModel(for: appState.aiReasoningEffort))
                                isPresented = false
                            }
                        }
                        ForEach(acpMatches, id: \.id) { item in
                            let isSelected = isACPActive && appState.aiProvider == item.engine.id && appState.aiModel == item.model.id
                            modelRow(
                                rowID: "s-acp-\(item.id)",
                                brandKey: item.engine.id,
                                title: ModelPickerLabelFormatter.cleanModelName(item.model.name, stripProviderPrefix: true, stripEffort: false),
                                trailingTag: "\(item.engine.name) · ACP",
                                isSelected: isSelected
                            ) {
                                onSelectACP(item.engine.id, item.model.id)
                                isPresented = false
                            }
                        }
                        ForEach(byokMatches, id: \.id) { item in
                            let isSelected = currentKeyMode == "direct" && appState.aiProvider == item.prov.id && appState.aiModel == item.model.id
                            modelRow(
                                rowID: "s-byok-\(item.id)",
                                brandKey: item.prov.id,
                                title: ModelPickerLabelFormatter.cleanModelName(item.model.name, stripProviderPrefix: true, stripEffort: false),
                                trailingTag: ModelPickerLabelFormatter.cleanProviderName(item.prov.name),
                                isSelected: isSelected
                            ) {
                                onSelectBYOK(item.prov.id, item.model.id)
                                isPresented = false
                            }
                        }
                        ForEach(localMatches, id: \.id) { item in
                            let pinnedId = "\(item.server.endpoint)||\(item.model.id)"
                            let isSelected = currentKeyMode == "local" && (appState.aiModel == pinnedId || appState.aiModel == item.model.id)
                            modelRow(
                                rowID: "s-local-\(item.id)",
                                brandKey: item.server.type.brandKey,
                                title: item.model.displayName,
                                trailingTag: item.server.displayName,
                                isSelected: isSelected
                            ) {
                                onSelectLocal(item.model.id, item.server.endpoint, onlineLocalServers.count > 1)
                                isPresented = false
                            }
                        }
                        ForEach(enterpriseMatches, id: \.id) { item in
                            let isSelected = currentKeyMode == "enterprise" && enterprise.activeProfileID == item.profile.id && appState.aiModel == item.modelID
                            modelRow(
                                rowID: "s-ent-\(item.id)",
                                brandKey: item.profile.dialect.brandIconKey,
                                title: ModelPickerLabelFormatter.cleanModelName(item.modelID, stripProviderPrefix: true, stripEffort: false),
                                trailingTag: item.profile.name,
                                isSelected: isSelected
                            ) {
                                onSelectEnterprise(item.profile.id, item.modelID)
                                isPresented = false
                            }
                        }
                        ForEach(cloudMatches, id: \.id) { m in
                            let isSelected = currentKeyMode == "cloud" && appState.aiModel == m.id
                            modelRow(
                                rowID: "s-cloud-\(m.id)",
                                brandKey: m.provider,
                                title: ModelPickerLabelFormatter.cleanModelName(m.name, stripProviderPrefix: true, stripEffort: false),
                                trailingTag: "Cloud",
                                isSelected: isSelected
                            ) {
                                onSelectCloud(m.provider, m.id)
                                isPresented = false
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
    }

    // MARK: - Pinned Bottom Bar (Thinking Effort + Settings)

    private var rightBottomBar: some View {
        HStack(spacing: 8) {
            if !isShowingACPDetail || acpDetailSupportsEffort {
                Text("Effort")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)

                HStack(spacing: 2) {
                    ForEach(AIReasoningEffort.allCases) { level in
                        let isSelected = appState.aiReasoningEffort == level
                        Button {
                            appState.aiReasoningEffort = level
                            syncTieredModelForEffort(level)
                        } label: {
                            Text(level == .medium ? "Med" : level.shortLabel)
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                                .foregroundColor(isSelected ? .primary : .secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(isSelected ? Color.primary.opacity(0.13) : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("\(level.displayName) — \(level.subtitle)")
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
            } else {
                Text("ACP Local CLI Harness")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }

            Spacer()

            Button {
                isPresented = false
                onOpenConnections()
            } label: {
                Image(systemName: "link")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Agent Connections…")

            Button {
                isPresented = false
                onOpenSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("AI Provider Settings…")
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
    }

    // MARK: - Shared Clean Row

    private func detailSubheader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(.secondary.opacity(0.7))
            .padding(.horizontal, 8)
            .padding(.top, 6)
            .padding(.bottom, 2)
    }

    private func modelRow(
        rowID: String,
        brandKey: String,
        title: String,
        trailingTag: String?,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = hoveredRowID == rowID
        return Button(action: action) {
            HStack(spacing: 8) {
                AIProviderBrandIcon(provider: brandKey, size: 13)

                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(isSelected ? .primary : .primary.opacity(0.88))
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                if let tag = trailingTag, !tag.isEmpty {
                    Text(tag)
                        .font(.system(size: 10.5, weight: .regular))
                        .foregroundColor(.secondary.opacity(0.72))
                        .lineLimit(1)
                }

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.primary.opacity(0.92))
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 30, maxHeight: 30)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.primary.opacity(0.10) : (isHovered ? Color.primary.opacity(0.055) : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering { hoveredRowID = rowID } else if hoveredRowID == rowID { hoveredRowID = nil }
        }
    }

    // MARK: - Helpers

    private func initialSourceSelection() -> SourceSelection {
        if isACPActive, installedACPEngines.contains(where: { $0.id == appState.aiProvider }) {
            return .acp(appState.aiProvider)
        }
        if currentKeyMode == "subscription", connectedSubscriptions.contains(subscriptionAuth.activeProvider) {
            return .subscription(subscriptionAuth.activeProvider)
        }
        if currentKeyMode == "direct", configuredBYOKProviders.contains(where: { $0.id == appState.aiProvider }) {
            return .byok(appState.aiProvider)
        }
        if currentKeyMode == "local" {
            if let activeSrv = onlineLocalServers.first(where: { $0.endpoint == LocalLLMService.cachedEndpoint }) {
                return .local(activeSrv.endpoint)
            }
            if let firstSrv = onlineLocalServers.first {
                return .local(firstSrv.endpoint)
            }
        }
        if currentKeyMode == "enterprise", !enterprise.activeProfileID.isEmpty {
            return .enterprise(enterprise.activeProfileID)
        }
        if currentKeyMode == "cloud",
           (SupabaseAuthService.shared.session != nil || DotminiPlatformKeyService.shared.authorizationToken != nil) {
            return .cloud
        }
        return .quickPick
    }

    private func prioritizedSubscriptionList(_ connected: [SubscriptionProviderType]) -> [SubscriptionProviderType] {
        let active = subscriptionAuth.activeProvider
        return connected.sorted { a, b in
            if a == active { return true }
            if b == active { return false }
            let priority: [SubscriptionProviderType] = [.chatgpt, .claude, .gemini, .copilot, .aipass, .thai_gemini_enterprise]
            let ia = priority.firstIndex(of: a) ?? 99
            let ib = priority.firstIndex(of: b) ?? 99
            return ia < ib
        }
    }

    private func matchesQuery(_ fields: String...) -> Bool {
        let q = normalizedQuery
        guard !q.isEmpty else { return true }
        return fields.contains { $0.lowercased().contains(q) }
    }

    private func syncTieredModelForEffort(_ effort: AIReasoningEffort) {
        if currentKeyMode == "subscription" {
            let prov = subscriptionAuth.activeProvider
            let dedup = ModelPickerLabelFormatter.deduplicate(prov.modelInfos)
            if let activeEntry = dedup.first(where: { $0.allModelIDs.contains(appState.aiModel) }) {
                let matched = activeEntry.resolvedModel(for: effort)
                if matched.modelID != appState.aiModel {
                    onSelectSubscription(matched)
                }
            }
            return
        }
        if currentKeyMode == "direct",
           let providerModels = catalog.provider(appState.aiProvider)?.models, !providerModels.isEmpty {
            let base = AIModelCapabilities.stripEffortSuffix(from: appState.aiModel).lowercased()
            let siblings = providerModels.filter { AIModelCapabilities.stripEffortSuffix(from: $0.id).lowercased() == base }
            if siblings.count > 1 {
                let target: AIModelDefinition? = {
                    if let exact = siblings.first(where: { AIReasoningEffort.inferred(fromModelID: $0.id) == effort }) {
                        return exact
                    }
                    let untiered = siblings.first(where: { AIReasoningEffort.inferred(fromModelID: $0.id) == nil })
                    switch effort {
                    case .max:
                        return siblings.first(where: { AIReasoningEffort.inferred(fromModelID: $0.id) == .high }) ?? untiered
                    case .high:
                        return untiered
                    case .medium, .low:
                        return untiered ?? siblings.first(where: { AIReasoningEffort.inferred(fromModelID: $0.id) == .medium })
                    }
                }()
                if let target, target.id != appState.aiModel {
                    onSelectBYOK(appState.aiProvider, target.id)
                }
            }
            return
        }
        if isACPActive {
            if appState.aiProvider == "agy" {
                let liveAGY = ACPLiveModelRegistry.ids(for: "agy")
                let base = AIModelCapabilities.stripEffortSuffix(from: appState.aiModel)
                if !liveAGY.isEmpty,
                   let resolved = ACPAgentSession.resolveLiveAGYModel(base, liveModels: liveAGY, preferredEffort: effort),
                   resolved != appState.aiModel {
                    onSelectACP("agy", resolved)
                }
            }
            acpHost.activeSession?.selectEffort(effort)
        }
    }

    private func triggerRefresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task {
            await LocalEcosystemDiscovery.shared.refresh(force: true)
            await AIModelCatalog.shared.refreshLiveProviderModels(force: true)
            for prov in subscriptionAuth.connectedProviders() {
                await subscriptionAuth.fetchLiveModels(for: prov)
            }
            await LocalLLMService.shared.scanForServers()
            await MainActor.run {
                AIModelCatalog.shared.integrateLocalModels()
                isRefreshing = false
            }
        }
    }
}
