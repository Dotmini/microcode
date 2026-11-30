// Agent transcript / diff review / Inline Edit logic (ports of InlineEditPatch.swift, DiffEngine hunks, AgentService stream
// throttle + runningChatIds, AgentChatStage autoscroll, RichMessageRow collapse) and the PROBLEMS / ANALYSIS parsers.
using System;
using System.Collections.Generic;
using System.Linq;
using MicroCode.Views;

static class TranscriptTests
{
    static int fail, pass;
    static void Check(bool ok, string name) { Console.WriteLine((ok ? "PASS  " : "FAIL  ") + name); if (ok) pass++; else fail++; }

    static InlineEditPlan Sel(string text, string sel) { int i = text.IndexOf(sel, StringComparison.Ordinal); return InlineEditEngine.MakePlan("do it", "C:\\p\\a.py", "python", text, i, sel.Length); }
    static InlineEditPlan Cursor(string text, int at) { return InlineEditEngine.MakePlan("do it", "C:\\p\\a.py", "python", text, at, 0); }

    static void InlineEdit()
    {
        string file = "def a():\n    return 1\n\ndef b():\n    return 2\n";
        // ── plan ──
        var p = Sel(file, "    return 1\n");
        Check(p.ReplaceSelection && p.Original == "    return 1\n" && p.RangeLocation == 9, "plan: selection → replaceSelection with the exact range");
        Check(p.Prompt.Contains("Selected range: lines 2-2 of 6") && p.Prompt.Contains("<selection>\n    return 1\n</selection>"), "plan: selection prompt names lines and wraps the selection");
        Check(p.Prompt.Contains("<context_before>\ndef a():\n</context_before>"), "plan: context_before ends right before the selection");
        var c = Cursor(file, 3);
        Check(!c.ReplaceSelection && c.WindowLocation == 0 && c.WindowLength == file.Length && c.Prompt.Contains("Full file (6 lines)"), "plan: no selection, small file → whole-file window");
        Check(c.Prompt.Contains("Cursor: line 1") && c.Prompt.Contains("```python\n" + file + "\n```"), "plan: search/replace prompt fences the window");
        var big = string.Join("\n", Enumerable.Range(0, 3000).Select(i => "line number " + i + " xxxxxxxxxxxxxxxxxxxxxx")) + "\n";
        var w = Cursor(big, big.IndexOf("line number 1500 ", StringComparison.Ordinal));
        Check(w.Prompt.Contains("Excerpt: lines 1381-1621 of 3001 (cursor at line 1501)") && w.WindowLength < big.Length, "plan: big file → ±120-line excerpt around the cursor");
        var clamp = InlineEditEngine.MakePlan("x", "", "txt", "abc", 10, 50);
        Check(!clamp.ReplaceSelection && clamp.Cursor == 3 && clamp.Prompt.Contains("File: (unsaved buffer)"), "plan: out-of-range selection is clamped");

        // ── replace selection ──
        var r = InlineEditEngine.Changes("<replacement>\n    return 42\n</replacement>", p, file);
        Check(r.Ok && r.Changes.Count == 1 && r.Changes[0].Location == 20 && r.Changes[0].Length == 1 && r.Changes[0].Replacement == "42", "replacement: minimized to the differing characters");
        Check(InlineEditEngine.Apply(r.Changes, file) == file.Replace("return 1", "return 42"), "replacement: applies to the buffer");
        var tn = InlineEditEngine.Changes("<replacement>\n    return 7</replacement>", p, file);
        Check(tn.Ok && InlineEditEngine.Apply(tn.Changes, file).Contains("    return 7\n\ndef b"), "replacement: the selection's trailing newline is kept");
        var fenced = InlineEditEngine.Changes("```python\n    return 5\n```", p, file);
        Check(fenced.Ok && InlineEditEngine.Apply(fenced.Changes, file).Contains("return 5\n"), "replacement: a bare fenced answer is accepted");
        Check(InlineEditEngine.Changes("<think>hmm</think><replacement>\n    return 9\n</replacement>", p, file).Ok, "replacement: thought blocks are stripped");
        Check(InlineEditEngine.Changes("sure, here you go", p, file).Error == "The model did not return a <replacement> block.", "replacement: no block → error");
        Check(InlineEditEngine.Changes("<replacement>\n    return 1\n</replacement>", p, file).Error == "No change: the model returned the selection unchanged.", "replacement: unchanged → error");
        string moved = "# header\n" + file;
        var mv = InlineEditEngine.Changes("<replacement>\n    return 3\n</replacement>", p, moved);
        Check(mv.Ok && InlineEditEngine.Apply(mv.Changes, moved).Contains("return 3") && !InlineEditEngine.Apply(mv.Changes, moved).Contains("return 1"), "replacement: re-finds the selection when the buffer shifted");
        string dup = file + "    return 1\n";
        var gone = InlineEditEngine.Changes("<replacement>\n    return 3\n</replacement>", p, "# h\n" + dup);
        Check(gone.Error == "The selected text changed while generating; the edit was not applied.", "replacement: ambiguous relocation is refused");

        // ── search / replace ──
        var sr = InlineEditEngine.Changes("<edit>\n<find>\n    return 2\n</find>\n<replace>\n    return 20\n</replace>\n</edit>", c, file);
        Check(sr.Ok && InlineEditEngine.Apply(sr.Changes, file) == file.Replace("return 2", "return 20"), "edit block: located and applied");
        var two = InlineEditEngine.Changes("<edit><find>return 1</find><replace>return 10</replace></edit>\n<edit><find>return 2</find><replace>return 20</replace></edit>", c, file);
        Check(two.Ok && two.Changes.Count == 2 && two.Changes[0].Location < two.Changes[1].Location, "edit blocks: several, sorted by position");
        var amb = InlineEditEngine.Changes("<edit><find>    return</find><replace>    yield</replace></edit>", c, file);
        Check(amb.Error == "Edit 1 matches 2 places; select the code to change and try again. Nothing was applied.", "edit block: ambiguous anchor → error, no guess");
        var nf = InlineEditEngine.Changes("<edit><find>return 1</find><replace>x</replace></edit><edit><find>nope</find><replace>y</replace></edit>", c, file);
        Check(nf.Error == "Edit 2 does not match the current file text; nothing was applied.", "edit block: not found → whole patch refused");
        var ov = InlineEditEngine.Changes("<edit><find>def a():\n    return 1</find><replace>A</replace></edit><edit><find>return 1\n\ndef b</find><replace>B</replace></edit>", c, file);
        Check(ov.Error == "The patch contains overlapping edits; nothing was applied.", "edit blocks: overlap → error");
        Check(InlineEditEngine.Changes("<edit><find>return 1</find><replace>return 1</replace></edit>", c, file).Error == "No change: the patch leaves the file unchanged.", "edit block: no-op → error");
        var whole = InlineEditEngine.Changes("```python\n" + file.Replace("return 2", "return 22") + "```", c, file);
        Check(whole.Ok && whole.Changes.Count == 1 && whole.Changes[0].Replacement == "2", "whole-file answer accepted when the whole file was sent, then minimized");
        // outside the excerpt: locateUnique searches only the window the model saw (no whole-file fallback)
        var outside = InlineEditEngine.Changes("<edit><find>line number 10 xx</find><replace>z</replace></edit>", w, big);
        Check(outside.Error == "Edit 1 does not match the current file text; nothing was applied.", "edit block: text outside the excerpt is not matched");
        Check(InlineEditEngine.Changes("no edits", w, big).Error == "The model did not return any <edit> blocks.", "excerpt: a whole-file answer is not accepted");

        // ── locateUnique / minimized ──
        Check(InlineEditEngine.LocateUnique("aa", "aaaa", 0, 4).Kind == InlineLocateKind.Ambiguous && InlineEditEngine.LocateUnique("aa", "aaaa", 0, 4).Count == 2, "locateUnique: non-overlapping occurrences");
        Check(InlineEditEngine.LocateUnique("b", "abc", 0, 1).Kind == InlineLocateKind.NotFound, "locateUnique: honours the scope");
        Check(InlineEditEngine.LocateUnique("", "abc", 0, 3).Kind == InlineLocateKind.NotFound, "locateUnique: empty needle → notFound");
        string emoji = "x\U0001F600y";
        var m1 = InlineEditEngine.Minimized(new InlineEditChange(0, emoji.Length, "x\U0001F601y"), emoji);
        Check(m1 != null && m1.Location == 1 && m1.Length == 2 && m1.Replacement == "\U0001F601", "minimized: never splits a surrogate pair");
        var m2 = InlineEditEngine.Minimized(new InlineEditChange(0, 3, "abcd"), "abc");
        Check(m2 != null && m2.Location == 3 && m2.Length == 0 && m2.Replacement == "d", "minimized: pure append (prefix == old length is bounds-checked)");
        Check(InlineEditEngine.Minimized(new InlineEditChange(0, 3, "abc"), "abc") == null, "minimized: identical → null");

        // ── streaming preview ──
        Check(InlineEditEngine.StreamingPreview("<replacement>\na\nb\nc\nd").Item1 == "Writing replacement… 4 line(s)" && InlineEditEngine.StreamingPreview("<replacement>\na\nb\nc\nd").Item2 == "b\nc\nd", "preview: replacement line count and last 3 lines");
        Check(InlineEditEngine.StreamingPreview("<edit>..</edit><edit>").Item1 == "Writing patch… 2 edit block(s)", "preview: edit block count");
        Check(InlineEditEngine.StreamingPreview("").Item1 == "Thinking…", "preview: nothing yet");
        Check(InlineEditEngine.ChangedLines(two.Changes) == 2, "applied-lines summary");

        // ── tools: silent-approval only ──
        Func<string, bool> local = s => s == "fs";
        Func<string, bool> ro = n => n.EndsWith("read_file") || n.EndsWith("list_dir");
        Check(InlineEditPolicy.AllowsTool("file_read", local, ro) && InlineEditPolicy.AllowsTool("grep_search", local, ro), "policy: read-only workspace tools allowed");
        Check(!InlineEditPolicy.AllowsTool("web_fetch", local, ro) && !InlineEditPolicy.AllowsTool("web_search", local, ro), "policy: web_fetch / web_search refused");
        Check(!InlineEditPolicy.AllowsTool("file_write", local, ro) && !InlineEditPolicy.AllowsTool("shell", local, ro) && !InlineEditPolicy.AllowsTool("apply_patch", local, ro), "policy: writes and commands refused");
        Check(InlineEditPolicy.AllowsTool("mcp__fs__read_file", local, ro), "policy: read-only tool of a local MCP server allowed");
        Check(!InlineEditPolicy.AllowsTool("mcp__github__read_file", local, ro), "policy: remote MCP server refused");
        Check(!InlineEditPolicy.AllowsTool("mcp__fs__write_file", local, ro) && !InlineEditPolicy.AllowsTool("mcp_orchestrator", local, ro), "policy: mutating MCP tool and the orchestrator refused");
        Check(InlineEditPolicy.McpServer("mcp__my__srv__tool") == "my__srv", "policy: server name of mcp__server__tool");
    }

    static void Hunks()
    {
        string a = string.Join("\n", Enumerable.Range(1, 30).Select(i => "line " + i));
        var lines = a.Split('\n').ToList();
        lines[2] = "LINE 3"; lines[25] = "LINE 26"; lines.Insert(10, "inserted");
        string b = string.Join("\n", lines);
        var hunks = DiffHunks.Compute(a, b);
        Check(hunks.Count == 3, "hunks: three separated changes → three hunks (" + hunks.Count + ")");
        Check(hunks.Count == 3 && hunks[0].Type == "modification" && hunks[1].Type == "addition" && hunks[2].Type == "modification", "hunks: types");
        Check(hunks.Count == 3 && hunks[0].OldStart == 0 && hunks[0].OldLines.Count == 6, "hunks: up to 3 lines of context each side");
        foreach (var h in hunks) h.Status = HunkStatus.Accepted;
        Check(DiffHunks.Reconstruct(a, hunks) == b, "hunks: all accepted → the new file");
        foreach (var h in hunks) h.Status = HunkStatus.Rejected;
        Check(DiffHunks.Reconstruct(a, hunks) == a, "hunks: all rejected → the old file");
        foreach (var h in hunks) h.Status = HunkStatus.Pending;
        Check(DiffHunks.Reconstruct(a, hunks) == a, "hunks: pending counts as rejected");
        hunks[1].Status = HunkStatus.Accepted;
        var mixed = DiffHunks.Reconstruct(a, hunks);
        Check(mixed.Contains("inserted") && !mixed.Contains("LINE 3") && !mixed.Contains("LINE 26") && mixed.Split('\n').Length == 31, "hunks: only the accepted hunk is applied");
        var near = DiffHunks.Compute("a\nb\nc\nd\ne", "a\nB\nc\nD\ne");
        Check(near.Count == 1 && near[0].OldStart == 0 && near[0].OldEnd == 5, "hunks: changes 2 lines apart share one hunk");
        string crlf = "one\r\ntwo\r\nthree\r\n", crlf2 = "one\r\nTWO\r\nthree\r\n";
        var ch = DiffHunks.Compute(crlf, crlf2);
        foreach (var h in ch) h.Status = HunkStatus.Accepted;
        Check(DiffHunks.Reconstruct(crlf, ch) == crlf2, "hunks: CRLF line endings survive a partial apply");
        var append = DiffHunks.Compute("x", "x\ny\nz");
        foreach (var h in append) h.Status = HunkStatus.Accepted;
        Check(DiffHunks.Reconstruct("x", append) == "x\ny\nz", "hunks: append at the end");
        Check(DiffHunks.Compute("same\n", "same\n").Count == 0, "hunks: identical → none");
    }

    static void Throttle()
    {
        Check(StreamThrottle.Interval(10).TotalMilliseconds == 95 && StreamThrottle.Interval(2049).TotalMilliseconds == 145 && StreamThrottle.Interval(8193).TotalMilliseconds == 210, "throttle: 95 / 145 (>2 KB) / 210 ms (>8 KB)");
        Check(StreamThrottle.Interval(2048).TotalMilliseconds == 95 && StreamThrottle.Interval(8192).TotalMilliseconds == 145, "throttle: thresholds are strict");
        var t0 = new DateTime(2026, 1, 1, 0, 0, 0);
        Check(StreamThrottle.FlushNow(t0.AddMilliseconds(95), t0, 100) && !StreamThrottle.FlushNow(t0.AddMilliseconds(94), t0, 100), "throttle: publish once the interval has elapsed");
        Check(!StreamThrottle.FlushNow(t0.AddMilliseconds(150), t0, 9000) && StreamThrottle.FlushNow(t0.AddMilliseconds(210), t0, 9000), "throttle: long answers publish less often");
        Check(StreamThrottle.FlushNow(t0, DateTime.MinValue, 0), "throttle: the first token publishes immediately");

        var s = new AutoScrollTracker();
        Check(!s.UserScrolledUp && s.OnContentChanged(t0), "autoscroll: pinned by default");
        Check(!s.OnContentChanged(t0.AddMilliseconds(100)) && s.OnContentChanged(t0.AddMilliseconds(140)), "autoscroll: content scrolls at most every 140 ms");
        s.OnWheel(120, 400);
        Check(s.UserScrolledUp && !s.OnContentChanged(t0.AddSeconds(5)), "autoscroll: wheel up pauses following");
        Check(!s.OnAppend(false), "autoscroll: assistant append does not yank the view while paused");
        s.OnWheel(-120, 200);
        Check(s.UserScrolledUp, "autoscroll: scrolling down far from the bottom stays paused");
        s.OnWheel(-120, 60);
        Check(!s.UserScrolledUp, "autoscroll: scrolling down within 65 pt resumes");
        s.OnManualScrollUp();
        Check(s.OnAppend(true) && !s.UserScrolledUp, "autoscroll: a new user turn always scrolls and re-pins");
        s.OnManualScrollUp(); s.OnReachedBottom();
        Check(!s.UserScrolledUp, "autoscroll: reaching the bottom re-pins");
    }

    static void Collapse()
    {
        string shortText = "hello\nworld";
        Check(!UserTextCollapse.IsLong(shortText) && UserTextCollapse.Preview(shortText) == shortText, "collapse: short message untouched");
        string fifteen = string.Join("\n", Enumerable.Range(1, 15).Select(i => "l" + i));
        string sixteen = string.Join("\n", Enumerable.Range(1, 16).Select(i => "l" + i));
        Check(!UserTextCollapse.IsLong(fifteen) && UserTextCollapse.IsLong(sixteen), "collapse: more than 14 newlines is long");
        Check(UserTextCollapse.Preview(sixteen) == string.Join("\n", Enumerable.Range(1, 12).Select(i => "l" + i)) + "\n…", "collapse: preview keeps 12 lines");
        string longLine = new string('x', 751);
        Check(UserTextCollapse.IsLong(longLine) && UserTextCollapse.Preview(longLine) == new string('x', 750) + "…", "collapse: 750-character cut");
        string thai = string.Concat(Enumerable.Repeat("กำ", 400));
        Check(UserTextCollapse.IsLong(thai) == (new System.Globalization.StringInfo(thai).LengthInTextElements > 750), "collapse: counts characters (grapheme clusters)");
        Check(UserTextCollapse.ExpandLabel(new string('a', 1234)) == "แสดงข้อความทั้งหมด (1,234 ตัวอักษร)", "collapse: expand label with grouped count");
    }

    static void Runs()
    {
        int changed = 0;
        Action h = () => changed++;
        ChatRuns.Changed += h;
        ChatRuns.SetRunning("chat-a", true);
        ChatRuns.SetRunning("chat-b", true);
        Check(ChatRuns.IsRunning("chat-a") && ChatRuns.IsRunning("chat-b") && ChatRuns.RunningChatIds.Count == 2, "runs: two chats run at once");
        ChatRuns.For("chat-a").Queue.Add(new QueuedPrompt { Text = "next" });
        Check(ChatRuns.QueuedCount("chat-a") == 1 && ChatRuns.QueuedCount("chat-b") == 0, "runs: each chat has its own queue");
        ChatRuns.SetRunning("chat-a", false);
        Check(!ChatRuns.IsRunning("chat-a") && ChatRuns.IsRunning("chat-b"), "runs: stopping one leaves the other running");
        int before = changed;
        ChatRuns.SetRunning("chat-b", true);
        Check(changed == before, "runs: no change event when nothing changed");
        var cts = new System.Threading.CancellationTokenSource();
        ChatRuns.For("chat-b").Cts = cts;
        ChatRuns.Remove("chat-b");
        Check(cts.IsCancellationRequested && !ChatRuns.IsRunning("chat-b") && ChatRuns.Get("chat-b") == null, "runs: deleting a chat cancels its run");
        Check(ChatRuns.Get(null) == null && !ChatRuns.IsRunning(""), "runs: no id → no state");
        ChatRuns.Changed -= h;
        ChatRuns.Remove("chat-a");
    }

    static void Problems()
    {
        string output = string.Join("\n", new[]
        {
            "Program.cs(12,5): error CS1002: ; expected [C:\\proj\\app.csproj]",
            "C:\\proj\\Util.cs(3,1): warning CS0168: The variable 'x' is declared but never used",
            "src/main.c:7:12: error: expected ';' before 'return'",
            "src/main.c:9:3: warning: unused variable 'y' [-Wunused-variable]",
            "lib/x.go:4:2: error: undefined: foo",
            "Build succeeded.",
            "src/main.c:7:12: error: expected ';' before 'return'"
        });
        var ps = BuildProblems.Parse(output);
        Check(ps.Count == 5, "problems: five distinct compiler diagnostics (" + ps.Count + ")");
        var cs = ps.FirstOrDefault(p => p.Code == "CS1002");
        Check(cs != null && cs.FilePath == "Program.cs" && cs.Line == 12 && cs.Column == 5 && cs.IsError && cs.Message == "; expected", "problems: MSBuild format (project suffix dropped)");
        var gcc = ps.FirstOrDefault(p => p.FilePath == "src/main.c" && p.Line == 7);
        Check(gcc != null && gcc.Column == 12 && gcc.IsError && gcc.Message == "expected ';' before 'return'", "problems: GCC / Clang format");
        var drive = ps.FirstOrDefault(p => p.FileName == "Util.cs");
        Check(drive != null && drive.FilePath == "C:\\proj\\Util.cs" && drive.Severity == "warning", "problems: drive-letter paths");
        var sorted = BuildProblems.Sorted(ps);
        Check(sorted.Take(3).All(p => p.IsError) && sorted[0].FileName == "Program.cs" && sorted[1].FileName == "main.c", "problems: errors first, then by file name (ordinal)");
        Check(BuildProblems.Parse("all good\nno issues").Count == 0, "problems: plain output → none");

        var m = CodeAnalyzer.Analyze("def f(x):\n    if x and y:\n        return 1000\n    # TODO tidy\n", "python");
        Check(m.LinesOfCode == 4 && m.Functions == 1 && m.Complexity == 3, "analysis: LOC, functions, keyword complexity (" + m.Complexity + ")");
        Check(m.CodeSmells.Any(s => s.Type == "Magic Number" && s.Line == 3) && m.CodeSmells.Any(s => s.Type == "TODO/FIXME" && s.Line == 4), "analysis: smells with line numbers");
        var rep = CodeAnalyzer.Report("f.py", m);
        Check(rep.QualityScore == 90 && rep.QualityGrade == "A+" && rep.Weaknesses.Count == 2 && rep.Recommendations.Count == 1, "analysis: score 100 - 5 per smell, grade, findings");
    }

    static int Main()
    {
        foreach (var t in new Action[] { InlineEdit, Hunks, Throttle, Collapse, Runs, Problems })
        {
            try { t(); }
            catch (Exception ex) { Check(false, t.Method.Name + " threw " + ex); }
        }
        Console.WriteLine(pass + " passed, " + fail + " failed");
        return fail == 0 ? 0 : 1;
    }
}
