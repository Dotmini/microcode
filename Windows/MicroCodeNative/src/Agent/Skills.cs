// Agent Skills Engine (AgentSkillsView + SkillRouter + SkillEngine):
// Discovers SKILL.md toolkits on disk, ranks relevant skills per prompt (including Thai/Unicode tokenization),
// executes bundled scripts/, and crystallizes reusable skills from completed tasks.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using MicroCode.Core;

namespace MicroCode.Views
{
    public enum SkillTier { Project, User, External, Builtin }

    public class Skill
    {
        public string Name, Description, Path, Source;
        public SkillTier Tier;
        /// <summary>Catalog id: slug of `name`, else the folder name; a project skill gets a `project-` prefix instead of shadowing.</summary>
        public string Id;
        public bool AlwaysOn;
        public SkillCatalogTier CatalogTier = SkillCatalogTier.User;
        public SkillRouteRecord Record { get { return new SkillRouteRecord { Id = Id ?? Name, Name = Name, Description = Description, Enabled = Enabled, Tier = CatalogTier }; } }
        public bool Enabled { get { return Defaults.Bool("skill_enabled_" + Path.ToLowerInvariant(), true); } set { Defaults.Set("skill_enabled_" + Path.ToLowerInvariant(), value); } }
        public string Dir { get { return System.IO.Path.GetDirectoryName(Path); } }
    }

    public static class SkillStore
    {
        public static List<Skill> Skills = new List<Skill>();

        public static string UserSkillsDir { get { return System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".microcode", "skills"); } }

        /// <summary>The discovery roots of the spec (§3.7): user + ecosystem folders, plugin caches, bundled skills, the managed
        /// workspace state folder, the workspace's own folders, and `\.agents\skills` on other fixed drives.</summary>
        public static IEnumerable<Tuple<string, string, SkillTier>> Roots()
        {
            string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            string ws = AppState.Shared != null ? AppState.Shared.WorkspaceFolder : null;
            if (ws != null)
            {
                yield return Tuple.Create(System.IO.Path.Combine(ws, ".microcode", "skills"), "Project", SkillTier.Project);
                yield return Tuple.Create(System.IO.Path.Combine(ws, ".agents", "skills"), "Project", SkillTier.Project);
                yield return Tuple.Create(System.IO.Path.Combine(ws, ".skills"), "Project", SkillTier.Project);
                yield return Tuple.Create(System.IO.Path.Combine(ws, "skills"), "Project", SkillTier.Project);
                yield return Tuple.Create(System.IO.Path.Combine(TaskFiles.StateDir(ws), "skills"), "Project", SkillTier.Project);
            }
            yield return Tuple.Create(UserSkillsDir, "MicroCode", SkillTier.User);
            yield return Tuple.Create(System.IO.Path.Combine(home, ".agents", "skills"), "Antigravity", SkillTier.External);
            yield return Tuple.Create(System.IO.Path.Combine(home, ".claude", "skills"), "Claude", SkillTier.External);
            yield return Tuple.Create(System.IO.Path.Combine(home, ".claude", "plugins"), "Claude plugins", SkillTier.External);
            yield return Tuple.Create(System.IO.Path.Combine(home, ".codex", "skills"), "Codex", SkillTier.External);
            yield return Tuple.Create(System.IO.Path.Combine(home, ".codex", "plugins", "cache"), "Codex plugins", SkillTier.External);
            yield return Tuple.Create(System.IO.Path.Combine(home, ".gemini", "config", "skills"), "Gemini", SkillTier.External);
            yield return Tuple.Create(System.IO.Path.Combine(home, ".gemini", "config", "plugins"), "Gemini plugins", SkillTier.External);
            yield return Tuple.Create(System.IO.Path.Combine(home, ".gemini", "antigravity", "builtin", "skills"), "Antigravity", SkillTier.External);
            string exeDir = AppDomain.CurrentDomain.BaseDirectory ?? "";
            yield return Tuple.Create(System.IO.Path.Combine(exeDir, "BuiltinSkills"), "Built-in", SkillTier.Builtin);
            string homeDrive = System.IO.Path.GetPathRoot(home) ?? "";
            DriveInfo[] drives = new DriveInfo[0];
            try { drives = DriveInfo.GetDrives(); } catch (IOException) { } catch (UnauthorizedAccessException) { }
            foreach (var d in drives)
            {
                bool usable;
                try { usable = d.DriveType == DriveType.Fixed && d.IsReady && !string.Equals(d.Name, homeDrive, StringComparison.OrdinalIgnoreCase); }
                catch (IOException) { usable = false; }
                if (usable) yield return Tuple.Create(System.IO.Path.Combine(d.Name, ".agents", "skills"), "Antigravity (" + d.Name.TrimEnd('\\') + ")", SkillTier.External);
            }
        }

        static string Slug(string s) { return Regex.Replace((s ?? "").Trim().ToLowerInvariant(), @"[^a-z0-9._:-]+", "-").Trim('-'); }

        /// <summary>SkillCatalogTier.classify: built-in, user (project skills and the user roots), plugin cache, ecosystem.</summary>
        public static SkillCatalogTier Classify(string path, SkillTier tier, string home)
        {
            if (tier == SkillTier.Builtin) return SkillCatalogTier.Builtin;
            if (tier == SkillTier.Project) return SkillCatalogTier.User;
            string p = (path ?? "").Replace('/', '\\');
            if (p.IndexOf(@"\plugins\", StringComparison.OrdinalIgnoreCase) >= 0) return SkillCatalogTier.PluginCache;
            foreach (var r in new[] { @".microcode\", @".agents\skills\", @".claude\skills\", @".codex\skills\" })
                if (p.StartsWith(System.IO.Path.Combine(home, r), StringComparison.OrdinalIgnoreCase)) return SkillCatalogTier.User;
            return SkillCatalogTier.Ecosystem;
        }

        public static void Rescan()
        {
            string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
            var list = new List<Skill>();
            var ids = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (var root in Roots())
            {
                if (!Directory.Exists(root.Item1)) continue;
                try
                {
                    // SKILL.md folders everywhere; loose *.md files only in the MicroCode folder (Import… copies them there)
                    var files = Directory.GetFiles(root.Item1, "SKILL.md", SearchOption.AllDirectories).AsEnumerable();
                    if (string.Equals(root.Item1, UserSkillsDir, StringComparison.OrdinalIgnoreCase)) files = files.Concat(Directory.GetFiles(root.Item1, "*.md", SearchOption.TopDirectoryOnly));
                    foreach (var f in files.Distinct(StringComparer.OrdinalIgnoreCase))
                    {
                        if (list.Any(s => string.Equals(s.Path, f, StringComparison.OrdinalIgnoreCase))) continue;
                        var sk = Parse(f);
                        sk.Source = root.Item2;
                        sk.Tier = root.Item3;
                        sk.CatalogTier = Classify(f, root.Item3, home);
                        string id = Slug(sk.Name);
                        if (id.Length == 0) id = Slug(System.IO.Path.GetFileName(System.IO.Path.GetDirectoryName(f)));
                        // `microcode-` is reserved for built-ins; a project skill never shadows another skill's id
                        if (sk.Tier == SkillTier.Project && (ids.Contains(id) || id.StartsWith("microcode-"))) id = "project-" + id;
                        if (ids.Contains(id)) continue;
                        ids.Add(id);
                        sk.Id = id;
                        list.Add(sk);
                    }
                }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
            }
            Skills = list.OrderBy(s => s.Tier).ThenBy(s => s.Name, StringComparer.OrdinalIgnoreCase).ToList();
        }

        static Skill Parse(string file)
        {
            string name = System.IO.Path.GetFileName(file) == "SKILL.md" ? System.IO.Path.GetFileName(System.IO.Path.GetDirectoryName(file)) : System.IO.Path.GetFileNameWithoutExtension(file);
            string desc = "";
            bool alwaysOn = false;
            try
            {
                var lines = File.ReadAllLines(file);
                if (lines.Length > 0 && lines[0].Trim() == "---")
                {
                    for (int i = 1; i < lines.Length && lines[i].Trim() != "---"; i++)
                    {
                        if (lines[i].StartsWith("name:")) name = lines[i].Substring(5).Trim().Trim('"');
                        else if (lines[i].StartsWith("description:")) desc = lines[i].Substring(12).Trim().Trim('"');
                        else if (lines[i].TrimStart().StartsWith("always_on:"))
                        {
                            string av = lines[i].Substring(lines[i].IndexOf(':') + 1).Trim().Trim('"', '\'').ToLowerInvariant();
                            alwaysOn = av == "true" || av == "yes" || av == "1";
                        }
                    }
                }
                if (desc.Length == 0) desc = lines.Select(l => l.Trim()).FirstOrDefault(l => l.Length > 0 && !l.StartsWith("#") && l != "---") ?? "";
            }
            catch { }
            return new Skill { Name = name, Description = desc, Path = file, AlwaysOn = alwaysOn };
        }

        public static void Import(string file)
        {
            Directory.CreateDirectory(UserSkillsDir);
            File.Copy(file, System.IO.Path.Combine(UserSkillsDir, System.IO.Path.GetFileName(file)), true);
            Rescan();
        }
    }

    /// <summary>Port of SkillRouter.swift: ranks skills per user prompt with English+Thai tokenization, $skill boosts, and character budget.</summary>
    public static class SkillRouter
    {
        public static List<string> Tokenize(string text)
        {
            var tokens = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (string.IsNullOrEmpty(text)) return tokens.ToList();
            string lower = text.ToLowerInvariant();
            foreach (Match m in Regex.Matches(lower, @"[a-z0-9_-]{2,}"))
            {
                string w = m.Value;
                tokens.Add(w);
                if (w.Length > 4 && (w.EndsWith("ing") || w.EndsWith("ies"))) tokens.Add(w.Substring(0, w.Length - 3));
                else if (w.Length > 3 && w.EndsWith("ed")) tokens.Add(w.Substring(0, w.Length - 2));
                else if (w.Length > 3 && w.EndsWith("s")) tokens.Add(w.Substring(0, w.Length - 1));
            }
            // Thai Unicode blocks (\u0E00-\u0E7F) without whitespace word boundaries -> sliding 3-grams + whole span
            foreach (Match m in Regex.Matches(lower, @"[\u0E00-\u0E7F]{2,}"))
            {
                string t = m.Value;
                tokens.Add(t);
                for (int i = 0; i + 3 <= t.Length; i++) tokens.Add(t.Substring(i, 3));
            }
            return tokens.ToList();
        }

        /// <summary>skill_engine match: BM25 over id / name / description with platform gating (SkillSearchIndex).</summary>
        public static List<Skill> Route(string query, string ws, int maxCount)
        {
            if (SkillStore.Skills.Count == 0) SkillStore.Rescan();
            var enabled = SkillStore.Skills.Where(s => s.Enabled).ToList();
            if (enabled.Count == 0 || string.IsNullOrWhiteSpace(query)) return new List<Skill>();
            var markers = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var exts = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (ws != null) foreach (var m in SkillSearchIndex.MarkerFiles) if (File.Exists(Path.Combine(ws, m))) markers.Add(m);
            if (AppState.Shared != null)
                foreach (var f in AppState.Shared.OpenFiles)
                {
                    string e = Path.GetExtension(f.Path ?? f.Name ?? "").TrimStart('.');
                    if (e.Length > 0) exts.Add(e.ToLowerInvariant());
                }
            var hits = new SkillSearchIndex(enabled.Select(s => s.Record)).Search(query, exts, markers, maxCount);
            return hits.Select(h => enabled.First(s => (s.Id ?? s.Name) == h.Id)).ToList();
        }
    }

    /// <summary>Port of skill_engine (`match`, `read`, `run_script`, `crystallize`).</summary>
    public static class SkillEngine
    {
        public static string Invoke(string action, string skillName, string queryOrScript, string instructions, string ws)
        {
            string act = (action ?? "match").ToLowerInvariant();
            if (act == "match")
            {
                var hits = SkillRouter.Route(queryOrScript ?? skillName ?? "", ws, 10);
                if (hits.Count == 0) return "No enabled skills matched.";
                return string.Join("\n", hits.Select(s => "- " + (s.Id ?? s.Name) + " (" + s.Tier + "): " + SkillCatalog.ShortDescription(s.Description)));
            }
            if (act == "read") return AgentContext.ReadSkill(string.IsNullOrEmpty(skillName) ? queryOrScript ?? "" : skillName);
            if (act == "run_script") return RunScript(skillName, queryOrScript, ws);
            if (act == "crystallize") return Crystallize(skillName, queryOrScript, instructions, ws);
            return "Unknown skill_engine action '" + action + "'. Use match, read, run_script, or crystallize.";
        }

        public static string RunScript(string skillName, string scriptRel, string ws)
        {
            var s = AgentContext.Find(skillName);
            if (s == null) return "Error: skill '" + skillName + "' not found.";
            string scriptsDir = Path.GetFullPath(Path.Combine(s.Dir, "scripts")).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
            string scriptsDirWithSep = scriptsDir + Path.DirectorySeparatorChar;
            string rel = (scriptRel ?? "").Replace('/', Path.DirectorySeparatorChar).TrimStart(Path.DirectorySeparatorChar);
            string target = Path.GetFullPath(Path.Combine(scriptsDir, rel));
            if (!target.StartsWith(scriptsDirWithSep, StringComparison.OrdinalIgnoreCase))
                return "Error: script path must stay inside skill scripts/ folder.";
            if (!File.Exists(target)) return "Error: script not found: " + target;
            string ext = Path.GetExtension(target).ToLowerInvariant();
            string exe = target, args = "";
            if (ext == ".py") { exe = "python"; args = "\"" + target + "\""; }
            else if (ext == ".ps1") { exe = "powershell"; args = "-NoProfile -ExecutionPolicy Bypass -File \"" + target + "\""; }
            else if (ext == ".sh") { exe = "bash"; args = "\"" + target + "\""; }
            else if (ext == ".bat" || ext == ".cmd") { exe = "cmd.exe"; args = "/c \"" + target + "\""; }
            try
            {
                var psi = new ProcessStartInfo(exe, args)
                {
                    WorkingDirectory = ws ?? s.Dir,
                    UseShellExecute = false,
                    RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    CreateNoWindow = true,
                    StandardOutputEncoding = Encoding.UTF8,
                    StandardErrorEncoding = Encoding.UTF8
                };
                using (var p = Process.Start(psi))
                {
                    var errTask = System.Threading.Tasks.Task.Run(() => { try { return p.StandardError.ReadToEnd(); } catch { return ""; } });
                    string stdout = "";
                    try { stdout = p.StandardOutput.ReadToEnd(); } catch { }
                    if (!p.WaitForExit(30000))
                    {
                        try { p.Kill(); } catch { }
                        return "Error: script timed out after 30s and was terminated.\n" + stdout;
                    }
                    string stderr = errTask.Wait(2000) ? errTask.Result : "";
                    return "Exit " + p.ExitCode + "\n" + stdout + (stderr.Length > 0 ? "\n[stderr]\n" + stderr : "");
                }
            }
            catch (Exception ex) { return "Error running script: " + ex.Message; }
        }

        public static string Crystallize(string rawName, string description, string body, string ws)
        {
            string safe = Regex.Replace((rawName ?? "new-skill").ToLowerInvariant(), @"[^a-z0-9_-]+", "-").Trim('-');
            if (safe.Length == 0) safe = "new-skill";
            string root = !string.IsNullOrEmpty(ws) ? Path.Combine(ws, ".microcode", "skills") : SkillStore.UserSkillsDir;
            string dir = Path.Combine(root, safe);
            Directory.CreateDirectory(dir);
            string path = Path.Combine(dir, "SKILL.md");
            string content = "---\nname: " + safe + "\ndescription: " + (description ?? safe).Replace("\n", " ") + "\n---\n\n" + (body ?? "");
            File.WriteAllText(path, content, Encoding.UTF8);
            SkillStore.Rescan();
            return "Crystallized skill '" + safe + "' at " + path;
        }
    }

    /// <summary>Extra system context: custom instructions (Settings -> General), project rules, routed skills, MCP & memory.</summary>
    public static class AgentContext
    {
        public static string Extra(string ws) { return Extra(ws, null); }

        public static string Extra(string ws, string userPrompt)
        {
            var sb = new StringBuilder();
            string custom = Defaults.Str("agentCustomInstructions", "");
            if (custom.Trim().Length > 0) sb.Append("\n\nUser instructions:\n").Append(custom.Trim());
            if (ws != null)
            {
                string rules = System.IO.Path.Combine(ws, ".microcode", "rules.md");
                try
                {
                    if (File.Exists(rules))
                    {
                        string body = File.ReadAllText(rules);
                        if (body.Length > RulesEngine.MaxRuleFileChars) body = body.Substring(0, RulesEngine.MaxRuleFileChars) + "\n…[truncated]";
                        sb.Append("\n\nProject rules (.microcode/rules.md):\n").Append(body);
                    }
                }
                catch (IOException) { }
                catch (UnauthorizedAccessException) { }
                sb.Append(RulesEngine.PromptSection(ws, 800));
            }
            sb.Append(SkillsSection(userPrompt));
            McpManager.EnsureSynced(ws);
            sb.Append(McpManager.PromptSummary());
            return sb.ToString();
        }

        static readonly HashSet<string> CoreSkillIds = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            "microcode-harness-core",
            "microcode-anti-slop"
        };

        /// <summary>Progressive disclosure + always-on core skills (microcode-harness-core, microcode-anti-slop) matching macOS v2.5.50.</summary>
        public static string SkillsSection(string userPrompt)
        {
            if (SkillStore.Skills.Count == 0) SkillStore.Rescan();
            var enabled = SkillStore.Skills.Where(s => s.Enabled).ToList();
            var sb = new StringBuilder();
            var invoked = SkillCatalog.ExplicitIds(userPrompt ?? "", enabled.Select(s => s.Id ?? s.Name), 3);
            var alwaysOnIds = enabled
                .Where(s => s.AlwaysOn || CoreSkillIds.Contains(s.Id ?? s.Name ?? ""))
                .Select(s => s.Id ?? s.Name)
                .Where(id => !string.IsNullOrEmpty(id))
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();
            var combinedPinned = new HashSet<string>(invoked, StringComparer.OrdinalIgnoreCase);
            foreach (var cid in alwaysOnIds) combinedPinned.Add(cid);

            List<SkillRouteRecord> listed, hidden;
            SkillCatalog.Build(enabled.Select(s => s.Record), combinedPinned, SkillCatalog.DefaultBudgetChars, out listed, out hidden);
            sb.Append(SkillCatalog.Render(listed, hidden));

            // Auto-inject always-on core skills (capped at 6000 chars each)
            foreach (var cid in alwaysOnIds)
            {
                if (invoked.Contains(cid)) continue;
                var s = enabled.FirstOrDefault(x => string.Equals(x.Id ?? x.Name, cid, StringComparison.OrdinalIgnoreCase));
                if (s == null) continue;
                try
                {
                    string body = File.ReadAllText(s.Path);
                    if (body.Length > 6000) body = body.Substring(0, 6000) + "\n[truncated]";
                    sb.Append("\n\n## Core Built-in Skill (always active): " + cid + "\n" + body.Trim() + "\n");
                }
                catch { }
            }

            foreach (var id in invoked)
            {
                var s = enabled.First(x => (x.Id ?? x.Name) == id);
                string body;
                try { body = File.ReadAllText(s.Path); } catch (IOException) { continue; } catch (UnauthorizedAccessException) { continue; }
                if (body.Length > 16000) body = body.Substring(0, 16000) + "\n[truncated]";
                sb.Append("\n\n## Skill invoked by the user: " + id + "\n" + body.Trim() + "\n");
                string scripts = System.IO.Path.Combine(s.Dir, "scripts");
                if (Directory.Exists(scripts))
                {
                    var names = Directory.GetFiles(scripts, "*", SearchOption.AllDirectories).Take(30).Select(f => f.Substring(scripts.Length).TrimStart('\\', '/').Replace('\\', '/')).ToList();
                    if (names.Count > 0) sb.Append("Scripts (skill_engine run_script): " + string.Join(", ", names) + "\n");
                }
            }
            return sb.ToString();
        }

        /// <summary>SkillLookup.resolve over the installed skills (exact id → exact name → unique prefix); null when nothing matches.</summary>
        public static Skill Find(string query)
        {
            string problem;
            return Find(query, out problem);
        }

        static Skill Find(string query, out string problem)
        {
            if (SkillStore.Skills.Count == 0) SkillStore.Rescan();
            string id = SkillCatalog.Resolve(query, SkillStore.Skills.Select(s => s.Record).ToList(), out problem);
            return id == null ? null : SkillStore.Skills.FirstOrDefault(s => (s.Id ?? s.Name) == id);
        }

        public static string ReadSkill(string name)
        {
            string problem;
            var s = Find(name, out problem);
            if (s == null)
            {
                if (problem != null && problem.StartsWith("disabled:")) return "Error: skill '" + problem.Substring(9) + "' is disabled in Settings → Skills.";
                if (problem != null && problem.StartsWith("ambiguous:")) return "Error: '" + name + "' matches several skills: " + problem.Substring(10) + ". Use the exact id.";
                return "Error: no active skill named '" + name + "'.";
            }
            string body = File.ReadAllText(s.Path);
            return body.Length > 20000 ? body.Substring(0, 20000) + "\n[truncated]" : body;
        }
    }
}
