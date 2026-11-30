// Ctrl+K inline edit as a minimal patch instead of a whole-file rewrite (port of MicroCode/Services/AgentCore/InlineEditPatch.swift):
// - With a selection: the model returns only the replacement for the selected range (with surrounding context).
// - Without a selection: the model returns exact search/replace edit blocks inside a bounded window.
// Changes are minimized (common prefix/suffix trimmed), validated against the live buffer, and applied to the editor
// inside one undo unit (a single Ctrl+Z reverts the whole edit). Offsets are UTF-16 code units, like NSString.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

namespace MicroCode.Views
{
    public class InlineEditChange
    {
        public int Location, Length;
        public string Replacement;
        public InlineEditChange(int location, int length, string replacement) { Location = location; Length = length; Replacement = replacement ?? ""; }
        public int End { get { return Location + Length; } }
    }

    /// <summary>InlineEditMode + InlineEditPlan: replaceSelection(original, range) or searchReplace(window, cursor).</summary>
    public class InlineEditPlan
    {
        public bool ReplaceSelection;
        public string Original;
        public int RangeLocation, RangeLength;
        public int WindowLocation, WindowLength, Cursor;
        public string SystemPrompt, Prompt;
    }

    public class InlineEditResult
    {
        public List<InlineEditChange> Changes;
        public string Error;
        public bool Ok { get { return Error == null; } }
        public static InlineEditResult Fail(string message) { return new InlineEditResult { Error = message }; }
        public static InlineEditResult Success(List<InlineEditChange> changes) { return new InlineEditResult { Changes = changes }; }
    }

    public enum InlineLocateKind { Found, NotFound, Ambiguous }

    public class InlineLocateResult
    {
        public InlineLocateKind Kind;
        public int Location, Length, Count;
    }

    public static class InlineEditEngine
    {
        public const int ContextLinesBefore = 60;
        public const int ContextLinesAfter = 40;
        /// <summary>Files up to this size are sent whole when nothing is selected; larger files get a window around the cursor.</summary>
        public const int WholeFileCharLimit = 60000;
        public const int WindowLinesEachSide = 120;
        /// <summary>ReadOnlyHarnessRequest.maxSteps for Cmd-K.</summary>
        public const int MaxSteps = 6;

        // MARK: Lines

        static List<int> LineStarts(string ns)
        {
            var starts = new List<int> { 0 };
            int index = 0;
            while (index < ns.Length)
            {
                int r = ns.IndexOf('\n', index);
                if (r < 0) break;
                starts.Add(r + 1);
                index = r + 1;
            }
            return starts;
        }

        /// <summary>0-based line containing <paramref name="offset"/>.</summary>
        static int LineOf(int offset, List<int> starts)
        {
            int low = 0, high = starts.Count - 1;
            while (low < high)
            {
                int mid = (low + high + 1) / 2;
                if (starts[mid] <= offset) low = mid; else high = mid - 1;
            }
            return low;
        }

        static int OffsetOfLine(int line, List<int> starts, int length)
        {
            return line >= starts.Count ? length : starts[Math.Max(0, line)];
        }

        // MARK: Plan

        public static InlineEditPlan MakePlan(string instruction, string filePath, string language, string text, int selectionLocation, int selectionLength)
        {
            string ns = text ?? "";
            var starts = LineStarts(ns);
            const string fence = "```";
            string displayPath = string.IsNullOrEmpty(filePath) ? "(unsaved buffer)" : filePath;
            string systemPrompt = string.Join("\n", new[]
            {
                "You are MicroCode's inline edit engine (Cmd-K) inside the MicroCode IDE.",
                "- Make the smallest correct change that fulfils the instruction; keep the file's style, indentation and line endings.",
                "- You may call the provided read-only tools (read other files, search the workspace, look up docs/skills) when the edit depends on code outside the excerpt. You cannot write files or run commands; the IDE applies your patch.",
                "- Your final answer must contain ONLY the requested output format, with no explanation and no markdown fences around the format."
            });

            int safeLoc = Math.Min(Math.Max(0, selectionLocation), ns.Length);
            int safeLen = Math.Min(Math.Max(0, selectionLength), Math.Max(0, ns.Length - safeLoc));
            if (safeLen > 0)
            {
                string original = ns.Substring(safeLoc, safeLen);
                int firstLine = LineOf(safeLoc, starts);
                int lastLine = LineOf(Math.Max(safeLoc, safeLoc + safeLen - 1), starts);
                int beforeStart = OffsetOfLine(firstLine - ContextLinesBefore, starts, ns.Length);
                int afterEnd = OffsetOfLine(lastLine + 1 + ContextLinesAfter, starts, ns.Length);
                string before = ns.Substring(beforeStart, safeLoc - beforeStart);
                string after = ns.Substring(safeLoc + safeLen, Math.Max(0, afterEnd - (safeLoc + safeLen)));
                string prompt = string.Join("\n", new[]
                {
                    "File: " + displayPath,
                    "Language: " + language,
                    "Selected range: lines " + (firstLine + 1) + "-" + (lastLine + 1) + " of " + starts.Count,
                    "",
                    "Instruction: " + instruction,
                    "",
                    "<context_before>",
                    before + "</context_before>",
                    "<selection>",
                    original + "</selection>",
                    "<context_after>",
                    after + "</context_after>",
                    "",
                    "Rewrite ONLY the selected text. Reply with exactly:",
                    "<replacement>",
                    "...the new text that replaces the selection...",
                    "</replacement>",
                    "Do not repeat context_before/context_after. Keep the selection's leading indentation and trailing newline."
                });
                return new InlineEditPlan { ReplaceSelection = true, Original = original, RangeLocation = safeLoc, RangeLength = safeLen, SystemPrompt = systemPrompt, Prompt = prompt };
            }

            int cursor = Math.Min(safeLoc, ns.Length);
            int wLoc, wLen;
            string header;
            if (ns.Length <= WholeFileCharLimit)
            {
                wLoc = 0; wLen = ns.Length;
                header = "Full file (" + starts.Count + " lines)";
            }
            else
            {
                int cl = LineOf(cursor, starts);
                int first = Math.Max(0, cl - WindowLinesEachSide);
                int lastExclusive = Math.Min(starts.Count, cl + WindowLinesEachSide + 1);
                int startOffset = OffsetOfLine(first, starts, ns.Length);
                int endOffset = OffsetOfLine(lastExclusive, starts, ns.Length);
                wLoc = startOffset; wLen = endOffset - startOffset;
                header = "Excerpt: lines " + (first + 1) + "-" + lastExclusive + " of " + starts.Count + " (cursor at line " + (cl + 1) + "); edit only inside this excerpt";
            }
            int cursorLine = LineOf(cursor, starts) + 1;
            string sr = string.Join("\n", new[]
            {
                "File: " + displayPath,
                "Language: " + language,
                "Cursor: line " + cursorLine,
                "",
                "Instruction: " + instruction,
                "",
                header + ":",
                fence + language,
                ns.Substring(wLoc, wLen),
                fence,
                "",
                "Reply with one or more edit blocks and nothing else:",
                "<edit>",
                "<find>",
                "exact existing lines copied verbatim from the file (enough lines to be unique)",
                "</find>",
                "<replace>",
                "the new lines",
                "</replace>",
                "</edit>",
                "To insert code, put a nearby anchor line in <find> and repeat it in <replace> together with the new code."
            });
            return new InlineEditPlan { ReplaceSelection = false, WindowLocation = wLoc, WindowLength = wLen, Cursor = cursor, SystemPrompt = systemPrompt, Prompt = sr };
        }

        // MARK: Streaming preview

        /// <summary>Short live preview of a partially streamed answer (cheap: string scans only, no regex). Item1 = status, Item2 = preview.</summary>
        public static Tuple<string, string> StreamingPreview(string raw)
        {
            raw = raw ?? "";
            int open = raw.IndexOf("<replacement>", StringComparison.Ordinal);
            if (open >= 0)
            {
                string body = raw.Substring(open + "<replacement>".Length);
                int close = body.IndexOf("</replacement>", StringComparison.Ordinal);
                if (close >= 0) body = body.Substring(0, close);
                var lines = body.Split('\n');
                string tail = string.Join("\n", lines.Skip(Math.Max(0, lines.Length - 3)));
                return Tuple.Create("Writing replacement… " + Math.Max(0, lines.Length - 1) + " line(s)", tail);
            }
            int edits = Count(raw, "<edit>");
            if (edits > 0) return Tuple.Create("Writing patch… " + edits + " edit block(s)", "");
            return Tuple.Create("Thinking…", "");
        }

        static int Count(string s, string needle)
        {
            int n = 0, i = 0;
            while ((i = s.IndexOf(needle, i, StringComparison.Ordinal)) >= 0) { n++; i += needle.Length; }
            return n;
        }

        // MARK: Parse

        static readonly Regex ThoughtRe = new Regex(@"<(?:thought|think)>[\s\S]*?</(?:thought|think)>");
        static readonly Regex EditRe = new Regex(@"<edit>\s*<find>([\s\S]*?)</find>\s*<replace>([\s\S]*?)</replace>\s*</edit>");

        static string StripThoughts(string text)
        {
            if (!text.Contains("<think") && !text.Contains("<thought")) return text;
            return ThoughtRe.Replace(text, "");
        }

        /// <summary>Removes exactly one leading and one trailing newline (the format puts the content on its own lines).</summary>
        static string UnwrapBlock(string text)
        {
            string s = text ?? "";
            if (s.StartsWith("\r\n", StringComparison.Ordinal)) s = s.Substring(2); else if (s.StartsWith("\n", StringComparison.Ordinal)) s = s.Substring(1);
            if (s.EndsWith("\r\n", StringComparison.Ordinal)) s = s.Substring(0, s.Length - 2); else if (s.EndsWith("\n", StringComparison.Ordinal)) s = s.Substring(0, s.Length - 1);
            return s;
        }

        /// <summary>CharacterSet.whitespaces: Unicode Zs plus tab (no newlines).</summary>
        static bool IsSwiftWhitespace(char c) { return c == '\t' || CharUnicodeInfo.GetUnicodeCategory(c) == UnicodeCategory.SpaceSeparator; }

        static string TrimSwiftWhitespaces(string s)
        {
            int a = 0, b = s.Length;
            while (a < b && IsSwiftWhitespace(s[a])) a++;
            while (b > a && IsSwiftWhitespace(s[b - 1])) b--;
            return s.Substring(a, b - a);
        }

        static string Unfence(string text)
        {
            string trimmed = (text ?? "").Trim();
            if (!trimmed.StartsWith("```", StringComparison.Ordinal) || !trimmed.EndsWith("```", StringComparison.Ordinal) || trimmed.Length < 6) return null;
            var lines = trimmed.Split('\n').ToList();
            if (lines.Count < 2) return null;
            lines.RemoveAt(0);
            if (TrimSwiftWhitespaces(lines[lines.Count - 1]) == "```") lines.RemoveAt(lines.Count - 1);
            return string.Join("\n", lines);
        }

        /// <summary>Trims the common prefix/suffix so the change touches only the characters that differ; null when nothing changes.</summary>
        public static InlineEditChange Minimized(InlineEditChange change, string ns)
        {
            string old = ns.Substring(change.Location, change.Length);
            string nw = change.Replacement;
            if (string.Equals(old, nw, StringComparison.Ordinal)) return null;
            int prefix = 0;
            int maxPrefix = Math.Min(old.Length, nw.Length);
            while (prefix < maxPrefix && old[prefix] == nw[prefix]) prefix++;
            int suffix = 0;
            int maxSuffix = Math.Min(old.Length, nw.Length) - prefix;
            while (suffix < maxSuffix && old[old.Length - 1 - suffix] == nw[nw.Length - 1 - suffix]) suffix++;
            // Never split a UTF-16 surrogate pair.
            while (prefix > 0 && prefix < old.Length && char.IsLowSurrogate(old[prefix])) prefix--;
            while (suffix > 0 && old.Length - suffix < old.Length && char.IsLowSurrogate(old[old.Length - suffix])) suffix--;
            return new InlineEditChange(change.Location + prefix, old.Length - prefix - suffix, nw.Substring(prefix, nw.Length - prefix - suffix));
        }

        /// <summary>The single occurrence of <paramref name="needle"/> inside the scope (the text the model actually saw). Zero or several
        /// matches fail instead of guessing: a duplicated anchor must never edit an occurrence the user did not mean.</summary>
        public static InlineLocateResult LocateUnique(string needle, string ns, int scopeLocation, int scopeLength)
        {
            if (string.IsNullOrEmpty(needle)) return new InlineLocateResult { Kind = InlineLocateKind.NotFound };
            var found = new List<int>();
            int searchStart = scopeLocation;
            int end = scopeLocation + scopeLength;
            while (searchStart < end)
            {
                int r = end - searchStart >= needle.Length ? ns.IndexOf(needle, searchStart, end - searchStart, StringComparison.Ordinal) : -1;
                if (r < 0) break;
                found.Add(r);
                searchStart = r + Math.Max(1, needle.Length);
            }
            if (found.Count == 0) return new InlineLocateResult { Kind = InlineLocateKind.NotFound };
            if (found.Count == 1) return new InlineLocateResult { Kind = InlineLocateKind.Found, Location = found[0], Length = needle.Length, Count = 1 };
            return new InlineLocateResult { Kind = InlineLocateKind.Ambiguous, Count = found.Count };
        }

        /// <summary>Turns the model's final answer into validated, minimized changes against <paramref name="currentText"/>.</summary>
        public static InlineEditResult Changes(string response, InlineEditPlan plan, string currentText)
        {
            string ns = currentText ?? "";
            string cleaned = StripThoughts(response ?? "");
            if (plan.ReplaceSelection)
            {
                string original = plan.Original ?? "";
                string replacement;
                int open = cleaned.IndexOf("<replacement>", StringComparison.Ordinal);
                string unfenced;
                if (open >= 0)
                {
                    string afterOpen = cleaned.Substring(open + "<replacement>".Length);
                    int close = afterOpen.LastIndexOf("</replacement>", StringComparison.Ordinal);
                    replacement = UnwrapBlock(close >= 0 ? afterOpen.Substring(0, close) : afterOpen);
                }
                else if ((unfenced = Unfence(cleaned)) != null) replacement = unfenced;
                else return InlineEditResult.Fail("The model did not return a <replacement> block.");
                if (!original.Contains("```") && (unfenced = Unfence(replacement)) != null) replacement = unfenced;
                if (original.EndsWith("\n", StringComparison.Ordinal) && replacement.Length > 0 && !replacement.EndsWith("\n", StringComparison.Ordinal)) replacement += "\n";

                // The buffer may have changed while the model was answering: re-find the original selection.
                int loc = plan.RangeLocation, len = plan.RangeLength;
                if (loc + len > ns.Length || !string.Equals(ns.Substring(loc, len), original, StringComparison.Ordinal))
                {
                    var relocated = LocateUnique(original, ns, 0, ns.Length);
                    if (relocated.Kind != InlineLocateKind.Found) return InlineEditResult.Fail("The selected text changed while generating; the edit was not applied.");
                    loc = relocated.Location; len = relocated.Length;
                }
                var change = Minimized(new InlineEditChange(loc, len, replacement), ns);
                if (change == null) return InlineEditResult.Fail("No change: the model returned the selection unchanged.");
                return InlineEditResult.Success(new List<InlineEditChange> { change });
            }

            var blocks = EditRe.Matches(cleaned).Cast<Match>().Select(m => Tuple.Create(UnwrapBlock(m.Groups[1].Value), UnwrapBlock(m.Groups[2].Value))).ToList();
            int scopeLoc = Math.Min(plan.WindowLocation, ns.Length);
            int scopeLen = Math.Min(plan.WindowLength, Math.Max(0, ns.Length - plan.WindowLocation));
            var raw = new List<InlineEditChange>();
            if (blocks.Count == 0)
            {
                // A whole-file answer is still accepted when the whole file was sent, then reduced to a minimal diff.
                string full = scopeLoc == 0 && scopeLen == ns.Length ? Unfence(cleaned) : null;
                if (full == null) return InlineEditResult.Fail("The model did not return any <edit> blocks.");
                raw.Add(new InlineEditChange(scopeLoc, scopeLen, full));
            }
            else
            {
                for (int index = 0; index < blocks.Count; index++)
                {
                    var r = LocateUnique(blocks[index].Item1, ns, scopeLoc, scopeLen);
                    if (r.Kind == InlineLocateKind.Found) raw.Add(new InlineEditChange(r.Location, r.Length, blocks[index].Item2));
                    else if (r.Kind == InlineLocateKind.NotFound) return InlineEditResult.Fail("Edit " + (index + 1) + " does not match the current file text; nothing was applied.");
                    else return InlineEditResult.Fail("Edit " + (index + 1) + " matches " + r.Count + " places; select the code to change and try again. Nothing was applied.");
                }
            }
            var minimizedChanges = raw.Select(c => Minimized(c, ns)).Where(c => c != null).OrderBy(c => c.Location).ToList();
            if (minimizedChanges.Count == 0) return InlineEditResult.Fail("No change: the patch leaves the file unchanged.");
            for (int i = 0; i + 1 < minimizedChanges.Count; i++)
                if (minimizedChanges[i].End > minimizedChanges[i + 1].Location) return InlineEditResult.Fail("The patch contains overlapping edits; nothing was applied.");
            return InlineEditResult.Success(minimizedChanges);
        }

        // MARK: Apply

        /// <summary>Applies the changes to a string (the editor applies the same changes inside one undo unit).</summary>
        public static string Apply(List<InlineEditChange> changes, string text)
        {
            var result = new StringBuilder(text ?? "");
            foreach (var c in changes.OrderByDescending(x => x.Location))
                if (c.End <= result.Length) { result.Remove(c.Location, c.Length); result.Insert(c.Location, c.Replacement); }
            return result.ToString();
        }

        /// <summary>"Applied N change(s), ~M line(s)" counts each change as at least one line.</summary>
        public static int ChangedLines(List<InlineEditChange> changes)
        {
            return changes.Sum(c => Math.Max(1, c.Replacement.Split('\n').Length));
        }
    }

    /// <summary>Cmd-K runs with silentApprovalOnly: only tools that never need an approval prompt — local, read-only workspace
    /// tools. No web_fetch / web_search, no remote MCP servers, nothing that writes or runs commands.</summary>
    public static class InlineEditPolicy
    {
        static readonly HashSet<string> Silent = new HashSet<string>(StringComparer.Ordinal)
        {
            "list_directory_tree", "file_read", "grep_search", "file_search", "read_skill", "multi_file_read", "find_symbol",
            "git_status", "repo_map", "codebase_search", "lsp_status", "lsp_hover", "lsp_definition", "lsp_completions", "lsp_diagnostics"
        };

        /// <summary>The MCP server name of "mcp__server__tool" (the part between the prefix and the last "__"), or null.</summary>
        public static string McpServer(string toolName)
        {
            if (toolName == null || !toolName.StartsWith("mcp__", StringComparison.Ordinal)) return null;
            string rest = toolName.Substring(5);
            int i = rest.LastIndexOf("__", StringComparison.Ordinal);
            return i > 0 ? rest.Substring(0, i) : null;
        }

        /// <param name="isLocalMcpServer">true when the named MCP server runs locally (stdio), false for remote/HTTP or unknown servers.</param>
        /// <param name="looksReadOnly">McpManager.LooksReadOnlyTool.</param>
        public static bool AllowsTool(string toolName, Func<string, bool> isLocalMcpServer, Func<string, bool> looksReadOnly)
        {
            if (string.IsNullOrEmpty(toolName)) return false;
            if (Silent.Contains(toolName)) return true;
            if (toolName == "web_fetch" || toolName == "web_search" || toolName == "mcp_orchestrator") return false;
            string server = McpServer(toolName);
            if (server == null) return false;
            return isLocalMcpServer != null && isLocalMcpServer(server) && looksReadOnly != null && looksReadOnly(toolName);
        }
    }
}
