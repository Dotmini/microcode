// Non-UI logic behind the agent transcript, ported from the macOS sources so it can be unit tested:
//  - StreamThrottle: AgentService.pushStreamingToken's adaptive coalescing (95 ms, 145 ms > 2 KB, 210 ms > 8 KB).
//  - AutoScrollTracker: AgentChatStage's userScrolledUp / ChatScrollInteractionTracker rules (pause when the user scrolls
//    up, resume within 65 pt of the bottom, follow new user turns, content-driven scrolls at most every 140 ms).
//  - UserTextCollapse: RichMessageRow.isLongUserText / collapsedUserPreview (14 lines or 750 characters).
//  - DiffHunks: DiffEngine.groupOperationsIntoHunks + PendingChangeCard.reconstructFileFromHunks (per-hunk accept/reject).
//  - ChatRuns: AgentService.runningChatIds — several chats may run at once, each with its own run state and queue.
using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace MicroCode.Views
{
    /// <summary>"Streaming Message Update & Coalesced Throttle Buffer".</summary>
    public static class StreamThrottle
    {
        /// <summary>~10.5 fps for concise replies, ~6.9 fps above 2 KB and ~4.8 fps above 8 KB of UTF-8.</summary>
        public static TimeSpan Interval(int utf8Length)
        {
            return TimeSpan.FromMilliseconds(utf8Length > 8192 ? 210 : (utf8Length > 2048 ? 145 : 95));
        }

        /// <summary>True when a token arriving at <paramref name="now"/> may update the UI immediately; otherwise the caller arms one
        /// trailing timer of <see cref="Interval"/> (if none is pending) that publishes the latest text.</summary>
        public static bool FlushNow(DateTime now, DateTime lastFlush, int utf8Length)
        {
            return now - lastFlush >= Interval(utf8Length);
        }
    }

    /// <summary>ChatScrollInteractionTracker + the onChange rules of AgentChatStage.</summary>
    public class AutoScrollTracker
    {
        public const double ResumeDistance = 65;
        public static readonly TimeSpan ContentThrottle = TimeSpan.FromMilliseconds(140);

        public bool UserScrolledUp;
        public DateTime LastAutoScroll = DateTime.MinValue;

        /// <summary>Mouse wheel over the transcript: delta &gt; 0 scrolls up (pauses autoscroll); scrolling down within 65 pt of the
        /// bottom resumes it.</summary>
        public void OnWheel(double delta, double distanceFromBottom)
        {
            if (delta > 0) UserScrolledUp = true;
            else if (delta < 0 && distanceFromBottom <= ResumeDistance && UserScrolledUp) UserScrolledUp = false;
        }

        /// <summary>The scroll bar / keyboard moved the view up without the content changing.</summary>
        public void OnManualScrollUp() { UserScrolledUp = true; }

        /// <summary>The bottom anchor came into view.</summary>
        public void OnReachedBottom() { if (UserScrolledUp) UserScrolledUp = false; }

        /// <summary>Chat switched, "Latest messages" clicked, or a message was queued.</summary>
        public void Reset() { UserScrolledUp = false; }

        /// <summary>A message was appended. A new user turn always scrolls (and re-pins); anything else only while pinned.</summary>
        public bool OnAppend(bool isNewUserTurn)
        {
            if (isNewUserTurn) { UserScrolledUp = false; return true; }
            return !UserScrolledUp;
        }

        /// <summary>The streaming message grew: scroll at most every 140 ms, never while the user has scrolled up.</summary>
        public bool OnContentChanged(DateTime now)
        {
            if (UserScrolledUp) return false;
            if (now - LastAutoScroll < ContentThrottle) return false;
            LastAutoScroll = now;
            return true;
        }
    }

    /// <summary>RichMessageRow user-bubble collapse.</summary>
    public static class UserTextCollapse
    {
        public const int MaxLines = 14, PreviewLines = 12, MaxChars = 750;

        static int Chars(string s) { return new StringInfo(s).LengthInTextElements; }
        static string Prefix(string s, int n) { var si = new StringInfo(s); return si.LengthInTextElements <= n ? s : si.SubstringByTextElements(0, n); }

        public static bool IsLong(string text)
        {
            text = text ?? "";
            if (Chars(text) > MaxChars) return true;
            int newlines = 0;
            foreach (char ch in text) if (ch == '\n' && ++newlines > MaxLines) return true;
            return false;
        }

        public static string Preview(string text)
        {
            text = text ?? "";
            var lines = text.Split('\n');
            if (lines.Length > MaxLines)
            {
                string joined = string.Join("\n", lines.Take(PreviewLines));
                return (Chars(joined) > MaxChars ? Prefix(joined, MaxChars) : joined) + "\n…";
            }
            if (Chars(text) > MaxChars) return Prefix(text, MaxChars) + "…";
            return text;
        }

        /// <summary>"แสดงข้อความทั้งหมด (1,234 ตัวอักษร)" — the count is grouped like Int.formatted().</summary>
        public static string ExpandLabel(string text) { return "แสดงข้อความทั้งหมด (" + Chars(text ?? "").ToString("#,0", CultureInfo.InvariantCulture) + " ตัวอักษร)"; }
        public const string CollapseLabel = "ย่อข้อความ (Collapse)";
    }

    public enum HunkStatus { Pending, Accepted, Rejected }

    public class DiffHunk
    {
        public int OldStart, OldEnd, NewStart, NewEnd;
        public List<string> OldLines = new List<string>(), NewLines = new List<string>();
        /// <summary>"addition", "deletion" or "modification".</summary>
        public string Type;
        public HunkStatus Status = HunkStatus.Pending;
    }

    /// <summary>DiffEngine.computeDiff hunks and the reconstruct-from-decisions step. Lines are split on '\n' only, so a CRLF file
    /// keeps its line endings when only some hunks are applied.</summary>
    public static class DiffHunks
    {
        public static string[] Lines(string s) { return (s ?? "").Split('\n'); }

        public static List<DiffHunk> Compute(string oldText, string newText)
        {
            var a = Lines(oldText); var b = Lines(newText);
            return Group(Differ.Operations(a, b), a, b);
        }

        /// <summary>Operation list: Item1 0 = keep(a[Item2], b[Item3]), 1 = delete a[Item2], 2 = insert b[Item3].</summary>
        public static List<DiffHunk> Group(List<Tuple<int, int, int>> ops, string[] oldLines, string[] newLines)
        {
            var hunks = new List<DiffHunk>();
            int i = 0;
            while (i < ops.Count)
            {
                int nextChangeIdx = i;
                while (nextChangeIdx < ops.Count && ops[nextChangeIdx].Item1 == 0) nextChangeIdx++;
                if (nextChangeIdx == ops.Count) break;
                int startKeepIdx = Math.Max(i, nextChangeIdx - 3);
                var h = new DiffHunk();
                int oldStart = -1, newStart = -1, oldEnd = -1, newEnd = -1;
                bool hasAddition = false, hasDeletion = false;
                int j = startKeepIdx, consecutiveKeeps = 0;
                while (j < ops.Count)
                {
                    var op = ops[j];
                    if (op.Item1 == 0)
                    {
                        if (oldStart == -1) oldStart = op.Item2;
                        if (newStart == -1) newStart = op.Item3;
                        oldEnd = op.Item2 + 1; newEnd = op.Item3 + 1;
                        h.OldLines.Add(oldLines[op.Item2]); h.NewLines.Add(newLines[op.Item3]);
                        if (j > nextChangeIdx) consecutiveKeeps++;
                    }
                    else if (op.Item1 == 2)
                    {
                        if (newStart == -1) newStart = op.Item3;
                        newEnd = op.Item3 + 1;
                        h.NewLines.Add(newLines[op.Item3]);
                        consecutiveKeeps = 0; hasAddition = true;
                    }
                    else
                    {
                        if (oldStart == -1) oldStart = op.Item2;
                        oldEnd = op.Item2 + 1;
                        h.OldLines.Add(oldLines[op.Item2]);
                        consecutiveKeeps = 0; hasDeletion = true;
                    }
                    if (consecutiveKeeps > 6) break;
                    j++;
                }
                if (oldStart == -1)
                {
                    oldStart = 0;
                    for (int k = j; k < ops.Count; k++) if (ops[k].Item1 != 2) { oldStart = ops[k].Item2; break; }
                    if (oldStart == 0 && j >= ops.Count) oldStart = oldLines.Length; // pure append at the end of the file
                    oldEnd = oldStart;
                }
                if (newStart == -1)
                {
                    newStart = 0;
                    for (int k = j; k < ops.Count; k++) if (ops[k].Item1 != 1) { newStart = ops[k].Item3; break; }
                    if (newStart == 0 && j >= ops.Count) newStart = newLines.Length;
                    newEnd = newStart;
                }
                while (consecutiveKeeps > 3)
                {
                    h.OldLines.RemoveAt(h.OldLines.Count - 1); h.NewLines.RemoveAt(h.NewLines.Count - 1);
                    oldEnd--; newEnd--; consecutiveKeeps--;
                }
                h.Type = hasAddition && hasDeletion ? "modification" : hasAddition ? "addition" : "deletion";
                h.OldStart = oldStart; h.OldEnd = oldEnd; h.NewStart = newStart; h.NewEnd = newEnd;
                hunks.Add(h);
                i = j - consecutiveKeeps + 3;
                if (i <= nextChangeIdx) i = j;
            }
            return hunks;
        }

        /// <summary>reconstructFileFromHunks: accepted hunks take the new lines; rejected and pending hunks keep the old ones.</summary>
        public static string Reconstruct(string oldContent, List<DiffHunk> hunks)
        {
            var oldLines = Lines(oldContent);
            var result = new List<string>();
            int oldIndex = 0;
            foreach (var h in hunks.OrderBy(x => x.OldStart))
            {
                int hunkStart = Math.Max(0, h.OldStart);
                while (oldIndex < hunkStart && oldIndex < oldLines.Length) result.Add(oldLines[oldIndex++]);
                result.AddRange(h.Status == HunkStatus.Accepted ? h.NewLines : h.OldLines);
                oldIndex = Math.Min(oldLines.Length, h.OldEnd);
            }
            while (oldIndex < oldLines.Length) result.Add(oldLines[oldIndex++]);
            return string.Join("\n", result);
        }
    }

    /// <summary>A prompt waiting in a chat's queue (AgentService.messageQueue item).</summary>
    public class QueuedPrompt
    {
        public string Id = Guid.NewGuid().ToString("N");
        public string Text = "";
        public List<string> Files = new List<string>();
        /// <summary>Observer for requests from teammates / the phone: called with the reply of the turn that ran this prompt.</summary>
        public Action<ChatMessage> OnReply;
    }

    /// <summary>Run state of one chat (runningTasksByChatId / runningExecutionIDsByChatId / per-chat queue and approval).</summary>
    public class ChatRunState
    {
        public readonly string SessionId;
        public ChatRunState(string sessionId) { SessionId = sessionId; }
        public bool Running;
        public CancellationTokenSource Cts;
        public DateTime Started;
        public string Workspace;
        /// <summary>The live turn's UI (AgentView.LiveTurn) while Running.</summary>
        public object Live;
        public readonly List<QueuedPrompt> Queue = new List<QueuedPrompt>();
        /// <summary>Send Now / Steer Now: runs as soon as the stopped turn has been saved.</summary>
        public QueuedPrompt SendAfterStop;
        /// <summary>stopGeneration(autoProcessQueue: true): the queue continues after a stop instead of waiting for the user.</summary>
        public bool ProcessQueueAfterStop;
        public TaskCompletionSource<bool> PendingApproval;
        public ToolStep PendingStep;
        public Dictionary<string, object> PendingArgs;
        public int Steps;
        public string Activity = "";
    }

    /// <summary>AgentService.runningChatIds: per-chat run state shared by every agent surface (UI thread only).</summary>
    public static class ChatRuns
    {
        static readonly Dictionary<string, ChatRunState> States = new Dictionary<string, ChatRunState>();
        public static event Action Changed;

        public static ChatRunState Get(string sessionId)
        {
            if (string.IsNullOrEmpty(sessionId)) return null;
            ChatRunState s;
            return States.TryGetValue(sessionId, out s) ? s : null;
        }

        public static ChatRunState For(string sessionId)
        {
            if (string.IsNullOrEmpty(sessionId)) return null;
            ChatRunState s;
            if (!States.TryGetValue(sessionId, out s)) { s = new ChatRunState(sessionId); States[sessionId] = s; }
            return s;
        }

        public static bool IsRunning(string sessionId) { var s = Get(sessionId); return s != null && s.Running; }

        public static HashSet<string> RunningChatIds { get { return new HashSet<string>(States.Values.Where(s => s.Running).Select(s => s.SessionId)); } }

        public static IEnumerable<ChatRunState> Running { get { return States.Values.Where(s => s.Running).ToList(); } }

        public static int QueuedCount(string sessionId) { var s = Get(sessionId); return s == null ? 0 : s.Queue.Count; }

        public static void SetRunning(string sessionId, bool running)
        {
            var s = For(sessionId);
            if (s == null || s.Running == running) return;
            s.Running = running;
            Notify();
        }

        /// <summary>Forget a chat that was deleted (stops its run).</summary>
        public static void Remove(string sessionId)
        {
            var s = Get(sessionId);
            if (s == null) return;
            if (s.Cts != null && !s.Cts.IsCancellationRequested) s.Cts.Cancel();
            States.Remove(sessionId);
            Notify();
        }

        public static void Notify() { if (Changed != null) Changed(); }
    }
}
