// Port of macOS Sources/MicroCodeAgentKit/UIQualityGate.swift (v2.5.50).
// Deterministic Zero-AI-Slop UX/UI/HI auditor, prompt design contract, opt-in detector,
// `slop_check` tool engine, and automatic `check.ui_slop` pre-finish remediation gate.

using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

namespace MicroCode.Views
{
    public class UIQualityFinding
    {
        public string RuleId;
        public string Severity; // "high" | "medium"
        public string FilePath;
        public int Line;
        public string Message;
        public string Fix;
    }

    public class UIQualityReport
    {
        public readonly List<UIQualityFinding> Findings = new List<UIQualityFinding>();
        public int FilesScanned;
        public int HighCount { get { return Findings.Count(f => f.Severity == "high"); } }
        public int MediumCount { get { return Findings.Count(f => f.Severity == "medium"); } }
        public bool Passed { get { return HighCount == 0 && MediumCount < 2; } }

        public string Summary()
        {
            if (Passed && Findings.Count == 0)
                return "UIQualityGate PASS (" + FilesScanned + " UI files audited, 0 AI-slop/HI defects).";
            var sb = new StringBuilder();
            sb.AppendLine((Passed ? "UIQualityGate PASS (with notes)" : "UIQualityGate FAIL") +
                " — " + FilesScanned + " files, " + HighCount + " high, " + MediumCount + " medium:");
            foreach (var f in Findings.Take(25))
                sb.AppendLine("- [" + f.Severity.ToUpperInvariant() + " " + f.RuleId + "] " + f.FilePath + ":" + f.Line + " — " + f.Message + " | Fix: " + f.Fix);
            return sb.ToString().TrimEnd();
        }

        public string RemediationPrompt()
        {
            var sb = new StringBuilder();
            sb.AppendLine("[AUTOMATIC HI / ZERO-AI-SLOP GATE FAILED]");
            sb.AppendLine("Fix the following UI/UX quality findings surgically before finishing:");
            sb.AppendLine(Summary());
            sb.AppendLine("Keep all existing features and data working; fix the flagged CSS/HTML/JS/UI chrome cleanly and re-verify.");
            return sb.ToString();
        }
    }

    public class UIQualityOptIn
    {
        public bool AllowPurpleNeon;
        public bool AllowGlassmorphism;
        public bool AllowEmojiChrome;
        public bool AllowSparkles;

        public static UIQualityOptIn FromPrompt(string userPrompt)
        {
            string p = (userPrompt ?? "").ToLowerInvariant();
            return new UIQualityOptIn
            {
                AllowPurpleNeon = p.Contains("cyberpunk") || p.Contains("synthwave") || p.Contains("neon") || p.Contains("vaporwave") || p.Contains("arcade") || p.Contains("สีม่วง") || p.Contains("นีออน"),
                AllowGlassmorphism = p.Contains("glassmorphism") || p.Contains("frosted glass") || p.Contains("กระจกฝ้า"),
                AllowEmojiChrome = p.Contains("emoji") || p.Contains("อีโมจิ"),
                AllowSparkles = p.Contains("sparkle") || p.Contains("ดาววิบวับ")
            };
        }
    }

    public static class UIQualityGate
    {
        public const string DesignContractPrompt =
            "## MANDATORY ZERO-AI-SLOP UX/UI/HI DESIGN CONTRACT\n" +
            "- Produce formal, restrained, institutional-grade native & web interfaces (Apple HIG / Fluent 2 / editorial clarity).\n" +
            "- NEVER use unsolicited purple/indigo/magenta/neon gradients, gradient headline text (`background-clip: text`), neon glow shadows, frosted-glass soup (`backdrop-filter: blur` everywhere), emoji in UI chrome/buttons/nav/headings, `sparkles`/`wand.and.stars` AI icons, lorem ipsum / hype copy (`revolutionary`, `supercharge`, `unleash`, `next-gen`), or tracked ALL-CAPS eyebrows with `→` CTAs.\n" +
            "- Accessibility & Layout Hygiene: never set `outline: none` without `:focus-visible`; when using `[hidden]` alongside `display: flex`/`grid`, include `[hidden] { display: none !important; }`; always use `minmax(0, 1fr)` (not bare `1fr`) around wide tables; apply `font-variant-numeric: tabular-nums` to numeric tables/KPIs.\n" +
            "- Respect explicit user opt-ins (e.g. Cyberpunk/Neon/Arcade themes) ONLY when the user explicitly asked for them.\n" +
            "- For official Thai government (สารบรรณ) or corporate PDF/Word documents, always use `export_pdf` / `export_docx` with the matching template rather than ad-hoc scripts.";

        static readonly HashSet<string> UIExts = new HashSet<string>(StringComparer.OrdinalIgnoreCase)
        {
            ".html", ".htm", ".css", ".scss", ".less", ".jsx", ".tsx", ".vue", ".svelte", ".astro", ".js", ".ts", ".xaml", ".swift"
        };

        static readonly Regex PurpleGradRe = new Regex(@"linear-gradient\([^)]*(?:#(?:6366f1|7c3aed|8b5cf6|a855f7|c084fc|d946ef|ec4899|9333ea|4f46e5)|purple|violet|fuchsia|magenta|indigo)", RegexOptions.Compiled | RegexOptions.IgnoreCase);
        static readonly Regex GradTextRe = new Regex(@"(?:-webkit-)?background-clip\s*:\s*text", RegexOptions.Compiled | RegexOptions.IgnoreCase);
        static readonly Regex NeonGlowRe = new Regex(@"box-shadow\s*:[^;]*(?:0\s+0\s+(?:1[5-9]|[2-9]\d)px)[^;]*(?:rgba?\(\s*(?:1[2-9]\d|2\d\d)\s*,\s*(?:0|[1-9]\d?)\s*,\s*(?:2\d\d)|#(?:a855f7|8b5cf6|ec4899|00ff|0ff|f0f|ff00ff))", RegexOptions.Compiled | RegexOptions.IgnoreCase);
        static readonly Regex EmojiChromeRe = new Regex(@"<(?:button|a|h[1-6]|nav|header|th|label|span|div)[^>]*>[^<]*[\u2728\u2B50\u26A1\u2764]|[\uD83C-\uD83E][\uDC00-\uDFFF]", RegexOptions.Compiled);
        static readonly Regex SparkleIconRe = new Regex(@"\b(?:sparkles|wand\.and\.stars|SparklesIcon|Wand2|AutoAwesome|fa-wand-magic-sparkles)\b", RegexOptions.Compiled | RegexOptions.IgnoreCase);
        static readonly Regex HypeCopyRe = new Regex(@"\b(?:lorem\s+ipsum|supercharge\s+your|unleash\s+the\s+power|revolutionary\s+ai|next-gen\s+ai|game-changing|acme\s+corp|john\s+doe)\b", RegexOptions.Compiled | RegexOptions.IgnoreCase);
        static readonly Regex BackdropBlurRe = new Regex(@"backdrop-filter\s*:\s*blur\(", RegexOptions.Compiled | RegexOptions.IgnoreCase);
        static readonly Regex EyebrowCtaRe = new Regex(@"letter-spacing\s*:\s*0\.[1-9]\d*em[\s\S]{0,120}text-transform\s*:\s*uppercase|>\s*(?:Get Started|Start Free|Explore Now|Launch Now)\s*→\s*<", RegexOptions.Compiled | RegexOptions.IgnoreCase);
        static readonly Regex OutlineNoneRe = new Regex(@"outline\s*:\s*(?:none|0)\b", RegexOptions.Compiled | RegexOptions.IgnoreCase);
        static readonly Regex DisplayFlexGridRe = new Regex(@"display\s*:\s*(?:flex|grid)\b", RegexOptions.Compiled | RegexOptions.IgnoreCase);
        static readonly Regex BareOneFrRe = new Regex(@"grid-template-columns\s*:[^;]*\b1fr\b", RegexOptions.Compiled | RegexOptions.IgnoreCase);

        public static bool IsUIFile(string path)
        {
            if (string.IsNullOrEmpty(path)) return false;
            return UIExts.Contains(Path.GetExtension(path));
        }

        public static UIQualityReport AuditWorkspacePaths(string ws, IEnumerable<string> paths, string userPrompt)
        {
            var files = new List<KeyValuePair<string, string>>();
            if (paths != null)
            {
                foreach (var raw in paths.Distinct(StringComparer.OrdinalIgnoreCase).Take(30))
                {
                    if (!IsUIFile(raw)) continue;
                    string full = Path.IsPathRooted(raw) ? raw : Path.Combine(ws ?? "", raw);
                    try
                    {
                        if (!File.Exists(full)) continue;
                        var fi = new FileInfo(full);
                        if (fi.Length == 0 || fi.Length > 256 * 1024) continue;
                        string rel = !string.IsNullOrEmpty(ws) && full.StartsWith(ws, StringComparison.OrdinalIgnoreCase)
                            ? full.Substring(ws.Length).TrimStart('\\', '/')
                            : Path.GetFileName(full);
                        files.Add(new KeyValuePair<string, string>(rel, File.ReadAllText(full, Encoding.UTF8)));
                    }
                    catch { }
                }
            }
            return Audit(files, userPrompt);
        }

        public static UIQualityReport Audit(IEnumerable<KeyValuePair<string, string>> files, string userPrompt)
        {
            var opt = UIQualityOptIn.FromPrompt(userPrompt);
            var report = new UIQualityReport();
            if (files == null) return report;

            foreach (var kv in files)
            {
                string path = kv.Key ?? "";
                string content = kv.Value ?? "";
                if (content.IndexOf("slop:ignore-file", StringComparison.OrdinalIgnoreCase) >= 0) continue;
                report.FilesScanned++;

                string ext = Path.GetExtension(path).ToLowerInvariant();
                bool isWeb = ext == ".html" || ext == ".htm" || ext == ".css" || ext == ".scss" || ext == ".jsx" || ext == ".tsx" || ext == ".vue" || ext == ".svelte";

                if (!opt.AllowPurpleNeon)
                {
                    var m1 = PurpleGradRe.Match(content);
                    if (m1.Success) Add(report, "HI-SLOP-01", "high", path, LineOf(content, m1.Index), "Unsolicited purple/neon gradient detected.", "Use a restrained neutral surface palette with one sober semantic accent.");

                    var m2 = GradTextRe.Match(content);
                    if (m2.Success) Add(report, "HI-SLOP-02", "high", path, LineOf(content, m2.Index), "Gradient clipped text (`background-clip: text`) detected.", "Render crisp solid high-contrast typography instead of gradient fills.");

                    var m3 = NeonGlowRe.Match(content);
                    if (m3.Success) Add(report, "HI-SLOP-03", "high", path, LineOf(content, m3.Index), "Neon glow box-shadow detected.", "Use subtle hairline borders or low-opacity neutral elevation shadows.");
                }

                if (!opt.AllowEmojiChrome && (isWeb || ext == ".swift" || ext == ".xaml"))
                {
                    var m4 = EmojiChromeRe.Match(content);
                    if (m4.Success) Add(report, "HI-SLOP-04", "medium", path, LineOf(content, m4.Index), "Emoji used inside UI chrome/controls.", "Replace emoji chrome with crisp monochrome SVG or system vector icons.");
                }

                if (!opt.AllowSparkles)
                {
                    var m5 = SparkleIconRe.Match(content);
                    if (m5.Success) Add(report, "HI-SLOP-05", "high", path, LineOf(content, m5.Index), "Generic AI-slop sparkle/magic-wand icon (`" + m5.Value + "`).", "Use semantic domain icons (`terminal`, `wrench.and.screwdriver`, `slider.horizontal.3`).");
                }

                var m6 = HypeCopyRe.Match(content);
                if (m6.Success) Add(report, "HI-SLOP-06", "high", path, LineOf(content, m6.Index), "Placeholder/hype copy (`" + m6.Value + "`) detected.", "Replace with concrete domain-accurate copy and real data.");

                if (!opt.AllowGlassmorphism && isWeb)
                {
                    var blurs = BackdropBlurRe.Matches(content);
                    if (blurs.Count >= 2) Add(report, "HI-SLOP-07", "medium", path, LineOf(content, blurs[0].Index), "Excessive frosted glassmorphism (`backdrop-filter: blur` used " + blurs.Count + "x).", "Use solid or subtly tinted opaque surfaces for legibility and performance.");
                }

                if (isWeb)
                {
                    var m8 = EyebrowCtaRe.Match(content);
                    if (m8.Success) Add(report, "HI-SLOP-08", "medium", path, LineOf(content, m8.Index), "Template-slop ALL-CAPS tracked eyebrow or arrow CTA detected.", "Use sentence-case labels and direct action verbs.");

                    var mA11y = OutlineNoneRe.Match(content);
                    if (mA11y.Success && content.IndexOf("focus-visible", StringComparison.OrdinalIgnoreCase) < 0)
                        Add(report, "HI-A11Y-01", "high", path, LineOf(content, mA11y.Index), "`outline: none` without `:focus-visible` breaks keyboard accessibility.", "Provide an explicit `:focus-visible` focus ring.");

                    if (content.IndexOf("hidden", StringComparison.OrdinalIgnoreCase) >= 0 &&
                        DisplayFlexGridRe.IsMatch(content) &&
                        content.IndexOf("[hidden]", StringComparison.OrdinalIgnoreCase) < 0 &&
                        (ext == ".html" || ext == ".htm" || ext == ".css"))
                    {
                        if (content.IndexOf(" hidden", StringComparison.OrdinalIgnoreCase) >= 0)
                            Add(report, "HI-BUG-01", "medium", path, 1, "Uses HTML `hidden` attribute alongside `display: flex/grid` without `[hidden] { display: none !important; }`.", "Add `[hidden] { display: none !important; }` to CSS.");
                    }

                    bool hasTable = content.IndexOf("<table", StringComparison.OrdinalIgnoreCase) >= 0;
                    if (hasTable)
                    {
                        var mGrid = BareOneFrRe.Match(content);
                        if (mGrid.Success && content.IndexOf("minmax(0, 1fr)", StringComparison.OrdinalIgnoreCase) < 0)
                            Add(report, "HI-GRID-01", "medium", path, LineOf(content, mGrid.Index), "Bare `1fr` grid track alongside `<table>` can cause horizontal overflow.", "Use `minmax(0, 1fr)` on grid tracks holding tables.");
                        if (content.IndexOf("tabular-nums", StringComparison.OrdinalIgnoreCase) < 0)
                            Add(report, "HI-NUM-01", "medium", path, 1, "`<table>` detected without `font-variant-numeric: tabular-nums`.", "Apply `font-variant-numeric: tabular-nums;` to numeric columns.");
                    }
                }

                if (ext == ".swift" && content.Contains("@main") && content.Contains(": App") && !content.Contains("setActivationPolicy"))
                {
                    Add(report, "HI-BUG-02", "medium", path, 1, "SwiftPM `@main App` missing `NSApp.setActivationPolicy(.regular)`.", "Call `NSApp.setActivationPolicy(.regular)` so the app gets a Dock icon and menu bar.");
                }
            }

            return report;
        }

        static void Add(UIQualityReport r, string id, string sev, string path, int line, string msg, string fix)
        {
            r.Findings.Add(new UIQualityFinding { RuleId = id, Severity = sev, FilePath = path, Line = line, Message = msg, Fix = fix });
        }

        static int LineOf(string text, int index)
        {
            int line = 1;
            int lim = Math.Min(index, text.Length);
            for (int i = 0; i < lim; i++) if (text[i] == '\n') line++;
            return line;
        }
    }
}
