// `MicroCode.exe --acp-server [--workspace <dir>]` — port of ACPServerService.swift + ACPSessionStore.swift: MicroCode as an
// ACP v1 JSON-RPC 2.0 agent on stdio for Zed / JetBrains / Neovim / VS Code. Durable sessions (session/list, load with history
// replay, resume, close, delete) with transcripts redacted on disk, modes agent / plan, session/cancel, and the legacy NDJSON
// protocol (task, cancel, ping, capabilities). Turns run the MicroCode agent loop with its tools confined to the session cwd;
// tool calls that need approval are asked of the client with session/request_permission.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using MicroCode.Core;

namespace MicroCode.Views
{
    /// <summary>Secret redaction applied to ACP transcripts before they touch disk (AgentPrivacyGuard.sanitize patterns).</summary>
    public static class AcpRedactor
    {
        public const string Placeholder = "[REDACTED_SECRET_FOR_PRIVACY]";
        static readonly Regex[] Plain =
        {
            new Regex(@"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----"),
            new Regex(@"\beyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\b"),
            new Regex(@"\bmci-live-[A-Za-z0-9_-]{12,}\b"),
            new Regex(@"\bsk-ant-[A-Za-z0-9_-]{20,}\b"),
            new Regex(@"\bsk-[A-Za-z0-9_-]{20,}\b"),
            new Regex(@"\bAIza[0-9A-Za-z_-]{30,}\b"),
            new Regex(@"\b(?:ghp|gho|ghu|ghs|ghr)_[0-9A-Za-z]{30,}\b|\bgithub_pat_[0-9A-Za-z_]{70,}\b"),
            new Regex(@"\b(?:AKIA|ABIA|ACCA|ASIA)[0-9A-Z]{16}\b"),
            new Regex(@"(?i)\bBearer\s+[A-Za-z0-9\-_\.=]{20,}\b")
        };
        static readonly Regex DbUri = new Regex(@"\b((?:postgres|postgresql|mysql|mongodb(?:\+srv)?|redis|amqp)://[^:\s@]+):([^@\s]+)@([^\s]+)");
        static readonly Regex Assignment = new Regex(@"(?i)\b(api[_-]?key|apikey|secret[_-]?key|client[_-]?secret|auth[_-]?token|access[_-]?token|password|passwd|pwd)\s*[:=]\s*[""']([^""'\r\n]{8,})[""']");

        public static string Sanitize(string text)
        {
            if (string.IsNullOrEmpty(text)) return text;
            string r = text;
            foreach (var p in Plain) r = p.Replace(r, Placeholder);
            r = DbUri.Replace(r, "$1:[REDACTED_PASSWORD]@$3");
            r = Assignment.Replace(r, "$1 = \"" + Placeholder + "\"");
            return r;
        }
    }

    public class AcpTranscriptEntry { public string Role = "user"; public string Text = ""; }

    public class AcpSessionRecord
    {
        public string SessionId = "", Cwd = "", Title, ModeId = "agent", ModelId;
        public DateTime CreatedAt = DateTime.UtcNow, UpdatedAt = DateTime.UtcNow;
        public List<AcpTranscriptEntry> Transcript = new List<AcpTranscriptEntry>();
    }

    /// <summary>Durable sessions for `--acp-server`: one JSON file per session id (ids validated), transcripts redacted.</summary>
    public class AcpSessionStore
    {
        public readonly string Directory;
        readonly Func<string, string> _redact;

        public AcpSessionStore(string directory, Func<string, string> redact)
        {
            Directory = directory;
            _redact = redact ?? (s => s);
            try { System.IO.Directory.CreateDirectory(directory); } catch { }
        }

        public static string DefaultDirectory() { return Path.Combine(Defaults.Dir, "acp-sessions"); }

        /// <summary>Session ids come from clients on load / resume / delete: only our own safe format is accepted as a file name.</summary>
        public static bool IsValidSessionId(string id)
        {
            return !string.IsNullOrEmpty(id) && id.Length <= 64 && id.All(c => (c < 128 && char.IsLetterOrDigit(c)) || c == '_' || c == '-');
        }

        string FileFor(string id) { return IsValidSessionId(id) ? Path.Combine(Directory, id + ".json") : null; }

        static string Iso(DateTime d) { return d.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture); }
        static DateTime ParseIso(string s)
        {
            DateTime d;
            return DateTime.TryParse(s ?? "", CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal, out d) ? d : DateTime.UtcNow;
        }

        public void Save(AcpSessionRecord r)
        {
            string f = FileFor(r.SessionId);
            if (f == null) return;
            var d = AcpJson.D("sessionId", r.SessionId, "cwd", r.Cwd, "title", r.Title == null ? null : _redact(r.Title), "createdAt", Iso(r.CreatedAt), "updatedAt", Iso(r.UpdatedAt), "modeId", r.ModeId, "modelId", r.ModelId,
                "transcript", r.Transcript.Select(e => (object)AcpJson.D("role", e.Role, "text", _redact(e.Text))).ToList());
            try
            {
                string tmp = f + ".tmp";
                File.WriteAllText(tmp, DJ.Ser(d), new UTF8Encoding(false));
                if (File.Exists(f)) File.Replace(tmp, f, null); else File.Move(tmp, f);
            }
            catch { }
        }

        public AcpSessionRecord Load(string id)
        {
            string f = FileFor(id);
            if (f == null || !File.Exists(f)) return null;
            try { return Parse(DJ.Obj(File.ReadAllText(f))); } catch { return null; }
        }

        static AcpSessionRecord Parse(Dictionary<string, object> o)
        {
            if (o == null || AcpJson.Str(o, "sessionId") == null) return null;
            return new AcpSessionRecord
            {
                SessionId = AcpJson.Str(o, "sessionId"), Cwd = AcpJson.Str(o, "cwd") ?? "", Title = AcpJson.Str(o, "title"),
                ModeId = AcpJson.Str(o, "modeId") ?? "agent", ModelId = AcpJson.Str(o, "modelId"),
                CreatedAt = ParseIso(AcpJson.Str(o, "createdAt")), UpdatedAt = ParseIso(AcpJson.Str(o, "updatedAt")),
                Transcript = (AcpJson.Objs(o, "transcript") ?? new List<Dictionary<string, object>>()).Select(e => new AcpTranscriptEntry { Role = AcpJson.Str(e, "role") == "agent" ? "agent" : "user", Text = AcpJson.Str(e, "text") ?? "" }).ToList()
            };
        }

        public void Delete(string id)
        {
            string f = FileFor(id);
            if (f != null) { try { File.Delete(f); } catch { } }
        }

        /// <summary>session/list: newest first, optional exact cwd filter, opaque cursor (base64 offset), 50 per page.</summary>
        public List<AcpSessionRecord> List(string cwd, string cursor, int pageSize, out string nextCursor)
        {
            nextCursor = null;
            var records = new List<AcpSessionRecord>();
            try
            {
                foreach (var f in System.IO.Directory.GetFiles(Directory, "*.json"))
                {
                    try { var r = Parse(DJ.Obj(File.ReadAllText(f))); if (r != null) records.Add(r); } catch { }
                }
            }
            catch { }
            if (cwd != null) records = records.Where(r => r.Cwd == cwd).ToList();
            records = records.OrderByDescending(r => r.UpdatedAt).ThenBy(r => r.SessionId, StringComparer.Ordinal).ToList();
            int offset = 0;
            if (!string.IsNullOrEmpty(cursor))
            {
                try { offset = int.Parse(Encoding.UTF8.GetString(Convert.FromBase64String(cursor)), CultureInfo.InvariantCulture); } catch { offset = 0; }
            }
            if (offset < 0 || offset >= records.Count) return new List<AcpSessionRecord>();
            int end = Math.Min(records.Count, offset + pageSize);
            if (end < records.Count) nextCursor = Convert.ToBase64String(Encoding.UTF8.GetBytes(end.ToString(CultureInfo.InvariantCulture)));
            return records.GetRange(offset, end - offset);
        }

        public static Dictionary<string, object> SessionInfo(AcpSessionRecord r)
        {
            var info = AcpJson.D("sessionId", r.SessionId, "cwd", r.Cwd, "updatedAt", Iso(r.UpdatedAt));
            if (r.Title != null) info["title"] = r.Title;
            return info;
        }

        /// <summary>session/load history replay: one user_message_chunk / agent_message_chunk per transcript entry.</summary>
        public static List<Dictionary<string, object>> ReplayNotifications(AcpSessionRecord r)
        {
            var list = new List<Dictionary<string, object>>();
            for (int i = 0; i < r.Transcript.Count; i++)
            {
                var e = r.Transcript[i];
                list.Add(AcpJson.D("jsonrpc", "2.0", "method", "session/update", "params", AcpJson.D("sessionId", r.SessionId, "update", AcpJson.D(
                    "sessionUpdate", e.Role == "user" ? "user_message_chunk" : "agent_message_chunk", "messageId", r.SessionId + "-" + i, "content", AcpJson.D("type", "text", "text", e.Text)))));
            }
            return list;
        }

        /// <summary>Title from the first prompt line, bounded to 80 characters.</summary>
        public static string TitleFromPrompt(string prompt)
        {
            string first = (prompt ?? "").Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries).FirstOrDefault() ?? (prompt ?? "");
            string t = first.Trim();
            return t.Length > 80 ? t.Substring(0, 77) + "…" : t;
        }
    }

    /// <summary>Turn executor for the ACP server (replaceable in tests). Returns the agent's final text; streams through emit.</summary>
    public delegate string AcpServerTurnExecutor(AcpServerTurn turn);

    public class AcpServerTurn
    {
        public string SessionId, Workspace, Mode, Model, Prompt;
        public List<ChatMessage> History;
        public CancellationToken Token;
        /// <summary>Streams agent text to the client (agent_message_chunk).</summary>
        public Action<string> EmitText;
        public Action<string> EmitThought;
        /// <summary>Reports a tool call: (toolCallId, title, kind, status in_progress|completed|failed, output or null).</summary>
        public Action<string, string, string, string, string> EmitTool;
        /// <summary>Asks the client for permission (session/request_permission); true = allowed.</summary>
        public Func<string, string, string, Task<bool>> RequestPermission;
    }

    public class AcpServerService
    {
        public static AcpServerService Current { get; private set; }
        public static bool IsServing { get { return Current != null && Current._serving; } }

        readonly Stream _out;
        readonly object _writeGate = new object();
        readonly object _gate = new object();
        readonly string _defaultWorkspace;
        readonly AcpSessionStore _store;
        bool _serving;
        public string ClientName;
        public int RequestCount;
        bool _clientReadText, _clientWriteText, _clientTerminal;

        readonly Dictionary<string, string> _sessions = new Dictionary<string, string>();               // sid → cwd
        readonly Dictionary<string, string> _modes = new Dictionary<string, string>();
        readonly Dictionary<string, string> _models = new Dictionary<string, string>();
        readonly Dictionary<string, List<ChatMessage>> _history = new Dictionary<string, List<ChatMessage>>();
        readonly Dictionary<string, CancellationTokenSource> _active = new Dictionary<string, CancellationTokenSource>();
        readonly Dictionary<string, StringBuilder> _turnText = new Dictionary<string, StringBuilder>();
        readonly Dictionary<string, TaskCompletionSource<Dictionary<string, object>>> _clientRequests = new Dictionary<string, TaskCompletionSource<Dictionary<string, object>>>();
        int _clientRequestCounter;

        /// <summary>Test hook / alternative engine; default runs the MicroCode agent loop confined to the session cwd.</summary>
        public AcpServerTurnExecutor Executor;

        public AcpServerService(Stream output, string defaultWorkspace, AcpSessionStore store)
        {
            _out = output;
            _defaultWorkspace = string.IsNullOrEmpty(defaultWorkspace) ? Environment.CurrentDirectory : defaultWorkspace;
            _store = store ?? new AcpSessionStore(AcpSessionStore.DefaultDirectory(), AcpRedactor.Sanitize);
            Executor = DefaultExecutor;
        }

        /// <summary>Entry point for `--acp-server`: stdout carries only protocol frames (Console output goes to stderr), no window,
        /// in-app approvals disabled; exits when stdin closes.</summary>
        public static int RunHeadless(Application app, string workspace)
        {
            Stream stdout = Console.OpenStandardOutput();
            Stream stdin = Console.OpenStandardInput();
            try { Console.SetOut(Console.Error); } catch { }
            IsolatedApprovals.Headless = true;
            string ws = null;
            try { if (!string.IsNullOrEmpty(workspace)) ws = Path.GetFullPath(workspace); } catch { }
            var server = new AcpServerService(stdout, ws, null);
            Current = server;
            app.ShutdownMode = ShutdownMode.OnExplicitShutdown;
            app.DispatcherUnhandledException += (s, e) => { try { Console.Error.WriteLine("[acp-server] " + e.Exception); } catch { } e.Handled = true; };
            app.Startup += delegate
            {
                var t = new Thread(() =>
                {
                    server.Serve(stdin);
                    try { app.Dispatcher.BeginInvoke(new Action(() => app.Shutdown(0))); } catch { }
                }) { IsBackground = true, Name = "acp-server-stdin" };
                t.Start();
            };
            app.Run();
            server.Stop();
            AcpSpawnedProcess.TerminateAllLive();
            return 0;
        }

        /// <summary>Reads NDJSON frames until EOF and handles each one (prompts run on worker threads).</summary>
        public void Serve(Stream input)
        {
            _serving = true;
            var parser = new AcpNdjsonParser();
            var buf = new byte[65536];
            try
            {
                int n;
                while ((n = input.Read(buf, 0, buf.Length)) > 0)
                    foreach (var msg in parser.Feed(buf, n)) { try { Handle(msg); } catch (Exception ex) { try { Console.Error.WriteLine("[acp-server] " + ex.Message); } catch { } } }
                foreach (var msg in parser.FlushRemaining()) Handle(msg);
            }
            catch (IOException) { }
            catch (ObjectDisposedException) { }
            _serving = false;
        }

        public void Stop()
        {
            _serving = false;
            lock (_gate) { foreach (var c in _active.Values) { try { c.Cancel(); } catch { } } }
        }

        void Write(Dictionary<string, object> json)
        {
            var bytes = Encoding.UTF8.GetBytes(DJ.Ser(json) + "\n");
            lock (_writeGate)
            {
                try { _out.Write(bytes, 0, bytes.Length); _out.Flush(); } catch { }
            }
        }

        public void Handle(Dictionary<string, object> json)
        {
            Interlocked.Increment(ref RequestCount);
            if (AcpJson.Str(json, "jsonrpc") == "2.0") { HandleJsonRpc(json); return; }
            // legacy NDJSON fallback
            string type = AcpJson.Str(json, "type") ?? "";
            object idObj; json.TryGetValue("id", out idObj);
            string reqId = idObj as string ?? Guid.NewGuid().ToString();
            switch (type)
            {
                case "task":
                case "user_message":
                    HandleLegacyTask(reqId, AcpJson.Str(json, "content") ?? AcpJson.Str(json, "message") ?? "");
                    break;
                case "cancel":
                    lock (_gate) foreach (var c in _active.Values) { try { c.Cancel(); } catch { } }
                    Write(AcpJson.D("type", "cancelled", "id", reqId, "message", "Task cancelled"));
                    break;
                case "ping": Write(AcpJson.D("type", "pong", "id", reqId)); break;
                case "capabilities":
                    Write(AcpJson.D("type", "capabilities_response", "id", reqId, "tools", new[] { "read_file", "write_file", "edit_file", "run_terminal", "search_files", "git_status" }));
                    break;
                default:
                    Write(AcpJson.D("type", "error", "id", reqId, "message", "Unknown request type: " + type));
                    break;
            }
        }

        void HandleJsonRpc(Dictionary<string, object> json)
        {
            string method = AcpJson.Str(json, "method");
            object reqId; json.TryGetValue("id", out reqId);
            if (method == null)
            {
                // a response to one of our requests (session/request_permission)
                string key = AcpJson.RpcIdString(reqId);
                TaskCompletionSource<Dictionary<string, object>> tcs = null;
                lock (_gate) if (_clientRequests.TryGetValue(key, out tcs)) _clientRequests.Remove(key);
                if (tcs != null) tcs.TrySetResult(json);
                return;
            }
            var prms = AcpJson.Obj(json, "params") ?? new Dictionary<string, object>();
            switch (method)
            {
                case "initialize":
                {
                    var info = AcpJson.Obj(prms, "clientInfo");
                    if (info != null && AcpJson.Str(info, "name") != null) ClientName = AcpJson.Str(info, "name");
                    var caps = AcpJson.Obj(prms, "clientCapabilities");
                    if (caps != null)
                    {
                        var fs = AcpJson.Obj(caps, "fs");
                        _clientReadText = AcpJson.Bool(fs, "readTextFile") == true;
                        _clientWriteText = AcpJson.Bool(fs, "writeTextFile") == true;
                        _clientTerminal = AcpJson.Bool(caps, "terminal") == true;
                    }
                    if (reqId == null) return;
                    // advertise only what is implemented: no image / audio blocks, client-provided mcpServers are not connected
                    Write(AcpRpc.Result(reqId, AcpJson.D(
                        "protocolVersion", AcpRpc.ProtocolVersion,
                        "agentInfo", AcpJson.D("name", "microcode", "title", "MicroCode for Windows", "version", AcpVersion.Current),
                        "agentCapabilities", AcpJson.D(
                            "loadSession", true,
                            "sessionCapabilities", AcpJson.D("list", new Dictionary<string, object>(), "resume", new Dictionary<string, object>(), "close", new Dictionary<string, object>(), "delete", new Dictionary<string, object>()),
                            "mcpCapabilities", AcpJson.D("http", false, "sse", false),
                            "promptCapabilities", AcpJson.D("image", false, "audio", false, "embeddedContext", true)),
                        "authMethods", new object[0])));
                    break;
                }
                case "authenticate":
                    if (reqId != null) Write(AcpRpc.Result(reqId, null));
                    break;
                case "session/new":
                {
                    if (reqId == null) return;
                    string cwd = AcpJson.Str(prms, "cwd") ?? _defaultWorkspace;
                    string sid = "sess_" + Guid.NewGuid().ToString("N").Substring(0, 16);
                    lock (_gate) { _sessions[sid] = cwd; _modes[sid] = "agent"; _history[sid] = new List<ChatMessage>(); }
                    _store.Save(new AcpSessionRecord { SessionId = sid, Cwd = cwd, ModeId = "agent" });
                    Write(AcpRpc.Result(reqId, AcpJson.D("sessionId", sid, "modes", ModesPayload("agent"))));
                    break;
                }
                case "session/load":
                case "session/resume":
                {
                    if (reqId == null) return;
                    string sid = AcpJson.Str(prms, "sessionId");
                    var record = sid != null ? _store.Load(sid) : null;
                    if (record == null) { Write(AcpRpc.Error(reqId, -32002, "Session not found")); return; }
                    lock (_gate) if (_active.ContainsKey(sid)) { Write(AcpRpc.Error(reqId, -32000, "Session is busy with a running prompt")); return; }
                    RestoreSession(record, AcpJson.Str(prms, "cwd"));
                    // load MUST replay the whole conversation before responding; resume MUST NOT
                    if (method == "session/load") foreach (var n in AcpSessionStore.ReplayNotifications(record)) Write(n);
                    string mode; lock (_gate) mode = _modes.ContainsKey(sid) ? _modes[sid] : "agent";
                    Write(AcpRpc.Result(reqId, AcpJson.D("modes", ModesPayload(mode))));
                    if (record.Title != null) EmitSessionInfo(sid, record.Title, record.UpdatedAt);
                    break;
                }
                case "session/list":
                {
                    if (reqId == null) return;
                    string next;
                    var page = _store.List(AcpJson.Str(prms, "cwd"), AcpJson.Str(prms, "cursor"), 50, out next);
                    var result = AcpJson.D("sessions", page.Select(r => (object)AcpSessionStore.SessionInfo(r)).ToList());
                    if (next != null) result["nextCursor"] = next;
                    Write(AcpRpc.Result(reqId, result));
                    break;
                }
                case "session/close":
                case "session/delete":
                {
                    // both cancel ongoing work and free state; delete also removes the stored session (idempotent)
                    string sid = AcpJson.Str(prms, "sessionId");
                    if (sid != null)
                    {
                        lock (_gate)
                        {
                            CancellationTokenSource c;
                            if (_active.TryGetValue(sid, out c)) { try { c.Cancel(); } catch { } _active.Remove(sid); }
                            _sessions.Remove(sid); _history.Remove(sid); _modes.Remove(sid); _models.Remove(sid); _turnText.Remove(sid);
                        }
                        if (method == "session/delete") _store.Delete(sid);
                    }
                    if (reqId != null) Write(AcpRpc.Result(reqId, null));
                    break;
                }
                case "session/set_mode":
                case "session/setMode":
                {
                    string sid = AcpJson.Str(prms, "sessionId") ?? "default";
                    string modeId = AcpJson.Str(prms, "modeId");
                    if (modeId != null && reqId != null && modeId != "agent" && modeId != "plan") { Write(AcpRpc.Error(reqId, -32602, "Unknown mode: " + modeId)); return; }
                    if (modeId != null)
                    {
                        lock (_gate) _modes[sid] = modeId;
                        UpdateStored(sid, r => r.ModeId = modeId);
                    }
                    if (reqId != null) Write(AcpRpc.Result(reqId, null));
                    break;
                }
                case "session/set_model":
                case "session/setModel":
                {
                    string sid = AcpJson.Str(prms, "sessionId") ?? "default";
                    string modelId = AcpJson.Str(prms, "modelId");
                    if (modelId != null) { lock (_gate) _models[sid] = modelId; UpdateStored(sid, r => r.ModelId = modelId); }
                    if (reqId != null) Write(AcpRpc.Result(reqId, null));
                    break;
                }
                case "session/cancel":
                {
                    string sid = AcpJson.Str(prms, "sessionId");
                    if (sid != null) lock (_gate) { CancellationTokenSource c; if (_active.TryGetValue(sid, out c)) { try { c.Cancel(); } catch { } } }
                    // a notification in ACP v1: only reply if the client sent an id
                    if (reqId != null) Write(AcpRpc.Result(reqId, null));
                    break;
                }
                case "session/prompt":
                {
                    if (reqId == null) return;
                    string sid = AcpJson.Str(prms, "sessionId");
                    bool known;
                    lock (_gate) known = sid != null && _sessions.ContainsKey(sid);
                    if (!known && sid != null) { var stored = _store.Load(sid); if (stored != null) { RestoreSession(stored, null); known = true; } } // prompt on a stored session without resuming
                    if (!known) { Write(AcpRpc.Error(reqId, -32602, "Unknown sessionId; call session/new first")); return; }
                    var text = new StringBuilder();
                    foreach (var block in AcpJson.Objs(prms, "prompt") ?? new List<Dictionary<string, object>>())
                    {
                        string t = AcpJson.Str(block, "text");
                        var res = AcpJson.Obj(block, "resource");
                        if (t != null) { if (text.Length > 0) text.Append('\n'); text.Append(t); }
                        else if (res != null && AcpJson.Str(res, "text") != null) text.Append("\n[File: " + (AcpJson.Str(res, "uri") ?? "context") + "]\n" + AcpJson.Str(res, "text") + "\n");
                    }
                    if (text.Length == 0 && AcpJson.Str(prms, "text") != null) text.Append(AcpJson.Str(prms, "text"));
                    StartPrompt(reqId, sid, text.ToString());
                    break;
                }
                default:
                    // never reply to unknown notifications (JSON-RPC 2.0)
                    if (reqId != null) Write(AcpRpc.Error(reqId, -32601, "Method not found: " + method));
                    break;
            }
        }

        static Dictionary<string, object> ModesPayload(string current)
        {
            return AcpJson.D("currentModeId", current, "availableModes", new object[]
            {
                AcpJson.D("id", "agent", "name", "Autonomous Agent", "description", "Full workspace read/edit/terminal agentic execution"),
                AcpJson.D("id", "plan", "name", "Architect Plan", "description", "Read-only codebase research & architectural blueprint")
            });
        }

        void StartPrompt(object reqId, string sid, string promptText)
        {
            CancellationTokenSource cts;
            string cwd, mode, model;
            List<ChatMessage> history;
            lock (_gate)
            {
                if (_active.ContainsKey(sid)) { Write(AcpRpc.Error(reqId, -32000, "A prompt is already running in this session; cancel it first")); return; }
                cts = new CancellationTokenSource();
                _active[sid] = cts;
                _turnText[sid] = new StringBuilder();
                cwd = _sessions[sid];
                mode = _modes.ContainsKey(sid) ? _modes[sid] : "agent";
                model = _models.ContainsKey(sid) ? _models[sid] : null;
                history = _history.ContainsKey(sid) ? _history[sid] : new List<ChatMessage>();
            }
            var turn = new AcpServerTurn
            {
                SessionId = sid, Workspace = cwd, Mode = mode, Model = model, Prompt = promptText, History = new List<ChatMessage>(history), Token = cts.Token,
                EmitText = t => EmitMessageChunk(sid, t),
                EmitThought = t => EmitThoughtChunk(sid, t),
                EmitTool = (id, title, kind, status, output) => EmitToolUpdate(sid, id, title, kind, status, output),
                RequestPermission = (title, kind, detail) => RequestClientPermission(sid, title, kind, detail, cts.Token)
            };
            Task.Run(() =>
            {
                string stop = "end_turn";
                string error = null;
                try
                {
                    string reply = Executor(turn) ?? "";
                    if (cts.IsCancellationRequested) stop = "cancelled";
                    lock (_gate)
                    {
                        var h = _history.ContainsKey(sid) ? _history[sid] : null;
                        if (h != null)
                        {
                            h.Add(new ChatMessage { Role = "user", Content = promptText });
                            if (reply.Length > 0) h.Add(new ChatMessage { Role = "assistant", Content = reply });
                            if (h.Count > 30) { var first = h[0]; var tail = h.Skip(h.Count - 26).ToList(); h.Clear(); h.Add(first); h.AddRange(tail); }
                        }
                    }
                }
                catch (OperationCanceledException) { stop = "cancelled"; }
                catch (Exception ex)
                {
                    if (cts.IsCancellationRequested || ex.GetBaseException() is OperationCanceledException) stop = "cancelled";
                    else error = ex.GetBaseException().Message;
                }
                lock (_gate) _active.Remove(sid);
                RecordTurn(sid, promptText);
                if (error != null) Write(AcpRpc.Error(reqId, -32000, error));
                else Write(AcpRpc.Result(reqId, AcpJson.D("stopReason", stop)));
            });
        }

        /// <summary>The MicroCode agent loop with tools confined to the session cwd (plan mode = read-only tools).</summary>
        string DefaultExecutor(AcpServerTurn turn)
        {
            string sys = "You are MicroCode AI Agent operating via Agent Client Protocol (ACP v1) in workspace: " + turn.Workspace + ".\nMode: " + turn.Mode.ToUpperInvariant() + ".\n" +
                "Use workspace tools (file_read, replace_in_file, file_write, shell, grep_search, get_diagnostics, swarm_orchestrator) autonomously to inspect, edit, and verify code before presenting your final answer.";
            var history = new List<ChatMessage>(turn.History) { new ChatMessage { Role = "user", Content = turn.Prompt } };
            var started = new Dictionary<ToolStep, string>();
            var cb = new AgentCallbacks
            {
                OnText = t => turn.EmitText(t),
                OnThinking = th => { if (turn.EmitThought != null) turn.EmitThought(th); },
                OnStepStart = step =>
                {
                    string id = "tc_" + Guid.NewGuid().ToString("N").Substring(0, 10);
                    lock (started) started[step] = id;
                    turn.EmitTool(id, ToolTitle(step), ToolKind(step.Name), "in_progress", null);
                },
                OnStep = step =>
                {
                    string id;
                    lock (started) { if (!started.TryGetValue(step, out id)) id = "tc_" + Guid.NewGuid().ToString("N").Substring(0, 10); started.Remove(step); }
                    string output = step.Result ?? "";
                    turn.EmitTool(id, ToolTitle(step), ToolKind(step.Name), step.Ok ? "completed" : "failed", output.Length > 4000 ? output.Substring(0, 4000) : output);
                },
                Approve = (step, args) => turn.RequestPermission(ToolTitle(step), ToolKind(step.Name), AgentRunner.RequestText(step))
            };
            string ws = Directory.Exists(turn.Workspace) ? turn.Workspace : _defaultWorkspace;
            var res = AgentRunner.RunIsolated(ws, ws, history, sys, turn.Mode == "plan", cb, turn.Token, turn.Model).GetAwaiter().GetResult();
            return res.Text ?? "";
        }

        static string ToolKind(string name)
        {
            string l = (name ?? "").ToLowerInvariant();
            if (l.Contains("read") || l.Contains("list") || l.Contains("status") || l.Contains("diff")) return "read";
            if (l.Contains("write") || l.Contains("replace") || l.Contains("patch") || l.Contains("edit")) return "edit";
            if (l.Contains("grep") || l.Contains("search") || l.Contains("find")) return "search";
            if (l.Contains("shell") || l.Contains("run") || l.Contains("test") || l.Contains("compile")) return "execute";
            return "other";
        }

        static string ToolTitle(ToolStep step)
        {
            string target = step.Target ?? step.Path;
            if (string.IsNullOrEmpty(target)) return step.Name ?? "tool";
            return step.Name + ": " + (target.Length > 64 ? target.Substring(0, 61) + "..." : target);
        }

        /// <summary>Asks the client (session/request_permission) and maps its outcome; cancelled / no answer = denied.</summary>
        Task<bool> RequestClientPermission(string sid, string title, string kind, string detail, CancellationToken ct)
        {
            string id = "mc-perm-" + Interlocked.Increment(ref _clientRequestCounter);
            var tcs = new TaskCompletionSource<Dictionary<string, object>>(TaskCreationOptions.RunContinuationsAsynchronously);
            lock (_gate) _clientRequests[id] = tcs;
            ct.Register(() => tcs.TrySetResult(null));
            string tcId = "tc_" + Guid.NewGuid().ToString("N").Substring(0, 10);
            Write(AcpJson.D("jsonrpc", "2.0", "id", id, "method", "session/request_permission", "params", AcpJson.D(
                "sessionId", sid,
                "toolCall", AcpJson.D("toolCallId", tcId, "title", title, "kind", kind, "rawInput", AcpJson.D("description", detail ?? "")),
                "options", new object[]
                {
                    AcpJson.D("optionId", "allow_once", "name", "Allow", "kind", "allow_once"),
                    AcpJson.D("optionId", "reject_once", "name", "Reject", "kind", "reject_once")
                })));
            return tcs.Task.ContinueWith(t =>
            {
                lock (_gate) _clientRequests.Remove(id);
                var resp = t.Result;
                var outcome = AcpJson.Obj(AcpJson.Obj(resp, "result"), "outcome");
                return AcpJson.Str(outcome, "outcome") == "selected" && (AcpJson.Str(outcome, "optionId") ?? "").StartsWith("allow", StringComparison.Ordinal);
            });
        }

        void RestoreSession(AcpSessionRecord r, string cwd)
        {
            string sid = r.SessionId;
            lock (_gate)
            {
                _sessions[sid] = !string.IsNullOrEmpty(cwd) ? cwd : r.Cwd;
                _modes[sid] = r.ModeId;
                if (r.ModelId != null) _models[sid] = r.ModelId;
                _history[sid] = r.Transcript.Skip(Math.Max(0, r.Transcript.Count - 26)).Select(e => new ChatMessage { Role = e.Role == "user" ? "user" : "assistant", Content = e.Text }).ToList();
            }
        }

        void UpdateStored(string sid, Action<AcpSessionRecord> change)
        {
            var r = _store.Load(sid);
            if (r == null) return;
            change(r);
            _store.Save(r);
        }

        /// <summary>Appends the finished turn to the stored transcript; titles the session from its first prompt.</summary>
        void RecordTurn(string sid, string prompt)
        {
            string agentText;
            lock (_gate)
            {
                StringBuilder sb;
                agentText = _turnText.TryGetValue(sid, out sb) ? sb.ToString() : "";
                _turnText.Remove(sid);
            }
            var r = _store.Load(sid);
            if (r == null) return;
            bool firstTitle = r.Title == null;
            if (firstTitle) r.Title = AcpSessionStore.TitleFromPrompt(prompt);
            r.Transcript.Add(new AcpTranscriptEntry { Role = "user", Text = prompt });
            if (agentText.Length > 0) r.Transcript.Add(new AcpTranscriptEntry { Role = "agent", Text = agentText });
            r.UpdatedAt = DateTime.UtcNow;
            _store.Save(r);
            EmitSessionInfo(sid, firstTitle ? r.Title : null, r.UpdatedAt);
        }

        void EmitSessionInfo(string sid, string title, DateTime updatedAt)
        {
            var update = AcpJson.D("sessionUpdate", "session_info_update", "updatedAt", updatedAt.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture));
            if (title != null) update["title"] = title;
            Write(AcpJson.D("jsonrpc", "2.0", "method", "session/update", "params", AcpJson.D("sessionId", sid, "update", update)));
        }

        void EmitMessageChunk(string sid, string text)
        {
            if (string.IsNullOrEmpty(text)) return;
            lock (_gate) { StringBuilder sb; if (_turnText.TryGetValue(sid, out sb)) sb.Append(text); }
            Write(AcpJson.D("jsonrpc", "2.0", "method", "session/update", "params", AcpJson.D("sessionId", sid, "update", AcpJson.D(
                "sessionUpdate", "agent_message_chunk", "content", AcpJson.D("type", "text", "text", text)))));
        }

        void EmitThoughtChunk(string sid, string text)
        {
            if (string.IsNullOrEmpty(text)) return;
            Write(AcpJson.D("jsonrpc", "2.0", "method", "session/update", "params", AcpJson.D("sessionId", sid, "update", AcpJson.D(
                "sessionUpdate", "agent_thought_chunk", "content", AcpJson.D("type", "text", "text", text)))));
        }

        void EmitToolUpdate(string sid, string id, string title, string kind, string status, string output)
        {
            Dictionary<string, object> update;
            if (status == "in_progress") update = AcpJson.D("sessionUpdate", "tool_call", "toolCallId", id, "title", title, "kind", kind, "status", "in_progress");
            else update = AcpJson.D("sessionUpdate", "tool_call_update", "toolCallId", id, "status", status,
                "content", new object[] { AcpJson.D("type", "content", "content", AcpJson.D("type", "text", "text", output ?? "")) });
            Write(AcpJson.D("jsonrpc", "2.0", "method", "session/update", "params", AcpJson.D("sessionId", sid, "update", update)));
        }

        void HandleLegacyTask(string reqId, string content)
        {
            string key = "legacy:" + reqId;
            var cts = new CancellationTokenSource();
            lock (_gate) _active[key] = cts;
            Write(AcpJson.D("type", "task_started", "id", reqId, "message", "Processing task"));
            Task.Run(async () =>
            {
                var full = new StringBuilder();
                try
                {
                    var cb = new AgentCallbacks { OnText = t => { full.Append(t); Write(AcpJson.D("type", "text", "id", reqId, "content", t)); } };
                    var history = new List<ChatMessage> { new ChatMessage { Role = "user", Content = content } };
                    await AgentRunner.Run(history, "You are MicroCode AI Agent operating in " + _defaultWorkspace + ".", false, true, null, cb, cts.Token);
                    if (cts.IsCancellationRequested)
                        Write(AcpJson.D("type", "cancelled", "id", reqId, "message", "Task cancelled"));
                    else
                        Write(AcpJson.D("type", "result", "id", reqId, "session_id", Guid.NewGuid().ToString(), "result", full.ToString()));
                }
                catch (OperationCanceledException)
                {
                    Write(AcpJson.D("type", "cancelled", "id", reqId, "message", "Task cancelled"));
                }
                catch (Exception ex) { Write(AcpJson.D("type", "error", "id", reqId, "message", ex.GetBaseException().Message)); }
                finally
                {
                    lock (_gate) _active.Remove(key);
                    try { cts.Dispose(); } catch { }
                }
            });
        }
    }
}
