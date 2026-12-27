// Web Subscription mode (port of SubscriptionAuthManager.swift + AIClient.resolveSubscriptionExecutionTarget): requests use
// only the subscription's own credential (CLI sign-in files, an OAuth token or a portal key stored as sub.<provider> in
// Windows Credential Manager) — never a BYOK key, and a BYOK request never uses a subscription credential.
//   ChatGPT  %USERPROFILE%\.codex\auth.json (Codex Responses via the local gateway) or a pasted sk- key
//   Claude   a `claude setup-token` OAuth token (sk-ant-oat…, Anthropic Messages with the OAuth beta header)
//   Gemini   Antigravity / Gemini CLI sign-in in %USERPROFILE%\.gemini (Code Assist via the local gateway) or an AIza key
//   Copilot  a GitHub token exchanged for a Copilot session token
//   Others   API-style subscription keys at the provider's official base URL
// Each live list is the account's own (ModelCatalog key "sub:<provider>"); the built-in list shows, badged OFFLINE, only
// while no live list exists.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using MicroCode.Core;

namespace MicroCode.Views
{
    public class SubProviderInfo
    {
        public string Id, Name, Short, AiProvider, BaseUrl;
        public bool ApiKeyPortal;
        public string[] BuiltIn; // "id|Name|BADGE"
        public SubProviderInfo(string id, string name, string shortName, string aiProvider, string baseUrl, bool portal, params string[] builtIn)
        { Id = id; Name = name; Short = shortName; AiProvider = aiProvider; BaseUrl = baseUrl; ApiKeyPortal = portal; BuiltIn = builtIn; }
    }

    public static class Subscription
    {
        public static readonly List<SubProviderInfo> Providers = new List<SubProviderInfo>
        {
            new SubProviderInfo("aipass", "AI Pass (TH-AI Passport)", "AI Pass", "omni_ai", "https://de.aipass.net", true,
                "omni-o1x-pro|Omni O1X Pro (3B MoE)|PRO", "omni-o1x-lite|Omni O1X Lite (0.8B)|FAST"),
            new SubProviderInfo("thai_gemini_enterprise", "Thai Gemini Enterprise", "Thai Gemini", "gemini", "https://generativelanguage.googleapis.com/v1beta/openai", true,
                "gemini-2.5-pro|Gemini 2.5 Pro|PRO", "gemini-2.5-flash|Gemini 2.5 Flash|FAST"),
            new SubProviderInfo("tokenme", "TokenMe (9ARM)", "TokenMe", "tokenme", "https://api.tokenme.limited/api/v1", true,
                "tokenme/auto|TokenMe Auto (32K)|AUTO", "anthropic/claude-sonnet-4-6|Claude Sonnet 4.6 (TokenMe)|AGENT"),
            new SubProviderInfo("perch", "Perch AI", "Perch", "perch", "https://api.perchai.app/v1", true,
                "perch-default|Perch Default|CHAT"),
            new SubProviderInfo("chatgpt", "ChatGPT Plus / Team / Pro", "ChatGPT Plus", "openai", "https://api.openai.com/v1", false,
                "gpt-6-luna|GPT 6 Luna (Codex Flagship)|FLAGSHIP", "gpt-5.6-terra|GPT 5.6 Terra (Codex Architecture)|AGENT", "gpt-5.6-luna|GPT 5.6 Luna (Codex Fast)|FAST",
                "gpt-6.1-sol|GPT 6.1 Sol|FLAGSHIP", "gpt-6-sol|GPT 6 Sol|FLAGSHIP", "gpt-6-astra|GPT 6 Astra|REASONING", "gpt-5.6-sol|GPT 5.6 Sol|FLAGSHIP", "gpt-5.5|GPT 5.5|CHAT"),
            new SubProviderInfo("claude", "Claude Pro / Team", "Claude Pro", "anthropic", "https://api.anthropic.com/v1", false,
                "claude-sonnet-5-5|Claude Sonnet 5.5|AGENT", "claude-opus-5-5|Claude Opus 5.5|FLAGSHIP", "claude-haiku-5-5|Claude Haiku 5.5|FAST",
                "claude-sonnet-5|Claude Sonnet 5|AGENT", "claude-opus-5|Claude Opus 5|REASONING", "claude-sonnet-4-6|Claude Sonnet 4.6|AGENT", "claude-haiku-4-5|Claude Haiku 4.5|FAST"),
            new SubProviderInfo("gemini", "Gemini Advanced (Google One)", "Gemini Adv", "gemini", "https://generativelanguage.googleapis.com/v1beta", false,
                "gemini-4-argon|Gemini 4 Argon (Pro / Ultra)|FLAGSHIP", "gemini-3.8-flash-tiered|Gemini 3.8 Flash (Ultra)|FLAGSHIP", "gemini-3.8-flash|Gemini 3.8 Flash|FAST",
                "gemini-3-flash|Gemini 3 Flash|FAST", "gemini-2.5-pro|Gemini 2.5 Pro|PRO", "gemini-2.5-flash|Gemini 2.5 Flash|FAST", "gemini-2.5-flash-lite|Gemini 2.5 Flash Lite|FAST"),
            new SubProviderInfo("copilot", "GitHub Copilot (CLI / Web)", "Copilot", "copilot", "https://api.githubcopilot.com", false,
                "auto|Copilot Auto (GPT-4.1)|AUTO", "gpt-4.1|GPT-4.1 (Copilot)|CODE", "gpt-4o|GPT-4o (Copilot)|FAST", "claude-sonnet-5.5|Claude Sonnet 5.5 (Copilot Pro+)|AGENT"),
            new SubProviderInfo("deepseek", "DeepSeek Platform", "DeepSeek Web", "deepseek", "https://api.deepseek.com/v1", true,
                "deepseek-chat|DeepSeek V3 Chat|CHAT", "deepseek-reasoner|DeepSeek R1 Reasoner|REASONING"),
            new SubProviderInfo("glm", "Z.AI GLM Coding Plan", "GLM Member", "glm", "https://api.z.ai/api/coding/paas/v4", true, "glm-4.6|GLM 4.6|FLAGSHIP"),
            new SubProviderInfo("openrouter", "OpenRouter", "OpenRouter", "openrouter", "https://openrouter.ai/api/v1", true, "openrouter/auto|OpenRouter Auto|AUTO"),
            new SubProviderInfo("groq", "Groq", "Groq Free", "groq", "https://api.groq.com/openai/v1", true, "llama-3.3-70b-versatile|Llama 3.3 70B|LLAMA"),
            new SubProviderInfo("mistral", "Mistral Le Chat Pro", "Mistral Pro", "mistral", "https://api.mistral.ai/v1", true, "mistral-large-latest|Mistral Large|FLAGSHIP", "codestral-latest|Codestral|CODE"),
            new SubProviderInfo("kimi", "Kimi (Moonshot)", "Kimi Web", "kimi", "https://api.moonshot.ai/v1", true, "kimi-k2-0905-preview|Kimi K2|AGENT"),
            new SubProviderInfo("perplexity", "Perplexity Pro", "Perplexity Pro", "perplexity", "https://api.perplexity.ai", true, "sonar-pro|Sonar Pro|SEARCH", "sonar|Sonar|SEARCH"),
            new SubProviderInfo("typhoon", "Typhoon (OpenTyphoon)", "Typhoon TH", "typhoon", "https://api.opentyphoon.ai/v1", true, "typhoon-v2.5-30b-a3b-instruct|Typhoon 2.5|THAI"),
            new SubProviderInfo("qwen", "Qwen (DashScope)", "Qwen Chat", "qwen", "https://dashscope.aliyuncs.com/compatible-mode/v1", true, "qwen-max|Qwen Max|QWEN", "qwen3-coder-plus|Qwen3 Coder Plus|CODE"),
            new SubProviderInfo("grok", "SuperGrok (xAI)", "SuperGrok", "grok", "https://api.x.ai/v1", true, "grok-4|Grok 4|GROK", "grok-code-fast-1|Grok Code Fast|CODE"),
            new SubProviderInfo("cerebras", "Cerebras", "Cerebras Free", "cerebras", "https://api.cerebras.ai/v1", true, "llama-3.3-70b|Llama 3.3 70B|FAST"),
            new SubProviderInfo("together", "Together AI", "Together AI", "together", "https://api.together.xyz/v1", true, "meta-llama/Llama-3.3-70B-Instruct-Turbo|Llama 3.3 70B Turbo|LLAMA"),
            new SubProviderInfo("fireworks", "Fireworks AI", "Fireworks AI", "fireworks", "https://api.fireworks.ai/inference/v1", true, "accounts/fireworks/models/llama-v3p3-70b-instruct|Llama 3.3 70B|LLAMA"),
            new SubProviderInfo("minimax", "MiniMax", "MiniMax Web", "minimax", "https://api.minimax.io/v1", true, "MiniMax-M2|MiniMax M2|AGENT"),
            new SubProviderInfo("nvidia", "NVIDIA NIM", "NVIDIA NIM", "nvidia", "https://integrate.api.nvidia.com/v1", true, "meta/llama-3.3-70b-instruct|Llama 3.3 70B|LLAMA")
        };

        /// <summary>subscriptionActiveProvider — like the Mac, ChatGPT until the user picks another.</summary>
        public static string Active
        {
            get { string p = Defaults.Str("subscriptionActiveProvider", "chatgpt"); return Providers.Any(x => x.Id == p) ? p : "chatgpt"; }
            set { Defaults.Set("subscriptionActiveProvider", value); }
        }

        public static SubProviderInfo Info(string id) { return Providers.FirstOrDefault(p => p.Id == id) ?? Providers[0]; }

        /// <summary>The Z.AI Coding Plan lives on /api/coding/paas/v4, on api.z.ai or (region "cn") open.bigmodel.cn.</summary>
        public static string BaseUrl(string id)
        {
            if (id == "glm") return Defaults.Str("sub_glm_region", "") == "cn" ? "https://open.bigmodel.cn/api/coding/paas/v4" : "https://api.z.ai/api/coding/paas/v4";
            return Info(id).BaseUrl;
        }

        // ── credentials (Credential Manager "sub.<provider>") ────────────────────

        public static string Account(string id) { return "sub." + id; }
        public static string Token(string id) { var t = CredentialStore.Read(Account(id)); return string.IsNullOrWhiteSpace(t) ? null : t.Trim(); }

        /// <summary>Strips quotes, "Bearer " and whitespace from a pasted credential.</summary>
        public static string Normalize(string raw)
        {
            string v = AIConfig.CleanKey(raw);
            return v;
        }

        /// <summary>Saves a pasted subscription credential. Returns an error to show, or null when it was stored.</summary>
        public static string SaveToken(string id, string raw)
        {
            string v = Normalize(raw);
            if (string.IsNullOrEmpty(v)) { Disconnect(id); return null; }
            if (id == "claude" && !v.StartsWith("sk-ant-") && !v.StartsWith("codeassist_oauth:") && !v.StartsWith("claude_cli_bridge:") && !v.StartsWith("claude_web:") && !v.StartsWith("sessionKey="))
                return "Paste a Claude OAuth token (`claude setup-token`, starts with sk-ant-oat), `claude_cli_bridge:`, or `claude_web:` session.";
            if (!CredentialStore.Write(Account(id), v)) return "Windows Credential Manager refused the credential (error " + CredentialStore.LastError + ").";
            CodeAssist.Invalidate();
            ModelCatalog.Clear("sub:" + id);
            ModelCatalog.Refresh("sub:" + id, true);
            return null;
        }

        public static void Disconnect(string id)
        {
            CredentialStore.Delete(Account(id));
            CodeAssist.Invalidate();
            ModelCatalog.Clear("sub:" + id);
        }

        /// <summary>A subscription credential (stored, or a CLI sign-in found on this PC) the request path can use.</summary>
        public static bool IsConnected(string id)
        {
            string tok = Token(id) ?? "";
            switch (id)
            {
                case "chatgpt": return tok.Length > 0 || Codex.Load("") != null;
                case "claude": return tok.Length > 0 || !string.IsNullOrEmpty(ReadClaudeCliOAuthToken()) || HasClaudeCodeLogin();
                case "gemini": return tok.Length > 0 || CodeAssist.HasCredentials("");
                case "copilot": return tok.Length > 0 || !string.IsNullOrEmpty(DiscoverCopilotCliToken());
                default: return tok.Length > 0;
            }
        }

        /// <summary>Where the credential comes from, for Settings (never the credential itself).</summary>
        public static string Source(string id)
        {
            string tok = Token(id) ?? "";
            switch (id)
            {
                case "chatgpt":
                    if (tok.StartsWith("sk-")) return "OpenAI API key " + CredentialStore.Mask(tok);
                    var c = Codex.Load(tok);
                    if (c != null) { DateTime? e; string mail, acc; Codex.ParseJwt(c.AccessToken, out e, out mail, out acc); return "Codex sign-in (%USERPROFILE%\\.codex\\auth.json)" + (mail != null ? " · " + mail : ""); }
                    return tok.Length > 0 ? "ChatGPT web session" : null;
                case "gemini":
                    if (tok.StartsWith("AIza")) return "Gemini API key " + CredentialStore.Mask(tok);
                    var cands = CodeAssist.Candidates(tok);
                    if (cands.Count > 0) return (cands[0].Kind == CodeAssist.Jetski ? "Antigravity sign-in" : "Gemini CLI sign-in") + " · " + cands[0].Email;
                    return null;
                case "claude":
                    if (tok.StartsWith("sk-ant-oat")) return "Claude OAuth token " + CredentialStore.Mask(tok);
                    if (tok.StartsWith("sk-ant-")) return "Anthropic key " + CredentialStore.Mask(tok);
                    if (tok.StartsWith("codeassist_oauth:")) return "Google AI Ultra (Antigravity) sign-in";
                    if (tok.StartsWith("claude_cli_bridge:")) return "Claude Code CLI Bridge";
                    if (tok.StartsWith("claude_web:") || tok.StartsWith("sessionKey=")) return "Claude Web Session";
                    if (!string.IsNullOrEmpty(ReadClaudeCliOAuthToken()) || HasClaudeCodeLogin()) return "Claude Pro/Max (Claude Code CLI OAuth)";
                    return null;
                case "copilot":
                {
                    if (tok.Length > 0) return "GitHub token " + CredentialStore.Mask(tok);
                    string cliTok = DiscoverCopilotCliToken();
                    return !string.IsNullOrEmpty(cliTok) ? "GitHub Copilot / gh CLI token" : null;
                }
                default:
                    return tok.Length > 0 ? "Subscription key " + CredentialStore.Mask(tok) : null;
            }
        }

        /// <summary>Reads Claude Code CLI OAuth access token from %USERPROFILE%\.claude\.credentials.json when signed in.</summary>
        public static string ReadClaudeCliOAuthToken()
        {
            try
            {
                string[] paths =
                {
                    Path.Combine(CodeAssist.Home, ".claude", ".credentials.json"),
                    Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Claude", ".credentials.json")
                };
                foreach (var p in paths)
                {
                    if (!File.Exists(p)) continue;
                    var root = DJ.Obj(File.ReadAllText(p));
                    var oauth = DJ.Child(root, "claudeAiOauth");
                    string at = DJ.Str(oauth, "accessToken");
                    if (!string.IsNullOrWhiteSpace(at)) return at.Trim();
                }
            }
            catch { }
            return null;
        }

        static readonly object _ghCacheGate = new object();
        static string _ghTokenCached;
        static DateTime _ghTokenProbedAt = DateTime.MinValue;
        static int _ghTokenProbing;
        public static event Action CopilotTokenChanged;

        /// <summary>Auto-discovers GitHub Copilot token from env, github-copilot apps/hosts.json, gh hosts.yml, or cached `gh auth token` (offloaded to Task.Run so UI callers never block).</summary>
        public static string DiscoverCopilotCliToken() { return DiscoverCopilotCliToken(false); }

        public static string DiscoverCopilotCliToken(bool allowBlockingGh)
        {
            string env = Environment.GetEnvironmentVariable("COPILOT_TOKEN") ?? Environment.GetEnvironmentVariable("GITHUB_COPILOT_TOKEN");
            if (!string.IsNullOrWhiteSpace(env)) return env.Trim();
            try
            {
                string localApp = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                string roamingApp = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
                string[] jsonFiles =
                {
                    Path.Combine(localApp, "github-copilot", "apps.json"),
                    Path.Combine(localApp, "github-copilot", "hosts.json"),
                    Path.Combine(roamingApp, "github-copilot", "apps.json"),
                    Path.Combine(roamingApp, "github-copilot", "hosts.json"),
                    Path.Combine(CodeAssist.Home, ".config", "github-copilot", "apps.json"),
                    Path.Combine(CodeAssist.Home, ".config", "github-copilot", "hosts.json")
                };
                foreach (var jf in jsonFiles)
                {
                    if (!File.Exists(jf)) continue;
                    var root = DJ.Obj(File.ReadAllText(jf));
                    if (root == null) continue;
                    foreach (var kv in root)
                    {
                        var entry = kv.Value as Dictionary<string, object>;
                        string ot = DJ.Str(entry, "oauth_token");
                        if (!string.IsNullOrWhiteSpace(ot)) return ot.Trim();
                    }
                }
                string[] ghFiles =
                {
                    Path.Combine(roamingApp, "GitHub CLI", "hosts.yml"),
                    Path.Combine(CodeAssist.Home, ".config", "gh", "hosts.yml")
                };
                foreach (var yf in ghFiles)
                {
                    if (!File.Exists(yf)) continue;
                    foreach (var line in File.ReadAllLines(yf))
                    {
                        var m = System.Text.RegularExpressions.Regex.Match(line, @"oauth_token\s*:\s*([^\s#]+)");
                        if (m.Success) return m.Groups[1].Value.Trim().Trim('"', '\'');
                    }
                }
                string cached;
                bool stale;
                lock (_ghCacheGate)
                {
                    cached = _ghTokenCached;
                    stale = (DateTime.UtcNow - _ghTokenProbedAt).TotalSeconds >= 60;
                }
                if (allowBlockingGh && (stale || string.IsNullOrEmpty(cached)))
                {
                    var pr = StudioProcess.Run("gh", "auth token --hostname github.com", null, 3000, null);
                    string tok = pr.ExitCode == 0 && !string.IsNullOrWhiteSpace(pr.StdOut) ? pr.StdOut.Trim() : null;
                    lock (_ghCacheGate) { _ghTokenCached = tok; _ghTokenProbedAt = DateTime.UtcNow; }
                    return tok;
                }
                if (stale && Interlocked.Exchange(ref _ghTokenProbing, 1) == 0)
                {
                    Task.Run(() =>
                    {
                        try
                        {
                            var pr = StudioProcess.Run("gh", "auth token --hostname github.com", null, 3000, null);
                            string tok = pr.ExitCode == 0 && !string.IsNullOrWhiteSpace(pr.StdOut) ? pr.StdOut.Trim() : null;
                            bool changed;
                            lock (_ghCacheGate) { changed = tok != _ghTokenCached; _ghTokenCached = tok; _ghTokenProbedAt = DateTime.UtcNow; }
                            if (changed) DotminiNet.Raise(CopilotTokenChanged);
                        }
                        catch { }
                        finally { Interlocked.Exchange(ref _ghTokenProbing, 0); }
                    });
                }
                return cached;
            }
            catch { }
            return null;
        }

        /// <summary>A Claude Pro / Max login of the Claude Code CLI (%USERPROFILE%\.claude.json oauthAccount, not a prepaid / API org).</summary>
        public static bool HasClaudeCodeLogin()
        {
            try
            {
                string p = Path.Combine(CodeAssist.Home, ".claude.json");
                if (!File.Exists(p)) return false;
                var acc = DJ.Child(DJ.Obj(File.ReadAllText(p)), "oauthAccount");
                if (acc == null) return false;
                string billing = (DJ.Str(acc, "billingType") ?? "").ToLowerInvariant();
                return billing != "prepaid" && billing != "api" && billing != "invoice";
            }
            catch { return false; }
        }

        // ── models ──────────────────────────────────────────────────────────────

        public static List<LiveModel> BuiltInModels(string id)
        {
            return Info(id).BuiltIn.Select(s => { var p = s.Split('|'); return new LiveModel(p[0], p[1], p[2]) { Provider = Info(id).AiProvider, Description = Info(id).Short + " built-in model" }; }).ToList();
        }

        public static string ModelFor(string id)
        {
            string m = Defaults.Str("ai_model_sub:" + id, null);
            if (!string.IsNullOrWhiteSpace(m)) return m;
            var list = ModelCatalog.Models("sub:" + id);
            return list.Count > 0 ? list[0].Id : "";
        }

        /// <summary>The account's live list, in the order requests are routed.</summary>
        public static async Task<ModelListOutcome> FetchModels(string id)
        {
            string tok = Token(id) ?? "";
            switch (id)
            {
                case "chatgpt":
                    if (tok.StartsWith("sk-") && !tok.StartsWith("sk-ant-"))
                        return await Tag(ModelCatalog.FetchOpenAICompatible("openai", "https://api.openai.com/v1", new Dictionary<string, string> { { "Authorization", "Bearer " + tok }, { "Accept", "application/json" } }, false), "OpenAI /v1/models");
                    return await Codex.FetchModels(tok);
                case "claude":
                    if (tok.StartsWith("sk-ant-oat") || tok.StartsWith("sk-ant-api"))
                        return await Tag(ModelCatalog.FetchAnthropic("https://api.anthropic.com/v1", ModelCatalog.AnthropicHeaders(tok, false), false), "Anthropic /v1/models");
                    if (tok.StartsWith("codeassist_oauth:")) return await CodeAssistModels(id, tok, new[] { "anthropic" }, s => s.Contains("claude"));
                    {
                        string cliOauth = ReadClaudeCliOAuthToken();
                        if (!string.IsNullOrEmpty(cliOauth))
                            return await Tag(ModelCatalog.FetchAnthropic("https://api.anthropic.com/v1", ModelCatalog.AnthropicHeaders(cliOauth, false), false), "Anthropic /v1/models (Claude CLI)");
                    }
                    return ModelListOutcome.Failed(HasClaudeCodeLogin()
                        ? "Claude Code CLI sign-in exposes no model list (paste a `claude setup-token` OAuth token for a live list)"
                        : "no credentials");
                case "gemini":
                    if (tok.StartsWith("codeassist_oauth:") || CodeAssist.HasCredentials(tok)) return await CodeAssistModels(id, tok, new[] { "google" }, s => s.Contains("gemini") || s.Contains("gemma"));
                    if (tok.StartsWith("AIzaSy")) return await Tag(ModelCatalog.FetchGemini(tok), "Gemini models.list");
                    return ModelListOutcome.NoCredentials();
                case "copilot":
                    return await CopilotModels(tok);
                default:
                    if (tok.Length == 0) return ModelListOutcome.NoCredentials();
                    return await Tag(ModelCatalog.FetchOpenAICompatible(Info(id).AiProvider, BaseUrl(id), new Dictionary<string, string> { { "Authorization", "Bearer " + tok }, { "Accept", "application/json" } }, false), AIConfig.Info(Info(id).AiProvider).Name + " API");
            }
        }

        static async Task<ModelListOutcome> Tag(Task<ModelListOutcome> t, string source)
        {
            var o = await t;
            if (o.Kind == "live" && o.Source == null) o.Source = source;
            return o;
        }

        /// <summary>
        /// The Google account's list filtered to this subscription's family, each model once (retired aliases share a display
        /// name; the id matching the name wins — aliases stay servable for old selections), badged LIVE or "N% LEFT".
        /// </summary>
        static async Task<ModelListOutcome> CodeAssistModels(string id, string tok, string[] providers, Func<string, bool> matching)
        {
            List<CodeAssist.AvailableModel> all;
            try { all = await CodeAssist.FetchAvailableModels(tok); }
            catch (Exception ex) { return ModelListOutcome.Failed("Google account model list: " + ModelCatalog.Redact(ex.GetBaseException().Message)); }
            var infos = CodeAssistInfos(id, all, providers, matching);
            if (infos.Count == 0) return ModelListOutcome.Failed("the Google account lists no " + Info(id).Short + " models");
            return ModelListOutcome.Live(infos, CodeAssist.LiveSource);
        }

        public static List<LiveModel> CodeAssistInfos(string id, List<CodeAssist.AvailableModel> all, string[] providers, Func<string, bool> matching)
        {
            var mine = all.Where(m => string.IsNullOrEmpty(m.Provider) ? matching(m.Id.ToLowerInvariant()) : providers.Contains(m.Provider)).ToList();
            var byName = new Dictionary<string, CodeAssist.AvailableModel>();
            var order = new List<string>();
            foreach (var m in mine)
            {
                string key = m.DisplayName.ToLowerInvariant();
                CodeAssist.AvailableModel existing;
                if (byName.TryGetValue(key, out existing))
                {
                    string wanted = key.Replace(" ", "-");
                    if (m.Id.ToLowerInvariant() == wanted && existing.Id.ToLowerInvariant() != wanted) byName[key] = m;
                }
                else { byName[key] = m; order.Add(key); }
            }
            return order.Select(k => byName[k]).Select(m =>
            {
                string details = Info(id).Short + " · " + m.Id;
                if (m.MaxTokens.HasValue) details += " · " + (m.MaxTokens.Value >= 1000000 ? (m.MaxTokens.Value / 1000000) + "M" : (m.MaxTokens.Value / 1000) + "K") + " context";
                return new LiveModel(m.Id, m.DisplayName, QuotaBadge(m.RemainingFraction)) { Description = details, Provider = Info(id).AiProvider, RemainingFraction = m.RemainingFraction };
            }).ToList();
        }

        /// <summary>"LIVE", or "N% LEFT" once some of the model's quota is used.</summary>
        public static string QuotaBadge(double? remaining)
        {
            if (remaining.HasValue && remaining.Value < 0.999) return (int)Math.Round(remaining.Value * 100, MidpointRounding.AwayFromZero) + "% LEFT";
            return "LIVE";
        }

        /// <summary>Selection check used after a fresh live list: thinking-level variants of a served model count as served.</summary>
        public static bool IsServed(string model, IEnumerable<string> ids)
        {
            var avail = new HashSet<string>(ids.Select(i => i.ToLowerInvariant()));
            string l = (model ?? "").ToLowerInvariant();
            if (avail.Contains(l)) return true;
            foreach (var suf in new[] { "-high", "-medium", "-low", "-extra", "-thinking", "@default", "[1m]" })
                if (l.EndsWith(suf)) return avail.Contains(l.Substring(0, l.Length - suf.Length));
            return false;
        }

        /// <summary>revalidateSelection: when a list fetched this session no longer serves the chosen model, move to its first model.</summary>
        public static void RevalidateSelection(string id)
        {
            var st = ModelCatalog.Status("sub:" + id);
            if (!st.FetchedThisSession || !st.IsLive) return;
            var ids = ModelCatalog.Ids("sub:" + id);
            if (ids.Count == 0) return;
            string cur = Defaults.Str("ai_model_sub:" + id, "");
            if (cur.Length > 0 && IsServed(cur, ids)) return;
            Defaults.Set("ai_model_sub:" + id, ids[0]);
        }

        // ── request route ───────────────────────────────────────────────────────

        static AIException NoSubscription(string id, string extra)
        {
            return new AIException(401, "No active Web Subscription found for " + Info(id).Name + "." + (extra != null ? " " + extra : "") +
                " Connect it in Settings → AI & Agent → Web Subscription, or switch to Direct API Key (BYOK). BYOK keys are strictly isolated and never billed in Subscription mode.", "ai");
        }

        /// <summary>Subscription mode → one request target, strictly from the subscription's own credential.</summary>
        public static Task<AIEndpoint> Resolve(bool forceRefresh) { return ResolveFor(Active, forceRefresh); }

        public static async Task<AIEndpoint> ResolveFor(string id, bool forceRefresh)
        {
            string tok = Token(id) ?? "";
            string model = ModelFor(id);
            var ep = new AIEndpoint { Provider = "sub:" + id, Model = model, IsSubscription = true, SubProvider = id };
            switch (id)
            {
                case "chatgpt":
                    if (tok.StartsWith("sk-") && !tok.StartsWith("sk-ant-")) { ep.Format = "openai"; ep.BaseUrl = "https://api.openai.com/v1"; ep.Key = tok; return ep; }
                    if (Codex.Load(tok) == null) throw NoSubscription(id, "Sign in with the Codex CLI (`codex login`) on this PC or paste a ChatGPT credential.");
                    return Gateway(ep, id);
                case "claude":
                    if (tok.StartsWith("sk-ant-oat")) { ep.Format = "anthropic"; ep.BaseUrl = "https://api.anthropic.com/v1"; ep.Key = tok; ep.OAuthBearer = true; return ep; }
                    if (tok.StartsWith("sk-ant-")) { ep.Format = "anthropic"; ep.BaseUrl = "https://api.anthropic.com/v1"; ep.Key = tok; return ep; }
                    if (tok.StartsWith("codeassist_oauth:")) return Gateway(ep, id);
                    {
                        string cliOauth = ReadClaudeCliOAuthToken();
                        if (!string.IsNullOrEmpty(cliOauth))
                        {
                            ep.Format = "anthropic"; ep.BaseUrl = "https://api.anthropic.com/v1"; ep.Key = cliOauth; ep.OAuthBearer = true; return ep;
                        }
                    }
                    throw NoSubscription(id, HasClaudeCodeLogin()
                        ? "Claude Code CLI sign-in detected — run `claude setup-token` or select Claude Code via ACP."
                        : "Run `claude setup-token` and paste the OAuth token it prints.");
                case "gemini":
                    // Explicit pasted AIzaSy key takes priority and is never hijacked by agy OAuth
                    if (tok.StartsWith("AIzaSy")) { ep.Format = "openai"; ep.BaseUrl = "https://generativelanguage.googleapis.com/v1beta/openai"; ep.Key = tok; return ep; }
                    if (CodeAssist.HasCredentials(tok)) return Gateway(ep, id);
                    throw NoSubscription(id, "Sign in to Antigravity (`agy`) or the Gemini CLI (`gemini`) on this PC, or paste a Gemini API key.");
                case "copilot":
                {
                    string gh = tok.Length > 0 ? tok : (DiscoverCopilotCliToken(true) ?? "");
                    if (gh.Length == 0) throw NoSubscription(id, "Sign in with `gh auth login`, GitHub Copilot CLI, or paste a GitHub token.");
                    ep.Format = "openai"; ep.BaseUrl = "https://api.githubcopilot.com";
                    ep.Key = await Copilot.SessionToken(gh, forceRefresh);
                    ep.ExtraHeaders = Copilot.ChatHeaders();
                    return ep;
                }
                default:
                    if (tok.Length == 0) throw NoSubscription(id, null);
                    ep.Format = "openai"; ep.BaseUrl = BaseUrl(id); ep.Key = tok;
                    return ep;
            }
        }

        static AIEndpoint Gateway(AIEndpoint ep, string id)
        {
            if (!SubscriptionGateway.EnsureStarted()) throw new AIException(0, "The local subscription gateway could not start: " + SubscriptionGateway.Error, "ai");
            ep.Format = "openai";
            ep.BaseUrl = SubscriptionGateway.BaseUrlFor(id);
            ep.Key = SubscriptionGateway.Token;
            return ep;
        }

        static async Task<ModelListOutcome> CopilotModels(string tok)
        {
            string gh = tok.Length > 0 ? tok : (DiscoverCopilotCliToken(true) ?? Environment.GetEnvironmentVariable("COPILOT_TOKEN") ?? "");
            if (gh.Length == 0) return ModelListOutcome.NoCredentials();
            string session;
            try { session = await Copilot.SessionToken(gh, false); }
            catch (Exception ex) { return ModelListOutcome.Failed("Copilot session: " + ModelCatalog.Redact(ex.GetBaseException().Message)); }
            var h = Copilot.ListHeaders(); h["Authorization"] = "Bearer " + session;
            var res = await ModelCatalog.FetchRows("https://api.githubcopilot.com/models", h, 12, "none");
            if (res.Rows == null) return res.MissingEndpoint ? ModelListOutcome.NoListEndpoint() : ModelListOutcome.Failed(res.Error);
            var models = new List<LiveModel>();
            var seen = new HashSet<string>();
            foreach (var item in res.Rows)
            {
                string mid = DJ.Str(item, "id");
                if (string.IsNullOrEmpty(mid) || !seen.Add(mid)) continue;
                bool? v = ModelCatalog.ChatCapabilityVerdict(item);
                if (v.HasValue && !v.Value) continue;
                models.Add(new LiveModel(mid, DJ.Str(item, "name") ?? AIConfig.FormatModelName(mid), ModelCatalog.LiveBadge("copilot", mid, false)) { Provider = "copilot", Description = "GitHub Copilot live subscription model" });
            }
            if (models.Count == 0) return ModelListOutcome.Failed("Copilot returned no chat models");
            // Copilot's own server-side router, not a built-in id
            if (!seen.Contains("auto")) models.Insert(0, new LiveModel("auto", "Copilot Auto", "AUTO") { Provider = "copilot", Description = "GitHub Copilot dynamic routing" });
            return ModelListOutcome.Live(models, "GitHub Copilot /models");
        }

        // ── health probe (SubscriptionHealthProbe.swift) ────────────────────────

        public class ProbeResult { public string Provider, Status, Model, Message; public int? HttpCode; public int LatencyMs; public DateTime CheckedAt; }

        /// <summary>"Reply with exactly: OK" through the same route the chat uses; failures are classified, messages redacted.</summary>
        public static async Task<ProbeResult> Probe(string id)
        {
            var r = new ProbeResult { Provider = id, CheckedAt = DateTime.UtcNow, Model = ModelFor(id) };
            if (!IsConnected(id)) { r.Status = "not_connected"; r.Message = "No Web Subscription credential or CLI sign-in found."; return r; }
            var sw = Stopwatch.StartNew();
            try
            {
                var ep = await ResolveFor(id, false);
                var body = ep.Format == "anthropic"
                    ? new Dictionary<string, object> { { "model", ep.Model }, { "max_tokens", 16 }, { "system", "You are a connectivity probe. Reply with the single word OK." }, { "messages", new List<object> { new Dictionary<string, object> { { "role", "user" }, { "content", "Reply with exactly: OK" } } } } }
                    : new Dictionary<string, object> { { "model", ep.Model }, { "stream", false }, { "messages", new List<object> { new Dictionary<string, object> { { "role", "system" }, { "content", "You are a connectivity probe. Reply with the single word OK." } }, new Dictionary<string, object> { { "role", "user" }, { "content", "Reply with exactly: OK" } } } } };
                using (var cts = new CancellationTokenSource(TimeSpan.FromSeconds(60)))
                using (var req = new HttpRequestMessage(HttpMethod.Post, ep.BaseUrl.TrimEnd('/') + (ep.Format == "anthropic" ? "/messages" : "/chat/completions")) { Content = DJ.Body(body) })
                {
                    ep.Authorize(req, "Probe");
                    using (var resp = await CodeAssist.Http.SendAsync(req, cts.Token))
                    {
                        string text = await resp.Content.ReadAsStringAsync();
                        r.HttpCode = (int)resp.StatusCode;
                        r.LatencyMs = (int)sw.ElapsedMilliseconds;
                        if (!resp.IsSuccessStatusCode) { r.Message = ModelCatalog.Redact(DJ.ErrorText(text)); r.Status = Classify(r.HttpCode.Value, r.Message); return r; }
                        var o = DJ.Obj(text);
                        string reply = DJ.Str(DJ.Child((DJ.Arr(o, "choices") ?? new System.Collections.ArrayList()).OfType<Dictionary<string, object>>().FirstOrDefault(), "message"), "content")
                            ?? string.Join("", (DJ.Arr(o, "content") ?? new System.Collections.ArrayList()).OfType<Dictionary<string, object>>().Select(b => DJ.Str(b, "text") ?? ""));
                        reply = (reply ?? "").Trim();
                        string lower = reply.ToLowerInvariant();
                        if (lower.Contains("credit balance is too low") || lower.Contains("insufficient balance")) { r.Status = "no_credit"; r.HttpCode = 402; }
                        else r.Status = reply.Length == 0 ? "empty_reply" : "ok";
                        r.Message = ModelCatalog.Redact(reply.Length > 80 ? reply.Substring(0, 80) : reply);
                        return r;
                    }
                }
            }
            catch (Exception ex)
            {
                var b = ex.GetBaseException();
                r.LatencyMs = (int)sw.ElapsedMilliseconds;
                r.Message = ModelCatalog.Redact(b is TaskCanceledException ? "Probe timed out after 60s" : b.Message);
                var ae = b as AIException;
                r.HttpCode = ae != null && ae.Status >= 100 && ae.Status <= 599 ? (int?)ae.Status : null;
                r.Status = b is TaskCanceledException || b is HttpRequestException || b is WebException ? "provider_down" : Classify(r.HttpCode ?? 0, r.Message);
                return r;
            }
        }

        public static string Classify(int code, string message)
        {
            string m = (message ?? "").ToLowerInvariant();
            if (code == 402 || m.Contains("credit balance") || m.Contains("insufficient balance") || m.Contains("insufficient_quota") || m.Contains("no resource package") || m.Contains("\"1113\"") || m.Contains("\"1309\"") || m.Contains("package has expired") || m.Contains("套餐已到期") || m.Contains("余额")) return "no_credit";
            if (code == 401 || code == 403 || m.Contains("unauthorized") || m.Contains("invalid api key") || m.Contains("authentication") || m.Contains("no active web subscription") || m.Contains("not connected")) return "auth_expired";
            if (code == 429 || m.Contains("rate limit") || m.Contains("quota")) return "quota";
            if (code == 404 || code == 400 || code == 422 || (m.Contains("model") && m.Contains("not"))) return "model_or_endpoint";
            if (code >= 500 || m.Contains("could not connect") || m.Contains("timed out") || m.Contains("offline")) return "provider_down";
            return "error";
        }

        public static string ProbeHint(string status)
        {
            switch (status)
            {
                case "ok": return "Ready";
                case "not_connected": return "Not connected — connect it first";
                case "auth_expired": return "Session expired or invalid — reconnect";
                case "no_credit": return "No credit, or the plan expired — renew with the provider";
                case "quota": return "Quota / rate limit — wait a moment";
                case "model_or_endpoint": return "Model or endpoint not valid";
                case "provider_down": return "Provider unreachable";
                case "empty_reply": return "Connected, but the reply was empty";
                default: return "Error";
            }
        }
    }

    /// <summary>GitHub Copilot: a GitHub token exchanged for a short-lived Copilot session token (cached until 2 minutes before expiry).</summary>
    public static class Copilot
    {
        static readonly object Gate = new object();
        static string _source, _session;
        static DateTime _expires;

        public static Dictionary<string, string> ListHeaders()
        {
            return new Dictionary<string, string> { { "Editor-Version", "vscode/1.96.2" }, { "Editor-Plugin-Version", "copilot-chat/0.24.0" }, { "User-Agent", "GitHubCopilot/1.250.0" }, { "Accept", "application/json" } };
        }

        public static Dictionary<string, string> ChatHeaders()
        {
            return new Dictionary<string, string> { { "Editor-Version", "vscode/1.95.0" }, { "Editor-Plugin-Version", "copilot-chat/0.22.4" }, { "Copilot-Integration-Id", "vscode-chat" }, { "Openai-Organization", "github-copilot" } };
        }

        public static async Task<string> SessionToken(string githubToken, bool force)
        {
            string clean = (githubToken ?? "").Trim();
            if (clean.Length == 0) throw new AIException(401, "GitHub token is empty. Connect your GitHub Copilot subscription in Settings.", "ai");
            lock (Gate) if (!force && _source == clean && _session != null && _expires > DateTime.UtcNow.AddSeconds(120)) return _session;
            // already a Copilot session token
            if (clean.Contains(";") || clean.Contains("tid=") || clean.Contains("exp=")) return clean.Replace("Bearer ", "");
            using (var cts = new CancellationTokenSource(TimeSpan.FromSeconds(10)))
            using (var req = new HttpRequestMessage(HttpMethod.Get, "https://api.github.com/copilot_internal/v2/token"))
            {
                req.Headers.TryAddWithoutValidation("Authorization", (clean.StartsWith("gh") ? "token " : "Bearer ") + clean);
                foreach (var kv in ListHeaders()) req.Headers.TryAddWithoutValidation(kv.Key, kv.Value);
                using (var resp = await CodeAssist.Http.SendAsync(req, cts.Token))
                {
                    int code = (int)resp.StatusCode;
                    if (code != 200) throw new AIException(code, "GitHub Copilot token exchange failed (HTTP " + code + "). Check that the GitHub account has an active Copilot subscription (Copilot Pro / Business / Enterprise).", "ai");
                    var o = DJ.Obj(await resp.Content.ReadAsStringAsync());
                    string tok = DJ.Str(o, "token");
                    if (string.IsNullOrEmpty(tok)) throw new AIException(502, "Could not parse the Copilot session token from GitHub.", "ai");
                    var exp = DJ.Num(o, "expires_at");
                    lock (Gate) { _source = clean; _session = tok; _expires = exp.HasValue ? new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(exp.Value) : DateTime.UtcNow.AddMinutes(30); }
                    return tok;
                }
            }
        }
    }
}
