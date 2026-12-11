// Local agent ecosystem discovery — port of MicroCode/Services/LocalEcosystemDiscovery.swift for the 12 detectable ACP agent
// kinds: installed binary, sign-in hints, and the per-agent model list (live `agy models` / `opencode models`, Codex's
// models_cache.json, Claude / Gemini / Zed settings, the list an agent reported itself over ACP, else a labelled fallback).
// Refresh / RefreshLiveModels block on CLI runs (bounded): call them off the UI thread.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using MicroCode.Core;

namespace MicroCode.Views
{
    public class AcpModelInfo
    {
        public string Id = "", Name = "", Provider = "", Badge = "";
    }

    public class AcpEngineInfo
    {
        public string Id = "", Name = "", BinaryPath, ActiveModel, Details = "";
        public bool IsInstalled, IsAuthenticated;
        public List<AcpModelInfo> Models = new List<AcpModelInfo>();
    }

    public static class AcpEcosystemDiscovery
    {
        static readonly object _gate = new object();
        static List<AcpEngineInfo> _engines = new List<AcpEngineInfo>();
        static readonly Dictionary<string, DateTime> _lastLiveQuery = new Dictionary<string, DateTime>();
        static readonly Dictionary<string, KeyValuePair<List<AcpModelInfo>, string>> _agentReported = new Dictionary<string, KeyValuePair<List<AcpModelInfo>, string>>(StringComparer.OrdinalIgnoreCase);
        static bool _reportedLoaded, _scanning;
        static readonly DateTime _launch = DateTime.UtcNow;
        /// <summary>Live CLI model lists are re-queried after this long.</summary>
        public static double LiveQueryTtlSeconds = 60;
        const string ReportedKey = "acpAgentReportedModels";

        public static event Action Changed;
        public static DateTime? LastScan { get; private set; }

        public static List<AcpEngineInfo> Engines { get { lock (_gate) return new List<AcpEngineInfo>(_engines); } }

        public static List<AcpModelInfo> ModelsFor(string engineId)
        {
            lock (_gate)
            {
                var e = _engines.FirstOrDefault(x => x.Id == engineId);
                if (e != null && e.Models.Count > 0) return new List<AcpModelInfo>(e.Models);
                EnsureReportedLoaded();
                KeyValuePair<List<AcpModelInfo>, string> rep;
                return _agentReported.TryGetValue(engineId, out rep) ? new List<AcpModelInfo>(rep.Key) : new List<AcpModelInfo>();
            }
        }

        static void Raise() { var h = Changed; if (h != null) { try { h(); } catch { } } }

        /// <summary>Scans every engine (spawns `agy models` / `opencode models` when forced or their lists are cold / older than the TTL).</summary>
        public static void Refresh(bool force)
        {
            lock (_gate) { if (_scanning) return; _scanning = true; EnsureReportedLoaded(); }
            try
            {
                var agy = DiscoverAgy(force);
                var discovered = new List<AcpEngineInfo>
                {
                    agy, DiscoverClaude(), DiscoverCodex(), DiscoverGeminiCli(), DiscoverOpenCode(force), DiscoverCursor(), DiscoverCopilot(),
                    DiscoverGoose(), DiscoverCline(), DiscoverQwen(), DiscoverAider(), DiscoverZed()
                };
                lock (_gate)
                {
                    _engines = ApplyReported(discovered);
                    LastScan = DateTime.Now;
                    foreach (var e in _engines) if (e.Models.Count > 0) AcpLiveModelRegistry.Set(e.Models.Select(m => m.Id), e.Id);
                }
            }
            finally { lock (_gate) _scanning = false; }
            Raise();
        }

        /// <summary>Live-queries any of the 10 ACP engines' model lists when its model picker opens (macOS v2.5.49 parity).</summary>
        public static void RefreshLiveModels(string engineId, bool force)
        {
            if (string.IsNullOrEmpty(engineId)) return;
            lock (_gate)
            {
                DateTime last;
                if (!force && _lastLiveQuery.TryGetValue(engineId, out last) && (DateTime.UtcNow - last).TotalSeconds < LiveQueryTtlSeconds) return;
                _lastLiveQuery[engineId] = DateTime.UtcNow;
            }
            AcpEngineInfo refreshed = null;
            switch (engineId)
            {
                case "agy": refreshed = DiscoverAgy(true); break;
                case "opencode": refreshed = DiscoverOpenCode(true); break;
                case "codex": refreshed = DiscoverCodex(); break;
                case "claude_code":
                case "claude": refreshed = DiscoverClaude(); break;
                case "gemini_cli": refreshed = DiscoverGeminiCli(); break;
                case "zed": refreshed = DiscoverZed(); break;
                case "goose": refreshed = DiscoverGoose(); break;
                case "qwen": refreshed = DiscoverQwen(); break;
                case "aider": refreshed = DiscoverAider(); break;
                case "copilot":
                case "github_copilot": refreshed = DiscoverCopilot(); break;
                case "cursor":
                case "cursor_agent": refreshed = DiscoverCursor(); break;
                case "cline": refreshed = DiscoverCline(); break;
                default: return;
            }
            if (refreshed == null) return;
            lock (_gate)
            {
                var list = new List<AcpEngineInfo>(_engines);
                int idx = list.FindIndex(e => e.Id == engineId);
                if (idx >= 0) list[idx] = refreshed; else list.Add(refreshed);
                _engines = ApplyReported(list);
                var eng = _engines.FirstOrDefault(e => e.Id == engineId);
                if (eng != null && eng.Models.Count > 0) AcpLiveModelRegistry.Set(eng.Models.Select(m => m.Id), engineId);
            }
            Raise();
        }

        /// <summary>Records the model list an agent reported over ACP and shows it in that engine's picker right away.</summary>
        public static void ApplyAgentReportedModels(string engineId, List<AcpModelInfo> models, string currentModelId)
        {
            if (models == null || models.Count == 0) return;
            lock (_gate)
            {
                EnsureReportedLoaded();
                KeyValuePair<List<AcpModelInfo>, string> existing;
                if (_agentReported.TryGetValue(engineId, out existing) && existing.Value == currentModelId && existing.Key.Select(m => m.Id).SequenceEqual(models.Select(m => m.Id))) return;
                _agentReported[engineId] = new KeyValuePair<List<AcpModelInfo>, string>(models, currentModelId);
                SaveReported();
                _engines = ApplyReported(_engines);
            }
            Raise();
        }

        static void EnsureReportedLoaded()
        {
            if (_reportedLoaded) return;
            _reportedLoaded = true;
            var o = DJ.Obj(Defaults.Str(ReportedKey, null));
            if (o == null) return;
            foreach (var kv in o)
            {
                var entry = kv.Value as Dictionary<string, object>;
                if (entry == null) continue;
                var models = (AcpJson.Objs(entry, "models") ?? new List<Dictionary<string, object>>())
                    .Select(m => new AcpModelInfo { Id = AcpJson.Str(m, "id") ?? "", Name = AcpJson.Str(m, "name") ?? "", Provider = kv.Key, Badge = AcpJson.Str(m, "badge") ?? "ACP LIVE" })
                    .Where(m => m.Id.Length > 0).ToList();
                if (models.Count > 0) _agentReported[kv.Key] = new KeyValuePair<List<AcpModelInfo>, string>(models, AcpJson.Str(entry, "currentModelId"));
            }
        }

        static void SaveReported()
        {
            var d = new Dictionary<string, object>();
            foreach (var kv in _agentReported)
                d[kv.Key] = AcpJson.D("currentModelId", kv.Value.Value, "models", kv.Value.Key.Select(m => (object)AcpJson.D("id", m.Id, "name", m.Name, "badge", m.Badge)).ToList());
            try { Defaults.Set(ReportedKey, DJ.Ser(d)); } catch { }
        }

        /// <summary>Replaces an engine's discovered list with the agent's own ACP list, unless that agent currently runs headless.</summary>
        static List<AcpEngineInfo> ApplyReported(List<AcpEngineInfo> list)
        {
            if (_agentReported.Count == 0) return list;
            return list.Select(engine =>
            {
                KeyValuePair<List<AcpModelInfo>, string> rep;
                if (!_agentReported.TryGetValue(engine.Id, out rep) || rep.Key.Count == 0 || !engine.IsInstalled) return engine;
                var kind = AcpAgentKinds.All.FirstOrDefault(k => k.EngineId == engine.Id);
                if (kind != null)
                {
                    var res = AcpAdapterResolver.Cached(kind);
                    if (res != null && !res.UsesAcp) return engine;
                }
                return new AcpEngineInfo
                {
                    Id = engine.Id, Name = engine.Name, BinaryPath = engine.BinaryPath, IsInstalled = engine.IsInstalled, IsAuthenticated = engine.IsAuthenticated,
                    ActiveModel = rep.Value ?? rep.Key[0].Id, Models = rep.Key,
                    Details = "Models reported live by the agent over ACP (" + rep.Key.Count + " models)"
                };
            }).ToList();
        }

        /// <summary>Hard-coded lists are only a fallback; label them so they never pass as live provider data.</summary>
        static List<AcpModelInfo> Fallback(string provider, params string[] idNameBadge)
        {
            var list = new List<AcpModelInfo>();
            for (int i = 0; i + 1 < idNameBadge.Length; i += 2) list.Add(new AcpModelInfo { Id = idNameBadge[i], Name = idNameBadge[i + 1], Provider = provider, Badge = "FALLBACK" });
            return list;
        }

        static string Home { get { return Environment.GetFolderPath(Environment.SpecialFolder.UserProfile); } }

        static List<AcpModelInfo> CachedModels(string id)
        {
            lock (_gate) { var e = _engines.FirstOrDefault(x => x.Id == id); return e != null ? new List<AcpModelInfo>(e.Models) : new List<AcpModelInfo>(); }
        }

        static bool ShouldQueryLive(string id, bool force, bool hasCached)
        {
            if (force || !hasCached) return true;
            if ((DateTime.UtcNow - _launch).TotalSeconds < 20) return false; // boot quiet period
            lock (_gate) { DateTime last; return !_lastLiveQuery.TryGetValue(id, out last) || (DateTime.UtcNow - last).TotalSeconds > LiveQueryTtlSeconds; }
        }

        static string RunModels(string exe, int timeoutMs)
        {
            var res = AcpProcessRunner.Run(exe, new List<string> { "models" }, AcpToolEnvironment.ForExecutable(exe), null, timeoutMs);
            return res.TimedOut ? "" : res.Stdout ?? "";
        }

        static readonly Regex Ansi = new Regex(@"\x1B\[[0-9;]*[a-zA-Z]");

        // 1. Antigravity (AGY)
        static AcpEngineInfo DiscoverAgy(bool force)
        {
            string path = AcpHostService.ResolveAgentBinary(AcpAgentKinds.Agy);
            var cached = CachedModels("agy").Where(m => { string l = m.Id.ToLowerInvariant(); return !l.Contains("4-6") && !l.EndsWith("-thinking"); }).ToList();
            var models = new List<AcpModelInfo>();
            string source = "live";
            if (path != null && ShouldQueryLive("agy", force, cached.Count > 0))
            {
                var parsed = ParseAgyModels(RunModels(path, 25000));
                if (parsed.Count > 0) { models = parsed; lock (_gate) _lastLiveQuery["agy"] = DateTime.UtcNow; }
            }
            if (models.Count == 0 && cached.Count > 0) { models = cached; source = "cached"; }
            if (models.Count == 0 && path != null)
            {
                models = Fallback("agy", "gemini-4-argon-high", "Gemini 4 Argon (High)", "gemini-4-argon-medium", "Gemini 4 Argon (Medium)", "gemini-4-argon-low", "Gemini 4 Argon (Low)",
                    "gemini-3.8-flash-high", "Gemini 3.8 Flash (High)", "gemini-3.8-flash-medium", "Gemini 3.8 Flash (Medium)", "gemini-3.8-flash-low", "Gemini 3.8 Flash (Low)",
                    "claude-opus-5-5-high", "Claude Opus 5.5 (High)", "claude-opus-5-5-medium", "Claude Opus 5.5 (Medium)", "claude-opus-5-5-low", "Claude Opus 5.5 (Low)",
                    "claude-sonnet-5-5-high", "Claude Sonnet 5.5 (High)", "claude-sonnet-5-5-medium", "Claude Sonnet 5.5 (Medium)", "claude-sonnet-5-5-low", "Claude Sonnet 5.5 (Low)",
                    "gpt-oss-120b-medium", "GPT-OSS 120B (Medium)");
                source = "fallback";
            }
            return new AcpEngineInfo
            {
                Id = "agy", Name = "Google Antigravity (AGY)", BinaryPath = path, IsInstalled = path != null, IsAuthenticated = path != null && models.Count > 0,
                ActiveModel = models.Count > 0 ? models[0].Id : null, Models = models,
                Details = models.Count == 0 ? (path != null ? "Run `agy models` or `agy auth login` to fetch live models" : "Antigravity CLI (`agy`) not installed")
                    : source == "live" ? "Live models fetched via `agy models` (" + models.Count + " models)"
                    : source == "cached" ? "Cached `agy models` list (" + models.Count + " models)"
                    : "Built-in fallback list — `agy models` returned nothing (" + models.Count + " models)"
            };
        }

        public static List<AcpModelInfo> ParseAgyModels(string output)
        {
            var results = new List<AcpModelInfo>();
            var seen = new HashSet<string>();
            string clean = Ansi.Replace(output ?? "", "");
            foreach (var segment in clean.Split(new[] { '\r', '\n' }))
            {
                string t = segment.Trim().Trim('⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏').Trim();
                if (t.Length == 0) continue;
                string ll = t.ToLowerInvariant();
                if (ll.Contains("fetching available models") || ll.StartsWith("fetching") || ll.StartsWith("usage") || ll.StartsWith("error") || ll.StartsWith("warn")) continue;
                string id, name;
                if (t.Contains("\t"))
                {
                    var parts = t.Split(new[] { '\t' }, 2);
                    id = parts[0].Trim();
                    name = parts.Length > 1 ? parts[1].Trim() : id;
                }
                else
                {
                    var parts = t.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
                    if (parts.Length == 0) continue;
                    id = parts[0];
                    name = parts.Length > 1 ? string.Join(" ", parts.Skip(1)) : id;
                }
                if (id.Length == 0 || !Regex.IsMatch(id, "^[a-zA-Z0-9._/-]+$") || !seen.Add(id)) continue;
                string l = id.ToLowerInvariant();
                string badge = l.Contains("argon") ? "FLAGSHIP" : l.Contains("high") ? "HIGH REASONING" : l.Contains("opus") ? "REASONING" : (l.Contains("sonnet") || l.Contains("pro")) ? "PRO" : l.Contains("thinking") ? "THINKING" : (l.Contains("flash") || l.Contains("low")) ? "FAST" : "AGY LIVE";
                results.Add(new AcpModelInfo { Id = id, Name = name.Length == 0 ? id : name, Provider = "agy", Badge = badge });
            }
            return results;
        }

        // 2. OpenCode
        static AcpEngineInfo DiscoverOpenCode(bool force)
        {
            string path = AcpHostService.ResolveAgentBinary(AcpAgentKinds.OpenCode);
            bool installed = path != null;
            bool authed = false;
            foreach (var auth in new[] { Path.Combine(Home, ".local", "share", "opencode", "auth.json"), Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "opencode", "auth.json") })
            {
                try { var o = DJ.Obj(File.Exists(auth) ? File.ReadAllText(auth) : null); if (o != null && o.Count > 0) authed = true; } catch { }
            }
            var cached = CachedModels("opencode").Where(m => !AcpAgentSession.RetiredOpenCodeModels.Contains(m.Id.ToLowerInvariant())).ToList();
            var models = new List<AcpModelInfo>();
            string source = "live";
            if (installed && ShouldQueryLive("opencode", force, cached.Count > 0))
            {
                var seen = new HashSet<string>();
                foreach (var line in Ansi.Replace(RunModels(path, 15000), "").Split(new[] { '\r', '\n' }))
                {
                    string t = line.Trim();
                    string tl = t.ToLowerInvariant();
                    if (t.Length == 0 || t.Contains("┌") || t.Contains("└") || t.Contains("│") || tl.Contains("error") || tl.Contains("usage")) continue;
                    var parts = t.Split(new[] { ' ' }, StringSplitOptions.RemoveEmptyEntries);
                    string id = parts.Length > 0 ? parts[0] : "";
                    if (!id.Contains("/") || AcpAgentSession.RetiredOpenCodeModels.Contains(id.ToLowerInvariant()) || !seen.Add(id)) continue;
                    bool free = id.ToLowerInvariant().Contains("free");
                    models.Add(new AcpModelInfo { Id = id, Name = parts.Length > 1 ? string.Join(" ", parts.Skip(1)) : id, Provider = "opencode", Badge = free ? "FREE" : authed ? "LIVE" : "NEEDS AUTH" });
                }
            }
            if (models.Count > 0) lock (_gate) _lastLiveQuery["opencode"] = DateTime.UtcNow;
            else if (cached.Count > 0) { models = cached; source = "cached"; }
            if (models.Count == 0 && installed)
            {
                models.Add(new AcpModelInfo { Id = AcpAgentSession.FallbackOpenCodeFreeModel, Name = "MiMo V2.6 Flash (Free)", Provider = "opencode", Badge = "FALLBACK" });
                source = "fallback";
            }
            // verified primary free model first, then other free models, then the rest
            models = models.OrderBy(m => m.Id == AcpAgentSession.FallbackOpenCodeFreeModel ? 0 : m.Id.ToLowerInvariant().Contains("free") ? 1 : 2).ThenBy(m => m.Id, StringComparer.Ordinal).ToList();
            return new AcpEngineInfo
            {
                Id = "opencode", Name = "OpenCode", BinaryPath = path, IsInstalled = installed, IsAuthenticated = authed,
                ActiveModel = models.Count > 0 ? models[0].Id : null, Models = models,
                Details = !installed ? "OpenCode CLI not installed"
                    : source == "live" ? "Live models fetched via `opencode models` (" + models.Count + " models)"
                    : source == "cached" ? "Cached `opencode models` list (" + models.Count + " models)"
                    : "Built-in fallback model — `opencode models` returned nothing"
            };
        }

        // 3. OpenAI Codex (~/.codex/models_cache.json, config.toml, auth.json)
        static AcpEngineInfo DiscoverCodex()
        {
            string dir = Path.Combine(Home, ".codex");
            string cacheFile = Path.Combine(dir, "models_cache.json"), configFile = Path.Combine(dir, "config.toml"), authFile = Path.Combine(dir, "auth.json");
            string path = AcpHostService.ResolveAgentBinary(AcpAgentKinds.Codex);
            bool installed = path != null || File.Exists(cacheFile);
            string active = null;
            try
            {
                if (File.Exists(configFile))
                    foreach (var line in File.ReadAllLines(configFile))
                    {
                        string t = line.Trim();
                        if (t.StartsWith("model =") || t.StartsWith("model="))
                        {
                            var parts = t.Split(new[] { '=' }, 2);
                            if (parts.Length > 1) active = parts[1].Trim(' ', '"', '\'');
                        }
                    }
            }
            catch { }
            var models = new List<AcpModelInfo>();
            try
            {
                var json = File.Exists(cacheFile) ? DJ.Obj(File.ReadAllText(cacheFile)) : null;
                foreach (var item in AcpJson.Objs(json, "models") ?? new List<Dictionary<string, object>>())
                {
                    string slug = AcpJson.Str(item, "slug");
                    if (slug == null) continue;
                    if ((AcpJson.Str(item, "visibility") ?? "list") == "hide" && slug != active) continue;
                    string l = slug.ToLowerInvariant();
                    string badge = slug == active ? "ACTIVE • CODEX" : (l.Contains("astra") || l.Contains("6")) ? "FLAGSHIP" : (l.Contains("sol") || l.Contains("pro")) ? "HIGH PERF" : l.Contains("luna") ? "FAST" : "CODEX LIVE";
                    models.Add(new AcpModelInfo { Id = slug, Name = AcpJson.Str(item, "display_name") ?? slug, Provider = "codex", Badge = badge });
                }
            }
            catch { }
            if (models.Count == 0) models = CachedModels("codex");
            return new AcpEngineInfo
            {
                Id = "codex", Name = "OpenAI Codex", BinaryPath = path, IsInstalled = installed, IsAuthenticated = File.Exists(authFile),
                ActiveModel = active ?? (models.Count > 0 ? models[0].Id : null), Models = models,
                Details = models.Count > 0 ? "Live models from ~/.codex/models_cache.json (" + models.Count + " models)" : installed ? "OpenAI Codex CLI installed" : "Codex CLI not installed"
            };
        }

        // 4. Claude Code (~/.claude/settings.json + CLI aliases)
        static AcpEngineInfo DiscoverClaude()
        {
            string path = AcpHostService.ResolveAgentBinary(AcpAgentKinds.ClaudeCode);
            string active = null;
            try
            {
                string settings = Path.Combine(Home, ".claude", "settings.json");
                var json = File.Exists(settings) ? DJ.Obj(File.ReadAllText(settings)) : null;
                string m = AcpJson.Str(json, "model");
                if (!string.IsNullOrEmpty(m)) active = m;
            }
            catch { }
            var models = new List<AcpModelInfo>();
            var seen = new HashSet<string>();
            foreach (var fb in Fallback("claude_code", "claude-opus-4-6", "Claude Opus 4.6", "claude-sonnet-4-6", "Claude Sonnet 4.6", "claude-haiku-4-5", "Claude Haiku 4.5"))
            {
                if (fb.Id == active) fb.Badge = "ACTIVE • FALLBACK";
                if (seen.Add(fb.Id)) models.Add(fb);
            }
            foreach (var alias in new[] { new[] { "opus", "Claude Opus (Latest Alias)", "OPUS" }, new[] { "sonnet", "Claude Sonnet (Latest Alias)", "SONNET" }, new[] { "haiku", "Claude Haiku (Latest Alias)", "HAIKU" } })
                if (seen.Add(alias[0])) models.Add(new AcpModelInfo { Id = alias[0], Name = alias[1], Provider = "claude_code", Badge = alias[0] == active ? "ACTIVE • " + alias[2] : alias[2] });
            if (active != null && seen.Add(active)) models.Add(new AcpModelInfo { Id = active, Name = "Claude (" + active + ")", Provider = "claude_code", Badge = "ACTIVE" });
            return new AcpEngineInfo
            {
                Id = "claude_code", Name = "Anthropic Claude Code", BinaryPath = path, IsInstalled = path != null, IsAuthenticated = path != null,
                ActiveModel = models.Count > 0 ? models[0].Id : active, Models = models,
                Details = path != null ? "Claude Code CLI — built-in fallback list and CLI aliases (connect over ACP for the agent's own list)" : "Claude Code CLI not installed"
            };
        }

        // 5. Zed (only a real ACP server binary counts; settings imported from %APPDATA%\Zed\settings.json)
        static AcpEngineInfo DiscoverZed()
        {
            string path = AcpHostService.ResolveAgentBinary(AcpAgentKinds.Zed);
            var models = new List<AcpModelInfo>();
            var seen = new HashSet<string>();
            string def = null;
            foreach (var f in new[] { Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Zed", "settings.json"), Path.Combine(Home, ".config", "zed", "settings.json") })
            {
                try
                {
                    if (!File.Exists(f)) continue;
                    var json = DJ.Obj(StripJsonComments(File.ReadAllText(f)));
                    var agent = AcpJson.Obj(json, "agent");
                    string m1 = AcpJson.Str(AcpJson.Obj(agent, "default_model"), "model");
                    if (!string.IsNullOrEmpty(m1) && seen.Add(m1)) { def = def ?? m1; models.Add(new AcpModelInfo { Id = m1, Name = m1, Provider = "zed", Badge = "ZED DEFAULT" }); }
                    string m2 = AcpJson.Str(AcpJson.Obj(agent, "inline_assistant_model"), "model");
                    if (!string.IsNullOrEmpty(m2) && seen.Add(m2)) models.Add(new AcpModelInfo { Id = m2, Name = m2, Provider = "zed", Badge = "ZED INLINE" });
                    string m3 = AcpJson.Str(AcpJson.Obj(AcpJson.Obj(json, "assistant"), "default_model"), "model");
                    if (!string.IsNullOrEmpty(m3) && seen.Add(m3)) { def = def ?? m3; models.Add(new AcpModelInfo { Id = m3, Name = m3, Provider = "zed", Badge = "ZED DEFAULT" }); }
                    break;
                }
                catch { }
            }
            return new AcpEngineInfo
            {
                Id = "zed", Name = "Zed / ZCode Assistant", BinaryPath = path, IsInstalled = path != null, IsAuthenticated = path != null,
                ActiveModel = def ?? (models.Count > 0 ? models[0].Id : null), Models = path != null ? models : new List<AcpModelInfo>(),
                Details = def != null ? "Zed settings imported (Default: " + def + ")" : "Zed assistant settings"
            };
        }

        static AcpEngineInfo Simple(AcpAgentKind kind, string name, string installedDetails, string missingDetails, List<AcpModelInfo> fallback)
        {
            string path = AcpHostService.ResolveAgentBinary(kind);
            var models = path != null ? fallback : new List<AcpModelInfo>();
            return new AcpEngineInfo
            {
                Id = kind.EngineId, Name = name, BinaryPath = path, IsInstalled = path != null, IsAuthenticated = path != null,
                ActiveModel = models.Count > 0 ? models[0].Id : null, Models = models, Details = path != null ? installedDetails : missingDetails
            };
        }

        static AcpEngineInfo DiscoverGeminiCli()
        {
            var e = Simple(AcpAgentKinds.GeminiCli, "Google Gemini CLI", "Google Gemini CLI (`@google/gemini-cli`) — built-in fallback list until the agent reports its models over ACP", "Install via `npm install -g @google/gemini-cli`",
                Fallback("gemini_cli", "gemini-2.5-pro", "Gemini 2.5 Pro (Gemini CLI)", "gemini-3.1-pro-preview", "Gemini 3.1 Pro Preview (Gemini CLI)", "gemini-3.8-flash", "Gemini 3.8 Flash (Gemini CLI)", "gemini-2.5-flash", "Gemini 2.5 Flash (Gemini CLI)"));
            e.ActiveModel = "gemini-2.5-pro";
            try
            {
                string settings = Path.Combine(Home, ".gemini", "settings.json");
                string m = AcpJson.Str(File.Exists(settings) ? DJ.Obj(File.ReadAllText(settings)) : null, "model");
                if (!string.IsNullOrEmpty(m)) e.ActiveModel = m;
            }
            catch { }
            return e;
        }

        static AcpEngineInfo DiscoverCursor()
        {
            return Simple(AcpAgentKinds.Cursor, "Cursor Agent CLI", "Cursor Agent CLI (`cursor-agent`) ready — built-in fallback model list", "Cursor Agent CLI (`cursor-agent`) not installed",
                Fallback("cursor", "claude-sonnet-4-6", "Claude Sonnet 4.6 (Cursor)", "gpt-5.4", "GPT-5.4 (Cursor)", "cursor-fast", "Cursor Fast"));
        }

        static AcpEngineInfo DiscoverCopilot()
        {
            bool gh = AcpHostService.ResolveExecutablePath("gh") != null;
            return Simple(AcpAgentKinds.Copilot, "GitHub Copilot CLI", "GitHub Copilot CLI detected", gh ? "GitHub CLI (`gh`) found — run `gh copilot` once to install Copilot CLI" : "Install via `npm install -g @github/copilot` or `gh copilot`",
                Fallback("copilot", "claude-sonnet-4.6", "Claude Sonnet 4.6 (Copilot)", "gpt-5.4", "GPT-5.4 (Copilot)", "gemini-2.5-pro", "Gemini 2.5 Pro (Copilot)"));
        }

        static AcpEngineInfo DiscoverGoose()
        {
            return Simple(AcpAgentKinds.Goose, "Block Goose (ACP)", "Block Goose CLI (`goose acp`) native ACP v1 agent — built-in fallback list until the agent reports its models", "Install the Goose CLI (block.github.io/goose)",
                Fallback("goose", "claude-sonnet-4-6", "Goose ACP (Claude Sonnet 4.6)", "gpt-4.1", "Goose ACP (GPT-4.1)"));
        }

        static AcpEngineInfo DiscoverCline()
        {
            return Simple(AcpAgentKinds.Cline, "Cline CLI", "Cline CLI (`cline`) autonomous coding harness — built-in fallback model list", "Install via `npm install -g cline`",
                Fallback("cline", "claude-sonnet-4-6", "Cline (Claude Sonnet 4.6)", "deepseek-r1", "Cline (DeepSeek R1)"));
        }

        static AcpEngineInfo DiscoverQwen()
        {
            return Simple(AcpAgentKinds.Qwen, "Alibaba Qwen Code", "Qwen Code CLI (`@qwen-code/qwen-code`) detected — built-in fallback list until the agent reports its models over ACP", "Install via `npm install -g @qwen-code/qwen-code`",
                Fallback("qwen", "qwen3-coder-plus", "Qwen3 Coder Plus", "qwen-max", "Qwen Max"));
        }

        static AcpEngineInfo DiscoverAider()
        {
            return Simple(AcpAgentKinds.Aider, "Aider Architect", "Aider AI Pair Programmer (`aider`) ready — built-in fallback model list", "Install via `pipx install aider-chat`",
                Fallback("aider", "sonnet", "Aider Architect (Claude Sonnet)", "deepseek", "Aider Architect (DeepSeek V3)", "o3-mini", "Aider Architect (o3-mini)"));
        }

        /// <summary>Quote-aware JSONC comment stripper: never corrupts URLs like "https://..." inside strings (macOS v2.5.49 fix).</summary>
        public static string StripJsonComments(string input)
        {
            string s = input ?? "";
            var output = new StringBuilder(s.Length);
            bool inStr = false, esc = false, inLine = false, inBlock = false;
            for (int i = 0; i < s.Length; i++)
            {
                char c = s[i];
                char next = i + 1 < s.Length ? s[i + 1] : '\0';
                if (inLine)
                {
                    if (c == '\n') { inLine = false; output.Append(c); }
                    continue;
                }
                if (inBlock)
                {
                    if (c == '*' && next == '/') { inBlock = false; i++; }
                    continue;
                }
                if (inStr)
                {
                    output.Append(c);
                    if (esc) { esc = false; }
                    else if (c == '\\') { esc = true; }
                    else if (c == '"') { inStr = false; }
                    continue;
                }
                if (c == '"') { inStr = true; output.Append(c); continue; }
                if (c == '/' && next == '/') { inLine = true; i++; continue; }
                if (c == '/' && next == '*') { inBlock = true; i++; continue; }
                output.Append(c);
            }
            return output.ToString();
        }
    }
}
