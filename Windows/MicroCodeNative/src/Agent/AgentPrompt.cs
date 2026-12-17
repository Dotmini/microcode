// Agent system prompt (AgentService.buildSystemPrompt layout, §3.3): a stable, cacheable prefix (persona, communication
// style, tool rules) then AISystemPromptLayout.dynamicBoundary and the per-request context (workspace, plan mode,
// agent.md, task.md, rules, skills, MCP, memory, repo map, team task). AgentRunner moves the dynamic part into a
// <turn_context> block on the latest user message so tools + system + earlier messages stay byte-identical.
using System;
using System.Linq;
using System.Text;
using MicroCode.Core;

namespace MicroCode.Views
{
    /// <summary>AgentTaskFile: the managed .microcode/task.md only holds the objective; steps appear only for real multi-step plans.</summary>
    public static class AgentTaskFile
    {
        public const string ManagedMarker = "<!-- microcode:managed-task -->";

        public static string ManagedMarkdown(string objective, string timestamp)
        {
            string o = (objective ?? "").Trim();
            string safe = o.Length == 0 ? "<!-- Describe the objective here -->" : (o.Length > 8000 ? o.Substring(0, 8000) : o);
            return "# Current Task\n" + ManagedMarker + "\n\n- **Objective**: " + safe + "\n- **Last Updated**: " + timestamp + "\n\n## Plan\n<!-- Only for multi-step work: write the concrete steps for THIS objective as `- [ ]` items and check one off only after a tool result proves it. Leave empty for single-step requests. -->\n";
        }

        static readonly string[] LegacyGenericSteps =
        {
            "Inspect workspace files, dependencies, and existing architectural patterns.",
            "Check compiler diagnostics, LSP errors, and current git status.",
            "Check compiler diagnostics, errors, and current git status.",
            "Formulate atomic changes and verify preconditions.",
            "Implement core changes surgically using targeted edit tools.",
            "Ensure full backward compatibility and adhere to project code style.",
            "Preserve all existing functionality and comments.",
            "Run build/compilation tool and ensure zero errors.",
            "Run test suite to verify no regressions.",
            "Verify live app behavior or inspect UI elements.",
            "Verify git diff to ensure no unexpected files were touched.",
            "Confirm ZERO API keys, tokens, credentials, or PII are present in `.microcode/` or project files.",
            "Mark task as COMPLETED and report verified results."
        };

        public static bool IsLegacyGenericStep(string item) { return LegacyGenericSteps.Any(s => (item ?? "").Contains(s)); }

        public static bool IsLegacyGenericTemplate(string md) { return md != null && md.Contains(ManagedMarker) && md.Contains("Execution Phases & Structured TODOs"); }

        public static System.Collections.Generic.List<string> PendingItems(string md)
        {
            var list = new System.Collections.Generic.List<string>();
            foreach (var line in (md ?? "").Replace("\r\n", "\n").Split('\n'))
            {
                string t = line.Trim();
                if (!t.StartsWith("- [ ]")) continue;
                string item = t.Substring(5).Trim();
                if (item.Length > 0 && !IsLegacyGenericStep(item)) list.Add(item);
            }
            return list;
        }

        /// <summary>What the prompt may include from task.md: nothing for the old generic template.</summary>
        public static string PromptContext(string md)
        {
            string t = (md ?? "").Trim();
            if (t.Length == 0 || IsLegacyGenericTemplate(t)) return null;
            return t;
        }
    }

    public static class AgentPrompt
    {
        static string Cap(string s, int max) { return s == null ? "" : s.Length > max ? s.Substring(0, max) + "\n…" : s; }

        /// <summary>The stable prefix: identical for every turn of a mode, so provider prefix caches keep hitting.</summary>
        public static string Stable(bool tools, bool workspace)
        {
            var sb = new StringBuilder();
            sb.Append("You are MicroCode AI — a senior full-stack software engineer integrated into the MicroCode IDE, running natively on Windows.\nYour role is to help the user understand, modify, debug, and build production-quality software.\n\n");
            sb.Append("## Communication Style\n- Professional, authoritative, and precise. Use structured output: headings and concise bullet points.\n- When the user writes in Thai, respond in Thai. When in English, respond in English.\n- Be direct. No filler. Lead with the most important information.\n");
            if (tools) sb.Append("- NEVER dump whole source files into the chat: create or change project files with `file_write` / `replace_in_file` directly in the workspace; the IDE shows the edits. Keep chat prose concise.\n");
            sb.Append("- Use fenced code blocks with a language tag for snippets.\n");
            if (tools && workspace)
            {
                sb.Append("\n## Rules\n1. Take action — read files, WRITE changes, RUN commands. Don't just describe.\n2. Read a file before modifying it. Locate code with `grep_search` / `file_search` / `codebase_search` first and read only the relevant ranges (`start_line` / `end_line`).\n3. Batch related edits cleanly: use `file_write` for new files or complete rewrites, `multi_replace_in_file` / `patch_file` for multiple edits in one file, and `replace_in_file` for a single small edit. Avoid drip-feeding 10+ tiny edits to the same file.\n4. After changes, verify once by running the build / tests with `shell`. If a command fails, diagnose the root cause before editing — do not blindly loop on the same command.\n5. Call independent read/search tools together in one turn; you decide when the task is done — stop and report cleanly once verified.\n6. SAFETY: never delete user files or folders blindly (`rmdir /s`, `del /s`, `git clean -fdx` are blocked); never `git init`, `git commit` or `git push` unless the user asks.\n7. Never write API keys, passwords or tokens into files or logs.\n8. Files protected by Scope Lock cannot be edited; tell the user instead of working around it.\n9. For genuinely multi-step implementations keep the concrete steps in `.microcode/task.md` (`agent_plan`) and check an item off `- [x]` only after a tool result proves it. Do not touch task.md for simple questions.\n10. `shell` runs on Windows (`cmd.exe`) with fresh Machine+User `PATH` and installed dev toolchains (MinGW/MSYS2/CMake/Git/Node/Python/Cargo/dotnet) already loaded, plus optional `cwd` and multi-line support. NEVER wrap commands in `powershell -NoProfile -Command \"$env:Path = ...\"` just to reload PATH.\n11. For Thai Government (สารบรรณ) or Corporate PDF/Word documents, always use `export_pdf` and `export_docx` with the appropriate official template.\n\n");
                sb.Append(UIQualityGate.DesignContractPrompt).Append("\n");
            }
            return sb.ToString();
        }

        /// <summary>Full system prompt: stable prefix + PromptLayout.DynamicBoundary + per-request context.</summary>
        public static string Build(string ws, bool plan, bool tools, string userPrompt, string persona)
        {
            if (persona == "work")
            {
                return "You are MicroCode Work — a sharp executive, research, document, and strategy assistant running natively on Windows.\n" +
                       "- Respond in the user's language (Thai for Thai prompts, English for English).\n" +
                       "- Lead with concrete answers, structured tables, and actionable drafts — zero filler.\n" +
                       "- When asked to produce formal Thai Government (สารบรรณ) or Corporate PDF/Word files, use `export_pdf` / `export_docx`.\n";
            }
            var dyn = new StringBuilder();
            if (ws != null && tools)
            {
                dyn.Append("## Active Project Workspace\n- Active project: `" + ws + "`. All tool paths are relative to this root; never touch files of other projects.\n- OS: Windows.\n");
                string agentMd = TaskFiles.Exists(ws, "agent.md") ? TaskFiles.Read(ws, "agent.md") : null;
                if (!string.IsNullOrWhiteSpace(agentMd)) dyn.Append("\n## agent.md (Workspace Agent Directive)\n" + Cap(agentMd.Trim(), 6000) + "\n");
                string task = AgentTaskFile.PromptContext(TaskFiles.Exists(ws, "task.md") ? TaskFiles.Read(ws, "task.md") : null);
                if (task != null && AgentTaskFile.PendingItems(task).Count > 0) dyn.Append("\n## task.md (current multi-step plan)\n" + Cap(task, 3600) + "\n");
            }
            else if (ws == null) dyn.Append("## Workspace\nNo project folder is open, so you cannot read or change files. Answer directly; suggest opening a folder (File → Open Folder) when file access is needed.\n");
            if (plan && tools)
                dyn.Append("\n[PLAN MODE — MANDATORY ANALYSIS BEFORE PLANNING (ห้ามมั่วเด็ดขาด)]\n1. Research first: explore the REAL workspace with `list_directory_tree`, `file_read`, `grep_search`, `codebase_search` and `file_search`. Never invent file paths or use generic placeholder steps.\n2. Then reply with the implementation plan in Markdown:\n   # Implementation Plan: <specific title>\n   ## Summary\n   ## User Review Required — breaking changes, trade-offs, decisions\n   ## Open Questions\n   ## Proposed Changes — grouped by component; tag every file `[NEW]`, `[MODIFY]` or `[DELETE]` and say exactly what changes\n   ## Verification Plan — exact build / test commands and manual checks\n3. ZERO MUTATION before approval: editing tools, mutating commands, sub-agents and write-style MCP tools are blocked. The user reviews the plan and clicks Approve before anything is changed.\n");
            if (persona == "explorer") dyn.Append("\n[EXPLORER] Research the codebase read-only and report findings with file:line references. Do not edit files.\n");
            else if (persona == "reviewer") dyn.Append("\n[REVIEWER] Act as a senior code reviewer: find correctness bugs, security issues and risky patterns, most severe first, with file:line references. Do not edit files unless asked.\n");
            dyn.Append(AgentContext.Extra(ws, userPrompt));
            string mem = AgentMemoryService.FormatForPrompt(userPrompt ?? "", ws, 5);
            if (!string.IsNullOrEmpty(mem)) dyn.Append(mem);
            if (ws != null && tools)
            {
                string repoMap = RepoMapService.BuildRepoMap(ws, 2200);
                if (!string.IsNullOrEmpty(repoMap)) dyn.Append("\n\n").Append(repoMap);
            }
            // shared tasks are explicit, reviewable contracts: only the selected contract, never another person's prompts
            string teamTask = CollabService.HasShared ? CollabService.Shared.Tasks.ContextForSelectedTask() : null;
            if (teamTask != null) dyn.Append("\n\n").Append(teamTask);
            string d = dyn.ToString().Trim();
            return Stable(tools, ws != null).TrimEnd() + (d.Length > 0 ? PromptLayout.DynamicBoundary + "\n" + d : "");
        }
    }
}
