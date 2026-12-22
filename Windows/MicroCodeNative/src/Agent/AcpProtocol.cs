// ACP (Agent Client Protocol v1) building blocks — port of MicroCode/Services/AgentCore/ACPProtocol.swift:
// the 13 agent kinds, JSON-RPC 2.0 request builders, session/update + request_permission parsing, session setup
// (models / modes / configOptions / commands), vendor headless CLI stream parsers, the byte-level NDJSON splitter,
// PATH resolution for agent CLIs on Windows (registry PATH + npm global dir + `where`), ACP adapter resolution,
// the live model registry, and process infrastructure (Job Objects so a whole agent tree dies with its session).
using System;
using System.Collections;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using MicroCode.Core;

namespace MicroCode.Views
{
    // ── Agent kinds (ACPAgentType) ───────────────────────────────────────────

    /// <summary>One of the 13 agent kinds macOS knows (ACPAgentType). Raw = Swift case name, EngineId = discovery / model id,
    /// Alias = the short id used by `/acp &lt;id&gt;` and earlier Windows builds.</summary>
    public class AcpAgentKind
    {
        public string Raw = "", EngineId = "", Alias = "", DisplayName = "", DefaultCommand = "", BrandColor = "#8E8E93";
        /// <summary>Only Claude Code accepts `--effort &lt;level&gt;`; every other kind has it stripped from its arguments.</summary>
        public bool SupportsEffortFlag;

        public AcpAgentKind(string raw, string engineId, string alias, string name, string cmd, string color)
        {
            Raw = raw; EngineId = engineId; Alias = alias; DisplayName = name; DefaultCommand = cmd; BrandColor = color;
            SupportsEffortFlag = raw == "claudeCode";
        }
    }

    public static class AcpAgentKinds
    {
        public static readonly AcpAgentKind ClaudeCode = new AcpAgentKind("claudeCode", "claude_code", "claude", "Claude Code", "claude", "#D97757");
        public static readonly AcpAgentKind Agy = new AcpAgentKind("agy", "agy", "agy", "Antigravity (AGY)", "agy", "#4285F4");
        public static readonly AcpAgentKind OpenCode = new AcpAgentKind("openCode", "opencode", "opencode", "OpenCode", "opencode", "#E05A47");
        public static readonly AcpAgentKind Codex = new AcpAgentKind("codexEngine", "codex", "codex", "OpenAI Codex", "codex", "#10A37F");
        public static readonly AcpAgentKind GeminiCli = new AcpAgentKind("geminiCLI", "gemini_cli", "gemini", "Google Gemini CLI", "gemini", "#4796E3");
        public static readonly AcpAgentKind Cursor = new AcpAgentKind("cursorAgent", "cursor", "cursor", "Cursor Agent", "cursor-agent", "#F5F5F7");
        public static readonly AcpAgentKind Copilot = new AcpAgentKind("githubCopilot", "copilot", "copilot", "GitHub Copilot CLI", "copilot", "#6E40C9");
        public static readonly AcpAgentKind Goose = new AcpAgentKind("goose", "goose", "goose", "Block Goose", "goose", "#FF6B00");
        public static readonly AcpAgentKind Cline = new AcpAgentKind("cline", "cline", "cline", "Cline CLI", "cline", "#9B72CB");
        public static readonly AcpAgentKind Qwen = new AcpAgentKind("qwenCode", "qwen", "qwen", "Qwen Code", "qwen", "#615CED");
        public static readonly AcpAgentKind Aider = new AcpAgentKind("aider", "aider", "aider", "Aider", "aider", "#00D084");
        public static readonly AcpAgentKind Zed = new AcpAgentKind("zedEngine", "zed", "zed", "Zed / ZCode", "zed", "#007ACC");
        public static readonly AcpAgentKind Custom = new AcpAgentKind("custom", "custom", "custom", "Custom Agent", "", "#8E8E93");

        /// <summary>All kinds in the Swift declaration order.</summary>
        public static readonly List<AcpAgentKind> All = new List<AcpAgentKind> { ClaudeCode, Agy, OpenCode, Codex, GeminiCli, Cursor, Copilot, Goose, Cline, Qwen, Aider, Zed, Custom };

        /// <summary>Accepts the alias (`claude`), engine id (`claude_code`) or Swift raw value (`claudeCode`), case-insensitively.</summary>
        public static AcpAgentKind Find(string id)
        {
            if (string.IsNullOrWhiteSpace(id)) return null;
            string s = id.Trim();
            foreach (var k in All)
                if (string.Equals(k.Alias, s, StringComparison.OrdinalIgnoreCase) || string.Equals(k.EngineId, s, StringComparison.OrdinalIgnoreCase) || string.Equals(k.Raw, s, StringComparison.OrdinalIgnoreCase))
                    return k;
            return null;
        }
    }

    // ── Events (ACPStreamEvent) ──────────────────────────────────────────────

    public class AcpToolDiff
    {
        public string Path = "", OldText, NewText = "";
        public string Summary
        {
            get
            {
                int newLines = string.IsNullOrEmpty(NewText) ? 0 : NewText.Split('\n').Length;
                if (OldText == null) return "Created " + Path + " (" + newLines + " lines)";
                int oldLines = OldText.Length == 0 ? 0 : OldText.Split('\n').Length;
                return "Edited " + Path + " (" + oldLines + " → " + newLines + " lines)";
            }
        }
    }

    public class AcpPermissionOption
    {
        public string OptionId = "", Name = "", Kind = "";
    }

    public class AcpPermissionRequest
    {
        /// <summary>Per-process key "&lt;rpcId&gt;@&lt;generationPrefix&gt;" for ACP requests.</summary>
        public string Id = "";
        public string Tool = "", FilePath, OldContent, NewContent, Command, Description = "", Kind;
        /// <summary>null = pending, true = approved, false = rejected / cancelled.</summary>
        public bool? IsApproved;
        public List<AcpPermissionOption> Options = new List<AcpPermissionOption>();

        public bool IsReadOnly
        {
            get
            {
                if (string.IsNullOrEmpty(Kind)) return false;
                string k = Kind.ToLowerInvariant();
                return k == "read" || k == "search" || k == "think" || k == "fetch";
            }
        }

        /// <summary>Picks the agent-defined optionId for the user's decision (never a hard-coded guess when options exist).</summary>
        public string OptionIdFor(bool approved)
        {
            string[] preferred = approved ? new[] { "allow_once", "allow_always" } : new[] { "reject_once", "reject_always" };
            foreach (var kind in preferred)
            {
                var m = Options.FirstOrDefault(o => o.Kind == kind);
                if (m != null) return m.OptionId;
            }
            string prefix = approved ? "allow" : "reject";
            var p = Options.FirstOrDefault(o => o.Kind.StartsWith(prefix, StringComparison.Ordinal));
            return p != null ? p.OptionId : null;
        }
    }

    public class AcpUsage
    {
        public int Used, Size;
        public double? CostAmount;
        public string CostCurrency;
        public double FractionUsed { get { return Size > 0 ? (double)Used / Size : 0; } }
        public string Summary
        {
            get
            {
                string text = "Context " + Used.ToString("N0", CultureInfo.InvariantCulture) + " / " + Size.ToString("N0", CultureInfo.InvariantCulture) + " tokens (" + (int)Math.Round(FractionUsed * 100) + "%)";
                if (CostAmount.HasValue && CostCurrency != null) text += " · " + CostCurrency + " " + CostAmount.Value.ToString("0.0000", CultureInfo.InvariantCulture);
                return text;
            }
        }
    }

    public class AcpSessionModel { public string Id = "", Name = "", Description; }
    public class AcpSessionMode { public string Id = "", Name = "", Description; }
    public class AcpConfigChoice { public string Value = "", Name = "", Description, Group; }
    public class AcpCommand { public string Name = "", Description = "", InputHint; }

    public class AcpConfigOption
    {
        public string Id = "", Name = "", Description, Category, Type = "select", CurrentValue;
        public List<AcpConfigChoice> Options = new List<AcpConfigChoice>();
        public bool IsModelSelector { get { return (Category != null && Category.ToLowerInvariant() == "model") || (Category == null && Id.ToLowerInvariant() == "model"); } }
        public bool IsModeSelector { get { return Category != null && Category.ToLowerInvariant() == "mode"; } }
        public AcpConfigOption WithValue(string value)
        {
            return new AcpConfigOption { Id = Id, Name = Name, Description = Description, Category = Category, Type = Type, CurrentValue = value, Options = Options };
        }
    }

    /// <summary>Unified stream event from any external agent. Kind is one of: text, thinking, tool_call, tool_result, permission,
    /// system, progress, error, complete, session_init.</summary>
    public class AcpEvent
    {
        public string Kind = "";
        public string Text = "";
        // tool_call / tool_result
        public string ToolCallId, ToolName, ToolKind;
        public Dictionary<string, object> Input;
        public bool IsError;
        public List<AcpToolDiff> Diffs = new List<AcpToolDiff>();
        // permission
        public AcpPermissionRequest Permission;
        // system
        public string Subtype, SessionTitle, ModeId;
        public AcpUsage Usage;
        public List<AcpCommand> Commands;
        public List<AcpConfigOption> ConfigOptions;
        // progress
        public int Step, Total;
        // complete / session_init
        public string SessionId, Model;
        public double? CostUsd;
        public int? TokensUsed;
        public DateTime Time = DateTime.Now;

        /// <summary>For persistent ACP agents a turn ends with the `session/prompt` response (stopReason) or an error.</summary>
        public bool EndsTurn { get { return Kind == "complete" || Kind == "error"; } }

        public static AcpEvent OfText(string t) { return new AcpEvent { Kind = "text", Text = t ?? "" }; }
        public static AcpEvent OfThinking(string t) { return new AcpEvent { Kind = "thinking", Text = t ?? "" }; }
        public static AcpEvent OfError(string t) { return new AcpEvent { Kind = "error", Text = t ?? "" }; }
        public static AcpEvent OfSystem(string msg, string subtype) { return new AcpEvent { Kind = "system", Text = msg ?? "", Subtype = subtype }; }
        public static AcpEvent OfProgress(string msg, int step, int total) { return new AcpEvent { Kind = "progress", Text = msg ?? "", Step = step, Total = total }; }
        public static AcpEvent OfComplete(string sessionId, string result, int? tokens, string model) { return new AcpEvent { Kind = "complete", SessionId = sessionId, Text = result ?? "", TokensUsed = tokens, Model = model }; }
        public static AcpEvent OfSessionInit(string sessionId, string model) { return new AcpEvent { Kind = "session_init", SessionId = sessionId, Model = model }; }
        public static AcpEvent OfToolCall(string id, string name, Dictionary<string, object> input) { return new AcpEvent { Kind = "tool_call", ToolCallId = id, ToolName = name, Input = input ?? new Dictionary<string, object>() }; }
        public static AcpEvent OfToolResult(string id, string content, bool isError) { return new AcpEvent { Kind = "tool_result", ToolCallId = id, Text = content ?? "", IsError = isError }; }

        /// <summary>Human-readable one-liner for a tool call (ACPToolCall.displaySummary).</summary>
        public string DisplaySummary
        {
            get
            {
                string n = (ToolName ?? "").ToLowerInvariant();
                string path = AcpJson.Str(Input, "file_path") ?? AcpJson.Str(Input, "path") ?? "file";
                if (n == "read" || n == "read_file") return "Reading " + path;
                if (n == "edit" || n == "edit_file") return "Editing " + path;
                if (n == "write" || n == "write_file") return "Writing " + path;
                if (n == "bash")
                {
                    string cmd = AcpJson.Str(Input, "command") ?? "";
                    return "Running: " + (cmd.Length > 60 ? cmd.Substring(0, 57) + "..." : cmd);
                }
                return ToolName ?? "tool";
            }
        }
    }

    public enum AcpPermissionMode { ReviewEach, AutoApproveReads, FullAuto }

    // ── JSON helpers ─────────────────────────────────────────────────────────

    public static class AcpJson
    {
        public static string Str(Dictionary<string, object> o, string k)
        {
            object v;
            if (o == null || !o.TryGetValue(k, out v)) return null;
            return v as string;
        }
        public static Dictionary<string, object> Obj(Dictionary<string, object> o, string k)
        {
            object v;
            return o != null && o.TryGetValue(k, out v) ? v as Dictionary<string, object> : null;
        }
        public static List<Dictionary<string, object>> Objs(Dictionary<string, object> o, string k)
        {
            object v;
            if (o == null || !o.TryGetValue(k, out v)) return null;
            return ObjList(v);
        }
        public static List<Dictionary<string, object>> ObjList(object v)
        {
            var list = DJ.AsList(v);
            if (list == null) return null;
            return list.OfType<Dictionary<string, object>>().ToList();
        }
        public static List<string> Strs(Dictionary<string, object> o, string k)
        {
            object v;
            if (o == null || !o.TryGetValue(k, out v)) return null;
            var list = DJ.AsList(v);
            return list == null ? null : list.OfType<string>().ToList();
        }
        public static bool? Bool(Dictionary<string, object> o, string k)
        {
            object v;
            if (o == null || !o.TryGetValue(k, out v) || !(v is bool)) return null;
            return (bool)v;
        }
        /// <summary>Integer JSON numbers (int / long / decimal / double); clamped into the int range.</summary>
        public static int? Int(object v)
        {
            if (v == null || v is bool || v is string) return null;
            try
            {
                double d = Convert.ToDouble(v, CultureInfo.InvariantCulture);
                if (double.IsNaN(d)) return null;
                if (d >= int.MaxValue) return int.MaxValue;
                if (d <= int.MinValue) return int.MinValue;
                return (int)d;
            }
            catch { return null; }
        }
        public static int? Int(Dictionary<string, object> o, string k) { object v; return o != null && o.TryGetValue(k, out v) ? Int(v) : null; }
        public static double? Dbl(Dictionary<string, object> o, string k)
        {
            object v;
            if (o == null || !o.TryGetValue(k, out v) || v == null || v is bool || v is string) return null;
            try { return Convert.ToDouble(v, CultureInfo.InvariantCulture); } catch { return null; }
        }
        /// <summary>JSON-RPC id this client sent (integers; tolerate agents that echo them as strings).</summary>
        public static int? RpcInt(object v)
        {
            if (v == null) return null;
            var s = v as string;
            if (s != null) { int i; return int.TryParse(s, NumberStyles.Integer, CultureInfo.InvariantCulture, out i) ? (int?)i : null; }
            return Int(v);
        }
        public static string RpcIdString(object v)
        {
            if (v == null) return "";
            var s = v as string;
            if (s != null) return s;
            return Convert.ToString(v, CultureInfo.InvariantCulture);
        }
        public static Dictionary<string, object> D(params object[] kv)
        {
            var d = new Dictionary<string, object>();
            for (int i = 0; i + 1 < kv.Length; i += 2) d[(string)kv[i]] = kv[i + 1];
            return d;
        }
    }

    // ── JSON-RPC builders + parser (ACPStandardJsonRpcParser) ─────────────────

    public static class AcpRpc
    {
        public const int ProtocolVersion = 1;

        public static Dictionary<string, object> Initialize(int id)
        {
            return AcpJson.D("jsonrpc", "2.0", "id", id, "method", "initialize", "params", AcpJson.D(
                "protocolVersion", ProtocolVersion,
                "clientInfo", AcpJson.D("name", "MicroCode", "title", "MicroCode Native AI IDE", "version", AcpVersion.Current),
                "clientCapabilities", AcpJson.D("fs", AcpJson.D("readTextFile", true, "writeTextFile", true), "terminal", true)));
        }

        /// <summary>ACPMCPBridgeBuilder: exposes MicroCode's local MCP server to external ACP agents when active.</summary>
        public static object[] LocalMcpServersBridge()
        {
            try
            {
                if (LocalBridge.Running && !string.IsNullOrEmpty(LocalBridge.BridgeToken))
                {
                    return new object[]
                    {
                        AcpJson.D(
                            "name", "microcode",
                            "type", "http",
                            "url", "http://127.0.0.1:18888/v1/mcp",
                            "headers", new object[] { AcpJson.D("name", "Authorization", "value", "Bearer " + LocalBridge.BridgeToken) })
                    };
                }
            }
            catch { }
            return new object[0];
        }

        public static Dictionary<string, object> SessionNew(int id, string cwd)
        {
            return AcpJson.D("jsonrpc", "2.0", "id", id, "method", "session/new", "params", AcpJson.D("cwd", cwd, "mcpServers", LocalMcpServersBridge()));
        }

        public static Dictionary<string, object> SessionResume(int id, string sessionId, string cwd)
        {
            return AcpJson.D("jsonrpc", "2.0", "id", id, "method", "session/resume", "params", AcpJson.D("sessionId", sessionId, "cwd", cwd, "mcpServers", LocalMcpServersBridge()));
        }

        public static Dictionary<string, object> SessionLoad(int id, string sessionId, string cwd)
        {
            return AcpJson.D("jsonrpc", "2.0", "id", id, "method", "session/load", "params", AcpJson.D("sessionId", sessionId, "cwd", cwd, "mcpServers", LocalMcpServersBridge()));
        }

        public static Dictionary<string, object> SessionPrompt(int id, string sessionId, string text)
        {
            return AcpJson.D("jsonrpc", "2.0", "id", id, "method", "session/prompt", "params", AcpJson.D("sessionId", sessionId,
                "prompt", new object[] { AcpJson.D("type", "text", "text", text ?? "") }));
        }

        public static Dictionary<string, object> SessionCancel(string sessionId)
        {
            return AcpJson.D("jsonrpc", "2.0", "method", "session/cancel", "params", AcpJson.D("sessionId", sessionId));
        }

        public static Dictionary<string, object> SessionClose(int id, string sessionId)
        {
            return AcpJson.D("jsonrpc", "2.0", "id", id, "method", "session/close", "params", AcpJson.D("sessionId", sessionId));
        }

        public static Dictionary<string, object> SessionSetModel(int id, string sessionId, string modelId)
        {
            return AcpJson.D("jsonrpc", "2.0", "id", id, "method", "session/set_model", "params", AcpJson.D("sessionId", sessionId, "modelId", modelId));
        }

        public static Dictionary<string, object> SessionSetMode(int id, string sessionId, string modeId)
        {
            return AcpJson.D("jsonrpc", "2.0", "id", id, "method", "session/set_mode", "params", AcpJson.D("sessionId", sessionId, "modeId", modeId));
        }

        public static Dictionary<string, object> SessionSetConfigOption(int id, string sessionId, string configId, string value)
        {
            return AcpJson.D("jsonrpc", "2.0", "id", id, "method", "session/set_config_option", "params", AcpJson.D("sessionId", sessionId, "configId", configId, "value", value));
        }

        public static Dictionary<string, object> PermissionCancelled(object requestId)
        {
            return AcpJson.D("jsonrpc", "2.0", "id", requestId, "result", AcpJson.D("outcome", AcpJson.D("outcome", "cancelled")));
        }

        public static Dictionary<string, object> PermissionSelected(object requestId, string optionId)
        {
            return AcpJson.D("jsonrpc", "2.0", "id", requestId, "result", AcpJson.D("outcome", AcpJson.D("outcome", "selected", "optionId", optionId)));
        }

        public static Dictionary<string, object> Result(object id, object result) { return AcpJson.D("jsonrpc", "2.0", "id", id, "result", result ?? new Dictionary<string, object>()); }
        public static Dictionary<string, object> Error(object id, int code, string message) { return AcpJson.D("jsonrpc", "2.0", "id", id, "error", AcpJson.D("code", code, "message", message ?? "")); }

        /// <summary>Text and diffs from an ACP tool-call `content` array (`content`, `diff`, `terminal` items).</summary>
        public static string ParseToolCallContent(object value, List<AcpToolDiff> diffs)
        {
            var items = AcpJson.ObjList(value);
            if (items == null) return "";
            var text = new StringBuilder();
            foreach (var item in items)
            {
                string type = AcpJson.Str(item, "type") ?? "";
                string path = AcpJson.Str(item, "path");
                var inner = AcpJson.Obj(item, "content");
                if (type == "diff" && path != null)
                {
                    if (diffs != null) diffs.Add(new AcpToolDiff { Path = path, OldText = AcpJson.Str(item, "oldText"), NewText = AcpJson.Str(item, "newText") ?? "" });
                }
                else if (inner != null && AcpJson.Str(inner, "text") != null) text.Append(AcpJson.Str(inner, "text"));
                else if (AcpJson.Str(item, "text") != null) text.Append(AcpJson.Str(item, "text"));
            }
            return text.ToString();
        }

        static string ContentText(Dictionary<string, object> update)
        {
            var content = AcpJson.Obj(update, "content");
            string t = content != null ? AcpJson.Str(content, "text") : null;
            if (!string.IsNullOrEmpty(t)) return t;
            t = AcpJson.Str(update, "text");
            return string.IsNullOrEmpty(t) ? null : t;
        }

        /// <summary>Parses an incoming JSON-RPC 2.0 ACP message into zero or more unified events.</summary>
        public static List<AcpEvent> ParseEvents(Dictionary<string, object> json)
        {
            var list = new List<AcpEvent>();
            if (AcpJson.Str(json, "jsonrpc") != "2.0") return list;
            string method = AcpJson.Str(json, "method");
            if (method != null)
            {
                var prms = AcpJson.Obj(json, "params") ?? new Dictionary<string, object>();
                if (method == "session/update")
                {
                    var update = AcpJson.Obj(prms, "update");
                    if (update == null) return list;
                    string su = AcpJson.Str(update, "sessionUpdate") ?? "";
                    switch (su)
                    {
                        case "agent_message_chunk":
                        {
                            string t = ContentText(update);
                            if (t != null) list.Add(AcpEvent.OfText(t));
                            break;
                        }
                        case "agent_thought_chunk":
                        {
                            string t = ContentText(update);
                            if (t != null) list.Add(AcpEvent.OfThinking(t));
                            break;
                        }
                        case "tool_call":
                        {
                            string tcId = AcpJson.Str(update, "toolCallId") ?? AcpJson.Str(update, "id") ?? Guid.NewGuid().ToString();
                            string title = AcpJson.Str(update, "title") ?? AcpJson.Str(update, "name") ?? "tool";
                            var raw = AcpJson.Obj(update, "rawInput") ?? AcpJson.Obj(update, "input") ?? new Dictionary<string, object>();
                            var ev = AcpEvent.OfToolCall(tcId, title, raw);
                            ev.ToolKind = AcpJson.Str(update, "kind");
                            ParseToolCallContent(update.ContainsKey("content") ? update["content"] : null, ev.Diffs);
                            list.Add(ev);
                            break;
                        }
                        case "tool_call_update":
                        {
                            string tcId = AcpJson.Str(update, "toolCallId") ?? AcpJson.Str(update, "id") ?? Guid.NewGuid().ToString();
                            string status = AcpJson.Str(update, "status") ?? "";
                            bool isError = status == "failed" || status == "error";
                            var diffs = new List<AcpToolDiff>();
                            string textOut = "";
                            if (AcpJson.Objs(update, "content") != null) textOut = ParseToolCallContent(update["content"], diffs);
                            else if (AcpJson.Str(update, "rawOutput") != null) textOut = AcpJson.Str(update, "rawOutput");
                            if (textOut.Length == 0 && diffs.Count > 0) textOut = string.Join("\n", diffs.Select(d => d.Summary));
                            if (textOut.Length > 0 || diffs.Count > 0 || status == "completed" || isError)
                            {
                                var ev = AcpEvent.OfToolResult(tcId, textOut.Length == 0 ? status : textOut, isError);
                                ev.ToolName = AcpJson.Str(update, "title");
                                ev.Diffs = diffs;
                                list.Add(ev);
                            }
                            break;
                        }
                        case "usage_update":
                        {
                            // Agents only send this with a real context size; ignore malformed payloads.
                            int? used = AcpJson.Int(update, "used"), size = AcpJson.Int(update, "size");
                            if (used.HasValue && size.HasValue && size.Value > 0)
                            {
                                var cost = AcpJson.Obj(update, "cost");
                                var usage = new AcpUsage { Used = used.Value, Size = size.Value, CostAmount = AcpJson.Dbl(cost, "amount"), CostCurrency = AcpJson.Str(cost, "currency") };
                                var ev = AcpEvent.OfSystem(usage.Summary, "usage_update");
                                ev.Usage = usage;
                                list.Add(ev);
                            }
                            break;
                        }
                        case "session_info_update":
                        {
                            string title = AcpJson.Str(update, "title");
                            if (!string.IsNullOrEmpty(title)) { var ev = AcpEvent.OfSystem("Session: " + title, "session_info_update"); ev.SessionTitle = title; list.Add(ev); }
                            break;
                        }
                        case "user_message_chunk":
                        {
                            // Replayed user turns (session/load). Never surface them as agent output.
                            var content = AcpJson.Obj(update, "content");
                            string t = content != null ? AcpJson.Str(content, "text") : null;
                            if (!string.IsNullOrEmpty(t)) list.Add(AcpEvent.OfSystem(t, "user_message_chunk"));
                            break;
                        }
                        case "current_mode_update":
                        {
                            string modeId = AcpJson.Str(update, "currentModeId") ?? AcpJson.Str(update, "modeId");
                            if (modeId != null) { var ev = AcpEvent.OfSystem("Mode: " + modeId, "current_mode_update"); ev.ModeId = modeId; list.Add(ev); }
                            break;
                        }
                        case "available_commands_update":
                        {
                            var cmds = AcpSessionSetup.ParseCommands(update.ContainsKey("availableCommands") ? update["availableCommands"] : null);
                            var ev = AcpEvent.OfSystem(cmds.Count + " agent commands available", "available_commands_update");
                            ev.Commands = cmds;
                            list.Add(ev);
                            break;
                        }
                        case "config_option_update":
                        {
                            var opts = AcpSessionSetup.ParseConfigOptions(update.ContainsKey("configOptions") ? update["configOptions"] : null);
                            var ev = AcpEvent.OfSystem("Session options updated", "config_option_update");
                            ev.ConfigOptions = opts;
                            list.Add(ev);
                            break;
                        }
                        case "plan":
                        {
                            var entries = AcpJson.Objs(update, "entries");
                            if (entries != null && entries.Count > 0)
                            {
                                string summary = string.Join(" → ", entries.Select(e => AcpJson.Str(e, "content")).Where(s => s != null));
                                list.Add(AcpEvent.OfProgress(summary, 1, entries.Count));
                            }
                            break;
                        }
                    }
                    return list;
                }
                if (method == "session/request_permission")
                {
                    object idObj; json.TryGetValue("id", out idObj);
                    string reqId = idObj != null ? AcpJson.RpcIdString(idObj) : Guid.NewGuid().ToString();
                    var toolCall = AcpJson.Obj(prms, "toolCall") ?? new Dictionary<string, object>();
                    string title = AcpJson.Str(toolCall, "title") ?? AcpJson.Str(toolCall, "kind") ?? "Tool Execution";
                    var rawInput = AcpJson.Obj(toolCall, "rawInput") ?? new Dictionary<string, object>();
                    var locations = AcpJson.Objs(toolCall, "locations");
                    string path = (locations != null && locations.Count > 0 ? AcpJson.Str(locations[0], "path") : null) ?? AcpJson.Str(rawInput, "path") ?? AcpJson.Str(rawInput, "file_path");
                    var diffs = new List<AcpToolDiff>();
                    ParseToolCallContent(toolCall.ContainsKey("content") ? toolCall["content"] : null, diffs);
                    var diff = diffs.FirstOrDefault();
                    var req = new AcpPermissionRequest
                    {
                        Id = reqId,
                        Tool = title,
                        FilePath = path ?? (diff != null ? diff.Path : null),
                        OldContent = AcpJson.Str(rawInput, "old_string") ?? (diff != null ? diff.OldText : null),
                        NewContent = AcpJson.Str(rawInput, "new_string") ?? AcpJson.Str(rawInput, "content") ?? (diff != null ? diff.NewText : null),
                        Command = AcpJson.Str(rawInput, "command"),
                        Description = title,
                        Kind = AcpJson.Str(toolCall, "kind")
                    };
                    foreach (var opt in AcpJson.Objs(prms, "options") ?? new List<Dictionary<string, object>>())
                    {
                        string oid = AcpJson.Str(opt, "optionId");
                        if (oid == null) continue;
                        req.Options.Add(new AcpPermissionOption { OptionId = oid, Name = AcpJson.Str(opt, "name") ?? oid, Kind = (AcpJson.Str(opt, "kind") ?? "").ToLowerInvariant() });
                    }
                    list.Add(new AcpEvent { Kind = "permission", Permission = req, Text = title });
                }
                return list;
            }
            var err = AcpJson.Obj(json, "error");
            if (err != null) { list.Add(AcpEvent.OfError(AcpJson.Str(err, "message") ?? "ACP JSON-RPC error")); return list; }
            var result = AcpJson.Obj(json, "result");
            if (result != null)
            {
                string sid = AcpJson.Str(result, "sessionId");
                if (sid != null) { list.Add(AcpEvent.OfSessionInit(sid, null)); return list; }
                string stop = AcpJson.Str(result, "stopReason");
                if (stop != null) list.Add(AcpEvent.OfComplete("acp_turn_" + stop, "", null, null));
            }
            return list;
        }
    }

    /// <summary>Session state an agent returns from `session/new`, `session/load` and `session/resume` (models / modes / configOptions).</summary>
    public class AcpSessionSetup
    {
        public List<AcpSessionModel> Models = new List<AcpSessionModel>();
        public string CurrentModelId;
        public bool HasModelsField;
        public List<AcpSessionMode> Modes = new List<AcpSessionMode>();
        public string CurrentModeId;
        public bool HasModesField;
        /// <summary>null when the agent did not send `configOptions` at all.</summary>
        public List<AcpConfigOption> ConfigOptions;

        public static AcpSessionSetup Parse(Dictionary<string, object> result)
        {
            var s = new AcpSessionSetup();
            var models = AcpJson.Obj(result, "models");
            if (models != null)
            {
                s.HasModelsField = true;
                s.CurrentModelId = AcpJson.Str(models, "currentModelId");
                foreach (var e in AcpJson.Objs(models, "availableModels") ?? new List<Dictionary<string, object>>())
                {
                    string id = AcpJson.Str(e, "modelId") ?? AcpJson.Str(e, "id");
                    if (string.IsNullOrEmpty(id)) continue;
                    s.Models.Add(new AcpSessionModel { Id = id, Name = AcpJson.Str(e, "name") ?? id, Description = AcpJson.Str(e, "description") });
                }
            }
            var modes = AcpJson.Obj(result, "modes");
            if (modes != null)
            {
                s.HasModesField = true;
                s.CurrentModeId = AcpJson.Str(modes, "currentModeId");
                foreach (var e in AcpJson.Objs(modes, "availableModes") ?? new List<Dictionary<string, object>>())
                {
                    string id = AcpJson.Str(e, "id") ?? AcpJson.Str(e, "modeId");
                    if (string.IsNullOrEmpty(id)) continue;
                    s.Modes.Add(new AcpSessionMode { Id = id, Name = AcpJson.Str(e, "name") ?? id, Description = AcpJson.Str(e, "description") });
                }
            }
            if (result != null && result.ContainsKey("configOptions")) s.ConfigOptions = ParseConfigOptions(result["configOptions"]);
            return s;
        }

        static AcpConfigChoice Choice(Dictionary<string, object> e, string group)
        {
            string value = AcpJson.Str(e, "value") ?? AcpJson.Str(e, "id");
            if (string.IsNullOrEmpty(value)) return null;
            return new AcpConfigChoice { Value = value, Name = AcpJson.Str(e, "name") ?? value, Description = AcpJson.Str(e, "description"), Group = group };
        }

        public static List<AcpConfigOption> ParseConfigOptions(object value)
        {
            var list = new List<AcpConfigOption>();
            foreach (var e in AcpJson.ObjList(value) ?? new List<Dictionary<string, object>>())
            {
                string id = AcpJson.Str(e, "id");
                if (string.IsNullOrEmpty(id)) continue;
                object cur; e.TryGetValue("currentValue", out cur);
                string current = cur is string ? (string)cur : cur is bool ? ((bool)cur ? "true" : "false") : cur != null ? Convert.ToString(cur, CultureInfo.InvariantCulture) : null;
                var opt = new AcpConfigOption { Id = id, Name = AcpJson.Str(e, "name") ?? id, Description = AcpJson.Str(e, "description"), Category = AcpJson.Str(e, "category"), Type = AcpJson.Str(e, "type") ?? "select", CurrentValue = current };
                foreach (var o in AcpJson.Objs(e, "options") ?? new List<Dictionary<string, object>>())
                {
                    var grouped = AcpJson.Objs(o, "options");
                    if (grouped != null)
                    {
                        string group = AcpJson.Str(o, "name") ?? AcpJson.Str(o, "group");
                        foreach (var g in grouped) { var c = Choice(g, group); if (c != null) opt.Options.Add(c); }
                    }
                    else { var c = Choice(o, null); if (c != null) opt.Options.Add(c); }
                }
                list.Add(opt);
            }
            return list;
        }

        public static List<AcpCommand> ParseCommands(object value)
        {
            var list = new List<AcpCommand>();
            foreach (var e in AcpJson.ObjList(value) ?? new List<Dictionary<string, object>>())
            {
                string name = AcpJson.Str(e, "name");
                if (string.IsNullOrEmpty(name)) continue;
                var input = AcpJson.Obj(e, "input");
                list.Add(new AcpCommand { Name = name, Description = AcpJson.Str(e, "description") ?? "", InputHint = input != null ? AcpJson.Str(input, "hint") : null });
            }
            return list;
        }

        public static AcpConfigOption ModelOption(List<AcpConfigOption> options) { return options == null ? null : options.FirstOrDefault(o => o.IsModelSelector); }

        /// <summary>`session/resume` when the agent supports it and a previous session exists, else `session/new`
        /// (`session/load` would replay history the client already shows).</summary>
        public static string BootstrapMethod(Dictionary<string, object> agentCapabilities, string previousSessionId)
        {
            if (string.IsNullOrEmpty(previousSessionId) || !Supports(agentCapabilities, "resume")) return "session/new";
            return "session/resume";
        }

        /// <summary>`sessionCapabilities.&lt;name&gt;` is supported when present as an object (omitted / null = unsupported).</summary>
        public static bool Supports(Dictionary<string, object> agentCapabilities, string name)
        {
            var sc = AcpJson.Obj(agentCapabilities, "sessionCapabilities");
            return sc != null && AcpJson.Obj(sc, name) != null;
        }

        public static bool SupportsLoad(Dictionary<string, object> agentCapabilities) { return AcpJson.Bool(agentCapabilities, "loadSession") == true; }
    }

    /// <summary>Decides whether an agent command line speaks ACP (JSON-RPC over stdio) rather than a vendor headless CLI stream.</summary>
    public static class AcpAgentDetection
    {
        static readonly HashSet<string> AcpFlags = new HashSet<string> { "acp", "--acp", "--acp-server", "--experimental-acp" };

        public static bool IsAcp(string command, IEnumerable<string> arguments)
        {
            var tokens = new List<string> { command ?? "" };
            if (arguments != null) tokens.AddRange(arguments);
            foreach (var raw in tokens)
            {
                string token = (raw ?? "").ToLowerInvariant();
                if (AcpFlags.Contains(token)) return true;
                // Package / binary names: claude-code-acp, @zed-industries/codex-acp@0.3.1, C:\...\claude-agent-acp.cmd
                string b = token.Replace('\\', '/');
                int slash = b.LastIndexOf('/');
                if (slash >= 0) b = b.Substring(slash + 1);
                if (b.StartsWith("@", StringComparison.Ordinal)) b = b.Substring(1);
                int at = b.IndexOf('@');
                string unversioned = at > 0 ? b.Substring(0, at) : b;
                foreach (var ext in new[] { ".exe", ".cmd", ".bat" })
                    if (unversioned.EndsWith(ext, StringComparison.Ordinal)) { unversioned = unversioned.Substring(0, unversioned.Length - ext.Length); break; }
                if (unversioned.EndsWith("-acp", StringComparison.Ordinal) || unversioned == "acp") return true;
            }
            return false;
        }

        /// <summary>Strips `--effort &lt;value&gt;` and `--effort=&lt;value&gt;` tokens (every kind except Claude Code).</summary>
        public static List<string> StripEffortArguments(IList<string> args)
        {
            var cleaned = new List<string>();
            if (args == null) return cleaned;
            int i = 0;
            while (i < args.Count)
            {
                string token = args[i];
                if (token == "--effort") { i += (i + 1 < args.Count && !args[i + 1].StartsWith("-", StringComparison.Ordinal)) ? 2 : 1; continue; }
                if (token.StartsWith("--effort=", StringComparison.Ordinal)) { i++; continue; }
                cleaned.Add(token);
                i++;
            }
            return cleaned;
        }
    }

    public static class AcpVersion
    {
        public static string Current
        {
            get
            {
                try { var v = typeof(AcpVersion).Assembly.GetName().Version; return v.Major + "." + v.Minor + "." + v.Build; }
                catch { return "2.5"; }
            }
        }
    }

    // ── NDJSON splitter (byte-level, UTF-8 safe) ─────────────────────────────

    /// <summary>Buffers raw bytes and splits on '\n' BEFORE decoding UTF-8, so multibyte characters split across pipe reads are kept.
    /// Non-JSON lines become {"type":"text","text":line+"\n","_raw":true}.</summary>
    public class AcpNdjsonParser
    {
        readonly MemoryStream _buf = new MemoryStream();
        /// <summary>A single line longer than this is dropped (a runaway agent cannot exhaust memory).</summary>
        public const int MaxLineBytes = 64 * 1024 * 1024;

        public List<Dictionary<string, object>> Feed(byte[] data, int count)
        {
            var results = new List<Dictionary<string, object>>();
            int start = 0;
            for (int i = 0; i < count; i++)
            {
                if (data[i] != 0x0A) continue;
                _buf.Write(data, start, i - start);
                Emit(results);
                start = i + 1;
            }
            if (start < count) _buf.Write(data, start, count - start);
            if (_buf.Length > MaxLineBytes) _buf.SetLength(0);
            return results;
        }

        public List<Dictionary<string, object>> FlushRemaining()
        {
            var results = new List<Dictionary<string, object>>();
            if (_buf.Length > 0) Emit(results);
            return results;
        }

        public void Reset() { _buf.SetLength(0); }

        void Emit(List<Dictionary<string, object>> results)
        {
            string line = Encoding.UTF8.GetString(_buf.GetBuffer(), 0, (int)_buf.Length);
            _buf.SetLength(0);
            var parsed = DecodeLine(line);
            if (parsed != null) results.Add(parsed);
        }

        public static Dictionary<string, object> DecodeLine(string line)
        {
            // a peer whose stdin writer was created with a UTF-8 console encoding sends a BOM first: never let it hide a frame
            string trimmed = (line ?? "").Trim().TrimStart('﻿').Trim();
            if (trimmed.Length == 0) return null;
            if (trimmed[0] == '{')
            {
                try
                {
                    var obj = DJ.S.DeserializeObject(trimmed) as Dictionary<string, object>;
                    if (obj != null) return obj;
                }
                catch { }
            }
            return AcpJson.D("type", "text", "text", trimmed + "\n", "_raw", true);
        }
    }

    // ── Vendor headless CLI stream parsers ───────────────────────────────────

    public static class AcpCliParsers
    {
        static string NewId() { return Guid.NewGuid().ToString(); }

        static List<Dictionary<string, object>> ContentBlocks(Dictionary<string, object> json)
        {
            var c = AcpJson.Objs(json, "content");
            if (c != null) return c;
            var msg = AcpJson.Obj(json, "message");
            return msg != null ? AcpJson.Objs(msg, "content") : null;
        }

        static string ExtractText(object content)
        {
            var s = content as string;
            if (s != null) return s;
            var blocks = AcpJson.ObjList(content);
            return blocks == null ? "" : string.Join("\n", blocks.Select(b => AcpJson.Str(b, "text")).Where(t => t != null));
        }

        /// <summary>Claude Code `--output-format stream-json`. With includeText=false (deltas already streamed) assistant frames only emit tool_use.</summary>
        public static List<AcpEvent> Claude(Dictionary<string, object> json, bool includeText)
        {
            var list = new List<AcpEvent>();
            string type = AcpJson.Str(json, "type") ?? "";
            switch (type)
            {
                case "system":
                {
                    string sub = AcpJson.Str(json, "subtype") ?? "";
                    if (sub == "init") list.Add(AcpEvent.OfSessionInit(AcpJson.Str(json, "session_id") ?? NewId(), AcpJson.Str(json, "model")));
                    else if (sub == "api_retry") list.Add(AcpEvent.OfSystem("API retry attempt " + (AcpJson.Int(json, "attempt") ?? 0) + " (" + (AcpJson.Str(json, "error") ?? "unknown") + "), waiting " + (AcpJson.Int(json, "retry_delay_ms") ?? 0) + "ms", "api_retry"));
                    else list.Add(AcpEvent.OfSystem(AcpJson.Str(json, "message") ?? sub, sub));
                    break;
                }
                case "assistant":
                    foreach (var block in ContentBlocks(json) ?? new List<Dictionary<string, object>>())
                    {
                        string bt = AcpJson.Str(block, "type") ?? "";
                        if (bt == "text" && includeText) { string t = AcpJson.Str(block, "text") ?? ""; if (t.Length > 0) list.Add(AcpEvent.OfText(t)); }
                        else if (bt == "thinking" && includeText) { string t = AcpJson.Str(block, "thinking") ?? ""; if (t.Length > 0) list.Add(AcpEvent.OfThinking(t)); }
                        else if (bt == "tool_use") list.Add(AcpEvent.OfToolCall(AcpJson.Str(block, "id") ?? NewId(), AcpJson.Str(block, "name") ?? "unknown", AcpJson.Obj(block, "input")));
                    }
                    break;
                case "user":
                    foreach (var block in ContentBlocks(json) ?? new List<Dictionary<string, object>>())
                        if (AcpJson.Str(block, "type") == "tool_result")
                            list.Add(AcpEvent.OfToolResult(AcpJson.Str(block, "tool_use_id") ?? NewId(), ExtractText(block.ContainsKey("content") ? block["content"] : null), AcpJson.Bool(block, "is_error") == true));
                    break;
                case "stream_event":
                {
                    var ev = AcpJson.Obj(json, "event");
                    var delta = AcpJson.Obj(ev, "delta");
                    string dt = AcpJson.Str(delta, "type") ?? "";
                    if (dt == "text_delta") list.Add(AcpEvent.OfText(AcpJson.Str(delta, "text") ?? ""));
                    else if (dt == "thinking_delta") list.Add(AcpEvent.OfThinking(AcpJson.Str(delta, "thinking") ?? ""));
                    break;
                }
                case "result":
                {
                    var c = AcpEvent.OfComplete(AcpJson.Str(json, "session_id") ?? "unknown", AcpJson.Str(json, "result") ?? "", null, null);
                    c.CostUsd = AcpJson.Dbl(json, "total_cost_usd");
                    list.Add(c);
                    break;
                }
                case "text":
                {
                    string t = AcpJson.Str(json, "text") ?? "";
                    if (t.Length > 0) list.Add(AcpEvent.OfText(t));
                    break;
                }
            }
            return list;
        }

        public static AcpEvent Agy(Dictionary<string, object> json)
        {
            string name = AcpJson.Str(json, "event") ?? AcpJson.Str(json, "type") ?? "";
            switch (name)
            {
                case "init":
                {
                    var init = AcpJson.Obj(json, "init") ?? new Dictionary<string, object>();
                    return AcpEvent.OfSessionInit(AcpJson.Str(json, "conversation_id") ?? AcpJson.Str(init, "conversation_id") ?? NewId(), AcpJson.Str(init, "model") ?? AcpJson.Str(json, "model"));
                }
                case "step_update":
                {
                    var step = AcpJson.Obj(json, "step_update") ?? new Dictionary<string, object>();
                    string st = AcpJson.Str(step, "step_type") ?? "";
                    if (st == "agent_response")
                    {
                        string t = NonEmpty(AcpJson.Str(step, "text_delta"), AcpJson.Str(step, "text"), AcpJson.Str(step, "content"));
                        if (t != null) return AcpEvent.OfText(t);
                    }
                    else if (st == "thought" || st == "thinking" || st == "reasoning")
                    {
                        string t = NonEmpty(AcpJson.Str(step, "thinking_delta"), AcpJson.Str(step, "thought_delta"), AcpJson.Str(step, "thinking"), AcpJson.Str(step, "thought"), AcpJson.Str(step, "text_delta"), AcpJson.Str(step, "text"));
                        if (t != null) return AcpEvent.OfThinking(t);
                    }
                    else if (st == "tool_call")
                    {
                        var td = AcpJson.Obj(step, "tool_call") ?? new Dictionary<string, object>();
                        return AcpEvent.OfToolCall(AcpJson.Str(td, "id") ?? NewId(), AcpJson.Str(td, "name") ?? AcpJson.Str(td, "tool") ?? "tool", AcpJson.Obj(td, "input") ?? AcpJson.Obj(td, "arguments"));
                    }
                    else if (st == "tool_result")
                    {
                        var rd = AcpJson.Obj(step, "tool_result") ?? new Dictionary<string, object>();
                        return AcpEvent.OfToolResult(AcpJson.Str(rd, "tool_call_id") ?? AcpJson.Str(rd, "id") ?? "", AcpJson.Str(rd, "content") ?? AcpJson.Str(rd, "output") ?? "", AcpJson.Bool(rd, "is_error") == true);
                    }
                    string th = NonEmpty(AcpJson.Str(step, "thinking_delta"), AcpJson.Str(step, "thought_delta"));
                    if (th != null) return AcpEvent.OfThinking(th);
                    string td2 = NonEmpty(AcpJson.Str(step, "text_delta"));
                    return td2 != null ? AcpEvent.OfText(td2) : null;
                }
                case "result": case "complete": case "done":
                {
                    var res = AcpJson.Obj(json, "result") ?? new Dictionary<string, object>();
                    var usage = AcpJson.Obj(res, "usage");
                    return AcpEvent.OfComplete(AcpJson.Str(res, "conversation_id") ?? AcpJson.Str(json, "conversation_id") ?? "unknown",
                        AcpJson.Str(res, "response") ?? AcpJson.Str(res, "output") ?? AcpJson.Str(json, "result") ?? "", AcpJson.Int(usage, "total_tokens"), AcpJson.Str(json, "model"));
                }
                case "text": case "content":
                    return AcpEvent.OfText(AcpJson.Str(json, "text") ?? AcpJson.Str(json, "content") ?? "");
                case "thinking": case "thought": case "reasoning":
                {
                    string t = NonEmpty(AcpJson.Str(json, "text"), AcpJson.Str(json, "thinking"), AcpJson.Str(json, "thought"), AcpJson.Str(json, "delta"), AcpJson.Str(json, "content"));
                    return t != null ? AcpEvent.OfThinking(t) : null;
                }
                case "tool_call": case "tool_use":
                    return AcpEvent.OfToolCall(AcpJson.Str(json, "id") ?? NewId(), AcpJson.Str(json, "name") ?? AcpJson.Str(json, "tool") ?? "unknown", AcpJson.Obj(json, "input") ?? AcpJson.Obj(json, "arguments"));
                case "tool_result":
                    return AcpEvent.OfToolResult(AcpJson.Str(json, "tool_call_id") ?? AcpJson.Str(json, "id") ?? "", AcpJson.Str(json, "content") ?? AcpJson.Str(json, "result") ?? "", AcpJson.Bool(json, "is_error") == true);
                case "error":
                {
                    var res = AcpJson.Obj(json, "result");
                    return AcpEvent.OfError((res != null ? AcpJson.Str(res, "error") : null) ?? AcpJson.Str(json, "message") ?? AcpJson.Str(json, "error") ?? "Unknown error");
                }
                case "system": case "info":
                    return AcpEvent.OfSystem(AcpJson.Str(json, "message") ?? AcpJson.Str(json, "text") ?? "", AcpJson.Str(json, "subtype"));
                default:
                {
                    string t = AcpJson.Str(json, "text");
                    if (string.IsNullOrEmpty(t)) return null;
                    if (AcpJson.Bool(json, "_raw") == true && t.Trim().StartsWith("[agy]", StringComparison.Ordinal)) return AcpEvent.OfSystem(t, "agy_log");
                    return AcpEvent.OfText(t);
                }
            }
        }

        /// <summary>`codex exec --json` thread/turn/item events.</summary>
        public static AcpEvent Codex(Dictionary<string, object> json)
        {
            string type = AcpJson.Str(json, "type") ?? "";
            var item = AcpJson.Obj(json, "item") ?? new Dictionary<string, object>();
            string id = AcpJson.Str(item, "id") ?? NewId();
            string itemType = AcpJson.Str(item, "type") ?? "";
            switch (type)
            {
                case "thread.started": return AcpEvent.OfSessionInit(AcpJson.Str(json, "thread_id") ?? NewId(), null);
                case "item.started":
                    if (itemType == "command_execution") return AcpEvent.OfToolCall(id, "Bash", AcpJson.D("command", AcpJson.Str(item, "command") ?? ""));
                    if (itemType == "file_change") return AcpEvent.OfToolCall(id, "Edit", AcpJson.D("path", AcpJson.Str(item, "path") ?? "workspace"));
                    return null;
                case "item.completed":
                {
                    string text = AcpJson.Str(item, "text");
                    if (itemType == "agent_message" && !string.IsNullOrEmpty(text)) return AcpEvent.OfText(text);
                    if (itemType == "command_execution" || itemType == "file_change")
                    {
                        string output = AcpJson.Str(item, "aggregated_output") ?? AcpJson.Str(item, "output") ?? AcpJson.Str(item, "status") ?? "Completed";
                        int? code = AcpJson.Int(item, "exit_code");
                        bool failed = code.HasValue ? code.Value != 0 : AcpJson.Str(item, "status") == "failed";
                        var ev = AcpEvent.OfToolResult(id, output, failed);
                        ev.ToolName = itemType == "command_execution" ? "Bash" : "Edit";
                        return ev;
                    }
                    return null;
                }
                case "turn.failed": case "error":
                {
                    var e = AcpJson.Obj(json, "error");
                    return AcpEvent.OfError((e != null ? AcpJson.Str(e, "message") : null) ?? AcpJson.Str(json, "message") ?? "Codex turn failed");
                }
                case "turn.completed":
                {
                    var usage = AcpJson.Obj(json, "usage") ?? new Dictionary<string, object>();
                    return AcpEvent.OfComplete("completed", "", (AcpJson.Int(usage, "input_tokens") ?? 0) + (AcpJson.Int(usage, "output_tokens") ?? 0), null);
                }
            }
            return null;
        }

        public static AcpEvent OpenCode(Dictionary<string, object> json)
        {
            string type = AcpJson.Str(json, "type") ?? AcpJson.Str(json, "event") ?? "";
            var part = AcpJson.Obj(json, "part") ?? new Dictionary<string, object>();
            switch (type)
            {
                case "text": case "message": case "delta":
                {
                    string t = NonEmpty(AcpJson.Str(part, "text"), AcpJson.Str(json, "text"), AcpJson.Str(json, "delta"), AcpJson.Str(json, "content"));
                    return t != null ? AcpEvent.OfText(t) : null;
                }
                case "thought": case "thinking":
                {
                    string t = NonEmpty(AcpJson.Str(part, "text"), AcpJson.Str(json, "thought"), AcpJson.Str(json, "thinking"));
                    return t != null ? AcpEvent.OfThinking(t) : null;
                }
                case "tool_use": case "call": case "tool_call":
                {
                    string id = AcpJson.Str(part, "callID") ?? AcpJson.Str(json, "id") ?? NewId();
                    string name = AcpJson.Str(part, "tool") ?? AcpJson.Str(json, "name") ?? AcpJson.Str(json, "tool") ?? "tool";
                    var state = AcpJson.Obj(part, "state") ?? new Dictionary<string, object>();
                    var input = AcpJson.Obj(state, "input") ?? AcpJson.Obj(part, "input") ?? AcpJson.Obj(json, "input");
                    string output = AcpJson.Str(state, "output");
                    if (!string.IsNullOrEmpty(output)) return AcpEvent.OfToolResult(id, output, AcpJson.Str(state, "status") == "error");
                    return AcpEvent.OfToolCall(id, name, input);
                }
                case "step_finish":
                {
                    string reason = AcpJson.Str(part, "reason") ?? "";
                    string sid = AcpJson.Str(json, "sessionID") ?? "opencode";
                    var tokens = AcpJson.Obj(part, "tokens");
                    int total = AcpJson.Int(tokens, "total") ?? 0;
                    if (reason == "stop") { var c = AcpEvent.OfComplete(sid, "", total, null); c.CostUsd = AcpJson.Dbl(part, "cost"); return c; }
                    if (reason == "unknown" && total == 0) return AcpEvent.OfError("Model provider error or unauthenticated provider. Please verify credentials or switch to a free model.");
                    return null;
                }
                case "complete": case "finish": case "done":
                    return AcpEvent.OfComplete(AcpJson.Str(json, "sessionID") ?? AcpJson.Str(json, "session_id") ?? "unknown", AcpJson.Str(part, "text") ?? AcpJson.Str(json, "result") ?? AcpJson.Str(json, "text") ?? "", null, null);
                case "error":
                {
                    var ed = AcpJson.Obj(json, "error");
                    if (ed != null)
                    {
                        var data = AcpJson.Obj(ed, "data");
                        return AcpEvent.OfError((data != null ? AcpJson.Str(data, "message") : null) ?? AcpJson.Str(ed, "message") ?? AcpJson.Str(ed, "name") ?? "OpenCode error");
                    }
                    return AcpEvent.OfError(AcpJson.Str(json, "error") ?? AcpJson.Str(part, "error") ?? AcpJson.Str(json, "message") ?? "OpenCode error");
                }
                default:
                {
                    string t = AcpJson.Str(part, "text") ?? AcpJson.Str(json, "text");
                    return string.IsNullOrEmpty(t) ? null : AcpEvent.OfText(t);
                }
            }
        }

        /// <summary>`gemini -p … --output-format stream-json` (also Qwen Code / Cursor Agent, which share the shape).</summary>
        public static AcpEvent Gemini(Dictionary<string, object> json)
        {
            if (AcpJson.Bool(json, "_raw") == true)
            {
                string raw = AcpJson.Str(json, "text");
                return string.IsNullOrEmpty(raw) ? null : AcpEvent.OfText(raw);
            }
            string type = AcpJson.Str(json, "type") ?? "";
            switch (type)
            {
                case "init": return AcpEvent.OfSessionInit(AcpJson.Str(json, "session_id") ?? NewId(), AcpJson.Str(json, "model"));
                case "message":
                {
                    // the CLI echoes the input prompt as role == "user": never show it as assistant text
                    if ((AcpJson.Str(json, "role") ?? "assistant").ToLowerInvariant() == "user") return null;
                    string th = NonEmpty(AcpJson.Str(json, "thought"), AcpJson.Str(json, "thinking"));
                    if (th != null) return AcpEvent.OfThinking(th);
                    string t = NonEmpty(AcpJson.Str(json, "content"), AcpJson.Str(json, "text"));
                    return t != null ? AcpEvent.OfText(t) : null;
                }
                case "thought": case "thinking":
                {
                    string t = NonEmpty(AcpJson.Str(json, "content"), AcpJson.Str(json, "thought"), AcpJson.Str(json, "thinking"), AcpJson.Str(json, "text"));
                    return t != null ? AcpEvent.OfThinking(t) : null;
                }
                case "tool_use": case "tool_call":
                    return AcpEvent.OfToolCall(AcpJson.Str(json, "tool_id") ?? AcpJson.Str(json, "id") ?? NewId(), AcpJson.Str(json, "tool_name") ?? AcpJson.Str(json, "name") ?? "tool",
                        AcpJson.Obj(json, "parameters") ?? AcpJson.Obj(json, "input") ?? AcpJson.Obj(json, "args"));
                case "tool_result":
                {
                    string status = (AcpJson.Str(json, "status") ?? "").ToLowerInvariant();
                    var eo = AcpJson.Obj(json, "error");
                    string errMsg = (eo != null ? AcpJson.Str(eo, "message") : null) ?? AcpJson.Str(json, "error");
                    bool isError = status == "error" || status == "failed" || errMsg != null || AcpJson.Bool(json, "is_error") == true;
                    var ev = AcpEvent.OfToolResult(AcpJson.Str(json, "tool_id") ?? AcpJson.Str(json, "tool_call_id") ?? AcpJson.Str(json, "id") ?? "",
                        AcpJson.Str(json, "output") ?? AcpJson.Str(json, "content") ?? errMsg ?? (status.Length == 0 ? "Completed" : status), isError);
                    ev.ToolName = AcpJson.Str(json, "tool_name");
                    return ev;
                }
                case "error":
                {
                    string sev = (AcpJson.Str(json, "severity") ?? "error").ToLowerInvariant();
                    var ed = AcpJson.Obj(json, "error");
                    string msg = (ed != null ? AcpJson.Str(ed, "message") : null) ?? AcpJson.Str(json, "message") ?? AcpJson.Str(json, "error") ?? "Gemini CLI error";
                    return sev == "warning" ? AcpEvent.OfSystem(msg, "warning") : AcpEvent.OfError(msg);
                }
                case "result":
                {
                    var ed = AcpJson.Obj(json, "error");
                    string em = ed != null ? AcpJson.Str(ed, "message") : null;
                    if (!string.IsNullOrEmpty(em)) return AcpEvent.OfError(em);
                    var stats = AcpJson.Obj(json, "stats");
                    return AcpEvent.OfComplete(AcpJson.Str(json, "session_id") ?? "completed", AcpJson.Str(json, "response") ?? AcpJson.Str(json, "result") ?? "", AcpJson.Int(stats, "total_tokens"), AcpJson.Str(json, "model"));
                }
            }
            return null;
        }

        static string NonEmpty(params string[] values)
        {
            foreach (var v in values) if (!string.IsNullOrEmpty(v)) return v;
            return null;
        }
    }

    // ── PATH resolution for agent CLIs (ACPToolEnvironment / ACPLoginShellPATH) ──

    public static class AcpToolEnvironment
    {
        static string Env(string name) { return Environment.GetEnvironmentVariable(name) ?? ""; }

        /// <summary>Standard per-user and machine locations agent CLIs install into on Windows.</summary>
        public static List<string> StandardDirectories()
        {
            string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            string appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
            string local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            string pf = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            var list = new List<string>
            {
                Path.Combine(home, ".local", "bin"),
                Path.Combine(home, ".opencode", "bin"),
                Path.Combine(appData, "npm"),
                Path.Combine(home, ".npm-global"),
                Path.Combine(home, ".npm-global", "bin"),
                Path.Combine(local, "pnpm"),
                Path.Combine(local, "Volta", "bin"),
                Path.Combine(home, ".bun", "bin"),
                Path.Combine(home, ".cargo", "bin"),
                Path.Combine(home, "scoop", "shims"),
                Path.Combine(local, "Microsoft", "WinGet", "Links"),
                Path.Combine(pf, "nodejs"),
                Path.Combine(local, "Programs", "goose"),
                Path.Combine(local, "Programs", "opencode")
            };
            return list.Where(d => !string.IsNullOrEmpty(d)).ToList();
        }

        /// <summary>PATH with extraLeading first, then standard dirs, the resolved user/machine PATH, then existing.</summary>
        public static string AugmentedPath(string existing, IEnumerable<string> extraLeading)
        {
            var ordered = new List<string>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            Action<string> add = dir =>
            {
                string t = (dir ?? "").Trim().Trim('"');
                if (t.Length == 0 || !seen.Add(t.TrimEnd('\\'))) return;
                ordered.Add(t);
            };
            if (extraLeading != null) foreach (var d in extraLeading) add(d);
            foreach (var d in StandardDirectories()) add(d);
            foreach (var d in AcpLoginShellPath.CachedDirectories()) add(d);
            foreach (var d in (existing ?? "").Split(';')) add(d);
            return string.Join(";", ordered);
        }

        /// <summary>Environment for a short helper run (`--help`, `models`): augmented PATH, no colors, no app tokens.</summary>
        public static Dictionary<string, string> ForExecutable(string executable)
        {
            var env = CurrentEnvironment();
            env.Remove("MICROCODE_LOCAL_API_TOKEN");
            var leading = new List<string>();
            if (!string.IsNullOrEmpty(executable)) { try { leading.Add(Path.GetDirectoryName(executable)); } catch { } }
            string path; env.TryGetValue("PATH", out path);
            env["PATH"] = AugmentedPath(path, leading);
            env["NO_COLOR"] = "1";
            return env;
        }

        public static Dictionary<string, string> CurrentEnvironment()
        {
            var env = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (DictionaryEntry kv in Environment.GetEnvironmentVariables())
            {
                string k = kv.Key as string;
                if (k != null) env[k] = kv.Value as string ?? "";
            }
            return env;
        }
    }

    /// <summary>The Windows equivalent of the macOS login-shell PATH: the user + machine PATH from the registry (a GUI app started
    /// before an install has a stale PATH), the npm global prefix, then `where`. Resolved bounded and cached — an empty
    /// result is never cached, so a slow first probe is retried next time.</summary>
    public static class AcpLoginShellPath
    {
        static readonly object _gate = new object();
        static List<string> _dirs;

        /// <summary>Test hook: replaces the resolver (null restores the default).</summary>
        public static Func<List<string>> Resolver;

        public static List<string> CachedDirectories()
        {
            lock (_gate) return _dirs != null ? new List<string>(_dirs) : new List<string>();
        }

        public static bool IsCached { get { lock (_gate) return _dirs != null; } }

        public static void Invalidate() { lock (_gate) _dirs = null; }

        public static List<string> Directories()
        {
            lock (_gate) if (_dirs != null) return new List<string>(_dirs);
            var r = Resolver;
            List<string> dirs = r != null ? (r() ?? new List<string>()) : ResolveDefault();
            dirs = dirs.Where(d => !string.IsNullOrWhiteSpace(d)).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            // a slow npm / registry read must not pin an empty PATH for the app's lifetime: retry next time
            if (dirs.Count > 0) lock (_gate) _dirs = new List<string>(dirs);
            return dirs;
        }

        static List<string> ResolveDefault()
        {
            var dirs = new List<string>();
            foreach (var target in new[] { EnvironmentVariableTarget.User, EnvironmentVariableTarget.Machine })
            {
                string p = null;
                try { p = Environment.GetEnvironmentVariable("PATH", target); } catch { }
                if (string.IsNullOrEmpty(p)) continue;
                foreach (var d in p.Split(';'))
                {
                    string t = Environment.ExpandEnvironmentVariables(d.Trim().Trim('"'));
                    if (t.Length > 0 && Path.IsPathRooted(t)) dirs.Add(t);
                }
            }
            string npm = AcpHostService.ResolveExecutablePathBasic("npm");
            if (npm != null)
            {
                var res = AcpProcessRunner.Run(npm, new List<string> { "config", "get", "prefix" }, AcpToolEnvironment.ForExecutable(npm), null, 6000);
                string prefix = res.TimedOut ? "" : (res.Stdout ?? "").Trim();
                if (prefix.Length > 0 && prefix.IndexOf('\n') < 0 && Path.IsPathRooted(prefix)) dirs.Add(prefix);
            }
            return dirs;
        }

        /// <summary>Resolves `name` the way the app resolves CLIs, then via the resolved PATH, then `where` (bounded).</summary>
        public static string Resolve(string name)
        {
            string direct = AcpHostService.ResolveExecutablePath(name);
            if (direct != null) return direct;
            foreach (var dir in Directories())
            {
                string hit = AcpHostService.ProbeDirectory(dir, name);
                if (hit != null) return hit;
            }
            if (string.IsNullOrWhiteSpace(name) || name.IndexOfAny(new[] { '\\', '/', '"', '&', '|', '<', '>', '^', '%' }) >= 0) return null;
            var res = AcpProcessRunner.Run("where.exe", new List<string> { name }, null, null, 6000);
            if (res.TimedOut || res.ExitCode != 0) return null;
            foreach (var line in (res.Stdout ?? "").Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries))
            {
                string p = line.Trim();
                if (File.Exists(p) && AcpHostService.IsRunnableFile(p)) return p;
            }
            return null;
        }
    }

    // ── ACP adapter resolution (prefer real ACP, fall back to headless CLI) ──

    public class AcpAdapterResolution
    {
        public AcpAgentKind Kind;
        /// <summary>Executable that speaks ACP over stdio; null = headless CLI fallback.</summary>
        public string Executable;
        public List<string> Arguments = new List<string>();
        public string AdapterLabel = "", InstallCommand;
        /// <summary>ACP is a flag / subcommand of the agent's own CLI (so the user's extra CLI args apply).</summary>
        public bool UsesAgentBinary;
        public bool UsesAcp { get { return Executable != null; } }
    }

    public static class AcpAdapterResolver
    {
        class Spec { public string Mode; public string[] Values; public string Install; }

        static Spec SpecFor(AcpAgentKind k)
        {
            if (k == AcpAgentKinds.ClaudeCode) return new Spec { Mode = "dedicated", Values = new[] { "claude-code-acp", "claude-agent-acp" }, Install = "npm install -g @zed-industries/claude-code-acp" };
            if (k == AcpAgentKinds.Codex) return new Spec { Mode = "dedicated", Values = new[] { "codex-acp" }, Install = "npm install -g @zed-industries/codex-acp" };
            if (k == AcpAgentKinds.GeminiCli) return new Spec { Mode = "flag", Values = new[] { "--experimental-acp", "--acp" }, Install = "npm install -g @google/gemini-cli@latest" };
            if (k == AcpAgentKinds.Qwen) return new Spec { Mode = "flag", Values = new[] { "--experimental-acp", "--acp" }, Install = "npm install -g @qwen-code/qwen-code@latest" };
            if (k == AcpAgentKinds.OpenCode) return new Spec { Mode = "subcommand", Values = new[] { "acp" }, Install = "npm install -g opencode-ai@latest" };
            if (k == AcpAgentKinds.Goose) return new Spec { Mode = "always", Values = new[] { "acp" }, Install = "Install the Goose CLI (block.github.io/goose)" };
            return null;
        }

        /// <summary>Kinds with an ACP adapter MicroCode knows how to launch.</summary>
        public static readonly List<AcpAgentKind> SupportedKinds = new List<AcpAgentKind> { AcpAgentKinds.ClaudeCode, AcpAgentKinds.Codex, AcpAgentKinds.GeminiCli, AcpAgentKinds.Qwen, AcpAgentKinds.OpenCode, AcpAgentKinds.Goose };

        public static string InstallCommand(AcpAgentKind k) { var s = SpecFor(k); return s == null ? null : s.Install; }

        /// <summary>Users can opt out (setting acpPreferNativeAdapters=false) to force the headless CLIs.</summary>
        public static bool PrefersAdapters { get { return Defaults.Bool("acpPreferNativeAdapters", true); } }

        static readonly object _gate = new object();
        static readonly Dictionary<string, KeyValuePair<AcpAdapterResolution, DateTime>> _cache = new Dictionary<string, KeyValuePair<AcpAdapterResolution, DateTime>>();
        const double TtlSeconds = 600;

        public static AcpAdapterResolution Cached(AcpAgentKind k)
        {
            lock (_gate)
            {
                var hits = _cache.Where(kv => kv.Key.StartsWith(k.Raw + "|", StringComparison.Ordinal)).OrderByDescending(kv => kv.Value.Value).ToList();
                return hits.Count > 0 ? hits[0].Value.Key : null;
            }
        }

        public static void Invalidate() { lock (_gate) _cache.Clear(); AcpCliCapabilities.Invalidate(); }

        /// <summary>Resolves (blocking, cached 10 min; call off the UI thread) whether a kind can run through ACP. Null for kinds without an adapter.</summary>
        public static AcpAdapterResolution Resolve(AcpAgentKind kind, string agentExecutable, bool force)
        {
            var spec = SpecFor(kind);
            if (spec == null) return null;
            string key = kind.Raw + "|" + (agentExecutable ?? "");
            lock (_gate)
            {
                KeyValuePair<AcpAdapterResolution, DateTime> hit;
                if (!force && _cache.TryGetValue(key, out hit) && (DateTime.UtcNow - hit.Value).TotalSeconds < TtlSeconds) return hit.Key;
            }
            var r = new AcpAdapterResolution { Kind = kind, InstallCommand = spec.Install };
            if (spec.Mode == "dedicated")
            {
                string found = null;
                foreach (var n in spec.Values) { found = AcpLoginShellPath.Resolve(n); if (found != null) break; }
                r.Executable = found;
                r.AdapterLabel = found != null ? Path.GetFileNameWithoutExtension(found) : spec.Values[0];
            }
            else
            {
                string exe = agentExecutable ?? AcpLoginShellPath.Resolve(kind.DefaultCommand);
                string baseName = exe != null ? Path.GetFileNameWithoutExtension(exe) : kind.DefaultCommand;
                r.UsesAgentBinary = true;
                if (spec.Mode == "flag")
                {
                    string matched = null;
                    if (exe != null) { string help = AcpCliCapabilities.HelpText(exe); matched = spec.Values.FirstOrDefault(c => help.Contains(c)); }
                    r.Executable = matched == null ? null : exe;
                    if (matched != null) r.Arguments.Add(matched);
                    r.AdapterLabel = baseName + " " + (matched ?? spec.Values[0]);
                }
                else if (spec.Mode == "subcommand")
                {
                    bool supported = false;
                    if (exe != null) supported = Regex.IsMatch(AcpCliCapabilities.HelpText(exe), @"(^|\s)" + Regex.Escape(spec.Values[0]) + @"(\s|$)", RegexOptions.Multiline);
                    r.Executable = supported ? exe : null;
                    if (supported) r.Arguments.Add(spec.Values[0]);
                    r.AdapterLabel = baseName + " " + spec.Values[0];
                }
                else
                {
                    r.Executable = exe;
                    r.Arguments.AddRange(spec.Values);
                    r.AdapterLabel = baseName + " " + string.Join(" ", spec.Values);
                }
            }
            lock (_gate) _cache[key] = new KeyValuePair<AcpAdapterResolution, DateTime>(r, DateTime.UtcNow);
            return r;
        }
    }

    /// <summary>`&lt;cli&gt; --help` feature probes, bounded to 8 s and cached per binary (a failed probe = nothing supported).</summary>
    public static class AcpCliCapabilities
    {
        static readonly object _gate = new object();
        static readonly Dictionary<string, string> _help = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);

        public static string CachedHelpText(string exe) { lock (_gate) { string s; return _help.TryGetValue(exe, out s) ? s : null; } }

        public static string HelpText(string exe)
        {
            string cached = CachedHelpText(exe);
            if (cached != null) return cached;
            var res = AcpProcessRunner.Run(exe, new List<string> { "--help" }, AcpToolEnvironment.ForExecutable(exe), null, 8000);
            string text = res.TimedOut ? "" : (res.Stdout ?? "") + "\n" + (res.Stderr ?? "");
            lock (_gate) _help[exe] = text;
            return text;
        }

        public static bool HelpMentions(string exe, string flag) { return HelpText(exe).Contains(flag); }

        public static void Invalidate() { lock (_gate) _help.Clear(); }
    }

    /// <summary>Latest model ids each engine reported live (`agy models`, ACP `session/new`, …), readable from any thread.</summary>
    public static class AcpLiveModelRegistry
    {
        static readonly object _gate = new object();
        static readonly Dictionary<string, List<string>> _models = new Dictionary<string, List<string>>(StringComparer.OrdinalIgnoreCase);
        public static event Action<string> Changed;

        public static void Set(IEnumerable<string> ids, string engineId)
        {
            lock (_gate) _models[engineId] = ids.ToList();
            var h = Changed;
            if (h != null) { try { h(engineId); } catch { } }
        }

        public static List<string> Ids(string engineId)
        {
            lock (_gate) { List<string> l; return _models.TryGetValue(engineId, out l) ? new List<string>(l) : new List<string>(); }
        }
    }

    // ── Process infrastructure ───────────────────────────────────────────────

    public class AcpProcessResult
    {
        public string Stdout = "", Stderr = "";
        public int ExitCode = -1;
        public bool TimedOut;
    }

    /// <summary>Builds Windows command lines (CommandLineToArgvW rules) and unwraps npm `.cmd` shims to `node script.js`
    /// so user text never passes through cmd.exe.</summary>
    public static class AcpCommandLine
    {
        public static string Quote(string a)
        {
            if (a == null) a = "";
            if (a.Length > 0 && a.IndexOfAny(new[] { ' ', '\t', '\n', '\v', '"' }) < 0) return a;
            var sb = new StringBuilder("\"");
            for (int i = 0; i < a.Length; i++)
            {
                int bs = 0;
                while (i < a.Length && a[i] == '\\') { bs++; i++; }
                if (i == a.Length) { sb.Append('\\', bs * 2); break; }
                if (a[i] == '"') { sb.Append('\\', bs * 2 + 1); sb.Append('"'); }
                else { sb.Append('\\', bs); sb.Append(a[i]); }
            }
            sb.Append('"');
            return sb.ToString();
        }

        public static string Join(IEnumerable<string> args) { return string.Join(" ", (args ?? new string[0]).Select(Quote)); }

        public static bool IsBatch(string exe)
        {
            string ext = (Path.GetExtension(exe ?? "") ?? "").ToLowerInvariant();
            return ext == ".cmd" || ext == ".bat";
        }

        /// <summary>For an npm / pnpm / yarn cmd-shim returns (program, leading args) that run the shim's target without cmd.exe; null when
        /// the shim cannot be read. Supports `%~dp0`, `%dp0%`, pnpm `%basedir%`, and extra leading Node flags before `%*`.</summary>
        public static KeyValuePair<string, List<string>>? UnwrapShim(string cmdPath)
        {
            try
            {
                if (!IsBatch(cmdPath) || !File.Exists(cmdPath)) return null;
                string dir = Path.GetDirectoryName(cmdPath);
                string text = File.ReadAllText(cmdPath);
                // Match npm (`"%~dp0\..."`), cmd-shim (`"%dp0%\..."`), and pnpm (`"%basedir%\..."`) with optional Node flags before target or %*
                var m = Regex.Match(text, "(?:node(?:\\.exe)?|\"%?_prog%?\"|\"%NODE_EXE%\"|%NODE_EXE%)?(?:\\s+(--[a-zA-Z0-9_=-]+))?\\s*\"%(?:~?dp0%?|basedir%)\\\\([^\"%]+?)\"\\s+%\\*", RegexOptions.IgnoreCase);
                if (!m.Success)
                    m = Regex.Match(text, "\"%(?:~?dp0%?|basedir%)\\\\([^\"%]+?)\"\\s+%\\*", RegexOptions.IgnoreCase);
                if (!m.Success) return null;
                string flag = m.Groups.Count > 2 ? (m.Groups[1].Value ?? "").Trim() : "";
                string rel = m.Groups.Count > 2 ? m.Groups[2].Value : m.Groups[1].Value;
                string target = Path.GetFullPath(Path.Combine(dir, rel));
                if (!File.Exists(target)) return null;
                string ext = (Path.GetExtension(target) ?? "").ToLowerInvariant();
                if (ext == ".exe") return new KeyValuePair<string, List<string>>(target, new List<string>());
                if (ext == ".js" || ext == ".mjs" || ext == ".cjs" || ext == "")
                {
                    string node = Path.Combine(dir, "node.exe");
                    if (!File.Exists(node)) node = AcpHostService.ResolveExecutablePath("node");
                    if (node == null || IsBatch(node)) return null;
                    var lead = new List<string>();
                    if (flag.Length > 0) lead.Add(flag);
                    lead.Add(target);
                    return new KeyValuePair<string, List<string>>(node, lead);
                }
                return null;
            }
            catch { return null; }
        }
    }

    /// <summary>Kills a whole agent process tree. Each spawned agent goes into its own Job Object with KILL_ON_JOB_CLOSE, so its
    /// node shims, MCP servers and language servers die with it — even if MicroCode itself crashes.</summary>
    public static class AcpJob
    {
        [StructLayout(LayoutKind.Sequential)]
        struct BasicLimit { public long PerProcessUserTimeLimit, PerJobUserTimeLimit; public uint LimitFlags; public UIntPtr MinimumWorkingSetSize, MaximumWorkingSetSize; public uint ActiveProcessLimit; public UIntPtr Affinity; public uint PriorityClass, SchedulingClass; }
        [StructLayout(LayoutKind.Sequential)]
        struct IoCounters { public ulong ReadOperationCount, WriteOperationCount, OtherOperationCount, ReadTransferCount, WriteTransferCount, OtherTransferCount; }
        [StructLayout(LayoutKind.Sequential)]
        struct ExtendedLimit { public BasicLimit BasicLimitInformation; public IoCounters IoInfo; public UIntPtr ProcessMemoryLimit, JobMemoryLimit, PeakProcessMemoryUsed, PeakJobMemoryUsed; }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr CreateJobObject(IntPtr attrs, string name);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetInformationJobObject(IntPtr job, int infoClass, IntPtr info, uint length);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool TerminateJobObject(IntPtr job, uint exitCode);
        [DllImport("kernel32.dll", SetLastError = true)] static extern bool CloseHandle(IntPtr handle);

        const uint KillOnJobClose = 0x2000;

        public static IntPtr CreateFor(Process p)
        {
            if (Environment.OSVersion.Platform != PlatformID.Win32NT) return IntPtr.Zero;
            IntPtr job = IntPtr.Zero;
            try
            {
                job = CreateJobObject(IntPtr.Zero, null);
                if (job == IntPtr.Zero) return IntPtr.Zero;
                var info = new ExtendedLimit();
                info.BasicLimitInformation.LimitFlags = KillOnJobClose;
                int size = Marshal.SizeOf(typeof(ExtendedLimit));
                IntPtr ptr = Marshal.AllocHGlobal(size);
                try
                {
                    Marshal.StructureToPtr(info, ptr, false);
                    if (!SetInformationJobObject(job, 9, ptr, (uint)size) || !AssignProcessToJobObject(job, p.Handle)) { CloseHandle(job); return IntPtr.Zero; }
                }
                finally { Marshal.FreeHGlobal(ptr); }
                return job;
            }
            catch { if (job != IntPtr.Zero) { try { CloseHandle(job); } catch { } } return IntPtr.Zero; }
        }

        public static void Terminate(IntPtr job) { if (job != IntPtr.Zero) { try { TerminateJobObject(job, 1); } catch { } } }
        public static void Close(IntPtr job) { if (job != IntPtr.Zero) { try { CloseHandle(job); } catch { } } }

        public static void KillTree(int pid)
        {
            try { using (var k = Process.Start(new ProcessStartInfo("taskkill", "/T /F /PID " + pid) { CreateNoWindow = true, UseShellExecute = false })) if (k != null) k.WaitForExit(3000); }
            catch (Win32Exception) { }
            catch (InvalidOperationException) { }
        }
    }

    /// <summary>A child process with redirected pipes in its own Job Object. Stdout is read as raw bytes (OnStdout), stderr as a
    /// bounded tail. Writes are serialized; everything is closed and the tree killed by Terminate / Dispose.</summary>
    public sealed class AcpSpawnedProcess : IDisposable
    {
        public readonly Process Proc;
        IntPtr _job;
        readonly object _writeGate = new object();
        Stream _stdin;
        int _exited, _disposed;
        readonly StringBuilder _stderrTail = new StringBuilder();
        public Action<byte[], int> OnStdout;
        public Action OnStdoutClosed;
        public Action OnExit;
        readonly ManualResetEventSlim _stdoutDone = new ManualResetEventSlim(false), _stderrDone = new ManualResetEventSlim(false);

        static readonly object _liveGate = new object();
        static readonly HashSet<AcpSpawnedProcess> _live = new HashSet<AcpSpawnedProcess>();

        AcpSpawnedProcess(Process p) { Proc = p; }

        static AcpSpawnedProcess()
        {
            // the job objects already take every agent tree down with this process; this also covers a normal exit path
            try { AppDomain.CurrentDomain.ProcessExit += delegate { TerminateAllLive(); }; } catch { }
        }

        public int Pid { get { try { return Proc.Id; } catch { return 0; } } }
        public bool IsRunning { get { try { return _disposed == 0 && !Proc.HasExited; } catch { return false; } } }
        public int? ExitCode { get { try { return Proc.HasExited ? (int?)Proc.ExitCode : null; } catch { return null; } } }
        public string StderrTail { get { lock (_stderrTail) return _stderrTail.ToString(); } }
        public bool HasStdin { get { return _stdin != null; } }

        /// <summary>Starts exe with args. A `.cmd` / `.bat` npm shim is unwrapped to its node target; when hasUserText is set and the shim
        /// cannot be unwrapped the launch is refused (cmd.exe would re-parse the text). mergeStderr sends stderr through OnStdout.</summary>
        public static AcpSpawnedProcess Spawn(string exe, IList<string> args, Dictionary<string, string> env, string cwd, bool pipeStdin, bool mergeStderr, bool hasUserText)
        {
            return Spawn(exe, args, env, cwd, pipeStdin, mergeStderr, hasUserText, null);
        }

        /// <summary>wire runs before the pipe readers start, so OnStdout / OnStdoutClosed / OnExit never miss early output.</summary>
        public static AcpSpawnedProcess Spawn(string exe, IList<string> args, Dictionary<string, string> env, string cwd, bool pipeStdin, bool mergeStderr, bool hasUserText, Action<AcpSpawnedProcess> wire)
        {
            string file = exe;
            var argv = new List<string>(args ?? new List<string>());
            if (AcpCommandLine.IsBatch(exe))
            {
                var shim = AcpCommandLine.UnwrapShim(exe);
                if (shim.HasValue) { file = shim.Value.Key; argv.InsertRange(0, shim.Value.Value); }
                else if (hasUserText) throw new InvalidOperationException("'" + Path.GetFileName(exe) + "' is a batch script; MicroCode will not pass prompt text through cmd.exe. Install the agent's ACP adapter or a native executable.");
                else
                {
                    // Safe explicit cmd.exe /d /s /c invocation so paths with spaces + quoted args never get mangled by CreateProcess
                    string comspec = Environment.GetEnvironmentVariable("ComSpec") ?? "cmd.exe";
                    string joined = "\"" + exe + "\"" + (argv.Count > 0 ? " " + AcpCommandLine.Join(argv) : "");
                    return SpawnCommandLine(comspec, "/d /s /c \"" + joined + "\"", env, cwd, pipeStdin, mergeStderr, wire);
                }
            }
            return SpawnCommandLine(file, AcpCommandLine.Join(argv), env, cwd, pipeStdin, mergeStderr, wire);
        }

        /// <summary>Starts file with an already-built command line (used for `cmd.exe /d /s /c "…"`, whose quoting is not argv quoting).</summary>
        public static AcpSpawnedProcess SpawnCommandLine(string file, string arguments, Dictionary<string, string> env, string cwd, bool pipeStdin, bool mergeStderr, Action<AcpSpawnedProcess> wire)
        {
            var psi = new ProcessStartInfo(file, arguments ?? "")
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                WorkingDirectory = !string.IsNullOrEmpty(cwd) && Directory.Exists(cwd) ? cwd : Environment.CurrentDirectory
            };
            if (env != null)
            {
                psi.EnvironmentVariables.Clear();
                foreach (var kv in env) psi.EnvironmentVariables[kv.Key] = kv.Value;
            }
            var p = new Process { StartInfo = psi, EnableRaisingEvents = true };
            var sp = new AcpSpawnedProcess(p);
            if (wire != null) wire(sp);
            p.Exited += delegate { sp.HandleExit(); };
            p.Start();
            sp._job = AcpJob.CreateFor(p);
            lock (_liveGate) _live.Add(sp);
            if (pipeStdin) sp._stdin = p.StandardInput.BaseStream;
            else { try { p.StandardInput.Close(); } catch { } }
            sp.StartReaders(mergeStderr);
            return sp;
        }

        void StartReaders(bool mergeStderr)
        {
            var outStream = Proc.StandardOutput.BaseStream;
            var errStream = Proc.StandardError.BaseStream;
            var t1 = new Thread(() => Pump(outStream, true, _stdoutDone)) { IsBackground = true, Name = "acp-stdout" };
            var t2 = new Thread(() => Pump(errStream, mergeStderr, _stderrDone)) { IsBackground = true, Name = "acp-stderr" };
            t1.Start();
            t2.Start();
        }

        void Pump(Stream s, bool toStdout, ManualResetEventSlim done)
        {
            var buf = new byte[65536];
            try
            {
                int n;
                while ((n = s.Read(buf, 0, buf.Length)) > 0)
                {
                    if (toStdout) { var h = OnStdout; if (h != null) h(buf, n); }
                    else AppendStderr(Encoding.UTF8.GetString(buf, 0, n));
                }
            }
            catch { }
            finally
            {
                done.Set();
                if (ReferenceEquals(done, _stdoutDone)) { var c = OnStdoutClosed; if (c != null) { try { c(); } catch { } } }
            }
        }

        void AppendStderr(string chunk)
        {
            lock (_stderrTail)
            {
                _stderrTail.Append(chunk);
                if (_stderrTail.Length > 8000) _stderrTail.Remove(0, _stderrTail.Length - 4000);
            }
        }

        void HandleExit()
        {
            if (Interlocked.Exchange(ref _exited, 1) == 1) return;
            var h = OnExit;
            if (h != null) { try { h(); } catch { } }
        }

        /// <summary>Waits up to ms for both pipes to drain after exit.</summary>
        public void WaitForPipes(int ms) { _stdoutDone.Wait(ms); _stderrDone.Wait(ms); }

        public bool Write(string line)
        {
            var bytes = Encoding.UTF8.GetBytes(line);
            lock (_writeGate)
            {
                if (_stdin == null) return false;
                try { _stdin.Write(bytes, 0, bytes.Length); _stdin.Flush(); return true; }
                catch { return false; }
            }
        }

        public void CloseStdin()
        {
            lock (_writeGate)
            {
                if (_stdin == null) return;
                try { _stdin.Close(); } catch { }
                _stdin = null;
            }
        }

        /// <summary>Close stdin, give the agent graceMs to exit, then kill the whole tree (job, then taskkill /T as a fallback).</summary>
        public void Terminate(int graceMs)
        {
            CloseStdin();
            bool exited = false;
            try { exited = Proc.WaitForExit(Math.Max(0, graceMs)); } catch { exited = true; }
            AcpJob.Terminate(_job);
            if (!exited && _job == IntPtr.Zero) AcpJob.KillTree(Pid);
            try { if (!Proc.HasExited) Proc.Kill(); } catch { }
        }

        /// <summary>Terminates without blocking the caller.</summary>
        public void TerminateAsync(int graceMs)
        {
            ThreadPool.QueueUserWorkItem(delegate { Terminate(graceMs); Dispose(); });
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref _disposed, 1) == 1) return;
            CloseStdin();
            try { if (!Proc.HasExited) { AcpJob.Terminate(_job); Proc.Kill(); } } catch { }
            AcpJob.Close(_job);
            _job = IntPtr.Zero;
            _stdoutDone.Wait(500);
            try { Proc.StandardOutput.Close(); } catch { }
            try { Proc.StandardError.Close(); } catch { }
            try { Proc.Dispose(); } catch { }
            lock (_liveGate) _live.Remove(this);
        }

        public static int LiveCount { get { lock (_liveGate) return _live.Count; } }

        /// <summary>App exit: kill every agent tree that is still running.</summary>
        public static void TerminateAllLive()
        {
            List<AcpSpawnedProcess> all;
            lock (_liveGate) all = _live.ToList();
            foreach (var p in all) { try { p.Terminate(0); p.Dispose(); } catch { } }
        }
    }

    /// <summary>Bounded one-shot runs (`--help`, `models`, `where`): both pipes drained, tree killed on timeout.</summary>
    public static class AcpProcessRunner
    {
        public static AcpProcessResult Run(string exe, IList<string> args, Dictionary<string, string> env, string cwd, int timeoutMs)
        {
            var res = new AcpProcessResult();
            AcpSpawnedProcess p = null;
            var outBuf = new MemoryStream();
            try
            {
                p = AcpSpawnedProcess.Spawn(exe, args, env, cwd, false, false, false, sp => { sp.OnStdout = (b, n) => { lock (outBuf) outBuf.Write(b, 0, n); }; });
                bool exited = p.Proc.WaitForExit(Math.Max(1, timeoutMs));
                if (!exited) { res.TimedOut = true; p.Terminate(0); }
                p.WaitForPipes(2000);
                res.ExitCode = p.ExitCode ?? -1;
                res.Stderr = p.StderrTail;
            }
            catch (Exception ex) { res.Stderr = ex.Message; }
            finally { if (p != null) p.Dispose(); }
            lock (outBuf) res.Stdout = Encoding.UTF8.GetString(outBuf.ToArray());
            return res;
        }
    }
}
