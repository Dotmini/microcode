// ACP agent session — port of ACPAgentSession in MicroCode/Services/AgentCore/ACPHostService.swift.
// One external coding agent: a persistent ACP process (initialize → session/new | session/resume → session/prompt streaming
// session/update → session/cancel) or the vendor headless CLI when no ACP adapter is installed. The agent's requests
// (fs/read_text_file, fs/write_text_file, terminal/*, session/request_permission) are answered here, restricted to the
// workspace. All state is guarded by one lock; events are delivered in order to EventRaised and to the current turn.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using MicroCode.Core;

namespace MicroCode.Views
{
    /// <summary>Persistent agent configuration (ACPAgentConfig).</summary>
    public class AcpAgentConfig
    {
        public string Id = Guid.NewGuid().ToString();
        public string Name = "";
        public string KindRaw = "custom";
        public string Command = "";
        public List<string> Arguments = new List<string>();
        public Dictionary<string, string> Environment = new Dictionary<string, string>();
        public AcpPermissionMode PermissionMode = AcpPermissionMode.ReviewEach;
        public bool IsEnabled = true, AutoDetected;
        public DateTime? LastConnected;

        public AcpAgentKind Kind { get { return AcpAgentKinds.Find(KindRaw) ?? AcpAgentKinds.Custom; } }

        public static AcpAgentConfig DefaultFor(AcpAgentKind kind, string command)
        {
            return new AcpAgentConfig { Name = kind.DisplayName, KindRaw = kind.Raw, Command = command ?? "", AutoDetected = true };
        }

        public AcpAgentConfig Clone()
        {
            return new AcpAgentConfig
            {
                Id = Id, Name = Name, KindRaw = KindRaw, Command = Command, Arguments = new List<string>(Arguments),
                Environment = new Dictionary<string, string>(Environment), PermissionMode = PermissionMode, IsEnabled = IsEnabled,
                AutoDetected = AutoDetected, LastConnected = LastConnected
            };
        }
    }

    /// <summary>Result of one turn: the streamed agent text and how the turn ended.</summary>
    public class AcpTurnResult
    {
        public string Text = "";
        public string StopReason = "";
        public string Error;
        public bool Superseded;
        public int? TokensUsed;
        public bool Success { get { return Error == null && !Superseded; } }
    }

    /// <summary>One prompt's event stream (the Swift AsyncStream per turn). Finished by the turn-ending event, by a newer turn, or by stop().</summary>
    public class AcpTurn
    {
        public Action<AcpEvent> OnEvent;
        internal readonly TaskCompletionSource<AcpTurnResult> Tcs = new TaskCompletionSource<AcpTurnResult>(TaskCreationOptions.RunContinuationsAsynchronously);
        internal readonly StringBuilder Text = new StringBuilder();
        public Task<AcpTurnResult> Completion { get { return Tcs.Task; } }
    }

    /// <summary>`terminal/create` command run for the agent (ACPManagedTerminal): output retained up to a byte limit.</summary>
    public sealed class AcpManagedTerminal
    {
        public readonly string Id;
        public AcpSpawnedProcess Process;
        readonly object _gate = new object();
        readonly MemoryStream _buf = new MemoryStream();
        readonly int _limit;
        bool _truncated;
        public const int DefaultByteLimit = 1000000;

        public AcpManagedTerminal(string id, int? outputByteLimit)
        {
            Id = id;
            _limit = Math.Max(1, outputByteLimit ?? DefaultByteLimit);
        }

        /// <summary>Keeps at most the byte limit, dropping the oldest output at a UTF-8 character boundary.</summary>
        public void Append(byte[] data, int count)
        {
            lock (_gate)
            {
                _buf.Write(data, 0, count);
                if (_buf.Length <= _limit) return;
                var all = _buf.ToArray();
                int cut = all.Length - _limit;
                while (cut < all.Length && (all[cut] & 0xC0) == 0x80) cut++;
                _buf.SetLength(0);
                _buf.Write(all, cut, all.Length - cut);
                _truncated = true;
            }
        }

        public string Output { get { lock (_gate) return Encoding.UTF8.GetString(_buf.ToArray()); } }
        public bool Truncated { get { lock (_gate) return _truncated; } }

        /// <summary>ACP TerminalExitStatus, null while running.</summary>
        public Dictionary<string, object> ExitStatus
        {
            get
            {
                if (Process.IsRunning) return null;
                int? code = Process.ExitCode;
                return AcpJson.D("exitCode", code.HasValue ? (object)code.Value : null, "signal", null);
            }
        }

        public void Kill() { Process.Terminate(1500); }
        public void Release() { Process.TerminateAsync(1500); }
    }

    public class AcpAgentSession
    {
        public const int MaxRetainedEvents = 1500;
        /// <summary>How long Stop() waits for the agent's stopReason after session/cancel.</summary>
        public static int CancelGraceMs = 1500;
        /// <summary>Bound for initialize / session/new / session/resume.</summary>
        public static int HandshakeTimeoutMs = 30000;
        /// <summary>fs/read_text_file and fs/write_text_file refuse files larger than this.</summary>
        public const long MaxFileBytes = 20L * 1024 * 1024;

        readonly object _gate = new object();
        AcpAgentConfig _config;

        // published state (read under the lock through the properties)
        string _state = "disconnected", _stateError;
        readonly List<AcpEvent> _events = new List<AcpEvent>();
        readonly StringBuilder _streamingText = new StringBuilder();
        readonly List<AcpPermissionRequest> _pendingPermissions = new List<AcpPermissionRequest>();
        string _sessionId, _model, _transportLabel, _sessionTitle, _currentModelId, _currentModeId;
        bool _usingAcpTransport;
        List<AcpSessionModel> _availableModels = new List<AcpSessionModel>();
        List<AcpSessionMode> _availableModes = new List<AcpSessionMode>();
        List<AcpConfigOption> _configOptions = new List<AcpConfigOption>();
        List<AcpCommand> _availableCommands = new List<AcpCommand>();
        AcpUsage _contextUsage;
        DateTime? _taskStart;

        // process + protocol bookkeeping
        AcpSpawnedProcess _proc;
        AcpNdjsonParser _parser = new AcpNdjsonParser();
        Guid _generation = Guid.NewGuid();
        Guid? _pendingLaunchToken;
        int _rpcCounter = 1;
        string _workspace = "";
        class PendingRpc { public string Method, Payload; public Timer Timeout; }
        readonly Dictionary<int, PendingRpc> _pending = new Dictionary<int, PendingRpc>();
        string _pendingPromptText;
        int? _activePromptId;
        string _promptQueuedBehindCancel;
        int? _promptGateId;
        string _gatedPromptText;
        string _requestedModelId, _lastUnavailableReported, _launchedWithModelArgument;
        string _modelControl = "none"; // none | setModel | config:<id>
        bool _didAttemptAuth;
        string _resumeTarget;
        /// <summary>Unanswered ACP permission requests: per-process key ("&lt;rpcId&gt;@&lt;generation prefix&gt;") → the agent's JSON-RPC id.
        /// Agent ids restart at 0 in every process, so a stale card from a stopped process can never answer the next process.</summary>
        readonly Dictionary<string, object> _openPermissions = new Dictionary<string, object>();
        bool _isStopping, _exitObserved, _stdoutClosed, _exitFinalized;
        readonly List<AcpEvent> _pendingYield = new List<AcpEvent>();
        int _batchDepth;
        Dictionary<string, object> _agentCaps = new Dictionary<string, object>();
        List<string> _authMethodIds = new List<string>();
        bool _didReceiveClaudeDelta;
        bool? _currentLaunchIsAcp;
        AcpTurnResult _codexCompletion;
        readonly Dictionary<string, AcpManagedTerminal> _terminals = new Dictionary<string, AcpManagedTerminal>();
        AcpTurn _turn;

        /// <summary>Every event in order (called under the session lock: handlers must not block; marshal to the UI thread).</summary>
        public event Action<AcpAgentSession, AcpEvent> EventRaised;
        /// <summary>State / model / permission list changed (same rules as EventRaised).</summary>
        public event Action<AcpAgentSession> Changed;
        /// <summary>When true a chat view shows permission cards and answers them; otherwise requests go to IsolatedApprovals ("acp").</summary>
        public bool InteractivePermissions;

        /// <summary>Switches permission handling; turning cards off hands every unanswered request to IsolatedApprovals so none hangs.</summary>
        public void SetInteractivePermissions(bool on)
        {
            lock (_gate)
            {
                InteractivePermissions = on;
                if (on) return;
                foreach (var req in _pendingPermissions.Where(p => p.IsApproved == null && _openPermissions.ContainsKey(p.Id)).ToList()) ResolvePermission(req);
                FlushPendingYields();
            }
        }

        public AcpAgentSession(AcpAgentConfig config)
        {
            var c = config.Clone();
            if (!c.Kind.SupportsEffortFlag) c.Arguments = AcpAgentDetection.StripEffortArguments(c.Arguments);
            _config = c;
        }

        // ── public state ─────────────────────────────────────────────────────

        public string Id { get { return _config.Id; } }
        public AcpAgentConfig Config { get { lock (_gate) return _config.Clone(); } }
        public string State { get { lock (_gate) return _state; } }
        public string StateError { get { lock (_gate) return _stateError; } }
        public bool IsRunningTask { get { lock (_gate) return _state == "running"; } }
        public bool IsActive { get { lock (_gate) return _state == "ready" || _state == "running"; } }
        public string StatusLabel
        {
            get
            {
                lock (_gate)
                {
                    switch (_state)
                    {
                        case "connecting": return "Connecting…";
                        case "initializing": return "Initializing…";
                        case "ready": return "Ready";
                        case "running": return "Running";
                        case "error": return "Error: " + (_stateError ?? "");
                        default: return "Disconnected";
                    }
                }
            }
        }
        public string SessionId { get { lock (_gate) return _sessionId; } }
        public string Model { get { lock (_gate) return _model; } }
        public string StreamingText { get { lock (_gate) return _streamingText.ToString(); } }
        public List<AcpEvent> Events { get { lock (_gate) return new List<AcpEvent>(_events); } }
        public List<AcpPermissionRequest> PendingPermissions { get { lock (_gate) return new List<AcpPermissionRequest>(_pendingPermissions); } }
        public List<AcpSessionModel> AvailableModels { get { lock (_gate) return new List<AcpSessionModel>(_availableModels); } }
        public string CurrentModelId { get { lock (_gate) return _currentModelId; } }
        public List<AcpSessionMode> AvailableModes { get { lock (_gate) return new List<AcpSessionMode>(_availableModes); } }
        public string CurrentModeId { get { lock (_gate) return _currentModeId; } }
        public List<AcpConfigOption> ConfigOptions { get { lock (_gate) return new List<AcpConfigOption>(_configOptions); } }
        public List<AcpCommand> AvailableCommands { get { lock (_gate) return new List<AcpCommand>(_availableCommands); } }
        public string TransportLabel { get { lock (_gate) return _transportLabel; } }
        public bool IsUsingAcpTransport { get { lock (_gate) return _usingAcpTransport; } }
        public AcpUsage ContextUsage { get { lock (_gate) return _contextUsage; } }
        public string SessionTitle { get { lock (_gate) return _sessionTitle; } }
        public int ElapsedSeconds { get { lock (_gate) return _taskStart.HasValue ? (int)(DateTime.Now - _taskStart.Value).TotalSeconds : 0; } }
        public Dictionary<string, object> AgentCapabilities { get { lock (_gate) return _agentCaps; } }
        /// <summary>Process generation prefix used in permission keys.</summary>
        public string GenerationPrefix { get { lock (_gate) return GenPrefix(); } }

        string GenPrefix() { return _generation.ToString("N").Substring(0, 8); }

        bool IsStandardAcp
        {
            get
            {
                if (_currentLaunchIsAcp.HasValue) return _currentLaunchIsAcp.Value;
                return ConfigSpeaksAcp;
            }
        }

        bool ConfigSpeaksAcp
        {
            get
            {
                if (_config.Kind == AcpAgentKinds.Goose) return true; // `goose acp` natively speaks ACP v1
                return AcpAgentDetection.IsAcp(_config.Command, _config.Arguments);
            }
        }

        public void SyncConfig(AcpAgentConfig updated)
        {
            var c = updated.Clone();
            if (!c.Kind.SupportsEffortFlag) c.Arguments = AcpAgentDetection.StripEffortArguments(c.Arguments);
            lock (_gate) _config = c;
        }

        public void UpdatePermissionMode(AcpPermissionMode mode) { lock (_gate) _config.PermissionMode = mode; }

        // ── lifecycle ────────────────────────────────────────────────────────

        void SetState(string s, string err)
        {
            _state = s;
            _stateError = err;
            RaiseChanged();
        }

        void RaiseChanged()
        {
            var h = Changed;
            if (h != null) { try { h(this); } catch (Exception ex) { Debug.WriteLine("acp changed handler: " + ex.Message); } }
        }

        /// <summary>Terminates the process resources (new generation) without finishing the current turn.</summary>
        void TerminateCurrentProcess()
        {
            _generation = Guid.NewGuid();
            _pendingLaunchToken = null;
            foreach (var t in _terminals.Values) t.Release();
            _terminals.Clear();
            foreach (var p in _pending.Values) if (p.Timeout != null) p.Timeout.Dispose();
            _pending.Clear();
            _activePromptId = null;
            _promptQueuedBehindCancel = null;
            _promptGateId = null;
            _gatedPromptText = null;
            _resumeTarget = null;
            _openPermissions.Clear();
            var proc = _proc;
            _proc = null;
            if (proc != null)
            {
                proc.OnStdout = null;
                proc.OnExit = null;
                proc.OnStdoutClosed = null;
                // whole tree (job object), after a grace period, off the caller's thread
                proc.TerminateAsync(2000);
            }
            _parser = new AcpNdjsonParser();
            _taskStart = null;
        }

        void WriteRpc(Dictionary<string, object> payload)
        {
            var proc = _proc;
            if (proc == null) return;
            proc.Write(DJ.Ser(payload) + "\n");
        }

        int NextRequestId() { return _rpcCounter++; }

        /// <summary>Records an outgoing request; with timeoutMs, an unanswered request is failed after that long.</summary>
        void Track(int id, string method, string payload, int? timeoutMs)
        {
            var p = new PendingRpc { Method = method, Payload = payload };
            if (timeoutMs.HasValue)
            {
                var gen = _generation;
                int ms = timeoutMs.Value;
                p.Timeout = new Timer(_ =>
                {
                    lock (_gate)
                    {
                        PendingRpc hit;
                        if (_generation != gen || !_pending.TryGetValue(id, out hit) || hit != p) return;
                        _pending.Remove(id);
                        HandleRequestTimeout(method, id, ms);
                        FlushPendingYields();
                    }
                }, null, ms, Timeout.Infinite);
            }
            _pending[id] = p;
        }

        public AcpTurn Start(string task, string workspacePath, string model) { return Start(task, workspacePath, model, null); }

        /// <summary>Starts (or continues) a turn and returns its stream. A prompt sent while a turn runs cancels that turn and runs
        /// once the cancelled turn's response arrives.</summary>
        public AcpTurn Start(string task, string workspacePath, string model, Action<AcpEvent> onEvent)
        {
            var turn = new AcpTurn { OnEvent = onEvent };
            lock (_gate)
            {
                // one stream per turn: end the previous consumer's stream instead of orphaning it
                FinishTurn(new AcpTurnResult { Superseded = true });
                _turn = turn;
                string previousWorkspace = _workspace;
                _workspace = workspacePath ?? "";
                if (model != null)
                {
                    _model = model;
                    string requested = NormalizedRequestedModel(model);
                    if (requested != _requestedModelId) _lastUnavailableReported = null;
                    _requestedModelId = requested;
                }

                if (_isStopping) FinalizeStop(false);

                if (IsStandardAcp && _proc != null && _proc.IsRunning && !NeedsRelaunchForModelChange())
                {
                    _streamingText.Clear();
                    _taskStart = DateTime.Now;
                    if (string.IsNullOrEmpty(_sessionId))
                    {
                        _pendingPromptText = task; // handshake in flight: this prompt replaces the queued one
                        return turn;
                    }
                    if (previousWorkspace.Length > 0 && !SamePath(previousWorkspace, _workspace))
                    {
                        // a session's cwd is fixed at session/new: open a new session in the new workspace
                        _pendingPromptText = task;
                        _sessionId = null;
                        SetState("initializing", null);
                        SendSessionNew();
                        return turn;
                    }
                    if (_activePromptId.HasValue)
                    {
                        _promptQueuedBehindCancel = task;
                        SetState("running", null);
                        WriteRpc(AcpRpc.SessionCancel(_sessionId));
                        CancelOpenPermissionRequests();
                        return turn;
                    }
                    SetState("running", null);
                    DispatchPrompt(task);
                    return turn;
                }

                TerminateCurrentProcess();
                SetState("connecting", null);
                var token = Guid.NewGuid();
                _pendingLaunchToken = token;
                var cfg = _config.Clone();
                string reqModel = _requestedModelId;
                Task.Run(() =>
                {
                    LaunchPlan plan = null;
                    string failure = null;
                    try { plan = MakeLaunchPlan(cfg, reqModel, out failure); }
                    catch (Exception ex) { failure = ex.Message; }
                    lock (_gate)
                    {
                        if (_pendingLaunchToken != token) return;
                        _pendingLaunchToken = null;
                        if (plan == null) FailLaunch(failure ?? MissingExecutableMessage());
                        else LaunchSubprocess(plan, task, _workspace);
                    }
                });
            }
            return turn;
        }

        /// <summary>Runs one turn to completion (or timeout / cancellation, which stop the agent).</summary>
        public AcpTurnResult RunTurn(string task, string workspacePath, string model, Action<AcpEvent> onEvent, int timeoutMs, CancellationToken ct)
        {
            var turn = Start(task, workspacePath, model, onEvent);
            try
            {
                if (!turn.Completion.Wait(timeoutMs > 0 ? timeoutMs : Timeout.Infinite, ct))
                {
                    Stop();
                    return new AcpTurnResult { Text = turn.Text.ToString(), Error = "ACP agent timed out after " + timeoutMs + " ms." };
                }
                return turn.Completion.Result;
            }
            catch (OperationCanceledException)
            {
                Stop();
                return new AcpTurnResult { Text = turn.Text.ToString(), Error = "cancelled", StopReason = "cancelled" };
            }
        }

        class LaunchPlan
        {
            public string Executable;
            public List<string> Arguments; // null = headless args built at launch time
            public bool UsesAcp;
            public string Label, ModelArgument;
            public bool ClaudePermissionPrompts;
        }
        bool _headlessClaudePermissionPrompts;

        /// <summary>The configured ACP command, else an installed ACP adapter, else the vendor headless CLI.</summary>
        LaunchPlan MakeLaunchPlan(AcpAgentConfig cfg, string requestedModel, out string failure)
        {
            failure = null;
            var kind = cfg.Kind;
            var extra = kind.SupportsEffortFlag ? new List<string>(cfg.Arguments) : AcpAgentDetection.StripEffortArguments(cfg.Arguments);
            string agentExe = AcpHostService.ResolveExecutablePath(cfg.Command);
            string commandName = "";
            try { commandName = Path.GetFileName(cfg.Command ?? ""); } catch { }
            if (agentExe == null && commandName.Length > 0) agentExe = AcpLoginShellPath.Resolve(commandName);

            bool speaksAcp = kind == AcpAgentKinds.Goose || AcpAgentDetection.IsAcp(cfg.Command, cfg.Arguments);
            if (speaksAcp)
            {
                if (agentExe == null) { failure = MissingExecutableMessage(cfg); return null; }
                var args = extra;
                if (kind == AcpAgentKinds.Goose && !args.Contains("acp")) args.Insert(0, "acp");
                return new LaunchPlan { Executable = agentExe, Arguments = args, UsesAcp = true, Label = "ACP · " + Path.GetFileNameWithoutExtension(agentExe) + (args.Count > 0 ? " " + string.Join(" ", args) : "") };
            }

            if (AcpAdapterResolver.PrefersAdapters)
            {
                var res = AcpAdapterResolver.Resolve(kind, agentExe, false);
                if (res != null && res.UsesAcp)
                {
                    var args = new List<string>(res.Arguments);
                    string modelArg = null;
                    if (res.UsesAgentBinary)
                    {
                        args.AddRange(extra);
                        if (requestedModel != null && LaunchModelFlagApplies(kind, requestedModel) && !args.Contains("-m") && !args.Contains("--model"))
                        {
                            args.Add("-m"); args.Add(requestedModel);
                            modelArg = requestedModel;
                        }
                    }
                    return new LaunchPlan { Executable = res.Executable, Arguments = args, UsesAcp = true, Label = "ACP · " + res.AdapterLabel, ModelArgument = modelArg };
                }
            }

            if (agentExe == null) { failure = MissingExecutableMessage(cfg); return null; }
            if (kind == AcpAgentKinds.Zed && Path.GetFileNameWithoutExtension(agentExe).Equals("zed", StringComparison.OrdinalIgnoreCase))
            {
                failure = "Zed CLI ('" + agentExe + "') is a GUI editor launcher and does not execute headless AI prompts. Please select Antigravity (AGY), Claude Code, OpenAI Codex, Gemini CLI, or OpenCode.";
                return null;
            }
            // probed here, off the session lock: `claude --help` documents --permission-prompts on newer versions
            bool prompts = kind == AcpAgentKinds.ClaudeCode && cfg.PermissionMode != AcpPermissionMode.FullAuto && AcpCliCapabilities.HelpMentions(agentExe, "--permission-prompts");
            return new LaunchPlan { Executable = agentExe, Arguments = null, UsesAcp = false, Label = "Headless CLI · " + Path.GetFileNameWithoutExtension(agentExe), ClaudePermissionPrompts = prompts };
        }

        static bool LaunchModelFlagApplies(AcpAgentKind kind, string model)
        {
            if (kind == AcpAgentKinds.GeminiCli) return true;
            if (kind == AcpAgentKinds.Qwen) return model.ToLowerInvariant().Contains("qwen");
            return false;
        }

        /// <summary>A flag-based adapter without in-session model control must be relaunched to change model.</summary>
        bool NeedsRelaunchForModelChange()
        {
            var kind = _config.Kind;
            if (_modelControl != "none" || (kind != AcpAgentKinds.GeminiCli && kind != AcpAgentKinds.Qwen)) return false;
            if (_requestedModelId == null || !LaunchModelFlagApplies(kind, _requestedModelId)) return false;
            return _requestedModelId != _launchedWithModelArgument;
        }

        public static string NormalizedRequestedModel(string raw)
        {
            string t = (raw ?? "").Trim();
            if (t.Length == 0) return null;
            string l = t.ToLowerInvariant();
            if (l == "auto" || l == "agent default" || l == "inherit") return null;
            return t;
        }

        public static bool SamePath(string a, string b)
        {
            try { return string.Equals(Path.GetFullPath(a).TrimEnd('\\', '/'), Path.GetFullPath(b).TrimEnd('\\', '/'), StringComparison.OrdinalIgnoreCase); }
            catch { return string.Equals(a, b, StringComparison.OrdinalIgnoreCase); }
        }

        string MissingExecutableMessage() { return MissingExecutableMessage(_config); }

        static string MissingExecutableMessage(AcpAgentConfig cfg)
        {
            var k = cfg.Kind;
            if (k == AcpAgentKinds.Codex) return "OpenAI Codex CLI is not installed (executable '" + cfg.Command + "' not found). To use Codex, install it via 'npm install -g @openai/codex' or select Antigravity (AGY), OpenCode, or Claude Code.";
            if (k == AcpAgentKinds.ClaudeCode) return "Anthropic Claude Code CLI is not installed (executable '" + cfg.Command + "' not found). Install it via 'npm install -g @anthropic-ai/claude-code' or select another agent.";
            if (k == AcpAgentKinds.Agy) return "Antigravity CLI is not installed (executable '" + cfg.Command + "' not found).";
            if (k == AcpAgentKinds.OpenCode) return "OpenCode CLI is not installed (executable '" + cfg.Command + "' not found). Install via 'npm install -g opencode-ai'.";
            if (k == AcpAgentKinds.Copilot) return "GitHub Copilot CLI is not installed. Run 'npm install -g @github/copilot' or 'gh copilot' once in a terminal to install it.";
            return "CLI executable '" + cfg.Command + "' for " + k.DisplayName + " was not found in PATH or standard locations. Please ensure it is installed.";
        }

        void FailLaunch(string message)
        {
            SetState("error", message);
            FlushPendingYields();
            Deliver(AcpEvent.OfError(message));
            FinishTurn(new AcpTurnResult { Error = message, Text = _turn != null ? _turn.Text.ToString() : "" });
        }

        void LaunchSubprocess(LaunchPlan plan, string task, string workspacePath)
        {
            _currentLaunchIsAcp = plan.UsesAcp;
            _usingAcpTransport = plan.UsesAcp;
            _transportLabel = plan.Label;
            _launchedWithModelArgument = plan.ModelArgument;
            _headlessClaudePermissionPrompts = plan.ClaudePermissionPrompts;
            var gen = _generation;
            SetState("connecting", null);
            _codexCompletion = null;
            _didReceiveClaudeDelta = false;
            _didAttemptAuth = false;
            _exitObserved = false;
            _stdoutClosed = false;
            _exitFinalized = false;
            _pendingPromptText = plan.UsesAcp ? task : null;
            if (plan.UsesAcp)
            {
                // a new process has a new session: forget the previous one's reported controls
                _modelControl = "none";
                _availableModes = new List<AcpSessionMode>();
                _currentModeId = null;
                _configOptions = new List<AcpConfigOption>();
                _availableCommands = new List<AcpCommand>();
            }
            _streamingText.Clear();
            _events.Clear();
            _pendingPermissions.Clear();
            Deliver(AcpEvent.OfProgress("Connecting to " + _config.Name + "...", 1, 0));

            var args = plan.Arguments ?? BuildHeadlessArguments(plan.Executable, task, workspacePath);
            var env = BuildEnvironment(workspacePath, plan.Executable);
            AcpSpawnedProcess proc;
            try
            {
                // headless CLIs get the prompt as an argument and EOF on stdin at once; ACP agents keep stdin open
                proc = AcpSpawnedProcess.Spawn(plan.Executable, args, env, workspacePath, plan.UsesAcp, false, !plan.UsesAcp, sp =>
                {
                    sp.OnStdout = (b, n) => HandleStdout(b, n, gen);
                    sp.OnStdoutClosed = () => { lock (_gate) StdoutDidClose(gen); };
                    sp.OnExit = () => { lock (_gate) ProcessDidExit(gen); };
                });
            }
            catch (Exception ex)
            {
                FailLaunch("Failed to start " + _config.Kind.DisplayName + ": " + ex.Message);
                return;
            }
            _proc = proc;
            _config.LastConnected = DateTime.Now;
            SetState(plan.UsesAcp ? "initializing" : "running", null);
            _taskStart = DateTime.Now;
            if (plan.UsesAcp)
            {
                int initId = NextRequestId();
                Track(initId, "initialize", null, HandshakeTimeoutMs);
                WriteRpc(AcpRpc.Initialize(initId));
            }
        }

        // ── process exit ─────────────────────────────────────────────────────

        void ProcessDidExit(Guid gen)
        {
            if (_generation != gen) return;
            _exitObserved = true;
            if (_stdoutClosed) { FinalizeExit(); return; }
            // children that inherited stdout can keep it open after the agent exited: give the pipe a moment, then finish
            Timer t = null;
            t = new Timer(_ =>
            {
                lock (_gate)
                {
                    if (_generation == gen && !_exitFinalized && !_stdoutClosed)
                    {
                        if (_proc != null) _proc.OnStdout = null;
                        StdoutDidClose(gen);
                    }
                }
                t.Dispose();
            }, null, 800, Timeout.Infinite);
        }

        void StdoutDidClose(Guid gen)
        {
            if (_generation != gen) return;
            foreach (var line in _parser.FlushRemaining()) HandleParsedLine(line);
            _stdoutClosed = true;
            if (_exitObserved) FinalizeExit();
        }

        void FinalizeExit()
        {
            if (_exitFinalized) return;
            _exitFinalized = true;
            FlushPendingYields();
            var proc = _proc;
            int exitCode = proc != null ? (proc.ExitCode ?? 0) : 0;
            string stderr = proc != null ? proc.StderrTail.Trim() : "";
            foreach (var p in _pending.Values) if (p.Timeout != null) p.Timeout.Dispose();
            _pending.Clear();
            _activePromptId = null;
            _promptGateId = null;
            _gatedPromptText = null;
            _openPermissions.Clear();
            foreach (var t in _terminals.Values) t.Release();
            _terminals.Clear();
            _proc = null;
            if (proc != null) { proc.OnStdout = null; proc.OnExit = null; proc.OnStdoutClosed = null; ThreadPool.QueueUserWorkItem(delegate { proc.Dispose(); }); }
            _taskStart = null;

            if (exitCode == 0)
            {
                if (_state == "error") { FinishTurn(new AcpTurnResult { Text = TurnText(), Error = _stateError }); return; }
                if (_state == "running" || _state == "initializing") SetState("ready", null);
                var done = AcpEvent.OfComplete(_sessionId ?? "completed", _streamingText.ToString(), _codexCompletion != null ? _codexCompletion.TokensUsed : null, _model);
                Deliver(done);
                FinishTurn(new AcpTurnResult { Text = TurnText(), StopReason = "exit", TokensUsed = done.TokensUsed });
            }
            else
            {
                string err;
                if (stderr.Length > 0) err = "Process exited with code " + exitCode + ":\n" + stderr;
                else if (_streamingText.Length > 0)
                {
                    // partial output already produced: finish with what arrived
                    SetState("ready", null);
                    Deliver(AcpEvent.OfComplete(_sessionId ?? "completed", _streamingText.ToString(), null, _model));
                    FinishTurn(new AcpTurnResult { Text = TurnText(), StopReason = "exit" });
                    return;
                }
                else err = "Process exited with code " + exitCode;
                SetState("error", err);
                Deliver(AcpEvent.OfError(err));
                FinishTurn(new AcpTurnResult { Text = TurnText(), Error = err });
            }
        }

        string TurnText() { return _turn != null ? _turn.Text.ToString() : _streamingText.ToString(); }

        /// <summary>Stops the agent. For a running ACP turn: session/cancel, every pending permission answered `cancelled`, wait briefly for
        /// the stopReason, then kill the process tree.</summary>
        public void Stop()
        {
            lock (_gate)
            {
                _pendingLaunchToken = null;
                bool alive = _proc != null && _proc.IsRunning;
                if (IsStandardAcp && alive && _sessionId != null)
                {
                    WriteRpc(AcpRpc.SessionCancel(_sessionId));
                    CancelOpenPermissionRequests();
                    _pendingPromptText = null;
                    _promptQueuedBehindCancel = null;
                    _gatedPromptText = null;
                    _promptGateId = null;
                    if (_activePromptId.HasValue && !_isStopping)
                    {
                        _isStopping = true;
                        SetState("disconnected", null);
                        var gen = _generation;
                        Timer t = null;
                        t = new Timer(_ =>
                        {
                            lock (_gate) { if (_isStopping && _generation == gen) FinalizeStop(true); }
                            t.Dispose();
                        }, null, CancelGraceMs, Timeout.Infinite);
                        return;
                    }
                }
                FinalizeStop(true);
            }
        }

        /// <summary>Sends `session/cancel` for the running turn without tearing the agent down (the turn ends with stopReason "cancelled").</summary>
        public bool CancelTurn()
        {
            lock (_gate)
            {
                if (!IsStandardAcp || _proc == null || !_proc.IsRunning || _sessionId == null || !_activePromptId.HasValue) return false;
                _promptQueuedBehindCancel = null;
                _gatedPromptText = null;
                WriteRpc(AcpRpc.SessionCancel(_sessionId));
                CancelOpenPermissionRequests();
                return true;
            }
        }

        void FinalizeStop(bool finishStream)
        {
            _isStopping = false;
            TerminateCurrentProcess();
            SetState("disconnected", null);
            if (finishStream)
            {
                FlushPendingYields();
                FinishTurn(new AcpTurnResult { Text = TurnText(), StopReason = "cancelled", Error = "stopped" });
            }
        }

        /// <summary>Answers every unanswered ACP permission request with the `cancelled` outcome (spec: on session/cancel).</summary>
        void CancelOpenPermissionRequests()
        {
            foreach (var kv in _openPermissions)
            {
                WriteRpc(AcpRpc.PermissionCancelled(kv.Value));
                var req = _pendingPermissions.FirstOrDefault(p => p.Id == kv.Key && p.IsApproved == null);
                if (req != null) req.IsApproved = false;
            }
            bool any = _openPermissions.Count > 0;
            _openPermissions.Clear();
            if (any) RaiseChanged();
        }

        /// <summary>A fresh, isolated conversation (frees the agent's session with session/close when supported).</summary>
        public void ResetSession()
        {
            lock (_gate)
            {
                if (IsStandardAcp && _sessionId != null && _proc != null && _proc.IsRunning && AcpSessionSetup.Supports(_agentCaps, "close"))
                {
                    int id = NextRequestId();
                    Track(id, "session/close", null, null);
                    WriteRpc(AcpRpc.SessionClose(id, _sessionId));
                }
                _isStopping = false;
                TerminateCurrentProcess();
                _sessionId = null;
                _contextUsage = null;
                _sessionTitle = null;
                _streamingText.Clear();
                _events.Clear();
                _pendingPermissions.Clear();
                FinishTurn(new AcpTurnResult { Superseded = true });
                SetState("disconnected", null);
            }
        }

        /// <summary>Follow-up on a live ACP session (same as a new prompt).</summary>
        public void SendInput(string message)
        {
            lock (_gate)
            {
                if (IsStandardAcp && _sessionId != null && _proc != null && _proc.IsRunning) { DispatchPrompt(message); return; }
                if (_proc == null || !_proc.HasStdin || _config.Kind != AcpAgentKinds.Agy) return;
                _proc.Write(DJ.Ser(AcpJson.D("event", "user_message", "user_message", AcpJson.D("content", message))) + "\n");
            }
        }

        // ── model / mode / config ────────────────────────────────────────────

        /// <summary>On a live idle ACP session applied at once (session/set_model or set_config_option); otherwise before the next prompt.</summary>
        public void SelectModel(string modelId)
        {
            lock (_gate)
            {
                string raw = (modelId ?? "").Trim();
                string requested = NormalizedRequestedModel(modelId);
                if (requested == null)
                {
                    // Allow reverting back to default/auto instead of silently ignoring
                    if (raw.Length == 0 || raw.Equals("auto", StringComparison.OrdinalIgnoreCase) || raw.Equals("default", StringComparison.OrdinalIgnoreCase) || raw.Equals("agent default", StringComparison.OrdinalIgnoreCase))
                    {
                        _requestedModelId = null;
                        if (!IsStandardAcp) _model = null;
                    }
                    return;
                }
                if (requested != _requestedModelId) _lastUnavailableReported = null;
                _requestedModelId = requested;
                if (!IsStandardAcp) _model = requested;
                if (!IsStandardAcp || _proc == null || !_proc.IsRunning || _sessionId == null || _activePromptId.HasValue || _promptGateId.HasValue) return;
                SendModelChangeIfNeeded();
                FlushPendingYields();
            }
        }

        string _requestedEffort;
        public void SelectEffort(AIReasoningEffort effort)
        {
            lock (_gate)
            {
                string eff = AIReasoning.Raw(effort);
                _requestedEffort = eff;
                if (!IsStandardAcp || _proc == null || !_proc.IsRunning || _sessionId == null) return;
                var opt = _configOptions.FirstOrDefault(o =>
                    string.Equals(o.Category, "thought_level", StringComparison.OrdinalIgnoreCase) ||
                    string.Equals(o.Id, "thought_level", StringComparison.OrdinalIgnoreCase) ||
                    string.Equals(o.Id, "effort", StringComparison.OrdinalIgnoreCase) ||
                    string.Equals(o.Id, "reasoning_effort", StringComparison.OrdinalIgnoreCase));
                if (opt != null && !string.Equals(opt.CurrentValue, eff, StringComparison.OrdinalIgnoreCase))
                {
                    SetConfigOptionLocked(opt.Id, eff);
                }
            }
        }

        public void SelectMode(string modeId)
        {
            lock (_gate)
            {
                if (!IsStandardAcp || _proc == null || !_proc.IsRunning || _sessionId == null) return;
                var opt = _configOptions.FirstOrDefault(o => o.IsModeSelector);
                if (opt != null && !_availableModes.Any(m => m.Id == modeId)) { SetConfigOptionLocked(opt.Id, modeId); return; }
                if (modeId == _currentModeId) return;
                int id = NextRequestId();
                Track(id, "session/set_mode", modeId, 15000);
                WriteRpc(AcpRpc.SessionSetMode(id, _sessionId, modeId));
            }
        }

        public void SetConfigOption(string configId, string value) { lock (_gate) SetConfigOptionLocked(configId, value); }

        void SetConfigOptionLocked(string configId, string value)
        {
            if (!IsStandardAcp || _proc == null || !_proc.IsRunning || _sessionId == null || !_configOptions.Any(o => o.Id == configId)) return;
            int id = NextRequestId();
            Track(id, "session/set_config_option", configId + "\u001F" + value, 15000);
            WriteRpc(AcpRpc.SessionSetConfigOption(id, _sessionId, configId, value));
        }

        int? SendModelChangeIfNeeded()
        {
            if (_sessionId == null || _requestedModelId == null) return null;
            string wanted = _requestedModelId;
            if (_modelControl.StartsWith("config:", StringComparison.Ordinal))
            {
                string configId = _modelControl.Substring(7);
                var opt = _configOptions.FirstOrDefault(o => o.Id == configId);
                if (opt == null) return null;
                if (string.Equals(opt.CurrentValue, wanted, StringComparison.OrdinalIgnoreCase)) return null;
                var choice = opt.Options.FirstOrDefault(c => string.Equals(c.Value, wanted, StringComparison.OrdinalIgnoreCase));
                if (choice == null) { ReportUnavailableModel(wanted); return null; }
                int id = NextRequestId();
                Track(id, "session/set_config_option", configId + "\u001F" + choice.Value, 15000);
                WriteRpc(AcpRpc.SessionSetConfigOption(id, _sessionId, configId, choice.Value));
                return id;
            }
            if (_modelControl == "setModel")
            {
                if (_currentModelId != null && string.Equals(_currentModelId, wanted, StringComparison.OrdinalIgnoreCase)) return null;
                var match = _availableModels.FirstOrDefault(m => string.Equals(m.Id, wanted, StringComparison.OrdinalIgnoreCase));
                if (match == null) { ReportUnavailableModel(wanted); return null; }
                int id = NextRequestId();
                Track(id, "session/set_model", match.Id, 15000);
                WriteRpc(AcpRpc.SessionSetModel(id, _sessionId, match.Id));
                return id;
            }
            return null;
        }

        void ReportUnavailableModel(string wanted)
        {
            if (_lastUnavailableReported == wanted) return;
            _lastUnavailableReported = wanted;
            _requestedModelId = null;
            ProcessEvent(AcpEvent.OfSystem(_config.Name + " does not offer model '" + wanted + "'; using " + (_currentModelId ?? "the agent's default") + ".", "model_unavailable"));
            RaiseChanged();
        }

        /// <summary>Sends a prompt on the live session, first switching model when the user picked a different one.</summary>
        void DispatchPrompt(string text)
        {
            if (_sessionId == null) { _pendingPromptText = text; return; }
            int? gate = SendModelChangeIfNeeded();
            if (gate.HasValue) { _promptGateId = gate; _gatedPromptText = text; return; }
            SendPromptNow(text);
        }

        void SendPromptNow(string text)
        {
            SetState("running", null);
            int id = NextRequestId();
            Track(id, "session/prompt", null, null);
            _activePromptId = id;
            WriteRpc(AcpRpc.SessionPrompt(id, _sessionId, text));
        }

        void ReleasePromptGate(int id)
        {
            if (_promptGateId != id) return;
            _promptGateId = null;
            if (_gatedPromptText != null && _sessionId != null)
            {
                string t = _gatedPromptText;
                _gatedPromptText = null;
                SendPromptNow(t);
            }
        }

        void ApplySessionSetup(AcpSessionSetup setup, bool replaceAll)
        {
            if (setup.ConfigOptions != null) _configOptions = setup.ConfigOptions;
            else if (replaceAll) _configOptions = new List<AcpConfigOption>();
            var modelOpt = AcpSessionSetup.ModelOption(_configOptions);
            if (modelOpt != null)
            {
                _modelControl = "config:" + modelOpt.Id;
                _availableModels = modelOpt.Options.Select(c => new AcpSessionModel { Id = c.Value, Name = c.Name, Description = c.Description }).ToList();
                _currentModelId = modelOpt.CurrentValue;
            }
            else if (setup.HasModelsField)
            {
                _modelControl = "setModel";
                _availableModels = setup.Models;
                _currentModelId = setup.CurrentModelId;
            }
            else if (replaceAll)
            {
                _modelControl = "none";
                _availableModels = new List<AcpSessionModel>();
                _currentModelId = null;
            }
            var modeOpt = _configOptions.FirstOrDefault(o => o.IsModeSelector);
            if (setup.HasModesField) { _availableModes = setup.Modes; _currentModeId = setup.CurrentModeId; }
            else if (modeOpt != null)
            {
                _availableModes = modeOpt.Options.Select(c => new AcpSessionMode { Id = c.Value, Name = c.Name, Description = c.Description }).ToList();
                _currentModeId = modeOpt.CurrentValue;
            }
            else if (replaceAll) { _availableModes = new List<AcpSessionMode>(); _currentModeId = null; }
            if (_currentModelId != null) _model = _currentModelId;
            PublishAgentModels();
        }

        void ApplyConfigOptions(List<AcpConfigOption> options)
        {
            var setup = new AcpSessionSetup { ConfigOptions = options };
            if (_modelControl == "setModel") { setup.HasModelsField = true; setup.Models = _availableModels; setup.CurrentModelId = _currentModelId; }
            if (_availableModes.Count > 0 && !options.Any(o => o.IsModeSelector)) { setup.HasModesField = true; setup.Modes = _availableModes; setup.CurrentModeId = _currentModeId; }
            ApplySessionSetup(setup, false);
        }

        /// <summary>Publishes the agent's own model list so this agent's model picker shows exactly that list.</summary>
        void PublishAgentModels()
        {
            RaiseChanged();
            if (_availableModels.Count == 0) return;
            string engine = _config.Kind.EngineId;
            var models = _availableModels.Select(m => m.Id).ToList();
            string cur = _currentModelId;
            var names = new Dictionary<string, string>();
            foreach (var m in _availableModels) if (!names.ContainsKey(m.Id)) names[m.Id] = m.Name;
            ThreadPool.QueueUserWorkItem(delegate
            {
                AcpLiveModelRegistry.Set(models, engine);
                AcpEcosystemDiscovery.ApplyAgentReportedModels(engine, models.Select(id => new AcpModelInfo { Id = id, Name = names.ContainsKey(id) ? names[id] : id, Provider = engine, Badge = "ACP LIVE" }).ToList(), cur);
            });
        }

        // ── permissions ──────────────────────────────────────────────────────

        /// <summary>Decides a permission request by this agent's mode; asks through IsolatedApprovals ("acp") unless a chat view answers cards.
        /// Always answers, so the agent never hangs.</summary>
        void ResolvePermission(AcpPermissionRequest req)
        {
            var mode = _config.PermissionMode;
            if (mode == AcpPermissionMode.FullAuto || (mode == AcpPermissionMode.AutoApproveReads && req.IsReadOnly))
            {
                RespondLocked(req.Id, true);
                return;
            }
            if (InteractivePermissions) return; // the card's Allow / Deny answers it
            string key = req.Id, name = _config.Name;
            string detail = req.Command ?? req.FilePath ?? req.Description;
            IsolatedApprovals.Ask("acp", name, "ACP " + (req.Kind ?? "action") + ": " + req.Description, detail ?? "", 300)
                .ContinueWith(t => RespondToPermission(key, t.Status == TaskStatus.RanToCompletion && t.Result));
        }

        /// <summary>Answers an ACP permission request exactly once; requests cancelled by Stop() or a dead process are ignored.</summary>
        public bool RespondToPermission(string requestId, bool approved)
        {
            lock (_gate)
            {
                bool ok = RespondLocked(requestId, approved);
                FlushPendingYields();
                return ok;
            }
        }

        bool RespondLocked(string requestId, bool approved)
        {
            var req = _pendingPermissions.FirstOrDefault(p => p.Id == requestId);
            if (IsStandardAcp)
            {
                object rpcId;
                if (!_openPermissions.TryGetValue(requestId, out rpcId)) return false;
                _openPermissions.Remove(requestId);
                if (req != null) req.IsApproved = approved;
                if (req != null && req.Options.Count > 0)
                {
                    string optionId = req.OptionIdFor(approved);
                    WriteRpc(optionId != null ? AcpRpc.PermissionSelected(rpcId, optionId) : AcpRpc.PermissionCancelled(rpcId));
                }
                else WriteRpc(AcpRpc.PermissionSelected(rpcId, approved ? "allow_once" : "reject_once"));
                RaiseChanged();
                return true;
            }
            if (req != null) req.IsApproved = approved;
            if (_config.Kind == AcpAgentKinds.Agy && _proc != null && _proc.HasStdin)
                _proc.Write(DJ.Ser(AcpJson.D("type", "permission_response", "request_id", requestId, "approved", approved)) + "\n");
            RaiseChanged();
            return req != null;
        }

        // ── environment + headless arguments ─────────────────────────────────

        Dictionary<string, string> BuildEnvironment(string workspacePath, string executablePath)
        {
            var env = AcpToolEnvironment.CurrentEnvironment();
            env.Remove("MICROCODE_LOCAL_API_TOKEN");
            // purge session / conversation tracking ids to prevent crosstalk; keep API keys and auth
            foreach (var k in env.Keys.ToList())
                if (k.Contains("CONVERSATION_ID") || k.Contains("TRAJECTORY_ID") || k.Contains("SESSION_ID") || k == "CLAUDECODE" || k == "CLAUDE_CODE_ENTRYPOINT" || k == "CHROME_DEVTOOLS_MCP_JS")
                    env.Remove(k);
            string path; env.TryGetValue("PATH", out path);
            var leading = new List<string>();
            try { leading.Add(Path.GetDirectoryName(executablePath)); } catch { }
            env["PATH"] = AcpToolEnvironment.AugmentedPath(path, leading);
            // Forward BYOK keys ONLY when the CLI does not have its own local OAuth sign-in
            // (prevents accidentally hijacking Claude Pro / ChatGPT Plus / AGY OAuth sessions into API billing)
            bool hasClaudeOAuth = !string.IsNullOrEmpty(Subscription.ReadClaudeCliOAuthToken()) || Subscription.HasClaudeCodeLogin();
            bool hasCodexOAuth = Codex.Load("") != null;
            bool hasGeminiOAuth = CodeAssist.HasCredentials("");
            string gemini = AIConfig.KeyFor("gemini"), openai = AIConfig.KeyFor("openai"), anthropic = AIConfig.KeyFor("anthropic"), deepseek = AIConfig.KeyFor("deepseek"), qwenKey = AIConfig.KeyFor("qwen");
            if (!string.IsNullOrEmpty(gemini) && (!hasGeminiOAuth || _config.Kind == AcpAgentKinds.GeminiCli))
            {
                if (!env.ContainsKey("GEMINI_API_KEY")) env["GEMINI_API_KEY"] = gemini;
                if (!env.ContainsKey("GOOGLE_API_KEY")) env["GOOGLE_API_KEY"] = gemini;
                if (!hasGeminiOAuth && !env.ContainsKey("GEMINI_DEFAULT_AUTH_TYPE")) env["GEMINI_DEFAULT_AUTH_TYPE"] = "gemini-api-key";
            }
            string term; if (!env.TryGetValue("TERM", out term) || string.IsNullOrEmpty(term) || term == "dumb") env["TERM"] = "xterm-256color";
            if (!env.ContainsKey("COLORTERM")) env["COLORTERM"] = "truecolor";
            if (!string.IsNullOrEmpty(openai) && !hasCodexOAuth && !env.ContainsKey("OPENAI_API_KEY")) env["OPENAI_API_KEY"] = openai;
            if (!string.IsNullOrEmpty(anthropic) && !hasClaudeOAuth && !env.ContainsKey("ANTHROPIC_API_KEY")) env["ANTHROPIC_API_KEY"] = anthropic;
            if (!string.IsNullOrEmpty(deepseek) && !env.ContainsKey("DEEPSEEK_API_KEY")) env["DEEPSEEK_API_KEY"] = deepseek;
            if (!string.IsNullOrEmpty(qwenKey) && _config.Kind == AcpAgentKinds.Qwen)
            {
                if (!env.ContainsKey("DASHSCOPE_API_KEY")) env["DASHSCOPE_API_KEY"] = qwenKey;
                if (!env.ContainsKey("QWEN_API_KEY")) env["QWEN_API_KEY"] = qwenKey;
            }
            if (_config.Kind == AcpAgentKinds.ClaudeCode)
            {
                string ml = (_model ?? "").ToLowerInvariant();
                if (!ml.Contains("haiku"))
                    env["CLAUDE_CODE_EFFORT_LEVEL"] = AIReasoning.Raw(AIReasoning.Current);
            }
            env["MICROCODE_WORKSPACE"] = workspacePath ?? "";
            env["MICROCODE_ACP"] = "1";
            if (_config.Kind == AcpAgentKinds.Agy && _sessionId != null) env["ANTIGRAVITY_CONVERSATION_ID"] = _sessionId;
            foreach (var kv in _config.Environment) env[kv.Key] = kv.Value;
            return env;
        }

        /// <summary>Vendor headless CLI arguments (fallback when no ACP adapter is available).</summary>
        List<string> BuildHeadlessArguments(string executablePath, string task, string workspacePath)
        {
            var kind = _config.Kind;
            var extra = kind.SupportsEffortFlag ? new List<string>(_config.Arguments) : AcpAgentDetection.StripEffortArguments(_config.Arguments);
            bool bypass = _config.PermissionMode == AcpPermissionMode.FullAuto;
            string model = _model;
            var a = new List<string>();
            if (kind == AcpAgentKinds.ClaudeCode)
            {
                a.AddRange(new[] { "-p", task, "--output-format", "stream-json", "--include-partial-messages", "--verbose" });
                string raw = NormalizeClaudeModel(model);
                string lower = raw.ToLowerInvariant();
                if (raw.Length > 0 && lower != "auto" && lower != "default" && lower != "agent default") { a.Add("--model"); a.Add(raw); }
                // permission bypass only in Full Auto: elsewhere nobody can answer a prompt in -p mode, so asks are denied
                if (bypass) a.Add("--dangerously-skip-permissions");
                else if (_headlessClaudePermissionPrompts) { a.Add("--permission-prompts"); a.Add("none"); }
                if (_sessionId != null) { a.Add("--resume"); a.Add(_sessionId); }
                // Always strip stale baked --effort and inject live AIReasoning effort (skip Haiku)
                var cleanArgs = AcpAgentDetection.StripEffortArguments(_config.Arguments);
                a.AddRange(cleanArgs);
                if (!lower.Contains("haiku"))
                {
                    string eff = AIReasoning.Raw(AIReasoning.Current);
                    a.Add("--effort"); a.Add(eff);
                }
            }
            else if (kind == AcpAgentKinds.Agy)
            {
                a.AddRange(new[] { "--output-format", "stream-json", "--disable-slash-commands" });
                if (bypass) a.Add("--dangerously-skip-permissions"); else { a.Add("--mode"); a.Add("plan"); }
                string chosen = NormalizedRequestedModel(model);
                if (chosen != null && !chosen.Contains("/")) { a.Add("--model"); a.Add(NormalizeAgyModel(chosen)); }
                if (_sessionId != null) { a.Add("--conversation"); a.Add(_sessionId); }
                a.AddRange(AcpAgentDetection.StripEffortArguments(extra));
                a.Add("--print=" + task);
            }
            else if (kind == AcpAgentKinds.OpenCode)
            {
                a.AddRange(new[] { "run", "--format", "json", "-m", ResolveOpenCodeModel(model) });
                string eff = AIReasoning.Raw(AIReasoning.Current);
                a.Add("--variant"); a.Add(eff);
                if (AIReasoning.Current >= AIReasoningEffort.High) a.Add("--thinking");
                if (!string.IsNullOrEmpty(_sessionId) && _sessionId != "opencode" && _sessionId != "completed" && _sessionId != "unknown") { a.Add("-s"); a.Add(_sessionId); }
                a.AddRange(extra.Where(x => x != "--auto"));
                a.Add(task);
            }
            else if (kind == AcpAgentKinds.Codex)
            {
                a.Add("exec");
                if (_sessionId != null) a.Add("resume");
                a.Add("--json");
                a.Add("--skip-git-repo-check");
                if (bypass) a.Add("--dangerously-bypass-approvals-and-sandbox");
                else if (_sessionId == null) { a.Add("--sandbox"); a.Add("workspace-write"); }
                string cm = SanitizeCodexModel(model);
                if (cm != null) { a.Add("--model"); a.Add(cm); }
                string codexEff = AIReasoning.OpenAIReasoningEffortValue(cm ?? "gpt-5.4-codex", AIReasoning.Current);
                a.Add("-c"); a.Add("model_reasoning_effort=\"" + codexEff + "\"");
                a.AddRange(extra);
                if (_sessionId != null) a.Add(_sessionId);
                a.Add(task);
            }
            else if (kind == AcpAgentKinds.GeminiCli || kind == AcpAgentKinds.Qwen)
            {
                // Full Auto only: without --yolo, headless Gemini / Qwen run read-only
                a.AddRange(new[] { "-p", task, "--output-format", "stream-json" });
                if (bypass) a.Add("--yolo");
                string m = SanitizeFlagAdapterModel(kind, model);
                if (m != null) { a.Add("-m"); a.Add(m); }
                a.AddRange(extra);
            }
            else if (kind == AcpAgentKinds.Cursor)
            {
                a.AddRange(new[] { "-p", task, "--output-format", "stream-json" });
                if (bypass) a.Add("--force");
                if (PassThroughModel(model)) { a.Add("--model"); a.Add(model); }
                a.AddRange(extra);
            }
            else if (kind == AcpAgentKinds.Copilot)
            {
                if (Path.GetFileNameWithoutExtension(executablePath).Equals("gh", StringComparison.OrdinalIgnoreCase)) a.Add("copilot");
                a.Add("-p"); a.Add(task);
                if (bypass) a.Add("--allow-all-tools");
                string copModel = NormalizeCopilotModel(model);
                if (!string.IsNullOrEmpty(copModel)) { a.Add("--model"); a.Add(copModel); }
                a.AddRange(extra);
            }
            else if (kind == AcpAgentKinds.Goose) { a.Add("acp"); a.AddRange(extra); }
            else if (kind == AcpAgentKinds.Cline)
            {
                if (bypass) a.Add("--auto-approve");
                if (PassThroughModel(model)) { a.Add("--model"); a.Add(StripProviderPrefix(model)); }
                a.AddRange(extra);
                a.Add(task);
            }
            else if (kind == AcpAgentKinds.Aider)
            {
                a.Add("--no-auto-commits"); a.Add("--no-git");
                if (bypass) a.Add("--yes");
                if (PassThroughModel(model)) { a.Add("--model"); a.Add(model); }
                a.Add("--reasoning-effort"); a.Add(AIReasoning.Raw(AIReasoning.Current));
                a.AddRange(extra);
                a.Add("--message"); a.Add(task);
            }
            else if (kind == AcpAgentKinds.Zed)
            {
                a.AddRange(extra);
                if (!string.IsNullOrEmpty(model)) { a.Add("--model"); a.Add(model); }
                a.Add(task);
            }
            else { a.AddRange(extra); a.Add(task); }
            return a;
        }

        static bool PassThroughModel(string model)
        {
            if (string.IsNullOrEmpty(model)) return false;
            string l = model.ToLowerInvariant();
            return !model.Contains("/") && !l.Contains("argon") && !l.Contains("5-5");
        }

        static string StripProviderPrefix(string raw)
        {
            string t = (raw ?? "").Trim();
            int sl = t.IndexOf('/');
            return sl >= 0 && sl + 1 < t.Length ? t.Substring(sl + 1) : t;
        }

        static string NormalizeClaudeModel(string raw)
        {
            string t = StripProviderPrefix(raw);
            if (t.Length == 0) return "";
            t = ModelPickerLabelFormatter.UntieredBase(t);
            return t;
        }

        static string NormalizeCopilotModel(string raw)
        {
            if (!PassThroughModel(raw)) return null;
            string t = StripProviderPrefix(raw);
            if (t.StartsWith("claude-", StringComparison.OrdinalIgnoreCase))
                t = t.Replace("-4-6", "-4.6").Replace("-4-5", "-4.5").Replace("-5-5", "-5.5");
            return t;
        }

        static string SanitizeFlagAdapterModel(AcpAgentKind kind, string raw)
        {
            string t = (raw ?? "").Trim();
            if (t.Length == 0) return null;
            string l = t.ToLowerInvariant();
            if (l == "auto" || l == "default" || l == "agent default") return null;
            if (l.StartsWith("google/")) t = t.Substring(7);
            else if (l.StartsWith("models/")) t = t.Substring(7);
            else if (l.StartsWith("qwen/")) t = t.Substring(5);
            l = t.ToLowerInvariant();
            if (kind == AcpAgentKinds.GeminiCli)
            {
                if (l.Contains("claude") || l.StartsWith("gpt-") || l.Contains("deepseek") || l.Contains("argon") || l.Contains("5-5")) return null;
                return t;
            }
            return l.Contains("qwen") ? t : null;
        }

        public static string SanitizeCodexModel(string raw)
        {
            string t = (raw ?? "").Trim();
            if (t.Length == 0) return null;
            if (t.StartsWith("openai/", StringComparison.OrdinalIgnoreCase)) t = t.Substring(7);
            string l = t.ToLowerInvariant();
            if (l == "auto" || l == "default" || l == "agent default" || l.Contains("/") || l.Contains("argon") || l == "sonnet" || l == "opus" || l == "haiku") return null;
            foreach (var p in new[] { "claude", "gemini", "gemma", "deepseek", "qwen", "glm", "llama", "mistral", "omni" }) if (l.StartsWith(p, StringComparison.Ordinal)) return null;
            return t;
        }

        public const string FallbackOpenCodeFreeModel = "opencode/mimo-v2.6-flash-free";
        public static readonly HashSet<string> RetiredOpenCodeModels = new HashSet<string> { "opencode/glm-5.3-flash-free", "opencode/nemotron-3.5-lightning-free", "opencode/ling-3.1-flash-free", "opencode/step-5-preview-free", "opencode/nemotron-3-ultra-free" };

        public static string ResolveOpenCodeModel(string raw)
        {
            string t = (raw ?? "").Trim();
            if (t.Length > 0 && t.Contains("/") && !RetiredOpenCodeModels.Contains(t.ToLowerInvariant())) return t;
            return FallbackOpenCodeFreeModel;
        }

        public static string NormalizeAgyModel(string raw)
        {
            var live = AcpLiveModelRegistry.Ids("agy");
            string fallback = live.Count > 0 ? live[0] : "gemini-3.8-flash-low";
            string t = (raw ?? "").Trim();
            if (t.Length == 0 || t.Contains("/")) return fallback;
            var exact = live.FirstOrDefault(m => string.Equals(m, t, StringComparison.OrdinalIgnoreCase));
            if (exact != null) return exact;
            string l = t.ToLowerInvariant();
            if (new[] { "opus", "sonnet", "haiku", "flash", "pro" }.Contains(l))
            {
                var fam = live.FirstOrDefault(m => m.ToLowerInvariant().Contains(l));
                if (fam != null) return fam;
            }
            return t;
        }

        // ── stream processing ────────────────────────────────────────────────

        void HandleStdout(byte[] data, int count, Guid gen)
        {
            lock (_gate)
            {
                if (_generation != gen) return;
                var lines = _parser.Feed(data, count);
                _batchDepth++;
                try
                {
                    foreach (var json in lines)
                    {
                        if (_generation != gen) break;
                        HandleParsedLine(json);
                    }
                }
                finally { _batchDepth--; }
                if (_batchDepth == 0) FlushPendingYields();
            }
        }

        void HandleParsedLine(Dictionary<string, object> json)
        {
            if (AcpJson.Str(json, "jsonrpc") == "2.0") { HandleRpcFrame(json); return; }
            var kind = _config.Kind;
            string frameType = AcpJson.Str(json, "type") ?? "";
            var parsed = new List<AcpEvent>();
            if (kind == AcpAgentKinds.ClaudeCode || kind == AcpAgentKinds.Custom || kind == AcpAgentKinds.Cline || kind == AcpAgentKinds.Aider || kind == AcpAgentKinds.Zed || kind == AcpAgentKinds.Goose)
            {
                parsed = AcpCliParsers.Claude(json, !_didReceiveClaudeDelta);
                if (frameType == "stream_event") { if (parsed.Any(e => (e.Kind == "text" || e.Kind == "thinking") && e.Text.Length > 0)) _didReceiveClaudeDelta = true; }
                else if ((frameType == "assistant" || frameType == "user") && parsed.Any(e => e.Kind == "tool_call" || e.Kind == "tool_result")) _didReceiveClaudeDelta = false;
                if (parsed.Count == 0 && kind != AcpAgentKinds.ClaudeCode)
                {
                    var ev = AcpCliParsers.Gemini(json) ?? AcpCliParsers.Agy(json) ?? AcpCliParsers.OpenCode(json);
                    if (ev != null) parsed.Add(ev);
                }
            }
            else
            {
                AcpEvent ev = null;
                if (kind == AcpAgentKinds.Agy) ev = AcpCliParsers.Agy(json);
                else if (kind == AcpAgentKinds.GeminiCli || kind == AcpAgentKinds.Qwen || kind == AcpAgentKinds.Cursor || kind == AcpAgentKinds.Copilot) ev = AcpCliParsers.Gemini(json) ?? AcpCliParsers.Agy(json);
                else if (kind == AcpAgentKinds.OpenCode) ev = AcpCliParsers.OpenCode(json);
                else if (kind == AcpAgentKinds.Codex) ev = AcpCliParsers.Codex(json);
                if (ev != null) parsed.Add(ev);
            }
            foreach (var e in parsed) ProcessEvent(e);
        }

        /// <summary>Bidirectional ACP v1 messages: agent requests, notifications, and responses routed by the method we sent.</summary>
        void HandleRpcFrame(Dictionary<string, object> json)
        {
            string method = AcpJson.Str(json, "method");
            object idObj; json.TryGetValue("id", out idObj);
            if (method != null)
            {
                if (idObj != null) HandleAgentRequest(method, idObj, json);
                else foreach (var ev in AcpRpc.ParseEvents(json)) ProcessEvent(ev);
                return;
            }
            var error = AcpJson.Obj(json, "error");
            int? respId = AcpJson.RpcInt(idObj);
            PendingRpc pending = null;
            if (respId.HasValue && _pending.TryGetValue(respId.Value, out pending)) _pending.Remove(respId.Value);
            else pending = null;
            if (pending == null)
            {
                if (error != null)
                {
                    string msg = AcpJson.Str(error, "message") ?? "ACP JSON-RPC error";
                    // the agent could not parse a request while a turn waits on it: end the turn instead of hanging
                    if (idObj == null && _activePromptId.HasValue) ProcessEvent(AcpEvent.OfError(msg));
                    else ProcessEvent(AcpEvent.OfSystem(_config.Name + ": " + msg, "rpc_error"));
                }
                return;
            }
            if (pending.Timeout != null) pending.Timeout.Dispose();
            HandleResponse(pending.Method, respId.Value, pending.Payload, AcpJson.Obj(json, "result") ?? new Dictionary<string, object>(), error);
        }

        void HandleResponse(string method, int id, string payload, Dictionary<string, object> result, Dictionary<string, object> error)
        {
            string errorMessage = error != null ? (AcpJson.Str(error, "message") ?? "ACP JSON-RPC error") : null;
            switch (method)
            {
                case "initialize":
                    if (errorMessage != null) { FailHandshake(_config.Name + " rejected `initialize`: " + errorMessage); return; }
                    _agentCaps = AcpJson.Obj(result, "agentCapabilities") ?? new Dictionary<string, object>();
                    _authMethodIds = (AcpJson.Objs(result, "authMethods") ?? new List<Dictionary<string, object>>()).Select(m => AcpJson.Str(m, "id")).Where(s => s != null).ToList();
                    BootstrapSession();
                    break;
                case "authenticate":
                    if (errorMessage != null) { FailHandshake(_config.Name + " authentication failed: " + errorMessage + ". Sign in with the agent's own CLI and try again."); return; }
                    SendSessionNew();
                    break;
                case "session/new":
                {
                    if (errorMessage != null)
                    {
                        // refused for missing auth: authenticate once with the agent's first advertised method
                        if (!_didAttemptAuth && _authMethodIds.Count > 0)
                        {
                            _didAttemptAuth = true;
                            int authId = NextRequestId();
                            Track(authId, "authenticate", null, 180000);
                            WriteRpc(AcpJson.D("jsonrpc", "2.0", "id", authId, "method", "authenticate", "params", AcpJson.D("methodId", _authMethodIds[0])));
                            return;
                        }
                        FailHandshake(_config.Name + " could not start a session: " + errorMessage);
                        return;
                    }
                    string sid = AcpJson.Str(result, "sessionId");
                    if (string.IsNullOrEmpty(sid)) { FailHandshake(_config.Name + " answered `session/new` without a sessionId."); return; }
                    ApplySessionSetup(AcpSessionSetup.Parse(result), true);
                    SessionDidBecomeReady(sid);
                    break;
                }
                case "session/resume":
                case "session/load":
                {
                    string target = _resumeTarget ?? payload;
                    _resumeTarget = null;
                    if (errorMessage != null || target == null) { SendSessionNew(); return; } // unknown / expired: fresh session
                    ApplySessionSetup(AcpSessionSetup.Parse(result), false);
                    SessionDidBecomeReady(target);
                    break;
                }
                case "session/prompt":
                {
                    // only the current turn's response may end the stream; a superseded turn's answer is ignored
                    if (_activePromptId != id) return;
                    _activePromptId = null;
                    if (_promptQueuedBehindCancel != null)
                    {
                        string next = _promptQueuedBehindCancel;
                        _promptQueuedBehindCancel = null;
                        if (!_isStopping) { DispatchPrompt(next); return; }
                    }
                    if (errorMessage != null) ProcessEvent(AcpEvent.OfError(errorMessage));
                    else
                    {
                        string stop = AcpJson.Str(result, "stopReason") ?? "end_turn";
                        var usage = AcpJson.Obj(result, "usage");
                        ProcessEvent(AcpEvent.OfComplete("acp_turn_" + stop, "", AcpJson.Int(usage, "totalTokens"), _currentModelId ?? _model));
                    }
                    if (_isStopping) { FlushPendingYields(); FinalizeStop(true); }
                    break;
                }
                case "session/set_model":
                    if (errorMessage != null)
                    {
                        ProcessEvent(AcpEvent.OfSystem(_config.Name + " could not switch model: " + errorMessage, "rpc_error"));
                        _requestedModelId = null;
                        RaiseChanged();
                    }
                    else if (payload != null) { _currentModelId = payload; _model = payload; PublishAgentModels(); }
                    ReleasePromptGate(id);
                    break;
                case "session/set_config_option":
                    if (errorMessage != null)
                    {
                        ProcessEvent(AcpEvent.OfSystem(_config.Name + " could not change a session option: " + errorMessage, "rpc_error"));
                        if (_modelControl.StartsWith("config:", StringComparison.Ordinal) && payload != null && payload.StartsWith(_modelControl.Substring(7) + "\u001F", StringComparison.Ordinal)) { _requestedModelId = null; RaiseChanged(); }
                    }
                    else if (result.ContainsKey("configOptions")) ApplyConfigOptions(AcpSessionSetup.ParseConfigOptions(result["configOptions"]));
                    else if (payload != null)
                    {
                        var parts = payload.Split('\u001F');
                        if (parts.Length == 2) ApplyConfigOptions(_configOptions.Select(o => o.Id == parts[0] ? o.WithValue(parts[1]) : o).ToList());
                    }
                    ReleasePromptGate(id);
                    break;
                case "session/set_mode":
                    if (errorMessage != null) ProcessEvent(AcpEvent.OfSystem(_config.Name + " could not switch mode: " + errorMessage, "rpc_error"));
                    else if (payload != null) { _currentModeId = payload; RaiseChanged(); }
                    break;
                default:
                    // e.g. session/close: an error here must never end the turn
                    if (errorMessage != null) ProcessEvent(AcpEvent.OfSystem(_config.Name + " `" + method + "` failed: " + errorMessage, "rpc_error"));
                    break;
            }
        }

        void HandleRequestTimeout(string method, int id, int ms)
        {
            int s = ms / 1000;
            if (method == "initialize" || method == "session/new" || method == "session/resume" || method == "session/load" || method == "authenticate")
                FailHandshake(_config.Name + (_transportLabel != null ? " (" + _transportLabel + ")" : "") + " did not answer `" + method + "` within " + s + " s. Check that the agent is installed, signed in, and starts in a terminal; then try again.");
            else if (method == "session/set_model" || method == "session/set_config_option" || method == "session/set_mode")
            {
                // Clear stuck pending request so subsequent turns never enter a 15s infinite timeout retry loop (macOS v2.5.49 fix)
                if (method == "session/set_model") _requestedModelId = null;
                else if (method == "session/set_config_option") { _requestedModelId = null; _requestedEffort = null; }
                ProcessEvent(AcpEvent.OfSystem(_config.Name + " did not confirm `" + method + "` within " + s + " s.", "rpc_timeout"));
                ReleasePromptGate(id);
            }
        }

        void FailHandshake(string message)
        {
            ProcessEvent(AcpEvent.OfError(message));
            FlushPendingYields();
            TerminateCurrentProcess();
            SetState("error", message);
        }

        void BootstrapSession()
        {
            if (AcpSessionSetup.BootstrapMethod(_agentCaps, _sessionId) == "session/resume")
            {
                int rid = NextRequestId();
                _resumeTarget = _sessionId;
                Track(rid, "session/resume", _sessionId, HandshakeTimeoutMs);
                WriteRpc(AcpRpc.SessionResume(rid, _sessionId, WorkingDirectory));
                return;
            }
            SendSessionNew();
        }

        void SessionDidBecomeReady(string sid)
        {
            _sessionId = sid;
            ProcessEvent(AcpEvent.OfSessionInit(sid, _currentModelId));
            if (_pendingPromptText != null)
            {
                string p = _pendingPromptText;
                _pendingPromptText = null;
                DispatchPrompt(p);
            }
            else
            {
                SendModelChangeIfNeeded(); // a selection made before the session existed is applied now
                SetState("ready", null);
            }
        }

        string WorkingDirectory { get { return string.IsNullOrEmpty(_workspace) ? Environment.CurrentDirectory : _workspace; } }

        void SendSessionNew()
        {
            int id = NextRequestId();
            Track(id, "session/new", null, HandshakeTimeoutMs);
            WriteRpc(AcpRpc.SessionNew(id, WorkingDirectory));
        }

        /// <summary>Requests the agent sends to the client (fs/*, terminal/*, session/request_permission). Every request is answered.</summary>
        void HandleAgentRequest(string method, object reqId, Dictionary<string, object> json)
        {
            var prms = AcpJson.Obj(json, "params") ?? new Dictionary<string, object>();
            switch (method)
            {
                case "fs/read_text_file":
                {
                    string path = AcpJson.Str(prms, "path");
                    if (path == null) { WriteRpc(AcpRpc.Error(reqId, -32602, "Missing path")); return; }
                    string resolved = ResolveWorkspacePath(path);
                    if (!IsPathInsideWorkspace(resolved)) { WriteRpc(AcpRpc.Error(reqId, -32602, "Path outside workspace")); return; }
                    try
                    {
                        if (new FileInfo(resolved).Length > MaxFileBytes) { WriteRpc(AcpRpc.Error(reqId, -32000, "File too large")); return; }
                        string content = File.ReadAllText(resolved, Encoding.UTF8);
                        content = SliceLines(content, AcpJson.Int(prms, "line"), AcpJson.Int(prms, "limit"));
                        WriteRpc(AcpRpc.Result(reqId, AcpJson.D("content", content)));
                    }
                    catch (Exception ex) { WriteRpc(AcpRpc.Error(reqId, -32000, ex.Message)); }
                    break;
                }
                case "fs/write_text_file":
                {
                    string path = AcpJson.Str(prms, "path"), content = AcpJson.Str(prms, "content");
                    if (path == null || content == null) { WriteRpc(AcpRpc.Error(reqId, -32602, "Missing path or content")); return; }
                    string resolved = ResolveWorkspacePath(path);
                    if (!IsPathInsideWorkspace(resolved)) { WriteRpc(AcpRpc.Error(reqId, -32602, "Path outside workspace")); return; }
                    try
                    {
                        Directory.CreateDirectory(Path.GetDirectoryName(resolved));
                        string tmp = resolved + ".mc-acp-" + Guid.NewGuid().ToString("N").Substring(0, 6) + ".tmp";
                        File.WriteAllText(tmp, content, new UTF8Encoding(false));
                        try { if (File.Exists(resolved)) File.Replace(tmp, resolved, null); else File.Move(tmp, resolved); }
                        catch (IOException) { File.Copy(tmp, resolved, true); }
                        finally { try { if (File.Exists(tmp)) File.Delete(tmp); } catch { } }
                        WriteRpc(AcpRpc.Result(reqId, null));
                    }
                    catch (Exception ex) { WriteRpc(AcpRpc.Error(reqId, -32000, ex.Message)); }
                    break;
                }
                case "session/request_permission":
                {
                    if (_config.PermissionMode == AcpPermissionMode.FullAuto)
                    {
                        var opt = (AcpJson.Objs(prms, "options") ?? new List<Dictionary<string, object>>()).FirstOrDefault(o => (AcpJson.Str(o, "kind") ?? "").StartsWith("allow", StringComparison.Ordinal));
                        WriteRpc(AcpRpc.PermissionSelected(reqId, (opt != null ? AcpJson.Str(opt, "optionId") : null) ?? "allow_once"));
                        return;
                    }
                    if (_isStopping) { WriteRpc(AcpRpc.PermissionCancelled(reqId)); return; } // turn being cancelled: answer at once
                    string key = AcpJson.RpcIdString(reqId) + "@" + GenPrefix();
                    _openPermissions[key] = reqId;
                    foreach (var ev in AcpRpc.ParseEvents(json))
                    {
                        if (ev.Kind == "permission") { ev.Permission.Id = key; ProcessEvent(ev); ResolvePermission(ev.Permission); }
                        else ProcessEvent(ev);
                    }
                    break;
                }
                case "terminal/create":
                {
                    string cmd = AcpJson.Str(prms, "command") ?? "cmd.exe";
                    var cmdArgs = AcpJson.Strs(prms, "args") ?? new List<string>();
                    string cwdParam = AcpJson.Str(prms, "cwd");
                    string cwd = cwdParam != null ? ResolveWorkspacePath(cwdParam) : WorkingDirectory;
                    if (!IsPathInsideWorkspace(cwd)) { WriteRpc(AcpRpc.Error(reqId, -32602, "Terminal cwd outside workspace: " + cwd)); return; }
                    string termId = "term_" + Guid.NewGuid().ToString("N").Substring(0, 12);
                    var env = AcpToolEnvironment.CurrentEnvironment();
                    string curPath; env.TryGetValue("PATH", out curPath);
                    env["PATH"] = AcpToolEnvironment.AugmentedPath(curPath, null);
                    env.Remove("MICROCODE_LOCAL_API_TOKEN");
                    foreach (var e in AcpJson.Objs(prms, "env") ?? new List<Dictionary<string, object>>())
                    {
                        string k = AcpJson.Str(e, "name"), v = AcpJson.Str(e, "value");
                        if (k != null && v != null) env[k] = v;
                    }
                    try
                    {
                        var term = new AcpManagedTerminal(termId, AcpJson.Int(prms, "outputByteLimit"));
                        Action<AcpSpawnedProcess> wire = sp => { sp.OnStdout = term.Append; };
                        // an executable runs with real argv; anything else (builtins, command lines) through cmd.exe /d /s /c like `zsh -lc`
                        string exe = Path.IsPathRooted(cmd) && File.Exists(cmd) ? cmd : (cmdArgs.Count > 0 || cmd.IndexOf(' ') < 0 ? AcpHostService.ResolveExecutablePath(cmd) : null);
                        if (exe != null && !AcpCommandLine.IsBatch(exe)) term.Process = AcpSpawnedProcess.Spawn(exe, cmdArgs, env, cwd, false, true, false, wire);
                        else
                        {
                            if (exe != null && (exe.IndexOf('\r') >= 0 || exe.IndexOf('\n') >= 0))
                                throw new InvalidOperationException("Invalid executable path.");
                            foreach (var a in cmdArgs)
                                if (a != null && (a.IndexOf('\r') >= 0 || a.IndexOf('\n') >= 0))
                                    throw new InvalidOperationException("Control characters are not allowed in terminal arguments.");
                            string head = exe != null ? CmdQuote(exe) : (cmd ?? "").Replace("\r", "").Replace("\n", "");
                            string line = head + (cmdArgs.Count > 0 ? " " + string.Join(" ", cmdArgs.Select(x => CmdQuote(x))) : "");
                            string comspec = System.Environment.GetEnvironmentVariable("ComSpec") ?? "cmd.exe";
                            term.Process = AcpSpawnedProcess.SpawnCommandLine(comspec, "/d /s /c \"" + line + "\"", env, cwd, false, true, wire);
                        }
                        _terminals[termId] = term;
                        WriteRpc(AcpRpc.Result(reqId, AcpJson.D("terminalId", termId)));
                    }
                    catch (Exception ex) { WriteRpc(AcpRpc.Error(reqId, -32000, ex.Message)); }
                    break;
                }
                case "terminal/output":
                {
                    AcpManagedTerminal term;
                    string tid = AcpJson.Str(prms, "terminalId");
                    if (tid == null || !_terminals.TryGetValue(tid, out term)) { WriteRpc(AcpRpc.Error(reqId, -32602, "Unknown terminalId")); return; }
                    var res = AcpJson.D("output", term.Output, "truncated", term.Truncated);
                    var status = term.ExitStatus;
                    if (status != null) res["exitStatus"] = status;
                    WriteRpc(AcpRpc.Result(reqId, res));
                    break;
                }
                case "terminal/wait_for_exit":
                {
                    AcpManagedTerminal term;
                    string tid = AcpJson.Str(prms, "terminalId");
                    if (tid == null || !_terminals.TryGetValue(tid, out term)) { WriteRpc(AcpRpc.Error(reqId, -32602, "Unknown terminalId")); return; }
                    var gen = _generation;
                    var t2 = term;
                    ThreadPool.QueueUserWorkItem(delegate
                    {
                        try { t2.Process.Proc.WaitForExit(); } catch { }
                        t2.Process.WaitForPipes(1000);
                        lock (_gate)
                        {
                            if (_generation != gen) return;
                            WriteRpc(AcpRpc.Result(reqId, t2.ExitStatus ?? AcpJson.D("exitCode", null, "signal", null)));
                        }
                    });
                    break;
                }
                case "terminal/kill":
                {
                    AcpManagedTerminal term;
                    string tid = AcpJson.Str(prms, "terminalId");
                    if (tid != null && _terminals.TryGetValue(tid, out term)) { var k = term; ThreadPool.QueueUserWorkItem(delegate { k.Kill(); }); }
                    WriteRpc(AcpRpc.Result(reqId, null));
                    break;
                }
                case "terminal/release":
                {
                    AcpManagedTerminal term;
                    string tid = AcpJson.Str(prms, "terminalId");
                    if (tid != null && _terminals.TryGetValue(tid, out term)) { _terminals.Remove(tid); term.Release(); }
                    WriteRpc(AcpRpc.Result(reqId, null));
                    break;
                }
                default:
                    // every request must be answered; an unanswered one blocks the agent indefinitely
                    WriteRpc(AcpRpc.Error(reqId, -32601, "Method not found: " + method));
                    break;
            }
        }

        /// <summary>cmd.exe-level quoting for one argument of a terminal command line (the macOS shellQuoted equivalent).</summary>
        static string CmdQuote(string arg)
        {
            if (string.IsNullOrEmpty(arg)) return "\"\"";
            string s = arg.Replace("\r", "").Replace("\n", "");
            if (s.IndexOfAny(new[] { ' ', '\t', '"', '&', '|', '<', '>', '^', '(', ')', '%', '!', ';', ',' }) < 0) return s;
            // Inside cmd.exe /d /s /c "...", quote the token and escape backslashes before quotes + quotes + % so cmd cannot break out.
            var sb = new StringBuilder("\"");
            int bs = 0;
            foreach (char c in s)
            {
                if (c == '\\') { bs++; continue; }
                if (c == '"') { sb.Append('\\', bs * 2 + 1).Append('"'); bs = 0; continue; }
                if (bs > 0) { sb.Append('\\', bs); bs = 0; }
                if (c == '%') sb.Append("%%");
                else sb.Append(c);
            }
            if (bs > 0) sb.Append('\\', bs * 2);
            sb.Append('"');
            return sb.ToString();
        }

        /// <summary>Optional 1-based `line` and `limit` per the ACP spec, clamped before any arithmetic (agent values may be huge).</summary>
        public static string SliceLines(string content, int? line, int? limit)
        {
            if (!line.HasValue && !limit.HasValue) return content;
            var lines = content.Split('\n');
            int startLine = Math.Max(line ?? 1, 1);
            int start = Math.Min(startLine - 1, lines.Length);
            int end = limit.HasValue ? start + Math.Min(Math.Max(limit.Value, 0), lines.Length - start) : lines.Length;
            return string.Join("\n", lines, start, end - start);
        }

        string ResolveWorkspacePath(string path)
        {
            try
            {
                if (Path.IsPathRooted(path)) return Path.GetFullPath(path);
                return Path.GetFullPath(Path.Combine(WorkingDirectory, path));
            }
            catch { return path; }
        }

        bool IsPathInsideWorkspace(string target) { return IsInside(_workspace, target); }

        /// <summary>Target equals the workspace or lies under it (after normalizing and resolving reparse points). No workspace = allowed.</summary>
        public static bool IsInside(string workspace, string target)
        {
            if (string.IsNullOrEmpty(workspace)) return true;
            try
            {
                string ws = RealPath(Path.GetFullPath(workspace)).TrimEnd('\\', '/');
                string t = RealPath(Path.GetFullPath(target)).TrimEnd('\\', '/');
                return string.Equals(t, ws, StringComparison.OrdinalIgnoreCase) || t.StartsWith(ws + "\\", StringComparison.OrdinalIgnoreCase) || t.StartsWith(ws + "/", StringComparison.OrdinalIgnoreCase);
            }
            catch { return false; }
        }

        /// <summary>Resolves junctions / symlinks on the deepest existing ancestor so a link inside the workspace cannot point out of it.</summary>
        static string RealPath(string full)
        {
            string existing = full;
            string rest = "";
            while (!string.IsNullOrEmpty(existing) && !File.Exists(existing) && !Directory.Exists(existing))
            {
                string parent = Path.GetDirectoryName(existing);
                if (parent == null || parent == existing) return full;
                rest = Path.Combine(Path.GetFileName(existing), rest);
                existing = parent;
            }
            string real = AcpNativePath.FinalPath(existing) ?? existing;
            return rest.Length == 0 ? real : Path.Combine(real, rest.TrimEnd('\\'));
        }

        // ── event dispatch (immediate state, coalesced delivery) ─────────────

        void ProcessEvent(AcpEvent ev)
        {
            if (_config.Kind == AcpAgentKinds.Codex && !IsStandardAcp && ev.Kind == "complete")
            {
                _codexCompletion = new AcpTurnResult { TokensUsed = ev.TokensUsed };
                return; // emit completion once, after the process actually exits
            }
            ApplySideEffects(ev);
            _pendingYield.Add(ev);
            if (_batchDepth == 0) FlushPendingYields();
        }

        void FlushPendingYields()
        {
            if (_pendingYield.Count == 0) return;
            var batch = Coalesce(_pendingYield);
            _pendingYield.Clear();
            foreach (var ev in batch) Deliver(ev);
        }

        void Deliver(AcpEvent ev)
        {
            _events.Add(ev);
            if (_events.Count > MaxRetainedEvents + 250) _events.RemoveRange(0, _events.Count - MaxRetainedEvents);
            var h = EventRaised;
            if (h != null) { try { h(this, ev); } catch (Exception ex) { Debug.WriteLine("acp event handler: " + ex.Message); } }
            var turn = _turn;
            if (turn == null) return;
            if (ev.Kind == "text") turn.Text.Append(ev.Text);
            var cb = turn.OnEvent;
            if (cb != null) { try { cb(ev); } catch (Exception ex) { Debug.WriteLine("acp turn handler: " + ex.Message); } }
            if (IsStandardAcp && ev.EndsTurn)
            {
                // a persistent ACP agent keeps running between turns: the session/prompt response ends this turn
                string stop = ev.Kind == "complete" && ev.SessionId != null && ev.SessionId.StartsWith("acp_turn_", StringComparison.Ordinal) ? ev.SessionId.Substring(9) : "";
                FinishTurn(new AcpTurnResult { Text = turn.Text.ToString(), StopReason = stop, Error = ev.Kind == "error" ? ev.Text : null, TokensUsed = ev.TokensUsed });
            }
        }

        void FinishTurn(AcpTurnResult result)
        {
            var turn = _turn;
            if (turn == null) return;
            _turn = null;
            if (string.IsNullOrEmpty(result.Text)) result.Text = turn.Text.ToString();
            turn.Tcs.TrySetResult(result);
        }

        static List<AcpEvent> Coalesce(List<AcpEvent> events)
        {
            var merged = new List<AcpEvent>(events.Count);
            foreach (var ev in events)
            {
                var last = merged.Count > 0 ? merged[merged.Count - 1] : null;
                if (last != null && ((last.Kind == "text" && ev.Kind == "text") || (last.Kind == "thinking" && ev.Kind == "thinking")))
                {
                    merged[merged.Count - 1] = new AcpEvent { Kind = last.Kind, Text = last.Text + ev.Text, Time = last.Time };
                    continue;
                }
                merged.Add(ev);
            }
            return merged;
        }

        void ApplySideEffects(AcpEvent ev)
        {
            switch (ev.Kind)
            {
                case "text": _streamingText.Append(ev.Text); break;
                case "permission": _pendingPermissions.Add(ev.Permission); RaiseChanged(); break;
                case "error": SetState("error", ev.Text); break;
                case "complete":
                    if (ev.SessionId != null && !ev.SessionId.StartsWith("acp_turn_", StringComparison.Ordinal) && ev.SessionId != "completed" && ev.SessionId != "unknown") _sessionId = ev.SessionId;
                    if (!_isStopping) SetState("ready", null);
                    _taskStart = null;
                    break;
                case "session_init":
                    _sessionId = ev.SessionId;
                    if (ev.Model != null) _model = ev.Model;
                    SetState("running", null);
                    break;
                case "system":
                    if (ev.Usage != null) _contextUsage = ev.Usage;
                    if (ev.SessionTitle != null) _sessionTitle = ev.SessionTitle;
                    if (ev.ModeId != null) _currentModeId = ev.ModeId;
                    if (ev.Commands != null) _availableCommands = ev.Commands;
                    if (ev.ConfigOptions != null) ApplyConfigOptions(ev.ConfigOptions);
                    break;
            }
        }
    }

    /// <summary>GetFinalPathNameByHandle: the real path of an existing file / directory (junctions and symlinks resolved).</summary>
    public static class AcpNativePath
    {
        [System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
        static extern IntPtr CreateFileW(string name, uint access, uint share, IntPtr sec, uint disposition, uint flags, IntPtr template);
        [System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, SetLastError = true)]
        static extern uint GetFinalPathNameByHandleW(IntPtr h, StringBuilder buf, uint len, uint flags);
        [System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
        static extern bool CloseHandle(IntPtr h);

        public static string FinalPath(string path)
        {
            if (Environment.OSVersion.Platform != PlatformID.Win32NT) return null;
            IntPtr h = IntPtr.Zero;
            try
            {
                // FILE_FLAG_BACKUP_SEMANTICS lets CreateFile open directories; no access rights needed for the query
                h = CreateFileW(path, 0, 7, IntPtr.Zero, 3, 0x02000000, IntPtr.Zero);
                if (h == IntPtr.Zero || h == new IntPtr(-1)) return null;
                var sb = new StringBuilder(1024);
                uint n = GetFinalPathNameByHandleW(h, sb, (uint)sb.Capacity, 0);
                if (n == 0 || n >= sb.Capacity) return null;
                string s = sb.ToString();
                if (s.StartsWith(@"\\?\UNC\", StringComparison.Ordinal)) return @"\\" + s.Substring(8);
                if (s.StartsWith(@"\\?\", StringComparison.Ordinal)) return s.Substring(4);
                return s;
            }
            catch { return null; }
            finally { if (h != IntPtr.Zero && h != new IntPtr(-1)) CloseHandle(h); }
        }
    }
}
