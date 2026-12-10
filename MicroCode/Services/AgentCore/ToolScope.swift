//
//  ToolScope.swift
//  MicroCode
//
//  Adaptive Tool Scoping Engine & Hybrid Orchestration Tiers.
//  Filters agent tools by task complexity, device preview state, and domain
//  to optimize token context window and eliminate prompt hallucination.
//  Tirawat Nantamas Founder and CEO of Dotmini Software.
//  Copyright © 2025-2026 Dotmini Software. All rights reserved.
//

import Foundation

enum ToolTier: CaseIterable {
    case core
    case navigation
    case editing
    case planning
    case multiAgent
    case lsp
    case device
    case execution
    case science
    case document
    case multimodal
    case studio
    case embedded
    case mcp
}

/// Which tool schemas are sent with a request. The scope is computed once per user turn (see
/// `AgentService.executeIsolatedRunMessage`) so the `tools` array, the first part of the provider prompt cache
/// prefix, stays byte-identical for every model call of the turn. Core read / edit / search / run tools are always
/// present; everything else is attached by whole-word keyword tiers, by attachments, or on demand through
/// `mcp_orchestrator(action: "search_tools")`.
struct ToolScope {
    static let minimal: Set<ToolTier> = [.core, .mcp]
    static let standard: Set<ToolTier> = [.core, .navigation, .editing, .planning, .lsp, .mcp]
    static let full: Set<ToolTier> = Set(ToolTier.allCases)

    // MARK: - Whole-word prompt matching

    /// Lowercased prompt prepared for keyword tests: ASCII keywords match whole tokens (so "ui" no longer matches
    /// "build" and "dom" no longer matches "random"); keywords with punctuation or non-Latin script (Thai has no
    /// word spaces) match as substrings.
    struct PromptMatcher {
        let lower: String
        let tokens: Set<String>
        let joinedTokens: String

        init(_ prompt: String) {
            lower = prompt.lowercased()
            var parts: [String] = []
            var current = ""
            for scalar in lower.unicodeScalars {
                if (scalar.value < 0x80 && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_")) {
                    current.unicodeScalars.append(scalar)
                } else if !current.isEmpty {
                    parts.append(current)
                    current = ""
                }
            }
            if !current.isEmpty { parts.append(current) }
            var set = Set(parts)
            for part in parts where part.count > 3 && part.hasSuffix("s") && !part.hasSuffix("ss") {
                set.insert(String(part.dropLast()))
            }
            tokens = set
            joinedTokens = " " + parts.joined(separator: " ") + " "
        }

        func matches(_ keyword: String) -> Bool {
            let key = keyword.lowercased()
            let isWordLike = key.unicodeScalars.allSatisfy { scalar in
                scalar.value < 0x80 && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == " ")
            }
            guard isWordLike else { return lower.contains(key) }
            if key.contains(" ") {
                return joinedTokens.contains(" " + key + " ")
            }
            return tokens.contains(key)
        }

        func matchesAny(_ keywords: [String]) -> Bool {
            keywords.contains(where: matches)
        }
    }

    static func promptMatches(_ prompt: String, any keywords: [String]) -> Bool {
        PromptMatcher(prompt).matchesAny(keywords)
    }

    // MARK: - Keyword tiers

    static let deviceAndWebKeywords = [
        "preview", "browser", "simulator", "emulator", "screenshot", "device",
        "computer_use", "computer use", "agent_desktop", "agent-desktop", "accessibility", "menubar", "dock",
        "window", "click", "double_click", "right_click", "hover", "drag", "scroll", "shortcut", "zoom",
        "webapp", "web app", "website", "webpage", "frontend", "localhost", "127.0.0.1", "http://", "https://", "dom", "css", "html",
        "ui", "ux", "layout", "button", "modal", "navbar", "sidebar", "vite", "nextjs", "next.js", "react", "vue", "svelte",
        "android", "ios", "adb", "simctl", "iphone", "ipad", "xcode",
        "หน้าเว็บ", "หน้าจอ", "หน้าต่าง", "พรีวิว", "เปิดเว็บ", "เบราว์เซอร์", "บราวเซอร์", "มือถือ", "จำลอง",
        "แอนดรอยด์", "ไอโฟน", "เช็คหน้า", "ดูหน้า", "ปุ่ม", "แสดงผล", "ดีไซน์", "บัง", "เพี้ยน", "คลิก", "ควบคุม", "แคปจอ", "เมนูบาร์"
    ]

    static func scopeFor(
        prompt: String = "",
        complexity: TaskComplexity,
        domain: AgentDomain?,
        hasMobilePreview: Bool,
        hasMediaAttachments: Bool = false
    ) -> Set<ToolTier> {
        var tiers: Set<ToolTier> = [.core, .mcp]
        let matcher = PromptMatcher(prompt)

        let scienceHits = ["pdb", "alphafold", "protein", "fasta", "mmcif", "chembl", "molecule", "uniprot", "genome", "โปรตีน", "โมเลกุล", "ชีว", "เคมี"]
        if domain == .science || matcher.matchesAny(scienceHits) {
            tiers.insert(.science)
        }

        if hasMobilePreview || matcher.matchesAny(deviceAndWebKeywords) {
            tiers.insert(.device)
        }

        let navigationHits = [
            "git", "diff", "log", "history", "blame", "commit", "branch", "review", "audit", "repo", "repository", "map",
            "overview", "architecture", "structure", "web", "url", "fetch", "docs", "documentation", "download", "api",
            "tab", "tabs", "editor", "cursor", "open file", "slop", "lint", "secret", "secrets", "filler",
            "http://", "https://", "รีวิว", "ตรวจโค้ด", "โครงสร้าง", "ภาพรวม", "เอกสารอ้างอิง"
        ]
        if matcher.matchesAny(navigationHits) || complexity >= .complex {
            tiers.insert(.navigation)
        }

        let editingHits = [
            "rename", "move", "mkdir", "folder", "directory", "directories", "scaffold", "restructure", "reorganize",
            "new project", "boilerplate", "ย้าย", "เปลี่ยนชื่อ", "โฟลเดอร์", "สร้างโปรเจค", "สร้างโปรเจกต์"
        ]
        if matcher.matchesAny(editingHits) || complexity >= .complex {
            tiers.insert(.editing)
        }

        let planningHits = ["plan", "/plan", "[plan mode", "roadmap", "milestone", "step by step", "แผน", "วางแผน"]
        if matcher.matchesAny(planningHits) || complexity >= .complex {
            tiers.insert(.planning)
        }

        let multiAgentHits = [
            "subagent", "subagents", "sub-agent", "agent", "agents", "swarm", "delegate", "parallel", "team", "ceo", "squad",
            "background", "pns", "marathon", "daemon", "24/7", "เอเจนต์", "ทีม", "แบ่งงาน", "ขนาน"
        ]
        if matcher.matchesAny(multiAgentHits) || complexity >= .complex {
            tiers.insert(.multiAgent)
        }

        let lspHits = [
            "lsp", "hover", "definition", "completion", "completions", "autocomplete", "type error", "compile error",
            "compiler", "symbol", "symbols", "refactor", "intellisense", "language server"
        ]
        if matcher.matchesAny(lspHits) {
            tiers.insert(.lsp)
        }

        let executionHits = [
            "playground", "cell", "cells", "notebook", "ardium", "arc", ".ar ", ".mic", "ipynb", "jupyter", "matplotlib", "pandas",
            "เซลล์", "สมุดโน้ต", "โน้ตบุ๊ก", "รันโค้ด", "พล็อต", "กราฟ"
        ]
        let lowerTrimmed = matcher.lower.trimmingCharacters(in: .whitespacesAndNewlines)
        if matcher.matchesAny(executionHits) || lowerTrimmed.hasSuffix(".ar") || lowerTrimmed.hasSuffix(".mic") {
            tiers.insert(.execution)
        }

        let documentHits = [
            "image", "images", "picture", "photo", "screenshot", "pdf", "docx", "doc", "word", "xlsx", "pptx", "csv", "tsv", "ocr",
            "attachment", "attached", "document", "report", "export", "proposal", "quotation", "quote", "invoice", "receipt",
            "memo", "memorandum", "contract", "letter", "sop", "tor", "minutes", "saraban",
            ".png", ".jpg", ".jpeg", ".webp", ".heic", ".svg", ".gif", ".bmp", ".tiff",
            "รูป", "ภาพ", "สกรีนช็อต", "แคปจอ", "เอกสาร", "ไฟล์แนบ", "แนบ", "รายงาน", "ส่งออก",
            "บันทึกข้อความ", "หนังสือราชการ", "หนังสือภายนอก", "ประกาศ", "คำสั่ง", "สารบรรณ", "ครุฑ",
            "ใบเสนอราคา", "ใบแจ้งหนี้", "ใบกำกับภาษี", "ใบเสร็จ", "สัญญา", "ข้อเสนอ", "รายงานการประชุม", "เวิร์ด"
        ]
        if hasMediaAttachments || matcher.matchesAny(documentHits) {
            tiers.insert(.document)
        }

        let generationHits = [
            "generate image", "image generation", "draw", "illustration", "video", "music", "audio", "song", "voice",
            "dictation", "speech", "วิดีโอ", "เพลง", "เสียง", "วาดรูป", "สร้างรูป", "สร้างภาพ"
        ]
        if matcher.matchesAny(generationHits) {
            tiers.insert(.multimodal)
        }

        let studioHits = [
            "database", "sql", "sqlite", "postgres", "postgresql", "mysql", "supabase", "prisma", "drizzle", "migration",
            "api_studio", "database_studio", "postman", "graphql", "endpoint", "endpoints", "webhook", "rest api", "curl",
            "ฐานข้อมูล", "ตาราง", "คิวรี", "ยิง api", "เทส api", "เช็ค api", "หลังบ้าน"
        ]
        if matcher.matchesAny(studioHits) {
            tiers.insert(.studio)
        }

        let embeddedHits = [
            "arduino", "esp32", "stm32", "rp2040", "pico", "firmware", "serial", "uart", "baud", "flash",
            "platformio", "arduino-cli", "iot", "embedded", "gpio", "บอร์ด", "ไมโครคอนโทรลเลอร์", "เซนเซอร์", "แฟลช"
        ]
        if matcher.matchesAny(embeddedHits) {
            tiers.insert(.embedded)
        }

        return tiers
    }

    /// Tier of a tool name; `mcp__local__<name>` resolves through `<name>`, then through name-shape rules, so a newly
    /// registered local tool gets a real tier instead of being sent with every request. External `mcp__<server>__*`
    /// tools are routed by `PNSGanglionRouter` and return nil here.
    static func tier(for name: String) -> ToolTier? {
        if let mapped = toolTierMap[name] { return mapped }
        let localPrefix = "mcp__local__"
        var base = name
        if name.hasPrefix(localPrefix) {
            base = String(name.dropFirst(localPrefix.count))
            if let mapped = toolTierMap[base] { return mapped }
        } else if name.hasPrefix("mcp__") {
            return nil
        }
        let lower = base.lowercased()
        if lower.hasPrefix("git_") || lower.hasPrefix("repo") { return .navigation }
        if lower.hasPrefix("lsp") { return .lsp }
        if lower.hasPrefix("cell_") || lower.hasPrefix("ardium") || lower.hasPrefix("playground") || lower.hasPrefix("notebook") { return .execution }
        if lower.hasPrefix("computer_use") || lower.hasPrefix("device_") || lower.hasPrefix("adb") || lower.contains("browser")
            || lower.contains("simulator") || lower.contains("preview") { return .device }
        if lower.hasPrefix("embedded") || lower.contains("serial") { return .embedded }
        if lower.contains("database") || lower.contains("sql") || lower.contains("api_studio") { return .studio }
        if lower.hasPrefix("generate_") || lower.contains("voice") { return .multimodal }
        if lower.contains("pdf") || lower.contains("image") || lower.contains("ocr") || lower.contains("attachment") { return .document }
        if lower.contains("subagent") || lower.contains("swarm") || lower.contains("agent") { return .multiAgent }
        if lower.contains("plan") { return .planning }
        if lower.contains("science") || lower.contains("alphafold") { return .science }
        // Unknown tools are not sent by default; `search_tools` can still mount them for a turn.
        return .navigation
    }

    static let toolTierMap: [String: ToolTier] = [
        // Core: always sent (read, edit, search, run, verify, skills)
        "file_read": .core, "file_write": .core, "replace_in_file": .core,
        "multi_replace_in_file": .core, "apply_patch": .core, "patch_file": .core,
        "grep_search": .core, "codebase_search": .core, "shell": .core, "git_status": .core,
        "find_symbol": .core, "list_directory_tree": .core, "file_search": .core, "multi_file_read": .core,
        "get_diagnostics": .core, "skill_engine": .core,
        // MCP & Orchestration (always sent: discovery path for every other tool)
        "mcp_orchestrator": .mcp,
        // Navigation / review
        "git_diff": .navigation, "git_log": .navigation, "mcp__local__git_diff": .navigation,
        "repo_map": .navigation, "web_fetch": .navigation,
        "editor_control": .navigation, "slop_check": .navigation,
        // Editing (filesystem layout)
        "create_directory": .editing, "rename_file": .editing,
        // Planning
        "agent_plan": .planning, "create_plan": .planning,
        // Multi-Agent
        "invoke_subagent": .multiAgent, "define_subagent": .multiAgent,
        "send_message": .multiAgent, "manage_subagents": .multiAgent,
        "swarm_orchestrator": .multiAgent, "background_agent": .multiAgent,
        "pns_nervous_system": .multiAgent,
        // LSP
        "lsp_diagnostics": .lsp, "lsp_hover": .lsp,
        "lsp_definition": .lsp, "lsp_completions": .lsp,
        "lsp_status": .lsp, "mcp__local__lsp_intelligence": .lsp,
        // Device, Preview & GUI/ADB Local MCP
        "preview_control": .device, "ide_browser": .device,
        "device_runtime": .device,
        "visual_regression": .device,
        "computer_use": .device,
        "agent_desktop": .device,
        "mcp__local__computer_use_observe": .device,
        "mcp__local__computer_use_act": .device,
        "mcp__local__computer_use_batch": .device,
        "mcp__local__computer_use_windows": .device,
        "mcp__local__computer_use_inspect": .device,
        "mcp__local__computer_use_click": .device,
        "mcp__local__computer_use_type": .device,
        "mcp__local__computer_use_shortcut": .device,
        "mcp__local__computer_use_capture": .device,
        "mcp__local__computer_use_live_test": .device,
        "mcp__local__adb_execute": .device,
        "mcp__local__device_list": .device,
        "mcp__local__device_interact": .device,
        "mcp__local__device_app_manage": .device,
        // Execution (Playground / Cell / Ardium)
        "playground_run": .execution, "cell_run": .execution,
        "cell_list": .execution, "cell_read": .execution,
        "cell_create": .execution, "cell_update": .execution, "cell_delete": .execution,
        "ardium_run": .execution,
        "mcp__local__ardium_compile": .execution,
        "mcp__local__ardium_test": .execution,
        "mcp__local__ardium_diagnose": .execution,
        // Science
        "science_inspect": .science, "alphafold_validate": .science,
        "alphafold_input_validate": .science,
        // Documents & attachments (attachments in this turn or earlier turns always attach this tier)
        "attachment_read": .document, "export_pdf": .document, "export_docx": .document,
        "inspect_image": .document, "extract_pdf": .document, "openthai_ocr": .document,
        // Media generation & voice
        "generate_image": .multimodal, "generate_video": .multimodal,
        "generate_music": .multimodal, "voice_coding": .multimodal,
        // Studio
        "api_studio": .studio, "database_studio": .studio,
        "mcp__local__api_studio": .studio, "mcp__local__database_studio": .studio,
        // Embedded / HIL
        "embedded_list_hardware": .embedded, "embedded_compile": .embedded,
        "embedded_flash": .embedded, "embedded_serial_capture": .embedded,
        "embedded_serial_send": .embedded, "embedded_decode_crash": .embedded
    ]
}
