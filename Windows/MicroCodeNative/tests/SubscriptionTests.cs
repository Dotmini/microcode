// Subscription mode, Enterprise mode, live model lists and the Credential Manager store (mirrors SubscriptionAuthManager,
// AIClient Google Code Assist / Codex, AIModelCatalog and EnterpriseAIAuthService). No network beyond loopback: every
// provider exchange is exercised through its parser or a local test server.
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using MicroCode.Core;
using MicroCode.Views;

static class SubscriptionTests
{
    static int _pass, _fail;
    static void Check(bool ok, string name) { Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name); if (ok) _pass++; else _fail++; }
    static Dictionary<string, object> J(string s) { return DJ.Obj(s); }
    static bool _credOk = true;

    [STAThread]
    static int Main()
    {
        string root = Path.Combine(Path.GetTempPath(), "mc-sub-" + Guid.NewGuid().ToString("N").Substring(0, 8));
        Directory.CreateDirectory(root);
        Defaults.UseDir(Path.Combine(root, "data"));
        CodeAssist.HomeOverride = Path.Combine(root, "home");
        Directory.CreateDirectory(CodeAssist.HomeOverride);
        CredentialStore.Prefix = "MicroCodeTest-" + Guid.NewGuid().ToString("N").Substring(0, 8) + "/";
        ModelCatalog.Persist = false;
        ModelCatalog.ResetForTests();
        int fetches = 0;
        ModelCatalog.Fetcher = k => { Interlocked.Increment(ref fetches); return Task.FromResult(ModelListOutcome.Failed("offline test")); };
        try
        {
            TestCredentialStore();
            TestByokKeysInCredentialManager(root);
            TestPagination();
            TestGenerationGuardAndBadges();
            TestRefreshThrottle();
            TestFetchRowsLoopback();
            TestCodeAssistLists();
            TestCodeAssistCandidates();
            TestCodeAssistRequest();
            TestCodeAssistStream();
            TestCodex();
            TestSubscriptionRoutes();
            TestEnterprise();
            TestGateway();
            TestRedactAndProbe();
        }
        catch (Exception ex) { Check(false, "unexpected exception: " + ex); }
        finally
        {
            foreach (var a in new[] { "unit.a", "unit.big", "byok.OPENAI_API_KEY", "byok.DEEPSEEK_API_KEY", "sub.deepseek", "sub.claude", "sub.gemini", Enterprise.CustomKeyAccount, Enterprise.DotminiKeyAccount })
                try { CredentialStore.Delete(a); } catch { }
            try { Directory.Delete(root, true); } catch { }
        }
        Console.WriteLine(_fail == 0 ? "ALL PASS (" + _pass + ")" : "FAILED " + _fail + " of " + (_pass + _fail));
        return _fail == 0 ? 0 : 1;
    }

    static void TestCredentialStore()
    {
        bool w = CredentialStore.Write("unit.a", "secret-value-1");
        if (!w && CredentialStore.LastError == 1312)
        {
            _credOk = false;
            Console.WriteLine("SKIP  Credential Manager has no logon session on this runner (error 1312)");
            return;
        }
        Check(w, "credential write");
        Check(CredentialStore.Read("unit.a") == "secret-value-1", "credential read back");
        string big = new string('x', 6000) + "END";
        Check(CredentialStore.Write("unit.big", big) && CredentialStore.Read("unit.big") == big, "value over one blob is chunked and reassembled");
        Check(CredentialStore.Write("unit.big", "short") && CredentialStore.Read("unit.big") == "short", "shorter overwrite drops stale chunks");
        CredentialStore.Delete("unit.a");
        Check(CredentialStore.Read("unit.a") == null, "delete removes the credential");
        Check(CredentialStore.Mask("sk-abcdefghijklmnop") == "sk-ab…mnop", "mask shows only the ends");
    }

    static void TestByokKeysInCredentialManager(string root)
    {
        if (!_credOk) return;
        AIConfig.SetKeyFor("openai", "  Bearer sk-test-1234567890abcdef ");
        Check(AIConfig.KeyFor("openai") == "sk-test-1234567890abcdef", "BYOK key stored and cleaned");
        Defaults.Flush();
        string sp = Path.Combine(Defaults.Dir, "settings.json");
        string settings = File.Exists(sp) ? File.ReadAllText(sp) : "";
        Check(!settings.Contains("sk-test-1234567890abcdef") && !settings.Contains("ai_key_openai"), "BYOK key is not in settings.json");
        Check(CredentialStore.Read("byok.OPENAI_API_KEY") == "sk-test-1234567890abcdef", "BYOK key under the spec account name");
        // migration of a DPAPI copy left by an earlier build
        Defaults.Set("ai_key_deepseek", Dpapi.Protect("sk-legacy-abcdef123456"));
        Check(AIConfig.KeyFor("deepseek") == "sk-legacy-abcdef123456", "legacy DPAPI key still readable");
        Check(Defaults.Str("ai_key_deepseek", null) == null && CredentialStore.Read("byok.DEEPSEEK_API_KEY") == "sk-legacy-abcdef123456", "legacy key moved to Credential Manager");
        AIConfig.SetKeyFor("deepseek", "");
        Check(AIConfig.KeyFor("deepseek") == null, "clearing a key deletes it");
    }

    static List<Dictionary<string, object>> Rows(params string[] ids) { return ids.Select(i => new Dictionary<string, object> { { "id", i } }).ToList(); }

    static void TestPagination()
    {
        var seen = new HashSet<string>();
        string u = "https://api.example.com/v1/models";
        Check(ModelCatalog.NextPageUrl(u, J("{\"next\":\"https://api.example.com/v1/models?page=2\"}"), Rows("a"), "openai", seen) == "https://api.example.com/v1/models?page=2", "same-origin absolute next is followed");
        Check(ModelCatalog.NextPageUrl(u, J("{\"next\":\"/v1/models?page=3\"}"), Rows("a"), "openai", seen) == "https://api.example.com/v1/models?page=3", "relative next resolves on the same origin");
        Check(ModelCatalog.NextPageUrl(u, J("{\"next\":\"https://evil.example.net/v1/models?page=2\"}"), Rows("a"), "openai", seen) == null, "next on another host is never followed");
        Check(ModelCatalog.NextPageUrl(u, J("{\"next\":\"http://api.example.com/v1/models?page=4\"}"), Rows("a"), "openai", seen) == null, "next that downgrades https to http is refused");
        Check(ModelCatalog.NextPageUrl(u, J("{\"next\":\"https://api.example.com:8443/v1/models?page=5\"}"), Rows("a"), "openai", seen) == null, "next on another port is refused");
        Check(ModelCatalog.NextPageUrl(u, J("{\"next\":\"https://api.example.com/v1/models?page=2\"}"), Rows("a"), "openai", seen) == null, "a repeated cursor stops paging");
        string after = ModelCatalog.NextPageUrl(u, J("{\"has_more\":true,\"last_id\":\"m9\"}"), Rows("m9"), "openai", new HashSet<string>());
        Check(after == "https://api.example.com/v1/models?after=m9", "has_more + last_id → after");
        Check((ModelCatalog.NextPageUrl("https://api.anthropic.com/v1/models?limit=1000", J("{\"has_more\":true,\"last_id\":\"c1\"}"), Rows("c1"), "anthropic", new HashSet<string>()) ?? "").EndsWith("limit=1000&after_id=c1"), "anthropic after_id");
        Check((ModelCatalog.NextPageUrl("https://g.example.com/v1beta/models?pageSize=1000", J("{\"nextPageToken\":\"tok\"}"), Rows("x"), "gemini", new HashSet<string>()) ?? "").EndsWith("pageSize=1000&pageToken=tok"), "gemini pageToken");
        Check(ModelCatalog.NextPageUrl(u, J("{\"has_more\":true}"), new List<Dictionary<string, object>>(), "openai", new HashSet<string>()) == null, "empty page stops");
    }

    static void TestGenerationGuardAndBadges()
    {
        ModelCatalog.ResetForTests();
        ModelCatalog.BuiltIn = k => k == "openai" ? new List<LiveModel> { new LiveModel("gpt-5", "GPT-5", "CHAT") } : new List<LiveModel>();
        var built = ModelCatalog.Models("openai");
        Check(built.Count == 1 && built[0].Badge == "OFFLINE · CHAT", "no live list: built-in badged OFFLINE");
        int g1 = ModelCatalog.BeginFetch("openai");
        int g2 = ModelCatalog.BeginFetch("openai");
        Check(ModelCatalog.Apply("openai", g2, ModelListOutcome.Live(new List<LiveModel> { new LiveModel("new-model", "New", "CHAT") }, "test")), "newer fetch applies");
        Check(!ModelCatalog.Apply("openai", g1, ModelListOutcome.Live(new List<LiveModel> { new LiveModel("stale-model", "Stale", "CHAT") }, "test")), "older fetch landing later is discarded");
        ModelCatalog.EndFetch("openai"); ModelCatalog.EndFetch("openai");
        Check(ModelCatalog.Ids("openai").SequenceEqual(new[] { "new-model" }), "list is exactly the provider's live list");
        Check(ModelCatalog.Status("openai").Summary().StartsWith("Live from provider"), "status summary live");
        int g3 = ModelCatalog.BeginFetch("openai");
        ModelCatalog.Apply("openai", g3, ModelListOutcome.Failed("HTTP 500"));
        ModelCatalog.EndFetch("openai");
        var cached = ModelCatalog.Models("openai");
        Check(cached.Count == 1 && cached[0].Id == "new-model" && cached[0].Badge == "CACHED · CHAT", "failed refresh keeps the last live list badged CACHED");
        Check(ModelCatalog.Status("openai").Summary().Contains("refresh failed: HTTP 500"), "cached summary names the error");
        int g4 = ModelCatalog.BeginFetch("openai");
        ModelCatalog.Apply("openai", g4, ModelListOutcome.NoCredentials());
        ModelCatalog.EndFetch("openai");
        Check(ModelCatalog.Models("openai")[0].Badge == "OFFLINE · CHAT", "credentials removed: back to the OFFLINE built-in list");
        Check(ModelCatalog.MarkedBadge("CACHED · FAST", "OFFLINE") == "OFFLINE · FAST", "re-marking replaces the marker");
        ModelCatalog.BuiltIn = k => new List<LiveModel>();
    }

    static void TestRefreshThrottle()
    {
        ModelCatalog.ResetForTests();
        int calls = 0;
        var gate = new ManualResetEventSlim(false);
        ModelCatalog.Fetcher = k => Task.Run(() => { Interlocked.Increment(ref calls); gate.Wait(3000); return ModelListOutcome.Live(new List<LiveModel> { new LiveModel("m", "M", "") }, null); });
        var a = ModelCatalog.Refresh("k1", false);
        var b = ModelCatalog.Refresh("k1", false);
        Check(ReferenceEquals(a, b), "single flight: a second caller shares the running fetch");
        var forced = ModelCatalog.Refresh("k1", true);
        gate.Set();
        Task.WaitAll(new[] { a, forced }, 5000);
        Check(calls == 2, "forced refresh mid-fetch runs once more after it (calls=" + calls + ")");
        ModelCatalog.Refresh("k1", false).Wait(2000);
        Check(calls == 2, "TTL: a fresh live list is not refetched");
        calls = 0;
        bool first = ModelCatalog.RefreshForPicker("k2");
        Thread.Sleep(200);
        bool second = ModelCatalog.RefreshForPicker("k2");
        Check(first && !second, "picker refresh has a 15 s floor");
        Thread.Sleep(200);
        Check(calls == 1, "picker opened twice → one fetch");
        ModelCatalog.Fetcher = k => Task.FromResult(ModelListOutcome.Failed("offline test"));
    }

    // ── loopback HTTP server ───────────────────────────────────────────────────

    class TestServer
    {
        public readonly TcpListener L = new TcpListener(IPAddress.Loopback, 0);
        public readonly List<string> Requests = new List<string>();
        public Func<string, string> Respond;
        public int Port { get { return ((IPEndPoint)L.LocalEndpoint).Port; } }
        public TestServer(Func<string, string> respond)
        {
            Respond = respond;
            L.Start();
            new Thread(() =>
            {
                while (true)
                {
                    TcpClient c;
                    try { c = L.AcceptTcpClient(); } catch { return; }
                    try
                    {
                        using (c)
                        {
                            var ns = c.GetStream();
                            var sb = new StringBuilder(); var buf = new byte[8192];
                            while (!sb.ToString().Contains("\r\n\r\n")) { int n = ns.Read(buf, 0, buf.Length); if (n <= 0) break; sb.Append(Encoding.ASCII.GetString(buf, 0, n)); }
                            string head = sb.ToString();
                            lock (Requests) Requests.Add(head);
                            string body = Respond(head.Split(' ')[1]);
                            var b = Encoding.UTF8.GetBytes(body);
                            var h = Encoding.ASCII.GetBytes("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: " + b.Length + "\r\nConnection: close\r\n\r\n");
                            ns.Write(h, 0, h.Length); ns.Write(b, 0, b.Length);
                        }
                    }
                    catch { }
                }
            }) { IsBackground = true }.Start();
        }
    }

    static void TestFetchRowsLoopback()
    {
        TestServer other = new TestServer(p => "{\"data\":[{\"id\":\"leaked\"}]}");
        TestServer srv = null;
        srv = new TestServer(p =>
        {
            if (p.Contains("page=2")) return "{\"data\":[{\"id\":\"model-b\",\"created\":200}],\"next\":\"http://127.0.0.1:" + other.Port + "/v1/models?page=3\"}";
            return "{\"data\":[{\"id\":\"model-a\",\"created\":100},{\"id\":\"text-embedding-3\"}],\"next\":\"/v1/models?page=2\"}";
        });
        string baseUrl = "http://127.0.0.1:" + srv.Port + "/v1";
        var o = ModelCatalog.FetchOpenAICompatible("deepseek", baseUrl, new Dictionary<string, string> { { "Authorization", "Bearer sk-loopback-secret" } }, false).Result;
        Check(o.Kind == "live", "loopback /models fetched (" + o.Kind + " " + o.Error + ")");
        Check(o.Models != null && o.Models.Select(m => m.Id).SequenceEqual(new[] { "model-b", "model-a" }), "paged, non-chat filtered, newest first");
        Check(other.Requests.Count == 0, "cross-origin next page never received the key");
        Check(srv.Requests.All(r => r.Contains("Authorization: Bearer sk-loopback-secret") && !r.Split('\n')[0].Contains("sk-loopback")), "key sent as a header, never in the URL");
        srv.L.Stop(); other.L.Stop();
    }

    // ── Google Code Assist ─────────────────────────────────────────────────────

    static void TestCodeAssistLists()
    {
        var fam = J(@"{""models"":{
            ""gemini-a"":{""displayName"":""Gemini A"",""modelProvider"":""MODEL_PROVIDER_GOOGLE"",""quotaInfo"":{""remainingFraction"":0.425},""maxTokens"":1048576},
            ""gemini-b"":{""displayName"":""Gemini B"",""modelProvider"":""MODEL_PROVIDER_GOOGLE"",""quotaInfo"":{""remainingFraction"":1}},
            ""gemini-c"":{""modelProvider"":""MODEL_PROVIDER_GOOGLE""},
            ""gemini-b-legacy"":{""displayName"":""Gemini B"",""modelProvider"":""MODEL_PROVIDER_GOOGLE""},
            ""claude-sonnet-5-5-medium"":{""displayName"":""Claude Sonnet 5.5"",""modelProvider"":""MODEL_PROVIDER_ANTHROPIC""},
            ""tab_flash"":{""displayName"":""Tab""},
            ""img-gen"":{""displayName"":""Image""}},
            ""imageGenerationModelIds"":[""img-gen""],
            ""agentModelSorts"":[{""groups"":[{""modelIds"":[""gemini-b"",""gemini-a""]},{""modelIds"":[""claude-sonnet-5-5-medium""]}]}]}");
        var all = CodeAssist.ParseFetchAvailableModels(fam);
        Check(all.Select(m => m.Id).SequenceEqual(new[] { "gemini-b", "gemini-a", "claude-sonnet-5-5-medium", "gemini-b-legacy", "gemini-c" }), "agentModelSorts order first, then the rest sorted; tab_ and image ids dropped");
        Check(all.First(m => m.Id == "gemini-a").RemainingFraction == 0.425 && all.First(m => m.Id == "gemini-a").Provider == "google", "quota fraction and provider parsed");
        Check(all.First(m => m.Id == "gemini-c").DisplayName == "Gemini C", "missing display name derived from the id");
        var gem = Subscription.CodeAssistInfos("gemini", all, new[] { "google" }, s => s.Contains("gemini"));
        Check(gem.Select(m => m.Id).SequenceEqual(new[] { "gemini-b", "gemini-a", "gemini-c" }), "gemini family only, aliases sharing a display name shown once");
        Check(gem.First(m => m.Id == "gemini-a").Badge == "43% LEFT" && gem.First(m => m.Id == "gemini-b").Badge == "LIVE", "N% LEFT quota badge, LIVE when untouched");
        Check(gem.First(m => m.Id == "gemini-a").Description.Contains("1M context"), "context size in the description");
        var cl = Subscription.CodeAssistInfos("claude", all, new[] { "anthropic" }, s => s.Contains("claude"));
        Check(cl.Count == 1 && cl[0].Id == "claude-sonnet-5-5-medium", "claude family from the same account list");
        var quota = CodeAssist.ParseRetrieveUserQuota(J(@"{""buckets"":[{""modelId"":""gemini-2.5-pro"",""remainingFraction"":0.5},{""modelId"":""gemini-2.5-pro""},{""modelId"":""gemini-2.5-flash""}]}"));
        Check(quota.Count == 2 && quota[0].Provider == "google" && quota[0].RemainingFraction == 0.5, "retrieveUserQuota buckets → one model each");

        CodeAssist.SetLiveIds(CodeAssist.Jetski, new[] { "gemini-4-hydrogen", "claude-opus-5-5-high" });
        Check(CodeAssist.ResolveModelId("gemini-4-hydrogen", CodeAssist.Jetski) == "gemini-4-hydrogen", "live id is sent unchanged");
        Check(CodeAssist.ResolveModelId("Claude-Opus-5-5-High", CodeAssist.Jetski) == "claude-opus-5-5-high", "live id match ignores case");
        Check(CodeAssist.ResolveModelId("claude-opus-5-5", CodeAssist.Jetski) == "claude-opus-5-5-medium", "old saved id falls back to the alias table");
        Check(CodeAssist.ResolveModelId("gemini-3.8-pro", CodeAssist.GeminiCli) == "gemini-2.5-pro", "Gemini CLI alias");
        Check(CodeAssist.NextFallback("gemini-2.5-pro", CodeAssist.GeminiCli) == "gemini-2.5-flash" && CodeAssist.NextFallback("gemini-2.5-flash-lite", CodeAssist.GeminiCli) == null, "429/503 rotation chain");
    }

    static void TestCodeAssistCandidates()
    {
        string g = Path.Combine(CodeAssist.Home, ".gemini");
        Directory.CreateDirectory(g);
        Check(CodeAssist.Candidates("").Count == 0 && !Subscription.IsConnected("gemini"), "no sign-in files → not connected");
        File.WriteAllText(Path.Combine(g, "jetski-standalone-oauth-token"), "{\"token\":{\"refresh_token\":\"1//jetski-refresh\"},\"email\":\"ultra@example.com\"}");
        long exp = (long)(DateTime.UtcNow.AddHours(1) - new DateTime(1970, 1, 1)).TotalMilliseconds;
        File.WriteAllText(Path.Combine(g, "oauth_creds.json"), "{\"refresh_token\":\"1//gcli-refresh\",\"access_token\":\"ya29.cached\",\"expiry_date\":" + exp + "}");
        File.WriteAllText(Path.Combine(g, "google_accounts.json"), "{\"active\":\"pro@example.com\"}");
        var c = CodeAssist.Candidates("");
        Check(c.Count == 2 && c[0].Kind == CodeAssist.Jetski && c[0].Email == "ultra@example.com" && c[1].Kind == CodeAssist.GeminiCli && c[1].Email == "pro@example.com", "Antigravity first, then Gemini CLI");
        Check(c[1].CachedAccess == "ya29.cached", "unexpired Gemini CLI access token kept as a fallback");
        var tagged = CodeAssist.Candidates("codeassist_oauth:gcli:1//gcli-refresh");
        Check(tagged.Count == 2 && tagged[0].Kind == CodeAssist.GeminiCli && tagged[0].CachedAccess == "ya29.cached", "tagged stored token tried first, no duplicate");
        Check(Subscription.IsConnected("gemini") && Subscription.Source("gemini").Contains("Antigravity"), "CLI sign-in counts as connected");
        Directory.Delete(g, true);
    }

    static void TestCodeAssistRequest()
    {
        var chat = J(@"{""model"":""gemini-4-hydrogen"",""messages"":[
            {""role"":""system"",""content"":""SYS""},
            {""role"":""user"",""content"":[{""type"":""text"",""text"":""hi""},{""type"":""image_url"",""image_url"":{""url"":""data:image/png;base64,QUJD""}}]},
            {""role"":""assistant"",""content"":""<thought>plan</thought>Looking"",""tool_calls"":[{""id"":""call_1"",""type"":""function"",""function"":{""name"":""file_read"",""arguments"":""{\""path\"":\""a.txt\""}""}}]},
            {""role"":""tool"",""tool_call_id"":""call_1"",""content"":""file body""}],
            ""tools"":[{""type"":""function"",""function"":{""name"":""file_read"",""description"":""Read"",""parameters"":{""type"":""object"",""additionalProperties"":false,""properties"":{""path"":{""type"":[""string"",""null""]},""lines"":{""type"":""array""}},""required"":[""path"",""missing""]}}}]}");
        var outer = CodeAssist.BuildRequest(chat, CodeAssist.Jetski, "aicode-consumers", "gemini-4-hydrogen", id => id == "call_1" ? "SIG1" : null);
        Check(DJ.Str(outer, "project") == "aicode-consumers" && DJ.Str(outer, "requestType") == "agent" && DJ.Str(outer, "model") == "gemini-4-hydrogen", "Antigravity outer envelope");
        var inner = DJ.Child(outer, "request");
        string ser = DJ.Ser(inner);
        Check(ser.Contains("\"sessionId\"") && ser.Contains("\"systemInstruction\":{\"parts\":[{\"text\":\"SYS\"}]}"), "system instruction + sessionId");
        var contents = ((List<Dictionary<string, object>>)inner["contents"]);
        Check(contents.Count == 3 && (string)contents[0]["role"] == "user" && (string)contents[1]["role"] == "model" && (string)contents[2]["role"] == "user", "user → model → user turns");
        Check(ser.Contains("\"inlineData\"") && ser.Contains("\"mimeType\":\"image/png\""), "image part becomes inlineData");
        Check(ser.Contains("\"functionCall\"") && ser.Contains("\"thoughtSignature\":\"SIG1\"") && !ser.Contains("<thought>"), "functionCall keeps its thoughtSignature; thoughts stripped");
        Check(ser.Contains("\"functionResponse\"") && ser.Contains("\"result\":\"file body\""), "tool result → functionResponse");
        Check(!ser.Contains("additionalProperties") && ser.Contains("\"items\":{\"type\":\"string\"}") && ser.Contains("\"nullable\":true") && !ser.Contains("missing"), "tool schema sanitized for the Gemini proto");
        var noSig = DJ.Ser(CodeAssist.BuildRequest(chat, CodeAssist.GeminiCli, "proj-1", "gemini-2.5-pro", id => null));
        Check(!noSig.Contains("\"functionCall\"") && noSig.Contains("[file_read output]:") && noSig.Contains("\"session_id\"") && noSig.Contains("\"project\":\"proj-1\""), "without a signature Gemini history stays text (Gemini CLI envelope)");
        var claude = DJ.Ser(CodeAssist.BuildRequest(chat, CodeAssist.Jetski, "aicode-consumers", "claude-sonnet-5-5-medium", id => null));
        Check(claude.Contains("\"functionCall\"") && claude.Contains("\"functionResponse\""), "non-Gemini models keep structured calls");
    }

    static void TestCodeAssistStream()
    {
        string sse = "data: {\"response\":{\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"thinking\",\"thought\":true}]}}]}}\n\n" +
                     "data: {\"response\":{\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"Hello\"}]}}]}}\n\n" +
                     "data: {\"response\":{\"candidates\":[{\"content\":{\"parts\":[{\"functionCall\":{\"name\":\"shell\",\"args\":{\"command\":\"ls\"},\"id\":\"fc-9\"},\"thoughtSignature\":\"SIG9\"}]}}],\"usageMetadata\":{\"promptTokenCount\":12,\"candidatesTokenCount\":5}}}\n\n";
        var sink = new SubscriptionGateway.CollectSink();
        SubscriptionGateway.ReadCodeAssistStream(new StringReader(sse), sink, CancellationToken.None).Wait();
        Check(sink.ReasoningOut.ToString() == "thinking" && sink.TextOut.ToString() == "Hello", "thought → reasoning, text → content");
        Check(sink.ToolCalls.Count == 1 && DJ.Ser(sink.ToolCalls[0]).Contains("\"id\":\"fc-9\"") && DJ.Ser(sink.ToolCalls[0]).Contains("command"), "functionCall → OpenAI tool call");
        Check(SubscriptionGateway.SigFor("fc-9") == "SIG9", "thoughtSignature remembered for the next turn");
        Check(sink.InTok == 12 && sink.OutTok == 5 && sink.Done, "usage reported");
    }

    // ── ChatGPT Codex ──────────────────────────────────────────────────────────

    static string B64Url(string s) { return Convert.ToBase64String(Encoding.UTF8.GetBytes(s)).TrimEnd('=').Replace('+', '-').Replace('/', '_'); }

    static void TestCodex()
    {
        long exp = (long)(DateTime.UtcNow.AddHours(2) - new DateTime(1970, 1, 1)).TotalSeconds;
        string jwt = B64Url("{\"alg\":\"none\"}") + "." + B64Url("{\"exp\":" + exp + ",\"email\":\"me@example.com\",\"https://api.openai.com/auth\":{\"chatgpt_account_id\":\"acct-1\"}}") + ".sig";
        DateTime? e; string mail, acc;
        Codex.ParseJwt(jwt, out e, out mail, out acc);
        Check(e.HasValue && mail == "me@example.com" && acc == "acct-1", "Codex JWT claims parsed");
        string dir = Path.Combine(CodeAssist.Home, ".codex");
        Directory.CreateDirectory(dir);
        Check(Codex.Load("") == null && !Subscription.IsConnected("chatgpt"), "no auth.json → no ChatGPT sign-in");
        File.WriteAllText(Path.Combine(dir, "auth.json"), "{\"auth_mode\":\"apikey\",\"OPENAI_API_KEY\":\"sk-x\"}");
        Check(Codex.Load("") == null, "auth_mode apikey is skipped");
        File.WriteAllText(Path.Combine(dir, "auth.json"), "{\"tokens\":{\"access_token\":\"" + jwt + "\",\"refresh_token\":\"rt\"}}");
        File.WriteAllText(Path.Combine(dir, "config.toml"), "model = \"gpt-6-sol\"\n");
        var c = Codex.Load("");
        Check(c != null && c.AccessToken == jwt && c.AccountId == "acct-1" && c.DefaultModel == "gpt-6-sol", "auth.json + config.toml model");
        var s = Codex.ResolveSession("", false).Result;
        Check(s != null && s.AccessToken == jwt, "unexpired token used without a refresh");
        var models = Codex.ParseCodexModels(J("{\"m\":[{\"slug\":\"b\",\"priority\":2},{\"slug\":\"a\",\"priority\":1,\"display_name\":\"Model A\"},{\"slug\":\"h\",\"visibility\":\"hide\"},{\"slug\":\"z\"}]}").Values.Cast<System.Collections.ArrayList>().First().OfType<Dictionary<string, object>>().ToList());
        Check(models.Select(m => m.Id).SequenceEqual(new[] { "a", "b", "z" }) && models[0].Name == "Model A", "Codex rows ranked by priority; hidden dropped");
        Check(Codex.ResolveModel("gpt-5.4", "gpt-6-luna") == "gpt-6-sol" && Codex.ResolveModel("gpt-6-astra", "x") == "gpt-6-astra", "Codex model aliases");
        var body = Codex.BuildRequest(J(@"{""messages"":[{""role"":""system"",""content"":""S""},{""role"":""user"",""content"":""hi""},
            {""role"":""assistant"",""content"":null,""tool_calls"":[{""id"":""c1"",""type"":""function"",""function"":{""name"":""shell"",""arguments"":""{}""}}]},
            {""role"":""tool"",""tool_call_id"":""c1"",""content"":""ok""},{""role"":""tool"",""tool_call_id"":""zz"",""content"":""stray""}],
            ""tools"":[{""type"":""function"",""function"":{""name"":""shell"",""parameters"":{""type"":""object""}}}]}"), "gpt-6-sol");
        string ser = DJ.Ser(body);
        Check(DJ.Str(body, "instructions") == "S" && ser.Contains("\"store\":false") && ser.Contains("\"function_call\"") && ser.Contains("\"function_call_output\""), "Responses body with paired call/output");
        Check(ser.Contains("stray") && ser.Contains("\"input_text\""), "unmatched tool output becomes user text");
        string sse = "data: {\"type\":\"response.reasoning_summary_text.delta\",\"delta\":\"r\"}\n" +
                     "data: {\"type\":\"response.output_text.delta\",\"delta\":\"Hi\"}\n" +
                     "data: {\"type\":\"response.output_item.done\",\"item\":{\"type\":\"function_call\",\"call_id\":\"c7\",\"name\":\"shell\",\"arguments\":\"{\\\"command\\\":\\\"dir\\\"}\"}}\n" +
                     "data: {\"type\":\"response.completed\",\"response\":{\"usage\":{\"input_tokens\":3,\"output_tokens\":4}}}\n";
        var sink = new SubscriptionGateway.CollectSink();
        SubscriptionGateway.ReadCodexStream(new StringReader(sse), sink, CancellationToken.None).Wait();
        Check(sink.TextOut.ToString() == "Hi" && sink.ReasoningOut.ToString() == "r" && sink.ToolCalls.Count == 1 && sink.InTok == 3, "Codex events → content, reasoning, tool call, usage");
        Directory.Delete(dir, true);
    }

    // ── routes and isolation ───────────────────────────────────────────────────

    static AIException Throws(Func<Task<AIEndpoint>> f)
    {
        try { f().Wait(); return null; }
        catch (AggregateException ex) { return ex.GetBaseException() as AIException; }
    }

    static void TestSubscriptionRoutes()
    {
        if (!_credOk) return;
        Defaults.Set("ai_key_mode", "subscription");
        Subscription.Active = "deepseek";
        AIConfig.SetKeyFor("deepseek", "sk-byok-deepseek-0000");
        var err = Throws(() => AIEndpoint.Resolve(false));
        Check(err != null && err.Message.Contains("No active Web Subscription") && !AIConfig.IsConfigured, "subscription mode never falls back to a BYOK key");
        Check(Subscription.SaveToken("deepseek", "sk-sub-deepseek-1111") == null, "portal subscription key saved");
        var ep = AIEndpoint.Resolve(false).Result;
        Check(ep.Key == "sk-sub-deepseek-1111" && ep.BaseUrl == "https://api.deepseek.com/v1" && ep.IsSubscription && AIConfig.IsConfigured, "subscription key at the official base URL");
        Defaults.Set("ai_key_mode", "direct");
        Defaults.Set("ai_provider", "deepseek");
        var direct = AIEndpoint.Resolve(false).Result;
        Check(direct.Key == "sk-byok-deepseek-0000" && !direct.IsSubscription, "BYOK mode never uses the subscription key");

        Defaults.Set("ai_key_mode", "subscription");
        Subscription.Active = "claude";
        Check(Subscription.SaveToken("claude", "not-a-claude-token") != null, "Claude needs a setup-token OAuth token");
        Subscription.SaveToken("claude", "sk-ant-oat01-test-token-abcdef");
        var cl = AIEndpoint.Resolve(false).Result;
        var req = new HttpRequestMessage(HttpMethod.Post, cl.BaseUrl + "/messages");
        cl.Authorize(req, "Agent");
        Check(cl.Format == "anthropic" && req.Headers.Authorization != null && req.Headers.Authorization.Scheme == "Bearer" && req.Headers.Contains("anthropic-beta") && !req.Headers.Contains("x-api-key"), "Claude OAuth token → Bearer + oauth beta, no x-api-key");
        Check(!req.Headers.Contains("X-Dotmini-Enterprise"), "no enterprise headers on subscription requests");

        Subscription.Active = "gemini";
        Check(Throws(() => AIEndpoint.Resolve(false)) != null, "Gemini without sign-in or key is an explicit error");
        Defaults.Set("ai_model_sub:gemini", "gemini-4-hydrogen");
        string g = Path.Combine(CodeAssist.Home, ".gemini");
        Directory.CreateDirectory(g);
        File.WriteAllText(Path.Combine(g, "jetski-standalone-oauth-token"), "{\"token\":{\"refresh_token\":\"1//jetski-refresh\"}}");
        var gw = AIEndpoint.Resolve(false).Result;
        Check(gw.Format == "openai" && gw.BaseUrl == "http://127.0.0.1:" + SubscriptionGateway.Port + "/sub/gemini/v1" && gw.Key == SubscriptionGateway.Token && gw.Model == "gemini-4-hydrogen", "Gemini sign-in → local gateway with the per-launch token, model unchanged");
        Directory.Delete(g, true);
        Subscription.Disconnect("claude");
        Subscription.Disconnect("deepseek");
        Defaults.Set("ai_key_mode", "direct");

        Check(Subscription.IsServed("gemini-4-argon-high", new[] { "gemini-4-argon" }) && !Subscription.IsServed("gpt-x", new[] { "gpt-y" }), "thinking-level variants count as served");
    }

    static void TestEnterprise()
    {
        Check(Enterprise.ValidateUrl("ftp://x") != null && Enterprise.ValidateUrl("https://user:pw@x.example.com/v1") != null && Enterprise.ValidateUrl("https://llm.example.com/v1") == null, "gateway URL validation");
        Check(Enterprise.SaveDotminiKey("abc") != null, "Dotmini Enterprise key format checked");
        Enterprise.PolicyOverride = new Dictionary<string, string> { { "enterprise_connection_mode", "custom_gateway" }, { "enterprise_custom_gateway_url", "https://llm.corp.example/v1/" }, { "enterprise_org_id", "org-42" } };
        Check(Enterprise.IsManaged && Enterprise.Mode == Enterprise.CustomGateway && Enterprise.CustomGatewayUrl == "https://llm.corp.example/v1", "machine policy wins and is normalized");
        if (_credOk) Check(Enterprise.SaveCustomKey("gw-key-123456") == null, "gateway key saved");
        Defaults.Set("ai_key_mode", "enterprise");
        Enterprise.Model = "gpt-4.1";
        var ep = AIEndpoint.Resolve(false).Result;
        Check(ep.IsEnterprise && ep.BaseUrl == "https://llm.corp.example/v1" && ep.Model == "gpt-4.1" && (!_credOk || ep.Key == "gw-key-123456"), "enterprise endpoint = gateway URL + key");
        var req = new HttpRequestMessage(HttpMethod.Post, ep.BaseUrl + "/chat/completions");
        ep.Authorize(req, "Agent");
        Check(req.Headers.Contains("X-Dotmini-Enterprise") && req.Headers.Contains("X-Dotmini-ZDR") && req.Headers.GetValues("X-Dotmini-Org-ID").First() == "org-42", "enterprise governance headers");
        Defaults.Set("ai_key_mode", "direct");
        Defaults.Set("ai_provider", "openai");
        var routed = AIEndpoint.Resolve(false).Result;
        Check(routed.IsEnterprise, "a custom gateway carries direct-mode requests too (Mac behaviour)");
        Defaults.Set("ai_key_mode", "subscription");
        Subscription.Active = "deepseek";
        Check(Throws(() => AIEndpoint.Resolve(false)) != null, "subscription mode is never hijacked by the enterprise gateway");
        Enterprise.PolicyOverride = new Dictionary<string, string>();
        Defaults.Set("ai_key_mode", "enterprise");
        Check(Throws(() => AIEndpoint.Resolve(false)) != null && !AIConfig.IsConfigured, "no gateway configured → explicit error");
        Defaults.Set("ai_key_mode", "direct");
        Enterprise.PolicyOverride = null;
    }

    static string Raw(int port, string request)
    {
        using (var c = new TcpClient("127.0.0.1", port))
        {
            var ns = c.GetStream();
            var b = Encoding.ASCII.GetBytes(request);
            ns.Write(b, 0, b.Length);
            var ms = new MemoryStream(); var buf = new byte[8192]; int n;
            ns.ReadTimeout = 5000;
            try { while ((n = ns.Read(buf, 0, buf.Length)) > 0) ms.Write(buf, 0, n); } catch { }
            return Encoding.UTF8.GetString(ms.ToArray());
        }
    }

    static void TestGateway()
    {
        Check(SubscriptionGateway.EnsureStarted(), "gateway starts on loopback");
        int port = SubscriptionGateway.Port;
        string tok = SubscriptionGateway.Token;
        Check(tok.Length > 40, "per-launch token");
        Check(Raw(port, "GET /v1/models HTTP/1.1\r\nHost: 127.0.0.1:" + port + "\r\n\r\n").StartsWith("HTTP/1.1 401"), "no token → 401");
        Check(Raw(port, "GET /v1/models HTTP/1.1\r\nHost: 127.0.0.1:" + port + "\r\nAuthorization: Bearer wrong\r\n\r\n").StartsWith("HTTP/1.1 401"), "wrong token → 401");
        Check(Raw(port, "GET /v1/models HTTP/1.1\r\nHost: 127.0.0.1:" + port + "\r\nOrigin: https://evil.example\r\nAuthorization: Bearer " + tok + "\r\n\r\n").StartsWith("HTTP/1.1 403"), "browser Origin → 403");
        Check(Raw(port, "GET /v1/models HTTP/1.1\r\nHost: rebind.example:" + port + "\r\nAuthorization: Bearer " + tok + "\r\n\r\n").StartsWith("HTTP/1.1 403"), "non-loopback Host (DNS rebinding) → 403");
        Check(Raw(port, "POST /v1/chat/completions HTTP/1.1\r\nHost: 127.0.0.1:" + port + "\r\nAuthorization: Bearer " + tok + "\r\nContent-Length: 9000000\r\n\r\n").StartsWith("HTTP/1.1 413"), "body over 8 MB → 413");
        string models = Raw(port, "GET /sub/gemini/v1/models HTTP/1.1\r\nHost: 127.0.0.1:" + port + "\r\nAuthorization: Bearer " + tok + "\r\n\r\n");
        Check(models.StartsWith("HTTP/1.1 200") && models.Contains("\"object\":\"list\"") && !models.Contains("Access-Control-Allow-Origin"), "token → model list, no CORS header");
        string health = Raw(port, "GET /health HTTP/1.1\r\nHost: localhost:" + port + "\r\nx-api-key: " + tok + "\r\n\r\n");
        Check(health.StartsWith("HTTP/1.1 200") && health.Contains("\"status\":\"ok\""), "health with x-api-key token");
        Check(Raw(port, "GET /sub/unknown/v1/models HTTP/1.1\r\nHost: 127.0.0.1:" + port + "\r\nAuthorization: Bearer " + tok + "\r\n\r\n").StartsWith("HTTP/1.1 404"), "unknown subscription → 404");
    }

    static void TestRedactAndProbe()
    {
        string r = ModelCatalog.Redact("bad key sk-abcdefghijklmnopqrstuvwxyz and Bearer abcdefghijklmnopqrst and AIzaSyA1234567890123456789012");
        Check(!r.Contains("sk-abcdef") && !r.Contains("abcdefghijklmnopqrst") && !r.Contains("AIzaSyA123"), "credentials redacted from messages");
        Check(Subscription.Classify(402, "") == "no_credit" && Subscription.Classify(401, "") == "auth_expired" && Subscription.Classify(429, "") == "quota" && Subscription.Classify(404, "") == "model_or_endpoint" && Subscription.Classify(503, "") == "provider_down", "probe classification");
        var p = Subscription.Probe("mistral").Result;
        Check(p.Status == "not_connected", "probe without a credential → not connected");
        var st = new ModelListStatus { State = "offline" };
        Check(st.Summary().StartsWith("Offline built-in list"), "offline summary");
    }
}
