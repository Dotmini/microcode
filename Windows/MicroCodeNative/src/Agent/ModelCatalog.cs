// Live model lists (port of AIModelCatalog.swift): every list a picker shows comes from the provider's own model
// endpoint with the credential of the active mode (BYOK key, subscription sign-in or enterprise gateway). 15-minute TTL,
// pagination only to a `next` URL on the same scheme/host/port (the next page carries the same Authorization header),
// per-list fetch generations so a stale result never overwrites a newer one, and a 15 s floor for picker refreshes.
// The built-in list is shown, badged OFFLINE, only while no live list exists; a failed refresh keeps the last live list
// badged CACHED. Lists (never credentials) are persisted to model-catalog.v1.json so a restart shows the last real list.
using System;
using System.Collections;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using MicroCode.Core;

namespace MicroCode.Views
{
    public class LiveModel
    {
        public string Id, Name, Badge, Description, Provider;
        /// <summary>Share of this model's quota left (0…1) when the provider reports it.</summary>
        public double? RemainingFraction;
        public LiveModel() { }
        public LiveModel(string id, string name, string badge) { Id = id; Name = name; Badge = badge; }
        public LiveModel With(string badge) { return new LiveModel { Id = Id, Name = Name, Badge = badge, Description = Description, Provider = Provider, RemainingFraction = RemainingFraction }; }
    }

    /// <summary>What one live model-list fetch produced (AIModelListFetchOutcome).</summary>
    public class ModelListOutcome
    {
        public string Kind; // live | noCredentials | noListEndpoint | failed
        public List<LiveModel> Models;
        public string Source, Error;
        public static ModelListOutcome Live(List<LiveModel> models, string source) { return new ModelListOutcome { Kind = "live", Models = models, Source = source }; }
        public static ModelListOutcome Failed(string error) { return new ModelListOutcome { Kind = "failed", Error = error }; }
        public static ModelListOutcome NoCredentials() { return new ModelListOutcome { Kind = "noCredentials" }; }
        public static ModelListOutcome NoListEndpoint() { return new ModelListOutcome { Kind = "noListEndpoint" }; }
    }

    /// <summary>Where one list currently comes from (AIProviderModelStatus).</summary>
    public class ModelListStatus
    {
        public string State = "offline"; // live | cached | offline | notLive
        public DateTime? LastSuccess, LastAttempt;
        public string LastError, Source;
        public bool IsRefreshing, FetchedThisSession;
        public bool IsLive { get { return State == "live"; } }

        public string Summary() { return Summary(DateTime.UtcNow); }
        public string Summary(DateTime now)
        {
            if (IsRefreshing) return LastSuccess.HasValue ? "Refreshing live models… (last live list " + Ago(LastSuccess.Value, now) + ")" : "Fetching live models…";
            switch (State)
            {
                case "live": return "Live from provider" + (LastSuccess.HasValue ? " · updated " + Ago(LastSuccess.Value, now) : "") + (Source != null ? " · " + Source : "");
                case "cached": return "Cached list · refresh failed: " + (LastError ?? "unknown error") + (LastSuccess.HasValue ? " · last live list " + Ago(LastSuccess.Value, now) : "");
                case "notLive": return "Built-in list · this provider has no model-list endpoint";
                default: return LastError != null ? "Offline built-in list · " + LastError : "Offline built-in list · add credentials to load the provider's live models";
            }
        }

        public static string Ago(DateTime then, DateTime now)
        {
            int s = Math.Max(0, (int)(now - then).TotalSeconds);
            if (s < 60) return s + "s ago";
            if (s < 3600) return (s / 60) + "m ago";
            if (s < 86400) return (s / 3600) + "h ago";
            return (s / 86400) + "d ago";
        }
    }

    public static class ModelCatalog
    {
        public static readonly TimeSpan TTL = TimeSpan.FromMinutes(15);
        public static readonly TimeSpan PickerThrottle = TimeSpan.FromSeconds(15);
        /// <summary>A fetch that failed is retried automatically (non-forced) only after this long.</summary>
        public static readonly TimeSpan FailedRetry = TimeSpan.FromSeconds(60);
        public const string OfflineBadge = "OFFLINE", CachedBadge = "CACHED";
        static readonly HashSet<string> MediaBadges = new HashSet<string> { "IMAGE", "VIDEO", "MUSIC" };

        static readonly object Gate = new object();
        static readonly Dictionary<string, List<LiveModel>> _live = new Dictionary<string, List<LiveModel>>();
        static readonly Dictionary<string, ModelListStatus> _status = new Dictionary<string, ModelListStatus>();
        static readonly Dictionary<string, int> _gen = new Dictionary<string, int>(), _applied = new Dictionary<string, int>(), _inflight = new Dictionary<string, int>();
        static readonly Dictionary<string, Task> _running = new Dictionary<string, Task>(), _pendingForced = new Dictionary<string, Task>();
        static readonly Dictionary<string, DateTime> _pickerAt = new Dictionary<string, DateTime>();
        static bool _loaded;

        /// <summary>Raised (on the UI thread when there is one) after a list or its status changed.</summary>
        public static event Action Changed;
        /// <summary>Resolves a list key ("openai", "sub:gemini", "enterprise") to its fetch. Tests replace it.</summary>
        public static Func<string, Task<ModelListOutcome>> Fetcher = DefaultFetch;
        /// <summary>The built-in fallback list of a key (shown badged OFFLINE). Tests replace it.</summary>
        public static Func<string, List<LiveModel>> BuiltIn = DefaultBuiltIn;
        /// <summary>Turns persistence off (tests).</summary>
        public static bool Persist = true;

        static readonly HttpClient Http = MakeClient();
        static HttpClient MakeClient()
        {
            DotminiNet.EnableTls();
            // No automatic redirects: a redirect must never carry the user's key to another origin.
            var h = new HttpClientHandler { AllowAutoRedirect = false, AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate };
            return new HttpClient(h) { Timeout = TimeSpan.FromSeconds(30) };
        }

        // ── list state ──────────────────────────────────────────────────────────

        /// <summary>Exactly the provider's list (CACHED-marked when its last refresh failed), else the built-in list marked OFFLINE.</summary>
        public static List<LiveModel> Models(string key)
        {
            EnsureLoaded();
            List<LiveModel> live; ModelListStatus st;
            lock (Gate) { _live.TryGetValue(key, out live); _status.TryGetValue(key, out st); }
            if (live != null && live.Count > 0)
            {
                bool cached = st != null && st.State == "cached";
                return live.Select(m => cached ? Mark(m, CachedBadge) : m).ToList();
            }
            var b = BuiltIn != null ? BuiltIn(key) : null;
            return (b ?? new List<LiveModel>()).Select(m => Mark(m, OfflineBadge)).ToList();
        }

        public static List<string> Ids(string key) { return Models(key).Select(m => m.Id).ToList(); }

        /// <summary>True when the list shown is one the provider really returned (possibly cached after a failed refresh).</summary>
        public static bool HasLiveList(string key) { EnsureLoaded(); lock (Gate) { List<LiveModel> l; return _live.TryGetValue(key, out l) && l.Count > 0; } }

        /// <summary>Ids of the last live list (lowercased), or empty.</summary>
        public static HashSet<string> LiveIds(string key)
        {
            EnsureLoaded();
            lock (Gate) { List<LiveModel> l; return new HashSet<string>(_live.TryGetValue(key, out l) ? l.Select(m => m.Id.ToLowerInvariant()) : new string[0]); }
        }

        public static string LiveSource(string key) { var s = Status(key); return s.Source; }

        public static ModelListStatus Status(string key)
        {
            EnsureLoaded();
            lock (Gate)
            {
                ModelListStatus s;
                if (!_status.TryGetValue(key, out s)) _status[key] = s = new ModelListStatus();
                return s;
            }
        }

        public static LiveModel Find(string key, string id)
        {
            if (string.IsNullOrEmpty(id)) return null;
            return Models(key).FirstOrDefault(m => string.Equals(m.Id, id, StringComparison.OrdinalIgnoreCase));
        }

        /// <summary>"FAST" → "OFFLINE · FAST"; re-marking replaces an earlier OFFLINE/CACHED marker. Media badges are left alone.</summary>
        public static string MarkedBadge(string badge, string marker)
        {
            string b = UnmarkedBadge(badge ?? "");
            return b.Length == 0 ? marker : marker + " · " + b;
        }
        public static string UnmarkedBadge(string badge)
        {
            foreach (var m in new[] { OfflineBadge, CachedBadge })
            {
                if (badge == m) return "";
                if (badge.StartsWith(m + " · ")) return badge.Substring(m.Length + 3);
            }
            return badge;
        }
        static LiveModel Mark(LiveModel m, string marker)
        {
            if (MediaBadges.Contains(m.Badge ?? "") || m.Badge == "CUSTOM") return m;
            return m.With(MarkedBadge(m.Badge, marker));
        }

        // ── fetch generations (a fetch that started earlier never overwrites a later one) ──

        public static int BeginFetch(string key)
        {
            lock (Gate)
            {
                int n; _inflight.TryGetValue(key, out n); _inflight[key] = n + 1;
                int g; _gen.TryGetValue(key, out g); _gen[key] = ++g;
                StatusLocked(key).IsRefreshing = true;
                return g;
            }
        }

        public static void EndFetch(string key)
        {
            lock (Gate)
            {
                int n; _inflight.TryGetValue(key, out n); n = Math.Max(0, n - 1); _inflight[key] = n;
                if (n == 0) StatusLocked(key).IsRefreshing = false;
            }
            RaiseChanged();
        }

        static ModelListStatus StatusLocked(string key) { ModelListStatus s; if (!_status.TryGetValue(key, out s)) _status[key] = s = new ModelListStatus(); return s; }

        /// <summary>Applies one outcome. False (and nothing changes) when a newer fetch for this key already landed.</summary>
        public static bool Apply(string key, int generation, ModelListOutcome outcome)
        {
            lock (Gate)
            {
                int applied; _applied.TryGetValue(key, out applied);
                if (generation <= applied) return false;
                _applied[key] = generation;
                var st = StatusLocked(key);
                st.LastAttempt = DateTime.UtcNow;
                switch (outcome.Kind)
                {
                    case "live":
                        _live[key] = outcome.Models;
                        st.State = "live"; st.LastSuccess = DateTime.UtcNow; st.LastError = null; st.Source = outcome.Source; st.FetchedThisSession = true;
                        break;
                    case "noCredentials":
                        _live.Remove(key); st.State = "offline"; st.LastError = null; st.Source = null; st.FetchedThisSession = false;
                        break;
                    case "noListEndpoint":
                        // Preserve curated official API models (e.g., Perplexity, MiniMax) instead of wiping to OFFLINE
                        st.State = "curated"; st.LastSuccess = DateTime.UtcNow; st.LastError = null; st.Source = "Curated Official API"; st.FetchedThisSession = true;
                        break;
                    default:
                        st.LastError = outcome.Error ?? "Request failed";
                        List<LiveModel> l;
                        if ((st.State == "live" || st.State == "cached") && _live.TryGetValue(key, out l) && l.Count > 0) st.State = "cached";
                        else { _live.Remove(key); st.State = "offline"; }
                        break;
                }
            }
            if (outcome.Kind != "failed") SaveDisk();
            RaiseChanged();
            return true;
        }

        /// <summary>Credentials were removed or changed: back to the built-in list until the next fetch lands.</summary>
        public static void Clear(string key)
        {
            lock (Gate) { _live.Remove(key); _status.Remove(key); int g; _gen.TryGetValue(key, out g); _applied[key] = g; }
            SaveDisk();
            RaiseChanged();
        }

        // ── refresh orchestration ───────────────────────────────────────────────

        /// <summary>
        /// Single flight per key: a caller arriving mid-fetch shares it. A forced call arriving mid-fetch is never dropped —
        /// it waits for the running fetch and then fetches again (so a just-changed key is always used).
        /// </summary>
        public static Task Refresh(string key, bool force)
        {
            if (string.IsNullOrEmpty(key)) return Task.FromResult(0);
            lock (Gate)
            {
                Task pending;
                if (_pendingForced.TryGetValue(key, out pending)) return pending;
                Task running;
                if (_running.TryGetValue(key, out running))
                {
                    if (!force) return running;
                    var chained = running.ContinueWith(_ => { lock (Gate) _pendingForced.Remove(key); return StartLocked(key); }).Unwrap();
                    _pendingForced[key] = chained;
                    return chained;
                }
                if (!force)
                {
                    var st = StatusLocked(key);
                    if (st.LastSuccess.HasValue && DateTime.UtcNow - st.LastSuccess.Value < TTL && st.State == "live") return Task.FromResult(0);
                    if (st.LastAttempt.HasValue && DateTime.UtcNow - st.LastAttempt.Value < FailedRetry) return Task.FromResult(0);
                }
                return StartLockedNoLock(key);
            }
        }

        static Task StartLocked(string key) { lock (Gate) return StartLockedNoLock(key); }

        static Task StartLockedNoLock(string key)
        {
            int gen = BeginFetch(key);
            Task t = null;
            t = Task.Run(async () =>
            {
                ModelListOutcome outcome;
                try { outcome = await Fetcher(key); }
                catch (Exception ex) { outcome = ModelListOutcome.Failed(Redact(ex.GetBaseException().Message)); }
                if (outcome == null) outcome = ModelListOutcome.Failed("no result");
                Apply(key, gen, outcome);
                EndFetch(key);
                lock (Gate) { Task cur; if (_running.TryGetValue(key, out cur) && cur == t) _running.Remove(key); }
            });
            _running[key] = t;
            return t;
        }

        /// <summary>Picker opened: a forced refresh of the list it shows, at most once per 15 s and never twice in parallel.</summary>
        public static bool RefreshForPicker(string key)
        {
            if (string.IsNullOrEmpty(key)) return false;
            lock (Gate)
            {
                if (_running.ContainsKey(key)) return false;
                DateTime last;
                if (_pickerAt.TryGetValue(key, out last) && DateTime.UtcNow - last < PickerThrottle) return false;
                _pickerAt[key] = DateTime.UtcNow;
            }
            Refresh(key, true);
            return true;
        }

        /// <summary>The list key the current AI mode shows in the picker ("openai", "sub:gemini", "enterprise", or null).</summary>
        public static string ActiveKey
        {
            get
            {
                switch (AIConfig.Mode)
                {
                    case "subscription": return "sub:" + Subscription.Active;
                    case "enterprise": return "enterprise";
                    case "direct": return AIConfig.SelectedProvider;
                    default: return null;
                }
            }
        }

        static void RaiseChanged()
        {
            var h = Changed;
            if (h == null) return;
            try { DotminiNet.Raise(h); } catch { }
        }

        // ── default fetch / built-in lists ──────────────────────────────────────

        static Task<ModelListOutcome> DefaultFetch(string key)
        {
            if (key.StartsWith("sub:")) return Subscription.FetchModels(key.Substring(4));
            if (key == "enterprise") return Enterprise.FetchModels();
            return FetchByok(key, AIConfig.BaseUrlFor(key), AIConfig.KeyFor(key));
        }

        static List<LiveModel> DefaultBuiltIn(string key)
        {
            if (key.StartsWith("sub:")) return Subscription.BuiltInModels(key.Substring(4));
            if (key == "enterprise") return new List<LiveModel>();
            var info = AIConfig.Catalog.FirstOrDefault(c => c.Id == key);
            if (info == null) return new List<LiveModel>();
            return info.Models.Where(m => m.Length > 0).Select(m => new LiveModel(m, AIConfig.FormatModelName(m), LiveBadge(key, m, false)) { Provider = key }).ToList();
        }

        /// <summary>BYOK `/models` for one provider with its own key and (possibly custom) base URL. The key never goes into the URL.</summary>
        public static Task<ModelListOutcome> FetchByok(string pid, string baseUrl, string key)
        {
            string b = (baseUrl ?? "").Trim().TrimEnd('/');
            var info = AIConfig.Catalog.FirstOrDefault(c => c.Id == pid);
            bool customBase = pid == "custom" || (info != null && !string.Equals(b, info.Endpoint.TrimEnd('/'), StringComparison.OrdinalIgnoreCase));
            if (pid == "gemini" && !customBase)
                return string.IsNullOrEmpty(key) ? Task.FromResult(ModelListOutcome.NoCredentials()) : FetchGemini(key);
            if (string.IsNullOrEmpty(key) && !customBase) return Task.FromResult(ModelListOutcome.NoCredentials());
            if (pid == "anthropic") return FetchAnthropic(b, AnthropicHeaders(key, customBase), customBase);
            var h = new Dictionary<string, string> { { "Accept", "application/json" } };
            if (!string.IsNullOrEmpty(key)) h["Authorization"] = "Bearer " + key;
            return FetchOpenAICompatible(pid, b, h, customBase);
        }

        /// <summary>Same auth rules as Messages: OAuth token → Bearer + oauth beta; API key → x-api-key (plus Bearer for custom gateways).</summary>
        public static Dictionary<string, string> AnthropicHeaders(string key, bool hasCustomBase)
        {
            var h = new Dictionary<string, string> { { "anthropic-version", "2023-06-01" }, { "Accept", "application/json" } };
            if (string.IsNullOrEmpty(key)) return h;
            if (key.StartsWith("sk-ant-oat")) { h["Authorization"] = "Bearer " + key; h["anthropic-beta"] = "oauth-2025-04-20"; }
            else if (hasCustomBase) { h["x-api-key"] = key; h["Authorization"] = "Bearer " + key; }
            else h["x-api-key"] = key;
            return h;
        }

        // ── HTTP: paged model rows ──────────────────────────────────────────────

        public class RowsResult { public List<Dictionary<string, object>> Rows; public string Error; public bool MissingEndpoint; }

        /// <summary>Every page of a model list (at most 100). pagination: none | anthropic | gemini | openai.</summary>
        public static async Task<RowsResult> FetchRows(string firstUrl, Dictionary<string, string> headers, int timeoutSec, string pagination)
        {
            var rows = new List<Dictionary<string, object>>();
            var seen = new HashSet<string>();
            string url = firstUrl;
            int pages = 0;
            while (url != null && pages < 100)
            {
                pages++;
                string body; int code;
                try
                {
                    using (var cts = new CancellationTokenSource(TimeSpan.FromSeconds(timeoutSec)))
                    using (var req = new HttpRequestMessage(HttpMethod.Get, url))
                    {
                        foreach (var kv in headers) req.Headers.TryAddWithoutValidation(kv.Key, kv.Value);
                        using (var resp = await Http.SendAsync(req, cts.Token))
                        {
                            code = (int)resp.StatusCode;
                            body = await resp.Content.ReadAsStringAsync();
                        }
                    }
                }
                catch (Exception ex)
                {
                    var b = ex.GetBaseException();
                    return new RowsResult { Error = b is TaskCanceledException || b is OperationCanceledException ? "Request timed out" : Redact(b.Message) };
                }
                if (code < 200 || code >= 300)
                    return new RowsResult { Error = "HTTP " + code + " (" + ReasonPhrase(code) + ")", MissingEndpoint = code == 404 || code == 405 || code == 501 };
                object parsed;
                try { parsed = DJ.S.DeserializeObject(body); } catch { return new RowsResult { Error = "Model list is not JSON" }; }
                var envelope = parsed as Dictionary<string, object> ?? new Dictionary<string, object>();
                var pageRows = new List<Dictionary<string, object>>();
                var arr = DJ.AsList(parsed);
                if (arr == null && parsed is Dictionary<string, object>)
                {
                    arr = DJ.Arr(envelope, "data") ?? DJ.Arr(envelope, "models");
                    if (arr == null)
                    {
                        if (envelope.ContainsKey("error")) return new RowsResult { Error = "Provider returned an error" };
                        if (!envelope.ContainsKey("data") && !envelope.ContainsKey("models")) return new RowsResult { Error = "Unexpected model-list format" };
                    }
                }
                else if (arr == null) return new RowsResult { Error = "Unexpected model-list format" };
                if (arr != null) foreach (var o in arr) { var d = o as Dictionary<string, object>; if (d != null) pageRows.Add(d); }
                rows.AddRange(pageRows);
                url = NextPageUrl(url, envelope, pageRows, pagination, seen);
            }
            return new RowsResult { Rows = rows };
        }

        /// <summary>
        /// The next page, or null. An absolute/relative `next` is followed only when it keeps the same scheme, host and port
        /// (the next request carries the same Authorization header: a relay must never harvest the key, nor https drop to http).
        /// </summary>
        public static string NextPageUrl(string url, Dictionary<string, object> envelope, List<Dictionary<string, object>> pageRows, string pagination, HashSet<string> seen)
        {
            if (pageRows == null || pageRows.Count == 0) return null;
            Uri cur;
            if (!Uri.TryCreate(url, UriKind.Absolute, out cur)) return null;
            switch (pagination)
            {
                case "gemini":
                {
                    string tok = DJ.Str(envelope, "nextPageToken");
                    if (string.IsNullOrEmpty(tok) || !seen.Add(tok)) return null;
                    return ReplaceQuery(cur, "pageToken", tok);
                }
                case "anthropic":
                case "openai":
                {
                    string next = DJ.Str(envelope, "next");
                    Uri nu;
                    if (pagination == "openai" && !string.IsNullOrEmpty(next) && Uri.TryCreate(cur, next, out nu)
                        && string.Equals(nu.Scheme, cur.Scheme, StringComparison.OrdinalIgnoreCase)
                        && string.Equals(nu.Host, cur.Host, StringComparison.OrdinalIgnoreCase)
                        && nu.Port == cur.Port
                        && seen.Add(nu.AbsoluteUri))
                        return nu.AbsoluteUri;
                    object hm;
                    if (envelope == null || !envelope.TryGetValue("has_more", out hm) || !(hm is bool) || !(bool)hm) return null;
                    string last = DJ.Str(envelope, "last_id") ?? DJ.Str(pageRows[pageRows.Count - 1], "id");
                    if (string.IsNullOrEmpty(last) || !seen.Add(last)) return null;
                    return ReplaceQuery(cur, pagination == "anthropic" ? "after_id" : "after", last);
                }
                default: return null;
            }
        }

        public static string ReplaceQuery(Uri u, string name, string value)
        {
            var parts = new List<string>();
            string q = u.Query.TrimStart('?');
            if (q.Length > 0)
                foreach (var p in q.Split('&'))
                {
                    if (p.Length == 0) continue;
                    string k = p.Split('=')[0];
                    if (Uri.UnescapeDataString(k) != name) parts.Add(p);
                }
            parts.Add(Uri.EscapeDataString(name) + "=" + Uri.EscapeDataString(value));
            var ub = new UriBuilder(u) { Query = string.Join("&", parts) };
            return ub.Uri.AbsoluteUri;
        }

        static string ReasonPhrase(int code)
        {
            switch (code)
            {
                case 400: return "bad request"; case 401: return "unauthorized"; case 403: return "forbidden"; case 404: return "not found";
                case 405: return "method not allowed"; case 429: return "too many requests"; case 500: return "internal server error";
                case 501: return "unimplemented"; case 502: return "bad gateway"; case 503: return "service unavailable"; default: return "error";
            }
        }

        // ── per-dialect list parsing ────────────────────────────────────────────

        public static async Task<ModelListOutcome> FetchOpenAICompatible(string providerId, string baseUrl, Dictionary<string, string> headers, bool hasCustomBase)
        {
            var res = await FetchRows(baseUrl.TrimEnd('/') + "/models", headers, 12, "openai");
            var rows = res.Rows ?? new List<Dictionary<string, object>>();
            if (rows.Count == 0 && hasCustomBase) rows = await OllamaTags(baseUrl, headers);
            if (rows.Count == 0)
            {
                if (res.Error != null) return res.MissingEndpoint ? ModelListOutcome.NoListEndpoint() : ModelListOutcome.Failed(res.Error);
                return ModelListOutcome.Failed("Provider returned no models");
            }
            return ParseOpenAICompatible(providerId, rows, hasCustomBase);
        }

        public static ModelListOutcome ParseOpenAICompatible(string providerId, List<Dictionary<string, object>> rows, bool hasCustomBase)
        {
            var entries = new List<KeyValuePair<LiveModel, double>>();
            var seen = new HashSet<string>();
            foreach (var item in rows)
            {
                string raw = (DJ.Str(item, "id") ?? DJ.Str(item, "name") ?? "").Trim();
                if (raw.Length == 0) continue;
                string mid = raw.StartsWith("models/") ? raw.Substring(7) : raw;
                if (!seen.Add(mid)) continue;
                string lower = mid.ToLowerInvariant();
                if (!hasCustomBase)
                {
                    if (LegacyStale.Contains(lower)) continue;
                    bool? verdict = ChatCapabilityVerdict(item);
                    if (verdict.HasValue) { if (!verdict.Value) continue; }
                    else if (providerId == "openai") { if (!IsOpenAIChatModel(mid)) continue; }
                    else if (!IsChatModel(mid)) continue;
                }
                string rawName = DJ.Str(item, "display_name") ?? DJ.Str(item, "name");
                string name = hasCustomBase ? mid : (providerId != "openai" && !string.IsNullOrEmpty(rawName) && rawName.ToLowerInvariant() != lower ? rawName : AIConfig.FormatModelName(mid));
                entries.Add(new KeyValuePair<LiveModel, double>(new LiveModel(mid, name, LiveBadge(providerId, mid, hasCustomBase)) { Provider = providerId }, Created(item)));
            }
            if (entries.Count == 0) return ModelListOutcome.Failed("Provider returned no chat models");
            // a custom server's own order is kept; provider APIs are shown newest first
            return ModelListOutcome.Live(hasCustomBase ? entries.Select(e => e.Key).ToList() : NewestFirst(entries), null);
        }

        public static async Task<ModelListOutcome> FetchAnthropic(string baseUrl, Dictionary<string, string> headers, bool hasCustomBase)
        {
            string url = baseUrl.TrimEnd('/') + (hasCustomBase ? "/models" : "/models?limit=1000");
            var res = await FetchRows(url, headers, 12, "anthropic");
            var rows = res.Rows ?? new List<Dictionary<string, object>>();
            if (rows.Count == 0 && hasCustomBase) rows = await OllamaTags(baseUrl, headers);
            if (rows.Count == 0)
            {
                if (res.Error != null) return res.MissingEndpoint ? ModelListOutcome.NoListEndpoint() : ModelListOutcome.Failed(res.Error);
                return ModelListOutcome.Failed("Provider returned no models");
            }
            var entries = new List<KeyValuePair<LiveModel, double>>();
            var seen = new HashSet<string>();
            foreach (var item in rows)
            {
                string mid = DJ.Str(item, "id") ?? DJ.Str(item, "name");
                if (string.IsNullOrEmpty(mid) || !seen.Add(mid)) continue;
                string name = DJ.Str(item, "display_name") ?? (hasCustomBase ? mid : AIConfig.FormatModelName(mid));
                entries.Add(new KeyValuePair<LiveModel, double>(new LiveModel(mid, name, LiveBadge("anthropic", mid, hasCustomBase)) { Provider = "anthropic" }, Created(item)));
            }
            return ModelListOutcome.Live(hasCustomBase ? entries.Select(e => e.Key).ToList() : NewestFirst(entries), null);
        }

        /// <summary>Gemini models.list on v1beta and v1alpha, every page, keeping generateContent models. The key goes in x-goog-api-key, never the query.</summary>
        public static async Task<ModelListOutcome> FetchGemini(string apiKey)
        {
            var entries = new List<KeyValuePair<LiveModel, double>>();
            var seen = new HashSet<string>();
            bool any = false;
            RowsResult last = null;
            foreach (var version in new[] { "v1beta" })
            {
                var res = await FetchRows("https://generativelanguage.googleapis.com/" + version + "/models?pageSize=1000",
                    new Dictionary<string, string> { { "Accept", "application/json" }, { "x-goog-api-key", apiKey } }, 12, "gemini");
                if (res.Rows == null) { last = res; continue; }
                any = true;
                foreach (var item in res.Rows)
                {
                    string raw = DJ.Str(item, "name");
                    if (raw == null) continue;
                    string mid = raw.Replace("models/", "");
                    if (mid.Length == 0 || seen.Contains(mid)) continue;
                    bool? v = ChatCapabilityVerdict(item);
                    if (v.HasValue && !v.Value) continue;
                    if (!IsGeminiChatModel(mid)) continue;
                    seen.Add(mid);
                    entries.Add(new KeyValuePair<LiveModel, double>(new LiveModel(mid, DJ.Str(item, "displayName") ?? AIConfig.FormatModelName(mid), LiveBadge("gemini", mid, false)) { Provider = "gemini" }, Created(item)));
                }
            }
            if (!any) return last != null && last.MissingEndpoint ? ModelListOutcome.NoListEndpoint() : ModelListOutcome.Failed(last != null ? last.Error : "Request failed");
            if (entries.Count == 0) return ModelListOutcome.Failed("Provider returned no chat models");
            return ModelListOutcome.Live(NewestFirst(entries), null);
        }

        /// <summary>Ollama's native /api/tags for custom endpoints whose /v1/models is empty or missing.</summary>
        static async Task<List<Dictionary<string, object>>> OllamaTags(string baseUrl, Dictionary<string, string> headers)
        {
            string b = baseUrl.TrimEnd('/');
            if (b.EndsWith("/v1", StringComparison.OrdinalIgnoreCase)) b = b.Substring(0, b.Length - 3);
            var res = await FetchRows(b + "/api/tags", headers, 6, "none");
            var rows = new List<Dictionary<string, object>>();
            if (res.Rows != null)
                foreach (var r in res.Rows)
                {
                    string n = DJ.Str(r, "name") ?? DJ.Str(r, "model");
                    if (!string.IsNullOrEmpty(n)) rows.Add(new Dictionary<string, object> { { "id", n } });
                }
            return rows;
        }

        // ── filters, badges, ordering (AIModelCatalog) ──────────────────────────

        public static readonly HashSet<string> LegacyStale = new HashSet<string>
        {
            "gemini-2.0-flash", "gemini-1.5-flash", "gemini-1.5-pro", "claude-3-5-sonnet", "claude-3-7-sonnet",
            "claude-3-5-sonnet-20241022", "claude-3-7-sonnet-20250219", "typhoon-v2.1-12b-instruct", "typhoon-v2-70b-instruct",
            "typhoon-v2-r1-70b-preview", "typhoon-v2-8b-instruct"
        };
        static readonly HashSet<string> NonChatTokens = new HashSet<string> { "embed", "embedding", "embeddings", "moderation", "tts", "whisper", "transcribe", "transcription", "dall", "ocr", "asr", "rerank", "reranker", "diarize" };

        public static HashSet<string> NameTokens(string id) { return new HashSet<string>(Regex.Split((id ?? "").ToLowerInvariant(), @"[^\p{L}\p{N}]+").Where(s => s.Length > 0)); }
        public static bool IsChatModel(string id) { return !NameTokens(id).Overlaps(NonChatTokens); }

        public static bool IsOpenAIChatModel(string id)
        {
            string l = (id ?? "").ToLowerInvariant();
            if (Regex.IsMatch(l, "^(dall-e|whisper|tts|text-embedding|omni-moderation|text-moderation|babbage|davinci|gpt-image|chatgpt-image|sora)")) return false;
            if (l.Contains("computer-use") || l.Contains("-codex") || l.StartsWith("codex-") || l == "o1-pro" || l == "o3-pro" || l == "gpt-5-pro") return false;
            var t = NameTokens(l);
            if (t.Contains("realtime") || t.Contains("transcribe")) return false;
            return IsChatModel(l);
        }

        public static bool IsGeminiChatModel(string id)
        {
            string l = (id ?? "").ToLowerInvariant();
            if (NameTokens(l).Overlaps(new[] { "tts", "image", "embedding", "embed", "lyria", "veo", "imagen", "antigravity", "aqa" })) return false;
            return !(l.Contains("computer-use") || l.Contains("deep-research") || l.Contains("native-audio"));
        }

        /// <summary>Capability data from the API itself: true = chat, false = not, null = the API says nothing.</summary>
        public static bool? ChatCapabilityVerdict(Dictionary<string, object> item)
        {
            var methods = DJ.Arr(item, "supportedGenerationMethods");
            if (methods != null) return methods.Cast<object>().Any(o => Convert.ToString(o) == "generateContent");
            var arch = DJ.Child(item, "architecture");
            if (arch != null)
            {
                var output = DJ.Arr(arch, "output_modalities");
                if (output != null)
                {
                    var input = DJ.Arr(arch, "input_modalities");
                    bool inText = input == null || input.Cast<object>().Any(o => Convert.ToString(o) == "text");
                    return output.Cast<object>().Any(o => Convert.ToString(o) == "text") && inText;
                }
                string modality = DJ.Str(arch, "modality");
                if (modality != null && modality.Contains("->"))
                {
                    int i = modality.IndexOf("->", StringComparison.Ordinal);
                    return modality.Substring(i + 2).Contains("text") && modality.Substring(0, i).Contains("text");
                }
            }
            var caps = DJ.Child(item, "capabilities");
            if (caps != null)
            {
                object v;
                if (caps.TryGetValue("completion_chat", out v) && v is bool) return (bool)v;
                string type = DJ.Str(caps, "type");
                if (type != null) return type.ToLowerInvariant() == "chat";
                if (caps.TryGetValue("chat", out v) && v is bool) return (bool)v;
            }
            string ty = DJ.Str(item, "type");
            if (ty != null)
            {
                ty = ty.ToLowerInvariant();
                if (ty == "chat" || ty == "language" || ty == "code") return true;
                if (new[] { "embedding", "embeddings", "image", "moderation", "rerank", "audio", "transcribe", "video", "tts", "stt" }.Contains(ty)) return false;
            }
            object act;
            if (item.TryGetValue("active", out act) && act is bool && !(bool)act) return false;
            return null;
        }

        public static string LiveBadge(string providerId, string modelId, bool hasCustomBase)
        {
            if (hasCustomBase) return providerId == "openai" || providerId == "anthropic" ? "CUSTOM URL" : "TUNNEL / URL";
            string l = (modelId ?? "").ToLowerInvariant();
            switch (providerId)
            {
                case "openai":
                    if (l.Contains("reason") || Regex.IsMatch(l, "^o[0-9]")) return "REASONING";
                    if (l.Contains("codex")) return "AGENT";
                    if (l.Contains("mini") || l.Contains("flash") || l.Contains("nano") || l.Contains("luna")) return "FAST";
                    if (l.Contains("astra") || l.Contains("sol") || l.Contains("pro") || l.Contains("plus") || l.Contains("max")) return "FLAGSHIP";
                    if (l.Contains("preview") || l.Contains("exp")) return "PREVIEW";
                    return "CHAT";
                case "anthropic":
                    if (l.Contains("opus")) return "REASONING";
                    if (l.Contains("sonnet")) return "AGENT";
                    if (l.Contains("haiku")) return "FAST";
                    return "CLAUDE";
                case "gemini":
                    if (l.Contains("argon")) return "FLAGSHIP";
                    if (l.Contains("thinking")) return "THINKING";
                    if (l.Contains("pro")) return "PRO";
                    if (l.Contains("flash")) return "FAST";
                    return "GEMINI";
                case "deepseek":
                    if (l.Contains("reasoner") || l.Contains("r1")) return "REASONING";
                    if (l.Contains("pro")) return "FLAGSHIP";
                    if (l.Contains("flash")) return "FAST";
                    return "CHAT";
                case "grok":
                    if (l.Contains("mini")) return "FAST";
                    if (l.Contains("reason") || l.Contains("think")) return "REASONING";
                    return "GROK";
                case "groq":
                    if (l.Contains("deepseek")) return "REASONING";
                    if (l.Contains("llama")) return "LLAMA";
                    return "FAST";
                case "qwen": return l.Contains("coder") ? "CODE" : "QWEN";
                case "copilot":
                    if (l.Contains("sonnet")) return "AGENT";
                    if (l.Contains("o3") || l.Contains("o1")) return "REASONING";
                    return "COPILOT";
                case "typhoon": return "THAI";
                default:
                    if (l.Contains("code") || l.Contains("devstral")) return "CODE";
                    if (l.Contains("reason") || l.Contains("r1") || l.Contains("thinking")) return "REASONING";
                    if (l.Contains("flash") || l.Contains("mini") || l.Contains("8b") || l.Contains("small")) return "FAST";
                    return (providerId ?? "").ToUpperInvariant();
            }
        }

        /// <summary>`created` (Unix s / ms) or `created_at` (ISO 8601) as Unix seconds, 0 when absent.</summary>
        public static double Created(Dictionary<string, object> item)
        {
            foreach (var k in new[] { "created", "created_at", "createdAt" })
            {
                object v;
                if (!item.TryGetValue(k, out v) || v == null) continue;
                if (v is string)
                {
                    DateTime dt;
                    if (DateTime.TryParse((string)v, CultureInfo.InvariantCulture, DateTimeStyles.AdjustToUniversal | DateTimeStyles.AssumeUniversal, out dt))
                        return (dt - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds;
                    double dv;
                    if (double.TryParse((string)v, NumberStyles.Float, CultureInfo.InvariantCulture, out dv) && dv > 0) return dv > 100000000000 ? dv / 1000 : dv;
                    continue;
                }
                try { double d = Convert.ToDouble(v, CultureInfo.InvariantCulture); if (d > 0) return d > 100000000000 ? d / 1000 : d; } catch { }
            }
            return 0;
        }

        /// <summary>Newest first by the API's own timestamp; undated lists fall back to version-aware id order.</summary>
        static List<LiveModel> NewestFirst(List<KeyValuePair<LiveModel, double>> entries)
        {
            return entries.OrderByDescending(e => e.Value).ThenByDescending(e => e.Key.Id, NaturalComparer.Instance).Select(e => e.Key).ToList();
        }

        class NaturalComparer : IComparer<string>
        {
            public static readonly NaturalComparer Instance = new NaturalComparer();
            public int Compare(string a, string b)
            {
                var ra = Regex.Split(a ?? "", @"(\d+)"); var rb = Regex.Split(b ?? "", @"(\d+)");
                for (int i = 0; i < Math.Min(ra.Length, rb.Length); i++)
                {
                    long na, nb;
                    int c = long.TryParse(ra[i], out na) && long.TryParse(rb[i], out nb) ? na.CompareTo(nb) : string.CompareOrdinal(ra[i], rb[i]);
                    if (c != 0) return c;
                }
                return ra.Length.CompareTo(rb.Length);
            }
        }

        /// <summary>Strips anything that looks like a credential (SubscriptionHealthProbe.redact).</summary>
        public static string Redact(string text)
        {
            string o = text ?? "";
            foreach (var p in new[] { @"sk-[A-Za-z0-9_\-]{12,}", @"tm_[A-Za-z0-9_\-]{12,}", @"AIza[0-9A-Za-z_\-]{20,}", @"eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{5,}",
                @"Bearer\s+[A-Za-z0-9._\-]{12,}", @"[A-Za-z0-9]{24,}\.[A-Za-z0-9]{8,}", @"__Secure-[A-Za-z0-9_.\-]+=[^;\s]+", @"1//[A-Za-z0-9_\-]{20,}", @"ya29\.[A-Za-z0-9_\-]{20,}", @"gh[opsu]_[A-Za-z0-9]{20,}" })
                o = Regex.Replace(o, p, "‹redacted›");
            return o.Length > 300 ? o.Substring(0, 300) : o;
        }

        // ── persistence (lists and status only; never credentials) ──────────────

        static string DiskPath { get { return Path.Combine(Defaults.Dir, "model-catalog.v1.json"); } }

        static void EnsureLoaded()
        {
            lock (Gate)
            {
                if (_loaded) return;
                _loaded = true;
                if (!Persist) return;
                try
                {
                    if (!File.Exists(DiskPath)) return;
                    var o = DJ.Obj(Defaults.ReadShared(DiskPath));
                    var lists = DJ.Child(o, "lists");
                    if (lists == null) return;
                    foreach (var kv in lists)
                    {
                        var entry = kv.Value as Dictionary<string, object>;
                        var arr = DJ.Arr(entry, "models");
                        if (arr == null) continue;
                        var models = new List<LiveModel>();
                        foreach (var m in arr)
                        {
                            var d = m as Dictionary<string, object>;
                            if (d == null || string.IsNullOrEmpty(DJ.Str(d, "id"))) continue;
                            models.Add(new LiveModel { Id = DJ.Str(d, "id"), Name = DJ.Str(d, "name") ?? DJ.Str(d, "id"), Badge = DJ.Str(d, "badge") ?? "", Description = DJ.Str(d, "description"), Provider = DJ.Str(d, "provider"), RemainingFraction = DJ.Num(d, "remaining") });
                        }
                        if (models.Count == 0) continue;
                        _live[kv.Key] = models;
                        var st = StatusLocked(kv.Key);
                        st.State = "live";
                        st.Source = DJ.Str(entry, "source");
                        var at = DJ.Num(entry, "fetchedAt");
                        if (at.HasValue) st.LastSuccess = new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc).AddSeconds(at.Value);
                    }
                }
                catch { }
            }
        }

        static void SaveDisk()
        {
            if (!Persist) return;
            try
            {
                var lists = new Dictionary<string, object>();
                lock (Gate)
                    foreach (var kv in _live)
                    {
                        var st = StatusLocked(kv.Key);
                        lists[kv.Key] = new Dictionary<string, object>
                        {
                            { "source", st.Source },
                            { "fetchedAt", st.LastSuccess.HasValue ? (st.LastSuccess.Value - new DateTime(1970, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalSeconds : 0 },
                            { "models", kv.Value.Select(m => new Dictionary<string, object> { { "id", m.Id }, { "name", m.Name }, { "badge", m.Badge }, { "description", m.Description }, { "provider", m.Provider }, { "remaining", m.RemainingFraction } }).ToList() }
                        };
                    }
                Defaults.WriteAtomic(DiskPath, DJ.Ser(new Dictionary<string, object> { { "lists", lists } }));
            }
            catch { }
        }

        /// <summary>Test hook: forget every list and status.</summary>
        public static void ResetForTests()
        {
            lock (Gate) { _live.Clear(); _status.Clear(); _gen.Clear(); _applied.Clear(); _inflight.Clear(); _running.Clear(); _pendingForced.Clear(); _pickerAt.Clear(); _loaded = true; }
        }
    }
}
