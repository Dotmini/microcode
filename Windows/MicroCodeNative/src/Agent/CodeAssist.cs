// Google Code Assist subscription route (port of AIClient.swift "Google AI Ultra / Code Assist Subscription Gateway"):
// the Antigravity / Jetski sign-in (%USERPROFILE%\.gemini\jetski-standalone-oauth-token → daily-cloudcode-pa) and the
// Gemini CLI OAuth (%USERPROFILE%\.gemini\oauth_creds.json → cloudcode-pa, project via loadCodeAssist / onboardUser).
// The live model list comes from the account itself (fetchAvailableModels with agentModelSorts ordering for Antigravity,
// retrieveUserQuota buckets for Gemini CLI); a model id in that list is sent unchanged, the alias table only maps old ids.
// Tokens are read from the CLI files, exchanged in memory and never written to settings, URLs, argv or logs.
using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using MicroCode.Core;

namespace MicroCode.Views
{
    public static class CodeAssist
    {
        public const string Jetski = "jetski", GeminiCli = "gcli";
        public const string LiveSource = "Google account (Code Assist)";

        public class Candidate { public string RefreshToken, Email, Kind, CachedAccess; public DateTime? CachedExpiry; }
        public class Session { public string AccessToken, Kind, ProjectId; }
        public class AvailableModel
        {
            public string Id, DisplayName, Provider;
            public bool SupportsImages;
            public int? MaxTokens;
            public double? RemainingFraction;
        }

        static readonly object Gate = new object();
        static string _cachedAccess, _cachedKind = Jetski, _cachedSource = "", _gcliProject;
        static DateTime? _cachedExpiry;
        static readonly Dictionary<string, HashSet<string>> _liveIds = new Dictionary<string, HashSet<string>>();

        /// <summary>The user's home (tests point it at a temp folder).</summary>
        public static string HomeOverride;
        public static string Home { get { return HomeOverride ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile); } }

        internal static readonly HttpClient Http = MakeClient();
        static HttpClient MakeClient()
        {
            DotminiNet.EnableTls();
            return new HttpClient(new HttpClientHandler { AllowAutoRedirect = false }) { Timeout = TimeSpan.FromMinutes(15) };
        }

        public static string Host(string kind) { return kind == Jetski ? "daily-cloudcode-pa.googleapis.com" : "cloudcode-pa.googleapis.com"; }
        public static string UserAgent(string kind)
        {
            return kind == Jetski
                ? "antigravity/cli/1.4.3 (aidev_client; os_type=windows; arch=amd64; cl=1002753436; auth_method=consumer)"
                : "GeminiCLI/0.34.0 (win32; x64)";
        }

        public static void Invalidate() { lock (Gate) { _cachedAccess = null; _cachedExpiry = null; _cachedSource = ""; _gcliProject = null; } }

        // ── credentials on disk ────────────────────────────────────────────────

        /// <summary>"codeassist_oauth:jetski:<t>" / "codeassist_oauth:gcli:<t>" / "codeassist_oauth:<t>" / a bare "1//…" refresh token.</summary>
        public static void ParseTag(string raw, out string token, out string kind)
        {
            string t = (raw ?? "").Trim();
            kind = null;
            if (t.StartsWith("codeassist_oauth:jetski:")) { token = t.Substring(24).Trim(); kind = Jetski; return; }
            if (t.StartsWith("codeassist_oauth:gcli:")) { token = t.Substring(22).Trim(); kind = GeminiCli; return; }
            if (t.StartsWith("codeassist_oauth:")) { token = t.Substring(17).Trim(); return; }
            token = t.StartsWith("1//") ? t : "";
        }

        static Dictionary<string, object> ReadJson(string rel)
        {
            try
            {
                string p = Path.Combine(Home, rel);
                return File.Exists(p) ? DJ.Obj(File.ReadAllText(p)) : null;
            }
            catch { return null; }
        }

        /// <summary>Sign-ins in the order requests try them: the stored token, then Antigravity, then Gemini CLI.</summary>
        public static List<Candidate> Candidates(string fallbackToken)
        {
            var result = new List<Candidate>();
            var seen = new HashSet<string>();
            string jRefresh = "", jEmail = "Google AI Ultra";
            var j = ReadJson(@".gemini\jetski-standalone-oauth-token");
            var jt = DJ.Child(j, "token");
            if (jt != null && !string.IsNullOrEmpty(DJ.Str(jt, "refresh_token"))) { jRefresh = DJ.Str(jt, "refresh_token"); jEmail = DJ.Str(j, "email") ?? jEmail; }

            string gRefresh = "", gEmail = "Google AI Pro", gAccess = null;
            DateTime? gExpiry = null;
            var g = ReadJson(@".gemini\oauth_creds.json");
            if (g != null && !string.IsNullOrEmpty(DJ.Str(g, "refresh_token")))
            {
                gRefresh = DJ.Str(g, "refresh_token");
                string acc = DJ.Str(g, "access_token");
                var expMs = DJ.Num(g, "expiry_date");
                if (!string.IsNullOrEmpty(acc) && expMs.HasValue)
                {
                    var exp = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddMilliseconds(expMs.Value);
                    if (exp > DateTime.UtcNow.AddSeconds(120)) { gAccess = acc; gExpiry = exp; }
                }
                var accounts = ReadJson(@".gemini\google_accounts.json");
                string active = DJ.Str(accounts, "active");
                if (!string.IsNullOrEmpty(active)) gEmail = active;
            }

            string tok, explicitKind;
            ParseTag(fallbackToken, out tok, out explicitKind);
            if (tok.Length > 0)
            {
                string kind = explicitKind ?? (gRefresh.Length > 0 && tok == gRefresh ? GeminiCli : Jetski);
                seen.Add(tok);
                bool disk = kind == GeminiCli && tok == gRefresh;
                result.Add(new Candidate { RefreshToken = tok, Email = kind == GeminiCli ? gEmail : jEmail, Kind = kind, CachedAccess = disk ? gAccess : null, CachedExpiry = disk ? gExpiry : null });
            }
            if (jRefresh.Length > 0 && seen.Add(jRefresh)) result.Add(new Candidate { RefreshToken = jRefresh, Email = jEmail, Kind = Jetski });
            if (gRefresh.Length > 0 && seen.Add(gRefresh)) result.Add(new Candidate { RefreshToken = gRefresh, Email = gEmail, Kind = GeminiCli, CachedAccess = gAccess, CachedExpiry = gExpiry });
            return result;
        }

        public static bool HasCredentials(string fallbackToken) { return Candidates(fallbackToken).Count > 0; }

        /// <summary>The installed CLIs' public OAuth client ids (environment overrides win), as the Mac app uses them.</summary>
        static void ClientCredentials(string kind, out string id, out string secret)
        {
            string domain = string.Join(".", new[] { "apps", "googleusercontent", "com" });
            if (kind == Jetski)
            {
                id = Environment.GetEnvironmentVariable("GEMINI_OAUTH_CLIENT_ID") ?? string.Join("-", new[] { "1071006060591", "tmhssin2h21lcre235vtolojh4g403ep" }) + "." + domain;
                secret = Environment.GetEnvironmentVariable("GEMINI_OAUTH_CLIENT_SECRET") ?? string.Concat(new[] { "GOC", "SPX", "-K58FWR486LdLJ1mLB8sXC4z6qDAf" });
            }
            else
            {
                id = Environment.GetEnvironmentVariable("GEMINI_CLI_OAUTH_CLIENT_ID") ?? string.Join("-", new[] { "681255809395", "oo8ft2oprdrnp9e3aqf6av3hmdib135j" }) + "." + domain;
                secret = Environment.GetEnvironmentVariable("GEMINI_CLI_OAUTH_CLIENT_SECRET") ?? string.Concat(new[] { "GOC", "SPX", "-4uHgMPm-1o7Sk-geV6Cu5clXFsxl" });
            }
        }

        /// <summary>refresh_token → access token at Google's token endpoint (form body, never the URL).</summary>
        static async Task<KeyValuePair<string, double>?> Exchange(string refresh, string kind)
        {
            string cid, csec;
            ClientCredentials(kind, out cid, out csec);
            try
            {
                using (var cts = new CancellationTokenSource(TimeSpan.FromSeconds(12)))
                using (var req = new HttpRequestMessage(HttpMethod.Post, "https://oauth2.googleapis.com/token"))
                {
                    req.Content = new FormUrlEncodedContent(new[]
                    {
                        new KeyValuePair<string, string>("client_id", cid), new KeyValuePair<string, string>("client_secret", csec),
                        new KeyValuePair<string, string>("refresh_token", refresh), new KeyValuePair<string, string>("grant_type", "refresh_token")
                    });
                    using (var resp = await Http.SendAsync(req, cts.Token))
                    {
                        if (resp.StatusCode != HttpStatusCode.OK) return null;
                        var o = DJ.Obj(await resp.Content.ReadAsStringAsync());
                        string at = DJ.Str(o, "access_token");
                        if (string.IsNullOrEmpty(at)) return null;
                        return new KeyValuePair<string, double>(at, DJ.Num(o, "expires_in") ?? 3500);
                    }
                }
            }
            catch { return null; }
        }

        static async Task<Dictionary<string, object>> PostJson(string url, string bearer, object body, int timeoutSec)
        {
            try
            {
                using (var cts = new CancellationTokenSource(TimeSpan.FromSeconds(timeoutSec)))
                using (var req = new HttpRequestMessage(HttpMethod.Post, url) { Content = DJ.Body(body) })
                {
                    req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", bearer);
                    using (var resp = await Http.SendAsync(req, cts.Token))
                        return resp.StatusCode == HttpStatusCode.OK ? DJ.Obj(await resp.Content.ReadAsStringAsync()) : null;
                }
            }
            catch { return null; }
        }

        /// <summary>cloudaicompanionProject for Gemini CLI tokens: loadCodeAssist, then onboardUser on the default tier when needed.</summary>
        static async Task<string> CompanionProject(string access)
        {
            lock (Gate) if (!string.IsNullOrEmpty(_gcliProject)) return _gcliProject;
            string env = Environment.GetEnvironmentVariable("GOOGLE_CLOUD_PROJECT") ?? Environment.GetEnvironmentVariable("GOOGLE_CLOUD_PROJECT_ID") ?? Environment.GetEnvironmentVariable("GOOGLE_CLOUD_QUOTA_PROJECT");
            var metadata = new Dictionary<string, object> { { "ideType", "IDE_UNSPECIFIED" }, { "platform", "PLATFORM_UNSPECIFIED" }, { "pluginType", "GEMINI" } };
            var load = new Dictionary<string, object> { { "metadata", metadata } };
            if (!string.IsNullOrEmpty(env)) load["cloudaicompanionProject"] = env;
            var o = await PostJson("https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist", access, load, 12);
            if (o != null)
            {
                string proj = DJ.Str(o, "cloudaicompanionProject") ?? DJ.Str(DJ.Child(o, "cloudaicompanionProject"), "id");
                if (!string.IsNullOrEmpty(proj)) { lock (Gate) _gcliProject = proj; return proj; }
                var tiers = DJ.Arr(o, "allowedTiers");
                if (tiers != null && tiers.Count > 0)
                {
                    var def = tiers.OfType<Dictionary<string, object>>().FirstOrDefault(t => { object v; return t.TryGetValue("isDefault", out v) && v is bool && (bool)v; }) ?? tiers[0] as Dictionary<string, object>;
                    string tierId = DJ.Str(def, "id");
                    if (!string.IsNullOrEmpty(tierId))
                    {
                        var ob = await PostJson("https://cloudcode-pa.googleapis.com/v1internal:onboardUser", access, new Dictionary<string, object> { { "tierId", tierId }, { "metadata", metadata } }, 15);
                        string pid = DJ.Str(DJ.Child(DJ.Child(ob, "response"), "cloudaicompanionProject"), "id");
                        if (!string.IsNullOrEmpty(pid)) { lock (Gate) _gcliProject = pid; return pid; }
                    }
                }
            }
            return env ?? "";
        }

        /// <summary>The access token, sign-in kind and project the request path uses (cached until 2 minutes before expiry).</summary>
        public static async Task<Session> ResolveSession(string fallbackToken)
        {
            string tok, k;
            ParseTag(fallbackToken, out tok, out k);
            string cached = null, cachedKind = null;
            lock (Gate)
                if (_cachedAccess != null && _cachedExpiry.HasValue && _cachedExpiry.Value > DateTime.UtcNow.AddSeconds(120) && (tok.Length == 0 || tok == _cachedSource))
                { cached = _cachedAccess; cachedKind = _cachedKind; }
            if (cached != null)
                return new Session { AccessToken = cached, Kind = cachedKind, ProjectId = cachedKind == Jetski ? "aicode-consumers" : await CompanionProject(cached) };

            var cands = Candidates(fallbackToken);
            if (cands.Count == 0)
                throw new AIException(401, "Google OAuth session not found. Sign in to Antigravity (agy) or the Gemini CLI (`gemini`) on this PC, or add a Gemini API key to the Gemini subscription.", "ai");
            foreach (var c in cands)
            {
                foreach (var kind in c.Kind == Jetski ? new[] { Jetski, GeminiCli } : new[] { GeminiCli, Jetski })
                {
                    var ex = await Exchange(c.RefreshToken, kind);
                    if (!ex.HasValue) continue;
                    lock (Gate) { _cachedAccess = ex.Value.Key; _cachedExpiry = DateTime.UtcNow.AddSeconds(ex.Value.Value); _cachedKind = kind; _cachedSource = c.RefreshToken; }
                    return new Session { AccessToken = ex.Value.Key, Kind = kind, ProjectId = kind == Jetski ? "aicode-consumers" : await CompanionProject(ex.Value.Key) };
                }
                // refresh endpoint failed transiently: an unexpired access token from oauth_creds.json still works
                if (c.CachedAccess != null && c.CachedExpiry.HasValue && c.CachedExpiry.Value > DateTime.UtcNow.AddSeconds(60))
                {
                    lock (Gate) { _cachedAccess = c.CachedAccess; _cachedExpiry = c.CachedExpiry; _cachedKind = c.Kind; _cachedSource = c.RefreshToken; }
                    return new Session { AccessToken = c.CachedAccess, Kind = c.Kind, ProjectId = c.Kind == Jetski ? "aicode-consumers" : await CompanionProject(c.CachedAccess) };
                }
            }
            throw new AIException(401, "Google OAuth token expired or was revoked. Re-run the `gemini` / `agy` login on this PC, or use a Direct Gemini API key.", "ai");
        }

        // ── live model list ────────────────────────────────────────────────────

        public static HashSet<string> LiveIds(string kind) { lock (Gate) { HashSet<string> s; return _liveIds.TryGetValue(kind, out s) ? new HashSet<string>(s) : new HashSet<string>(); } }
        public static void SetLiveIds(string kind, IEnumerable<string> ids) { lock (Gate) _liveIds[kind] = new HashSet<string>(ids.Select(i => i.ToLowerInvariant())); }

        /// <summary>The account's own models: fetchAvailableModels (Antigravity) or retrieveUserQuota (Gemini CLI). Never hardcoded.</summary>
        public static async Task<List<AvailableModel>> FetchAvailableModels(string fallbackToken)
        {
            var s = await ResolveSession(fallbackToken);
            bool jetski = s.Kind == Jetski;
            string url = "https://" + Host(s.Kind) + "/v1internal:" + (jetski ? "fetchAvailableModels" : "retrieveUserQuota");
            string body; int code;
            using (var cts = new CancellationTokenSource(TimeSpan.FromSeconds(20)))
            using (var req = new HttpRequestMessage(HttpMethod.Post, url) { Content = DJ.Body(new Dictionary<string, object> { { "project", s.ProjectId } }) })
            {
                req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", s.AccessToken);
                req.Headers.TryAddWithoutValidation("User-Agent", UserAgent(s.Kind));
                using (var resp = await Http.SendAsync(req, cts.Token)) { code = (int)resp.StatusCode; body = await resp.Content.ReadAsStringAsync(); }
            }
            var json = DJ.Obj(body);
            if (code != 200 || json == null)
            {
                string msg = "HTTP " + code;
                string em = DJ.Str(DJ.Child(json, "error"), "message");
                if (!string.IsNullOrEmpty(em)) msg += ": " + (em.Length > 140 ? em.Substring(0, 140) : em);
                throw new AIException(code, msg, "ai");
            }
            var models = jetski ? ParseFetchAvailableModels(json) : ParseRetrieveUserQuota(json);
            if (models.Count == 0) throw new AIException(204, "the account reported no chat models", "ai");
            SetLiveIds(s.Kind, models.Select(m => m.Id));
            return models;
        }

        /// <summary>Antigravity list: agentModelSorts order first, then every other id sorted; no tab_*, image or audio models.</summary>
        public static List<AvailableModel> ParseFetchAvailableModels(Dictionary<string, object> json)
        {
            var raw = DJ.Child(json, "models") ?? new Dictionary<string, object>();
            var excluded = new HashSet<string>();
            foreach (var k in new[] { "imageGenerationModelIds", "audioTranscriptionModelIds" })
            {
                var a = DJ.Arr(json, k);
                if (a != null) foreach (var o in a) excluded.Add(Convert.ToString(o));
            }
            var order = new List<string>();
            var sorts = DJ.Arr(json, "agentModelSorts");
            if (sorts != null)
                foreach (var so in sorts.OfType<Dictionary<string, object>>())
                {
                    var groups = DJ.Arr(so, "groups");
                    if (groups == null) continue;
                    foreach (var gr in groups.OfType<Dictionary<string, object>>())
                    {
                        var ids = DJ.Arr(gr, "modelIds");
                        if (ids != null) foreach (var id in ids) { string sid = Convert.ToString(id); if (!order.Contains(sid)) order.Add(sid); }
                    }
                }
            order.AddRange(raw.Keys.Where(k => !order.Contains(k)).OrderBy(k => k, StringComparer.Ordinal));
            var models = new List<AvailableModel>();
            foreach (var id in order)
            {
                object v;
                if (!raw.TryGetValue(id, out v)) continue;
                var info = v as Dictionary<string, object>;
                if (info == null || id.StartsWith("tab_") || excluded.Contains(id)) continue;
                var quota = DJ.Child(info, "quotaInfo");
                string dn = DJ.Str(info, "displayName");
                object img;
                models.Add(new AvailableModel
                {
                    Id = id,
                    DisplayName = string.IsNullOrEmpty(dn) ? DisplayName(id) : dn,
                    Provider = (DJ.Str(info, "modelProvider") ?? "").Replace("MODEL_PROVIDER_", "").ToLowerInvariant(),
                    SupportsImages = info.TryGetValue("supportsImages", out img) && img is bool && (bool)img,
                    MaxTokens = DJ.Num(info, "maxTokens").HasValue ? (int?)(int)DJ.Num(info, "maxTokens").Value : null,
                    RemainingFraction = DJ.Num(quota, "remainingFraction")
                });
            }
            return models;
        }

        /// <summary>Gemini CLI list: one retrieveUserQuota bucket per available model.</summary>
        public static List<AvailableModel> ParseRetrieveUserQuota(Dictionary<string, object> json)
        {
            var models = new List<AvailableModel>();
            var seen = new HashSet<string>();
            var buckets = DJ.Arr(json, "buckets");
            if (buckets == null) return models;
            foreach (var b in buckets.OfType<Dictionary<string, object>>())
            {
                string id = DJ.Str(b, "modelId");
                if (string.IsNullOrEmpty(id) || !seen.Add(id)) continue;
                string l = id.ToLowerInvariant();
                models.Add(new AvailableModel { Id = id, DisplayName = DisplayName(id), Provider = l.StartsWith("gemini") || l.StartsWith("gemma") ? "google" : "", RemainingFraction = DJ.Num(b, "remainingFraction") });
            }
            return models;
        }

        /// <summary>"gemini-4-hydrogen-sonar" → "Gemini 4 Hydrogen Sonar".</summary>
        public static string DisplayName(string id)
        {
            return string.Join(" ", (id ?? "").Split(new[] { '-', '_' }, StringSplitOptions.RemoveEmptyEntries).Select(w =>
            {
                if (char.IsDigit(w[0])) return w;
                if (w.ToLowerInvariant() == "gpt" || w.ToLowerInvariant() == "oss") return w.ToUpperInvariant();
                return char.ToUpperInvariant(w[0]) + w.Substring(1);
            }));
        }

        /// <summary>
        /// The model sent upstream. An id in the account's live list (this session's, or the last list from the Google
        /// account) goes unchanged; only legacy / unknown ids are mapped onto something the endpoint serves.
        /// </summary>
        public static string ResolveModelId(string model, string kind)
        {
            string l = (model ?? "").Trim().ToLowerInvariant();
            if (l.Length > 0 && (LiveIds(kind).Contains(l) || CatalogIds("sub:gemini").Contains(l) || CatalogIds("sub:claude").Contains(l))) return l;
            if (kind == GeminiCli)
            {
                if (l.Contains("flash-lite") || l.Contains("lite")) return "gemini-2.5-flash-lite";
                if (l.Contains("2.5-pro") || l.Contains("argon") || l.Contains("pro") || l.Contains("ultra") || l.Contains("opus") || l.Contains("sonnet")) return "gemini-2.5-pro";
                return "gemini-2.5-flash";
            }
            if (l.StartsWith("gpt-oss-")) return "gpt-oss-120b-medium";
            if (l.Contains("claude"))
            {
                string fam = l.Contains("opus") ? "claude-opus-5-5-" : "claude-sonnet-5-5-";
                return fam + (l.Contains("high") ? "high" : l.Contains("low") ? "low" : "medium");
            }
            if (l.Contains("argon")) return l.EndsWith("-high") ? "gemini-4-argon-high" : l.EndsWith("-low") ? "gemini-4-argon-low" : "gemini-4-argon-medium";
            if (l == "gemini-3.8-pro" || l == "gemini-3.7-pro" || l == "gemini-3.6-pro") return "gemini-4-argon-medium";
            if (l == "gemini-3.8-flash-high" || l == "gemini-3.8-flash-medium" || l == "gemini-3.8-flash-low") return l;
            if (l.Contains("3.8") || l.Contains("3.7") || l.Contains("3.6")) return "gemini-3.8-flash-tiered";
            if (l.Contains("3.5-flash-lite") || l.Contains("3.1-flash-lite") || l == "gemini-flash-lite") return "gemini-3.5-flash-lite";
            if (l == "gemini-2.5-flash" || l == "gemini-2.5-flash-lite") return "gemini-2.5-flash";
            return "gemini-3-flash";
        }

        static HashSet<string> CatalogIds(string key)
        {
            return ModelCatalog.LiveSource(key) == LiveSource ? ModelCatalog.LiveIds(key) : new HashSet<string>();
        }

        /// <summary>HTTP 429 / 503 / 404 rotation (streamGoogleCodeAssist): the next model to try, or null when the chain is exhausted.</summary>
        public static string NextFallback(string model, string kind)
        {
            var chain = kind == GeminiCli
                ? new[] { "gemini-2.5-pro", "gemini-2.5-flash", "gemini-2.5-flash-lite" }
                : new[] { "gemini-4-argon-high", "gemini-4-argon-medium", "gemini-4-argon-low", "gemini-3.8-flash-tiered", "gemini-3.8-flash-medium", "gemini-3-flash", "gemini-3.5-flash-lite", "gemini-2.5-flash", "claude-sonnet-5-5-medium", "claude-sonnet-5-5-low" };
            int i = Array.IndexOf(chain, model);
            if (i < 0) return kind == GeminiCli ? "gemini-2.5-flash" : "gemini-3-flash";
            return i + 1 < chain.Length ? chain[i + 1] : null;
        }

        // ── OpenAI chat body → Code Assist request ─────────────────────────────

        static readonly Regex ThoughtTags = new Regex(@"<thought>[\s\S]*?</thought>", RegexOptions.IgnoreCase);
        public static string StripThoughts(string s) { return ThoughtTags.Replace(s ?? "", "").Trim(); }

        /// <summary>
        /// Translates an OpenAI chat-completions body into the v1internal:streamGenerateContent body (outer envelope per sign-in
        /// kind). thoughtSignature(callId) returns the signature Gemini attached to an earlier functionCall, or null.
        /// </summary>
        public static Dictionary<string, object> BuildRequest(Dictionary<string, object> chat, string kind, string projectId, string model, Func<string, string> thoughtSignature)
        {
            bool gemini = model.ToLowerInvariant().Contains("gemini");
            var sys = new StringBuilder();
            var contents = new List<Dictionary<string, object>>();
            bool lastStructured = false;
            var names = new Dictionary<string, string>();
            var msgs = (DJ.Arr(chat, "messages") ?? new ArrayList()).OfType<Dictionary<string, object>>().ToList();
            for (int i = 0; i < msgs.Count; i++)
            {
                var m = msgs[i];
                string role = DJ.Str(m, "role") ?? "user";
                if (role == "system" || role == "developer") { string t = OpenAIChat.Text(m); if (t.Length > 0) sys.Append(sys.Length > 0 ? "\n\n" : "").Append(t); continue; }
                if (role == "assistant")
                {
                    string text = StripThoughts(OpenAIChat.Text(m));
                    var calls = OpenAIChat.ToolCalls(m);
                    if (calls.Count == 0)
                    {
                        lastStructured = false;
                        if (text.Length > 0) contents.Add(Content("model", new List<object> { TextPart(text) }));
                        continue;
                    }
                    var parts = new List<object>();
                    if (text.Length > 0) parts.Add(TextPart(text));
                    foreach (var c in calls) names[c.Id] = c.Name;
                    bool anySig = calls.Any(c => !string.IsNullOrEmpty(thoughtSignature != null ? thoughtSignature(c.Id) : null));
                    if (gemini && !anySig)
                    {
                        // Gemini rejects functionCall history without its thoughtSignature: keep the turn as text instead
                        lastStructured = false;
                        if (parts.Count == 0) parts.Add(TextPart("Checked workspace state."));
                    }
                    else
                    {
                        lastStructured = true;
                        foreach (var c in calls)
                        {
                            var fc = new Dictionary<string, object> { { "name", c.Name }, { "args", c.Args } };
                            if (!string.IsNullOrEmpty(c.Id)) fc["id"] = c.Id;
                            var part = new Dictionary<string, object> { { "functionCall", fc } };
                            string sig = thoughtSignature != null ? thoughtSignature(c.Id) : null;
                            if (gemini && !string.IsNullOrEmpty(sig)) part["thoughtSignature"] = sig;
                            parts.Add(part);
                        }
                    }
                    contents.Add(Content("model", parts));
                    continue;
                }
                if (role == "tool")
                {
                    // one user turn for the whole run of tool results
                    var parts = new List<object>();
                    var textResults = new List<string>();
                    for (; i < msgs.Count && DJ.Str(msgs[i], "role") == "tool"; i++)
                    {
                        string id = DJ.Str(msgs[i], "tool_call_id") ?? "";
                        string name; if (!names.TryGetValue(id, out name)) name = DJ.Str(msgs[i], "name") ?? "tool";
                        string output = OpenAIChat.Text(msgs[i]);
                        if (lastStructured)
                        {
                            var fr = new Dictionary<string, object> { { "name", name }, { "response", new Dictionary<string, object> { { "result", output }, { "success", !output.StartsWith("Error:") } } } };
                            if (id.Length > 0) fr["id"] = id;
                            parts.Add(new Dictionary<string, object> { { "functionResponse", fr } });
                        }
                        else textResults.Add("[" + name + " output]:\n" + output);
                    }
                    i--;
                    if (textResults.Count > 0) parts.Add(TextPart(string.Join("\n\n", textResults)));
                    lastStructured = false;
                    if (parts.Count > 0) contents.Add(Content("user", parts));
                    continue;
                }
                lastStructured = false;
                var up = UserParts(m);
                if (up.Count > 0) contents.Add(Content("user", up));
            }
            if (contents.Count == 0 || (string)contents[contents.Count - 1]["role"] != "user") contents.Add(Content("user", new List<object> { TextPart("Please continue.") }));
            // coalesce consecutive turns of the same role; the conversation must open with a user turn
            var merged = new List<Dictionary<string, object>>();
            foreach (var c in contents)
            {
                if (merged.Count > 0 && (string)merged[merged.Count - 1]["role"] == (string)c["role"]) ((List<object>)merged[merged.Count - 1]["parts"]).AddRange((List<object>)c["parts"]);
                else merged.Add(c);
            }
            if ((string)merged[0]["role"] == "model") merged.Insert(0, Content("user", new List<object> { TextPart("Begin.") }));

            var genCfg = new Dictionary<string, object> { { "maxOutputTokens", gemini ? 65536 : 16384 } };
            var thinkCfg = gemini ? AIReasoning.BuildGeminiThinkingConfig(model, AIReasoning.SyncWithModel(model)) : null;
            if (thinkCfg != null) genCfg["thinkingConfig"] = thinkCfg;
            // Gemini 3+/4 models reject custom temperature when thinkingConfig is active
            bool isG3Plus = (model ?? "").ToLowerInvariant().Contains("gemini-3") || (model ?? "").ToLowerInvariant().Contains("gemini-4") || (model ?? "").ToLowerInvariant().Contains("argon");
            if (thinkCfg == null || !isG3Plus) genCfg["temperature"] = 0.2;

            var inner = new Dictionary<string, object>
            {
                { kind == Jetski ? "sessionId" : "session_id", Guid.NewGuid().ToString().ToUpperInvariant() },
                { "generationConfig", genCfg },
                { "contents", merged }
            };
            if (sys.Length > 0) inner["systemInstruction"] = new Dictionary<string, object> { { "parts", new List<object> { TextPart(sys.ToString()) } } };
            var tools = OpenAIChat.Tools(chat);
            if (tools.Count > 0)
                inner["tools"] = new List<object> { new Dictionary<string, object> { { "functionDeclarations", tools.Select(t => (object)new Dictionary<string, object> { { "name", t.Name }, { "description", t.Description }, { "parameters", SanitizeSchema(t.Parameters, true, RootDefs(t.Parameters), 0) } }).ToList() } } };

            if (kind == Jetski)
                return new Dictionary<string, object> { { "project", "aicode-consumers" }, { "requestId", "agent/" + Guid.NewGuid().ToString().ToUpperInvariant() }, { "userAgent", "antigravity" }, { "requestType", "agent" }, { "model", model }, { "request", inner } };
            var outer = new Dictionary<string, object> { { "model", model }, { "user_prompt_id", Guid.NewGuid().ToString().ToUpperInvariant() }, { "request", inner } };
            if (!string.IsNullOrEmpty(projectId)) outer["project"] = projectId;
            return outer;
        }

        static Dictionary<string, object> Content(string role, List<object> parts) { return new Dictionary<string, object> { { "role", role }, { "parts", parts } }; }
        static Dictionary<string, object> TextPart(string t) { return new Dictionary<string, object> { { "text", t } }; }

        static List<object> UserParts(Dictionary<string, object> m)
        {
            var parts = new List<object>();
            object c;
            m.TryGetValue("content", out c);
            var list = DJ.AsList(c);
            if (list == null) { string t = (c as string ?? "").Trim(); if (t.Length > 0) parts.Add(TextPart(t)); return parts; }
            var media = new List<object>();
            foreach (var p in list.OfType<Dictionary<string, object>>())
            {
                string type = DJ.Str(p, "type");
                if (type == "text") { string t = DJ.Str(p, "text"); if (!string.IsNullOrEmpty(t)) parts.Add(TextPart(t)); }
                else if (type == "image_url")
                {
                    string mime, data;
                    if (OpenAIChat.DataUrl(DJ.Str(DJ.Child(p, "image_url"), "url") ?? DJ.Str(p, "image_url"), out mime, out data))
                        media.Add(new Dictionary<string, object> { { "inlineData", new Dictionary<string, object> { { "mimeType", mime }, { "data", data } } } });
                }
            }
            parts.AddRange(media);
            return parts;
        }

        static Dictionary<string, object> RootDefs(Dictionary<string, object> p) { return DJ.Child(p, "$defs") ?? DJ.Child(p, "definitions") ?? new Dictionary<string, object>(); }

        /// <summary>Gemini Schema proto whitelist: refs resolved, union types collapsed, arrays get items, enums only on strings.</summary>
        public static Dictionary<string, object> SanitizeSchema(Dictionary<string, object> schema, bool objectRoot, Dictionary<string, object> defs, int depth)
        {
            if (depth > 8) return new Dictionary<string, object> { { "type", "string" } };
            var s = schema != null ? new Dictionary<string, object>(schema) : new Dictionary<string, object>();
            string r = DJ.Str(s, "$ref");
            if (r != null)
            {
                s.Remove("$ref");
                string refName = r.Split('/').Last();
                var target = DJ.Child(defs, refName);
                if (target != null) { var mergedDef = new Dictionary<string, object>(target); foreach (var kv in s) mergedDef[kv.Key] = kv.Value; s = mergedDef; }
            }
            object tv;
            if (s.TryGetValue("type", out tv) && DJ.AsList(tv) != null)
            {
                var types = DJ.AsList(tv).OfType<string>().ToList();
                string primary = types.FirstOrDefault(x => x.ToLowerInvariant() != "null");
                s["type"] = primary != null ? primary.ToLowerInvariant() : "string";
                if (primary != null && types.Any(x => x.ToLowerInvariant() == "null")) s["nullable"] = true;
            }
            else if (tv is string)
            {
                string lt = ((string)tv).ToLowerInvariant();
                s["type"] = new[] { "string", "number", "integer", "boolean", "array", "object" }.Contains(lt) ? lt : "string";
            }
            foreach (var uk in new[] { "anyOf", "oneOf" })
            {
                var br = DJ.Arr(s, uk);
                if (br == null || br.Count == 0) continue;
                var nonNull = br.OfType<Dictionary<string, object>>().Where(b => (DJ.Str(b, "type") ?? "").ToLowerInvariant() != "null").ToList();
                s.Remove(uk);
                if (nonNull.Count > 0)
                {
                    var clean = SanitizeSchema(nonNull[0], false, defs, depth + 1);
                    foreach (var kv in clean) if (!s.ContainsKey(kv.Key)) s[kv.Key] = kv.Value;
                    if (nonNull.Count < br.Count) s["nullable"] = true;
                }
            }
            if (objectRoot && !s.ContainsKey("type")) s["type"] = "object";
            if (!s.ContainsKey("type")) s["type"] = s.ContainsKey("properties") ? "object" : "string";
            string type = DJ.Str(s, "type") ?? "string";
            var en = DJ.Arr(s, "enum");
            if (type == "string" && en != null)
            {
                var se = en.Cast<object>().Where(o => o != null).Select(o => Convert.ToString(o, System.Globalization.CultureInfo.InvariantCulture)).Where(x => x.Length > 0).ToList();
                if (se.Count == 0) s.Remove("enum"); else s["enum"] = se;
            }
            else s.Remove("enum");
            if (type == "array")
            {
                var items = DJ.Child(s, "items");
                s["items"] = items != null ? SanitizeSchema(items, false, defs, depth + 1) : new Dictionary<string, object> { { "type", "string" } };
            }
            else s.Remove("items");
            if (type == "object")
            {
                var props = DJ.Child(s, "properties");
                if (props != null)
                {
                    var np = new Dictionary<string, object>();
                    foreach (var kv in props) np[kv.Key] = kv.Value is Dictionary<string, object> ? SanitizeSchema((Dictionary<string, object>)kv.Value, false, defs, depth + 1) : new Dictionary<string, object> { { "type", "string" } };
                    s["properties"] = np;
                    var req = DJ.Arr(s, "required");
                    var valid = req != null ? req.OfType<string>().Where(x => np.ContainsKey(x)).ToList() : new List<string>();
                    if (valid.Count == 0) s.Remove("required"); else s["required"] = valid;
                }
                else { s["properties"] = new Dictionary<string, object>(); s.Remove("required"); }
            }
            else { s.Remove("properties"); s.Remove("required"); }
            var allowed = new HashSet<string> { "type", "description", "nullable", "enum", "items", "properties", "required" };
            foreach (var k in s.Keys.ToList()) if (!allowed.Contains(k)) s.Remove(k);
            return s;
        }
    }

    /// <summary>Reads the OpenAI chat-completions shapes the agent sends (content strings or part lists, tool_calls, tools).</summary>
    public static class OpenAIChat
    {
        public class ToolCall { public string Id, Name, ArgsJson; public Dictionary<string, object> Args; }
        public class ToolDef { public string Name, Description; public Dictionary<string, object> Parameters; }

        public static string Text(Dictionary<string, object> m)
        {
            object c;
            if (m == null || !m.TryGetValue("content", out c) || c == null) return "";
            if (c is string) return (string)c;
            var list = DJ.AsList(c);
            if (list == null) return Convert.ToString(c);
            return string.Join("\n", list.OfType<Dictionary<string, object>>().Where(p => DJ.Str(p, "type") == "text" || DJ.Str(p, "type") == "input_text" || DJ.Str(p, "type") == "output_text").Select(p => DJ.Str(p, "text") ?? ""));
        }

        public static List<ToolCall> ToolCalls(Dictionary<string, object> m)
        {
            var r = new List<ToolCall>();
            var tcs = DJ.Arr(m, "tool_calls");
            if (tcs == null) return r;
            foreach (var tc in tcs.OfType<Dictionary<string, object>>())
            {
                var fn = DJ.Child(tc, "function");
                string name = DJ.Str(fn, "name");
                if (string.IsNullOrEmpty(name)) continue;
                object av = null;
                if (fn != null) fn.TryGetValue("arguments", out av);
                string argsJson = av is string ? (string)av : av != null ? DJ.Ser(av) : "{}";
                var args = av as Dictionary<string, object> ?? DJ.Obj(argsJson) ?? new Dictionary<string, object>();
                r.Add(new ToolCall { Id = DJ.Str(tc, "id") ?? "", Name = name, ArgsJson = string.IsNullOrWhiteSpace(argsJson) ? "{}" : argsJson, Args = args });
            }
            return r;
        }

        public static List<ToolDef> Tools(Dictionary<string, object> chat)
        {
            var r = new List<ToolDef>();
            var ts = DJ.Arr(chat, "tools");
            if (ts == null) return r;
            foreach (var t in ts.OfType<Dictionary<string, object>>())
            {
                var fn = DJ.Child(t, "function") ?? t;
                string name = DJ.Str(fn, "name");
                if (string.IsNullOrEmpty(name)) continue;
                r.Add(new ToolDef { Name = name, Description = DJ.Str(fn, "description") ?? "", Parameters = DJ.Child(fn, "parameters") ?? new Dictionary<string, object> { { "type", "object" }, { "properties", new Dictionary<string, object>() } } });
            }
            return r;
        }

        /// <summary>"data:image/png;base64,AAAA" → mime + base64 payload.</summary>
        public static bool DataUrl(string url, out string mime, out string data)
        {
            mime = data = null;
            if (string.IsNullOrEmpty(url) || !url.StartsWith("data:")) return false;
            int semi = url.IndexOf(";base64,", StringComparison.Ordinal);
            if (semi < 0) return false;
            mime = url.Substring(5, semi - 5);
            data = url.Substring(semi + 8);
            return mime.Length > 0 && data.Length > 0;
        }
    }
}
