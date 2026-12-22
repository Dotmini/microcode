// ACP host service — port of ACPHostService (MicroCode/Services/AgentCore/ACPHostService.swift): detects the 12 installable
// agent kinds (+ custom), keeps the registered agent configs (persisted), owns one AcpAgentSession per config, resolves
// executables on Windows (PATHEXT, npm / pnpm / volta / scoop / winget dirs), and keeps the legacy one-shot API
// (ListKnown / RunPrompt / RegisterAdapter) the chat `/acp` command and sub-agents use.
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
    public class AcpAgentInfo
    {
        /// <summary>Short id (`claude`, `codex`, `gemini`, …) accepted by `/acp`.</summary>
        public string Id = "";
        public string EngineId = "";
        public string Name = "";
        public string Command = "";
        public string ResolvedPath = "";
        public bool Available;
        public string ArgTemplate = "";
        public bool UseStdinPrompt;
        /// <summary>True when an ACP adapter (or the agent itself) speaks ACP; null when not resolved yet.</summary>
        public bool? UsesAcp;
        public string AdapterLabel = "", InstallCommand;
    }

    public class AcpRunResult
    {
        public string AgentId = "";
        public int ExitCode = -1;
        public string Output = "";
        public string Error = "";
        public bool Success;
        public long DurationMs;
        public string StopReason = "";
    }

    public static class AcpHostService
    {
        static readonly object _gate = new object();
        /// <summary>One-shot adapters registered with RegisterAdapter (argument template with {prompt}).</summary>
        static readonly Dictionary<string, AcpAgentInfo> _adapters = new Dictionary<string, AcpAgentInfo>(StringComparer.OrdinalIgnoreCase);
        static List<AcpAgentConfig> _configs;
        static readonly Dictionary<string, AcpAgentSession> _sessions = new Dictionary<string, AcpAgentSession>();
        static readonly Dictionary<string, string> _detected = new Dictionary<string, string>(); // kind raw → path
        const string ConfigKey = "acpAgentConfigs";

        /// <summary>Configs, sessions, detection or adapter resolutions changed (may fire on any thread).</summary>
        public static event Action Changed;
        /// <summary>The config the ACP chat is using (null = none).</summary>
        public static string ActiveAgentId;

        static void Raise() { var h = Changed; if (h != null) { try { h(); } catch { } } }

        // ── executable resolution (Windows) ──────────────────────────────────

        static readonly string[] RunnableExts = { ".exe", ".cmd", ".bat", ".com" };

        public static bool IsRunnableFile(string path)
        {
            string ext = (Path.GetExtension(path ?? "") ?? "").ToLowerInvariant();
            return RunnableExts.Contains(ext);
        }

        /// <summary>`dir\name` with a runnable extension (npm also writes an extensionless sh shim next to name.cmd: never pick that).</summary>
        public static string ProbeDirectory(string dir, string name)
        {
            if (string.IsNullOrWhiteSpace(dir) || string.IsNullOrWhiteSpace(name)) return null;
            try
            {
                string d = dir.Trim().Trim('"');
                if (IsRunnableFile(name)) { string p = Path.Combine(d, name); return File.Exists(p) ? p : null; }
                foreach (var ext in RunnableExts) { string p = Path.Combine(d, name + ext); if (File.Exists(p)) return p; }
            }
            catch { }
            return null;
        }

        /// <summary>Fast non-recursive executable lookup: absolute path, standard install dirs, fresh Registry User+Machine PATH, then process PATH.
        /// Never spawns a process.</summary>
        public static string ResolveExecutablePathBasic(string command)
        {
            string trimmed = (command ?? "").Trim().Trim('"');
            if (trimmed.Length == 0) return null;
            try
            {
                if (Path.IsPathRooted(trimmed))
                {
                    if (File.Exists(trimmed) && IsRunnableFile(trimmed)) return trimmed;
                    foreach (var ext in RunnableExts) if (File.Exists(trimmed + ext)) return trimmed + ext;
                    string baseName = Path.GetFileNameWithoutExtension(trimmed);
                    return baseName.Length > 0 && baseName != trimmed ? ResolveExecutablePathBasic(baseName) : null;
                }
                if (trimmed.IndexOfAny(new[] { '\\', '/' }) >= 0) return null;
            }
            catch { return null; }
            foreach (var dir in AcpToolEnvironment.StandardDirectories())
            {
                string hit = ProbeDirectory(dir, trimmed);
                if (hit != null) return hit;
            }
            // Fresh User + Machine PATH from Registry so CLIs installed via nvm/fnm/pnpm/choco or after launch are found immediately
            foreach (var target in new[] { EnvironmentVariableTarget.User, EnvironmentVariableTarget.Machine })
            {
                string regPath = null;
                try { regPath = Environment.GetEnvironmentVariable("PATH", target); } catch { }
                if (string.IsNullOrEmpty(regPath)) continue;
                foreach (var rawDir in regPath.Split(';'))
                {
                    string dir = Environment.ExpandEnvironmentVariables(rawDir.Trim().Trim('"'));
                    string hit = ProbeDirectory(dir, trimmed);
                    if (hit != null) return hit;
                }
            }
            foreach (var dir in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(';'))
            {
                string hit = ProbeDirectory(dir, trimmed);
                if (hit != null) return hit;
            }
            return null;
        }

        /// <summary>Resolves a command name or path to a runnable file: basic lookup + cached login-shell/npm-prefix directories.
        /// Never spawns a process.</summary>
        public static string ResolveExecutablePath(string command)
        {
            string hit = ResolveExecutablePathBasic(command);
            if (hit != null) return hit;
            string trimmed = (command ?? "").Trim().Trim('"');
            if (trimmed.Length == 0 || trimmed.IndexOfAny(new[] { '\\', '/' }) >= 0) return null;
            foreach (var dir in AcpLoginShellPath.CachedDirectories())
            {
                hit = ProbeDirectory(dir, trimmed);
                if (hit != null) return hit;
            }
            return null;
        }

        /// <summary>The genuine headless CLI for a kind, avoiding false positives (the Zed GUI launcher, `gh` without Copilot).</summary>
        public static string ResolveAgentBinary(AcpAgentKind kind)
        {
            if (kind == null || kind == AcpAgentKinds.Custom) return null;
            if (kind == AcpAgentKinds.Copilot)
            {
                string standalone = ResolveExecutablePath("copilot");
                if (standalone != null) return standalone;
                foreach (var root in new[] { Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData) })
                {
                    string managed = ProbeDirectory(Path.Combine(root, "GitHub CLI", "copilot"), "copilot");
                    if (managed != null) return managed;
                }
                return null;
            }
            if (kind == AcpAgentKinds.Zed) return ResolveExecutablePath("zed-acp"); // the `zed` CLI only opens the editor
            return string.IsNullOrEmpty(kind.DefaultCommand) ? null : ResolveExecutablePath(kind.DefaultCommand);
        }

        // ── configs ──────────────────────────────────────────────────────────

        static void EnsureLoaded()
        {
            if (_configs != null) return;
            _configs = new List<AcpAgentConfig>();
            var arr = DJ.AsList(DJ.S.DeserializeObject(Defaults.Str(ConfigKey, null) ?? "[]"));
            if (arr == null) return;
            bool healed = false;
            foreach (var o in arr.OfType<Dictionary<string, object>>())
            {
                var c = new AcpAgentConfig
                {
                    Id = AcpJson.Str(o, "id") ?? Guid.NewGuid().ToString(),
                    Name = AcpJson.Str(o, "name") ?? "",
                    KindRaw = AcpJson.Str(o, "type") ?? "custom",
                    Command = AcpJson.Str(o, "command") ?? "",
                    Arguments = AcpJson.Strs(o, "arguments") ?? new List<string>(),
                    PermissionMode = ParseMode(AcpJson.Str(o, "permissionMode")),
                    IsEnabled = AcpJson.Bool(o, "isEnabled") != false,
                    AutoDetected = AcpJson.Bool(o, "autoDetected") == true
                };
                var env = AcpJson.Obj(o, "environment");
                if (env != null) foreach (var kv in env) if (kv.Value is string) c.Environment[kv.Key] = (string)kv.Value;
                // purge false-positive auto-detected launchers (`zed`, bare `gh` without Copilot CLI)
                string baseName = Path.GetFileNameWithoutExtension(c.Command ?? "").ToLowerInvariant();
                if (c.Kind == AcpAgentKinds.Zed && baseName == "zed") { healed = true; continue; }
                if (c.Kind == AcpAgentKinds.Copilot && baseName == "gh" && ResolveAgentBinary(AcpAgentKinds.Copilot) == null) { healed = true; continue; }
                if (ResolveExecutablePath(c.Command) == null)
                {
                    string fixedPath = ResolveAgentBinary(c.Kind);
                    if (fixedPath != null) { c.Command = fixedPath; healed = true; }
                }
                if (!c.Kind.SupportsEffortFlag)
                {
                    var stripped = AcpAgentDetection.StripEffortArguments(c.Arguments);
                    if (stripped.Count != c.Arguments.Count) { c.Arguments = stripped; healed = true; }
                }
                _configs.Add(c);
            }
            if (healed) SaveConfigs();
        }

        static AcpPermissionMode ParseMode(string s)
        {
            if (s == "fullAuto") return AcpPermissionMode.FullAuto;
            if (s == "autoApproveReads") return AcpPermissionMode.AutoApproveReads;
            return AcpPermissionMode.ReviewEach;
        }

        public static string ModeRaw(AcpPermissionMode m) { return m == AcpPermissionMode.FullAuto ? "fullAuto" : m == AcpPermissionMode.AutoApproveReads ? "autoApproveReads" : "reviewEach"; }

        public static string ModeDisplayName(AcpPermissionMode m) { return m == AcpPermissionMode.FullAuto ? "Full Auto (Trusted)" : m == AcpPermissionMode.AutoApproveReads ? "Auto-Approve Reads" : "Review Each Action"; }

        static void SaveConfigs()
        {
            var list = _configs.Select(c => (object)AcpJson.D("id", c.Id, "name", c.Name, "type", c.KindRaw, "command", c.Command, "arguments", c.Arguments,
                "environment", c.Environment.ToDictionary(kv => kv.Key, kv => (object)kv.Value), "permissionMode", ModeRaw(c.PermissionMode),
                "isEnabled", c.IsEnabled, "autoDetected", c.AutoDetected)).ToList();
            try { Defaults.Set(ConfigKey, DJ.Ser(list)); } catch { }
        }

        public static List<AcpAgentConfig> RegisteredConfigs { get { lock (_gate) { EnsureLoaded(); return _configs.Select(c => c.Clone()).ToList(); } } }

        public static Dictionary<string, string> DetectedAgents { get { lock (_gate) return new Dictionary<string, string>(_detected); } }

        /// <summary>Scans for the 12 installable kinds; registers newly found agents and heals stale paths.</summary>
        public static void DetectInstalledAgents()
        {
            lock (_gate)
            {
                EnsureLoaded();
                bool dirty = false;
                foreach (var kind in AcpAgentKinds.All)
                {
                    if (kind == AcpAgentKinds.Custom) continue;
                    string path = ResolveAgentBinary(kind);
                    if (path == null) { _detected.Remove(kind.Raw); continue; }
                    _detected[kind.Raw] = path;
                    var existing = _configs.FirstOrDefault(c => c.KindRaw == kind.Raw);
                    if (existing == null) { _configs.Add(AcpAgentConfig.DefaultFor(kind, path)); dirty = true; continue; }
                    if (ResolveExecutablePath(existing.Command) == null) { existing.Command = path; dirty = true; }
                    if (!kind.SupportsEffortFlag)
                    {
                        var stripped = AcpAgentDetection.StripEffortArguments(existing.Arguments);
                        if (stripped.Count != existing.Arguments.Count) { existing.Arguments = stripped; dirty = true; }
                    }
                    AcpAgentSession s;
                    if (_sessions.TryGetValue(existing.Id, out s)) s.SyncConfig(existing);
                }
                if (dirty) SaveConfigs();
            }
            Raise();
            RefreshAdapterResolutions(false);
        }

        /// <summary>Resolves every kind's ACP adapter off the calling thread (cached 10 min).</summary>
        public static void RefreshAdapterResolutions(bool force)
        {
            Task.Run(() =>
            {
                foreach (var kind in AcpAdapterResolver.SupportedKinds)
                {
                    string exe;
                    lock (_gate) _detected.TryGetValue(kind.Raw, out exe);
                    try { AcpAdapterResolver.Resolve(kind, exe, force); } catch { }
                }
                Raise();
            });
        }

        /// <summary>(usesAcp: null = not resolved yet, label, install command) for the agent picker.</summary>
        public static string TransportSummary(AcpAgentKind kind, out bool? usesAcp, out string installCommand)
        {
            installCommand = AcpAdapterResolver.InstallCommand(kind);
            var res = AcpAdapterResolver.Cached(kind);
            if (kind == AcpAgentKinds.Goose) { usesAcp = true; return "ACP · goose acp"; }
            if (!AcpAdapterResolver.SupportedKinds.Contains(kind)) { usesAcp = false; return "Headless CLI"; }
            if (res == null) { usesAcp = null; return "Checking for ACP adapter…"; }
            usesAcp = res.UsesAcp;
            if (res.UsesAcp) installCommand = null;
            return res.UsesAcp ? "ACP · " + res.AdapterLabel : "Headless CLI (no ACP adapter: " + res.AdapterLabel + ")";
        }

        public static void RegisterAgent(AcpAgentConfig config)
        {
            var c = config.Clone();
            if (!c.Kind.SupportsEffortFlag) c.Arguments = AcpAgentDetection.StripEffortArguments(c.Arguments);
            lock (_gate)
            {
                EnsureLoaded();
                int idx = _configs.FindIndex(x => x.Id == c.Id);
                if (idx >= 0) _configs[idx] = c; else _configs.Add(c);
                AcpAgentSession s;
                if (_sessions.TryGetValue(c.Id, out s)) s.SyncConfig(c);
                SaveConfigs();
            }
            Raise();
        }

        public static void SetPermissionMode(string configId, AcpPermissionMode mode)
        {
            lock (_gate)
            {
                EnsureLoaded();
                var c = _configs.FirstOrDefault(x => x.Id == configId);
                if (c == null || c.PermissionMode == mode) return;
                c.PermissionMode = mode;
                AcpAgentSession s;
                if (_sessions.TryGetValue(configId, out s)) s.UpdatePermissionMode(mode);
                SaveConfigs();
            }
            Raise();
        }

        public static void RemoveAgent(string configId)
        {
            AcpAgentSession s = null;
            lock (_gate)
            {
                EnsureLoaded();
                if (_sessions.TryGetValue(configId, out s)) _sessions.Remove(configId);
                _configs.RemoveAll(c => c.Id == configId);
                if (ActiveAgentId == configId) ActiveAgentId = null;
                SaveConfigs();
            }
            if (s != null) s.Stop();
            Raise();
        }

        /// <summary>Detect + register + make active in one step. Only Claude Code takes `--effort &lt;level&gt;`. Null when not installed.</summary>
        public static AcpAgentConfig QuickConnect(AcpAgentKind kind, string effort)
        {
            if (kind == null) return null;
            string path;
            lock (_gate) _detected.TryGetValue(kind.Raw, out path);
            if (path == null) { path = ResolveAgentBinary(kind); if (path != null) lock (_gate) _detected[kind.Raw] = path; }
            if (path == null) return null;
            AcpAgentConfig cfg;
            lock (_gate)
            {
                EnsureLoaded();
                var existing = _configs.FirstOrDefault(c => c.KindRaw == kind.Raw);
                cfg = existing != null ? existing.Clone() : AcpAgentConfig.DefaultFor(kind, path);
                if (ResolveExecutablePath(cfg.Command) == null) cfg.Command = path;
                var args = AcpAgentDetection.StripEffortArguments(cfg.Arguments);
                // Do not bake stale --effort into saved arguments; sync live AIReasoning.Current instead (macOS v2.5.49 fix)
                if (!string.IsNullOrEmpty(effort) && !effort.Equals("agent default", StringComparison.OrdinalIgnoreCase))
                    AIReasoning.Current = AIReasoning.Parse(effort);
                cfg.Arguments = args;
            }
            RegisterAgent(cfg);
            ActiveAgentId = cfg.Id;
            return cfg;
        }

        public static AcpAgentSession GetOrCreateSession(AcpAgentConfig config)
        {
            AcpAgentSession s;
            lock (_gate)
            {
                if (_sessions.TryGetValue(config.Id, out s)) { s.SyncConfig(config); return s; }
                s = new AcpAgentSession(config);
                _sessions[config.Id] = s;
            }
            Raise();
            return s;
        }

        public static List<AcpAgentSession> Sessions { get { lock (_gate) return _sessions.Values.ToList(); } }

        public static bool HasRunningTask { get { return Sessions.Any(s => s.IsRunningTask); } }

        public static AcpAgentSession ActiveSession
        {
            get
            {
                string id = ActiveAgentId;
                if (id == null) return null;
                lock (_gate) { AcpAgentSession s; return _sessions.TryGetValue(id, out s) ? s : null; }
            }
        }

        public static void StopAll() { foreach (var s in Sessions) s.Stop(); }

        /// <summary>New chat / clear chat: every session starts a fresh, isolated conversation.</summary>
        public static void ResetAllSessions() { foreach (var s in Sessions) s.ResetSession(); }

        /// <summary>App exit: stop sessions and kill every agent process tree.</summary>
        public static void Shutdown()
        {
            foreach (var s in Sessions) { try { s.ResetSession(); } catch { } }
            AcpSpawnedProcess.TerminateAllLive();
        }

        // ── legacy one-shot API (/acp, sub-agents) ───────────────────────────

        /// <summary>Updates a built-in ACP agent kind's executable path or arguments in persisted configs without inserting a shadowing legacy adapter.</summary>
        public static void ConfigureBuiltIn(AcpAgentKind kind, string customCommand, string customArgTemplate)
        {
            if (kind == null || kind == AcpAgentKinds.Custom) return;
            lock (_gate)
            {
                EnsureLoaded();
                _adapters.Remove(kind.Alias);
                _adapters.Remove(kind.EngineId);
                string resolved = !string.IsNullOrWhiteSpace(customCommand) ? customCommand.Trim() : (ResolveAgentBinary(kind) ?? kind.DefaultCommand);
                var existing = _configs.FirstOrDefault(c => c.KindRaw == kind.Raw);
                if (existing == null)
                {
                    existing = AcpAgentConfig.DefaultFor(kind, resolved);
                    _configs.Add(existing);
                }
                else
                {
                    existing.Command = resolved;
                }
                if (!string.IsNullOrWhiteSpace(customArgTemplate))
                {
                    var parsed = SplitTemplate(customArgTemplate.Replace("{prompt}", "").Trim());
                    if (parsed.Count > 0) existing.Arguments = kind.SupportsEffortFlag ? parsed : AcpAgentDetection.StripEffortArguments(parsed);
                }
                AcpAgentSession s;
                if (_sessions.TryGetValue(existing.Id, out s)) s.SyncConfig(existing);
                SaveConfigs();
            }
            Raise();
        }

        public static void RegisterAdapter(string id, string name, string command, string argTemplate, bool useStdinPrompt)
        {
            if (string.IsNullOrWhiteSpace(id)) return;
            string cleanId = id.Trim();
            // Never let legacy RegisterAdapter shadow a built-in ACP kind (claude, codex, gemini, goose, cursor, ...)
            var builtIn = AcpAgentKinds.Find(cleanId);
            if (builtIn != null && builtIn != AcpAgentKinds.Custom)
            {
                ConfigureBuiltIn(builtIn, command, argTemplate);
                return;
            }
            lock (_gate)
            {
                _adapters[cleanId] = new AcpAgentInfo
                {
                    Id = cleanId, EngineId = cleanId, Name = name ?? cleanId, Command = command ?? cleanId,
                    ArgTemplate = argTemplate ?? "{prompt}", UseStdinPrompt = useStdinPrompt
                };
            }
            Raise();
        }

        /// <summary>The 12 installable kinds (custom excluded) plus custom adapters registered with RegisterAdapter. File checks only.</summary>
        public static List<AcpAgentInfo> ListKnown()
        {
            var list = new List<AcpAgentInfo>();
            var seenIds = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var kind in AcpAgentKinds.All)
            {
                if (kind == AcpAgentKinds.Custom) continue;
                string path = ResolveAgentBinary(kind);
                if (path == null)
                {
                    // Check persisted custom command path configured by user
                    var cfg = RegisteredConfigs.FirstOrDefault(c => c.KindRaw == kind.Raw);
                    if (cfg != null && !string.IsNullOrEmpty(cfg.Command))
                        path = ResolveExecutablePath(cfg.Command) ?? (File.Exists(cfg.Command) ? cfg.Command : null);
                }
                bool? usesAcp; string install;
                string label = TransportSummary(kind, out usesAcp, out install);
                var cachedAdapter = AcpAdapterResolver.Cached(kind);
                bool hasDedicatedAdapter = cachedAdapter != null && cachedAdapter.UsesAcp && !string.IsNullOrEmpty(cachedAdapter.Executable);
                string effectivePath = path ?? (hasDedicatedAdapter ? cachedAdapter.Executable : "");
                seenIds.Add(kind.Alias);
                seenIds.Add(kind.EngineId);
                list.Add(new AcpAgentInfo
                {
                    Id = kind.Alias, EngineId = kind.EngineId, Name = kind.DisplayName, Command = kind.DefaultCommand,
                    ResolvedPath = effectivePath, Available = !string.IsNullOrEmpty(effectivePath), UsesAcp = usesAcp, AdapterLabel = label, InstallCommand = install
                });
            }
            lock (_gate)
            {
                foreach (var a in _adapters.Values)
                {
                    if (seenIds.Contains(a.Id)) continue;
                    string resolved = ResolveExecutablePath(a.Command) ?? (File.Exists(a.Command) ? a.Command : null);
                    list.Add(new AcpAgentInfo { Id = a.Id, EngineId = a.EngineId, Name = a.Name, Command = a.Command, ArgTemplate = a.ArgTemplate, UseStdinPrompt = a.UseStdinPrompt, ResolvedPath = resolved ?? "", Available = resolved != null, UsesAcp = AcpAgentDetection.IsAcp(a.Command, SplitTemplate(a.ArgTemplate)) });
                }
            }
            return list;
        }

        public static List<AcpAgentInfo> ListAvailable() { return ListKnown().Where(a => a.Available).ToList(); }

        public static AcpRunResult RunPrompt(string agentId, string prompt, string cwd) { return RunPrompt(agentId, prompt, cwd, 120000); }

        public static AcpRunResult RunPrompt(string agentId, string prompt, string cwd, int timeoutMs)
        {
            return RunPrompt(agentId, prompt, cwd, null, timeoutMs, null, CancellationToken.None);
        }

        /// <summary>Runs one prompt on an agent in a fresh session (real ACP when an adapter exists, else the headless CLI) and stops it.</summary>
        public static AcpRunResult RunPrompt(string agentId, string prompt, string cwd, string model, int timeoutMs, Action<AcpEvent> onEvent, CancellationToken ct)
        {
            var sw = Stopwatch.StartNew();
            var res = new AcpRunResult { AgentId = agentId ?? "" };
            var builtInKind = AcpAgentKinds.Find(agentId);
            AcpAgentInfo adapter = null;
            if (builtInKind == null || builtInKind == AcpAgentKinds.Custom)
                lock (_gate) if (!string.IsNullOrEmpty(agentId)) _adapters.TryGetValue(agentId.Trim(), out adapter);
            AcpAgentConfig cfg = null;
            if (adapter != null)
            {
                var args = SplitTemplate(adapter.ArgTemplate);
                if (!AcpAgentDetection.IsAcp(adapter.Command, args)) { var r = RunTemplate(adapter, prompt, cwd, timeoutMs); r.DurationMs = sw.ElapsedMilliseconds; return r; }
                cfg = new AcpAgentConfig { Name = adapter.Name, KindRaw = "custom", Command = adapter.Command, Arguments = args };
            }
            else
            {
                var kind = builtInKind;
                if (kind == null || kind == AcpAgentKinds.Custom) { res.Error = "Unknown ACP agent: " + (agentId ?? ""); res.DurationMs = sw.ElapsedMilliseconds; return res; }
                var registered = RegisteredConfigs.FirstOrDefault(c => c.KindRaw == kind.Raw);
                string path = ResolveAgentBinary(kind);
                if (registered == null && path == null && !AcpAdapterResolver.SupportedKinds.Contains(kind)) { res.Error = "ACP agent executable not found on PATH: " + kind.DefaultCommand; res.DurationMs = sw.ElapsedMilliseconds; return res; }
                cfg = registered != null ? registered.Clone() : AcpAgentConfig.DefaultFor(kind, path ?? kind.DefaultCommand);
                cfg.Id = Guid.NewGuid().ToString();
            }
            var session = new AcpAgentSession(cfg);
            try
            {
                var turn = session.RunTurn(prompt ?? "", string.IsNullOrEmpty(cwd) ? Environment.CurrentDirectory : cwd, model, onEvent, timeoutMs, ct);
                res.Output = turn.Text;
                res.StopReason = turn.StopReason;
                res.Error = turn.Error ?? "";
                res.Success = turn.Error == null && !turn.Superseded;
                res.ExitCode = res.Success ? 0 : 1;
            }
            finally { session.ResetSession(); }
            res.DurationMs = sw.ElapsedMilliseconds;
            return res;
        }

        /// <summary>CommandLineToArgvW-style split of an argument template (double quotes group, backslash-quote escapes).</summary>
        public static List<string> SplitTemplate(string template)
        {
            var args = new List<string>();
            if (string.IsNullOrEmpty(template)) return args;
            var cur = new StringBuilder();
            bool inQuotes = false, any = false;
            for (int i = 0; i < template.Length; i++)
            {
                char c = template[i];
                if (c == '\\')
                {
                    int bs = 0;
                    while (i < template.Length && template[i] == '\\') { bs++; i++; }
                    if (i < template.Length && template[i] == '"')
                    {
                        cur.Append('\\', bs / 2);
                        if (bs % 2 == 1) cur.Append('"'); else inQuotes = !inQuotes;
                    }
                    else { cur.Append('\\', bs); i--; }
                    any = true;
                    continue;
                }
                if (c == '"') { inQuotes = !inQuotes; any = true; continue; }
                if (!inQuotes && (c == ' ' || c == '\t')) { if (any) { args.Add(cur.ToString()); cur.Clear(); any = false; } continue; }
                cur.Append(c);
                any = true;
            }
            if (any) args.Add(cur.ToString());
            return args;
        }

        static AcpRunResult RunTemplate(AcpAgentInfo spec, string prompt, string cwd, int timeoutMs)
        {
            var res = new AcpRunResult { AgentId = spec.Id };
            string exe = File.Exists(spec.Command) ? spec.Command : ResolveExecutablePath(spec.Command);
            if (string.IsNullOrEmpty(exe)) { res.Error = "ACP agent executable not found on PATH: " + spec.Command; return res; }
            var args = SplitTemplate(spec.ArgTemplate).Select(a => a.Replace("{prompt}", prompt ?? "")).ToList();
            var outBuf = new MemoryStream();
            AcpSpawnedProcess p = null;
            try
            {
                p = AcpSpawnedProcess.Spawn(exe, args, AcpToolEnvironment.ForExecutable(exe), cwd, spec.UseStdinPrompt, false, true, sp => { sp.OnStdout = (b, n) => { lock (outBuf) outBuf.Write(b, 0, n); }; });
                if (spec.UseStdinPrompt) { p.Write(prompt ?? ""); p.CloseStdin(); }
                int waitMs = timeoutMs > 0 ? timeoutMs : 120000;
                if (!p.Proc.WaitForExit(waitMs))
                {
                    p.Terminate(0);
                    res.Error = "ACP agent timed out after " + waitMs + " ms.";
                }
                p.WaitForPipes(2000);
                res.ExitCode = p.ExitCode ?? -1;
                if (res.Error.Length == 0) res.Error = p.StderrTail;
                res.Success = res.ExitCode == 0 && !res.Error.StartsWith("ACP agent timed out", StringComparison.Ordinal);
            }
            catch (Exception ex) { res.Error = ex.Message; }
            finally { if (p != null) p.Dispose(); }
            lock (outBuf) res.Output = Encoding.UTF8.GetString(outBuf.ToArray());
            return res;
        }
    }
}
