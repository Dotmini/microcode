// Port of SkillRouter.swift (Agent Skills progressive disclosure): stable tiered catalog, BM25 `skill_engine match`
// over whole words (Thai mapped through a lexicon), platform-family gating, relative cut-off, explicit `/skill-id` /
// `$skill-id` invocation and exact-id → exact-name → unique-prefix lookup. Pure logic (no WPF / AppState).
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;

namespace MicroCode.Views
{
    /// <summary>SkillCatalogTier: lower tiers are listed first in the always-present catalog.</summary>
    public enum SkillCatalogTier { Builtin = 0, User = 1, Ecosystem = 2, PluginCache = 3 }

    public class SkillRouteRecord
    {
        public string Id, Name, Description;
        public bool Enabled = true;
        public SkillCatalogTier Tier = SkillCatalogTier.User;
        public string Family { get { return SkillText.Family(Id); } }
    }

    public class SkillHit { public string Id; public double Score; public List<string> Matched; }

    public static class SkillText
    {
        public static string Family(string id)
        {
            var parts = (id ?? "").ToLowerInvariant().Split(new[] { '-', '_', '.', ':' }, StringSplitOptions.RemoveEmptyEntries);
            return parts.Length > 0 ? parts[0] : "";
        }

        /// <summary>Light symmetric stemmer: test/tests/testing, debug/debugging, create/created, library/libraries.</summary>
        public static string Stem(string word)
        {
            string w = word;
            if (w.Length > 4 && w.EndsWith("ies")) w = w.Substring(0, w.Length - 3) + "y";
            else if (w.Length > 5 && w.EndsWith("ing")) w = w.Substring(0, w.Length - 3);
            else if (w.Length > 4 && w.EndsWith("ed")) w = w.Substring(0, w.Length - 2);
            else if (w.Length > 3 && w.EndsWith("s") && !w.EndsWith("ss")) w = w.Substring(0, w.Length - 1);
            if (w.Length > 4 && w.EndsWith("e")) w = w.Substring(0, w.Length - 1);
            if (w.Length > 3 && w[w.Length - 1] == w[w.Length - 2] && "aeiou".IndexOf(w[w.Length - 1]) < 0) w = w.Substring(0, w.Length - 1);
            return w;
        }

        public static readonly HashSet<string> Stopwords = new HashSet<string>
        {
            "a", "an", "the", "and", "or", "but", "if", "then", "else", "for", "to", "of", "in", "on", "at", "by", "with",
            "from", "into", "onto", "about", "this", "that", "these", "those", "it", "its", "is", "are", "was", "were",
            "be", "been", "being", "do", "does", "did", "done", "have", "has", "had", "can", "could", "should", "would",
            "will", "shall", "may", "might", "must", "not", "no", "yes", "you", "your", "we", "our", "us", "me", "my",
            "they", "them", "their", "he", "she", "what", "which", "who", "whom", "whose", "when", "where", "why", "how",
            "all", "any", "both", "each", "few", "more", "most", "other", "some", "such", "only", "own", "same", "so",
            "than", "too", "very", "just", "also", "here", "there", "now", "one", "way", "thing", "things", "etc", "via",
            "use", "used", "using", "uses", "user", "users", "help", "please", "make", "makes", "made", "want", "need",
            "needs", "get", "gets", "got", "let", "lets", "like", "task", "tasks", "work", "working", "file", "files",
            "code", "new", "add", "adds", "added", "run", "runs", "fix", "fixes", "whenever", "including", "include",
            "includes", "provide", "provides", "support", "supports", "based", "across", "within", "without", "over",
            "under", "after", "before", "while", "during", "explain", "show", "see", "look", "check", "ok",
            "okay", "hello", "hi", "thanks", "thank", "continue", "again", "still", "really", "maybe", "something"
        };

        /// <summary>Thai words → the English terms skill descriptions use.</summary>
        public static readonly Dictionary<string, string[]> ThaiLexicon = new Dictionary<string, string[]>
        {
            { "ทดสอบ", new[] { "test" } }, { "เทส", new[] { "test" } }, { "เทสต์", new[] { "test" } },
            { "รายงาน", new[] { "report", "document", "official" } }, { "เอกสาร", new[] { "document", "official" } }, { "พีดีเอฟ", new[] { "pdf", "document" } },
            { "บันทึกข้อความ", new[] { "memo", "saraban", "official", "document", "pdf", "docx" } },
            { "หนังสือภายนอก", new[] { "letter", "saraban", "official", "document", "pdf", "docx" } },
            { "หนังสือราชการ", new[] { "government", "saraban", "official", "document", "pdf", "docx" } },
            { "สารบรรณ", new[] { "saraban", "government", "official", "document", "pdf", "docx" } },
            { "ประกาศ", new[] { "announcement", "official", "document", "pdf", "docx" } },
            { "คำสั่ง", new[] { "order", "official", "document", "pdf", "docx" } },
            { "ใบเสนอราคา", new[] { "quotation", "invoice", "corporate", "document", "pdf", "docx" } },
            { "ใบแจ้งหนี้", new[] { "invoice", "corporate", "document", "pdf", "docx" } },
            { "ใบกำกับภาษี", new[] { "invoice", "tax", "corporate", "document", "pdf", "docx" } },
            { "เวิร์ด", new[] { "word", "docx", "document" } },
            { "สไลด์", new[] { "slide", "presentation" } }, { "นำเสนอ", new[] { "presentation" } }, { "พรีเซนต์", new[] { "presentation" } },
            { "ตาราง", new[] { "table", "spreadsheet" } }, { "สเปรดชีต", new[] { "spreadsheet" } }, { "เอ็กเซล", new[] { "excel", "spreadsheet" } },
            { "ออกแบบ", new[] { "design" } }, { "ดีไซน์", new[] { "design" } }, { "เว็บ", new[] { "web" } }, { "เว็บไซต์", new[] { "website", "web" } },
            { "แอป", new[] { "app" } }, { "แอปพลิเคชัน", new[] { "application", "app" } }, { "มือถือ", new[] { "mobile" } },
            { "ฐานข้อมูล", new[] { "database" } }, { "ข้อมูล", new[] { "data" } }, { "วิเคราะห์", new[] { "analysis", "analyze" } },
            { "กราฟ", new[] { "chart", "graph" } }, { "แผนภูมิ", new[] { "chart" } },
            { "ความปลอดภัย", new[] { "security" } }, { "ช่องโหว่", new[] { "vulnerability", "security" } }, { "รหัสผ่าน", new[] { "password" } },
            { "บั๊ก", new[] { "bug" } }, { "บัก", new[] { "bug" } }, { "ดีบัก", new[] { "debug" } }, { "ดีบั๊ก", new[] { "debug" } }, { "ค้าง", new[] { "hang", "freeze" } },
            { "ภาษาไทย", new[] { "thai" } }, { "ไทย", new[] { "thai" } }, { "ฟอนต์", new[] { "font", "typography" } }, { "ตัวอักษร", new[] { "typography", "font" } },
            { "แปล", new[] { "translate", "localization" } }, { "ธีม", new[] { "theme" } }, { "โทนสี", new[] { "color", "palette" } }, { "ชุดสี", new[] { "palette", "color" } },
            { "รูป", new[] { "image" } }, { "รูปภาพ", new[] { "image" } }, { "ภาพ", new[] { "image" } }, { "วิดีโอ", new[] { "video" } }, { "เสียง", new[] { "audio" } },
            { "อีเมล", new[] { "email" } }, { "สัญญา", new[] { "contract" } }, { "กฎหมาย", new[] { "legal" } }, { "การเงิน", new[] { "finance" } },
            { "งบประมาณ", new[] { "budget" } }, { "ยอดขาย", new[] { "sales" } }, { "การขาย", new[] { "sales" } }, { "การตลาด", new[] { "marketing" } },
            { "บทความ", new[] { "article", "writing" } }, { "สคริปต์", new[] { "script" } }, { "ติดตั้ง", new[] { "install" } },
            { "แอนดรอยด์", new[] { "android" } }, { "ไอโอเอส", new[] { "ios" } }, { "ประสิทธิภาพ", new[] { "performance" } }, { "หน่วยความจำ", new[] { "memory" } },
            { "โปรตีน", new[] { "protein" } }, { "ยีน", new[] { "gene" } }, { "โมเลกุล", new[] { "molecule" } }, { "เคมี", new[] { "chemistry" } },
            { "หน้าจอ", new[] { "screen" } }, { "ภาพหน้าจอ", new[] { "screenshot" } }, { "ปุ่ม", new[] { "button" } }, { "ฟอร์ม", new[] { "form" } },
            { "ข้อความ", new[] { "text" } }, { "เซิร์ฟเวอร์", new[] { "server" } }, { "ดีพลอย", new[] { "deploy" } }, { "รีวิว", new[] { "review" } },
            { "แผนที่", new[] { "map" } }, { "อัตโนมัติ", new[] { "automation" } }, { "ทักษะ", new[] { "skill" } }, { "สกิล", new[] { "skill" } }
        };
        static readonly List<string> ThaiKeysLongestFirst = ThaiLexicon.Keys.OrderByDescending(k => k.Length).ToList();

        static bool IsThai(char c) { return c >= '฀' && c <= '๿'; }

        /// <summary>Intent-bearing terms: lowercased whole words (stemmed, stopwords removed) plus Thai words mapped to English.
        /// Windows has no NLTokenizer, so a Thai run is segmented by longest lexicon match.</summary>
        public static List<string> Terms(string text)
        {
            var output = new List<string>();
            var latin = new StringBuilder(); var thai = new StringBuilder();
            Action flushLatin = () =>
            {
                if (latin.Length == 0) return;
                string word = latin.ToString(); latin.Clear();
                if (word.Length < 2 || Stopwords.Contains(word)) return;
                string st = Stem(word);
                if (!Stopwords.Contains(st)) output.Add(st);
            };
            Action flushThai = () =>
            {
                if (thai.Length == 0) return;
                output.AddRange(ThaiTerms(thai.ToString()));
                thai.Clear();
            };
            foreach (char c in (text ?? "").ToLowerInvariant())
            {
                if (IsThai(c)) { flushLatin(); thai.Append(c); }
                else if (char.IsLetterOrDigit(c)) { flushThai(); latin.Append(c); }
                else { flushLatin(); flushThai(); }
            }
            flushLatin(); flushThai();
            return output;
        }

        static IEnumerable<string> ThaiTerms(string run)
        {
            int i = 0;
            while (i < run.Length)
            {
                string hit = null;
                foreach (var k in ThaiKeysLongestFirst)
                    if (string.CompareOrdinal(run, i, k, 0, k.Length) == 0) { hit = k; break; }
                if (hit == null) { i++; continue; }
                foreach (var t in ThaiLexicon[hit]) yield return Stem(t);
                i += hit.Length;
            }
        }
    }

    /// <summary>skill_engine match: Okapi BM25 over id (×2), name and description, gated by platform family.</summary>
    public class SkillSearchIndex
    {
        public static readonly string[] MarkerFiles = { "package.json", "pubspec.yaml", "firebase.json", ".firebaserc", "build.gradle", "build.gradle.kts" };

        static readonly Dictionary<string, string[][]> PlatformFamilies = new Dictionary<string, string[][]>
        {
            { "dart", new[] { new[] { "dart", "flutter", "pubspec" }, new[] { "pubspec.yaml", "dart" } } },
            { "flutter", new[] { new[] { "flutter", "dart", "pubspec" }, new[] { "pubspec.yaml", "dart" } } },
            { "flutterflow", new[] { new[] { "flutterflow" }, new string[0] } },
            { "firebase", new[] { new[] { "firebase", "firestore" }, new[] { "firebase.json", ".firebaserc" } } },
            { "bigquery", new[] { new[] { "bigquery" }, new string[0] } },
            { "gcp", new[] { new[] { "gcp", "gke", "dataproc", "vertex", "bigquery", "gcs", "dataflow" }, new string[0] } },
            { "figma", new[] { new[] { "figma" }, new[] { "fig" } } },
            { "canva", new[] { new[] { "canva" }, new string[0] } },
            { "wix", new[] { new[] { "wix" }, new string[0] } },
            { "android", new[] { new[] { "android", "adb", "apk", "gradle", "emulator" }, new[] { "build.gradle", "build.gradle.kts", "kt" } } },
            { "chrome", new[] { new[] { "chrome", "devtools", "lighthouse", "lcp" }, new string[0] } },
            { "gemini", new[] { new[] { "gemini" }, new string[0] } },
            { "alphagenome", new[] { new[] { "alphagenome", "genome", "genomic" }, new string[0] } },
            { "cheminformatics", new[] { new[] { "chemistry", "chemical", "molecule", "molecular", "smiles", "rdkit", "cheminformatics" }, new[] { "sdf", "mol" } } }
        };

        public const double EvidenceShare = 0.6, RelativeCutoff = 0.4;

        readonly List<SkillRouteRecord> _records;
        readonly List<Dictionary<string, int>> _tf = new List<Dictionary<string, int>>();
        readonly List<int> _len = new List<int>();
        readonly Dictionary<string, int> _df = new Dictionary<string, int>();
        readonly double _avg;

        public SkillSearchIndex(IEnumerable<SkillRouteRecord> records)
        {
            _records = records.Where(r => r.Enabled).ToList();
            foreach (var r in _records)
            {
                var tf = new Dictionary<string, int>();
                Action<string, int> add = (t, w) => { int c; tf.TryGetValue(t, out c); tf[t] = c + w; };
                foreach (var t in SkillText.Terms((r.Id ?? "").Replace("-", " ").Replace("_", " "))) add(t, 2); // the id is the most specific signal
                if (!string.Equals(r.Name, r.Id, StringComparison.OrdinalIgnoreCase)) foreach (var t in SkillText.Terms(r.Name)) add(t, 1);
                foreach (var t in SkillText.Terms(r.Description)) add(t, 1);
                _tf.Add(tf);
                _len.Add(tf.Values.Sum());
                foreach (var t in tf.Keys) { int c; _df.TryGetValue(t, out c); _df[t] = c + 1; }
            }
            _avg = _len.Count == 0 ? 1 : Math.Max(1, _len.Average());
        }

        static bool Unlocked(SkillRouteRecord r, HashSet<string> q, HashSet<string> present)
        {
            string[][] rule;
            if (!PlatformFamilies.TryGetValue(r.Family, out rule)) return true;
            if (rule[0].Select(SkillText.Stem).Any(q.Contains)) return true;
            return rule[1].Any(present.Contains);
        }

        /// <summary>mcp-builder is for writing a new MCP server, never for connecting to an existing one.</summary>
        static bool Excluded(SkillRouteRecord r, string lower)
        {
            if (!string.Equals(r.Id, "mcp-builder", StringComparison.OrdinalIgnoreCase)) return false;
            bool connecting = new[] { "เชื่อม", "ต่อ mcp", "connect", "install", "login", "enable", "canva", "figma", "github", "gmail", "notion", "supabase" }.Any(lower.Contains);
            bool authoring = new[] { "build", "create", "write", "develop", "implement", "fastmcp", "mcp sdk", "สร้าง", "เขียน", "พัฒนา" }.Any(lower.Contains);
            return connecting && !authoring;
        }

        static double Boost(SkillRouteRecord r, string q, HashSet<string> terms, HashSet<string> exts, HashSet<string> markers)
        {
            string id = (r.Id ?? "").ToLowerInvariant();
            double b = 0;
            if ((id.Contains("ardium") || id.EndsWith("arc-lang")) && (exts.Contains("ar") || q.Contains("ardium") || terms.Contains("arc"))) b += 8;
            if (id == "runpod-orchestrator" && (q.Contains("runpod") || terms.Contains("gpu"))) b += 8;
            if (id == "dotmini-omni-ai" && new[] { "omni", "o1x", "tpat" }.Any(q.Contains)) b += 8;
            if (new[] { "device-automation", "android-cli", "mobile-release-automation" }.Contains(id) && new[] { "simulator", "emulator", "adb", "android", "ios" }.Select(SkillText.Stem).Any(terms.Contains)) b += 6;
            if (new[] { "chrome-devtools", "debug-optimize-lcp", "a11y-debugging", "memory-leak-debugging" }.Contains(id) && markers.Contains("package.json") && new[] { "lcp", "devtools", "a11y", "memory leak" }.Any(q.Contains)) b += 6;
            return b;
        }

        public List<SkillHit> Search(string query, HashSet<string> openFileExtensions, HashSet<string> workspaceMarkers, int limit)
        {
            var hits = new List<SkillHit>();
            if (_records.Count == 0) return hits;
            var exts = openFileExtensions ?? new HashSet<string>();
            var markers = workspaceMarkers ?? new HashSet<string>();
            var present = new HashSet<string>(exts.Concat(markers));
            var q = new HashSet<string>(SkillText.Terms(query));
            string lower = (query ?? "").ToLowerInvariant();
            double n = _records.Count;
            double rarest = Math.Log(1 + (n - 0.5) / 1.5);
            for (int i = 0; i < _records.Count; i++)
            {
                var r = _records[i];
                if (!Unlocked(r, q, present) || Excluded(r, lower)) continue;
                double score = 0, evidence = 0;
                var matched = new List<string>();
                foreach (var t in q)
                {
                    int f, df;
                    if (!_tf[i].TryGetValue(t, out f) || !_df.TryGetValue(t, out df)) continue;
                    double idf = Math.Log(1 + (n - df + 0.5) / (df + 0.5));
                    double norm = 1.2 * (0.25 + 0.75 * _len[i] / _avg);
                    score += idf * f * 2.2 / (f + norm);
                    evidence += idf;
                    matched.Add(t);
                }
                double boost = Boost(r, lower, q, exts, markers);
                score += boost;
                if (evidence + boost < rarest * EvidenceShare) continue;
                matched.Sort(StringComparer.Ordinal);
                hits.Add(new SkillHit { Id = r.Id, Score = Math.Round(score * 100) / 100, Matched = matched });
            }
            hits = hits.OrderByDescending(h => h.Score).ThenBy(h => h.Id, StringComparer.Ordinal).ToList();
            if (hits.Count > 0) { double top = hits[0].Score; hits = hits.Where(h => h.Score >= top * RelativeCutoff).ToList(); }
            return hits.Take(limit).ToList();
        }
    }

    /// <summary>The always-listed catalog: stable order (tier, then id), ≤ 8,000 characters, descriptions ≤ 200.</summary>
    public static class SkillCatalog
    {
        public const int DefaultBudgetChars = 8000, DescriptionLimit = 200;

        public static string ShortDescription(string text)
        {
            string flat = string.Join(" ", (text ?? "").Split((char[])null, StringSplitOptions.RemoveEmptyEntries));
            if (flat.Length <= DescriptionLimit) return flat;
            string cut = flat.Substring(0, DescriptionLimit);
            int sp = cut.LastIndexOf(' ');
            return (sp > 0 ? cut.Substring(0, sp) : cut) + "…";
        }

        public static string Line(SkillRouteRecord r) { return "- " + r.Id + ": " + ShortDescription(r.Description); }

        public static void Build(IEnumerable<SkillRouteRecord> records, HashSet<string> excluded, int budget, out List<SkillRouteRecord> listed, out List<SkillRouteRecord> hidden)
        {
            listed = new List<SkillRouteRecord>(); hidden = new List<SkillRouteRecord>();
            int used = 0; bool overflowed = false;
            foreach (var r in records.Where(x => x.Enabled && (excluded == null || !excluded.Contains(x.Id))).OrderBy(x => (int)x.Tier).ThenBy(x => x.Id, StringComparer.Ordinal))
            {
                int cost = Line(r).Length + 1;
                // keep tier priority: nothing from a later tier jumps ahead of a hidden one
                if (!overflowed && used + cost <= budget) { listed.Add(r); used += cost; }
                else { overflowed = true; hidden.Add(r); }
            }
        }

        public static string HiddenSummary(List<SkillRouteRecord> hidden)
        {
            return string.Join(", ", hidden.GroupBy(r => r.Family).Where(g => g.Count() >= 2).OrderByDescending(g => g.Count()).ThenBy(g => g.Key, StringComparer.Ordinal).Take(10).Select(g => g.Key + " ×" + g.Count()));
        }

        public static string Render(List<SkillRouteRecord> listed, List<SkillRouteRecord> hidden)
        {
            if (listed.Count == 0 && hidden.Count == 0) return "";
            var sb = new StringBuilder("\n\n## AGENT SKILLS\nSkills hold instructions for specific kinds of tasks. When the user's task clearly matches a skill's description, load it with `skill_engine(action: \"read\", skill_name: \"<skill id>\")` before starting and follow it. Most tasks need no skill: never load one just because it is listed.\n");
            if (listed.Count > 0) sb.Append("<available_skills>\n").Append(string.Join("\n", listed.Select(Line))).Append("\n</available_skills>\n");
            if (hidden.Count > 0)
            {
                string fam = HiddenSummary(hidden);
                sb.Append(hidden.Count + " more installed skills are not listed" + (fam.Length == 0 ? "" : " (" + fam + ")") + ". If the task involves one of those tools or platforms, search them with `skill_engine(action: \"match\", query_or_script: \"<what the task needs>\")`.\n");
            }
            return sb.ToString();
        }

        /// <summary>Skills the user asked for by name: `/skill-id …` at the start of the message, or `$skill-id` anywhere (max 3).</summary>
        public static List<string> ExplicitIds(string message, IEnumerable<string> enabledIds, int limit)
        {
            var byLower = new Dictionary<string, string>();
            foreach (var id in enabledIds) if (!byLower.ContainsKey(id.ToLowerInvariant())) byLower[id.ToLowerInvariant()] = id;
            var found = new List<string>();
            Action<string> consider = raw =>
            {
                string key = raw.Trim(".,;:!?)]}\"'`".ToCharArray()).ToLowerInvariant();
                string id;
                if (byLower.TryGetValue(key, out id) && !found.Contains(id)) found.Add(id);
            };
            string text = (message ?? "").Trim();
            if (text.StartsWith("/")) consider(new string(text.Substring(1).TakeWhile(c => !char.IsWhiteSpace(c)).ToArray()));
            foreach (var w in text.Split((char[])null, StringSplitOptions.RemoveEmptyEntries))
                if (w.StartsWith("$") && w.Length > 1) consider(w.Substring(1));
            return found.Take(limit).ToList();
        }

        /// <summary>SkillLookup.resolve: exact id → exact name → unique id/name prefix (≥ 3 chars). Null with a reason otherwise.</summary>
        public static string Resolve(string query, List<SkillRouteRecord> records, out string problem)
        {
            problem = null;
            string q = (query ?? "").Trim().Trim('`', '"', '\'');
            while (q.StartsWith("$") || q.StartsWith("/")) q = q.Substring(1);
            q = q.ToLowerInvariant();
            if (q.Length == 0) { problem = "empty"; return null; }
            var candidates = new List<string> { q };
            int colon = q.LastIndexOf(':');
            if (colon >= 0 && colon < q.Length - 1) candidates.Add(q.Substring(colon + 1));
            foreach (var c in candidates)
            {
                var exact = records.FirstOrDefault(r => (r.Id ?? "").ToLowerInvariant() == c);
                if (exact != null) { if (exact.Enabled) return exact.Id; problem = "disabled:" + exact.Id; return null; }
            }
            foreach (var c in candidates)
            {
                var named = records.Where(r => (r.Name ?? "").ToLowerInvariant() == c).ToList();
                if (named.Count == 0) continue;
                var en = named.Where(r => r.Enabled).ToList();
                if (en.Count == 1) return en[0].Id;
                if (en.Count == 0) { problem = "disabled:" + named[0].Id; return null; }
                problem = "ambiguous:" + string.Join(", ", en.Select(r => r.Id).OrderBy(x => x)); return null;
            }
            var enabled = records.Where(r => r.Enabled).ToList();
            foreach (var c in candidates.Where(x => x.Length >= 3))
            {
                var pre = enabled.Where(r => (r.Id ?? "").ToLowerInvariant().StartsWith(c) || (r.Name ?? "").ToLowerInvariant().StartsWith(c)).ToList();
                if (pre.Count == 1) return pre[0].Id;
                if (pre.Count > 1) { problem = "ambiguous:" + string.Join(", ", pre.Select(r => r.Id).OrderBy(x => x).Take(8)); return null; }
            }
            problem = "notfound";
            return null;
        }
    }
}
