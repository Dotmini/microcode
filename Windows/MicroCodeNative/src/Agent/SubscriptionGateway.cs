// Local subscription gateway (port of LocalSubscriptionGatewayService.swift, hardened per spec §4.3): an OpenAI-compatible
// `/v1/chat/completions` + `/v1/models` + `/health` on 127.0.0.1 (random port), backed by the user's subscriptions, so the
// agent loop and local CLI / ACP agents speak one dialect while the gateway talks Google Code Assist (v1internal) or the
// ChatGPT Codex Responses backend upstream.
//   • every request needs the per-launch token (Authorization: Bearer … or x-api-key); there is no CORS at all and any
//     request carrying an Origin header (a browser page) is refused; Host must be a loopback name (DNS rebinding);
//   • bodies are capped at 8 MB; secrets never appear in URLs, argv or logs.
// /sub/<provider>/v1/… selects a subscription explicitly; plain /v1/… uses the active one.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using MicroCode.Core;

namespace MicroCode.Views
{
    public static class SubscriptionGateway
    {
        const int MaxBody = 8 * 1024 * 1024;
        static readonly object Gate = new object();
        static TcpListener _listener;
        public static int Port;
        public static string Token;
        public static string Error;
        public static int RoutedRequests;

        // Gemini attaches a thoughtSignature to functionCall parts; it must come back with that call in later turns.
        static readonly Dictionary<string, string> _sigs = new Dictionary<string, string>();
        static readonly Queue<string> _sigOrder = new Queue<string>();

        public static bool Running { get { return _listener != null; } }

        public static bool EnsureStarted()
        {
            lock (Gate)
            {
                if (_listener != null) return true;
                try
                {
                    var bytes = new byte[32];
                    using (var rng = new RNGCryptoServiceProvider()) rng.GetBytes(bytes);
                    Token = "mcgw-" + BitConverter.ToString(bytes).Replace("-", "").ToLowerInvariant();
                    var l = new TcpListener(IPAddress.Loopback, 0); // loopback only, never reachable from the LAN
                    l.Start();
                    Port = ((IPEndPoint)l.LocalEndpoint).Port;
                    _listener = l;
                    Error = null;
                    Task.Run(() => AcceptLoop(l));
                    return true;
                }
                catch (Exception ex) { Error = ex.Message; return false; }
            }
        }

        public static void Stop() { lock (Gate) { if (_listener != null) try { _listener.Stop(); } catch { } _listener = null; } }

        public static string BaseUrlFor(string provider) { return "http://127.0.0.1:" + Port + "/sub/" + provider + "/v1"; }

        static void RememberSig(string id, string sig)
        {
            if (string.IsNullOrEmpty(id) || string.IsNullOrEmpty(sig)) return;
            lock (_sigs)
            {
                if (!_sigs.ContainsKey(id)) _sigOrder.Enqueue(id);
                _sigs[id] = sig;
                while (_sigOrder.Count > 4096) _sigs.Remove(_sigOrder.Dequeue());
            }
        }
        public static string SigFor(string id) { lock (_sigs) { string s; return id != null && _sigs.TryGetValue(id, out s) ? s : null; } }

        static async Task AcceptLoop(TcpListener l)
        {
            while (true)
            {
                TcpClient c;
                try { c = await l.AcceptTcpClientAsync(); } catch { return; }
                var _ = Task.Run(() => Handle(c));
            }
        }

        class Request { public string Method, Path; public Dictionary<string, string> Headers; public byte[] Body; }

        public class GatewayError : Exception { public int Status; public GatewayError(int status, string message) : base(message) { Status = status; } }

        static bool LoopbackHost(string hostHeader)
        {
            string raw = (hostHeader ?? "").Trim().ToLowerInvariant();
            if (raw.Length == 0) return false;
            string host = raw.StartsWith("[") ? raw.Substring(1).Split(']')[0] : raw.Split(':')[0];
            return host == "localhost" || host == "127.0.0.1" || host == "::1";
        }

        static bool TokenOk(Dictionary<string, string> h)
        {
            string presented = null, v;
            if (h.TryGetValue("Authorization", out v) && v.StartsWith("Bearer ", StringComparison.OrdinalIgnoreCase)) presented = v.Substring(7).Trim();
            else if (h.TryGetValue("x-api-key", out v)) presented = v.Trim();
            if (presented == null || Token == null) return false;
            var a = Encoding.UTF8.GetBytes(presented); var b = Encoding.UTF8.GetBytes(Token);
            int diff = a.Length ^ b.Length;
            for (int i = 0; i < Math.Min(a.Length, b.Length); i++) diff |= a[i] ^ b[i];
            return diff == 0;
        }

        static async Task<Request> ReadRequest(TcpClient c, NetworkStream ns)
        {
            var buf = new MemoryStream();
            var tmp = new byte[16384];
            int headerEnd = -1;
            using (var readCts = new CancellationTokenSource(15000))
            using (readCts.Token.Register(() => { try { c.Close(); } catch { } }))
            {
                while (headerEnd < 0 && buf.Length < 65536)
                {
                    int n = await ns.ReadAsync(tmp, 0, tmp.Length, readCts.Token);
                    if (n <= 0) return null;
                    buf.Write(tmp, 0, n);
                    headerEnd = FindHeaderEnd(buf.GetBuffer(), (int)buf.Length);
                }
                if (headerEnd < 0) throw new GatewayError(431, "Request headers too large");
                var all = buf.ToArray();
                var lines = Encoding.ASCII.GetString(all, 0, headerEnd).Split(new[] { "\r\n" }, StringSplitOptions.None);
                var first = lines[0].Split(' ');
                if (first.Length < 2) return null;
                var h = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                foreach (var line in lines.Skip(1)) { int i = line.IndexOf(':'); if (i > 0) h[line.Substring(0, i).Trim()] = line.Substring(i + 1).Trim(); }
                var req = new Request { Method = first[0].ToUpperInvariant(), Path = first[1], Headers = h };
                string te; if (h.TryGetValue("Transfer-Encoding", out te) && te.ToLowerInvariant().Contains("chunked")) throw new GatewayError(411, "Send the body with Content-Length");
                int len = 0; string cl; if (h.TryGetValue("Content-Length", out cl)) int.TryParse(cl, out len);
                if (len < 0 || len > MaxBody) throw new GatewayError(413, "Request body exceeds 8MB limit");
                var body = new MemoryStream();
                int have = all.Length - (headerEnd + 4);
                if (have > 0) body.Write(all, headerEnd + 4, Math.Min(have, len));
                while (body.Length < len)
                {
                    int n = await ns.ReadAsync(tmp, 0, (int)Math.Min(tmp.Length, len - body.Length), readCts.Token);
                    if (n <= 0) break;
                    body.Write(tmp, 0, n);
                }
                req.Body = body.ToArray();
                return req;
            }
        }

        static int FindHeaderEnd(byte[] b, int n) { for (int i = 3; i < n; i++) if (b[i - 3] == 13 && b[i - 2] == 10 && b[i - 1] == 13 && b[i] == 10) return i - 3; return -1; }

        static async Task WriteJson(Stream s, int status, object payload)
        {
            byte[] body = Encoding.UTF8.GetBytes(DJ.Ser(payload));
            string head = "HTTP/1.1 " + status + " " + Reason(status) + "\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: " + body.Length + "\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n";
            var hb = Encoding.ASCII.GetBytes(head);
            await s.WriteAsync(hb, 0, hb.Length);
            await s.WriteAsync(body, 0, body.Length);
            await s.FlushAsync();
        }

        static object ErrorBody(string message) { return new Dictionary<string, object> { { "error", new Dictionary<string, object> { { "message", message }, { "type", "subscription_gateway_error" } } } }; }

        static string Reason(int s)
        {
            switch (s)
            {
                case 200: return "OK"; case 400: return "Bad Request"; case 401: return "Unauthorized"; case 403: return "Forbidden"; case 404: return "Not Found";
                case 405: return "Method Not Allowed"; case 411: return "Length Required"; case 413: return "Payload Too Large"; case 429: return "Too Many Requests";
                case 431: return "Request Header Fields Too Large"; case 502: return "Bad Gateway"; case 503: return "Service Unavailable"; default: return "Error";
            }
        }

        static async Task Handle(TcpClient c)
        {
            using (c)
            {
                NetworkStream ns = null;
                try
                {
                    ns = c.GetStream();
                    Request req = null;
                    GatewayError readError = null;
                    try { req = await ReadRequest(c, ns); }
                    catch (GatewayError ge) { readError = ge; }
                    if (readError != null) { await WriteJson(ns, readError.Status, ErrorBody(readError.Message)); return; }
                    if (req == null) return;
                    if (!LoopbackHost(DictGet(req.Headers, "Host"))) { await WriteJson(ns, 403, ErrorBody("Host not allowed")); return; }
                    if (req.Headers.ContainsKey("Origin")) { await WriteJson(ns, 403, ErrorBody("Browser requests are not allowed")); return; }
                    if (!TokenOk(req.Headers)) { await WriteJson(ns, 401, ErrorBody("Missing or invalid gateway token")); return; }
                    string path = req.Path.Split('?')[0];
                    string provider = Subscription.Active;
                    if (path.StartsWith("/sub/"))
                    {
                        int slash = path.IndexOf('/', 5);
                        if (slash < 0) { await WriteJson(ns, 404, ErrorBody("Not found")); return; }
                        provider = path.Substring(5, slash - 5);
                        path = path.Substring(slash);
                        if (!Subscription.Providers.Any(p => p.Id == provider)) { await WriteJson(ns, 404, ErrorBody("Unknown subscription " + provider)); return; }
                    }
                    if (path == "/health" || path == "/v1/health")
                    {
                        await WriteJson(ns, 200, new Dictionary<string, object> { { "status", "ok" }, { "provider", provider }, { "connected", Subscription.IsConnected(provider) } });
                        return;
                    }
                    if (path == "/v1/models")
                    {
                        if (req.Method != "GET") { await WriteJson(ns, 405, ErrorBody("Use GET")); return; }
                        var data = ModelCatalog.Models("sub:" + provider).Select(m => (object)new Dictionary<string, object> { { "id", m.Id }, { "object", "model" }, { "owned_by", provider }, { "created", 0 }, { "name", m.Name } }).ToList();
                        await WriteJson(ns, 200, new Dictionary<string, object> { { "object", "list" }, { "data", data } });
                        return;
                    }
                    if (path != "/v1/chat/completions") { await WriteJson(ns, 404, ErrorBody("Not found")); return; }
                    if (req.Method != "POST") { await WriteJson(ns, 405, ErrorBody("Use POST")); return; }
                    var body = DJ.Obj(Encoding.UTF8.GetString(req.Body));
                    if (body == null) { await WriteJson(ns, 400, ErrorBody("Body is not JSON")); return; }
                    Interlocked.Increment(ref RoutedRequests);
                    object st; bool stream = body.TryGetValue("stream", out st) && st is bool && (bool)st;
                    await Complete(provider, body, stream, ns);
                }
                catch (Exception) { }
            }
        }

        static string DictGet(Dictionary<string, string> d, string k) { string v; return d.TryGetValue(k, out v) ? v : null; }

        // ── output sinks: OpenAI SSE chunks, or one aggregated chat.completion ──

        public abstract class Sink
        {
            public abstract Task Text(string t);
            public abstract Task Reasoning(string t);
            public abstract Task ToolCall(string id, string name, string argsJson);
            public abstract Task Finish(int? inTok, int? outTok);
            public abstract Task Fail(int status, string message);
            public bool Started;
            public int Calls;
        }

        public class SseSink : Sink
        {
            readonly Stream _s; readonly string _model, _id; readonly long _created;
            public SseSink(Stream s, string model) { _s = s; _model = model; _id = "chatcmpl-" + Guid.NewGuid().ToString("N").Substring(0, 24); _created = (long)DotminiNet.UnixNow(); }
            async Task Head()
            {
                if (Started) return;
                Started = true;
                var hb = Encoding.ASCII.GetBytes("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream; charset=utf-8\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n");
                await _s.WriteAsync(hb, 0, hb.Length);
                await Chunk(new Dictionary<string, object> { { "role", "assistant" }, { "content", "" } }, null, null);
            }
            async Task Chunk(Dictionary<string, object> delta, string finish, Dictionary<string, object> usage)
            {
                var o = new Dictionary<string, object> { { "id", _id }, { "object", "chat.completion.chunk" }, { "created", _created }, { "model", _model } };
                o["choices"] = delta == null ? new List<object>() : new List<object> { new Dictionary<string, object> { { "index", 0 }, { "delta", delta }, { "finish_reason", finish } } };
                if (usage != null) o["usage"] = usage;
                await Raw("data: " + DJ.Ser(o) + "\n\n");
            }
            async Task Raw(string s) { var b = Encoding.UTF8.GetBytes(s); await _s.WriteAsync(b, 0, b.Length); await _s.FlushAsync(); }
            public override async Task Text(string t) { await Head(); await Chunk(new Dictionary<string, object> { { "content", t } }, null, null); }
            public override async Task Reasoning(string t) { await Head(); await Chunk(new Dictionary<string, object> { { "reasoning_content", t } }, null, null); }
            public override async Task ToolCall(string id, string name, string argsJson)
            {
                await Head();
                var tc = new Dictionary<string, object> { { "index", Calls++ }, { "id", id }, { "type", "function" }, { "function", new Dictionary<string, object> { { "name", name }, { "arguments", argsJson } } } };
                await Chunk(new Dictionary<string, object> { { "tool_calls", new List<object> { tc } } }, null, null);
            }
            public override async Task Finish(int? inTok, int? outTok)
            {
                await Head();
                await Chunk(new Dictionary<string, object>(), Calls > 0 ? "tool_calls" : "stop", null);
                if (inTok.HasValue || outTok.HasValue)
                    await Chunk(null, null, new Dictionary<string, object> { { "prompt_tokens", inTok ?? 0 }, { "completion_tokens", outTok ?? 0 }, { "total_tokens", (inTok ?? 0) + (outTok ?? 0) } });
                await Raw("data: [DONE]\n\n");
            }
            public override async Task Fail(int status, string message)
            {
                if (!Started) { Started = true; await WriteJson(_s, status, ErrorBody(message)); return; }
                await Raw("data: " + DJ.Ser(new Dictionary<string, object> { { "error", new Dictionary<string, object> { { "message", message }, { "code", status } } } }) + "\n\n");
            }
        }

        public class CollectSink : Sink
        {
            public readonly StringBuilder TextOut = new StringBuilder(), ReasoningOut = new StringBuilder();
            public readonly List<object> ToolCalls = new List<object>();
            public int? InTok, OutTok;
            public int FailStatus; public string FailMessage; public bool Done;
            public override Task Text(string t) { Started = true; TextOut.Append(t); return Task.FromResult(0); }
            public override Task Reasoning(string t) { Started = true; ReasoningOut.Append(t); return Task.FromResult(0); }
            public override Task ToolCall(string id, string name, string argsJson)
            {
                Started = true; Calls++;
                ToolCalls.Add(new Dictionary<string, object> { { "id", id }, { "type", "function" }, { "function", new Dictionary<string, object> { { "name", name }, { "arguments", argsJson } } } });
                return Task.FromResult(0);
            }
            public override Task Finish(int? i, int? o) { InTok = i; OutTok = o; Done = true; return Task.FromResult(0); }
            public override Task Fail(int status, string message) { FailStatus = status; FailMessage = message; return Task.FromResult(0); }
        }

        static async Task Complete(string provider, Dictionary<string, object> body, bool stream, Stream ns)
        {
            string model = DJ.Str(body, "model") ?? Subscription.ModelFor(provider);
            Sink sink = stream ? (Sink)new SseSink(ns, model) : new CollectSink();
            int failStatus = 0; string failMessage = null;
            try { await Run(provider, body, sink, CancellationToken.None); }
            catch (GatewayError ge) { failStatus = ge.Status; failMessage = ge.Message; }
            catch (AIException ae) { failStatus = ae.Status >= 400 ? ae.Status : 502; failMessage = ae.Message; }
            catch (Exception ex) { failStatus = 502; failMessage = ModelCatalog.Redact(ex.GetBaseException().Message); }
            if (failStatus != 0) await sink.Fail(failStatus, failMessage);
            var col = sink as CollectSink;
            if (col == null) return;
            if (col.FailStatus != 0) { await WriteJson(ns, col.FailStatus, ErrorBody(col.FailMessage)); return; }
            var msg = new Dictionary<string, object> { { "role", "assistant" }, { "content", col.TextOut.Length > 0 || col.ToolCalls.Count == 0 ? (object)col.TextOut.ToString() : null } };
            if (col.ToolCalls.Count > 0) msg["tool_calls"] = col.ToolCalls;
            if (col.ReasoningOut.Length > 0) msg["reasoning_content"] = col.ReasoningOut.ToString();
            var resp = new Dictionary<string, object>
            {
                { "id", "chatcmpl-" + Guid.NewGuid().ToString("N").Substring(0, 24) }, { "object", "chat.completion" }, { "created", (long)DotminiNet.UnixNow() }, { "model", model },
                { "choices", new List<object> { new Dictionary<string, object> { { "index", 0 }, { "message", msg }, { "finish_reason", col.ToolCalls.Count > 0 ? "tool_calls" : "stop" } } } }
            };
            if (col.InTok.HasValue || col.OutTok.HasValue) resp["usage"] = new Dictionary<string, object> { { "prompt_tokens", col.InTok ?? 0 }, { "completion_tokens", col.OutTok ?? 0 } };
            await WriteJson(ns, 200, resp);
        }

        /// <summary>Runs one chat completion for a subscription into a sink (also used directly by tests and in-process callers).</summary>
        public static Task Run(string provider, Dictionary<string, object> body, Sink sink, CancellationToken ct)
        {
            string tok = Subscription.Token(provider) ?? "";
            if (provider == "gemini" || (provider == "claude" && tok.StartsWith("codeassist_oauth:"))) return RunCodeAssist(tok, body, sink, ct);
            if (provider == "chatgpt" && !tok.StartsWith("sk-")) return RunCodex(tok, body, sink, ct);
            return RunPassthrough(provider, body, sink, ct);
        }

        // ── Google Code Assist ──────────────────────────────────────────────────

        static async Task RunCodeAssist(string tok, Dictionary<string, object> chat, Sink sink, CancellationToken ct)
        {
            var s = await CodeAssist.ResolveSession(tok);
            string model = CodeAssist.ResolveModelId(DJ.Str(chat, "model"), s.Kind);
            var tried = new HashSet<string>();
            bool authRetried = false;
            for (int attempt = 0; attempt < 12; attempt++)
            {
                tried.Add(model);
                var outer = CodeAssist.BuildRequest(chat, s.Kind, s.ProjectId, model, SigFor);
                var req = new HttpRequestMessage(HttpMethod.Post, "https://" + CodeAssist.Host(s.Kind) + "/v1internal:streamGenerateContent?alt=sse") { Content = DJ.Body(outer) };
                req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", s.AccessToken);
                req.Headers.TryAddWithoutValidation("User-Agent", CodeAssist.UserAgent(s.Kind));
                using (req)
                using (var resp = await CodeAssist.Http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct))
                {
                    int code = (int)resp.StatusCode;
                    if (code == 200) { await ReadCodeAssist(resp, sink, ct); return; }
                    string err = await Preview(resp);
                    if (code == 401 || code == 403)
                    {
                        CodeAssist.Invalidate();
                        if (!authRetried)
                        {
                            authRetried = true;
                            s = await CodeAssist.ResolveSession(tok);
                            continue;
                        }
                        throw new GatewayError(code, "Google Code Assist session unauthorized or tier ineligible (HTTP " + code + "). Re-run the `gemini` / `agy` login on this PC, or add a Direct Gemini API key.");
                    }
                    if (code == 429 || code == 503 || code == 404)
                    {
                        string next = CodeAssist.NextFallback(model, s.Kind);
                        if (next != null && !tried.Contains(next))
                        {
                            if (code == 429) await Task.Delay(800, ct);
                            model = next;
                            continue;
                        }
                    }
                    throw new GatewayError(code, "CodeAssist error (" + code + "): " + ModelCatalog.Redact(err.Length > 240 ? err.Substring(0, 240) : err));
                }
            }
            throw new GatewayError(503, "CodeAssist model pool exhausted");
        }

        static async Task<string> Preview(HttpResponseMessage resp)
        {
            try { string t = await resp.Content.ReadAsStringAsync(); string d = DJ.ErrorText(t); return d.Length > 0 ? d : (t.Length > 500 ? t.Substring(0, 500) : t); }
            catch { return ""; }
        }

        /// <summary>One Code Assist SSE stream → sink events (thought parts become reasoning; functionCall keeps its thoughtSignature).</summary>
        public static async Task ReadCodeAssistStream(TextReader r, Sink sink, CancellationToken ct)
        {
            Dictionary<string, object> usage = null;
            string line;
            while ((line = await r.ReadLineAsync()) != null)
            {
                ct.ThrowIfCancellationRequested();
                if (!line.StartsWith("data:")) continue;
                var outer = DJ.Obj(line.Substring(5).Trim());
                if (outer == null) continue;
                var json = DJ.Child(outer, "response") ?? outer;
                var u = DJ.Child(json, "usageMetadata");
                if (u != null) usage = u;
                var cands = DJ.Arr(json, "candidates");
                var first = cands != null && cands.Count > 0 ? cands[0] as Dictionary<string, object> : null;
                var parts = DJ.Arr(DJ.Child(first, "content"), "parts");
                if (parts == null) continue;
                foreach (var po in parts)
                {
                    var p = po as Dictionary<string, object>;
                    if (p == null) continue;
                    object th; bool thought = p.TryGetValue("thought", out th) && th is bool && (bool)th;
                    string text = DJ.Str(p, "text");
                    if (!string.IsNullOrEmpty(text)) { if (thought) await sink.Reasoning(text); else await sink.Text(text); }
                    var fc = DJ.Child(p, "functionCall");
                    string name = DJ.Str(fc, "name");
                    if (!string.IsNullOrEmpty(name))
                    {
                        string id = DJ.Str(fc, "id");
                        if (string.IsNullOrEmpty(id)) id = "call_" + Guid.NewGuid().ToString("N").Substring(0, 12);
                        RememberSig(id, DJ.Str(p, "thoughtSignature"));
                        await sink.ToolCall(id, name, DJ.Ser(DJ.Child(fc, "args") ?? new Dictionary<string, object>()));
                    }
                }
            }
            int? pin = null, pout = null;
            if (usage != null)
            {
                var a = DJ.Num(usage, "promptTokenCount"); var b = DJ.Num(usage, "candidatesTokenCount");
                if (a.HasValue) pin = (int)a.Value; if (b.HasValue) pout = (int)b.Value;
            }
            await sink.Finish(pin, pout);
        }

        static async Task ReadCodeAssist(HttpResponseMessage resp, Sink sink, CancellationToken ct)
        {
            using (var st = await resp.Content.ReadAsStreamAsync())
            using (var r = new StreamReader(st, Encoding.UTF8)) await ReadCodeAssistStream(r, sink, ct);
        }

        // ── ChatGPT Codex Responses ─────────────────────────────────────────────

        static async Task RunCodex(string tok, Dictionary<string, object> chat, Sink sink, CancellationToken ct)
        {
            var creds = await Codex.ResolveSession(tok, false) ?? Codex.Load(tok);
            if (creds == null || creds.AccessToken.Length == 0) throw new GatewayError(401, "No ChatGPT sign-in found. Run `codex login` on this PC.");
            string fallback = Codex.ResolveModel("", creds.DefaultModel);
            string model = Codex.ResolveModel(DJ.Str(chat, "model"), creds.DefaultModel);
            bool retriedAuth = false;
            for (int attempt = 0; attempt < 3; attempt++)
            {
                var req = new HttpRequestMessage(HttpMethod.Post, Codex.ResponsesUrl) { Content = DJ.Body(Codex.BuildRequest(chat, model)) };
                req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", creds.AccessToken);
                req.Headers.Accept.ParseAdd("text/event-stream");
                if (creds.AccountId.Length > 0) req.Headers.TryAddWithoutValidation("ChatGPT-Account-Id", creds.AccountId);
                req.Headers.TryAddWithoutValidation("User-Agent", "codex_cli_rs/0.1.0");
                using (req)
                using (var resp = await CodeAssist.Http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct))
                {
                    int code = (int)resp.StatusCode;
                    if (code == 200)
                    {
                        using (var st = await resp.Content.ReadAsStreamAsync())
                        using (var r = new StreamReader(st, Encoding.UTF8)) await ReadCodexStream(r, sink, ct);
                        return;
                    }
                    string err = await Preview(resp);
                    if (code == 401 && !retriedAuth)
                    {
                        retriedAuth = true;
                        var fresh = await Codex.ResolveSession(tok, true);
                        if (fresh != null && fresh.AccessToken.Length > 0 && fresh.AccessToken != creds.AccessToken) { creds = fresh; continue; }
                    }
                    if (code == 400 && model != fallback && (err.Contains("not supported") || err.Contains("model"))) { model = fallback; continue; }
                    throw new GatewayError(code, "ChatGPT Codex error (" + code + "): " + ModelCatalog.Redact(err.Length > 240 ? err.Substring(0, 240) : err));
                }
            }
            throw new GatewayError(502, "ChatGPT Codex request failed");
        }

        /// <summary>One Codex Responses SSE stream → sink events.</summary>
        public static async Task ReadCodexStream(TextReader r, Sink sink, CancellationToken ct)
        {
            int? pin = null, pout = null;
            string line;
            while ((line = await r.ReadLineAsync()) != null)
            {
                ct.ThrowIfCancellationRequested();
                if (!line.StartsWith("data:")) continue;
                string data = line.Substring(5).Trim();
                if (data.Length == 0 || data == "[DONE]") continue;
                var o = DJ.Obj(data);
                string type = DJ.Str(o, "type");
                if (type == null) continue;
                switch (type)
                {
                    case "response.reasoning_summary_text.delta":
                    case "response.reasoning_text.delta":
                    { string d = DJ.Str(o, "delta"); if (!string.IsNullOrEmpty(d)) await sink.Reasoning(d); break; }
                    case "response.output_text.delta":
                    { string d = DJ.Str(o, "delta"); if (!string.IsNullOrEmpty(d)) await sink.Text(d); break; }
                    case "response.output_item.done":
                    {
                        var item = DJ.Child(o, "item");
                        if (DJ.Str(item, "type") == "function_call" && !string.IsNullOrEmpty(DJ.Str(item, "name")))
                            await sink.ToolCall(DJ.Str(item, "call_id") ?? DJ.Str(item, "id") ?? Guid.NewGuid().ToString(), DJ.Str(item, "name"), DJ.Str(item, "arguments") ?? "{}");
                        break;
                    }
                    case "response.completed":
                    {
                        var u = DJ.Child(DJ.Child(o, "response"), "usage");
                        var a = DJ.Num(u, "input_tokens"); var b = DJ.Num(u, "output_tokens");
                        if (a.HasValue) pin = (int)a.Value; if (b.HasValue) pout = (int)b.Value;
                        break;
                    }
                    case "response.failed":
                    case "error":
                    {
                        string m = DJ.Str(DJ.Child(DJ.Child(o, "response"), "error"), "message") ?? DJ.Str(DJ.Child(o, "error"), "message") ?? DJ.Str(o, "message") ?? "ChatGPT Codex stream failed";
                        await sink.Fail(502, ModelCatalog.Redact(m));
                        return;
                    }
                }
            }
            await sink.Finish(pin, pout);
        }

        // ── other subscriptions: pass an OpenAI-format request straight to the provider ──

        static async Task RunPassthrough(string provider, Dictionary<string, object> chat, Sink sink, CancellationToken ct)
        {
            var ep = await Subscription.ResolveFor(provider, false);
            if (ep.Format != "openai" || ep.BaseUrl.StartsWith("http://127.0.0.1:" + Port + "/")) throw new GatewayError(400, Subscription.Info(provider).Name + " is not served through the OpenAI-compatible gateway.");
            var body = new Dictionary<string, object>(chat);
            body["model"] = DJ.Str(chat, "model") ?? ep.Model;
            body["stream"] = true;
            var req = new HttpRequestMessage(HttpMethod.Post, ep.BaseUrl.TrimEnd('/') + "/chat/completions") { Content = DJ.Body(body) };
            ep.Authorize(req, "Gateway");
            using (req)
            using (var resp = await CodeAssist.Http.SendAsync(req, HttpCompletionOption.ResponseHeadersRead, ct))
            {
                int code = (int)resp.StatusCode;
                if (code != 200) { string e = await Preview(resp); throw new GatewayError(code, ModelCatalog.Redact(e)); }
                using (var st = await resp.Content.ReadAsStreamAsync())
                using (var r = new StreamReader(st, Encoding.UTF8))
                {
                    var calls = new SortedDictionary<int, string[]>(); // index → id, name, args
                    int? pin = null, pout = null;
                    string line;
                    while ((line = await r.ReadLineAsync()) != null)
                    {
                        if (!line.StartsWith("data:")) continue;
                        string data = line.Substring(5).Trim();
                        if (data == "[DONE]") break;
                        var o = DJ.Obj(data);
                        if (o == null) continue;
                        var u = DJ.Child(o, "usage");
                        if (u != null) { var a = DJ.Num(u, "prompt_tokens"); var b = DJ.Num(u, "completion_tokens"); if (a.HasValue) pin = (int)a.Value; if (b.HasValue) pout = (int)b.Value; }
                        var ch = DJ.Arr(o, "choices");
                        var delta = ch != null && ch.Count > 0 ? DJ.Child(ch[0] as Dictionary<string, object>, "delta") : null;
                        if (delta == null) continue;
                        string c = DJ.Str(delta, "content"); if (!string.IsNullOrEmpty(c)) await sink.Text(c);
                        string rc = DJ.Str(delta, "reasoning_content") ?? DJ.Str(delta, "reasoning"); if (!string.IsNullOrEmpty(rc)) await sink.Reasoning(rc);
                        var tcs = DJ.Arr(delta, "tool_calls");
                        if (tcs == null) continue;
                        foreach (var tco in tcs.OfType<Dictionary<string, object>>())
                        {
                            int idx = (int)(DJ.Num(tco, "index") ?? calls.Count);
                            string[] acc;
                            if (!calls.TryGetValue(idx, out acc)) calls[idx] = acc = new[] { "", "", "" };
                            string id = DJ.Str(tco, "id"); if (!string.IsNullOrEmpty(id)) acc[0] = id;
                            var fn = DJ.Child(tco, "function");
                            string nm = DJ.Str(fn, "name"); if (!string.IsNullOrEmpty(nm) && acc[1].Length == 0) acc[1] = nm;
                            string ar = DJ.Str(fn, "arguments"); if (ar != null) acc[2] += ar;
                        }
                    }
                    foreach (var kv in calls) if (kv.Value[1].Length > 0) await sink.ToolCall(kv.Value[0].Length > 0 ? kv.Value[0] : "call_" + Guid.NewGuid().ToString("N").Substring(0, 12), kv.Value[1], kv.Value[2].Length > 0 ? kv.Value[2] : "{}");
                    await sink.Finish(pin, pout);
                }
            }
        }
    }
}
