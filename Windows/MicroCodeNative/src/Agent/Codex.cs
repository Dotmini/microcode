// ChatGPT Plus / Pro subscription through the Codex sign-in (port of AIClient.swift "Codex ChatGPT Subscription OAuth"):
// %USERPROFILE%\.codex\auth.json (auth_mode "apikey" is skipped), refresh at the OpenAI OAuth token endpoint with the
// Codex public client id, and the Codex Responses backend (chatgpt.com/backend-api/codex/responses). The live list is
// GET /backend-api/codex/models, else the list the Codex CLI cached in models_cache.json. A refreshed token is written
// back to auth.json atomically (the Codex CLI's own file); it is never copied into MicroCode's settings.
using System;
using System.Collections;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using MicroCode.Core;

namespace MicroCode.Views
{
    public static class Codex
    {
        const string ClientId = "app_EMoamEEZ73f0CkXaXp7hrann";
        public const string ResponsesUrl = "https://chatgpt.com/backend-api/codex/responses";
        public const string FallbackModel = "gpt-6-luna";
        static readonly HashSet<string> Supported = new HashSet<string>
        {
            "gpt-6.1-sol", "gpt-6-sol", "gpt-6-luna", "gpt-6-astra", "gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna", "gpt-5.5",
            "gpt-reserve", "codex-auto-review", "gpt-daybreak-blue-latest", "gpt-daybreak-red-latest"
        };

        public class Creds { public string AccessToken = "", RefreshToken = "", AccountId = "", DefaultModel = FallbackModel, Email = "ChatGPT Plus / Pro"; }

        static string AuthPath { get { return Path.Combine(CodeAssist.Home, ".codex", "auth.json"); } }

        public static void ParseJwt(string jwt, out DateTime? exp, out string email, out string accountId)
        {
            exp = null; email = null; accountId = null;
            var parts = (jwt ?? "").Split('.');
            if (parts.Length < 2) return;
            try
            {
                string b = parts[1].Replace('-', '+').Replace('_', '/');
                while (b.Length % 4 != 0) b += "=";
                var claims = DJ.Obj(Encoding.UTF8.GetString(Convert.FromBase64String(b)));
                if (claims == null) return;
                var e = DJ.Num(claims, "exp");
                if (e.HasValue) exp = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(e.Value);
                email = DJ.Str(claims, "email");
                if (string.IsNullOrEmpty(email)) email = DJ.Str(DJ.Child(claims, "https://api.openai.com/profile"), "email");
                accountId = DJ.Str(DJ.Child(claims, "https://api.openai.com/auth"), "chatgpt_account_id");
            }
            catch { }
        }

        /// <summary>`model = "…"` from %USERPROFILE%\.codex\config.toml, else gpt-6-luna.</summary>
        public static string DefaultModel()
        {
            string m = FallbackModel;
            try
            {
                string p = Path.Combine(CodeAssist.Home, ".codex", "config.toml");
                if (File.Exists(p))
                    foreach (var line in File.ReadAllLines(p))
                    {
                        string t = line.Trim();
                        if (!t.StartsWith("model =") && !t.StartsWith("model=")) continue;
                        string v = t.Split(new[] { '=' }, 2)[1].Trim(' ', '"', '\'');
                        if (v.Length > 0) m = v;
                    }
            }
            catch { }
            return m;
        }

        static Dictionary<string, object> ReadAuth()
        {
            try
            {
                if (!File.Exists(AuthPath)) return null;
                var o = DJ.Obj(File.ReadAllText(AuthPath));
                if (o == null || (DJ.Str(o, "auth_mode") ?? "").ToLowerInvariant() == "apikey") return null;
                return o;
            }
            catch { return null; }
        }

        static bool UsableFallback(string t)
        {
            return !string.IsNullOrEmpty(t) && !t.StartsWith("sk-") && !t.StartsWith("cli-oauth:") && !t.StartsWith("cli://") && !t.StartsWith("codeassist_oauth:");
        }

        /// <summary>loadCodexOAuthCredentials: the CLI sign-in, or a pasted ChatGPT web JWT when the file's token is expired or absent.</summary>
        public static Creds Load(string fallbackToken)
        {
            string fa = "", fr = "", fid = "";
            var o = ReadAuth();
            if (o != null)
            {
                var t = DJ.Child(o, "tokens");
                if (t != null) { fa = DJ.Str(t, "access_token") ?? ""; fr = DJ.Str(t, "refresh_token") ?? ""; fid = DJ.Str(t, "account_id") ?? ""; }
                if (fa.Length == 0) fa = DJ.Str(o, "access_token") ?? "";
            }
            string fb = (fallbackToken ?? "").Trim();
            if (!UsableFallback(fb)) fb = "";
            DateTime? fExp, bExp; string em, fAcc, bAcc;
            ParseJwt(fa, out fExp, out em, out fAcc);
            ParseJwt(fb, out bExp, out em, out bAcc);
            var now = DateTime.UtcNow.AddSeconds(60);
            var c = new Creds { AccountId = fid, DefaultModel = DefaultModel(), RefreshToken = fr };
            if (fb.Length > 0 && bExp.HasValue && bExp.Value > now && (fa.Length == 0 || (fExp ?? DateTime.MinValue) <= now))
            { c.AccessToken = fb; if (!string.IsNullOrEmpty(bAcc)) c.AccountId = bAcc; }
            else if (fa.Length > 0 || fr.Length > 0)
            { c.AccessToken = fa.Length > 0 ? fa : fb; if (c.AccountId.Length == 0 && !string.IsNullOrEmpty(fAcc)) c.AccountId = fAcc; }
            else if (fb.Length > 0)
            { c.AccessToken = fb; if (!string.IsNullOrEmpty(bAcc)) c.AccountId = bAcc; }
            if (c.AccessToken.Length == 0 && fr.Length == 0) return null;
            return c;
        }

        /// <summary>resolveCodexOAuthSession: an unexpired token as is, else a refresh with the file's refresh_token (written back to auth.json).</summary>
        public static async Task<Creds> ResolveSession(string fallbackToken, bool forceRefresh)
        {
            var o = ReadAuth();
            var tokens = DJ.Child(o, "tokens") ?? new Dictionary<string, object>();
            string fa = DJ.Str(tokens, "access_token") ?? "", fr = DJ.Str(tokens, "refresh_token") ?? "", fidTok = DJ.Str(tokens, "id_token") ?? "", fid = DJ.Str(tokens, "account_id") ?? "";
            string fb = (fallbackToken ?? "").Trim();
            if (!UsableFallback(fb)) fb = "";
            string model = DefaultModel();
            var buffer = DateTime.UtcNow.AddSeconds(90);
            DateTime? exp; string email, acc, idEmail, idAcc; DateTime? idExp;
            ParseJwt(fidTok, out idExp, out idEmail, out idAcc);
            if (!forceRefresh && fb.Length > 0)
            {
                ParseJwt(fb, out exp, out email, out acc);
                if (exp.HasValue && exp.Value > buffer) return new Creds { AccessToken = fb, AccountId = !string.IsNullOrEmpty(acc) ? acc : fid, DefaultModel = model, Email = email ?? idEmail ?? "ChatGPT Plus / Pro" };
            }
            if (!forceRefresh && fa.Length > 0)
            {
                ParseJwt(fa, out exp, out email, out acc);
                if (exp.HasValue && exp.Value > buffer) return new Creds { AccessToken = fa, RefreshToken = fr, AccountId = fid.Length > 0 ? fid : (acc ?? ""), DefaultModel = model, Email = email ?? idEmail ?? "ChatGPT Plus / Pro" };
            }
            if (fr.Length > 0 && o != null)
            {
                try
                {
                    using (var cts = new CancellationTokenSource(TimeSpan.FromSeconds(15)))
                    using (var req = new HttpRequestMessage(HttpMethod.Post, "https://auth.openai.com/oauth/token") { Content = DJ.Body(new Dictionary<string, object> { { "client_id", ClientId }, { "grant_type", "refresh_token" }, { "refresh_token", fr } }) })
                    {
                        req.Headers.Accept.ParseAdd("application/json");
                        using (var resp = await CodeAssist.Http.SendAsync(req, cts.Token))
                        {
                            var j = resp.StatusCode == HttpStatusCode.OK ? DJ.Obj(await resp.Content.ReadAsStringAsync()) : null;
                            string fresh = DJ.Str(j, "access_token");
                            if (!string.IsNullOrEmpty(fresh))
                            {
                                string newRefresh = DJ.Str(j, "refresh_token") ?? fr, newId = DJ.Str(j, "id_token") ?? fidTok;
                                ParseJwt(fresh, out exp, out email, out acc);
                                ParseJwt(newId, out idExp, out idEmail, out idAcc);
                                string accountId = !string.IsNullOrEmpty(acc) ? acc : fid.Length > 0 ? fid : (idAcc ?? "");
                                tokens["access_token"] = fresh; tokens["refresh_token"] = newRefresh;
                                if (!string.IsNullOrEmpty(newId)) tokens["id_token"] = newId;
                                if (accountId.Length > 0) tokens["account_id"] = accountId;
                                o["tokens"] = tokens;
                                if (!o.ContainsKey("auth_mode")) o["auth_mode"] = "chatgpt";
                                o["last_refresh"] = DateTime.UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ");
                                try { Defaults.WriteAtomic(AuthPath, DJ.Ser(o)); } catch { }
                                return new Creds { AccessToken = fresh, RefreshToken = newRefresh, AccountId = accountId, DefaultModel = model, Email = email ?? idEmail ?? "ChatGPT Plus / Pro" };
                            }
                        }
                    }
                }
                catch { }
            }
            if (fb.Length > 0) { ParseJwt(fb, out exp, out email, out acc); if (!exp.HasValue) return new Creds { AccessToken = fb, AccountId = fid, DefaultModel = model }; }
            return null;
        }

        /// <summary>The selected model when the account's live list (or the known Codex set) serves it; legacy ids are mapped.</summary>
        public static string ResolveModel(string model, string fallback)
        {
            string m = (model ?? "").Trim(), l = m.ToLowerInvariant();
            if (m.Length > 0 && (ModelCatalog.LiveIds("sub:chatgpt").Contains(l) || Supported.Contains(l))) return m;
            if (l.Contains("6.1")) return "gpt-6.1-sol";
            if (l.Contains("astra")) return "gpt-6-astra";
            if (l.Contains("6-sol") || l == "gpt-5.4" || l.Contains("5.3-codex") || l.Contains("5.2-codex") || l == "o3" || l == "gpt-4.1") return "gpt-6-sol";
            if (l.Contains("5.6") && l.Contains("sol")) return "gpt-5.6-sol";
            if (l.Contains("5.6") && !l.Contains("luna")) return "gpt-5.6-terra";
            return Supported.Contains((fallback ?? "").ToLowerInvariant()) ? fallback : FallbackModel;
        }

        // ── live list ───────────────────────────────────────────────────────────

        public static async Task<ModelListOutcome> FetchModels(string fallbackToken)
        {
            Dictionary<string, object> cache = null;
            try { string p = Path.Combine(CodeAssist.Home, ".codex", "models_cache.json"); if (File.Exists(p)) cache = DJ.Obj(File.ReadAllText(p)); } catch { }
            string clientVersion = DJ.Str(cache, "client_version") ?? "0.1.0";
            string liveError = "No ChatGPT sign-in (%USERPROFILE%\\.codex\\auth.json)";
            var creds = await ResolveSession(fallbackToken, false) ?? Load(fallbackToken);
            if (creds != null && creds.AccessToken.Length > 0)
            {
                var h = new Dictionary<string, string> { { "Authorization", "Bearer " + creds.AccessToken }, { "User-Agent", "codex_cli_rs/0.1.0" }, { "Accept", "application/json" } };
                if (creds.AccountId.Length > 0) h["ChatGPT-Account-Id"] = creds.AccountId;
                var res = await ModelCatalog.FetchRows("https://chatgpt.com/backend-api/codex/models?client_version=" + Uri.EscapeDataString(clientVersion), h, 12, "none");
                if (res.Rows != null)
                {
                    var models = ParseCodexModels(res.Rows);
                    if (models.Count > 0) return ModelListOutcome.Live(models, "ChatGPT Codex backend");
                    liveError = "Codex backend returned no models";
                }
                else liveError = "Codex backend " + res.Error;
            }
            var rows = DJ.Arr(cache, "models");
            if (rows != null)
            {
                var models = ParseCodexModels(rows.OfType<Dictionary<string, object>>().ToList());
                if (models.Count > 0)
                {
                    string at = DJ.Str(cache, "fetched_at");
                    return ModelListOutcome.Live(models, "Codex CLI cache" + (at != null ? " fetched " + (at.Length > 10 ? at.Substring(0, 10) : at) : ""));
                }
            }
            return ModelListOutcome.Failed(liveError);
        }

        /// <summary>Codex rows (slug, display_name, visibility, priority) in the provider's own ranking order; hidden rows dropped.</summary>
        public static List<LiveModel> ParseCodexModels(List<Dictionary<string, object>> rows)
        {
            var entries = new List<Tuple<LiveModel, double, int>>();
            var seen = new HashSet<string>();
            int index = 0;
            foreach (var item in rows)
            {
                int i = index++;
                string slug = DJ.Str(item, "slug");
                if (string.IsNullOrEmpty(slug) || !seen.Add(slug)) continue;
                if (DJ.Str(item, "visibility") == "hide") continue;
                var m = new LiveModel(slug, DJ.Str(item, "display_name") ?? AIConfig.FormatModelName(slug), ModelCatalog.LiveBadge("openai", slug, false))
                { Description = DJ.Str(item, "description") ?? "ChatGPT subscription model", Provider = "openai" };
                entries.Add(Tuple.Create(m, DJ.Num(item, "priority") ?? double.MaxValue, i));
            }
            return entries.OrderBy(e => e.Item2).ThenBy(e => e.Item3).Select(e => e.Item1).ToList();
        }

        // ── OpenAI chat body → Responses request ───────────────────────────────

        public static Dictionary<string, object> BuildRequest(Dictionary<string, object> chat, string model)
        {
            var input = new List<object>();
            var active = new HashSet<string>();
            var sys = new StringBuilder();
            var msgs = (DJ.Arr(chat, "messages") ?? new ArrayList()).OfType<Dictionary<string, object>>().ToList();
            for (int i = 0; i < msgs.Count; i++)
            {
                var m = msgs[i];
                string role = DJ.Str(m, "role") ?? "user";
                if (role == "system" || role == "developer") { string t = OpenAIChat.Text(m); if (t.Length > 0) sys.Append(sys.Length > 0 ? "\n\n" : "").Append(t); continue; }
                if (role == "assistant")
                {
                    string text = CodeAssist.StripThoughts(OpenAIChat.Text(m));
                    if (text.Length > 0) input.Add(Msg("assistant", new List<object> { Part("output_text", text) }));
                    active.Clear();
                    foreach (var c in OpenAIChat.ToolCalls(m))
                    {
                        input.Add(new Dictionary<string, object> { { "type", "function_call" }, { "call_id", c.Id }, { "name", c.Name }, { "arguments", c.ArgsJson } });
                        active.Add(c.Id);
                    }
                    continue;
                }
                if (role == "tool")
                {
                    var unmatched = new List<string>();
                    for (; i < msgs.Count && DJ.Str(msgs[i], "role") == "tool"; i++)
                    {
                        string id = DJ.Str(msgs[i], "tool_call_id") ?? "";
                        string output = OpenAIChat.Text(msgs[i]);
                        if (active.Contains(id)) input.Add(new Dictionary<string, object> { { "type", "function_call_output" }, { "call_id", id }, { "output", output } });
                        else unmatched.Add("[" + (DJ.Str(msgs[i], "name") ?? "tool") + "]: " + output);
                    }
                    i--;
                    active.Clear();
                    if (unmatched.Count > 0) input.Add(Msg("user", new List<object> { Part("input_text", string.Join("\n\n", unmatched)) }));
                    continue;
                }
                active.Clear();
                var parts = new List<object>();
                object c0; m.TryGetValue("content", out c0);
                var list = DJ.AsList(c0);
                if (list == null) { string t = (c0 as string ?? "").Trim(); if (t.Length > 0) parts.Add(Part("input_text", t)); }
                else
                    foreach (var p in list.OfType<Dictionary<string, object>>())
                    {
                        string type = DJ.Str(p, "type");
                        if (type == "text") parts.Add(Part("input_text", DJ.Str(p, "text") ?? ""));
                        else if (type == "image_url")
                        {
                            string url = DJ.Str(DJ.Child(p, "image_url"), "url") ?? DJ.Str(p, "image_url");
                            if (!string.IsNullOrEmpty(url)) parts.Add(new Dictionary<string, object> { { "type", "input_image" }, { "image_url", url } });
                        }
                    }
                if (parts.Count > 0) input.Add(Msg("user", parts));
            }
            if (input.Count == 0) input.Add(Msg("user", new List<object> { Part("input_text", "Continue.") }));
            var body = new Dictionary<string, object>
            {
                { "model", model },
                { "instructions", sys.Length > 0 ? sys.ToString() : "You are MicroCode AI, an expert software engineering assistant." },
                { "input", input }, { "stream", true }, { "store", false }
            };
            string eff = DJ.Str(chat, "reasoning_effort");
            if (string.IsNullOrEmpty(eff)) eff = AIReasoning.OpenAIReasoningEffortValue(model, AIReasoning.Current);
            if (!string.IsNullOrEmpty(eff))
                body["reasoning"] = new Dictionary<string, object> { { "effort", eff }, { "summary", "auto" } };
            var tools = OpenAIChat.Tools(chat);
            if (tools.Count > 0) body["tools"] = tools.Select(t => (object)new Dictionary<string, object> { { "type", "function" }, { "name", t.Name }, { "description", t.Description }, { "parameters", t.Parameters } }).ToList();
            return body;
        }

        static Dictionary<string, object> Msg(string role, List<object> content) { return new Dictionary<string, object> { { "type", "message" }, { "role", role }, { "content", content } }; }
        static Dictionary<string, object> Part(string type, string text) { return new Dictionary<string, object> { { "type", type }, { "text", text } }; }
    }
}
