//
//  ACPAgentChatView.swift
//  MicroCode
//
//  Chat view for external coding agent conversations.
//  Renders streaming text, tool calls, thinking blocks, and permission requests.
//

import SwiftUI

// MARK: - ACP Chat View

struct ACPAgentChatView: View {
    @ObservedObject var acpHost = ACPHostService.shared
    @ObservedObject private var toolApprovalManager = ToolApprovalManager.shared
    @State private var inputText: String = ""
    @State private var acpMessages: [ACPChatMessage] = []
    @State private var streamConsumerTask: Task<Void, Never>?
    
    var body: some View {
        VStack(spacing: 0) {
            // Messages area
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(acpMessages) { message in
                        ACPChatMessageRow(message: message)
                    }
                }
                .padding()
            }
            .background(Color.black)
            
            Divider()
                .background(Color.white.opacity(0.08))
            
            // Status bar
            HStack {
                if let session = acpHost.activeSession {
                    Text(session.config.name)
                        .foregroundColor(.white)
                    ACPSessionControlsView(session: session)
                    Spacer()
                    Text(session.state.statusLabel)
                        .foregroundColor(session.state.isActive ? .white : Color.white.opacity(0.6))
                    Text(formatTime(session.elapsedSeconds))
                        .foregroundColor(Color.white.opacity(0.6))
                        
                    if ProjectMemoryService.shared.isLoaded {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 6, height: 6)
                            .help("Project Memory Loaded")
                    }
                } else {
                    Text("No agent connected")
                        .foregroundColor(Color.white.opacity(0.6))
                    Spacer()
                }
            }
            .font(.caption)
            .padding(.horizontal)
            .padding(.vertical, 4)
            .background(Color.black)
            
            Divider()
                .background(Color.white.opacity(0.08))
            
            if toolApprovalManager.pendingRequest != nil {
                ToolApprovalView(manager: toolApprovalManager)
                    .padding(.horizontal)
                    .padding(.vertical, 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            
            // Input area
            HStack(alignment: .bottom) {
                TextEditor(text: $inputText)
                    .frame(minHeight: 36, maxHeight: 100)
                    .padding(4)
                    .background(Color.black)
                    .cornerRadius(8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(Color.white.opacity(0.15), lineWidth: 1)
                    )
                
                Button(action: sendACPMessage) {
                    Image(systemName: "paperplane.fill")
                        .foregroundColor(.black)
                        .padding(10)
                        .background(Color.white)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding()
            .background(Color.black)
        }
        .frame(minWidth: 400, minHeight: 500)
        .background(Color.black)
        .onDisappear {
            streamConsumerTask?.cancel()
        }
    }
    
    private func sendACPMessage() {
        let prompt = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        let userMsg = ACPChatMessage(id: UUID(), role: .user, content: prompt, messageType: .text)
        acpMessages.append(userMsg)
        inputText = ""
        
        // Resolve real workspace path from AppState instead of '/'
        let workspace = AppState.shared?.workspaceFolder?.path
            ?? AppState.shared?.activeTerminalDirectory
            ?? AgentService.shared.currentWorkspace
            ?? FileManager.default.homeDirectoryForCurrentUser.path

        guard let agentId = acpHost.activeAgentId,
              let config = acpHost.registeredConfigs.first(where: { $0.id == agentId }) else {
            acpMessages.append(ACPChatMessage(id: UUID(), role: .agent, content: "No agent connected. Connect one in Agent Connections.", messageType: .error))
            return
        }
        let session = acpHost.getOrCreateSession(for: config)
        streamConsumerTask?.cancel()
        // Subscribe BEFORE starting, so errors raised while launching (missing binary, handshake failure) are never lost.
        let stream = session.eventStream
        let selectedModel: String? = {
            if let appState = AppState.shared, appState.aiProvider == config.type.engineId, !appState.aiModel.isEmpty {
                return appState.aiModel
            }
            return session.currentModelId
        }()
        session.start(task: prompt, workspacePath: workspace, model: selectedModel)
        let responseId = UUID()
        
        streamConsumerTask = Task { @MainActor in
            var accumulatedText = ""
            var thinkingMessageId: UUID?
            var accumulatedThinking = ""
            for await event in stream {
                if Task.isCancelled { break }
                switch event {
                case .thinking, .systemInfo, .progress, .sessionInit:
                    break
                default:
                    // Visible output closes the current thinking block; the next thought starts a new one.
                    thinkingMessageId = nil
                    accumulatedThinking = ""
                }
                switch event {
                case .text(let chunk):
                    accumulatedText += chunk
                    if let idx = acpMessages.lastIndex(where: { $0.id == responseId }) {
                        acpMessages[idx] = ACPChatMessage(id: responseId, role: .agent, content: accumulatedText, messageType: .text)
                    } else {
                        acpMessages.append(ACPChatMessage(id: responseId, role: .agent, content: accumulatedText, messageType: .text))
                    }
                case .thinking(let thought):
                    // Consecutive thinking chunks are one thought: grow a single message instead of one row per chunk.
                    accumulatedThinking += thought
                    if let thinkingId = thinkingMessageId,
                       let idx = acpMessages.lastIndex(where: { $0.id == thinkingId }) {
                        acpMessages[idx] = ACPChatMessage(id: thinkingId, role: .agent, content: accumulatedThinking, messageType: .thinking)
                    } else {
                        let thinkingId = UUID()
                        thinkingMessageId = thinkingId
                        acpMessages.append(ACPChatMessage(id: thinkingId, role: .agent, content: accumulatedThinking, messageType: .thinking))
                    }
                case .toolCall(let tc):
                    let summary = tc.diffs.isEmpty ? tc.displaySummary : ([tc.displaySummary] + tc.diffs.map(\.summary)).joined(separator: "\n")
                    acpMessages.append(ACPChatMessage(id: UUID(), role: .agent, content: summary, messageType: .toolCall, toolName: tc.name))
                case .toolResult(let tr):
                    acpMessages.append(ACPChatMessage(id: UUID(), role: .agent, content: tr.content, messageType: .toolResult, toolName: tr.toolName, isSuccess: !tr.isError))
                case .permissionRequest(let perm):
                    acpMessages.append(ACPChatMessage(id: UUID(), role: .agent, content: perm.description, messageType: .permission, permissionRequestId: perm.id))
                case .error(let err):
                    acpMessages.append(ACPChatMessage(id: UUID(), role: .agent, content: err, messageType: .error))
                case .complete(let res):
                    if accumulatedText.isEmpty && !res.result.isEmpty {
                        acpMessages.append(ACPChatMessage(id: responseId, role: .agent, content: res.result, messageType: .text))
                    }
                case .systemInfo(let info):
                    if info.subtype == "model_unavailable" || info.subtype == "rpc_error" || info.subtype == "rpc_timeout" {
                        acpMessages.append(ACPChatMessage(id: UUID(), role: .system, content: info.message, messageType: .error))
                    }
                case .sessionInit, .progress:
                    break
                }
            }
        }
    }
    
    private func formatTime(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%02d:%02d", m, s)
    }
}

// MARK: - ACP Session Controls (agent-reported models / modes)

/// Transport badge plus model and mode menus built from exactly what the agent reported over ACP.
/// Selecting an entry calls `session/set_model` / `session/set_mode` on the live session.
struct ACPSessionControlsView: View {
    @ObservedObject var session: ACPAgentSession

    var body: some View {
        HStack(spacing: 8) {
            if let transport = session.transportLabel {
                Text(session.isUsingACPTransport ? "ACP" : "Headless")
                    .font(.system(size: 9, weight: .bold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.white.opacity(session.isUsingACPTransport ? 0.18 : 0.08))
                    .foregroundColor(.white)
                    .clipShape(Capsule())
                    .help(transport)
            }
            if !session.availableModels.isEmpty {
                Menu {
                    ForEach(session.availableModels) { model in
                        Button {
                            selectModel(model.id)
                        } label: {
                            if model.id == session.currentModelId {
                                Label(model.name, systemImage: "checkmark")
                            } else {
                                Text(model.name)
                            }
                        }
                        .help(model.description ?? model.id)
                    }
                } label: {
                    Text(session.availableModels.first(where: { $0.id == session.currentModelId })?.name ?? session.currentModelId ?? "Model")
                        .foregroundColor(Color.white.opacity(0.85))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            if !session.availableModes.isEmpty {
                Menu {
                    ForEach(session.availableModes) { mode in
                        Button {
                            session.selectMode(mode.id)
                        } label: {
                            if mode.id == session.currentModeId {
                                Label(mode.name, systemImage: "checkmark")
                            } else {
                                Text(mode.name)
                            }
                        }
                        .help(mode.description ?? mode.id)
                    }
                } label: {
                    Text(session.availableModes.first(where: { $0.id == session.currentModeId })?.name ?? "Mode")
                        .foregroundColor(Color.white.opacity(0.85))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
        }
    }

    private func selectModel(_ id: String) {
        session.selectModel(id)
        if let appState = AppState.shared, appState.aiProvider == session.config.type.engineId, appState.aiModel != id {
            appState.aiModel = id
        }
    }
}

// MARK: - ACP Chat Message Model (View-local, avoids conflict with existing ChatMessage)

enum ACPChatRole {
    case user, agent, system
}

enum ACPChatMessageType {
    case text, thinking, toolCall, toolResult, error, permission
}

struct ACPChatMessage: Identifiable {
    let id: UUID
    let role: ACPChatRole
    let content: String
    let messageType: ACPChatMessageType
    var toolName: String?
    var isSuccess: Bool?
    var permissionRequestId: String?
}

// MARK: - ACP Chat Message Row

struct ACPChatMessageRow: View {
    let message: ACPChatMessage
    @State private var isExpanded: Bool = false
    @State private var permissionDecision: Bool? = nil
    
    var body: some View {
        HStack {
            if message.role == .user {
                Spacer()
                Text(message.content)
                    .padding(10)
                    .background(Color.white)
                    .foregroundColor(.black)
                    .cornerRadius(12)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    switch message.messageType {
                    case .text:
                        Text(message.content)
                            .padding(10)
                            .foregroundColor(.white)
                            .background(Color.white.opacity(0.06))
                            .cornerRadius(12)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(Color.white.opacity(0.1), lineWidth: 1)
                            )
                    case .thinking:
                        DisclosureGroup(isExpanded: $isExpanded) {
                            Text(message.content)
                                .font(.callout)
                                .foregroundColor(Color.white.opacity(0.7))
                        } label: {
                            HStack {
                                Image(systemName: "brain")
                                Text("Thinking...")
                            }
                            .foregroundColor(Color.white.opacity(0.7))
                        }
                        .padding(10)
                        .background(Color.white.opacity(0.04))
                        .cornerRadius(12)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(Color.white.opacity(0.08), lineWidth: 1)
                        )
                    case .toolCall:
                        DisclosureGroup(isExpanded: $isExpanded) {
                            Text(message.content)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundColor(Color.white.opacity(0.85))
                        } label: {
                            HStack {
                                Image(systemName: "wrench.and.screwdriver")
                                Text(message.toolName ?? "Tool Call")
                                    .fontWeight(.medium)
                            }
                            .foregroundColor(.white)
                        }
                        .padding(10)
                        .background(Color.white.opacity(0.04))
                        .cornerRadius(12)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(Color.white.opacity(0.12), lineWidth: 1)
                        )
                    case .toolResult:
                        Text(message.content)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(Color.white.opacity(0.85))
                            .padding(10)
                            .background(Color.white.opacity(0.04))
                            .cornerRadius(12)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
                            )
                    case .error:
                        Text(message.content)
                            .padding(10)
                            .background(Color.white.opacity(0.08))
                            .foregroundColor(.white)
                            .cornerRadius(12)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12)
                                    .stroke(Color.white.opacity(0.2), lineWidth: 1)
                            )
                    case .permission:
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Permission requested: \(message.content)")
                                .foregroundColor(.white)
                            if let decision = permissionDecision {
                                Text(decision ? "Approved" : "Rejected")
                                    .font(.caption)
                                    .foregroundColor(decision ? .green : .red)
                            } else if let reqId = message.permissionRequestId {
                                HStack(spacing: 8) {
                                    Button("Approve") {
                                        permissionDecision = true
                                        ACPHostService.shared.respondToPermission(reqId, approved: true)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    Button("Reject") {
                                        permissionDecision = false
                                        ACPHostService.shared.respondToPermission(reqId, approved: false)
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                        }
                        .padding(10)
                        .background(Color.white.opacity(0.08))
                        .cornerRadius(12)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(Color.white.opacity(0.2), lineWidth: 1)
                        )
                    }
                }
                Spacer()
            }
        }
    }
}
