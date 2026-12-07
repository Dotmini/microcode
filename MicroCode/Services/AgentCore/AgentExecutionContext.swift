//
//  AgentExecutionContext.swift
//  MicroCode
//
//  Task-local execution isolation context for multi-workspace, multi-window,
//  and background chat agent runs. Guarantees that every tool invocation,
//  sandbox check, shell working directory, and transcript persistence remains
//  pinned to the exact workspace and conversation that initiated the run,
//  even if the user switches chats, projects, or windows mid-generation.
//

import Foundation

enum AgentExecutionContext {
    @TaskLocal static var workspaceRoot: String?
    @TaskLocal static var chatId: String?
    @TaskLocal static var scopeRawValue: String?
    /// Active tool call ID during tool execution (used to bind live streaming shell stdout/stderr to its card).
    @TaskLocal static var toolCallId: String?
    /// Present (and locked) while a `/plan` run awaits plan approval: AgentToolBox refuses mutating tools.
    @TaskLocal static var planModeGate: PlanModeGate?
}
