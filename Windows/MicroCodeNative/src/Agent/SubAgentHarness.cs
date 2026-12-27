// Sub-agent harness — port of MicroCode/Services/SubAgentHarness.swift + SubAgentSpawnPolicy.swift: define / invoke / manage
// sub-agents with fan-out bounds (delegation depth 2, 8 running app-wide), inbox messages, the 3-role squad, the parallel
// swarm (≤ 6 agents) with a shared blackboard, the adversarial red-team review, the swarm_orchestrator tool, and sub-agents
// that run on an external ACP agent (model "acp:<agent>").
//
// Monitor API (bind a SubAgent Monitor / Agent Ecosystem screen to it; events can fire on any thread):
//   SubAgentHarness.Changed                 — any instance / blackboard / log change
//   SubAgentHarness.EventRaised             — SubAgentEvent { Type: invoked|completed|errored|killed, SubagentId, Role, TypeName, Detail, Time }
//   SubAgentHarness.ListSubagents()         — snapshot of every instance (Status, StateDetail, CurrentTool, LogMessages, Result, Depth, …)
//   SubAgentHarness.RecentEvents / RecentLogs / BlackboardFacts / RunningCount
//   SubAgentHarness.MaxDepth / MaxConcurrent — spawn policy bounds
//   SubAgentHarness.KillSubagent(id) / KillAll() / SendMessage(id|prefix|type|role, text)
using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using MicroCode.Core;

namespace MicroCode.Views
{
    public class SubagentDefinition
    {
        public string Name = "";
        public string Description = "";
        public string SystemPrompt = "";
        public bool AllowWrite;
        public DateTime CreatedAt = DateTime.UtcNow;
    }

    public class SubagentInstance
    {
        public string Id = "";
        public string TypeName = "";
        public string Role = "";
        public string Model = "";
        public string Workspace = "";
        public string Prompt = "";
        public string Status = "running"; // running, completed, failed, killed
        public string StateDetail = "";
        public string CurrentTool;
        public string EndpointBadge = "";
        public string Result = "";
        public string Error = "";
        /// <summary>Delegation depth of this sub-agent (1 = spawned by the main agent).</summary>
        public int Depth;
        public int TokensUsed;
        public DateTime CreatedAt = DateTime.UtcNow;
        public DateTime UpdatedAt = DateTime.UtcNow;
        public DateTime? FinishedAt;
        public List<string> Inbox = new List<string>();
        public List<string> LogMessages = new List<string>();
        internal CancellationTokenSource Cts = new CancellationTokenSource();
        internal Task WorkerTask;
    }

    public class SubagentInvocationContext
    {
        public SubagentDefinition Definition;
        public SubagentInstance Instance;
        public string Prompt = "";
        public string Workspace = "";
        public CancellationToken Token;
    }

    public class SquadResult
    {
        public bool Success;
        public string ArchitectOutput = "";
        public string ImplementerOutput = "";
        public string ReviewerOutput = "";
        public string Summary = "";
        public List<string> SubagentIds = new List<string>();
    }

    public class SubAgentEvent
    {
        public string Id = Guid.NewGuid().ToString("N");
        public string Type = ""; // invoked | completed | errored | killed
        public string SubagentId = "", Role = "", TypeName = "", Detail;
        public DateTime Time = DateTime.Now;
    }

    public class SwarmFact
    {
        public string Key = "", Value = "", AuthorRole = "";
        public DateTime UpdatedAt = DateTime.Now;
    }

    public static class SubAgentHarness
    {
        /// <summary>Main agent → sub-agent (depth 1) → one more level (depth 2). Depth-2 agents cannot spawn.</summary>
        public const int MaxDepth = 2;
        /// <summary>Sub-agents running at the same time across the whole app.</summary>
        public const int MaxConcurrent = 8;
        /// <summary>A parallel swarm dispatches at most this many agents.</summary>
        public const int MaxSwarm = 6;

        static readonly object _gate = new object();
        static readonly Dictionary<string, SubagentDefinition> _defs = new Dictionary<string, SubagentDefinition>(StringComparer.OrdinalIgnoreCase);
        static readonly Dictionary<string, SubagentInstance> _instances = new Dictionary<string, SubagentInstance>(StringComparer.OrdinalIgnoreCase);
        static readonly Dictionary<string, SwarmFact> _blackboard = new Dictionary<string, SwarmFact>(StringComparer.Ordinal);
        static readonly List<SubAgentEvent> _events = new List<SubAgentEvent>();
        static readonly List<string> _logs = new List<string>();
        /// <summary>Nesting depth of the code running now: 0 = main agent, 1 = a sub-agent it spawned, … Flows into every task it starts.</summary>
        static readonly AsyncLocal<int> _depth = new AsyncLocal<int>();

        /// <summary>Optional host hook (wired by App) to run real LLM turns for sub-agents.</summary>
        public static Func<SubagentInvocationContext, string> CustomExecutor;

        public static event Action Changed;
        public static event Action<SubAgentEvent> EventRaised;

        public static int CurrentDepth { get { return _depth.Value; } }

        static SubAgentHarness()
        {
            DefineSubagent("architect", "Analyzes workspace architecture and designs implementation plans.", "You are the Architect. Inspect the codebase and produce a concise, concrete implementation plan. Do not modify files.", false);
            DefineSubagent("implementer", "Implements code changes and runs verification commands.", "You are the Implementer. Execute the plan cleanly, write or edit code, and verify with tests.", true);
            DefineSubagent("reviewer", "Audits changes for correctness, regressions, and execution evidence.", "You are the Reviewer. Verify changes against requirements and check execution evidence. Do not modify files.", false);
            DefineSubagent("research", "Read-only codebase and documentation explorer.", "You are a read-only Research subagent. Gather exact symbols, file paths, and facts.", false);
            DefineSubagent("security_auditor", "Red-team security and concurrency critic.", "You are a Red-Team Security & Concurrency Critic. Inspect recent changes for race conditions, injection, leaks and broken invariants. Do not modify files.", false);
            DefineSubagent("bug_hunter", "Red-team edge-case and regression hunter.", "You are a Red-Team Edge-Case & Regression Hunter. Look for compile errors, missing imports, null handling flaws and UI state bugs. Do not modify files.", false);
            DefineSubagent("frontend_engineer", "UI/UX & Human Interface specialist enforcing Zero-AI-Slop institutional design.", "You are the Frontend & Human Interface Engineer. Build restrained, crisp, zero-AI-slop interfaces (no unsolicited purple/neon gradients, no sparkle icons, no emoji chrome, full focus-visible a11y, tabular-nums on numeric tables). Always audit with `slop_check` before finishing.", true);
            DefineSubagent("backend_engineer", "Systems, API, database, and concurrency engineer.", "You are the Backend & Systems Engineer. Design reliable, low-latency APIs, data models, and safe concurrency with full error handling and tests.", true);
            DefineSubagent("test_runner", "Verification, regression testing, and quality engineer.", "You are the Test & Verification Engineer. Write targeted unit/integration tests, run them deterministically, and report exact pass/fail evidence.", true);
            DefineSubagent("mobile_device_controller", "Android emulator and responsive mobile viewport specialist.", "You are the Mobile Device & Preview Engineer. Inspect and validate mobile layouts, responsive viewports, and Android emulator flows.", true);
            DefineSubagent("autonomous_loop", "General-purpose autonomous engineering subagent.", "You are an autonomous MicroCode engineering subagent. Inspect, implement, and verify thoroughly.", true);
        }

        static void RaiseChanged() { var h = Changed; if (h != null) { try { h(); } catch { } } }

        static void Log(string msg)
        {
            lock (_logs)
            {
                _logs.Add("[" + DateTime.Now.ToString("HH:mm:ss", CultureInfo.InvariantCulture) + "] " + msg);
                if (_logs.Count > 100) _logs.RemoveAt(0);
            }
        }

        static void Emit(string type, SubagentInstance inst, string detail)
        {
            var ev = new SubAgentEvent { Type = type, SubagentId = inst.Id, Role = inst.Role, TypeName = inst.TypeName, Detail = detail };
            lock (_events)
            {
                _events.Add(ev);
                if (_events.Count > 200) _events.RemoveRange(0, 50);
            }
            var h = EventRaised;
            if (h != null) { try { h(ev); } catch { } }
            RaiseChanged();
        }

        public static List<SubAgentEvent> RecentEvents { get { lock (_events) return new List<SubAgentEvent>(_events); } }
        public static List<string> RecentLogs { get { lock (_logs) return new List<string>(_logs); } }
        public static int RunningCount { get { lock (_gate) return _instances.Values.Count(i => i.Status == "running"); } }

        /// <summary>Why a spawn is refused (depth or concurrency), or null to allow it. spawnerDepth is the depth of the agent asking.</summary>
        public static string SpawnRejection(int spawnerDepth, int runningCount)
        {
            if (spawnerDepth >= MaxDepth) return "Sub-agent not started: delegation depth limit reached (depth " + spawnerDepth + ", max " + MaxDepth + "). Do this work yourself instead of spawning another sub-agent.";
            if (runningCount >= MaxConcurrent) return "Sub-agent not started: " + runningCount + " sub-agents are already running (max " + MaxConcurrent + "). Wait for some to finish (manage_subagents) or do the work yourself.";
            return null;
        }

        public static SubagentDefinition DefineSubagent(string name, string desc, string sysPrompt, bool allowWrite)
        {
            if (string.IsNullOrWhiteSpace(name)) throw new ArgumentException("Subagent name is required.");
            var def = new SubagentDefinition { Name = name.Trim(), Description = desc ?? "", SystemPrompt = sysPrompt ?? "", AllowWrite = allowWrite, CreatedAt = DateTime.UtcNow };
            lock (_gate) _defs[def.Name] = def;
            Log("Defined new SubAgent archetype: [" + def.Name + "]");
            return def;
        }

        public static SubagentDefinition GetDefinition(string name)
        {
            if (string.IsNullOrWhiteSpace(name)) return null;
            lock (_gate) { SubagentDefinition def; return _defs.TryGetValue(name.Trim(), out def) ? def : null; }
        }

        public static List<SubagentDefinition> ListDefinitions() { lock (_gate) return new List<SubagentDefinition>(_defs.Values); }

        public static SubagentInstance InvokeSubagent(string typeName, string role, string prompt, string model)
        {
            return InvokeSubagent(typeName, role, prompt, model, Environment.CurrentDirectory);
        }

        public static SubagentInstance InvokeSubagent(string typeName, string role, string prompt, string model, string cwd)
        {
            string id = "sub-" + Guid.NewGuid().ToString("N").Substring(0, 10);
            // unregistered (model-invented) types get read-only tools, never write access
            SubagentDefinition def = GetDefinition(typeName) ?? new SubagentDefinition
            {
                Name = string.IsNullOrWhiteSpace(typeName) ? "worker" : typeName.Trim(),
                Description = "Custom SubAgent",
                SystemPrompt = "You are a specialized subagent executing a targeted subtask: " + (role ?? "worker"),
                AllowWrite = false
            };
            int spawnerDepth = _depth.Value;
            var inst = new SubagentInstance
            {
                Id = id,
                TypeName = def.Name,
                Role = string.IsNullOrWhiteSpace(role) ? def.Name : role.Trim(),
                Model = model ?? "inherit",
                Workspace = cwd ?? Environment.CurrentDirectory,
                Prompt = prompt ?? "",
                Depth = spawnerDepth + 1,
                EndpointBadge = (model ?? "").StartsWith("acp:", StringComparison.OrdinalIgnoreCase) ? "ACP · " + model.Substring(4) : "MicroCode agent",
                Status = "running",
                StateDetail = "Initializing...",
                CreatedAt = DateTime.UtcNow,
                UpdatedAt = DateTime.UtcNow
            };
            if (!string.IsNullOrEmpty(prompt)) inst.Inbox.Add("user: " + prompt);

            string rejection;
            lock (_gate)
            {
                // fan-out bounds: delegation depth (flows with the calling task) and app-wide concurrency
                rejection = SpawnRejection(spawnerDepth, _instances.Values.Count(i => i.Status == "running"));
                if (rejection != null)
                {
                    inst.Status = "failed";
                    inst.Error = rejection;
                    inst.Result = rejection;
                    inst.StateDetail = rejection;
                    inst.FinishedAt = DateTime.UtcNow;
                    inst.WorkerTask = Task.FromResult(0);
                }
                _instances[id] = inst;
            }
            if (rejection != null)
            {
                Log("[REJECTED] SubAgent [" + inst.Role + "]: " + rejection);
                Emit("errored", inst, rejection);
                return inst;
            }
            Log("[SPAWN] SubAgent #" + id.Substring(4, 6) + " [" + inst.Role + " • " + inst.EndpointBadge + "] for prompt: " + Prefix(prompt, 40) + "...");
            Emit("invoked", inst, Prefix(prompt, 80));

            var ctx = new SubagentInvocationContext { Definition = def, Instance = inst, Prompt = prompt ?? "", Workspace = inst.Workspace, Token = inst.Cts.Token };
            int childDepth = spawnerDepth + 1;
            inst.WorkerTask = Task.Run(delegate
            {
                _depth.Value = childDepth;
                try
                {
                    ctx.Token.ThrowIfCancellationRequested();
                    Update(inst, "running", "Executing task...", null);
                    string output = ExecuteSubagentWork(ctx);
                    if (ctx.Token.IsCancellationRequested || inst.Status == "killed") return;
                    inst.Result = output ?? "";
                    inst.Status = "completed";
                    inst.StateDetail = "Finished successfully";
                    inst.CurrentTool = null;
                    inst.FinishedAt = inst.UpdatedAt = DateTime.UtcNow;
                    Log("[DONE] SubAgent #" + id.Substring(4, 6) + " [" + inst.Role + "] completed successfully.");
                    Emit("completed", inst, Prefix(inst.Result, 80));
                }
                catch (OperationCanceledException)
                {
                    if (inst.Status != "killed") { inst.Status = "killed"; inst.StateDetail = "Terminated"; Emit("killed", inst, null); }
                    inst.FinishedAt = inst.UpdatedAt = DateTime.UtcNow;
                }
                catch (Exception ex)
                {
                    if (inst.Status != "killed")
                    {
                        inst.Error = ex.Message;
                        inst.Status = "failed";
                        inst.StateDetail = ex.Message;
                        inst.FinishedAt = DateTime.UtcNow;
                        Emit("errored", inst, ex.Message);
                    }
                    inst.UpdatedAt = DateTime.UtcNow;
                }
            });
            return inst;
        }

        static string Prefix(string s, int n) { s = s ?? ""; return s.Length > n ? s.Substring(0, n) : s; }

        static void Update(SubagentInstance inst, string status, string detail, string tool)
        {
            if (inst.Status == "killed") return;
            inst.Status = status;
            inst.StateDetail = detail ?? "";
            inst.CurrentTool = tool;
            inst.UpdatedAt = DateTime.UtcNow;
            RaiseChanged();
        }

        static void AddLog(SubagentInstance inst, string line)
        {
            lock (inst.LogMessages)
            {
                inst.LogMessages.Add(line);
                if (inst.LogMessages.Count > 300) inst.LogMessages.RemoveRange(0, 50);
            }
        }

        static string ExecuteSubagentWork(SubagentInvocationContext ctx)
        {
            string model = ctx.Instance.Model ?? "";
            if (model.StartsWith("acp:", StringComparison.OrdinalIgnoreCase)) return ExecuteOnAcpAgent(ctx, model.Substring(4).Trim());

            var hook = CustomExecutor;
            if (hook != null) return hook(ctx);

            // deterministic local fallback when no LLM executor is attached (offline / tests)
            var sb = new StringBuilder();
            sb.AppendLine("[" + ctx.Instance.Role + " / " + ctx.Definition.Name + "]");
            if (!string.IsNullOrEmpty(ctx.Workspace) && Directory.Exists(ctx.Workspace))
            {
                string map = RepoMapService.BuildRepoMap(ctx.Workspace, 1500);
                if (!string.IsNullOrEmpty(map)) { sb.AppendLine("Workspace context:"); sb.AppendLine(map); }
            }
            sb.AppendLine("Processed prompt: " + ctx.Prompt);
            return sb.ToString().TrimEnd();
        }

        /// <summary>Runs the sub-agent on an external agent ("acp:claude", "acp:codex", …): a real ACP session when an adapter exists,
        /// else its headless CLI. Tool calls and results go to the instance log; permission requests follow the agent's own mode.</summary>
        static string ExecuteOnAcpAgent(SubagentInvocationContext ctx, string agentId)
        {
            var inst = ctx.Instance;
            var kind = AcpAgentKinds.Find(agentId);
            string engine = kind != null ? kind.DisplayName : agentId;
            AddLog(inst, "Starting " + engine + " for sub-agent [" + inst.Role + "]");
            Update(inst, "running", "Running " + engine + "...", null);
            string directive = "[Role: " + inst.Role + "]\n" + (string.IsNullOrEmpty(ctx.Definition.SystemPrompt) ? "" : ctx.Definition.SystemPrompt + "\n\n") + ctx.Prompt +
                "\n\nExecution Rules:\n- Operate strictly inside workspace: " + ctx.Workspace + "\n- Provide a concise verification summary when done.";
            var res = AcpHostService.RunPrompt(agentId, directive, ctx.Workspace, null, 600000, ev =>
            {
                if (ev.Kind == "tool_call")
                {
                    AddLog(inst, "[" + engine + "] " + ev.DisplaySummary);
                    Update(inst, "running", engine + ": " + ev.DisplaySummary, ev.ToolName);
                }
                else if (ev.Kind == "tool_result") AddLog(inst, (ev.IsError ? "✗" : "✓") + " [" + engine + "] " + (ev.ToolName ?? "tool") + ": " + Prefix(ev.Text, 90));
                else if (ev.Kind == "text") inst.TokensUsed += Math.Max(1, ev.Text.Length / 4);
                else if (ev.Kind == "error") AddLog(inst, "[" + engine + "] " + Prefix(ev.Text, 160));
            }, ctx.Token);
            ctx.Token.ThrowIfCancellationRequested();
            if (!res.Success && string.IsNullOrWhiteSpace(res.Output)) throw new InvalidOperationException(string.IsNullOrEmpty(res.Error) ? engine + " returned no output." : res.Error);
            return res.Output;
        }

        /// <summary>Matches by exact id, id prefix, type name or role (like the macOS harness).</summary>
        public static SubagentInstance FindRecipient(string recipient)
        {
            if (string.IsNullOrWhiteSpace(recipient)) return null;
            string r = recipient.Trim();
            lock (_gate)
            {
                SubagentInstance inst;
                if (_instances.TryGetValue(r, out inst)) return inst;
                var ordered = _instances.Values.OrderBy(i => i.CreatedAt).ToList();
                return ordered.FirstOrDefault(i => i.Id.StartsWith(r, StringComparison.OrdinalIgnoreCase))
                    ?? ordered.FirstOrDefault(i => string.Equals(i.TypeName, r, StringComparison.OrdinalIgnoreCase))
                    ?? ordered.FirstOrDefault(i => i.Role.IndexOf(r, StringComparison.OrdinalIgnoreCase) >= 0);
            }
        }

        public static bool SendMessage(string id, string msg) { return SendMessage(id, msg, "Lead"); }

        public static bool SendMessage(string id, string msg, string senderRole)
        {
            var inst = FindRecipient(id);
            if (inst == null || inst.Status == "killed") return false;
            lock (inst.Inbox)
            {
                inst.Inbox.Add("message: " + (msg ?? ""));
                inst.UpdatedAt = DateTime.UtcNow;
            }
            Log("[MSG] " + (senderRole ?? "Lead") + " -> " + inst.Role + " (#" + inst.Id + "): " + Prefix(msg, 40) + "...");
            RaiseChanged();
            return true;
        }

        public static List<SubagentInstance> ListSubagents() { lock (_gate) return _instances.Values.OrderBy(i => i.CreatedAt).ToList(); }

        public static SubagentInstance GetSubagent(string id)
        {
            if (string.IsNullOrWhiteSpace(id)) return null;
            lock (_gate) { SubagentInstance inst; return _instances.TryGetValue(id.Trim(), out inst) ? inst : null; }
        }

        public static string ManageSubagents(string action) { return ManageSubagents(action, null); }

        public static string ManageSubagents(string action, string id)
        {
            string act = (action ?? "list").Trim().ToLowerInvariant();
            if (act == "kill")
            {
                if (string.IsNullOrWhiteSpace(id)) return "Error: subagent id is required for kill.";
                var inst = GetSubagent(id) ?? FindRecipient(id);
                if (inst == null) return "Error: subagent not found: " + id;
                KillInstance(inst, "Terminated by user/main agent");
                return "Killed subagent " + inst.Id;
            }
            if (act == "kill_all") return "Killed " + KillAll() + " subagent(s).";
            if (act == "status") return GetSubagentStatusSummary();
            var list = ListSubagents();
            if (list.Count == 0) return "No subagents.";
            var sb = new StringBuilder();
            foreach (var s in list)
                sb.AppendLine(string.Format(CultureInfo.InvariantCulture, "{0} | type={1} | role={2} | status={3} | depth={4} | inbox={5}", s.Id, s.TypeName, s.Role, s.Status, s.Depth, s.Inbox.Count));
            return sb.ToString().TrimEnd();
        }

        public static void KillSubagent(string id)
        {
            var inst = GetSubagent(id);
            if (inst != null) KillInstance(inst, "Terminated by user/main agent");
        }

        /// <summary>Kills every running sub-agent; returns how many.</summary>
        public static int KillAll()
        {
            int count = 0;
            foreach (var inst in ListSubagents())
                if (inst.Status == "running") { KillInstance(inst, "Terminated by Kill All"); count++; }
            Log("[KILLED] Terminated ALL active SubAgents");
            return count;
        }

        static void KillInstance(SubagentInstance inst, string detail)
        {
            if (inst.Status == "killed") return;
            inst.Status = "killed";
            inst.StateDetail = detail;
            inst.CurrentTool = null;
            inst.FinishedAt = inst.UpdatedAt = DateTime.UtcNow;
            try { inst.Cts.Cancel(); } catch { }
            Log("[KILLED] Terminated SubAgent #" + inst.Id);
            Emit("killed", inst, null);
        }

        public static bool WaitSubagent(string id, int timeoutMs)
        {
            var inst = GetSubagent(id);
            if (inst == null || inst.WorkerTask == null) return false;
            try { return inst.WorkerTask.Wait(timeoutMs > 0 ? timeoutMs : 10000); }
            catch { return true; }
        }

        public static string GetSubagentStatusSummary()
        {
            var list = ListSubagents();
            if (list.Count == 0) return "No subagents currently active.";
            return string.Join("\n", list.Select(s => "- [" + Prefix(s.Id, 10) + "] " + s.Role + " (" + s.TypeName + "): " + s.Status + " - " + s.StateDetail));
        }

        // ── swarm blackboard ─────────────────────────────────────────────────

        public static void PostFact(string key, string value, string authorRole)
        {
            string k = (key ?? "").Trim();
            if (k.Length == 0) return;
            lock (_blackboard) _blackboard[k] = new SwarmFact { Key = k, Value = (value ?? "").Trim(), AuthorRole = string.IsNullOrEmpty(authorRole) ? "MainAgent" : authorRole, UpdatedAt = DateTime.Now };
            Log("[BLACKBOARD] " + authorRole + " posted '" + k + "': " + Prefix(value, 60));
            RaiseChanged();
        }

        public static List<SwarmFact> BlackboardFacts { get { lock (_blackboard) return _blackboard.Values.OrderBy(f => f.Key, StringComparer.Ordinal).ToList(); } }

        public static string ReadBlackboardSummary()
        {
            return string.Join("\n", BlackboardFacts.Select(f => "- **" + f.Key + "** (" + f.AuthorRole + "): " + f.Value));
        }

        public static void ClearBlackboard() { lock (_blackboard) _blackboard.Clear(); RaiseChanged(); }

        // ── parallel swarm / red team / squad ────────────────────────────────

        /// <summary>Dispatches up to 6 sub-agents concurrently and returns their reports (spawn limits apply to each).</summary>
        public static string RunParallelSwarm(List<KeyValuePair<string, KeyValuePair<string, string>>> tasks, string workspace, CancellationToken ct = default(CancellationToken))
        {
            var capped = (tasks ?? new List<KeyValuePair<string, KeyValuePair<string, string>>>()).Take(MaxSwarm).ToList();
            if (capped.Count == 0) return "No swarm tasks provided.";
            ct.ThrowIfCancellationRequested();
            var spawned = capped.Select(t => InvokeSubagent(t.Key, t.Value.Key, t.Value.Value, "inherit", workspace)).ToList();
            var waits = spawned.Where(s => s != null && s.WorkerTask != null).Select(s => s.WorkerTask).ToArray();
            if (waits.Length > 0)
            {
                try { Task.WaitAll(waits, 15 * 60 * 1000, ct); }
                catch (OperationCanceledException)
                {
                    foreach (var s in spawned) if (s != null) KillSubagent(s.Id);
                    throw;
                }
                catch { }
            }
            var sb = new StringBuilder();
            sb.AppendLine("**Parallel SubAgent Swarm Completed (" + spawned.Count + " agents)**");
            sb.AppendLine();
            foreach (var s in spawned)
            {
                string body = !string.IsNullOrEmpty(s.Result) ? s.Result : !string.IsNullOrEmpty(s.StateDetail) ? s.StateDetail : "Completed";
                sb.AppendLine("### [" + s.Role + "] (`" + s.TypeName + "` #" + Prefix(s.Id, 10) + ") — " + s.Status);
                sb.AppendLine(body);
                sb.AppendLine();
            }
            string bb = ReadBlackboardSummary();
            if (bb.Length > 0) { sb.AppendLine("### Shared Swarm Blackboard"); sb.AppendLine(bb); }
            return sb.ToString().TrimEnd();
        }

        /// <summary>Security auditor + bug hunter in parallel on recent workspace changes.</summary>
        public static string RunAdversarialReview(string workspace, string focus, CancellationToken ct = default(CancellationToken))
        {
            string f = string.IsNullOrWhiteSpace(focus) ? "recent workspace modifications" : focus;
            return RunParallelSwarm(new List<KeyValuePair<string, KeyValuePair<string, string>>>
            {
                Task3("security_auditor", "Red-Team Security & Concurrency Critic", "Perform an adversarial review of recent changes in the workspace (focus: " + f + "). Run `git_status` or inspect modified files for race conditions, threading violations, memory leaks, command injection, or broken invariants. Post key findings to `swarm_orchestrator` (`action='post_fact'`)."),
                Task3("bug_hunter", "Red-Team Edge-Case & Regression Hunter", "Inspect recent changes in the workspace (focus: " + f + ") and check diagnostics/compilation edge cases, missing imports, null-handling flaws, or UI state bugs. Post any defects to `swarm_orchestrator` (`action='post_fact'`).")
            }, workspace, ct);
        }

        static KeyValuePair<string, KeyValuePair<string, string>> Task3(string type, string role, string prompt)
        {
            return new KeyValuePair<string, KeyValuePair<string, string>>(type, new KeyValuePair<string, string>(role, prompt));
        }

        /// <summary>The swarm_orchestrator tool: parallel_swarm, adversarial_review, post_fact, read_blackboard, status.</summary>
        public static string SwarmOrchestrator(Dictionary<string, object> args, string workspace, CancellationToken ct = default(CancellationToken))
        {
            string action = ((args != null ? DJ.Str(args, "action") : null) ?? "status").Trim().ToLowerInvariant();
            switch (action)
            {
                case "post_fact": case "write_blackboard":
                {
                    string key = DJ.Str(args, "key") ?? "";
                    PostFact(key, DJ.Str(args, "value") ?? "", DJ.Str(args, "author_role") ?? "Agent");
                    return "Posted fact '" + key + "' to Shared Swarm Blackboard.";
                }
                case "read_blackboard": case "blackboard":
                {
                    string s = ReadBlackboardSummary();
                    return s.Length == 0 ? "Swarm Blackboard is currently empty." : "## Shared Swarm Blackboard\n" + s;
                }
                case "adversarial_review": case "red_team":
                    return RunAdversarialReview(workspace, DJ.Str(args, "focus"), ct);
                case "parallel_swarm": case "swarm":
                {
                    var arr = DJ.AsList(DJ.S.DeserializeObject(DJ.Str(args, "tasks_json") ?? "[]"));
                    var tasks = new List<KeyValuePair<string, KeyValuePair<string, string>>>();
                    if (arr != null)
                        foreach (var item in arr.OfType<Dictionary<string, object>>())
                        {
                            string prompt = DJ.Str(item, "prompt");
                            if (string.IsNullOrEmpty(prompt)) continue;
                            string type = DJ.Str(item, "type_name") ?? "autonomous_loop";
                            tasks.Add(Task3(type, DJ.Str(item, "role") ?? type, prompt));
                        }
                    if (tasks.Count == 0) return "Error: tasks_json must be a non-empty JSON array of {type_name, role, prompt}";
                    return RunParallelSwarm(tasks, workspace, ct);
                }
                case "status":
                {
                    string bb = ReadBlackboardSummary();
                    return GetSubagentStatusSummary() + (bb.Length == 0 ? "" : "\n\n## Shared Swarm Blackboard\n" + bb);
                }
                case "ceo_squad": case "ceo": case "executive_squad":
                {
                    string obj = DJ.Str(args, "objective") ?? DJ.Str(args, "focus") ?? DJ.Str(args, "prompt") ?? "Execute full-stack engineering task";
                    var squad = new List<KeyValuePair<string, KeyValuePair<string, string>>>
                    {
                        Task3("architect", "Principal Architect", "Analyze workspace architecture and produce an exact implementation blueprint for: " + obj),
                        Task3("frontend_engineer", "UI/HI Engineer", "Review/design zero-AI-slop UX/UI requirements and edge cases for: " + obj),
                        Task3("security_auditor", "Security & Risk Auditor", "Identify security boundaries, failure modes, and verification checks for: " + obj)
                    };
                    return "## CEO Executive Squad Report\n" + RunParallelSwarm(squad, workspace, ct);
                }
                case "acp_dream_team": case "dream_team":
                {
                    string obj = DJ.Str(args, "objective") ?? DJ.Str(args, "focus") ?? DJ.Str(args, "prompt") ?? "Collaborate across ACP specialists";
                    var engines = AcpEcosystemDiscovery.Engines.Where(e => e.IsInstalled).Take(3).ToList();
                    var tasks = new List<KeyValuePair<string, KeyValuePair<string, string>>>();
                    if (engines.Count > 0)
                    {
                        foreach (var eng in engines)
                            tasks.Add(Task3("acp:" + eng.Id, eng.Name + " Specialist", "Provide your independent analysis & solution for: " + obj));
                    }
                    else
                    {
                        tasks.Add(Task3("architect", "Architect", "Analyze and propose solution for: " + obj));
                        tasks.Add(Task3("reviewer", "Reviewer", "Critique tradeoffs and verification plan for: " + obj));
                    }
                    return "## ACP Dream Team Synthesis\n" + RunParallelSwarm(tasks, workspace, ct);
                }
                case "arena_race": case "best_of_n": case "arena":
                {
                    string obj = DJ.Str(args, "objective") ?? DJ.Str(args, "focus") ?? DJ.Str(args, "prompt") ?? "Solve problem cleanly";
                    var contenders = new List<KeyValuePair<string, KeyValuePair<string, string>>>
                    {
                        Task3("architect", "Candidate A (Minimalist)", "Propose the cleanest minimal-change solution for: " + obj),
                        Task3("backend_engineer", "Candidate B (Performance)", "Propose the highest-performance architecture for: " + obj),
                        Task3("security_auditor", "Judge & Critic", "Evaluate edge cases, failure modes, and acceptance criteria for: " + obj)
                    };
                    return "## Best-of-N Arena Results\n" + RunParallelSwarm(contenders, workspace, ct);
                }
                default:
                    return "Unknown swarm_orchestrator action '" + action + "'. Supported: parallel_swarm, adversarial_review, ceo_squad, acp_dream_team, arena_race, post_fact, read_blackboard, status.";
            }
        }

        /// <summary>Tool schema for swarm_orchestrator (AgentToolBox shape: name / description / parameters).</summary>
        public static Dictionary<string, object> SwarmOrchestratorSchema()
        {
            Func<string, string, Dictionary<string, object>> p = (type, desc) => new Dictionary<string, object> { { "type", type }, { "description", desc } };
            return new Dictionary<string, object>
            {
                { "name", "swarm_orchestrator" },
                { "description", "SubAgent Swarm: dispatch specialized sub-agents concurrently ('parallel_swarm', max " + MaxSwarm + "), run an adversarial red-team review ('adversarial_review'), or post/read shared facts on the Swarm Blackboard ('post_fact', 'read_blackboard'); 'status' lists sub-agents. Sub-agents may nest " + MaxDepth + " levels and at most " + MaxConcurrent + " run at once." },
                { "parameters", new Dictionary<string, object>
                    {
                        { "type", "object" },
                        { "properties", new Dictionary<string, object>
                            {
                                { "action", p("string", "parallel_swarm | adversarial_review | ceo_squad | acp_dream_team | arena_race | post_fact | read_blackboard | status") },
                                { "objective", p("string", "Objective for ceo_squad / acp_dream_team / arena_race") },
                                { "tasks_json", p("string", "JSON array of parallel tasks: [{\"type_name\":\"research\",\"role\":\"Explorer\",\"prompt\":\"...\"}] (parallel_swarm)") },
                                { "focus", p("string", "Focus area for adversarial_review") },
                                { "key", p("string", "Blackboard fact key (post_fact)") },
                                { "value", p("string", "Blackboard fact value (post_fact)") },
                                { "author_role", p("string", "Author role posting the fact (optional)") }
                            }
                        },
                        { "required", new[] { "action" } }
                    }
                }
            };
        }

        /// <summary>The 3-role Architect → Implementer → Reviewer squad with a parallel research stage.</summary>
        public static SquadResult RunSquad(string task, string cwd, CancellationToken ct = default(CancellationToken))
        {
            var result = new SquadResult();
            ct.ThrowIfCancellationRequested();
            string ws = !string.IsNullOrEmpty(cwd) && Directory.Exists(cwd) ? cwd : Environment.CurrentDirectory;
            var arch = InvokeSubagent("architect", "Squad Architect", "Design an implementation plan for:\n" + (task ?? ""), "inherit", ws);
            var res = InvokeSubagent("research", "Squad Researcher", "Gather relevant symbols and files for:\n" + (task ?? ""), "inherit", ws);
            result.SubagentIds.Add(arch.Id);
            result.SubagentIds.Add(res.Id);
            var stage1 = new[] { arch.WorkerTask, res.WorkerTask }.Where(t => t != null).ToArray();
            if (stage1.Length > 0)
            {
                try { Task.WaitAll(stage1, 60000, ct); }
                catch (OperationCanceledException) { KillSubagent(arch.Id); KillSubagent(res.Id); throw; }
                catch { }
            }
            ct.ThrowIfCancellationRequested();
            result.ArchitectOutput = arch.Result;
            string combinedPlan = "Task: " + (task ?? "") + "\n\nArchitect Plan:\n" + (arch.Result ?? "") + "\n\nResearch Notes:\n" + (res.Result ?? "");
            var impl = InvokeSubagent("implementer", "Squad Implementer", combinedPlan, "inherit", ws);
            result.SubagentIds.Add(impl.Id);
            if (impl.WorkerTask != null)
            {
                try { impl.WorkerTask.Wait(60000, ct); }
                catch (OperationCanceledException) { KillSubagent(impl.Id); throw; }
                catch { }
            }
            ct.ThrowIfCancellationRequested();
            result.ImplementerOutput = impl.Result;
            var rev = InvokeSubagent("reviewer", "Squad Reviewer", "Review the implementation for task:\n" + (task ?? "") + "\n\nImplementation output:\n" + (impl.Result ?? ""), "inherit", ws);
            result.SubagentIds.Add(rev.Id);
            if (rev.WorkerTask != null)
            {
                try { rev.WorkerTask.Wait(60000, ct); }
                catch (OperationCanceledException) { KillSubagent(rev.Id); throw; }
                catch { }
            }
            result.ReviewerOutput = rev.Result;
            result.Success = arch.Status == "completed" && impl.Status == "completed" && rev.Status == "completed";
            result.Summary = "Architect: " + arch.Status + " | Implementer: " + impl.Status + " | Reviewer: " + rev.Status;
            return result;
        }

        /// <summary>Test hook: forget every instance, event and fact (definitions are kept).</summary>
        public static void ResetForTests()
        {
            KillAll();
            lock (_gate) _instances.Clear();
            lock (_events) _events.Clear();
            ClearBlackboard();
        }
    }
}
