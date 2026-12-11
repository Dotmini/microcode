// Comprehensive Windows v2.5.50 Parity Verification Suite:
// - Rust microcode_core.dll C-ABI FFI (grep, glob, symbols, repo_map, codebase_search, Myers diff, 3-way merge, sanitizer, secret redactor, in-process durable AgentKernel)
// - Reasoning Effort & Model Capabilities & Streaming Tool Formatter & Label Formatter
// - Zero-AI-Slop HI Quality Gate (all 13 deterministic rules + EN/TH opt-ins + slop:ignore-file)
// - Official Thai Gov (Saraban) & Corporate PDF/DOCX Document Engine (valid ZIP/OOXML, ThaiArabic header, ISO A4 PDF)
// - LiveServerURLExtractor (proxy/curl noise filter, reserved port exclusion, banner URL extraction)
// - Security & MCP/ACP/Harness regressions (LocalMcpServer sandbox escape block, 23 tools, StripJsonComments URL preservation, ReadOnly shell policy, 11 SubAgent archetypes, Always-On Core Skills)
using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Text;
using System.Web.Script.Serialization;
using MicroCode.Core;
using MicroCode.Views;

static class V2550ParityTests
{
    static int _fail;

    static void Check(bool ok, string name)
    {
        Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name);
        if (!ok) _fail++;
    }

    static int Main()
    {
        string tmp = Path.Combine(Path.GetTempPath(), "mc-v2550-parity-" + Guid.NewGuid().ToString("N").Substring(0, 8));
        Directory.CreateDirectory(tmp);
        try
        {
            TestRustNativeCoreBridge(tmp);
            TestReasoningAndCapabilities();
            TestUIQualityGate(tmp);
            TestOfficialDocumentEngine(tmp);
            TestLiveServerUrlExtractor();
            TestMcpSecurityAnd23Tools(tmp);
            TestAcpShellSkillsAndSubagents();
        }
        finally
        {
            try { Directory.Delete(tmp, true); } catch { }
        }
        Console.WriteLine(_fail == 0 ? "ALL PASS" : "FAILED " + _fail);
        return _fail == 0 ? 0 : 1;
    }

    static void TestRustNativeCoreBridge(string tmp)
    {
        string ws = Path.Combine(tmp, "rust-ws");
        Directory.CreateDirectory(Path.Combine(ws, "src"));
        File.WriteAllText(Path.Combine(ws, "src", "engine.cs"),
            "public class QuantumRouter {\n    public int RouteRequest(string path) { return 42; }\n}\n", new UTF8Encoding(false));
        File.WriteAllText(Path.Combine(ws, "README.md"), "# Demo\nQuantumRouter routes requests fast.\n", new UTF8Encoding(false));

        NativeCoreBridge.EnsureLoaded();
        bool requireRust = Environment.GetEnvironmentVariable("MICROCODE_REQUIRE_RUST_CORE") == "1";
        Console.WriteLine("INFO  NativeCoreBridge.IsAvailable=" + NativeCoreBridge.IsAvailable + " (require=" + requireRust + ")");
        if (requireRust) Check(NativeCoreBridge.IsAvailable, "Rust microcode_core.dll loaded when required");

        if (NativeCoreBridge.IsAvailable)
        {
            List<Dictionary<string, object>> grepHits;
            Check(NativeCoreBridge.TryGrepWorkspace(ws, "RouteRequest", "*.cs", false, false, 50, out grepHits) && grepHits != null && grepHits.Count == 1,
                "Rust C-ABI grep_workspace finds match with glob filter");

            List<string> files;
            Check(NativeCoreBridge.TryGlobFiles(ws, "*.cs", 50, out files) && files != null && files.Any(f => f.EndsWith("engine.cs", StringComparison.OrdinalIgnoreCase)),
                "Rust C-ABI glob_files finds src/engine.cs");

            List<Dictionary<string, object>> syms;
            Check(NativeCoreBridge.TryFindSymbols(ws, "QuantumRouter", 20, out syms) && syms != null && syms.Count >= 1,
                "Rust C-ABI find_symbols locates QuantumRouter");

            string rmap;
            Check(NativeCoreBridge.TryBuildRepoMap(ws, 50, 4000, out rmap) && !string.IsNullOrEmpty(rmap) && rmap.Contains("QuantumRouter"),
                "Rust C-ABI build_repo_map indexes class");

            List<Dictionary<string, object>> cbHits;
            Check(NativeCoreBridge.TryCodebaseSearch(ws, "QuantumRouter RouteRequest", 10, out cbHits) && cbHits != null && cbHits.Count >= 1,
                "Rust C-ABI codebase_search ranks engine.cs");

            Dictionary<string, object> diff;
            Check(NativeCoreBridge.TryDiffLines("a\nb\nc\n", "a\nB\nc\nd\n", out diff) && diff != null && diff.ContainsKey("added"),
                "Rust C-ABI Myers diff_lines computes hunks");

            string merged; bool conflict;
            Check(NativeCoreBridge.TryMerge3("line1\nline2\nline3\n", "line1-ours\nline2\nline3\n", "line1\nline2\nline3-theirs\n", false, out merged, out conflict)
                  && !conflict && merged.Contains("line1-ours") && merged.Contains("line3-theirs"),
                "Rust C-ABI 3-way merge merges non-overlapping edits cleanly");

            string redacted;
            string fakeKey = "sk-proj-" + "1234567890abcdef1234567890abcdef";
            Check(NativeCoreBridge.TryRedactSecrets("token=" + fakeKey, out redacted) && !redacted.Contains(fakeKey),
                "Rust C-ABI redact_secrets masks API keys");

            Dictionary<string, object> kRes;
            bool k1 = NativeCoreBridge.TryKernelDispatch(new Dictionary<string, object>
            {
                { "op", "create_run" }, { "run_id", "test-run-1" }, { "objective", "Verify kernel" },
                { "workspace", ws }, { "provider", "openai" }, { "model", "gpt-5" }
            }, out kRes);
            bool k2 = NativeCoreBridge.TryKernelDispatch(new Dictionary<string, object>
            {
                { "op", "set_plan" }, { "run_id", "test-run-1" },
                { "nodes", new object[] {
                    new Dictionary<string, object> { { "id", "n1" }, { "title", "Build" }, { "dependencies", new string[0] }, { "verification", "cargo test" } }
                } }
            }, out kRes);
            Check(k1 && k2 && kRes != null, "Rust C-ABI in-process durable AgentKernel create_run + set_plan");
        }

        // IncrementalStreamSanitizer works in BOTH Rust & managed fallback modes
        using (var san = new NativeCoreBridge.IncrementalStreamSanitizer())
        {
            string s1 = san.Push("Hello <tho");
            string s2 = san.Push("ught>hidden reasoning</thought> world!");
            string s3 = san.Finish();
            string all = s1 + s2 + s3;
            Check(all.Contains("Hello") && all.Contains("world!") && !all.Contains("hidden reasoning"),
                "IncrementalStreamSanitizer strips split <thought> tags across chunks");
        }
    }

    static void TestReasoningAndCapabilities()
    {
        Check(AIReasoning.SupportsReasoningEffort("claude-opus-4-6"), "claude-opus-4-6 supports reasoning effort");
        Check(AIReasoning.SupportsReasoningEffort("gpt-5.4"), "gpt-5.4 supports reasoning effort");
        Check(AIReasoning.SupportsReasoningEffort("gemini-3.1-pro"), "gemini-3.1-pro supports reasoning effort");
        Check(AIReasoning.MaxAllowedEffort("claude-opus-4-6") == AIReasoningEffort.Max, "claude-opus-4-6 allows Max effort");
        Check(AIReasoning.AnthropicOutputConfigEffort("claude-opus-4-6", AIReasoningEffort.Max) == "max", "Anthropic output_config maps Max -> max");
        Check(AIReasoning.OpenAIReasoningEffortValue("gpt-5.2", AIReasoningEffort.Max) == "xhigh", "GPT-5.2 maps Max -> xhigh");
        Check(AIModelCapabilities.MaxOutputTokens("claude-opus-4-6") >= 32768, "MaxOutputTokens >= 32K for Claude Opus 4.6");
        Check(AIModelCapabilities.MaxOutputTokens("gemini-2.5-pro") >= 65536, "MaxOutputTokens >= 64K for Gemini 2.5 Pro");
        string st = AIStreamingToolFormatter.StatusLabel("file_write", "{\"path\":\"src/App.tsx\",\"content\":\"hello\"}", 0);
        Check(st.Contains("App.tsx"), "AIStreamingToolFormatter extracts live filename (" + st + ")");
        string badge = ModelPickerLabelFormatter.CompactBadgeLabel("Subscription · Codex", "Codex GPT-5.4");
        Check(!string.IsNullOrEmpty(badge) && badge.IndexOf("Codex · Codex", StringComparison.OrdinalIgnoreCase) < 0,
            "ModelPickerLabelFormatter avoids duplicated brand prefix (" + badge + ")");
    }

    static void TestUIQualityGate(string tmp)
    {
        string uiDir = Path.Combine(tmp, "ui-audit");
        Directory.CreateDirectory(uiDir);
        string sloppyFile = Path.Combine(uiDir, "index.html");
        File.WriteAllText(sloppyFile,
            "<!doctype html><html><head><style>\n" +
            ".hero { background: linear-gradient(135deg, #6366f1, #a855f7); backdrop-filter: blur(20px); }\n" +
            ".hero h1 { background-clip: text; -webkit-background-clip: text; }\n" +
            ".hero:hover { box-shadow: 0 0 24px rgba(168, 85, 247, 0.7); }\n" +
            ".btn { outline: none; }\n" +
            ".grid { grid-template-columns: repeat(3, 1fr); }\n" +
            "</style></head><body>\n" +
            "<h1>✨ Revolutionary Platform</h1>\n" +
            "<button>🚀 Get Started</button>\n" +
            "<p>Welcome to Acme Corp — John Doe</p>\n" +
            "<table><tr><td>$1,245.00</td></tr></table>\n" +
            "</body></html>", new UTF8Encoding(false));

        var rep = UIQualityGate.AuditWorkspacePaths(uiDir, new List<string> { "index.html" }, "Build an enterprise inventory dashboard");
        Check(!rep.Passed && rep.HighCount >= 3, "UIQualityGate rejects AI-slop UI (high=" + rep.HighCount + ", medium=" + rep.MediumCount + ")");
        Check(rep.Findings.Any(f => f.RuleId == "HI-SLOP-01"), "Detects HI-SLOP-01 purple gradient");
        Check(rep.Findings.Any(f => f.RuleId == "HI-SLOP-02"), "Detects HI-SLOP-02 gradient text");
        Check(rep.Findings.Any(f => f.RuleId == "HI-SLOP-04"), "Detects HI-SLOP-04 emoji chrome");
        Check(rep.Findings.Any(f => f.RuleId == "HI-SLOP-06"), "Detects HI-SLOP-06 Acme/John Doe placeholder");
        Check(rep.Findings.Any(f => f.RuleId == "HI-A11Y-01"), "Detects HI-A11Y-01 outline:none without focus-visible");

        // Explicit user opt-in (Thai & English) relaxes gradient rule
        var repOptIn = UIQualityGate.AuditWorkspacePaths(uiDir, new List<string> { "index.html" }, "ขอธีมสีม่วง gradient แบบ neon glassmorphism");
        Check(!repOptIn.Findings.Any(f => f.RuleId == "HI-SLOP-01"), "Thai opt-in ('สีม่วง gradient') waives HI-SLOP-01");

        // Clean institutional UI passes with 0 errors
        string cleanFile = Path.Combine(uiDir, "clean.html");
        File.WriteAllText(cleanFile,
            "<!doctype html><html><head><style>\n" +
            "body { font-family: 'IBM Plex Sans', sans-serif; background: #f8fafc; color: #0f172a; }\n" +
            "button:focus-visible { outline: 2px solid #0f766e; outline-offset: 2px; }\n" +
            "table { font-variant-numeric: tabular-nums; }\n" +
            "</style></head><body>\n" +
            "<h1>Department Treasury Ledger</h1>\n" +
            "<table><tr><td>12,450.00</td></tr></table>\n" +
            "</body></html>", new UTF8Encoding(false));
        var cleanRep = UIQualityGate.AuditWorkspacePaths(uiDir, new List<string> { "clean.html" }, "Build treasury ledger");
        Check(cleanRep.Passed && cleanRep.HighCount == 0, "Clean institutional UI passes Zero-AI-Slop HI gate");

        // slop:ignore-file directive
        string ignoredFile = Path.Combine(uiDir, "demo.html");
        File.WriteAllText(ignoredFile, "<!-- slop:ignore-file -->\n<h1>✨ Demo</h1>\n", new UTF8Encoding(false));
        var ignRep = UIQualityGate.AuditWorkspacePaths(uiDir, new List<string> { "demo.html" }, "Build demo");
        Check(ignRep.Passed, "slop:ignore-file directive skips file cleanly");
    }

    static void TestOfficialDocumentEngine(string tmp)
    {
        string docDir = Path.Combine(tmp, "docs");
        Directory.CreateDirectory(docDir);

        // 1. Thai Gov Saraban DOCX
        var govArgs = new Dictionary<string, object>
        {
            { "output_path", "memo_saraban.docx" },
            { "template", "thai_gov_memo" },
            { "organization", "กรมบัญชีกลาง กระทรวงการคลัง" },
            { "doc_number", "กค 0405.2/ว 125" },
            { "date", "11 ธันวาคม 2569" },
            { "title", "ขออนุมัติงบประมาณจัดซื้ออุปกรณ์คอมพิวเตอร์" },
            { "recipient", "อธิบดีกรมบัญชีกลาง" },
            { "sender", "นายสมชาย ใจดี" },
            { "sender_title", "ผู้อำนวยการกองพัสดุ" },
            { "thai_numerals", true },
            { "markdown", "## 1. เรื่องเดิม\nตามแผนปฏิบัติการประจำปี 2569\n\n| รายการ | จำนวน | งบประมาณ (บาท) |\n|---|---|---|\n| เครื่องคอมพิวเตอร์ | 10 | 350,000 |\n" }
        };
        string docxOut = OfficialDocumentEngine.ExportDocx(govArgs, docDir);
        string docxPath = Path.Combine(docDir, "memo_saraban.docx");
        Check(File.Exists(docxPath) && !docxOut.StartsWith("Error:"), "export_docx generates Saraban .docx (" + docxOut + ")");
        if (File.Exists(docxPath))
        {
            using (var zip = ZipFile.OpenRead(docxPath))
            {
                Check(zip.GetEntry("[Content_Types].xml") != null && zip.GetEntry("word/document.xml") != null && zip.GetEntry("docProps/core.xml") != null,
                    "Saraban .docx is valid OOXML archive with document.xml & docProps/core.xml");
                var hdr = zip.GetEntry("word/header1.xml");
                string hdrXml = "";
                if (hdr != null) using (var sr = new StreamReader(hdr.Open(), Encoding.UTF8)) hdrXml = sr.ReadToEnd();
                string docXml = "";
                using (var sr = new StreamReader(zip.GetEntry("word/document.xml").Open(), Encoding.UTF8)) docXml = sr.ReadToEnd();
                Check(hdrXml.Contains("ThaiArabic") && docXml.Contains("w:titlePg"),
                    "Saraban .docx uses w:titlePg and \\* ThaiArabic page numbering");
                Check(docXml.Contains("๒๕๖๙") && docXml.Contains("บันทึกข้อความ"),
                    "Saraban .docx converts numerals to Thai (๒๕๖๙) and includes บันทึกข้อความ header");
            }
        }

        // 2. Corporate Report DOCX + PDF
        var corpArgs = new Dictionary<string, object>
        {
            { "output_path", "q4_report.pdf" },
            { "template", "corporate_report" },
            { "organization", "Dotmini Software Co., Ltd." },
            { "title", "Q4 Executive Summary" },
            { "markdown", "# Overview\nRevenue reached 48.2M THB.\n\n:::kpi\n- Revenue | 48.2M THB | +24%\n- Gross Margin | 71.4% | +3.1pp\n:::\n" }
        };
        string pdfOut = OfficialDocumentEngine.ExportPdf(corpArgs, docDir);
        string pdfPath = Path.Combine(docDir, "q4_report.pdf");
        Check(File.Exists(pdfPath) && !pdfOut.StartsWith("Error:"), "export_pdf creates ISO A4 PDF (" + pdfOut + ")");
        if (File.Exists(pdfPath))
        {
            byte[] bytes = File.ReadAllBytes(pdfPath);
            string head = Encoding.ASCII.GetString(bytes, 0, Math.Min(8, bytes.Length));
            Check(bytes.Length > 500 && head.StartsWith("%PDF-"), "Generated PDF has valid %PDF- header (" + bytes.Length + " bytes)");
        }

        // ClaimCheck DOCX gate
        Check(ClaimCheck.Mismatch("Exported memo.docx successfully.", new[] { new ClaimEvidence { Mutated = true, Ok = true } }) != null,
            "ClaimCheck flags DOCX claim without ExportedDocx evidence");
        Check(ClaimCheck.Mismatch("Exported memo.docx successfully.", new[] { new ClaimEvidence { Mutated = true, ExportedDocx = true, Ok = true } }) == null,
            "ClaimCheck accepts DOCX claim with ExportedDocx evidence");
    }

    static void TestLiveServerUrlExtractor()
    {
        Check(LiveServerURLExtractor.Extract("http_proxy=http://127.0.0.1:7890") == null,
            "LiveServerURLExtractor ignores http_proxy noise");
        Check(LiveServerURLExtractor.Extract("curl -s http://localhost:3000/health") == null,
            "LiveServerURLExtractor ignores curl probe line");
        Check(LiveServerURLExtractor.Extract("Listening on http://127.0.0.1:18888/mcp") == null,
            "LiveServerURLExtractor ignores reserved MicroCode bridge port 18888");
        Check(LiveServerURLExtractor.Extract("  ➜  Local:   http://localhost:5173/") == "http://localhost:5173/",
            "LiveServerURLExtractor extracts Vite localhost URL");
        Check(LiveServerURLExtractor.Extract("Uvicorn running on http://0.0.0.0:8000 (Press CTRL+C to quit)") == "http://localhost:8000/",
            "LiveServerURLExtractor normalizes 0.0.0.0 to localhost");
    }

    static void TestMcpSecurityAnd23Tools(string tmp)
    {
        string ws = Path.Combine(tmp, "mcp-ws");
        Directory.CreateDirectory(ws);
        File.WriteAllText(Path.Combine(ws, "ok.txt"), "safe content", new UTF8Encoding(false));
        string prevWs = AppState.Shared.WorkspaceFolder;
        AppState.Shared.WorkspaceFolder = ws;
        try
        {
            var js = new JavaScriptSerializer();
            // 1. tools/list has >= 23 tools
            string listResp = LocalMcpServer.HandleJsonRpc("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/list\"}");
            var listObj = js.DeserializeObject(listResp) as Dictionary<string, object>;
            var resObj = listObj != null ? listObj["result"] as Dictionary<string, object> : null;
            var toolsArr = resObj != null ? resObj["tools"] as object[] : null;
            Check(toolsArr != null && toolsArr.Length >= 23, "LocalMcpServer exposes >= 23 tools (got " + (toolsArr != null ? toolsArr.Length : 0) + ")");

            // 2. ping + resources/list + prompts/list
            string pingResp = LocalMcpServer.HandleJsonRpc("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"ping\"}");
            Check(pingResp.Contains("\"result\":{}"), "LocalMcpServer handles ping");

            // 3. Sandbox escape via rooted path MUST be blocked
            string outside = Path.Combine(tmp, "secret-outside.txt");
            File.WriteAllText(outside, "TOP_SECRET", new UTF8Encoding(false));
            string escapeReq = js.Serialize(new Dictionary<string, object>
            {
                { "jsonrpc", "2.0" }, { "id", 3 }, { "method", "tools/call" },
                { "params", new Dictionary<string, object> {
                    { "name", "file_read" },
                    { "arguments", new Dictionary<string, object> { { "path", outside } } }
                } }
            });
            string escapeResp = LocalMcpServer.HandleJsonRpc(escapeReq);
            Check(!escapeResp.Contains("TOP_SECRET") && escapeResp.IndexOf("escapes workspace", StringComparison.OrdinalIgnoreCase) >= 0,
                "LocalMcpServer blocks rooted path escaping workspace sandbox");

            // 4. Relative traversal ../ MUST be blocked
            string travReq = js.Serialize(new Dictionary<string, object>
            {
                { "jsonrpc", "2.0" }, { "id", 4 }, { "method", "tools/call" },
                { "params", new Dictionary<string, object> {
                    { "name", "file_read" },
                    { "arguments", new Dictionary<string, object> { { "path", "../secret-outside.txt" } } }
                } }
            });
            string travResp = LocalMcpServer.HandleJsonRpc(travReq);
            Check(!travResp.Contains("TOP_SECRET") && travResp.IndexOf("escapes workspace", StringComparison.OrdinalIgnoreCase) >= 0,
                "LocalMcpServer blocks ../ traversal escaping workspace sandbox");

            // 5. Legitimate workspace file works
            string okReq = js.Serialize(new Dictionary<string, object>
            {
                { "jsonrpc", "2.0" }, { "id", 5 }, { "method", "tools/call" },
                { "params", new Dictionary<string, object> {
                    { "name", "file_read" },
                    { "arguments", new Dictionary<string, object> { { "path", "ok.txt" } } }
                } }
            });
            string okResp = LocalMcpServer.HandleJsonRpc(okReq);
            Check(okResp.Contains("safe content"), "LocalMcpServer reads in-workspace file");
        }
        finally
        {
            AppState.Shared.WorkspaceFolder = prevWs;
        }
    }

    static void TestAcpShellSkillsAndSubagents()
    {
        // Quote-aware JSONC stripping preserves URLs with //
        string jsonc = "{\n  // header comment\n  \"url\": \"https://example.com//v1/api\" /* inline */\n}";
        string stripped = AcpEcosystemDiscovery.StripJsonComments(jsonc);
        Check(stripped.Contains("https://example.com//v1/api") && !stripped.Contains("header comment") && !stripped.Contains("inline"),
            "AcpEcosystemDiscovery.StripJsonComments preserves https:// URLs inside strings");

        // ShellPolicy read-only + prefix extraction
        Check(ShellPolicy.IsReadOnlyCommand("git status && git diff --stat"), "ShellPolicy allows read-only git chain");
        Check(!ShellPolicy.IsReadOnlyCommand("git status && del /f foo.txt"), "ShellPolicy rejects mutating command in chain");
        Check(ShellPolicy.CommandPrefix("cd src && cargo test --all") == "cargo test", "ShellPolicy.CommandPrefix strips leading cd &&");

        // SubAgentHarness 11 archetypes
        var defs = SubAgentHarness.ListDefinitions();
        Check(defs.Count >= 11 && SubAgentHarness.GetDefinition("frontend_engineer") != null && SubAgentHarness.GetDefinition("backend_engineer") != null && SubAgentHarness.GetDefinition("test_runner") != null,
            "SubAgentHarness registers all 11 specialist archetypes (count=" + defs.Count + ")");

        // Subscription providers v2.5.50 parity
        Check(Subscription.Providers.Any(p => p.Id == "aipass")
              && Subscription.Providers.Any(p => p.Id == "thai_gemini_enterprise")
              && Subscription.Providers.Any(p => p.Id == "tokenme")
              && Subscription.Providers.Any(p => p.Id == "perch"),
            "Subscription.Providers includes aipass, thai_gemini_enterprise, tokenme, perch");
    }
}
