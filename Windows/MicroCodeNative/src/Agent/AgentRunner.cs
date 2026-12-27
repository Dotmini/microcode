// Autonomous agent loop (AgentService + AgentToolBox + ToolApprovalManager): streams OpenAI-compatible chat/completions or
// Anthropic Messages with native tool calls (an XML <tool_call> bridge for models without function calling), runs the
// workspace-sandboxed tools, asks for approval per mode (Safe / Smart / Full Auto), honours Scope Lock and keeps a
// checkpoint of every file it edits so a turn can be reverted.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using System.Windows;
using MicroCode.Core;

namespace MicroCode.Views
{
    public class ToolStep
    {
        public string Name, Target, Result, Path;
        public bool Ok = true;
        /// <summary>Offset into the reply text where the call happened (-1: show before the text).</summary>
        public int At = -1;
        public int Added, Removed, Lines;
        /// <summary>File holding the pre-edit content; Existed=false when the agent created the file.</summary>
        public string Checkpoint;
        public bool Existed = true;
        /// <summary>Snapshot of the file right after this edit (for the diff card and Restore).</summary>
        public string After;
        public bool Reverted;
        public DateTime Time = DateTime.Now;
        /// <summary>How the call was allowed: auto (mode / always-allow), approved, rejected, timeout, blocked.</summary>
        public string Approval = "auto";
        /// <summary>Approval identity (per action for multi-action tools: "skill_engine.run_script"); Always Allow is keyed by it.</summary>
        [ScriptIgnore] public string ApprovalKey;
        /// <summary>Extra per-file rows of a multi-file tool (apply_patch): each keeps its own checkpoint so Revert covers every file.</summary>
        [ScriptIgnore] public List<ToolStep> Children;
    }

    public class AgentCallbacks
    {
        public Action<string> OnText, OnThinking, OnActivity;
        public Action<ToolStep> OnStepStart, OnStep;
        public Func<ToolStep, Dictionary<string, object>, Task<bool>> Approve;
    }

    /// <summary>Extra tools for one agent run (Cell Mode adds cell_list … cell_run). Execute returns null for names it does not own;
    /// it runs on a worker thread and may block until the tool finishes.</summary>
    public class ToolExtension
    {
        public List<Dictionary<string, object>> Schemas = new List<Dictionary<string, object>>();
        public Func<string, Dictionary<string, object>, ToolStep, CancellationToken, string> Execute;
        public Func<string, Dictionary<string, object>, string> Target;
    }

    public class AgentResult
    {
        public string Text = "", Thinking = "", Model;
        public List<ToolStep> Steps = new List<ToolStep>();
        /// <summary>Token usage summed over every model call of the turn; Estimated when the API did not report usage.</summary>
        public int InputTokens, OutputTokens, Requests;
        public bool Estimated;
    }

    public static partial class AgentRunner
    {
        static readonly HttpClient Http = new HttpClient { Timeout = TimeSpan.FromMinutes(15) };
        static JavaScriptSerializer Js { get { return DJ.S; } }

        public static bool AgentModeEnabled { get { return Defaults.Bool("agentMode", true); } }

        // ── isolated runs (Consensus sandbox, PNS worktrees) ────────────────────
        class Isolation { public string Root, Workspace; }
        /// <summary>Set for the duration of an isolated run: tools resolve paths against the isolated copy instead of the open workspace.</summary>
        static readonly AsyncLocal<Isolation> Isolated = new AsyncLocal<Isolation>();
        static bool InIsolation { get { return Isolated.Value != null; } }

        /// <summary>Runs an agent turn whose tools work in <paramref name="root"/> — a sandbox or worktree copy of <paramref name="workspace"/>.
        /// Paths cannot leave the copy, .microcode/*.md stay inside it, no checkpoints are written to the data folder, and Scope Lock
        /// is checked against the real workspace file the copy mirrors.</summary>
        public static async Task<AgentResult> RunIsolated(string root, string workspace, List<ChatMessage> history, string system, bool readOnly, AgentCallbacks cb, CancellationToken ct)
        {
            return await RunIsolated(root, workspace, history, system, readOnly, cb, ct, null);
        }

        static readonly AsyncLocal<string> IsolatedModelOverride = new AsyncLocal<string>();

        public static async Task<AgentResult> RunIsolated(string root, string workspace, List<ChatMessage> history, string system, bool readOnly, AgentCallbacks cb, CancellationToken ct, string modelOverride)
        {
            Isolated.Value = new Isolation { Root = System.IO.Path.GetFullPath(root).TrimEnd('\\'), Workspace = workspace };
            IsolatedModelOverride.Value = string.IsNullOrWhiteSpace(modelOverride) ? null : modelOverride.Trim();
            try { return await Run(history, system, true, readOnly, null, cb, ct); }
            finally { IsolatedModelOverride.Value = null; }
        }

        /// <summary>Runs one tool inside an isolated copy (engine-run commands: Auditor tests, PNS verification). Errors come back as "Error: …".</summary>
        public static string ExecuteIsolated(string root, string workspace, string tool, Dictionary<string, object> args, ToolStep step, CancellationToken ct)
        {
            var prev = Isolated.Value;
            Isolated.Value = new Isolation { Root = System.IO.Path.GetFullPath(root).TrimEnd('\\'), Workspace = workspace };
            try
            {
                string name = Normalize(tool);
                step.Name = name; step.Target = Target(name, args);
                return Execute(name, args, step, null, ct);
            }
            catch (OperationCanceledException) { throw; }
            catch (Exception ex) { return "Error: " + ex.Message; }
            finally { Isolated.Value = prev; }
        }

        static readonly AsyncLocal<ToolExtension> Extension = new AsyncLocal<ToolExtension>();
        /// <summary>Restricts one run to the tools <c>allow</c> accepts (Inline Edit: silent-approval tools only) and caps its model calls.</summary>
        static readonly AsyncLocal<Tuple<Func<string, bool>, int>> Scope = new AsyncLocal<Tuple<Func<string, bool>, int>>();
        public static async Task<AgentResult> RunScoped(Func<string, bool> allow, int maxSteps, List<ChatMessage> history, string system, string sessionId, AgentCallbacks cb, CancellationToken ct)
        {
            Scope.Value = Tuple.Create(allow, maxSteps);
            return await Run(history, system, true, true, sessionId, cb, ct);
        }

        /// <summary>Runs an agent turn with <paramref name="ext"/>'s tools added to the standard workspace tools.</summary>
        public static async Task<AgentResult> RunWithTools(ToolExtension ext, List<ChatMessage> history, string system, bool readOnly, string sessionId, AgentCallbacks cb, CancellationToken ct)
        {
            Extension.Value = ext;
            return await Run(history, system, true, readOnly, sessionId, cb, ct);
        }

        // ── tool schemas (AgentToolBox canonical names) ─────────────────────────
        static Dictionary<string, object> P(string type, string desc) { return new Dictionary<string, object> { { "type", type }, { "description", desc } }; }
        static Dictionary<string, object> Tool(string name, string desc, Dictionary<string, object> props, params string[] required)
        {
            return new Dictionary<string, object> { { "name", name }, { "description", desc }, { "parameters", new Dictionary<string, object> { { "type", "object" }, { "properties", props }, { "required", required } } } };
        }

        public static List<Dictionary<string, object>> ToolSchemas(bool readOnly)
        {
            var list = new List<Dictionary<string, object>>
            {
                Tool("list_directory_tree", "List files and folders under a workspace directory (recursively, up to `depth` levels, default 2).",
                    new Dictionary<string, object> { { "path", P("string", "Directory relative to the workspace root ('.' for the root).") }, { "depth", P("integer", "How many levels to descend (1-5).") } }, "path"),
                Tool("file_read", "Read a text file from the workspace. For large files pass 1-based start_line / end_line.",
                    new Dictionary<string, object> { { "path", P("string", "File path relative to the workspace root.") }, { "start_line", P("integer", "First line to read (1-based).") }, { "end_line", P("integer", "Last line to read (inclusive).") } }, "path"),
                Tool("grep_search", "Search file contents in the workspace with a regular expression (case-insensitive). Returns path:line: text matches.",
                    new Dictionary<string, object> { { "query", P("string", "Regular expression to search for.") }, { "path", P("string", "Optional sub-directory to search in.") }, { "include", P("string", "Optional file glob filter such as *.py or *.cs.") } }, "query"),
                Tool("file_search", "Find files by name with a glob pattern such as *.json, **/test_*.py or *config*.",
                    new Dictionary<string, object> { { "pattern", P("string", "Glob pattern matched against workspace-relative paths.") } }, "pattern"),
                Tool("read_skill", "Load the full instructions of an available skill by name.",
                    new Dictionary<string, object> { { "name", P("string", "Exact skill name from the Available skills list.") } }, "name"),
                Tool("multi_file_read", "Read multiple files at once. More efficient than multiple file_read calls. Returns combined content with file headers.",
                    new Dictionary<string, object> { { "paths", P("string", "Comma-separated list of file paths (relative to the workspace root).") }, { "max_lines", P("integer", "Maximum lines per file (default: 100).") } }, "paths"),
                Tool("find_symbol", "Find function, class, struct, protocol, enum definitions and call-site references in the workspace. Ranks symbol declarations above call sites.",
                    new Dictionary<string, object> { { "symbol", P("string", "Symbol name to find (function, class, struct name).") }, { "directory", P("string", "Directory to search in (optional, defaults to the workspace).") }, { "type", P("string", "Symbol type: function, class, struct, enum, or all (default: all).") } }, "symbol"),
                Tool("git_status", "Get git status of the current repository.",
                    new Dictionary<string, object> { { "path", P("string", "Repository path (default: the workspace root).") } }),
                Tool("git_diff", "Show the git diff of the working tree (or of staged changes) for the repository or one path.",
                    new Dictionary<string, object> { { "path", P("string", "Optional file or folder to limit the diff to.") }, { "staged", P("boolean", "Diff the staged changes instead of the working tree.") } }),
                Tool("git_log", "Show recent commits (one line each) for the repository or one path.",
                    new Dictionary<string, object> { { "path", P("string", "Optional file or folder to limit the history to.") }, { "max_count", P("integer", "How many commits (default 20, max 200).") } }),
                Tool("get_diagnostics", "Get current compiler / linter diagnostics (errors, warnings) for a file from its Language Server.",
                    new Dictionary<string, object> { { "path", P("string", "File path relative to the workspace root.") } }, "path"),
                Tool("web_fetch", "Fetch content from a URL.",
                    new Dictionary<string, object> { { "url", P("string", "URL to fetch (http or https).") } }, "url"),
                Tool("web_search", "Search the live web for up-to-date information, news, documentation, company data, or statistics. Prefer this over writing curl/python web scrapers in shell.",
                    new Dictionary<string, object> { { "query", P("string", "Search query (supports Thai, English, and operators like site:)") }, { "max_results", P("integer", "Maximum results to return (default 8, max 15)") } }, "query"),
                Tool("repo_map", "Build a compact structural map of files and symbols across the workspace.",
                    new Dictionary<string, object> { { "max_chars", P("integer", "Maximum output length (default 6000).") } }),
                Tool("codebase_search", "Search workspace files and symbols ranked by relevance to a concept, symbol or keyword query (use grep_search for an exact regex).",
                    new Dictionary<string, object> { { "query", P("string", "Concept, symbol, or keyword query.") }, { "limit", P("integer", "Max results (default 15).") } }, "query"),
                Tool("skill_engine", "Match skills, read instructions, run bundled scripts/ or crystallize a new skill.",
                    new Dictionary<string, object> { { "action", P("string", "match|read|run_script|crystallize") }, { "skill_name", P("string", "Skill name") }, { "query_or_script", P("string", "Query, script relative path, or description") }, { "instructions", P("string", "Body markdown for crystallize") } }, "action"),
                Tool("create_plan", "Record a structured Markdown implementation plan (.microcode/plan.md; optional checklist in task.md) for the user to review. Include sections, the changes per file tagged [NEW] / [MODIFY] / [DELETE], open questions and verification steps.",
                    new Dictionary<string, object> { { "title", P("string", "Plan title") }, { "markdown", P("string", "Full implementation plan Markdown") }, { "summary", P("string", "Optional short summary") }, { "todos", P("string", "Optional checklist lines (- [ ] ...)") } }, "markdown"),
                Tool("agent_plan", "Durable plan in .microcode/task.md for genuinely multi-step work: 'set' writes plan nodes, 'complete' checks one off only with verification evidence; 'read' shows the file.",
                    new Dictionary<string, object> { { "action", P("string", "set|complete|read (legacy: write|check)") }, { "plan_json", P("string", "For set: JSON array of {id,title,description,dependencies,verification,owner}") }, { "node_id", P("string", "For complete: exact node id") }, { "evidence", P("string", "For complete: concise verification evidence from a tool result") }, { "success", P("boolean", "Whether the node verification passed") }, { "content", P("string", "Legacy write/check: task.md Markdown or the item text to check") } }, "action"),
                Tool("lsp_status", "Show active Language Server (LSP) connections and diagnostic totals.",
                    new Dictionary<string, object>()),
                Tool("lsp_hover", "Get type/documentation hover info from Language Server at file:line:col.",
                    new Dictionary<string, object> { { "path", P("string", "Workspace file path") }, { "line", P("integer", "1-based line") }, { "column", P("integer", "1-based column") } }, "path", "line", "column"),
                Tool("lsp_definition", "Go to symbol definition via Language Server at file:line:col.",
                    new Dictionary<string, object> { { "path", P("string", "Workspace file path") }, { "line", P("integer", "1-based line") }, { "column", P("integer", "1-based column") } }, "path", "line", "column"),
                Tool("lsp_completions", "Request LSP completions at file:line:col.",
                    new Dictionary<string, object> { { "path", P("string", "Workspace file path") }, { "line", P("integer", "1-based line") }, { "column", P("integer", "1-based column") } }, "path", "line", "column"),
                Tool("lsp_diagnostics", "Read LSP compiler/linter diagnostics for a file or workspace.",
                    new Dictionary<string, object> { { "path", P("string", "File path (optional)") } }),
                Tool("define_subagent", "Define a reusable specialist sub-agent profile.",
                    new Dictionary<string, object> { { "name", P("string", "Unique sub-agent type name") }, { "description", P("string", "Purpose") }, { "system_prompt", P("string", "Instructions for the sub-agent") }, { "enable_write_tools", P("boolean", "Allow workspace edits") } }, "name", "description", "system_prompt"),
                Tool("invoke_subagent", "Launch a specialized sub-agent (supports multi-model & acp:* routing).",
                    new Dictionary<string, object> { { "type_name", P("string", "Defined type or archetype (architect|implementer|frontend_engineer|backend_engineer|reviewer|test_runner|research|security_auditor|bug_hunter|self)") }, { "role", P("string", "Short role title") }, { "prompt", P("string", "Actionable task prompt") }, { "model", P("string", "Optional model override or acp:<engine>") }, { "wait", P("boolean", "Wait for result (default true)") } }, "role", "prompt"),
                Tool("manage_subagents", "List or stop active sub-agents.",
                    new Dictionary<string, object> { { "action", P("string", "list|kill|kill_all") }, { "id", P("string", "Target conversationId for kill") } }, "action"),
                Tool("send_message", "Send a follow-up message or prompt to a running/idle sub-agent.",
                    new Dictionary<string, object> { { "recipient", P("string", "Sub-agent conversationId") }, { "message", P("string", "Message text") } }, "recipient", "message"),
                SubAgentHarness.SwarmOrchestratorSchema(),
                Tool("slop_check", "Run the deterministic Zero-AI-Slop UX/UI/HI quality gate across UI files in the workspace.",
                    new Dictionary<string, object> { { "paths", P("string", "Optional comma-separated file paths (defaults to all UI files in workspace)") }, { "user_prompt", P("string", "Optional user prompt to check explicit style opt-ins") } }),
                Tool("editor_control", "Open a file or switch IDE mode (code|agent|notebook|playground|science|remote|embedded|api|browser).",
                    new Dictionary<string, object> { { "action", P("string", "open_file|switch_mode|list_open") }, { "path", P("string", "File path for open_file") }, { "mode", P("string", "Mode name for switch_mode") } }, "action"),
                Tool("preview_control", "Control the Live WebApp Preview dock (navigate, pin URL, reload, inspect viewport).",
                    new Dictionary<string, object> { { "action", P("string", "open|navigate|reload|status") }, { "url", P("string", "Target localhost/http URL to pin and preview") }, { "viewport", P("string", "responsive|iphone|ipad|macbook") } }, "action"),
                Tool("ide_browser", "Control the built-in IDE Web Browser (open URL, inspect status).",
                    new Dictionary<string, object> { { "action", P("string", "navigate|status") }, { "url", P("string", "URL to open in IDE Browser") } }, "action"),
                Tool("api_studio", "Execute an HTTP request for API testing.",
                    new Dictionary<string, object> { { "method", P("string", "GET|POST|PUT|DELETE|PATCH") }, { "url", P("string", "Target URL") }, { "body", P("string", "Optional JSON request body") } }, "url"),
                Tool("database_studio", "Run a read/write SQL query against SQLite or configured database.",
                    new Dictionary<string, object> { { "connection", P("string", "Path to .sqlite/.db or connection string") }, { "sql", P("string", "SQL query") } }, "connection", "sql")
            };
            list.Add(Tool("shell", readOnly
                    ? "Run a READ-ONLY command in the workspace on Windows (cmd.exe with fresh Machine+User PATH and installed dev toolchains already loaded): dir, type, findstr, where, tree, git status / diff / log / show. Commands that change files or state are refused until the plan is approved."
                    : "Run a command in the workspace on Windows (cmd.exe with fresh Machine+User PATH and installed dev toolchains such as MinGW/MSYS2/CMake/Git/Node/Python/Cargo/dotnet already loaded; supports optional cwd and multi-line commands). Returns exit code and output. Never wrap commands in PowerShell just to reload PATH.",
                new Dictionary<string, object> { { "command", P("string", "Command line (or multi-line Windows batch commands) to execute.") }, { "cwd", P("string", "Optional working directory relative to the workspace root.") }, { "timeout_seconds", P("integer", "Kill the command after this many seconds (default 120, max 600).") } }, "command"));
            if (!readOnly)
            {
                list.Add(Tool("file_write", "Create a new file or overwrite an existing one with the complete new content.",
                    new Dictionary<string, object> { { "path", P("string", "File path relative to the workspace root.") }, { "content", P("string", "Complete file content.") } }, "path", "content"));
                list.Add(Tool("replace_in_file", "Edit a file by replacing an exact snippet. old_string must match the file exactly (whitespace included) and be unique unless replace_all is true. Prefer this over file_write for small edits to existing files.",
                    new Dictionary<string, object> { { "path", P("string", "File path relative to the workspace root.") }, { "old_string", P("string", "Exact text to replace.") }, { "new_string", P("string", "Replacement text.") }, { "replace_all", P("boolean", "Replace every occurrence.") } }, "path", "old_string", "new_string"));
                list.Add(Tool("multi_replace_in_file", "Apply multiple non-adjacent replacements to a single file atomically. Supports optional start_line/end_line scoping per chunk so identical snippets in different functions never collide.",
                    new Dictionary<string, object> { { "path", P("string", "File path relative to the workspace root.") }, { "edits", P("string", "JSON array of replacement chunks: [{\"old_text\": \"...\", \"new_text\": \"...\", \"start_line\": 10, \"end_line\": 25}, ...]") } }, "path", "edits"));
                list.Add(Tool("patch_file", "Apply multiple find-and-replace edits to a file atomically in a single operation. More efficient than multiple replace_in_file calls.",
                    new Dictionary<string, object> { { "path", P("string", "File path relative to the workspace root.") }, { "edits", P("string", "JSON array of edits: [{\"old\": \"text to find\", \"new\": \"replacement text\"}, ...]") } }, "path", "edits"));
                list.Add(Tool("apply_patch", "Apply a multi-file Codex V4A patch (*** Begin Patch ... *** Update/Add/Delete File: ...) or unified git diff across the workspace atomically.",
                    new Dictionary<string, object> { { "patch", P("string", "The patch string in Codex V4A format (*** Begin Patch ... *** End Patch) or unified diff format.") } }, "patch"));
                list.Add(Tool("create_directory", "Create a directory (and parent directories if needed).",
                    new Dictionary<string, object> { { "path", P("string", "Directory path relative to the workspace root.") } }, "path"));
                list.Add(Tool("rename_file", "Rename or move a file from one path to another.",
                    new Dictionary<string, object> { { "old_path", P("string", "Current file path.") }, { "new_path", P("string", "New file path.") } }, "old_path", "new_path"));
                list.Add(Tool("export_pdf", "Generate an official Thai Government (Saraban) or Corporate ISO A4 PDF document from Markdown.",
                    new Dictionary<string, object> { { "output_path", P("string", "Output .pdf path relative to workspace") }, { "template", P("string", "thai_gov_memo|thai_gov_external|thai_gov_announcement|thai_gov_report|corporate_report|corporate_memo|corporate_letter|corporate_invoice") }, { "title", P("string", "Document title / เรื่อง") }, { "organization", P("string", "Government agency or company name") }, { "doc_number", P("string", "Document reference number / ที่") }, { "date", P("string", "Document date / วันที่") }, { "recipient", P("string", "Recipient / เรียน") }, { "sender", P("string", "Signer name") }, { "sender_title", P("string", "Signer title / position") }, { "thai_numerals", P("boolean", "Convert digits to Thai numerals (๐-๙)") }, { "markdown", P("string", "Document body in Markdown (supports tables, :::kpi, :::totals)") }, { "source_path", P("string", "Optional existing .md file path to read body from") } }, "output_path"));
                list.Add(Tool("export_docx", "Generate an official Thai Government (Saraban) or Corporate Word (.docx) document from Markdown.",
                    new Dictionary<string, object> { { "output_path", P("string", "Output .docx path relative to workspace") }, { "template", P("string", "thai_gov_memo|thai_gov_external|thai_gov_announcement|thai_gov_report|corporate_report|corporate_memo|corporate_letter|corporate_invoice") }, { "title", P("string", "Document title / เรื่อง") }, { "organization", P("string", "Government agency or company name") }, { "doc_number", P("string", "Document reference number / ที่") }, { "date", P("string", "Document date / วันที่") }, { "recipient", P("string", "Recipient / เรียน") }, { "sender", P("string", "Signer name") }, { "sender_title", P("string", "Signer title / position") }, { "thai_numerals", P("boolean", "Convert digits to Thai numerals (๐-๙)") }, { "markdown", P("string", "Document body in Markdown (supports tables, :::kpi, :::totals)") }, { "source_path", P("string", "Optional existing .md file path to read body from") } }, "output_path"));
                list.Add(Tool("computer_use", "Inspect Windows UI Automation tree, list windows, capture fast PNG screenshots, or perform SendInput mouse/keyboard actions.",
                    new Dictionary<string, object> { { "action", P("string", "screenshot|windows|observe|inspect|click|double_click|right_click|scroll|drag|type|key|invoke") }, { "x", P("integer", "Screen X coordinate") }, { "y", P("integer", "Screen Y coordinate") }, { "text", P("string", "Text, key combination, or window/control filter") }, { "delta", P("integer", "Scroll delta or drag end X") }, { "to_y", P("integer", "Drag end Y") } }, "action"));
            }
            return list;
        }

        /// <summary>AgentToolBox.normalizeToolName: map the names other agents use onto ours.</summary>
        public static string Normalize(string raw)
        {
            string l = (raw ?? "").Trim().ToLowerInvariant();
            switch (l)
            {
                case "read_file": case "view_file": case "read": case "cat": case "open_file_content": case "get_file_contents": return "file_read";
                case "write_file": case "write_to_file": case "create_file": case "write": case "save_file": case "overwrite_file": return "file_write";
                case "edit_file": case "str_replace": case "str_replace_editor": case "str_replace_based_edit_tool": case "edit": case "replace": case "modify_file": return "replace_in_file";
                case "bash": case "run_terminal_cmd": case "execute_command": case "run_command": case "terminal": case "exec": case "cmd": case "sh": case "zsh": case "run_shell": case "shell_command": case "powershell": return "shell";
                case "list_dir": case "list_directory": case "ls": case "list_files": case "dir": case "tree": return "list_directory_tree";
                case "grep": case "ripgrep": case "rg": case "search_files": case "search_in_files": case "code_search": case "grep_files": case "search_text": return "grep_search";
                case "codebase_search": case "semantic_search": case "search_codebase": case "codebase_retrieval": case "workspace_search": return "codebase_search";
                case "glob": case "find_by_name": case "find_files": case "search_by_name": case "glob_search": return "file_search";
                case "read_many_files": case "read_files": case "read_multiple_files": return "multi_file_read";
                case "multiedit": case "multi_edit": case "multi_replace_file_content": return "multi_replace_in_file";
                case "applypatch": case "patch": return "apply_patch";
                case "mkdir": case "make_directory": return "create_directory";
                case "move_file": case "mv": case "rename": return "rename_file";
                case "webfetch": case "fetch_url": case "fetch": case "read_url_content": return "web_fetch";
                case "websearch": case "search_web": case "google_search": case "internet_search": return "web_search";
                case "find_definition": case "goto_definition": case "search_symbol": return "find_symbol";
                case "list_cells": case "notebook_list_cells": case "cells_list": return "cell_list";
                case "read_cell": case "notebook_read_cell": case "get_cell": return "cell_read";
                case "create_cell": case "add_cell": case "insert_cell": case "notebook_create_cell": return "cell_create";
                case "update_cell": case "edit_cell": case "modify_cell": case "notebook_update_cell": return "cell_update";
                case "delete_cell": case "remove_cell": case "notebook_delete_cell": return "cell_delete";
                case "run_cell": case "execute_cell": case "notebook_run_cell": return "cell_run";
                default: return (raw ?? "").Trim();
            }
        }

        /// <summary>Tools that change workspace files (blocked in plan mode, checkpointed, "Edited" rows, pre_finish trigger).</summary>
        static readonly HashSet<string> Mutating = new HashSet<string> { "file_write", "replace_in_file", "multi_replace_in_file", "patch_file", "apply_patch", "rename_file", "create_directory" };
        static bool IsEdit(string n) { return Mutating.Contains(n); }
        /// <summary>Tools whose row is a file edit (diff card, +/- stats, "Edited" verb).</summary>
        public static bool IsFileEdit(string n) { return n == "file_write" || n == "replace_in_file" || n == "multi_replace_in_file" || n == "patch_file" || n == "apply_patch"; }

        // ── run ────────────────────────────────────────────────────────────────
        class Call { public string Id, Name; public Dictionary<string, object> Args; }
        class Turn { public string Text = "", Thinking = ""; public List<Call> Calls = new List<Call>(); public object Assistant; public bool Xml; public int InTok = -1, OutTok = -1; public AgentStopReason Stop; }

        // ── workspace-agent activity (AgentService.isLoading + AgentToolBox pre/post tool hooks) ──
        // Raised for the main workspace agent only, never for sandboxed Consensus / PNS runs. Team Collaboration uses them to
        // show the agent as the "MicroCode AI" teammate and to carry its file edits to the room. Handlers run on worker threads.
        public static event Action<bool> RunStateChanged;
        public static event Action<ToolStep, Dictionary<string, object>> ToolStarting;
        public static event Action<ToolStep, Dictionary<string, object>> ToolFinished;
        static int _activeRuns;
        public static bool IsWorkspaceRunActive { get { return Thread.VolatileRead(ref _activeRuns) > 0; } }

        static void Raise(Action<ToolStep, Dictionary<string, object>> ev, ToolStep step, Dictionary<string, object> args)
        {
            if (ev == null || InIsolation) return;
            try { ev(step, args); }
            catch (Exception ex) { System.Diagnostics.Debug.WriteLine("agent tool observer: " + ex); }
        }

        static void RaiseRun(bool active)
        {
            var ev = RunStateChanged;
            if (ev == null) return;
            try { ev(active); }
            catch (Exception ex) { System.Diagnostics.Debug.WriteLine("agent run observer: " + ex); }
        }

        /// <summary>Runs one agent turn (with the tool loop when tools are enabled) and returns the final reply.</summary>
        public static async Task<AgentResult> Run(List<ChatMessage> history, string system, bool tools, bool readOnly, string sessionId, AgentCallbacks cb, CancellationToken ct)
        {
            if (InIsolation) return await RunCore(history, system, tools, readOnly, sessionId, cb, ct);
            Interlocked.Increment(ref _activeRuns);
            RaiseRun(true);
            try { return await RunCore(history, system, tools, readOnly, sessionId, cb, ct); }
            finally { if (Interlocked.Decrement(ref _activeRuns) == 0) RaiseRun(false); }
        }

        static string ApprovalMode() { return Defaults.Bool("agentAutoApproveTools", false) ? "yolo" : Defaults.Str("toolApprovalMode", "smart"); }

        /// <summary>Iteration cap: the user's setting (min 24), unlimited in Full Auto (stall breakers still apply), else 128.</summary>
        public static int IterationCap(int configured, bool fullAuto)
        {
            if (configured > 0) return Math.Max(24, configured);
            return fullAuto ? int.MaxValue : 128;
        }

        /// <summary>Tools a read-only run (plan mode, Explorer / Reviewer) may see: PlanModePolicy read tools, multi-action tools
        /// (their write actions are refused at call time), shell (read-only commands only) and read-style MCP tools.</summary>
        public static bool VisibleWhileLocked(string name)
        {
            return PlanModePolicy.ReadOnlyTools.Contains(name) || PlanModePolicy.ReadOnlyActions.ContainsKey(name) || name == "shell"
                || (name.StartsWith("mcp__") && PlanModePolicy.IsReadStyleMcpToolName(PlanModePolicy.McpLeaf(name)));
        }

        static string SafeResolve(string p) { try { return Resolve(p); } catch (Exception) { return null; } }

        /// <summary>resolveFailoverCandidate (BYOK-only): the next configured BYOK provider not tried in this turn.
        /// Strictly isolated: NEVER fails over out of Enterprise, Dotmini Cloud, or Web Subscription into personal BYOK keys.</summary>
        public static AIEndpoint FailoverCandidate(AIEndpoint cur, HashSet<string> tried)
        {
            if (cur == null || cur.IsEnterprise || cur.IsCloud || cur.IsSubscription) return null;
            if (!Defaults.Bool("autoFailoverEnabled", false)) return null;
            foreach (var id in new[] { "gemini", "anthropic", "openai", "glm", "deepseek" })
            {
                string key = AIConfig.KeyFor(id);
                if (string.IsNullOrEmpty(key)) continue;
                string format = id == "anthropic" ? "anthropic" : "openai";
                if (format != cur.Format) continue;
                string model = AIConfig.ModelFor(id);
                if (string.IsNullOrEmpty(model) || tried.Contains(id + "/" + model) || (id == cur.Provider && model == cur.Model)) continue;
                string baseUrl = AIConfig.BaseUrlFor(id).TrimEnd('/');
                if (id == "gemini" && baseUrl.EndsWith("generativelanguage.googleapis.com/v1beta", StringComparison.OrdinalIgnoreCase)) baseUrl += "/openai";
                return new AIEndpoint { Provider = id, Format = format, BaseUrl = baseUrl, Model = model, Key = key };
            }
            return null;
        }

        static readonly Regex VerifyCommand = new Regex(@"\b(build|test|tests|pytest|jest|vitest|mocha|tsc|lint|eslint|ruff|mypy|make|msbuild|csc|gradle|gradlew|mvn|check|vet|clippy)\b", RegexOptions.IgnoreCase);

        /// <summary>AgentExecutionEvidence.shellMutates (Windows subset): file / git state changes and output redirection.</summary>
        public static bool IsShellMutation(string cmd)
        {
            string c = Regex.Replace(cmd ?? "", @"\d?>\s*&\d|\d?>\s*nul\b", "", RegexOptions.IgnoreCase);
            return Regex.IsMatch(c, @"(^|[\s&|;(])(del|erase|rd|rmdir|move|ren|rename|copy|xcopy|robocopy|mkdir|md|rm|mv|cp|touch|git\s+(commit|push|checkout|reset|stash|apply|merge|rebase))\b|>", RegexOptions.IgnoreCase);
        }

        /// <summary>AgentExecutionEvidence.verifies (Windows subset): a build / test / lint command or a diagnostics read.</summary>
        static bool Verifies(string name, Dictionary<string, object> args)
        {
            if (name == "shell") { string c = Arg(args, "command"); return VerifyCommand.IsMatch(c) && !IsShellMutation(c); }
            return name == "get_diagnostics" || name == "lsp_diagnostics" || name == "cell_run" || name == "playground_run";
        }

        static bool Mutates(string name, Dictionary<string, object> args)
        {
            if (name == "shell") return IsShellMutation(Arg(args, "command"));
            return IsEdit(name) || name == "cell_create" || name == "cell_update" || name == "cell_delete";
        }

        static async Task<AgentResult> RunCore(List<ChatMessage> history, string system, bool tools, bool readOnly, string sessionId, AgentCallbacks cb, CancellationToken ct)
        {
            // external MCP servers (main agent only: sandboxed Consensus / PNS runs keep to workspace tools)
            bool mcp = tools && !InIsolation;
            if (mcp) McpManager.EnsureSynced(AppState.Shared != null ? AppState.Shared.WorkspaceFolder : null);
            var ep = await AIEndpoint.Resolve(false);
            string forcedModel = IsolatedModelOverride.Value;
            if (!string.IsNullOrEmpty(forcedModel)) ep.Model = forcedModel;
            var res = new AgentResult { Model = ep.Model };
            bool anthropic = ep.Format == "anthropic";
            bool xml = XmlBridge.Contains(ep.BaseUrl + "::" + ep.Model);
            // FollowUpIntent: a short nudge ("run", "ไหน", "ต่อ") acts on the earlier request
            var lastUser = history.LastOrDefault(m => m.Role == "user");
            string content = lastUser != null ? (lastUser.Content ?? "") : "";
            var followUp = FollowUpIntent.KindOf(content);
            string earlier = null;
            if (followUp != FollowUpKind.NewRequest)
            {
                var prev = history.LastOrDefault(m => m.Role == "user" && m != lastUser && !FollowUpIntent.IsContinuationRequest(m.Content));
                earlier = prev != null ? prev.Content : null;
            }
            string objective = FollowUpIntent.Objective(followUp, content, earlier);
            var msgs = BuildMessages(history, anthropic, ep, FollowUpIntent.TurnNote(followUp, earlier));
            var ext = Extension.Value;
            int mcpVersion = -1;
            Func<List<Dictionary<string, object>>> buildSchemas = () =>
            {
                var list = ToolSchemas(readOnly);
                if (ext != null) list.AddRange(ext.Schemas);
                if (mcp)
                {
                    // the tools array stays stable between iterations and is rebuilt only when MCP manifests or mounts change
                    mcpVersion = McpManager.Version;
                    list.Add(McpManager.OrchestratorSchema());
                    list.AddRange(McpManager.SchemasFor(McpManager.EagerToolNames(objective, 12)));
                }
                // Inline Edit (RunScoped) only sees the tools its scope allows
                var scoped = Scope.Value;
                if (scoped != null) list = list.Where(sch => scoped.Item1((string)sch["name"])).ToList();
                // read-only runs only see what PlanModePolicy lets through (every call is gated again before it runs)
                return readOnly ? list.Where(s => VisibleWhileLocked((string)s["name"])).ToList() : list;
            };
            var schemas = tools ? buildSchemas() : null;
            int maxIter = IterationCap((int)Defaults.Num("agentMaxIterations", 0), ApprovalMode() == "yolo");
            if (Scope.Value != null && Scope.Value.Item2 > 0) maxIter = Scope.Value.Item2;
            bool refreshed = false, preFinishChecked = false, uiSlopChecked = false, claimChecked = false, continuing = false;
            int recoveries = 0, overflowRecoveries = 0, continuations = 0;
            var tried = new HashSet<string> { ep.Provider + "/" + ep.Model };
            var stall = new AgentStallGuard();
            for (int iter = 0; iter < maxIter; iter++)
            {
                ct.ThrowIfCancellationRequested();
                if (mcp && schemas != null && McpManager.Version != mcpVersion) schemas = buildSchemas();
                // proactive compaction against the model-aware budget, before sending (tool-call / result pairs stay intact)
                if (iter > 0)
                {
                    int budget = ContextBudget.HistoryBudget(ep.Provider, ep.Model, ContextBudget.EstimateTokens(system), schemas == null ? 0 : ContextBudget.EstimateTokens(Js.Serialize(schemas)));
                    msgs = HistoryCompactor.Compact(msgs, budget, objective);
                }
                Say(cb.OnActivity, iter == 0 ? "Thinking…" : "Working…");
                Turn turn = null;
                AIException fail = null;
                try { turn = await StreamTurn(ep, system, msgs, schemas, xml, sessionId, cb, ct); }
                catch (AIException ex) { fail = ex; }
                catch (HttpRequestException ex)
                {
                    ct.ThrowIfCancellationRequested();
                    // a refused / unresolvable host is not a dropped connection: it gets the generic retries only (Mac: "Could not connect")
                    var we = ex.InnerException as System.Net.WebException;
                    bool noRoute = we != null && (we.Status == System.Net.WebExceptionStatus.ConnectFailure || we.Status == System.Net.WebExceptionStatus.NameResolutionFailure);
                    fail = new AIException(0, (noRoute ? "Could not connect to the AI provider (" : "Network connection error while contacting the AI provider (") + (ex.InnerException ?? ex).Message + ").", "ai");
                }
                catch (IOException ex) { ct.ThrowIfCancellationRequested(); fail = new AIException(0, "Network connection lost while streaming (" + ex.Message + ").", "ai"); }
                catch (OperationCanceledException) { ct.ThrowIfCancellationRequested(); fail = new AIException(0, "The request timed out.", "ai"); }
                if (fail != null)
                {
                    // expired Dotmini Cloud / Web Subscription (Copilot, Codex, Claude) / Enterprise session: refresh token once and retry
                    if ((fail.Status == 401 || fail.Status == 403) && (ep.IsCloud || ep.IsSubscription || ep.IsEnterprise) && !refreshed)
                    {
                        refreshed = true;
                        ep = await AIEndpoint.Resolve(true);
                        if (!string.IsNullOrEmpty(forcedModel)) ep.Model = forcedModel;
                        iter--;
                        continue;
                    }
                    // model without function calling (common on Local LLM / Ollama / LM Studio): retry over the XML tool bridge
                    bool isLocal = string.Equals(ep.Provider, "local", StringComparison.OrdinalIgnoreCase);
                    bool toolsRejected = schemas != null && !xml && (
                        (fail.Status == 400 && Regex.IsMatch(fail.Detail ?? fail.Message, "tool|function", RegexOptions.IgnoreCase)) ||
                        (isLocal && (fail.Status == 400 || fail.Status == 422 || fail.Status == 500) && Regex.IsMatch(fail.Detail ?? fail.Message, "tool|function|template|jinja|grammar|unsupported|schema", RegexOptions.IgnoreCase)));
                    if (toolsRejected) { xml = true; XmlBridge.Add(ep.BaseUrl + "::" + ep.Model); iter--; continue; }
                    string why = fail.Message + " " + (fail.Detail ?? "");
                    int st = fail.Status;
                    if (ProviderErrors.IsContextLimit(why))
                    {
                        // recover by compacting the in-flight history (what is actually sent)
                        if (overflowRecoveries < 2)
                        {
                            overflowRecoveries++;
                            int before = HistoryCompactor.EstimateTokens(msgs);
                            msgs = HistoryCompactor.Compact(msgs, overflowRecoveries == 1 ? 24000 : 12000, objective);
                            Say(cb.OnActivity, "Context compacted (~" + Math.Max(0, before - HistoryCompactor.EstimateTokens(msgs)) + " tokens freed) — resuming…");
                            continue;
                        }
                        if (res.Steps.Count == 0 && res.Text.Trim().Length == 0) throw fail;
                        res.Text += (res.Text.Length > 0 ? "\n\n" : "") + "⚠️ **Conversation Context Limit Reached**\nThe current session has reached the model's maximum context capacity (" + (iter + 1) + " turns executed). Start a new conversation or use /compact to continue.";
                        return res;
                    }
                    bool rate = ProviderErrors.IsRateLimit(st, why), quota = ProviderErrors.IsQuotaOrOverload(st, why), transient = ProviderErrors.IsTransient(st, why);
                    // zero-drop auto-failover (BYOK-only; never silently bypass HTTP 402 billing or break Cloud/Sub/Enterprise isolation)
                    if (st != 402 && (rate || quota || (transient && recoveries >= 1)))
                    {
                        var backup = FailoverCandidate(ep, tried);
                        if (backup != null)
                        {
                            Say(cb.OnActivity, "Auto-Failover: " + ep.ProviderLabel + " (" + ep.Model + ") → " + backup.ProviderLabel + " (" + backup.Model + ")…");
                            tried.Add(backup.Provider + "/" + backup.Model);
                            ep = backup; res.Model = ep.Model;
                            xml = XmlBridge.Contains(ep.BaseUrl + "::" + ep.Model);
                            if (rate) msgs = HistoryCompactor.Compact(msgs, 36000, objective);
                            iter--;
                            await Task.Delay(350, ct);
                            continue;
                        }
                    }
                    // retry with backoff (Retry-After when the provider sent one); a malformed request is never retried
                    bool genericRetry = !ProviderErrors.IsPermanentRequest(st, why) && recoveries < 2;
                    if ((transient || rate || genericRetry) && recoveries < ProviderErrors.MaxRetries(rate))
                    {
                        recoveries++;
                        object ra = fail.Data["RetryAfterMs"];
                        int delayMs = ra is int ? (int)ra : ProviderErrors.BackoffSeconds(rate, recoveries) * 1000;
                        Say(cb.OnActivity, rate ? "Rate limit reached. Backing off… resuming in " + (delayMs / 1000) + "s (attempt " + recoveries + "/" + ProviderErrors.MaxRetries(rate) + ")"
                                                : "Connection interrupted. Retrying in " + (delayMs / 1000) + "s (attempt " + recoveries + "/" + ProviderErrors.MaxRetries(rate) + ")…");
                        await Task.Delay(delayMs, ct);
                        if (rate) msgs = HistoryCompactor.Compact(msgs, 32000, objective);
                        continue;
                    }
                    // nothing done yet: the caller shows the error with its Settings fix; otherwise keep the work and say why it stopped
                    if (res.Steps.Count == 0 && res.Text.Trim().Length == 0) throw fail;
                    res.Text += (res.Text.Length > 0 ? "\n\n" : "") + "⚠️ Execution error: " + fail.Message;
                    return res;
                }
                // usage: what the API reported, or a chars/4 estimate when it reported nothing
                res.Requests++;
                if (turn.InTok >= 0 || turn.OutTok >= 0) { res.InputTokens += Math.Max(0, turn.InTok); res.OutputTokens += Math.Max(0, turn.OutTok); }
                else
                {
                    res.Estimated = true;
                    try { res.InputTokens += (system.Length + Js.Serialize(msgs).Length) / 4; } catch (InvalidOperationException) { } catch (ArgumentException) { }
                    res.OutputTokens += (turn.Text.Length + turn.Thinking.Length + turn.Calls.Sum(c => Js.Serialize(c.Args).Length)) / 4;
                }
                if (turn.Thinking.Length > 0) res.Thinking += (res.Thinking.Length > 0 ? "\n\n" : "") + turn.Thinking;
                string visibleTurn = turn.Xml ? TextBridge.StripCalls(turn.Text) : turn.Text;
                if (visibleTurn.Trim().Length > 0)
                {
                    if (res.Text.Length > 0 && !continuing) { res.Text += "\n\n"; Say(cb.OnText, "\n\n"); }
                    res.Text += visibleTurn;
                }
                continuing = false;
                if (turn.Calls.Count == 0 || schemas == null)
                {
                    // cut off by the output token limit (not a decision to stop): continue the same answer, at most twice
                    if (turn.Calls.Count == 0 && turn.Stop == AgentStopReason.MaxTokens && continuations < 2 && visibleTurn.Trim().Length > 0)
                    {
                        continuations++;
                        continuing = true;
                        Say(cb.OnActivity, "Response truncated by token limit — continuing…");
                        msgs.Add(new Dictionary<string, object> { { "role", "assistant" }, { "content", visibleTurn } });
                        msgs.Add(new Dictionary<string, object> { { "role", "user" }, { "content", ContinuationPrompt } });
                        continue;
                    }
                    // pre_finish hooks (Claude Code "Stop"): once per turn after files changed; a blocking failure sends the agent back to fix it
                    var lastEdit = res.Steps.LastOrDefault(s => s.Ok && IsEdit(s.Name) && !string.IsNullOrEmpty(s.Path));
                    if (schemas != null && !readOnly && !preFinishChecked && lastEdit != null)
                    {
                        preFinishChecked = true;
                        Say(cb.OnActivity, "Running pre_finish hooks…");
                        var fin = await Task.Run(() => RunHooks(AgentHook.PreFinish, null, lastEdit.Path), ct);
                        if (!fin.Allowed)
                        {
                            Say(cb.OnActivity, "Fixing pre_finish hook failure…");
                            msgs.Add(new Dictionary<string, object> { { "role", "assistant" }, { "content", turn.Text.Length > 0 ? turn.Text : "(done)" } });
                            msgs.Add(new Dictionary<string, object> { { "role", "user" }, { "content", fin.Feedback + "\n\nPlease fix the issue reported by the `pre_finish` hook before concluding your turn." } });
                            continue;
                        }
                    }
                    // Automatic Zero-AI-Slop UX/UI/HI pre-finish gate (check.ui_slop, macOS v2.5.50 parity)
                    if (schemas != null && !readOnly && !uiSlopChecked)
                    {
                        var uiPaths = res.Steps.Where(s => s.Ok && IsEdit(s.Name) && !string.IsNullOrEmpty(s.Path) && UIQualityGate.IsUIFile(s.Path)).Select(s => s.Path).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
                        if (uiPaths.Count > 0)
                        {
                            uiSlopChecked = true;
                            Say(cb.OnActivity, "Auditing UI quality (Zero-AI-Slop HI gate)…");
                            var uiReport = await Task.Run(() => UIQualityGate.AuditWorkspacePaths(Resolve("."), uiPaths, objective), ct);
                            if (!uiReport.Passed)
                            {
                                Say(cb.OnActivity, "Fixing Zero-AI-Slop HI gate findings…");
                                msgs.Add(new Dictionary<string, object> { { "role", "assistant" }, { "content", turn.Text.Length > 0 ? turn.Text : "(done)" } });
                                msgs.Add(new Dictionary<string, object> { { "role", "user" }, { "content", uiReport.RemediationPrompt() } });
                                continue;
                            }
                        }
                    }
                    // P1: the model decided to stop. Check once that the answer does not report results this turn has no evidence for.
                    if (schemas != null && !readOnly && !claimChecked && turn.Stop != AgentStopReason.Refusal)
                    {
                        string visible = ClaimCheck.Visible(turn.Text);
                        string checkPrompt = null;
                        if (visible.Length == 0 && res.Steps.Count > 0 && ClaimCheck.Visible(res.Text).Length == 0) checkPrompt = ClaimCheck.EmptyAnswerPrompt;
                        else
                        {
                            var evidence = res.Steps.Select(st => new ClaimEvidence
                            {
                                Executed = st.Name == "shell" || st.Name == "playground_run" || st.Name == "device_runtime" || st.Name == "cell_run",
                                Mutated = (IsEdit(st.Name) && !(st.Path ?? "").Replace('/', '\\').EndsWith("\\.microcode\\task.md", StringComparison.OrdinalIgnoreCase)) || st.Name == "export_pdf" || st.Name == "export_docx" || st.Name == "cell_create" || st.Name == "cell_update" || st.Name == "cell_delete",
                                ExportedPdf = st.Name == "export_pdf",
                                ExportedDocx = st.Name == "export_docx",
                                Ok = st.Ok
                            }).ToList();
                            string reason = ClaimCheck.Mismatch(visible, evidence);
                            if (reason != null) checkPrompt = ClaimCheck.Prompt(reason);
                        }
                        if (checkPrompt != null)
                        {
                            claimChecked = true;
                            Say(cb.OnActivity, "Checking the answer against this turn's results…");
                            msgs.Add(new Dictionary<string, object> { { "role", "assistant" }, { "content", turn.Text.Length > 0 ? turn.Text : "(no visible answer)" } });
                            msgs.Add(new Dictionary<string, object> { { "role", "user" }, { "content", checkPrompt } });
                            continue;
                        }
                    }
                    res.Text = ClaimCheck.StripEmptyThought(res.Text);
                    return res;
                }

                msgs.Add(turn.Xml ? new Dictionary<string, object> { { "role", "assistant" }, { "content", turn.Text } } : turn.Assistant);
                var outcomes = await RunToolBatch(turn.Calls, readOnly, ext, sessionId, res, cb, ct);
                if (outcomes.Any(o => o.Ok)) recoveries = 0; // a real checkpoint: a later failure is a fresh attempt

                var verdict = stall.Record(outcomes);
                var directive = new List<string>();
                if (verdict.Warning != null) directive.Add(verdict.Warning);
                if (verdict.Stop != null)
                {
                    res.Text += (res.Text.Length > 0 ? "\n\n" : "") + "⚠️ " + verdict.Stop;
                    return res;
                }
                // P1: only facts about this run (stall, budget) — no per-batch steering
                if (maxIter != int.MaxValue && iter + 1 >= Math.Max(24, maxIter - 3)) directive.Add("Note: " + (iter + 1) + " of the " + maxIter + "-step budget used; wrap up soon.");
                msgs.AddRange(ToolResultMessages(turn, outcomes, string.Join("\n", directive), anthropic));
            }
            res.Text += (res.Text.Length > 0 ? "\n\n" : "") + "Reached the maximum tool iteration safety limit (" + maxIter + " steps). Ask me to continue to keep going.";
            return res;
        }

        public const string ContinuationPrompt = "Your previous reply was cut off by the output token limit. Continue exactly where it stopped, without repeating anything already written. If you were about to call a tool, call it now with complete arguments (split large file content across several calls).";

        static string ForModel(string result) { return result.Length > 60000 ? result.Substring(0, 60000) + "\n[truncated]" : result; }

        /// <summary>Tool results in the provider's dialect; a harness note (stall warning, budget) rides on the same turn.</summary>
        static List<object> ToolResultMessages(Turn turn, List<ToolOutcome> outcomes, string note, bool anthropic)
        {
            var list = new List<object>();
            if (turn.Xml) { list.Add(new Dictionary<string, object> { { "role", "user" }, { "content", TextBridge.ToolResults(outcomes, note, 24000) } }); return list; }
            if (anthropic)
            {
                var blocks = new List<object>();
                for (int i = 0; i < outcomes.Count; i++)
                    blocks.Add(new Dictionary<string, object> { { "type", "tool_result" }, { "tool_use_id", turn.Calls[i].Id }, { "content", ForModel(outcomes[i].Output) }, { "is_error", !outcomes[i].Ok } });
                if (note.Length > 0) blocks.Add(new Dictionary<string, object> { { "type", "text" }, { "text", note } });
                list.Add(new Dictionary<string, object> { { "role", "user" }, { "content", blocks } });
                return list;
            }
            for (int i = 0; i < outcomes.Count; i++)
                list.Add(new Dictionary<string, object> { { "role", "tool" }, { "tool_call_id", turn.Calls[i].Id }, { "content", ForModel(outcomes[i].Output) + (i == outcomes.Count - 1 && note.Length > 0 ? "\n\n" + note : "") } });
            return list;
        }

        /// <summary>One batch of tool calls (AgentToolBox pipeline): plan-mode gate → invalid-JSON check → destructive-command
        /// guard → approval (asked one at a time, in call order, so Always Allow covers the rest of the batch) → hooks + run.
        /// Non-conflicting calls run concurrently (ToolCallConcurrency waves, at most 6 at a time); results keep call order.</summary>
        static async Task<List<ToolOutcome>> RunToolBatch(List<Call> calls, bool readOnly, ToolExtension ext, string sessionId, AgentResult res, AgentCallbacks cb, CancellationToken ct)
        {
            int n = calls.Count;
            var steps = new ToolStep[n];
            var results = new string[n];
            var names = new string[n];
            var args = new Dictionary<string, object>[n];
            var accesses = new List<ToolAccess>();
            for (int i = 0; i < n; i++)
            {
                names[i] = Normalize(calls[i].Name);
                bool invalid = calls[i].Args.Count == 1 && calls[i].Args.ContainsKey("_raw");
                args[i] = invalid ? calls[i].Args : ToolParams.Normalize(calls[i].Args);
                accesses.Add(invalid ? new ToolAccess { Paths = new List<string>() } : ToolConcurrency.AccessFor(names[i], args[i], SafeResolve));
            }
            foreach (var wave in ToolConcurrency.Waves(accesses))
            {
                ct.ThrowIfCancellationRequested();
                var runnable = new List<int>();
                foreach (int i in wave)
                {
                    string name = names[i];
                    var a = args[i];
                    string extTarget = ext != null && ext.Target != null ? ext.Target(name, a) : null;
                    var step = new ToolStep { Name = name, Target = extTarget ?? Target(name, a), Path = Arg(a, "path"), At = res.Text.Length };
                    steps[i] = step;
                    string destructive = name == "shell" ? ShellPolicy.DestructiveReason(Arg(a, "command")) : null;
                    if (a.Count == 1 && a.ContainsKey("_raw")) { results[i] = "Error: " + ToolArgumentDiagnosis.InvalidArgumentsMessage(name, Arg(a, "_raw")); step.Ok = false; step.Approval = "blocked"; }
                    else if (Scope.Value != null && !Scope.Value.Item1(name)) { results[i] = "Error: " + name + " is not available here; only read-only workspace tools can be used."; step.Ok = false; step.Approval = "blocked"; }
                    else if (readOnly && !PlanModePolicy.IsAllowedWhileLocked(name, a)) { results[i] = "Error: " + PlanModePolicy.LockedMessage(name); step.Ok = false; step.Approval = "blocked"; }
                    else if (destructive != null) { results[i] = "Error: " + destructive; step.Ok = false; step.Approval = "blocked"; }
                    else if (!await Approve(step, a, cb, ct)) { results[i] = "User denied this tool call."; step.Ok = false; }
                    else
                    {
                        runnable.Add(i);
                        if (cb.OnStepStart != null) cb.OnStepStart(step);
                        Raise(ToolStarting, step, a);
                    }
                }
                if (runnable.Count > 0) Say(cb.OnActivity, runnable.Count == 1 ? Headline(steps[runnable[0]]) + "…" : "Running " + runnable.Count + " tools in parallel…");
                for (int start = 0; start < runnable.Count; start += 6)
                {
                    var slice = runnable.Skip(start).Take(6).ToList();
                    var tasks = slice.Select(i => RunOne(names[i], args[i], steps[i], ext, sessionId, ct)).ToList();
                    try { await Task.WhenAll(tasks); }
                    catch (OperationCanceledException) { throw; }
                    catch (Exception ex) { Debug.WriteLine("agent tool wave: " + ex.Message); /* each task reports its own error below */ }
                    ct.ThrowIfCancellationRequested();
                    for (int k = 0; k < slice.Count; k++)
                    {
                        var t = tasks[k];
                        results[slice[k]] = t.Status == TaskStatus.RanToCompletion ? t.Result : "Error: " + (t.Exception != null ? t.Exception.GetBaseException().Message : "the tool was cancelled");
                    }
                }
                foreach (int i in wave)
                {
                    var step = steps[i];
                    string result = results[i] ?? "";
                    if (result.StartsWith("Error:")) step.Ok = false;
                    step.Result = result.Length > 6000 ? result.Substring(0, 6000) + "\n…" : result;
                    res.Steps.Add(step);
                    Raise(ToolFinished, step, args[i]);
                    if (cb.OnStep != null) cb.OnStep(step);
                    if (step.Children != null)
                        foreach (var child in step.Children) { child.At = step.At; res.Steps.Add(child); if (cb.OnStep != null) cb.OnStep(child); }
                }
            }
            var outcomes = new List<ToolOutcome>();
            for (int i = 0; i < n; i++)
                outcomes.Add(new ToolOutcome
                {
                    Name = names[i], Output = results[i] ?? "", Ok = steps[i].Ok,
                    Signature = AgentStallGuard.Signature(names[i], args[i]),
                    Mutates = Mutates(names[i], args[i]), Verifies = Verifies(names[i], args[i]),
                    ReadOnly = !accesses[i].Exclusive && !accesses[i].Write
                });
            return outcomes;
        }

        /// <summary>pre_tool hooks (PreToolUse) may veto the call; post_tool hooks (PostToolUse: formatter, typecheck) report back.</summary>
        static Task<string> RunOne(string name, Dictionary<string, object> args, ToolStep step, ToolExtension ext, string sessionId, CancellationToken ct)
        {
            return Task.Run(() =>
            {
                try
                {
                    string hookFile = HookFile(name, args);
                    var pre = RunHooks(AgentHook.PreTool, name, hookFile);
                    if (!pre.Allowed) { step.Ok = false; step.Approval = "blocked"; return pre.Feedback; }
                    // reversible secret vault: file edits get the real values back; `shell` never does (a restored command
                    // line could send the secret out), and every tool output reaches the model tokenized
                    var callArgs = Mutates(name, args) && name != "shell" ? AgentPrivacyGuard.DetokenizeParams(args) : args;
                    string own = ext != null && ext.Execute != null ? ext.Execute(name, callArgs, step, ct) : null;
                    string output = own ?? Execute(name, callArgs, step, sessionId, ct);
                    if (!output.StartsWith("Error:"))
                    {
                        var post = RunHooks(AgentHook.PostTool, name, hookFile ?? step.Path);
                        if (post.Feedback.Length > 0) output += "\n\n" + post.Feedback;
                    }
                    return AgentPrivacyGuard.TokenizeAndVault(output);
                }
                catch (OperationCanceledException) { throw; }
                catch (Exception ex) { return "Error: " + ex.Message; }
            }, ct);
        }

        static void Say(Action<string> a, string s) { if (a != null) a(s); }

        // ── lifecycle hooks (MultiPlatformRulesEngine.executeHooks) ─────────────
        /// <summary>Hooks are declared by the real workspace; in an isolated run (Consensus sandbox, PNS worktree) they run in the copy.</summary>
        static HookOutcome RunHooks(string stage, string tool, string file)
        {
            var iso = Isolated.Value;
            string ws = iso != null ? (iso.Workspace ?? iso.Root) : (AppState.Shared != null ? AppState.Shared.WorkspaceFolder : null);
            if (string.IsNullOrEmpty(ws)) return new HookOutcome();
            try { return RulesEngine.RunHooks(stage, tool, file, ws, iso != null ? iso.Root : ws); }
            catch (IOException ex) { return new HookOutcome { Feedback = "ℹ️ [Hook " + AgentHook.StageBadge(stage) + "] could not run: " + ex.Message }; }
        }

        /// <summary>The file a tool call targets (absolute), for hook matchers and MICROCODE_FILE.</summary>
        static string HookFile(string name, Dictionary<string, object> a)
        {
            string p = Arg(a, "path");
            if (name == "rename_file") p = Arg(a, "new_path");
            if (name == "apply_patch") { var files = PatchTargets(Arg(a, "patch")); p = files.Count > 0 ? files[0] : ""; }
            if (p.Length == 0 || name == "list_directory_tree" || name == "git_status") return null;
            try { return Resolve(p); } catch (Exception) { return null; }
        }

        // ── approval (ToolApprovalManager) ─────────────────────────────────────
        static readonly HashSet<string> AlwaysAllowed = new HashSet<string> { "file_read", "list_directory_tree", "get_diagnostics" };
        static readonly HashSet<string> AllowedShellPrefixes = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        public static void AlwaysAllow(string identity) { lock (AlwaysAllowed) AlwaysAllowed.Add(identity); }
        /// <summary>Always Allow from the approval card: per tool identity, so `skill_engine` read stays separate from run_script.</summary>
        public static void AlwaysAllow(ToolStep step)
        {
            if (step == null) return;
            if (step.Name == "shell" && !string.IsNullOrWhiteSpace(step.Target))
            {
                string pfx = ShellPolicy.CommandPrefix(step.Target);
                if (!string.IsNullOrEmpty(pfx)) { AllowShellPrefix(pfx); return; }
            }
            AlwaysAllow(string.IsNullOrEmpty(step.ApprovalKey) ? step.Name : step.ApprovalKey);
        }
        public static void AllowShellPrefix(string prefix)
        {
            string p = (prefix ?? "").Trim().ToLowerInvariant();
            if (p.Length == 0) return;
            lock (AllowedShellPrefixes) AllowedShellPrefixes.Add(p);
        }
        public static bool IsShellPrefixAllowed(string command)
        {
            if (string.IsNullOrWhiteSpace(command) || ShellPolicy.IsCritical(command)) return false;
            string pfx = ShellPolicy.CommandPrefix(command);
            if (string.IsNullOrEmpty(pfx)) return false;
            lock (AllowedShellPrefixes)
            {
                if (AllowedShellPrefixes.Contains(pfx)) return true;
                int sp = pfx.IndexOf(' ');
                return sp > 0 && AllowedShellPrefixes.Contains(pfx.Substring(0, sp));
            }
        }
        public static bool IsAlwaysAllowed(string identity) { lock (AlwaysAllowed) return AlwaysAllowed.Contains(identity); }

        /// <summary>ToolApprovalManager.classifyRisk: critical (destructive shell), dangerous, moderate, safe.</summary>
        public static string Risk(ToolStep s)
        {
            switch (s.ApprovalKey ?? s.Name)
            {
                case "skill_engine.run_script": case "skill_engine.crystallize":
                case "mcp_orchestrator.connect": case "mcp_orchestrator.configure": case "mcp_orchestrator.synthesize": case "mcp_orchestrator.create":
                case "computer_use": case "execute_code": case "agent_desktop":
                    return "dangerous";
            }
            switch (s.Name)
            {
                case "shell":
                    if (ShellPolicy.IsCritical(s.Target)) return "critical";
                    return ShellPolicy.IsReadOnlyCommand(s.Target) ? "safe" : "dangerous";
                case "file_write": case "replace_in_file": case "multi_replace_in_file": case "patch_file": case "apply_patch":
                case "rename_file": case "create_directory": case "web_fetch": case "invoke_subagent": case "define_subagent": case "api_studio": case "database_studio": case "editor_control": return "moderate";
                case "mcp_orchestrator": return Regex.IsMatch(s.Target ?? "", "^(authenticate|restart)", RegexOptions.IgnoreCase) ? "dangerous" : "safe";
                case "swarm_orchestrator": return Regex.IsMatch(s.Target ?? "", "^(parallel_swarm|swarm|adversarial_review|red_team)", RegexOptions.IgnoreCase) ? "moderate" : "safe";
                default:
                    // external MCP tools: read-style names (PlanModePolicy) run in Smart mode, anything else asks
                    if ((s.Name ?? "").StartsWith("mcp__")) return PlanModePolicy.IsReadStyleMcpToolName(PlanModePolicy.McpLeaf(s.Name)) ? "safe" : "moderate";
                    if ((s.Name ?? "").StartsWith("cell_")) return s.Name == "cell_list" || s.Name == "cell_read" ? "safe" : "moderate";
                    return "safe";
            }
        }

        static async Task<bool> Approve(ToolStep step, Dictionary<string, object> args, AgentCallbacks cb, CancellationToken ct)
        {
            string mode = ApprovalMode();
            step.ApprovalKey = ApprovalIdentity.For(step.Name, args);
            if (mode == "yolo") { step.Approval = "auto"; return true; }
            string risk = Risk(step);
            if (mode != "safe" && (IsAlwaysAllowed(step.ApprovalKey) || (step.Name == "shell" && IsShellPrefixAllowed(step.Target)) || (mode == "smart" && risk == "safe"))) { step.Approval = "auto"; return true; }
            if (cb.Approve == null) { step.Approval = "rejected"; return false; }
            var decision = cb.Approve(step, args);
            var timeout = Task.Delay(TimeSpan.FromSeconds(60), ct);
            var done = await Task.WhenAny(decision, timeout);
            ct.ThrowIfCancellationRequested();
            bool ok = done == decision && decision.Result;
            step.Approval = done != decision ? "timeout" : ok ? "approved" : "rejected";
            return ok;
        }

        // ── messages ───────────────────────────────────────────────────────────
        static readonly HashSet<string> ImageExt = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { ".png", ".jpg", ".jpeg", ".gif", ".webp", ".bmp" };
        public static bool IsImage(string path) { return ImageExt.Contains(System.IO.Path.GetExtension(path ?? "")); }

        static string Mime(string path)
        {
            switch (System.IO.Path.GetExtension(path).ToLowerInvariant()) { case ".jpg": case ".jpeg": return "image/jpeg"; case ".gif": return "image/gif"; case ".webp": return "image/webp"; case ".bmp": return "image/bmp"; default: return "image/png"; }
        }

        /// <summary>User text plus attached files: text files are inlined (bounded), images become vision parts. The latest user
        /// turn carries the FollowUpIntent note; the last three assistant turns that ran commands keep a digest of the real output.</summary>
        static List<object> BuildMessages(List<ChatMessage> history, bool anthropic, AIEndpoint ep, string followUpNote)
        {
            var msgs = new List<object>();
            int lastUser = history.FindLastIndex(m => m.Role == "user");
            var withEvidence = new HashSet<int>();
            for (int i = history.Count - 1; i >= 0 && withEvidence.Count < 3; i--)
                if (history[i].Role == "assistant" && history[i].Steps != null && history[i].Steps.Any(st => st.Name == "shell" && !IsShellMutation(st.Target))) withEvidence.Add(i);
            for (int i = 0; i < history.Count; i++)
            {
                var m = history[i];
                if (m.Role != "user" && m.Role != "assistant") continue;
                if (m.Role == "assistant")
                {
                    string text = AgentBlocks.StripThoughts(m.Content ?? "").Trim();
                    if (text.Length == 0) text = m.Steps.Count > 0 ? "(used tools: " + string.Join(", ", m.Steps.Select(s => Headline(s))) + ")" : "(no reply)";
                    if (withEvidence.Contains(i))
                    {
                        var runs = m.Steps.Where(st => st.Name == "shell" && !IsShellMutation(st.Target)).Select(st => new ToolOutcome { Name = st.Name, Ok = st.Ok, Output = st.Result ?? "" }).ToList();
                        string digest = FollowUpIntent.EvidenceDigest(runs, 3, 600);
                        if (digest != null) text += "\n\n" + digest;
                    }
                    msgs.Add(new Dictionary<string, object> { { "role", "assistant" }, { "content", text } });
                    continue;
                }
                var sb = new StringBuilder(m.Content ?? "");
                if (i == lastUser && !string.IsNullOrEmpty(followUpNote)) sb.Append("\n\n").Append(followUpNote);
                var images = new List<string>();
                if (m.Attachments != null)
                    foreach (var f in m.Attachments)
                    {
                        try
                        {
                            if (!File.Exists(f)) continue;
                            if (IsImage(f)) { if (i == lastUser || history.Count - i < 6) images.Add(f); else sb.Append("\n\n[Image attached earlier: " + System.IO.Path.GetFileName(f) + "]"); continue; }
                            var info = new FileInfo(f);
                            string body = info.Length > 400 * 1024 ? "(file is " + (info.Length / 1024) + " KB — too large to inline; use file_read with line ranges if it is in the workspace)" : File.ReadAllText(f);
                            if (body.Length > 120000) body = body.Substring(0, 120000) + "\n[truncated]";
                            sb.Append("\n\n[ATTACHED FILE: " + f + "]\n```" + LangTag(f) + "\n" + body + "\n```");
                        }
                        catch { }
                    }
                if (images.Count == 0) { msgs.Add(new Dictionary<string, object> { { "role", "user" }, { "content", sb.ToString() } }); continue; }
                var parts = new List<object>();
                foreach (var img in images)
                {
                    string b64 = Convert.ToBase64String(File.ReadAllBytes(img));
                    if (anthropic) parts.Add(new Dictionary<string, object> { { "type", "image" }, { "source", new Dictionary<string, object> { { "type", "base64" }, { "media_type", Mime(img) }, { "data", b64 } } } });
                    else parts.Add(new Dictionary<string, object> { { "type", "image_url" }, { "image_url", new Dictionary<string, object> { { "url", "data:" + Mime(img) + ";base64," + b64 } } } });
                }
                parts.Add(new Dictionary<string, object> { { "type", "text" }, { "text", sb.Length > 0 ? sb.ToString() : "(see attached image)" } });
                msgs.Add(new Dictionary<string, object> { { "role", "user" }, { "content", parts } });
            }
            return msgs;
        }

        static string LangTag(string f)
        {
            string e = System.IO.Path.GetExtension(f).TrimStart('.').ToLowerInvariant();
            return e == "py" ? "python" : e == "js" ? "javascript" : e == "ts" ? "typescript" : e == "cs" ? "csharp" : e == "md" ? "markdown" : e;
        }

        /// <summary>Stream watchdog limits (AgentService): 180 s to the first data line, 90 s of silence mid-stream.</summary>
        public static int PreFirstTokenSeconds = 180, MidStreamIdleSeconds = 90;

        class StreamActivity
        {
            long _last = DateTime.UtcNow.Ticks;
            int _started;
            public void Touch(bool data) { Interlocked.Exchange(ref _last, DateTime.UtcNow.Ticks); if (data) Interlocked.Exchange(ref _started, 1); }
            public double IdleSeconds { get { return (DateTime.UtcNow.Ticks - Interlocked.Read(ref _last)) / (double)TimeSpan.TicksPerSecond; } }
            public bool Started { get { return Thread.VolatileRead(ref _started) == 1; } }
        }

        /// <summary>The request copy of the history: the per-turn context (after PromptLayout.DynamicBoundary) moves onto the latest
        /// plain user message as a &lt;turn_context&gt; block, so tools + system + earlier messages stay a byte-identical cacheable prefix.
        /// Returns the system text to send (the stable prefix when the context moved, the whole prompt otherwise).</summary>
        public static string ApplyPromptLayout(string system, List<object> msgs, bool anthropic, out List<object> sendMsgs)
        {
            sendMsgs = new List<object>(msgs);
            string stable, dynamic;
            PromptLayout.Split(system, out stable, out dynamic);
            if (dynamic.Length == 0) return system;
            int idx = -1;
            for (int i = sendMsgs.Count - 1; i >= 0; i--)
            {
                var d = sendMsgs[i] as Dictionary<string, object>;
                if (d != null && (d["role"] as string) == "user" && !HistoryCompactor.IsToolResult(d)) { idx = i; break; }
            }
            if (idx < 0 || stable.Trim().Length == 0) return system;
            var m = new Dictionary<string, object>((Dictionary<string, object>)sendMsgs[idx]);
            string block = PromptLayout.TurnContextBlock(dynamic);
            object c; m.TryGetValue("content", out c);
            if (c is string) m["content"] = block + "\n\n" + (string)c;
            else
            {
                var parts = new List<object> { new Dictionary<string, object> { { "type", "text" }, { "text", block } } };
                var e = c as System.Collections.IEnumerable;
                if (e != null) foreach (var p in e) parts.Add(p);
                m["content"] = parts;
            }
            sendMsgs[idx] = m;
            return stable;
        }

        /// <summary>Anthropic prompt caching (4 breakpoints): tools (last definition), the stable system block, the last two user turns.</summary>
        public static void MarkAnthropicCache(List<object> sendMsgs)
        {
            var eph = new Dictionary<string, object> { { "type", "ephemeral" } };
            var users = new List<int>();
            for (int i = 0; i < sendMsgs.Count; i++) { var d = sendMsgs[i] as Dictionary<string, object>; if (d != null && (d["role"] as string) == "user") users.Add(i); }
            foreach (int i in users.Skip(Math.Max(0, users.Count - 2)))
            {
                var m = new Dictionary<string, object>((Dictionary<string, object>)sendMsgs[i]);
                object c; m.TryGetValue("content", out c);
                var blocks = new List<object>();
                if (c is string) blocks.Add(new Dictionary<string, object> { { "type", "text" }, { "text", (string)c } });
                else if (c is System.Collections.IEnumerable) foreach (var b in (System.Collections.IEnumerable)c) blocks.Add(b);
                if (blocks.Count == 0) continue;
                var last = blocks[blocks.Count - 1] as Dictionary<string, object>;
                if (last == null) continue;
                last = new Dictionary<string, object>(last);
                last["cache_control"] = eph;
                blocks[blocks.Count - 1] = last;
                m["content"] = blocks;
                sendMsgs[i] = m;
            }
        }

        // ── streaming one model turn (with Reasoning Effort + split HTTP 400 retry hardening) ──
        static async Task<Turn> StreamTurn(AIEndpoint ep, string system, List<object> msgs, List<Dictionary<string, object>> schemas, bool xml, string sessionId, AgentCallbacks cb, CancellationToken ct)
        {
            bool anthropic = ep.Format == "anthropic";
            var effort = AIReasoning.SyncWithModel(ep.Model);
            bool useThinking = anthropic && AIReasoning.SupportsAnthropicThinking(ep.Model);
            bool useOutputConfig = anthropic && AIReasoning.SupportsAnthropicOutputConfig(ep.Model);
            bool useMaxCompletion = !anthropic && AIReasoning.UsesMaxCompletionTokens(ep.Model);
            string oaEffort = !anthropic && AIReasoning.SupportsOpenAIReasoningEffort(ep.Model)
                ? AIReasoning.OpenAIReasoningEffortValue(ep.Model, effort)
                : null;

            int maxTokOverride = MaxTokens(ep.Model);
            for (int compatPass = 0; compatPass < 6; compatPass++)
            {
                try
                {
                    return await StreamTurnOnce(ep, system, msgs, schemas, xml, sessionId, cb, ct, effort, useThinking, useOutputConfig, useMaxCompletion, oaEffort, maxTokOverride);
                }
                catch (AIException ex)
                {
                    if (ex.Status != 400 || compatPass >= 5) throw;
                    if (anthropic)
                    {
                        if (useOutputConfig) { useOutputConfig = false; continue; }
                        if (useThinking) { useThinking = false; continue; }
                        if (maxTokOverride > 8192) { maxTokOverride = 8192; continue; }
                    }
                    else
                    {
                        if (oaEffort == "xhigh") { oaEffort = "high"; continue; }
                        if (oaEffort != null) { oaEffort = null; continue; }
                        if (useMaxCompletion) { useMaxCompletion = false; continue; }
                        if (maxTokOverride > 8192) { maxTokOverride = 8192; continue; }
                        if (maxTokOverride > 0) { maxTokOverride = 0; continue; }
                    }
                    throw;
                }
            }
            return await StreamTurnOnce(ep, system, msgs, schemas, xml, sessionId, cb, ct, effort, false, false, false, null, 0);
        }

        static async Task<Turn> StreamTurnOnce(
            AIEndpoint ep, string system, List<object> msgs, List<Dictionary<string, object>> schemas, bool xml, string sessionId,
            AgentCallbacks cb, CancellationToken ct,
            AIReasoningEffort effort, bool useThinking, bool useOutputConfig, bool useMaxCompletion, string oaEffort, int maxTok)
        {
            bool anthropic = ep.Format == "anthropic";
            List<object> sendMsgs;
            string sysText = ApplyPromptLayout(system, msgs, anthropic, out sendMsgs);
            string sys = xml && schemas != null ? sysText + "\n\n" + XmlInstructions(schemas) : sysText;
            if (anthropic && maxTok <= 0) maxTok = 8192;
            HttpRequestMessage req;
            if (anthropic)
            {
                MarkAnthropicCache(sendMsgs);
                var body = new Dictionary<string, object> { { "model", ep.Model }, { "max_tokens", maxTok }, { "system", PromptLayout.AnthropicSystemBlocks(sys) }, { "messages", sendMsgs }, { "stream", true } };
                if (useThinking)
                {
                    int budget = Math.Min(AIReasoning.AnthropicThinkingBudget(effort), Math.Max(1024, maxTok - 2048));
                    body["thinking"] = new Dictionary<string, object> { { "type", "enabled" }, { "budget_tokens", budget } };
                }
                if (useOutputConfig)
                {
                    body["output_config"] = new Dictionary<string, object> { { "effort", AIReasoning.AnthropicOutputConfigEffort(ep.Model, effort) } };
                }
                if (schemas != null && !xml)
                {
                    var toolDefs = schemas.Select(s => new Dictionary<string, object> { { "name", s["name"] }, { "description", s["description"] }, { "input_schema", s["parameters"] } }).ToList();
                    if (toolDefs.Count > 0) toolDefs[toolDefs.Count - 1]["cache_control"] = new Dictionary<string, object> { { "type", "ephemeral" } };
                    body["tools"] = toolDefs;
                }
                req = new HttpRequestMessage(HttpMethod.Post, ep.BaseUrl + "/messages") { Content = DJ.Body(body) };
                if (useThinking) req.Headers.TryAddWithoutValidation("anthropic-beta", "interleaved-thinking-2025-05-14");
            }
            else
            {
                var all = new List<object> { new Dictionary<string, object> { { "role", "system" }, { "content", sys } } };
                all.AddRange(sendMsgs);
                var body = new Dictionary<string, object> { { "model", ep.Model }, { "messages", all }, { "stream", true } };
                if (useMaxCompletion && maxTok > 0) body["max_completion_tokens"] = maxTok;
                else if (!useMaxCompletion && maxTok > 0) body["max_tokens"] = maxTok;
                if (!string.IsNullOrEmpty(oaEffort)) body["reasoning_effort"] = oaEffort;
                if (schemas != null && !xml) body["tools"] = schemas.Select(s => new Dictionary<string, object> { { "type", "function" }, { "function", s } }).ToList();
                // OpenAI prompt caching: a stable per-conversation routing key (only api.openai.com accepts the field)
                if (!ep.IsCloud && (ep.BaseUrl ?? "").Contains("api.openai.com"))
                {
                    string ws = AppState.Shared != null ? AppState.Shared.WorkspaceFolder : null;
                    body["prompt_cache_key"] = PromptLayout.PromptCacheKey(sessionId ?? ws ?? (sysText.Length > 2000 ? sysText.Substring(0, 2000) : sysText));
                }
                req = new HttpRequestMessage(HttpMethod.Post, ep.BaseUrl + "/chat/completions") { Content = DJ.Body(body) };
            }
            ep.Authorize(req, "Agent");
            var activity = new StreamActivity();
            bool timedOut = false;
            int idleSeconds = 0;
            using (var watch = CancellationTokenSource.CreateLinkedTokenSource(ct))
            {
                // per-chunk idle watchdog: unlimited total duration while data flows, but a half-open stalled socket is cut
                var wt = watch.Token;
                var dog = Task.Run(async () =>
                {
                    while (!wt.IsCancellationRequested)
                    {
                        try { await Task.Delay(1000, wt); } catch (OperationCanceledException) { return; }
                        double idle = activity.IdleSeconds;
                        if (idle > (activity.Started ? MidStreamIdleSeconds : PreFirstTokenSeconds)) { idleSeconds = (int)idle; timedOut = true; try { watch.Cancel(); } catch (ObjectDisposedException) { } return; }
                    }
                });
                HttpResponseMessage resp = null;
                try
                {
                    resp = await Http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, wt);
                    activity.Touch(false);
                    // .NET Framework stream reads ignore the token: disposing the response unblocks a stalled ReadLineAsync
                    var r0 = resp;
                    using (wt.Register(() => { try { r0.Dispose(); } catch (Exception) { } }))
                    {
                        if (!resp.IsSuccessStatusCode)
                        {
                            var ex = AIException.FromHttp((int)resp.StatusCode, await resp.Content.ReadAsStringAsync(), ep);
                            IEnumerable<string> ra;
                            if (resp.Headers.TryGetValues("Retry-After", out ra))
                            {
                                var wait = ProviderErrors.ParseRetryAfter(ra.FirstOrDefault(), DateTime.UtcNow);
                                if (wait.HasValue) ex.Data["RetryAfterMs"] = (int)wait.Value.TotalMilliseconds;
                            }
                            throw ex;
                        }
                        var mediaType = resp.Content.Headers.ContentType != null ? resp.Content.Headers.ContentType.MediaType : "";
                        if (mediaType == "application/json") return FromJson(await resp.Content.ReadAsStringAsync(), anthropic, xml, schemas, cb, ep);
                        using (var s = await resp.Content.ReadAsStreamAsync())
                        using (var r = new StreamReader(s, Encoding.UTF8))
                        {
                            Action<bool> touch = activity.Touch;
                            var turn = anthropic ? await ReadAnthropic(r, cb, wt, ep, touch) : await ReadOpenAI(r, cb, wt, ep, touch);
                            // text tool protocol only for backends without native tools (XML bridge, local LLMs): a native-tool
                            // model writing <tool_call> in prose is not executed
                            bool textProtocol = xml || string.Equals(ep.Provider, "local", StringComparison.OrdinalIgnoreCase);
                            if (schemas != null && turn.Calls.Count == 0 && textProtocol) { turn.Calls = XmlCalls(turn.Text, schemas); turn.Xml = turn.Calls.Count > 0; }
                            return turn;
                        }
                    }
                }
                catch (AIException) { throw; }
                catch (Exception)
                {
                    ct.ThrowIfCancellationRequested();
                    if (timedOut) throw new AIException(0, "Stream connection timed out (no data received for " + idleSeconds + "s).", "ai");
                    throw;
                }
                finally
                {
                    try { watch.Cancel(); } catch (ObjectDisposedException) { }
                    if (resp != null) resp.Dispose();
                }
            }
        }

        static int MaxTokens(string model)
        {
            return AIModelCapabilities.MaxOutputTokens(model);
        }

        class Acc { public string Id = "", Name = "", Type = "", Signature = "", RedactedData = ""; public StringBuilder Args = new StringBuilder(), Text = new StringBuilder(), Think = new StringBuilder(); }

        static async Task<Turn> ReadOpenAI(StreamReader r, AgentCallbacks cb, CancellationToken ct, AIEndpoint ep, Action<bool> touch)
        {
            var turn = new Turn();
            var text = new StringBuilder(); var think = new StringBuilder();
            var calls = new ToolCallAccumulator();
            string lastStreamToolName = "";
            var lastStreamToolArgs = new StringBuilder();
            DateTime lastStreamStatusAt = DateTime.MinValue;
            string line;
            while ((line = await r.ReadLineAsync()) != null)
            {
                ct.ThrowIfCancellationRequested();
                touch(line.StartsWith("data:"));
                if (!line.StartsWith("data:")) continue;
                string data = line.Substring(5).Trim();
                if (data == "[DONE]") break;
                var o = DJ.Obj(data);
                if (o == null) continue;
                var err = DJ.Child(o, "error");
                if (err != null) throw new AIException(0, "AI service error: " + (DJ.Str(err, "message") ?? DJ.Ser(err)), "ai") { Detail = DJ.Str(err, "message") };
                var usage = DJ.Child(o, "usage");
                if (usage != null)
                {
                    var pt = DJ.Num(usage, "prompt_tokens"); var ctk = DJ.Num(usage, "completion_tokens");
                    if (pt.HasValue) turn.InTok = (int)pt.Value;
                    if (ctk.HasValue) turn.OutTok = (int)ctk.Value;
                }
                var choices = DJ.Arr(o, "choices");
                if (choices == null || choices.Count == 0) continue;
                var ch = choices[0] as Dictionary<string, object>;
                string finish = DJ.Str(ch, "finish_reason");
                if (!string.IsNullOrEmpty(finish)) turn.Stop = StopReasons.Normalize(finish);
                var delta = DJ.Child(ch, "delta") ?? DJ.Child(ch, "message");
                if (delta == null) continue;
                string c = DJ.Str(delta, "content");
                if (!string.IsNullOrEmpty(c)) { text.Append(c); Say(cb.OnText, c); }
                string rc = DJ.Str(delta, "reasoning_content") ?? DJ.Str(delta, "reasoning");
                if (!string.IsNullOrEmpty(rc)) { think.Append(rc); Say(cb.OnThinking, rc); }
                var tcs = DJ.Arr(delta, "tool_calls");
                if (tcs == null) continue;
                foreach (var item in tcs)
                {
                    var tc = item as Dictionary<string, object>;
                    if (tc != null)
                    {
                        calls.Add(tc);
                        var fn = DJ.Child(tc, "function");
                        string fnName = fn != null ? DJ.Str(fn, "name") : null;
                        int tcIdx = (int)(DJ.Num(tc, "index") ?? 0);
                        if (!string.IsNullOrEmpty(fnName)) lastStreamToolName = fnName;
                        if (fn != null) { string fa = DJ.Str(fn, "arguments"); if (!string.IsNullOrEmpty(fa)) lastStreamToolArgs.Append(fa); }
                        if ((DateTime.UtcNow - lastStreamStatusAt).TotalMilliseconds >= 250 && !string.IsNullOrEmpty(lastStreamToolName))
                        {
                            lastStreamStatusAt = DateTime.UtcNow;
                            Say(cb.OnActivity, AIStreamingToolFormatter.StatusLabel(lastStreamToolName, lastStreamToolArgs.ToString(), tcIdx));
                        }
                    }
                }
            }
            turn.Text = text.ToString(); turn.Thinking = think.ToString();
            var toolCalls = new List<object>();
            foreach (var a in calls.Drain())
            {
                string argText = a.Arguments.Trim().Length == 0 ? "{}" : a.Arguments;
                turn.Calls.Add(new Call { Id = a.Id, Name = a.Name, Args = ParseArgs(argText) });
                toolCalls.Add(new Dictionary<string, object> { { "id", a.Id }, { "type", "function" }, { "function", new Dictionary<string, object> { { "name", a.Name }, { "arguments", argText } } } });
            }
            var msg = new Dictionary<string, object> { { "role", "assistant" }, { "content", turn.Text.Length > 0 || toolCalls.Count == 0 ? (object)turn.Text : null } };
            if (toolCalls.Count > 0) msg["tool_calls"] = toolCalls;
            string epUrl = ep.BaseUrl ?? "";
            string epModel = ep.Model ?? "";
            bool preserveReasoning = ep.IsCloud
                || epUrl.IndexOf("deepseek", StringComparison.OrdinalIgnoreCase) >= 0
                || epModel.IndexOf("deepseek", StringComparison.OrdinalIgnoreCase) >= 0
                || epModel.IndexOf("glm", StringComparison.OrdinalIgnoreCase) >= 0
                || epModel.IndexOf("reasoner", StringComparison.OrdinalIgnoreCase) >= 0
                || epModel.IndexOf("qwq", StringComparison.OrdinalIgnoreCase) >= 0;
            if (turn.Thinking.Length > 0 && preserveReasoning) msg["reasoning_content"] = turn.Thinking;
            turn.Assistant = msg;
            return turn;
        }

        static async Task<Turn> ReadAnthropic(StreamReader r, AgentCallbacks cb, CancellationToken ct, AIEndpoint ep, Action<bool> touch)
        {
            var turn = new Turn();
            var blocks = new SortedDictionary<int, Acc>();
            var think = new StringBuilder();
            DateTime lastToolStatusAt = DateTime.MinValue;
            string line;
            while ((line = await r.ReadLineAsync()) != null)
            {
                ct.ThrowIfCancellationRequested();
                touch(line.StartsWith("data:") && !line.Contains("\"ping\""));
                if (!line.StartsWith("data:")) continue;
                var o = DJ.Obj(line.Substring(5).Trim());
                if (o == null) continue;
                string type = DJ.Str(o, "type");
                int idx = (int)(DJ.Num(o, "index") ?? 0);
                if (type == "message_start")
                {
                    var u = DJ.Child(DJ.Child(o, "message"), "usage");
                    if (u != null) turn.InTok = (int)((DJ.Num(u, "input_tokens") ?? 0) + (DJ.Num(u, "cache_read_input_tokens") ?? 0) + (DJ.Num(u, "cache_creation_input_tokens") ?? 0));
                }
                else if (type == "message_delta")
                {
                    var u = DJ.Child(o, "usage");
                    if (u != null && DJ.Num(u, "output_tokens").HasValue) turn.OutTok = (int)DJ.Num(u, "output_tokens").Value;
                    string sr = DJ.Str(DJ.Child(o, "delta"), "stop_reason");
                    if (!string.IsNullOrEmpty(sr)) turn.Stop = StopReasons.Normalize(sr);
                }
                if (type == "content_block_start")
                {
                    var b = DJ.Child(o, "content_block");
                    var acc = new Acc
                    {
                        Type = DJ.Str(b, "type") ?? "text",
                        Id = DJ.Str(b, "id") ?? "",
                        Name = DJ.Str(b, "name") ?? "",
                        Signature = DJ.Str(b, "signature") ?? "",
                        RedactedData = DJ.Str(b, "data") ?? ""
                    };
                    string t0 = DJ.Str(b, "text"); if (!string.IsNullOrEmpty(t0)) { acc.Text.Append(t0); Say(cb.OnText, t0); }
                    string th0 = DJ.Str(b, "thinking"); if (!string.IsNullOrEmpty(th0)) { acc.Think.Append(th0); think.Append(th0); Say(cb.OnThinking, th0); }
                    if (acc.Type == "tool_use" && !string.IsNullOrEmpty(acc.Name))
                    {
                        lastToolStatusAt = DateTime.UtcNow;
                        Say(cb.OnActivity, AIStreamingToolFormatter.StatusLabel(acc.Name, "", idx));
                    }
                    blocks[idx] = acc;
                }
                else if (type == "content_block_delta")
                {
                    var d = DJ.Child(o, "delta");
                    Acc acc; if (!blocks.TryGetValue(idx, out acc)) blocks[idx] = acc = new Acc { Type = "text" };
                    string dt = DJ.Str(d, "type");
                    if (dt == "text_delta") { string tx = DJ.Str(d, "text") ?? ""; acc.Text.Append(tx); Say(cb.OnText, tx); }
                    else if (dt == "input_json_delta")
                    {
                        acc.Args.Append(DJ.Str(d, "partial_json") ?? "");
                        if ((DateTime.UtcNow - lastToolStatusAt).TotalMilliseconds >= 250 && !string.IsNullOrEmpty(acc.Name))
                        {
                            lastToolStatusAt = DateTime.UtcNow;
                            Say(cb.OnActivity, AIStreamingToolFormatter.StatusLabel(acc.Name, acc.Args.ToString(), idx));
                        }
                    }
                    else if (dt == "thinking_delta") { string th = DJ.Str(d, "thinking") ?? ""; acc.Think.Append(th); think.Append(th); Say(cb.OnThinking, th); }
                    else if (dt == "signature_delta") { acc.Signature += DJ.Str(d, "signature") ?? ""; }
                }
                else if (type == "error")
                {
                    var e = DJ.Child(o, "error");
                    string m = DJ.Str(e, "message") ?? "stream error";
                    throw new AIException(DJ.Str(e, "type") == "overloaded_error" ? 529 : 0, "AI service error: " + m, "ai") { Detail = m };
                }
                else if (type == "message_stop") break;
            }
            var content = new List<object>();
            var text = new StringBuilder();
            foreach (var kv in blocks)
            {
                var a = kv.Value;
                if (a.Type == "thinking" && (a.Think.Length > 0 || !string.IsNullOrEmpty(a.Signature)))
                {
                    // Preserve exact signed thinking blocks across Anthropic tool turns
                    var tb = new Dictionary<string, object> { { "type", "thinking" }, { "thinking", a.Think.ToString() } };
                    if (!string.IsNullOrEmpty(a.Signature)) tb["signature"] = a.Signature;
                    content.Add(tb);
                }
                else if (a.Type == "redacted_thinking" && !string.IsNullOrEmpty(a.RedactedData))
                {
                    content.Add(new Dictionary<string, object> { { "type", "redacted_thinking" }, { "data", a.RedactedData } });
                }
                else if (a.Type == "tool_use")
                {
                    var args = ParseArgs(a.Args.Length == 0 ? "{}" : a.Args.ToString());
                    turn.Calls.Add(new Call { Id = a.Id, Name = a.Name, Args = args });
                    content.Add(new Dictionary<string, object> { { "type", "tool_use" }, { "id", a.Id }, { "name", a.Name }, { "input", args.Count == 1 && args.ContainsKey("_raw") ? new Dictionary<string, object>() : args } });
                }
                else if (a.Type == "text" && a.Text.Length > 0)
                {
                    text.Append(a.Text);
                    content.Add(new Dictionary<string, object> { { "type", "text" }, { "text", a.Text.ToString() } });
                }
            }
            turn.Text = text.ToString(); turn.Thinking = think.ToString();
            if (content.Count == 0) content.Add(new Dictionary<string, object> { { "type", "text" }, { "text", "(no output)" } });
            turn.Assistant = new Dictionary<string, object> { { "role", "assistant" }, { "content", content } };
            return turn;
        }

        /// <summary>Some gateways ignore stream=true and answer with one JSON body.</summary>
        static Turn FromJson(string raw, bool anthropic, bool xml, List<Dictionary<string, object>> schemas, AgentCallbacks cb, AIEndpoint ep)
        {
            var o = DJ.Obj(raw) ?? new Dictionary<string, object>();
            var turn = new Turn();
            var usage = DJ.Child(o, "usage");
            if (usage != null)
            {
                var i1 = DJ.Num(usage, "prompt_tokens") ?? DJ.Num(usage, "input_tokens");
                var o1 = DJ.Num(usage, "completion_tokens") ?? DJ.Num(usage, "output_tokens");
                if (i1.HasValue) turn.InTok = (int)i1.Value;
                if (o1.HasValue) turn.OutTok = (int)o1.Value;
            }
            if (anthropic)
            {
                turn.Stop = StopReasons.Normalize(DJ.Str(o, "stop_reason"));
                var content = DJ.Arr(o, "content") ?? new System.Collections.ArrayList();
                foreach (var item in content)
                {
                    var b = item as Dictionary<string, object>;
                    string t = DJ.Str(b, "type");
                    if (t == "text") turn.Text += DJ.Str(b, "text");
                    else if (t == "tool_use") turn.Calls.Add(new Call { Id = DJ.Str(b, "id"), Name = DJ.Str(b, "name"), Args = DJ.Child(b, "input") ?? new Dictionary<string, object>() });
                }
                turn.Assistant = new Dictionary<string, object> { { "role", "assistant" }, { "content", content } };
            }
            else
            {
                var choices = DJ.Arr(o, "choices");
                var choice = choices != null && choices.Count > 0 ? choices[0] as Dictionary<string, object> : null;
                var msg = choice != null ? DJ.Child(choice, "message") : null;
                if (msg == null) throw new AIException(0, "The AI service returned an unexpected response: " + DJ.ErrorText(raw), "ai");
                turn.Stop = StopReasons.Normalize(DJ.Str(choice, "finish_reason"));
                turn.Text = DJ.Str(msg, "content") ?? "";
                turn.Thinking = DJ.Str(msg, "reasoning_content") ?? "";
                var tcs = DJ.Arr(msg, "tool_calls");
                if (tcs != null)
                    foreach (var item in tcs)
                    {
                        var tc = item as Dictionary<string, object>;
                        var fn = DJ.Child(tc, "function");
                        object av = fn != null && fn.ContainsKey("arguments") ? fn["arguments"] : null;
                        turn.Calls.Add(new Call { Id = DJ.Str(tc, "id") ?? "call_" + Guid.NewGuid().ToString("N").Substring(0, 12), Name = DJ.Str(fn, "name"), Args = av is string ? ParseArgs((string)av) : av as Dictionary<string, object> ?? new Dictionary<string, object>() });
                    }
                turn.Assistant = msg;
            }
            if (turn.Thinking.Length > 0) Say(cb.OnThinking, turn.Thinking);
            if (turn.Text.Length > 0) Say(cb.OnText, turn.Text);
            bool textProtocol = xml || string.Equals(ep.Provider, "local", StringComparison.OrdinalIgnoreCase);
            if (schemas != null && turn.Calls.Count == 0 && textProtocol) { turn.Calls = XmlCalls(turn.Text, schemas); turn.Xml = turn.Calls.Count > 0; }
            return turn;
        }

        static Dictionary<string, object> ParseArgs(string s)
        {
            try { return Js.Deserialize<Dictionary<string, object>>(string.IsNullOrWhiteSpace(s) ? "{}" : s) ?? new Dictionary<string, object>(); }
            catch (ArgumentException) { return new Dictionary<string, object> { { "_raw", s } }; }
            catch (InvalidOperationException) { return new Dictionary<string, object> { { "_raw", s } }; }
        }

        // ── text tool bridge (models without native function calling) ─────────
        static readonly HashSet<string> XmlBridge = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        static string XmlInstructions(List<Dictionary<string, object>> schemas)
        {
            var sb = new StringBuilder("## Tools\nYou can call tools. To call one, write exactly one line per call in plain text (no code fences) and then STOP and wait for the result:\n<tool_call>{\"name\": \"tool_name\", \"arguments\": {...}}</tool_call>\nResults come back as <tool_response name=\"...\" status=\"ok|error\">…</tool_response>.\nAvailable tools:\n");
            foreach (var s in schemas) sb.Append("- " + s["name"] + ": " + s["description"] + " Parameters: " + Js.Serialize(((Dictionary<string, object>)s["parameters"])["properties"]) + "\n");
            return sb.ToString();
        }

        /// <summary>Text tool-call dialects (TextBridge.ParseDialects) restricted to the tools offered in this run.</summary>
        static List<Call> XmlCalls(string text, List<Dictionary<string, object>> schemas)
        {
            var names = new HashSet<string>(schemas.Select(s => (string)s["name"]));
            Func<string, bool> known = n => { string c = Normalize(n); return names.Contains(c) || c.StartsWith("mcp__"); };
            return TextBridge.ParseDialects(text, known).Select(c => new Call { Id = c.Id, Name = c.Name, Args = ParseArgs(c.Arguments) }).ToList();
        }

        // ── labels (ToolResultRow.summaryHeadline / rowStyle) ──────────────────
        public static string Arg(Dictionary<string, object> a, string k)
        {
            object v;
            if (a == null || !a.TryGetValue(k, out v) || v == null) return "";
            return v is string ? (string)v : v is bool ? ((bool)v ? "true" : "false") : Convert.ToString(v, System.Globalization.CultureInfo.InvariantCulture);
        }

        static string Target(string name, Dictionary<string, object> a)
        {
            switch (name)
            {
                case "shell": return Arg(a, "command");
                case "grep_search": return Arg(a, "query");
                case "file_search": return Arg(a, "pattern");
                case "read_skill": return Arg(a, "name");
                case "multi_file_read": return Arg(a, "paths");
                case "find_symbol": return Arg(a, "symbol");
                case "codebase_search": return Arg(a, "query");
                case "web_fetch": return Arg(a, "url");
                case "web_search": return Arg(a, "query");
                case "rename_file": return Arg(a, "old_path") + " → " + Arg(a, "new_path");
                case "apply_patch": { var files = PatchTargets(Arg(a, "patch")); return files.Count == 0 ? "patch" : string.Join(", ", files); }
                case "mcp_orchestrator": return (Arg(a, "action") + " " + (Arg(a, "server_name").Length > 0 ? Arg(a, "server_name") : Arg(a, "query"))).Trim();
                case "swarm_orchestrator": return Arg(a, "action");
                default:
                {
                    if (name.StartsWith("mcp__")) return name.Substring(5).Replace("__", " · ");
                    string p = Arg(a, "path"); return p.Length == 0 ? "." : p;
                }
            }
        }

        public static string FileName(ToolStep s)
        {
            string p = (s.Path ?? s.Target ?? "").Trim().Trim('"', '\'', '{', '}');
            if (p.Length == 0 || p == ".") return "workspace";
            try { return System.IO.Path.GetFileName(p.TrimEnd('/', '\\')); } catch { return p; }
        }

        /// <summary>summaryHeadline: "Analyzed main.py", "Edited app.cs", "Ran npm test", "Searched TODO".</summary>
        public static string Headline(ToolStep s)
        {
            switch (s.Name)
            {
                case "file_read": return "Analyzed " + FileName(s);
                case "file_write": case "replace_in_file": case "multi_replace_in_file": case "patch_file": case "apply_patch": return "Edited " + FileName(s);
                case "multi_file_read": { int n = (s.Target ?? "").Split(',').Count(x => x.Trim().Length > 0); return "Analyzed " + n + " file" + (n == 1 ? "" : "s"); }
                case "find_symbol": return "Searched symbol " + (s.Target ?? "");
                case "git_status": return "Checked git status";
                case "git_diff": return "Checked git diff";
                case "git_log": return "Read git history";
                case "get_diagnostics": return "Checked diagnostics in " + FileName(s);
                case "codebase_search": { string q = s.Target ?? ""; return "Searched codebase " + (q.Length > 44 ? q.Substring(0, 44) : q); }
                case "web_fetch": { Uri u; return "Fetched " + (Uri.TryCreate(s.Target ?? "", UriKind.Absolute, out u) ? u.Host : (s.Target ?? "")); }
                case "web_search": { string q = s.Target ?? ""; return "Searched web " + (q.Length > 44 ? q.Substring(0, 44) : q); }
                case "create_directory": return "Created folder " + FileName(s);
                case "rename_file": return "Renamed " + (s.Target ?? "");
                case "shell": { string c = (s.Target ?? "").Trim(); int nl = c.IndexOf('\n'); if (nl >= 0) c = c.Substring(0, nl); return "Ran " + (c.Length > 64 ? c.Substring(0, 64) : c); }
                case "grep_search": case "file_search": { string q = s.Target ?? "codebase"; return "Searched " + (q.Length > 44 ? q.Substring(0, 44) : q); }
                case "list_directory_tree": return "Listed " + FileName(s);
                case "read_skill": return "Loaded skill " + (s.Target ?? "");
                case "mcp_orchestrator": return "MCP " + (s.Target ?? "status");
                default:
                    if ((s.Name ?? "").StartsWith("mcp__")) return "Called " + (s.Target ?? s.Name);
                    return "Executed " + (s.Name ?? "tool").Replace('_', ' ');
            }
        }

        /// <summary>Short path for the UI: ".microcode/task.md" for agent state files, workspace-relative otherwise.</summary>
        public static string DisplayPath(string path)
        {
            if (string.IsNullOrEmpty(path)) return "";
            string ws = AppState.Shared.WorkspaceFolder;
            try
            {
                if (ws != null)
                {
                    string state = TaskFiles.StateDir(ws).TrimEnd('\\') + "\\";
                    if (path.StartsWith(state, StringComparison.OrdinalIgnoreCase)) return ".microcode/" + path.Substring(state.Length).Replace('\\', '/');
                    string root = System.IO.Path.GetFullPath(ws).TrimEnd('\\') + "\\";
                    if (path.StartsWith(root, StringComparison.OrdinalIgnoreCase)) return path.Substring(root.Length).Replace('\\', '/');
                }
            }
            catch { }
            return path;
        }

        /// <summary>What the agent is asking to do (approval card): "Edit main.py", "Run npm test".</summary>
        public static string RequestText(ToolStep s)
        {
            switch (s.Name)
            {
                case "file_write": return "Write " + FileName(s);
                case "replace_in_file": case "multi_replace_in_file": case "patch_file": return "Edit " + FileName(s);
                case "apply_patch": return "Apply patch to " + (s.Target ?? "files");
                case "web_fetch": return "Fetch " + (s.Target ?? "");
                case "web_search": return "Search web " + (s.Target ?? "");
                case "rename_file": return "Rename " + (s.Target ?? "");
                case "create_directory": return "Create folder " + (s.Target ?? "");
                case "shell": { string c = (s.Target ?? "").Trim(); int nl = c.IndexOf('\n'); if (nl >= 0) c = c.Substring(0, nl); return "Run " + (c.Length > 64 ? c.Substring(0, 64) + "…" : c); }
                default: return Headline(s);
            }
        }

        // ── tools ──────────────────────────────────────────────────────────────
        static string Resolve(string rel)
        {
            var iso = Isolated.Value;
            string ws = iso != null ? iso.Root : AppState.Shared.WorkspaceFolder;
            if (ws == null) throw new Exception("No workspace is open. Open a folder first.");
            string root = System.IO.Path.GetFullPath(ws).TrimEnd('\\') + "\\";
            string r = (rel ?? ".").Trim().Trim('"');
            if (r.Length == 0) r = ".";
            // .microcode/task.md · agent.md · walkthrough.md live in the per-workspace state folder (WorkspaceStoragePaths);
            // an isolated copy keeps them inside the copy so a sandboxed agent never edits the real workspace's state files
            string unix = r.Replace('\\', '/');
            if (unix.StartsWith("./")) unix = unix.Substring(2);
            var tm = Regex.Match(unix, @"^\.microcode/(task|agent|walkthrough)\.md$", RegexOptions.IgnoreCase);
            if (tm.Success && iso == null) return TaskFiles.PathFor(ws, tm.Groups[1].Value.ToLowerInvariant() + ".md");
            string full = System.IO.Path.IsPathRooted(r) ? System.IO.Path.GetFullPath(r) : System.IO.Path.GetFullPath(System.IO.Path.Combine(root, r.Replace('/', '\\')));
            if (!(full + "\\").StartsWith(root, StringComparison.OrdinalIgnoreCase)) throw new Exception("Path is outside the workspace sandbox: " + r);
            return full;
        }

        static string Rel(string full)
        {
            string ws = System.IO.Path.GetFullPath(InIsolation ? Isolated.Value.Root : AppState.Shared.WorkspaceFolder).TrimEnd('\\');
            return full.Length > ws.Length ? full.Substring(ws.Length).TrimStart('\\').Replace('\\', '/') : ".";
        }

        static readonly HashSet<string> SkipDirs = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { ".git", "node_modules", "bin", "obj", "build", "target", "dist", ".venv", "venv", "__pycache__", ".idea", ".vs", "out", ".next", "Pods", "DerivedData" };

        static IEnumerable<string> WalkFiles(string dir, int limit)
        {
            var stack = new Stack<string>(); stack.Push(dir);
            int n = 0;
            while (stack.Count > 0 && n < limit)
            {
                string d = stack.Pop();
                string[] files = new string[0], dirs = new string[0];
                try { files = Directory.GetFiles(d); dirs = Directory.GetDirectories(d); } catch { }
                foreach (var f in files) { if (n++ >= limit) yield break; yield return f; }
                for (int i = dirs.Length - 1; i >= 0; i--) if (!SkipDirs.Contains(System.IO.Path.GetFileName(dirs[i]))) stack.Push(dirs[i]);
            }
        }

        static Regex Glob(string pattern)
        {
            string p = (pattern ?? "*").Replace('\\', '/').Trim();
            if (!p.Contains("/")) p = "**/" + p;
            string re = "^" + Regex.Escape(p).Replace(@"\*\*/", "(.*/)?").Replace(@"\*\*", ".*").Replace(@"\*", "[^/]*").Replace(@"\?", "[^/]") + "$";
            return new Regex(re, RegexOptions.IgnoreCase);
        }

        static string Execute(string name, Dictionary<string, object> a, ToolStep step, string sessionId, CancellationToken ct)
        {
            switch (name)
            {
                case "list_directory_tree":
                {
                    string d = Resolve(Arg(a, "path"));
                    if (!Directory.Exists(d)) return "Error: directory not found: " + Arg(a, "path");
                    int depth = 2; int.TryParse(Arg(a, "depth"), out depth); depth = Math.Max(1, Math.Min(5, depth == 0 ? 2 : depth));
                    var sb = new StringBuilder(); int count = 0;
                    Action<string, int> walk = null;
                    walk = (dir, level) =>
                    {
                        string[] dirs = new string[0], files = new string[0];
                        try { dirs = Directory.GetDirectories(dir); files = Directory.GetFiles(dir); } catch { }
                        foreach (var x in dirs.OrderBy(v => v))
                        {
                            if (count++ > 600) return;
                            string nm = System.IO.Path.GetFileName(x);
                            sb.AppendLine(new string(' ', level * 2) + nm + "/");
                            if (level + 1 < depth && !SkipDirs.Contains(nm)) walk(x, level + 1);
                        }
                        foreach (var x in files.OrderBy(v => v)) { if (count++ > 600) return; sb.AppendLine(new string(' ', level * 2) + System.IO.Path.GetFileName(x)); }
                    };
                    walk(d, 0);
                    if (count > 600) sb.AppendLine("… (truncated)");
                    return sb.Length == 0 ? "(empty directory)" : sb.ToString();
                }
                case "file_read":
                {
                    string f = Resolve(Arg(a, "path"));
                    if (!File.Exists(f)) return "Error: file not found: " + Arg(a, "path");
                    var lines = File.ReadAllLines(f);
                    int from = 1, to = lines.Length;
                    int v; if (int.TryParse(Arg(a, "start_line"), out v) && v > 0) from = v;
                    if (int.TryParse(Arg(a, "end_line"), out v) && v > 0) to = Math.Min(lines.Length, v);
                    if (from > Math.Max(1, lines.Length)) return "Error: start_line " + from + " is past the end of the file (" + lines.Length + " lines).";
                    var sb = new StringBuilder();
                    for (int i = from - 1; i < to && i < lines.Length; i++)
                    {
                        sb.Append(lines[i]).Append('\n');
                        if (sb.Length > 150000) { sb.Append("[truncated at line " + (i + 1) + " of " + lines.Length + " — read further with start_line]\n"); to = i + 1; break; }
                    }
                    step.Lines = Math.Max(0, to - from + 1);
                    step.Target = Arg(a, "path") + (from > 1 || to < lines.Length ? "#L" + from + "-" + to : "");
                    FileFreshness.NoteObserved(f);
                    return sb.Length == 0 ? "(empty file)" : sb.ToString();
                }
                case "file_write":
                {
                    string f = Resolve(Arg(a, "path"));
                    Guard(f);
                    Fresh(f);
                    string content = Arg(a, "content");
                    string before = File.Exists(f) ? File.ReadAllText(f) : null;
                    Checkpoint(step, sessionId, f, before);
                    Directory.CreateDirectory(System.IO.Path.GetDirectoryName(f));
                    bool crlf = before != null && before.Contains("\r\n");
                    string toWrite = crlf ? content.Replace("\r\n", "\n").Replace("\n", "\r\n") : content;
                    File.WriteAllText(f, toWrite, new UTF8Encoding(false));
                    FileFreshness.NoteObserved(f);
                    SaveAfter(step, sessionId, toWrite);
                    Diff(before ?? "", content, step);
                    Reload(f, content);
                    return (before == null ? "Created " : "Wrote ") + Arg(a, "path") + " (+" + step.Added + " -" + step.Removed + ", " + content.Split('\n').Length + " lines).";
                }
                case "replace_in_file":
                {
                    string f = Resolve(Arg(a, "path"));
                    Guard(f);
                    if (!File.Exists(f)) return "Error: file not found: " + Arg(a, "path") + ". Use file_write to create it.";
                    Fresh(f);
                    string before = File.ReadAllText(f);
                    bool crlf = before.Contains("\r\n");
                    string text = before.Replace("\r\n", "\n");
                    string oldS = Arg(a, "old_string").Replace("\r\n", "\n"), newS = Arg(a, "new_string").Replace("\r\n", "\n");
                    if (oldS.Length == 0) return "Error: old_string is empty.";
                    bool all = Arg(a, "replace_all").ToLowerInvariant() == "true";
                    string after;
                    int appliedCount = 1;
                    if (all)
                    {
                        int count = Regex.Matches(text, Regex.Escape(oldS)).Count;
                        if (count == 0) return "Error: old_string was not found in " + Arg(a, "path") + ". Read the file again and copy the exact text (including indentation).";
                        after = text.Replace(oldS, newS);
                        appliedCount = count;
                    }
                    else
                    {
                        var sm = SmartReplace(text, oldS, newS);
                        if (sm.Count == 0) return "Error: old_string was not found in " + Arg(a, "path") + ". Read the file again and copy the exact text (including indentation).";
                        if (sm.Count > 1) return "Error: old_string matches " + sm.Count + " places in " + Arg(a, "path") + ". Include more surrounding lines to make it unique, or set replace_all.";
                        after = sm.Content;
                    }
                    Checkpoint(step, sessionId, f, before);
                    File.WriteAllText(f, crlf ? after.Replace("\n", "\r\n") : after, new UTF8Encoding(false));
                    FileFreshness.NoteObserved(f);
                    SaveAfter(step, sessionId, crlf ? after.Replace("\n", "\r\n") : after);
                    Diff(oldS, newS, step);
                    Reload(f, after);
                    return "Edited " + Arg(a, "path") + " (+" + step.Added + " -" + step.Removed + (all && appliedCount > 1 ? ", " + appliedCount + " replacements" : "") + ").";
                }
                case "shell":
                {
                    string rawCwd = Arg(a, "cwd").Trim();
                    string ws = rawCwd.Length > 0 ? Resolve(rawCwd) : Resolve(".");
                    if (!Directory.Exists(ws)) return "Error: working directory not found: " + rawCwd;
                    int timeout = 120; int.TryParse(Arg(a, "timeout_seconds"), out timeout); timeout = Math.Max(5, Math.Min(600, timeout == 0 ? 120 : timeout));
                    string cmd = Arg(a, "command") ?? "";
                    bool multiline = cmd.IndexOf('\n') >= 0 || cmd.IndexOf('\r') >= 0;
                    string tempBatch = null;
                    string shellArgs;
                    if (multiline)
                    {
                        tempBatch = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "microcode_cmd_" + Guid.NewGuid().ToString("N") + ".cmd");
                        string norm = cmd.Replace("\r\n", "\n").Replace("\r", "\n").Replace("\n", "\r\n");
                        File.WriteAllText(tempBatch, "@echo off\r\nchcp 65001 >nul\r\n" + norm + "\r\n", new UTF8Encoding(false));
                        shellArgs = "/d /c \"" + tempBatch + "\"";
                    }
                    else
                    {
                        shellArgs = "/d /s /c \"" + cmd + "\"";
                    }
                    var psi = new ProcessStartInfo("cmd.exe", shellArgs) { WorkingDirectory = ws, UseShellExecute = false, RedirectStandardOutput = true, RedirectStandardError = true, RedirectStandardInput = true, CreateNoWindow = true, StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8 };
                    string freshPath = BuildWindowsShellPath();
                    if (!string.IsNullOrEmpty(freshPath)) psi.EnvironmentVariables["PATH"] = freshPath;
                    psi.EnvironmentVariables["PYTHONIOENCODING"] = "utf-8";
                    psi.EnvironmentVariables["PYTHONUTF8"] = "1";
                    try
                    {
                        using (var proc = Process.Start(psi))
                        {
                            try { proc.StandardInput.Close(); } catch { }
                            var o = proc.StandardOutput.ReadToEndAsync(); var e = proc.StandardError.ReadToEndAsync();
                            var sw = Stopwatch.StartNew();
                            while (!proc.WaitForExit(200))
                            {
                                if (ct.IsCancellationRequested || sw.Elapsed.TotalSeconds > timeout)
                                {
                                    try { Process.Start(new ProcessStartInfo("taskkill", "/T /F /PID " + proc.Id) { CreateNoWindow = true, UseShellExecute = false }).WaitForExit(3000); } catch { }
                                    try { proc.StandardOutput.Close(); } catch { }
                                    try { proc.StandardError.Close(); } catch { }
                                    ct.ThrowIfCancellationRequested();
                                    return "Error: command timed out after " + timeout + "s and was stopped.";
                                }
                            }
                            bool drained = false;
                            try { drained = Task.WhenAll(o, e).Wait(1500, ct); }
                            catch (OperationCanceledException) { try { proc.StandardOutput.Close(); } catch { } try { proc.StandardError.Close(); } catch { } throw; }
                            catch { }
                            if (!drained)
                            {
                                try { proc.StandardOutput.Close(); } catch { }
                                try { proc.StandardError.Close(); } catch { }
                                try { Task.WhenAll(o, e).Wait(250); } catch { }
                            }
                            string outStr = o.Status == TaskStatus.RanToCompletion ? (o.Result ?? "") : "";
                            string errStr = e.Status == TaskStatus.RanToCompletion ? (e.Result ?? "") : "";
                            string res = (outStr + (errStr.Length > 0 ? (outStr.Length > 0 ? "\n" : "") + "[stderr]\n" + errStr : "")).Trim();
                            string body = "exit code " + proc.ExitCode + "\n" + (res.Length > 30000 ? "…\n" + res.Substring(res.Length - 30000) : res);
                            if (!InIsolation && Application.Current != null) Application.Current.Dispatcher.BeginInvoke(new Action(() => AppState.Shared.RefreshFileTree()));
                            return proc.ExitCode == 0 ? body : "Error: " + body;
                        }
                    }
                    finally
                    {
                        if (tempBatch != null) { try { File.Delete(tempBatch); } catch { } }
                    }
                }
                case "grep_search":
                {
                    string root = Resolve(Arg(a, "path").Length > 0 ? Arg(a, "path") : ".");
                    string searchDir = Directory.Exists(root) ? root : System.IO.Path.GetDirectoryName(root);
                    string queryStr = Arg(a, "query");
                    string incStr = Arg(a, "include");
                    List<Dictionary<string, object>> rustHits;
                    if (NativeCoreBridge.TryGrepWorkspace(searchDir, queryStr, string.IsNullOrEmpty(incStr) ? null : incStr, false, true, 200, out rustHits) && rustHits != null)
                    {
                        if (rustHits.Count == 0) return "No matches.";
                        var rsb = new StringBuilder();
                        foreach (var h in rustHits)
                        {
                            string rp = DJ.Str(h, "file") ?? DJ.Str(h, "path") ?? "";
                            int rln = (int)(DJ.Num(h, "line") ?? 0);
                            string rtx = (DJ.Str(h, "text") ?? "").Trim();
                            if (rtx.Length > 220) rtx = rtx.Substring(0, 220) + "…";
                            rsb.AppendLine(rp + ":" + rln + ": " + rtx);
                        }
                        return rsb.ToString() + (rustHits.Count >= 200 ? "… (first 200 matches)" : "");
                    }
                    Regex re;
                    try { re = new Regex(queryStr, RegexOptions.IgnoreCase); } catch { re = new Regex(Regex.Escape(queryStr), RegexOptions.IgnoreCase); }
                    var include = incStr.Length > 0 ? Glob(incStr) : null;
                    var sb = new StringBuilder(); int n = 0;
                    foreach (var f in WalkFiles(searchDir, 20000))
                    {
                        if (n >= 200) break;
                        ct.ThrowIfCancellationRequested();
                        string rel = Rel(f);
                        if (include != null && !include.IsMatch(rel)) continue;
                        try
                        {
                            if (new FileInfo(f).Length > 1024 * 1024) continue;
                            var lines = File.ReadAllLines(f);
                            for (int i = 0; i < lines.Length && n < 200; i++)
                                if (re.IsMatch(lines[i])) { string t = lines[i].Trim(); sb.AppendLine(rel + ":" + (i + 1) + ": " + (t.Length > 220 ? t.Substring(0, 220) + "…" : t)); n++; }
                        }
                        catch { }
                    }
                    return n == 0 ? "No matches." : sb.ToString() + (n >= 200 ? "… (first 200 matches)" : "");
                }
                case "file_search":
                {
                    string pat = Arg(a, "pattern");
                    List<string> rustFiles;
                    if (NativeCoreBridge.TryGlobFiles(Resolve("."), pat, 300, out rustFiles) && rustFiles != null)
                        return rustFiles.Count == 0 ? "No files match " + pat + "." : string.Join("\n", rustFiles);
                    var g = Glob(pat);
                    var hits = WalkFiles(Resolve("."), 50000).Select(Rel).Where(r => g.IsMatch(r) || g.IsMatch("/" + r)).Take(300).ToList();
                    return hits.Count == 0 ? "No files match " + pat + "." : string.Join("\n", hits);
                }
                case "read_skill": return AgentContext.ReadSkill(Arg(a, "name"));
                case "multi_file_read":
                {
                    int maxLines = 100; int ml; if (int.TryParse(Arg(a, "max_lines"), out ml) && ml > 0) maxLines = ml;
                    var paths = Arg(a, "paths").Split(',').Select(p => p.Trim()).Where(p => p.Length > 0).ToList();
                    if (paths.Count == 0) return "";
                    var sb = new StringBuilder(); int total = 0;
                    foreach (var p in paths)
                    {
                        if (total >= 12000) { sb.Append("\n--- (remaining files skipped - token budget reached) ---"); break; }
                        string head = "\n═══ " + System.IO.Path.GetFileName(p.TrimEnd('/', '\\')) + " ═══\n";
                        try
                        {
                            string full = Resolve(p);
                            var lines = File.ReadAllText(full).Replace("\r\n", "\n").Split('\n');
                            FileFreshness.NoteObserved(full);
                            string body = string.Join("\n", lines.Take(maxLines));
                            sb.Append(head).Append(body);
                            if (lines.Length > maxLines) sb.Append("\n... (" + (lines.Length - maxLines) + " more lines)");
                            sb.Append('\n');
                            total += body.Length;
                        }
                        catch (Exception ex) { sb.Append(head).Append("⚠️ Error: ").Append(ex.Message).Append('\n'); }
                    }
                    return sb.ToString();
                }
                case "multi_replace_in_file": case "patch_file":
                {
                    string f = Resolve(Arg(a, "path"));
                    Guard(f);
                    if (!File.Exists(f)) return "Error: file not found: " + Arg(a, "path");
                    Fresh(f);
                    var chunks = ParseEdits(a.ContainsKey("edits") ? a["edits"] : a.ContainsKey("replacement_chunks") ? a["replacement_chunks"] : null);
                    if (chunks == null) return "Error: edits must be a valid JSON array of " + (name == "patch_file" ? "{\"old\": ..., \"new\": ...}" : "chunk") + " objects";
                    if (chunks.Count == 0) return "Error: edits array cannot be empty";
                    string before = File.ReadAllText(f);
                    string work = before.Replace("\r\n", "\n");
                    var failed = new List<string>();
                    for (int i = 0; i < chunks.Count; i++)
                    {
                        var c = chunks[i];
                        string oldT = DStr(c, "old_text") ?? DStr(c, "old") ?? DStr(c, "TargetContent"), newT = DStr(c, "new_text") ?? DStr(c, "new") ?? DStr(c, "ReplacementContent");
                        string label = (name == "patch_file" ? "Edit #" : "Chunk #") + (i + 1);
                        if (oldT == null || newT == null) { failed.Add(label + ": missing " + (name == "patch_file" ? "'old' or 'new' field" : "old_text/TargetContent or new_text/ReplacementContent")); continue; }
                        int sLine = DInt(c, "start_line") ?? DInt(c, "StartLine") ?? 0, eLine = DInt(c, "end_line") ?? DInt(c, "EndLine") ?? 0;
                        if (name == "multi_replace_in_file" && sLine >= 1 && eLine >= sLine)
                        {
                            // scope the match to the given lines so identical snippets elsewhere never collide
                            var all = work.Split('\n').ToList();
                            int s0 = Math.Max(1, Math.Min(sLine, all.Count)) - 1, e0 = Math.Max(s0, Math.Min(eLine, all.Count) - 1);
                            var slice = SmartReplace(string.Join("\n", all.GetRange(s0, e0 - s0 + 1)), oldT, newT);
                            if (slice.Count == 1)
                            {
                                all.RemoveRange(s0, e0 - s0 + 1); all.InsertRange(s0, slice.Content.Split('\n'));
                                work = string.Join("\n", all);
                                continue;
                            }
                        }
                        var m = SmartReplace(work, oldT, newT);
                        string preview = (oldT.Length > 80 ? oldT.Substring(0, 80) : oldT).Replace("\n", "\\n");
                        if (m.Count == 1) work = m.Content;
                        else if (m.Count == 0) failed.Add(label + " not found: \"" + preview + "...\"");
                        else failed.Add(label + " matched " + m.Count + " places (" + (name == "patch_file" ? "not unique" : "specify start_line/end_line") + "): \"" + preview + "...\"");
                    }
                    // atomic: a half-patched file is never written
                    if (failed.Count > 0) return "Error: Atomic " + name + " aborted on " + System.IO.Path.GetFileName(f) + " (" + failed.Count + "/" + chunks.Count + (name == "patch_file" ? " edit(s) failed; file was NOT modified):\n" : " failed):\n") + string.Join("\n", failed);
                    WriteEdited(f, before, work, step, sessionId);
                    return name == "patch_file" ? "✅ Applied all " + chunks.Count + " edit(s) atomically to " + System.IO.Path.GetFileName(f) + " (+" + step.Added + " -" + step.Removed + ")"
                                                : "✅ Applied " + chunks.Count + " chunk(s) atomically to " + System.IO.Path.GetFileName(f) + " (+" + step.Added + " -" + step.Removed + ")";
                }
                case "apply_patch":
                {
                    string patch = Arg(a, "patch"); if (patch.Trim().Length == 0) patch = Arg(a, "input"); if (patch.Trim().Length == 0) patch = Arg(a, "diff");
                    if (patch.Trim().Length == 0) return "Error: patch is required";
                    patch = patch.Replace("\r\n", "\n");
                    return patch.Contains("*** Begin Patch") || patch.Contains("*** Update File:") || patch.Contains("*** Add File:") ? ApplyV4A(patch, step, sessionId) : ApplyUnified(patch, step, sessionId, ct);
                }
                case "create_directory":
                {
                    string d = Resolve(Arg(a, "path"));
                    Guard(d);
                    Directory.CreateDirectory(d);
                    if (!InIsolation && Application.Current != null) Application.Current.Dispatcher.BeginInvoke(new Action(() => AppState.Shared.RefreshFileTree()));
                    return "✅ Created directory: " + System.IO.Path.GetFileName(d.TrimEnd('\\'));
                }
                case "rename_file":
                {
                    string from = Resolve(Arg(a, "old_path")), to = Resolve(Arg(a, "new_path"));
                    Guard(from); Guard(to);
                    if (!File.Exists(from) && !Directory.Exists(from)) return "Error: not found: " + Arg(a, "old_path");
                    if (File.Exists(to) || Directory.Exists(to)) return "Error: " + Arg(a, "new_path") + " already exists.";
                    Directory.CreateDirectory(System.IO.Path.GetDirectoryName(to));
                    if (Directory.Exists(from)) Directory.Move(from, to); else File.Move(from, to);
                    step.Path = to;
                    if (!InIsolation && Application.Current != null) Application.Current.Dispatcher.BeginInvoke(new Action(() => AppState.Shared.RefreshFileTree()));
                    return "✅ Renamed: " + System.IO.Path.GetFileName(from) + " → " + System.IO.Path.GetFileName(to);
                }
                case "git_status":
                {
                    string dir = Resolve(Arg(a, "path").Length > 0 ? Arg(a, "path") : ".");
                    int code; string output = RunGit(Directory.Exists(dir) ? dir : System.IO.Path.GetDirectoryName(dir), "status --short", out code);
                    if (code != 0) return "Error: " + (output.Length > 0 ? output : "git status failed (exit " + code + ")");
                    return output.Trim().Length == 0 ? "Working tree clean (no changes)." : output;
                }
                case "web_fetch": return WebFetch(Arg(a, "url"), ct);
                case "web_search": { int lim = 8; int.TryParse(Arg(a, "max_results"), out lim); return WebSearch(Arg(a, "query"), lim <= 0 ? 8 : lim, ct); }
                case "git_diff": case "git_log":
                {
                    string root = Resolve(".");
                    string p = Arg(a, "path");
                    string scope = p.Length > 0 ? " -- \"" + Resolve(p).Replace("\"", "") + "\"" : "";
                    string gitArgs;
                    if (name == "git_diff") gitArgs = "-c core.quotepath=off diff --no-color" + (Arg(a, "staged").ToLowerInvariant() == "true" ? " --cached" : "") + scope;
                    else { int max = 20; int.TryParse(Arg(a, "max_count"), out max); max = Math.Max(1, Math.Min(200, max == 0 ? 20 : max)); gitArgs = "log --no-color --oneline --decorate -n " + max + scope; }
                    int code; string output = RunGit(root, gitArgs, out code);
                    if (code != 0) return "Error: " + (output.Length > 0 ? output : "git " + name.Substring(4) + " failed (exit " + code + ")");
                    if (output.Trim().Length == 0) return name == "git_diff" ? "No changes." : "No commits.";
                    return output.Length > 60000 ? output.Substring(0, 60000) + "\n… (truncated)" : output;
                }
                case "get_diagnostics":
                {
                    string f = Resolve(Arg(a, "path"));
                    if (!File.Exists(f)) return "Error: file not found: " + Arg(a, "path");
                    var diags = LspManager.Shared.GetDiagnostics(f);
                    if (diags.Count == 0) return "No diagnostics reported for " + Arg(a, "path") + (LspManager.Shared.StatusSummary().Contains("Active LSP servers: 0") ? " (no Language Server is running for this file type)." : ".");
                    return string.Join("\n", diags.Take(200).Select(d => Arg(a, "path") + ":" + (d.StartLine + 1) + ":" + (d.StartColumn + 1) + ": " + d.Severity + ": " + d.Message));
                }
                case "find_symbol":
                {
                    string sym = Arg(a, "symbol"); if (sym.Length == 0) sym = Arg(a, "query"); if (sym.Length == 0) sym = Arg(a, "pattern");
                    if (sym.Length == 0) return "Error: symbol is required";
                    string dir = Arg(a, "directory"); if (dir.Length == 0) dir = Arg(a, "path");
                    string root = Resolve(dir.Length > 0 ? dir : ".");
                    string outp = FindSymbol(sym, Arg(a, "type"), root, ct);
                    return outp.Length > 100000 ? outp.Substring(0, 100000) + "\n... (results truncated)" : outp;
                }
                case "repo_map":
                {
                    int mc = 6000; int.TryParse(Arg(a, "max_chars"), out mc); if (mc <= 0) mc = 6000;
                    string rm = RepoMapService.BuildRepoMap(Resolve("."), mc);
                    return rm.Length == 0 ? "(empty workspace)" : rm;
                }
                case "codebase_search":
                {
                    int lim = 15; int.TryParse(Arg(a, "limit"), out lim); if (lim <= 0) lim = 15;
                    var hits = RepoMapService.CodebaseSearch(Resolve("."), Arg(a, "query"), lim);
                    if (hits.Count == 0) return "No matching files or symbols.";
                    return string.Join("\n", hits.Select(h => h.FilePath + ":" + h.Line + " (score " + h.Score + ") — " + h.Snippet));
                }
                case "skill_engine":
                    return SkillEngine.Invoke(Arg(a, "action"), Arg(a, "skill_name"), Arg(a, "query_or_script"), Arg(a, "instructions"), Resolve("."));
                case "create_plan":
                {
                    string ws = Resolve(".");
                    string planMd = Arg(a, "markdown");
                    foreach (var k in new[] { "plan_markdown", "plan", "content" }) if (planMd.Trim().Length == 0) planMd = Arg(a, k);
                    if (planMd.Trim().Length == 0) return "Error: markdown content is required for create_plan";
                    string title = Arg(a, "title").Length > 0 ? Arg(a, "title") : "Implementation Plan";
                    TaskFiles.Write(ws, "plan.md", planMd.TrimStart().StartsWith("# ") ? planMd : "# " + title + "\n\n" + planMd);
                    string todos = Arg(a, "todos");
                    if (!string.IsNullOrWhiteSpace(todos)) TaskFiles.Write(ws, "task.md", "# " + title + "\n" + AgentTaskFile.ManagedMarker + "\n\n" + todos);
                    AgentStore.Notify();
                    return "Implementation plan recorded in .microcode/plan.md" + (!string.IsNullOrWhiteSpace(todos) ? " (checklist in .microcode/task.md)" : "") + ". The user reviews and approves it after this turn: do NOT modify files until it is approved.";
                }
                case "agent_plan":
                {
                    string ws = Resolve(".");
                    string act = Arg(a, "action").ToLowerInvariant();
                    string runId = string.IsNullOrEmpty(sessionId) ? "default" : sessionId;
                    if (act == "read") return TaskFiles.Read(ws, "task.md") ?? "(no .microcode/task.md yet)";
                    if (act == "set")
                    {
                        object raw; a.TryGetValue("plan_json", out raw);
                        if (raw == null) a.TryGetValue("plan", out raw);
                        if (raw == null) a.TryGetValue("nodes", out raw);
                        var nodes = ParseEdits(raw);
                        if (nodes == null || nodes.Count == 0) return "Error: plan_json must be a non-empty array of plan nodes";
                        var ids = new List<string>();
                        foreach (var n in nodes) ids.Add(DStr(n, "id") ?? (ids.Count + 1).ToString(System.Globalization.CultureInfo.InvariantCulture));
                        var kernelNodes = new List<Dictionary<string, object>>();
                        var lines = new List<string>();
                        for (int i = 0; i < nodes.Count; i++)
                        {
                            var n = nodes[i];
                            string nodeTitle = DStr(n, "title") ?? DStr(n, "name") ?? DStr(n, "task") ?? DStr(n, "step") ?? "Task";
                            object depsRaw = n.ContainsKey("dependencies") ? n["dependencies"] : n.ContainsKey("deps") ? n["deps"] : n.ContainsKey("depends_on") ? n["depends_on"] : null;
                            var deps = new List<string>();
                            var depList = depsRaw as System.Collections.IEnumerable;
                            if (depList != null && !(depsRaw is string)) foreach (var d in depList) { string ds = Convert.ToString(d, System.Globalization.CultureInfo.InvariantCulture); if (ids.Contains(ds) && ds != ids[i]) deps.Add(ds); }
                            string verify = DStr(n, "verification"); if (string.IsNullOrEmpty(verify)) verify = "Deterministic verification";
                            string owner = DStr(n, "owner");
                            lines.Add("- [ ] **" + ids[i] + "** " + nodeTitle + (deps.Count > 0 ? " — after: " + string.Join(", ", deps) : "") + "\n  - Verify: " + verify + (string.IsNullOrEmpty(owner) ? "" : "\n  - Owner: " + owner));
                            var kn = new Dictionary<string, object>
                            {
                                { "id", ids[i] },
                                { "title", nodeTitle },
                                { "description", DStr(n, "description") ?? "" },
                                { "dependencies", deps.ToArray() },
                                { "verification", verify }
                            };
                            if (!string.IsNullOrEmpty(owner)) kn["owner"] = owner;
                            kernelNodes.Add(kn);
                        }
                        // Sync into in-process Rust durable AgentKernel when microcode_core.dll is loaded
                        Dictionary<string, object> kRes;
                        if (NativeCoreBridge.IsAvailable)
                        {
                            NativeCoreBridge.TryKernelDispatch(new Dictionary<string, object>
                            {
                                { "op", "create_run" }, { "run_id", runId }, { "objective", "Workspace Autonomous Task" },
                                { "workspace", ws }, { "provider", AIConfig.Provider }, { "model", AIConfig.Model }
                            }, out kRes);
                            NativeCoreBridge.TryKernelDispatch(new Dictionary<string, object>
                            {
                                { "op", "set_plan" }, { "run_id", runId }, { "nodes", kernelNodes.ToArray() }
                            }, out kRes);
                        }
                        string md = "# Workspace Autonomous Task\n" + AgentTaskFile.ManagedMarker + "\n\n## Active Execution Plan\n- **Plan Nodes**: " + nodes.Count + "\n- **Last Updated**: " + DateTime.Now.ToString("yyyy-MM-ddTHH:mm:ss", System.Globalization.CultureInfo.InvariantCulture) + "\n\n## Structured Tasks & Verification Targets\n" + string.Join("\n", lines) + "\n";
                        TaskFiles.Write(ws, "task.md", md); AgentStore.Notify();
                        return "Plan accepted and mirrored to .microcode/task.md (" + nodes.Count + " nodes" + (NativeCoreBridge.IsAvailable ? ", Rust AgentKernel active" : "") + "). Complete a node with agent_plan(action: \"complete\", node_id, evidence, success) only after a tool result proves it.";
                    }
                    if (act == "complete")
                    {
                        string nodeId = Arg(a, "node_id"); if (nodeId.Length == 0) nodeId = Arg(a, "id");
                        if (nodeId.Length == 0) return "Error: node_id is required";
                        bool success = Arg(a, "success").ToLowerInvariant() == "true";
                        string evidence = Arg(a, "evidence").Trim();
                        if (success && evidence.Length == 0) return "Error: verification evidence is required before completion";
                        if (NativeCoreBridge.IsAvailable)
                        {
                            Dictionary<string, object> kRes;
                            NativeCoreBridge.TryKernelDispatch(new Dictionary<string, object>
                            {
                                { "op", "observe" }, { "run_id", runId }, { "kind", "verification" },
                                { "node_id", nodeId }, { "summary", evidence }, { "success", success }, { "made_progress", success }
                            }, out kRes);
                        }
                        if (!success) return "Plan node " + nodeId + " failed verification: " + evidence;
                        string cur = TaskFiles.Read(ws, "task.md") ?? "";
                        if (!cur.Contains("- [ ] **" + nodeId + "**")) return "Error: no open plan node **" + nodeId + "** in .microcode/task.md";
                        TaskFiles.Write(ws, "task.md", cur.Replace("- [ ] **" + nodeId + "**", "- [x] **" + nodeId + "**")); AgentStore.Notify();
                        return "Plan node " + nodeId + " verified.";
                    }
                    if (act == "write") { TaskFiles.Write(ws, "task.md", Arg(a, "content")); AgentStore.Notify(); return "Updated .microcode/task.md"; }
                    if (act == "check")
                    {
                        string cur = TaskFiles.Read(ws, "task.md") ?? "";
                        string pat = Arg(a, "content");
                        if (pat.Length == 0 || !cur.Contains("- [ ] " + pat)) return "Error: no open checklist item '" + pat + "' in .microcode/task.md";
                        TaskFiles.Write(ws, "task.md", cur.Replace("- [ ] " + pat, "- [x] " + pat)); AgentStore.Notify();
                        return "Updated checklist item.";
                    }
                    return "Error: action must be set, complete or read.";
                }
                case "lsp_status": return LspManager.Shared.StatusSummary();
                case "lsp_hover":
                {
                    int ln = 1, col = 1; int.TryParse(Arg(a, "line"), out ln); int.TryParse(Arg(a, "column"), out col);
                    return LspManager.Shared.Hover(Resolve(Arg(a, "path")), Math.Max(0, ln - 1), Math.Max(0, col - 1));
                }
                case "lsp_definition":
                {
                    int ln = 1, col = 1; int.TryParse(Arg(a, "line"), out ln); int.TryParse(Arg(a, "column"), out col);
                    var locs = LspManager.Shared.Definition(Resolve(Arg(a, "path")), Math.Max(0, ln - 1), Math.Max(0, col - 1));
                    return locs.Count == 0 ? "No definitions found." : string.Join("\n", locs.Select(l => (!string.IsNullOrEmpty(l.FilePath) ? l.FilePath : LspServerProcess.UriToPath(l.Uri)) + ":" + (l.StartLine + 1) + ":" + (l.StartColumn + 1)));
                }
                case "lsp_completions":
                {
                    int ln = 1, col = 1; int.TryParse(Arg(a, "line"), out ln); int.TryParse(Arg(a, "column"), out col);
                    var items = LspManager.Shared.Completion(Resolve(Arg(a, "path")), Math.Max(0, ln - 1), Math.Max(0, col - 1));
                    return items.Count == 0 ? "No completions." : string.Join("\n", items.Take(30).Select(c => "- " + c.Label + (string.IsNullOrEmpty(c.Detail) ? "" : " : " + c.Detail)));
                }
                case "lsp_diagnostics":
                {
                    string p = Arg(a, "path");
                    var diags = LspManager.Shared.GetDiagnostics(p.Length > 0 ? Resolve(p) : null);
                    return diags.Count == 0 ? "No LSP diagnostics." : string.Join("\n", diags.Select(d => d.Severity + " L" + (d.StartLine + 1) + ":" + (d.StartColumn + 1) + " — " + d.Message));
                }
                case "define_subagent":
                {
                    var def = SubAgentHarness.DefineSubagent(Arg(a, "name"), Arg(a, "description"), Arg(a, "system_prompt"), Arg(a, "enable_write_tools").ToLowerInvariant() == "true");
                    return "Defined subagent '" + def.Name + "' (allowWrite=" + def.AllowWrite + ").";
                }
                case "invoke_subagent":
                {
                    string subModel = Arg(a, "model");
                    var inst = SubAgentHarness.InvokeSubagent(Arg(a, "type_name"), Arg(a, "role"), Arg(a, "prompt"), string.IsNullOrEmpty(subModel) ? null : subModel, Resolve("."));
                    bool wait = Arg(a, "wait").ToLowerInvariant() != "false";
                    if (wait)
                    {
                        SubAgentHarness.WaitSubagent(inst.Id, 90000);
                        return "Subagent " + inst.Id + " [" + inst.Status + "]:\n" + (inst.Result ?? inst.Error ?? "");
                    }
                    return "Subagent launched: " + inst.Id;
                }
                case "slop_check":
                {
                    string ws = Resolve(".");
                    string rawPaths = Arg(a, "paths");
                    List<string> targetPaths;
                    if (!string.IsNullOrWhiteSpace(rawPaths))
                        targetPaths = rawPaths.Split(new[] { ',', ';', '\n' }, StringSplitOptions.RemoveEmptyEntries).Select(p => p.Trim()).ToList();
                    else
                    {
                        List<string> allFiles;
                        if (NativeCoreBridge.TryGlobFiles(ws, "", 1000, out allFiles) && allFiles != null)
                            targetPaths = allFiles.Where(UIQualityGate.IsUIFile).Take(30).ToList();
                        else
                            targetPaths = RepoMapService.EnumerateSourceFiles(ws, 400).Where(UIQualityGate.IsUIFile).Take(30).ToList();
                    }
                    var rep = UIQualityGate.AuditWorkspacePaths(ws, targetPaths, Arg(a, "user_prompt"));
                    return rep.Summary();
                }
                case "export_pdf":
                {
                    string ws = Resolve(".");
                    string result = OfficialDocumentEngine.ExportPdf(a, ws);
                    int arrow = result.LastIndexOf("-> ", StringComparison.Ordinal);
                    if (arrow >= 0) step.Path = result.Substring(arrow + 3).Trim();
                    return result;
                }
                case "export_docx":
                {
                    string ws = Resolve(".");
                    string result = OfficialDocumentEngine.ExportDocx(a, ws);
                    int arrow = result.LastIndexOf("-> ", StringComparison.Ordinal);
                    if (arrow >= 0) step.Path = result.Substring(arrow + 3).Trim();
                    return result;
                }
                case "preview_control":
                {
                    string act = Arg(a, "action").ToLowerInvariant();
                    string url = Arg(a, "url");
                    string vp = Arg(a, "viewport");
                    if ((act == "open" || act == "navigate") && !string.IsNullOrEmpty(url))
                    {
                        if (Application.Current != null) Application.Current.Dispatcher.BeginInvoke(new Action(() =>
                        {
                            WebAppPreview.Shared.Open(url, string.IsNullOrEmpty(vp) ? null : vp);
                            PreviewDock.SelectStandard("web");
                        }));
                        return "Pinned and opened WebApp Preview -> " + url;
                    }
                    if (act == "reload")
                    {
                        if (Application.Current != null) Application.Current.Dispatcher.BeginInvoke(new Action(() => WebAppPreview.Shared.ReloadPinned()));
                        return "Reloaded WebApp Preview.";
                    }
                    return "WebApp Preview current URL: " + (WebAppPreview.Shared.CurrentUrl ?? "(none)");
                }
                case "ide_browser":
                {
                    string url = Arg(a, "url");
                    if (!string.IsNullOrEmpty(url))
                    {
                        IdeBrowserView.InitialUrl = url;
                        if (Application.Current != null) Application.Current.Dispatcher.BeginInvoke(new Action(() => AppState.Shared.SwitchToMode(EditorMode.Browser)));
                        return "Navigated IDE Browser to " + url;
                    }
                    return "IDE Browser ready.";
                }
                case "manage_subagents":
                    return SubAgentHarness.ManageSubagents(Arg(a, "action"), Arg(a, "id"));
                case "swarm_orchestrator":
                    return SubAgentHarness.SwarmOrchestrator(a, Resolve("."), ct);
                case "send_message":
                    return SubAgentHarness.SendMessage(Arg(a, "recipient"), Arg(a, "message")) ? "Delivered message to " + Arg(a, "recipient") : "Subagent not found: " + Arg(a, "recipient");
                case "editor_control":
                {
                    string act = Arg(a, "action").ToLowerInvariant();
                    if (act == "list_open") return string.Join("\n", AppState.Shared.OpenFiles.Select(f => f.Path ?? f.Name));
                    if (act == "open_file")
                    {
                        string fp = Resolve(Arg(a, "path"));
                        if (!File.Exists(fp)) return "Error: file not found: " + fp;
                        if (Application.Current != null) Application.Current.Dispatcher.BeginInvoke(new Action(() => AppState.Shared.LoadFile(fp)));
                        return "Opened " + fp;
                    }
                    if (act == "switch_mode")
                    {
                        string m = Arg(a, "mode").ToLowerInvariant();
                        EditorMode em = m == "agent" ? EditorMode.AIAgent : m == "notebook" ? EditorMode.Notebook : m == "playground" ? EditorMode.Playground : m == "science" ? EditorMode.Science : m == "remote" ? EditorMode.RemoteX : m == "embedded" ? EditorMode.Embedded : m == "api" ? EditorMode.ApiClient : m == "browser" ? EditorMode.Browser : EditorMode.Code;
                        if (Application.Current != null) Application.Current.Dispatcher.BeginInvoke(new Action(() => AppState.Shared.SwitchToMode(em)));
                        return "Switched mode to " + em;
                    }
                    return "Unknown editor_control action.";
                }
                case "api_studio":
                {
                    string mStr = Arg(a, "method").ToUpperInvariant(); if (mStr.Length == 0) mStr = "GET";
                    string rawUrl = (Arg(a, "url") ?? "").Trim();
                    Uri apiUri;
                    if (!Uri.TryCreate(rawUrl, UriKind.Absolute, out apiUri)) return "Error: api_studio requires a valid absolute URL.";
                    string why = FetchRejection(apiUri);
                    if (why != null) return "Error: api_studio refused '" + (rawUrl.Length > 200 ? rawUrl.Substring(0, 200) : rawUrl) + "': " + why;
                    using (var req = new HttpRequestMessage(new HttpMethod(mStr), apiUri))
                    {
                        string bd = Arg(a, "body");
                        if (!string.IsNullOrEmpty(bd)) req.Content = new StringContent(bd, Encoding.UTF8, "application/json");
                        using (var resp = FetchHttp.SendAsync(req, ct).GetAwaiter().GetResult())
                        {
                            string rb = resp.Content.ReadAsStringAsync().GetAwaiter().GetResult();
                            return "HTTP " + (int)resp.StatusCode + " " + resp.ReasonPhrase + "\n" + (rb.Length > 15000 ? rb.Substring(0, 15000) : rb);
                        }
                    }
                }
                case "database_studio":
                {
                    string conn = Arg(a, "connection"), sql = Arg(a, "sql");
                    string pyScript = "import sqlite3, json; c = sqlite3.connect(" + Js.Serialize(Resolve(conn)) + "); c.set_authorizer(lambda act, a1, a2, db, tr: sqlite3.SQLITE_DENY if act == sqlite3.SQLITE_ATTACH else sqlite3.SQLITE_OK); r = c.execute(" + Js.Serialize(sql) + ").fetchall(); c.commit(); print(json.dumps(r[:200], default=str))";
                    var psi = new ProcessStartInfo("python", "-c " + McpConnection.Quote(pyScript)) { UseShellExecute = false, RedirectStandardOutput = true, RedirectStandardError = true, CreateNoWindow = true };
                    using (var p = Process.Start(psi))
                    {
                        if (p == null) return "SQL Error: failed to launch python.";
                        var o = p.StandardOutput.ReadToEndAsync();
                        var e = p.StandardError.ReadToEndAsync();
                        if (!p.WaitForExit(15000))
                        {
                            try { p.Kill(); } catch { }
                            try { p.StandardOutput.Close(); } catch { }
                            try { p.StandardError.Close(); } catch { }
                            return "SQL Error: query timed out after 15s.";
                        }
                        if (!Task.WhenAll(o, e).Wait(1500))
                        {
                            try { p.StandardOutput.Close(); } catch { }
                            try { p.StandardError.Close(); } catch { }
                            try { Task.WhenAll(o, e).Wait(250); } catch { }
                        }
                        string so = o.Status == TaskStatus.RanToCompletion ? (o.Result ?? "") : "";
                        string se = e.Status == TaskStatus.RanToCompletion ? (e.Result ?? "") : "";
                        return p.ExitCode == 0 ? so : "SQL Error: " + se;
                    }
                }
                case "computer_use":
                {
                    string act = Arg(a, "action").ToLowerInvariant();
                    if (act == "windows") return ComputerUseService.ListWindows(Arg(a, "text"));
                    if (act == "observe" || act == "inspect") return ComputerUseService.Observe(Arg(a, "text"));
                    if (act == "screenshot" || act == "capture")
                    {
                        string outImg = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "microcode-cu-" + Guid.NewGuid().ToString("N").Substring(0, 8) + ".png");
                        return ComputerUseService.Screenshot(outImg) ? "Screenshot saved: " + outImg : "Screenshot failed (Windows display required or foreground blocked by security denylist)";
                    }
                    int cx = 0, cy = 0; int.TryParse(Arg(a, "x"), out cx); int.TryParse(Arg(a, "y"), out cy);
                    if (act == "click") return ComputerUseService.Click(cx, cy, "left", 1) ? "Clicked (" + cx + "," + cy + ")" : "Error clicking";
                    if (act == "double_click") return ComputerUseService.Click(cx, cy, "left", 2) ? "Double-clicked (" + cx + "," + cy + ")" : "Error clicking";
                    if (act == "right_click") return ComputerUseService.Click(cx, cy, "right", 1) ? "Right-clicked (" + cx + "," + cy + ")" : "Error clicking";
                    if (act == "scroll")
                    {
                        int delta = -360; int.TryParse(Arg(a, "delta"), out delta);
                        return ComputerUseService.Scroll(cx, cy, delta) ? "Scrolled at (" + cx + "," + cy + ") delta=" + delta : "Error scrolling";
                    }
                    if (act == "drag")
                    {
                        int x2 = cx, y2 = cy; int.TryParse(Arg(a, "delta"), out x2); int.TryParse(Arg(a, "to_y"), out y2);
                        return ComputerUseService.Drag(cx, cy, x2, y2) ? "Dragged (" + cx + "," + cy + ") -> (" + x2 + "," + y2 + ")" : "Error dragging";
                    }
                    if (act == "type") return ComputerUseService.TypeText(Arg(a, "text")) ? "Typed text" : "Error typing";
                    if (act == "key" || act == "shortcut") return ComputerUseService.SendKey(Arg(a, "text")) ? "Sent key" : "Error sending key";
                    return "Unknown computer_use action '" + act + "'. Supported: screenshot, windows, observe, inspect, click, double_click, right_click, scroll, drag, type, key.";
                }
            }
            if (name.StartsWith("mcp__")) return McpManager.Call(name, a);
            if (name == "mcp_orchestrator") return McpManager.Orchestrate(a);
            return "Error: unknown tool " + name + ".";
        }

        // ── edit helpers ───────────────────────────────────────────────────────

        static string DStr(Dictionary<string, object> d, string k) { object v; return d.TryGetValue(k, out v) && v != null ? (v as string ?? Convert.ToString(v, System.Globalization.CultureInfo.InvariantCulture)) : null; }
        static int? DInt(Dictionary<string, object> d, string k)
        {
            object v; if (!d.TryGetValue(k, out v) || v == null) return null;
            try { return Convert.ToInt32(v, System.Globalization.CultureInfo.InvariantCulture); } catch (FormatException) { return null; } catch (InvalidCastException) { return null; } catch (OverflowException) { return null; }
        }

        /// <summary>edits as a JSON string or an already-parsed array of objects; null when it is neither.</summary>
        public static List<Dictionary<string, object>> ParseEdits(object raw)
        {
            object v = raw;
            var s = raw as string;
            if (s != null) { try { v = Js.DeserializeObject(s); } catch (ArgumentException) { return null; } catch (InvalidOperationException) { return null; } }
            var arr = v as object[];
            if (arr == null && v is System.Collections.ArrayList) arr = ((System.Collections.ArrayList)v).ToArray();
            if (arr == null) return null;
            var list = new List<Dictionary<string, object>>();
            foreach (var o in arr) { var d = o as Dictionary<string, object>; if (d == null) return null; list.Add(d); }
            return list;
        }

        public class EditMatch { public string Content; public int Count; }

        static string LeadingWs(string line) { int i = 0; while (i < line.Length && (line[i] == ' ' || line[i] == '\t')) i++; return line.Substring(0, i); }

        /// <summary>smartReplaceInContent (tiers 1-3a): exact substring, then trailing-whitespace-insensitive lines, then
        /// indentation-insensitive lines with the replacement re-indented to the target. Line-number prefixes a model copied
        /// from file_read ("12: ") are stripped first. Count: 1 = updated, 0 = not found, &gt;1 = ambiguous.</summary>
        public static EditMatch SmartReplace(string content, string rawOld, string rawNew)
        {
            Func<string, string> strip = text =>
            {
                var ls = text.Split('\n');
                var nonEmpty = ls.Where(l => l.Trim().Length > 0).ToList();
                if (nonEmpty.Count == 0 || !nonEmpty.All(l => Regex.IsMatch(l, @"^\s*\d+:\s?"))) return text;
                return string.Join("\n", ls.Select(l => Regex.Replace(l, @"^\s*\d+:\s?", "")));
            };
            string oldT = strip(rawOld.Replace("\r\n", "\n")), newT = strip(rawNew.Replace("\r\n", "\n")), text0 = content.Replace("\r\n", "\n");
            if (oldT.Length == 0) return new EditMatch { Count = 0 };
            int first = text0.IndexOf(oldT, StringComparison.Ordinal);
            if (first >= 0)
            {
                int n = 0, at = first;
                while (at >= 0) { n++; at = text0.IndexOf(oldT, at + oldT.Length, StringComparison.Ordinal); }
                if (n > 1) return new EditMatch { Count = n };
                return new EditMatch { Count = 1, Content = text0.Substring(0, first) + newT + text0.Substring(first + oldT.Length) };
            }
            var lines = text0.Split('\n').ToList();
            var oldLines = oldT.Split('\n'); var repl = newT.Split('\n');
            if (oldLines.Length > lines.Count) return new EditMatch { Count = 0 };
            int maxStart = lines.Count - oldLines.Length;
            Func<Func<string, string>, List<int>> scan = norm =>
            {
                var hits = new List<int>();
                var o = oldLines.Select(norm).ToArray();
                for (int s = 0; s <= maxStart; s++)
                {
                    bool ok = true;
                    for (int k = 0; k < o.Length && ok; k++) ok = norm(lines[s + k]) == o[k];
                    if (ok) hits.Add(s);
                }
                return hits;
            };
            var rt = scan(l => l.TrimEnd());
            if (rt.Count == 1) { lines.RemoveRange(rt[0], oldLines.Length); lines.InsertRange(rt[0], repl); return new EditMatch { Count = 1, Content = string.Join("\n", lines) }; }
            if (rt.Count > 1) return new EditMatch { Count = rt.Count };
            if (!oldLines.Any(l => l.Trim().Length > 0)) return new EditMatch { Count = 0 };
            var tr = scan(l => l.Trim());
            if (tr.Count > 1) return new EditMatch { Count = tr.Count };
            if (tr.Count == 0) return new EditMatch { Count = 0 };
            int start = tr[0];
            int firstIdx = Array.FindIndex(oldLines, l => l.Trim().Length > 0);
            string srcIndent = LeadingWs(oldLines[firstIdx]), dstIndent = LeadingWs(lines[start + firstIdx]);
            var re = repl.Select(l => srcIndent == dstIndent ? l : l.Trim().Length == 0 ? "" : srcIndent.Length > 0 && l.StartsWith(srcIndent) ? dstIndent + l.Substring(srcIndent.Length) : srcIndent.Length == 0 ? dstIndent + l : l).ToList();
            lines.RemoveRange(start, oldLines.Length); lines.InsertRange(start, re);
            return new EditMatch { Count = 1, Content = string.Join("\n", lines) };
        }

        /// <summary>Writes an edited file keeping its line endings, with checkpoint, after-snapshot, +/- stats and editor reload.</summary>
        static void WriteEdited(string f, string before, string afterLf, ToolStep step, string sessionId)
        {
            bool crlf = before != null && before.Contains("\r\n");
            string w = crlf ? afterLf.Replace("\r\n", "\n").Replace("\n", "\r\n") : afterLf;
            Checkpoint(step, sessionId, f, before);
            Directory.CreateDirectory(System.IO.Path.GetDirectoryName(f));
            File.WriteAllText(f, w, new UTF8Encoding(false));
            FileFreshness.NoteObserved(f);
            SaveAfter(step, sessionId, w);
            Diff(before ?? "", afterLf, step);
            Reload(f, afterLf);
        }

        /// <summary>Files a V4A patch or unified diff touches (workspace-relative, as written in the patch).</summary>
        public static List<string> PatchTargets(string patch)
        {
            var files = new List<string>();
            var lines = (patch ?? "").Replace("\r\n", "\n").Split('\n');
            for (int i = 0; i < lines.Length; i++)
            {
                string l = lines[i];
                foreach (var pre in new[] { "*** Update File:", "*** Add File:", "*** Delete File:" })
                    if (l.StartsWith(pre)) files.Add(l.Substring(pre.Length).Trim());
                if (l.StartsWith("+++ "))
                {
                    string p = l.Substring(4).Trim().Split('\t')[0];
                    if (p == "/dev/null" && i > 0 && lines[i - 1].StartsWith("--- ")) p = lines[i - 1].Substring(4).Trim().Split('\t')[0];
                    if (p.StartsWith("a/") || p.StartsWith("b/")) p = p.Substring(2);
                    if (p != "/dev/null") files.Add(p);
                }
            }
            return files.Distinct().ToList();
        }

        /// <summary>One row per file of a multi-file patch: the call's own step for the first file, children for the rest.</summary>
        static ToolStep FileStep(ToolStep main, int index, string rel, string full)
        {
            if (index == 0) { main.Path = full; return main; }
            var s = new ToolStep { Name = main.Name, Target = rel, Path = full, Ok = true, Approval = main.Approval };
            if (main.Children == null) main.Children = new List<ToolStep>();
            main.Children.Add(s);
            return s;
        }

        /// <summary>Codex V4A patch: every hunk is resolved first, then all files are written (nothing is written if a hunk fails).</summary>
        static string ApplyV4A(string patch, ToolStep step, string sessionId)
        {
            var lines = patch.Split('\n');
            var plans = new List<Tuple<string, string, string, string>>(); // rel, full, before (null = new), after (null = delete)
            int idx = 0;
            while (idx < lines.Length)
            {
                string line = lines[idx];
                if (line.StartsWith("*** Add File:"))
                {
                    string rel = line.Substring(13).Trim(), full = Resolve(rel);
                    idx++;
                    var nl = new List<string>();
                    while (idx < lines.Length && !lines[idx].StartsWith("*** ")) { string l = lines[idx]; nl.Add(l.StartsWith("+") ? l.Substring(1) : l); idx++; }
                    plans.Add(Tuple.Create(rel, full, File.Exists(full) ? File.ReadAllText(full) : null, string.Join("\n", nl)));
                }
                else if (line.StartsWith("*** Delete File:"))
                {
                    string rel = line.Substring(16).Trim(), full = Resolve(rel);
                    if (File.Exists(full)) plans.Add(Tuple.Create(rel, full, File.ReadAllText(full), (string)null));
                    idx++;
                }
                else if (line.StartsWith("*** Update File:"))
                {
                    string rel = line.Substring(16).Trim(), full = Resolve(rel);
                    if (!File.Exists(full)) return "Error: apply_patch: file not found: " + rel;
                    string before = File.ReadAllText(full), content = before.Replace("\r\n", "\n");
                    idx++;
                    var oldH = new List<string>(); var newH = new List<string>();
                    Func<string> flush = () =>
                    {
                        if (oldH.Count == 0 && newH.Count == 0) return null;
                        string ob = string.Join("\n", oldH), nb = string.Join("\n", newH);
                        oldH.Clear(); newH.Clear();
                        if (ob.Length == 0) return null;
                        var m = SmartReplace(content, ob, nb);
                        if (m.Count == 0) return "Error: apply_patch hunk not found in " + System.IO.Path.GetFileName(full) + ":\n" + (ob.Length > 160 ? ob.Substring(0, 160) : ob);
                        if (m.Count > 1) return "Error: apply_patch hunk matched " + m.Count + " locations in " + System.IO.Path.GetFileName(full) + "; add more context lines.";
                        content = m.Content;
                        return null;
                    };
                    while (idx < lines.Length && !lines[idx].StartsWith("*** "))
                    {
                        string h = lines[idx];
                        if (h.StartsWith("@@")) { string err = flush(); if (err != null) return err; }
                        else if (h.StartsWith("-")) oldH.Add(h.Substring(1));
                        else if (h.StartsWith("+")) newH.Add(h.Substring(1));
                        else if (h.StartsWith(" ")) { oldH.Add(h.Substring(1)); newH.Add(h.Substring(1)); }
                        else if (h.Trim().Length > 0) { oldH.Add(h); newH.Add(h); }
                        idx++;
                    }
                    string fe = flush(); if (fe != null) return fe;
                    plans.Add(Tuple.Create(rel, full, before, content));
                }
                else idx++;
            }
            if (plans.Count == 0) return "✅ apply_patch succeeded (no file changes)";
            var updated = new List<string>(); var added = new List<string>(); var deleted = new List<string>();
            CommitPlans(plans, step, sessionId, updated, added, deleted);
            var summary = new List<string>();
            if (updated.Count > 0) summary.Add("Updated: " + string.Join(", ", updated));
            if (added.Count > 0) summary.Add("Added: " + string.Join(", ", added));
            if (deleted.Count > 0) summary.Add("Deleted: " + string.Join(", ", deleted));
            return "✅ apply_patch succeeded (" + string.Join(" | ", summary) + ")";
        }

        /// <summary>Writes resolved patch plans (rel, full, before or null for a new file, after or null for a delete), one row per file.</summary>
        static void CommitPlans(List<Tuple<string, string, string, string>> plans, ToolStep step, string sessionId, List<string> updated, List<string> added, List<string> deleted)
        {
            foreach (var p in plans) { Guard(p.Item2); if (p.Item3 != null) Fresh(p.Item2); }
            for (int i = 0; i < plans.Count; i++)
            {
                var p = plans[i];
                var s = FileStep(step, i, p.Item1, p.Item2);
                if (p.Item4 == null)
                {
                    Checkpoint(s, sessionId, p.Item2, p.Item3);
                    File.Delete(p.Item2);
                    Diff(p.Item3, "", s);
                    deleted.Add(System.IO.Path.GetFileName(p.Item2));
                    s.Result = "Deleted " + p.Item1;
                }
                else
                {
                    WriteEdited(p.Item2, p.Item3, p.Item4, s, sessionId);
                    (p.Item3 == null ? added : updated).Add(System.IO.Path.GetFileName(p.Item2));
                    s.Result = (p.Item3 == null ? "Created " : "Edited ") + p.Item1 + " (+" + s.Added + " -" + s.Removed + ")";
                }
            }
            if (!InIsolation && Application.Current != null) Application.Current.Dispatcher.BeginInvoke(new Action(() => AppState.Shared.RefreshFileTree()));
        }

        /// <summary>Unified diff: text hunks are applied in-process (each hunk as an exact/whitespace-tolerant block replace, the file
        /// keeps its own line endings, nothing is written unless every hunk applies). Renames, mode changes and binary patches go
        /// through `git apply` with core.autocrlf off, because git for Windows would otherwise turn LF files into CRLF.</summary>
        static string ApplyUnified(string diff, ToolStep step, string sessionId, CancellationToken ct)
        {
            if (Regex.IsMatch(diff, @"^(rename from |rename to |copy from |old mode |new mode |GIT binary patch|Binary files )", RegexOptions.Multiline)) return ApplyWithGit(diff, step, sessionId);
            var lines = diff.Split('\n');
            var plans = new List<Tuple<string, string, string, string>>();
            int i = 0;
            while (i < lines.Length)
            {
                if (!(lines[i].StartsWith("--- ") && i + 1 < lines.Length && lines[i + 1].StartsWith("+++ "))) { i++; continue; }
                string oldP = DiffPath(lines[i].Substring(4)), newP = DiffPath(lines[i + 1].Substring(4));
                i += 2;
                bool isNew = oldP == "/dev/null", isDel = newP == "/dev/null";
                string rel = isDel ? oldP : newP, full = Resolve(rel);
                string before = File.Exists(full) ? File.ReadAllText(full) : null;
                if (!isNew && before == null) return "Error: apply_patch: file not found: " + rel;
                string content = (before ?? "").Replace("\r\n", "\n");
                var added = new List<string>();
                while (i < lines.Length && !(lines[i].StartsWith("--- ") && i + 1 < lines.Length && lines[i + 1].StartsWith("+++ ")) && !lines[i].StartsWith("diff --git "))
                {
                    if (!lines[i].StartsWith("@@")) { i++; continue; }
                    i++;
                    var oldH = new List<string>(); var newH = new List<string>();
                    while (i < lines.Length && !lines[i].StartsWith("@@") && !lines[i].StartsWith("diff --git ") && !(lines[i].StartsWith("--- ") && i + 1 < lines.Length && lines[i + 1].StartsWith("+++ ")))
                    {
                        string h = lines[i];
                        if (h.StartsWith("-")) oldH.Add(h.Substring(1));
                        else if (h.StartsWith("+")) newH.Add(h.Substring(1));
                        else if (h.StartsWith(" ")) { oldH.Add(h.Substring(1)); newH.Add(h.Substring(1)); }
                        else if (h.Length == 0 && i < lines.Length - 1) { oldH.Add(""); newH.Add(""); }
                        i++;
                    }
                    if (isNew) { added.AddRange(newH); continue; }
                    if (oldH.Count == 0) continue;
                    var m = SmartReplace(content, string.Join("\n", oldH), string.Join("\n", newH));
                    if (m.Count == 0) return "Error: apply_patch hunk not found in " + System.IO.Path.GetFileName(full) + ":\n" + string.Join("\n", oldH.Take(4));
                    if (m.Count > 1) return "Error: apply_patch hunk matched " + m.Count + " locations in " + System.IO.Path.GetFileName(full) + "; add more context lines.";
                    content = m.Content;
                }
                if (isNew) content = string.Join("\n", added) + (added.Count > 0 ? "\n" : "");
                plans.Add(Tuple.Create(rel, full, isNew ? null : before, isDel ? null : content));
            }
            if (plans.Count == 0) return "Error: no file changes found in the patch (expected *** Begin Patch or --- a/file / +++ b/file headers).";
            CommitPlans(plans, step, sessionId, new List<string>(), new List<string>(), new List<string>());
            return "✅ Applied unified diff cleanly in " + Resolve(".");
        }

        static string DiffPath(string raw)
        {
            string p = raw.Trim().Split('\t')[0].Trim().Trim('"');
            if (p.StartsWith("a/") || p.StartsWith("b/")) p = p.Substring(2);
            return p;
        }

        /// <summary>`git apply --whitespace=nowarn` with core.autocrlf off (works outside a repository too), a checkpoint per file.</summary>
        static string ApplyWithGit(string diff, ToolStep step, string sessionId)
        {
            string root = Resolve(".");
            var targets = PatchTargets(diff).Select(rel => Tuple.Create(rel, Resolve(rel))).ToList();
            foreach (var t in targets) { Guard(t.Item2); Fresh(t.Item2); }
            var before = targets.ToDictionary(t => t.Item2, t => File.Exists(t.Item2) ? File.ReadAllText(t.Item2) : null, StringComparer.OrdinalIgnoreCase);
            string tmp = System.IO.Path.Combine(System.IO.Path.GetTempPath(), "microcode_patch_" + Guid.NewGuid().ToString("N") + ".diff");
            try
            {
                File.WriteAllText(tmp, diff.EndsWith("\n") ? diff : diff + "\n", new UTF8Encoding(false));
                int code; string output = RunGit(root, "-c core.autocrlf=false apply --whitespace=nowarn \"" + tmp + "\"", out code);
                if (code != 0) return "Error: git apply failed (exit " + code + "): " + output;
            }
            finally { try { File.Delete(tmp); } catch (IOException) { } }
            for (int i = 0; i < targets.Count; i++)
            {
                var t = targets[i];
                var s = FileStep(step, i, t.Item1, t.Item2);
                string b = before[t.Item2];
                bool exists = File.Exists(t.Item2);
                Checkpoint(s, sessionId, t.Item2, b);
                string after = exists ? File.ReadAllText(t.Item2) : "";
                if (exists) SaveAfter(s, sessionId, after);
                Diff(b ?? "", after, s);
                if (exists) Reload(t.Item2, after.Replace("\r\n", "\n"));
                s.Result = (!exists ? "Deleted " : b == null ? "Created " : "Edited ") + t.Item1 + " (+" + s.Added + " -" + s.Removed + ")";
            }
            if (!InIsolation && Application.Current != null) Application.Current.Dispatcher.BeginInvoke(new Action(() => AppState.Shared.RefreshFileTree()));
            return "✅ Applied unified diff cleanly in " + root;
        }

        static string RunGit(string cwd, string args, out int code)
        {
            code = -1;
            try
            {
                var psi = new ProcessStartInfo("git", args) { WorkingDirectory = cwd, UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true, RedirectStandardInput = true, StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8 };
                using (var p = Process.Start(psi))
                {
                    try { p.StandardInput.Close(); } catch (IOException) { }
                    var o = p.StandardOutput.ReadToEndAsync(); var e = p.StandardError.ReadToEndAsync();
                    if (!p.WaitForExit(60000)) { try { p.Kill(); } catch (InvalidOperationException) { } return "git timed out after 60s"; }
                    p.WaitForExit();
                    code = p.ExitCode;
                    return (o.Result + e.Result).TrimEnd();
                }
            }
            catch (System.ComponentModel.Win32Exception ex) { return "git is not available: " + ex.Message; }
        }

        // ── web_fetch ──────────────────────────────────────────────────────────
        static readonly HttpClient FetchHttp = new HttpClient(new HttpClientHandler { AllowAutoRedirect = false, AutomaticDecompression = System.Net.DecompressionMethods.GZip | System.Net.DecompressionMethods.Deflate }) { Timeout = TimeSpan.FromSeconds(60) };

        /// <summary>WebFetchTool.rejectionReason: http(s) only, no cloud-metadata / link-local hosts, not MicroCode's own internal services.</summary>
        public static string FetchRejection(Uri url)
        {
            string scheme = url.Scheme.ToLowerInvariant();
            if (scheme != "http" && scheme != "https") return "only http(s) URLs are allowed";
            string host = (url.Host ?? "").ToLowerInvariant().Trim('[', ']');
            if (host.Length == 0) return "URL has no host";
            var blocked = new HashSet<string> { "metadata.google.internal", "metadata", "instance-data", "0.0.0.0", "::", "fd00:ec2::254" };
            if (blocked.Contains(host) || host.StartsWith("169.254.") || host.StartsWith("fe80:")) return "link-local / cloud metadata addresses are blocked";
            System.Net.IPAddress parsedIp;
            bool loopback = host == "localhost" || host == "::1" || host.StartsWith("127.") || host.EndsWith(".localhost")
                || host.StartsWith("::ffff:127.")
                || (System.Net.IPAddress.TryParse(host, out parsedIp) && System.Net.IPAddress.IsLoopback(parsedIp));
            if (loopback)
            {
                int port = url.Port;
                bool isInternalPort = port == LocalBridge.Port
                    || port == PhoneCompanionService.Shared.ListeningPort
                    || (port >= 8470 && port <= 8515)
                    || (SubscriptionGateway.Running && port == SubscriptionGateway.Port)
                    || port == PnsOrchestrator.DefaultDaemonPort
                    || port == PnsOrchestrator.CurrentDaemonPort
                    || port == 11434
                    || port == 11436
                    || port == 20128;
                if (isInternalPort) return "MicroCode's internal local services are not reachable from agent tools";
            }
            return null;
        }

        static string WebFetch(string raw, CancellationToken ct)
        {
            Uri url;
            if (!Uri.TryCreate((raw ?? "").Trim(), UriKind.Absolute, out url)) return "Error: valid url is required";
            for (int hop = 0; hop < 10; hop++)
            {
                string why = FetchRejection(url);
                if (why != null) return "Error: web_fetch refused '" + (raw.Length > 200 ? raw.Substring(0, 200) : raw) + "': " + why;
                try
                {
                    using (var req = new HttpRequestMessage(HttpMethod.Get, url))
                    {
                        req.Headers.TryAddWithoutValidation("User-Agent", DotminiNet.UserAgent);
                        using (var resp = FetchHttp.SendAsync(req, ct).GetAwaiter().GetResult())
                        {
                            int st = (int)resp.StatusCode;
                            if (st >= 300 && st < 400 && resp.Headers.Location != null) { url = new Uri(url, resp.Headers.Location); continue; }
                            string body = resp.Content.ReadAsStringAsync().GetAwaiter().GetResult();
                            return body.Length > 500000 ? body.Substring(0, 500000) + "\n... (truncated at 500K chars)" : body;
                        }
                    }
                }
                catch (HttpRequestException ex) { return "Error: " + (ex.InnerException != null ? ex.InnerException.Message : ex.Message); }
                catch (TaskCanceledException) { ct.ThrowIfCancellationRequested(); return "Error: the request timed out."; }
            }
            return "Error: too many redirects";
        }

        // ── web_search ─────────────────────────────────────────────────────────
        static string WebSearch(string rawQuery, int maxResults, CancellationToken ct)
        {
            string query = (rawQuery ?? "").Trim();
            if (query.Length == 0) return "Error: query is required";
            int limit = Math.Max(1, Math.Min(15, maxResults));
            var hits = SearchDuckDuckGo("https://html.duckduckgo.com/html/?q=" + Uri.EscapeDataString(query) + "&kl=wt-wt",
                @"<a[^>]*class=""[^""]*result__a[^""]*""[^>]*href=""([^""]+)""[^>]*>([\s\S]*?)</a>",
                @"<(?:a|div)[^>]*class=""[^""]*result__snippet[^""]*""[^>]*>([\s\S]*?)</(?:a|div)>", limit, ct);
            if (hits.Count == 0)
            {
                hits = SearchDuckDuckGo("https://lite.duckduckgo.com/lite/?q=" + Uri.EscapeDataString(query),
                    @"<a[^>]*class=['""]result-link['""][^>]*href=['""]([^'""]+)['""][^>]*>([\s\S]*?)</a>",
                    @"<td[^>]*class=['""]result-snippet['""][^>]*>([\s\S]*?)</td>", limit, ct);
            }
            if (hits.Count == 0) hits = SearchWikipediaFallback(query, Math.Min(limit, 6), ct);
            if (hits.Count == 0) return "No web search results found for: \"" + query + "\". Try simpler keywords or fetch a known URL with web_fetch.";
            var sb = new StringBuilder();
            sb.AppendLine("Web search results for \"" + query + "\" (" + hits.Count + " results):");
            for (int i = 0; i < hits.Count && i < limit; i++)
            {
                sb.AppendLine();
                sb.AppendLine((i + 1) + ". " + hits[i].Item1);
                sb.AppendLine("   URL: " + hits[i].Item2);
                if (!string.IsNullOrEmpty(hits[i].Item3)) sb.AppendLine("   Snippet: " + hits[i].Item3);
            }
            return sb.ToString();
        }

        static List<Tuple<string, string, string>> SearchDuckDuckGo(string endpoint, string titlePat, string snipPat, int limit, CancellationToken ct)
        {
            var results = new List<Tuple<string, string, string>>();
            try
            {
                using (var req = new HttpRequestMessage(HttpMethod.Get, endpoint))
                {
                    req.Headers.TryAddWithoutValidation("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36");
                    req.Headers.TryAddWithoutValidation("Accept-Language", "th-TH,th;q=0.9,en-US;q=0.8,en;q=0.7");
                    using (var resp = FetchHttp.SendAsync(req, ct).GetAwaiter().GetResult())
                    {
                        if ((int)resp.StatusCode != 200) return results;
                        string html = resp.Content.ReadAsStringAsync().GetAwaiter().GetResult();
                        var tm = Regex.Matches(html, titlePat, RegexOptions.IgnoreCase);
                        var sm = Regex.Matches(html, snipPat, RegexOptions.IgnoreCase);
                        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                        for (int i = 0; i < tm.Count && results.Count < limit; i++)
                        {
                            string href = ResolveDdgLink(DecodeHtml(tm[i].Groups[1].Value));
                            if (string.IsNullOrEmpty(href) || !href.StartsWith("http", StringComparison.OrdinalIgnoreCase) || !seen.Add(href)) continue;
                            string title = StripHtml(tm[i].Groups[2].Value);
                            if (string.IsNullOrEmpty(title)) continue;
                            string snip = i < sm.Count ? StripHtml(sm[i].Groups[1].Value) : "";
                            results.Add(Tuple.Create(title, href, snip));
                        }
                    }
                }
            }
            catch { }
            return results;
        }

        static List<Tuple<string, string, string>> SearchWikipediaFallback(string query, int limit, CancellationToken ct)
        {
            var results = new List<Tuple<string, string, string>>();
            try
            {
                bool hasThai = false;
                for (int i = 0; i < query.Length; i++) if (query[i] >= '\u0E00' && query[i] <= '\u0E7F') { hasThai = true; break; }
                string lang = hasThai ? "th" : "en";
                string ep = "https://" + lang + ".wikipedia.org/w/api.php?action=query&list=search&srsearch=" + Uri.EscapeDataString(query) + "&srlimit=" + limit + "&format=json";
                using (var req = new HttpRequestMessage(HttpMethod.Get, ep))
                {
                    req.Headers.TryAddWithoutValidation("User-Agent", DotminiNet.UserAgent);
                    using (var resp = FetchHttp.SendAsync(req, ct).GetAwaiter().GetResult())
                    {
                        if ((int)resp.StatusCode != 200) return results;
                        var root = DJ.Obj(resp.Content.ReadAsStringAsync().GetAwaiter().GetResult());
                        var qObj = DJ.Child(root, "query");
                        var arr = DJ.Arr(qObj, "search");
                        if (arr == null) return results;
                        for (int i = 0; i < arr.Count && results.Count < limit; i++)
                        {
                            var item = arr[i] as Dictionary<string, object>;
                            string title = DJ.Str(item, "title");
                            if (string.IsNullOrEmpty(title)) continue;
                            string pageUrl = "https://" + lang + ".wikipedia.org/wiki/" + Uri.EscapeDataString(title.Replace(' ', '_'));
                            string snip = StripHtml(DJ.Str(item, "snippet") ?? "");
                            results.Add(Tuple.Create(title, pageUrl, snip));
                        }
                    }
                }
            }
            catch { }
            return results;
        }

        static string ResolveDdgLink(string href)
        {
            string s = (href ?? "").Trim();
            if (s.StartsWith("//")) s = "https:" + s;
            int idx = s.IndexOf("uddg=", StringComparison.OrdinalIgnoreCase);
            if (idx >= 0)
            {
                string sub = s.Substring(idx + 5);
                int amp = sub.IndexOf('&');
                if (amp >= 0) sub = sub.Substring(0, amp);
                try { return Uri.UnescapeDataString(sub); } catch { }
            }
            return s;
        }

        static string StripHtml(string raw)
        {
            string s = Regex.Replace(raw ?? "", "<[^>]+>", " ");
            return Regex.Replace(DecodeHtml(s), @"\s+", " ").Trim();
        }

        static string DecodeHtml(string s)
        {
            if (string.IsNullOrEmpty(s)) return "";
            return s.Replace("&amp;", "&").Replace("&quot;", "\"").Replace("&#39;", "'").Replace("&#x27;", "'")
                .Replace("&apos;", "'").Replace("&lt;", "<").Replace("&gt;", ">").Replace("&nbsp;", " ");
        }

        // ── find_symbol ────────────────────────────────────────────────────────
        static readonly HashSet<string> CodeExt = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { ".swift", ".cs", ".py", ".js", ".jsx", ".ts", ".tsx", ".go", ".rs", ".java", ".kt", ".kts", ".c", ".h", ".cpp", ".hpp", ".cc", ".m", ".mm", ".rb", ".php", ".scala", ".dart", ".lua", ".jl", ".r", ".vue", ".svelte", ".fs", ".vb", ".ex", ".exs", ".zig" };

        /// <summary>Declarations ranked above references: keyword declarations (func / def / class / struct …), `name = function` / arrow
        /// assignments and C-style method signatures count as definitions; other whole-word mentions are references.</summary>
        public static string FindSymbol(string symbol, string type, string root, CancellationToken ct)
        {
            string baseDir = Directory.Exists(root) ? root : System.IO.Path.GetDirectoryName(root);
            string s = Regex.Escape(symbol);
            string kinds;
            switch ((type ?? "all").ToLowerInvariant())
            {
                case "function": kinds = "func|function|def|fn|sub|method"; break;
                case "class": kinds = "class|interface|protocol|trait|record|object|actor"; break;
                case "struct": kinds = "struct"; break;
                case "enum": kinds = "enum"; break;
                default: kinds = "func|function|def|fn|class|struct|enum|interface|protocol|trait|record|type|typealias|module|namespace|object|actor|extension|const|let|var|macro_rules!"; break;
            }
            var decl = new Regex(@"\b(" + kinds + @")\s+" + s + @"\b");
            var assign = new Regex(@"\b" + s + @"\s*[:=]\s*(async\s+)?(function\b|\(|[A-Za-z_]\w*\s*=>)");
            var cMethod = new Regex(@"^\s*(public|private|protected|internal|static|virtual|override|async|final|inline|export|\w+[<>\[\],\s]*)+\s+" + s + @"\s*\([^;]*\)\s*(\{|=>|:|$)");
            var word = new Regex(@"\b" + s + @"\b");
            var defs = new List<string>(); var refs = new List<string>();
            List<Dictionary<string, object>> rustHits;
            if (NativeCoreBridge.TryGrepWorkspace(baseDir, @"\b" + s + @"\b", null, true, true, 400, out rustHits) && rustHits != null)
            {
                foreach (var h in rustHits)
                {
                    ct.ThrowIfCancellationRequested();
                    string relFromBase = (DJ.Str(h, "file") ?? DJ.Str(h, "path") ?? "").Replace('\\', '/');
                    if (string.IsNullOrEmpty(relFromBase) || !CodeExt.Contains(System.IO.Path.GetExtension(relFromBase))) continue;
                    int ln = (int)(DJ.Num(h, "line") ?? 0);
                    string l = DJ.Str(h, "text") ?? "";
                    string rel = Rel(System.IO.Path.GetFullPath(System.IO.Path.Combine(baseDir, relFromBase.Replace('/', '\\'))));
                    string trimmed = l.Trim();
                    string row = rel + ":" + ln + ": " + (trimmed.Length > 200 ? trimmed.Substring(0, 200) + "…" : trimmed);
                    bool isDef = decl.IsMatch(l) || assign.IsMatch(l) || ((type ?? "all") != "class" && (type ?? "all") != "struct" && (type ?? "all") != "enum" && cMethod.IsMatch(l) && !Regex.IsMatch(l, @"^\s*(return|new|await|if|while|for|else)\b"));
                    if (isDef) { if (defs.Count < 50) defs.Add(row); }
                    else if (refs.Count < 150) refs.Add(row);
                }
            }
            else
            {
                foreach (var f in WalkFiles(baseDir, 30000))
                {
                    ct.ThrowIfCancellationRequested();
                    if (!CodeExt.Contains(System.IO.Path.GetExtension(f))) continue;
                    string[] lines;
                    try { if (new FileInfo(f).Length > 1024 * 1024) continue; lines = File.ReadAllLines(f); } catch (IOException) { continue; } catch (UnauthorizedAccessException) { continue; }
                    string rel = Rel(f);
                    for (int i = 0; i < lines.Length; i++)
                    {
                        string l = lines[i];
                        if (!word.IsMatch(l)) continue;
                        string row = rel + ":" + (i + 1) + ": " + (l.Trim().Length > 200 ? l.Trim().Substring(0, 200) + "…" : l.Trim());
                        bool isDef = decl.IsMatch(l) || assign.IsMatch(l) || ((type ?? "all") != "class" && (type ?? "all") != "struct" && (type ?? "all") != "enum" && cMethod.IsMatch(l) && !Regex.IsMatch(l, @"^\s*(return|new|await|if|while|for|else)\b"));
                        if (isDef) { if (defs.Count < 50) defs.Add(row); }
                        else if (refs.Count < 150) refs.Add(row);
                    }
                }
            }
            if (defs.Count == 0 && refs.Count == 0) return "No definitions or references of '" + symbol + "' found.";
            var sb = new StringBuilder();
            sb.Append("## Definitions of `").Append(symbol).Append("` (").Append(defs.Count).Append(")\n");
            sb.Append(defs.Count == 0 ? "(none found)\n" : string.Join("\n", defs) + "\n");
            sb.Append("\n## References (").Append(refs.Count).Append(refs.Count >= 150 ? "+" : "").Append(")\n");
            sb.Append(refs.Count == 0 ? "(none found)\n" : string.Join("\n", refs) + "\n");
            return sb.ToString();
        }

        static string ReplaceFirst(string text, string oldS, string newS) { int i = text.IndexOf(oldS, StringComparison.Ordinal); return text.Substring(0, i) + newS + text.Substring(i + oldS.Length); }

        /// <summary>Merges fresh Machine + User Registry PATH with current process PATH and existing common Windows
        /// developer toolchains (MSYS2/MinGW, CMake, LLVM, Git, Cargo, Node, Python, dotnet, Scoop, WinGet, Choco)
        /// so newly installed compilers/DLLs work immediately without restarting MicroCode or running PowerShell PATH hacks.</summary>
        public static string BuildWindowsShellPath()
        {
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var dirs = new List<string>();
            Action<string> addList = raw =>
            {
                if (string.IsNullOrWhiteSpace(raw)) return;
                foreach (var part in raw.Split(';'))
                {
                    string d = (part ?? "").Trim().Trim('"');
                    if (d.Length > 0 && seen.Add(d)) dirs.Add(d);
                }
            };
            Action<string> addIfExists = dir =>
            {
                if (string.IsNullOrWhiteSpace(dir)) return;
                try { if (Directory.Exists(dir) && seen.Add(dir)) dirs.Add(dir); } catch { }
            };
            try { addList(Environment.GetEnvironmentVariable("Path", EnvironmentVariableTarget.Machine)); } catch { }
            try { addList(Environment.GetEnvironmentVariable("Path", EnvironmentVariableTarget.User)); } catch { }
            try { addList(Environment.GetEnvironmentVariable("PATH")); } catch { }

            string profile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile) ?? "";
            string localApp = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData) ?? "";
            string appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData) ?? "";
            string progFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles) ?? @"C:\Program Files";
            string progX86 = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFilesX86) ?? @"C:\Program Files (x86)";

            string[] commonBins = {
                @"C:\msys64\ucrt64\bin",
                @"C:\msys64\mingw64\bin",
                @"C:\msys64\clang64\bin",
                @"C:\msys64\usr\bin",
                @"C:\mingw64\bin",
                @"C:\mingw32\bin",
                @"C:\TDM-GCC-64\bin",
                System.IO.Path.Combine(progFiles, @"CMake\bin"),
                System.IO.Path.Combine(progFiles, @"LLVM\bin"),
                System.IO.Path.Combine(progFiles, @"Git\cmd"),
                System.IO.Path.Combine(progFiles, @"Git\usr\bin"),
                System.IO.Path.Combine(progFiles, "nodejs"),
                System.IO.Path.Combine(progFiles, "dotnet"),
                System.IO.Path.Combine(progFiles, @"Go\bin"),
                System.IO.Path.Combine(progX86, @"CMake\bin"),
                @"C:\ProgramData\chocolatey\bin",
                profile.Length > 0 ? System.IO.Path.Combine(profile, @".cargo\bin") : null,
                profile.Length > 0 ? System.IO.Path.Combine(profile, @".dotnet\tools") : null,
                profile.Length > 0 ? System.IO.Path.Combine(profile, @"scoop\shims") : null,
                profile.Length > 0 ? System.IO.Path.Combine(profile, @"go\bin") : null,
                localApp.Length > 0 ? System.IO.Path.Combine(localApp, @"Microsoft\WinGet\Links") : null,
                appData.Length > 0 ? System.IO.Path.Combine(appData, "npm") : null
            };
            foreach (var d in commonBins) addIfExists(d);

            // Auto-discover WinLibs / MSYS2 / Python installations under LocalAppData\Programs\Python or WinGet packages
            if (localApp.Length > 0)
            {
                try
                {
                    string pyRoot = System.IO.Path.Combine(localApp, @"Programs\Python");
                    if (Directory.Exists(pyRoot))
                        foreach (var sub in Directory.GetDirectories(pyRoot, "Python3*").OrderByDescending(x => x))
                        {
                            addIfExists(sub);
                            addIfExists(System.IO.Path.Combine(sub, "Scripts"));
                        }
                }
                catch { }
            }
            return string.Join(";", dirs);
        }

        /// <summary>File freshness guard: refuse an edit computed from a copy that changed on disk after the agent read it.</summary>
        static void Fresh(string full)
        {
            string stale = FileFreshness.StaleReason(full);
            if (stale != null) throw new Exception(stale);
        }

        /// <summary>Scope Lock & Protected Files Guard.</summary>
        static void Guard(string full)
        {
            var iso = Isolated.Value;
            string reason;
            if (iso != null)
            {
                // an isolated copy follows the Scope Lock of the real file it mirrors
                string rel = full.Length > iso.Root.Length ? full.Substring(iso.Root.Length).TrimStart('\\') : "";
                reason = iso.Workspace == null ? null : ScopeLock.BlockedIn(iso.Workspace, System.IO.Path.Combine(iso.Workspace, rel));
            }
            else reason = ScopeLock.Blocked(full);
            if (reason != null) throw new Exception(reason);
        }

        static void Reload(string f, string content)
        {
            if (InIsolation || Application.Current == null) return; // isolated copies are never open in the editor
            Application.Current.Dispatcher.BeginInvoke(new Action(() =>
            {
                var st = AppState.Shared;
                var open = st.OpenFiles.FirstOrDefault(o => string.Equals(o.Path, f, StringComparison.OrdinalIgnoreCase));
                if (open != null && !open.IsUnsaved) { open.Content = content.Replace("\r\n", "\n"); st.Notify("files"); }
                st.RefreshFileTree();
            }));
        }

        /// <summary>computeDiffLineStats: counted-set line diff → +added −removed.</summary>
        static void Diff(string before, string after, ToolStep step)
        {
            // same line model as Differ (a trailing newline does not make an extra line), so the row and the card agree
            string b0 = before.Replace("\r\n", "\n").TrimEnd('\n'), a0 = after.Replace("\r\n", "\n").TrimEnd('\n');
            var oldLines = b0.Length == 0 ? new string[0] : b0.Split('\n');
            var newLines = a0.Length == 0 ? new string[0] : a0.Split('\n');
            var bag = new Dictionary<string, int>();
            foreach (var l in oldLines) { int c; bag.TryGetValue(l, out c); bag[l] = c + 1; }
            int added = 0;
            foreach (var l in newLines) { int c; if (bag.TryGetValue(l, out c) && c > 0) bag[l] = c - 1; else added++; }
            int removed = bag.Values.Sum();
            if (added == 0 && removed == 0 && before != after) { added = Math.Max(1, newLines.Length); removed = Math.Max(1, oldLines.Length); }
            step.Added = added; step.Removed = removed;
        }

        // ── checkpoints (Restore Checkpoint) ───────────────────────────────────
        static string CheckpointDir(string sessionId) { return System.IO.Path.Combine(Defaults.Dir, "checkpoints", sessionId ?? "default"); }

        static void Checkpoint(ToolStep step, string sessionId, string file, string before)
        {
            step.Path = file;
            if (InIsolation) return; // a disposable copy needs no restore point
            try
            {
                string dir = CheckpointDir(sessionId);
                Directory.CreateDirectory(dir);
                string cp = System.IO.Path.Combine(dir, Guid.NewGuid().ToString("N") + ".txt");
                File.WriteAllText(cp, before ?? "", new UTF8Encoding(false));
                step.Checkpoint = cp;
                step.Existed = before != null;
            }
            catch { }
        }

        static void SaveAfter(ToolStep step, string sessionId, string written)
        {
            if (InIsolation) return;
            try
            {
                string dir = CheckpointDir(sessionId);
                Directory.CreateDirectory(dir);
                string cp = System.IO.Path.Combine(dir, Guid.NewGuid().ToString("N") + ".after.txt");
                File.WriteAllText(cp, written ?? "", new UTF8Encoding(false));
                step.After = cp;
            }
            catch { }
        }

        public static string ReadSnapshot(string path) { try { return path != null && File.Exists(path) ? File.ReadAllText(path) : null; } catch { return null; } }

        static void Touch(string path)
        {
            var open = AppState.Shared.OpenFiles.FirstOrDefault(o => string.Equals(o.Path, path, StringComparison.OrdinalIgnoreCase));
            if (open != null && File.Exists(path)) { open.Content = File.ReadAllText(path).Replace("\r\n", "\n"); open.IsUnsaved = false; }
        }

        /// <summary>Restores every file edited by these steps (newest first). Returns how many files were restored.</summary>
        public static int Revert(IEnumerable<ToolStep> steps)
        {
            int n = 0;
            foreach (var s in steps.Reverse())
            {
                if (s.Reverted || string.IsNullOrEmpty(s.Checkpoint) || string.IsNullOrEmpty(s.Path) || !File.Exists(s.Checkpoint)) continue;
                try
                {
                    if (!s.Existed) { if (File.Exists(s.Path)) File.Delete(s.Path); }
                    else File.WriteAllText(s.Path, File.ReadAllText(s.Checkpoint), new UTF8Encoding(false));
                    s.Reverted = true;
                    n++;
                    Touch(s.Path);
                }
                catch { }
            }
            if (n > 0) { AppState.Shared.Notify("files"); AppState.Shared.RefreshFileTree(); }
            return n;
        }

        /// <summary>Diff card Revert: put one file back to how it was before this turn's first edit to it.</summary>
        public static bool RevertFile(List<ToolStep> turnSteps, string path)
        {
            var edits = turnSteps.Where(s => string.Equals(s.Path, path, StringComparison.OrdinalIgnoreCase) && !string.IsNullOrEmpty(s.Checkpoint)).ToList();
            if (edits.Count == 0) return false;
            var first = edits[0];
            try
            {
                if (!first.Existed) { if (File.Exists(path)) File.Delete(path); }
                else File.WriteAllText(path, File.ReadAllText(first.Checkpoint), new UTF8Encoding(false));
                foreach (var e in edits) e.Reverted = true;
                Touch(path);
                AppState.Shared.Notify("files"); AppState.Shared.RefreshFileTree();
                return true;
            }
            catch { return false; }
        }

        /// <summary>Diff card Restore: apply this turn's final version of the file again.</summary>
        public static bool ReapplyFile(List<ToolStep> turnSteps, string path)
        {
            var edits = turnSteps.Where(s => string.Equals(s.Path, path, StringComparison.OrdinalIgnoreCase) && !string.IsNullOrEmpty(s.After)).ToList();
            if (edits.Count == 0) return false;
            string content = ReadSnapshot(edits[edits.Count - 1].After);
            if (content == null) return false;
            try
            {
                Directory.CreateDirectory(System.IO.Path.GetDirectoryName(path));
                File.WriteAllText(path, content, new UTF8Encoding(false));
                foreach (var e in turnSteps.Where(s => string.Equals(s.Path, path, StringComparison.OrdinalIgnoreCase))) e.Reverted = false;
                Touch(path);
                AppState.Shared.Notify("files"); AppState.Shared.RefreshFileTree();
                return true;
            }
            catch { return false; }
        }
    }

    /// <summary>Scope Lock & Protected Files Guard (scopeLockMenuPill): locked files, strict @mention scope, core config protection.</summary>
    public static class ScopeLock
    {
        static string Ws { get { return AppState.Shared.WorkspaceFolder ?? ""; } }
        static string Key(string k) { return "scope_" + k + "_" + Ws.ToLowerInvariant(); }
        public static List<string> Locked { get { return Defaults.List(Key("locked")); } }
        public static bool IsLocked(string path) { return path != null && Locked.Any(p => string.Equals(p, path, StringComparison.OrdinalIgnoreCase)); }
        public static void Toggle(string path)
        {
            var l = Locked;
            if (IsLocked(path)) l.RemoveAll(p => string.Equals(p, path, StringComparison.OrdinalIgnoreCase)); else l.Add(path);
            Defaults.Set(Key("locked"), new System.Collections.ArrayList(l));
        }
        public static bool Strict { get { return Defaults.Bool(Key("strict"), false); } set { Defaults.Set(Key("strict"), value); } }
        public static bool CoreConfigs { get { return Defaults.Bool(Key("core"), false); } set { Defaults.Set(Key("core"), value); } }
        /// <summary>Files @mentioned in the current request (Strict Scope allows edits only to these).</summary>
        public static HashSet<string> Mentioned = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        static readonly string[] Core = { ".env", "package.json", "package-lock.json", "cargo.toml", "cargo.lock", "pyproject.toml", "requirements.txt", "go.mod", "pom.xml", "build.gradle", "dockerfile", ".gitignore" };
        public static int ActiveCount { get { return Locked.Count + (Strict ? 1 : 0) + (CoreConfigs ? 1 : 0); } }

        public static string Blocked(string full)
        {
            if (IsLocked(full)) return "Error: " + System.IO.Path.GetFileName(full) + " is locked by Scope Lock (protected from AI edits). Ask the user to unlock it.";
            string nm = System.IO.Path.GetFileName(full).ToLowerInvariant();
            if (CoreConfigs && (Core.Contains(nm) || nm.StartsWith(".env"))) return "Error: " + nm + " is a protected core config (Scope Lock → Lock Core Configs).";
            if (Strict && !Mentioned.Contains(full)) return "Error: Strict Scope is on — only @mentioned files may be edited. " + System.IO.Path.GetFileName(full) + " was not mentioned.";
            return null;
        }

        /// <summary>Scope Lock for a write into <paramref name="workspace"/> outside a chat turn (Consensus apply, PNS merges, isolated copies):
        /// locked files and core configs of that workspace. Strict Scope is about the @mentions of a chat request and does not apply here.</summary>
        public static string BlockedIn(string workspace, string full)
        {
            string key = (workspace ?? "").ToLowerInvariant();
            if (Defaults.List("scope_locked_" + key).Any(p => string.Equals(p, full, StringComparison.OrdinalIgnoreCase)))
                return "Error: " + System.IO.Path.GetFileName(full) + " is locked by Scope Lock (protected from AI edits). Ask the user to unlock it.";
            string nm = System.IO.Path.GetFileName(full).ToLowerInvariant();
            if (Defaults.Bool("scope_core_" + key, false) && (Core.Contains(nm) || nm.StartsWith(".env"))) return "Error: " + nm + " is a protected core config (Scope Lock → Lock Core Configs).";
            return null;
        }
    }
}
