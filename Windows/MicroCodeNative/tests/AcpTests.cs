// ACP host / server and sub-agent harness tests. The test program doubles as a mock ACP agent (`AcpTests.exe --mock-acp-agent acp`):
// a real JSON-RPC 2.0 peer over stdio, so initialize → session/new → session/prompt → session/update, fs/*, terminal/*,
// session/request_permission, session/cancel with a queued prompt, and Stop() all run against a real child process.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;
using MicroCode.Core;
using MicroCode.Views;

static class AcpTests
{
    static int _pass, _fail;

    static void Check(bool ok, string name)
    {
        Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name);
        if (ok) _pass++; else _fail++;
    }

    [STAThread]
    static int Main(string[] args)
    {
        if (args.Length > 0 && args[0] == "--mock-acp-agent") return MockAgent.Run();
        string root = Path.Combine(Path.GetTempPath(), "mc-acp-" + Guid.NewGuid().ToString("N").Substring(0, 8));
        Directory.CreateDirectory(root);
        Defaults.UseDir(Path.Combine(root, "data"));
        try
        {
            TestKindsAndDetection();
            TestBuiltInAdapterIsolationAndShims(root);
            TestProtocolParsing();
            TestNdjsonAndCommandLine();
            TestWorkspaceGuards(root);
            TestLoginShellPathCache();
            TestSessionAgainstMockAgent(root);
            TestSubAgentLimitsAndSwarm(root);
            TestAcpServer(root);
            TestAcpServerProcess(root);
        }
        catch (Exception ex) { Check(false, "unexpected exception: " + ex); }
        finally
        {
            AcpSpawnedProcess.TerminateAllLive();
            try { Directory.Delete(root, true); } catch { }
        }
        Console.WriteLine();
        Console.WriteLine(_pass + " passed, " + _fail + " failed");
        return _fail == 0 ? 0 : 1;
    }

    static void TestBuiltInAdapterIsolationAndShims(string root)
    {
        // 1. RegisterAdapter must never shadow built-in ACP kinds or duplicate ListKnown entries
        int beforeCount = AcpHostService.ListKnown().Count(k => k.Id == "claude");
        AcpHostService.RegisterAdapter("claude", "Claude Code", "claude", "-p {prompt} --output-format text", false);
        AgentConnectionCatalog.ApplySaved();
        int afterClaude = AcpHostService.ListKnown().Count(k => k.Id == "claude");
        int afterCursor = AcpHostService.ListKnown().Count(k => k.Id == "cursor");
        Check(beforeCount == 1 && afterClaude == 1 && afterCursor == 1 && !AcpHostService.ListKnown().Any(k => k.Id == "cursor-agent"),
            "RegisterAdapter & AgentConnectionCatalog.ApplySaved never duplicate or shadow built-in ACP kinds");

        // 2. UnwrapShim handles pnpm %basedir% + extra Node flags before %*
        string shimDir = Path.Combine(root, "shim-test");
        Directory.CreateDirectory(shimDir);
        string fakeNode = Path.Combine(shimDir, "node.exe");
        string fakeJs = Path.Combine(shimDir, "cli.js");
        string pnpmCmd = Path.Combine(shimDir, "claude.cmd");
        File.WriteAllText(fakeNode, "MZ");
        File.WriteAllText(fakeJs, "console.log('ok');");
        File.WriteAllText(pnpmCmd, "@echo off\r\n\"%basedir%\\node.exe\" --no-warnings \"%basedir%\\cli.js\" %*\r\n");
        var unwrapped = AcpCommandLine.UnwrapShim(pnpmCmd);
        Check(unwrapped.HasValue && unwrapped.Value.Key.Equals(fakeNode, StringComparison.OrdinalIgnoreCase)
            && unwrapped.Value.Value.Count == 2 && unwrapped.Value.Value[0] == "--no-warnings"
            && unwrapped.Value.Value[1].Equals(fakeJs, StringComparison.OrdinalIgnoreCase),
            "UnwrapShim supports pnpm %basedir% shims and preserves leading Node flags");

        // 3. PnsOrchestrator.ResolveSelfExecutablePath never returns a .dll when matching .exe exists
        string selfExe = PnsOrchestrator.ResolveSelfExecutablePath();
        Check(!string.IsNullOrEmpty(selfExe) && !selfExe.EndsWith(".dll", StringComparison.OrdinalIgnoreCase),
            "PnsOrchestrator.ResolveSelfExecutablePath resolves native .exe apphost (never .dll)");
    }

    static void TestKindsAndDetection()
    {
        Check(AcpAgentKinds.All.Count == 13, "13 agent kinds (ACPAgentType.allCases)");
        Check(AcpAgentKinds.Find("claude") == AcpAgentKinds.ClaudeCode && AcpAgentKinds.Find("claude_code") == AcpAgentKinds.ClaudeCode && AcpAgentKinds.Find("claudeCode") == AcpAgentKinds.ClaudeCode,
            "kinds resolve by alias, engine id and Swift raw value");
        Check(AcpAgentKinds.Find("cursor").DefaultCommand == "cursor-agent" && AcpAgentKinds.Find("qwen").EngineId == "qwen" && AcpAgentKinds.Find("copilot") != null && AcpAgentKinds.Find("cline") != null && AcpAgentKinds.Find("zed") != null,
            "cursor / copilot / cline / qwen / zed kinds exist");
        var known = AcpHostService.ListKnown();
        Check(new[] { "claude", "codex", "gemini", "agy", "goose", "opencode", "aider", "cursor", "copilot", "cline", "qwen", "zed" }.All(id => known.Any(k => k.Id == id)),
            "ListKnown lists all 12 installable agent kinds");
        Check(AcpAgentDetection.IsAcp("claude-code-acp", null) && AcpAgentDetection.IsAcp("npx", new[] { "@zed-industries/codex-acp@0.3.1" }) && AcpAgentDetection.IsAcp(@"C:\npm\claude-agent-acp.cmd", null)
            && AcpAgentDetection.IsAcp("gemini", new[] { "--experimental-acp" }) && !AcpAgentDetection.IsAcp("claude", new[] { "-p", "hi" }),
            "ACP detection from command line (adapters, npx packages, .cmd shims, flags)");
        var stripped = AcpAgentDetection.StripEffortArguments(new List<string> { "--effort", "high", "--x", "--effort=low", "--effort", "--y" });
        Check(string.Join(" ", stripped) == "--x --y", "--effort stripped by index (" + string.Join(" ", stripped) + ")");
        Check(AcpAdapterResolver.InstallCommand(AcpAgentKinds.ClaudeCode).Contains("claude-code-acp") && AcpAdapterResolver.InstallCommand(AcpAgentKinds.Aider) == null,
            "adapter install commands only for kinds with ACP adapters");
        Check(AcpAgentSession.SanitizeCodexModel("claude-opus") == null && AcpAgentSession.SanitizeCodexModel("gpt-5.4") == "gpt-5.4" && AcpAgentSession.ResolveOpenCodeModel("sonnet") == AcpAgentSession.FallbackOpenCodeFreeModel,
            "headless model sanitizers (codex, opencode)");
    }

    static Dictionary<string, object> J(string s) { return (Dictionary<string, object>)new JavaScriptSerializer().DeserializeObject(s); }

    static void TestProtocolParsing()
    {
        var ev = AcpRpc.ParseEvents(J("{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"sessionId\":\"s\",\"update\":{\"sessionUpdate\":\"agent_message_chunk\",\"content\":{\"type\":\"text\",\"text\":\"hi\"}}}}"));
        Check(ev.Count == 1 && ev[0].Kind == "text" && ev[0].Text == "hi", "session/update agent_message_chunk → text");
        ev = AcpRpc.ParseEvents(J("{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"update\":{\"sessionUpdate\":\"tool_call_update\",\"toolCallId\":\"t1\",\"status\":\"completed\",\"content\":[{\"type\":\"diff\",\"path\":\"a.cs\",\"oldText\":\"x\",\"newText\":\"y\\nz\"}]}}}"));
        Check(ev.Count == 1 && ev[0].Kind == "tool_result" && ev[0].Diffs.Count == 1 && ev[0].Text.Contains("Edited a.cs (1 → 2 lines)"), "tool_call_update with diff content → tool result + diff summary");
        ev = AcpRpc.ParseEvents(J("{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"update\":{\"sessionUpdate\":\"usage_update\",\"used\":500,\"size\":1000}}}"));
        Check(ev.Count == 1 && ev[0].Usage != null && ev[0].Usage.FractionUsed == 0.5, "usage_update → context usage");
        ev = AcpRpc.ParseEvents(J("{\"jsonrpc\":\"2.0\",\"method\":\"session/update\",\"params\":{\"update\":{\"sessionUpdate\":\"user_message_chunk\",\"content\":{\"text\":\"replayed\"}}}}"));
        Check(ev.Count == 1 && ev[0].Kind == "system", "replayed user_message_chunk is never agent text");
        ev = AcpRpc.ParseEvents(J("{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/request_permission\",\"params\":{\"toolCall\":{\"title\":\"Run tests\",\"kind\":\"execute\",\"rawInput\":{\"command\":\"npm test\"}},\"options\":[{\"optionId\":\"a1\",\"name\":\"Allow\",\"kind\":\"allow_once\"},{\"optionId\":\"r1\",\"name\":\"Reject\",\"kind\":\"reject_once\"}]}}"));
        var p = ev.Count == 1 ? ev[0].Permission : null;
        Check(p != null && p.Command == "npm test" && p.OptionIdFor(true) == "a1" && p.OptionIdFor(false) == "r1" && !p.IsReadOnly, "request_permission parsed; reply echoes the agent's optionIds");
        var setup = AcpSessionSetup.Parse(J("{\"sessionId\":\"s\",\"configOptions\":[{\"id\":\"model\",\"category\":\"model\",\"currentValue\":\"b\",\"options\":[{\"name\":\"G\",\"options\":[{\"value\":\"a\"},{\"value\":\"b\",\"name\":\"B\"}]}]}]}"));
        var mo = AcpSessionSetup.ModelOption(setup.ConfigOptions);
        Check(mo != null && mo.Options.Count == 2 && mo.Options[1].Group == "G" && mo.CurrentValue == "b", "configOptions with grouped model choices");
        Check(AcpSessionSetup.BootstrapMethod(J("{\"sessionCapabilities\":{\"resume\":{}}}"), "old") == "session/resume" && AcpSessionSetup.BootstrapMethod(J("{}"), "old") == "session/new" && AcpSessionSetup.BootstrapMethod(J("{\"sessionCapabilities\":{\"resume\":{}}}"), null) == "session/new",
            "bootstrap: resume only with a previous session and the resume capability");
        var claude = AcpCliParsers.Claude(J("{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"t\"},{\"type\":\"tool_use\",\"id\":\"u\",\"name\":\"Bash\",\"input\":{\"command\":\"ls\"}}]}}"), false);
        Check(claude.Count == 1 && claude[0].Kind == "tool_call" && claude[0].DisplaySummary == "Running: ls", "Claude stream-json: text skipped after deltas, tool_use kept");
        var codex = AcpCliParsers.Codex(J("{\"type\":\"item.completed\",\"item\":{\"id\":\"i\",\"type\":\"command_execution\",\"exit_code\":2,\"aggregated_output\":\"boom\"}}"));
        Check(codex != null && codex.Kind == "tool_result" && codex.IsError, "codex exec --json: failed command → tool error");
        Check(AcpCliParsers.Gemini(J("{\"type\":\"message\",\"role\":\"user\",\"content\":\"prompt\"}")) == null, "Gemini CLI: echoed user prompt ignored");
    }

    static void TestNdjsonAndCommandLine()
    {
        var parser = new AcpNdjsonParser();
        var bytes = Encoding.UTF8.GetBytes("{\"jsonrpc\":\"2.0\",\"method\":\"x\",\"params\":{\"t\":\"สวัสดี😀\"}}\nplain line\n{\"a\":");
        int cut = 47; // inside the first Thai character (3-byte UTF-8)
        var first = parser.Feed(bytes.Take(cut).ToArray(), cut);
        var rest = parser.Feed(bytes.Skip(cut).ToArray(), bytes.Length - cut);
        var all = first.Concat(rest).ToList();
        Check(all.Count == 2 && AcpJson.Str(AcpJson.Obj(all[0], "params"), "t") == "สวัสดี😀" && AcpJson.Str(all[1], "type") == "text" && AcpJson.Bool(all[1], "_raw") == true,
            "NDJSON: multibyte text split across reads survives; plain lines become raw text");
        var tail = parser.Feed(Encoding.UTF8.GetBytes("1}\n"), 3);
        Check(tail.Count == 1 && AcpJson.Int(tail[0], "a") == 1, "NDJSON: partial line completes on the next read");
        string tricky = "a \"quoted\" path\\ with\\\\ \\\"x\\\" end\\";
        string line = AcpCommandLine.Join(new[] { tricky, "", "plain" });
        var back = AcpHostService.SplitTemplate(line);
        Check(back.Count == 3 && back[0] == tricky && back[1] == "" && back[2] == "plain", "Windows argv quoting round-trips (" + line + ")");
        Check(AcpSliceProbe.SliceLinesProbe(), "fs/read_text_file line/limit clamp (Int32 extremes, past end)");
    }

    static void TestWorkspaceGuards(string root)
    {
        string ws = Path.Combine(root, "ws-guard");
        Directory.CreateDirectory(ws);
        Check(AcpAgentSession.IsInside(ws, Path.Combine(ws, "a", "b.txt")) && AcpAgentSession.IsInside(ws, ws), "inside-workspace check accepts children");
        Check(!AcpAgentSession.IsInside(ws, Path.Combine(ws, "..", "x.txt")) && !AcpAgentSession.IsInside(ws, ws + "-evil\\x.txt") && !AcpAgentSession.IsInside(ws, @"C:\Windows\win.ini"),
            "inside-workspace check rejects .., sibling-prefix and absolute escapes");
        // a junction inside the workspace pointing outside must not count as inside
        string outside = Path.Combine(root, "outside-dir");
        Directory.CreateDirectory(outside);
        string link = Path.Combine(ws, "link");
        var mk = Process.Start(new ProcessStartInfo("cmd.exe", "/c mklink /J \"" + link + "\" \"" + outside + "\"") { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true });
        mk.WaitForExit(5000);
        if (Directory.Exists(link)) Check(!AcpAgentSession.IsInside(ws, Path.Combine(link, "secret.txt")), "inside-workspace check resolves junctions that point out of the workspace");
    }

    static void TestLoginShellPathCache()
    {
        int calls = 0;
        AcpLoginShellPath.Invalidate();
        AcpLoginShellPath.Resolver = () => { calls++; return calls == 1 ? new List<string>() : new List<string> { @"C:\fake\bin" }; };
        try
        {
            var a = AcpLoginShellPath.Directories();
            bool cachedAfterEmpty = AcpLoginShellPath.IsCached;
            var b = AcpLoginShellPath.Directories();
            var c = AcpLoginShellPath.Directories();
            Check(a.Count == 0 && !cachedAfterEmpty && b.Count == 1 && c.Count == 1 && calls == 2, "resolved PATH: an empty result is not cached, a real one is (calls=" + calls + ")");
            Check(AcpToolEnvironment.AugmentedPath(@"C:\one;C:\one", new[] { @"C:\lead" }).StartsWith(@"C:\lead;") && AcpToolEnvironment.AugmentedPath("", null).Contains(@"C:\fake\bin"),
                "augmented PATH: leading dir first, resolved dirs included, duplicates removed");
        }
        finally { AcpLoginShellPath.Resolver = null; AcpLoginShellPath.Invalidate(); }
    }

    static AcpAgentSession MockSession(AcpPermissionMode mode)
    {
        string exe = Process.GetCurrentProcess().MainModule.FileName;
        return new AcpAgentSession(new AcpAgentConfig { Name = "Mock", KindRaw = "custom", Command = exe, Arguments = new List<string> { "--mock-acp-agent", "acp" }, PermissionMode = mode });
    }

    static AcpTurnResult Wait(AcpTurn t, int ms)
    {
        return t.Completion.Wait(ms) ? t.Completion.Result : new AcpTurnResult { Error = "test timeout" };
    }

    static bool WaitUntil(Func<bool> cond, int ms)
    {
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < ms) { if (cond()) return true; Thread.Sleep(50); }
        return cond();
    }

    static void TestSessionAgainstMockAgent(string root)
    {
        string ws = Path.Combine(root, "acp-ws");
        Directory.CreateDirectory(ws);
        File.WriteAllText(Path.Combine(ws, "sample.txt"), "line1\nline2\nline3", new UTF8Encoding(false));
        File.WriteAllText(Path.Combine(root, "outside.txt"), "secret");
        AcpAgentSession.CancelGraceMs = 3000;

        var s = MockSession(AcpPermissionMode.ReviewEach);
        s.SetInteractivePermissions(true);
        var events = new List<AcpEvent>();
        s.EventRaised += (x, e) => { lock (events) events.Add(e); };

        var r1 = Wait(s.Start("hello", ws, null), 20000);
        Check(r1.Success && r1.Text == "Hello from mock" && r1.StopReason == "end_turn", "ACP: initialize → session/new → session/prompt streams session/update (" + (r1.Error ?? r1.Text) + ")");
        Check(s.SessionId == "mock-1" && s.IsUsingAcpTransport && s.State == "ready", "ACP: session id from session/new, transport is ACP, state ready");
        Check(s.AvailableModels.Count == 2 && s.CurrentModelId == "m-a" && WaitUntil(() => AcpLiveModelRegistry.Ids("custom").Count == 2, 5000) && s.AvailableModes.Count == 2, "ACP: agent-reported models and modes published (live model list)");

        var r2 = Wait(s.Start("read", ws, null), 20000);
        Check(r2.Text.Contains("read:line2|") && r2.Text.Contains("outside:Path outside workspace"), "fs/read_text_file: line/limit honoured, paths outside the workspace refused (" + r2.Text + ")");

        var r3 = Wait(s.Start("write", ws, null), 20000);
        string written = Path.Combine(ws, "out", "new.txt");
        Check(r3.Text.Contains("write:ok") && File.Exists(written) && File.ReadAllText(written) == "written ✓", "fs/write_text_file creates directories and writes UTF-8 inside the workspace");

        var permTurn = s.Start("perm", ws, null);
        bool asked = WaitUntil(() => s.PendingPermissions.Any(p => p.IsApproved == null), 10000);
        var req = s.PendingPermissions.FirstOrDefault(p => p.IsApproved == null);
        Check(asked && req != null && req.Id == "7@" + s.GenerationPrefix, "permission request keyed per process generation (" + (req != null ? req.Id : "none") + ")");
        Check(req != null && s.RespondToPermission(req.Id, true) && !s.RespondToPermission(req.Id, true), "permission answered exactly once");
        var r4 = Wait(permTurn, 15000);
        Check(r4.Text.Contains("perm:selected:allow-1"), "permission reply echoes the agent-defined optionId (" + r4.Text + ")");

        // a prompt sent mid-turn cancels the running turn and runs once its response arrives
        var slow = s.Start("slow", ws, null);
        Thread.Sleep(600);
        var second = s.Start("second", ws, null);
        var rs = Wait(slow, 5000);
        var r5 = Wait(second, 20000);
        Check(rs.Superseded, "mid-turn prompt: the first turn's stream ends as superseded");
        Check(r5.Success && r5.Text.Contains("echo:second") && r5.Text.Contains("cancelled-before:1"), "mid-turn prompt: session/cancel sent, the queued prompt runs after the cancelled response (" + (r5.Error ?? r5.Text) + ")");

        var r6 = Wait(s.Start("term", ws, null), 20000);
        Check(r6.Text.Contains("term:term-ok") && r6.Text.Contains("exit:0"), "terminal/create → wait_for_exit → output → release (" + r6.Text + ")");

        // Stop(): session/cancel, a stale permission card from the old process cannot answer the next one
        var permTurn2 = s.Start("perm", ws, null);
        WaitUntil(() => s.PendingPermissions.Any(p => p.IsApproved == null), 10000);
        var stale = s.PendingPermissions.FirstOrDefault(p => p.IsApproved == null);
        int liveBefore = AcpSpawnedProcess.LiveCount;
        s.Stop();
        var rStop = Wait(permTurn2, 8000);
        Check(stale != null && stale.IsApproved == false && rStop.StopReason == "cancelled", "Stop(): pending permissions answered cancelled, turn ends cancelled");
        Check(WaitUntil(() => AcpSpawnedProcess.LiveCount < liveBefore, 8000) && s.State == "disconnected", "Stop(): agent process tree terminated and handles released");
        var r7 = Wait(s.Start("hello", ws, null), 20000);
        Check(r7.Success && stale != null && !s.RespondToPermission(stale.Id, true), "restarted agent: the old generation's permission key is rejected");
        Check(events.Any(e => e.Kind == "session_init"), "events delivered to EventRaised");
        s.ResetSession();

        // Full Auto answers permission requests without asking
        var auto = MockSession(AcpPermissionMode.FullAuto);
        var ra = Wait(auto.Start("perm", ws, null), 20000);
        Check(ra.Text.Contains("perm:selected:allow-1"), "Full Auto: request_permission auto-allowed");
        auto.ResetSession();

        // RunPrompt one-shot through a registered ACP adapter command
        string exe = Process.GetCurrentProcess().MainModule.FileName;
        AcpHostService.RegisterAdapter("mock-acp", "Mock ACP", exe, "--mock-acp-agent acp", false);
        var rp = AcpHostService.RunPrompt("mock-acp", "hello", ws, 20000);
        Check(rp.Success && rp.Output == "Hello from mock", "RunPrompt drives a registered ACP adapter (" + (rp.Error ?? "") + ")");
        var unknown = AcpHostService.RunPrompt("no-such-agent", "x", ws, 2000);
        Check(!unknown.Success && unknown.Error.Contains("Unknown ACP agent"), "RunPrompt: unknown agent id is an error");
    }

    static void TestSubAgentLimitsAndSwarm(string root)
    {
        string ws = Path.Combine(root, "sub-ws");
        Directory.CreateDirectory(ws);
        SubAgentHarness.ResetForTests();
        var gate = new ManualResetEventSlim(false);
        var nested = new Dictionary<string, string>();
        var events = new List<SubAgentEvent>();
        Action<SubAgentEvent> onEv = e => { lock (events) events.Add(e); };
        SubAgentHarness.EventRaised += onEv;
        SubAgentHarness.CustomExecutor = ctx =>
        {
            if (ctx.Prompt == "spawn-child")
            {
                var child = SubAgentHarness.InvokeSubagent("research", "Child", "spawn-grandchild", "inherit", ws);
                SubAgentHarness.WaitSubagent(child.Id, 10000);
                lock (nested) { nested["childDepth"] = child.Depth.ToString(); nested["child"] = child.Result; }
                return "parent done";
            }
            if (ctx.Prompt == "spawn-grandchild")
            {
                var g = SubAgentHarness.InvokeSubagent("research", "Grandchild", "x", "inherit", ws);
                lock (nested) { nested["grand"] = g.Status + ":" + g.Result; }
                return "child done depth=" + SubAgentHarness.CurrentDepth;
            }
            if (ctx.Prompt == "block") { gate.Wait(15000); return "unblocked"; }
            return "ran " + ctx.Instance.Role;
        };
        try
        {
            var parent = SubAgentHarness.InvokeSubagent("research", "Parent", "spawn-child", "inherit", ws);
            SubAgentHarness.WaitSubagent(parent.Id, 15000);
            string grand; nested.TryGetValue("grand", out grand);
            string childDepth; nested.TryGetValue("childDepth", out childDepth);
            Check(parent.Depth == 1 && childDepth == "2" && parent.Status == "completed", "sub-agent depth flows into nested spawns (parent 1, child 2)");
            Check(grand != null && grand.StartsWith("failed:") && grand.Contains("delegation depth limit"), "depth-2 sub-agents cannot spawn (" + grand + ")");

            var blockers = new List<SubagentInstance>();
            for (int i = 0; i < SubAgentHarness.MaxConcurrent; i++) blockers.Add(SubAgentHarness.InvokeSubagent("research", "Blocker " + i, "block", "inherit", ws));
            var extra = SubAgentHarness.InvokeSubagent("research", "One too many", "x", "inherit", ws);
            Check(blockers.All(b => b.Status == "running") && extra.Status == "failed" && extra.Result.Contains("already running (max 8)"), "at most 8 sub-agents run at once");
            gate.Set();
            foreach (var b in blockers) SubAgentHarness.WaitSubagent(b.Id, 10000);

            Check(SubAgentHarness.SendMessage("Blocker 3", "hello") && SubAgentHarness.FindRecipient("research") != null, "send_message matches by role / type like the Mac");

            var tasks = Enumerable.Range(0, 7).Select(i => new KeyValuePair<string, KeyValuePair<string, string>>("research", new KeyValuePair<string, string>("Swarm " + i, "swarm task " + i))).ToList();
            int before = SubAgentHarness.ListSubagents().Count;
            string report = SubAgentHarness.RunParallelSwarm(tasks, ws);
            int spawned = SubAgentHarness.ListSubagents().Count - before;
            Check(spawned == 6 && report.Contains("Parallel SubAgent Swarm Completed (6 agents)") && report.Contains("ran Swarm 5") && !report.Contains("Swarm 6"), "parallel swarm caps at 6 agents and reports each");
            Check(SubAgentHarness.SwarmOrchestrator(new Dictionary<string, object> { { "action", "post_fact" }, { "key", "api.port" }, { "value", "8080" }, { "author_role", "Backend" } }, ws).Contains("Posted")
                && SubAgentHarness.SwarmOrchestrator(new Dictionary<string, object> { { "action", "read_blackboard" } }, ws).Contains("**api.port** (Backend): 8080"),
                "swarm_orchestrator post_fact / read_blackboard");
            Check(SubAgentHarness.SwarmOrchestrator(new Dictionary<string, object> { { "action", "parallel_swarm" }, { "tasks_json", "[{\"type_name\":\"research\",\"role\":\"J1\",\"prompt\":\"p\"}]" } }, ws).Contains("ran J1"),
                "swarm_orchestrator parallel_swarm from tasks_json");
            Check(SubAgentHarness.RunAdversarialReview(ws, "auth").Contains("Red-Team Security & Concurrency Critic"), "adversarial review runs security auditor + bug hunter");
            Check(((string)SubAgentHarness.SwarmOrchestratorSchema()["name"]) == "swarm_orchestrator", "swarm_orchestrator schema");
            lock (events) Check(events.Any(e => e.Type == "invoked") && events.Any(e => e.Type == "completed") && events.Any(e => e.Type == "errored"), "monitor events: invoked / completed / errored");
            gate.Reset();
            var killMe = SubAgentHarness.InvokeSubagent("research", "Killable", "block", "inherit", ws);
            SubAgentHarness.KillSubagent(killMe.Id);
            gate.Set();
            lock (events) Check(killMe.Status == "killed" && events.Any(e => e.Type == "killed" && e.SubagentId == killMe.Id), "kill emits a killed event");

            // a sub-agent on an external ACP agent ("acp:<id>") streams tool activity into its log
            string exe = Process.GetCurrentProcess().MainModule.FileName;
            AcpHostService.RegisterAdapter("mock-acp", "Mock ACP", exe, "--mock-acp-agent acp", false);
            var acpSub = SubAgentHarness.InvokeSubagent("research", "ACP worker", "hello", "acp:mock-acp", ws);
            SubAgentHarness.WaitSubagent(acpSub.Id, 30000);
            Check(acpSub.Status == "completed" && acpSub.Result.Contains("echo:[Role: ACP worker]") && acpSub.EndpointBadge.Contains("ACP"), "sub-agent runs on an ACP agent (" + acpSub.Status + " " + acpSub.Error + ")");
        }
        finally
        {
            SubAgentHarness.CustomExecutor = null;
            SubAgentHarness.EventRaised -= onEv;
            gate.Set();
            SubAgentHarness.ResetForTests();
        }
    }

    class LineCapture : Stream
    {
        readonly MemoryStream _buf = new MemoryStream();
        public readonly List<Dictionary<string, object>> Frames = new List<Dictionary<string, object>>();
        public override bool CanRead { get { return false; } }
        public override bool CanSeek { get { return false; } }
        public override bool CanWrite { get { return true; } }
        public override long Length { get { return 0; } }
        public override long Position { get { return 0; } set { } }
        public override void Flush() { }
        public override int Read(byte[] b, int o, int c) { throw new NotSupportedException(); }
        public override long Seek(long o, SeekOrigin s) { throw new NotSupportedException(); }
        public override void SetLength(long v) { }
        public override void Write(byte[] b, int o, int c)
        {
            lock (Frames)
            {
                for (int i = o; i < o + c; i++)
                {
                    if (b[i] == (byte)'\n')
                    {
                        string line = Encoding.UTF8.GetString(_buf.ToArray());
                        _buf.SetLength(0);
                        var d = new JavaScriptSerializer().DeserializeObject(line) as Dictionary<string, object>;
                        if (d != null) Frames.Add(d);
                    }
                    else _buf.WriteByte(b[i]);
                }
            }
        }
        public List<Dictionary<string, object>> Snapshot() { lock (Frames) return Frames.ToList(); }
        public Dictionary<string, object> ById(object id) { return Snapshot().FirstOrDefault(f => f.ContainsKey("id") && Convert.ToString(f["id"]) == Convert.ToString(id) && !f.ContainsKey("method")); }
    }

    static void TestAcpServer(string root)
    {
        string ws = Path.Combine(root, "server-ws");
        Directory.CreateDirectory(ws);
        var cap = new LineCapture();
        var store = new AcpSessionStore(Path.Combine(root, "acp-sessions"), AcpRedactor.Sanitize);
        var server = new AcpServerService(cap, ws, store);
        var gate = new ManualResetEventSlim(false);
        server.Executor = turn =>
        {
            if (turn.Prompt == "wait") { WaitHandle.WaitAny(new[] { turn.Token.WaitHandle }, 10000); turn.Token.ThrowIfCancellationRequested(); }
            if (turn.Prompt == "ask")
            {
                var allowed = turn.RequestPermission("shell: npm test", "execute", "npm test");
                allowed.Wait(10000);
                turn.EmitText("allowed=" + allowed.Result);
                return "allowed=" + allowed.Result;
            }
            turn.EmitTool("tc1", "file_read: a.txt", "read", "in_progress", null);
            turn.EmitTool("tc1", "file_read: a.txt", "read", "completed", "contents");
            turn.EmitText("reply to " + turn.Prompt + " in " + turn.Workspace + " mode=" + turn.Mode + " history=" + turn.History.Count);
            return "reply";
        };
        server.Handle(J("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":1,\"clientInfo\":{\"name\":\"zed\"},\"clientCapabilities\":{\"fs\":{\"readTextFile\":true}}}}"));
        var init = cap.ById(1);
        var caps = AcpJson.Obj(AcpJson.Obj(init, "result"), "agentCapabilities");
        Check(caps != null && AcpJson.Bool(caps, "loadSession") == true && AcpSessionSetup.Supports(caps, "resume") && AcpSessionSetup.Supports(caps, "list") && server.ClientName == "zed",
            "--acp-server initialize: loadSession + list/resume/close/delete advertised");
        server.Handle(J("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/new\",\"params\":{\"cwd\":\"" + ws.Replace("\\", "\\\\") + "\",\"mcpServers\":[]}}"));
        string sid = AcpJson.Str(AcpJson.Obj(cap.ById(2), "result"), "sessionId");
        Check(sid != null && sid.StartsWith("sess_") && AcpSessionStore.IsValidSessionId(sid), "session/new returns a stored session id");
        server.Handle(J("{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/prompt\",\"params\":{\"sessionId\":\"" + sid + "\",\"prompt\":[{\"type\":\"text\",\"text\":\"fix it with key sk-abcdefghijklmnopqrstuvwxyz123\"}]}}"));
        WaitUntil(() => cap.ById(3) != null, 10000);
        var done = cap.ById(3);
        Check(done != null && AcpJson.Str(AcpJson.Obj(done, "result"), "stopReason") == "end_turn", "session/prompt ends with stopReason end_turn");
        var updates = cap.Snapshot().Where(f => AcpJson.Str(f, "method") == "session/update").Select(f => AcpJson.Obj(AcpJson.Obj(f, "params"), "update")).ToList();
        Check(updates.Any(u => AcpJson.Str(u, "sessionUpdate") == "agent_message_chunk") && updates.Any(u => AcpJson.Str(u, "sessionUpdate") == "tool_call") && updates.Any(u => AcpJson.Str(u, "sessionUpdate") == "tool_call_update")
            && updates.Any(u => AcpJson.Str(u, "sessionUpdate") == "session_info_update" && AcpJson.Str(u, "title") != null), "prompt streams message chunks, tool calls and the session title");
        string stored = File.ReadAllText(Path.Combine(root, "acp-sessions", sid + ".json"));
        Check(!stored.Contains("sk-abcdefghijklmnopqrstuvwxyz123") && stored.Contains("REDACTED"), "stored transcripts are redacted (" + (stored.Length > 300 ? stored.Substring(0, 300) : stored) + ")");

        server.Handle(J("{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/list\",\"params\":{}}"));
        var list = AcpJson.Objs(AcpJson.Obj(cap.ById(4), "result"), "sessions");
        Check(list != null && list.Count == 1 && AcpJson.Str(list[0], "sessionId") == sid, "session/list returns the stored session");
        int before = cap.Snapshot().Count;
        server.Handle(J("{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/load\",\"params\":{\"sessionId\":\"" + sid + "\",\"cwd\":\"" + ws.Replace("\\", "\\\\") + "\"}}"));
        var replay = cap.Snapshot().Skip(before).TakeWhile(f => !(f.ContainsKey("id") && Convert.ToString(f["id"]) == "5")).ToList();
        Check(replay.Count == 2 && cap.ById(5) != null, "session/load replays the transcript before responding");
        server.Handle(J("{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/load\",\"params\":{\"sessionId\":\"..\\\\..\\\\evil\"}}"));
        Check(AcpJson.Obj(cap.ById(6), "error") != null, "session/load rejects ids that are not our safe format");

        // cancel
        server.Handle(J("{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/prompt\",\"params\":{\"sessionId\":\"" + sid + "\",\"prompt\":[{\"type\":\"text\",\"text\":\"wait\"}]}}"));
        Thread.Sleep(300);
        server.Handle(J("{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"session/prompt\",\"params\":{\"sessionId\":\"" + sid + "\",\"prompt\":[{\"type\":\"text\",\"text\":\"again\"}]}}"));
        Check(AcpJson.Obj(cap.ById(8), "error") != null, "a second prompt while one runs is refused");
        server.Handle(J("{\"jsonrpc\":\"2.0\",\"method\":\"session/cancel\",\"params\":{\"sessionId\":\"" + sid + "\"}}"));
        WaitUntil(() => cap.ById(7) != null, 10000);
        Check(AcpJson.Str(AcpJson.Obj(cap.ById(7), "result"), "stopReason") == "cancelled", "session/cancel ends the turn with stopReason cancelled");

        // permission asked of the client
        server.Handle(J("{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"session/prompt\",\"params\":{\"sessionId\":\"" + sid + "\",\"prompt\":[{\"type\":\"text\",\"text\":\"ask\"}]}}"));
        WaitUntil(() => cap.Snapshot().Any(f => AcpJson.Str(f, "method") == "session/request_permission"), 5000);
        var ask = cap.Snapshot().FirstOrDefault(f => AcpJson.Str(f, "method") == "session/request_permission");
        if (ask != null) server.Handle(J("{\"jsonrpc\":\"2.0\",\"id\":\"" + AcpJson.Str(ask, "id") + "\",\"result\":{\"outcome\":{\"outcome\":\"selected\",\"optionId\":\"allow_once\"}}}"));
        WaitUntil(() => cap.ById(9) != null, 10000);
        Check(ask != null && cap.Snapshot().Any(f => AcpJson.Str(f, "method") == "session/update" && DJ.Ser(f).Contains("allowed=True")), "tool approvals go to the client as session/request_permission");

        server.Handle(J("{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/set_mode\",\"params\":{\"sessionId\":\"" + sid + "\",\"modeId\":\"plan\"}}"));
        server.Handle(J("{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"session/prompt\",\"params\":{\"sessionId\":\"" + sid + "\",\"prompt\":[{\"type\":\"text\",\"text\":\"plan it\"}]}}"));
        WaitUntil(() => cap.ById(11) != null, 10000);
        Check(cap.Snapshot().Any(f => DJ.Ser(f).Contains("mode=plan")), "session/set_mode switches the next turn to plan mode");
        server.Handle(J("{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"session/delete\",\"params\":{\"sessionId\":\"" + sid + "\"}}"));
        Check(cap.ById(12) != null && !File.Exists(Path.Combine(root, "acp-sessions", sid + ".json")), "session/delete removes the stored session");
        server.Handle(J("{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"nope\"}"));
        Check(AcpJson.Int(AcpJson.Obj(cap.ById(13), "error"), "code") == -32601, "unknown methods answer -32601");
        server.Handle(J("{\"type\":\"ping\",\"id\":\"p1\"}"));
        Check(cap.Snapshot().Any(f => AcpJson.Str(f, "type") == "pong"), "legacy NDJSON ping");
    }

    /// <summary>The real `MicroCode.exe --acp-server` over pipes: initialize, session/new, session/list.</summary>
    static void TestAcpServerProcess(string root)
    {
        string exe = Path.Combine(Path.GetDirectoryName(Process.GetCurrentProcess().MainModule.FileName), "MicroCode.exe");
        if (!File.Exists(exe)) { Check(false, "MicroCode.exe next to the tests"); return; }
        string ws = Path.Combine(root, "srv-proc-ws");
        Directory.CreateDirectory(ws);
        var psi = new ProcessStartInfo(exe, "--acp-server --workspace \"" + ws + "\" --data-dir \"" + Path.Combine(root, "srv-data") + "\"")
        { UseShellExecute = false, CreateNoWindow = true, RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true, StandardOutputEncoding = new UTF8Encoding(false) };
        using (var p = Process.Start(psi))
        {
            var lines = new List<string>();
            var reader = new Thread(() => { string l; try { while ((l = p.StandardOutput.ReadLine()) != null) lock (lines) lines.Add(l); } catch { } }) { IsBackground = true };
            reader.Start();
            var errDrain = new Thread(() => { try { p.StandardError.ReadToEnd(); } catch { } }) { IsBackground = true };
            errDrain.Start();
            var input = p.StandardInput.BaseStream;
            Action<string> send = s => { var b = Encoding.UTF8.GetBytes(s + "\n"); input.Write(b, 0, b.Length); input.Flush(); };
            send("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":1}}");
            send("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/new\",\"params\":{\"cwd\":\"" + ws.Replace("\\", "\\\\") + "\",\"mcpServers\":[]}}");
            send("{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/list\",\"params\":{}}");
            bool ok = WaitUntil(() => { lock (lines) return lines.Count >= 3; }, 30000);
            List<string> got; lock (lines) got = lines.ToList();
            bool allJson = got.All(l => { try { return new JavaScriptSerializer().DeserializeObject(l) is Dictionary<string, object>; } catch { return false; } });
            string dump = string.Join(" | ", got.Select(l => l.Length > 160 ? l.Substring(0, 160) : l));
            Check(ok && allJson && got.Any(l => l.Contains("\"loadSession\":true")) && got.Any(l => l.Contains("sess_")), "MicroCode.exe --acp-server answers over stdio; stdout carries only JSON-RPC frames (" + got.Count + " lines: " + dump + ")");
            p.StandardInput.Close();
            Check(p.WaitForExit(15000), "--acp-server exits when stdin closes");
            if (!p.HasExited) { try { p.Kill(); } catch { } }
        }
    }
}

/// <summary>Probe for the internal line slicing (keeps the test independent of its exact signature).</summary>
static class AcpSliceProbe
{
    public static bool SliceLinesProbe()
    {
        string c = "a\nb\nc";
        return AcpAgentSession.SliceLines(c, 2, 1) == "b" && AcpAgentSession.SliceLines(c, int.MinValue, int.MaxValue) == c
            && AcpAgentSession.SliceLines(c, int.MaxValue, 5) == "" && AcpAgentSession.SliceLines(c, 2, -4) == "" && AcpAgentSession.SliceLines(c, null, null) == c;
    }
}

/// <summary>A minimal ACP v1 agent over stdio for the tests.</summary>
static class MockAgent
{
    static readonly JavaScriptSerializer Js = new JavaScriptSerializer();
    static readonly Queue<Dictionary<string, object>> Backlog = new Queue<Dictionary<string, object>>();
    static StreamReader _in;
    static Stream _out;
    static int _nextId = 100;
    static int _cancelsSeen;

    public static int Run()
    {
        _in = new StreamReader(Console.OpenStandardInput(), new UTF8Encoding(false));
        _out = Console.OpenStandardOutput();
        while (true)
        {
            var msg = Next();
            if (msg == null) return 0;
            Handle(msg);
        }
    }

    static Dictionary<string, object> Next()
    {
        if (Backlog.Count > 0) return Backlog.Dequeue();
        return ReadOne();
    }

    static Dictionary<string, object> ReadOne()
    {
        while (true)
        {
            string line = _in.ReadLine();
            if (line == null) return null;
            if (line.Trim().Length == 0) continue;
            var d = Js.DeserializeObject(line) as Dictionary<string, object>;
            if (d != null) return d;
        }
    }

    /// <summary>Reads until pred matches; everything else is kept for later.</summary>
    static Dictionary<string, object> WaitFor(Func<Dictionary<string, object>, bool> pred)
    {
        var stash = new List<Dictionary<string, object>>();
        while (true)
        {
            var m = ReadOne();
            if (m == null) return null;
            if (AcpJson.Str(m, "method") == "session/cancel") _cancelsSeen++;
            if (pred(m)) { foreach (var s in stash) Backlog.Enqueue(s); return m; }
            if (AcpJson.Str(m, "method") != "session/cancel") stash.Add(m);
        }
    }

    static void Send(Dictionary<string, object> d)
    {
        var b = Encoding.UTF8.GetBytes(Js.Serialize(d) + "\n");
        _out.Write(b, 0, b.Length);
        _out.Flush();
    }

    static Dictionary<string, object> Request(string method, Dictionary<string, object> prms)
    {
        int id = _nextId++;
        Send(AcpJson.D("jsonrpc", "2.0", "id", id, "method", method, "params", prms));
        return WaitFor(m => m.ContainsKey("id") && Convert.ToString(m["id"]) == id.ToString() && !m.ContainsKey("method"));
    }

    static void Chunk(string sid, string text)
    {
        Send(AcpJson.D("jsonrpc", "2.0", "method", "session/update", "params", AcpJson.D("sessionId", sid, "update", AcpJson.D("sessionUpdate", "agent_message_chunk", "content", AcpJson.D("type", "text", "text", text)))));
    }

    static string ErrOrContent(Dictionary<string, object> resp)
    {
        var err = AcpJson.Obj(resp, "error");
        if (err != null) return AcpJson.Str(err, "message");
        return AcpJson.Str(AcpJson.Obj(resp, "result"), "content");
    }

    static void Handle(Dictionary<string, object> m)
    {
        string method = AcpJson.Str(m, "method");
        object id; m.TryGetValue("id", out id);
        var prms = AcpJson.Obj(m, "params") ?? new Dictionary<string, object>();
        if (method == "session/cancel") { _cancelsSeen++; return; }
        if (method == null || id == null) return;
        switch (method)
        {
            case "initialize":
                Send(AcpRpc.Result(id, AcpJson.D("protocolVersion", 1, "agentCapabilities", AcpJson.D("loadSession", false, "sessionCapabilities", AcpJson.D("close", new Dictionary<string, object>())), "authMethods", new object[0])));
                break;
            case "session/new":
                Send(AcpRpc.Result(id, AcpJson.D("sessionId", "mock-1",
                    "models", AcpJson.D("currentModelId", "m-a", "availableModels", new object[] { AcpJson.D("modelId", "m-a", "name", "Model A"), AcpJson.D("modelId", "m-b", "name", "Model B") }),
                    "modes", AcpJson.D("currentModeId", "code", "availableModes", new object[] { AcpJson.D("id", "code", "name", "Code"), AcpJson.D("id", "ask", "name", "Ask") }))));
                break;
            case "session/close":
            case "session/set_model":
            case "session/set_mode":
                Send(AcpRpc.Result(id, null));
                break;
            case "session/prompt":
            {
                string sid = AcpJson.Str(prms, "sessionId");
                var blocks = AcpJson.Objs(prms, "prompt");
                string text = blocks != null && blocks.Count > 0 ? AcpJson.Str(blocks[0], "text") : "";
                string stop = "end_turn";
                switch (text)
                {
                    case "hello": Chunk(sid, "Hello"); Chunk(sid, " from mock"); break;
                    case "read":
                    {
                        var a = Request("fs/read_text_file", AcpJson.D("sessionId", sid, "path", "sample.txt", "line", 2, "limit", 1));
                        var b = Request("fs/read_text_file", AcpJson.D("sessionId", sid, "path", "..\\outside.txt"));
                        Chunk(sid, "read:" + ErrOrContent(a) + "|outside:" + ErrOrContent(b));
                        break;
                    }
                    case "write":
                    {
                        var a = Request("fs/write_text_file", AcpJson.D("sessionId", sid, "path", "out\\new.txt", "content", "written ✓"));
                        Chunk(sid, AcpJson.Obj(a, "error") == null ? "write:ok" : "write:" + ErrOrContent(a));
                        break;
                    }
                    case "perm":
                    {
                        // id 7 on purpose: the host keys it as "7@<generation>"
                        Send(AcpJson.D("jsonrpc", "2.0", "id", 7, "method", "session/request_permission", "params", AcpJson.D("sessionId", sid,
                            "toolCall", AcpJson.D("toolCallId", "t7", "title", "Edit file", "kind", "edit", "rawInput", AcpJson.D("path", "a.txt")),
                            "options", new object[] { AcpJson.D("optionId", "allow-1", "name", "Allow", "kind", "allow_once"), AcpJson.D("optionId", "reject-1", "name", "Reject", "kind", "reject_once") })));
                        var resp = WaitFor(x => x.ContainsKey("id") && Convert.ToString(x["id"]) == "7" && !x.ContainsKey("method") || AcpJson.Str(x, "method") == "session/cancel");
                        if (resp == null) return;
                        if (AcpJson.Str(resp, "method") == "session/cancel")
                        {
                            // spec: the client answers the pending request with `cancelled`, then the turn ends cancelled
                            WaitFor(x => x.ContainsKey("id") && Convert.ToString(x["id"]) == "7" && !x.ContainsKey("method"));
                            Send(AcpRpc.Result(id, AcpJson.D("stopReason", "cancelled")));
                            return;
                        }
                        var outcome = AcpJson.Obj(AcpJson.Obj(resp, "result"), "outcome");
                        Chunk(sid, "perm:" + AcpJson.Str(outcome, "outcome") + ":" + AcpJson.Str(outcome, "optionId"));
                        break;
                    }
                    case "slow":
                    {
                        WaitFor(x => AcpJson.Str(x, "method") == "session/cancel");
                        Send(AcpRpc.Result(id, AcpJson.D("stopReason", "cancelled")));
                        return;
                    }
                    case "term":
                    {
                        var c = Request("terminal/create", AcpJson.D("sessionId", sid, "command", "cmd.exe", "args", new object[] { "/c", "echo term-ok" }));
                        string tid = AcpJson.Str(AcpJson.Obj(c, "result"), "terminalId");
                        var w = Request("terminal/wait_for_exit", AcpJson.D("sessionId", sid, "terminalId", tid));
                        var o = Request("terminal/output", AcpJson.D("sessionId", sid, "terminalId", tid));
                        Request("terminal/release", AcpJson.D("sessionId", sid, "terminalId", tid));
                        Chunk(sid, "term:" + (AcpJson.Str(AcpJson.Obj(o, "result"), "output") ?? "").Trim() + " exit:" + AcpJson.Int(AcpJson.Obj(w, "result"), "exitCode"));
                        break;
                    }
                    default:
                        Chunk(sid, "echo:" + text + " cancelled-before:" + _cancelsSeen);
                        break;
                }
                Send(AcpRpc.Result(id, AcpJson.D("stopReason", stop)));
                break;
            }
            default:
                Send(AcpRpc.Error(id, -32601, "Method not found: " + method));
                break;
        }
    }
}
