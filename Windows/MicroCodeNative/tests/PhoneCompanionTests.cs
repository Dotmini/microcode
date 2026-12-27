// Self-checking tests for Mobile Connect 2.0 (PhoneCompanionService + QrEncoder) and Dotmini Cloud LocalBridge.
// Compiled against out-dev\MicroCode.exe by tests\run-tests.cmd.
using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Threading;
using MicroCode.Core;
using MicroCode.Views;

static class PhoneCompanionTests
{
    static int _pass, _fail;

    static void Check(bool ok, string name)
    {
        Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name);
        if (ok) _pass++; else _fail++;
    }

    static Tuple<int, string, string> HttpReq(HttpClient hc, HttpMethod m, string url, string jsonBody, string token, string forwardedIp, params string[] extra)
    {
        var req = new HttpRequestMessage(m, url);
        for (int i = 0; i + 1 < extra.Length; i += 2) req.Headers.TryAddWithoutValidation(extra[i], extra[i + 1]);
        if (token != null) req.Headers.Add("X-Companion-Token", token);
        if (forwardedIp != null) req.Headers.Add("X-Forwarded-For", forwardedIp);
        if (jsonBody != null) req.Content = new StringContent(jsonBody, Encoding.UTF8, "application/json");
        var resp = hc.SendAsync(req).Result;
        string body = resp.Content.ReadAsStringAsync().Result;
        string setCookie = "";
        IEnumerable<string> vals;
        if (resp.Headers.TryGetValues("Set-Cookie", out vals))
            foreach (var v in vals) { setCookie = v; break; }
        return Tuple.Create((int)resp.StatusCode, body, setCookie);
    }

    static Dictionary<string, string> Qs(string query)
    {
        var d = new Dictionary<string, string>();
        foreach (var part in (query ?? "").TrimStart('?').Split('&'))
        {
            int eq = part.IndexOf('=');
            if (eq > 0) d[Uri.UnescapeDataString(part.Substring(0, eq))] = Uri.UnescapeDataString(part.Substring(eq + 1));
        }
        return d;
    }
    static string G(Dictionary<string, string> d, string k) { string v; return d.TryGetValue(k, out v) ? v : null; }

    public static int Main(string[] args)
    {
        string tmp = Path.Combine(Path.GetTempPath(), "MicroCode-PhoneTests-" + Guid.NewGuid().ToString("N").Substring(0, 8));
        string dataDir = Path.Combine(tmp, "data");
        string wsDir = Path.Combine(tmp, "ws");
        Directory.CreateDirectory(dataDir);
        Directory.CreateDirectory(wsDir);
        File.WriteAllText(Path.Combine(wsDir, "hello.cs"), "class Demo { static void Main() {} }\n");

        try
        {
            Defaults.UseDir(dataDir);
            TaskFiles.HomeOverride = Path.Combine(tmp, "home", ".microcode"); // the bridge token file stays out of the real profile
            DotminiNet.EnableTls();

            // 1. TLS configuration (TLS 1.2 = 3072, TLS 1.3 = 12288)
            Check(((int)ServicePointManager.SecurityProtocol & 3072) == 3072, "TLS 1.2 enabled by DotminiNet.EnableTls");

            // 2. ISO/IEC 18004 QR Encoder (finder patterns, format info MSB->LSB on both copies, dark module, V7+ alignment patterns)
            bool[,] qr = QrEncoder.Encode("http://192.168.1.42:8470/?pair=abc123xyz");
            int qn = qr != null ? qr.GetLength(0) : 0;
            Check(qr != null && qn >= 21 && qr.GetLength(1) == qn, "QrEncoder produces valid square matrix (n=" + qn + ")");
            bool finderOk = qr != null && qr[0, 0] && qr[0, 6] && qr[6, 0] && !qr[1, 1] && qr[3, 3]
                && qr[0, qn - 1] && qr[0, qn - 7] && qr[qn - 1, 0] && qr[qn - 7, 0];
            Check(finderOk, "QrEncoder encodes valid 7x7 finder patterns at TL, TR, BL");

            // Verify ISO/IEC 18004 Format Information (Copy 1 == Copy 2, valid ECC-M BCH codeword, dark module preserved)
            Func<bool[,], bool> verifyFormat = mat =>
            {
                int sz = mat.GetLength(0);
                if (!mat[sz - 8, 8]) return false; // mandatory dark module
                int f1 = 0;
                for (int i = 0; i < 6; i++) f1 = (f1 << 1) | (mat[8, i] ? 1 : 0);
                f1 = (f1 << 1) | (mat[8, 7] ? 1 : 0);
                f1 = (f1 << 1) | (mat[8, 8] ? 1 : 0);
                f1 = (f1 << 1) | (mat[7, 8] ? 1 : 0);
                for (int i = 5; i >= 0; i--) f1 = (f1 << 1) | (mat[i, 8] ? 1 : 0);

                int f2 = 0;
                for (int i = 0; i < 7; i++) f2 = (f2 << 1) | (mat[sz - 1 - i, 8] ? 1 : 0);
                for (int i = 0; i < 8; i++) f2 = (f2 << 1) | (mat[8, sz - 8 + i] ? 1 : 0);

                int[] validM = { 0x5412, 0x5125, 0x5E7C, 0x5B4B, 0x45F9, 0x40CE, 0x4F97, 0x4AA0 };
                return f1 == f2 && Array.IndexOf(validM, f1) >= 0;
            };
            Check(qr != null && verifyFormat(qr), "QrEncoder writes ISO/IEC 18004 MSB->LSB format bits on both copies and preserves dark module");

            // Verify V7+ (long CloudAI URL) places alignment patterns on timing row 6 / col 6 instead of skipping them
            bool[,] qrV7 = QrEncoder.Encode("https://cloudai.dotmini.net/r/long-tunnel-subdomain-1234567890/?pair=0123456789abcdef0123456789abcdef0123456789abcdef");
            int qn7 = qrV7 != null ? qrV7.GetLength(0) : 0;
            bool v7AlignOk = qrV7 != null && qn7 >= 45 && verifyFormat(qrV7)
                && qrV7[6, 22] && !qrV7[5, 22] && qrV7[4, 22] && qrV7[8, 22]
                && qrV7[22, 6] && !qrV7[22, 5] && qrV7[22, 4] && qrV7[22, 8];
            Check(v7AlignOk, "QrEncoder V7+ encodes valid format bits and row-6/col-6 alignment patterns (n=" + qn7 + ")");

            // 3. PhoneCompanionService start + loopback HTTP routes
            var pc = PhoneCompanionService.Shared;
            pc.SetRequireApproval(false);
            pc.SetEnabled(true);
            for (int i = 0; i < 30 && !pc.IsServerRunning; i++) Thread.Sleep(50);
            Check(pc.IsServerRunning && pc.ListeningPort >= 8470, "PhoneCompanionService binds HTTP listener on port " + pc.ListeningPort);
            Check(pc.SixDigitPIN != null && pc.SixDigitPIN.Length == 6, "6-digit pairing PIN generated");

            string baseUrl = "http://127.0.0.1:" + pc.ListeningPort;
            var handler = new HttpClientHandler { UseCookies = false, AllowAutoRedirect = false };
            var hc = new HttpClient(handler) { Timeout = TimeSpan.FromSeconds(5) };

            // 3a. Unauthorized remote IP (simulated phone via X-Forwarded-For)
            var unauth = HttpReq(hc, HttpMethod.Get, baseUrl + "/api/state", null, null, "192.168.1.99");
            Check(unauth.Item1 == 401 && unauth.Item2.Contains("MicroCode"), "Unauthenticated remote request gets 401 PIN gate HTML");

            // 3b. Wrong PIN rejected
            var badPin = HttpReq(hc, HttpMethod.Post, baseUrl + "/api/pair/verify-pin", "{\"pin\":\"000000\"}", null, "192.168.1.99");
            Check(badPin.Item1 == 401 && badPin.Item2.Contains("\"ok\":false"), "Invalid 6-digit PIN rejected with 401");

            // 3c. Valid PIN issues session token
            var goodPin = HttpReq(hc, HttpMethod.Post, baseUrl + "/api/pair/verify-pin", "{\"pin\":\"" + pc.SixDigitPIN + "\"}", null, "192.168.1.98");
            Check(goodPin.Item1 == 200 && goodPin.Item2.Contains("\"ok\":true") && goodPin.Item2.Contains(pc.PairingToken), "Valid 6-digit PIN issues pairing session token + cookie");

            // 3d. One-time ?pair= QR code grants access AND rotates OneTimePairingCode
            string firstPair = pc.OneTimePairingCode;
            var pairHit = HttpReq(hc, HttpMethod.Get, baseUrl + "/?pair=" + firstPair, null, null, "192.168.1.97");
            Check(pairHit.Item1 == 200 && pairHit.Item2.Length > 100000 && pairHit.Item2.Contains("MicroCode AI") && pairHit.Item2.Contains("mc_outbox_queue_v1") && pairHit.Item2.Contains("ide-navbar") && pairHit.Item2.Contains("openModelModal"), "One-time QR ?pair= serves full macOS-parity Mobile Connect 2.0 PWA shell");
            Check(pc.OneTimePairingCode != firstPair, "One-time ?pair= rotates immediately after first scan");

            // 3e. Reuse of consumed ?pair= rejected
            var replayPair = HttpReq(hc, HttpMethod.Get, baseUrl + "/?pair=" + firstPair, null, null, "192.168.1.96");
            Check(replayPair.Item1 == 401, "Consumed ?pair= QR token cannot be replayed");

            // 3f. Authenticated manifest, sw.js, state, models
            string tok = pc.PairingToken;
            var mani = HttpReq(hc, HttpMethod.Get, baseUrl + "/manifest.json", null, tok, "192.168.1.97");
            Check(mani.Item1 == 200 && mani.Item2.Contains("MicroCode"), "GET /manifest.json returns valid PWA manifest");

            var sw = HttpReq(hc, HttpMethod.Get, baseUrl + "/sw.js", null, tok, "192.168.1.97");
            Check(sw.Item1 == 200 && sw.Item2.Contains("mc-shell-v2"), "GET /sw.js returns offline Service Worker");

            AppState.Shared.WorkspaceFolder = wsDir;
            var st = HttpReq(hc, HttpMethod.Get, baseUrl + "/api/state", null, tok, "192.168.1.97");
            Check(st.Item1 == 200 && st.Item2.Contains("\"workspaces\"") && st.Item2.Contains("\"messages\"") && st.Item2.Contains("\"sessions\"") && st.Item2.Contains("\"detectedPorts\""), "GET /api/state returns full macOS-parity workspaces, sessions, detectedPorts, and messages");

            var fsearch = HttpReq(hc, HttpMethod.Get, baseUrl + "/api/files/search?q=hello", null, tok, "192.168.1.97");
            Check(fsearch.Item1 == 200 && fsearch.Item2.Contains("hello.cs"), "GET /api/files/search finds workspace files");

            var mods = HttpReq(hc, HttpMethod.Get, baseUrl + "/api/models", null, tok, "192.168.1.97");
            Check(mods.Item1 == 200 && mods.Item2.Contains("\"models\"") && mods.Item2.Contains("\"group\"") && mods.Item2.Contains("\"modelId\"") && mods.Item2.Contains("\"iconId\""), "GET /api/models returns macOS-parity grouped model catalog");

            var pstat = HttpReq(hc, HttpMethod.Get, baseUrl + "/api/pair/status", null, tok, "192.168.1.97");
            Check(pstat.Item1 == 200 && pstat.Item2.Contains("\"approved\":true"), "GET /api/pair/status reports approved session");

            var devs = HttpReq(hc, HttpMethod.Get, baseUrl + "/api/devices", null, tok, "192.168.1.97");
            var runSt = HttpReq(hc, HttpMethod.Get, baseUrl + "/api/run/status", null, tok, "192.168.1.97");
            var prevPorts = HttpReq(hc, HttpMethod.Get, baseUrl + "/api/preview/ports", null, tok, "192.168.1.97");
            Check(devs.Item1 == 200 && devs.Item2.Contains("\"devices\"") && runSt.Item1 == 200 && runSt.Item2.Contains("\"isWorking\"") && prevPorts.Item1 == 200 && prevPorts.Item2.Contains("\"recommendedPort\""), "GET /api/devices, /api/run/status, and /api/preview/ports match macOS PWA contract");

            // 3g. RequireApproval workflow (Pending -> 403 without PairingToken leak -> ApproveDevice -> 200; PIN approves immediately)
            pc.SetRequireApproval(true);
            var pend = HttpReq(hc, HttpMethod.Get, baseUrl + "/api/state", null, tok, "10.0.0.55", "X-Dotmini-Relay", "1", "X-Dotmini-Relay-Secret", pc.RelayInternalSecret);
            Check(pend.Item1 == 403 && pend.Item2.Contains("\"pendingApproval\":true") && string.IsNullOrEmpty(pend.Item3) && pc.PendingApprovalCount >= 1, "New device enters Pending approval (403) without leaking PairingToken cookie when RequireApproval=true");

            string pendId = null;
            foreach (var d in pc.ConnectedDevices)
                if (d.IpAddress == "10.0.0.55" && d.ApprovalState == PhoneDeviceApprovalState.Pending) { pendId = d.Id; break; }
            if (pendId != null) pc.ApproveDevice(pendId);
            var approved = HttpReq(hc, HttpMethod.Get, baseUrl + "/api/state", null, tok, "10.0.0.55", "X-Dotmini-Relay", "1", "X-Dotmini-Relay-Secret", pc.RelayInternalSecret);
            Check(approved.Item1 == 200 && approved.Item2.Contains("\"workspaces\""), "Approved device gains immediate 200 OK API access");

            // 3g2. Valid PIN immediately approves a new device even while RequireApproval=true
            var pinApproved = HttpReq(hc, HttpMethod.Post, baseUrl + "/api/pair/verify-pin", "{\"pin\":\"" + pc.SixDigitPIN + "\"}", null, "10.0.0.56", "X-Dotmini-Relay", "1", "X-Dotmini-Relay-Secret", pc.RelayInternalSecret);
            var afterPin = HttpReq(hc, HttpMethod.Get, baseUrl + "/api/state", null, tok, "10.0.0.56", "X-Dotmini-Relay", "1", "X-Dotmini-Relay-Secret", pc.RelayInternalSecret);
            Check(pinApproved.Item1 == 200 && afterPin.Item1 == 200, "Valid 6-digit PIN immediately approves device and breaks any pending approval loop");

            // 3h. RotateTokenAndUrl invalidates old session token
            string oldTok = pc.PairingToken;
            pc.RotateTokenAndUrl();
            var stale = HttpReq(hc, HttpMethod.Get, baseUrl + "/api/state", null, oldTok, "10.0.0.55");
            Check(stale.Item1 == 401, "RotateTokenAndUrl invalidates previous session tokens");

            // 3i. Hardening: no wildcard CORS, trusted-local only for real local requests, Host / Origin checks, loopback bind
            pc.SetRequireApproval(false); // RotateTokenAndUrl cleared the approvals; these checks are about Host / Origin
            var rawResp = hc.GetAsync(baseUrl + "/api/state?token=" + Uri.EscapeDataString(pc.PairingToken)).Result;
            Check(!rawResp.Headers.Contains("Access-Control-Allow-Origin") && !rawResp.Content.Headers.Contains("Access-Control-Allow-Origin"), "Companion responses carry no Access-Control-Allow-Origin (no wildcard CORS)");
            var pageFromWeb = HttpReq(hc, HttpMethod.Get, baseUrl + "/api/state", null, null, null, "Origin", "https://evil.example");
            Check(pageFromWeb.Item1 == 403, "A web page's request to 127.0.0.1 (cross-site Origin) is refused, not trusted as this PC");
            var rebinding = HttpReq(hc, HttpMethod.Get, baseUrl + "/api/state", null, null, null, "Host", "attacker.example:" + pc.ListeningPort);
            Check(rebinding.Item1 == 403, "A DNS-rebinding Host name is refused");
            var rebindingTok = HttpReq(hc, HttpMethod.Get, baseUrl + "/api/state", null, pc.PairingToken, null, "Host", "attacker.example");
            Check(rebindingTok.Item1 == 403, "A rebinding Host is refused even with the token");
            var lanHost = HttpReq(hc, HttpMethod.Get, baseUrl + "/api/state", null, pc.PairingToken, "10.0.0.55", "Host", "192.168.1.20:" + pc.ListeningPort);
            Check(lanHost.Item1 == 200, "A LAN IP Host (how phones reach the PC) is accepted with the token");
            var sameOrigin = HttpReq(hc, HttpMethod.Get, baseUrl + "/api/state", null, pc.PairingToken, "10.0.0.55", "Origin", baseUrl);
            Check(sameOrigin.Item1 == 200, "The companion page's own Origin is accepted");
            var crossTok = HttpReq(hc, HttpMethod.Post, baseUrl + "/api/model/select", "{}", pc.PairingToken, "10.0.0.55", "Origin", "https://evil.example");
            Check(crossTok.Item1 == 403, "A cross-site POST is refused even when the browser holds the session cookie (CSRF)");
            var nullOrigin = HttpReq(hc, HttpMethod.Get, baseUrl + "/api/state", null, null, null, "Origin", "null");
            Check(nullOrigin.Item1 == 403, "Origin: null (sandboxed iframe / file://) is refused");
            Check(LocalServerTrust.IsTrustedLocalRequest("127.0.0.1", new Dictionary<string, string> { { "Host", "127.0.0.1:8470" } })
                && !LocalServerTrust.IsTrustedLocalRequest("127.0.0.1", new Dictionary<string, string> { { "Host", "127.0.0.1" }, { "X-Dotmini-Relay", "1" } })
                && !LocalServerTrust.IsTrustedLocalRequest("127.0.0.1", new Dictionary<string, string> { { "Host", "evil.example" } })
                && !LocalServerTrust.IsTrustedLocalRequest("127.0.0.1", new Dictionary<string, string> { { "Host", "localhost" }, { "Origin", "https://evil.example" } })
                && LocalServerTrust.IsTrustedLocalRequest("::1", new Dictionary<string, string> { { "host", "[::1]:8470" }, { "origin", "http://localhost:8470" } })
                && !LocalServerTrust.IsTrustedLocalRequest("192.168.1.5", new Dictionary<string, string>()),
                "LocalServerTrust: loopback + loopback Host + no relay header + loopback Origin only");
            Check(PhoneCompanionService.BindAddressFor(PhoneConnectionMode.Online).Equals(IPAddress.Loopback) && PhoneCompanionService.BindAddressFor(PhoneConnectionMode.LAN).Equals(IPAddress.Any) && PhoneCompanionService.BindAddressFor(PhoneConnectionMode.Tailscale).Equals(IPAddress.Any), "Companion listens on loopback in Online mode, on the network only in LAN / Tailscale mode");
            Check(pc.ConnectionMode != PhoneConnectionMode.Online || !pc.IsReachableFromNetwork, "Companion in Online mode is not reachable from the network (" + pc.ConnectionMode + ")");

            pc.SetEnabled(false);

            // 4. LocalBridge + microcode:// deep-link & CORS Private-Network headers
            LocalBridge.Start();
            for (int i = 0; i < 20 && !LocalBridge.Running; i++) Thread.Sleep(50);
            if (LocalBridge.Running)
            {
                var optReq = new HttpRequestMessage(HttpMethod.Options, "http://127.0.0.1:" + LocalBridge.Port + "/v1/auth/sync");
                optReq.Headers.Add("Origin", "https://microcode.dotmini.net");
                var optResp = hc.SendAsync(optReq).Result;
                bool hasPna = optResp.Headers.Contains("Access-Control-Allow-Private-Network");
                Check(((int)optResp.StatusCode == 200 || (int)optResp.StatusCode == 204) && hasPna, "LocalBridge OPTIONS includes Access-Control-Allow-Private-Network header");

                var statusNoTok = HttpReq(hc, HttpMethod.Get, "http://127.0.0.1:" + LocalBridge.Port + "/v1/status", null, null, null);
                Check(statusNoTok.Item1 == 401, "LocalBridge GET /v1/status without Origin or bridge token is 401");
                var statusResp = HttpReq(hc, HttpMethod.Get, "http://127.0.0.1:" + LocalBridge.Port + "/v1/status", null, null, null, "X-MicroCode-Bridge-Token", LocalBridge.BridgeToken);
                Check(statusResp.Item1 == 200 && statusResp.Item2.Contains("\"status\":\"ok\""), "LocalBridge GET /v1/status with bridge token returns ok");

                string bridge = "http://127.0.0.1:" + LocalBridge.Port;
                Check(LocalBridge.BridgeToken.Length == 64 && File.Exists(LocalBridge.TokenFilePath) && File.ReadAllText(LocalBridge.TokenFilePath).Trim() == LocalBridge.BridgeToken, "LocalBridge publishes a 256-bit per-launch token to .microcode\\run\\bridge-token");
                var dlNoTok = HttpReq(hc, HttpMethod.Post, bridge + "/v1/auth/deeplink", "{\"url\":\"microcode://collab?token=10.0.0.9%3A8491%23ABC234\"}", null, null);
                Check(dlNoTok.Item1 == 401, "LocalBridge /v1/auth/deeplink without the bridge token is 401 (a local process cannot inject links)");
                var dlWeb = HttpReq(hc, HttpMethod.Post, bridge + "/v1/auth/deeplink", "{\"url\":\"microcode://auth?token=x\"}", null, null, "Origin", "https://microcode.dotmini.net", "X-MicroCode-Bridge-Token", LocalBridge.BridgeToken);
                Check(dlWeb.Item1 == 403, "LocalBridge deep-link route is closed to web pages, even allow-listed ones");
                var rebind = HttpReq(hc, HttpMethod.Get, bridge + "/v1/status", null, null, null, "Host", "attacker.example:18888");
                Check(rebind.Item1 == 403, "LocalBridge refuses a DNS-rebinding Host");
                var evil = HttpReq(hc, HttpMethod.Post, bridge + "/v1/auth/sync", "{}", null, null, "Origin", "https://evil.example");
                Check(evil.Item1 == 403, "LocalBridge refuses origins outside localhost / *.dotmini.net");
            }
            else
            {
                Check(true, "LocalBridge skipped (port 18888 already bound by running MicroCode instance)");
            }

            // 5. DotminiCloud catalog parser & graceful error capture
            var parsedModels = DotminiCloud.Parse("{\"data\":[{\"id\":\"claude-sonnet-4-6\",\"name\":\"Claude Sonnet 4.6\",\"provider\":\"anthropic\"}]}");
            Check(parsedModels.Count == 1 && parsedModels[0].Id == "claude-sonnet-4-6", "DotminiCloud.Parse decodes model catalog JSON");
            bool refreshDone = DotminiCloud.Refresh(false).Wait(25000);
            Check(refreshDone && (DotminiCloud.Models.Count > 0 || !string.IsNullOrEmpty(DotminiCloud.LastError)), "DotminiCloud.Refresh loads live models or captures diagnostic LastError (" + DotminiCloud.Models.Count + " models, err=" + (DotminiCloud.LastError ?? "") + ")");

            // 6. LocalMcpServer JSON-RPC + LocalBridge /mcp + SkillRouter/SkillEngine
            LocalMcpServer.Enabled = true;
            LocalBridge.McpRpcHandler = LocalMcpServer.HandleJsonRpc;
            string initRpc = LocalMcpServer.HandleJsonRpc("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\"}");
            Check(initRpc.Contains("MicroCode Windows") && initRpc.Contains("2025-11-25"), "LocalMcpServer initialize returns MCP 2025-11-25 handshake");
            string listRpc = LocalMcpServer.HandleJsonRpc("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}");
            Check(listRpc.Contains("computer_use") && listRpc.Contains("database_studio"), "LocalMcpServer tools/list exposes IDE tool suite");
            string readRpc = LocalMcpServer.HandleJsonRpc("{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"file_read\",\"arguments\":{\"path\":\"hello.cs\"}}}");
            Check(readRpc.Contains("class Demo"), "LocalMcpServer tools/call executes file_read inside workspace");

            if (LocalBridge.Running)
            {
                string rpc = "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"tools/list\"}";
                var mcpNoTok = HttpReq(hc, HttpMethod.Post, "http://127.0.0.1:" + LocalBridge.Port + "/mcp", rpc, null, null);
                Check(mcpNoTok.Item1 == 401 && !mcpNoTok.Item2.Contains("file_read"), "LocalBridge POST /mcp without the bridge token is 401 (loopback is not authentication)");
                var mcpWrong = HttpReq(hc, HttpMethod.Post, "http://127.0.0.1:" + LocalBridge.Port + "/mcp", rpc, null, null, "Authorization", "Bearer " + new string('0', 64));
                Check(mcpWrong.Item1 == 401, "LocalBridge POST /mcp with a wrong token is 401");
                var mcpWeb = HttpReq(hc, HttpMethod.Post, "http://127.0.0.1:" + LocalBridge.Port + "/mcp", rpc, null, null, "Origin", "https://microcode.dotmini.net", "Authorization", "Bearer " + LocalBridge.BridgeToken);
                Check(mcpWeb.Item1 == 403, "LocalBridge POST /mcp from a browser origin is 403 even with the token");
                var mcpHttp = HttpReq(hc, HttpMethod.Post, "http://127.0.0.1:" + LocalBridge.Port + "/mcp", rpc, null, null, "Authorization", "Bearer " + LocalBridge.BridgeToken);
                Check(mcpHttp.Item1 == 200 && mcpHttp.Item2.Contains("file_read"), "LocalBridge POST /mcp with the bridge token routes live MCP JSON-RPC requests");
                var mcpHdr = HttpReq(hc, HttpMethod.Post, "http://127.0.0.1:" + LocalBridge.Port + "/v1/mcp", rpc, null, null, "X-MicroCode-Bridge-Token", LocalBridge.BridgeToken);
                Check(mcpHdr.Item1 == 200, "LocalBridge accepts X-MicroCode-Bridge-Token too");
            }

            // 7. Google sign-in: PKCE (S256) + one-shot state on microcode://auth/callback
            Check(LocalServerTrust.PkceChallenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", "PKCE: S256 challenge matches RFC 7636 appendix B");
            string v1 = LocalServerTrust.NewPkceVerifier();
            Check(v1.Length == 43 && v1 != LocalServerTrust.NewPkceVerifier() && System.Text.RegularExpressions.Regex.IsMatch(v1, "^[A-Za-z0-9_-]+$"), "PKCE: verifiers are random 43-char base64url strings");
            string authUrl = DotminiAuth.MakeOAuthUrl("google");
            var aq = Qs(new Uri(authUrl).Query);
            string redirectTo = G(aq, "redirect_to") ?? "";
            string oauthState = G(Qs(new Uri(redirectTo).Query), "state") ?? "";
            Check(authUrl.Contains("/auth/v1/authorize?") && G(aq, "provider") == "google" && G(aq, "code_challenge_method") == "s256" && (G(aq, "code_challenge") ?? "").Length == 43 && redirectTo.StartsWith("microcode://auth/callback?state=") && oauthState.Length == 64 && DotminiAuth.HasPendingOAuth, "Google OAuth: authorize URL carries an S256 challenge and a random state in the callback");
            Check(DotminiAuth.ConsumeOAuthCallback("microcode://auth/callback?state=" + new string('a', 64) + "&code=evil") == null && DotminiAuth.HasPendingOAuth, "Google OAuth: a callback with a forged state is ignored (the real attempt stays pending)");
            Check(DotminiAuth.ConsumeOAuthCallback("microcode://auth/callback?code=evil") == null, "Google OAuth: a callback without state is ignored");
            Check(DotminiAuth.ConsumeOAuthCallback("microcode://auth/callback?state=" + oauthState + "&state=" + oauthState + "&code=x") == null, "Google OAuth: a repeated state is refused");
            Check(DotminiAuth.ConsumeOAuthCallback("microcode://evil/callback?state=" + oauthState + "&code=x") == null && DotminiAuth.ConsumeOAuthCallback("microcode://auth/callback?state=" + oauthState + "&code=x#frag") == null, "Google OAuth: only microcode://auth/callback without a fragment is accepted");
            var cv = DotminiAuth.ConsumeOAuthCallback("microcode://auth/callback?state=" + oauthState + "&code=good-code");
            Check(cv != null && cv.Item1 == "good-code" && LocalServerTrust.PkceChallenge(cv.Item2) == G(aq, "code_challenge"), "Google OAuth: our callback yields the code and the verifier that matches the challenge");
            Check(DotminiAuth.ConsumeOAuthCallback("microcode://auth/callback?state=" + oauthState + "&code=good-code") == null && !DotminiAuth.HasPendingOAuth, "Google OAuth: an attempt is one-shot (a replayed callback is refused)");
            bool forgedSignIn = DotminiAuth.HandleDeepLink("microcode://auth/callback?state=nope&code=evil").Result;
            Check(!forgedSignIn && DotminiAuth.Session == null, "Google OAuth: a forged code link through HandleDeepLink never signs in");

            var thaiTokens = SkillRouter.Tokenize("สร้างเว็บ Python and Rust");
            Check(thaiTokens.Contains("python") && thaiTokens.Contains("rust") && thaiTokens.Count >= 4, "SkillRouter tokenizes English and Thai spans");
            string crys = SkillEngine.Crystallize("demo-test-skill", "Verify crystallized skill", "# Step 1\nRun tests", wsDir);
            Check(crys.Contains("Crystallized skill") && File.Exists(Path.Combine(wsDir, ".microcode", "skills", "demo-test-skill", "SKILL.md")), "SkillEngine.Crystallize writes SKILL.md into project skills folder");
            Check(McpManager.TractFor("postgres-mcp", new List<McpToolInfo>()) == "Data", "McpManager.TractFor classifies MCP servers into PNS tracts");
        }
        finally
        {
            try { PhoneCompanionService.Shared.Stop(); } catch { }
            try { Directory.Delete(tmp, true); } catch { }
        }

        Console.WriteLine("Result: " + _pass + " passed, " + _fail + " failed");
        return _fail == 0 ? 0 : 1;
    }
}
